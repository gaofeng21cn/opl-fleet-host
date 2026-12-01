<p align="center">
  <img src="assets/branding/opl-gemini-companion-logo.svg" alt="OPL Gemini Companion logo" width="132" />
</p>

<p align="center"><a href="./README.md">中文</a> | <strong>English</strong></p>

<h1 align="center">OPL Gemini Companion</h1>

<p align="center"><strong>Zero-runtime-dependency local macOS companion suite for Gemini for Mac (Task Mode)</strong></p>
<p align="center">Background desktop &amp; browser control · Native macOS menu bar · Native TypeScript host daemon · Multi-harness execution</p>

<p align="center">
  <img src="assets/branding/opl-gemini-companion-architecture.en.svg" alt="OPL Gemini Companion architecture diagram" width="100%" />
</p>

OPL Gemini Companion gives **Gemini for Mac (Task Mode)** background desktop & browser control, a native macOS menu bar monitor, and a host daemon for multi-harness execution across **Codex, DeepSeek Harness (DSH), Antigravity, and Claude Code**. Written in strict **TypeScript** and executed natively by Node.js (`>= 22.18`) with **zero external runtime npm dependencies**.

## Core Components

The suite consists of **1 native macOS menu bar app + 1 host daemon + 2 decoupled Local MCP servers**:

- **`Gemini Companion.app` (macOS Menu Bar App)**: Ultra-lightweight native Swift app (`LSUIElement`, no Dock icon) that directly hosts `opl-agent-daemon` (so spawned agents inherit the `.app`'s macOS TCC / Full Disk Access permissions) and unifies **Agent Daemon** and **Desktop Driver (Cua Driver / DSH)** status in one menu.
- **`opl-agent-daemon` (Host Daemon, `src/agent-daemon.ts`)**: Runs outside Gemini's sandbox via Unix Socket + zero-network File-Queue IPC (authenticated by a 64-char random token and protected by `OPL_DAEMON_ALLOWED_ROOTS`), bypassing sandbox network blocks and directory restrictions cleanly.
- **`OPL Desktop Control` (Local MCP #1 — Desktop & Browser)**: Connects to [Cua Driver](https://github.com/trycua/cua/blob/main/libs/cua-driver/README.md) by default (both **background macOS app control** and **extensionless CDP browser control**), falling back to `dsh --profile cua-mcp`, wrapped by `src/desktop-mcp-proxy.ts` to populate `readOnlyHint` and `destructiveHint` annotations.
- **`OPL Agent Runner` (Local MCP #2 — Multi-Harness Dispatch, `src/agent-runner-mcp.ts`)**:
  - **`codex`**: Multiplexed single-process **`codex app-server`** (with idle auto-reap), writing persistent `codex://threads/<id>` threads visible in Codex Desktop and OPL App; supports `thread_id` resume, `reasoning_effort` (`low`–`max`), and full thread control (`codex_list_threads`, `codex_read_thread`, `codex_steer_thread`, `codex_interrupt_thread`, `codex_manage_thread`).
  - **`dsh` / `agy` / `claude`**: Async job dispatch with cross-restart persistence and built-in **OPL Gateway credential routing** (aligned with `opl-dsh`; fail-closed OPL Gateway enforcement for `claude` so it never falls back to personal `claude.ai` billing).

## Prerequisites

- macOS (Apple Silicon or Intel, macOS 14+ recommended) with **Node.js `>= 22.18`** (native TypeScript execution with no build step required)
- At least one local coding CLI installed (`codex`, `dsh`, `agy`, or `claude`)
- For background desktop & browser control, follow the [Cua Driver installation guide](https://github.com/trycua/cua/blob/main/libs/cua-driver/README.md) (MIT) or install Cua Spaces (macOS 26+), then run `cua-driver permissions grant`.

## Quick Start (3 Steps)

### Step 1: Run doctor and launch the menu bar companion (`Gemini Companion.app`)

`Gemini Companion.app` directly hosts `opl-agent-daemon`, enforces `OPL_DAEMON_ALLOWED_ROOTS="$HOME"` by default, and guides you through **Full Disk Access** on first launch:

```bash
npm run doctor
sh bin/build-menubar.sh --install && open "/Applications/Gemini Companion.app"
```

*(Headless / CLI-only alternative without the menu bar app: `OPL_DAEMON_ALLOWED_ROOTS="$HOME" npm run daemon:install`.)*

### Step 2: Configure OPL Gateway API keys (optional, aligned with `opl-dsh`)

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

Then restart the service from the menu bar (or run `npm run daemon:install`) and run `npm run doctor` to verify readiness.

### Step 3: Add both Local MCP servers in Gemini for Mac

Open **Gemini for Mac → Task Mode (`⌘.`) → Customize → Connectors → + Add custom app → Local MCP**:

| Field | MCP #1 (Desktop & Browser) | MCP #2 (Multi-Harness Runner) |
| --- | --- | --- |
| **Server Name** | `OPL Desktop Control` | `OPL Agent Runner` |
| **Description** | `Background macOS desktop & CDP browser control via Cua Driver` | `Host-daemon runner for Codex (app-server), DSH, Antigravity, and Claude Code` |
| **Command** | `<repo-path>/bin/desktop-mcp.sh` | `<repo-path>/bin/agent-runner-mcp.sh` |
| **Sandbox** | Start with `Default mode` (`Custom Access` if socket `EPERM`) | `Custom Access`: grant `/tmp/opl-gemini-companion` to reach the host daemon |
| **Approvals** | Enable **Allow always** after reload (`OPL Desktop Control` preserves native `destructiveHint` for click/type actions and marks read-only tools non-destructive) | Enable **Allow always** in a new chat after reload (`OPL Agent Runner` marks all 11 tools `destructiveHint: false`) |

Safety & collaboration templates:

- [Recommended system prompt & stop-loss rules](profiles/gemini-system-prompt.md)
- [High-privilege local control safety checklist](profiles/safety-checklist.md)

## Development, Type Checking & Tests

All server, CLI, and test sources are written in strict TypeScript (`src/*.ts`, `bin/*.ts`, `test/*.ts`) with zero runtime npm dependencies:

```bash
npm run doctor        # Environment diagnostics & MCP handshake check
npm test              # Run all TypeScript unit tests natively via Node.js
npm run typecheck     # Strict TypeScript static check (requires devDependencies via npm install)
```

## License

[MIT](LICENSE) — zero external runtime npm dependencies; built solely on strict TypeScript (Node.js standard library) and native macOS Swift/AppKit.
