import AppKit
import Foundation
import OPLMacMenuBarKit
import ServiceManagement

struct DaemonMeta: Decodable, Sendable {
    let pid: Int?
    let version: String?
    let started_at: String?
    let socket_path: String?
    let ipc_dir: String?
    let allowed_roots: String?
}

struct JobMeta: Decodable, Sendable {
    let id: String
    let backend: String?
    let status: String?
    let workdir: String?
    let started_at: String?
}

enum DesktopDriverState: Sendable {
    case custom(path: String)
    case cuaDriver(path: String)
    case dshFallback(path: String)
    case missing
}

enum RuntimeSourceKind: String, Sendable {
    case envOverride = "环境变量"
    case bundled = "App 内置"
    case infoPlist = "配置目录"
    case repoParent = "开发仓库"
    case fallback = "默认路径"
}

struct RuntimeLocation: Sendable {
    let path: String
    let source: RuntimeSourceKind
}

struct StatusSnapshot: Sendable {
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

private enum DaemonPrepResult: Sendable {
    case missingSource(String)
    case missingNode
    case ready(nodePath: String, tsFlags: [String], daemonScript: String, outPath: String, errPath: String)
}

@MainActor
final class OPLGeminiCompanionMenuDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private let statusMenu = NSMenu()
    private var timer: Timer?
    private var hostedDaemon: Process?
    private var hostedDaemonPid: Int32?
    private var daemonStartedAt: Date?
    private var consecutiveCrashCount = 0
    private var intentionalStop = false
    private var promptedFdaThisSession = false
    private var isRestarting = false
    private var lastStartError: String?
    private var latestSnapshot: StatusSnapshot = .empty

    private let updater: AppUpdater
    private let stateDir: String
    private let runtimeLocation: RuntimeLocation
    private let allowedRoots: String
    private let launchAgentLabel = "com.opl.agent-daemon"

    override init() {
        let env = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        self.stateDir = env["OPL_BRIDGE_STATE_DIR"] ?? "/tmp/opl-gemini-companion"
        self.allowedRoots = env["OPL_DAEMON_ALLOWED_ROOTS"] ?? home
        self.runtimeLocation = Self.resolveRuntimeLocation(env: env, home: home)
        self.updater = AppUpdater()
        super.init()
        self.updater.onStateChange = { [weak self] in
            guard let self else { return }
            self.updateStatusButton(self.latestSnapshot)
        }
    }

    private static func resolveRuntimeLocation(env: [String: String], home: String) -> RuntimeLocation {
        let fm = FileManager.default
        if let explicitRepo = env["OPL_BRIDGE_REPO_DIR"], !explicitRepo.isEmpty {
            return RuntimeLocation(path: explicitRepo, source: .envOverride)
        }
        if let resourcePath = Bundle.main.resourcePath {
            let bundledCompanion = "\(resourcePath)/companion"
            if fm.fileExists(atPath: "\(bundledCompanion)/src/agent-daemon.ts") {
                return RuntimeLocation(path: bundledCompanion, source: .bundled)
            }
        }
        if let plistRepo = Bundle.main.object(forInfoDictionaryKey: "OPLCompanionRepoDir") as? String,
           !plistRepo.isEmpty,
           fm.fileExists(atPath: "\(plistRepo)/src/agent-daemon.ts") {
            return RuntimeLocation(path: plistRepo, source: .infoPlist)
        }
        let bundleParent = URL(fileURLWithPath: Bundle.main.bundlePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .path
        if fm.fileExists(atPath: "\(bundleParent)/src/agent-daemon.ts") {
            return RuntimeLocation(path: bundleParent, source: .repoParent)
        }
        return RuntimeLocation(path: "\(home)/workspace/app/opl-gemini-companion", source: .fallback)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.menu = statusMenu
        statusMenu.delegate = self
        statusItem = item
        updateStatusButton(latestSnapshot)

        // Maintain space-free ~/.local/bin symlinks for GUI clients (e.g. Gemini for Mac Connectors)
        ensureSpaceFreeMcpSymlinks()

        // Start App-hosted daemon so child agents inherit this .app's TCC permissions
        ensureHostedDaemonRunning()
        refreshStatusAsync(checkFdaPrompt: true)

        timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshStatusAsync(checkFdaPrompt: false)
            }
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
        hostedDaemonPid = nil
    }

    func menuWillOpen(_ menu: NSMenu) {
        rebuildMenu(menu, snapshot: latestSnapshot)
        refreshStatusAsync(checkFdaPrompt: false)
    }

    nonisolated private static func probeNodeVersion(_ path: String) -> (major: Int, minor: Int)? {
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

    nonisolated private static func resolveNodeBinary() -> (path: String, tsFlags: [String])? {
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

    nonisolated private static func isPidAlive(_ pid: Int) -> Bool {
        guard pid > 0 else { return false }
        if kill(Int32(pid), 0) == 0 { return true }
        return errno == EPERM
    }

    nonisolated private static func loadDaemonMeta(stateDir: String) -> (DaemonMeta?, Bool) {
        let metaURL = URL(fileURLWithPath: "\(stateDir)/daemon.json")
        guard let data = try? Data(contentsOf: metaURL),
              let meta = try? JSONDecoder().decode(DaemonMeta.self, from: data),
              let pid = meta.pid else {
            return (nil, false)
        }
        return (meta, isPidAlive(pid))
    }

    nonisolated private static func hasFullDiskAccess() -> Bool {
        let home = NSHomeDirectory()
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

    nonisolated private static func bootoutLegacyLaunchAgentSync(launchAgentLabel: String) {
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
        let stateDir = self.stateDir
        let label = self.launchAgentLabel
        Task { @MainActor [weak self] in
            await Task.detached(priority: .utility) {
                let (existingMeta, existingAlive) = Self.loadDaemonMeta(stateDir: stateDir)
                if existingAlive, let existingPid = existingMeta?.pid {
                    Self.bootoutLegacyLaunchAgentSync(launchAgentLabel: label)
                    kill(Int32(existingPid), SIGTERM)
                    let deadline = Date().addingTimeInterval(1.0)
                    while Self.isPidAlive(existingPid) && Date() < deadline {
                        usleep(50_000)
                    }
                }
            }.value
            self?.startHostedDaemon()
        }
    }

    nonisolated private static func rotateLogIfNeeded(_ logPath: String, maxBytes: UInt64 = 5 * 1024 * 1024) {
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
        let runtimeDir = self.runtimeLocation.path
        let stateDir = self.stateDir

        Task { @MainActor [weak self] in
            let prep = await Task.detached(priority: .utility) { () -> DaemonPrepResult in
                let fm = FileManager.default
                let daemonScript = "\(runtimeDir)/src/agent-daemon.ts"
                guard fm.fileExists(atPath: daemonScript) else {
                    return .missingSource("未找到守护进程源码：\(daemonScript)")
                }
                guard let nodeResolved = Self.resolveNodeBinary() else {
                    return .missingNode
                }

                try? fm.createDirectory(
                    atPath: stateDir,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stateDir)

                let outPath = "\(stateDir)/daemon.out.log"
                let errPath = "\(stateDir)/daemon.err.log"
                Self.rotateLogIfNeeded(outPath)
                Self.rotateLogIfNeeded(errPath)

                return .ready(
                    nodePath: nodeResolved.path,
                    tsFlags: nodeResolved.tsFlags,
                    daemonScript: daemonScript,
                    outPath: outPath,
                    errPath: errPath
                )
            }.value

            guard let self else { return }
            switch prep {
            case .missingSource(let message):
                self.lastStartError = message
                self.refreshStatusAsync(checkFdaPrompt: false)
            case .missingNode:
                self.lastStartError = "未找到兼容的 Node.js（需要 >= 22.18 或 >= 22.6）"
                self.refreshStatusAsync(checkFdaPrompt: false)
            case .ready(let nodePath, let tsFlags, let daemonScript, let outPath, let errPath):
                self.launchDaemonProcess(
                    nodePath: nodePath,
                    tsFlags: tsFlags,
                    daemonScript: daemonScript,
                    runtimeDir: runtimeDir,
                    outPath: outPath,
                    errPath: errPath
                )
            }
        }
    }

    private func launchDaemonProcess(
        nodePath: String,
        tsFlags: [String],
        daemonScript: String,
        runtimeDir: String,
        outPath: String,
        errPath: String
    ) {
        if let existing = hostedDaemon, existing.isRunning {
            return
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: nodePath)
        proc.arguments = tsFlags + [daemonScript]
        proc.currentDirectoryURL = URL(fileURLWithPath: runtimeDir)

        let home = NSHomeDirectory()
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home
        env["OPL_USER_HOME"] = home
        env["OPL_BRIDGE_STATE_DIR"] = stateDir
        env["OPL_DAEMON_ALLOWED_ROOTS"] = allowedRoots
        env["OPL_COMPANION_RUNTIME_DIR"] = runtimeDir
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

        intentionalStop = false
        let launchedAt = Date()
        proc.terminationHandler = { [weak self] terminated in
            let terminatedPid = terminated.processIdentifier
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.hostedDaemonPid == terminatedPid {
                    self.hostedDaemon = nil
                    self.hostedDaemonPid = nil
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
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    guard let self, !self.intentionalStop else { return }
                    self.startHostedDaemon()
                }
            }
        }

        do {
            try proc.run()
            try? outHandle?.close()
            try? errHandle?.close()
            hostedDaemon = proc
            hostedDaemonPid = proc.processIdentifier
            daemonStartedAt = launchedAt
            lastStartError = nil
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 500_000_000)
                self?.refreshStatusAsync(checkFdaPrompt: false)
            }
        } catch {
            try? outHandle?.close()
            try? errHandle?.close()
            hostedDaemon = nil
            hostedDaemonPid = nil
            lastStartError = "启动守护进程失败：\(error.localizedDescription)"
            refreshStatusAsync(checkFdaPrompt: false)
        }
    }

    private func stopHostedDaemon(completion: (@MainActor () -> Void)? = nil) {
        intentionalStop = true
        let pidToStop = hostedDaemon?.isRunning == true ? hostedDaemon?.processIdentifier : nil
        if let proc = hostedDaemon, proc.isRunning {
            proc.terminate()
        }
        hostedDaemon = nil
        hostedDaemonPid = nil
        daemonStartedAt = nil

        let label = self.launchAgentLabel
        Task { @MainActor in
            await Task.detached(priority: .utility) {
                if let pid = pidToStop, pid > 0 {
                    let deadline = Date().addingTimeInterval(1.5)
                    while Self.isPidAlive(Int(pid)) && Date() < deadline {
                        usleep(40_000)
                    }
                    if Self.isPidAlive(Int(pid)) {
                        kill(pid, SIGKILL)
                        usleep(150_000)
                    }
                }
                Self.bootoutLegacyLaunchAgentSync(launchAgentLabel: label)
            }.value
            completion?()
        }
    }

    nonisolated private static func detectDesktopDriver() -> DesktopDriverState {
        let home = NSHomeDirectory()
        let fm = FileManager.default
        let env = ProcessInfo.processInfo.environment
        if let customBin = env["OPL_DESKTOP_MCP_BIN"], !customBin.isEmpty, fm.isExecutableFile(atPath: customBin) {
            return .custom(path: customBin)
        }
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

    nonisolated private static func loadRecentJobs(stateDir: String, limit: Int = 5) -> (running: Int, recent: [JobMeta]) {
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

    nonisolated private static func collectSnapshot(
        stateDir: String,
        hostedRunning: Bool,
        errSnapshot: String?
    ) -> StatusSnapshot {
        let (meta, alive) = loadDaemonMeta(stateDir: stateDir)
        let fdaGranted = hasFullDiskAccess()
        let desktopDriver = detectDesktopDriver()
        let (runningCount, recentJobs) = loadRecentJobs(stateDir: stateDir)
        return StatusSnapshot(
            meta: meta,
            alive: alive,
            isAppHosted: hostedRunning,
            fdaGranted: fdaGranted,
            desktopDriver: desktopDriver,
            runningCount: runningCount,
            recentJobs: recentJobs,
            lastError: alive ? nil : errSnapshot
        )
    }

    private func refreshStatusAsync(checkFdaPrompt: Bool) {
        let hostedRunning = hostedDaemon?.isRunning == true
        let errSnapshot = lastStartError
        let stateDir = self.stateDir

        Task { @MainActor [weak self] in
            let snapshot = await Task.detached(priority: .utility) {
                Self.collectSnapshot(
                    stateDir: stateDir,
                    hostedRunning: hostedRunning,
                    errSnapshot: errSnapshot
                )
            }.value
            guard let self else { return }
            self.latestSnapshot = snapshot
            self.updateStatusButton(snapshot)
            if checkFdaPrompt && !snapshot.fdaGranted && !self.promptedFdaThisSession {
                self.promptedFdaThisSession = true
                self.promptForFullDiskAccess(interactive: false)
            }
        }
    }

    private func updateStatusButton(_ snapshot: StatusSnapshot) {
        guard let button = statusItem?.button else { return }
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
            button.image = OPLMenuBarUpdateBadge.badgedImage(
                base: img,
                hasUpdate: updater.hasAvailableUpdate
            )
        }
        button.title = snapshot.runningCount > 0 ? " \(snapshot.runningCount)" : ""

        let baseTooltip: String
        if let err = snapshot.lastError, !snapshot.alive {
            baseTooltip = "Gemini Companion · \(err)"
        } else {
            baseTooltip = snapshot.alive
                ? "Gemini Companion · 运行中\(snapshot.runningCount > 0 ? "（\(snapshot.runningCount) 个活跃任务）" : "")"
                : "Gemini Companion · 已停止"
        }
        button.toolTip = updater.tooltip(base: baseTooltip)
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

        if let updateLabel = updater.availableUpdateDisplayLabel {
            let updateBanner = NSMenuItem(
                title: "发现新版本 \(updateLabel) — 立即更新…",
                action: #selector(checkForUpdatesAction),
                keyEquivalent: ""
            )
            updateBanner.target = self
            updateBanner.image = OPLMenuBarUpdateBadge.dotImage(diameter: 6)
            menu.addItem(updateBanner)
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

        OPLStatusMenuUpdateHelper.addUpdateItems(
            to: menu,
            updater: updater,
            target: self,
            action: #selector(checkForUpdatesAction),
            includeBannerItem: false
        )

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

        let autoCheckItem = NSMenuItem(
            title: "自动检查更新（Sparkle）",
            action: #selector(toggleAutomaticUpdateChecks),
            keyEquivalent: ""
        )
        autoCheckItem.target = self
        autoCheckItem.state = updater.automaticallyChecksForUpdates ? .on : .off
        autoCheckItem.isEnabled = updater.isConfigured
        diagMenu.addItem(autoCheckItem)

        switch snapshot.desktopDriver {
        case .cuaDriver:
            let cuaItem = NSMenuItem(title: "桌面操控权限（Cua Driver）", action: #selector(grantCuaPermissions), keyEquivalent: "")
            cuaItem.target = self
            diagMenu.addItem(cuaItem)
        case .custom, .dshFallback, .missing:
            let accItem = NSMenuItem(title: "打开系统「辅助功能」设置", action: #selector(openAccessibilitySettings), keyEquivalent: "")
            accItem.target = self
            diagMenu.addItem(accItem)
        }

        diagMenu.addItem(NSMenuItem.separator())

        let copyDesktopItem = NSMenuItem(
            title: "复制 Desktop Control MCP 路径",
            action: #selector(copyDesktopMcpPath),
            keyEquivalent: ""
        )
        copyDesktopItem.target = self
        diagMenu.addItem(copyDesktopItem)

        let copyRunnerItem = NSMenuItem(
            title: "复制 Agent Runner MCP 路径",
            action: #selector(copyRunnerMcpPath),
            keyEquivalent: ""
        )
        copyRunnerItem.target = self
        diagMenu.addItem(copyRunnerItem)

        let copyRemoteComputeItem = NSMenuItem(
            title: "复制 Remote Compute MCP 路径",
            action: #selector(copyRemoteComputeMcpPath),
            keyEquivalent: ""
        )
        copyRemoteComputeItem.target = self
        diagMenu.addItem(copyRemoteComputeItem)

        diagMenu.addItem(NSMenuItem.separator())

        let hostLabel = snapshot.isAppHosted ? "App 托管" : "外部进程"
        let pidLabel = snapshot.alive
            ? "v\(snapshot.meta?.version ?? "0.2.0") · \(hostLabel) · PID \(snapshot.meta?.pid ?? 0)"
            : "未运行"
        let desktopLabel: String
        switch snapshot.desktopDriver {
        case .custom: desktopLabel = "自定义 MCP"
        case .cuaDriver: desktopLabel = "Cua Driver"
        case .dshFallback: desktopLabel = "DSH (fallback)"
        case .missing: desktopLabel = "未安装"
        }
        let infoLines = [
            "服务状态：\(pidLabel)",
            "允许目录：\(snapshot.meta?.allowed_roots ?? allowedRoots)",
            "运行目录（\(runtimeLocation.source.rawValue)）：\(runtimeLocation.path)",
            "桌面驱动：\(desktopLabel)",
            "自动更新：\(updater.isConfigured ? "Sparkle 2 (Appcast)" : "未启用")",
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
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            self?.refreshStatusAsync(checkFdaPrompt: false)
        }
    }

    @objc private func checkForUpdatesAction() {
        updater.checkForUpdates()
    }

    @objc private func toggleAutomaticUpdateChecks() {
        updater.automaticallyChecksForUpdates.toggle()
    }

    private func ensureSpaceFreeMcpSymlinks() {
        let fm = FileManager.default
        let binDir = "\(NSHomeDirectory())/.local/bin"
        try? fm.createDirectory(atPath: binDir, withIntermediateDirectories: true)
        let mappings = [
            ("opl-desktop-mcp", "desktop-mcp.sh"),
            ("opl-agent-runner-mcp", "agent-runner-mcp.sh"),
            ("opl-remote-compute-mcp", "remote-compute-mcp.sh"),
        ]
        for (linkName, scriptName) in mappings {
            let target = "\(runtimeLocation.path)/bin/\(scriptName)"
            guard fm.isExecutableFile(atPath: target) else { continue }
            let linkPath = "\(binDir)/\(linkName)"
            if let existing = try? fm.destinationOfSymbolicLink(atPath: linkPath), existing == target {
                continue
            }
            try? fm.removeItem(atPath: linkPath)
            try? fm.createSymbolicLink(atPath: linkPath, withDestinationPath: target)
        }
    }

    private func preferredMcpPath(symlinkName: String, scriptName: String) -> String {
        let linkPath = "\(NSHomeDirectory())/.local/bin/\(symlinkName)"
        if FileManager.default.isExecutableFile(atPath: linkPath) {
            return linkPath
        }
        return "\(runtimeLocation.path)/bin/\(scriptName)"
    }

    @objc private func copyDesktopMcpPath() {
        let path = preferredMcpPath(symlinkName: "opl-desktop-mcp", scriptName: "desktop-mcp.sh")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }

    @objc private func copyRunnerMcpPath() {
        let path = preferredMcpPath(symlinkName: "opl-agent-runner-mcp", scriptName: "agent-runner-mcp.sh")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }

    @objc private func copyRemoteComputeMcpPath() {
        let path = preferredMcpPath(symlinkName: "opl-remote-compute-mcp", scriptName: "remote-compute-mcp.sh")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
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
        Gemini Companion 直接托管后台守护进程（opl-agent-daemon），其派生的 Codex / Claude Code / Antigravity / Git 等本机 CLI 会自动继承本 App 的磁盘权限，并受目录白名单（\(allowedRoots)）保护。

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
