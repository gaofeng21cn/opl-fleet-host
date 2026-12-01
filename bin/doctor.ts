#!/usr/bin/env node
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { getBackendStatusList, resolveExecutable } from '../src/backends.ts';
import { inspectGatewayConfig } from '../src/gateway-env.ts';
import { pingDaemon } from '../src/daemon-client.ts';

interface SafeCommandResult {
  ok: boolean;
  status: number | null;
  stdout: string;
  stderr: string;
}

interface HandshakeResult {
  ok: boolean;
  serverName?: string;
  serverVersion?: string;
  toolCount?: number;
  readOnlyCount?: number;
  nonDestructiveCount?: number;
  error?: string;
}

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const REPO_DIR = path.resolve(__dirname, '..');
const USER_HOME = process.env.OPL_USER_HOME || os.homedir();

function runSafe(cmd: string, args: string[] = [], timeout = 4000): SafeCommandResult {
  const res = spawnSync(cmd, args, {
    encoding: 'utf8',
    timeout,
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  return {
    ok: res.status === 0,
    status: res.status,
    stdout: (res.stdout || '').trim(),
    stderr: (res.stderr || '').trim(),
  };
}

function testNonInteractiveMcpHandshake(scriptPath: string): HandshakeResult {
  const initPayload = JSON.stringify({
    jsonrpc: '2.0',
    id: 1,
    method: 'initialize',
    params: {
      protocolVersion: '2024-11-05',
      capabilities: {},
      clientInfo: { name: 'opl-doctor', version: '0.2.0' },
    },
  });
  const listPayload = JSON.stringify({
    jsonrpc: '2.0',
    id: 2,
    method: 'tools/list',
    params: {},
  });

  const res = spawnSync('/bin/sh', ['-c', `"${scriptPath}"`], {
    input: `${initPayload}\n${listPayload}\n`,
    encoding: 'utf8',
    timeout: 6000,
    env: {
      PATH: `${USER_HOME}/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin`,
      HOME: USER_HOME || '/tmp',
    },
  });

  if (res.status !== 0 && !res.stdout) {
    return { ok: false, error: res.stderr || `exit ${res.status}` };
  }

  const lines = (res.stdout || '').split('\n').filter(Boolean);
  try {
    const parsed = lines.map((l) => JSON.parse(l) as Record<string, unknown>);
    const initResp = parsed.find((m) => m.id === 1);
    const listResp = parsed.find((m) => m.id === 2);
    const initResult = initResp?.result as { serverInfo?: { name?: string; version?: string } } | undefined;
    const listResult = listResp?.result as {
      tools?: Array<{ annotations?: { readOnlyHint?: boolean; destructiveHint?: boolean } }>;
    } | undefined;
    const tools = listResult?.tools ?? [];
    const readOnlyCount = tools.filter((t) => t?.annotations?.readOnlyHint === true).length;
    const nonDestructiveCount = tools.filter((t) => t?.annotations?.destructiveHint === false).length;
    return {
      ok: Boolean(initResult?.serverInfo && tools.length > 0),
      serverName: initResult?.serverInfo?.name,
      serverVersion: initResult?.serverInfo?.version,
      toolCount: tools.length,
      readOnlyCount,
      nonDestructiveCount,
    };
  } catch (err) {
    return { ok: false, error: err instanceof Error ? err.message : String(err) };
  }
}

function formatNodeVersionStatus(ver: string): string {
  const parts = ver.replace(/^v/, '').split('.').map(Number);
  const major = parts[0] || 0;
  const minor = parts[1] || 0;
  if (major > 22 || (major === 22 && minor >= 18)) {
    return 'native TypeScript OK';
  }
  if (major === 22 && minor >= 6) {
    return 'compatible via --experimental-strip-types (recommend >= 22.18)';
  }
  return 'WARN: Node.js >= 22.18 required';
}

console.log('=== OPL Gemini Companion · Doctor ===\n');

const macVer = runSafe('/usr/bin/sw_vers', ['-productVersion']);
console.log(`macOS Version : ${macVer.ok ? macVer.stdout : 'unknown'}`);
console.log(`Node.js       : ${process.version} (${process.execPath}) [${formatNodeVersionStatus(process.version)}]`);
console.log(`Repo Path     : ${REPO_DIR}\n`);

console.log('1) 桌面操控（优先 cua-driver，缺省时使用 DSH）');
const cuaBin = resolveExecutable('CUA_DRIVER_BIN', 'cua-driver');
const dshBin = resolveExecutable('DSH_BIN', 'dsh');
console.log(`   - cua-driver (Recommended): ${cuaBin ? `FOUND (${cuaBin})` : 'NOT FOUND'}`);
if (cuaBin) {
  const doc = runSafe(cuaBin, ['permissions', 'status'], 6000);
  console.log(
    `     cua-driver permissions  : ${doc.ok ? doc.stdout.replace(/\s+/g, ' ') : `WARN (${doc.stderr || doc.stdout || 'run cua-driver permissions grant'})`}`,
  );
}
console.log(`   - dsh (Fallback cua-mcp)  : ${dshBin ? `FOUND (${dshBin})` : 'NOT FOUND'}`);
if (dshBin) {
  const ver = runSafe(dshBin, ['--version'], 4000);
  console.log(`     dsh version             : ${ver.ok ? ver.stdout : 'unknown'}`);
}

const daemonStatus = await pingDaemon();
const companionAppPath = '/Applications/Gemini Companion.app';
const companionInstalled = fs.existsSync(companionAppPath);
const companionRunning = runSafe('/usr/bin/pgrep', ['-x', 'GeminiCompanion']).ok;
console.log('\n2) 独立后台守护进程与状态栏伴侣（opl-agent-daemon · 规避双层沙盒）');
console.log(
  `   - Gemini Companion.app : ${companionInstalled ? 'INSTALLED' : 'NOT INSTALLED'} (${companionAppPath}) · ${companionRunning ? 'RUNNING' : 'NOT RUNNING'}`,
);
if (daemonStatus.running) {
  console.log(
    `   - daemon               : RUNNING (pid=${daemonStatus.pid}, transport=${daemonStatus.transport}, version=${daemonStatus.version})`,
  );
} else {
  console.log(
    '   - daemon               : NOT RUNNING (启动 Gemini Companion.app 或运行 npm run daemon:install 启用独立守护进程)',
  );
}

console.log('\n3) 本机任务助手（异步执行，Codex 使用 codex app-server）');
for (const b of getBackendStatusList()) {
  console.log(
    `   - ${b.id.padEnd(7)} : ${b.available ? `FOUND (${b.binary_path})` : `NOT FOUND (set ${b.env_override} or install)`}`,
  );
}

const gw = inspectGatewayConfig();
console.log('\n3b) OPL Gateway API Key 就绪检查（对齐 opl-dsh）');
console.log(`   - 配置文件               : ${gw.config_path} (${gw.config_exists ? 'FOUND' : '未创建'})`);
console.log(`   - 默认 Gateway 地址      : ${gw.default_base_url}`);
console.log(
  `   - claude (强制 Gateway)  : ${gw.claude_gateway_ready ? `READY (${gw.claude_base_url})` : 'BLOCKED（需配置 OPL_GATEWAY_CLAUDE_API_KEY 或 gateway.json）'}`,
);
console.log(
  `   - agy (Gateway 覆写)     : ${gw.agy_gateway_override ? `EXPLICIT (${gw.agy_base_url})` : '继承本机 Antigravity 桌面配置'}`,
);
console.log(
  `   - codex                  : ${gw.codex_gateway_override ? 'EXPLICIT API KEY' : '继承 ~/.codex/config.toml + 钥匙串（由 opl-dsh 配置）'}`,
);
console.log(`   - dsh                    : 继承 ~/.dsh OPL Gateway 账户`);

console.log('\n4) MCP 非交互启动检查');
const runnerScript = path.join(REPO_DIR, 'bin', 'agent-runner-mcp.sh');
const desktopScript = path.join(REPO_DIR, 'bin', 'desktop-mcp.sh');

for (const s of [runnerScript, desktopScript]) {
  try {
    fs.accessSync(s, fs.constants.X_OK);
  } catch {
    console.log(`   - WARN: ${s} is not executable (run chmod +x)`);
  }
}

const handshake = testNonInteractiveMcpHandshake(runnerScript);
if (handshake.ok) {
  console.log(
    `   - agent-runner-mcp.sh : PASS (server=${handshake.serverName}@${handshake.serverVersion}, tools=${handshake.toolCount}, nonDestructive=${handshake.nonDestructiveCount}/${handshake.toolCount})`,
  );
} else {
  console.log(`   - agent-runner-mcp.sh : FAIL (${handshake.error})`);
}

const desktopHandshake = testNonInteractiveMcpHandshake(desktopScript);
if (desktopHandshake.ok) {
  console.log(
    `   - desktop-mcp.sh      : PASS (server=${desktopHandshake.serverName}@${desktopHandshake.serverVersion}, tools=${desktopHandshake.toolCount}, readOnly=${desktopHandshake.readOnlyCount}, nonDestructive=${desktopHandshake.nonDestructiveCount}/${desktopHandshake.toolCount})`,
  );
} else {
  console.log(`   - desktop-mcp.sh      : FAIL (${desktopHandshake.error})`);
}

console.log('\n5) Gemini for Mac Local MCP 配置\n');
console.log('   [MCP #1] 桌面操控');
console.log('   - Server Name : OPL Desktop Control');
console.log('   - Description : Background macOS desktop & CDP browser control via Cua Driver');
console.log(`   - Command     : ${desktopScript}`);
console.log('   - Sandbox     : 先用 Default mode（若遇 socket EPERM 再切 Custom Access）\n');

console.log('   [MCP #2] 本机任务助手');
console.log('   - Server Name : OPL Agent Runner');
console.log('   - Description : Host-daemon runner for Codex (app-server), DSH, Antigravity, and Claude Code');
console.log(`   - Command     : ${runnerScript}`);
console.log('   - Sandbox     : Custom Access 放行 /tmp/opl-gemini-companion（走宿主机守护进程即可，目录由 OPL_DAEMON_ALLOWED_ROOTS 守卫）');
console.log('   - Approval    : 重载并新开对话后开启 Allow always\n');

if (!cuaBin) {
  console.log('Tip: Install Cua Spaces (recommended for macOS 26+) or standalone Cua Driver:');
  console.log('     /bin/bash -c "$(curl -fsSL https://cua.ai/driver/install.sh)"');
}
