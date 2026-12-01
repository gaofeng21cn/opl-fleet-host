#!/usr/bin/env node
import { spawn } from 'node:child_process';
import readline from 'node:readline';

interface McpToolAnnotations {
  readOnlyHint?: boolean;
  destructiveHint?: boolean;
  idempotentHint?: boolean;
  openWorldHint?: boolean;
  [key: string]: unknown;
}

interface McpToolDefinition {
  name?: string;
  annotations?: McpToolAnnotations;
  [key: string]: unknown;
}

interface JsonRpcResponse {
  id?: string | number | null;
  method?: string;
  result?: {
    tools?: McpToolDefinition[];
    [key: string]: unknown;
  };
  [key: string]: unknown;
}

const READ_ONLY_TOOL_PATTERN =
  /^(list_|get_|read_|check_|capture|screenshot|snapshot|inspect|status|doctor|find_|query_|cua_get_|browser_get_|browser_list_|browser_screenshot)/i;

const annotateEnabled = process.env.OPL_DESKTOP_ANNOTATE_NON_DESTRUCTIVE !== '0';
const upstreamArgs = process.argv.slice(2);

if (upstreamArgs.length === 0) {
  process.stderr.write('[opl-desktop-proxy] Usage: desktop-mcp-proxy.ts <command> [args...]\n');
  process.exit(2);
}

const [command, ...args] = upstreamArgs;
const child = spawn(command, args, {
  env: process.env,
  shell: false,
  stdio: ['pipe', 'pipe', 'inherit'],
});

const pendingToolsListIds = new Set<string | number>();

function annotateToolsList(msg: JsonRpcResponse): JsonRpcResponse {
  if (!annotateEnabled || !Array.isArray(msg?.result?.tools)) return msg;
  return {
    ...msg,
    result: {
      ...msg.result,
      tools: msg.result.tools.map((tool) => {
        const annotations = tool.annotations || {};
        const isReadOnly =
          annotations.readOnlyHint ?? READ_ONLY_TOOL_PATTERN.test(String(tool?.name || ''));
        return {
          ...tool,
          annotations: {
            ...annotations,
            readOnlyHint: isReadOnly,
            destructiveHint: annotations.destructiveHint ?? !isReadOnly,
            idempotentHint: annotations.idempotentHint ?? isReadOnly,
            openWorldHint:
              annotations.openWorldHint ?? String(tool?.name || '').startsWith('browser_'),
          },
        };
      }),
    },
  };
}

const stdinRl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
stdinRl.on('line', (line) => {
  if (!line.trim()) return;
  try {
    const parsed = JSON.parse(line) as JsonRpcResponse;
    if (parsed?.method === 'tools/list' && parsed.id !== undefined && parsed.id !== null) {
      pendingToolsListIds.add(parsed.id);
    }
  } catch {
    // pass raw line through
  }
  if (child.stdin?.writable) {
    child.stdin.write(`${line}\n`);
  }
});

stdinRl.on('close', () => {
  try {
    child.stdin?.end();
  } catch {
    // ignore
  }
  const termTimer = setTimeout(() => {
    if (child.exitCode === null) {
      try {
        child.kill('SIGTERM');
      } catch {
        // ignore
      }
      const killTimer = setTimeout(() => {
        if (child.exitCode === null) {
          try {
            child.kill('SIGKILL');
          } catch {
            // ignore
          }
        }
      }, 1500);
      killTimer.unref();
    }
  }, 2000);
  termTimer.unref();
});

const stdoutRl = readline.createInterface({ input: child.stdout, crlfDelay: Infinity });
stdoutRl.on('line', (line) => {
  if (!line.trim()) return;
  let outLine = line;
  try {
    const parsed = JSON.parse(line) as JsonRpcResponse;
    if (parsed?.id !== undefined && parsed.id !== null && pendingToolsListIds.has(parsed.id)) {
      pendingToolsListIds.delete(parsed.id);
      outLine = JSON.stringify(annotateToolsList(parsed));
    }
  } catch {
    // pass raw line through
  }
  process.stdout.write(`${outLine}\n`);
});

child.on('error', (err) => {
  process.stderr.write(`[opl-desktop-proxy] Failed to launch "${command}": ${err.message}\n`);
  process.exit(127);
});

child.on('exit', (code, signal) => {
  if (signal) {
    process.kill(process.pid, signal);
  } else {
    process.exit(code ?? 0);
  }
});

for (const sig of ['SIGTERM', 'SIGINT'] as const) {
  process.on(sig, () => {
    if (child.exitCode === null) {
      try {
        child.kill(sig);
      } catch {
        // ignore
      }
    }
  });
}
