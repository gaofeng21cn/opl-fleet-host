import AppKit
import Foundation
import Sparkle

enum AppUpdateConfiguration {
    static let feedURLKey = "SUFeedURL"
    static let publicEDKey = "SUPublicEDKey"
    static let automaticChecksKey = "SUEnableAutomaticChecks"
    static let scheduledCheckIntervalKey = "SUScheduledCheckInterval"
    static let canonicalFeedURL =
        "https://github.com/gaofeng21cn/opl-gemini-companion/releases/latest/download/appcast.xml"
    static let canonicalPublicEDKey = "ld+WYSRTi+JAP18oQRPbtCXZRB4EwzWF1Qy80W0blFo="
    static let scheduledCheckIntervalSeconds = 6 * 60 * 60

    static func canStartSparkle(
        bundle: Bundle = .main,
        processArguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        guard environment["XCTestConfigurationFilePath"] == nil,
              !processArguments.contains("--preview-window")
        else {
            return false
        }

        guard bundle.bundleURL.pathExtension == "app" else {
            return false
        }

        guard
            let feedURLString = bundle.object(forInfoDictionaryKey: feedURLKey) as? String,
            let feedURL = URL(string: feedURLString),
            feedURL.scheme == "https",
            let host = feedURL.host,
            !host.isEmpty
        else {
            return false
        }

        guard
            let publicKey = bundle.object(forInfoDictionaryKey: publicEDKey) as? String,
            let decoded = Data(base64Encoded: publicKey.trimmingCharacters(in: .whitespacesAndNewlines)),
            decoded.count == 32
        else {
            return false
        }

        return true
    }

    static func monotonicBuildNumber(forVersion version: String) -> String? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let major = Int(parts[0]),
              let minor = Int(parts[1]),
              let patch = Int(parts[2]),
              major >= 0, minor >= 0, patch >= 0,
              minor < 100, patch < 100
        else {
            return nil
        }
        return String(major * 10_000 + minor * 100 + patch)
    }
}

@MainActor
final class AppUpdater: NSObject {
    private(set) var canCheckForUpdates = false
    private(set) var availableUpdateVersion: String?
    private(set) var isConfigured = false
    var automaticallyChecksForUpdates: Bool {
        didSet {
            guard isConfigured,
                  let updater = updaterController?.updater,
                  updater.automaticallyChecksForUpdates != automaticallyChecksForUpdates
            else {
                return
            }
            updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
            onStateChange?()
        }
    }

    var onStateChange: (() -> Void)?

    private let bundle: Bundle
    private var updaterController: SPUStandardUpdaterController?
    private var canCheckObservation: NSKeyValueObservation?
    private var checkAction: (() -> Void)?

    init(
        bundle: Bundle = .main,
        processArguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        startImmediately: Bool = true
    ) {
        self.bundle = bundle
        let configured = AppUpdateConfiguration.canStartSparkle(
            bundle: bundle,
            processArguments: processArguments,
            environment: environment
        )
        self.isConfigured = configured
        self.automaticallyChecksForUpdates = true
        super.init()

        guard configured else {
            self.automaticallyChecksForUpdates = false
            return
        }

        let controller = SPUStandardUpdaterController(
            startingUpdater: startImmediately,
            updaterDelegate: nil,
            userDriverDelegate: self
        )
        self.updaterController = controller
        self.canCheckForUpdates = controller.updater.canCheckForUpdates
        self.automaticallyChecksForUpdates = controller.updater.automaticallyChecksForUpdates
        self.canCheckObservation = controller.updater.observe(
            \.canCheckForUpdates,
            options: [.initial, .new]
        ) { [weak self] _, change in
            guard let canCheck = change.newValue else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.canCheckForUpdates = canCheck
                self.onStateChange?()
            }
        }
    }

    /// Test-only initializer for verifying UI state transitions without invoking Sparkle UI.
    init(
        isConfigured: Bool,
        canCheckForUpdates: Bool,
        availableUpdateVersion: String? = nil,
        automaticallyChecksForUpdates: Bool = true,
        bundle: Bundle = .main,
        checkAction: (() -> Void)? = nil
    ) {
        self.bundle = bundle
        self.isConfigured = isConfigured
        self.canCheckForUpdates = canCheckForUpdates
        self.availableUpdateVersion = availableUpdateVersion
        self.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        self.checkAction = checkAction
        super.init()
    }

    var currentVersionLabel: String {
        guard let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              !version.isEmpty
        else {
            return "dev"
        }
        return "v\(version)"
    }

    var availableUpdateDisplayLabel: String? {
        guard let availableUpdateVersion, !availableUpdateVersion.isEmpty else {
            return nil
        }
        return availableUpdateVersion.hasPrefix("v")
            ? availableUpdateVersion
            : "v\(availableUpdateVersion)"
    }

    func checkForUpdates() {
        if let checkAction {
            checkAction()
            return
        }
        guard let updaterController else { return }
        NSApplication.shared.activate(ignoringOtherApps: true)
        updaterController.checkForUpdates(nil)
    }

    fileprivate func handleAvailableScheduledUpdate(version: String) {
        availableUpdateVersion = version
        onStateChange?()
    }

    fileprivate func clearAvailableUpdate() {
        availableUpdateVersion = nil
        onStateChange?()
    }
}

extension AppUpdater: SPUStandardUserDriverDelegate {
    nonisolated var supportsGentleScheduledUpdateReminders: Bool {
        true
    }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        false
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        let version = update.displayVersionString
        let userInitiated = state.userInitiated
        MainActor.assumeIsolated {
            if handleShowingUpdate || userInitiated {
                NSApplication.shared.activate(ignoringOtherApps: true)
            }
            if !userInitiated {
                self.handleAvailableScheduledUpdate(version: version)
            }
        }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated {
            self.clearAvailableUpdate()
        }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated {
            self.clearAvailableUpdate()
        }
    }
}
