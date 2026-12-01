import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { resolveBackendGatewayOverrides } from './gateway-env.ts';

const REAL_HOME = process.env.OPL_USER_HOME || os.homedir();

export type BuiltinBackendId = 'codex' | 'dsh' | 'claude' | 'agy';
export type BackendId = BuiltinBackendId | 'mock';

export interface BackendCommandParams {
  workdir: string;
  prompt: string;
  sandbox?: string;
  model?: string;
  reasoningEffort?: string;
  profile?: string;
  extraArgs?: string[];
}

export interface BuildCommandInput extends BackendCommandParams {
  binary: string;
}

export interface ResolvedBackendCommand {
  binary: string;
  args: string[];
  cwd: string;
  stdin?: string;
  env?: Record<string, string>;
}

export interface BackendDefinition {
  id: BuiltinBackendId;
  label: string;
  envVar: string;
  binaryName: string;
  description: string;
  buildCommand(input: BuildCommandInput): ResolvedBackendCommand;
}

export interface BackendStatus {
  id: string;
  label: string;
  description: string;
  available: boolean;
  binary_path: string | null;
  env_override: string;
}

function candidatePathsFor(name: string, extraCandidates: string[] = []): string[] {
  const homes = new Set([REAL_HOME, os.homedir()].filter(Boolean));
  const candidates: string[] = [];

  for (const h of homes) {
    candidates.push(
      path.join(h, '.local', 'bin', name),
      path.join(h, '.npm-global', 'bin', name),
      path.join(h, '.volta', 'bin', name),
      path.join(h, '.asdf', 'shims', name),
      path.join(h, 'bin', name),
    );
  }

  candidates.push(
    `/opt/homebrew/bin/${name}`,
    `/usr/local/bin/${name}`,
    ...extraCandidates,
  );

  const pathDirs = (process.env.PATH || '').split(':').filter(Boolean);
  for (const dir of pathDirs) {
    candidates.push(path.join(dir, name));
  }

  return [...new Set(candidates)];
}

function isExecutable(filePath: string): boolean {
  try {
    fs.accessSync(filePath, fs.constants.X_OK);
    const stat = fs.statSync(filePath);
    return stat.isFile();
  } catch {
    return false;
  }
}

export function resolveExecutable(
  envVar: string,
  name: string,
  extraCandidates: string[] = [],
): string | null {
  const fromEnv = process.env[envVar];
  if (fromEnv && isExecutable(fromEnv)) {
    return fromEnv;
  }

  for (const candidate of candidatePathsFor(name, extraCandidates)) {
    if (isExecutable(candidate)) {
      return candidate;
    }
  }
  return null;
}

export const BACKENDS: Record<BuiltinBackendId, BackendDefinition> = {
  codex: {
    id: 'codex',
    label: 'OpenAI Codex (codex app-server)',
    envVar: 'CODEX_BIN',
    binaryName: 'codex',
    description:
      'Persistent Codex thread automation via `codex app-server` (visible in Codex Desktop / OPL App; supports resuming `codex://threads/<id>` and `reasoning_effort`). Set OPL_CODEX_MODE=exec to fall back to `codex exec`.',
    buildCommand({ binary, prompt, workdir, sandbox, model, reasoningEffort, extraArgs }) {
      const effectiveSandbox = sandbox || 'workspace-write';
      const args = ['exec', '--cd', workdir, '--sandbox', effectiveSandbox];
      if (model) {
        args.push('--model', model);
      }
      if (reasoningEffort) {
        args.push('-c', `model_reasoning_effort="${reasoningEffort}"`);
      }
      if (Array.isArray(extraArgs) && extraArgs.length > 0) {
        args.push(...extraArgs);
      }
      args.push(prompt);
      return { binary, args, cwd: workdir };
    },
  },
  dsh: {
    id: 'dsh',
    label: 'DeepSeek Harness CLI (dsh --profile headless)',
    envVar: 'DSH_BIN',
    binaryName: 'dsh',
    description:
      'Non-interactive DeepSeek Harness execution via `dsh --profile <profile> -` (defaults to `headless`, override via `profile` or `OPL_DSH_AGENT_PROFILE`).',
    buildCommand({ binary, prompt, workdir, profile, extraArgs }) {
      const targetProfile = profile || process.env.OPL_DSH_AGENT_PROFILE || 'headless';
      const args = ['--profile', targetProfile];
      if (Array.isArray(extraArgs) && extraArgs.length > 0) {
        args.push(...extraArgs);
      }
      args.push('-');
      return { binary, args, cwd: workdir, stdin: prompt };
    },
  },
  claude: {
    id: 'claude',
    label: 'Claude Code CLI (claude -p)',
    envVar: 'CLAUDE_BIN',
    binaryName: 'claude',
    description: 'Non-interactive coding & analysis via `claude -p`.',
    buildCommand({ binary, prompt, workdir, model, extraArgs }) {
      const args = ['-p', prompt, '--output-format', 'text'];
      if (model) {
        args.push('--model', model);
      }
      if (Array.isArray(extraArgs) && extraArgs.length > 0) {
        args.push(...extraArgs);
      }
      return { binary, args, cwd: workdir };
    },
  },
  agy: {
    id: 'agy',
    label: 'Antigravity CLI (agy)',
    envVar: 'AGY_BIN',
    binaryName: 'agy',
    description: 'Antigravity CLI engineering runner.',
    buildCommand({ binary, prompt, workdir, model, extraArgs }) {
      const args = [`--print=${prompt}`, '--output-format', 'text'];
      if (model) {
        args.push('--model', model);
      }
      if (Array.isArray(extraArgs) && extraArgs.length > 0) {
        args.push(...extraArgs);
      }
      return { binary, args, cwd: workdir };
    },
  },
};

export function getBackendStatusList(): BackendStatus[] {
  const list: BackendStatus[] = Object.values(BACKENDS).map((b) => {
    const resolved = resolveExecutable(b.envVar, b.binaryName);
    return {
      id: b.id,
      label: b.label,
      description: b.description,
      available: Boolean(resolved),
      binary_path: resolved,
      env_override: b.envVar,
    };
  });

  if (process.env.OPL_BRIDGE_ENABLE_MOCK === '1') {
    list.push({
      id: 'mock',
      label: 'Mock Test Backend',
      description: 'Internal test backend enabled via OPL_BRIDGE_ENABLE_MOCK=1.',
      available: true,
      binary_path: process.execPath,
      env_override: 'OPL_BRIDGE_ENABLE_MOCK',
    });
  }

  return list;
}

export function resolveBackendCommand(
  backendId: string,
  params: BackendCommandParams,
): ResolvedBackendCommand {
  if (backendId === 'mock' && process.env.OPL_BRIDGE_ENABLE_MOCK === '1') {
    const mode = params.prompt.startsWith('SLEEP:')
      ? Number(params.prompt.split(':')[1]) || 5
      : 0;
    const script =
      mode > 0
        ? `console.log("mock started"); setTimeout(() => { console.log("mock done"); }, ${mode * 1000});`
        : `console.log("mock echo: " + process.env.MOCK_PROMPT);`;
    return {
      binary: process.execPath,
      args: ['-e', script],
      cwd: params.workdir,
      env: { MOCK_PROMPT: params.prompt },
    };
  }

  const backend = (BACKENDS as Record<string, BackendDefinition | undefined>)[backendId];
  if (!backend) {
    throw new Error(
      `Unsupported backend "${backendId}". Supported: ${Object.keys(BACKENDS).join(', ')}`,
    );
  }

  const binary = resolveExecutable(backend.envVar, backend.binaryName);
  if (!binary) {
    throw new Error(
      `Backend "${backendId}" binary ("${backend.binaryName}") was not found. ` +
        `Install it or set ${backend.envVar} to its absolute path.`,
    );
  }

  const gateway = resolveBackendGatewayOverrides(backendId);
  const mergedExtraArgs = [
    ...(gateway.extraArgs || []),
    ...(Array.isArray(params.extraArgs) ? params.extraArgs : []),
  ];
  const cmd = backend.buildCommand({
    binary,
    ...params,
    extraArgs: mergedExtraArgs,
  });
  return {
    ...cmd,
    env: {
      ...(gateway.env || {}),
      ...(cmd.env || {}),
    },
  };
}
