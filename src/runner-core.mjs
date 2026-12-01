import fs from 'node:fs';
import path from 'node:path';
import { getBackendStatusList } from './backends.mjs';

function parseAllowedRoots(raw = process.env.OPL_DAEMON_ALLOWED_ROOTS) {
  if (!raw || typeof raw !== 'string') return [];
  return raw
    .split(':')
    .map((entry) => entry.trim())
    .filter(Boolean)
    .map((entry) => {
      try {
        return fs.realpathSync(entry);
      } catch {
        return path.resolve(entry);
      }
    });
}

export function assertAllowedWorkdir(workdir, allowedRoots = parseAllowedRoots()) {
  if (!workdir || allowedRoots.length === 0) return;
  let resolved;
  try {
    resolved = fs.realpathSync(workdir);
  } catch {
    resolved = path.resolve(workdir);
  }
  const ok = allowedRoots.some(
    (root) => resolved === root || resolved.startsWith(`${root}${path.sep}`),
  );
  if (!ok) {
    throw new Error(
      `workdir "${workdir}" is outside allowed daemon roots (${allowedRoots.join(', ')}). Update OPL_DAEMON_ALLOWED_ROOTS to permit it.`,
    );
  }
}

export async function executeRunnerTool(jobManager, name, args = {}, { allowedRoots } = {}) {
  const roots = allowedRoots ?? parseAllowedRoots();
  switch (name) {
    case 'list_backends':
      return { backends: getBackendStatusList() };
    case 'start_agent_job':
      assertAllowedWorkdir(args.workdir, roots);
      return jobManager.startJob({
        backend: args.backend,
        workdir: args.workdir,
        prompt: args.prompt,
        sandbox: args.sandbox,
        model: args.model,
        reasoningEffort: args.reasoning_effort,
        threadId: args.thread_id,
        profile: args.profile,
        timeoutSec: args.timeout_sec,
      });
    case 'get_job_status':
      return jobManager.getJobStatus(args.job_id, args.tail_lines ?? 30);
    case 'get_job_output':
      return jobManager.getJobOutput(args.job_id, {
        tailLines: args.tail_lines ?? 200,
        includeGitDiff: Boolean(args.include_git_diff),
      });
    case 'list_jobs':
      return { jobs: jobManager.listJobs(args.limit ?? 20) };
    case 'cancel_job':
      return jobManager.cancelJob(args.job_id);
    case 'codex_list_threads':
      return jobManager.listCodexThreads({
        cwd: args.cwd,
        searchTerm: args.search,
        archived: args.archived,
        limit: args.limit ?? 20,
        cursor: args.cursor,
        sortKey: args.sort_key,
        sortDirection: args.sort_direction,
        includeLoaded: args.include_loaded ?? true,
      });
    case 'codex_read_thread':
      return jobManager.readCodexThread(args.thread_id, {
        includeTurns: args.include_turns ?? true,
        maxTurns: args.max_turns ?? 10,
        maxCharsPerItem: args.max_chars_per_item ?? 2000,
      });
    case 'codex_steer_thread':
      return jobManager.steerCodexThread(args.thread_id, {
        prompt: args.prompt,
        expectedTurnId: args.expected_turn_id,
      });
    case 'codex_interrupt_thread':
      return jobManager.interruptCodexThread(args.thread_id, {
        turnId: args.turn_id,
      });
    case 'codex_manage_thread':
      if (args.action === 'fork' && args.cwd) {
        assertAllowedWorkdir(args.cwd, roots);
      }
      return jobManager.manageCodexThread(args.action, args.thread_id, {
        name: args.name,
        cwd: args.cwd,
        model: args.model,
        sandbox: args.sandbox,
        lastTurnId: args.last_turn_id,
        beforeTurnId: args.before_turn_id,
      });
    default:
      throw new Error(`Unknown tool: ${name}`);
  }
}
