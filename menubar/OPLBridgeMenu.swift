import AppKit
import Foundation

struct DaemonMeta: Decodable {
    let pid: Int?
    let version: String?
    let started_at: String?
    let socket_path: String?
    let ipc_dir: String?
}

struct JobMeta: Decodable {
    let id: String
    let backend: String?
    let status: String?
    let workdir: String?
    let started_at: String?
}

enum DesktopDriverState {
    case cuaDriver(path: String)
    case dshFallback(path: String)
    case missing
}

final class OPLGeminiCompanionMenuDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var timer: Timer?

    private let stateDir: String
    private let repoDir: String
    private let launchAgentLabel = "com.opl.agent-daemon"

    override init() {
        let env = ProcessInfo.processInfo.environment
        self.stateDir = env["OPL_BRIDGE_STATE_DIR"] ?? "/tmp/opl-gemini-companion"
        if let explicitRepo = env["OPL_BRIDGE_REPO_DIR"], !explicitRepo.isEmpty {
            self.repoDir = explicitRepo
        } else {
            let bundlePath = Bundle.main.bundlePath
            let parent = URL(fileURLWithPath: bundlePath).deletingLastPathComponent().deletingLastPathComponent().path
            if FileManager.default.fileExists(atPath: "\(parent)/bin/install-launchagent.sh") {
                self.repoDir = parent
            } else {
                self.repoDir = "\(NSHomeDirectory())/workspace/app/opl-gemini-companion"
            }
        }
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        refreshStatus()
        timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.refreshStatus()
        }
    }

    private func isPidAlive(_ pid: Int) -> Bool {
        guard pid > 0 else { return false }
        if kill(Int32(pid), 0) == 0 { return true }
        return errno == EPERM
    }

    private func loadDaemonMeta() -> (DaemonMeta?, Bool) {
        let metaURL = URL(fileURLWithPath: "\(stateDir)/daemon.json")
        guard let data = try? Data(contentsOf: metaURL),
              let meta = try? JSONDecoder().decode(DaemonMeta.self, from: data),
              let pid = meta.pid else {
            return (nil, false)
        }
        return (meta, isPidAlive(pid))
    }

    private func detectDesktopDriver() -> DesktopDriverState {
        let home = NSHomeDirectory()
        let fm = FileManager.default
        let cuaCandidates = [
            "\(home)/.local/bin/cua-driver",
            "/opt/homebrew/bin/cua-driver",
            "/usr/local/bin/cua-driver",
        ]
        for path in cuaCandidates where fm.isExecutableFile(atPath: path) {
            return .cuaDriver(path: path)
        }
        let dshCandidates = [
            "/opt/homebrew/bin/dsh",
            "/usr/local/bin/dsh",
        ]
        for path in dshCandidates where fm.isExecutableFile(atPath: path) {
            return .dshFallback(path: path)
        }
        return .missing
    }

    private func loadRecentJobs(limit: Int = 5) -> (running: Int, recent: [JobMeta]) {
        let jobsDir = "\(stateDir)/jobs"
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: jobsDir) else {
            return (0, [])
        }
        var jobs: [JobMeta] = []
        for name in files where name.hasSuffix(".json") {
            let url = URL(fileURLWithPath: "\(jobsDir)/\(name)")
            if let data = try? Data(contentsOf: url),
               let job = try? JSONDecoder().decode(JobMeta.self, from: data) {
                jobs.append(job)
            }
        }
        jobs.sort { ($0.started_at ?? "") > ($1.started_at ?? "") }
        let running = jobs.filter { $0.status == "running" }.count
        return (running, Array(jobs.prefix(limit)))
    }

    @objc private func refreshStatus() {
        let (meta, alive) = loadDaemonMeta()
        let desktopDriver = detectDesktopDriver()
        let (runningCount, recentJobs) = loadRecentJobs()

        if let button = statusItem.button {
            let symbolName: String
            if !alive {
                symbolName = "bolt.slash.circle"
            } else if runningCount > 0 {
                symbolName = "arrow.triangle.2.circlepath.circle.fill"
            } else {
                symbolName = "sparkles"
            }
            if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "OPL Gemini Companion") {
                img.isTemplate = true
                button.image = img
            }
            button.title = runningCount > 0 ? " \(runningCount)" : ""
            let desktopSummary: String
            switch desktopDriver {
            case .cuaDriver: desktopSummary = "Cua Driver"
            case .dshFallback: desktopSummary = "DSH cua-mcp"
            case .missing: desktopSummary = "未安装"
            }
            button.toolTip = alive
                ? "OPL Gemini Companion · Agent 守护进程运行中 (PID \(meta?.pid ?? 0), 活跃任务: \(runningCount)) · 桌面驱动: \(desktopSummary)"
                : "OPL Gemini Companion · Agent 守护进程未运行 · 桌面驱动: \(desktopSummary)"
        }

        let menu = NSMenu()

        let titleItem = NSMenuItem(title: "OPL Gemini Companion", action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)

        // 1. Agent Daemon section
        let daemonTitle: String
        if alive, let pid = meta?.pid {
            let ver = meta?.version ?? "0.2.0"
            daemonTitle = "● Agent 守护进程: 运行中 (v\(ver) · PID \(pid))"
        } else {
            daemonTitle = "○ Agent 守护进程: 未运行"
        }
        let daemonItem = NSMenuItem(title: daemonTitle, action: nil, keyEquivalent: "")
        daemonItem.isEnabled = false
        menu.addItem(daemonItem)

        if alive {
            let ipcInfo = "   IPC: \(meta?.socket_path != nil ? "Socket" : "无") + \(meta?.ipc_dir != nil ? "FileQueue" : "无") · 运行中任务: \(runningCount)"
            let infoItem = NSMenuItem(title: ipcInfo, action: nil, keyEquivalent: "")
            infoItem.isEnabled = false
            menu.addItem(infoItem)
        }

        // 2. Desktop Driver section
        let desktopTitle: String
        switch desktopDriver {
        case .cuaDriver:
            desktopTitle = "● 桌面驱动: Cua Driver (桌面 + CDP 浏览器)"
        case .dshFallback:
            desktopTitle = "● 桌面驱动: DSH cua-mcp (兜底模式)"
        case .missing:
            desktopTitle = "○ 桌面驱动: 未检测到 cua-driver / dsh"
        }
        let desktopItem = NSMenuItem(title: desktopTitle, action: nil, keyEquivalent: "")
        desktopItem.isEnabled = false
        menu.addItem(desktopItem)

        menu.addItem(NSMenuItem.separator())

        // 3. Recent Jobs
        if !recentJobs.isEmpty {
            let jobsHeader = NSMenuItem(title: "最近任务", action: nil, keyEquivalent: "")
            jobsHeader.isEnabled = false
            menu.addItem(jobsHeader)
            for job in recentJobs {
                let backend = job.backend ?? "agent"
                let status = job.status ?? "unknown"
                let folder = URL(fileURLWithPath: job.workdir ?? "").lastPathComponent
                let item = NSMenuItem(title: "  [\(status)] \(backend) · \(folder)", action: nil, keyEquivalent: "")
                item.isEnabled = false
                menu.addItem(item)
            }
            menu.addItem(NSMenuItem.separator())
        }

        // 4. Controls
        let startTitle = alive ? "重启 Agent 守护进程" : "启动 Agent 守护进程"
        let startItem = NSMenuItem(title: startTitle, action: #selector(restartDaemon), keyEquivalent: "r")
        startItem.target = self
        menu.addItem(startItem)

        if alive {
            let stopItem = NSMenuItem(title: "停止 Agent 守护进程", action: #selector(stopDaemon), keyEquivalent: "s")
            stopItem.target = self
            menu.addItem(stopItem)
        }

        switch desktopDriver {
        case .cuaDriver:
            let permItem = NSMenuItem(title: "检查 / 授予 Cua Driver 桌面权限", action: #selector(grantCuaPermissions), keyEquivalent: "p")
            permItem.target = self
            menu.addItem(permItem)
        case .dshFallback, .missing:
            let privacyItem = NSMenuItem(title: "打开系统「隐私与安全性」设置", action: #selector(openPrivacySettings), keyEquivalent: "p")
            privacyItem.target = self
            menu.addItem(privacyItem)
        }

        let logItem = NSMenuItem(title: "查看守护进程日志", action: #selector(openLogs), keyEquivalent: "l")
        logItem.target = self
        menu.addItem(logItem)

        let refreshItem = NSMenuItem(title: "立即刷新状态", action: #selector(refreshStatus), keyEquivalent: "")
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "退出 OPL Gemini Companion", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func runShell(_ command: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", command]
        try? task.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.refreshStatus()
        }
    }

    @objc private func restartDaemon() {
        runShell("\"\(repoDir)/bin/install-launchagent.sh\" restart")
    }

    @objc private func stopDaemon() {
        let uid = getuid()
        runShell("launchctl bootout gui/\(uid)/\(launchAgentLabel) 2>/dev/null || true")
    }

    @objc private func grantCuaPermissions() {
        if case .cuaDriver(let path) = detectDesktopDriver() {
            runShell("\"\(path)\" permissions grant")
        }
    }

    @objc private func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openLogs() {
        let logFile = "\(stateDir)/daemon.err.log"
        if FileManager.default.fileExists(atPath: logFile) {
            NSWorkspace.shared.open(URL(fileURLWithPath: logFile))
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: stateDir))
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let delegate = OPLGeminiCompanionMenuDelegate()
app.delegate = delegate
app.run()
