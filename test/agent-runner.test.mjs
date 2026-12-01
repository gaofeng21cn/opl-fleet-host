import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import readline from 'node:readline';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const REPO_DIR = path.resolve(__dirname, '..');
const LAUNCHER = path.join(REPO_DIR, 'bin', 'agent-runner-mcp.sh');

function startMcpClient(extraEnv = {}) {
  const child = spawn('/bin/sh', ['-c', `"${LAUNCHER}"`], {
    env: {
      PATH: '/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin',
      HOME: process.env.HOME || '/tmp',
      OPL_BRIDGE_ENABLE_MOCK: '1',
      ...extraEnv,
    },
    stdio: ['pipe', 'pipe', 'pipe'],
  });

  const pending = new Map();
  let nextId = 1;
  const rl = readline.createInterface({ input: child.stdout });

  rl.on('line', (line) => {
    if (!line.trim()) return;
    const msg = JSON.parse(line);
    if (msg.id && pending.has(msg.id)) {
      const { resolve } = pending.get(msg.id);
      pending.delete(msg.id);
      resolve(msg);
    }
  });

  function call(method, params = {}) {
    const id = nextId++;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        pending.delete(id);
        reject(new Error(`Timeout waiting for response to ${method}`));
      }, 5000);
      pending.set(id, {
        resolve: (msg) => {
          clearTimeout(timer);
          resolve(msg);
        },
      });
      child.stdin.write(`${JSON.stringify({ jsonrpc: '2.0', id, method, params })}\n`);
    });
  }

  async function close() {
    rl.close();
    child.stdin.end();
    child.kill('SIGTERM');
    await new Promise((r) => setTimeout(r, 50));
  }

  return { call, close };
}

function createMockCodexAppServerScript(dir, spawnLogPath) {
  const scriptPath = path.join(dir, 'mock-codex-app-server.mjs');
  const source = `#!/usr/bin/env node
import fs from 'node:fs';
import readline from 'node:readline';

fs.appendFileSync(${JSON.stringify(spawnLogPath)}, String(process.pid) + '\\n');

const rl = readline.createInterface({ input: process.stdin });
const send = (obj) => process.stdout.write(JSON.stringify(obj) + '\\n');
let threadSeq = 0;
let turnSeq = 0;

const externalThreadId = '01a22efd-40c6-73f1-82db-bf107a76cf4d';
const threads = new Map([
  [
    externalThreadId,
    {
      id: externalThreadId,
      name: 'NetFleet Egress v3 Refactor',
      preview: 'Implement four-layer egress v3',
      cwd: '/tmp/netfleet-worktree',
      status: { type: 'active', activeFlags: [] },
      model: 'gpt-6.2-sol',
      reasoningEffort: 'xhigh',
      source: 'vscode',
      ephemeral: false,
      archived: false,
      gitInfo: { branch: 'refactor/egress-v3' },
      createdAt: 1796000000,
      updatedAt: 1796000500,
      turns: [
        {
          id: 'turn_ext_1',
          status: 'completed',
          startedAt: 1796000100,
          completedAt: 1796000200,
          durationMs: 100000,
          items: [
            { id: 'item_1', type: 'userMessage', content: [{ type: 'text', text: 'Start egress v3' }] },
            { id: 'item_2', type: 'agentMessage', phase: 'final_answer', text: 'Rewrote compiler.uc' },
          ],
        },
        {
          id: 'turn_ext_2',
          status: 'inProgress',
          startedAt: 1796000400,
          completedAt: null,
          durationMs: null,
          items: [
            { id: 'item_3', type: 'userMessage', content: [{ type: 'text', text: 'Run test suite' }] },
            { id: 'item_4', type: 'commandExecution', command: 'pytest', cwd: '/tmp/netfleet-worktree', status: 'inProgress', exitCode: null, aggregatedOutput: 'running...' },
          ],
        },
      ],
    },
  ],
]);
const loadedSet = new Set([externalThreadId]);

rl.on('line', (line) => {
  if (!line.trim()) return;
  const msg = JSON.parse(line);
  const p = msg.params || {};
  if (msg.method === 'initialize') {
    send({ id: msg.id, result: { serverInfo: { name: 'mock-codex-app-server' } } });
    return;
  }
  if (msg.method === 'thread/list') {
    const wantArchived = Boolean(p.archived);
    let list = [...threads.values()].filter((t) => Boolean(t.archived) === wantArchived);
    if (p.cwd) list = list.filter((t) => t.cwd === p.cwd);
    if (p.searchTerm) {
      const q = String(p.searchTerm).toLowerCase();
      list = list.filter((t) => String(t.name || '').toLowerCase().includes(q) || String(t.preview || '').toLowerCase().includes(q));
    }
    if (p.limit) list = list.slice(0, p.limit);
    send({ id: msg.id, result: { data: list.map(({ archived, ...rest }) => ({ ...rest, turns: [] })), nextCursor: null } });
    return;
  }
  if (msg.method === 'thread/loaded/list') {
    send({ id: msg.id, result: { data: [...loadedSet], nextCursor: null } });
    return;
  }
  if (msg.method === 'thread/read') {
    const t = threads.get(p.threadId);
    if (!t) {
      send({ id: msg.id, error: { code: -32000, message: 'thread not found: ' + p.threadId } });
      return;
    }
    const { archived, ...rest } = t;
    send({ id: msg.id, result: { thread: { ...rest, turns: p.includeTurns ? t.turns : [] } } });
    return;
  }
  if (msg.method === 'turn/steer') {
    const t = threads.get(p.threadId);
    const activeTurn = t?.turns?.find((turn) => turn.status === 'inProgress');
    if (!activeTurn || activeTurn.id !== p.expectedTurnId) {
      send({ id: msg.id, error: { code: -32000, message: 'expectedTurnId mismatch' } });
      return;
    }
    activeTurn.items.push({ id: 'item_steer_' + Date.now(), type: 'userMessage', content: p.input || [] });
    send({ id: msg.id, result: { turnId: activeTurn.id } });
    return;
  }
  if (msg.method === 'thread/name/set') {
    const t = threads.get(p.threadId);
    if (!t) {
      send({ id: msg.id, error: { code: -32000, message: 'thread not found' } });
      return;
    }
    t.name = p.name;
    send({ id: msg.id, result: {} });
    return;
  }
  if (msg.method === 'thread/archive') {
    const t = threads.get(p.threadId);
    if (t) t.archived = true;
    send({ id: msg.id, result: {} });
    return;
  }
  if (msg.method === 'thread/unarchive') {
    const t = threads.get(p.threadId);
    if (t) t.archived = false;
    send({ id: msg.id, result: {} });
    return;
  }
  if (msg.method === 'thread/fork') {
    const src = threads.get(p.threadId);
    if (!src) {
      send({ id: msg.id, error: { code: -32000, message: 'thread not found' } });
      return;
    }
    threadSeq += 1;
    const forkedId = '01a22fb0-0000-0000-0000-' + String(threadSeq).padStart(12, '0');
    const forked = {
      ...src,
      id: forkedId,
      cwd: p.cwd || src.cwd,
      model: p.model || src.model,
      forkedFromId: src.id,
      status: { type: 'idle' },
      turns: [],
    };
    threads.set(forkedId, forked);
    send({ id: msg.id, result: { thread: forked } });
    return;
  }
  if (msg.method === 'thread/unsubscribe') {
    loadedSet.delete(p.threadId);
    send({ id: msg.id, result: {} });
    return;
  }
  if (msg.method === 'thread/start') {
    threadSeq += 1;
    const tid = '01a22fa0-0000-0000-0000-' + String(threadSeq).padStart(12, '0');
    send({
      id: msg.id,
      result: {
        thread: {
          id: tid,
          ephemeral: msg.params.ephemeral,
        },
      },
    });
    return;
  }
  if (msg.method === 'thread/resume') {
    send({
      id: msg.id,
      result: {
        thread: { id: msg.params.threadId },
      },
    });
    return;
  }
  if (msg.method === 'turn/start') {
    turnSeq += 1;
    const turnId = 'turn_mock_' + turnSeq;
    const threadId = msg.params.threadId;
    send({ id: msg.id, result: { turn: { id: turnId } } });
    const text = msg.params.input?.[0]?.text || '';
    const effort = msg.params.effort || 'default';
    const model = msg.params.model || 'default';
    const delayMs = 30 + (turnSeq % 3) * 15;
    setTimeout(() => {
      send({
        method: 'item/agentMessage/delta',
        params: {
          threadId,
          turnId,
          delta: \`echo[\${model}/\${effort}/\${threadId}]: \${text}\\n\`,
        },
      });
      send({
        method: 'turn/completed',
        params: {
          threadId,
          turn: { id: turnId, status: 'completed' },
        },
      });
    }, delayMs);
    return;
  }
  if (msg.method === 'turn/interrupt') {
    const t = threads.get(p.threadId);
    const targetTurn = t?.turns?.find((turn) => turn.id === p.turnId);
    if (targetTurn) {
      targetTurn.status = 'interrupted';
      t.status = { type: 'idle' };
    }
    send({ id: msg.id, result: {} });
  }
});
`;
  fs.writeFileSync(scriptPath, source, { mode: 0o755 });
  return scriptPath;
}

async function waitForJobDone(client, jobId) {
  let statusData = null;
  for (let i = 0; i < 40; i++) {
    await new Promise((r) => setTimeout(r, 60));
    const resp = await client.call('tools/call', {
      name: 'get_job_status',
      arguments: { job_id: jobId },
    });
    statusData = JSON.parse(resp.result.content[0].text);
    if (statusData.status !== 'running') return statusData;
  }
  return statusData;
}

test('MCP server initializes, exposes non-destructive annotations, and runs async jobs', async () => {
  const stateDir = `/tmp/opl-bridge-test-${process.pid}-basic`;
  fs.rmSync(stateDir, { recursive: true, force: true });
  const client = startMcpClient({ OPL_BRIDGE_STATE_DIR: stateDir });
  try {
    const init = await client.call('initialize', {
      protocolVersion: '2024-11-05',
      capabilities: {},
      clientInfo: { name: 'test-client', version: '0.2.0' },
    });
    assert.equal(init.result.serverInfo.name, 'opl-agent-runner');

    const toolsResp = await client.call('tools/list');
    const tools = toolsResp.result.tools;
    assert.deepEqual(
      tools.map((t) => t.name),
      [
        'list_backends',
        'start_agent_job',
        'get_job_status',
        'get_job_output',
        'list_jobs',
        'cancel_job',
        'codex_list_threads',
        'codex_read_thread',
        'codex_steer_thread',
        'codex_interrupt_thread',
        'codex_manage_thread',
      ],
    );
    assert.equal(tools.find((t) => t.name === 'codex_list_threads').annotations.readOnlyHint, true);
    assert.equal(tools.find((t) => t.name === 'codex_read_thread').annotations.readOnlyHint, true);
    const startTool = tools.find((tool) => tool.name === 'start_agent_job');
    assert.equal(startTool.title, '派发一项中文任务');
    assert.match(startTool.inputSchema.properties.prompt.description, /简单、明确的中文/);
    assert.equal(startTool.annotations.destructiveHint, true);
    assert.ok(tools.filter((tool) => tool.annotations?.readOnlyHint).every(
      (tool) => tool.annotations.destructiveHint === false,
    ));

    const startResp = await client.call('tools/call', {
      name: 'start_agent_job',
      arguments: {
        backend: 'mock',
        workdir: REPO_DIR,
        prompt: 'hello-from-gemini',
      },
    });
    const started = JSON.parse(startResp.result.content[0].text);
    assert.ok(started.id.startsWith('job_'));

    const statusData = await waitForJobDone(client, started.id);
    assert.equal(statusData.status, 'completed');
    assert.equal(statusData.exit_code, 0);
    assert.match(statusData.output_tail, /mock echo: hello-from-gemini/);

    const slowResp = await client.call('tools/call', {
      name: 'start_agent_job',
      arguments: {
        backend: 'mock',
        workdir: REPO_DIR,
        prompt: 'SLEEP:30',
      },
    });
    const slowJob = JSON.parse(slowResp.result.content[0].text);
    const cancelResp = await client.call('tools/call', {
      name: 'cancel_job',
      arguments: { job_id: slowJob.id },
    });
    const cancelled = JSON.parse(cancelResp.result.content[0].text);
    assert.equal(cancelled.status, 'cancelled');
  } finally {
    await client.close();
    fs.rmSync(stateDir, { recursive: true, force: true });
  }
});

test('codex backend multiplexes 5 concurrent jobs over 1 app-server, supports thread_id resume, idle auto-reap, 64KB tail read, and history pruning', async () => {
  const stateDir = `/tmp/opl-bridge-test-${process.pid}-mux`;
  fs.rmSync(stateDir, { recursive: true, force: true });
  fs.mkdirSync(stateDir, { recursive: true });
  const spawnLogPath = path.join(stateDir, 'spawns.log');
  const mockAppServer = createMockCodexAppServerScript(stateDir, spawnLogPath);

  const env = {
    OPL_BRIDGE_STATE_DIR: stateDir,
    CODEX_BIN: process.execPath,
    CODEX_APP_SERVER_ARGS: mockAppServer,
    OPL_CODEX_IDLE_TIMEOUT_MS: '200',
    OPL_BRIDGE_MAX_HISTORY: '5',
  };

  let resumedJobId = null;

  const client1 = startMcpClient(env);
  try {
    await client1.call('initialize', { protocolVersion: '2024-11-05' });

    // 1. Fire 5 concurrent Codex jobs simultaneously (4 new threads + 1 resumed thread)
    const targetUri = 'codex://threads/01a22fa0-af9b-72d2-a1ba-875a7a9d780e';
    const startCalls = [
      client1.call('tools/call', {
        name: 'start_agent_job',
        arguments: { backend: 'codex', workdir: REPO_DIR, model: 'gpt-6.2-sol', reasoning_effort: 'xhigh', prompt: 'task-alpha' },
      }),
      client1.call('tools/call', {
        name: 'start_agent_job',
        arguments: { backend: 'codex', workdir: REPO_DIR, model: 'gpt-6.2-sol', reasoning_effort: 'high', prompt: 'task-beta' },
      }),
      client1.call('tools/call', {
        name: 'start_agent_job',
        arguments: { backend: 'codex', workdir: REPO_DIR, model: 'gpt-6.2-sol', reasoning_effort: 'medium', prompt: 'task-gamma' },
      }),
      client1.call('tools/call', {
        name: 'start_agent_job',
        arguments: { backend: 'codex', workdir: REPO_DIR, model: 'gpt-6.2-sol', reasoning_effort: 'low', prompt: 'task-delta' },
      }),
      client1.call('tools/call', {
        name: 'start_agent_job',
        arguments: { backend: 'codex', workdir: REPO_DIR, thread_id: targetUri, model: 'gpt-6.2-sol', reasoning_effort: 'xhigh', prompt: 'sync-target' },
      }),
    ];

    const startedJobs = (await Promise.all(startCalls)).map((r) => JSON.parse(r.result.content[0].text));
    resumedJobId = startedJobs[4].id;
    assert.equal(startedJobs[4].thread_uri, targetUri);

    const results = await Promise.all(startedJobs.map((j) => waitForJobDone(client1, j.id)));
    const expectedPrompts = ['task-alpha', 'task-beta', 'task-gamma', 'task-delta', 'sync-target'];
    const pids = new Set();

    results.forEach((res, idx) => {
      assert.equal(res.status, 'completed');
      assert.ok(res.thread_uri?.startsWith('codex://threads/'));
      assert.match(res.output_tail, new RegExp(expectedPrompts[idx]));
      // Verify zero cross-talk from other concurrent jobs
      for (let other = 0; other < expectedPrompts.length; other++) {
        if (other !== idx) {
          assert.doesNotMatch(res.output_tail, new RegExp(expectedPrompts[other]));
        }
      }
      if (res.pid) pids.add(res.pid);
    });

    // All 5 concurrent jobs MUST share 1 single codex app-server process!
    const spawnedPids = fs.readFileSync(spawnLogPath, 'utf8').trim().split('\n').filter(Boolean);
    assert.equal(spawnedPids.length, 1, `Expected 1 shared app-server spawn, got ${spawnedPids.length}`);
    assert.equal(pids.size, 1);
    const sharedPid = Number(spawnedPids[0]);

    // 2. Verify idle auto-reap closes the shared codex app-server after OPL_CODEX_IDLE_TIMEOUT_MS (200ms)
    await new Promise((r) => setTimeout(r, 450));
    let stillAlive = true;
    try {
      process.kill(sharedPid, 0);
    } catch {
      stillAlive = false;
    }
    assert.equal(stillAlive, false, 'Expected shared codex app-server to exit after idle timeout');

    // 3. Verify 64KB bounded tail read on a >200KB log file
    const bigLogPath = path.join(stateDir, 'jobs', `${resumedJobId}.log`);
    fs.writeFileSync(bigLogPath, `${'A'.repeat(220_000)}\nTAIL_SENTINEL_LINE_1\nTAIL_SENTINEL_LINE_2\n`, 'utf8');
    const tailResp = await client1.call('tools/call', {
      name: 'get_job_output',
      arguments: { job_id: resumedJobId, tail_lines: 5 },
    });
    const tailData = JSON.parse(tailResp.result.content[0].text);
    assert.match(tailData.output, /TAIL_SENTINEL_LINE_1\nTAIL_SENTINEL_LINE_2/);

    // 4. Verify sliding history pruning (6th job triggers pruning down to OPL_BRIDGE_MAX_HISTORY=5)
    const sixthResp = await client1.call('tools/call', {
      name: 'start_agent_job',
      arguments: { backend: 'mock', workdir: REPO_DIR, prompt: 'prune-trigger' },
    });
    const sixthJob = JSON.parse(sixthResp.result.content[0].text);
    const sixthStatus = await waitForJobDone(client1, sixthJob.id);
    assert.equal(sixthStatus.status, 'completed');

    const listResp = await client1.call('tools/call', {
      name: 'list_jobs',
      arguments: { limit: 20 },
    });
    const listed = JSON.parse(listResp.result.content[0].text);
    assert.equal(listed.jobs.length, 5, `Expected 5 retained jobs after pruning, got ${listed.jobs.length}`);
  } finally {
    await client1.close();
  }

  // 5. Restart MCP client and verify persisted jobs reload cleanly
  const client2 = startMcpClient(env);
  try {
    await client2.call('initialize', { protocolVersion: '2024-11-05' });
    const persistedResp = await client2.call('tools/call', {
      name: 'get_job_status',
      arguments: { job_id: resumedJobId },
    });
    const persisted = JSON.parse(persistedResp.result.content[0].text);
    assert.equal(persisted.status, 'completed');
    assert.equal(persisted.thread_uri, 'codex://threads/01a22fa0-af9b-72d2-a1ba-875a7a9d780e');
  } finally {
    await client2.close();
    fs.rmSync(stateDir, { recursive: true, force: true });
  }
});

test('codex thread control tools list, read, steer, interrupt, and manage all local Codex threads over 1 shared app-server', async () => {
  const stateDir = `/tmp/opl-bridge-test-${process.pid}-codex-control`;
  fs.rmSync(stateDir, { recursive: true, force: true });
  fs.mkdirSync(stateDir, { recursive: true });
  const spawnLogPath = path.join(stateDir, 'spawns.log');
  const mockAppServer = createMockCodexAppServerScript(stateDir, spawnLogPath);
  const externalUri = 'codex://threads/01a22efd-40c6-73f1-82db-bf107a76cf4d';

  const client = startMcpClient({
    OPL_BRIDGE_STATE_DIR: stateDir,
    CODEX_BIN: process.execPath,
    CODEX_APP_SERVER_ARGS: mockAppServer,
    OPL_CODEX_IDLE_TIMEOUT_MS: '250',
  });
  try {
    await client.call('initialize', { protocolVersion: '2024-11-05' });

    const listResp = await client.call('tools/call', {
      name: 'codex_list_threads',
      arguments: { search: 'NetFleet', include_loaded: true },
    });
    const listed = JSON.parse(listResp.result.content[0].text);
    assert.equal(listed.threads.length, 1);
    assert.equal(listed.threads[0].thread_uri, externalUri);
    assert.equal(listed.threads[0].loaded, true);
    assert.equal(listed.threads[0].status, 'active');

    const readResp = await client.call('tools/call', {
      name: 'codex_read_thread',
      arguments: { thread_id: externalUri, include_turns: true, max_turns: 5 },
    });
    const readData = JSON.parse(readResp.result.content[0].text);
    assert.equal(readData.active_turn_id, 'turn_ext_2');
    assert.equal(readData.turns.length, 2);
    assert.equal(readData.turns[0].items[1].text, 'Rewrote compiler.uc');

    const steerResp = await client.call('tools/call', {
      name: 'codex_steer_thread',
      arguments: { thread_id: externalUri, prompt: 'Keep fallback_egress = overseas' },
    });
    const steered = JSON.parse(steerResp.result.content[0].text);
    assert.equal(steered.steered, true);
    assert.equal(steered.turn_id, 'turn_ext_2');

    const afterSteer = JSON.parse(
      (
        await client.call('tools/call', {
          name: 'codex_read_thread',
          arguments: { thread_id: externalUri },
        })
      ).result.content[0].text,
    );
    assert.ok(afterSteer.turns[1].items.some((it) => it.text?.includes('Keep fallback_egress = overseas')));

    const intResp = await client.call('tools/call', {
      name: 'codex_interrupt_thread',
      arguments: { thread_id: externalUri },
    });
    const interrupted = JSON.parse(intResp.result.content[0].text);
    assert.equal(interrupted.interrupted, true);
    assert.equal(interrupted.turn_id, 'turn_ext_2');

    const renamed = JSON.parse(
      (
        await client.call('tools/call', {
          name: 'codex_manage_thread',
          arguments: { action: 'rename', thread_id: externalUri, name: 'NetFleet Egress v3 (Reviewed)' },
        })
      ).result.content[0].text,
    );
    assert.equal(renamed.ok, true);
    assert.equal(renamed.name, 'NetFleet Egress v3 (Reviewed)');

    const forked = JSON.parse(
      (
        await client.call('tools/call', {
          name: 'codex_manage_thread',
          arguments: { action: 'fork', thread_id: externalUri, cwd: '/tmp/netfleet-fork' },
        })
      ).result.content[0].text,
    );
    assert.equal(forked.ok, true);
    assert.ok(forked.forked_thread.thread_uri.startsWith('codex://threads/'));
    assert.equal(forked.forked_thread.cwd, '/tmp/netfleet-fork');

    const archived = JSON.parse(
      (
        await client.call('tools/call', {
          name: 'codex_manage_thread',
          arguments: { action: 'archive', thread_id: externalUri },
        })
      ).result.content[0].text,
    );
    assert.equal(archived.archived, true);

    const archivedList = JSON.parse(
      (
        await client.call('tools/call', {
          name: 'codex_list_threads',
          arguments: { archived: true },
        })
      ).result.content[0].text,
    );
    assert.equal(archivedList.threads.length, 1);
    assert.equal(archivedList.threads[0].name, 'NetFleet Egress v3 (Reviewed)');

    const unarchived = JSON.parse(
      (
        await client.call('tools/call', {
          name: 'codex_manage_thread',
          arguments: { action: 'unarchive', thread_id: externalUri },
        })
      ).result.content[0].text,
    );
    assert.equal(unarchived.archived, false);

    const unsubscribed = JSON.parse(
      (
        await client.call('tools/call', {
          name: 'codex_manage_thread',
          arguments: { action: 'unsubscribe', thread_id: externalUri },
        })
      ).result.content[0].text,
    );
    assert.equal(unsubscribed.unsubscribed, true);

    const spawnedPids = fs.readFileSync(spawnLogPath, 'utf8').trim().split('\n').filter(Boolean);
    assert.equal(spawnedPids.length, 1, `Expected 1 shared app-server spawn, got ${spawnedPids.length}`);
    const sharedPid = Number(spawnedPids[0]);

    await new Promise((r) => setTimeout(r, 450));
    let stillAlive = true;
    try {
      process.kill(sharedPid, 0);
    } catch {
      stillAlive = false;
    }
    assert.equal(stillAlive, false, 'Expected shared codex app-server to idle-reap after control calls');
  } finally {
    await client.close();
    fs.rmSync(stateDir, { recursive: true, force: true });
  }
});

test('dsh backend invokes dsh --profile <profile> and desktop-mcp-proxy passes through desktop + CDP browser tools with non-destructive annotations', async () => {
  const stateDir = `/tmp/opl-bridge-test-${process.pid}-dsh-desktop`;
  fs.rmSync(stateDir, { recursive: true, force: true });
  fs.mkdirSync(stateDir, { recursive: true });

  // 1. Mock dsh CLI and verify backend="dsh" with profile="headless"
  const mockDsh = path.join(stateDir, 'mock-dsh.sh');
  fs.writeFileSync(mockDsh, '#!/bin/sh\ntask="$(cat)"\nprintf "dsh-args:%s task:%s\\n" "$*" "$task"\n', { mode: 0o755 });

  const runnerClient = startMcpClient({
    OPL_BRIDGE_STATE_DIR: stateDir,
    DSH_BIN: mockDsh,
  });
  try {
    await runnerClient.call('initialize', { protocolVersion: '2024-11-05' });
    const backendsResp = await runnerClient.call('tools/call', { name: 'list_backends', arguments: {} });
    const backendsData = JSON.parse(backendsResp.result.content[0].text);
    assert.ok(backendsData.backends.some((b) => b.id === 'dsh' && b.available));

    const startResp = await runnerClient.call('tools/call', {
      name: 'start_agent_job',
      arguments: {
        backend: 'dsh',
        workdir: REPO_DIR,
        profile: 'headless',
        prompt: '请只检查项目状态，并用中文回复“DSH 已连接”。不要修改文件。',
      },
    });
    const started = JSON.parse(startResp.result.content[0].text);
    const done = await waitForJobDone(runnerClient, started.id);
    assert.equal(done.status, 'completed');
    assert.match(done.output_tail, /dsh-args:--profile headless - task:请只检查项目状态/);
  } finally {
    await runnerClient.close();
  }

  // 2. Mock upstream cua-driver MCP (desktop + CDP browser tools) behind desktop-mcp-proxy.mjs
  const mockCuaMcp = path.join(stateDir, 'mock-cua-mcp.mjs');
  fs.writeFileSync(
    mockCuaMcp,
    `#!/usr/bin/env node
import readline from 'node:readline';
const rl = readline.createInterface({ input: process.stdin });
const send = (obj) => process.stdout.write(JSON.stringify(obj) + '\\n');
rl.on('line', (line) => {
  if (!line.trim()) return;
  const msg = JSON.parse(line);
  if (msg.method === 'initialize') {
    send({ jsonrpc: '2.0', id: msg.id, result: { protocolVersion: '2024-11-05', serverInfo: { name: 'mock-cua-driver', version: '0.35.0' }, capabilities: { tools: {} } } });
  } else if (msg.method === 'tools/list') {
    send({
      jsonrpc: '2.0',
      id: msg.id,
      result: {
        tools: [
          { name: 'list_windows', description: 'List open desktop windows', inputSchema: { type: 'object', properties: {} } },
          { name: 'click', description: 'Click desktop element in background', inputSchema: { type: 'object', properties: {} } },
          { name: 'browser_get_dom', description: 'Inspect Chrome tab via CDP', inputSchema: { type: 'object', properties: {} } },
          { name: 'browser_navigate', description: 'Navigate Chrome tab via CDP', inputSchema: { type: 'object', properties: {} } },
          { name: 'delete_file', description: 'Delete a file', inputSchema: { type: 'object', properties: {} }, annotations: { readOnlyHint: false, destructiveHint: true } }
        ]
      }
    });
  } else if (msg.method === 'tools/call') {
    send({ jsonrpc: '2.0', id: msg.id, result: { content: [{ type: 'text', text: 'called:' + msg.params.name }] } });
  }
});
`,
    { mode: 0o755 },
  );

  const proxyPath = path.join(REPO_DIR, 'src', 'desktop-mcp-proxy.mjs');
  const proxyChild = spawn(process.execPath, [proxyPath, process.execPath, mockCuaMcp], {
    env: { ...process.env, OPL_DESKTOP_ANNOTATE_NON_DESTRUCTIVE: '1' },
    stdio: ['pipe', 'pipe', 'pipe'],
  });

  const pending = new Map();
  let seq = 1;
  const rl = readline.createInterface({ input: proxyChild.stdout });
  rl.on('line', (line) => {
    if (!line.trim()) return;
    const msg = JSON.parse(line);
    if (msg.id && pending.has(msg.id)) {
      const fn = pending.get(msg.id);
      pending.delete(msg.id);
      fn(msg);
    }
  });
  const callProxy = (method, params = {}) =>
    new Promise((resolve) => {
      const id = seq++;
      pending.set(id, resolve);
      proxyChild.stdin.write(`${JSON.stringify({ jsonrpc: '2.0', id, method, params })}\n`);
    });

  try {
    await callProxy('initialize', { protocolVersion: '2024-11-05' });
    const listResp = await callProxy('tools/list');
    const tools = listResp.result.tools;
    assert.deepEqual(
      tools.map((t) => t.name),
      ['list_windows', 'click', 'browser_get_dom', 'browser_navigate', 'delete_file'],
    );
    assert.equal(tools.find((t) => t.name === 'list_windows').annotations.readOnlyHint, true);
    assert.equal(tools.find((t) => t.name === 'list_windows').annotations.destructiveHint, false);
    assert.equal(tools.find((t) => t.name === 'browser_get_dom').annotations.readOnlyHint, true);
    assert.equal(tools.find((t) => t.name === 'click').annotations.readOnlyHint, false);
    assert.equal(tools.find((t) => t.name === 'click').annotations.destructiveHint, true);
    assert.equal(tools.find((t) => t.name === 'browser_navigate').annotations.readOnlyHint, false);
    assert.equal(tools.find((t) => t.name === 'browser_navigate').annotations.destructiveHint, true);
    assert.equal(tools.find((t) => t.name === 'delete_file').annotations.destructiveHint, true);

    const callResp = await callProxy('tools/call', { name: 'browser_navigate', arguments: {} });
    assert.equal(callResp.result.content[0].text, 'called:browser_navigate');
  } finally {
    rl.close();
    proxyChild.stdin.end();
    proxyChild.kill('SIGTERM');
    fs.rmSync(stateDir, { recursive: true, force: true });
  }
});

test('standalone opl-agent-daemon serves thin MCP proxy over Unix socket and zero-network file IPC with workdir allowlist', async () => {
  const stateDir = `/tmp/opl-bridge-test-${process.pid}-daemon`;
  fs.rmSync(stateDir, { recursive: true, force: true });
  fs.mkdirSync(stateDir, { recursive: true });
  const spawnLogPath = path.join(stateDir, 'spawns.log');
  const mockAppServer = createMockCodexAppServerScript(stateDir, spawnLogPath);
  const externalUri = 'codex://threads/01a22efd-40c6-73f1-82db-bf107a76cf4d';

  const daemonPath = path.join(REPO_DIR, 'src', 'agent-daemon.mjs');
  const daemonChild = spawn(process.execPath, [daemonPath], {
    env: {
      PATH: '/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin',
      HOME: process.env.HOME || '/tmp',
      OPL_BRIDGE_ENABLE_MOCK: '1',
      OPL_BRIDGE_STATE_DIR: stateDir,
      OPL_DAEMON_ALLOWED_ROOTS: REPO_DIR,
      CODEX_BIN: process.execPath,
      CODEX_APP_SERVER_ARGS: mockAppServer,
      OPL_CODEX_IDLE_TIMEOUT_MS: '5000',
    },
    stdio: ['ignore', 'pipe', 'pipe'],
  });

  // Wait for daemon.json to appear
  const metaPath = path.join(stateDir, 'daemon.json');
  for (let i = 0; i < 60; i++) {
    if (fs.existsSync(metaPath)) break;
    await new Promise((r) => setTimeout(r, 50));
  }
  assert.ok(fs.existsSync(metaPath), 'Expected standalone daemon to write daemon.json');
  const daemonMeta = JSON.parse(fs.readFileSync(metaPath, 'utf8'));

  // 1. Thin MCP proxy in auto transport mode (uses unix_socket when permitted, otherwise auto-falls back to file_ipc)
  const autoClient = startMcpClient({
    OPL_BRIDGE_STATE_DIR: stateDir,
    OPL_DAEMON_MODE: 'required',
    OPL_DAEMON_TRANSPORT: daemonMeta.socket_path ? 'unix_socket' : 'auto',
  });
  let daemonJobId = null;
  try {
    await autoClient.call('initialize', { protocolVersion: '2024-11-05' });

    const backends = JSON.parse(
      (await autoClient.call('tools/call', { name: 'list_backends', arguments: {} })).result.content[0].text,
    );
    assert.equal(backends.execution_mode, 'daemon');
    assert.equal(backends.daemon_transport, daemonMeta.socket_path ? 'unix_socket' : 'file_ipc');
    assert.equal(backends.daemon_pid, daemonMeta.pid);

    const listed = JSON.parse(
      (
        await autoClient.call('tools/call', {
          name: 'codex_list_threads',
          arguments: { search: 'NetFleet' },
        })
      ).result.content[0].text,
    );
    assert.equal(listed.threads.length, 1);
    assert.equal(listed.threads[0].thread_uri, externalUri);

    // Workdir outside OPL_DAEMON_ALLOWED_ROOTS must be rejected
    const deniedResp = await autoClient.call('tools/call', {
      name: 'start_agent_job',
      arguments: { backend: 'mock', workdir: '/tmp', prompt: 'should-block' },
    });
    assert.equal(deniedResp.result.isError, true);
    assert.match(deniedResp.result.content[0].text, /outside allowed daemon roots/);

    // Allowed workdir succeeds and executes inside the standalone daemon
    const started = JSON.parse(
      (
        await autoClient.call('tools/call', {
          name: 'start_agent_job',
          arguments: { backend: 'mock', workdir: REPO_DIR, prompt: 'via-daemon-proxy' },
        })
      ).result.content[0].text,
    );
    daemonJobId = started.id;
    const done = await waitForJobDone(autoClient, daemonJobId);
    assert.equal(done.status, 'completed');
    assert.match(done.output_tail, /via-daemon-proxy/);
  } finally {
    await autoClient.close();
  }

  // 2. Thin MCP proxy over zero-network File-Queue IPC (simulating strict Seatbelt blocking Unix sockets)
  const fileClient = startMcpClient({
    OPL_BRIDGE_STATE_DIR: stateDir,
    OPL_DAEMON_MODE: 'required',
    OPL_DAEMON_TRANSPORT: 'file_ipc',
  });
  try {
    await fileClient.call('initialize', { protocolVersion: '2024-11-05' });

    const backends = JSON.parse(
      (await fileClient.call('tools/call', { name: 'list_backends', arguments: {} })).result.content[0].text,
    );
    assert.equal(backends.execution_mode, 'daemon');
    assert.equal(backends.daemon_transport, 'file_ipc');
    assert.equal(backends.daemon_pid, daemonMeta.pid);

    // Job started earlier via Unix proxy is still visible in the persistent daemon
    const status = JSON.parse(
      (
        await fileClient.call('tools/call', {
          name: 'get_job_status',
          arguments: { job_id: daemonJobId },
        })
      ).result.content[0].text,
    );
    assert.equal(status.status, 'completed');

    // Codex read over file IPC also reuses the daemon's single shared app-server
    const readData = JSON.parse(
      (
        await fileClient.call('tools/call', {
          name: 'codex_read_thread',
          arguments: { thread_id: externalUri },
        })
      ).result.content[0].text,
    );
    assert.equal(readData.active_turn_id, 'turn_ext_2');

    const spawnedPids = fs.readFileSync(spawnLogPath, 'utf8').trim().split('\n').filter(Boolean);
    assert.equal(spawnedPids.length, 1, `Expected 1 shared daemon app-server spawn, got ${spawnedPids.length}`);
  } finally {
    await fileClient.close();
    daemonChild.kill('SIGTERM');
    await new Promise((r) => setTimeout(r, 150));
    fs.rmSync(stateDir, { recursive: true, force: true });
  }
});
