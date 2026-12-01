import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync, spawn } from 'node:child_process';
import { resolveBackendCommand, resolveExecutable } from './backends.mjs';
import { CodexAppServerClient, formatThreadUri, normalizeThreadId } from './codex-app-server.mjs';

const STATE_ROOT = process.env.OPL_BRIDGE_STATE_DIR || '/tmp/opl-gemini-mac-bridge';
const JOBS_DIR = path.join(STATE_ROOT, 'jobs');
const TAIL_MAX_BYTES = 64 * 1024;
const DEFAULT_MAX_CONCURRENT = 32;
const DEFAULT_MAX_HISTORY = 200;
const DEFAULT_CODEX_IDLE_TIMEOUT_MS = 120_000;

function envPositiveInt(name, fallback) {
  const raw = Number(process.env[name]);
  return Number.isInteger(raw) && raw > 0 ? raw : fallback;
}

function ensureJobsDir() {
  fs.mkdirSync(JOBS_DIR, { recursive: true });
}

function isPidAlive(pid) {
  if (!Number.isInteger(pid) || pid <= 0) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch (err) {
    return err?.code === 'EPERM';
  }
}

function safeGitSummary(workdir) {
  try {
    const inside = execFileSync('/usr/bin/git', ['-C', workdir, 'rev-parse', '--is-inside-work-tree'], {
      encoding: 'utf8',
      timeout: 3000,
      stdio: ['ignore', 'pipe', 'ignore'],
    }).trim();
    if (inside !== 'true') return null;

    const status = execFileSync('/usr/bin/git', ['-C', workdir, 'status', '--short'], {
      encoding: 'utf8',
      timeout: 3000,
      stdio: ['ignore', 'pipe', 'ignore'],
    }).trim();

    const diffStat = execFileSync('/usr/bin/git', ['-C', workdir, 'diff', '--stat'], {
      encoding: 'utf8',
      timeout: 3000,
      stdio: ['ignore', 'pipe', 'ignore'],
    }).trim();

    return {
      status_short: status || '(clean)',
      diff_stat: diffStat || '(no unstaged diff)',
    };
  } catch {
    return null;
  }
}

export class JobManager {
  constructor() {
    ensureJobsDir();
    this.maxConcurrent = envPositiveInt('OPL_BRIDGE_MAX_CONCURRENT', DEFAULT_MAX_CONCURRENT);
    this.maxHistory = envPositiveInt('OPL_BRIDGE_MAX_HISTORY', DEFAULT_MAX_HISTORY);
    this.codexIdleTimeoutMs = envPositiveInt(
      'OPL_CODEX_IDLE_TIMEOUT_MS',
      DEFAULT_CODEX_IDLE_TIMEOUT_MS,
    );
    this.jobs = new Map();
    this.children = new Map();
    this.appServerRunners = new Map();
    this.timers = new Map();
    this.sharedCodexClient = null;
    this._loadPersistedJobs();
    this._pruneHistory();
  }

  _loadPersistedJobs() {
    let files = [];
    try {
      files = fs.readdirSync(JOBS_DIR).filter((name) => name.endsWith('.json'));
    } catch {
      return;
    }
    for (const file of files) {
      try {
        const raw = fs.readFileSync(path.join(JOBS_DIR, file), 'utf8');
        const job = JSON.parse(raw);
        if (!job?.id) continue;
        if (job.status === 'running' && !isPidAlive(job.pid)) {
          job.status = 'interrupted';
          job.finished_at = job.finished_at || new Date().toISOString();
          job.error = job.error || 'Process exited while MCP server was offline.';
          this._persistMeta(job);
        }
        this.jobs.set(job.id, job);
      } catch {
        // ignore malformed metadata files
      }
    }
  }

  _pruneHistory() {
    const finished = [...this.jobs.values()]
      .filter((j) => j.status !== 'running')
      .sort((a, b) => (a.started_at < b.started_at ? 1 : -1));

    if (finished.length <= this.maxHistory) return;
    const stale = finished.slice(this.maxHistory);
    for (const job of stale) {
      this.jobs.delete(job.id);
      for (const filePath of [job.meta_path, job.log_path]) {
        if (!filePath) continue;
        try {
          fs.rmSync(filePath, { force: true });
        } catch {
          // ignore cleanup failure
        }
      }
    }
  }

  _runningCount() {
    let count = 0;
    for (const job of this.jobs.values()) {
      if (job.status === 'running') count += 1;
    }
    return count;
  }

  _getChildEnv() {
    return {
      ...process.env,
      PATH: `/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:${process.env.PATH || ''}`,
    };
  }

  _getSharedCodexClient(childEnv) {
    if (this.sharedCodexClient) return this.sharedCodexClient;
    const binary = resolveExecutable('CODEX_BIN', 'codex');
    if (!binary) {
      throw new Error(
        'Backend "codex" binary ("codex") was not found. Install it or set CODEX_BIN to its absolute path.',
      );
    }
    const appServerArgs = process.env.CODEX_APP_SERVER_ARGS
      ? process.env.CODEX_APP_SERVER_ARGS.split(' ').filter(Boolean)
      : ['app-server'];

    this.sharedCodexClient = new CodexAppServerClient({
      binary,
      args: appServerArgs,
      cwd: process.env.OPL_USER_HOME || os.homedir() || '/tmp',
      env: childEnv || this._getChildEnv(),
      idleTimeoutMs: this.codexIdleTimeoutMs,
    });
    return this.sharedCodexClient;
  }

  async listCodexThreads(options = {}) {
    const client = this._getSharedCodexClient();
    const result = await client.listThreads(options);
    const activeByThread = new Map();
    for (const job of this.jobs.values()) {
      if (job.status === 'running' && job.thread_id) {
        activeByThread.set(job.thread_id, job.id);
      }
    }
    return {
      ...result,
      threads: result.threads.map((t) => ({
        ...t,
        active_bridge_job_id: activeByThread.get(t.thread_id) ?? null,
      })),
    };
  }

  async readCodexThread(threadId, options = {}) {
    const client = this._getSharedCodexClient();
    const result = await client.readThread(threadId, options);
    const normalized = result.thread?.thread_id || normalizeThreadId(threadId);
    const trackedJobs = [...this.jobs.values()]
      .filter((j) => j.thread_id === normalized)
      .sort((a, b) => (a.started_at < b.started_at ? 1 : -1))
      .slice(0, 10)
      .map((j) => this._publicView(j));
    return {
      ...result,
      tracked_jobs: trackedJobs,
    };
  }

  async steerCodexThread(threadId, { prompt, expectedTurnId } = {}) {
    const client = this._getSharedCodexClient();
    const normalized = normalizeThreadId(threadId);
    let resolvedTurnId = expectedTurnId || null;
    if (!resolvedTurnId && normalized) {
      const runningJob = [...this.jobs.values()].find(
        (j) => j.status === 'running' && j.thread_id === normalized && j.turn_id,
      );
      if (runningJob) resolvedTurnId = runningJob.turn_id;
    }
    return client.steerThread(threadId, { prompt, expectedTurnId: resolvedTurnId });
  }

  async interruptCodexThread(threadId, { turnId } = {}) {
    const client = this._getSharedCodexClient();
    const normalized = normalizeThreadId(threadId);
    const runningJob = normalized
      ? [...this.jobs.values()].find((j) => j.status === 'running' && j.thread_id === normalized)
      : null;
    const resolvedTurnId = turnId || runningJob?.turn_id || null;
    const result = await client.interruptThread(threadId, { turnId: resolvedTurnId });
    if (runningJob && runningJob.status === 'running') {
      runningJob.status = 'cancelled';
      runningJob.finished_at = new Date().toISOString();
      this._clearTimer(runningJob.id);
      this._persistMeta(runningJob);
    }
    return {
      ...result,
      cancelled_bridge_job_id: runningJob?.id ?? null,
    };
  }

  async manageCodexThread(action, threadId, options = {}) {
    const client = this._getSharedCodexClient();
    return client.manageThread(action, threadId, options);
  }

  startJob({
    backend,
    workdir,
    prompt,
    sandbox,
    model,
    reasoningEffort,
    threadId,
    profile,
    extraArgs,
    timeoutSec = 900,
  }) {
    if (!workdir || !path.isAbsolute(workdir)) {
      throw new Error('workdir must be an absolute path.');
    }
    if (!fs.existsSync(workdir) || !fs.statSync(workdir).isDirectory()) {
      throw new Error(`workdir does not exist or is not a directory: ${workdir}`);
    }
    if (!prompt || typeof prompt !== 'string' || !prompt.trim()) {
      throw new Error('prompt must be a non-empty string.');
    }

    const activeNow = this._runningCount();
    if (activeNow >= this.maxConcurrent) {
      throw new Error(
        `Concurrent job limit reached (${activeNow}/${this.maxConcurrent}). Wait for a job to finish or raise OPL_BRIDGE_MAX_CONCURRENT.`,
      );
    }

    const useCodexAppServer = backend === 'codex' && process.env.OPL_CODEX_MODE !== 'exec';
    const id = `job_${Date.now().toString(36)}_${crypto.randomBytes(3).toString('hex')}`;
    const logPath = path.join(JOBS_DIR, `${id}.log`);
    const metaPath = path.join(JOBS_DIR, `${id}.json`);
    const normalizedThreadId = normalizeThreadId(threadId);

    const job = {
      id,
      backend,
      transport: useCodexAppServer ? 'codex_app_server' : 'cli_subprocess',
      workdir,
      prompt_preview: prompt.slice(0, 160),
      sandbox: sandbox || (backend === 'codex' ? 'workspace-write' : null),
      model: model || null,
      reasoning_effort: reasoningEffort || null,
      profile: profile || (backend === 'dsh' ? process.env.OPL_DSH_AGENT_PROFILE || 'headless' : null),
      thread_id: normalizedThreadId,
      thread_uri: formatThreadUri(normalizedThreadId),
      turn_id: null,
      status: 'running',
      pid: null,
      exit_code: null,
      signal: null,
      started_at: new Date().toISOString(),
      finished_at: null,
      log_path: logPath,
      meta_path: metaPath,
      git_summary: null,
      error: null,
    };

    const childEnv = {
      ...process.env,
      PATH: `/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:${process.env.PATH || ''}`,
    };
    const effectiveTimeoutMs = Math.max(5, Math.min(Number(timeoutSec) || 900, 3600)) * 1000;

    if (useCodexAppServer) {
      return this._startCodexAppServerJob({
        job,
        prompt,
        childEnv,
        effectiveTimeoutMs,
      });
    }

    const cmd = resolveBackendCommand(backend, {
      workdir,
      prompt,
      sandbox,
      model,
      reasoningEffort,
      profile,
      extraArgs,
    });

    const logStream = fs.createWriteStream(logPath, { flags: 'a' });
    const child = spawn(cmd.binary, cmd.args, {
      cwd: cmd.cwd,
      env: { ...childEnv, ...(cmd.env || {}) },
      shell: false,
      stdio: [typeof cmd.stdin === 'string' ? 'pipe' : 'ignore', 'pipe', 'pipe'],
    });

    job.pid = child.pid ?? null;
    this.jobs.set(id, job);
    this.children.set(id, child);
    this._persistMeta(job);

    child.stdout.on('data', (chunk) => logStream.write(chunk));
    child.stderr.on('data', (chunk) => logStream.write(chunk));
    if (typeof cmd.stdin === 'string') {
      child.stdin.end(cmd.stdin);
    }

    const timer = setTimeout(() => {
      if (job.status === 'running') {
        job.status = 'timed_out';
        job.error = `Exceeded timeout of ${effectiveTimeoutMs / 1000}s`;
        this._terminateChild(id, child);
      }
    }, effectiveTimeoutMs);
    this.timers.set(id, timer);

    child.on('error', (err) => {
      this._clearTimer(id);
      job.status = 'failed';
      job.error = err.message;
      job.finished_at = new Date().toISOString();
      logStream.write(`\n[opl-bridge error] ${err.message}\n`);
      logStream.end();
      this.children.delete(id);
      this._persistMeta(job);
      this._pruneHistory();
    });

    child.on('close', (code, signal) => {
      this._clearTimer(id);
      job.exit_code = code;
      job.signal = signal;
      job.finished_at = new Date().toISOString();
      if (job.status === 'running') {
        job.status = code === 0 ? 'completed' : 'failed';
      }
      job.git_summary = safeGitSummary(job.workdir);
      logStream.end();
      this.children.delete(id);
      this._persistMeta(job);
      this._pruneHistory();
    });

    return this._publicView(job);
  }

  _startCodexAppServerJob({ job, prompt, childEnv, effectiveTimeoutMs }) {
    const client = this._getSharedCodexClient(childEnv);
    const logStream = fs.createWriteStream(job.log_path, { flags: 'a' });

    const runnerState = { client, interrupt: null };
    this.jobs.set(job.id, job);
    this.appServerRunners.set(job.id, runnerState);
    this._persistMeta(job);

    const timer = setTimeout(() => {
      if (job.status === 'running') {
        job.status = 'timed_out';
        job.error = `Exceeded timeout of ${effectiveTimeoutMs / 1000}s`;
        void this._interruptAppServerRunner(job.id);
      }
    }, effectiveTimeoutMs);
    this.timers.set(job.id, timer);

    void (async () => {
      try {
        const run = await client.runTurn({
          workdir: job.workdir,
          prompt,
          threadId: job.thread_id,
          model: job.model || undefined,
          reasoningEffort: job.reasoning_effort || undefined,
          sandbox: job.sandbox || 'workspace-write',
          onLog: (chunk) => logStream.write(chunk),
          onThreadBound: ({ threadId, threadUri, turnId }) => {
            if (client.process?.pid) job.pid = client.process.pid;
            if (threadId) job.thread_id = threadId;
            if (threadUri) job.thread_uri = threadUri;
            if (turnId) job.turn_id = turnId;
            this._persistMeta(job);
          },
        });
        runnerState.interrupt = run.interrupt;
        if (client.process?.pid) job.pid = client.process.pid;
        this._persistMeta(job);

        const completed = await run.completion;
        if (completed.threadId) job.thread_id = completed.threadId;
        if (completed.threadUri) job.thread_uri = completed.threadUri;
        if (completed.turnId) job.turn_id = completed.turnId;
        if (job.status === 'running') {
          job.status = completed.status === 'interrupted' ? 'cancelled' : 'completed';
          job.exit_code = 0;
        }
        job.finished_at = new Date().toISOString();
        this._persistMeta(job);
      } catch (err) {
        if (job.status === 'running') {
          job.status = 'failed';
          job.exit_code = 1;
          job.error = err?.message || String(err);
        }
        job.finished_at = new Date().toISOString();
        logStream.write(`\n[opl-bridge error] ${err?.message || String(err)}\n`);
        this._persistMeta(job);
      } finally {
        this._clearTimer(job.id);
        job.finished_at = job.finished_at || new Date().toISOString();
        job.git_summary = safeGitSummary(job.workdir);
        this.appServerRunners.delete(job.id);
        logStream.end();
        this._persistMeta(job);
        this._pruneHistory();
      }
    })();

    return this._publicView(job);
  }

  getJobStatus(jobId, tailLines = 30) {
    const job = this.jobs.get(jobId);
    if (!job) {
      throw new Error(`Job not found: ${jobId}`);
    }
    return {
      ...this._publicView(job),
      output_tail: this._readTail(job.log_path, tailLines),
    };
  }

  getJobOutput(jobId, { tailLines = 200, includeGitDiff = false } = {}) {
    const job = this.jobs.get(jobId);
    if (!job) {
      throw new Error(`Job not found: ${jobId}`);
    }
    const result = {
      id: job.id,
      status: job.status,
      thread_id: job.thread_id || null,
      thread_uri: job.thread_uri || null,
      turn_id: job.turn_id || null,
      log_path: job.log_path,
      output: this._readTail(job.log_path, tailLines),
    };
    if (includeGitDiff) {
      result.git_summary = job.git_summary || safeGitSummary(job.workdir);
    }
    return result;
  }

  listJobs(limit = 20) {
    return [...this.jobs.values()]
      .sort((a, b) => (a.started_at < b.started_at ? 1 : -1))
      .slice(0, limit)
      .map((j) => this._publicView(j));
  }

  cancelJob(jobId) {
    const job = this.jobs.get(jobId);
    if (!job) {
      throw new Error(`Job not found: ${jobId}`);
    }
    if (job.status !== 'running') {
      return { ...this._publicView(job), note: `Job already in state "${job.status}".` };
    }
    job.status = 'cancelled';
    job.finished_at = new Date().toISOString();
    this._clearTimer(jobId);
    if (this.appServerRunners.has(jobId)) {
      void this._interruptAppServerRunner(jobId);
    } else {
      const child = this.children.get(jobId);
      if (child) {
        this._terminateChild(jobId, child);
      }
    }
    this._persistMeta(job);
    return this._publicView(job);
  }

  async _interruptAppServerRunner(jobId) {
    const runner = this.appServerRunners.get(jobId);
    if (!runner) return;
    try {
      await runner.interrupt?.();
    } catch {
      // ignore
    }
  }

  _terminateChild(jobId, child) {
    try {
      child.kill('SIGTERM');
    } catch {
      return;
    }
    const killTimer = setTimeout(() => {
      if (this.children.has(jobId)) {
        try {
          child.kill('SIGKILL');
        } catch {
          // ignore
        }
      }
    }, 3000);
    killTimer.unref();
  }

  _clearTimer(jobId) {
    const t = this.timers.get(jobId);
    if (t) {
      clearTimeout(t);
      this.timers.delete(jobId);
    }
  }

  _readTail(logPath, maxLines, maxBytes = TAIL_MAX_BYTES) {
    let fd = null;
    try {
      fd = fs.openSync(logPath, 'r');
      const { size } = fs.fstatSync(fd);
      if (size === 0) return '';
      const readLen = Math.min(size, maxBytes);
      const start = Math.max(0, size - readLen);
      const buf = Buffer.allocUnsafe(readLen);
      fs.readSync(fd, buf, 0, readLen, start);
      const content = buf.toString('utf8');
      const lines = content.split('\n');
      const clamped = Math.max(1, Math.min(Number(maxLines) || 50, 1000));
      return lines.slice(-clamped).join('\n').trim();
    } catch {
      return '';
    } finally {
      if (fd !== null) {
        try {
          fs.closeSync(fd);
        } catch {
          // ignore
        }
      }
    }
  }

  _persistMeta(job) {
    try {
      fs.writeFileSync(job.meta_path, JSON.stringify(job, null, 2), 'utf8');
    } catch {
      // ignore disk write issues
    }
  }

  _publicView(job) {
    const endMs = job.finished_at ? Date.parse(job.finished_at) : Date.now();
    const elapsedSec = Math.max(0, Math.round((endMs - Date.parse(job.started_at)) / 1000));
    return {
      id: job.id,
      backend: job.backend,
      transport: job.transport || 'cli_subprocess',
      status: job.status,
      workdir: job.workdir,
      sandbox: job.sandbox,
      model: job.model,
      reasoning_effort: job.reasoning_effort || null,
      thread_id: job.thread_id || null,
      thread_uri: job.thread_uri || null,
      turn_id: job.turn_id || null,
      pid: job.pid,
      exit_code: job.exit_code,
      elapsed_sec: elapsedSec,
      started_at: job.started_at,
      finished_at: job.finished_at,
      git_summary: job.git_summary,
      error: job.error,
    };
  }
}
