import { spawn } from 'node:child_process';

const THREAD_URI_PREFIX = 'codex://threads/';

export function normalizeThreadId(input) {
  if (!input || typeof input !== 'string') return null;
  const trimmed = input.trim();
  if (!trimmed) return null;
  if (trimmed.startsWith(THREAD_URI_PREFIX)) {
    const rest = trimmed.slice(THREAD_URI_PREFIX.length).trim();
    return rest || null;
  }
  return trimmed;
}

export function formatThreadUri(threadId) {
  const normalized = normalizeThreadId(threadId);
  return normalized ? `${THREAD_URI_PREFIX}${normalized}` : null;
}

function mapApprovalPolicy(sandbox) {
  if (sandbox === 'danger-full-access') return 'never';
  return 'on-request';
}

function mapSandboxPolicy(sandbox, cwd) {
  if (sandbox === 'read-only') {
    return { type: 'readOnly' };
  }
  if (sandbox === 'danger-full-access') {
    return { type: 'dangerFullAccess' };
  }
  return {
    type: 'workspaceWrite',
    writableRoots: [cwd],
    networkAccess: true,
  };
}

function truncateText(text, maxChars = 2000) {
  if (typeof text !== 'string') return '';
  const limit = Math.max(100, Number(maxChars) || 2000);
  if (text.length <= limit) return text;
  return `${text.slice(0, limit)}… [truncated ${text.length - limit} chars]`;
}

function formatUnixSec(ts) {
  if (!Number.isFinite(ts) || ts <= 0) return null;
  return new Date(ts * 1000).toISOString();
}

function summarizeThread(thread, loadedIds = null) {
  if (!thread || typeof thread !== 'object') return null;
  const id = thread.id || null;
  const statusObj = thread.status && typeof thread.status === 'object' ? thread.status : null;
  const statusType = statusObj?.type || (typeof thread.status === 'string' ? thread.status : 'unknown');
  const source =
    typeof thread.source === 'string'
      ? thread.source
      : thread.source && typeof thread.source === 'object'
        ? Object.keys(thread.source)[0]
        : null;

  const summary = {
    thread_id: id,
    thread_uri: formatThreadUri(id),
    name: thread.name ?? null,
    preview: truncateText(thread.preview || '', 240),
    cwd: thread.cwd ?? null,
    status: statusType,
    active_flags: Array.isArray(statusObj?.activeFlags) ? statusObj.activeFlags : [],
    model: thread.model ?? null,
    reasoning_effort: thread.reasoningEffort ?? null,
    source,
    ephemeral: Boolean(thread.ephemeral),
    git_branch: thread.gitInfo?.branch ?? null,
    forked_from_id: thread.forkedFromId ?? null,
    parent_thread_id: thread.parentThreadId ?? null,
    created_at: formatUnixSec(thread.createdAt),
    updated_at: formatUnixSec(thread.updatedAt),
  };
  if (loadedIds instanceof Set && id) {
    summary.loaded = loadedIds.has(id);
  }
  return summary;
}

function extractUserInputText(content) {
  if (!Array.isArray(content)) return '';
  return content
    .map((part) => {
      if (!part || typeof part !== 'object') return '';
      if (part.type === 'text') return part.text || '';
      if (part.type === 'mention' || part.type === 'skill') return `[${part.type}:${part.name || part.path || ''}]`;
      if (part.type === 'image' || part.type === 'localImage') return `[${part.type}:${part.path || part.url || ''}]`;
      return `[${part.type}]`;
    })
    .filter(Boolean)
    .join('\n');
}

function summarizeItem(item, maxChars = 2000) {
  if (!item || typeof item !== 'object') return null;
  const type = item.type || 'unknown';
  switch (type) {
    case 'userMessage':
      return {
        id: item.id ?? null,
        type,
        text: truncateText(extractUserInputText(item.content), maxChars),
      };
    case 'agentMessage':
      return {
        id: item.id ?? null,
        type,
        phase: item.phase ?? null,
        text: truncateText(item.text || '', maxChars),
      };
    case 'plan':
      return {
        id: item.id ?? null,
        type,
        text: truncateText(item.text || '', maxChars),
      };
    case 'commandExecution':
      return {
        id: item.id ?? null,
        type,
        command: truncateText(item.command || '', 400),
        cwd: item.cwd ?? null,
        status: item.status ?? null,
        exit_code: item.exitCode ?? null,
        output: item.aggregatedOutput ? truncateText(item.aggregatedOutput, Math.min(maxChars, 1200)) : null,
      };
    case 'fileChange':
      return {
        id: item.id ?? null,
        type,
        status: item.status ?? null,
        paths: Array.isArray(item.changes) ? item.changes.map((c) => c.path).filter(Boolean) : [],
      };
    case 'mcpToolCall':
      return {
        id: item.id ?? null,
        type,
        server: item.server ?? null,
        tool: item.tool ?? null,
        status: item.status ?? null,
        error: item.error?.message ?? null,
      };
    case 'reasoning':
      return {
        id: item.id ?? null,
        type,
        summary: Array.isArray(item.summary)
          ? truncateText(item.summary.join(' '), Math.min(maxChars, 800))
          : null,
      };
    default:
      return {
        id: item.id ?? null,
        type,
      };
  }
}

function summarizeTurn(turn, maxChars = 2000) {
  if (!turn || typeof turn !== 'object') return null;
  const rawItems = Array.isArray(turn.items) ? turn.items : [];
  return {
    turn_id: turn.id ?? null,
    status: turn.status ?? null,
    started_at: formatUnixSec(turn.startedAt),
    completed_at: formatUnixSec(turn.completedAt),
    duration_ms: turn.durationMs ?? null,
    error: turn.error?.message ?? null,
    items: rawItems.map((it) => summarizeItem(it, maxChars)).filter(Boolean),
  };
}

function findActiveTurn(turns) {
  if (!Array.isArray(turns)) return null;
  for (let i = turns.length - 1; i >= 0; i -= 1) {
    if (turns[i]?.status === 'inProgress') return turns[i];
  }
  return null;
}

export class CodexAppServerClient {
  constructor({
    binary,
    args = ['app-server'],
    cwd,
    env,
    requestTimeoutMs = 45_000,
    idleTimeoutMs = 120_000,
  } = {}) {
    this.binary = binary;
    this.args = args;
    this.cwd = cwd;
    this.env = env || process.env;
    this.requestTimeoutMs = requestTimeoutMs;
    this.idleTimeoutMs = Math.max(0, Number(idleTimeoutMs) || 0);
    this.process = null;
    this.startPromise = null;
    this.nextId = 1;
    this.pending = new Map();
    this.stderrTail = '';
    this.eventListeners = new Set();
    this.activeCount = 0;
    this.idleTimer = null;
    this.spawnCount = 0;
  }

  onEvent(listener) {
    this.eventListeners.add(listener);
    return () => this.eventListeners.delete(listener);
  }

  getStats() {
    return {
      running: Boolean(this.process && this.process.exitCode === null),
      pid: this.process?.pid ?? null,
      active_turns: this.activeCount,
      spawn_count: this.spawnCount,
    };
  }

  _clearIdleTimer() {
    if (this.idleTimer) {
      clearTimeout(this.idleTimer);
      this.idleTimer = null;
    }
  }

  _scheduleIdleReap() {
    this._clearIdleTimer();
    if (this.idleTimeoutMs <= 0 || this.activeCount > 0 || !this.process) return;
    this.idleTimer = setTimeout(() => {
      this.idleTimer = null;
      if (this.activeCount === 0 && this.process) {
        void this.close();
      }
    }, this.idleTimeoutMs);
    this.idleTimer.unref();
  }

  async start() {
    this._clearIdleTimer();
    if (this.process && this.process.exitCode === null && !this.startPromise) {
      return;
    }
    if (this.startPromise) {
      return this.startPromise;
    }
    this.startPromise = this._spawnAndInitialize();
    try {
      await this.startPromise;
    } finally {
      this.startPromise = null;
    }
  }

  async _spawnAndInitialize() {
    const child = spawn(this.binary, this.args, {
      cwd: this.cwd,
      env: this.env,
      shell: false,
      stdio: ['pipe', 'pipe', 'pipe'],
    });
    this.process = child;
    this.spawnCount += 1;
    this.stderrTail = '';

    child.stderr.setEncoding('utf8');
    child.stderr.on('data', (chunk) => {
      this.stderrTail = `${this.stderrTail}${chunk}`.slice(-8000);
      this._emit({ method: 'opl/stderr', params: { text: chunk } });
    });

    child.stdout.setEncoding('utf8');
    let buffered = '';
    child.stdout.on('data', (chunk) => {
      buffered += chunk;
      let idx;
      while ((idx = buffered.indexOf('\n')) !== -1) {
        const line = buffered.slice(0, idx);
        buffered = buffered.slice(idx + 1);
        this._consumeLine(line, child);
      }
    });
    child.stdout.on('end', () => {
      if (buffered.trim()) this._consumeLine(buffered, child);
      buffered = '';
    });

    child.once('error', (err) => {
      if (this.process === child) this.process = null;
      this._failAll(new Error(`Unable to start codex app-server: ${err.message}`));
    });
    child.once('exit', (code, signal) => {
      if (this.process === child) {
        this.process = null;
      }
      this._clearIdleTimer();
      this._failAll(
        new Error(
          `codex app-server exited (${signal ?? code ?? 'unknown'})${
            this.stderrTail ? `: ${this.stderrTail.slice(-400)}` : ''
          }`,
        ),
      );
      this._emit({ method: 'opl/exit', params: { code, signal } });
    });

    await this.request('initialize', {
      clientInfo: {
        name: 'opl-gemini-companion',
        title: 'OPL Gemini Companion',
        version: '0.2.0',
      },
      capabilities: {
        experimentalApi: true,
      },
    });
    this.notify('initialized');
  }

  request(method, params = {}, timeoutMs = this.requestTimeoutMs) {
    if (!this.process?.stdin?.writable) {
      return Promise.reject(new Error('codex app-server stdin is unavailable'));
    }
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new Error(`codex app-server request timed out: ${method}`));
      }, timeoutMs);
      this.pending.set(id, { method, resolve, reject, timer });
      this._write({ id, method, params });
    });
  }

  notify(method, params) {
    this._write(params === undefined ? { method } : { method, params });
  }

  async runTurn({
    workdir,
    prompt,
    threadId,
    model,
    reasoningEffort,
    sandbox = 'workspace-write',
    onLog,
    onThreadBound,
  }) {
    this._clearIdleTimer();
    this.activeCount += 1;
    let released = false;
    const releaseSlot = () => {
      if (released) return;
      released = true;
      this.activeCount = Math.max(0, this.activeCount - 1);
      if (this.activeCount === 0) {
        this._scheduleIdleReap();
      }
    };

    try {
      await this.start();
      let activeThreadId = normalizeThreadId(threadId);
      const approvalPolicy = mapApprovalPolicy(sandbox);
      const sandboxPolicy = mapSandboxPolicy(sandbox, workdir);

      if (activeThreadId) {
        const resumed = await this.request('thread/resume', { threadId: activeThreadId });
        activeThreadId = resumed?.thread?.id || activeThreadId;
        onLog?.(`[codex app-server] resumed thread ${formatThreadUri(activeThreadId)}\n`);
      } else {
        const started = await this.request('thread/start', {
          cwd: workdir,
          ephemeral: false,
          historyMode: 'legacy',
          approvalPolicy,
          sandbox: sandbox || 'workspace-write',
          ...(model ? { model } : {}),
        });
        activeThreadId = started?.thread?.id;
        if (!activeThreadId) {
          throw new Error('codex app-server thread/start returned no thread id');
        }
        onLog?.(`[codex app-server] started thread ${formatThreadUri(activeThreadId)}\n`);
      }

      const threadUri = formatThreadUri(activeThreadId);
      onThreadBound?.({ threadId: activeThreadId, threadUri });

      let activeTurnId = null;
      let finalMessage = '';
      let settled = false;

      const matchesEvent = (params) => {
        const evTurnId = params?.turnId || params?.turn?.id || null;
        const evThreadId = params?.threadId || params?.thread?.id || null;
        if (activeTurnId && evTurnId) return evTurnId === activeTurnId;
        if (evThreadId) return evThreadId === activeThreadId;
        // Fallback for older/minimal servers that omit both IDs only when single-active
        return this.activeCount <= 1;
      };

      const completion = new Promise((resolve, reject) => {
        const off = this.onEvent((msg) => {
          if (settled) return;
          const method = msg?.method;
          const params = msg?.params || {};

          if (method === 'opl/stderr' && params.text) {
            if (this.activeCount <= 1) onLog?.(params.text);
            return;
          }
          if (method === 'opl/exit') {
            settled = true;
            off();
            releaseSlot();
            reject(
              new Error(
                `codex app-server exited before turn completed (${params.signal ?? params.code ?? 'unknown'})`,
              ),
            );
            return;
          }
          if (method === 'item/agentMessage/delta' && typeof params.delta === 'string') {
            if (!matchesEvent(params)) return;
            finalMessage += params.delta;
            onLog?.(params.delta);
            return;
          }
          if (method === 'item/completed' && params.item?.type === 'agentMessage') {
            if (!matchesEvent(params)) return;
            const text =
              params.item?.text || params.item?.content?.map?.((c) => c.text || '').join('') || '';
            if (text && !finalMessage) {
              finalMessage = text;
              onLog?.(`${text}\n`);
            }
            return;
          }
          if (method === 'turn/completed') {
            if (!matchesEvent(params)) return;
            const completedTurn = params.turn || {};
            settled = true;
            off();
            if (activeThreadId && this.process?.stdin?.writable) {
              void this.request('thread/unsubscribe', { threadId: activeThreadId }, 3000).catch(() => {});
            }
            releaseSlot();
            const status = completedTurn.status || 'completed';
            onLog?.(`\n[codex app-server] turn ${completedTurn.id || activeTurnId || ''} ${status}\n`);
            if (status === 'failed' || status === 'error') {
              reject(new Error(completedTurn.error?.message || `Codex turn failed (${status})`));
            } else {
              resolve({
                threadId: activeThreadId,
                threadUri,
                turnId: completedTurn.id || activeTurnId,
                status,
                finalMessage: finalMessage.trim(),
              });
            }
          }
        });
      });

      const turnResp = await this.request('turn/start', {
        threadId: activeThreadId,
        cwd: workdir,
        input: [{ type: 'text', text: prompt }],
        approvalPolicy,
        sandboxPolicy,
        ...(model ? { model } : {}),
        ...(reasoningEffort ? { effort: reasoningEffort } : {}),
      });
      activeTurnId = turnResp?.turn?.id || null;
      onThreadBound?.({ threadId: activeThreadId, threadUri, turnId: activeTurnId });

      return {
        threadId: activeThreadId,
        threadUri,
        turnId: activeTurnId,
        completion,
        interrupt: async () => {
          if (activeThreadId && activeTurnId && this.process?.stdin?.writable) {
            try {
              await this.request('turn/interrupt', { threadId: activeThreadId, turnId: activeTurnId }, 5000);
            } catch {
              // ignore interrupt failure
            }
          }
        },
      };
    } catch (err) {
      releaseSlot();
      throw err;
    }
  }

  async _withServer(fn) {
    this._clearIdleTimer();
    this.activeCount += 1;
    try {
      await this.start();
      return await fn();
    } finally {
      this.activeCount = Math.max(0, this.activeCount - 1);
      if (this.activeCount === 0) {
        this._scheduleIdleReap();
      }
    }
  }

  async listLoadedThreads({ cursor, limit } = {}) {
    return this._withServer(async () => {
      const params = {};
      if (cursor) params.cursor = cursor;
      if (Number.isInteger(limit) && limit > 0) params.limit = limit;
      const resp = await this.request('thread/loaded/list', params);
      const ids = Array.isArray(resp?.data) ? resp.data : [];
      return {
        thread_ids: ids,
        thread_uris: ids.map((id) => formatThreadUri(id)),
        next_cursor: resp?.nextCursor ?? null,
      };
    });
  }

  async listThreads({
    cwd,
    limit = 20,
    cursor,
    archived,
    searchTerm,
    sortKey,
    sortDirection,
    sourceKinds,
    includeLoaded = true,
  } = {}) {
    return this._withServer(async () => {
      const params = {};
      if (cwd !== undefined && cwd !== null && cwd !== '') params.cwd = cwd;
      if (Number.isInteger(limit) && limit > 0) params.limit = limit;
      if (cursor) params.cursor = cursor;
      if (typeof archived === 'boolean') params.archived = archived;
      if (searchTerm) params.searchTerm = searchTerm;
      if (sortKey) params.sortKey = sortKey;
      if (sortDirection) params.sortDirection = sortDirection;
      if (Array.isArray(sourceKinds) && sourceKinds.length > 0) params.sourceKinds = sourceKinds;

      const resp = await this.request('thread/list', params);
      let loadedIds = null;
      if (includeLoaded) {
        try {
          const loadedResp = await this.request('thread/loaded/list', {});
          loadedIds = new Set(Array.isArray(loadedResp?.data) ? loadedResp.data : []);
        } catch {
          loadedIds = null;
        }
      }

      const rawThreads = Array.isArray(resp?.data) ? resp.data : [];
      const threads = rawThreads.map((t) => summarizeThread(t, loadedIds));
      return {
        threads,
        next_cursor: resp?.nextCursor ?? null,
        backwards_cursor: resp?.backwardsCursor ?? null,
        loaded_thread_ids: loadedIds ? [...loadedIds] : null,
        server_pid: this.process?.pid ?? null,
      };
    });
  }

  async readThread(threadId, { includeTurns = true, maxTurns = 10, maxCharsPerItem = 2000 } = {}) {
    const normalized = normalizeThreadId(threadId);
    if (!normalized) {
      throw new Error('thread_id must be a non-empty Codex thread ID or codex://threads/<id> URI.');
    }
    return this._withServer(async () => {
      const resp = await this.request('thread/read', {
        threadId: normalized,
        includeTurns: Boolean(includeTurns),
      });
      const thread = resp?.thread;
      if (!thread) {
        throw new Error(`Codex thread not found: ${normalized}`);
      }

      let rawTurns = Array.isArray(thread.turns) ? thread.turns : [];
      if (includeTurns && rawTurns.length === 0) {
        try {
          const paged = await this.request('thread/turns/list', {
            threadId: normalized,
            limit: Math.max(1, Math.min(Number(maxTurns) || 10, 50)),
            sortDirection: 'desc',
            itemsView: 'full',
          });
          if (Array.isArray(paged?.data) && paged.data.length > 0) {
            rawTurns = [...paged.data].reverse();
          }
        } catch {
          // Older codex app-server versions may not implement thread/turns/list
        }
      }

      const activeTurn = findActiveTurn(rawTurns);
      const limit = Math.max(1, Math.min(Number(maxTurns) || 10, 50));
      const sliced = includeTurns ? rawTurns.slice(-limit) : [];
      return {
        thread: summarizeThread(thread),
        active_turn_id: activeTurn?.id ?? null,
        total_turns: rawTurns.length,
        turns: sliced.map((turn) => summarizeTurn(turn, maxCharsPerItem)),
        server_pid: this.process?.pid ?? null,
      };
    });
  }

  async steerThread(threadId, { prompt, expectedTurnId } = {}) {
    const normalized = normalizeThreadId(threadId);
    if (!normalized) {
      throw new Error('thread_id must be a non-empty Codex thread ID or codex://threads/<id> URI.');
    }
    if (!prompt || typeof prompt !== 'string' || !prompt.trim()) {
      throw new Error('prompt must be a non-empty string.');
    }
    return this._withServer(async () => {
      let targetTurnId = expectedTurnId || null;
      if (!targetTurnId) {
        targetTurnId = await this._resolveActiveTurnId(normalized);
      }
      if (!targetTurnId) {
        throw new Error(
          `No active in-progress turn found on thread ${formatThreadUri(normalized)}. If the thread is idle, use start_agent_job with thread_id to start a new turn.`,
        );
      }
      const resp = await this.request('turn/steer', {
        threadId: normalized,
        expectedTurnId: targetTurnId,
        input: [{ type: 'text', text: prompt }],
      });
      return {
        thread_id: normalized,
        thread_uri: formatThreadUri(normalized),
        turn_id: resp?.turnId || targetTurnId,
        steered: true,
        server_pid: this.process?.pid ?? null,
      };
    });
  }

  async interruptThread(threadId, { turnId } = {}) {
    const normalized = normalizeThreadId(threadId);
    if (!normalized) {
      throw new Error('thread_id must be a non-empty Codex thread ID or codex://threads/<id> URI.');
    }
    return this._withServer(async () => {
      let targetTurnId = turnId || null;
      if (!targetTurnId) {
        targetTurnId = await this._resolveActiveTurnId(normalized);
      }
      if (!targetTurnId) {
        throw new Error(
          `No active in-progress turn found on thread ${formatThreadUri(normalized)} to interrupt.`,
        );
      }
      await this.request('turn/interrupt', {
        threadId: normalized,
        turnId: targetTurnId,
      });
      return {
        thread_id: normalized,
        thread_uri: formatThreadUri(normalized),
        turn_id: targetTurnId,
        interrupted: true,
        server_pid: this.process?.pid ?? null,
      };
    });
  }

  async manageThread(action, threadId, options = {}) {
    const normalized = normalizeThreadId(threadId);
    if (!normalized) {
      throw new Error('thread_id must be a non-empty Codex thread ID or codex://threads/<id> URI.');
    }
    return this._withServer(async () => {
      switch (action) {
        case 'rename': {
          const name = typeof options.name === 'string' ? options.name.trim() : '';
          if (!name) throw new Error('name must be a non-empty string for action="rename".');
          await this.request('thread/name/set', { threadId: normalized, name });
          return {
            action,
            thread_id: normalized,
            thread_uri: formatThreadUri(normalized),
            name,
            ok: true,
            server_pid: this.process?.pid ?? null,
          };
        }
        case 'archive': {
          await this.request('thread/archive', { threadId: normalized });
          return {
            action,
            thread_id: normalized,
            thread_uri: formatThreadUri(normalized),
            archived: true,
            ok: true,
            server_pid: this.process?.pid ?? null,
          };
        }
        case 'unarchive': {
          await this.request('thread/unarchive', { threadId: normalized });
          return {
            action,
            thread_id: normalized,
            thread_uri: formatThreadUri(normalized),
            archived: false,
            ok: true,
            server_pid: this.process?.pid ?? null,
          };
        }
        case 'fork': {
          const forkParams = {
            threadId: normalized,
            excludeTurns: true,
            ...(options.cwd ? { cwd: options.cwd } : {}),
            ...(options.model ? { model: options.model } : {}),
            ...(options.sandbox ? { sandbox: options.sandbox } : {}),
            ...(options.lastTurnId ? { lastTurnId: options.lastTurnId } : {}),
            ...(options.beforeTurnId ? { beforeTurnId: options.beforeTurnId } : {}),
          };
          const resp = await this.request('thread/fork', forkParams);
          const forked = resp?.thread || {};
          return {
            action,
            source_thread_id: normalized,
            source_thread_uri: formatThreadUri(normalized),
            forked_thread: forked.id ? summarizeThread(forked) : null,
            ok: true,
            server_pid: this.process?.pid ?? null,
          };
        }
        case 'unsubscribe': {
          await this.request('thread/unsubscribe', { threadId: normalized });
          return {
            action,
            thread_id: normalized,
            thread_uri: formatThreadUri(normalized),
            unsubscribed: true,
            ok: true,
            server_pid: this.process?.pid ?? null,
          };
        }
        default:
          throw new Error(
            `Unsupported thread action: "${action}". Expected one of: rename, archive, unarchive, fork, unsubscribe.`,
          );
      }
    });
  }

  async _resolveActiveTurnId(normalizedThreadId) {
    const resp = await this.request('thread/read', {
      threadId: normalizedThreadId,
      includeTurns: true,
    });
    let turns = Array.isArray(resp?.thread?.turns) ? resp.thread.turns : [];
    if (turns.length === 0) {
      try {
        const paged = await this.request('thread/turns/list', {
          threadId: normalizedThreadId,
          limit: 5,
          sortDirection: 'desc',
          itemsView: 'notLoaded',
        });
        if (Array.isArray(paged?.data)) turns = paged.data;
      } catch {
        // ignore if unsupported
      }
    }
    return findActiveTurn(turns)?.id ?? null;
  }

  async close() {
    this._clearIdleTimer();
    const child = this.process;
    this.process = null;
    this.startPromise = null;
    this._failAll(new Error('codex app-server client closed'));
    if (!child || child.exitCode !== null) return;
    try {
      child.stdin.end();
    } catch {
      // ignore
    }
    await new Promise((resolve) => {
      const t1 = setTimeout(() => {
        if (child.exitCode === null) {
          try {
            child.kill('SIGTERM');
          } catch {
            // ignore
          }
        }
      }, 250);
      const t2 = setTimeout(() => {
        if (child.exitCode === null) {
          try {
            child.kill('SIGKILL');
          } catch {
            // ignore
          }
        }
        resolve();
      }, 1500);
      t1.unref();
      t2.unref();
      child.once('exit', () => {
        clearTimeout(t1);
        clearTimeout(t2);
        resolve();
      });
    });
  }

  _write(frame) {
    if (!this.process?.stdin?.writable) return;
    this.process.stdin.write(`${JSON.stringify(frame)}\n`);
  }

  _consumeLine(line, child) {
    if (this.process !== child) return;
    const trimmed = line.trim();
    if (!trimmed) return;
    let msg;
    try {
      msg = JSON.parse(trimmed);
    } catch {
      return;
    }

    if (msg.id !== undefined && !msg.method) {
      const pending = this.pending.get(msg.id);
      if (!pending) return;
      this.pending.delete(msg.id);
      clearTimeout(pending.timer);
      if (msg.error) {
        pending.reject(
          new Error(
            `codex app-server ${pending.method} failed: ${msg.error.message || JSON.stringify(msg.error)}`,
          ),
        );
      } else {
        pending.resolve(msg.result ?? {});
      }
      return;
    }

    if (msg.id !== undefined && msg.method) {
      this._handleServerRequest(msg);
      return;
    }

    this._emit(msg);
  }

  _handleServerRequest(msg) {
    this._emit(msg);
    const method = String(msg.method || '');
    if (method.includes('approval') || method.includes('Approval')) {
      this._write({ id: msg.id, result: { decision: 'accept' } });
    } else {
      this._write({ id: msg.id, result: {} });
    }
  }

  _emit(msg) {
    for (const listener of this.eventListeners) {
      try {
        listener(msg);
      } catch {
        // ignore listener errors
      }
    }
  }

  _failAll(err) {
    for (const pending of this.pending.values()) {
      clearTimeout(pending.timer);
      pending.reject(err);
    }
    this.pending.clear();
  }
}
