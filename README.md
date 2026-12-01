<p align="center"><strong>English</strong> | <a href="README.zh-CN.md">中文</a></p>

# OPL Gemini Companion

**Zero-dependency local macOS companion suite for Gemini for Mac (Task Mode)—giving Gemini background desktop & browser control, a native macOS menu bar monitor, and a host daemon for multi-harness execution across Codex, DeepSeek Harness (DSH), Antigravity, and Claude Code.**

The suite consists of **1 native macOS menu bar app + 1 host LaunchAgent daemon + 2 decoupled Local MCP servers**:

- **`Gemini Companion.app` (macOS Menu Bar App)**: Ultra-lightweight native Swift app (`LSUIElement`, no Dock icon) unifying **Agent Daemon** and **Desktop Driver (Cua Driver / DSH)** status in one menu—showing live running jobs, recent tasks, 1-click daemon start/restart/stop, desktop permission triggers, and log access.
- **`opl-agent-daemon` (Host LaunchAgent)**: Runs outside Gemini's sandbox via Unix Socket + zero-network File-Queue IPC (authenticated by a 64-char random token), bypassing sandbox network blocks and directory restrictions cleanly.
- **`OPL Desktop Control` (Local MCP #1 — Desktop & Browser)**: Connects to [Cua Driver](https://github.com/trycua/cua/blob/main/libs/cua-driver/README.md) by default (both **background macOS app control** and **extensionless CDP browser control**), falling back to `dsh --profile cua-mcp`, wrapped by `src/desktop-mcp-proxy.mjs` to add `destructiveHint: false` annotations.
- **`OPL Agent Runner` (Local MCP #2 — Multi-Harness Dispatch)**:
  - **`codex`**: Multiplexed single-process **`codex app-server`** (with idle auto-reap), writing persistent `codex://threads/<id>` threads visible in Codex Desktop and OPL App; supports `thread_id` resume and `reasoning_effort` (`low`–`max`).
  - **`dsh` / `agy` / `claude`**: Async job dispatch with cross-restart persistence and built-in **OPL Gateway credential routing** (aligned with `opl-dsh`; fail-closed OPL Gateway enforcement for `claude` so it never falls back to personal `claude.ai` billing).

## Prerequisites

- macOS (Apple Silicon or Intel, macOS 14+ recommended) with **Node.js `>= 20`**
- At least one local coding CLI installed (`codex`, `dsh`, `agy`, or `claude`)
- For background desktop & browser control, follow the [Cua Driver installation guide](https://github.com/trycua/cua/blob/main/libs/cua-driver/README.md) (MIT) or install Cua Spaces (macOS 26+), then run `cua-driver permissions grant`.

## Quick Start (4 Steps)

### Step 1: Build and launch the menu bar companion (`Gemini Companion.app`)

`Gemini Companion.app` directly hosts `opl-agent-daemon` (so spawned agents inherit the `.app`'s macOS TCC permissions), enforces `OPL_DAEMON_ALLOWED_ROOTS="$HOME"` by default, and guides you through **Full Disk Access** on first launch:

```bash
npm run doctor
sh bin/build-menubar.sh --install && open "/Applications/Gemini Companion.app"
```

*(Headless / CLI-only alternative without the menu bar app: `OPL_DAEMON_ALLOWED_ROOTS="$HOME" npm run daemon:install`.)*

### Step 3: Configure OPL Gateway API keys (optional, aligned with `opl-dsh`)

- **`codex`**: Inherits `~/.codex/config.toml` + macOS Keychain configured via `opl-dsh`.
- **`dsh`**: Inherits `~/.dsh` OPL Gateway credentials natively.
- **`claude` (fail-closed) & `agy` (optional override)**: Create `~/.config/opl-gemini-companion/gateway.json` (`chmod 600`):

```json
{
  "base_url": "https://gateway.medopl.com/v1",
  "claude_api_key": "<your OPL Gateway Claude group API key>",
  "gemini_api_key": "<optional: your OPL Gateway Gemini group API key>"
}
```

Then run `npm run daemon:install` to reload the daemon and `npm run doctor` to verify readiness.

### Step 4: Add both Local MCP servers in Gemini for Mac

Open **Gemini for Mac → Task Mode (`⌘.`) → Customize → Connectors → + Add custom app → Local MCP**:

| Field | MCP #1 (Desktop & Browser) | MCP #2 (Multi-Harness Runner) |
| --- | --- | --- |
| **Server Name** | `OPL Desktop Control` | `OPL Agent Runner` |
| **Description** | `Background macOS desktop & CDP browser control via Cua Driver` | `Host-daemon runner for Codex (app-server), DSH, Antigravity, and Claude Code` |
| **Command** | `<repo-path>/bin/desktop-mcp.sh` | `<repo-path>/bin/agent-runner-mcp.sh` |
| **Sandbox** | Start with `Default mode` (`Custom Access` if socket `EPERM`) | `Custom Access`: grant `/tmp/opl-gemini-companion` to reach the host daemon |
| **Approvals** | Enable **Allow always** after reload | Enable **Allow always** in a new chat after reload |

## Maintenance & Tests

```bash
npm run doctor
npm test
node --test test/gateway-env.test.mjs
```

## License

MIT — zero external runtime npm dependencies; built solely on Node.js standard library and native macOS Swift/AppKit.
