import AppKit
import Foundation

struct DaemonMeta: Decodable {
    let pid: Int?
    let version: String?
    let started_at: String?
    let socket_path: String?
    let ipc_dir: String?
    let allowed_roots: String?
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
    private var hostedDaemon: Process?
    private var intentionalStop = false
    private var promptedFdaThisSession = false

    private let stateDir: String
    private let repoDir: String
    private let allowedRoots: String
    private let launchAgentLabel = "com.opl.agent-daemon"

    override init() {
        let env = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        self.stateDir = env["OPL_BRIDGE_STATE_DIR"] ?? "/tmp/opl-gemini-companion"
        self.allowedRoots = env["OPL_DAEMON_ALLOWED_ROOTS"] ?? home
        if let explicitRepo = env["OPL_BRIDGE_REPO_DIR"], !explicitRepo.isEmpty {
            self.repoDir = explicitRepo
        } else {
            let bundlePath = Bundle.main.bundlePath
            let parent = URL(fileURLWithPath: bundlePath).deletingLastPathComponent().deletingLastPathComponent().path
            if FileManager.default.fileExists(atPath: "\(parent)/src/agent-daemon.mjs") {
                self.repoDir = parent
            } else {
                self.repoDir = "\(home)/workspace/app/opl-gemini-companion"
            }
        }
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        // Start App-hosted daemon so child agents (Codex/DSH/Claude/Agy/Git) inherit this .app's TCC permissions
        ensureHostedDaemonRunning()
        refreshStatus()

        // Proactively guide user through Full Disk Access on launch if not yet granted
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self else { return }
            if !self.hasFullDiskAccess() && !self.promptedFdaThisSession {
                self.promptedFdaThisSession = true
                self.promptForFullDiskAccess(interactive: false)
            }
        }

        timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.refreshStatus()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        intentionalStop = true
        stopHostedDaemon()
    }

    private func resolveNodeBinary() -> String? {
        let fm = FileManager.default
        let env = ProcessInfo.processInfo.environment
        var candidates: [String] = []
        if let explicit = env["NODE_BIN"], !explicit.isEmpty {
            candidates.append(explicit)
        }
        candidates.append(contentsOf: [
            "/opt/homebrew/bin/node",
            "/usr/local/bin/node",
            "/usr/bin/node",
        ])
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        return nil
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

    private func hasFullDiskAccess() -> Bool {
        let home = NSHomeDirectory()
        // Use real open() probes on TCC-protected paths (access() alone can be misleading).
        let fileProbes = [
            "\(home)/Library/Application Support/com.apple.TCC/TCC.db",
            "/Library/Application Support/com.apple.TCC/TCC.db",
            "\(home)/Library/Safari/Bookmarks.plist",
            "\(home)/Library/Messages/chat.db",
        ]
        for path in fileProbes {
            if let handle = FileHandle(forReadingAtPath: path) {
                try? handle.close()
                return true
            }
        }
        if (try? FileManager.default.contentsOfDirectory(atPath: "\(home)/Library/Mail")) != nil {
            return true
        }
        return false
    }

    private func bootoutLegacyLaunchAgent() {
        let uid = getuid()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = ["bootout", "gui/\(uid)/\(launchAgentLabel)"]
        task.standardOutput = Pipe()
        task.standardError = Pipe()
        try? task.run()
        task.waitUntilExit()
    }

    private func ensureHostedDaemonRunning() {
        if let proc = hostedDaemon, proc.isRunning {
            return
        }
        // If a legacy launchd daemon is running from outside the App, take over cleanly
        // so all spawned agents inherit Gemini Companion.app's TCC permissions.
        let (existingMeta, existingAlive) = loadDaemonMeta()
        if existingAlive, let existingPid = existingMeta?.pid, existingPid != Int(hostedDaemon?.processIdentifier ?? -1) {
            bootoutLegacyLaunchAgent()
            kill(Int32(existingPid), SIGTERM)
            usleep(250_000)
        }
        startHostedDaemon()
    }

    private func startHostedDaemon() {
        guard let nodeBin = resolveNodeBinary() else { return }
        let daemonScript = "\(repoDir)/src/agent-daemon.mjs"
        guard FileManager.default.fileExists(atPath: daemonScript) else { return }

        try? FileManager.default.createDirectory(atPath: stateDir, withIntermediateDirectories: true)
        let outPath = "\(stateDir)/daemon.out.log"
        let errPath = "\(stateDir)/daemon.err.log"
        if !FileManager.default.fileExists(atPath: outPath) {
            FileManager.default.createFile(atPath: outPath, contents: nil)
        }
        if !FileManager.default.fileExists(atPath: errPath) {
            FileManager.default.createFile(atPath: errPath, contents: nil)
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: nodeBin)
        proc.arguments = [daemonScript]
        proc.currentDirectoryURL = URL(fileURLWithPath: repoDir)

        let home = NSHomeDirectory()
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home
        env["OPL_USER_HOME"] = home
        env["OPL_BRIDGE_STATE_DIR"] = stateDir
        env["OPL_DAEMON_ALLOWED_ROOTS"] = allowedRoots
        env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:\(env["PATH"] ?? "")"
        proc.environment = env

        if let outHandle = FileHandle(forWritingAtPath: outPath) {
            outHandle.seekToEndOfFile()
            proc.standardOutput = outHandle
        }
        if let errHandle = FileHandle(forWritingAtPath: errPath) {
            errHandle.seekToEndOfFile()
            proc.standardError = errHandle
        }

        intentionalStop = false
        proc.terminationHandler = { [weak self] terminated in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.hostedDaemon === terminated {
                    self.hostedDaemon = nil
                }
                self.refreshStatus()
                if !self.intentionalStop {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                        guard let self, !self.intentionalStop else { return }
                        self.startHostedDaemon()
                    }
                }
            }
        }

        do {
            try proc.run()
            self.hostedDaemon = proc
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.refreshStatus()
            }
        } catch {
            self.hostedDaemon = nil
        }
    }

    private func stopHostedDaemon() {
        intentionalStop = true
        if let proc = hostedDaemon, proc.isRunning {
            proc.terminate()
        }
        hostedDaemon = nil
        bootoutLegacyLaunchAgent()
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
            "\(home)/.local/bin/dsh",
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
        let isAppHosted = hostedDaemon?.isRunning == true
        let fdaGranted = hasFullDiskAccess()
        let desktopDriver = detectDesktopDriver()
        let (runningCount, recentJobs) = loadRecentJobs()

        if let button = statusItem.button {
            let symbolName: String
            if !alive {
                symbolName = "bolt.slash.circle"
            } else if runningCount > 0 {
                symbolName = "arrow.triangle.2.circlepath.circle.fill"
            } else if !fdaGranted {
                symbolName = "exclamationmark.shield"
            } else {
                symbolName = "sparkles"
            }
            if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Gemini Companion") {
                img.isTemplate = true
                button.image = img
            }
            button.title = runningCount > 0 ? " \(runningCount)" : ""
            button.toolTip = alive
                ? "Gemini Companion · 运行中\(runningCount > 0 ? "（\(runningCount) 个活跃任务）" : "")"
                : "Gemini Companion · 已停止"
        }

        let menu = NSMenu()

        // 1. Primary status (human-readable, zero plumbing jargon)
        let statusTitle: String
        if alive {
            statusTitle = runningCount > 0
                ? "● 后台服务运行中（\(runningCount) 个任务）"
                : "● 后台服务运行中"
        } else {
            statusTitle = "○ 后台服务已停止"
        }
        let statusRow = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusRow.isEnabled = false
        menu.addItem(statusRow)

        // Show single actionable warning ONLY when Full Disk Access is missing
        if !fdaGranted {
            let warnItem = NSMenuItem(
                title: "⚠ 授予完全磁盘访问权限...",
                action: #selector(openFullDiskAccessGuide),
                keyEquivalent: ""
            )
            warnItem.target = self
            menu.addItem(warnItem)
        }

        menu.addItem(NSMenuItem.separator())

        // 2. Recent jobs submenu (only shown when jobs exist)
        if !recentJobs.isEmpty {
            let jobsParent = NSMenuItem(title: "最近任务（\(recentJobs.count)）", action: nil, keyEquivalent: "")
            let jobsMenu = NSMenu()
            for job in recentJobs {
                let backend = job.backend ?? "agent"
                let status = job.status ?? "unknown"
                let folder = URL(fileURLWithPath: job.workdir ?? "").lastPathComponent
                let item = NSMenuItem(title: "[\(status)] \(backend) · \(folder)", action: nil, keyEquivalent: "")
                item.isEnabled = false
                jobsMenu.addItem(item)
            }
            jobsParent.submenu = jobsMenu
            menu.addItem(jobsParent)
            menu.addItem(NSMenuItem.separator())
        }

        // 3. Core service controls
        let startItem = NSMenuItem(
            title: alive ? "重启服务" : "启动服务",
            action: #selector(restartDaemon),
            keyEquivalent: "r"
        )
        startItem.target = self
        menu.addItem(startItem)

        if alive {
            let stopItem = NSMenuItem(title: "停止服务", action: #selector(stopDaemon), keyEquivalent: "")
            stopItem.target = self
            menu.addItem(stopItem)
        }

        menu.addItem(NSMenuItem.separator())

        // 4. Secondary permissions & diagnostics tucked cleanly into one submenu
        let diagParent = NSMenuItem(title: "权限与诊断", action: nil, keyEquivalent: "")
        let diagMenu = NSMenu()

        let fdaSubItem = NSMenuItem(
            title: fdaGranted ? "✓ 完全磁盘访问：已授权" : "⚠ 完全磁盘访问：未授权（点此设置）",
            action: fdaGranted ? #selector(openFullDiskAccessSettingsDirect) : #selector(openFullDiskAccessGuide),
            keyEquivalent: ""
        )
        fdaSubItem.target = self
        diagMenu.addItem(fdaSubItem)

        switch desktopDriver {
        case .cuaDriver:
            let cuaItem = NSMenuItem(title: "桌面操控权限（Cua Driver）", action: #selector(grantCuaPermissions), keyEquivalent: "")
            cuaItem.target = self
            diagMenu.addItem(cuaItem)
        case .dshFallback, .missing:
            let accItem = NSMenuItem(title: "打开系统「辅助功能」设置", action: #selector(openAccessibilitySettings), keyEquivalent: "")
            accItem.target = self
            diagMenu.addItem(accItem)
        }

        diagMenu.addItem(NSMenuItem.separator())

        let hostLabel = isAppHosted ? "App 托管" : "外部进程"
        let pidLabel = alive ? "v\(meta?.version ?? "0.2.0") · \(hostLabel) · PID \(meta?.pid ?? 0)" : "未运行"
        let desktopLabel: String
        switch desktopDriver {
        case .cuaDriver: desktopLabel = "Cua Driver"
        case .dshFallback: desktopLabel = "DSH cua-mcp"
        case .missing: desktopLabel = "未安装"
        }
        let infoLines = [
            "服务状态：\(pidLabel)",
            "允许目录：\(meta?.allowed_roots ?? allowedRoots)",
            "桌面驱动：\(desktopLabel)",
        ]
        for line in infoLines {
            let row = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            row.isEnabled = false
            diagMenu.addItem(row)
        }

        diagMenu.addItem(NSMenuItem.separator())

        let logItem = NSMenuItem(title: "查看运行日志", action: #selector(openLogs), keyEquivalent: "l")
        logItem.target = self
        diagMenu.addItem(logItem)

        let refreshItem = NSMenuItem(title: "刷新状态", action: #selector(refreshStatus), keyEquivalent: "")
        refreshItem.target = self
        diagMenu.addItem(refreshItem)

        diagParent.submenu = diagMenu
        menu.addItem(diagParent)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "退出 Gemini Companion", action: #selector(quitApp), keyEquivalent: "q")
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
        stopHostedDaemon()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.startHostedDaemon()
        }
    }

    @objc private func stopDaemon() {
        stopHostedDaemon()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.refreshStatus()
        }
    }

    @objc private func openFullDiskAccessGuide() {
        promptForFullDiskAccess(interactive: true)
    }

    @objc private func openFullDiskAccessSettingsDirect() {
        let fdaUrl = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")
            ?? URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
        NSWorkspace.shared.open(fdaUrl)
    }

    private func promptForFullDiskAccess(interactive: Bool) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = hasFullDiskAccess()
            ? "已获得完全磁盘访问权限"
            : "建议为 Gemini Companion 授予「完全磁盘访问权限」"
        alert.informativeText = """
        Gemini Companion 直接托管后台守护进程（opl-agent-daemon），其派生的 Codex / DSH / Claude / Git 会自动继承本 App 的磁盘权限，并受目录白名单（\(allowedRoots)）保护。

        由于 macOS 系统限制，完全磁盘访问权限需在系统设置中手动添加一次：
        1. 点击「打开完全磁盘访问设置」（如系统设置停在旧页面，请在左侧点「隐私与安全性」→ 右侧点「完全磁盘访问权限」）；
        2. 点击列表左下角的「+」号，在「应用程序」中选择「Gemini Companion」并打开（或点「在访达中显示 App」直接拖入列表）；
        3. 开启开关后，点菜单栏里的「重启 Agent 守护进程」即可生效。
        """
        alert.addButton(withTitle: "打开完全磁盘访问设置")
        alert.addButton(withTitle: "在访达中显示 App")
        alert.addButton(withTitle: interactive ? "关闭" : "稍后再说")

        let fdaUrl = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")
            ?? URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
        let resp = alert.runModal()
        if resp == .alertFirstButtonReturn {
            NSWorkspace.shared.open(fdaUrl)
        } else if resp == .alertSecondButtonReturn {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: Bundle.main.bundlePath)])
            NSWorkspace.shared.open(fdaUrl)
        }
    }

    @objc private func requestStandardFolderPermissions() {
        let home = NSHomeDirectory()
        for folder in ["Documents", "Downloads", "Desktop"] {
            _ = try? FileManager.default.contentsOfDirectory(atPath: "\(home)/\(folder)")
        }
        refreshStatus()
    }

    @objc private func grantCuaPermissions() {
        if case .cuaDriver(let path) = detectDesktopDriver() {
            runShell("\"\(path)\" permissions grant")
        }
    }

    @objc private func openAccessibilitySettings() {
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
