<p align="center"><a href="README.md">English</a> | <strong>中文</strong></p>

# OPL Gemini Mac Bridge

**为 Gemini for Mac 打造的本地 MCP 桥接层，用中文派发任务给本机 Codex、DSH、Claude Code 或 Antigravity，也可连接桌面操控工具。**

本套件拆分为两个职责独立的 Local MCP，你可以按需启用一个或同时启用两个：

- **`OPL Desktop Control`（桌面与浏览器操控）**：优先对接 [Cua Driver](https://github.com/trycua/cua/blob/main/libs/cua-driver/README.md)，未安装时回退到 DeepSeek Harness `dsh --profile cua-mcp`。只读工具标注为只读，可能改变应用状态的操作保留潜在破坏性标记。
- **`OPL Agent Runner`（统一派活给本机编码 Agent）**：
  - **Codex 持久化会话**：多个任务共用本机的 `codex app-server` 子进程，空闲后自动回收。任务写入当前 `CODEX_HOME` 下的线程库，默认通常是 `~/.codex`，返回 `codex://threads/<id>`。若 Codex 桌面端使用相同的 `CODEX_HOME`，可从桌面端打开该会话。Bridge 启动自己的 `codex app-server` 进程，不会连接 Codex Desktop 内部的进程。支持续接 `thread_id`、指定 `model` 和 `reasoning_effort`。
  - **DSH、Claude Code 与 Antigravity**：DSH 通过 `dsh --profile <profile>`（默认 `headless`）执行单次任务，所有后端异步返回任务编号。
  - **跨 MCP 重启查询任务**：任务元数据与输出日志保存在本机，可在 MCP 重启后查询进度和项目改动摘要。
  - **中文任务提示**：工具标题、字段说明和建议任务描述采用中文。MCP 注解是界面提示，不会授予文件、网络或应用权限。

## 环境准备

- macOS（Apple Silicon / Intel，建议 macOS 14+），已安装 **Node.js `>= 20`**
- 至少安装一个本机任务 CLI（`codex`、`dsh`、`claude` 或 `agy`）
- 如需后台桌面操控，按官方 [Cua Driver 文档](https://github.com/trycua/cua/blob/main/libs/cua-driver/README.md) 安装独立 `cua-driver`（MIT 协议）或 macOS 26+ 上的 Cua Spaces，并运行 `cua-driver permissions grant` 与 `cua-driver permissions status` 完成 macOS 辅助功能与录屏授权。

## 3 步快速上手

### 第 1 步：运行一键环境体检

先克隆仓库，再运行环境检查：

```bash
git clone https://github.com/gaofeng21cn/opl-gemini-mac-bridge.git
cd opl-gemini-mac-bridge
npm run doctor
```

`doctor` 会自动检测本机 `cua-driver`、`dsh`、`codex`、`claude`、`agy` 的绝对路径，验证非交互 `/bin/sh -c` MCP 握手与工具注解，并打印可直接复制的 Gemini for Mac 配置项。

### 第 2 步：在 Gemini for Mac 添加两个 Local MCP

1. 打开 **Gemini for Mac**，切换到 **Task Mode**（右上角切换或按 `⌘.`）。
2. 进入 **Customize → Connectors → + Add custom app → Local MCP**（或 **Settings → Connected Apps → + Add Custom App → Local MCP**）。
3. 分别添加以下两个服务（注意不要把两个脚本填反）：

| 配置项 | MCP #1（后台操作电脑） | MCP #2（派活给 Codex / Claude / Agy） |
| --- | --- | --- |
| **Server Name** | `OPL Desktop Control` | `OPL Agent Runner` |
| **Description** | `后台操控 Mac 桌面和浏览器；优先使用 Cua Driver` | `用中文把任务交给本机 Codex、DSH、Claude Code 或 Antigravity` |
| **Command** | `<仓库路径>/bin/desktop-mcp.sh` | `<仓库路径>/bin/agent-runner-mcp.sh` |
| **Sandbox** | 先选 `Default mode`，再按系统提示授予驱动权限 | `Custom Access`：开放目标项目目录和所选助手的配置与状态目录。确实需要联网的后端再开启 **Network** |
| **审批设置** | 在 Gemini 审批设置中核对桌面操作范围 | 看清中文任务内容后按你的工作流设置批准权限 |

### 第 3 步：验证连接并挂载安全护栏

在 Gemini Task Mode **新开一个对话**，发送：

```text
请用中文告诉我本机已经安装了哪些任务助手，以及当前能否查看任务进度。
```

同时建议配合使用以下两份模板：

- [推荐系统提示词与停损规则](profiles/gemini-system-prompt.md)
- [高权限本地操控安全检查清单](profiles/safety-checklist.md)

## 常用能力与进阶用法

| 想做什么 | 使用方式 |
| --- | --- |
| **查看本机全部 Codex 会话与进度** | 调用 `codex_list_threads`（支持按 `cwd`、标题关键词、归档状态筛选，并标注内存加载状态）和 `codex_read_thread`（只读查看状态、当前 `active_turn_id` 与最近多轮消息摘要，不抢占写入锁）。 |
| **向运行中的 Codex 会话中途干预或中断** | 调用 `codex_steer_thread`（`turn/steer`）向运行中回合注入补充指示，或调用 `codex_interrupt_thread`（`turn/interrupt`）中断当前回合（均自动探测 `active_turn_id`）。 |
| **管理 Codex 会话生命周期** | 调用 `codex_manage_thread`，支持 `rename`（重命名）、`archive`（归档）、`unarchive`（取消归档）、`fork`（分叉新建分支会话）、`unsubscribe`（取消订阅释放内存）。 |
| **在 Codex 桌面端查看派发的任务** | 用中文交代目标项目和任务。返回的 `codex://threads/<id>` 可在 Codex 桌面端打开，前提是两边读取同一个 `CODEX_HOME`。 |
| **向已有 Codex 线程续接或同步上下文** | 调用 `start_agent_job` 时传入 `thread_id: "codex://threads/<id>"`（或纯 UUID），即可在原线程继续追加 turn。 |
| **从终端直接向 Codex 线程同步消息** | 运行 `npm run sync:codex -- --thread codex://threads/<id> --cwd <项目路径> --message-file <消息文件>`。 |
| **回退旧版无头 `codex exec` 模式** | 启动 `agent-runner-mcp.sh` 时设置环境变量 `OPL_CODEX_MODE=exec`。 |
| **强制指定桌面操控后端** | 为 `desktop-mcp.sh` 设置 `OPL_DESKTOP_BACKEND=cua` 或 `OPL_DESKTOP_BACKEND=dsh`（默认 `auto`，优先 `cua-driver`）。 |

### 常用环境变量

| 变量名 | 默认值 | 作用 |
| --- | --- | --- |
| `CODEX_BIN` / `CLAUDE_BIN` / `AGY_BIN` | 自动探测 | 显式指定对应 CLI 可执行文件的绝对路径 |
| `CUA_DRIVER_BIN` / `DSH_BIN` | 自动探测 | 显式指定桌面操控驱动路径 |
| `OPL_CODEX_MODE` | `app-server` | 设为 `exec` 可回退到旧版无头 `codex exec` |
| `OPL_CODEX_IDLE_TIMEOUT_MS` | `120000` | 共享 `codex app-server` 进程在无活跃任务后的自动休眠回收时间（毫秒） |
| `OPL_BRIDGE_MAX_CONCURRENT` | `32` | 允许同时运行的异步任务并发上限 |
| `OPL_BRIDGE_MAX_HISTORY` | `200` | 磁盘与内存中自动滑动保留的历史已完成任务数量上限 |
| `OPL_BRIDGE_STATE_DIR` | `/tmp/opl-gemini-mac-bridge` | 任务元数据、日志与守护进程 IPC 持久化目录 |
| `OPL_DAEMON_MODE` | `auto` | 薄代理模式：`auto`（优先连外部守护进程，未启动时回退本地）、`required` 或 `off` |
| `OPL_DAEMON_TRANSPORT` | `auto` | 守护进程通信通道：`auto`（Unix Socket 优先，被沙盒拦截自动切文件队列 IPC）、`unix_socket` 或 `file_ipc` |
| `OPL_DAEMON_ALLOWED_ROOTS` | 不限制 | 冒号分隔的允许工作区绝对路径白名单（由守护进程强制校验） |
| `OPL_DESKTOP_BACKEND` | `auto` | 桌面驱动选择：`auto`、`cua` 或 `dsh` |

### 彻底避开 Gemini 双层沙盒（推荐：启用独立后台守护进程）

把 `opl-agent-daemon` 通过 macOS `launchd` 独立运行在 Gemini 进程树之外，让 Codex / Claude / Git 直接拥有本机完整网络、`~/.codex` 与 SSH 权限，而 MCP 仅做轻量通讯代理：

```bash
OPL_DAEMON_ALLOWED_ROOTS="$HOME/workspace" npm run daemon:install
npm run daemon:status
```

MCP 薄代理会自动通过 Unix Domain Socket（`/tmp/opl-gemini-mac-bridge/daemon.sock`）连接守护进程；即使 Gemini 沙盒连 Socket 也拦截，也会自动无感回退到纯文件队列 IPC（`/tmp/opl-gemini-mac-bridge/ipc/`），**无需任何网络权限即可稳定通信**。

## 常见问题与排障

| 现象 | 原因与解决方法 |
| --- | --- |
| **频繁出现批准提示** | 重载 Local MCP 并新开对话，让 Gemini 读取最新的中文标题和注解。只读操作可与会修改文件或应用状态的操作分别配置。注解只是提示，不会改变 Gemini 的权限设置。 |
| **Codex 日志报 `ERROR: Reconnecting... waiting for network`** | Gemini Local MCP 沙盒默认拦截了子进程出网。请在该 MCP 的 **Sandbox → Custom Access** 中开启 **Network（网络访问）**。 |
| **Codex 桌面端找不到派发的任务** | 查看返回的会话链接，并核对 Bridge 与 Codex 桌面端使用的 `CODEX_HOME` 是否相同。Bridge 会自行启动 `codex app-server`，并把会话保存到该配置目录。 |
| **续接线程时报 `already has an active writer`** | Codex 桌面端进程对当前加载的线程持有进程级写入锁。可改用**不传 `thread_id` 新开持久化线程**，或先完全退出 Codex 桌面端释放锁后再续接。 |
| **连上后只看到 Codex/Claude/Agy，看不到桌面操控工具** | 说明 `OPL Desktop Control` 指向了 `bin/agent-runner-mcp.sh`。请确认桌面操控指向 `bin/desktop-mcp.sh`，编码派活指向 `bin/agent-runner-mcp.sh`。 |

## 日常维护与测试

```bash
npm run doctor
npm test
```

## 关于

本仓库采用 [MIT 许可](LICENSE)，运行时仅使用 Node.js 标准库。
