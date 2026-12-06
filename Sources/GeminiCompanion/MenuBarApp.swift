import AppKit
import Foundation
import OPLFleetBridgeKit
import OPLMacMenuBarKit
import ServiceManagement
import SwiftUI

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

struct DaemonBridgeNodeDTO: Decodable, Sendable {
    let node_id: String
    let display_name: String
    let site: String?
    let network_tier: String?
    let live_state: String
    let hardware_summary: String?
    let active_lease_owner: String?
    let wake_capable: Bool
    let sleep_capable: Bool
    let is_local: Bool
    let priority: Int?
}

struct DaemonBridgeDispatchDTO: Decodable, Sendable {
    let run_id: String
    let origin_node: String?
    let origin_carrier: String?
    let origin_context: String?
    let executed_on: String
    let route_channel: String?
    let command_summary: String
    let status: String
    let started_at: String
    let finished_at: String?
    let duration_ms: Int?
    let exit_code: Int?
    let woken: Bool?
    let fallback: Bool?
}

struct DaemonBridgeNotificationDTO: Decodable, Sendable {
    let id: String
    let category: String
    let title: String
    let subtitle: String?
    let body: String
    let created_at: String
}

struct DaemonFleetBridgeDTO: Decodable, Sendable {
    let remote_running_jobs: Int?
    let nodes: [DaemonBridgeNodeDTO]?
    let recent_dispatches: [DaemonBridgeDispatchDTO]?
    let notifications: [DaemonBridgeNotificationDTO]?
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
    let tokenPresent: Bool
    let isAppHosted: Bool
    let fdaGranted: Bool
    let desktopDriver: DesktopDriverState
    let runningCount: Int
    let recentJobs: [JobMeta]
    let fleetBridge: DaemonFleetBridgeDTO?
    let lastError: String?

    static let empty = StatusSnapshot(
        meta: nil,
        alive: false,
        tokenPresent: false,
        isAppHosted: false,
        fdaGranted: false,
        desktopDriver: .missing,
        runningCount: 0,
        recentJobs: [],
        fleetBridge: nil,
        lastError: nil
    )
}

private enum DaemonPrepResult: Sendable {
    case missingSource(String)
    case missingNode
    case ready(nodePath: String, tsFlags: [String], daemonScript: String, outPath: String, errPath: String)
}

@MainActor
final class BridgePopoverViewModel: ObservableObject {
    @Published var bridgeState: FleetBridgeState
    @Published var selectedTab: FleetBridgeTab = .fuel
    @Published var snapshot: StatusSnapshot = .empty
    @Published var notificationsEnabled: Bool

    init() {
        let initial = FleetBridgeElection.evaluate(selfSlot: .host, cooperationEnabled: true, slots: [:])
        self.bridgeState = initial
        self.notificationsEnabled = FleetBridgeNotificationRouter.shared.notificationsEnabled
    }
}

private struct HostExtraDiagnosticsView: View {
    let snapshot: StatusSnapshot
    let isRestarting: Bool
    let onRestart: () -> Void
    let onStop: () -> Void
    let onOpenFda: () -> Void
    let onToggleLogin: () -> Void
    let onOpenLogs: () -> Void
    let onCopyPaths: (String) -> Void

    var body: some View {
        Button(snapshot.alive ? "重启宿主守护服务" : "启动宿主守护服务", action: onRestart)
            .disabled(isRestarting)
        if snapshot.alive {
            Button("停止宿主守护服务", action: onStop)
                .disabled(isRestarting)
        }
        Divider()
        Button(
            snapshot.fdaGranted ? "✓ 完全磁盘访问：已授权" : "⚠ 授予完全磁盘访问权限…",
            action: onOpenFda
        )
        Button("切换开机自动启动", action: onToggleLogin)
        Divider()
        Button("复制 Desktop Control MCP 路径") { onCopyPaths("desktop") }
        Button("复制 Agent Runner MCP 路径") { onCopyPaths("runner") }
        Button("复制 Remote Compute MCP 路径") { onCopyPaths("remote") }
        Divider()
        Button("查看守护进程日志", action: onOpenLogs)
    }
}

@MainActor
final class OPLGeminiCompanionMenuDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private let contextMenu = NSMenu()
    private let viewModel = BridgePopoverViewModel()
    private let bridgeBus = FleetBridgeBus()

    private var timer: Timer?
    private var bridgeWatcher: FleetBridgeDirectoryWatcher?
    private var isDrainingGateway = false
    private var hostedDaemon: Process?
    private var hostedDaemonPid: Int32?
    private var daemonStartedAt: Date?
    private var consecutiveCrashCount = 0
    private var intentionalStop = false
    private var promptedFdaThisSession = false
    private var isRestarting = false
    private var lastStartError: String?
    private var latestSnapshot: StatusSnapshot = .empty
    private var initialNotificationSeedDone = false
    private var seenNotificationIds: Set<String> = []

    private let updater: AppUpdater
    private let stateDir: String
    private let runtimeLocation: RuntimeLocation
    private let allowedRoots: String
    private let launchAgentLabel = "com.opl.agent-daemon"

    private var cooperationEnabled: Bool {
        get { bridgeBus.readPreferences().cooperationEnabled }
        set {
            var prefs = bridgeBus.readPreferences()
            prefs.cooperationEnabled = newValue
            try? bridgeBus.writePreferences(prefs)
        }
    }

    private var stripMode: FleetBridgeStripMode {
        get { bridgeBus.readPreferences().stripMode }
        set {
            var prefs = bridgeBus.readPreferences()
            prefs.stripMode = newValue
            try? bridgeBus.writePreferences(prefs)
        }
    }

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
            self.updateStatusButton()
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
        return RuntimeLocation(path: "\(home)/workspace/app/opl-fleet-host", source: .fallback)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        FleetBridgeNotificationRouter.shared.requestAuthorizationIfNeeded()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        contextMenu.delegate = self
        statusItem = item

        configurePopover()
        updateStatusButton()

        // Maintain space-free ~/.local/bin symlinks for all MCP clients (100% backward compatible)
        ensureSpaceFreeMcpSymlinks()

        // Start App-hosted daemon so child agents inherit this .app's TCC permissions
        ensureHostedDaemonRunning()
        bridgeWatcher = FleetBridgeDirectoryWatcher(bus: bridgeBus) { [weak self] in
            self?.refreshStatusAsync(checkFdaPrompt: false, bridgeEvent: true)
        }
        ensurePeerBridgeCompanionsHydrated()
        refreshStatusAsync(checkFdaPrompt: true)

        timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshStatusAsync(checkFdaPrompt: false)
            }
        }
    }

    private func configurePopover() {
        popover.behavior = .transient
        popover.animates = true
        let rootView = PopoverContainerView(
            viewModel: viewModel,
            updater: updater,
            onSendAction: { [weak self] cmd in self?.handleBridgeCommand(cmd) },
            onToggleCooperation: { [weak self] enabled in
                self?.cooperationEnabled = enabled
                self?.refreshStatusAsync(checkFdaPrompt: false)
            },
            onSelectStripMode: { [weak self] mode in
                self?.stripMode = mode
                self?.refreshStatusAsync(checkFdaPrompt: false)
            },
            onToggleNotifications: { [weak self] enabled in
                FleetBridgeNotificationRouter.shared.notificationsEnabled = enabled
                self?.viewModel.notificationsEnabled = enabled
            },
            onRefresh: { [weak self] in self?.refreshStatusAsync(checkFdaPrompt: false) },
            onRestart: { [weak self] in self?.restartDaemon() },
            onStop: { [weak self] in self?.stopDaemon() },
            onOpenFda: { [weak self] in self?.openFullDiskAccessGuide() },
            onToggleLogin: { [weak self] in self?.toggleLaunchAtLogin() },
            onOpenLogs: { [weak self] in self?.openLogs() },
            onCopyPath: { [weak self] kind in
                switch kind {
                case "desktop": self?.copyDesktopMcpPath()
                case "runner": self?.copyRunnerMcpPath()
                default: self?.copyRemoteComputeMcpPath()
                }
            },
            onQuit: { [weak self] in self?.quitApp() }
        )
        popover.contentViewController = OPLPopoverSizingHostingController(rootView: rootView, popover: popover)
    }

    @objc private func statusItemClicked(_ sender: AnyObject?) {
        guard let event = NSApp.currentEvent else {
            togglePopover()
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            popover.performClose(nil)
            rebuildContextMenu(contextMenu, snapshot: latestSnapshot)
            statusItem?.menu = contextMenu
            statusItem?.button?.performClick(nil)
            statusItem?.menu = nil
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else if let button = statusItem?.button {
            refreshStatusAsync(checkFdaPrompt: false)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        intentionalStop = true
        timer?.invalidate()
        timer = nil
        bridgeWatcher?.stop()
        bridgeWatcher = nil
        bridgeBus.removeSlot(.host)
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

    private func ensurePeerBridgeCompanionsHydrated() {
        guard cooperationEnabled else { return }
        let slots = bridgeBus.readActiveSlots()
        let agentRunning = !NSRunningApplication.runningApplications(
            withBundleIdentifier: "io.github.gaofeng21cn.opl-fleet-agent"
        ).isEmpty
        if slots[.agent] == nil && !agentRunning {
            launchInstalledApp(named: ["OPL Fleet Agent.app"], activates: false)
        }
        let linkRunning = !NSRunningApplication.runningApplications(
            withBundleIdentifier: "io.github.gaofeng21cn.opl-fleet-link"
        ).isEmpty
        if slots[.link] == nil && !linkRunning {
            launchInstalledApp(named: ["OPL Fleet Link.app"], activates: false)
        }
        triggerHeadlessGatewayDrain(force: true)
    }

    private func triggerHeadlessGatewayDrain(force: Bool = false) {
        guard !isDrainingGateway, force || bridgeBus.hasPendingActions(for: .gateway) else { return }
        let running = NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.onepersonlab.codex-model-manager"
        )
        guard running.isEmpty else { return }
        let appDir = "/" + "Applications"
        let candidates = [
            "\(appDir)/OPL Gateway Companion.app/Contents/MacOS/CodexModelManager",
            "\(NSHomeDirectory())/Applications/OPL Gateway Companion.app/Contents/MacOS/CodexModelManager",
        ]
        guard let binPath = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return
        }
        isDrainingGateway = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: binPath)
            proc.arguments = ["--drain-bridge-once"]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            let didLaunch = (try? proc.run()) != nil
            if didLaunch { proc.waitUntilExit() }
            await MainActor.run {
                self?.isDrainingGateway = false
                self?.refreshStatusAsync(checkFdaPrompt: false, bridgeEvent: true, drainGateway: didLaunch && proc.terminationStatus == 0)
            }
        }
    }

    private func scheduleFollowUpBridgeRefreshes() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            self?.refreshStatusAsync(checkFdaPrompt: false)
            try? await Task.sleep(nanoseconds: 750_000_000)
            self?.refreshStatusAsync(checkFdaPrompt: false)
        }
    }

    private func handleBridgeCommand(_ command: FleetBridgeActionCommand) {
        if command.targetSlot != .host {
            if command.action == "launch_agent_app" {
                launchInstalledApp(named: ["OPL Fleet Agent.app"], activates: false)
                scheduleFollowUpBridgeRefreshes()
                return
            }
            if command.action == "launch_link_app" {
                launchInstalledApp(named: ["OPL Fleet Link.app", "OPL Link.app"], activates: false)
                scheduleFollowUpBridgeRefreshes()
                return
            }

            try? bridgeBus.enqueueAction(command)

            if command.targetSlot == .gateway {
                if command.action == "open_gateway_window" {
                    launchInstalledApp(named: ["OPL Gateway Companion.app", "CodexModelManager.app"], activates: true)
                } else {
                    triggerHeadlessGatewayDrain()
                }
            } else if command.action == "open_opl_app" {
                launchInstalledApp(named: ["One Person Lab.app"], activates: true)
            } else if command.action == "open_link_pairing" {
                let slots = bridgeBus.readActiveSlots()
                if slots[.link] == nil {
                    launchInstalledApp(named: ["OPL Fleet Link.app", "OPL Link.app"], activates: false)
                }
            }
            scheduleFollowUpBridgeRefreshes()
            return
        }

        switch command.action {
        case "restart_daemon":
            restartDaemon()
        case "wake_node":
            if let nodeId = command.arguments["node_id"], !nodeId.isEmpty {
                let safe = nodeId.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "", options: .regularExpression)
                runShell("\"\(NSHomeDirectory())/.local/bin/opl-fleet\" power wake \"\(safe)\" --wait 0 --json >/dev/null 2>&1 &")
            }
        case "sleep_node":
            if let nodeId = command.arguments["node_id"], !nodeId.isEmpty {
                let safe = nodeId.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "", options: .regularExpression)
                runShell("\"\(NSHomeDirectory())/.local/bin/opl-fleet\" power sleep \"\(safe)\" --json >/dev/null 2>&1 &")
            }
        case "open_flow_dashboard":
            launchInstalledApp(named: ["One Person Lab.app"])
        case "open_bridge_popover":
            if let rawTab = command.arguments["tab"], let tab = FleetBridgeTab(rawValue: rawTab) {
                viewModel.selectedTab = tab
            }
            if !popover.isShown, let button = statusItem?.button {
                popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
                NSApp.activate(ignoringOtherApps: true)
            }
        default:
            break
        }
    }

    private func launchInstalledApp(named candidates: [String], activates: Bool = true) {
        let appDir = "/" + "Applications"
        let searchRoots = [appDir, "\(NSHomeDirectory())/Applications"]
        let fm = FileManager.default
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = activates
        for name in candidates {
            for root in searchRoots {
                let path = "\(root)/\(name)"
                if fm.fileExists(atPath: path) {
                    NSWorkspace.shared.openApplication(
                        at: URL(fileURLWithPath: path),
                        configuration: cfg
                    )
                    return
                }
            }
        }
    }

    // MARK: - Daemon Supervision & Snapshot Collection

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

    nonisolated private static func loadDaemonMeta(stateDir: String) -> (DaemonMeta?, Bool, Bool) {
        let fm = FileManager.default
        let tokenPresent = fm.fileExists(atPath: "\(stateDir)/daemon.token")
        let metaURL = URL(fileURLWithPath: "\(stateDir)/daemon.json")
        guard let data = try? Data(contentsOf: metaURL),
              let meta = try? JSONDecoder().decode(DaemonMeta.self, from: data),
              let pid = meta.pid else {
            return (nil, false, tokenPresent)
        }
        return (meta, isPidAlive(pid), tokenPresent)
    }

    nonisolated private static func loadFleetBridgeDTO(stateDir: String) -> DaemonFleetBridgeDTO? {
        let url = URL(fileURLWithPath: "\(stateDir)/fleet-bridge-host.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(DaemonFleetBridgeDTO.self, from: data)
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
                let (existingMeta, existingAlive, _) = Self.loadDaemonMeta(stateDir: stateDir)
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
        let (meta, pidAlive, tokenPresent) = loadDaemonMeta(stateDir: stateDir)
        let alive = pidAlive && tokenPresent
        let fdaGranted = hasFullDiskAccess()
        let desktopDriver = detectDesktopDriver()
        let (runningCount, recentJobs) = loadRecentJobs(stateDir: stateDir)
        let fleetBridge = loadFleetBridgeDTO(stateDir: stateDir)
        let tokenErr = (pidAlive && !tokenPresent) ? "守护进程令牌已被系统临时目录清理，正在自动重建" : nil
        return StatusSnapshot(
            meta: meta,
            alive: alive,
            tokenPresent: tokenPresent,
            isAppHosted: hostedRunning,
            fdaGranted: fdaGranted,
            desktopDriver: desktopDriver,
            runningCount: runningCount,
            recentJobs: recentJobs,
            fleetBridge: fleetBridge,
            lastError: alive ? nil : (tokenErr ?? errSnapshot)
        )
    }

    private func buildHostSlotPayload(from snapshot: StatusSnapshot) -> FleetHostSlotPayload {
        let dto = snapshot.fleetBridge
        let nodes: [FleetBridgeNodeItem] = (dto?.nodes ?? []).map { item in
            FleetBridgeNodeItem(
                nodeId: item.node_id,
                displayName: item.display_name,
                site: item.site,
                networkTier: item.network_tier,
                liveState: FleetNodeLiveState(rawValue: item.live_state) ?? .offline,
                hardwareSummary: item.hardware_summary,
                activeLeaseOwner: item.active_lease_owner,
                wakeCapable: item.wake_capable,
                sleepCapable: item.sleep_capable,
                isLocal: item.is_local,
                priority: item.priority ?? 500
            )
        }
        let dispatches: [FleetBridgeDispatchItem] = (dto?.recent_dispatches ?? []).map { d in
            FleetBridgeDispatchItem(
                runId: d.run_id,
                originNode: d.origin_node,
                originCarrier: d.origin_carrier,
                originContext: d.origin_context,
                executedOn: d.executed_on,
                routeChannel: d.route_channel,
                commandSummary: d.command_summary,
                status: FleetDispatchStatus(rawValue: d.status) ?? .unknown,
                startedAt: d.started_at,
                finishedAt: d.finished_at,
                durationMs: d.duration_ms,
                exitCode: d.exit_code,
                woken: d.woken ?? false,
                fallback: d.fallback ?? false
            )
        }
        let warnFda = !snapshot.fdaGranted ? "建议为 OPL Fleet Host 授予完全磁盘访问权限" : nil
        return FleetHostSlotPayload(
            daemonAlive: snapshot.alive,
            daemonVersion: snapshot.meta?.version,
            fdaGranted: snapshot.fdaGranted,
            localRunningJobs: snapshot.runningCount,
            remoteRunningJobs: dto?.remote_running_jobs ?? 0,
            nodes: nodes,
            recentDispatches: dispatches,
            lastError: snapshot.lastError ?? warnFda
        )
    }

    private func deliverPendingDaemonNotifications(_ dto: DaemonFleetBridgeDTO?) {
        let items = dto?.notifications ?? []
        if !initialNotificationSeedDone {
            initialNotificationSeedDone = true
            for n in items {
                seenNotificationIds.insert(n.id)
            }
            return
        }
        for n in items.reversed() where !seenNotificationIds.contains(n.id) {
            seenNotificationIds.insert(n.id)
            let cat = FleetNotificationCategory(rawValue: n.category) ?? .dispatchFinished
            FleetBridgeNotificationRouter.shared.post(
                dedupKey: n.id,
                category: cat,
                title: n.title,
                subtitle: n.subtitle,
                body: n.body
            )
        }
    }

    private func refreshStatusAsync(checkFdaPrompt: Bool, bridgeEvent: Bool = false, drainGateway: Bool = true) {
        if bridgeEvent {
            drainBridgeActions()
            if drainGateway { triggerHeadlessGatewayDrain() }
            updateBridgeElection()
            return
        }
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
            self.viewModel.snapshot = snapshot

            // Auto-heal if /tmp GC unlinked daemon.json or daemon.token while child process stayed alive
            if hostedRunning,
               !self.intentionalStop,
               !self.isRestarting,
               (!snapshot.alive || !snapshot.tokenPresent),
               let startedAt = self.daemonStartedAt,
               Date().timeIntervalSince(startedAt) >= 5.0 {
                self.restartDaemon()
                return
            }

            // 1. Drain any cross-slot actions sent to .host
            self.drainBridgeActions()

            // 2. Publish .host slot to the shared Fleet Bridge bus
            let hostPayload = self.buildHostSlotPayload(from: snapshot)
            try? self.bridgeBus.publishSlot(
                FleetBridgeSlotEnvelope(
                    slotId: .host,
                    appName: "OPL Fleet Host",
                    host: hostPayload
                )
            )

            // 3. Evaluate single-icon election & unified strip across all active Fleet slots
            self.updateBridgeElection()
            self.deliverPendingDaemonNotifications(snapshot.fleetBridge)

            if checkFdaPrompt && !snapshot.fdaGranted && !self.promptedFdaThisSession {
                self.promptedFdaThisSession = true
                self.promptForFullDiskAccess(interactive: false)
            }
        }
    }

    private func drainBridgeActions() {
        for action in bridgeBus.drainActions(for: .host) {
            handleBridgeCommand(action)
        }
    }

    private func updateBridgeElection() {
        let prefs = bridgeBus.readPreferences()
        let evaluated = FleetBridgeElection.evaluate(
            selfSlot: .host,
            cooperationEnabled: prefs.cooperationEnabled,
            stripMode: self.stripMode,
            slots: bridgeBus.readActiveSlots()
        )
        if viewModel.bridgeState != evaluated { viewModel.bridgeState = evaluated }
        updateStatusButton()
    }

    private func updateStatusButton() {
        guard let item = statusItem, let button = item.button else { return }
        let state = viewModel.bridgeState
        item.isVisible = state.shouldShowStatusItem

        let symbolName = state.hasAttentionWarning ? "exclamationmark.triangle" : state.statusSymbolName
        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "OPL Fleet Bridge") {
            img.isTemplate = true
            button.image = OPLMenuBarUpdateBadge.badgedImage(
                base: img,
                hasUpdate: updater.hasAvailableUpdate
            )
        }
        button.title = state.stripText.isEmpty ? "" : " \(state.stripText)"

        let titlePrefix = state.isUnifiedBridgeMode ? "OPL Fleet Bridge" : "OPL Fleet Host"
        let baseTooltip = latestSnapshot.alive
            ? "\(titlePrefix) · 运行中\(state.stripText.isEmpty ? "" : "（\(state.stripText)）")"
            : "\(titlePrefix) · 守护服务已停止"
        button.toolTip = updater.tooltip(base: baseTooltip)
    }

    private func rebuildContextMenu(_ menu: NSMenu, snapshot: StatusSnapshot) {
        menu.removeAllItems()
        let openItem = NSMenuItem(title: "打开舰桥总控面板", action: #selector(openPopoverFromMenu), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)
        menu.addItem(NSMenuItem.separator())

        let startItem = NSMenuItem(
            title: snapshot.alive ? "重启宿主守护服务" : "启动宿主守护服务",
            action: #selector(restartDaemon),
            keyEquivalent: "r"
        )
        startItem.target = self
        menu.addItem(startItem)

        let logItem = NSMenuItem(title: "查看运行日志", action: #selector(openLogs), keyEquivalent: "l")
        logItem.target = self
        menu.addItem(logItem)

        let updateItem = NSMenuItem(title: "检查更新…", action: #selector(checkForUpdatesFromMenu), keyEquivalent: "u")
        updateItem.target = self
        updateItem.isEnabled = updater.canCheckForUpdates
        menu.addItem(updateItem)

        menu.addItem(NSMenuItem.separator())
        let quitItem = NSMenuItem(title: "退出 OPL Fleet Host", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func checkForUpdatesFromMenu() {
        updater.checkForUpdates()
    }

    @objc private func openPopoverFromMenu() {
        togglePopover()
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

    private func promptForFullDiskAccess(interactive: Bool) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = latestSnapshot.fdaGranted
            ? "已获得完全磁盘访问权限"
            : "建议为 OPL Fleet Host 授予「完全磁盘访问权限」"
        alert.informativeText = """
        OPL Fleet Host（原 Gemini Companion）托管宿主机执行守护进程（opl-agent-daemon），其派生的 Codex / Claude Code / Antigravity / Remote Compute 等工具会自动继承磁盘权限，并受目录白名单（\(allowedRoots)）保护。

        请在「系统设置 → 隐私与安全性 → 完全磁盘访问权限」中添加本应用并开启开关，随后点击面板菜单中的「重启宿主守护服务」即可生效。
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

private struct PopoverContainerView: View {
    @ObservedObject var viewModel: BridgePopoverViewModel
    @ObservedObject var updater: AppUpdater
    let onSendAction: (FleetBridgeActionCommand) -> Void
    let onToggleCooperation: (Bool) -> Void
    let onSelectStripMode: (FleetBridgeStripMode) -> Void
    let onToggleNotifications: (Bool) -> Void
    let onRefresh: () -> Void
    let onRestart: () -> Void
    let onStop: () -> Void
    let onOpenFda: () -> Void
    let onToggleLogin: () -> Void
    let onOpenLogs: () -> Void
    let onCopyPath: (String) -> Void
    let onQuit: () -> Void

    var body: some View {
        FleetBridgeUnifiedPopover(
            state: viewModel.bridgeState,
            selectedTab: $viewModel.selectedTab,
            updater: updater,
            appName: "OPL Fleet Host",
            notificationsEnabled: viewModel.notificationsEnabled,
            onSendAction: onSendAction,
            onToggleCooperation: onToggleCooperation,
            onSelectStripMode: onSelectStripMode,
            onToggleNotifications: onToggleNotifications,
            onRefresh: onRefresh,
            onQuit: onQuit
        ) {
            HostExtraDiagnosticsView(
                snapshot: viewModel.snapshot,
                isRestarting: false,
                onRestart: onRestart,
                onStop: onStop,
                onOpenFda: onOpenFda,
                onToggleLogin: onToggleLogin,
                onOpenLogs: onOpenLogs,
                onCopyPaths: onCopyPath
            )
        }
    }
}
