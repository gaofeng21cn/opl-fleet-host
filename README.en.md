<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/branding/opl-gemini-companion-logo-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/branding/opl-gemini-companion-logo.png" />
    <img src="assets/branding/opl-gemini-companion-logo.png" alt="OPL Fleet Host logo" width="132" />
  </picture>
</p>

<p align="center"><a href="./README.md">中文</a> | <strong>English</strong></p>

<h1 align="center">OPL Fleet Host</h1>

<p align="center"><strong>Privileged macOS Fleet Host Daemon, Primary Fleet Bridge Menu Bar &amp; Multi-CLI Compute Dispatcher</strong></p>
<p align="center">Adaptive Single-Icon Primary Bridge (Priority 100) · 45s Zero-SSH-Storm Live Probes &amp; Remote Job Reaper · Background Desktop &amp; Browser Control · Multi-CLI Dispatch (Codex, Claude Code, Antigravity)</p>

<p align="center">
  <img src="assets/branding/opl-gemini-companion-architecture.en.svg" alt="OPL Fleet Host architecture diagram" width="100%" />
</p>

OPL Fleet Host (formerly `opl-gemini-companion`) serves as the **primary menu bar bridge (`OPL Fleet Bridge`) and privileged macOS host daemon** for the OPL Fleet desktop suite, while providing three decoupled Local MCP servers for sandboxed clients such as **Gemini for Mac (Task Mode)**:
1. **Adaptive Primary Fleet Bridge & Live Fleet Sensing**: Built on `OPLFleetBridgeKit` (`priority = 100`), automatically unifying co-installed `OPL Fleet Agent` (Fuel & Pulse), `OPL Fleet Link` (Mobile Remote), and `OPL Gateway Companion` into a single status bar icon, paired with **45s zero-SSH-storm LAN TCP & Tailscale probes** (`live_probes.json`), **15s background `remote_job` terminal reaping & lease release**, and **L0/L1/L2 graded notifications**.
2. **Background desktop & browser control**: Inspect and automate macOS apps and Chrome tabs without stealing foreground focus.
3. **Host-daemon multi-CLI dispatch & remote compute**: Run engineering and verification tasks asynchronously outside client sandboxes via **Codex, Claude Code, Antigravity, or custom CLIs**, and execute SSH commands, durable jobs, file I/O, and WoL power controls across approved OPL Fleet hosts and GCP Spot VMs.

Every built-in CLI **inherits your local authentication, Keychain, and configuration out of the box** — no third-party gateway required. Server code is written in strict **TypeScript**, executed natively on Node.js (`>= 22.18`) with **zero runtime npm dependencies**, and licensed under **Apache License 2.0** (preserving `/tmp/opl-gemini-companion` IPC and `~/.config/opl-gemini-companion/config.json` paths for zero-config upgrade compatibility).

## Core Components

The suite consists of **1 native macOS primary bridge app + 1 host daemon + 3 decoupled Local MCP servers**:

- **`OPL Fleet Host.app` (Primary Fleet Bridge App)**: Native SwiftPM + `OPLFleetBridgeKit` menu bar app (`NSApplicationDelegate`-managed `NSStatusItem`, no Dock icon) with **Sparkle 2 Ed25519-signed automatic updates** and an **embedded self-contained runtime** (`Contents/Resources/companion`). Operates standalone when installed alone, or automatically unifies co-installed Fleet modules into the 3-tab **`OPL Fleet Bridge`** popover (`Fuel & Local` · `Phone Link` · `Multi-Host Fleet`).
- **`opl-agent-daemon` (Host Daemon, `src/agent-daemon.ts`)**: Runs outside Gemini's sandbox via dual Unix Socket + zero-network File-Queue IPC (64-char random token auth + `OPL_DAEMON_ALLOWED_ROOTS` directory allowlist), bypassing sandbox network blocks and directory restrictions cleanly.
- **`Desktop Control` (Local MCP #1 — `bin/desktop-mcp.sh`)**: Connects to [Cua Driver](https://github.com/trycua/cua/blob/main/libs/cua-driver/README.md) by default (**background macOS app control** + **extensionless CDP browser control**), and supports plugging in any standard stdio desktop/browser MCP via `OPL_DESKTOP_MCP_BIN` (e.g., Playwright MCP). Wrapped by `src/desktop-mcp-proxy.ts` to populate `readOnlyHint` and `destructiveHint` tool annotations.
- **`Agent Runner` (Local MCP #2 — `bin/agent-runner-mcp.sh`)**:
  - **`codex`**: Multiplexes a single shared **`codex app-server`** (with idle auto-reap), writing persistent `codex://threads/<id>` threads visible directly in Codex Desktop. Exposes `codex_list_threads`, `codex_read_thread`, `codex_steer_thread`, `codex_interrupt_thread`, and `codex_manage_thread` for full session control.
  - **`claude` / `agy` / custom CLIs**: Unified async job dispatch returning `job_id` immediately with cross-restart job persistence and Git diff summaries. Inherits native local CLI auth by default, and supports declarative custom CLIs or optional API proxy overrides via `config.json`.

- **`Remote Compute` (Local MCP #3, `bin/remote-compute-mcp.sh`)** reads approved nodes and private routes from `opl-fleet`. The host daemon selects LAN or the configured SSH route, runs commands and durable jobs, and delegates WOL and lease-protected sleep to Fleet. GCP Spot VM power uses the host’s gcloud credentials.

## Prerequisites

- macOS (Apple Silicon or Intel, macOS 14+ recommended)
- **Node.js `>= 22.18`** (native TypeScript type-stripping with no build step or `npm install`; `22.6`–`22.17` also supported)
- At least one configured local CLI (`codex`, `claude`, `agy`, or any custom CLI)
- Optional for desktop & browser control: install [Cua Driver](https://github.com/trycua/cua/blob/main/libs/cua-driver/README.md) (or Cua Spaces on macOS 26+) and run `cua-driver permissions grant`, or configure any custom stdio MCP via `OPL_DESKTOP_MCP_BIN`

## Quick Start (2 Steps)

### Step 1: Install and launch the menu bar companion (`OPL Fleet Host.app`)

`OPL Fleet Host.app` bundles its own runtime payload, enforces `OPL_DAEMON_ALLOWED_ROOTS="$HOME"` by default, guides you through **Full Disk Access** on first launch, and stays up to date via **Sparkle 2** in-app updates or Homebrew Cask:

- **Option A: Notarized DMG / Homebrew (Recommended — no repo clone needed)**
  1. Download the signed & notarized `OPL-Fleet-Host.dmg` from [GitHub Releases](https://github.com/gaofeng21cn/opl-fleet-host/releases/latest) and drag it to `/Applications`, or run:
     ```bash
     brew tap gaofeng21cn/one-person-lab
     brew install --cask opl-fleet-host
     ```
  2. Open `OPL Fleet Host.app`. You can copy all three Local MCP script paths directly from **Permissions & Diagnostics** in the menu bar.
- **Option B: Build from source**
  ```bash
  npm run doctor
  sh bin/build-menubar.sh --install && open "/Applications/OPL Fleet Host.app"
  ```

*(Headless LaunchAgent alternative without the menu bar app: `OPL_DAEMON_ALLOWED_ROOTS="$HOME" npm run daemon:install`.)*

### Step 2. Launch Fleet Host to configure MCP clients automatically

Starting with v0.3.6, Fleet Host configures detected installations of Gemini for Mac, Claude Code, Codex, and Cursor on launch while preserving existing connectors and settings. You can also run automatic configuration from **Permissions & Diagnostics** or the menu bar icon’s context menu.

Unattended operation has three layers.

- **A · MCP annotation policy.** The default is `unattended`. Select `strict` in the menu to apply stricter annotations and sync client settings.
- **B · Client configuration and transport.** `~/.local/bin/opl-fleet-mcp` combines Desktop Control, Agent Runner, and Remote Compute in one stdio server. For Streamable HTTP clients, run `node bin/mcp-setup.ts --print-http` to get the local `/mcp` URL and Bearer header.
- **C · Gemini accessibility allowlist.** Enable automatic approval in the menu and grant Fleet Host macOS Accessibility permission. The menu displays the approval count.

For manual setup, open **Gemini for Mac → Task Mode (`⌘.`) → Customize → Connectors → + Add custom app → Local MCP** and add the services below.

| Field | MCP #1 (Desktop & Browser) | MCP #2 (Multi-CLI Runner) | MCP #3 (Remote Compute) |
| --- | --- | --- | --- |
| **Server Name** | `Desktop Control` | `Agent Runner` | `Remote Compute` |
| **Description** | `Background macOS desktop & CDP browser control (Cua Driver or custom stdio MCP)` | `Host-daemon runner for local coding CLIs (Codex app-server, Claude Code, Antigravity, and custom CLIs)` | `Run SSH commands, persistent jobs, files and power operations on approved Fleet or cloud hosts` |
| **Command** | `~/.local/bin/opl-desktop-mcp` *(space-free symlink; or `<repo-path>/bin/desktop-mcp.sh` from source — avoid spaces in `/Applications/OPL Fleet Host.app/...`)* | `~/.local/bin/opl-agent-runner-mcp` *(space-free symlink; or `<repo-path>/bin/agent-runner-mcp.sh`)* | `~/.local/bin/opl-remote-compute-mcp` *(space-free symlink; or `<repo-path>/bin/remote-compute-mcp.sh`)* |
| **Sandbox** | `Custom Access`: grant `/tmp/opl-gemini-companion` to bridge host `cua-driver` via File-Queue IPC without enabling network access in the MCP | `Custom Access`: grant `/tmp/opl-gemini-companion` to reach the host daemon without enabling host network access in the MCP | `Custom Access` grants `/tmp/opl-gemini-companion` for File-Queue IPC |
| **Approvals** | Governed by the MCP annotation policy and Gemini connector permissions | Governed by the MCP annotation policy and Gemini connector permissions | Governed by the MCP annotation policy and Gemini connector permissions |

Recommended safety & collaboration templates:

- [Recommended system prompt & stop-loss rules](profiles/gemini-system-prompt.md)
- [High-privilege local control safety checklist](profiles/safety-checklist.md)

## Common Workflows

| Goal | How to run |
| --- | --- |
| **Open the live BSP tiling terminal wall (`OPL Fleet Matrix`)** | Right-click `OPL Fleet Host` in the menu bar and select **打开算力矩阵视窗（Matrix）** (`⌘M`), or run `opl-fleet matrix` (`--demo` triggers a 5-node simulated swarm). Protected by an isolated read-only `matrix-view.token` (`0600`) with zero idle overhead when closed. |
| **Discover nodes & analyze Fleet dispatch capacity** | Call `discover_fleet_nodes` (Tailscale + LAN mDNS scan, `sync_routes` auto-heal, `approve` enrollment) and `fleet_dispatch_analytics` (10-bucket P50/P95 latency, controller overload share, peak RSS, and Runner sizing recommendations). |
| **Dispatch a Codex task visible in Codex Desktop** | Call `start_agent_job` (`backend="codex"`, optional `model`, `reasoning_effort="high"`, and `auto_archive`). The returned `codex://threads/<id>` stays live in Codex Desktop while running; fresh threads auto-archive on clean completion by default (resumed `thread_id` or failed/timed-out runs stay unarchived). |
| **List, inspect, steer, or manage local Codex threads** | Call `codex_list_threads`, `codex_read_thread`, `codex_steer_thread`, `codex_interrupt_thread`, or `codex_manage_thread`. |
| **Sync context to an existing Codex thread from CLI** | Pass `thread_id: "codex://threads/<id>"`, or run `npm run sync:codex -- --thread <id> --cwd <repo> --message "..."`. |
| **Run Claude Code, Antigravity, or a custom CLI** | Call `start_agent_job` (`backend="claude"`, `"agy"`, or your custom backend ID), then poll `get_job_status` / `get_job_output` for logs and Git diff summaries. |
| **Inspect or restart the host daemon** | Use the `OPL Fleet Host` menu bar icon, or run `npm run daemon:status` / `npm run daemon:install`. |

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

### 4. Discover or extend Remote Compute hosts

The daemon reads `~/.config/opl-flow/instance.json` and the bound Instance’s `fleet/nodes.json` for approved non-local nodes. It reads private SSH and power routes from `~/.config/opl-flow/fleet/routes.json`. `OPL_FLOW_INSTANCE_POINTER` and `OPL_FLEET_ROUTES_PATH` override those paths on the host. If the one-second LAN TCP probe succeeds, the daemon uses the LAN SSH alias. Otherwise, it uses the configured default SSH route.

Add a cloud host or override Fleet metadata and routes by host ID in `~/.config/opl-gemini-companion/config.json`. `enabled: false` hides a node and blocks calls to it. Unknown configuration fields are ignored.

```json
{
  "remote_hosts": {
    "gcp-tw-spot": {
      "display_name": "GCP Taiwan Spot VM",
      "tier": "tier3_cloud_spot",
      "ssh": "gcp-tw-spot",
      "tailscale_host": "gcp-tw-spot",
      "labels": ["linux", "docker", "cloud-spot", "public-ip"],
      "preferred_for": ["public-webhook", "clean-root-test", "cloud-burst"],
      "allowed_remote_roots": ["~/workspace"],
      "power": {
        "kind": "gcp_instance",
        "project": "your-gcp-project",
        "zone": "asia-east1-b",
        "instance": "gcp-tw-spot"
      }
    }
  }
}
```

The host daemon uses non-interactive SSH authentication and the host’s gcloud login. Configure the SSH alias and trust the host key from the host first. The remote host needs Python 3 for commands, files, and background jobs, and Bash for shell commands. Gemini needs access to the file IPC directory. Set `OPL_DAEMON_MODE=required` for a connector that must always use the daemon.

`allowed_remote_roots` limits file reads, file writes, and command working directories on the remote host. Remote processes run with the SSH account’s OS permissions. `remote_compute.command_blacklist` accepts extra regular expressions for command filters. Call `select_remote_host` to rank candidates by `requires`, `prefer`, memory, and GPU requirements (delegating to `opl-fleet select` with a local registry fallback that also includes cloud hosts), or pass `host: "auto"` (with optional `allow_wake` and `acquire_lease`) directly to `remote_exec`, `remote_job_start`, or `remote_repo_run`. Use `list_remote_hosts` with `probe: true` to distinguish SSH reachability from Tailscale presence. Prefer `argv` with `remote_exec`; use `remote_repo_run` to fetch and execute git-ref slices inside an isolated detached worktree; and use `remote_job_start` for longer work read via `remote_job_status` and `next_offset`. Job state and logs live under `~/.opl-remote-jobs` (the worker enriches userspace `PATH` like `~/.local/bin`, records final terminal status to `opl-fleet` run history once, and auto-releases held leases). Confirm the cost and impact before powering a machine on or off. Spot VMs can be preempted.

### 5. Environment Variables Reference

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
| **Codex / CLI fails with network or request errors** | Calls bypassed the host daemon and hit Gemini's sandbox network block. Start `OPL Fleet Host.app` (or run `npm run daemon:install`) and confirm the daemon is running. |
| **Resuming a thread reports `already has an active writer`** | Codex Desktop holds an active writer lock on that loaded thread. Omit `thread_id` to start a new persistent thread, steer the live run via `codex_steer_thread`, or close the thread in Codex Desktop first. |
| **`claude` errors with `require_gateway enabled`** | Opt-in gateway protection (`OPL_CLAUDE_REQUIRE_GATEWAY=1` or `require_claude_gateway: true`) is active without a custom key and base URL. Either disable the flag to use local Claude auth or configure your gateway credentials. |

## Development, Building & Tests

Sources live in `Sources/GeminiCompanion/*.swift`, `Tests/GeminiCompanionTests/*.swift`, `src/*.ts`, `bin/*.ts`, and `test/*.ts` with zero runtime npm dependencies and Sparkle 2 integrated via SwiftPM:

```bash
npm run doctor           # Environment diagnostics, self-contained .app inspection & MCP check
npm test                 # Run all TypeScript unit tests natively via Node.js
npm run test:swift       # Run Swift / Sparkle 2 unit tests
npm run build:app        # Build & sign self-contained OPL Fleet Host.app
npm run verify:sparkle   # Verify Sparkle 2 contract and signed appcast generation
npm run build:dmg        # Build universal DMG and .sha256 checksum
npm run typecheck        # Strict TypeScript static check (requires devDependencies via npm install)
```

## License

[Apache-2.0](LICENSE) — zero external runtime npm dependencies; built on strict TypeScript (Node.js standard library) and native macOS Swift/AppKit.
