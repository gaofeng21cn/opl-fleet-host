<p align="center"><a href="README.md">English</a> | <strong>中文</strong></p>

# OPL Gemini Companion

**为 Gemini for Mac（Task Mode）打造的零依赖本地伴侣套件——装上后台操控桌面与浏览器的“手和眼”，并通过宿主机常驻守护进程与 macOS 状态栏图标，把工程任务无缝派发给本机 Codex、DeepSeek Harness（DSH）、Antigravity 与 Claude Code。**

本套件由 **1 个统一状态栏伴侣 App + 1 个宿主机守护进程 + 2 个职责解耦的 Local MCP** 组成：

- **`Gemini Companion.app`（macOS 状态栏常驻图标）**：原生轻量 Swift 应用（无 Dock 图标），在同一张状态栏菜单里统一监控 **Agent 守护进程**与 **Cua Driver / DSH 桌面驱动**的运行状态，实时显示活跃任务数与最近任务，支持一键启停守护进程、触发桌面权限授权和查看日志。
- **`opl-agent-daemon`（宿主机 `LaunchAgent` 守护进程）**：运行在 Gemini 沙盒之外，通过 Unix Socket + 零网络文件队列（File-Queue IPC，带 64 字符随机令牌鉴权）承接 MCP 转发，彻底解决 Gemini 沙盒断网、频繁弹窗要权限和目录隔离问题。
- **`OPL Desktop Control`（Local MCP #1：桌面与浏览器操控）**：优先对接 [Cua Driver](https://github.com/trycua/cua/blob/main/libs/cua-driver/README.md)（同时覆盖**后台桌面操控不抢焦点**与**无插件 CDP 浏览器标签页操控**），未安装时自动回退到 `dsh --profile cua-mcp`；内置注解代理 `desktop-mcp-proxy.mjs` 自动补齐 `destructiveHint: false`。
- **`OPL Agent Runner`（Local MCP #2：多 Harness 统一派活）**：
  - **`codex`**：默认经**单进程多路复用 `codex app-server`**（空闲自动休眠回收），持久化写入 `~/.codex` 并返回 `codex://threads/<id>`，在 Codex 桌面端 / OPL App 中立即可见、可围观、可接管；支持 `thread_id` 续接与 `reasoning_effort`（`low`–`max`）。
  - **`dsh` / `agy` / `claude`**：统一异步派活，秒级返回 `job_id`，支持跨 MCP 重启持久化查询；内置 **OPL Gateway 凭据路由**（对齐 `opl-dsh`，对 `claude` 默认 fail-closed 强制走 OPL Gateway，绝不误用个人 `claude.ai` 计费）。

## 环境准备

- macOS（Apple Silicon / Intel，建议 macOS 14+），已安装 **Node.js `>= 20`**
- 至少安装一个本机编码 CLI（`codex`、`dsh`、`agy` 或 `claude`）
- 如需后台桌面与浏览器操控，按官方 [Cua Driver 文档](https://github.com/trycua/cua/blob/main/libs/cua-driver/README.md) 安装独立 `cua-driver`（MIT 协议）或 macOS 26+ 上的 Cua Spaces，并运行 `cua-driver permissions grant` 完成 macOS 辅助功能与录屏授权。

## 4 步快速上手

### 第 1 步：运行环境体检与安装宿主机守护进程

在仓库目录运行：

```bash
npm run doctor
npm run daemon:install
```

`daemon:install` 会注册并启动 `com.opl.agent-daemon`（`LaunchAgent`），让所有下游 Harness 在宿主机原生网络与凭据环境中运行。

### 第 2 步：编译并启动状态栏伴侣图标（`Gemini Companion.app`）

```bash
sh bin/build-menubar.sh --install && open "/Applications/Gemini Companion.app"
```

启动后右上角状态栏会出现 `Gemini Companion` 图标，可随时查看 Agent 守护进程、桌面驱动（Cua Driver / DSH）与最近任务状态。

### 第 3 步：配置下游 Harness 的 OPL Gateway API Key（可选，参考 `opl-dsh`）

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

配置后运行 `npm run daemon:install` 重启守护进程，并用 `npm run doctor` 核验所有后端的 OPL Gateway 就绪状态。

### 第 4 步：在 Gemini for Mac 添加两个 Local MCP

1. 打开 **Gemini for Mac**，切换到 **Task Mode**（`⌘.`）。
2. 进入 **Customize → Connectors → + Add custom app → Local MCP**，分别添加：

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
| **向已有 Codex 线程续接或同步上下文** | 传入 `thread_id: "codex://threads/<id>"`（或在终端运行 `npm run sync:codex -- --thread ...`）。 |
| **调用 DeepSeek Harness（`dsh`）** | 传入 `backend="dsh"`，可选 `profile`（默认 `headless`）。 |
| **查看或重启守护进程** | 点击菜单栏 `Gemini Companion` 图标，或运行 `npm run daemon:status` / `npm run daemon:install`。 |

| 环境变量 | 默认值 | 作用 |
| --- | --- | --- |
| `CODEX_BIN` / `DSH_BIN` / `CLAUDE_BIN` / `AGY_BIN` | 自动探测 | 显式指定下游 CLI 绝对路径 |
| `CUA_DRIVER_BIN` | 自动探测 | 显式指定 `cua-driver` 路径 |
| `OPL_GATEWAY_CONFIG_PATH` | `~/.config/opl-gemini-companion/gateway.json` | OPL Gateway 凭据配置文件路径 |
| `OPL_GATEWAY_CLAUDE_API_KEY` / `OPL_GATEWAY_GEMINI_API_KEY` | 读配置文件 | 环境变量方式注入 OPL Gateway 分组 Key |
| `OPL_CODEX_IDLE_TIMEOUT_MS` | `120000` | 共享 `codex app-server` 空闲自动回收时间（毫秒） |
| `OPL_BRIDGE_MAX_CONCURRENT` | `32` | 允许同时运行的异步任务并发上限 |
| `OPL_BRIDGE_MAX_HISTORY` | `200` | 磁盘与内存自动滑动保留的历史任务上限 |
| `OPL_DESKTOP_BACKEND` | `auto` | 桌面驱动选择：`auto`、`cua` 或 `dsh` |

## 常见问题与排障

| 现象 | 原因与解决方法 |
| --- | --- |
| **每次调 MCP 都要弹窗点允许** | 所有工具已声明 `destructiveHint: false`。请在 Gemini Connectors **重载 MCP** 并**新开对话**，再勾选自动允许。 |
| **Codex 报 `waiting for network` / `http/request failed`** | 说明请求未经过宿主机守护进程而被 Gemini 沙盒断网。运行 `npm run daemon:install` 并在菜单栏确认 `Agent 守护进程: 运行中`。 |
| **续接线程时报 `already has an active writer`** | Codex 桌面端对已加载线程持有进程级写入锁。可改用不传 `thread_id` 新开持久化线程，或先退出桌面端再续接。 |
| **调用 `claude` 时报 `requires an OPL Gateway API key`** | 这是内置的 fail-closed 防误扣费保护。请在 `~/.config/opl-gemini-companion/gateway.json` 中填写 `claude_api_key` 后重启守护进程。 |

## 日常维护与测试

```bash
npm run doctor
npm test
node --test test/gateway-env.test.mjs
```

## 关于

本仓库属于 One Person Lab 生态工具，采用 [MIT 许可](package.json)，零第三方 npm 运行时依赖，仅依赖 Node.js 标准库与 macOS 原生 Swift/AppKit。
