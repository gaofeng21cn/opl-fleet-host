import crypto from 'node:crypto';
import fs from 'node:fs';
import net from 'node:net';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { JobManager } from './job-store.mjs';
import { executeRunnerTool } from './runner-core.mjs';

const DAEMON_VERSION = '0.2.0';

export function getDaemonPaths(stateRoot = process.env.OPL_BRIDGE_STATE_DIR || '/tmp/opl-gemini-mac-bridge') {
  const ipcDir = path.join(stateRoot, 'ipc');
  return {
    stateRoot,
    socketPath: process.env.OPL_DAEMON_SOCKET || path.join(stateRoot, 'daemon.sock'),
    tokenPath: path.join(stateRoot, 'daemon.token'),
    metaPath: path.join(stateRoot, 'daemon.json'),
    ipcDir,
    ipcReqDir: path.join(ipcDir, 'req'),
    ipcResDir: path.join(ipcDir, 'res'),
  };
}

function ensureToken(tokenPath) {
  try {
    const existing = fs.readFileSync(tokenPath, 'utf8').trim();
    if (existing.length >= 32) return existing;
  } catch {
    // generate fresh token
  }
  const token = crypto.randomBytes(32).toString('hex');
  fs.writeFileSync(tokenPath, `${token}\n`, { mode: 0o600 });
  try {
    fs.chmodSync(tokenPath, 0o600);
  } catch {
    // ignore
  }
  return token;
}

function safeTokenEqual(provided, expected) {
  if (typeof provided !== 'string' || typeof expected !== 'string') return false;
  const a = Buffer.from(provided);
  const b = Buffer.from(expected);
  if (a.length !== b.length) return false;
  return crypto.timingSafeEqual(a, b);
}

function atomicWriteJson(targetPath, data) {
  const tmpPath = `${targetPath}.tmp.${process.pid}.${crypto.randomBytes(4).toString('hex')}`;
  fs.writeFileSync(tmpPath, JSON.stringify(data), { mode: 0o600 });
  fs.renameSync(tmpPath, targetPath);
}

export async function startAgentDaemon({
  stateRoot = process.env.OPL_BRIDGE_STATE_DIR || '/tmp/opl-gemini-mac-bridge',
  enableUnixSocket = process.env.OPL_DAEMON_DISABLE_UNIX_SOCKET !== '1',
  enableFileIpc = process.env.OPL_DAEMON_DISABLE_FILE_IPC !== '1',
  ipcPollMs = 40,
} = {}) {
  const paths = getDaemonPaths(stateRoot);
  fs.mkdirSync(paths.stateRoot, { recursive: true, mode: 0o700 });
  fs.mkdirSync(paths.ipcReqDir, { recursive: true, mode: 0o700 });
  fs.mkdirSync(paths.ipcResDir, { recursive: true, mode: 0o700 });

  const token = ensureToken(paths.tokenPath);
  const jobManager = new JobManager();
  const startedAt = new Date().toISOString();

  async function handleRpc(req) {
    if (!req || typeof req !== 'object') {
      return { id: null, ok: false, error: 'Invalid request payload.' };
    }
    if (!safeTokenEqual(req.token, token)) {
      return { id: req.id ?? null, ok: false, error: 'Unauthorized daemon token.' };
    }
    if (req.action === 'ping') {
      return {
        id: req.id ?? null,
        ok: true,
        result: {
          pong: true,
          pid: process.pid,
          version: DAEMON_VERSION,
          started_at: startedAt,
          codex: jobManager.sharedCodexClient?.getStats?.() ?? null,
        },
      };
    }
    if (req.action === 'tool') {
      try {
        const result = await executeRunnerTool(jobManager, req.name, req.args || {});
        return { id: req.id ?? null, ok: true, result };
      } catch (err) {
        return { id: req.id ?? null, ok: false, error: err?.message || String(err) };
      }
    }
    return { id: req.id ?? null, ok: false, error: `Unknown daemon action: ${req.action}` };
  }

  let server = null;
  let socketActive = false;
  if (enableUnixSocket) {
    try {
      fs.rmSync(paths.socketPath, { force: true });
    } catch {
      // ignore
    }
    server = net.createServer((conn) => {
      conn.setEncoding('utf8');
      let buf = '';
      conn.on('data', (chunk) => {
        buf += chunk;
        let idx;
        while ((idx = buf.indexOf('\n')) !== -1) {
          const line = buf.slice(0, idx).trim();
          buf = buf.slice(idx + 1);
          if (!line) continue;
          void (async () => {
            let req;
            try {
              req = JSON.parse(line);
            } catch {
              conn.write(`${JSON.stringify({ id: null, ok: false, error: 'Invalid JSON' })}\n`);
              return;
            }
            const resp = await handleRpc(req);
            if (!conn.destroyed && conn.writable) {
              conn.write(`${JSON.stringify(resp)}\n`);
            }
          })();
        }
      });
    });

    try {
      await new Promise((resolve, reject) => {
        server.once('error', reject);
        server.listen(paths.socketPath, () => {
          server.off('error', reject);
          resolve();
        });
      });
      try {
        fs.chmodSync(paths.socketPath, 0o600);
      } catch {
        // ignore
      }
      socketActive = true;
    } catch (err) {
      server = null;
      if (!enableFileIpc || (err?.code !== 'EPERM' && err?.code !== 'EACCES')) {
        throw err;
      }
      process.stderr.write(
        `[opl-agent-daemon] Unix socket unavailable (${err.code}); running in file-queue IPC mode.\n`,
      );
    }
  }

  const inflightFiles = new Set();
  let ipcWatcher = null;
  let ipcTimer = null;

  const scanFileQueue = () => {
    let entries;
    try {
      entries = fs.readdirSync(paths.ipcReqDir);
    } catch {
      return;
    }
    for (const entry of entries) {
      if (!entry.endsWith('.json') || inflightFiles.has(entry)) continue;
      inflightFiles.add(entry);
      const reqPath = path.join(paths.ipcReqDir, entry);
      const resPath = path.join(paths.ipcResDir, entry);
      void (async () => {
        try {
          const raw = fs.readFileSync(reqPath, 'utf8');
          try {
            fs.rmSync(reqPath, { force: true });
          } catch {
            // ignore
          }
          let req;
          try {
            req = JSON.parse(raw);
          } catch {
            atomicWriteJson(resPath, { id: null, ok: false, error: 'Invalid JSON' });
            return;
          }
          const resp = await handleRpc(req);
          atomicWriteJson(resPath, resp);
        } catch {
          // ignore race if file was already removed
        } finally {
          inflightFiles.delete(entry);
        }
      })();
    }
  };

  if (enableFileIpc) {
    try {
      ipcWatcher = fs.watch(paths.ipcReqDir, () => scanFileQueue());
      ipcWatcher.on('error', () => {
        // polling timer remains active as fallback
      });
    } catch {
      ipcWatcher = null;
    }
    ipcTimer = setInterval(scanFileQueue, ipcPollMs);
    if (socketActive) {
      ipcTimer.unref();
    }
    scanFileQueue();
  }

  const meta = {
    pid: process.pid,
    version: DAEMON_VERSION,
    started_at: startedAt,
    socket_path: socketActive ? paths.socketPath : null,
    ipc_dir: enableFileIpc ? paths.ipcDir : null,
    allowed_roots: process.env.OPL_DAEMON_ALLOWED_ROOTS || null,
  };
  atomicWriteJson(paths.metaPath, meta);

  let closed = false;
  async function stop() {
    if (closed) return;
    closed = true;
    if (ipcTimer) clearInterval(ipcTimer);
    if (ipcWatcher) {
      try {
        ipcWatcher.close();
      } catch {
        // ignore
      }
    }
    if (server) {
      await new Promise((resolve) => server.close(() => resolve()));
    }
    try {
      await jobManager.sharedCodexClient?.close?.();
    } catch {
      // ignore
    }
    for (const filePath of [paths.socketPath, paths.metaPath]) {
      try {
        fs.rmSync(filePath, { force: true });
      } catch {
        // ignore
      }
    }
  }

  return {
    meta,
    paths,
    token,
    jobManager,
    stop,
  };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const daemon = await startAgentDaemon();
  process.stderr.write(
    `[opl-agent-daemon] listening pid=${daemon.meta.pid} socket=${daemon.meta.socket_path || 'disabled'} ipc=${daemon.meta.ipc_dir || 'disabled'}\n`,
  );

  const shutdown = async (signal) => {
    process.stderr.write(`[opl-agent-daemon] received ${signal}, shutting down...\n`);
    await daemon.stop();
    process.exit(0);
  };
  process.once('SIGINT', () => void shutdown('SIGINT'));
  process.once('SIGTERM', () => void shutdown('SIGTERM'));
}
