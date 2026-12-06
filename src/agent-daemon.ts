import crypto from 'node:crypto';
import fs from 'node:fs';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { DesktopBridgeManager } from './desktop-daemon-bridge.ts';
import { JobManager } from './job-store.ts';
import { executeRunnerTool } from './runner-core.ts';
import {
  executeRemoteComputeTool,
  probeFleetNodesForBridge,
  reapInflightRemoteJobsOnce,
  refreshFuelQuotaCacheOnce,
} from './remote-compute.ts';
import type { RunnerToolArgs } from './runner-core.ts';

const DAEMON_VERSION = '0.3.5';
const MAX_RPC_LINE_BYTES = 32 * 1024 * 1024;
export const DEFAULT_BRIDGE_STATE_DIR = '/tmp/opl-gemini-companion';
const DEFAULT_STATE_KEEPALIVE_MS = 60_000;

export interface DaemonPaths {
  stateRoot: string;
  socketPath: string;
  tokenPath: string;
  metaPath: string;
  ipcDir: string;
  ipcReqDir: string;
  ipcResDir: string;
  persistentStateDir: string | null;
  persistentTokenPath: string | null;
  persistentMetaPath: string | null;
}

export interface DaemonMeta {
  pid: number;
  version: string;
  started_at: string;
  socket_path: string | null;
  ipc_dir: string | null;
  allowed_roots: string | null;
}

export interface DaemonRpcRequest {
  id?: string | number | null;
  token?: string;
  action?: string;
  name?: string;
  args?: RunnerToolArgs;
  session_id?: string;
  message?: Record<string, unknown>;
  timeout_ms?: number;
}

export interface DaemonRpcResponse {
  id: string | number | null;
  ok: boolean;
  result?: unknown;
  error?: string;
}

export interface StartDaemonOptions {
  stateRoot?: string;
  persistentStateDir?: string | null;
  enableUnixSocket?: boolean;
  enableFileIpc?: boolean;
  ipcPollMs?: number;
  stateKeepaliveMs?: number;
}

export interface RunningDaemon {
  meta: DaemonMeta;
  paths: DaemonPaths;
  token: string;
  jobManager: JobManager;
  refreshStateFiles: () => void;
  stop: () => Promise<void>;
}

export function resolvePersistentHostStateDir(
  stateRoot: string = process.env.OPL_BRIDGE_STATE_DIR || DEFAULT_BRIDGE_STATE_DIR,
  overrideDir?: string | null,
): string | null {
  if (overrideDir !== undefined) {
    return overrideDir && overrideDir !== 'off' ? overrideDir : null;
  }
  const explicit = (process.env.OPL_PERSISTENT_HOST_STATE_DIR || '').trim();
  if (explicit) {
    return explicit === 'off' ? null : explicit;
  }
  if (path.resolve(stateRoot) !== path.resolve(DEFAULT_BRIDGE_STATE_DIR)) {
    return null;
  }
  const home = (process.env.OPL_USER_HOME || process.env.HOME || os.homedir() || '').trim();
  if (!home || home === '/tmp' || home.startsWith('/tmp/') || home.startsWith('/private/tmp/')) {
    return null;
  }
  return path.join(home, '.local', 'state', 'opl-fleet', 'host');
}

export function getDaemonPaths(
  stateRoot: string = process.env.OPL_BRIDGE_STATE_DIR || DEFAULT_BRIDGE_STATE_DIR,
  persistentOverride?: string | null,
): DaemonPaths {
  const ipcDir = path.join(stateRoot, 'ipc');
  const persistentStateDir = resolvePersistentHostStateDir(stateRoot, persistentOverride);
  return {
    stateRoot,
    socketPath: process.env.OPL_DAEMON_SOCKET || path.join(stateRoot, 'daemon.sock'),
    tokenPath: path.join(stateRoot, 'daemon.token'),
    metaPath: path.join(stateRoot, 'daemon.json'),
    ipcDir,
    ipcReqDir: path.join(ipcDir, 'req'),
    ipcResDir: path.join(ipcDir, 'res'),
    persistentStateDir,
    persistentTokenPath: persistentStateDir ? path.join(persistentStateDir, 'daemon.token') : null,
    persistentMetaPath: persistentStateDir ? path.join(persistentStateDir, 'daemon.json') : null,
  };
}

function atomicWriteText(targetPath: string, content: string): void {
  const tmpPath = `${targetPath}.tmp.${process.pid}.${crypto.randomBytes(4).toString('hex')}`;
  fs.writeFileSync(tmpPath, content, { mode: 0o600 });
  try {
    fs.chmodSync(tmpPath, 0o600);
  } catch {
    // ignore
  }
  fs.renameSync(tmpPath, targetPath);
}

function readValidToken(filePath: string | null): string | null {
  if (!filePath) return null;
  try {
    const raw = fs.readFileSync(filePath, 'utf8').trim();
    return raw.length >= 32 ? raw : null;
  } catch {
    return null;
  }
}

function ensureToken(paths: DaemonPaths): string {
  const token =
    readValidToken(paths.persistentTokenPath) ??
    readValidToken(paths.tokenPath) ??
    crypto.randomBytes(32).toString('hex');
  atomicWriteText(paths.tokenPath, `${token}\n`);
  if (paths.persistentStateDir && paths.persistentTokenPath) {
    try {
      fs.mkdirSync(paths.persistentStateDir, { recursive: true, mode: 0o700 });
      assertSafeOwnedDirectory(paths.persistentStateDir);
      try {
        fs.chmodSync(paths.persistentStateDir, 0o700);
      } catch {
        // ignore
      }
      atomicWriteText(paths.persistentTokenPath, `${token}\n`);
    } catch {
      // keep /tmp mirror active even if persistent home dir is read-only in a restricted environment
    }
  }
  return token;
}

function safeTokenEqual(provided: unknown, expected: string): boolean {
  if (typeof provided !== 'string' || typeof expected !== 'string') return false;
  const a = Buffer.from(provided);
  const b = Buffer.from(expected);
  if (a.length !== b.length) return false;
  return crypto.timingSafeEqual(a, b);
}

function atomicWriteJson(targetPath: string, data: unknown): void {
  const tmpPath = `${targetPath}.tmp.${process.pid}.${crypto.randomBytes(4).toString('hex')}`;
  fs.writeFileSync(tmpPath, JSON.stringify(data), { mode: 0o600 });
  fs.renameSync(tmpPath, targetPath);
}

const IPC_STALE_FILE_TTL_MS = 10 * 60 * 1000;

function assertSafeOwnedDirectory(dirPath: string): void {
  const stat = fs.lstatSync(dirPath);
  if (stat.isSymbolicLink() || !stat.isDirectory()) {
    throw new Error(`Unsafe daemon state directory (must be a real directory): ${dirPath}`);
  }
  if (typeof process.getuid === 'function' && stat.uid !== process.getuid()) {
    throw new Error(`Unsafe daemon state directory owner (uid ${stat.uid} !== ${process.getuid()}): ${dirPath}`);
  }
}

function sweepStaleIpcFiles(dirPath: string, maxAgeMs = IPC_STALE_FILE_TTL_MS): void {
  const now = Date.now();
  let entries: string[];
  try {
    entries = fs.readdirSync(dirPath);
  } catch {
    return;
  }
  for (const name of entries) {
    if (!name.endsWith('.json') && !name.includes('.tmp')) continue;
    const fullPath = path.join(dirPath, name);
    try {
      const st = fs.lstatSync(fullPath);
      if (now - st.mtimeMs >= maxAgeMs) {
        fs.rmSync(fullPath, { force: true });
      }
    } catch {
      // ignore concurrent unlink
    }
  }
}

export async function startAgentDaemon({
  stateRoot = process.env.OPL_BRIDGE_STATE_DIR || DEFAULT_BRIDGE_STATE_DIR,
  persistentStateDir,
  enableUnixSocket = process.env.OPL_DAEMON_DISABLE_UNIX_SOCKET !== '1',
  enableFileIpc = process.env.OPL_DAEMON_DISABLE_FILE_IPC !== '1',
  ipcPollMs = 40,
  stateKeepaliveMs = DEFAULT_STATE_KEEPALIVE_MS,
}: StartDaemonOptions = {}): Promise<RunningDaemon> {
  const paths = getDaemonPaths(stateRoot, persistentStateDir);
  fs.mkdirSync(paths.stateRoot, { recursive: true, mode: 0o700 });
  assertSafeOwnedDirectory(paths.stateRoot);
  fs.mkdirSync(paths.ipcReqDir, { recursive: true, mode: 0o700 });
  fs.mkdirSync(paths.ipcResDir, { recursive: true, mode: 0o700 });
  for (const dirPath of [paths.stateRoot, paths.ipcDir, paths.ipcReqDir, paths.ipcResDir]) {
    assertSafeOwnedDirectory(dirPath);
    try {
      fs.chmodSync(dirPath, 0o700);
    } catch {
      // ignore
    }
    assertSafeOwnedDirectory(dirPath);
  }
  sweepStaleIpcFiles(paths.ipcReqDir);
  sweepStaleIpcFiles(paths.ipcResDir);

  const token = ensureToken(paths);
  const jobManager = new JobManager(stateRoot);
  const desktopBridge = new DesktopBridgeManager();
  const startedAt = new Date().toISOString();

  async function handleRpc(req: DaemonRpcRequest): Promise<DaemonRpcResponse> {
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
          desktop_bridge: true,
          desktop: desktopBridge.getStatus(),
          codex: jobManager.sharedCodexClient?.getStats?.() ?? null,
        },
      };
    }
    if (req.action === 'desktop_rpc') {
      try {
        const result = await desktopBridge.sendRpc(
          String(req.session_id || ''),
          (req.message || {}) as Record<string, unknown>,
          typeof req.timeout_ms === 'number' ? req.timeout_ms : undefined,
        );
        return { id: req.id ?? null, ok: true, result };
      } catch (err) {
        const message = err instanceof Error ? err.message : String(err);
        return { id: req.id ?? null, ok: false, error: message };
      }
    }
    if (req.action === 'desktop_notify') {
      try {
        const result = desktopBridge.sendNotification(
          String(req.session_id || ''),
          (req.message || {}) as Record<string, unknown>,
        );
        return { id: req.id ?? null, ok: true, result };
      } catch (err) {
        const message = err instanceof Error ? err.message : String(err);
        return { id: req.id ?? null, ok: false, error: message };
      }
    }
    if (req.action === 'desktop_close') {
      try {
        const result = desktopBridge.closeSession(String(req.session_id || ''));
        return { id: req.id ?? null, ok: true, result };
      } catch (err) {
        const message = err instanceof Error ? err.message : String(err);
        return { id: req.id ?? null, ok: false, error: message };
      }
    }
    if (req.action === 'tool' || req.action === 'remote_tool') {
      try {
        const result = req.action === 'remote_tool'
          ? await executeRemoteComputeTool(String(req.name || ''), req.args || {})
          : await executeRunnerTool(jobManager, String(req.name || ''), req.args || {});
        if (req.action === 'remote_tool' && (req.name === 'remote_host_power' || req.name === 'remote_job_start' || req.name === 'remote_repo_run')) {
          void probeFleetNodesForBridge(paths.stateRoot).catch(() => {});
        }
        return { id: req.id ?? null, ok: true, result };
      } catch (err) {
        const message = err instanceof Error ? err.message : String(err);
        return { id: req.id ?? null, ok: false, error: message };
      }
    }
    return { id: req.id ?? null, ok: false, error: `Unknown daemon action: ${req.action}` };
  }

  let server: net.Server | null = null;
  let socketActive = false;
  if (enableUnixSocket) {
    try {
      fs.rmSync(paths.socketPath, { force: true });
    } catch {
      // ignore
    }
    const unixServer = net.createServer((conn) => {
      conn.setEncoding('utf8');
      conn.on('error', () => {
        // ignore broken client connections
      });
      let buf = '';
      conn.on('data', (chunk: string) => {
        buf += chunk;
        if (Buffer.byteLength(buf, 'utf8') > MAX_RPC_LINE_BYTES) {
          if (!conn.destroyed && conn.writable) {
            conn.end(
              `${JSON.stringify({ id: null, ok: false, error: 'Request payload too large' })}\n`,
            );
          } else {
            conn.destroy();
          }
          buf = '';
          return;
        }
        let idx: number;
        while ((idx = buf.indexOf('\n')) !== -1) {
          const line = buf.slice(0, idx).trim();
          buf = buf.slice(idx + 1);
          if (!line) continue;
          void (async () => {
            let req: DaemonRpcRequest;
            try {
              req = JSON.parse(line) as DaemonRpcRequest;
            } catch {
              if (!conn.destroyed && conn.writable) {
                conn.write(`${JSON.stringify({ id: null, ok: false, error: 'Invalid JSON' })}\n`);
              }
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
    server = unixServer;

    try {
      await new Promise<void>((resolve, reject) => {
        unixServer.once('error', reject);
        unixServer.listen(paths.socketPath, () => {
          unixServer.off('error', reject);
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
      const errCode = (err as NodeJS.ErrnoException)?.code;
      if (!enableFileIpc || (errCode !== 'EPERM' && errCode !== 'EACCES')) {
        throw err;
      }
      process.stderr.write(
        `[opl-agent-daemon] Unix socket unavailable (${errCode}); running in file-queue IPC mode.\n`,
      );
    }
  }

  const inflightFiles = new Set<string>();
  let ipcWatcher: fs.FSWatcher | null = null;
  let ipcTimer: ReturnType<typeof setInterval> | null = null;

  const scanFileQueue = () => {
    let entries: string[];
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
          let req: DaemonRpcRequest;
          try {
            req = JSON.parse(raw) as DaemonRpcRequest;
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

  let ipcGcTimer: ReturnType<typeof setInterval> | null = null;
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
    ipcGcTimer = setInterval(() => {
      sweepStaleIpcFiles(paths.ipcReqDir);
      sweepStaleIpcFiles(paths.ipcResDir);
    }, 120_000);
    ipcGcTimer.unref();
    scanFileQueue();
  }

  const meta: DaemonMeta = {
    pid: process.pid,
    version: DAEMON_VERSION,
    started_at: startedAt,
    socket_path: socketActive ? paths.socketPath : null,
    ipc_dir: enableFileIpc ? paths.ipcDir : null,
    allowed_roots: process.env.OPL_DAEMON_ALLOWED_ROOTS || null,
  };

  let closed = false;
  function refreshStateFiles(): void {
    if (closed) return;
    const now = new Date();
    try {
      fs.mkdirSync(paths.stateRoot, { recursive: true, mode: 0o700 });
      fs.mkdirSync(paths.ipcReqDir, { recursive: true, mode: 0o700 });
      fs.mkdirSync(paths.ipcResDir, { recursive: true, mode: 0o700 });
      for (const dirPath of [paths.stateRoot, paths.ipcDir, paths.ipcReqDir, paths.ipcResDir]) {
        assertSafeOwnedDirectory(dirPath);
        try {
          fs.chmodSync(dirPath, 0o700);
        } catch {
          // ignore
        }
      }
      if (readValidToken(paths.tokenPath) !== token) {
        atomicWriteText(paths.tokenPath, `${token}\n`);
      }
      if (!fs.existsSync(paths.metaPath)) {
        atomicWriteJson(paths.metaPath, meta);
      }
      if (paths.persistentStateDir && paths.persistentTokenPath && paths.persistentMetaPath) {
        fs.mkdirSync(paths.persistentStateDir, { recursive: true, mode: 0o700 });
        assertSafeOwnedDirectory(paths.persistentStateDir);
        try {
          fs.chmodSync(paths.persistentStateDir, 0o700);
        } catch {
          // ignore
        }
        if (readValidToken(paths.persistentTokenPath) !== token) {
          atomicWriteText(paths.persistentTokenPath, `${token}\n`);
        }
        if (!fs.existsSync(paths.persistentMetaPath)) {
          atomicWriteJson(paths.persistentMetaPath, meta);
        }
      }
    } catch {
      // ignore transient filesystem errors during background keepalive
    }
    for (const target of [
      paths.stateRoot,
      paths.ipcDir,
      paths.ipcReqDir,
      paths.ipcResDir,
      paths.tokenPath,
      paths.metaPath,
      paths.persistentStateDir,
      paths.persistentTokenPath,
      paths.persistentMetaPath,
    ]) {
      if (!target) continue;
      try {
        fs.utimesSync(target, now, now);
      } catch {
        // ignore
      }
    }
  }

  atomicWriteJson(paths.metaPath, meta);
  if (paths.persistentStateDir && paths.persistentMetaPath) {
    try {
      fs.mkdirSync(paths.persistentStateDir, { recursive: true, mode: 0o700 });
      assertSafeOwnedDirectory(paths.persistentStateDir);
      atomicWriteJson(paths.persistentMetaPath, meta);
    } catch {
      // ignore
    }
  }
  refreshStateFiles();

  let stateKeepaliveTimer: ReturnType<typeof setInterval> | null = null;
  if (stateKeepaliveMs > 0) {
    stateKeepaliveTimer = setInterval(refreshStateFiles, stateKeepaliveMs);
    stateKeepaliveTimer.unref();
  }

  let fleetProbeTimer: ReturnType<typeof setInterval> | null = null;
  let fuelCacheTimer: ReturnType<typeof setInterval> | null = null;
  let remoteReaperTimer: ReturnType<typeof setInterval> | null = null;
  if (process.env.OPL_DISABLE_FLEET_BACKGROUND_PROBE !== '1') {
    void probeFleetNodesForBridge(paths.stateRoot).catch(() => {});
    void refreshFuelQuotaCacheOnce().catch(() => {});
    fleetProbeTimer = setInterval(() => {
      void probeFleetNodesForBridge(paths.stateRoot).catch(() => {});
    }, 45_000);
    fleetProbeTimer.unref();
    fuelCacheTimer = setInterval(() => {
      void refreshFuelQuotaCacheOnce().catch(() => {});
    }, 180_000);
    fuelCacheTimer.unref();
  }
  if (process.env.OPL_DISABLE_REMOTE_JOB_REAPER !== '1') {
    remoteReaperTimer = setInterval(() => {
      void reapInflightRemoteJobsOnce(paths.stateRoot).catch(() => {});
    }, 15_000);
    remoteReaperTimer.unref();
  }

  async function stop(): Promise<void> {
    if (closed) return;
    closed = true;
    if (stateKeepaliveTimer) clearInterval(stateKeepaliveTimer);
    if (ipcTimer) clearInterval(ipcTimer);
    if (ipcGcTimer) clearInterval(ipcGcTimer);
    if (fleetProbeTimer) clearInterval(fleetProbeTimer);
    if (fuelCacheTimer) clearInterval(fuelCacheTimer);
    if (remoteReaperTimer) clearInterval(remoteReaperTimer);
    if (ipcWatcher) {
      try {
        ipcWatcher.close();
      } catch {
        // ignore
      }
    }
    if (server) {
      const closingServer = server;
      await new Promise<void>((resolve) => closingServer.close(() => resolve()));
    }
    try {
      await desktopBridge.shutdown();
    } catch {
      // ignore
    }
    try {
      await jobManager.shutdown();
    } catch {
      // ignore
    }
    for (const filePath of [paths.socketPath, paths.metaPath, paths.persistentMetaPath]) {
      if (!filePath) continue;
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
    refreshStateFiles,
    stop,
  };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const daemon = await startAgentDaemon();
  process.stderr.write(
    `[opl-agent-daemon] listening pid=${daemon.meta.pid} socket=${daemon.meta.socket_path || 'disabled'} ipc=${daemon.meta.ipc_dir || 'disabled'}\n`,
  );

  const shutdown = async (signal: string) => {
    process.stderr.write(`[opl-agent-daemon] received ${signal}, shutting down...\n`);
    await daemon.stop();
    process.exit(0);
  };
  process.once('SIGINT', () => void shutdown('SIGINT'));
  process.once('SIGTERM', () => void shutdown('SIGTERM'));
}
