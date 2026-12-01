<p align="center"><strong>English</strong> | <a href="README.zh-CN.md">中文</a></p>

# OPL Gemini Mac Bridge

**Zero-dependency Local MCP bridge for Gemini for Mac (Task Mode)—giving Gemini background macOS desktop control and persistent local coding agent dispatch via `codex app-server`, Claude Code, and Antigravity CLI.**

The bridge ships as two cleanly separated Local MCP servers (enable one or both):

- **`OPL Desktop Control` (Background macOS & Browser Automation)**: Launches [Cua Driver](https://github.com/trycua/cua/blob/main/libs/cua-driver/README.md) by default for desktop and CDP browser tools, with automatic fallback to DeepSeek Harness `dsh --profile cua-mcp`. Read-only tools are marked as read-only, while actions that can change application state remain marked as potentially destructive.
- **`OPL Agent Runner` (Local Coding Agent Dispatcher)**:
  - **Codex through `codex app-server`**: Concurrent jobs share a local app-server process that retires after idle time. It stores persistent threads in the active `CODEX_HOME` (normally `~/.codex`), returns `codex://threads/<id>`, and supports `thread_id`, `model`, and `reasoning_effort`. The bridge starts its own app-server process. Codex Desktop can show the thread when it reads the same `CODEX_HOME`.
  - **DeepSeek Harness (`dsh`), Claude Code & Antigravity**: `dsh` runs through `dsh --profile <profile>` (default `headless`); all backends return a task number immediately so long runs do not hold the MCP request open.
  - **Restart-safe job persistence**: Job metadata and logs persist on disk and reload automatically across MCP restarts.
  - **Chinese task descriptions**: Tool titles and guidance are written in Chinese so Gemini can show people a clear task summary. MCP annotations are hints and do not grant filesystem, network, or application permissions.

## Prerequisites

- macOS (Apple Silicon or Intel, macOS 14+ recommended) with **Node.js `>= 20`**
- At least one local task CLI installed (`codex`, `dsh`, `claude`, or `agy`)
- For background desktop control, follow the official [Cua Driver installation guide](https://github.com/trycua/cua/blob/main/libs/cua-driver/README.md) (MIT) or install Cua Spaces (macOS 26+), then run `cua-driver permissions grant` and `cua-driver permissions status`.

## Quick Start (3 Steps)

### Step 1: Run the environment doctor

Clone the repository and run the environment check:

```bash
git clone https://github.com/gaofeng21cn/opl-gemini-mac-bridge.git
cd opl-gemini-mac-bridge
npm run doctor
```

`doctor` checks local paths for `cua-driver`, `dsh`, `codex`, `claude`, and `agy`, verifies the non-interactive `/bin/sh -c` MCP handshake and tool annotations, and prints ready-to-paste Gemini for Mac configs.

### Step 2: Add both Local MCP servers in Gemini for Mac

1. Open **Gemini for Mac** and switch to **Task Mode** (`⌘.`).
2. Go to **Customize → Connectors → + Add custom app → Local MCP** (or **Settings → Connected Apps → + Add Custom App → Local MCP**).
3. Add each server with its matching script:

| Field | MCP #1 (Desktop Control) | MCP #2 (Coding Agent Runner) |
| --- | --- | --- |
| **Server Name** | `OPL Desktop Control` | `OPL Agent Runner` |
| **Description** | `后台操控 Mac 桌面和浏览器；优先使用 Cua Driver` | `用中文把任务交给本机 Codex、DSH、Claude Code 或 Antigravity` |
| **Command** | `<repo-path>/bin/desktop-mcp.sh` | `<repo-path>/bin/agent-runner-mcp.sh` |
| **Sandbox** | Start with `Default mode`; grant driver access if macOS asks | `Custom Access`: allow the target workspace and the selected agent's configuration and state directories. Enable **Network** only for backends that need it. |
| **Approvals** | Review desktop actions in the Gemini approval controls | Review the Chinese task summary and set approvals according to your workflow |

### Step 3: Verify and apply guardrails

Start a **new** Task Mode chat in Gemini and ask:

```text
请用中文告诉我本机已经安装了哪些任务助手，以及当前能否查看任务进度。
```

Recommended companion guides:

- [System Prompt & Stop Conditions (ZH)](profiles/gemini-system-prompt.md)
- [Local Automation Safety Checklist (ZH)](profiles/safety-checklist.md)

## Everyday Workflows & CLI Helper

| Goal | How |
| --- | --- |
| **Inspect all local Codex threads** | Call `codex_list_threads` (filter by `cwd`, `search`, `archived`, with loaded state) and `codex_read_thread` (read-only status, `active_turn_id`, and recent turns without acquiring a writer lock). |
| **Steer or interrupt an active Codex turn** | Call `codex_steer_thread` (`turn/steer`) to inject live instructions into a running turn, or `codex_interrupt_thread` (`turn/interrupt`) to stop it (both auto-detect `active_turn_id`). |
| **Manage Codex thread lifecycle** | Call `codex_manage_thread` with `action`: `rename`, `archive`, `unarchive`, `fork`, or `unsubscribe`. |
| **Run a Codex task visible in Codex Desktop** | Ask Gemini in Chinese to work in the target project. The returned `codex://threads/<id>` can be opened in Codex Desktop when both applications use the same `CODEX_HOME`. |
| **Resume or sync an existing Codex thread** | Pass `thread_id: "codex://threads/<id>"` (or raw UUID) to `start_agent_job`. |
| **Sync a message from terminal** | Run `npm run sync:codex -- --thread codex://threads/<id> --cwd <repo> --message-file <file>`. |
| **Fall back to legacy `codex exec`** | Set `OPL_CODEX_MODE=exec` in the runner environment. |
| **Pin desktop automation backend** | Set `OPL_DESKTOP_BACKEND=cua` or `OPL_DESKTOP_BACKEND=dsh` (default: `auto`). |

## Environment Variables

| Variable | Default | Purpose |
| --- | --- | --- |
| `CODEX_BIN` / `CLAUDE_BIN` / `AGY_BIN` | Auto-detected | Explicit absolute path to each coding CLI |
| `CUA_DRIVER_BIN` / `DSH_BIN` | Auto-detected | Explicit path to the desktop automation backend |
| `OPL_CODEX_MODE` | `app-server` | Set to `exec` to fall back to headless `codex exec` |
| `OPL_CODEX_IDLE_TIMEOUT_MS` | `120000` | Idle TTL (ms) before the shared `codex app-server` process auto-exits |
| `OPL_BRIDGE_MAX_CONCURRENT` | `32` | Maximum concurrent running agent jobs |
| `OPL_BRIDGE_MAX_HISTORY` | `200` | Sliding retention cap for completed job metadata and logs |
| `OPL_BRIDGE_STATE_DIR` | `/tmp/opl-gemini-mac-bridge` | Persistent directory for job metadata, logs, and daemon IPC |
| `OPL_DAEMON_MODE` | `auto` | Thin MCP proxy mode: `auto` (use running daemon, fallback local), `required`, or `off` |
| `OPL_DAEMON_TRANSPORT` | `auto` | Daemon IPC transport: `auto` (Unix socket → file-queue IPC fallback), `unix_socket`, or `file_ipc` |
| `OPL_DAEMON_ALLOWED_ROOTS` | Unset (all) | Colon-separated allowed absolute workspace roots enforced by `opl-agent-daemon` |
| `OPL_DESKTOP_BACKEND` | `auto` | Desktop backend preference: `auto`, `cua`, or `dsh` |

### Bypassing Gemini's Double Sandbox (Recommended: Standalone Daemon)

Run `opl-agent-daemon` outside Gemini's process tree via macOS `launchd` so Codex/Claude/Git inherit your full user network, `~/.codex`, and SSH permissions while the MCP server stays a thin proxy:

```bash
OPL_DAEMON_ALLOWED_ROOTS="$HOME/workspace" npm run daemon:install
npm run daemon:status
```

The thin MCP proxy automatically connects over Unix Domain Socket (`/tmp/opl-gemini-mac-bridge/daemon.sock`) and falls back to zero-network file-queue IPC (`/tmp/opl-gemini-mac-bridge/ipc/`) if Gemini's Seatbelt sandbox blocks sockets.

## Troubleshooting

| Symptom | Cause & Fix |
| --- | --- |
| **Too many permission prompts** | Reload the Local MCP and start a new conversation so Gemini reads the latest tool titles and annotations. Read-only operations can be approved separately from actions that change files or applications. Annotations describe tools and do not replace Gemini's permission controls. |
| **Codex logs show `ERROR: Reconnecting... waiting for network`** | The Local MCP sandbox is blocking outbound network. Enable **Network** under **Sandbox → Custom Access**. |
| **Dispatched Codex tasks do not appear in Codex Desktop** | Check the returned thread URI, the bridge process's `CODEX_HOME`, and the desktop's `CODEX_HOME`. The bridge starts a local `codex app-server` process and writes to that profile's persistent thread store. |
| **`thread/resume failed: already has an active writer`** | Codex Desktop holds a process-level writer lease on loaded threads. Either start a fresh persistent thread (omit `thread_id`) or fully quit Codex Desktop before resuming externally. |
| **Only Codex/Claude/Agy tools appear, no desktop control** | Ensure `OPL Desktop Control` points to `bin/desktop-mcp.sh` and `OPL Agent Runner` points to `bin/agent-runner-mcp.sh`. |

## Maintenance & Tests

```bash
npm run doctor
npm test
```

## License

MIT — zero external runtime npm dependencies; built solely on Node.js standard library modules.
