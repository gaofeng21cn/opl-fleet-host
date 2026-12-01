import AppKit
import Foundation
import ServiceManagement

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

struct StatusSnapshot {
    let meta: DaemonMeta?
    let alive: Bool
    let isAppHosted: Bool
    let fdaGranted: Bool
    let desktopDriver: DesktopDriverState
    let runningCount: Int
    let recentJobs: [JobMeta]
    let lastError: String?

    static let empty = StatusSnapshot(
        meta: nil,
        alive: false,
        isAppHosted: false,
        fdaGranted: false,
        desktopDriver: .missing,
        runningCount: 0,
        recentJobs: [],
        lastError: nil
    )
}

final class OPLGeminiCompanionMenuDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let statusMenu = NSMenu()
    private var timer: Timer?
    private var hostedDaemon: Process?
    private var daemonStartedAt: Date?
    private var consecutiveCrashCount = 0
    private var intentionalStop = false
    private var promptedFdaThisSession = false
    private var isRestarting = false
    private var lastStartError: String?
    private var latestSnapshot: StatusSnapshot = .empty

    private let statusQueue = DispatchQueue(label: "com.opl.gemini-companion.status", qos: .utility)
    private let stateDir: String
    private let repoDir: String
    private let allowedRoots: String
    private let launchAgentLabel = "com.opl.agent-daemon"

    override init() {
        let env = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        self.stateDir = env["OPL_BRIDGE_STATE_DIR"] ?? "/tmp/opl-gemini-companion"
        self.allowedRoots = env["OPL_DAEMON_ALLOWED_ROOTS"] ?? home
        self.repoDir = OPLGeminiCompanionMenuDelegate.resolveRepoDir(env: env, home: home)
        super.init()
    }

    private static func resolveRepoDir(env: [String: String], home: String) -> String {
        let fm = FileManager.default
        if let explicitRepo = env["OPL_BRIDGE_REPO_DIR"], !explicitRepo.isEmpty {
            return explicitRepo
        }
        if let plistRepo = Bundle.main.object(forInfoDictionaryKey: "OPLCompanionRepoDir") as? String,
           !plistRepo.isEmpty,
           fm.fileExists(atPath: "\(plistRepo)/src/agent-daemon.ts") {
            return plistRepo
        }
        let bundleParent = URL(fileURLWithPath: Bundle.main.bundlePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .path
        if fm.fileExists(atPath: "\(bundleParent)/src/agent-daemon.ts") {
            return bundleParent
        }
        return "\(home)/workspace/app/opl-gemini-companion"
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusMenu.delegate = self
        statusItem.menu = statusMenu

        // Start App-hosted daemon so child agents inherit this .app's TCC permissions
        ensureHostedDaemonRunning()
        refreshStatusAsync(checkFdaPrompt: true)

        timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.refreshStatusAsync(checkFdaPrompt: false)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        intentionalStop = true
        timer?.invalidate()
        timer = nil
        if let proc = hostedDaemon, proc.isRunning {
            proc.terminate()
            let deadline = Date().addingTimeInterval(0.8)
            while proc.isRunning && Date() < deadline {
                usleep(25_000)
            }
            if proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
            }
        }
        hostedDaemon = nil
    }

    func menuWillOpen(_ menu: NSMenu) {
        rebuildMenu(menu, snapshot: latestSnapshot)
        refreshStatusAsync(checkFdaPrompt: false)
    }

    private func probeNodeVersion(_ path: String) -> (major: Int, minor: Int)? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = ["-p", "process.versions.node"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
        } catch {
            return nil
        }
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let parts = raw.split(separator: ".")
        guard parts.count >= 2, let major = Int(parts[0]), let minor = Int(parts[1]) else {
            return nil
        }
        return (major, minor)
    }

    private func resolveNodeBinary() -> (path: String, tsFlags: [String])? {
        let fm = FileManager.default
        let env = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        var candidates: [String] = []
        if let explicit = env["NODE_BIN"], !explicit.isEmpty {
            candidates.append(explicit)
        }
        candidates.append(contentsOf: [
            "/opt/homebrew/bin/node",
            "/usr/local/bin/node",
            "/usr/bin/node",
            "\(home)/.volta/bin/node",
        ])
        let nvmBase = "\(home)/.nvm/versions/node"
        if let versions = try? fm.contentsOfDirectory(atPath: nvmBase) {
            for ver in versions.sorted().reversed() {
                candidates.append("\(nvmBase)/\(ver)/bin/node")
            }
        }

        var seen = Set<String>()
        var fallback22: String? = nil
        for path in candidates where !seen.contains(path) {
            seen.insert(path)
            guard fm.isExecutableFile(atPath: path), let ver = probeNodeVersion(path) else {
                continue
            }
            if ver.major > 22 || (ver.major == 22 && ver.minor >= 18) {
                return (path, [])
            }
            if ver.major == 22 && ver.minor >= 6 && fallback22 == nil {
                fallback22 = path
            }
        }
        if let fallback22 {
            return (fallback22, ["--experimental-strip-types"])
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

    private func bootoutLegacyLaunchAgentSync() {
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
        statusQueue.async { [weak self] in
            guard let self else { return }
            let (existingMeta, existingAlive) = self.loadDaemonMeta()
            if existingAlive, let existingPid = existingMeta?.pid {
                self.bootoutLegacyLaunchAgentSync()
                kill(Int32(existingPid), SIGTERM)
                let deadline = Date().addingTimeInterval(1.0)
                while self.isPidAlive(existingPid) && Date() < deadline {
                    usleep(50_000)
                }
            }
            DispatchQueue.main.async {
                self.startHostedDaemon()
            }
        }
    }

    private func rotateLogIfNeeded(_ logPath: String, maxBytes: UInt64 = 5 * 1024 * 1024) {
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: logPath),
           let size = attrs[.size] as? UInt64,
           size > maxBytes {
            let rotated = "\(logPath).1"
            try? fm.removeItem(atPath: rotated)
            try? fm.moveItem(atPath: logPath, toPath: rotated)
        }
        if !fm.fileExists(atPath: logPath) {
            fm.createFile(atPath: logPath, contents: nil, attributes: [.posixPermissions: 0o600])
        } else {
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: logPath)
        }
    }

    private func startHostedDaemon() {
        if let proc = hostedDaemon, proc.isRunning {
            return
        }
        statusQueue.async { [weak self] in
            guard let self else { return }
            let fm = FileManager.default
            let daemonScript = "\(self.repoDir)/src/agent-daemon.ts"
            guard fm.fileExists(atPath: daemonScript) else {
                DispatchQueue.main.async {
                    self.lastStartError = "未找到守护进程源码：\(daemonScript)"
                    self.refreshStatusAsync(checkFdaPrompt: false)
                }
                return
            }
            guard let nodeResolved = self.resolveNodeBinary() else {
                DispatchQueue.main.async {
                    self.lastStartError = "未找到兼容的 Node.js（需要 >= 22.18 或 >= 22.6）"
                    self.refreshStatusAsync(checkFdaPrompt: false)
                }
                return
            }

            try? fm.createDirectory(
                atPath: self.stateDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: self.stateDir)

            let outPath = "\(self.stateDir)/daemon.out.log"
            let errPath = "\(self.stateDir)/daemon.err.log"
            self.rotateLogIfNeeded(outPath)
            self.rotateLogIfNeeded(errPath)

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let existing = self.hostedDaemon, existing.isRunning {
                    return
                }
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: nodeResolved.path)
                proc.arguments = nodeResolved.tsFlags + [daemonScript]
                proc.currentDirectoryURL = URL(fileURLWithPath: self.repoDir)

                let home = NSHomeDirectory()
                var env = ProcessInfo.processInfo.environment
                env["HOME"] = home
                env["OPL_USER_HOME"] = home
                env["OPL_BRIDGE_STATE_DIR"] = self.stateDir
                env["OPL_DAEMON_ALLOWED_ROOTS"] = self.allowedRoots
                env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:\(env["PATH"] ?? "")"
                proc.environment = env

                let outHandle = FileHandle(forWritingAtPath: outPath)
                if let outHandle {
                    outHandle.seekToEndOfFile()
                    proc.standardOutput = outHandle
                }
                let errHandle = FileHandle(forWritingAtPath: errPath)
                if let errHandle {
                    errHandle.seekToEndOfFile()
                    proc.standardError = errHandle
                }

                self.intentionalStop = false
                let launchedAt = Date()
                proc.terminationHandler = { [weak self] terminated in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        if self.hostedDaemon === terminated {
                            self.hostedDaemon = nil
                        }
                        self.refreshStatusAsync(checkFdaPrompt: false)
                        guard !self.intentionalStop else { return }

                        let uptime = Date().timeIntervalSince(launchedAt)
                        if uptime >= 30.0 {
                            self.consecutiveCrashCount = 1
                        } else {
                            self.consecutiveCrashCount += 1
                        }
                        if self.consecutiveCrashCount > 5 {
                            self.lastStartError = "后台服务连续异常退出，已暂停自动重启（请查看日志或点重启服务）"
                            self.refreshStatusAsync(checkFdaPrompt: false)
                            return
                        }
                        let delay = min(30.0, pow(2.0, Double(self.consecutiveCrashCount)))
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                            guard let self, !self.intentionalStop else { return }
                            self.startHostedDaemon()
                        }
                    }
                }

                do {
                    try proc.run()
                    try? outHandle?.close()
                    try? errHandle?.close()
                    self.hostedDaemon = proc
                    self.daemonStartedAt = launchedAt
                    self.lastStartError = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                        self?.refreshStatusAsync(checkFdaPrompt: false)
                    }
                } catch {
                    try? outHandle?.close()
                    try? errHandle?.close()
                    self.hostedDaemon = nil
                    self.lastStartError = "启动守护进程失败：\(error.localizedDescription)"
                    self.refreshStatusAsync(checkFdaPrompt: false)
                }
            }
        }
    }

    private func stopHostedDaemon(completion: (() -> Void)? = nil) {
        intentionalStop = true
        let procToStop = hostedDaemon
        hostedDaemon = nil
        daemonStartedAt = nil

        statusQueue.async { [weak self] in
            guard let self else { return }
            if let proc = procToStop, proc.isRunning {
                proc.terminate()
                let deadline = Date().addingTimeInterval(1.5)
                while proc.isRunning && Date() < deadline {
                    usleep(40_000)
                }
                if proc.isRunning {
                    kill(proc.processIdentifier, SIGKILL)
                    usleep(150_000)
                }
            }
            self.bootoutLegacyLaunchAgentSync()
            DispatchQueue.main.async {
                completion?()
            }
        }
    }

    private func detectDesktopDriver() -> DesktopDriverState {
        let home = NSHomeDirectory()
        let fm = FileManager.default
        let cuaCandidates = [
            "\(home)/.local/bin/cua-driver",
            "/Applications/CuaDriver.app/Contents/MacOS/cua-driver",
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

    private func refreshStatusAsync(checkFdaPrompt: Bool) {
        let hostedRunning = hostedDaemon?.isRunning == true
        let errSnapshot = lastStartError
        statusQueue.async { [weak self] in
            guard let self else { return }
            let (meta, alive) = self.loadDaemonMeta()
            let fdaGranted = self.hasFullDiskAccess()
            let desktopDriver = self.detectDesktopDriver()
            let (runningCount, recentJobs) = self.loadRecentJobs()
            let snapshot = StatusSnapshot(
                meta: meta,
                alive: alive,
                isAppHosted: hostedRunning,
                fdaGranted: fdaGranted,
                desktopDriver: desktopDriver,
                runningCount: runningCount,
                recentJobs: recentJobs,
                lastError: alive ? nil : errSnapshot
            )
            DispatchQueue.main.async {
                self.latestSnapshot = snapshot
                self.updateStatusButton(snapshot)
                if checkFdaPrompt && !snapshot.fdaGranted && !self.promptedFdaThisSession {
                    self.promptedFdaThisSession = true
                    self.promptForFullDiskAccess(interactive: false)
                }
            }
        }
    }

    private func updateStatusButton(_ snapshot: StatusSnapshot) {
        guard let button = statusItem.button else { return }
        let symbolName: String
        if !snapshot.alive {
            symbolName = "bolt.slash.circle"
        } else if snapshot.runningCount > 0 {
            symbolName = "arrow.triangle.2.circlepath.circle.fill"
        } else if !snapshot.fdaGranted {
            symbolName = "exclamationmark.shield"
        } else {
            symbolName = "sparkles"
        }
        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Gemini Companion") {
            img.isTemplate = true
            button.image = img
        }
        button.title = snapshot.runningCount > 0 ? " \(snapshot.runningCount)" : ""
        if let err = snapshot.lastError, !snapshot.alive {
            button.toolTip = "Gemini Companion · \(err)"
        } else {
            button.toolTip = snapshot.alive
                ? "Gemini Companion · 运行中\(snapshot.runningCount > 0 ? "（\(snapshot.runningCount) 个活跃任务）" : "")"
                : "Gemini Companion · 已停止"
        }
    }

    private func rebuildMenu(_ menu: NSMenu, snapshot: StatusSnapshot) {
        menu.removeAllItems()

        let statusTitle: String
        if snapshot.alive {
            statusTitle = snapshot.runningCount > 0
                ? "● 后台服务运行中（\(snapshot.runningCount) 个任务）"
                : "● 后台服务运行中"
        } else {
            statusTitle = "○ 后台服务已停止"
        }
        let statusRow = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusRow.isEnabled = false
        menu.addItem(statusRow)

        if let err = snapshot.lastError, !snapshot.alive {
            let errRow = NSMenuItem(title: "⚠ \(err)", action: nil, keyEquivalent: "")
            errRow.isEnabled = false
            menu.addItem(errRow)
        }

        if !snapshot.fdaGranted {
            let warnItem = NSMenuItem(
                title: "⚠ 授予完全磁盘访问权限...",
                action: #selector(openFullDiskAccessGuide),
                keyEquivalent: ""
            )
            warnItem.target = self
            menu.addItem(warnItem)
        }

        menu.addItem(NSMenuItem.separator())

        if !snapshot.recentJobs.isEmpty {
            let jobsParent = NSMenuItem(title: "最近任务（\(snapshot.recentJobs.count)）", action: nil, keyEquivalent: "")
            let jobsMenu = NSMenu()
            for job in snapshot.recentJobs {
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

        let startItem = NSMenuItem(
            title: snapshot.alive ? "重启服务" : "启动服务",
            action: #selector(restartDaemon),
            keyEquivalent: "r"
        )
        startItem.target = self
        startItem.isEnabled = !isRestarting
        menu.addItem(startItem)

        if snapshot.alive {
            let stopItem = NSMenuItem(title: "停止服务", action: #selector(stopDaemon), keyEquivalent: "")
            stopItem.target = self
            stopItem.isEnabled = !isRestarting
            menu.addItem(stopItem)
        }

        menu.addItem(NSMenuItem.separator())

        let diagParent = NSMenuItem(title: "权限与诊断", action: nil, keyEquivalent: "")
        let diagMenu = NSMenu()

        let fdaSubItem = NSMenuItem(
            title: snapshot.fdaGranted ? "✓ 完全磁盘访问：已授权" : "⚠ 完全磁盘访问：未授权（点此设置）",
            action: snapshot.fdaGranted ? #selector(openFullDiskAccessSettingsDirect) : #selector(openFullDiskAccessGuide),
            keyEquivalent: ""
        )
        fdaSubItem.target = self
        diagMenu.addItem(fdaSubItem)

        if #available(macOS 13.0, *) {
            let loginTitle: String
            switch SMAppService.mainApp.status {
            case .enabled:
                loginTitle = "✓ 开机自动启动：已启用（点击关闭）"
            case .requiresApproval:
                loginTitle = "⚠ 开机自动启动：需系统设置批准..."
            default:
                loginTitle = "○ 开机自动启动：未启用（点击开启）"
            }
            let loginItem = NSMenuItem(title: loginTitle, action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
            loginItem.target = self
            diagMenu.addItem(loginItem)
        }

        switch snapshot.desktopDriver {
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

        let hostLabel = snapshot.isAppHosted ? "App 托管" : "外部进程"
        let pidLabel = snapshot.alive
            ? "v\(snapshot.meta?.version ?? "0.2.0") · \(hostLabel) · PID \(snapshot.meta?.pid ?? 0)"
            : "未运行"
        let desktopLabel: String
        switch snapshot.desktopDriver {
        case .cuaDriver: desktopLabel = "Cua Driver"
        case .dshFallback: desktopLabel = "DSH cua-mcp"
        case .missing: desktopLabel = "未安装"
        }
        let infoLines = [
            "服务状态：\(pidLabel)",
            "允许目录：\(snapshot.meta?.allowed_roots ?? allowedRoots)",
            "仓库路径：\(repoDir)",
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

        let refreshItem = NSMenuItem(title: "刷新状态", action: #selector(refreshStatusAction), keyEquivalent: "")
        refreshItem.target = self
        diagMenu.addItem(refreshItem)

        diagParent.submenu = diagMenu
        menu.addItem(diagParent)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "退出 Gemini Companion", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func runShell(_ command: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", command]
        try? task.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.refreshStatusAsync(checkFdaPrompt: false)
        }
    }

    @objc private func refreshStatusAction() {
        refreshStatusAsync(checkFdaPrompt: false)
    }

    @objc private func restartDaemon() {
        guard !isRestarting else { return }
        isRestarting = true
        consecutiveCrashCount = 0
        lastStartError = nil
        stopHostedDaemon { [weak self] in
            guard let self else { return }
            self.isRestarting = false
            self.startHostedDaemon()
        }
    }

    @objc private func stopDaemon() {
        guard !isRestarting else { return }
        isRestarting = true
        stopHostedDaemon { [weak self] in
            guard let self else { return }
            self.isRestarting = false
            self.refreshStatusAsync(checkFdaPrompt: false)
        }
    }

    @objc private func toggleLaunchAtLogin() {
        if #available(macOS 13.0, *) {
            do {
                switch SMAppService.mainApp.status {
                case .enabled:
                    try SMAppService.mainApp.unregister()
                case .requiresApproval:
                    SMAppService.openSystemSettingsLoginItems()
                default:
                    try SMAppService.mainApp.register()
                }
            } catch {
                SMAppService.openSystemSettingsLoginItems()
            }
            refreshStatusAsync(checkFdaPrompt: false)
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
        alert.messageText = latestSnapshot.fdaGranted
            ? "已获得完全磁盘访问权限"
            : "建议为 Gemini Companion 授予「完全磁盘访问权限」"
        alert.informativeText = """
        Gemini Companion 直接托管后台守护进程（opl-agent-daemon），其派生的 Codex / DSH / Claude / Git 会自动继承本 App 的磁盘权限，并受目录白名单（\(allowedRoots)）保护。

        由于 macOS 系统限制，完全磁盘访问权限需在系统设置中手动添加一次：
        1. 点击「打开完全磁盘访问设置」（如系统设置停在旧页面，请在左侧点「隐私与安全性」→ 右侧点「完全磁盘访问权限」）；
        2. 点击列表左下角的「+」号，在「应用程序」中选择「Gemini Companion」并打开（或点「在访达中显示 App」直接拖入列表）；
        3. 开启开关后，点菜单栏里的「重启服务」即可生效。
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

    @objc private func grantCuaPermissions() {
        if case .cuaDriver(let path) = latestSnapshot.desktopDriver {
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
