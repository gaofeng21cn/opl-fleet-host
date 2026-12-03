<p align="center">
  <img src="assets/branding/opl-gemini-companion-logo.svg" alt="OPL Gemini Companion logo" width="132" />
</p>

<p align="center"><a href="./README.md">中文</a> | <strong>English</strong></p>

<h1 align="center">OPL Gemini Companion</h1>

<p align="center"><strong>Zero-dependency universal local macOS companion suite for Gemini for Mac (Task Mode)</strong></p>
<p align="center">Background desktop &amp; browser control · Native macOS menu bar · Native TypeScript host daemon · Multi-CLI dispatch (Codex, Claude Code, Antigravity &amp; custom CLIs)</p>

<p align="center">
  <img src="assets/branding/opl-gemini-companion-architecture.en.svg" alt="OPL Gemini Companion architecture diagram" width="100%" />
</p>

OPL Gemini Companion extends sandboxed **Gemini for Mac (Task Mode)** with two vendor-neutral local capabilities:
1. **Background desktop & browser control**: Inspect and automate macOS apps and Chrome tabs without stealing foreground focus.
2. **Host-daemon multi-CLI dispatch**: Run engineering, testing, and debugging tasks asynchronously outside the Gemini sandbox via **Codex, Claude Code, Antigravity, or any custom CLI**.

Every built-in CLI **inherits your local authentication, Keychain, and configuration out of the box** — no third-party gateway or companion account required. All server code is written in strict **TypeScript**, executed natively on Node.js (`>= 22.18`) with **zero runtime npm dependencies**, and licensed under **Apache License 2.0**.

## Core Components

The suite consists of **1 native macOS menu bar app + 1 host daemon + 2 decoupled Local MCP servers**:

- **`Gemini Companion.app` (macOS Menu Bar App)**: Native SwiftPM app (`LSUIElement`, no Dock icon) with **Sparkle 2 Ed25519-signed in-app automatic updates** and an **embedded self-contained runtime** (`Contents/Resources/companion`). Hosts `opl-agent-daemon` (inheriting macOS TCC / Full Disk Access), unifies daemon, job, and desktop driver status, and exposes native "Check for Updates…" and one-click MCP path copy actions.
- **`opl-agent-daemon` (Host Daemon, `src/agent-daemon.ts`)**: Runs outside Gemini's sandbox via dual Unix Socket + zero-network File-Queue IPC (64-char random token auth + `OPL_DAEMON_ALLOWED_ROOTS` directory allowlist), bypassing sandbox network blocks and directory restrictions cleanly.
- **`Desktop Control` (Local MCP #1 — `bin/desktop-mcp.sh`)**: Connects to [Cua Driver](https://github.com/trycua/cua/blob/main/libs/cua-driver/README.md) by default (**background macOS app control** + **extensionless CDP browser control**), and supports plugging in any standard stdio desktop/browser MCP via `OPL_DESKTOP_MCP_BIN` (e.g., Playwright MCP). Wrapped by `src/desktop-mcp-proxy.ts` to populate `readOnlyHint` and `destructiveHint` tool annotations.
- **`Agent Runner` (Local MCP #2 — `bin/agent-runner-mcp.sh`)**:
  - **`codex`**: Multiplexes a single shared **`codex app-server`** (with idle auto-reap), writing persistent `codex://threads/<id>` threads visible directly in Codex Desktop. Exposes `codex_list_threads`, `codex_read_thread`, `codex_steer_thread`, `codex_interrupt_thread`, and `codex_manage_thread` for full session control.
  - **`claude` / `agy` / custom CLIs**: Unified async job dispatch returning `job_id` immediately with cross-restart job persistence and Git diff summaries. Inherits native local CLI auth by default, and supports declarative custom CLIs or optional API proxy overrides via `config.json`.

## Prerequisites

- macOS (Apple Silicon or Intel, macOS 14+ recommended)
- **Node.js `>= 22.18`** (native TypeScript type-stripping with no build step or `npm install`; `22.6`–`22.17` also supported)
- At least one configured local CLI (`codex`, `claude`, `agy`, or any custom CLI)
- Optional for desktop & browser control: install [Cua Driver](https://github.com/trycua/cua/blob/main/libs/cua-driver/README.md) (or Cua Spaces on macOS 26+) and run `cua-driver permissions grant`, or configure any custom stdio MCP via `OPL_DESKTOP_MCP_BIN`

## Quick Start (2 Steps)

### Step 1: Install and launch the menu bar companion (`Gemini Companion.app`)

`Gemini Companion.app` bundles its own runtime payload, enforces `OPL_DAEMON_ALLOWED_ROOTS="$HOME"` by default, guides you through **Full Disk Access** on first launch, and stays up to date via **Sparkle 2** in-app updates or Homebrew Cask:

- **Option A: Notarized DMG / Homebrew (Recommended — no repo clone needed)**
  1. Download the signed & notarized `OPL-Gemini-Companion.dmg` from [GitHub Releases](https://github.com/gaofeng21cn/opl-gemini-companion/releases/latest) and drag it to `/Applications`, or run:
     ```bash
     brew tap gaofeng21cn/one-person-lab
     brew install --cask opl-gemini-companion
     ```
  2. Open `Gemini Companion.app`. You can copy both Local MCP script paths directly from **Permissions & Diagnostics** in the menu bar.
- **Option B: Build from source**
  ```bash
  npm run doctor
  sh bin/build-menubar.sh --install && open "/Applications/Gemini Companion.app"
  ```

*(Headless LaunchAgent alternative without the menu bar app: `OPL_DAEMON_ALLOWED_ROOTS="$HOME" npm run daemon:install`.)*

### Step 2: Add both Local MCP servers in Gemini for Mac

Open **Gemini for Mac → Task Mode (`⌘.`) → Customize → Connectors → + Add custom app → Local MCP**:

| Field | MCP #1 (Desktop & Browser) | MCP #2 (Multi-CLI Runner) |
| --- | --- | --- |
| **Server Name** | `Desktop Control` | `Agent Runner` |
| **Description** | `Background macOS desktop & CDP browser control (Cua Driver or custom stdio MCP)` | `Host-daemon runner for local coding CLIs (Codex app-server, Claude Code, Antigravity, and custom CLIs)` |
| **Command** | `/Applications/Gemini Companion.app/Contents/Resources/companion/bin/desktop-mcp.sh` *(or `<repo-path>/bin/desktop-mcp.sh` from source)* | `/Applications/Gemini Companion.app/Contents/Resources/companion/bin/agent-runner-mcp.sh` *(or `<repo-path>/bin/agent-runner-mcp.sh` from source)* |
| **Sandbox** | Start with `Default mode` (`Custom Access` if socket `EPERM`) | `Custom Access`: grant `/tmp/opl-gemini-companion` to reach the host daemon without enabling host network access in the MCP |
| **Approvals** | Enable **Allow always** after reload (read-only tools marked non-destructive; click/type actions preserve destructive warnings) | Enable **Allow always** in a new chat after reload (all 11 tools declare `destructiveHint: false`) |

Recommended safety & collaboration templates:

- [Recommended system prompt & stop-loss rules](profiles/gemini-system-prompt.md)
- [High-privilege local control safety checklist](profiles/safety-checklist.md)

## Common Workflows

| Goal | How to run |
| --- | --- |
| **Dispatch a Codex task visible in Codex Desktop** | Call `start_agent_job` (`backend="codex"`, optional `model`, `reasoning_effort="high"`, and `auto_archive`). The returned `codex://threads/<id>` stays live in Codex Desktop while running; fresh threads auto-archive on clean completion by default (resumed `thread_id` or failed/timed-out runs stay unarchived). |
| **List, inspect, steer, or manage local Codex threads** | Call `codex_list_threads`, `codex_read_thread`, `codex_steer_thread`, `codex_interrupt_thread`, or `codex_manage_thread`. |
| **Sync context to an existing Codex thread from CLI** | Pass `thread_id: "codex://threads/<id>"`, or run `npm run sync:codex -- --thread <id> --cwd <repo> --message "..."`. |
| **Run Claude Code, Antigravity, or a custom CLI** | Call `start_agent_job` (`backend="claude"`, `"agy"`, or your custom backend ID), then poll `get_job_status` / `get_job_output` for logs and Git diff summaries. |
| **Inspect or restart the host daemon** | Use the `Gemini Companion` menu bar icon, or run `npm run daemon:status` / `npm run daemon:install`. |

## Advanced Configuration (All Optional)

None of the configurations below are required; without a config file, every CLI runs with its native local credentials and default desktop driver.

### 1. Register Custom CLI Backends

Create `~/.config/opl-gemini-companion/config.json` (`chmod 600`) to register any local CLI under `backends`. Registered backends automatically appear in `list_backends` and the dynamic `tools/list` schema for `start_agent_job`:

```json
{
  "backends": {
    "gemini-cli": {
      "label": "Gemini CLI",
      "binary": "gemini",
      "args": ["-p", "{{prompt}}"],
      "model_flag": "--model",
      "env": {
        "NO_COLOR": "1"
      }
    },
    "custom-stdin": {
      "label": "My Stdin Agent",
      "binary": "/usr/local/bin/my-agent",
      "prompt_via": "stdin",
      "args": ["--cwd", "{{workdir}}"],
      "profile_flag": "--profile"
    }
  }
}
```

- Supported argument placeholders: `{{prompt}}`, `{{workdir}}`, `{{model}}`, `{{profile}}`, and `{{sandbox}}`.
- You can also override `binary`, `env`, or `extra_args` on built-in backends (e.g., `"claude": { "extra_args": ["--max-turns", "12"] }`).

### 2. Optional API Gateway / Proxy Overrides

If you route requests through a custom proxy or OpenAI/Anthropic/Gemini-compatible gateway, add a `gateway` section in `~/.config/opl-gemini-companion/config.json` (or use environment variables):

```json
{
  "gateway": {
    "base_url": "https://your-gateway.example.com/v1",
    "claude_api_key": "<optional Claude gateway API key>",
    "gemini_api_key": "<optional Gemini gateway API key>",
    "openai_api_key": "<optional OpenAI gateway API key>",
    "require_claude_gateway": false
  }
}
```

- **Native auth by default**: When `gateway` is omitted, no endpoint or API key overrides are injected; every CLI uses its own local login/Keychain state.
- **Opt-in fail-closed guard for Claude Code**: Set `OPL_CLAUDE_REQUIRE_GATEWAY=1` (or `"require_claude_gateway": true`) if you want `claude` to refuse falling back to personal `claude.ai` billing when no custom gateway key is configured.
- **Backward compatibility**: Existing `~/.config/opl-gemini-companion/gateway.json` (and legacy `opl-gemini-mac-bridge/gateway.json`), `OPL_GATEWAY_*` env vars, and the optional `dsh` (DeepSeek Harness CLI) backend remain fully supported.

### 3. Pluggable Custom Desktop / Browser MCP

Point `Desktop Control` to any standard stdio MCP server (such as Playwright MCP or your own GUI automation server) while keeping `desktop-mcp-proxy.ts` safety annotations:

```bash
export OPL_DESKTOP_BACKEND="custom"
export OPL_DESKTOP_MCP_BIN="npx"
export OPL_DESKTOP_MCP_ARGS="-y @playwright/mcp@latest"
```

*(Note: When `cua-driver` is absent and `OPL_DESKTOP_MCP_BIN` is unset, `desktop-mcp.sh` retains silent fallback support for `dsh --profile cua-mcp` if `dsh` is installed.)*

### 4. Environment Variables Reference

| Variable | Default | Purpose |
| --- | --- | --- |
| `CODEX_BIN` / `CLAUDE_BIN` / `AGY_BIN` / `DSH_BIN` | Auto-detected | Explicit path to downstream coding CLIs |
| `CUA_DRIVER_BIN` | Auto-detected | Explicit path to `cua-driver` |
| `OPL_DESKTOP_BACKEND` | `auto` | Desktop driver selector: `auto`, `custom`, `cua`, or `dsh` |
| `OPL_DESKTOP_MCP_BIN` / `OPL_DESKTOP_MCP_ARGS` | Unset | Custom stdio desktop/browser MCP executable and arguments |
| `OPL_DAEMON_ALLOWED_ROOTS` | `$HOME` (when app-hosted) | Colon-separated allowlist of permitted working directories |
| `OPL_COMPANION_CONFIG_PATH` | `~/.config/opl-gemini-companion/config.json` | Config file path (also honors legacy `OPL_GATEWAY_CONFIG_PATH` and `gateway.json`) |
| `OPL_GATEWAY_BASE_URL` | Unset | Optional shared gateway base URL override |
| `OPL_GATEWAY_CLAUDE_API_KEY` / `_GEMINI_API_KEY` / `_OPENAI_API_KEY` | From config file | Optional per-provider API key overrides |
| `OPL_CLAUDE_REQUIRE_GATEWAY` | `0` (disabled) | Set to `1` to enforce fail-closed custom gateway routing for `claude` |
| `OPL_CODEX_IDLE_TIMEOUT_MS` | `120000` | Idle auto-reap timeout (ms) for shared `codex app-server` |
| `OPL_CODEX_AUTO_ARCHIVE` | `1` (enabled) | Auto-archive fresh (no `thread_id`) Codex threads upon clean completion; set `0` to disable |
| `OPL_BRIDGE_MAX_CONCURRENT` | `32` | Maximum concurrent async jobs |
| `OPL_BRIDGE_MAX_HISTORY` | `200` | Sliding retention cap for persisted jobs |

## Troubleshooting

| Symptom | Cause & Resolution |
| --- | --- |
| **Approval prompt appears on every MCP tool call** | All 11 `Agent Runner` tools declare `destructiveHint: false`; `Desktop Control` marks read-only/inspection tools `destructiveHint: false` while keeping destructive hints on click/type actions. Reload Connectors in Gemini, start a **new chat**, and enable **Allow always** where appropriate. |
| **Codex / CLI fails with network or request errors** | Calls bypassed the host daemon and hit Gemini's sandbox network block. Start `Gemini Companion.app` (or run `npm run daemon:install`) and confirm the daemon is running. |
| **Resuming a thread reports `already has an active writer`** | Codex Desktop holds an active writer lock on that loaded thread. Omit `thread_id` to start a new persistent thread, steer the live run via `codex_steer_thread`, or close the thread in Codex Desktop first. |
| **`claude` errors with `require_gateway enabled`** | Opt-in gateway protection (`OPL_CLAUDE_REQUIRE_GATEWAY=1` or `require_claude_gateway: true`) is active without a custom key and base URL. Either disable the flag to use local Claude auth or configure your gateway credentials. |

## Development, Building & Tests

Sources live in `Sources/GeminiCompanion/*.swift`, `Tests/GeminiCompanionTests/*.swift`, `src/*.ts`, `bin/*.ts`, and `test/*.ts` with zero runtime npm dependencies and Sparkle 2 integrated via SwiftPM:

```bash
npm run doctor           # Environment diagnostics, self-contained .app inspection & MCP check
npm test                 # Run all TypeScript unit tests natively via Node.js
npm run test:swift       # Run Swift / Sparkle 2 unit tests
npm run build:app        # Build & sign self-contained Gemini Companion.app
npm run verify:sparkle   # Verify Sparkle 2 contract and signed appcast generation
npm run build:dmg        # Build universal DMG and .sha256 checksum
npm run typecheck        # Strict TypeScript static check (requires devDependencies via npm install)
```

## License

[Apache-2.0](LICENSE) — zero external runtime npm dependencies; built on strict TypeScript (Node.js standard library) and native macOS Swift/AppKit.
