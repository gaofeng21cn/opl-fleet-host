<p align="center">
  <img src="assets/branding/opl-gemini-companion-logo.svg" alt="OPL Gemini Companion 标志" width="132" />
</p>

<p align="center"><strong>中文</strong> | <a href="./README.en.md">English</a></p>

<h1 align="center">OPL Gemini Companion</h1>

<p align="center"><strong>为 Gemini for Mac（Task Mode）打造的零运行时依赖本地伴侣套件</strong></p>
<p align="center">后台桌面与浏览器操控 · macOS 状态栏常驻 · TypeScript 原生守护进程 · Codex / DSH / Antigravity / Claude 多引擎派活</p>

<p align="center">
  <img src="assets/branding/opl-gemini-companion-architecture.svg" alt="OPL Gemini Companion 架构示意图" width="100%" />
</p>

OPL Gemini Companion 为 **Gemini for Mac（Task Mode）** 装上后台操控桌面与浏览器的“手和眼”，并通过宿主机常驻守护进程与 macOS 状态栏应用，把工程任务无缝派发给本机 **Codex、DeepSeek Harness（DSH）、Antigravity 与 Claude Code**。全部服务端代码采用严格 **TypeScript** 编写，基于 Node.js（`>= 22.18`）原生类型擦除直接执行，保持**零外部运行时 npm 依赖**。

## 核心组件

本套件由 **1 个原生状态栏伴侣 App + 1 个宿主机守护进程 + 2 个职责解耦的 Local MCP** 组成：

- **`Gemini Companion.app`（macOS 状态栏常驻图标）**：原生轻量 Swift 应用（`LSUIElement`，无 Dock 图标），直接托管 `opl-agent-daemon`（让派生的子 Agent 自动继承本 App 的 macOS TCC / 完全磁盘访问权限），在同一张菜单里监控 **Agent 守护进程**与 **Cua Driver / DSH 桌面驱动**状态，支持查看活跃任务、一键启停与日志定位。
- **`opl-agent-daemon`（宿主机守护进程，`src/agent-daemon.ts`）**：运行在 Gemini 沙盒之外，通过 Unix Socket + 零网络文件队列（File-Queue IPC，64 字符随机令牌鉴权 + `OPL_DAEMON_ALLOWED_ROOTS` 目录白名单）承接 MCP 转发，彻底规避 Gemini 沙盒断网与目录隔离问题。
- **`OPL Desktop Control`（Local MCP #1：桌面与浏览器操控）**：优先对接 [Cua Driver](https://github.com/trycua/cua/blob/main/libs/cua-driver/README.md)（同时覆盖**后台桌面操控不抢焦点**与**无插件 CDP 浏览器标签页操控**），未安装时自动回退到 `dsh --profile cua-mcp`；内置注解代理 `src/desktop-mcp-proxy.ts` 自动补齐 `readOnlyHint` 与 `destructiveHint`。
- **`OPL Agent Runner`（Local MCP #2：多 Harness 统一派活，`src/agent-runner-mcp.ts`）**：
  - **`codex`**：默认经**单进程多路复用 `codex app-server`**（空闲自动休眠回收），持久化写入 `~/.codex` 并返回 `codex://threads/<id>`，在 Codex 桌面端 / OPL App 中立即可见、可围观、可接管；支持 `thread_id` 续接、`reasoning_effort`（`low`–`max`），以及 `codex_list_threads` / `codex_read_thread` / `codex_steer_thread` / `codex_interrupt_thread` / `codex_manage_thread` 全套线程控制工具。
  - **`dsh` / `agy` / `claude`**：统一异步派活，秒级返回 `job_id`，支持跨 MCP 重启持久化查询；内置 **OPL Gateway 凭据路由**（对齐 `opl-dsh`，对 `claude` 默认 fail-closed 强制走 OPL Gateway，绝不误用个人 `claude.ai` 计费）。

## 环境准备

- macOS（Apple Silicon / Intel，建议 macOS 14+），已安装 **Node.js `>= 22.18`**（原生直接执行 TypeScript，无需额外构建步骤）
- 至少安装一个本机编码 CLI（`codex`、`dsh`、`agy` 或 `claude`）
- 如需后台桌面与浏览器操控，按官方 [Cua Driver 文档](https://github.com/trycua/cua/blob/main/libs/cua-driver/README.md) 安装独立 `cua-driver`（MIT 协议）或 macOS 26+ 上的 Cua Spaces，并运行 `cua-driver permissions grant` 完成 macOS 辅助功能与录屏授权

## 3 步快速上手

### 第 1 步：体检并编译启动状态栏伴侣（`Gemini Companion.app`）

`Gemini Companion.app` 会直接托管 `opl-agent-daemon`、默认启用 `OPL_DAEMON_ALLOWED_ROOTS="$HOME"`，并在首次启动时引导完成**完全磁盘访问权限**设置：

```bash
npm run doctor
sh bin/build-menubar.sh --install && open "/Applications/Gemini Companion.app"
```

*（如不需要状态栏图标、仅在终端托管 LaunchAgent：`OPL_DAEMON_ALLOWED_ROOTS="$HOME" npm run daemon:install`。）*

### 第 2 步：配置下游 Harness 的 OPL Gateway API Key（可选，对齐 `opl-dsh`）

- **`codex`**：直接继承由 `opl-dsh` 一键配置好的 `~/.codex/config.toml` 与 macOS 钥匙串。
- **`dsh`**：原生继承 `~/.dsh` 的 OPL Gateway 登录态。
- **`claude`（强制 Gateway）与 `agy`（可选 Gateway 覆写）**：创建 `~/.config/opl-gemini-companion/gateway.json`（权限 `chmod 600`）：

```json
{
  "base_url": "https://gateway.medopl.com/v1",
  "claude_api_key": "<你的 OPL Gateway Claude 分组 API Key>",
  "gemini_api_key": "<可选：你的 OPL Gateway Gemini 分组 API Key>"
}
```

配置完成后在状态栏点击 **重启服务**（或运行 `npm run daemon:install`），再用 `npm run doctor` 核验各后端就绪状态。

### 第 3 步：在 Gemini for Mac 添加两个 Local MCP

打开 **Gemini for Mac → Task Mode（`⌘.`）→ Customize → Connectors → + Add custom app → Local MCP**，分别添加：

| 配置项 | MCP #1（桌面与浏览器操控） | MCP #2（多 Harness 派活） |
| --- | --- | --- |
| **Server Name** | `OPL Desktop Control` | `OPL Agent Runner` |
| **Description** | `Background macOS desktop & CDP browser control via Cua Driver` | `Host-daemon runner for Codex (app-server), DSH, Antigravity, and Claude Code` |
| **Command** | `<仓库路径>/bin/desktop-mcp.sh` | `<仓库路径>/bin/agent-runner-mcp.sh` |
| **Sandbox** | 先选 `Default mode`（若遇 socket `EPERM` 再切 `Custom Access`） | `Custom Access`：放行 `/tmp/opl-gemini-companion`（连接宿主机守护进程即可，无需给 MCP 开高危网络权限） |
| **审批设置** | 重载后按需开启 **Allow always** | 重载并新开对话后开启 **Allow always** |

安全与协作护栏模板：

- [推荐系统提示词与停损规则](profiles/gemini-system-prompt.md)
- [高权限本地操控安全检查清单](profiles/safety-checklist.md)

## 常用能力与环境变量

| 想做什么 | 使用方式 |
| --- | --- |
| **派发可在 Codex 桌面端实时监管的任务** | 调用 `start_agent_job`（`backend="codex"`、`model="gpt-6.2-sol"`、`reasoning_effort="xhigh"`），返回 `codex://threads/<id>` 直接在桌面端打开。 |
| **查看、纠偏或管理本机全部 Codex 会话** | 调用 `codex_list_threads`、`codex_read_thread`、`codex_steer_thread`、`codex_interrupt_thread` 或 `codex_manage_thread`。 |
| **向已有 Codex 线程续接或同步上下文** | 传入 `thread_id: "codex://threads/<id>"`（或在终端运行 `npm run sync:codex -- --thread ...`）。 |
| **调用 DeepSeek Harness（`dsh`）** | 传入 `backend="dsh"`，可选 `profile`（默认 `headless`）。 |
| **查看或重启守护进程** | 点击菜单栏 `Gemini Companion` 图标，或运行 `npm run daemon:status` / `npm run daemon:install`。 |

| 环境变量 | 默认值 | 作用 |
| --- | --- | --- |
| `CODEX_BIN` / `DSH_BIN` / `CLAUDE_BIN` / `AGY_BIN` | 自动探测 | 显式指定下游 CLI 绝对路径 |
| `CUA_DRIVER_BIN` | 自动探测 | 显式指定 `cua-driver` 路径 |
| `OPL_DAEMON_ALLOWED_ROOTS` | `$HOME`（App 托管时） | 冒号分隔的允许工作目录白名单 |
| `OPL_GATEWAY_CONFIG_PATH` | `~/.config/opl-gemini-companion/gateway.json` | OPL Gateway 凭据配置文件路径 |
| `OPL_GATEWAY_CLAUDE_API_KEY` / `OPL_GATEWAY_GEMINI_API_KEY` | 读配置文件 | 环境变量方式注入 OPL Gateway 分组 Key |
| `OPL_CODEX_IDLE_TIMEOUT_MS` | `120000` | 共享 `codex app-server` 空闲自动回收时间（毫秒） |
| `OPL_BRIDGE_MAX_CONCURRENT` | `32` | 允许同时运行的异步任务并发上限 |
| `OPL_BRIDGE_MAX_HISTORY` | `200` | 磁盘与内存自动滑动保留的历史任务上限 |
| `OPL_DESKTOP_BACKEND` | `auto` | 桌面驱动选择：`auto`、`cua` 或 `dsh` |

## 常见问题与排障

| 现象 | 原因与解决方法 |
| --- | --- |
| **每次调 MCP 都要弹窗点允许** | `OPL Agent Runner` 全部工具均已声明 `destructiveHint: false`；`OPL Desktop Control` 为只读与安全导航类工具自动补齐 `destructiveHint: false`（同时保留 `cua-driver` 原生对点击、输入等动作的破坏性标注）。请在 Gemini Connectors **重载 MCP** 并**新开对话**，再按需开启 **Allow always**。 |
| **Codex 报 `waiting for network` / `http/request failed`** | 说明请求未经过宿主机守护进程而被 Gemini 沙盒断网。启动 `Gemini Companion.app` 或运行 `npm run daemon:install`，并确认状态栏显示 `后台服务运行中`。 |
| **续接线程时报 `already has an active writer`** | Codex 桌面端对已加载线程持有进程级写入锁。可改用不传 `thread_id` 新开持久化线程，或先退出桌面端再续接。 |
| **调用 `claude` 时报 `requires an OPL Gateway API key`** | 这是内置的 fail-closed 防误扣费保护。请在 `~/.config/opl-gemini-companion/gateway.json` 中填写 `claude_api_key` 后重启服务。 |

## 开发、类型检查与测试

项目源码全部位于 `src/*.ts`、`bin/*.ts`、`test/*.ts` 与 `menubar/*.swift`，运行时无需安装任何第三方依赖；需要运行严格静态类型检查时可按需安装 `devDependencies`：

```bash
npm run doctor        # 环境体检与 MCP 握手验证
npm test              # 运行全部 TypeScript 单元测试（Node 原生执行）
npm run typecheck     # 严格 TypeScript 类型检查（需先 npm install 安装 devDependencies）
```

## 关于

本仓库属于 One Person Lab 生态工具，采用 [MIT 许可证](LICENSE)，零第三方 npm 运行时依赖，基于严格 TypeScript（Node.js 标准库）与 macOS 原生 Swift/AppKit 构建。
