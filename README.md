<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/branding/opl-gemini-companion-logo-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/branding/opl-gemini-companion-logo.png" />
    <img src="assets/branding/opl-gemini-companion-logo.png" alt="OPL Fleet Host 标志" width="132" />
  </picture>
</p>

<p align="center"><strong>中文</strong> | <a href="./README.en.md">English</a></p>

<h1 align="center">OPL Fleet Host</h1>

<p align="center"><strong>OPL 舰队宿主机特权守护、主舰桥状态栏（OPL Fleet Bridge）与多引擎算力调度套件</strong></p>
<p align="center">自适应单图标主舰桥（选主权重 100） · 45s 三网免 SSH 探活与后台远端 Job 自动收口 · 后台桌面与浏览器操控 · Codex / Claude Code / Antigravity 多引擎派活</p>

<p align="center">
  <img src="assets/branding/opl-gemini-companion-architecture.svg" alt="OPL Fleet Host 架构示意图" width="100%" />
</p>

OPL Fleet Host（原 `opl-gemini-companion`）是 OPL Fleet 桌面套件的 **1 号顺位主舰桥与宿主机特权守护**，同时为 **Gemini for Mac（Task Mode）** 等沙盒客户端提供三个解耦的 Local MCP：
1. **自适应主舰桥与多机算力感知（`OPL Fleet Bridge`）**：基于 `OPLFleetBridgeKit`（`priority = 100`）自动聚合同机在线的 `OPL Fleet Agent`（本机与燃料）、`OPL Fleet Link`（手机远控）与 `OPL Gateway Companion` 为右上角单一状态栏入口；内置 **45 秒免 SSH 风暴三网探活**（写入 `live_probes.json`）、**15 秒在途远端后台 Job 自动收口与租约释放**，以及 **L0/L1/L2 三级防打扰系统通知**。
2. **后台桌面与浏览器操控**：在不抢占前台焦点的情况下查看与操作 macOS 应用和 Chrome 标签页；
3. **宿主机多引擎派活与跨机计算**：通过沙盒外宿主机守护进程异步派发本机 **Codex、Claude Code、Antigravity 或自定义 CLI** 任务，并在已批准的 OPL Fleet 节点与 GCP Spot VM 上执行 SSH 命令、持久后台任务、文件读写与 WoL 电源控制。

默认**直接继承各 CLI 在本机已有的登录态、钥匙串与配置文件**，无需额外账号或第三方服务即可独立运行；服务端基于严格 **TypeScript** 与 Node.js（`>= 22.18`）原生类型擦除直接执行，**零第三方运行时 npm 依赖**，采用 **Apache License 2.0** 开源（为保证既有客户端零配置平滑升级，默认继续兼容 `/tmp/opl-gemini-companion` IPC 路径与 `~/.config/opl-gemini-companion/config.json` 配置路径）。

## 核心组件

本套件由 **1 个原生主舰桥状态栏应用 + 1 个宿主机守护进程 + 3 个职责解耦的 Local MCP** 组成：

- **`OPL Fleet Host.app`（主舰桥状态栏应用）**：基于 SwiftPM + `OPLFleetBridgeKit` 构建的原生菜单栏应用（`NSApplicationDelegate` 持久托管 `NSStatusItem`，无 Dock 图标），内置 **Sparkle 2（Ed25519 签名 `appcast.xml`）自动更新**与**自包含运行时载荷**（`Contents/Resources/companion`）。单装时独立展示宿主与远端任务状态；同机装有 `OPL Fleet Agent` 或 `OPL Fleet Link` 时自动合体为 **`OPL Fleet Bridge`** 三标签页弹窗（① 本机与燃料 · ② 手机远控 · ③ 多机舰队）。
- **`opl-agent-daemon`（宿主机守护进程，`src/agent-daemon.ts`）**：运行在 Gemini 沙盒之外，通过 Unix Socket 与零网络文件队列（File-Queue IPC）双通道承接请求（64 位随机令牌鉴权 + `OPL_DAEMON_ALLOWED_ROOTS` 目录白名单），干净绕开沙盒断网与目录隔离限制。
- **`Desktop Control`（Local MCP #1：`bin/desktop-mcp.sh`）**：默认对接 [Cua Driver](https://github.com/trycua/cua/blob/main/libs/cua-driver/README.md)（同时覆盖**后台桌面操控**与**无插件 CDP 浏览器操控**），也支持通过 `OPL_DESKTOP_MCP_BIN` 插入任意标准 stdio 桌面或浏览器 MCP（如 Playwright MCP）；内置代理 `src/desktop-mcp-proxy.ts` 会自动为只读和写入类工具补齐 `readOnlyHint` 与 `destructiveHint` 注解。
- **`Agent Runner`（Local MCP #2：`bin/agent-runner-mcp.sh`）**：
  - **`codex`**：默认通过**单进程多路复用 `codex app-server`**（空闲自动休眠回收）执行任务，持久化写入 `~/.codex` 并返回 `codex://threads/<id>`，可在 Codex Desktop 直接查看、续接或人工接管；全套提供 `codex_list_threads`、`codex_read_thread`、`codex_steer_thread`、`codex_interrupt_thread` 与 `codex_manage_thread` 会话控制工具。
  - **`claude` / `agy` / 自定义 CLI**：统一异步派活，秒级返回 `job_id`，支持跨 MCP 重启持久化查询结果与 Git 改动摘要；默认继承本机各 CLI 认证与环境，也可在配置文件中声明式扩展任意自定义 CLI 或可选 API 网关覆写。

- **`Remote Compute`（Local MCP #3，`bin/remote-compute-mcp.sh`）**读取 `opl-fleet` 已批准节点与私有路由。宿主机守护进程选择 LAN 或默认 SSH 路由，运行短命令与持久任务，同时复用 Fleet WOL 和有租约保护的休眠。GCP Spot VM 电源操作使用宿主机 gcloud 认证。

## 环境准备

- macOS（Apple Silicon / Intel，建议 macOS 14+）
- **Node.js `>= 22.18`**（原生直接执行 `.ts`，无需编译或安装依赖；兼容 `22.6`–`22.17`）
- 至少安装并登录一个本机编程 CLI（如 `codex`、`claude`、`agy`，或任意自配置 CLI）
- 如需后台桌面与浏览器操控，按 [Cua Driver 官方文档](https://github.com/trycua/cua/blob/main/libs/cua-driver/README.md) 安装 `cua-driver`（或 macOS 26+ 上的 Cua Spaces），并运行 `cua-driver permissions grant` 完成辅助功能与录屏授权；或通过 `OPL_DESKTOP_MCP_BIN` 接入自己的 stdio 桌面 MCP

## 2 步快速上手

### 第 1 步：安装并启动状态栏伴侣（`OPL Fleet Host.app`）

`OPL Fleet Host.app` 已内置全部运行时脚本并默认启用 `OPL_DAEMON_ALLOWED_ROOTS="$HOME"`，首次启动时会引导授予**完全磁盘访问权限**，后续可通过菜单栏中的 **检查更新…**（Sparkle 2 自动更新）或 Homebrew 保持最新版本：

- **方式 A：下载签名公证 DMG / Homebrew（推荐，无需克隆仓库）**
  1. 前往 [GitHub Releases](https://github.com/gaofeng21cn/opl-fleet-host/releases/latest) 下载经过 Apple 签名与公证的 `OPL-Fleet-Host.dmg` 并拖入 `/Applications`，或运行：
     ```bash
     brew tap gaofeng21cn/one-person-lab
     brew install --cask opl-fleet-host
     ```
  2. 打开 `OPL Fleet Host.app`，在菜单栏图标 **权限与诊断** 中可直接一键复制三个 MCP 脚本路径。
- **方式 B：从源码构建并安装**
  ```bash
  npm run doctor
  sh bin/build-menubar.sh --install && open "/Applications/OPL Fleet Host.app"
  ```

*（如无需菜单栏图标、仅后台托管 LaunchAgent：`OPL_DAEMON_ALLOWED_ROOTS="$HOME" npm run daemon:install`。）*

### 第 2 步：启动 Fleet Host，自动配置 MCP 客户端

从 v0.3.6 起，Fleet Host 启动时会自动配置本机检测到的 Gemini for Mac、Claude Code、Codex 和 Cursor，保留已有连接器与其他设置。也可在菜单栏 **权限与诊断** 或右键菜单点击 **一键自动配置 Gemini 与本机 MCP**。

无人值守运行由三层组成：

- **A · MCP 注解策略**。默认 `unattended`，可在菜单切换到 `strict` 并同步客户端。
- **B · 自动配置与传输**。`~/.local/bin/opl-fleet-mcp` 将 Desktop Control、Agent Runner 和 Remote Compute 聚合为一个 stdio 服务。支持 Streamable HTTP 的客户端可以运行 `node bin/mcp-setup.ts --print-http`，取得本机 `/mcp` 地址及 Bearer Header。
- **C · Gemini AX 白名单**。在菜单启用 **无人值守自动放行**，并按引导为 Fleet Host 授予 macOS 辅助功能权限。菜单会显示放行次数。

手动配置时，可在 **Gemini for Mac → Task Mode（`⌘.`）→ Customize → Connectors → + Add custom app → Local MCP** 分别添加以下服务。

| 配置项 | MCP #1（桌面与浏览器操控） | MCP #2（多引擎异步派活） | MCP #3（远端算力） |
| --- | --- | --- | --- |
| **Server Name** | `Desktop Control` | `Agent Runner` | `Remote Compute` |
| **Description** | `Background macOS desktop & CDP browser control (Cua Driver or custom stdio MCP)` | `Host-daemon runner for local coding CLIs (Codex app-server, Claude Code, Antigravity, and custom CLIs)` | `Run SSH commands, persistent jobs, files and power operations on approved Fleet or cloud hosts` |
| **Command** | `~/.local/bin/opl-desktop-mcp` *（无空格软链；源码调试可用 `<仓库路径>/bin/desktop-mcp.sh`，请避免填写含空格的 `/Applications/OPL Fleet Host.app/...`）* | `~/.local/bin/opl-agent-runner-mcp` *（无空格软链；源码调试可用 `<仓库路径>/bin/agent-runner-mcp.sh`）* | `~/.local/bin/opl-remote-compute-mcp` *（无空格软链；源码调试可用 `<仓库路径>/bin/remote-compute-mcp.sh`）* |
| **Sandbox** | `Custom Access`：放行 `/tmp/opl-gemini-companion`（经宿主机守护进程文件 IPC 桥接 Cua Driver，无需给 MCP 开网络权限） | `Custom Access`：放行 `/tmp/opl-gemini-companion`（连接宿主机守护进程即可，无需给 MCP 开高危网络权限） | `Custom Access` 放行 `/tmp/opl-gemini-companion` 文件队列 IPC |
| **审批设置** | 由 MCP 注解策略与 Gemini 的连接器授权共同决定 | 由 MCP 注解策略与 Gemini 的连接器授权共同决定 | 由 MCP 注解策略与 Gemini 的连接器授权共同决定 |

建议搭配内置协作与安全模板使用：

- [推荐系统提示词与停损规则](profiles/gemini-system-prompt.md)
- [高权限本地操控安全检查清单](profiles/safety-checklist.md)

## 常用工作流

| 目标 | 使用方式 |
| --- | --- |
| **打开算力矩阵动态分屏终端墙（`OPL Fleet Matrix`）** | 右键菜单栏 `OPL Fleet Host` 选 **打开算力矩阵视窗（Matrix）**（`⌘M`），或终端运行 `opl-fleet matrix`（加 `--demo` 可一键演示 5 节点并发动态二分切屏、60fps ANSI 流、悬停冻结倒计时与自动回收）。视窗采用独立只读 `matrix-view.token`（`0600`）隔离鉴权，闲置零开销。 |
| **半自动节点发现与容量效率统计** | 调用 Remote Compute MCP 的 `discover_fleet_nodes`（Tailscale + LAN mDNS 探测、`sync_routes` 自愈、`approve` 一键准入）与 `fleet_dispatch_analytics`（统计 10 类任务 P50/P95 耗时、主控过载率、峰值内存与 Runner 扩容建议）。 |
| **派发可在 Codex Desktop 接管的任务** | 调用 `start_agent_job`（`backend="codex"`，可选 `model`、`reasoning_effort="high"`、`auto_archive`），返回 `codex://threads/<id>` 在运行中可直接在桌面端实时查看；新开会话成功完成后默认自动归档避免堆积侧栏（失败/超时或传入 `thread_id` 续接会话保持不归档）。 |
| **列举、查看或纠偏本地 Codex 会话** | 调用 `codex_list_threads`、`codex_read_thread`、`codex_steer_thread`、`codex_interrupt_thread` 或 `codex_manage_thread`。 |
| **从终端向已有 Codex 会话同步指令** | 传入 `thread_id: "codex://threads/<id>"`，或在终端执行 `npm run sync:codex -- --thread <id> --cwd <项目路径> --message "..."`。 |
| **使用 Claude Code / Antigravity / 自定义 CLI** | 调用 `start_agent_job`（传入 `backend="claude"`、`backend="agy"` 或自定义后端名），随后用 `get_job_status` / `get_job_output` 读取进度与 Git diff 摘要。 |
| **查看或重启宿主机守护进程** | 点击状态栏 `OPL Fleet Host` 图标，或执行 `npm run daemon:status` / `npm run daemon:install`。 |

## 进阶配置（全部可选）

以下配置均非必需；不创建任何配置文件即可直接继承各 CLI 本机认证与默认桌面驱动。

### 1. 声明式接入任意自定义 CLI 后端

创建 `~/.config/opl-gemini-companion/config.json`（建议权限 `chmod 600`），在 `backends` 下声明任意本机命令。配置后，`list_backends` 与 `start_agent_job`（含 `tools/list` 参数枚举）会自动动态识别新后端：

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

- 支持模板占位符：`{{prompt}}`、`{{workdir}}`、`{{model}}`、`{{profile}}`、`{{sandbox}}`。
- 也可在 `backends.<内置后端名>` 中仅覆写 `binary`、`env` 或 `extra_args`（如 `"claude": { "extra_args": ["--max-turns", "12"] }`）。

### 2. 配置可选 API 网关与防误扣费保护

如果你使用自建 API 中转或 OpenAI / Anthropic / Gemini 兼容网关，可在同一份 `~/.config/opl-gemini-companion/config.json` 中添加 `gateway` 段（也兼容环境变量覆写）：

```json
{
  "gateway": {
    "base_url": "https://your-gateway.example.com/v1",
    "claude_api_key": "<可选：Claude 网关 API Key>",
    "gemini_api_key": "<可选：Gemini 网关 API Key>",
    "openai_api_key": "<可选：OpenAI 网关 API Key>",
    "require_claude_gateway": false
  }
}
```

- **默认继承原生认证**：不配置 `gateway` 时，不会向任何后端注入第三方端点或 Key，完全使用你本机已登录的 CLI 账户与官方/自定义配置。
- **可选防误扣费保护**：团队或预算隔离场景下，若希望禁止 `claude` 在未配置自定义网关时回落到本机 `claude.ai` 账单，可设置环境变量 `OPL_CLAUDE_REQUIRE_GATEWAY=1` 或将 `require_claude_gateway` 设为 `true`。
- **向后兼容说明**：继续自动兼容 `~/.config/opl-gemini-companion/gateway.json`（及旧版 `opl-gemini-mac-bridge/gateway.json`）扁平格式、`OPL_GATEWAY_*` 环境变量，以及可选后端 `dsh`（DeepSeek Harness CLI，安装后自动可用）。

### 3. 插拔自定义桌面或浏览器 MCP

如需替换默认的 `cua-driver`（例如接入 Playwright MCP 或团队自研 GUI MCP），直接通过环境变量指向任意标准 stdio MCP 即可，代理会自动为其补齐工具安全注解：

```bash
export OPL_DESKTOP_BACKEND="custom"
export OPL_DESKTOP_MCP_BIN="npx"
export OPL_DESKTOP_MCP_ARGS="-y @playwright/mcp@latest"
```

*（注：当本机未安装 `cua-driver` 且未设置 `OPL_DESKTOP_MCP_BIN` 时，若检测到本机已安装 `dsh`，脚本仍保留自动回退 `dsh --profile cua-mcp` 的兼容性。）*

### 4. 发现与补充 Remote Compute 主机

宿主机守护进程读取 `~/.config/opl-flow/instance.json` 和绑定 Instance 的 `fleet/nodes.json`，发现已批准的非本机节点，并从 `~/.config/opl-flow/fleet/routes.json` 读取私有 SSH 与电源路由。在宿主机上可用 `OPL_FLOW_INSTANCE_POINTER` 和 `OPL_FLEET_ROUTES_PATH` 覆盖路径。LAN TCP 探测在一秒内成功时优先走 LAN SSH 别名，否则走默认 SSH 路由。

在 `~/.config/opl-gemini-companion/config.json` 中按主机 ID 补充云主机或覆盖 Fleet 节点配置。`enabled: false` 会隐藏并停用节点。配置允许附加未知字段。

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

在宿主机配置 SSH 别名、信任主机密钥并验证非交互认证。GCP 电源操作继承宿主机 gcloud 登录。远端执行、文件与后台任务使用 Python 3 标准库，shell 命令使用 Bash。Gemini 侧开放文件 IPC 目录即可。需要强制通过宿主机 daemon 的连接可设置 `OPL_DAEMON_MODE=required`。

`allowed_remote_roots` 约束远端文件读写与命令工作目录。进程访问范围由远端 SSH 账号的 OS 权限决定。`remote_compute.command_blacklist` 可追加命令拦截正则。支持先调用 `select_remote_host` 按能力标签（`requires`）、专长（`prefer`）、内存与 GPU 需求自动选出最佳节点（优先复用 `opl-fleet select` 评分，不可用时回退本地注册表评分并合并云主机），或在 `remote_exec`、`remote_job_start`、`remote_repo_run` 中直接传 `host: "auto"`（配合 `allow_wake` 与 `acquire_lease`）一键选机、可选加锁与释放；用带 `probe: true` 的 `list_remote_hosts` 分别查看 SSH 与 Tailscale 状态。短命令优先通过 `remote_exec` 传 `argv`；代码切片测试可使用 `remote_repo_run` 在隔离 detached worktree 中拉取指定引用执行并自动清理；长任务用 `remote_job_start` 派发，再通过 `remote_job_status` 和 `next_offset` 读进度，状态与日志保存在远端 `~/.opl-remote-jobs`（Worker 默认自动注入 `~/.local/bin` 等用户态 PATH，且在进入完成/失败终态时一次性补录 `opl-fleet` 运行历史并释放关联租约）。启停前核对费用和影响，重要产物及时保存以应对 Spot 抢占。

### 5. 环境变量参考

| 环境变量 | 默认值 | 作用 |
| --- | --- | --- |
| `CODEX_BIN` / `CLAUDE_BIN` / `AGY_BIN` / `DSH_BIN` | 自动探测 | 显式指定下游 CLI 可执行文件路径 |
| `CUA_DRIVER_BIN` | 自动探测 | 显式指定 `cua-driver` 路径 |
| `OPL_DESKTOP_BACKEND` | `auto` | 桌面驱动选择：`auto`、`custom`、`cua` 或 `dsh` |
| `OPL_DESKTOP_MCP_BIN` / `OPL_DESKTOP_MCP_ARGS` | 未设置 | 指定自定义标准 stdio 桌面/浏览器 MCP 命令与参数 |
| `OPL_DAEMON_ALLOWED_ROOTS` | `$HOME`（App 托管时） | 冒号分隔的允许工作目录白名单 |
| `OPL_COMPANION_CONFIG_PATH` | `~/.config/opl-gemini-companion/config.json` | 主配置文件路径（兼容 `OPL_GATEWAY_CONFIG_PATH` 与 `gateway.json`） |
| `OPL_GATEWAY_BASE_URL` | 未设置 | 全局可选网关基准地址 |
| `OPL_GATEWAY_CLAUDE_API_KEY` / `_GEMINI_API_KEY` / `_OPENAI_API_KEY` | 读配置文件 | 环境变量方式按端注入自定义 API Key |
| `OPL_CLAUDE_REQUIRE_GATEWAY` | `0`（关闭） | 设为 `1` 时要求 `claude` 必须配置自定义网关，否则 fail-closed 拦截 |
| `OPL_CODEX_IDLE_TIMEOUT_MS` | `120000` | 共享 `codex app-server` 空闲自动回收时间（毫秒） |
| `OPL_CODEX_AUTO_ARCHIVE` | `1`（开启） | 新建（未传 `thread_id`）Codex 任务成功完成后自动归档会话；设为 `0` 关闭 |
| `OPL_BRIDGE_MAX_CONCURRENT` | `32` | 允许同时运行的异步任务并发上限 |
| `OPL_BRIDGE_MAX_HISTORY` | `200` | 磁盘与内存滑动保留的历史任务上限 |

## 常见问题与排障

| 现象 | 原因与解决方法 |
| --- | --- |
| **每次调 MCP 都要弹窗点允许** | `Agent Runner` 全部工具均已声明 `destructiveHint: false`；`Desktop Control` 为只读与安全查询工具自动补齐 `destructiveHint: false`（同时保留点击、输入等动作的破坏性标注）。请在 Gemini Connectors **重载 MCP** 并**新开对话**，再按需开启 **Allow always**。 |
| **Codex / 下游 CLI 报网络或连接超时** | 请求未经过宿主机守护进程而被 Gemini 沙盒断网。请启动 `OPL Fleet Host.app` 或运行 `npm run daemon:install`，并确认状态栏显示 `后台服务运行中`。 |
| **续接 Codex 线程报 `already has an active writer`** | Codex Desktop 对当前已加载线程持有写入锁。可省略 `thread_id` 新开持久化线程，或使用 `codex_steer_thread` 发送中途干预，也可先关闭桌面端窗口再续接。 |
| **调用 `claude` 提示未配置网关（`require_gateway enabled`）** | 当前开启了 `OPL_CLAUDE_REQUIRE_GATEWAY=1` 或 `require_claude_gateway: true`。如需使用本机 Claude Code 原生登录态，取消该开关并重启服务；如需走代理，补全 API Key 与 `base_url` 即可。 |

## 开发、构建、类型检查与测试

项目源码位于 `Sources/GeminiCompanion/*.swift`、`Tests/GeminiCompanionTests/*.swift`、`src/*.ts`、`bin/*.ts` 与 `test/*.ts`，Node.js 服务端保持零第三方运行时依赖，macOS 应用通过 SwiftPM 集成 Sparkle 2：

```bash
npm run doctor           # 环境体检、自包含 App 检测与 MCP 非交互握手验证
npm test                 # 运行全部 TypeScript 单元测试（Node.js 原生执行）
npm run test:swift       # 运行 Swift / Sparkle 2 单元测试
npm run build:app        # 编译并签名自包含 OPL Fleet Host.app
npm run verify:sparkle   # 校验 Sparkle 2 契约与 Ed25519 appcast 签名
npm run build:dmg        # 构建 Universal DMG 与 .sha256 校验文件
npm run typecheck        # 严格 TypeScript 类型检查（需先 npm install 安装 devDependencies）
```

## 许可证

本项目采用 **[Apache License 2.0](LICENSE)** 开源，零第三方运行时 npm 依赖，基于严格 TypeScript（Node.js 标准库）与 macOS 原生 Swift / AppKit 构建。
