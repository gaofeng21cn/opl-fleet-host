import crypto from 'node:crypto';
import fs from 'node:fs';
import net from 'node:net';
import path from 'node:path';
import { getDaemonPaths } from './agent-daemon.mjs';

const DEFAULT_TIMEOUT_MS = 60_000;

function readDaemonContext(stateRoot) {
  const paths = getDaemonPaths(stateRoot);
  let meta;
  let token;
  try {
    meta = JSON.parse(fs.readFileSync(paths.metaPath, 'utf8'));
    token = fs.readFileSync(paths.tokenPath, 'utf8').trim();
  } catch {
    return null;
  }
  if (!meta?.pid || !token) return null;
  return { paths, meta, token };
}

function sendViaUnixSocket(socketPath, payload, timeoutMs) {
  return new Promise((resolve, reject) => {
    const conn = net.createConnection({ path: socketPath });
    let settled = false;
    let buf = '';

    const finish = (err, value) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      try {
        conn.destroy();
      } catch {
        // ignore
      }
      if (err) reject(err);
      else resolve(value);
    };

    const timer = setTimeout(() => {
      finish(new Error(`Daemon Unix socket request timed out after ${timeoutMs}ms`));
    }, timeoutMs);

    conn.setEncoding('utf8');
    conn.once('error', (err) => finish(err));
    conn.once('connect', () => {
      conn.write(`${JSON.stringify(payload)}\n`);
    });
    conn.on('data', (chunk) => {
      buf += chunk;
      const idx = buf.indexOf('\n');
      if (idx === -1) return;
      const line = buf.slice(0, idx).trim();
      try {
        finish(null, JSON.parse(line));
      } catch (err) {
        finish(new Error(`Invalid JSON from daemon socket: ${err.message}`));
      }
    });
    conn.once('end', () => {
      if (!settled) {
        finish(new Error('Daemon closed Unix socket before responding'));
      }
    });
  });
}

function sendViaFileIpc(paths, payload, timeoutMs) {
  return new Promise((resolve, reject) => {
    const reqId = `${Date.now().toString(36)}_${crypto.randomBytes(6).toString('hex')}`;
    const filename = `${reqId}.json`;
    const tmpPath = path.join(paths.ipcReqDir, `.${filename}.tmp`);
    const reqPath = path.join(paths.ipcReqDir, filename);
    const resPath = path.join(paths.ipcResDir, filename);

    try {
      fs.writeFileSync(tmpPath, JSON.stringify(payload), { mode: 0o600 });
      fs.renameSync(tmpPath, reqPath);
    } catch (err) {
      reject(err);
      return;
    }

    let settled = false;
    const deadline = Date.now() + timeoutMs;

    const cleanup = () => {
      for (const p of [reqPath, resPath, tmpPath]) {
        try {
          fs.rmSync(p, { force: true });
        } catch {
          // ignore
        }
      }
    };

    const poll = () => {
      if (settled) return;
      if (fs.existsSync(resPath)) {
        try {
          const raw = fs.readFileSync(resPath, 'utf8');
          const parsed = JSON.parse(raw);
          settled = true;
          clearInterval(timer);
          cleanup();
          resolve(parsed);
          return;
        } catch {
          // wait one more tick if rename/write is settling
        }
      }
      if (Date.now() >= deadline) {
        settled = true;
        clearInterval(timer);
        cleanup();
        reject(new Error(`Daemon file IPC request timed out after ${timeoutMs}ms`));
      }
    };

    const timer = setInterval(poll, 25);
    poll();
  });
}

export async function requestDaemon(
  payload,
  {
    stateRoot = process.env.OPL_BRIDGE_STATE_DIR || '/tmp/opl-gemini-mac-bridge',
    timeoutMs = DEFAULT_TIMEOUT_MS,
    forceTransport = process.env.OPL_DAEMON_TRANSPORT || 'auto',
  } = {},
) {
  const ctx = readDaemonContext(stateRoot);
  if (!ctx) return null;

  const fullPayload = {
    id: crypto.randomBytes(6).toString('hex'),
    token: ctx.token,
    ...payload,
  };

  const tryUnix = forceTransport === 'auto' || forceTransport === 'unix_socket';
  const tryFile = forceTransport === 'auto' || forceTransport === 'file_ipc';
  let lastError = null;

  if (tryUnix && ctx.meta.socket_path) {
    try {
      const response = await sendViaUnixSocket(ctx.meta.socket_path, fullPayload, timeoutMs);
      return { response, transport: 'unix_socket', daemonPid: ctx.meta.pid };
    } catch (err) {
      lastError = err;
      // Fall through to file IPC when socket is blocked by sandbox (EPERM/EACCES) or unavailable
    }
  }

  if (tryFile && ctx.meta.ipc_dir) {
    try {
      const response = await sendViaFileIpc(ctx.paths, fullPayload, timeoutMs);
      return { response, transport: 'file_ipc', daemonPid: ctx.meta.pid };
    } catch (err) {
      lastError = err;
    }
  }

  if (lastError) {
    return { unavailable: true, error: lastError.message };
  }
  return null;
}

export async function pingDaemon(options = {}) {
  const res = await requestDaemon({ action: 'ping' }, { ...options, timeoutMs: options.timeoutMs ?? 2000 });
  if (!res || res.unavailable || !res.response?.ok) {
    return {
      running: false,
      transport: null,
      pid: null,
      error: res?.error || res?.response?.error || null,
    };
  }
  return {
    running: true,
    transport: res.transport,
    pid: res.response.result?.pid ?? res.daemonPid ?? null,
    version: res.response.result?.version ?? null,
    started_at: res.response.result?.started_at ?? null,
  };
}
