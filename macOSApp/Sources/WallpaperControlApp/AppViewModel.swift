import AppKit
@_exported import AuraWallpaperCore
import AVKit
import Combine
@preconcurrency import ObjectiveC
import Foundation
import AuraTerminalWallpaperCore
import AuraWallpaperEngineCore
import OSLog
import UniformTypeIdentifiers

private let lockScreenLifecycleLogger = Logger(
    subsystem: "com.andrijvergeles.auraflow",
    category: "LockScreenLifecycle"
)
private let adaptiveContrastLogger = Logger(
    subsystem: "com.andrijvergeles.auraflow",
    category: "AdaptiveContrast"
)
private let catalogTransferLogger = Logger(
    subsystem: "com.andrijvergeles.auraflow",
    category: "CatalogTransfer"
)

enum AdaptiveTextTone: Equatable {
    case dark
    case light
}

struct AdaptiveGlassAppearance: Equatable, Sendable {
    var topGlassAlpha: CGFloat
    var bottomGlassAlpha: CGFloat
    var centerGlassAlpha: CGFloat
    var topProtectionOverlayOpacity: CGFloat
    var bottomProtectionOverlayOpacity: CGFloat
    var centerProtectionOverlayOpacity: CGFloat
    var bottomButtonProtectionOpacity: CGFloat
    var bottomButtonHighlightOpacity: CGFloat
    /// One tone is intentionally shared by every text-bearing surface. The
    /// backing/protection strength can still vary by region, but the text
    /// never changes polarity between a button and a panel.
    var textTone: AdaptiveTextTone

    var topTextTone: AdaptiveTextTone { textTone }
    var bottomTextTone: AdaptiveTextTone { textTone }
    var centerTextTone: AdaptiveTextTone { textTone }

    /// Used only for a source that cannot be measured at all (for example
    /// an unreadable file asked for through the synchronous helper). The
    /// preview itself never shows it: an unmeasured backdrop keeps the
    /// current appearance instead.
    static let safeFallback = AdaptiveGlassAppearance(
        topGlassAlpha: 0.86,
        bottomGlassAlpha: 0.82,
        centerGlassAlpha: 0.84,
        topProtectionOverlayOpacity: AdaptiveContrastPolicy.maximumProtection,
        bottomProtectionOverlayOpacity: AdaptiveContrastPolicy.maximumProtection,
        centerProtectionOverlayOpacity: AdaptiveContrastPolicy.maximumProtection,
        bottomButtonProtectionOpacity: AdaptiveContrastPolicy.maximumProtection,
        bottomButtonHighlightOpacity: 0.018,
        textTone: .dark
    )

    /// Used when there is no wallpaper at all (for example after a fresh
    /// install or after the catalog/runtime cache has been cleared). The
    /// preview surface is black in this state, so a dark translucent glass
    /// palette keeps the controls from becoming opaque white slabs.
    static let emptyState = AdaptiveGlassAppearance(
        topGlassAlpha: 0.94,
        bottomGlassAlpha: 0.92,
        centerGlassAlpha: 0.93,
        topProtectionOverlayOpacity: 0.10,
        bottomProtectionOverlayOpacity: 0.14,
        centerProtectionOverlayOpacity: 0.12,
        bottomButtonProtectionOpacity: 0.10,
        bottomButtonHighlightOpacity: 0.035,
        textTone: .light
    )

    static let `default` = emptyState
}

struct CatalogVideoSource: Hashable, Codable, Sendable {
    let url: URL
    let width: Int
    let height: Int
}

struct CatalogWallpaper: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let title: String
    let category: String
    let attribution: String
    let previewImageURL: URL?
    let sourcePageURL: URL?
    let sources: [CatalogVideoSource]
    /// Set after decoded audio has been detected, never from a title or tag.
    var hasMusic: Bool? = nil
    var soundtrackID: String? = nil

    static let defaultCatalog: [CatalogWallpaper] = []
}

enum CatalogWallpaperGroup: String, CaseIterable, Identifiable, Sendable {
    case anime
    case animeNature
    case scenic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .anime:
            return "Anime"
        case .animeNature:
            return "Anime Nature"
        case .scenic:
            return "Scenic"
        }
    }

    var systemImage: String {
        switch self {
        case .anime:
            return "sparkles"
        case .animeNature:
            return "mountain.2"
        case .scenic:
            return "leaf"
        }
    }
}

extension CatalogWallpaper {
    var catalogGroup: CatalogWallpaperGroup {
        if category.localizedCaseInsensitiveCompare("Anime Nature") == .orderedSame ||
            attribution.localizedCaseInsensitiveCompare("MotionBGS") == .orderedSame ||
            sourcePageURL?.host?.localizedCaseInsensitiveContains("motionbgs.com") == true {
            return .animeNature
        }
        if category.localizedCaseInsensitiveCompare("Anime") == .orderedSame ||
            attribution.localizedCaseInsensitiveCompare("MoeWalls") == .orderedSame ||
            sourcePageURL?.host?.localizedCaseInsensitiveContains("moewalls.com") == true {
            return .anime
        }
        return .scenic
    }
}

struct DownloadedCatalogWallpaper: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let wallpaperID: String
    let title: String
    let category: String
    let attribution: String
    let previewImageURL: URL?
    let localPreviewPath: String?
    let sourcePageURL: URL?
    let localPath: String
    let downloadedAt: Date
    var hasMusic: Bool? = nil
    var soundtrackID: String? = nil

    var localURL: URL {
        URL(fileURLWithPath: localPath)
    }

    var localPreviewURL: URL? {
        guard let localPreviewPath, !localPreviewPath.isEmpty else { return nil }
        return URL(fileURLWithPath: localPreviewPath)
    }

    var effectivePreviewURL: URL? {
        localPreviewURL ?? previewImageURL
    }
}

enum CatalogDownloadError: LocalizedError {
    case badStatus(url: URL, statusCode: Int)
    case htmlResponse(url: URL)
    case unsupportedResponse(url: URL)

    var errorDescription: String? {
        switch self {
        case .badStatus(let url, let statusCode):
            let host = url.host ?? "server"
            switch statusCode {
            case 401, 403:
                return "\(host) blocked the download request (\(statusCode))."
            case 404:
                return "The wallpaper file is no longer available on \(host)."
            case 429:
                return "\(host) is rate-limiting download requests (\(statusCode))."
            case 500...599:
                return "\(host) returned a server error (\(statusCode))."
            default:
                return "\(host) returned HTTP \(statusCode)."
            }
        case .htmlResponse(let url):
            let host = url.host ?? "server"
            return "\(host) returned an HTML page instead of a wallpaper file."
        case .unsupportedResponse(let url):
            let host = url.host ?? "server"
            return "\(host) returned an unsupported response instead of a wallpaper file."
        }
    }
}

func catalogOriginHeaderValue(for url: URL) -> String? {
    guard let scheme = url.scheme,
          let host = url.host else {
        return nil
    }

    var components = URLComponents()
    components.scheme = scheme
    components.host = host
    components.port = url.port
    return components.string
}

protocol WallpaperControlling: AnyObject, Sendable {
    var lockScreenCapabilities: PlatformCapabilities { get }
    /// A Lock Screen problem that did not stop the wallpaper, written for
    /// the user: its cause and what to do next. Nil when Lock Screen is fine.
    var lockScreenNotice: String? { get }
    func markNativeLockScreenBridgeUnavailable(reason: String)
    func status() throws -> ControlStatus
    func start(videoURL: URL?, speed: Double?) async throws -> ControlStatus
    func start(videoURL: URL?, speed: Double?, lockScreen: DesktopVideoLockScreen) async throws -> ControlStatus
    func resume() throws -> ControlStatus
    func stop() throws -> ControlStatus
    func clearWallpaper() async throws -> ControlStatus
    func setVideo(_ url: URL) async throws -> ControlStatus
    func installLockScreenVideo(_ videoURL: URL, placement: LockScreenVideoPlacement) async throws -> ControlStatus
    func clearLockScreenVideo() async throws -> ControlStatus
    /// Waits until a video on the Lock Screen alone shows at the next lock:
    /// its helper has started and prepared the lock. Installing returns before
    /// that, and a lock in between shows the user's own wallpaper. Nil once
    /// ready, or nothing to wait for; otherwise why not, after `timeout`.
    /// Never holds the lifecycle gate, so other actions are not delayed.
    func lockScreenOnlyReadiness(timeout: TimeInterval) async -> String?
    /// Leaves the Lock Screen to the Terminal runtime while the Desktop video
    /// keeps playing.
    func releaseLockScreenToTerminal() async throws -> ControlStatus
    /// Records that a Terminal animation playing on the Lock Screen alone
    /// keeps it while a video starts on the Desktop beside it.
    func keepLockScreenWithTerminal() throws
    /// Takes the Lock Screen back once the Terminal runtime left it.
    func reclaimLockScreen() async throws -> ControlStatus
    func prepareLockScreenMedia(videoURL: URL) async throws
    func prepareLockScreenMedia(
        videoURL: URL,
        playbackSpeed: Double,
        scaleMode: WallpaperScaleMode
    ) async throws
    func setSpeed(_ speed: Double) async throws -> ControlStatus
    func setVolume(_ volume: Double) async throws -> ControlStatus
    func setInterpolation(_ enabled: Bool) async throws -> ControlStatus
    func setPauseOnFullscreen(_ enabled: Bool) throws -> ControlStatus
    func setShowOnLockScreen(_ enabled: Bool) async throws -> ControlStatus
    func syncLockScreenSaver() async throws
    func beginLockScreenPreview() throws -> ControlStatus
    func endLockScreenPreview() throws -> ControlStatus
    func setScaleMode(_ mode: WallpaperScaleMode) async throws -> ControlStatus
    func setAutostart(_ enabled: Bool) throws -> ControlStatus
    func metrics() throws -> DaemonMetrics
}

extension WallpaperControlling {
    func setVolume(_ volume: Double) async throws -> ControlStatus {
        throw NativeWallpaperControllerError.unavailable("Wallpaper audio is unavailable.")
    }

    var lockScreenCapabilities: PlatformCapabilities {
        .legacyMacOS
    }

    var lockScreenNotice: String? { nil }

    func markNativeLockScreenBridgeUnavailable(reason: String) {}
}

extension WallpaperControlling {
    func start(videoURL: URL?, speed: Double?, lockScreen: DesktopVideoLockScreen) async throws -> ControlStatus {
        guard lockScreen == .preference else {
            throw NativeWallpaperControllerError.unavailable(
                "This Mac can't keep a separate Lock Screen video while the Desktop changes.")
        }
        return try await start(videoURL: videoURL, speed: speed)
    }

    func clearLockScreenVideo() async throws -> ControlStatus {
        try await setShowOnLockScreen(false)
    }

    func releaseLockScreenToTerminal() async throws -> ControlStatus {
        throw NativeWallpaperControllerError.unavailable("Lock Screen hand-over is unavailable.")
    }

    func reclaimLockScreen() async throws -> ControlStatus {
        try status()
    }

    func keepLockScreenWithTerminal() throws {}

    func lockScreenOnlyReadiness(timeout: TimeInterval) async -> String? { nil }

    func installLockScreenVideo(_ videoURL: URL, placement: LockScreenVideoPlacement) async throws -> ControlStatus {
        throw NativeWallpaperControllerError.unavailable(
            "Lock Screen-only wallpaper is unavailable."
        )
    }

    func prepareLockScreenMedia(videoURL: URL) async throws {
        // Controllers without a native Aerial implementation do not need a
        // separate media cache.
    }

    func prepareLockScreenMedia(
        videoURL: URL,
        playbackSpeed: Double,
        scaleMode: WallpaperScaleMode
    ) async throws {
        try await prepareLockScreenMedia(videoURL: videoURL)
    }
}

enum NativeWallpaperControllerError: LocalizedError {
    case unavailable(String)
    case startRollbackFailed(cause: Error, failures: [String])

    var errorDescription: String? {
        switch self {
        case .unavailable(let message):
            return message
        case .startRollbackFailed(let cause, let failures):
            return "Start failed: \(cause.localizedDescription); rollback failed: \(failures.joined(separator: "; "))"
        }
    }
}

/// Foundation notification tokens are not annotated Sendable in the current
/// SDK, although NotificationCenter explicitly permits removing them from a
/// teardown path. Keep the SDK token behind a tiny immutable ownership box so
/// the MainActor view model can clean it up from its nonisolated deinit.
private final class ObserverToken: @unchecked Sendable {
    let value: NSObjectProtocol

    init(_ value: NSObjectProtocol) {
        self.value = value
    }
}

private actor NativeLifecycleOperationGate {
    private var isHeld = false

    func acquire() async throws {
        while isHeld {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        try Task.checkCancellation()
        isHeld = true
    }

    func release() {
        isHeld = false
    }
}

/// The controller owns all mutable runtime state behind its lifecycle and
/// recursive locks. It is passed to background bridge calls as one stable
/// service object, so explicitly document that synchronization boundary for
/// Swift's strict concurrency checker.
final class NativeWallpaperController: WallpaperControlling, @unchecked Sendable {
    private struct RuntimeHelperResolution {
        let url: URL
        let didUpdateInstalledCopy: Bool
    }

    struct RuntimeBinaryResolution {
        let url: URL
        let didUpdateInstalledCopy: Bool
    }

    private let store: WallpaperRuntimeStore
    private let terminalRuntimeIsRunning: () -> Bool
    private let terminalLockScreenToggle: (Bool) throws -> Void
    /// Takes the user's native Desktop descriptors before a switch; the
    /// returned action puts back any WallpaperAgent replaced with its
    /// placeholder. Tests inject a fake: the real one edits the system store.
    private let captureDesktopDescriptors: () -> (() throws -> Bool)?
    private let helperURL: URL
    private let nativeBridgeURL: URL?
    private let nativeBridgeCapabilities: NativeLockScreenBridgeCapabilities
    private let lockScreenPlatform: LockScreenPlatformOperating
    private let desktopSurfaceTimeout: TimeInterval
    private let agentLaunchTimeout: TimeInterval
    private let systemWallpaperHandoff: @Sendable () -> (@Sendable () -> Void)
    private let daemonProcessManager: DaemonProcessManager
    private let autostartManager: AutostartManager
    private let recoveryCoordinator: WallpaperRecoveryCoordinator
    private let lifecycleLock = NSRecursiveLock()
    private let asyncLifecycleGate = NativeLifecycleOperationGate()
    private var nextRuntimeOperationID: UInt64 = 0
    private var nativeBridgeRuntimeFailureReason: String?
    private var lockScreenReadinessNotice: String?

    var lockScreenNotice: String? {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        if lockScreenReadinessNotice != nil {
            // The agent can finish after Start stopped waiting for it.
            if store.isLockScreenAgentReady() {
                lockScreenReadinessNotice = nil
            } else {
                return lockScreenReadinessNotice
            }
        }
        guard NativeLockScreenBridgeAvailability.isRetryableFallback(
            nativeBridgeRuntimeFailureReason
        ) else { return nil }
        return lockScreenCapabilities.availabilityMessage
    }

    private func setLockScreenReadinessNotice(_ notice: String?) {
        lifecycleLock.lock()
        lockScreenReadinessNotice = notice
        lifecycleLock.unlock()
    }

    /// A missing Aerial slot is a property of the Mac at the time of the
    /// attempt, not of this app session. Retry the native route on the next
    /// explicit Start or Lock so downloading an Aerial takes effect.
    private func beginExplicitLockScreenInstall() {
        lifecycleLock.lock()
        lockScreenReadinessNotice = nil
        let retry = NativeLockScreenBridgeAvailability.isRetryableFallback(
            nativeBridgeRuntimeFailureReason
        )
        if retry { nativeBridgeRuntimeFailureReason = nil }
        lifecycleLock.unlock()
        if retry {
            (lockScreenPlatform as? WallpaperPlatformAdapter)?
                .clearNativeBridgeUnavailable()
        }
    }

    var lockScreenCapabilities: PlatformCapabilities {
        let capabilities = lockScreenPlatform.capabilities
        guard nativeBridgeRequired else {
            return capabilities
        }

        if let nativeBridgeRuntimeFailureReason {
            let fallback = PlatformCapabilities.legacyMacOS
            return PlatformCapabilities(
                platformName: fallback.platformName,
                minimumMajorOSVersion: fallback.minimumMajorOSVersion,
                supportsLockScreen: fallback.supportsLockScreen,
                supportsLockScreenOnly: fallback.supportsLockScreenOnly,
                supportsSecureLockScreen: fallback.supportsSecureLockScreen,
                supportsAnimatedMedia: fallback.supportsAnimatedMedia,
                usesPrivateWallpaperFramework: false,
                availabilityMessage: NativeLockScreenBridgeAvailability
                    .runtimeFailure(reason: nativeBridgeRuntimeFailureReason)
                    .message
            )
        }

        guard nativeBridgeCapabilities.isAvailable else {
            return unavailableNativeBridgeCapabilities(
                message: nativeBridgeCapabilities.message
            )
        }
        return capabilities
    }

    func markNativeLockScreenBridgeUnavailable(reason: String) {
        guard !NativeLockScreenBridgeResponse.isExpectedPresentationCancellation(reason) else { return }
        lifecycleLock.lock()
        nativeBridgeRuntimeFailureReason = reason
        lifecycleLock.unlock()
        (lockScreenPlatform as? WallpaperPlatformAdapter)?
            .markNativeBridgeUnavailable(reason: reason)
        lockScreenLifecycleLogger.error(
            "Native Lock Screen bridge marked unavailable: \(reason, privacy: .public)"
        )
    }

    private func unavailableNativeBridgeCapabilities(
        message: String
    ) -> PlatformCapabilities {
        return PlatformCapabilities(
            platformName: "Native Lock Screen unavailable",
            minimumMajorOSVersion: NativeLockScreenBridgeCapabilities
                .minimumMajorOSVersion,
            supportsLockScreen: false,
            supportsLockScreenOnly: false,
            supportsSecureLockScreen: false,
            supportsAnimatedMedia: false,
            usesPrivateWallpaperFramework: true,
            availabilityMessage: message
        )
    }

    init(
        store: WallpaperRuntimeStore = WallpaperRuntimeStore(),
        helperURL: URL? = nil,
        helperChanged: Bool = false,
        lockScreenSaverInstaller: LockScreenPlatformOperating? = nil,
        nativeBridgeURL: URL? = nil,
        nativeBridgeCapabilitiesOverride: NativeLockScreenBridgeCapabilities? = nil,
        terminalRuntimeIsRunning: (() -> Bool)? = nil,
        terminalLockScreenToggle: ((Bool) throws -> Void)? = nil,
        captureDesktopDescriptors: (() -> (() throws -> Bool)?)? = nil,
        desktopSurfaceTimeout: TimeInterval? = nil,
        agentLaunchTimeout: TimeInterval? = nil,
        systemWallpaperHandoff: @escaping @Sendable () -> (@Sendable () -> Void) =
            SystemWallpaperHandoff.begin
    ) throws {
        self.store = store
        self.systemWallpaperHandoff = systemWallpaperHandoff
        // Test fixtures use lightweight helpers that never show a window.
        self.desktopSurfaceTimeout = desktopSurfaceTimeout
            ?? (store.appSupportURL.standardizedFileURL
                == WallpaperRuntimeStore.defaultAppSupportURL().standardizedFileURL ? 3 : 0)
        // Test fixtures replace launchctl and never start a login job.
        self.agentLaunchTimeout = agentLaunchTimeout
            ?? (store.appSupportURL.standardizedFileURL
                == WallpaperRuntimeStore.defaultAppSupportURL().standardizedFileURL
                ? Self.productionAgentLaunchTimeout : 0)
        let terminalStore = TerminalWallpaperRuntimeStore(
            appSupportURL: store.appSupportURL.appendingPathComponent("terminal-wallpaper", isDirectory: true)
        )
        self.terminalRuntimeIsRunning = terminalRuntimeIsRunning ?? { terminalStore.status().running }
        self.terminalLockScreenToggle = terminalLockScreenToggle ?? { enabled in
            try NativeTerminalWallpaperController(store: terminalStore).setShowOnLockScreen(enabled)
        }
        let usesSystemWallpaperStore = lockScreenSaverInstaller == nil
            && store.appSupportURL.standardizedFileURL
                == WallpaperRuntimeStore.defaultAppSupportURL().standardizedFileURL
        self.captureDesktopDescriptors = captureDesktopDescriptors ?? {
            guard usesSystemWallpaperStore, let snapshot = DesktopDescriptorSnapshot.capture(),
                  !snapshot.isEmpty else { return nil }
            return { try snapshot.restoreReplacedDesktops() }
        }
        let previousHelperPID = helperURL == nil || helperChanged
            ? (store.launchAgentStatus().pid ?? store.loadPID()) : nil
        let helperResolution: RuntimeHelperResolution
        if let helperURL {
            helperResolution = RuntimeHelperResolution(
                url: helperURL,
                didUpdateInstalledCopy: helperChanged
            )
        } else {
            helperResolution = try Self.resolveHelperURL()
        }
        self.helperURL = helperResolution.url
        let resolvedNativeBridgeURL = nativeBridgeURL ?? Self.resolveNativeBridgeURL()
        // An injected bridge path is used by tests and controlled migrations;
        // production resolution performs the bounded startup handshake before
        // the native route is advertised as available.
        let resolvedNativeBridgeCapabilities: NativeLockScreenBridgeCapabilities
        if let nativeBridgeCapabilitiesOverride {
            resolvedNativeBridgeCapabilities = nativeBridgeCapabilitiesOverride
        } else if nativeBridgeURL == nil {
            resolvedNativeBridgeCapabilities =
                NativeLockScreenBridgeCapabilityChecker.checkRuntime(
                    executableURL: resolvedNativeBridgeURL,
                    requireValidCodeSignature: true
                )
        } else {
            resolvedNativeBridgeCapabilities =
                NativeLockScreenBridgeCapabilityChecker.check(
                    executableURL: resolvedNativeBridgeURL
                )
        }
        let effectiveNativeBridgeURL = resolvedNativeBridgeCapabilities.isAvailable
            ? resolvedNativeBridgeURL
            : nil
        // An explicitly injected URL is used by migration/runtime tests and
        // by controlled integrations. The production resolver only returns
        // a URL after the capability gate succeeds, so this exception cannot
        // make an unverified bundled path part of the normal app flow.
        let configuredNativeBridgeURL = nativeBridgeURL != nil
            ? resolvedNativeBridgeURL
            : effectiveNativeBridgeURL
        self.nativeBridgeCapabilities = resolvedNativeBridgeCapabilities
        self.nativeBridgeURL = effectiveNativeBridgeURL
        if let lockScreenSaverInstaller {
            self.lockScreenPlatform = lockScreenSaverInstaller
        } else {
            self.lockScreenPlatform = WallpaperPlatformAdapter(
                nativeBridgeCapabilities: resolvedNativeBridgeCapabilities
            )
        }
        let legacyHelperURLs = Self.legacyHelperURLs(for: store)
        self.daemonProcessManager = DaemonProcessManager(
            store: store,
            expectedExecutableURL: helperResolution.url,
            additionalExpectedExecutableURLs: legacyHelperURLs
        )
        self.autostartManager = AutostartManager(
            store: store,
            helperURL: helperResolution.url,
            nativeBridgeURL: configuredNativeBridgeURL,
            terminalHelperURL: helperURL == nil && store.appSupportURL.standardizedFileURL == WallpaperRuntimeStore.defaultAppSupportURL().standardizedFileURL
                && WallpaperLoginSelection.runtime(in: store) == .terminal
                ? try NativeTerminalWallpaperController.resolveHelperURL(explicitURL: nil) : nil
        )
        self.recoveryCoordinator = WallpaperRecoveryCoordinator(store: store)
        self.nextRuntimeOperationID =
            store.loadCommand()?.operationID ?? 0
        let selectedPlatformName = self.lockScreenPlatform.capabilities.platformName
        let selectedPlatformIsSecure = self.lockScreenPlatform.capabilities
            .supportsSecureLockScreen
        lockScreenLifecycleLogger.notice(
            "Lock Screen platform selected=\(selectedPlatformName, privacy: .public) secure=\(selectedPlatformIsSecure, privacy: .public) nativeBridge=\(resolvedNativeBridgeCapabilities.isAvailable, privacy: .public)"
        )
        (self.lockScreenPlatform as? LockScreenSaverInstalling)?
            .refreshInstalledCompatibilityComponentIfNeeded()
        // Replace a running helper before migration can wake its stale job.
        // A waiting job also needs fresh launch constraints after an update.
        let replacingRunningHelper = helperResolution.didUpdateInstalledCopy
            && previousHelperPID != nil && previousHelperPID == store.loadPID()
            && daemonProcessManager.isRunning
        if !replacingRunningHelper {
            migrateExistingLaunchAgentIfNeeded(helperChanged: helperResolution.didUpdateInstalledCopy)
        }
        let loginJobPID = store.launchAgentStatus().pid
        let terminatedOrphanedPIDs = daemonProcessManager
            .terminateOrphanedProcesses(timeout: 1.0, protectedPIDs: Set([loginJobPID].compactMap { $0 }))
        if !terminatedOrphanedPIDs.isEmpty {
            lockScreenLifecycleLogger.notice(
                "Terminated orphaned AuraFlow wallpaper agents: \(terminatedOrphanedPIDs.map(String.init).joined(separator: ", "), privacy: .public)"
            )
        }
        // Refresh the recovery job while the existing helper still owns
        // playback. It must not race the handoff or retain the old binary.
        if helperURL == nil,
           store.appSupportURL.standardizedFileURL == WallpaperRuntimeStore.defaultAppSupportURL().standardizedFileURL {
            do {
                try WallpaperSessionRecoveryRegistration.install(
                    helperURL: helperResolution.url,
                    helperChanged: helperResolution.didUpdateInstalledCopy
                )
            } catch {
                lockScreenLifecycleLogger.error("Could not register wallpaper session recovery: \(error.localizedDescription, privacy: .public)")
            }
        }
        if replacingRunningHelper {
            try restartRunningAgentAfterHelperUpdate()
        }
        recoverInterruptedWallpaperRemovalIfNeeded()
    }

    private static func legacyHelperURLs(for store: WallpaperRuntimeStore) -> [URL] {
        var urls: [URL] = []
        if let launchAgentURL = store.loadLaunchAgentExecutableURL() {
            urls.append(launchAgentURL)
        }

        // Before the runtime helper was decoupled from the app bundle, the
        // LaunchAgent and manual starts used one of these paths. Keep them as
        // exact-path fallbacks so an upgrade can stop that old process without
        // weakening PID-reuse protection.
        urls.append(
            Bundle.main.bundleURL
                .appendingPathComponent("Contents/MacOS/AuraWallpaperAgent")
        )
        if let executableDirectory = Bundle.main.executableURL?
            .deletingLastPathComponent()
        {
            urls.append(executableDirectory.appendingPathComponent("AuraWallpaperAgent"))
        }
        return urls
    }

    private static func resolveHelperURL() throws -> RuntimeHelperResolution {
        let environment = ProcessInfo.processInfo.environment
        if let override = environment["AURAFLOW_AGENT_PATH"], FileManager.default.isExecutableFile(atPath: override) {
            return RuntimeHelperResolution(
                url: URL(fileURLWithPath: override),
                didUpdateInstalledCopy: false
            )
        }

        let candidates = [
            Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/AuraWallpaperAgent"),
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("AuraWallpaperAgent")
        ].compactMap { $0 }

        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return try installRuntimeHelper(from: candidate)
        }

        throw NativeWallpaperControllerError.unavailable("Native wallpaper agent is not bundled with AuraFlow.")
    }

    private static func resolveNativeBridgeURL() -> URL? {
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 else {
            return nil
        }
        var candidates: [URL] = []
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if let override = environment["AURAFLOW_NATIVE_BRIDGE_PATH"] {
            let overrideURL = URL(fileURLWithPath: override)
            if NativeLockScreenBridgeCapabilityChecker.check(
                executableURL: overrideURL
            ).isAvailable {
                return overrideURL
            }
        }
        #endif
        candidates.append(
            Bundle.main.bundleURL
                .appendingPathComponent("Contents/MacOS/AuraWallpaperNativeBridge")
        )
        if let executableDirectory = Bundle.main.executableURL?
            .deletingLastPathComponent()
        {
            candidates.append(
                executableDirectory
                    .appendingPathComponent("AuraWallpaperNativeBridge")
            )
        }
        if let bundledURL = candidates.first(where: {
            NativeLockScreenBridgeCapabilityChecker.check(
                executableURL: $0
            ).isAvailable
        }) {
            return try? installRuntimeBinary(
                from: bundledURL,
                named: "AuraWallpaperNativeBridge"
            ).url
        }

        let runtimeURL = WallpaperRuntimeStore.defaultAppSupportURL()
            .appendingPathComponent("Runtime/AuraWallpaperNativeBridge")
        return NativeLockScreenBridgeCapabilityChecker.check(
            executableURL: runtimeURL
        ).isAvailable
            ? runtimeURL
            : nil
    }

    private func migrateExistingLaunchAgentIfNeeded(helperChanged: Bool) {
        do {
            try autostartManager.migrateExistingLaunchAgentIfNeeded(helperChanged: helperChanged)
        } catch {
            lockScreenLifecycleLogger.error(
                "Could not migrate the existing LaunchAgent: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    private static func installRuntimeHelper(
        from bundledHelperURL: URL
    ) throws -> RuntimeHelperResolution {
        let resolution = try installRuntimeBinary(
            from: bundledHelperURL,
            named: "AuraWallpaperAgent"
        )
        return RuntimeHelperResolution(
            url: resolution.url,
            didUpdateInstalledCopy: resolution.didUpdateInstalledCopy
        )
    }

    static func installRuntimeBinary(
        from bundledURL: URL,
        named name: String,
        runtimeDirectory: URL = WallpaperRuntimeStore.defaultAppSupportURL()
            .appendingPathComponent("Runtime", isDirectory: true)
    ) throws -> RuntimeBinaryResolution {
        let fileManager = FileManager.default
        let installedURL = runtimeDirectory.appendingPathComponent(name)
        try fileManager.createDirectory(at: runtimeDirectory, withIntermediateDirectories: true)

        let shouldCopy: Bool
        if fileManager.fileExists(atPath: installedURL.path) {
            let bundledAttributes = try fileManager.attributesOfItem(atPath: bundledURL.path)
            let installedAttributes = try fileManager.attributesOfItem(atPath: installedURL.path)
            shouldCopy = bundledAttributes[.size] as? NSNumber != installedAttributes[.size] as? NSNumber ||
                bundledAttributes[.modificationDate] as? Date != installedAttributes[.modificationDate] as? Date
        } else {
            shouldCopy = true
        }

        if shouldCopy {
            let temporaryURL = runtimeDirectory.appendingPathComponent(".\(name).\(UUID().uuidString).tmp")
            try? fileManager.removeItem(at: temporaryURL)
            try fileManager.copyItem(at: bundledURL, to: temporaryURL)
            _ = try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: temporaryURL.path)
            DownloadQuarantine.clear(at: temporaryURL)
            if fileManager.fileExists(atPath: installedURL.path) {
                _ = try fileManager.replaceItemAt(installedURL, withItemAt: temporaryURL)
            } else {
                try fileManager.moveItem(at: temporaryURL, to: installedURL)
            }
        } else {
            // A copy installed by an earlier build may still carry the mark.
            DownloadQuarantine.clear(at: installedURL)
        }

        return RuntimeBinaryResolution(
            url: installedURL,
            didUpdateInstalledCopy: shouldCopy
        )
    }

    private var nativeBridgeRequired: Bool {
        // The selected adapter is the source of truth for private-framework
        // usage. The factory never selects this capability before macOS 26,
        // while injected adapters remain testable on the host OS.
        lockScreenPlatform.capabilities.usesPrivateWallpaperFramework
    }

    private func restartRunningAgentAfterHelperUpdate() throws {
        guard daemonProcessManager.isRunning else { return }
        let config = store.loadConfig()
        let lockScreenOnlyAgent = store.isLockScreenOnlyAgent()
        let runtimeWasPaused = store.isPaused()
        guard daemonProcessManager.terminate(timeout: 1.0).succeeded else {
            throw NativeWallpaperControllerError.unavailable(
                "The previous wallpaper agent did not stop during the update."
            )
        }
        guard lockScreenOnlyAgent
            ? store.effectiveLockScreenSourceURL(for: config) != nil
            : !config.video_path.isEmpty
                && FileManager.default.fileExists(atPath: config.video_path)
        else {
            return
        }
        store.markPaused(runtimeWasPaused)
        try launchAgentIfNeeded(lockScreenOnly: lockScreenOnlyAgent, restartLoadedService: true)
        // A fresh helper reads both values at startup. Sending Reload here
        // would decode the same wallpaper a second time just after login.
    }

    private func recoverInterruptedWallpaperRemovalIfNeeded() {
        _ = recoveryCoordinator.recoverInterruptedWallpaperRemovalIfNeeded()
    }

    private func updateConfig(_ block: (inout ControlConfig) -> Void) throws -> ControlConfig {
        var config = store.loadConfig()
        block(&config)
        let normalized = store.normalized(config)
        try store.saveConfig(normalized)
        return normalized
    }

    private func send(_ action: WallpaperRuntimeCommandAction, config: ControlConfig? = nil) throws {
        nextRuntimeOperationID &+= 1
        try store.saveCommand(
            WallpaperRuntimeCommand(
                operationID: nextRuntimeOperationID,
                action: action,
                config: config
            )
        )
        postRuntimeCommandDidChange()
    }

    private func postRuntimeCommandDidChange() {
        DistributedNotificationCenter.default().post(
            name: WallpaperRuntimeNotifications.commandDidChange,
            object: nil,
            userInfo: nil
        )
    }

    private func launchAgentIfNeeded(lockScreenOnly: Bool = false, restartLoadedService: Bool = false) throws {
        if daemonProcessManager.isRunning {
            return
        }

        store.removeCommand()
        store.removeHealth()
        if lockScreenOnly {
            store.markLockScreenAgentReady(false)
            store.markLockScreenAgentStarted(false)
        }
        if store.loadConfig().autostart == true {
            store.markLockScreenOnlyAgent(lockScreenOnly)
            // A login job may already be queued while its PID handshake is
            // pending. Use that job instead of racing it with a manual child.
            let launchedAt = Date()
            try store.enableLaunchAgent(helperPath: helperURL.path,
                nativeBridgePath: nativeBridgeURL?.path, restartLoadedService: restartLoadedService)
            try waitForLaunchedAgent(since: launchedAt)
            return
        }
        let task = Process()
        task.executableURL = helperURL
        var arguments = [
            "--config",
            store.configURL.path,
        ]
        if lockScreenOnly {
            arguments.append("--lock-screen-only")
        }
        if let nativeBridgeURL {
            arguments.append("--native-bridge-path")
            arguments.append(nativeBridgeURL.path)
        }
        task.arguments = arguments
        // The agent is a background runtime process. Do not let an orphaned
        // child keep the app's stdout/stderr pipes open during shutdown or
        // test teardown; runtime diagnostics are written through OSLog.
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        do {
            try store.savePID(task.processIdentifier)
        } catch {
            // The PID and identity are the ownership proof for this exact
            // child. If persistence fails (for example, because the disk is
            // full), terminate this Process directly before propagating the
            // error; the manager cannot safely find it without persisted
            // metadata.
            if task.isRunning {
                task.terminate()
            }
            task.waitUntilExit()
            store.removePID()
            throw error
        }
        store.markLockScreenOnlyAgent(lockScreenOnly)
    }

    static let productionAgentLaunchTimeout: TimeInterval = 30

    /// launchd starts the agent; the agent records its own PID once AppKit
    /// has finished launching. The first launch of a newly installed agent
    /// waits for Gatekeeper's scan, so on a fresh download that takes far
    /// longer than the app's next step. Until the PID exists, every
    /// `isRunning` check reads "stopped": Start then failed with "The
    /// wallpaper agent stopped before Lock Screen was ready" while the agent
    /// was still starting. Wait for the PID, unless the agent reports that it
    /// is exiting.
    private func waitForLaunchedAgent(since launchedAt: Date) throws {
        guard agentLaunchTimeout > 0 else { return }
        let deadline = Date().addingTimeInterval(agentLaunchTimeout)
        var nextCheck = Date().addingTimeInterval(0.5)
        var retried = false
        while !daemonProcessManager.isRunning {
            if let health = store.loadHealth(),
               (health.updated_at ?? 0) >= launchedAt.timeIntervalSince1970 - 0.5,
               let reason = health.reason, !daemonProcessManager.isRunning {
                lockScreenLifecycleLogger.error("Wallpaper agent exited on launch: \(reason, privacy: .public)")
                let cause: String
                switch reason {
                case "runtime-identity-persistence-failed":
                    cause = "AuraFlow could not save its startup information. Check available disk space and try again."
                case "missing-video":
                    cause = "The wallpaper file is missing. Choose it again or download another copy."
                default:
                    cause = "The wallpaper helper quit while starting. Reopen AuraFlow and try again."
                }
                throw NativeWallpaperControllerError.unavailable(cause)
            }
            // A rejected job can disappear before it writes either PID or
            // health. Retry registration once, without interrupting a slow
            // first launch that is still registered with macOS.
            if Date() >= nextCheck {
                nextCheck = Date().addingTimeInterval(0.5)
                let job = store.launchAgentStatus()
                if !job.serviceLoaded, job.plistExists, !daemonProcessManager.isRunning {
                    guard !retried else {
                        throw NativeWallpaperControllerError.unavailable(
                            "macOS stopped the wallpaper helper twice during startup. Reinstall AuraFlow and try again.")
                    }
                    retried = true
                    try store.enableLaunchAgent(helperPath: helperURL.path, nativeBridgePath: nativeBridgeURL?.path)
                }
            }
            guard Date() < deadline else {
                throw NativeWallpaperControllerError.unavailable(
                    "The wallpaper helper did not start within \(Int(agentLaunchTimeout)) seconds. Reopen AuraFlow and try again."
                )
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
    }

    private func waitForLockScreenAgentReady() async throws {
        // Test fixtures use lightweight helper processes instead of the real
        // lock-only agent. The readiness handshake is required only for the
        // production runtime, where returning Applied before the agent has
        // registered the shield callback creates the immediate-lock race.
        guard store.appSupportURL.standardizedFileURL
            == WallpaperRuntimeStore.defaultAppSupportURL()
                .standardizedFileURL
        else {
            return
        }

        let deadline = Date().addingTimeInterval(6.0)
        while Date() < deadline {
            guard daemonProcessManager.isRunning else {
                throw NativeWallpaperControllerError.unavailable(
                    "The Lock Screen agent stopped during initialization."
                )
            }
            if store.isLockScreenAgentStarted() {
                return
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw NativeWallpaperControllerError.unavailable(
            "The Lock Screen agent did not finish initializing."
        )
    }

    private func waitForLockScreenGenerationReady(videoURL: URL) async throws {
        // The agent-ready marker only says that its run loop is alive. The
        // selected generation must also be valid and owned by the provider;
        // otherwise the Apply button can report success while the next lock
        // still falls back to the macOS wallpaper.
        guard store.appSupportURL.standardizedFileURL
            == WallpaperRuntimeStore.defaultAppSupportURL()
                .standardizedFileURL
        else {
            return
        }

        let deadline = Date().addingTimeInterval(8.0)
        while Date() < deadline {
            guard daemonProcessManager.isRunning else {
                throw NativeWallpaperControllerError.unavailable(
                    "The Lock Screen agent stopped before the wallpaper was ready."
                )
            }

            let status = lockScreenPlatform.lockScreenOnlyStatus(
                videoURL: videoURL
            )
            if status.isReady,
               status.providerRunning,
               store.isLockScreenAgentReady() {
                return
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        throw NativeWallpaperControllerError.unavailable(
            "The Lock Screen provider did not confirm the selected wallpaper."
        )
    }

    /// Installing the shared Lock Screen route restarts Apple's wallpaper
    /// service, and the desktop is plain grey until it returns. Let AuraFlow's
    /// own window cover the desktop first. A slow or absent surface only
    /// delays the installation; it never fails it.
    private func waitForDesktopSurface() async throws {
        let deadline = Date().addingTimeInterval(desktopSurfaceTimeout)
        while Date() < deadline, daemonProcessManager.isRunning {
            if Self.desktopSurfaceIsPresented(store.loadHealth()) { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// The wait polls and sleeps, so it must not occupy the caller's actor.
    private func waitUntilSystemWallpaperIsDrawn(
        _ wait: @escaping @Sendable () -> Void
    ) async {
        await Task.detached(priority: .userInitiated) { wait() }.value
    }

    static func desktopSurfaceIsPresented(_ health: DaemonHealth?) -> Bool {
        guard let visible = health?.visible_desktop_windows else { return false }
        return visible > 0 && visible >= (health?.windows ?? 0)
    }

    static let sharedLockScreenReadyTimeout: TimeInterval = 15

    /// Waits for the agent to bind the Lock Screen to the committed source.
    /// Returns nil when it is ready, or the concrete reason it is not. A
    /// failure the agent reports ends the wait at once; slow Macs get a
    /// longer bound than the handoff itself needs.
    private func waitForSharedLockScreenReady(
        operationID: UInt64,
        since: Date,
        retry: String
    ) async throws -> String? {
        guard nativeBridgeRequired,
              store.appSupportURL.standardizedFileURL
                == WallpaperRuntimeStore.defaultAppSupportURL().standardizedFileURL
        else { return nil }
        let timeout = Self.sharedLockScreenReadyTimeout
        let deadline = Date().addingTimeInterval(timeout)
        var lastReason: String?
        while Date() < deadline {
            guard daemonProcessManager.isRunning else {
                throw NativeWallpaperControllerError.unavailable(
                    "The wallpaper agent stopped before Lock Screen was ready."
                )
            }
            if store.isLockScreenAgentReady(operationID: operationID) { return nil }
            if let health = store.loadHealth(),
               (health.updated_at ?? 0) >= since.timeIntervalSince1970 - 0.5,
               let reason = health.reason {
                if Self.sharedLockScreenFailureIsFinal(reason) {
                    return Self.sharedLockScreenReadinessFailure(
                        healthReason: reason, timeout: timeout, retry: retry)
                }
                if reason.hasPrefix("desktop-store-restoration-failed: ") {
                    lastReason = reason
                }
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        return Self.sharedLockScreenReadinessFailure(
            healthReason: lastReason, timeout: timeout, retry: retry)
    }

    static func sharedLockScreenFailureIsFinal(_ reason: String) -> Bool {
        reason.hasPrefix("lock-screen-rearm-failed: ")
            || reason == "native-lock-bridge-not-ready"
            || reason.hasPrefix("native-lock-bridge-unavailable: ")
    }

    /// Turns the agent's health label into the cause and next step shown to
    /// the user. The raw label stays in the log.
    static let startRetryAdvice =
        "Set the wallpaper again to retry, or turn off Play on Lock Screen in Settings > General."

    static func sharedLockScreenReadinessFailure(
        healthReason: String?,
        timeout: TimeInterval,
        retry: String = startRetryAdvice
    ) -> String {
        func detail(after prefix: String) -> String? {
            guard let healthReason, healthReason.hasPrefix(prefix) else { return nil }
            let text = healthReason.dropFirst(prefix.count)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return text.hasSuffix(".") ? text : text + "."
        }
        if let rearm = detail(after: "lock-screen-rearm-failed: ") {
            return "macOS did not switch the Lock Screen to this wallpaper. \(rearm) \(retry)"
        }
        if let bridge = detail(after: "native-lock-bridge-unavailable: ") {
            return "AuraFlow's Lock Screen helper stopped responding. \(bridge) \(retry)"
        }
        if healthReason == "native-lock-bridge-not-ready" {
            return "AuraFlow's Lock Screen helper did not respond. \(retry)"
        }
        if let desktop = detail(after: "desktop-store-restoration-failed: ") {
            return "macOS did not finish restoring the Desktop wallpaper settings after preparing the Lock Screen. \(desktop) \(retry)"
        }
        return "macOS has not finished preparing it after \(Int(timeout)) seconds, which can happen while the Mac is busy. This notice goes away once it is ready. If it stays: \(retry)"
    }

    func status() throws -> ControlStatus {
        store.status()
    }

    func start(videoURL: URL?, speed: Double?) async throws -> ControlStatus {
        try await start(videoURL: videoURL, speed: speed, lockScreen: .preference)
    }

    func start(videoURL: URL?, speed: Double?, lockScreen: DesktopVideoLockScreen) async throws -> ControlStatus {
        try await asyncLifecycleGate.acquire()
        defer {
            Task { await asyncLifecycleGate.release() }
        }
        beginExplicitLockScreenInstall()
        // Before anything stops WallpaperAgent: the user's own Desktop.
        let desktopDescriptors = captureDesktopDescriptors()
        let previousConfig = store.loadConfig()
        let previousPaused = store.isPaused()
        let previousLockScreenOnlySource = store.loadLockScreenOnlySource()
        let previousLockScreenOnlyAgent = store.isLockScreenOnlyAgent()
        let previousLockScreenOnlyMode =
            previousLockScreenOnlyAgent || previousLockScreenOnlySource != nil
        let previousPID = store.loadPID()
        let previousAgentWasAlive = daemonProcessManager.isRunning(pid: previousPID)
        let previousCommand = store.loadCommand()
        let previousHealth = store.loadHealth()
        let previousDesktopLockScreenSource = store.loadDesktopLockScreenSource()

        // Resolve and validate the next configuration before touching the
        // running lock-only agent or any persistent runtime state. A failed
        // file selection must leave the previous working configuration intact.
        var nextConfig = previousConfig
        nextConfig.autostart = WallpaperLoginSelection.enabled(in: store)
        nextConfig.login_wallpaper_runtime = .video
        let keepingLockScreenVideo: URL?
        switch lockScreen {
        case .preference:
            // A recovery or login start has no new selection. Restore both
            // sources, including a separate video remembered while disabled.
            keepingLockScreenVideo = videoURL == nil ? previousDesktopLockScreenSource : nil
        case .off:
            nextConfig.show_on_lock_screen = false
            keepingLockScreenVideo = nil
        case .sameVideo:
            nextConfig.show_on_lock_screen = true
            keepingLockScreenVideo = nil
        case .keep(let url):
            nextConfig.show_on_lock_screen = true
            keepingLockScreenVideo = url
        }
        if let videoURL {
            nextConfig.video_path = videoURL.path
        }
        if let speed {
            nextConfig.playback_speed = speed
        }
        nextConfig = store.normalized(nextConfig)
        guard !nextConfig.video_path.isEmpty else {
            throw NativeWallpaperControllerError.unavailable(
                "No video configured. Choose a wallpaper first."
            )
        }
        guard FileManager.default.fileExists(atPath: nextConfig.video_path) else {
            throw NativeWallpaperControllerError.unavailable(
                "Video file not found: \(nextConfig.video_path)"
            )
        }

        if nextConfig.blend_interpolation == true {
            _ = try await VideoFrameBlendCache(appSupportURL: store.appSupportURL)
                .prepare(URL(fileURLWithPath: nextConfig.video_path))
        }
        // The Lock Screen's own video, unless it is the Desktop's new one.
        let keptLockScreenVideo = keepingLockScreenVideo.map(\.standardizedFileURL).flatMap { url in
            url.path == URL(fileURLWithPath: nextConfig.video_path).standardizedFileURL.path ? nil : url
        }
        if let keptLockScreenVideo, nextConfig.show_on_lock_screen != false {
            guard FileManager.default.fileExists(atPath: keptLockScreenVideo.path) else {
                throw NativeWallpaperControllerError.unavailable(
                    "The Lock Screen video was not found: \(keptLockScreenVideo.path). Choose it again for the Lock Screen."
                )
            }
            if nextConfig.blend_interpolation == true {
                _ = try await VideoFrameBlendCache(appSupportURL: store.appSupportURL).prepare(keptLockScreenVideo)
            }
        }

        // The desktop backup is the last operation that can fail without
        // requiring a rollback. Keep the old lock-only route alive until this
        // succeeds, otherwise Start could destroy a working Lock Screen mode
        // and then return an error.
        let didCaptureDesktopBackup =
            WallpaperDesktopPlatform.captureCurrentDesktopWallpaperBackup(
                appSupportPath: store.appSupportURL.path
            )
        if !didCaptureDesktopBackup,
           !WallpaperDesktopPlatform.hasWallpaperBackupFiles(
               appSupportPath: store.appSupportURL.path
           ),
           !NSScreen.screens.isEmpty {
            lockScreenLifecycleLogger.error(
                "Desktop wallpaper backup could not be captured before Start"
            )
            throw NativeWallpaperControllerError.unavailable(
                "AuraFlow could not save the current Desktop wallpaper before starting."
            )
        }

        var previousAgentWasStopped = false
        do {
            if previousLockScreenOnlyAgent, previousAgentWasAlive {
                guard daemonProcessManager.terminate(timeout: 2.0).succeeded else {
                    throw NativeWallpaperControllerError.unavailable(
                        "The Lock Screen agent did not stop before starting desktop wallpaper."
                    )
                }
                previousAgentWasStopped = true
            }
            if previousLockScreenOnlyAgent {
                store.removeCommand()
                store.removeHealth()
                store.markLockScreenOnlyAgent(false)
            }

            // Publish a retained Lock Screen source before the new Desktop
            // path can be observed by a running saver. Retire the dedicated
            // marker last when returning from Lock Screen only.
            if let keptLockScreenVideo { try store.saveDesktopLockScreenSource(keptLockScreenVideo) }
            try store.saveConfig(nextConfig)
            if keptLockScreenVideo == nil { store.clearDesktopLockScreenSource() }
            store.clearLockScreenOnlySource()
            if !terminalRuntimeIsRunning() { try? store.saveLockScreenOwner(nil) }

            // Launch the Desktop route before preparing/installing the Lock
            // Screen asset. Preparing a newly downloaded video can take many
            // seconds and may already be running in the background; it must
            // never hold the visible wallpaper start behind that work. Start
            // still waits for Lock Screen confirmation before reporting final
            // success, and rollbackStart restores the previous route if that
            // later phase fails.
            store.markPaused(false)
            try launchAgentIfNeeded()
            try send(.reload, config: nextConfig)

            // Stopping a Lock Screen-only route restarts WallpaperAgent,
            // which can leave its placeholder in place of the user's Desktop.
            // The shared route must back up the real descriptor, not that.
            if previousLockScreenOnlyMode {
                restoreReplacedDesktops(desktopDescriptors, context: "leaving Lock Screen only")
            }
            try await installDesktopPresentation(using: nextConfig)
            // A Terminal animation that owns the Lock Screen keeps it; the
            // video agent does not prepare a Lock Screen it will not show.
            if nextConfig.show_on_lock_screen == true,
               store.videoPresentsOnLockScreen(nextConfig),
               lockScreenCapabilities.supportsSecureLockScreen {
                // Desktop starts first, so its bridge may still refer to the
                // provider that existed before installation. Bind the committed
                // source before reporting Start as ready for a direct lock.
                store.markLockScreenAgentReady(false)
                let rearmSentAt = Date()
                try send(.rearmLockScreen, config: nextConfig)
                // The Desktop is already playing. A Lock Screen that is not
                // ready yet is reported, not a reason to tear the Desktop down.
                if let failure = try await waitForSharedLockScreenReady(
                    operationID: nextRuntimeOperationID,
                    since: rearmSentAt,
                    retry: Self.startRetryAdvice
                ) {
                    lockScreenLifecycleLogger.error(
                        "Start kept the Desktop running; Lock Screen not ready: \(failure, privacy: .public)"
                    )
                    setLockScreenReadinessNotice(
                        "The wallpaper is playing on the Desktop, but the Lock Screen is not ready: \(failure)"
                    )
                }
            }
            try autostartManager.selectRuntime(.video)
            return store.status()
        } catch {
            store.restoreDesktopLockScreenSource(previousDesktopLockScreenSource)
            let rollbackFailures = await rollbackStart(
                previousConfig: previousConfig,
                previousLockScreenOnlySource: previousLockScreenOnlySource,
                previousLockScreenOnlyAgent: previousLockScreenOnlyAgent,
                previousLockScreenOnlyMode: previousLockScreenOnlyMode,
                previousAgentWasAlive: previousAgentWasAlive,
                previousAgentWasStopped: previousAgentWasStopped,
                previousPaused: previousPaused,
                previousPID: previousPID,
                previousCommand: previousCommand,
                previousHealth: previousHealth
            )
            // A failed Start must leave the user's Desktop as it was.
            restoreReplacedDesktops(desktopDescriptors, context: "a failed Start")
            if !rollbackFailures.isEmpty {
                throw NativeWallpaperControllerError.startRollbackFailed(cause: error, failures: rollbackFailures)
            }
            throw error
        }
    }

    func resume() throws -> ControlStatus {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        let config = store.loadConfig()

        if store.isLockScreenOnlyMode() {
            guard let sourceURL = store.effectiveLockScreenSourceURL(for: config),
                  FileManager.default.fileExists(atPath: sourceURL.path)
            else {
                throw NativeWallpaperControllerError.unavailable(
                    "Lock Screen wallpaper file not found. Choose a wallpaper first."
                )
            }

            if lockScreenCapabilities.supportsSecureLockScreen {
                // A native Lock Screen-only route owns a dedicated agent. If
                // an older agent disappeared while the wallpaper was paused,
                // launch the correct mode before queueing the resume command.
                try launchAgentIfNeeded(lockScreenOnly: true)
                try send(.resume, config: config)
                store.markPaused(false)
            } else {
                // The legacy screen saver observes the shared pause marker
                // directly and resumes on the distributed notification.
                store.markPaused(false)
                postRuntimeCommandDidChange()
            }
            return store.status()
        }

        guard !config.video_path.isEmpty else {
            throw NativeWallpaperControllerError.unavailable("No video configured. Choose a wallpaper first.")
        }
        guard FileManager.default.fileExists(atPath: config.video_path) else {
            throw NativeWallpaperControllerError.unavailable("Video file not found: \(config.video_path)")
        }

        try launchAgentIfNeeded()
        if daemonProcessManager.isRunning {
            try send(.resume, config: config)
        } else {
            try send(.reload, config: config)
        }
        store.markPaused(false)
        return store.status()
    }

    func stop() throws -> ControlStatus {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        let config = store.loadConfig()
        if let sourceURL = store.effectiveLockScreenSourceURL(for: config),
           WallpaperMediaKind.forURL(sourceURL).isStaticImage {
            // A still image has no playback state to pause. In particular,
            // do not create a paused marker or a pause command for a photo;
            // Stop remains a no-op for both Desktop and Lock Screen routes.
            return store.status()
        }
        store.markPaused(true)
        if daemonProcessManager.isRunning {
            do {
                try send(.pause, config: config)
            } catch {
                // The screen-saver process is separate from the agent. Still
                // notify it when command persistence is unavailable (for
                // example, during a full disk) so the marker can freeze the
                // currently rendered Lock Screen frame immediately.
                postRuntimeCommandDidChange()
                throw error
            }
        } else {
            // A stale or legacy agent may still exist without a valid
            // PID/identity pair. The Lock Screen saver must not depend on
            // that ownership check to observe Stop; it reads the marker and
            // freezes its own AVPlayer on this notification.
            postRuntimeCommandDidChange()
        }
        return store.status()
    }

    func clearWallpaper() async throws -> ControlStatus {
        // Lifecycle callers are frequently Main Actor isolated. Yield before
        // synchronous termination and local cleanup so they never begin on
        // that actor.
        try await asyncLifecycleGate.acquire()
        defer {
            Task { await asyncLifecycleGate.release() }
        }
        await Task.yield()
        let currentConfig = store.loadConfig()
        let terminalOwnsLock = store.loadLockScreenOwner() == .terminal && terminalRuntimeIsRunning()
        let removingLockScreenOnly =
            store.isLockScreenOnlyAgent()
            || store.loadLockScreenOnlySource() != nil
        // Removing a Lock Screen-only route keeps the user's Desktop as is.
        let desktopDescriptors = removingLockScreenOnly ? captureDesktopDescriptors() : nil
        defer { restoreReplacedDesktops(desktopDescriptors, context: "Remove") }
        let runtimeWasRunning = daemonProcessManager.isRunning
        let runtimeWasPaused = store.isPaused()
        let nativeDesktopStoreIsIsolated =
            !removingLockScreenOnly
            && lockScreenPlatform.capabilities
                .usesPrivateWallpaperFramework
            && lockScreenPlatform.requiresLockScreenSessionPromotion
        // A Desktop wallpaper's window covers the whole restoration: every
        // route restarts WallpaperAgent, and the Desktop is grey until its
        // new generation has drawn. Lock-only has no Desktop window to keep,
        // so it stops first and cannot race the provider it is removing.
        let desktopCoverIsVisible = runtimeWasRunning && !removingLockScreenOnly
        let hadNativeSharedWallpaperRoute =
            desktopCoverIsVisible
            && lockScreenPlatform.capabilities.usesPrivateWallpaperFramework
            && lockScreenPlatform.isInstalled
        let systemWallpaperDrawn = systemWallpaperHandoff()
        var runtimeWasTerminated = !runtimeWasRunning
        if runtimeWasRunning && !desktopCoverIsVisible {
            try? send(.terminatePreservingDesktop, config: currentConfig)
            guard daemonProcessManager.terminate(timeout: 2.0).succeeded else {
                throw NativeWallpaperControllerError.unavailable(
                    "The wallpaper agent did not stop, so its desktop window could not be removed."
                )
            }
            runtimeWasTerminated = true
        }
        store.removeCommand()
        store.removeHealth()
        do {
            if !terminalOwnsLock && (currentConfig.show_on_lock_screen == true || lockScreenPlatform.isInstalled) {
                if removingLockScreenOnly || nativeDesktopStoreIsIsolated {
                    try await lockScreenPlatform
                        .uninstallLockScreenOnlyPreservingCurrentDesktopAsync()
                } else {
                    try await lockScreenPlatform.uninstallAsync()
                }
            }
        } catch {
            // Remove must not leave a still-configured wallpaper with its
            // runtime already stopped. The uninstaller keeps its marker/source
            // until the system transaction commits, so restore the previous
            // process when any part of that transaction fails.
            if runtimeWasRunning && runtimeWasTerminated {
                do {
                    store.markPaused(runtimeWasPaused)
                    store.markLockScreenOnlyAgent(removingLockScreenOnly)
                    try launchAgentIfNeeded(
                        lockScreenOnly: removingLockScreenOnly
                    )
                    try send(
                        runtimeWasPaused ? .pause : .reload,
                        config: currentConfig
                    )
                } catch let rollbackError {
                    throw NativeWallpaperControllerError.unavailable(
                        "Remove failed: \(error.localizedDescription); "
                            + "runtime rollback failed: "
                            + rollbackError.localizedDescription
                    )
                }
            }
            throw error
        }

        let restoreStatus: WallpaperRestoreStatus
        if removingLockScreenOnly {
            // Lock-only mode never owns Desktop. The modern uninstaller has
            // already preserved every current Desktop/Space in one wallpaper
            // store update. Reapplying URL backups here would affect only the
            // active Space and would visibly switch the Desktop a second time.
            WallpaperDesktopPlatform.discardWallpaperBackupFiles(
                appSupportPath: store.appSupportURL.path
            )
            store.markWallpaperRestorePending(false)
            restoreStatus = .notNeeded
        } else if hadNativeSharedWallpaperRoute || terminalOwnsLock {
            // Modern Start either preserved Desktop/Linked for its entire
            // lifetime or restored the complete journal under Aura's cover.
            // Replaying the legacy one-image backup here would flatten Spaces
            // and reintroduce the Golden Gate transition.
            WallpaperDesktopPlatform.discardWallpaperBackupFiles(
                appSupportPath: store.appSupportURL.path
            )
            store.markWallpaperRestorePending(false)
            restoreStatus = .notNeeded
        } else {
            if WallpaperDesktopPlatform.hasWallpaperBackupFiles(
                appSupportPath: store.appSupportURL.path
            ) {
                store.markWallpaperRestorePending(true)
            }
            restoreStatus = store.restoreWallpaperBackup()
            if restoreStatus != .failed {
                store.markWallpaperRestorePending(false)
            }
        }
        if desktopCoverIsVisible {
            // The user's final Desktop route is committed and drawn. Only now
            // can the Aura cover go without exposing an intermediate route or
            // WallpaperAgent's empty grey surface.
            await waitUntilSystemWallpaperIsDrawn(systemWallpaperDrawn)
            try? send(.terminate, config: currentConfig)
            guard daemonProcessManager.terminate(timeout: 2.0).succeeded else {
                throw NativeWallpaperControllerError.unavailable(
                    "The wallpaper agent did not stop, so its desktop window could not be removed."
                )
            }
            // `send(.terminate)` recreates command.json after the early
            // cleanup above. Once the covered runtime has exited, remove that
            // one-shot command so Monitoring and the next Start cannot read a
            // stale termination request.
            store.removeCommand()
            store.removeHealth()
        }
        store.clearLockScreenOnlySource()
        store.clearDesktopLockScreenSource()
        store.markLockScreenOnlyAgent(false)
        let terminalKeepsDesktop = terminalRuntimeIsRunning()
        if !terminalOwnsLock, store.loadLockScreenOwner() != nil {
            try? store.saveLockScreenOwner(nil)
            // The terminal animation on the Desktop plays on the Lock Screen
            // again, as the user's Lock Screen choice says.
            if terminalKeepsDesktop, currentConfig.show_on_lock_screen != false {
                do { try terminalLockScreenToggle(true) } catch {
                    lockScreenLifecycleLogger.error(
                        "Terminal did not take the Lock Screen back: \(error.localizedDescription, privacy: .public)"
                    )
                }
            }
        }
        // Remove clears the selected media, not the user's Lock Screen
        // preference. Keep an explicit true/false choice intact so opening
        // Settings after Remove does not silently invert the toggle.
        _ = try updateConfig { config in
            config.video_path = ""
            config.login_wallpaper_runtime = terminalKeepsDesktop ? .terminal : .removed
        }
        try autostartManager.selectRuntime(terminalKeepsDesktop ? .terminal : .removed)
        if !removingLockScreenOnly, restoreStatus != .failed {
            store.removeManagedFallback()
        }
        return store.status(
            wallpaperRestored: restoreStatus == .failed ? nil : restoreStatus == .restored,
            wallpaperRestoreStatus: restoreStatus
        )
    }

    func setVideo(_ url: URL) async throws -> ControlStatus {
        try await asyncLifecycleGate.acquire()
        defer { Task { await asyncLifecycleGate.release() } }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw NativeWallpaperControllerError.unavailable("Video file not found: \(url.path)")
        }
        if store.loadConfig().blend_interpolation == true {
            _ = try await VideoFrameBlendCache(appSupportURL: store.appSupportURL).prepare(url)
        }
        try Task.checkCancellation()
        let config = try updateConfig { config in
            config.video_path = url.path
        }
        if daemonProcessManager.isRunning {
            try send(.reload, config: config)
        }
        return store.status()
    }

    /// Puts back the user's Desktop wallpaper if WallpaperAgent replaced it
    /// with its placeholder during `context`. Never fails the caller.
    private func restoreReplacedDesktops(_ restore: (() throws -> Bool)?, context: String) {
        guard let restore else { return }
        do {
            if try restore() {
                lockScreenLifecycleLogger.notice("Desktop wallpaper restored after \(context, privacy: .public)")
            }
        } catch {
            lockScreenLifecycleLogger.error(
                "Desktop wallpaper not restored after \(context, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    func releaseLockScreenToTerminal() async throws -> ControlStatus {
        try await asyncLifecycleGate.acquire()
        defer { Task { await asyncLifecycleGate.release() } }
        guard daemonProcessManager.isRunning, !store.isLockScreenOnlyMode() else {
            throw NativeWallpaperControllerError.unavailable(
                "There is no Desktop video wallpaper to keep. Use Set on Both for the terminal animation instead."
            )
        }
        let previousOwner = store.loadLockScreenOwner()
        let previousSource = store.loadDesktopLockScreenSource()
        let config = store.loadConfig()
        do {
            // Persist the owner first: the agent and pending callbacks read
            // it before they touch the Lock Screen again.
            try store.saveLockScreenOwner(.terminal)
            try send(.update, config: config)
            store.clearDesktopLockScreenSource()
            if config.show_on_lock_screen != false {
                try await lockScreenPlatform.uninstallLockScreenOnlyPreservingCurrentDesktopAsync()
            }
        } catch {
            try? store.saveLockScreenOwner(previousOwner)
            store.restoreDesktopLockScreenSource(previousSource)
            try? send(.update, config: config)
            throw error
        }
        lockScreenLifecycleLogger.notice("Lock Screen left to the Terminal runtime; Desktop video keeps playing")
        return store.status()
    }

    func keepLockScreenWithTerminal() throws {
        // Start keeps the owner while the Terminal runtime plays, so the
        // video agent never presents on the Lock Screen it does not own.
        try store.saveLockScreenOwner(.terminal)
    }

    func reclaimLockScreen() async throws -> ControlStatus {
        if store.loadLockScreenOwner() == .terminal { try store.saveLockScreenOwner(nil) }
        guard daemonProcessManager.isRunning, !store.isLockScreenOnlyMode(),
              store.loadConfig().show_on_lock_screen != false
        else {
            return store.status()
        }
        return try await setShowOnLockScreen(true)
    }

    func installLockScreenVideo(_ videoURL: URL, placement: LockScreenVideoPlacement) async throws -> ControlStatus {
        try await asyncLifecycleGate.acquire()
        defer {
            Task { await asyncLifecycleGate.release() }
        }
        beginExplicitLockScreenInstall()
        guard lockScreenPlatform.capabilities.supportsLockScreenOnly else {
            throw NativeWallpaperControllerError.unavailable(
                lockScreenPlatform.capabilities.availabilityMessage
                    ?? "Lock Screen-only wallpaper is unavailable."
            )
        }
        let normalizedURL = videoURL.standardizedFileURL
        guard FileManager.default.fileExists(atPath: normalizedURL.path) else {
            throw NativeWallpaperControllerError.unavailable(
                "Video file not found: \(normalizedURL.path)"
            )
        }
        if placement == .besideDesktop {
            let desktopConfig = store.loadConfig()
            guard daemonProcessManager.isRunning, !store.isLockScreenOnlyMode(),
                  !desktopConfig.video_path.isEmpty else {
                throw NativeWallpaperControllerError.unavailable(
                    "The Desktop video stopped. Set it on the Desktop again, then choose the Lock Screen wallpaper.")
            }
            return try await installLockScreenBesideDesktop(videoURL: normalizedURL, desktopConfig: desktopConfig)
        }
        // A terminal animation on the Desktop keeps playing and leaves the
        // Lock Screen to this video.
        let terminalKeepsDesktop = terminalRuntimeIsRunning()
        let previousOwner = store.loadLockScreenOwner()
        if terminalKeepsDesktop {
            try store.saveLockScreenOwner(.video)
            do {
                try terminalLockScreenToggle(false)
            } catch {
                try? store.saveLockScreenOwner(previousOwner)
                throw error
            }
        }
        // Lock Screen only never owns the Desktop: whatever happens, the
        // user's Desktop wallpaper stays.
        let desktopDescriptors = captureDesktopDescriptors()
        defer { restoreReplacedDesktops(desktopDescriptors, context: "Lock Screen only") }
        do {
            return try await installLockScreenOnlyRoute(
                videoURL: normalizedURL,
                keepsLoginRuntime: terminalKeepsDesktop
            )
        } catch {
            if terminalKeepsDesktop {
                try? store.saveLockScreenOwner(previousOwner)
                try? terminalLockScreenToggle(true)
            }
            throw error
        }
    }

    func lockScreenOnlyReadiness(timeout: TimeInterval) async -> String? {
        // On macOS 13–25 the selected screen saver is the whole Lock
        // Screen-only runtime: it is ready once installed. Test fixtures use
        // lightweight helpers without the readiness handshake.
        guard lockScreenPlatform.capabilities.supportsSecureLockScreen,
              store.appSupportURL.standardizedFileURL
                == WallpaperRuntimeStore.defaultAppSupportURL().standardizedFileURL
        else { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            // Another action took the Lock Screen, or Stop paused it:
            // nothing left to wait for.
            guard store.isLockScreenOnlyMode(), !store.isPaused() else { return nil }
            let reason: String
            if !daemonProcessManager.isRunning {
                reason = "its helper is not running"
            } else if !store.isLockScreenAgentStarted() {
                reason = "its helper is still starting"
            } else if !store.isLockScreenAgentReady() {
                reason = "its helper has not prepared the lock yet"
            } else {
                return nil
            }
            guard Date() < deadline, !Task.isCancelled else { return reason }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func installLockScreenOnlyRoute(videoURL normalizedURL: URL, keepsLoginRuntime: Bool) async throws -> ControlStatus {
        let requestedSecureLockScreen =
            lockScreenPlatform.capabilities.supportsSecureLockScreen
        let platformName = lockScreenPlatform.capabilities.platformName
        let requiresNativeBridge = nativeBridgeRequired
        lockScreenLifecycleLogger.notice(
            "Lock Screen install requested platform=\(platformName, privacy: .public) secure=\(requestedSecureLockScreen, privacy: .public) nativeRequired=\(requiresNativeBridge, privacy: .public)"
        )

        // Keep the selected source dedicated to Lock Screen. The runtime
        // temporarily promotes its Aerial route only during the lock handoff
        // and restores the user's Desktop route after unlock.

        let blendCache = VideoFrameBlendCache(appSupportURL: store.appSupportURL)
        let blendEnabled = store.loadConfig().blend_interpolation == true
        if blendEnabled { _ = try await blendCache.prepare(normalizedURL) }
        let playbackURL = blendCache.playbackURL(for: normalizedURL, enabled: blendEnabled)
        let previousSource = store.loadLockScreenOnlySource()
        let movingFromDesktop = daemonProcessManager.isRunning && !store.isLockScreenOnlyMode()
        let previousConfig = store.loadConfig()
        let systemWallpaperDrawn = systemWallpaperHandoff()
        do {
            // The legacy screen-saver host can be relaunched while the
            // installer is selecting the bundle. Persist the new source
            // before that happens; otherwise the host starts with an empty
            // runtime configuration and keeps showing a blank frame until a
            // later manual refresh.
            try store.saveLockScreenOnlySource(normalizedURL)
            if previousConfig.show_on_lock_screen == false {
                _ = try updateConfig { $0.show_on_lock_screen = true }
            }
            try await installLockScreenSaver(
                videoURL: playbackURL,
                ensureStillFrame: true,
                lockScreenOnly: true
            )
            lockScreenLifecycleLogger.notice("Lock Screen route transaction completed")
            guard lockScreenPlatform.installationConfirmed else {
                throw NativeWallpaperControllerError.unavailable(
                    "macOS did not confirm the Lock Screen wallpaper configuration."
                )
            }
        } catch {
            store.restoreLockScreenOnlySource(previousSource)
            if previousConfig.show_on_lock_screen == false {
                _ = try? updateConfig { $0.show_on_lock_screen = false }
            }
            throw error
        }
        // The whole wallpaper moves to the Lock Screen: no separate video.
        store.clearDesktopLockScreenSource()
        // The install can fall back to the screen saver, which needs no
        // dedicated agent. Decide from the route that was actually installed.
        let requiresDedicatedLockScreenAgent =
            lockScreenPlatform.capabilities.supportsSecureLockScreen
        let config = try updateConfig { config in
            config.show_on_lock_screen = true
            if movingFromDesktop { config.video_path = "" }
            if !keepsLoginRuntime { config.login_wallpaper_runtime = .video }
        }
        if daemonProcessManager.isRunning,
           (!store.isLockScreenOnlyAgent() || !requiresDedicatedLockScreenAgent) {
            // A normal desktop agent cannot be repurposed by a reload: it
            // would continue presenting AuraFlow windows on the Desktop. The
            // legacy saver also owns the Lock Screen route without an agent,
            // so any existing agent must be stopped before entering either
            // Lock Screen-only mode. Its window still hides the restarting
            // system wallpaper, so close it only once that one is drawn.
            if !store.isLockScreenOnlyAgent() {
                await waitUntilSystemWallpaperIsDrawn(systemWallpaperDrawn)
            }
            guard daemonProcessManager.terminate(timeout: 2.0).succeeded else {
                throw NativeWallpaperControllerError.unavailable(
                    "The desktop wallpaper agent did not stop before enabling Lock Screen only mode."
                )
            }
            store.removeCommand()
            store.removeHealth()
            store.markLockScreenOnlyAgent(false)
        }
        if requiresDedicatedLockScreenAgent {
            if daemonProcessManager.isRunning,
               store.isLockScreenOnlyAgent() {
                // The lock-only agent reads its source from the dedicated
                // marker; reload it when the user replaces that source so
                // the next lock cannot keep an old player item alive.
                store.markLockScreenAgentReady(false)
                try send(.reload, config: config)
            } else {
                try launchAgentIfNeeded(lockScreenOnly: true)
            }
        } else {
            // On macOS 13–25 the selected screen saver is the complete
            // Lock Screen-only runtime. There is no native provider to
            // promote and no agent should be launched with an unsupported
            // lock-screen platform.
            store.removeCommand()
            store.removeHealth()
            store.markLockScreenOnlyAgent(false)
        }
        // The install transaction above is the foreground confirmation. The
        // dedicated agent and WallpaperAgent finish registering in the
        // background; blocking the Lock button here made a successful install
        // look frozen for 6–8 seconds and duplicated the provider's own
        // bounded health check.
        // Launch at Login follows the Desktop: a terminal animation there
        // keeps its own selection.
        if !keepsLoginRuntime { try autostartManager.selectRuntime(.video) }
        return store.status()
    }

    /// Puts `videoURL` on the Lock Screen while the Desktop agent keeps
    /// playing its own video. The installed route stays shared, so locking
    /// needs no route promotion: the agent covers the Desktop, and macOS
    /// shows the Lock Screen's video. Pause and Resume act on both.
    private func installLockScreenBesideDesktop(
        videoURL: URL,
        desktopConfig: ControlConfig
    ) async throws -> ControlStatus {
        let blendCache = VideoFrameBlendCache(appSupportURL: store.appSupportURL)
        let blendEnabled = desktopConfig.blend_interpolation == true
        if blendEnabled { _ = try await blendCache.prepare(videoURL) }
        let playbackURL = blendCache.playbackURL(for: videoURL, enabled: blendEnabled)
        let previousSource = store.loadDesktopLockScreenSource()
        let previousOwner = store.loadLockScreenOwner()
        var nextConfig = desktopConfig
        nextConfig.show_on_lock_screen = true
        lockScreenLifecycleLogger.notice("Lock Screen video set beside the Desktop wallpaper")
        do {
            // The Desktop video's runtime takes the Lock Screen (again).
            if store.loadLockScreenOwner() == .terminal { try store.saveLockScreenOwner(nil) }
            if URL(fileURLWithPath: desktopConfig.video_path).standardizedFileURL == videoURL {
                store.clearDesktopLockScreenSource()
            } else {
                try store.saveDesktopLockScreenSource(videoURL)
            }
            try store.saveConfig(nextConfig)
            // The still frame belongs to the Desktop's recovery path; keep it.
            try await installLockScreenSaver(videoURL: playbackURL, ensureStillFrame: false, lockScreenOnly: false)
            guard lockScreenPlatform.installationConfirmed else {
                throw NativeWallpaperControllerError.unavailable(
                    "macOS did not confirm the Lock Screen wallpaper configuration."
                )
            }
        } catch {
            try? store.saveConfig(desktopConfig)
            store.restoreDesktopLockScreenSource(previousSource)
            try? store.saveLockScreenOwner(previousOwner)
            throw error
        }
        if lockScreenCapabilities.supportsSecureLockScreen {
            store.markLockScreenAgentReady(false)
            let rearmSentAt = Date()
            try send(.rearmLockScreen, config: nextConfig)
            if let failure = try await waitForSharedLockScreenReady(
                operationID: nextRuntimeOperationID,
                since: rearmSentAt,
                retry: Self.startRetryAdvice
            ) {
                setLockScreenReadinessNotice(
                    "The Desktop wallpaper keeps playing, but the new Lock Screen wallpaper is not ready: \(failure)"
                )
            }
        }
        try autostartManager.selectRuntime(.video)
        return store.status()
    }

    func prepareLockScreenMedia(videoURL: URL) async throws {
        let config = store.loadConfig()
        try await prepareLockScreenMedia(
            videoURL: videoURL,
            playbackSpeed: config.playback_speed,
            scaleMode: WallpaperScaleMode(
                rawValue: config.scale_mode ?? ""
            ) ?? .fill
        )
    }

    func prepareLockScreenMedia(
        videoURL: URL,
        playbackSpeed: Double,
        scaleMode: WallpaperScaleMode
    ) async throws {
        // This is a cache warm-up, not a runtime mutation. Holding the
        // lifecycle gate here lets a background conversion block an explicit
        // Lock action. The installer has its own mutation/cross-process
        // coordinator, so preparation remains serialized with store writes
        // without delaying unrelated lifecycle requests.
        try requireNativeBridgeIfNeeded()
        try await lockScreenPlatform.prepareLockScreenMedia(
            videoURL: videoURL,
            playbackSpeed: playbackSpeed,
            scaleMode: scaleMode
        )
        // The legacy companion and the first secure transition both need the
        // still frame. Warm it during the same preflight so install does not
        // synchronously decode and encode the source after the user presses
        // Lock. A transient decode failure remains best-effort here; the
        // install path still has its existing fallback/error handling.
        do {
            _ = try store.ensureCurrentStillFrame(from: videoURL)
        } catch {
            lockScreenLifecycleLogger.debug(
                "Lock Screen still-frame warm-up deferred: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    func setVolume(_ volume: Double) async throws -> ControlStatus {
        try await asyncLifecycleGate.acquire()
        defer { Task { await asyncLifecycleGate.release() } }
        let config = try updateConfig { $0.volume = WallpaperAudioPolicy.normalized(volume) }
        if daemonProcessManager.isRunning { try send(.updateVolume, config: config) }
        return store.status()
    }

    func setSpeed(_ speed: Double) async throws -> ControlStatus {
        try await asyncLifecycleGate.acquire()
        defer {
            Task { await asyncLifecycleGate.release() }
        }
        let config = try updateConfig { config in
            config.playback_speed = speed
        }

        // The agent updates Desktop immediately. Apple's Aerial provider owns
        // a separate player and ignores CALayer rate changes, so its active
        // movie must also be regenerated with physically retimed samples.
        // This covers both Start and the dedicated Lock-only route.
        if lockScreenCapabilities.supportsSecureLockScreen,
           lockScreenPlatform.isInstalled,
           let sourceURL = store.effectiveLockScreenSourceURL(for: config),
           !WallpaperMediaKind.forURL(sourceURL).isStaticImage {
            _ = try await lockScreenPlatform.updatePlaybackSpeed(
                videoURL: sourceURL,
                speed: config.playback_speed
            )
        }
        if daemonProcessManager.isRunning {
            try send(.update, config: config)
        } else {
            // A legacy saver can be active without a running Desktop agent.
            // Its runtime notification is the equivalent of the agent update.
            postRuntimeCommandDidChange()
        }
        return store.status()
    }

    func setInterpolation(_ enabled: Bool) async throws -> ControlStatus {
        try await asyncLifecycleGate.acquire()
        defer { Task { await asyncLifecycleGate.release() } }
        let previous = store.loadConfig()
        let lockOnlySource = store.loadLockScreenOnlySource()
        let separateSource = store.loadDesktopLockScreenSource()
        let desktop = previous.video_path.isEmpty ? nil : URL(fileURLWithPath: previous.video_path)
        let source = lockOnlySource ?? separateSource ?? desktop
        let cache = VideoFrameBlendCache(appSupportURL: store.appSupportURL)
        if enabled {
            for url in Set([lockOnlySource == nil ? desktop : nil, source].compactMap({ $0 }))
                where !WallpaperMediaKind.forURL(url).isStaticImage {
                _ = try await cache.prepare(url)
            }
        }
        // Remove/Start use this gate; synchronous source changes are checked too.
        guard store.loadConfig() == previous, store.loadLockScreenOnlySource() == lockOnlySource,
              store.loadDesktopLockScreenSource() == separateSource else {
            throw NativeWallpaperControllerError.unavailable("The wallpaper changed while frame blending was being prepared. Try again.")
        }
        try Task.checkCancellation()
        var config = previous
        config.blend_interpolation = enabled
        @Sendable func installPresentation(_ configuration: ControlConfig) async throws {
            guard let source, lockScreenPlatform.isInstalled, store.videoPresentsOnLockScreen(configuration) else { return }
            let movie = cache.playbackURL(for: source, enabled: configuration.blend_interpolation == true)
            let mode = WallpaperScaleMode(rawValue: configuration.scale_mode ?? "fill") ?? .fill
            if lockOnlySource != nil {
                try await lockScreenPlatform.installLockScreenOnly(videoURL: movie,
                    playbackSpeed: configuration.playback_speed, scaleMode: mode)
            } else {
                try await lockScreenPlatform.installForDesktopAgent(videoURL: movie,
                    playbackSpeed: configuration.playback_speed, scaleMode: mode)
            }
            if store.isPaused() { _ = try await lockScreenPlatform.pauseLockScreenOnlyPlayback(videoURL: movie) }
        }
        do {
            try await installPresentation(config)
            try store.saveConfig(config)
            if daemonProcessManager.isRunning { try send(.update, config: config) }
            else { postRuntimeCommandDidChange() }
            return store.status()
        } catch {
            try? store.saveConfig(previous)
            _ = try? await Task.detached { try await installPresentation(previous) }.value
            throw error
        }
    }

    func setPauseOnFullscreen(_ enabled: Bool) throws -> ControlStatus {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        let config = try updateConfig { config in
            config.pause_on_fullscreen = enabled
        }
        if daemonProcessManager.isRunning {
            try send(.update, config: config)
        }
        return store.status()
    }

    func setShowOnLockScreen(_ enabled: Bool) async throws -> ControlStatus {
        try await updateLockScreenPlayback(enabled, clearSelection: false)
    }

    /// The checkbox remembers the selection. The × button forgets it only
    /// after the user's Lock Screen has been restored successfully.
    func clearLockScreenVideo() async throws -> ControlStatus {
        try await updateLockScreenPlayback(false, clearSelection: true)
    }

    private func updateLockScreenPlayback(_ enabled: Bool, clearSelection: Bool) async throws -> ControlStatus {
        try await asyncLifecycleGate.acquire()
        defer {
            Task { await asyncLifecycleGate.release() }
        }
        let currentConfig = store.loadConfig()
        if terminalRuntimeIsRunning(), store.loadLockScreenOwner() != .video {
            do {
                _ = try updateConfig { $0.show_on_lock_screen = enabled }
                try terminalLockScreenToggle(enabled)
            } catch {
                try? store.saveConfig(currentConfig)
                try? terminalLockScreenToggle(currentConfig.show_on_lock_screen != false)
                throw error
            }
            return store.status()
        }
        var migratedLockScreenOnlySource: URL?
        var newDedicatedSource: URL?
        if enabled {
            if let sourceURL = store.effectiveLockScreenSourceURL(for: currentConfig) {
                guard FileManager.default.fileExists(atPath: sourceURL.path) else {
                    throw NativeWallpaperControllerError.unavailable(
                        "Video file not found: \(sourceURL.path)"
                    )
                }
                let backupURL = store.appSupportURL
                    .appendingPathComponent("wallpaper_backup.json")
                if !FileManager.default.fileExists(atPath: backupURL.path) {
                    let didCaptureDesktopBackup =
                        WallpaperDesktopPlatform
                            .captureCurrentDesktopWallpaperBackup(
                                appSupportPath: store.appSupportURL.path
                            )
                    if !didCaptureDesktopBackup,
                       !NSScreen.screens.isEmpty {
                        throw NativeWallpaperControllerError.unavailable(
                            "AuraFlow could not save the current Desktop wallpaper before enabling Lock Screen."
                        )
                    }
                }
                let lockScreenOnlySource = store.loadLockScreenOnlySource()
                let useLockScreenOnly = (lockScreenOnlySource != nil || !daemonProcessManager.isRunning)
                    && lockScreenCapabilities.supportsLockScreenOnly
                if useLockScreenOnly, lockScreenOnlySource == nil {
                    newDedicatedSource = sourceURL
                    try store.saveLockScreenOnlySource(sourceURL)
                }
                if let lockScreenOnlySource,
                   !useLockScreenOnly,
                   lockScreenOnlySource.standardizedFileURL == sourceURL {
                    migratedLockScreenOnlySource = lockScreenOnlySource
                }
                do {
                    try await installLockScreenSaver(
                        videoURL: sourceURL,
                        ensureStillFrame: useLockScreenOnly || store.loadDesktopLockScreenSource() == nil,
                        lockScreenOnly: useLockScreenOnly
                    )
                } catch {
                    if newDedicatedSource != nil { store.clearLockScreenOnlySource() }
                    throw error
                }
            }
        } else {
            let wasLockOnlyAgent = store.isLockScreenOnlyAgent()
            let wasRunning = daemonProcessManager.isRunning
            var stoppedAgent = false
            do {
                // Persist OFF before provider restoration. Pending callbacks
                // must see it even before the agent consumes its command.
                let disabledConfig = try updateConfig { $0.show_on_lock_screen = false }
                if wasRunning { try send(.update, config: disabledConfig) }
                if wasLockOnlyAgent {
                    if wasRunning {
                        let termination = daemonProcessManager.terminate(timeout: 0.5)
                        guard termination.succeeded else {
                            throw NativeWallpaperControllerError.unavailable(
                                "The Lock Screen agent did not stop (\(termination))."
                            )
                        }
                        stoppedAgent = true
                    }
                    store.removeCommand()
                    store.removeHealth()
                    store.markLockScreenOnlyAgent(false)
                }
                // Restore the live user Desktop/Idle route BEFORE restoring
                // the reserved Aerial slot. That slot can contain Golden Gate.
                try await lockScreenPlatform.uninstallLockScreenOnlyPreservingCurrentDesktopAsync()
            } catch {
                try? store.saveConfig(currentConfig)
                if stoppedAgent {
                    store.markLockScreenOnlyAgent(wasLockOnlyAgent)
                    try? launchAgentIfNeeded(lockScreenOnly: wasLockOnlyAgent)
                }
                if daemonProcessManager.isRunning { try? send(.update, config: currentConfig) }
                throw error
            }
        }

        let config = try updateConfig { config in
            config.show_on_lock_screen = enabled
            if let migratedLockScreenOnlySource {
                config.video_path = migratedLockScreenOnlySource.path
            }
        }
        if migratedLockScreenOnlySource != nil {
            store.clearLockScreenOnlySource()
        }
        do {
            if enabled, store.loadLockScreenOnlySource() != nil,
               lockScreenCapabilities.supportsSecureLockScreen,
               !daemonProcessManager.isRunning {
                try launchAgentIfNeeded(lockScreenOnly: true)
            }
            let rearmSharedLockScreen = enabled
                && daemonProcessManager.isRunning
                && !store.isLockScreenOnlyAgent()
                && lockScreenCapabilities.supportsSecureLockScreen
            let rearmSentAt = Date()
            if daemonProcessManager.isRunning {
                if rearmSharedLockScreen { store.markLockScreenAgentReady(false) }
                try send(rearmSharedLockScreen ? .rearmLockScreen : .update, config: config)
            } else {
                postRuntimeCommandDidChange()
            }
            if enabled, store.isLockScreenOnlyAgent(), let source = store.loadLockScreenOnlySource() {
                try await waitForLockScreenGenerationReady(videoURL: source)
            } else if rearmSharedLockScreen,
                      let failure = try await waitForSharedLockScreenReady(
                          operationID: nextRuntimeOperationID,
                          since: rearmSentAt,
                          retry: "Turn on Play on Lock Screen again to retry."
                      ) {
                throw NativeWallpaperControllerError.unavailable(
                    "Lock Screen could not be turned on: \(failure)"
                )
            }
        } catch {
            try? store.saveConfig(currentConfig)
            if newDedicatedSource != nil { store.clearLockScreenOnlySource() }
            if currentConfig.show_on_lock_screen == false {
                if store.isLockScreenOnlyAgent() {
                    _ = daemonProcessManager.terminate(timeout: 0.5)
                    store.markLockScreenOnlyAgent(false)
                } else if daemonProcessManager.isRunning {
                    try? send(.update, config: currentConfig)
                }
                try? await lockScreenPlatform.uninstallLockScreenOnlyPreservingCurrentDesktopAsync()
            }
            throw error
        }
        if clearSelection { store.clearDesktopLockScreenSource() }
        return store.status()
    }

    func syncLockScreenSaver() async throws {
        try await asyncLifecycleGate.acquire()
        defer {
            Task { await asyncLifecycleGate.release() }
        }
        // A remembered video selection must not replace the terminal saver.
        if terminalRuntimeIsRunning(), store.loadLockScreenOwner() != .video { return }
        let config = store.loadConfig()
        let lockScreenOnlySource = store.loadLockScreenOnlySource()
        let supportsLockScreenOnly =
            lockScreenCapabilities.supportsLockScreenOnly
        let nativeBridgeUnavailable = nativeBridgeRequired
            && !nativeBridgeIsUsable
        let hasUsableLockScreenOnlySource = lockScreenOnlySource.map {
            FileManager.default.fileExists(atPath: $0.path)
        } == true
        let lockScreenEnabled = config.show_on_lock_screen ?? false
        let lockScreenOnlyStatus: LockScreenOnlyGenerationStatus?
        if lockScreenEnabled,
           supportsLockScreenOnly,
           let lockScreenOnlySource,
           hasUsableLockScreenOnlySource {
            lockScreenOnlyStatus = lockScreenPlatform.lockScreenOnlyStatus(
                videoURL: lockScreenOnlySource
            )
        } else {
            lockScreenOnlyStatus = nil
        }
        let lockScreenOnlyProviderAvailable =
            lockScreenOnlyStatus?.providerAvailable == true

        // A stale lock-only agent must not survive merely because the source
        // disappeared or Lock Screen was disabled before this sync reached
        // its normal source guard.
        if store.isLockScreenOnlyAgent(),
           (!lockScreenEnabled
                || !hasUsableLockScreenOnlySource
                || !supportsLockScreenOnly
                || !lockScreenOnlyProviderAvailable) {
            let terminationResult = daemonProcessManager.terminate(timeout: 2.0)
            guard terminationResult.succeeded else {
                throw NativeWallpaperControllerError.unavailable(
                    "The Lock Screen agent did not stop during fallback cleanup (\(terminationResult))."
                )
            }
            store.removeCommand()
            store.removeHealth()
            store.markLockScreenOnlyAgent(false)
        }
        if lockScreenOnlySource != nil,
           !hasUsableLockScreenOnlySource {
            // An unavailable explicit source must not turn a remembered
            // Desktop into a shared wallpaper on the next sync.
            if lockScreenEnabled && !config.video_path.isEmpty {
                _ = try updateConfig { $0.show_on_lock_screen = false }
            }
            store.clearLockScreenOnlySource()
            return
        }

        guard lockScreenEnabled,
              let sourceURL = store.effectiveLockScreenSourceURL(for: config),
              FileManager.default.fileExists(atPath: sourceURL.path)
        else {
            return
        }
        let useLockScreenOnly = lockScreenOnlySource != nil
            && supportsLockScreenOnly
            && lockScreenOnlyProviderAvailable
        if nativeBridgeUnavailable
            || (lockScreenOnlySource != nil && !useLockScreenOnly) {
            // A lock-only marker can survive a downgrade or removal of the
            // modern provider. Migrate it through the explicit legacy route
            // so the modern adapter cannot accidentally install a shared
            // wallpaper and alter the user's Desktop.
            if store.isLockScreenOnlyAgent() {
                guard daemonProcessManager.terminate(timeout: 2.0).succeeded else {
                    throw NativeWallpaperControllerError.unavailable(
                        "The Lock Screen agent did not stop during legacy fallback."
                    )
                }
                store.removeCommand()
                store.removeHealth()
                store.markLockScreenOnlyAgent(false)
            }
            if lockScreenOnlySource != nil || store.loadDesktopLockScreenSource() == nil {
                _ = try store.ensureCurrentStillFrame(from: sourceURL)
            }
            try await lockScreenPlatform.installLegacyLockScreenFallback(
                videoURL: sourceURL,
                restoringLockScreenOnlyVideoURL: lockScreenOnlySource
            )
            // A legacy saver needs no dedicated process, but still reads
            // the dedicated source. Never migrate it onto the Desktop.
            return
        }
        try requireNativeBridgeIfNeeded()
        try await installLockScreenSaver(
            videoURL: sourceURL,
            ensureStillFrame: useLockScreenOnly || store.loadDesktopLockScreenSource() == nil,
            lockScreenOnly: useLockScreenOnly
        )
    }

    func beginLockScreenPreview() throws -> ControlStatus {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        let config = store.loadConfig()
        guard config.show_on_lock_screen ?? false else {
            throw NativeWallpaperControllerError.unavailable(
                "Enable Lock Screen before previewing the transition."
            )
        }
        guard lockScreenCapabilities.supportsSecureLockScreen else {
            throw NativeWallpaperControllerError.unavailable(
                lockScreenCapabilities.availabilityMessage
                    ?? "Lock Screen transition preview is unavailable."
            )
        }
        guard daemonProcessManager.isRunning else {
            throw NativeWallpaperControllerError.unavailable(
                "Start the wallpaper before previewing the Lock Screen transition."
            )
        }
        try send(.previewLock, config: config)
        return store.status()
    }

    func endLockScreenPreview() throws -> ControlStatus {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        let config = store.loadConfig()
        if daemonProcessManager.isRunning {
            try send(.previewUnlock, config: config)
        }
        return store.status()
    }

    func setScaleMode(_ mode: WallpaperScaleMode) async throws -> ControlStatus {
        try await asyncLifecycleGate.acquire()
        defer {
            Task { await asyncLifecycleGate.release() }
        }
        let previousConfig = store.loadConfig()
        let config = try updateConfig { config in
            config.scale_mode = mode.commandValue
        }

        do {
            if daemonProcessManager.isRunning {
                try send(.update, config: config)
            } else {
                postRuntimeCommandDidChange()
            }

            if lockScreenCapabilities.supportsSecureLockScreen,
               lockScreenPlatform.isInstalled,
               let sourceURL = store.effectiveLockScreenSourceURL(for: config) {
                let didUpdate = try await lockScreenPlatform.updateScaleMode(
                    videoURL: sourceURL,
                    mode: mode
                )
                // A native route that is actively presenting video must not
                // silently leave the Lock Screen on its previous mode. The
                // installer returns false only for paused/compatibility
                // routes or a genuine missing generation; paused playback is
                // journaled and will use this mode on Resume.
                if !didUpdate,
                   !store.isPaused(),
                   !WallpaperMediaKind.forURL(sourceURL).isStaticImage {
                    throw NativeWallpaperControllerError.unavailable(
                        "Lock Screen scale mode was not applied."
                    )
                }
            }
            return store.status()
        } catch {
            // Restore the persisted setting and the running agent's command
            // after a failed native Lock Screen media transaction. The
            // installer keeps its own asset rollback; this restores the
            // configuration side of the same operation.
            let restoredConfig: ControlConfig
            do {
                restoredConfig = try updateConfig { config in
                    config = previousConfig
                }
                if daemonProcessManager.isRunning {
                    try send(.update, config: restoredConfig)
                } else {
                    postRuntimeCommandDidChange()
                }
            } catch let rollbackError {
                throw NativeWallpaperControllerError.unavailable(
                    "Scale mode update failed: \(error.localizedDescription); "
                        + "configuration rollback failed: "
                        + rollbackError.localizedDescription
                )
            }
            throw error
        }
    }

    func setAutostart(_ enabled: Bool) throws -> ControlStatus {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        if enabled {
            let config = store.normalized(store.loadConfig())
            guard let source = store.effectiveLockScreenSourceURL(for: config),
                  FileManager.default.fileExists(atPath: source.path)
            else {
                // Keep the controller's user-facing error contract while the
                // persistence/LaunchAgent transaction lives in the manager.
                throw NativeWallpaperControllerError.unavailable(
                    "Choose an existing video before enabling launch at login."
                )
            }
        }
        return try autostartManager.setEnabled(enabled)
    }

    func metrics() throws -> DaemonMetrics {
        store.metrics()
    }

    /// The Desktop window needs its recovery frame even when no video
    /// should be registered with macOS for the Lock Screen.
    private func installDesktopPresentation(using config: ControlConfig) async throws {
        let desktop = VideoFrameBlendCache(appSupportURL: store.appSupportURL)
            .playbackURL(for: URL(fileURLWithPath: config.video_path), enabled: config.blend_interpolation == true)
        _ = try store.ensureCurrentStillFrame(from: desktop)
        guard store.videoPresentsOnLockScreen(config),
              let lock = store.effectiveLockScreenSourceURL(for: config) else { return }
        try await installLockScreenSaver(videoURL: lock, ensureStillFrame: false, lockScreenOnly: false)
        guard lockScreenPlatform.installationConfirmed else {
            throw NativeWallpaperControllerError.unavailable(
                "macOS did not confirm the Lock Screen wallpaper. Choose Set on Lock Screen again.")
        }
    }

    private func rollbackStart(
        previousConfig: ControlConfig,
        previousLockScreenOnlySource: URL?,
        previousLockScreenOnlyAgent: Bool,
        previousLockScreenOnlyMode: Bool,
        previousAgentWasAlive: Bool,
        previousAgentWasStopped: Bool,
        previousPaused: Bool,
        previousPID: Int?,
        previousCommand: WallpaperRuntimeCommand?,
        previousHealth: DaemonHealth?
    ) async -> [String] {
        var rollbackFailures: [String] = []

        do {
            try store.saveConfig(previousConfig)
        } catch {
            rollbackFailures.append("config: \(error.localizedDescription)")
        }
        store.markPaused(previousPaused)
        store.restoreLockScreenOnlySource(previousLockScreenOnlySource)

        // An identity mismatch means the persisted PID no longer belongs to
        // AuraFlow. Never start a replacement while the old process could
        // still be alive; preserve the old marker and leave ownership-safe
        // cleanup to the next explicit recovery attempt.
        if previousLockScreenOnlyAgent,
           previousAgentWasAlive,
           !previousAgentWasStopped {
            store.markLockScreenOnlyAgent(true)
            restoreStartRuntimeMetadata(
                previousCommand: previousCommand,
                previousHealth: previousHealth
            )
            reportStartRollbackFailures(rollbackFailures)
            return rollbackFailures
        }

        // If Start launched a replacement desktop agent before failing, stop
        // it before restoring the previous route. This also prevents the
        // replacement from racing the old lock-only state during rollback.
        let currentPID = store.loadPID()
        if currentPID != previousPID,
           store.processIsAlive(pid: currentPID) {
            if !daemonProcessManager.terminate(timeout: 2.0).succeeded {
                rollbackFailures.append("replacement agent did not stop")
            }
            // Process termination clears transient runtime markers. Restore
            // the exact pre-Start pause state before rebuilding the previous
            // Desktop or Lock Screen route.
            store.markPaused(previousPaused)
        }

        if previousLockScreenOnlyMode {
            guard let sourceURL = previousLockScreenOnlySource
                ?? (previousConfig.video_path.isEmpty
                    ? nil
                    : URL(fileURLWithPath: previousConfig.video_path))
            else {
                store.markLockScreenOnlyAgent(previousAgentWasAlive)
                rollbackFailures.append("previous Lock Screen source is unavailable")
                restoreStartRuntimeMetadata(
                    previousCommand: previousCommand,
                    previousHealth: previousHealth
                )
                reportStartRollbackFailures(rollbackFailures)
                return rollbackFailures
            }

            if previousAgentWasAlive {
                do {
                    try await installLockScreenSaver(
                        videoURL: sourceURL,
                        ensureStillFrame: true,
                        lockScreenOnly: true
                    )
                    guard lockScreenPlatform.installationConfirmed else {
                        throw NativeWallpaperControllerError.unavailable(
                            "macOS did not confirm the previous Lock Screen configuration."
                        )
                    }
                    try store.saveLockScreenOnlySource(sourceURL)
                    store.markLockScreenOnlyAgent(false)
                    try launchAgentIfNeeded(lockScreenOnly: true)
                    try send(.reload, config: previousConfig)
                    if previousPaused {
                        try send(.pause, config: previousConfig)
                    } else {
                        store.markPaused(false)
                    }
                } catch {
                    rollbackFailures.append(
                        "previous Lock Screen route: \(error.localizedDescription)"
                    )
                    // Preserve the configured route for the next recovery
                    // attempt when reinstalling the previous route fails.
                    store.markLockScreenOnlyAgent(true)
                    restoreStartRuntimeMetadata(
                        previousCommand: previousCommand,
                        previousHealth: previousHealth
                    )
                }
            } else if previousLockScreenOnlyAgent {
                // Preserve the pre-existing configured/stale state. A failed
                // Start must not silently remove a Lock Screen-only selection.
                store.markLockScreenOnlyAgent(true)
            } else {
                // Legacy Lock Screen-only mode is owned by the screen saver,
                // not by a dedicated agent. Reinstall the previous source and
                // leave the Desktop agent stopped exactly as before Start.
                do {
                    try await installLockScreenSaver(
                        videoURL: sourceURL,
                        ensureStillFrame: true,
                        lockScreenOnly: true
                    )
                    guard lockScreenPlatform.installationConfirmed else {
                        throw NativeWallpaperControllerError.unavailable(
                            "macOS did not confirm the previous Lock Screen configuration."
                        )
                    }
                    try store.saveLockScreenOnlySource(sourceURL)
                    store.markLockScreenOnlyAgent(false)
                } catch {
                    rollbackFailures.append(
                        "previous Lock Screen route: \(error.localizedDescription)"
                    )
                }
            }
        } else {
            store.clearLockScreenOnlySource()
            store.markLockScreenOnlyAgent(false)
            if previousAgentWasAlive,
               !previousConfig.video_path.isEmpty,
               FileManager.default.fileExists(atPath: previousConfig.video_path) {
                do {
                    try await installDesktopPresentation(using: previousConfig)
                    try launchAgentIfNeeded()
                    try send(.reload, config: previousConfig)
                    if previousPaused {
                        try send(.pause, config: previousConfig)
                    } else {
                        store.markPaused(false)
                    }
                } catch {
                    rollbackFailures.append(
                        "previous wallpaper route: \(error.localizedDescription)"
                    )
                }
            }
        }

        if !previousAgentWasAlive {
            restoreStartRuntimeMetadata(
                previousCommand: previousCommand,
                previousHealth: previousHealth
            )
        }
        reportStartRollbackFailures(rollbackFailures)
        return rollbackFailures
    }

    private func restoreStartRuntimeMetadata(
        previousCommand: WallpaperRuntimeCommand?,
        previousHealth: DaemonHealth?
    ) {
        if let previousCommand {
            try? store.saveCommand(previousCommand)
        } else {
            store.removeCommand()
        }
        if let previousHealth {
            try? store.saveHealth(previousHealth)
        } else {
            store.removeHealth()
        }
    }

    private func reportStartRollbackFailures(_ failures: [String]) {
        guard !failures.isEmpty else { return }
        lockScreenLifecycleLogger.error(
            "Start failed and rollback was incomplete: \(failures.joined(separator: "; "), privacy: .public)"
        )
    }

    private func installLockScreenSaver(
        videoURL: URL,
        ensureStillFrame: Bool,
        lockScreenOnly: Bool
    ) async throws {
        let useLegacyFallback = shouldUseLegacyNativeFallback
        // Keep a cached frame for the app's desktop recovery path, but do not
        // replace macOS's live Lock Screen descriptor with an image wallpaper.
        if ensureStillFrame {
            if lockScreenOnly {
                // The legacy saver is also the compatibility companion on
                // macOS 26+. A real cached frame prevents the host from
                // exposing its black layer while AVPlayer decodes the first
                // video frame. Keep an older frame as a last-resort visual
                // fallback if AVFoundation has a transient decode failure.
                do {
                    _ = try store.ensureCurrentStillFrame(from: videoURL)
                } catch {
                    guard FileManager.default.fileExists(
                        atPath: store.lastFrameURL.path
                    ) else {
                        throw error
                    }
                    lockScreenLifecycleLogger.warning(
                        "Keeping the previous Lock Screen fallback frame after capture failed: \(error.localizedDescription, privacy: .public)"
                    )
                }
            } else {
                _ = try store.ensureCurrentStillFrame(from: videoURL)
            }
        }
        if useLegacyFallback {
            try await lockScreenPlatform.installLegacyLockScreenFallback(
                videoURL: videoURL,
                restoringLockScreenOnlyVideoURL: lockScreenOnly
                    ? videoURL
                    : nil
            )
        } else {
            try requireNativeBridgeIfNeeded()
            let config = store.loadConfig()
            do {
                if lockScreenOnly {
                    try await lockScreenPlatform.installLockScreenOnly(
                        videoURL: videoURL,
                        playbackSpeed: config.playback_speed,
                        scaleMode: WallpaperScaleMode(
                            rawValue: config.scale_mode ?? ""
                        ) ?? .fill
                    )
                } else {
                    try await waitForDesktopSurface()
                    try await lockScreenPlatform.installForDesktopAgent(
                        videoURL: videoURL,
                        playbackSpeed: config.playback_speed,
                        scaleMode: WallpaperScaleMode(
                            rawValue: config.scale_mode ?? ""
                        ) ?? .fill
                    )
                }
            } catch let error as AerialLockScreenInstallerError
                where error.allowsLegacyLockScreenFallback
                    && lockScreenPlatform is WallpaperPlatformAdapter {
                // The native route needs an Aerial slot this Mac does not
                // have. The bundled screen saver still carries the Lock
                // Screen, so switch to it instead of failing the wallpaper.
                lockScreenLifecycleLogger.notice(
                    "Native Lock Screen route unavailable, using the screen saver: \(error.localizedDescription, privacy: .public)"
                )
                markNativeLockScreenBridgeUnavailable(
                    reason: NativeLockScreenBridgeAvailability
                        .retryableFallbackPrefix + error.localizedDescription
                )
                try await lockScreenPlatform.installLegacyLockScreenFallback(
                    videoURL: videoURL,
                    restoringLockScreenOnlyVideoURL: lockScreenOnly
                        ? videoURL
                        : nil
                )
            }
        }
    }

    private var shouldUseLegacyNativeFallback: Bool {
        guard lockScreenPlatform is WallpaperPlatformAdapter else {
            return false
        }
        if !nativeBridgeCapabilities.isAvailable {
            return true
        }
        lifecycleLock.lock()
        let hasRuntimeFailure = nativeBridgeRuntimeFailureReason != nil
        lifecycleLock.unlock()
        return hasRuntimeFailure
    }

    private func requireNativeBridgeIfNeeded() throws {
        guard nativeBridgeIsUsable else {
            throw NativeWallpaperControllerError.unavailable(
                nativeBridgeCapabilities.message
            )
        }
    }

    private var nativeBridgeIsUsable: Bool {
        guard nativeBridgeRequired else { return true }
        lifecycleLock.lock()
        let hasRuntimeFailure = nativeBridgeRuntimeFailureReason != nil
        lifecycleLock.unlock()
        return nativeBridgeCapabilities.isAvailable && !hasRuntimeFailure
    }
}

@MainActor
final class AppViewModel: ObservableObject {
    enum ScaleControlTarget: Equatable {
        case terminal(installed: Bool)
        case video(installed: Bool)
        case unsupported
    }

    weak var terminalScaleModel: TerminalWallpaperViewModel?
    private var terminalScaleSubscriptions = Set<AnyCancellable>()
    @Published private var appliedVideoScaleMode: WallpaperScaleMode = .fill
    @Published private var requestedVideoScaleMode: WallpaperScaleMode?
    let wallpaperEngine: WallpaperEngineViewModel
    var terminalStartAction: (() -> Void)?
    var terminalRemoveAction: (() -> Void)?
    var terminalCanStart: (() -> Bool)?
    var terminalIsActive: (() -> Bool)?
    let catalogViewModel: CatalogViewModel
    let previewViewModel: PreviewViewModel
    let lifecycleViewModel: LifecycleViewModel
    let previewSelectionStore: WallpaperPreviewSelectionStore?

    @Published var autostartEnabled: Bool = false
    @Published private(set) var wallpaperVolume: Double = 0
    private var volumeUpdateTask: Task<Void, Never>?
    private var volumeUpdateGeneration: UInt = 0
    private var isEditingVolume = false
    @Published var blendInterpolationEnabled: Bool = false
    @Published private(set) var isPreparingBlendInterpolation = false
    private var blendInterpolationTask: Task<Void, Never>?
    @Published var pauseOnFullscreenEnabled: Bool = true
    @Published var showOnLockScreenEnabled: Bool = true
    @Published private(set) var isUpdatingLockScreenPlayback = false
    private var pendingLockScreenPlayback: Bool?
    private var lockScreenPlaybackTask: Task<Void, Never>?
    @Published var isSettingsOpen: Bool = false
    @Published private(set) var wallpaperEffects = WallpaperEffectsSettings()
    @Published var isMonitoringOpen: Bool = false
    @Published var isTerminalWallpaperOpen: Bool = false
    @Published var monitoringSnapshot: WallpaperMonitoringSnapshot?
    @Published var monitoringErrorMessage: String?
    @Published var isMonitoringRefreshing: Bool = false
    @Published var optimizationEnabled: Bool = true
    @Published var optimizationAllowAV1Passthrough: Bool = true
    @Published var optimizationTranscodeH264ToHEVC: Bool = true
    @Published var optimizationForceSoftwareAV1Encode: Bool = false
    @Published private(set) var optimizationHardwareAV1DecodeAvailable: Bool = false
    @Published var optimizationProfile: OptimizationProfile = .balanced
    @Published var optimizationInProgress: Bool = false
    @Published var optimizationProgress: Double = 0.0
    @Published var optimizationLabel: String?
    @Published var isBusy: Bool = false
    @Published var statusMessage: String?
    @Published var alertMessage: String?
    @Published var successBannerMessage: String?
    @Published private(set) var controllerAvailable: Bool = false
    @Published private(set) var lockScreenCapabilities: PlatformCapabilities = .legacyMacOS
    /// The interface appearance for the backdrop the preview shows. It has
    /// one source of truth, `PreviewViewModel.backdropAppearance`, which
    /// changes only together with what the preview displays.
    var adaptiveGlassAppearance: AdaptiveGlassAppearance {
        previewViewModel.backdropAppearance
    }

    var appliedVideoURL: URL? {
        get { previewViewModel.appliedVideoURL }
        set { previewViewModel.appliedVideoURL = newValue }
    }

    var pendingPreviewVideoURL: URL? {
        get { previewViewModel.pendingVideoURL }
        set { previewViewModel.pendingVideoURL = newValue }
    }

    var playbackSpeed: Double {
        get { previewViewModel.playbackSpeed }
        set { previewViewModel.playbackSpeed = newValue }
    }

    var previewPlayer: AVPlayer? {
        get { previewViewModel.player }
        set { previewViewModel.player = newValue }
    }

    var isPreviewReadyForDisplay: Bool {
        previewViewModel.isPlayerReadyForDisplay
    }

    var previewPosterURL: URL? {
        previewViewModel.posterURL
    }

    var previewPosterRefererURL: URL? {
        previewViewModel.posterRefererURL
    }

    var previewPosterImage: NSImage? {
        previewViewModel.posterImage
    }

    var previewPosterTitle: String {
        previewViewModel.posterTitle
    }

    var scaleMode: WallpaperScaleMode {
        get { previewViewModel.scaleMode }
        set { previewViewModel.scaleMode = newValue }
    }

    var isRunning: Bool {
        get { lifecycleViewModel.isRunning }
        set { lifecycleViewModel.isRunning = newValue }
    }

    var isPlaybackActive: Bool {
        get { lifecycleViewModel.isPlaybackActive }
        set { lifecycleViewModel.isPlaybackActive = newValue }
    }

    var isPlaybackPaused: Bool {
        get { lifecycleViewModel.isPlaybackPaused }
        set { lifecycleViewModel.isPlaybackPaused = newValue }
    }

    var isLockScreenOnlyActive: Bool {
        get { lifecycleViewModel.isLockScreenOnlyActive }
        set { lifecycleViewModel.isLockScreenOnlyActive = newValue }
    }

    var isLockScreenPreviewActive: Bool {
        get { lifecycleViewModel.isLockScreenPreviewActive }
        set { lifecycleViewModel.isLockScreenPreviewActive = newValue }
    }

    var lifecycleState: WallpaperLifecycleState {
        get { lifecycleViewModel.state }
        set { lifecycleViewModel.state = newValue }
    }

    var isLifecycleBusy: Bool {
        get { lifecycleViewModel.isBusy }
        set { lifecycleViewModel.isBusy = newValue }
    }

    var isCatalogOpen: Bool {
        get { catalogViewModel.isCatalogOpen }
        set { catalogViewModel.isCatalogOpen = newValue }
    }

    var isDownloadedWallpapersOpen: Bool {
        get { catalogViewModel.isDownloadedWallpapersOpen }
        set { catalogViewModel.isDownloadedWallpapersOpen = newValue }
    }

    var selectedCatalogWallpaper: CatalogWallpaper? {
        get { catalogViewModel.selectedWallpaper }
        set { catalogViewModel.selectedWallpaper = newValue }
    }

    var catalogScrollTargetID: String? {
        get { catalogViewModel.scrollTargetID }
        set { catalogViewModel.scrollTargetID = newValue }
    }

    var catalogSearchText: String {
        get { catalogViewModel.searchText }
        set {
            catalogViewModel.searchText = newValue
            scheduleCatalogSearch(for: newValue)
        }
    }

    var selectedCatalogGroup: CatalogWallpaperGroup? {
        get { catalogViewModel.selectedGroup }
        set { catalogViewModel.selectedGroup = newValue }
    }

    var catalogDownloadID: String? {
        get { catalogViewModel.downloadID }
        set { catalogViewModel.downloadID = newValue }
    }

    var catalogWallpapers: [CatalogWallpaper] {
        get { catalogViewModel.wallpapers }
        set { catalogViewModel.setWallpapersDirectly(newValue) }
    }

    private var catalogSearchResults: [CatalogWallpaper] {
        get { catalogViewModel.searchResults }
        set { catalogViewModel.setSearchResultsDirectly(newValue) }
    }

    var catalogIsRefreshing: Bool {
        get { catalogViewModel.isRefreshing }
        set { catalogViewModel.isRefreshing = newValue }
    }

    var catalogIsLoadingMore: Bool {
        get { catalogViewModel.isLoadingMore }
        set { catalogViewModel.isLoadingMore = newValue }
    }

    var catalogIsSearching: Bool {
        get { catalogViewModel.isSearching }
        set { catalogViewModel.isSearching = newValue }
    }

    var catalogHasMoreWallpapers: Bool {
        get { catalogViewModel.hasMoreWallpapers }
        set { catalogViewModel.hasMoreWallpapers = newValue }
    }

    var downloadedCatalogWallpapers: [DownloadedCatalogWallpaper] {
        get { catalogViewModel.downloadedWallpapers }
        set { catalogViewModel.downloadedWallpapers = newValue }
    }

    var controller: WallpaperControlling?
    /// How long a placement waits for a video on the Lock Screen alone to
    /// be ready to show at the next lock.
    var lockScreenOnlyReadyTimeout: TimeInterval = 20
    /// While an arrangement changes, only its own message says when it is
    /// done: a step that finished is not the whole change.
    var arrangementInProgress = false
    private let catalogRepository: CatalogRepository
    private let catalogDownloadService: CatalogDownloadService
    let catalogPreviewPipeline: CatalogPreviewPipeline
    let catalogAudioMetadata: CatalogAudioMetadata
    private var featureViewModelCancellables = Set<AnyCancellable>()
    private let optimizer: VideoOptimizer
    private let optimizationStore: VideoOptimizationStore
    private var previewEndObserver: ObserverToken?
    private var previewStalledObserver: ObserverToken?
    private var previewItemStatusObservation: NSKeyValueObservation?
    private var didAttemptAutostartOnLaunch = false
    private var healthMonitorTask: Task<Void, Never>?
    private var isHealthCheckInProgress = false
    private var lockScreenProviderUnavailableObserver: ObserverToken?
    private var pendingLockScreenProviderFallback = false
    private var pendingLockScreenProviderFallbackReason: String?
    private var lockScreenProviderFallbackRetryTask: Task<Void, Never>?
    private var bridgeFailureCount = 0
    private var backgroundFailureCount = 0
    private var daemonSuspiciousPolls = 0
    private var lowPowerAutoPauseActive = false
    private var fullscreenAutoPauseActive = false
    private var monitoringTask: Task<Void, Never>?
    private let terminalMonitoringSnapshot: @Sendable () -> WallpaperMonitoringSnapshot?
    private var terminationObserver: ObserverToken?
    private var isShuttingDown = false
    private var catalogRefreshTask: Task<Void, Never>?
    private var catalogLoadMoreTask: Task<Void, Never>?
    private var catalogSearchTask: Task<Void, Never>?
    private var catalogSearchProgressTask: Task<Void, Never>?
    private var catalogSearchGeneration = 0
    private var pendingCatalogSearchResults: [CatalogWallpaper] = []
    private var lastCatalogPaginationTriggerID: String?
    private var catalogDownloadTask: Task<Void, Never>?
    private var catalogDownloadGeneration = UUID()
    private var catalogPreviewViewportTask: Task<Void, Never>?
    private var visibleCatalogPreviewIDs = Set<String>()
    private var previousCatalogPreviewCenterIndex: Int?
    private var localWallpaperImportTask: Task<Void, Never>?
    private var localWallpaperImportGeneration = 0
    private var lastCatalogRefreshAt: Date?
    private var successBannerTask: Task<Void, Never>?
    private let controllerFactory: @Sendable () throws -> WallpaperControlling
    private var controllerBootstrapTask: Task<Void, Never>?
    private var cacheClearTask: Task<Void, Never>?
    /// The runtime prepares in the background at launch. Controls stay
    /// usable meanwhile; an action started early waits for it.
    @Published private(set) var isControllerBootstrapInProgress = false
    /// Set only when the runtime could not start; the panel then explains why.
    @Published private(set) var controllerBootstrapFailure: String?
    private var unexpectedStopPolls = 0
    private var isReconcilingLockScreenAtLaunch = false
    let previewRenderingActivity = PreviewRenderingActivity()
    private var previewRenderingSuspended: Bool { previewRenderingActivity.isSuspended }
    private var previewWindowVisible = true
    private var glassAnalysisTask: Task<Void, Never>?
    private var glassRevealDeadlineTask: Task<Void, Never>?
    /// A decoded video waits this long for its measurement before it is shown
    /// anyway (with the current appearance held until the measurement lands).
    nonisolated static let adaptiveGlassRevealDeadline: Duration = .milliseconds(1_500)
    private var cacheGeneration = 0
    private var previewPreparationTask: Task<Void, Never>?
    private var previewPreparationGeneration = 0
    private var lockScreenPreparationTask: Task<Void, Never>?
    private var lockScreenPreparationGeneration = 0
    private var lockScreenPreparationKey: String?
    private var scaleModeUpdateTask: Task<Void, Never>?
    private var scaleModeUpdateGeneration: UInt = 0
    private let expectedStatusContractVersion = 3
    private let bridgeFailureThreshold = 3
    private let daemonSuspiciousThreshold = 2
    private static let defaultAppSupportDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/AuraFlow", isDirectory: true)

    private static func defaultAppSupportDirectoryForCurrentProcess() -> URL {
        let isTestProcess = CommandLine.arguments.contains { $0.contains(".xctest") }
            || Bundle.allBundles.contains { $0.bundleURL.pathExtension == "xctest" }
            || NSClassFromString("XCTestCase") != nil
        guard isTestProcess else {
            return defaultAppSupportDirectoryURL
        }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("AuraFlow-AppViewModelTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private let appSupportDirectoryURL: URL
    /// The source of each converted playback copy, for wallpaper names.
    private(set) lazy var preparedVideoSources = PreparedVideoSources(
        fileURL: appSupportDirectoryURL.appendingPathComponent("prepared_video_sources.json"))

    var isControllerAvailable: Bool {
        controllerAvailable || isControllerBootstrapInProgress
    }

    /// Waits for the launch-time runtime preparation, if it is still running.
    func awaitController() async -> WallpaperControlling? {
        if let controller { return controller }
        if let task = controllerBootstrapTask { await task.value }
        return controller
    }

    var selectedVideoName: String {
        selectedVideoURL?.lastPathComponent ?? "Not selected"
    }

    var currentVideoURL: URL? {
        selectedVideoURL
    }

    var appSupportDirectoryURLForTesting: URL {
        appSupportDirectoryURL
    }

    private var isPlaybackRunningForControls: Bool {
        isRunning && !isPlaybackPaused
    }

    private var isLockScreenOnlyModeActiveForControls: Bool {
        isLockScreenOnlyActive
            || lifecycleViewModel.activeIntentName == "lock"
            || lifecycleViewModel.pendingIntentName == "lock"
    }

    /// Stop pauses playback without releasing the installed wallpaper session.
    /// Start and Lock must remain unavailable until Remove clears that session.
    var hasInstalledWallpaperSessionForControls: Bool {
        isRunning || isPlaybackPaused || isLockScreenOnlyActive
    }

    var isStartButtonHighlighted: Bool {
        canStart
    }

    var isStopButtonHighlighted: Bool {
        appliedVideoURL != nil && isPlaybackPaused
    }

    var isPlaybackPausedForControls: Bool {
        // The Desktop's runtime speaks for both places.
        let terminalSpeaks = terminalIsActive?() == true
            && (!hasInstalledWallpaperSessionForControls || !terminalPlaysOnLockScreenOnly)
        return terminalSpeaks ? terminalScaleModel?.status.paused == true : isPlaybackPaused
    }

    var playbackButtonTitle: String {
        isPlaybackPausedForControls ? "Play" : "Stop"
    }

    var playbackButtonSystemImage: String {
        isPlaybackPausedForControls ? "play.fill" : "stop.circle"
    }

    var activeWallpaperURLForControls: URL? {
        if isLockScreenOnlyModeActiveForControls {
            return lockScreenOnlyVideoURL ?? selectedVideoURL ?? appliedVideoURL
        }
        return appliedVideoURL ?? selectedVideoURL
    }

    var isStaticWallpaperForControls: Bool {
        activeWallpaperURLForControls.map {
            WallpaperMediaKind.forURL($0).isStaticImage
        } ?? false
    }

    var canStart: Bool {
        guard terminalIsActive?() != true else { return false }
        if previewSelectionStore?.kind == .web { return wallpaperEngine.canStart && !isBusy && !isLifecycleBusy }
        if previewSelectionStore?.kind == .terminal {
            return terminalCanStart?() == true && !hasInstalledWallpaperSessionForControls && !wallpaperEngine.runtimeActive && !wallpaperEngine.isBusy
        }
        return !wallpaperEngine.runtimeActive && !wallpaperEngine.isBusy && terminalIsActive?() != true && isControllerAvailable
            && !isBusy
            && !isLifecycleBusy
            && !lifecycleViewModel.hasActiveOrPendingLifecycleOperation
            && selectedVideoURL != nil
            // Desktop + Lock Screen: a first install, a different wallpaper
            // replacing the installed one, or moving a Lock Screen-only
            // wallpaper back onto the Desktop. Never a resume in disguise.
            && (!hasInstalledWallpaperSessionForControls && !isLockScreenOnlyModeActiveForControls
                || hasInstalledVideoSessionForControls
                    && (isLockScreenOnlyActive && !isPlaybackPaused || isPreviewingVideoReplacement
                        || separateLockScreenVideoURL != nil && !isPlaybackPaused))
    }

    /// The Lock Screen's own video while the Desktop plays another one;
    /// nil when one wallpaper plays on both (or only on the Lock Screen).
    @Published private(set) var separateLockScreenVideoURL: URL?
    /// What plays in Lock Screen-only mode, as the runtime reports it.
    @Published private(set) var lockScreenOnlyVideoURL: URL?

    /// A video session that the native controller owns. Terminal and
    /// Wallpaper Engine sessions have their own runtimes and are replaced
    /// only through Remove.
    var hasInstalledVideoSessionForControls: Bool {
        hasInstalledWallpaperSessionForControls
            && terminalIsActive?() != true
            && !wallpaperEngine.runtimeActive
    }

    /// The preview shows a different video from the installed video, which
    /// the native controller replaces in place.
    private var isPreviewingVideoReplacement: Bool {
        guard (previewSelectionStore?.kind ?? .video) == .video,
              hasInstalledVideoSessionForControls,
              let pending = pendingPreviewVideoURL?.standardizedFileURL
        else { return false }
        // In Lock Screen-only mode the Desktop's video is not what plays.
        if isLockScreenOnlyActive, let lockScreenOnlyVideoURL {
            return pending != lockScreenOnlyVideoURL
        }
        // The Lock Screen's own video already plays there.
        return pending != appliedVideoURL?.standardizedFileURL
            && pending != separateLockScreenVideoURL
    }

    var canApplyLockScreenOnly: Bool {
        if previewSelectionStore?.kind == .terminal {
            return terminalScaleModel != nil && terminalCanStart?() == true
                && (terminalIsActive?() != true || movesPlayingTerminalToLockScreen)
                && !hasInstalledWallpaperSessionForControls && !isBusy && !isLifecycleBusy
                && !lifecycleViewModel.hasActiveOrPendingLifecycleOperation
                && !wallpaperEngine.runtimeActive && !wallpaperEngine.isBusy
        }
        return previewSelectionStore?.kind == .video && !wallpaperEngine.runtimeActive && terminalIsActive?() != true && isControllerAvailable
            && !isBusy
            && !isLifecycleBusy
            && !lifecycleViewModel.hasActiveOrPendingLifecycleOperation
            && lockScreenCapabilities.supportsLockScreenOnly
            && selectedVideoURL != nil
            && (!hasInstalledWallpaperSessionForControls && !isLockScreenOnlyModeActiveForControls
                || hasInstalledVideoSessionForControls
                    && (!isLockScreenOnlyActive && !isPlaybackPaused || isPreviewingVideoReplacement))
    }

    /// The terminal animation in the preview plays alone on the Desktop and
    /// the Lock Screen: Lock Screen Only moves it there and gives the Desktop
    /// back to the user's own wallpaper.
    private var movesPlayingTerminalToLockScreen: Bool {
        terminalIsActive?() == true && desktopWallpaperKind == .terminal && lockScreenOnlyKind == nil
            && !isPreviewingReplacementThroughRemove && terminalScaleModel?.status.running == true
    }

    /// One wallpaper plays only on the Lock Screen and the Desktop shows the
    /// user's own wallpaper: it can go back on the Desktop as well.
    var showsReturnToDesktop: Bool {
        guard desktopWallpaperKind == nil, let kind = lockScreenOnlyKind else { return false }
        return kind == .terminal || lockScreenOnlyVideoURL != nil
    }

    var canReturnLockScreenWallpaperToDesktop: Bool {
        guard showsReturnToDesktop, !isReplacingWallpaper, isIdleForReplacement else { return false }
        if lockScreenOnlyKind == .terminal { return terminalScaleModel?.status.running == true }
        return isControllerAvailable
    }

    /// Plays the Lock Screen wallpaper on the Desktop too. The preview, even
    /// of another wallpaper, stays as it is.
    func returnLockScreenWallpaperToDesktop() {
        guard canReturnLockScreenWallpaperToDesktop else { return }
        if lockScreenOnlyKind == .terminal {
            terminalScaleModel?.movePlaying(toLockScreenOnly: false) { [weak self] succeeded in
                guard succeeded else { return }
                self?.showSuccessBanner("Terminal Wallpaper plays on the Desktop and the Lock Screen again.")
            }
            return
        }
        guard let url = lockScreenOnlyVideoURL else { return }
        lifecycleViewModel.start(selectedVideoURL: url, hasPendingPreview: true)
    }

    // MARK: Main panel

    /// Remove asks first wherever it starts: the More button or the menu bar.
    @Published var isRemoveConfirmationPresented = false

    func requestRemoveWallpaper() {
        guard canClearWallpaper else { return }
        isRemoveConfirmationPresented = true
    }

    func confirmRemoveWallpaper() {
        isRemoveConfirmationPresented = false
        clearWallpaper()
    }

    /// Which runtime plays a wallpaper now, if any.
    var installedWallpaperKind: WallpaperPreviewKind? {
        desktopWallpaperKind ?? lockScreenOnlyKind
    }

    private var terminalPlaysOnLockScreenOnly: Bool {
        terminalScaleModel?.status.config.behavior.lockScreenOnly == true
    }

    /// Another terminal animation plays on the Lock Screen beside the
    /// Desktop's; the same helper runs both.
    private var terminalLockScreenProgram: TerminalLockScreenProgram? {
        guard let config = terminalScaleModel?.status.config, !config.behavior.lockScreenOnly else { return nil }
        return config.lockScreenProgram
    }

    /// The terminal animation in the preview differs from the one on the Desktop.
    private var previewDiffersFromDesktopTerminal: Bool {
        guard let running = terminalScaleModel?.status.config.command,
              let previewed = previewSelectionStore?.terminalConfiguration?.command else { return false }
        return running.executable != previewed.executable || running.arguments != previewed.arguments
    }

    /// The runtime that plays on the Desktop, if any.
    var desktopWallpaperKind: WallpaperPreviewKind? {
        if wallpaperEngine.runtimeActive { return .web }
        if terminalIsActive?() == true, !terminalPlaysOnLockScreenOnly { return .terminal }
        if hasInstalledWallpaperSessionForControls, !isLockScreenOnlyActive { return .video }
        return nil
    }

    /// A runtime that plays only on the Lock Screen, alone or beside another
    /// runtime's Desktop wallpaper. A video beside a Desktop video is the
    /// same runtime; see `separateLockScreenVideoURL`.
    var lockScreenOnlyKind: WallpaperPreviewKind? {
        if terminalIsActive?() == true, terminalPlaysOnLockScreenOnly || terminalLockScreenProgram != nil { return .terminal }
        if isLockScreenOnlyActive { return .video }
        return nil
    }

    /// Two runtimes play at once: one on the Desktop, another on the Lock Screen.
    var playsTwoRuntimes: Bool {
        desktopWallpaperKind != nil && lockScreenOnlyKind != nil
    }

    private var previewKind: WallpaperPreviewKind { previewSelectionStore?.kind ?? .video }

    /// The preview already plays on the Lock Screen.
    private var previewPlaysOnLockScreen: Bool {
        switch previewKind {
        case .video:
            guard let url = selectedVideoURL?.standardizedFileURL else { return false }
            return url == lockScreenOnlyVideoURL || url == separateLockScreenVideoURL
        case .terminal:
            guard lockScreenOnlyKind == .terminal,
                  let running = terminalScaleModel?.status.config.lockScreenCommand,
                  let previewed = previewSelectionStore?.terminalConfiguration?.command else { return false }
            return running.executable == previewed.executable && running.arguments == previewed.arguments
        case .web:
            return false
        }
    }

    /// Lock Screen Only puts the preview on the Lock Screen while another
    /// runtime keeps the Desktop. A video beside a Desktop video is handled
    /// by the video runtime itself.
    var placesPreviewBesideDesktop: Bool {
        guard let desktop = desktopWallpaperKind, previewSupportsLockScreenOnly(),
              !previewPlaysOnLockScreen else { return false }
        switch previewKind {
        case .video: return desktop != .video && selectedVideoURL != nil
        case .terminal:
            // Beside a Desktop animation the same helper runs a second one.
            return (desktop != .terminal || previewDiffersFromDesktopTerminal) && terminalScaleModel != nil
                && previewSelectionStore?.terminalConfiguration != nil
        case .web: return false
        }
    }

    /// Two terminal animations play and the Desktop's is in the preview:
    /// Desktop + Lock Screen puts it back on the Lock Screen without a restart.
    private var returnsDesktopTerminalToLockScreen: Bool {
        desktopWallpaperKind == .terminal && terminalLockScreenProgram != nil
            && previewKind == .terminal && !previewDiffersFromDesktopTerminal
    }

    private var canPlaceBesideDesktop: Bool {
        placesPreviewBesideDesktop && !isReplacingWallpaper && isIdleForReplacement && isControllerAvailable
    }

    /// Frees the Lock Screen of another runtime if needed, then starts the
    /// preview there; the Desktop wallpaper keeps playing.
    func placeOnLockScreenBesideDesktop() {
        guard canPlaceBesideDesktop, let desktop = desktopWallpaperKind else { return }
        let target = previewKind
        isReplacingWallpaper = true
        replacementTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.replacementTask = nil }
            @MainActor func waitUntilIdle(_ condition: @MainActor () -> Bool) async -> Bool {
                await Task.yield()
                for _ in 0..<600 {
                    if condition(), self.isIdleForReplacement { return true }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                return false
            }
            // Another runtime on the Lock Screen leaves it first. A second
            // terminal animation beside the Desktop's is replaced in place.
            let replacesInPlace = desktop == .terminal && target == .terminal
            if let lock = self.lockScreenOnlyKind, !replacesInPlace, lock != target || lock == .terminal {
                if lock == .terminal { self.terminalRemoveAction?() } else { self.lifecycleViewModel.clearWallpaper() }
                guard await waitUntilIdle({ self.lockScreenOnlyKind == nil }) else {
                    self.isReplacingWallpaper = false
                    self.alertMessage = "Could not switch the Lock Screen wallpaper: the one playing there did not stop. Choose Remove Wallpaper… under ⋯, then try again."
                    return
                }
            }
            guard self.previewKind == target else { self.isReplacingWallpaper = false; return }
            switch target {
            case .video:
                self.isReplacingWallpaper = false
                self.lifecycleViewModel.applyLockScreenOnly(selectedVideoURL: self.selectedVideoURL, replacing: true,
                    placement: desktop == .video ? .besideDesktop : .alone)
            case .terminal where desktop == .terminal:
                self.isReplacingWallpaper = false
                if self.lockScreenOnlyKind == .video { self.lifecycleViewModel.clearWallpaper() }
                guard await waitUntilIdle({ self.lockScreenOnlyKind != .video }) else {
                    self.alertMessage = "Could not switch the Lock Screen wallpaper: the video playing there did not stop. Choose Remove Wallpaper… under ⋯, then try again."
                    return
                }
                let desktopTitle = TerminalPreviewAppearanceModel.title(for: self.terminalScaleModel?.status.config.command)
                    ?? "the Desktop animation"
                self.terminalScaleModel?.startLockScreenProgram { [weak self] succeeded in
                    guard let self else { return }
                    if succeeded {
                        self.showOnLockScreenEnabled = true
                        self.showSuccessBanner("Terminal Wallpaper plays on the Lock Screen; the Desktop keeps “\(desktopTitle)”.")
                    } else {
                        self.alertMessage = self.terminalScaleModel?.errorMessage
                    }
                }
            case .terminal:
                if desktop == .video, let controller = self.controller {
                    do {
                        let status = try await Task.detached(priority: .userInitiated) {
                            try await controller.releaseLockScreenToTerminal()
                        }.value
                        self.apply(status: status)
                    } catch {
                        self.isReplacingWallpaper = false
                        self.alertMessage = "The Desktop video could not leave the Lock Screen: \(UserFacingErrorMessage.describe(error))"
                        return
                    }
                }
                self.isReplacingWallpaper = false
                self.terminalScaleModel?.startLockScreenOnly { [weak self] succeeded in
                    guard let self else { return }
                    if succeeded {
                        self.showOnLockScreenEnabled = true
                        self.showSuccessBanner("Terminal Wallpaper plays on the Lock Screen; the Desktop keeps its wallpaper.")
                    } else {
                        self.alertMessage = self.terminalScaleModel?.errorMessage
                        if desktop == .video { self.reclaimLockScreenForDesktopVideo() }
                    }
                }
            case .web:
                self.isReplacingWallpaper = false
            }
        }
    }

    /// A Desktop video takes the Lock Screen back after a terminal animation
    /// left it.
    func reclaimLockScreenForDesktopVideo() {
        guard let controller, desktopWallpaperKind == .video else { return }
        Task { @MainActor [weak self] in
            do {
                let status = try await Task.detached(priority: .userInitiated) {
                    try await controller.reclaimLockScreen()
                }.value
                self?.apply(status: status)
            } catch {
                self?.statusMessage = "The Desktop video did not take the Lock Screen back: \(UserFacingErrorMessage.describe(error)). Turn Play on Lock Screen off and on in Settings."
            }
        }
    }

    /// The preview shows a wallpaper that the playing one's runtime cannot
    /// take over in place: another kind (video, terminal, Web), or another
    /// terminal program or Web project. Apply removes the playing wallpaper,
    /// then starts the preview.
    var isPreviewingReplacementThroughRemove: Bool {
        guard let installed = installedWallpaperKind, !previewPlaysOnLockScreen else { return false }
        switch previewSelectionStore?.kind ?? .video {
        case .video:
            return installed != .video && selectedVideoURL != nil
        case .terminal:
            guard terminalCanStart?() == true else { return false }
            if installed != .terminal { return true }
            guard let running = terminalScaleModel?.status.config.command,
                  let previewed = previewSelectionStore?.terminalConfiguration?.command else { return false }
            // Compare what runs, not bookkeeping such as the catalog ID.
            return running.executable != previewed.executable || running.arguments != previewed.arguments
        case .web:
            guard let project = wallpaperEngine.selectedProject else { return false }
            if installed != .web { return true }
            return wallpaperEngine.runningProject.map { $0.id != project.id } ?? false
        }
    }

    /// The preview shows another wallpaper than the playing one, so the main
    /// action is Apply instead of Pause.
    var isPreviewingReplacement: Bool {
        isPreviewingVideoReplacement || isPreviewingReplacementThroughRemove
    }

    /// True from Apply until the replacement wallpaper has been asked to start.
    @Published var isReplacingWallpaper = false
    var replacementTask: Task<Void, Never>?

    var isIdleForReplacement: Bool {
        !isBusy && !isLifecycleBusy && !lifecycleViewModel.hasActiveOrPendingLifecycleOperation
            && !wallpaperEngine.isBusy && terminalScaleModel?.isBusy != true
    }

    private var canReplaceThroughRemove: Bool {
        isPreviewingReplacementThroughRemove && !isReplacingWallpaper && canClearWallpaper && isIdleForReplacement
    }

    private func previewSupportsLockScreenOnly() -> Bool {
        lockScreenCapabilities.supportsLockScreenOnly
            && (previewSelectionStore?.kind ?? .video) != .web
    }

    /// Removes the playing wallpaper, waits until its runtime has stopped,
    /// then starts the preview where the user asked for it.
    func replaceThroughRemove(lockScreenOnly: Bool) {
        guard canReplaceThroughRemove else { return }
        removeEverythingThenStartPreview(lockScreenOnly: lockScreenOnly)
    }

    /// Desktop + Lock Screen while two runtimes play: the preview replaces
    /// both and plays on both places.
    func replaceAllRuntimesWithPreview() {
        guard playsTwoRuntimes, !isReplacingWallpaper, canClearWallpaper, isIdleForReplacement else { return }
        removeEverythingThenStartPreview(lockScreenOnly: false)
    }

    private func removeEverythingThenStartPreview(lockScreenOnly: Bool) {
        let target = previewSelectionStore?.kind ?? .video
        isReplacingWallpaper = true
        clearWallpaper()
        replacementTask = Task { @MainActor [weak self] in
            // Let the removal claim its busy state before it is observed.
            await Task.yield()
            var waited = 0
            while let self, !self.isIdleForReplacement, waited < 600 {
                try? await Task.sleep(nanoseconds: 50_000_000)
                waited += 1
            }
            guard let self else { return }
            self.replacementTask = nil
            guard self.installedWallpaperKind == nil, self.isIdleForReplacement else {
                self.isReplacingWallpaper = false
                if self.alertMessage == nil {
                    self.alertMessage = "Could not switch wallpapers: the playing wallpaper did not stop. Choose Remove Wallpaper… under ⋯, then set the wallpaper again."
                }
                return
            }
            self.isReplacingWallpaper = false
            // The user may have picked something else meanwhile; then the
            // removal stands and the new preview waits for Set Wallpaper.
            guard (self.previewSelectionStore?.kind ?? .video) == target else { return }
            if lockScreenOnly, self.canApplyLockScreenOnly {
                self.applyLockScreenOnly()
            } else {
                self.start()
            }
        }
    }

    var mainPrimaryAction: MainPanelPrimaryAction {
        if isReplacingWallpaper || isPreviewingReplacement { return .apply }
        if installedWallpaperKind != nil {
            return isPlaybackPausedForControls ? .resume : .pause
        }
        return .setWallpaper
    }

    var canPerformMainPrimaryAction: Bool {
        switch mainPrimaryAction {
        case .apply:
            if isPreviewingReplacementThroughRemove || isReplacingWallpaper { return canReplaceThroughRemove }
            return canStart
        case .pause, .resume: return canTogglePlayback
        case .setWallpaper: return canStart
        }
    }

    func performMainPrimaryAction() {
        guard canPerformMainPrimaryAction else { return }
        switch mainPrimaryAction {
        case .apply:
            // Apply sets the wallpaper: Desktop and Lock Screen. Lock Screen
            // Only is the separate button, also while one plays only there;
            // otherwise Apply would leave the Desktop unchanged every time.
            if isPreviewingReplacementThroughRemove {
                replaceThroughRemove(lockScreenOnly: false)
            } else {
                start()
            }
        case .pause, .resume: togglePlayback()
        case .setWallpaper: start()
        }
    }

    /// The other place the wallpaper can play: Lock Screen only, or back on
    /// the Desktop with the Lock Screen.
    var mainSecondaryDestination: MainPanelDestination {
        if playsTwoRuntimes {
            // Another wallpaper can go to the Lock Screen beside the Desktop's;
            // otherwise the way back is one wallpaper on both.
            return isPreviewingReplacement || placesPreviewBesideDesktop ? .lockScreenOnly : .desktopAndLockScreen
        }
        // Lock Screen only: this button stays Lock Screen Only (another
        // preview can replace the Lock Screen wallpaper); the small Back on
        // the Desktop button puts the playing one on the Desktop too.
        if lockScreenOnlyKind != nil { return .lockScreenOnly }
        // With its own Lock Screen video, the way back is one wallpaper on
        // both; another preview can still go to the Lock Screen only.
        if separateLockScreenVideoURL != nil, !isPreviewingReplacement { return .desktopAndLockScreen }
        return .lockScreenOnly
    }

    var canPerformMainSecondaryAction: Bool {
        if mainSecondaryDestination == .desktopAndLockScreen, returnsDesktopTerminalToLockScreen {
            return !isReplacingWallpaper && isIdleForReplacement && terminalScaleModel?.isBusy != true
        }
        if mainSecondaryDestination == .lockScreenOnly, placesPreviewBesideDesktop {
            return canPlaceBesideDesktop
        }
        if mainSecondaryDestination == .desktopAndLockScreen, playsTwoRuntimes {
            // One wallpaper on both places again: replace both runtimes.
            return !isReplacingWallpaper && canClearWallpaper && isIdleForReplacement
        }
        if isPreviewingReplacementThroughRemove {
            return canReplaceThroughRemove
                && (mainSecondaryDestination == .desktopAndLockScreen || previewSupportsLockScreenOnly())
        }
        return mainSecondaryDestination == .lockScreenOnly ? canApplyLockScreenOnly : canStart
    }

    func performMainSecondaryAction() {
        guard canPerformMainSecondaryAction else { return }
        if mainSecondaryDestination == .desktopAndLockScreen, returnsDesktopTerminalToLockScreen {
            // The Desktop's animation takes the Lock Screen back in place.
            terminalScaleModel?.removeLockScreenProgram { [weak self] succeeded in
                guard succeeded else { return }
                self?.showSuccessBanner("Terminal Wallpaper plays on the Desktop and the Lock Screen again.")
            }
            return
        }
        if mainSecondaryDestination == .lockScreenOnly, placesPreviewBesideDesktop {
            placeOnLockScreenBesideDesktop()
            return
        }
        if mainSecondaryDestination == .desktopAndLockScreen, playsTwoRuntimes {
            replaceAllRuntimesWithPreview()
            return
        }
        if isPreviewingReplacementThroughRemove {
            replaceThroughRemove(lockScreenOnly: mainSecondaryDestination == .lockScreenOnly)
            return
        }
        mainSecondaryDestination == .lockScreenOnly ? applyLockScreenOnly() : start()
    }

    /// While another wallpaper is in the preview, Apply takes the main
    /// button's place. The playing wallpaper can still be paused or resumed
    /// from this one; nil when there is nothing to pause (no preview of
    /// another wallpaper, or a Web wallpaper, which has no pause).
    var currentPlaybackAction: MainPanelPrimaryAction? {
        guard isPreviewingReplacement, !isReplacingWallpaper,
              let installed = installedWallpaperKind, installed != .web,
              !isStaticWallpaperForControls || installed == .terminal
        else { return nil }
        return isPlaybackPausedForControls ? .resume : .pause
    }

    var canToggleCurrentPlayback: Bool {
        currentPlaybackAction != nil && canTogglePlayback
    }

    func toggleCurrentPlayback() {
        guard canToggleCurrentPlayback else { return }
        togglePlayback()
    }

    /// The preview shows another wallpaper than the playing one, and the
    /// user can put the playing one back in the preview instead of applying.
    var canKeepCurrentWallpaper: Bool {
        isPreviewingReplacement && !isReplacingWallpaper
    }

    /// Puts the playing wallpaper back in the preview, so the main button
    /// controls it again. Nothing that plays changes.
    func keepCurrentWallpaper() {
        guard canKeepCurrentWallpaper, let installed = installedWallpaperKind else { return }
        switch installed {
        case .video:
            let playing = isLockScreenOnlyActive ? lockScreenOnlyVideoURL : appliedVideoURL
            guard let url = (playing ?? activeWallpaperURLForControls)?.standardizedFileURL else { return }
            previewVideo(url)
        case .terminal:
            guard let config = terminalScaleModel?.status.config else { return }
            previewSelectionStore?.selectTerminal(config)
        case .web:
            wallpaperEngine.previewRunningProject()
        }
        statusMessage = nil
        alertMessage = nil
    }

    /// Shows a video that plays now in the preview, without restarting it.
    func previewVideo(_ url: URL) {
        let url = url.standardizedFileURL
        let title = catalogViewModel.downloadedWallpapers
            .first { $0.localURL.standardizedFileURL == url }?.title
        previewSelectionStore?.selectVideo()
        cancelPreviewPreparation()
        if url == appliedVideoURL?.standardizedFileURL {
            previewViewModel.clearPendingVideo()
        } else {
            // Another video than the Desktop's applied one, such as the Lock Screen's.
            previewViewModel.selectPendingVideo(url)
        }
        previewViewModel.setPoster(url: nil, refererURL: nil,
                                   title: title ?? url.deletingPathExtension().lastPathComponent)
        if previewPlayerURL != url { configurePreview(for: url) }
        savePreviewSeed(for: url)
    }

    /// The name of what the preview shows, whatever its kind.
    private var previewDisplayTitle: String {
        switch previewSelectionStore?.kind ?? .video {
        case .terminal:
            return TerminalPreviewAppearanceModel.title(for: previewSelectionStore?.terminalConfiguration?.command)
                ?? "Terminal wallpaper"
        case .web:
            return wallpaperEngine.selectedProject?.title ?? "Wallpaper Engine"
        case .video:
            return wallpaperDisplayTitle(for: selectedVideoURL)
        }
    }

    var nowPlaying: NowPlayingSummary {
        let replacementNote = isPreviewingReplacement
            ? " · Previewing “\(previewDisplayTitle)”" : ""
        if isReplacingWallpaper {
            return NowPlayingSummary(title: previewDisplayTitle, detail: "Switching wallpapers…", phase: .working)
        }
        if lifecycleViewModel.hasActiveOrPendingLifecycleOperation || isLifecycleBusy {
            let intent = lifecycleViewModel.activeIntentName ?? lifecycleViewModel.pendingIntentName
            let detail: String
            switch intent {
            case "remove": detail = "Removing and restoring your previous wallpaper…"
            case "stop": detail = "Pausing…"
            case "resume": detail = "Resuming…"
            case "lock": detail = "Setting up the Lock Screen…"
            default: detail = "Setting up the Desktop and Lock Screen…"
            }
            let title = intent == "remove" || intent == "stop" || intent == "resume"
                ? wallpaperDisplayTitle(for: activeWallpaperURLForControls) : previewDisplayTitle
            return NowPlayingSummary(title: title, detail: detail, phase: .working)
        }
        if let desktop = desktopWallpaperKind, let lock = lockScreenOnlyKind {
            let terminalTitle = TerminalPreviewAppearanceModel.title(for: terminalScaleModel?.status.config.command)
                ?? "Terminal wallpaper"
            let title: String
            let place: String
            switch desktop {
            case .web: title = wallpaperEngine.runningProject?.title ?? "Wallpaper Engine"; place = "Wallpaper Engine · Desktop"
            case .terminal: title = terminalTitle; place = "Terminal · Desktop"
            case .video: title = wallpaperDisplayTitle(for: appliedVideoURL); place = "Desktop"
            }
            let lockTitle = lock == .terminal
                ? (terminalLockScreenProgram.flatMap { TerminalPreviewAppearanceModel.title(for: $0.command) } ?? terminalTitle)
                : wallpaperDisplayTitle(for: lockScreenOnlyVideoURL)
            let paused = isPlaybackPausedForControls && canTogglePlayback
            return NowPlayingSummary(title: title,
                                     detail: "\(place) · Lock Screen: “\(lockTitle)” · " + (paused ? "Paused" : "Playing") + replacementNote,
                                     phase: paused ? .paused : .playing)
        }
        if wallpaperEngine.runtimeActive {
            return NowPlayingSummary(title: wallpaperEngine.runningProject?.title ?? "Wallpaper Engine",
                                     detail: "Wallpaper Engine · Desktop · Playing" + replacementNote, phase: .playing)
        }
        if terminalIsActive?() == true {
            let paused = terminalScaleModel?.status.paused == true
            let title = TerminalPreviewAppearanceModel.title(for: terminalScaleModel?.status.config.command)
                ?? "Terminal wallpaper"
            let place = terminalScaleModel?.status.config.behavior.lockScreenOnly == true ? "Lock Screen only" : "Desktop"
            return NowPlayingSummary(title: title,
                                     detail: "Terminal · \(place) · " + (paused ? "Paused" : "Playing") + replacementNote,
                                     phase: paused ? .paused : .playing)
        }
        if hasInstalledWallpaperSessionForControls {
            let place = isLockScreenOnlyActive
                ? "Lock Screen only"
                : separateLockScreenVideoURL.map {
                    "Desktop · Lock Screen: “\(wallpaperDisplayTitle(for: $0))”"
                } ?? (showOnLockScreenEnabled && lockScreenCapabilities.supportsLockScreen
                    ? "Desktop + Lock Screen" : "Desktop")
            return NowPlayingSummary(title: wallpaperDisplayTitle(for: activeWallpaperURLForControls),
                                     detail: place + " · " + (isPlaybackPaused ? "Paused" : "Playing") + replacementNote,
                                     phase: isPlaybackPaused ? .paused : .playing)
        }
        if (previewSelectionStore?.kind ?? .video) == .video, selectedVideoURL == nil {
            return NowPlayingSummary(title: "No wallpaper yet",
                                     detail: "Pick one from the catalog, your downloads or your files",
                                     phase: .none)
        }
        return NowPlayingSummary(title: previewDisplayTitle, detail: "Preview · not applied yet", phase: .preview)
    }

    /// The name people know a wallpaper by: its catalog title when it was
    /// downloaded, otherwise the file name.
    func wallpaperDisplayTitle(for url: URL?) -> String {
        guard let url = url.map({ preparedVideoSources.source(for: $0).standardizedFileURL }) else { return "Wallpaper" }
        if let downloaded = catalogViewModel.downloadedWallpapers.first(where: {
            $0.localURL.standardizedFileURL == url
        }), !downloaded.title.isEmpty {
            return downloaded.title
        }
        if url == selectedVideoURL?.standardizedFileURL, !previewPosterTitle.isEmpty {
            return previewPosterTitle
        }
        return url.deletingPathExtension().lastPathComponent
    }

    var canStop: Bool {
        isControllerAvailable
            && (isPlaybackRunningForControls
                || isLockScreenOnlyActive
                || lifecycleViewModel.activeIntentName == "lock"
                || lifecycleViewModel.pendingIntentName == "lock")
    }

    /// One Pause covers every runtime that plays; a Web wallpaper has none.
    var canTogglePlayback: Bool {
        let terminalPlays = terminalIsActive?() == true
        let videoPlays = hasInstalledWallpaperSessionForControls
        if terminalPlays {
            guard terminalScaleModel?.status.running == true, terminalScaleModel?.isBusy == false,
                  !isBusy, !isLifecycleBusy else { return false }
            if !videoPlays { return true }
        }
        guard videoPlays || !wallpaperEngine.runtimeActive else { return false }
        guard isControllerAvailable,
              !isBusy,
              !lifecycleViewModel.hasActiveOrPendingLifecycleOperation,
              !isStaticWallpaperForControls
        else {
            return false
        }

        return isPlaybackPaused || canStop
    }

    var canClearWallpaper: Bool {
        if wallpaperEngine.runtimeActive { return !wallpaperEngine.isBusy && !isLifecycleBusy }
        if terminalIsActive?() == true { return terminalScaleModel?.isBusy != true && !isBusy && !isLifecycleBusy }
        return isControllerAvailable
    }

    var settingsAutostartEnabled: Bool {
        if case .terminal = scaleControlTarget { return terminalScaleModel?.controlsLaunchAtLogin ?? false }
        return autostartEnabled
    }

    // Settings write through the controller at once, so they wait for the
    // runtime rather than drop a change made while it still starts.
    var canToggleAutostart: Bool {
        guard !isBusy, !isLifecycleBusy else { return false }
        switch scaleControlTarget {
        case .terminal: return terminalScaleModel?.isBusy == false
        case .video: return controllerAvailable
        case .unsupported: return false
        }
    }

    var canToggleBlendInterpolation: Bool {
        guard controllerAvailable, !isBusy, !isLifecycleBusy else { return false }
        if case .video = scaleControlTarget { return !isStaticWallpaperForControls }
        return false
    }

    var blendInterpolationHelp: String {
        if case .video = scaleControlTarget, !isStaticWallpaperForControls {
            return "Blends video below 60 fps into 60 fps. Native 60+ fps video stays unchanged. The first use prepares a cached movie; the original stays intact."
        }
        return "Frame blending applies to video wallpapers, not terminal animations, images or web wallpapers."
    }

    var canTogglePauseOnFullscreen: Bool {
        guard !isBusy, !isLifecycleBusy else { return false }
        switch scaleControlTarget {
        case .terminal: return terminalScaleModel?.isBusy == false
        case .video: return controllerAvailable
        case .unsupported: return false
        }
    }

    var settingsPauseOnFullscreenEnabled: Bool {
        if case .terminal = scaleControlTarget { return terminalScaleModel?.controlsPauseOnFullscreen ?? false }
        return pauseOnFullscreenEnabled
    }

    var canToggleShowOnLockScreen: Bool {
        controllerAvailable
            && lockScreenCapabilities.supportsLockScreen
            && (!isBusy || isUpdatingLockScreenPlayback)
    }

    var canPreviewLockScreen: Bool {
        isPlaybackRunningForControls
            && lockScreenCapabilities.supportsLockScreen
            && showOnLockScreenEnabled
            && !isLockScreenPreviewActive
    }

    var canToggleScaleMode: Bool {
        guard !isBusy, !isLifecycleBusy else { return false }
        switch scaleControlTarget {
        case .terminal: return terminalScaleModel?.isBusy == false
        case .video: return controllerAvailable
        case .unsupported: return false
        }
    }

    var scaleControlTarget: ScaleControlTarget {
        if terminalScaleModel?.status.running == true { return .terminal(installed: true) }
        if hasInstalledWallpaperSessionForControls { return .video(installed: true) }
        if wallpaperEngine.runtimeActive { return .unsupported }
        switch previewSelectionStore?.kind {
        case .terminal: return terminalScaleModel == nil ? .unsupported : .terminal(installed: false)
        case .web: return .unsupported
        default: return .video(installed: false)
        }
    }

    var settingsScaleMode: WallpaperScaleMode {
        switch scaleControlTarget {
        case .terminal:
            return WallpaperScaleMode(rawValue: terminalScaleModel?.controlsScaleMode.rawValue ?? "fill") ?? .fill
        case .video(installed: true): return requestedVideoScaleMode ?? appliedVideoScaleMode
        case .video(installed: false): return requestedVideoScaleMode ?? scaleMode
        case .unsupported: return .fill
        }
    }

    func connectTerminalScaleControls(_ model: TerminalWallpaperViewModel) {
        terminalScaleSubscriptions.removeAll()
        terminalScaleModel = model
        model.onRuntimeSuccess = { [weak self] message in self?.showSuccessBanner(message) }
        model.onRuntimeFailure = { [weak self] message in self?.alertMessage = message }
        model.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &terminalScaleSubscriptions)
        model.$errorMessage.dropFirst().sink { [weak self] message in
            guard let self, let message else { return }
            let playbackError = terminalIsActive?() == true
                && (message.hasPrefix("Failed to pause Terminal Wallpaper:")
                    || message.hasPrefix("Failed to resume Terminal Wallpaper:"))
            let scaleError: Bool
            if case .terminal = scaleControlTarget {
                scaleError = message.hasPrefix("Failed to update scale mode:")
            } else { scaleError = false }
            let loginError: Bool
            if case .terminal = scaleControlTarget {
                loginError = message.hasPrefix("Failed to update launch at login:")
            } else { loginError = false }
            let fullscreenError: Bool
            if case .terminal = scaleControlTarget {
                fullscreenError = message.hasPrefix("Failed to update fullscreen policy:")
            } else { fullscreenError = false }
            guard playbackError || scaleError || loginError || fullscreenError else { return }
            alertMessage = message
        }.store(in: &terminalScaleSubscriptions)
        objectWillChange.send()
    }

    var canOpenMonitoring: Bool {
        controllerAvailable || terminalIsActive?() == true
    }

    var canChangeOptimizationSettings: Bool {
        !isBusy && !optimizationInProgress
    }

    var canDownloadCatalogWallpaper: Bool {
        !isBusy && catalogDownloadID == nil
    }

    var canClearCache: Bool {
        !isBusy
            && !optimizationInProgress
            && catalogDownloadID == nil
            && !catalogIsRefreshing
    }

    var selectedVideoURL: URL? {
        previewViewModel.selectedVideoURL
    }

    private var previewPlayerURL: URL? {
        (previewPlayer?.currentItem?.asset as? AVURLAsset)?.url.standardizedFileURL
    }

    var filteredCatalogWallpapers: [CatalogWallpaper] {
        catalogViewModel.filteredWallpapers
    }

    init(
        controller: WallpaperControlling? = nil,
        controllerFactory: @escaping @Sendable () throws -> WallpaperControlling = { try NativeWallpaperController() },
        optimizationStore: VideoOptimizationStore = VideoOptimizationStore(),
        catalogProvider: WallpaperCatalogProviding = ManagedWallpaperCatalogProvider(),
        appSupportDirectoryURL: URL? = nil,
        previewStateURL: URL? = nil,
        previewSelectionStore: WallpaperPreviewSelectionStore? = nil,
        terminalMonitoringSnapshot: (@Sendable () -> WallpaperMonitoringSnapshot?)? = nil,
        catalogDownloadService: CatalogDownloadService? = nil,
        previewAudioPlayback: WallpaperPreviewAudioPlayback? = nil
    ) {
        self.controllerFactory = controllerFactory
        let resolvedAppSupportURL = appSupportDirectoryURL
            ?? Self.defaultAppSupportDirectoryForCurrentProcess()
        let terminalMonitoring = TerminalWallpaperMonitoring(store: TerminalWallpaperRuntimeStore(
            appSupportURL: resolvedAppSupportURL.appendingPathComponent("terminal-wallpaper", isDirectory: true)
        ))
        self.terminalMonitoringSnapshot = terminalMonitoringSnapshot ?? { terminalMonitoring.snapshot() }
        let resolvedPreviewStateURL = previewStateURL
            ?? resolvedAppSupportURL.appendingPathComponent("last_preview.json")
        self.catalogViewModel = CatalogViewModel()
        let audioRuntime = WallpaperRuntimeStore(appSupportURL: resolvedAppSupportURL)
        self.previewViewModel = PreviewViewModel(previewStateURL: resolvedPreviewStateURL,
            audioPlayback: previewAudioPlayback ?? WallpaperPreviewAudioPlayback(desktopOwnsAudio: {
                guard audioRuntime.processIsAlive(pid: audioRuntime.loadPID()),
                      !audioRuntime.isLockScreenOnlyAgent() else { return false }
                guard let rate = audioRuntime.loadHealth()?.audio_rate else { return true }
                return rate > 0
            }))
        self.lifecycleViewModel = LifecycleViewModel()
        let selection = previewSelectionStore ?? WallpaperPreviewSelectionStore(selectionURL: resolvedAppSupportURL.appendingPathComponent("preview-selection.json"))
        self.previewSelectionStore = selection
        self.wallpaperEngine = WallpaperEngineViewModel(selection: selection, library: WallpaperEngineLibrary(rootURL: resolvedAppSupportURL.appendingPathComponent("wallpaper-engine")))
        self.optimizationStore = optimizationStore
        self.optimizer = VideoOptimizer(cacheDirectory: resolvedAppSupportURL.appendingPathComponent("OptimizedVideos", isDirectory: true))
        let catalogDirectoryURL = resolvedAppSupportURL
            .appendingPathComponent("Catalog", isDirectory: true)
        self.catalogRepository = CatalogRepository(
            provider: catalogProvider,
            catalogDirectoryURL: catalogDirectoryURL
        )
        self.catalogDownloadService = catalogDownloadService ?? CatalogDownloadService(
            provider: catalogProvider,
            catalogDirectoryURL: catalogDirectoryURL
        )
        let catalogTransferCoordinator = CatalogTransferCoordinator()
        self.catalogAudioMetadata = CatalogAudioMetadata(provider: catalogProvider,
            coordinator: catalogTransferCoordinator, cacheURL: catalogDirectoryURL.appendingPathComponent("audio-metadata.json"))
        self.catalogPreviewPipeline = CatalogPreviewPipeline(
            resolver: catalogProvider as? any WallpaperCatalogPreviewResolving,
            mediaResolver: catalogProvider as? any WallpaperCatalogMediaResolving,
            catalogDirectoryURL: catalogDirectoryURL,
            transferCoordinator: catalogTransferCoordinator
        )
        self.appSupportDirectoryURL = resolvedAppSupportURL
        self.wallpaperEffects = WallpaperEffectsStore(appSupportURL: resolvedAppSupportURL).load()
        if let data = try? Data(contentsOf: resolvedAppSupportURL.appendingPathComponent("config.json")),
           let saved = try? JSONDecoder().decode(ControlConfig.self, from: data) {
            autostartEnabled = saved.autostart ?? false
            wallpaperVolume = WallpaperAudioPolicy.normalized(saved.volume ?? 0)
        }
        if let controller {
            self.controller = controller
            self.controllerAvailable = true
            self.lockScreenCapabilities = controller.lockScreenCapabilities
        } else {
            self.controller = nil
            self.controllerAvailable = false
            self.isControllerBootstrapInProgress = true
        }
        let downloadedStoragePreparation = catalogRepository
            .prepareDownloadedWallpaperStorage()
        Self.remapPersistedWallpaperReferences(
            downloadedStoragePreparation.migrations,
            appSupportDirectoryURL: resolvedAppSupportURL,
            previewViewModel: previewViewModel
        )
        if let warningMessage = downloadedStoragePreparation
            .persistenceStatus.warningMessage {
            statusMessage = warningMessage
        }
        configureLifecycleViewModel()
        wallpaperEngine.videoPreview = { [weak self] project in
            self?.selectVideoForPreview(project.entryURL, summary: "Wallpaper Engine video is in preview. Use Start to apply.", posterURL: project.previewURL, posterTitle: project.title)
        }
        // A video or terminal animation on the Lock Screen only leaves the
        // Desktop to a Web wallpaper.
        wallpaperEngine.videoActive = { [weak self] in self?.desktopWallpaperKind == .video }
        wallpaperEngine.terminalActive = { [weak self] in
            guard let self else { return false }
            if self.terminalScaleModel != nil { return self.desktopWallpaperKind == .terminal }
            let terminal = TerminalWallpaperRuntimeStore().status()
            return terminal.running && !terminal.config.behavior.lockScreenOnly
        }
        wallpaperEngine.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &featureViewModelCancellables)
        wallpaperEngine.onRuntimeSuccess = { [weak self] message in self?.showSuccessBanner(message) }
        wallpaperEngine.onRuntimeFailure = { [weak self] message in self?.alertMessage = message }
        optimizationHardwareAV1DecodeAvailable = optimizer.supportsHardwareAV1Decode()
        applyOptimizationSettings(optimizationStore.load())
        restoreInitialPreviewFromSavedConfig()
        catalogViewModel.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &featureViewModelCancellables)
        catalogAudioMetadata.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &featureViewModelCancellables)
        catalogAudioMetadata.$audio
            .sink { [weak self] audio in
                self?.catalogViewModel.audioStatus = audio
            }
            .store(in: &featureViewModelCancellables)
        previewViewModel.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &featureViewModelCancellables)
        previewRenderingActivity.changes
            .sink { [weak self] _ in self?.syncPreviewPlaybackRate() }
            .store(in: &featureViewModelCancellables)
        selection.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.syncPreviewPlaybackRate()
                }
            }
            .store(in: &featureViewModelCancellables)
        lifecycleViewModel.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
                Task { @MainActor [weak self] in self?.syncPreviewAudio() }
            }
            .store(in: &featureViewModelCancellables)
        terminationObserver = ObserverToken(NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.beginShutdown()
            }
        })
        lockScreenProviderUnavailableObserver = ObserverToken(
            DistributedNotificationCenter.default().addObserver(
                forName: WallpaperRuntimeNotifications
                    .lockScreenProviderBecameUnavailable,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let reason = notification.userInfo?[
                    WallpaperRuntimeNotifications.lockScreenFallbackReasonKey
                ] as? String
                let sourceRoot = notification.userInfo?[WallpaperRuntimeNotifications.lockScreenFallbackRootKey] as? String
                let sourcePID = notification.userInfo?[WallpaperRuntimeNotifications.lockScreenFallbackPIDKey] as? Int
                Task { @MainActor [weak self] in
                    await self?.handleLockScreenProviderUnavailableNotification(
                        reason: reason, sourceRoot: sourceRoot, sourcePID: sourcePID)
                }
            }
        )
        Task { [weak self] in
            await self?.loadCatalogFromCache()
            await MainActor.run {
                self?.loadDownloadedCatalogWallpapers()
            }
        }
        bootstrapControllerIfNeeded()
        startHealthMonitor()
    }

    private static func remapPersistedWallpaperReferences(
        _ migrations: [CatalogRepository.DownloadedWallpaperFileMigration],
        appSupportDirectoryURL: URL,
        previewViewModel: PreviewViewModel
    ) {
        guard !migrations.isEmpty else { return }
        let pathMap = Dictionary(
            uniqueKeysWithValues: migrations.map {
                ($0.previousURL.standardizedFileURL.path, $0.currentURL.standardizedFileURL.path)
            }
        )
        let runtimeStore = WallpaperRuntimeStore(
            appSupportURL: appSupportDirectoryURL
        )

        if FileManager.default.fileExists(atPath: runtimeStore.configURL.path) {
            var config = runtimeStore.loadConfig()
            if let migratedPath = pathMap[config.video_path] {
                config.video_path = migratedPath
                try? runtimeStore.saveConfig(config)
            }
        }

        if let lockScreenSource = runtimeStore.loadLockScreenOnlySource(),
           let migratedPath = pathMap[lockScreenSource.standardizedFileURL.path] {
            try? runtimeStore.saveLockScreenOnlySource(
                URL(fileURLWithPath: migratedPath)
            )
        }

        if let previewSeed = previewViewModel.loadSavedSeed(),
           let migratedPath = pathMap[previewSeed.video_path] {
            previewViewModel.saveSeed(
                for: URL(fileURLWithPath: migratedPath),
                playbackSpeed: previewSeed.playback_speed,
                scaleMode: previewSeed.scale_mode.flatMap(WallpaperScaleMode.init(rawValue:))
                    ?? .fill,
                isPending: previewSeed.is_pending
            )
        }
    }

    private func configureLifecycleViewModel() {
        lifecycleViewModel.configure(
            dependencies: LifecycleViewModelDependencies(
                controller: { [weak self] in
                    self?.controller
                },
                prepareVideo: { [weak self] sourceURL in
                    guard let self else { throw CancellationError() }
                    let prepared = try await self.prepareVideoURLForPlayback(sourceURL)
                    self.preparedVideoSources.record(prepared: prepared.url, source: sourceURL)
                    return PreparedLifecycleVideo(
                        url: prepared.url,
                        summary: prepared.summary
                    )
                },
                prepareCatalogVideo: { [weak self] sourceURL in
                    guard let self else { throw CancellationError() }
                    let prepared = try await self.prepareCatalogVideoURLForPlayback(sourceURL)
                    self.preparedVideoSources.record(prepared: prepared.url, source: sourceURL)
                    return PreparedLifecycleVideo(
                        url: prepared.url,
                        summary: prepared.summary
                    )
                },
                prepareLockScreenVideo: { [weak self] sourceURL in
                    guard let self else { throw CancellationError() }
                    let prepared = try await self.prepareLockScreenVideoURLForPlayback(sourceURL)
                    self.preparedVideoSources.record(prepared: prepared.url, source: sourceURL)
                    return PreparedLifecycleVideo(
                        url: prepared.url,
                        summary: prepared.summary
                    )
                },
                isManagedCacheURL: { [weak self] sourceURL in
                    self?.isManagedCacheURL(sourceURL) == true
                },
                controllerIsStarting: { [weak self] in
                    self?.isControllerBootstrapInProgress == true
                },
                awaitController: { [weak self] in
                    await self?.awaitController()
                }
            ),
            callbacks: LifecycleViewModelCallbacks(
                applyResult: { [weak self] result in
                    self?.applyLifecycleResult(result)
                },
                setStatusMessage: { [weak self] message in
                    self?.statusMessage = message
                },
                setAlertMessage: { [weak self] message in
                    self?.alertMessage = message
                },
                recordBridgeSuccess: { [weak self] in
                    self?.recordBridgeSuccess()
                },
                recordBridgeFailure: { [weak self] error, context in
                    self?.recordBridgeFailure(error, context: context)
                },
                showSuccessBanner: { [weak self] message in
                    guard let self, !self.arrangementInProgress else { return }
                    self.showSuccessBanner(message)
                },
                scheduleFallbackRetry: { [weak self] in
                    self?.scheduleLockScreenProviderFallbackRetry()
                }
            )
        )
    }

    deinit {
        volumeUpdateTask?.cancel()
        healthMonitorTask?.cancel()
        monitoringTask?.cancel()
        catalogRefreshTask?.cancel()
        catalogLoadMoreTask?.cancel()
        catalogSearchTask?.cancel()
        catalogSearchProgressTask?.cancel()
        catalogDownloadTask?.cancel()
        catalogPreviewViewportTask?.cancel()
        localWallpaperImportTask?.cancel()
        controllerBootstrapTask?.cancel()
        glassAnalysisTask?.cancel()
        glassRevealDeadlineTask?.cancel()
        previewPreparationTask?.cancel()
        lockScreenPreparationTask?.cancel()
        scaleModeUpdateTask?.cancel()
        blendInterpolationTask?.cancel()
        lockScreenProviderFallbackRetryTask?.cancel()
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver.value)
        }
        if let lockScreenProviderUnavailableObserver {
            DistributedNotificationCenter.default().removeObserver(
                lockScreenProviderUnavailableObserver.value
            )
        }
        if let previewEndObserver {
            NotificationCenter.default.removeObserver(previewEndObserver.value)
        }
        if let previewStalledObserver {
            NotificationCenter.default.removeObserver(previewStalledObserver.value)
        }
        previewItemStatusObservation?.invalidate()
        successBannerTask?.cancel()
    }

    func loadStatus() async {
        guard let controller else { return }
        lockScreenCapabilities = controller.lockScreenCapabilities
        guard !isBusy, !isLifecycleBusy, !isReconcilingLockScreenAtLaunch else { return }
        isBusy = true
        defer {
            if pendingLockScreenProviderFallback {
                scheduleLockScreenProviderFallbackRetry()
            }
        }

        do {
            let status: ControlStatus
            do {
                status = try await runAsync { try controller.status() }
            } catch {
                isBusy = false
                throw error
            }
            apply(status: status, reportAutostartWarning: false)
            let needsNormalizationURL = configuredVideoNeedingCompatibilityNormalization(from: status)
            recordBridgeSuccess()
            await startFromAutostartIfNeeded(using: status)
            // The Lock Screen reconciliation below can restart system
            // services. It holds the runtime's lifecycle gate, so the
            // controls stay usable and an action taken now runs after it.
            isBusy = false
            isReconcilingLockScreenAtLaunch = true
            defer { isReconcilingLockScreenAtLaunch = false }
            do {
                try await runAsync {
                    try await controller.syncLockScreenSaver()
                }
            } catch {
                alertMessage =
                    "Lock Screen sync failed: \(error.localizedDescription)"
                return
            }
            do {
                let synchronizedStatus = try await runAsync {
                    try controller.status()
                }
                // An action the user started meanwhile owns the state now.
                guard !isBusy, !isLifecycleBusy,
                      !lifecycleViewModel.hasActiveOrPendingLifecycleOperation else { return }
                apply(status: synchronizedStatus)
                if autostartWarning(for: synchronizedStatus) == nil {
                    // Keep a Lock Screen fallback visible while it applies.
                    alertMessage = controller.lockScreenNotice
                }
            } catch {
                recordBridgeFailure(error, context: "status-after-lock-screen-sync")
                return
            }
            if let needsNormalizationURL {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    await self?.applyVideoSelection(
                        needsNormalizationURL,
                        surfaceErrors: false
                    )
                }
            }
        } catch {
            recordBridgeFailure(error, context: "status")
        }
    }

    func handleLockScreenProviderUnavailableNotification(reason: String?, sourceRoot: String?, sourcePID: Int?) async {
        let runtime = WallpaperRuntimeStore(appSupportURL: appSupportDirectoryURL)
        guard WallpaperRuntimeNotifications.lockScreenFailureBelongsToRuntime(
            sourceRoot: sourceRoot, sourcePID: sourcePID,
            appSupportURL: appSupportDirectoryURL, currentPID: runtime.loadPID()) else {
            lockScreenLifecycleLogger.debug("Ignored foreign or unscoped native failure source_pid=\(sourcePID ?? -1, privacy: .public) active_pid=\(runtime.loadPID() ?? -1, privacy: .public)")
            return
        }
        await handleLockScreenProviderBecameUnavailable(reason: reason)
    }

    private func handleLockScreenProviderBecameUnavailable(
        reason: String? = nil
    ) async {
        guard !NativeLockScreenBridgeResponse.isExpectedPresentationCancellation(reason) else { return }
        if let reason, !reason.isEmpty {
            pendingLockScreenProviderFallbackReason = reason
            controller?.markNativeLockScreenBridgeUnavailable(reason: reason)
        }
        guard !isShuttingDown else { return }
        guard controller != nil else {
            pendingLockScreenProviderFallback = true
            scheduleLockScreenProviderFallbackRetry()
            return
        }
        guard !isBusy, !isLifecycleBusy else {
            pendingLockScreenProviderFallback = true
            scheduleLockScreenProviderFallbackRetry()
            return
        }
        pendingLockScreenProviderFallback = false
        if let reason = pendingLockScreenProviderFallbackReason {
            lockScreenLifecycleLogger.notice(
                "Lock Screen fallback requested: \(reason, privacy: .public)"
            )
        }
        pendingLockScreenProviderFallbackReason = nil
        await loadStatus()
    }

    private func scheduleLockScreenProviderFallbackRetry() {
        guard pendingLockScreenProviderFallback,
              !isShuttingDown,
              lockScreenProviderFallbackRetryTask == nil
        else {
            return
        }

        lockScreenProviderFallbackRetryTask = Task { @MainActor [weak self] in
            defer {
                self?.lockScreenProviderFallbackRetryTask = nil
            }
            var retryDelay: UInt64 = 100_000_000
            var bootstrapRetryCount = 0
            let maximumBootstrapRetries = 8
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: retryDelay)
                guard let self, !Task.isCancelled else { return }
                guard self.pendingLockScreenProviderFallback,
                      !self.isShuttingDown
                else {
                    return
                }
                guard self.controller != nil else {
                    guard self.isControllerBootstrapInProgress else {
                        return
                    }
                    bootstrapRetryCount += 1
                    guard bootstrapRetryCount < maximumBootstrapRetries else {
                        return
                    }
                    retryDelay = min(retryDelay * 2, 2_000_000_000)
                    continue
                }
                guard !self.isBusy, !self.isLifecycleBusy else {
                    retryDelay = min(retryDelay * 2, 1_000_000_000)
                    continue
                }
                await self.handleLockScreenProviderBecameUnavailable()
                return
            }
        }
    }

    private func restoreInitialPreviewFromSavedConfig() {
        guard pendingPreviewVideoURL == nil else { return }
        let startupSeed = previewViewModel.loadStartupSeed(from: appSupportDirectoryURL)
        let startupURL = startupSeed.flatMap(PreviewViewModel.validPreviewURL(for:))
        let savedSeed = previewViewModel.loadSavedSeed()
        let savedURL = savedSeed.flatMap(PreviewViewModel.validPreviewURL(for:))

        let seed: WallpaperPreviewSeed
        let videoURL: URL
        if let savedSeed, let savedURL {
            let savedRepresentsPendingPreview = savedSeed.is_pending
                ?? startupURL.map { $0 != savedURL }
                ?? false
            if savedRepresentsPendingPreview {
                appliedVideoURL = startupURL
                pendingPreviewVideoURL = savedURL
                seed = savedSeed
                videoURL = savedURL
            } else if let startupSeed, let startupURL {
                appliedVideoURL = startupURL
                seed = startupSeed
                videoURL = startupURL
            } else {
                appliedVideoURL = savedURL
                seed = savedSeed
                videoURL = savedURL
            }
        } else if let startupSeed, let startupURL {
            appliedVideoURL = startupURL
            seed = startupSeed
            videoURL = startupURL
        } else {
            return
        }

        playbackSpeed = seed.playback_speed
        if let rawScaleMode = seed.scale_mode,
           let restoredScaleMode = WallpaperScaleMode(rawValue: rawScaleMode) {
            scaleMode = restoredScaleMode
        }
        configurePreviewOrPrepare(for: videoURL)
    }

    private func refreshPreviewFromSavedSeedIfNeeded(refreshPreview: Bool) -> Bool {
        guard let seed = previewViewModel.loadSavedSeed(),
              let savedURL = PreviewViewModel.validPreviewURL(for: seed)
        else {
            return false
        }

        let previewChanged = appliedVideoURL?.standardizedFileURL != savedURL
        if previewChanged {
            appliedVideoURL = savedURL
        }
        if previewChanged || (refreshPreview && previewPlayer?.currentItem == nil) {
            configurePreviewOrPrepare(for: savedURL)
        }
        return true
    }

    private func refreshPendingPreviewFromSavedSeedIfChanged(
        refreshPreview: Bool
    ) -> Bool {
        guard let pendingURL = pendingPreviewVideoURL?.standardizedFileURL,
              let seed = previewViewModel.loadSavedSeed(),
              let savedURL = PreviewViewModel.validPreviewURL(for: seed),
              savedURL != pendingURL
        else {
            return false
        }

        if seed.is_pending == false {
            pendingPreviewVideoURL = nil
            appliedVideoURL = savedURL
        } else {
            pendingPreviewVideoURL = savedURL
        }
        playbackSpeed = seed.playback_speed
        if let rawScaleMode = seed.scale_mode,
           let restoredScaleMode = WallpaperScaleMode(rawValue: rawScaleMode) {
            scaleMode = restoredScaleMode
        }
        if refreshPreview || previewPlayer?.currentItem == nil {
            configurePreviewOrPrepare(for: savedURL)
        }
        return true
    }

    private func cancelPreviewPreparation() {
        previewPreparationGeneration &+= 1
        previewPreparationTask?.cancel()
        previewPreparationTask = nil
        cancelLockScreenMediaPreparation()
    }

    private func cancelLockScreenMediaPreparation() {
        lockScreenPreparationGeneration &+= 1
        lockScreenPreparationTask?.cancel()
        lockScreenPreparationTask = nil
        lockScreenPreparationKey = nil
    }

    private func configurePreviewOrPrepare(for url: URL) {
        guard !WallpaperMediaKind.forURL(url).isStaticImage else {
            cancelPreviewPreparation()
            previewViewModel.setVideoFrameAvailable(false)
            configurePreview(for: url)
            scheduleLockScreenMediaPreparation(
                for: url,
                previewGeneration: previewPreparationGeneration
            )
            return
        }

        // A filename extension describes only the container. MP4/MOV can
        // still contain AV1 or another codec that AVPlayer cannot render on
        // this Mac. Native containers may begin decoding immediately, but the
        // layer stays behind the poster until it has a real frame. The async
        // preparation below replaces unsupported codecs with a compatible
        // cached file.
        if isNativePlaybackContainer(url) {
            configurePreview(for: url)
        } else {
            previewViewModel.setVideoFrameAvailable(false)
            previewPlayer?.pause()
        }
        schedulePreviewPreparation(for: url)
    }

    private func schedulePreviewPreparation(for sourceURL: URL) {
        cancelPreviewPreparation()
        let requestedGeneration = previewPreparationGeneration
        let normalizedSourceURL = sourceURL.standardizedFileURL

        previewPreparationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let requiresCompatibility = await optimizer
                    .requiresMandatoryCompatibility(inputURL: normalizedSourceURL)
                if isNativePlaybackContainer(normalizedSourceURL),
                   !requiresCompatibility {
                    guard !Task.isCancelled,
                          requestedGeneration == previewPreparationGeneration,
                          selectedVideoURL?.standardizedFileURL == normalizedSourceURL
                    else {
                        return
                    }
                    scheduleLockScreenMediaPreparation(
                        for: normalizedSourceURL,
                        previewGeneration: requestedGeneration
                    )
                    previewPreparationTask = nil
                    return
                }

                let prepared = isManagedCacheURL(normalizedSourceURL)
                    ? try await prepareCatalogVideoURLForPlayback(normalizedSourceURL)
                    : try await prepareVideoURLForPlayback(normalizedSourceURL)
                guard !Task.isCancelled,
                      requestedGeneration == previewPreparationGeneration,
                      selectedVideoURL?.standardizedFileURL == normalizedSourceURL
                else {
                    return
                }

                guard await isPreviewPlayableVideo(at: prepared.url) else {
                    throw URLError(.cannotDecodeContentData)
                }

                configurePreview(for: prepared.url)
                savePreviewSeed(for: prepared.url)
                scheduleLockScreenMediaPreparation(
                    for: prepared.url,
                    previewGeneration: requestedGeneration
                )
                if let summary = prepared.summary {
                    statusMessage = summary
                }
            } catch is CancellationError {
                return
            } catch {
                guard requestedGeneration == previewPreparationGeneration,
                      selectedVideoURL?.standardizedFileURL == normalizedSourceURL
                else {
                    return
                }
                // The poster remains visible. A failed decoder must never
                // replace it with AVPlayer's opaque black surface.
                statusMessage = "This video could not be decoded. Choose another file or download it again."
            }

            if requestedGeneration == previewPreparationGeneration {
                previewPreparationTask = nil
            }
        }
    }

    private func scheduleLockScreenMediaPreparation(
        for sourceURL: URL,
        previewGeneration: Int
    ) {
        guard controller != nil, catalogDownloadID == nil else { return }

        let normalizedSourceURL = sourceURL.standardizedFileURL
        guard FileManager.default.fileExists(atPath: normalizedSourceURL.path) else {
            return
        }
        let requestedPlaybackSpeed = playbackSpeed
        let requestedScaleMode = scaleMode
        let preparationKey = [
            normalizedSourceURL.path,
            String(format: "%.4f", requestedPlaybackSpeed),
            requestedScaleMode.rawValue,
        ].joined(separator: "|")
        if lockScreenPreparationTask != nil,
           lockScreenPreparationKey == preparationKey {
            // Start/Lock can be requested while this exact cache operation is
            // already running. Keep it alive so the native installer reuses
            // the finished media instead of starting another conversion.
            return
        }

        lockScreenPreparationGeneration &+= 1
        let requestedGeneration = lockScreenPreparationGeneration
        lockScreenPreparationTask?.cancel()
        lockScreenPreparationKey = preparationKey
        let controller = self.controller

        lockScreenPreparationTask = Task { @MainActor [weak self] in
            guard let self, let controller else { return }
            do {
                try await self.runAsync {
                    try await controller.prepareLockScreenMedia(
                        videoURL: normalizedSourceURL,
                        playbackSpeed: requestedPlaybackSpeed,
                        scaleMode: requestedScaleMode
                    )
                }
                try Task.checkCancellation()
                guard requestedGeneration == self.lockScreenPreparationGeneration,
                      previewGeneration == self.previewPreparationGeneration
                else {
                    return
                }
                self.lockScreenPreparationTask = nil
                self.lockScreenPreparationKey = nil
            } catch is CancellationError {
                return
            } catch {
                // Cache warming is best-effort. Lock keeps its existing
                // preparation and user-facing error path if needed.
                guard requestedGeneration == self.lockScreenPreparationGeneration,
                      previewGeneration == self.previewPreparationGeneration
                else {
                    return
                }
                lockScreenLifecycleLogger.debug(
                    "Lock Screen media cache warm-up deferred: \(error.localizedDescription, privacy: .public)"
                )
                self.lockScreenPreparationTask = nil
                self.lockScreenPreparationKey = nil
            }
        }
    }

    private func savePreviewSeed(for videoURL: URL) {
        previewViewModel.saveSeed(
            for: videoURL,
            playbackSpeed: playbackSpeed,
            scaleMode: scaleMode,
            isPending: pendingPreviewVideoURL != nil
        )
    }

    func retryControllerStartup() {
        guard controllerBootstrapFailure != nil else { return }
        alertMessage = nil
        bootstrapControllerIfNeeded()
    }

    private func bootstrapControllerIfNeeded() {
        guard controller == nil else { return }
        guard controllerBootstrapTask == nil else { return }

        controllerBootstrapFailure = nil
        isControllerBootstrapInProgress = true
        controllerBootstrapTask = Task.detached(priority: .userInitiated) { [weak self, controllerFactory] in
            do {
                let controller = try controllerFactory()
                let initialStatus = try controller.status()
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.controller = controller
                    self.controllerAvailable = true
                    self.lockScreenCapabilities = controller.lockScreenCapabilities
                    if let pendingReason = self.pendingLockScreenProviderFallbackReason,
                       !pendingReason.isEmpty {
                        controller.markNativeLockScreenBridgeUnavailable(
                            reason: pendingReason
                        )
                        self.lockScreenCapabilities = controller.lockScreenCapabilities
                    }
                    // Even an immediate click needs the previous session's
                    // two sources before it can change just one of them.
                    self.apply(status: initialStatus, refreshPreview: false, reportAutostartWarning: false)
                    self.isControllerBootstrapInProgress = false
                    self.controllerBootstrapTask = nil
                    self.scheduleLockScreenMediaPreparationForCurrentPreview()
                    if self.pendingLockScreenProviderFallback {
                        self.scheduleLockScreenProviderFallbackRetry()
                    } else {
                        Task { @MainActor [weak self] in
                            // An action taken while the runtime prepared runs
                            // first. The launch status read and Lock Screen
                            // reconciliation follow it instead of being
                            // skipped for the whole session.
                            for _ in 0..<2_400 {
                                guard let self, !self.isShuttingDown else { return }
                                if !self.isBusy, !self.isLifecycleBusy, !self.arrangementInProgress,
                                   !self.lifecycleViewModel.hasActiveOrPendingLifecycleOperation { break }
                                try? await Task.sleep(nanoseconds: 50_000_000)
                            }
                            await self?.loadStatus()
                        }
                    }
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.controller = nil
                    self.controllerAvailable = false
                    self.isControllerBootstrapInProgress = false
                    self.controllerBootstrapTask = nil
                    self.pendingLockScreenProviderFallback = false
                    self.pendingLockScreenProviderFallbackReason = nil
                    self.lockScreenProviderFallbackRetryTask?.cancel()
                    self.lockScreenProviderFallbackRetryTask = nil
                    lockScreenLifecycleLogger.error("Wallpaper startup failed: \(error.localizedDescription, privacy: .public)")
                    self.controllerBootstrapFailure = UserFacingErrorMessage.describe(error)
                }
            }
        }
    }

    private func scheduleLockScreenMediaPreparationForCurrentPreview() {
        guard let sourceURL = selectedVideoURL else { return }
        let isStatic = WallpaperMediaKind.forURL(sourceURL).isStaticImage
        guard isStatic || isNativePlaybackContainer(sourceURL) else {
            // The preview preparation task will schedule the cache warm-up
            // after it produces a compatible file for non-native containers.
            return
        }
        scheduleLockScreenMediaPreparation(
            for: sourceURL,
            previewGeneration: previewPreparationGeneration
        )
    }

    func chooseVideo(force: Bool = false) {
        guard force || !isBusy else { return }
        let panel = NSOpenPanel()
        var types: [UTType] = [
            .mpeg4Movie,
            .quickTimeMovie,
            .gif,
            .png,
            .jpeg,
            .heic,
            .tiff,
            .bmp,
        ]
        if let m4v = UTType(filenameExtension: "m4v") {
            types.append(m4v)
        }
        if let webp = UTType(filenameExtension: "webp") {
            types.append(webp)
        }
        configureMediaOpenPanel(
            panel,
            title: "Choose Desktop Wallpaper",
            allowedContentTypes: types,
            preferredDirectory: "Movies"
        )
        if panel.runModal() == .OK, let url = panel.url {
            selectLocalVideoForPreview(url)
        }
    }

    private func configureMediaOpenPanel(
        _ panel: NSOpenPanel,
        title: String,
        allowedContentTypes: [UTType],
        preferredDirectory: String
    ) {
        panel.title = title
        panel.prompt = "Choose"
        panel.allowedContentTypes = allowedContentTypes
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = false

        let fileManager = FileManager.default
        let home = fileManager.homeDirectoryForCurrentUser
        let preferredURL = home.appendingPathComponent(preferredDirectory, isDirectory: true)
        let downloadsURL = home.appendingPathComponent("Downloads", isDirectory: true)
        if fileManager.fileExists(atPath: preferredURL.path) {
            panel.directoryURL = preferredURL
        } else if fileManager.fileExists(atPath: downloadsURL.path) {
            panel.directoryURL = downloadsURL
        } else {
            panel.directoryURL = home
        }
    }

    func chooseVideoFromMenuBar() {
        Task { @MainActor in
            var retries = 0
            while isBusy && retries < 20 {
                retries += 1
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            chooseVideo(force: true)
        }
    }

    func openCatalog() {
        isSettingsOpen = false
        closeMonitoring()
        closeDownloadedWallpapers()
        closeTerminalWallpaper()
        selectedCatalogWallpaper = nil
        catalogScrollTargetID = nil
        selectedCatalogGroup = nil
        isCatalogOpen = true
        refreshCatalogIfNeeded()
    }

    func openCatalogFromMenuBar() {
        isSettingsOpen = false
        closeMonitoring()
        closeDownloadedWallpapers()
        closeTerminalWallpaper()
        selectedCatalogWallpaper = nil
        catalogScrollTargetID = nil
        selectedCatalogGroup = nil
        isCatalogOpen = true
        refreshCatalogIfNeeded()
    }

    func openDownloadedWallpapers() {
        isCatalogOpen = false
        selectedCatalogWallpaper = nil
        closeSettings()
        closeMonitoring()
        closeTerminalWallpaper()
        loadDownloadedCatalogWallpapers()
        isDownloadedWallpapersOpen = true
    }

    func closeDownloadedWallpapers() {
        isDownloadedWallpapersOpen = false
    }

    func applyDownloadedCatalogWallpaper(_ wallpaper: DownloadedCatalogWallpaper) {
        Task {
            let initialURL = wallpaper.localURL
            guard FileManager.default.fileExists(atPath: initialURL.path) else {
                loadDownloadedCatalogWallpapers()
                alertMessage = "Downloaded wallpaper file is missing. Re-download from catalog."
                return
            }

            do {
                let resolvedURL = try await resolveDownloadedCatalogWallpaperURL(wallpaper)
                closeDownloadedWallpapers()
                selectVideoForPreview(
                    resolvedURL,
                    summary: "Wallpaper loaded into preview. Press Set on Both, Desktop or Lock Screen to apply it.",
                    posterURL: wallpaper.effectivePreviewURL,
                    posterRefererURL: wallpaper.sourcePageURL,
                    posterTitle: wallpaper.title
                )
            } catch {
                alertMessage = "Failed to prepare downloaded wallpaper: \(UserFacingErrorMessage.describe(error))"
            }
        }
    }

    func revealDownloadedCatalogWallpaperInFinder(
        _ wallpaper: DownloadedCatalogWallpaper
    ) {
        let url = wallpaper.localURL.standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            loadDownloadedCatalogWallpapers()
            alertMessage = "Downloaded wallpaper file is missing"
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openCatalogWallpaper(_ wallpaper: CatalogWallpaper) {
        catalogScrollTargetID = wallpaper.id
        selectedCatalogWallpaper = wallpaper
        Task { await catalogPreviewPipeline.prefetch(wallpaper, priority: .selected) }
    }

    func navigateBackFromCatalog() {
        if selectedCatalogWallpaper != nil {
            selectedCatalogWallpaper = nil
            return
        }
        selectedCatalogWallpaper = nil
        catalogScrollTargetID = nil
        isCatalogOpen = false
        resetCatalogPreviewViewport()
        Task { await catalogPreviewPipeline.cancelAll() }
    }

    func isDownloading(_ wallpaper: CatalogWallpaper) -> Bool {
        catalogViewModel.isDownloading(wallpaper)
    }

    func toggleCatalogGroup(_ group: CatalogWallpaperGroup) {
        catalogViewModel.toggleGroup(group)
        catalogViewModel.automaticPaginationPaused = false
        catalogViewModel.loadMoreFailed = false
        lastCatalogPaginationTriggerID = nil
        resetCatalogPreviewViewport()
        Task { await catalogPreviewPipeline.cancelPending() }
    }

    func toggleCatalogMusic() {
        catalogViewModel.toggleMusic()
        catalogViewModel.automaticPaginationPaused = false
        catalogViewModel.loadMoreFailed = false
        lastCatalogPaginationTriggerID = nil
        resetCatalogPreviewViewport()
        Task { await catalogPreviewPipeline.cancelPending() }
    }

    func resetCatalogFilters() {
        catalogViewModel.selectedGroup = nil
        catalogViewModel.showsMusicOnly = false
        catalogSearchText = ""
        catalogViewModel.requestScroll(to: catalogViewModel.wallpapers.first?.id)
    }

    func prefetchCatalogPreview(_ wallpaper: CatalogWallpaper, hovered: Bool = false) {
        let priority: CatalogPreviewPriority = hovered ? .hovered : .visible
        Task { await catalogPreviewPipeline.prefetchMetadata(wallpaper, priority: priority) }
    }

    func catalogPreviewVisibilityChanged(_ wallpaper: CatalogWallpaper, isVisible: Bool) {
        if isVisible {
            visibleCatalogPreviewIDs.insert(wallpaper.id)
        } else {
            visibleCatalogPreviewIDs.remove(wallpaper.id)
        }
        // Browsing renders poster images only. Resolving video routes for every
        // visible card creates network, disk and metadata work during scrolling;
        // the detail view resolves media after the user explicitly opens a card.
    }

    func catalogWallpaperCount(in group: CatalogWallpaperGroup) -> Int {
        catalogViewModel.count(in: group)
    }

    func catalogTrailingWallpaperBecameVisible(_ wallpaperID: String) {
        let canLoadDeferredCatalogPage = catalogViewModel.hasDeferredWallpapers
        let isSearching = !catalogSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard selectedCatalogWallpaper == nil,
              filteredCatalogWallpapers.last?.id == wallpaperID,
              lastCatalogPaginationTriggerID != wallpaperID,
              !catalogViewModel.automaticPaginationPaused,
              (!catalogIsRefreshing || canLoadDeferredCatalogPage || catalogViewModel.hasDeferredSearchResults),
              catalogLoadMoreTask == nil else {
            return
        }
        if isSearching {
            guard catalogViewModel.hasDeferredSearchResults else { return }
        } else {
            guard catalogViewModel.canLoadMore,
                  canLoadDeferredCatalogPage
                    || selectedCatalogGroup == nil
                    || selectedCatalogGroup == .anime || catalogViewModel.showsMusicOnly else { return }
        }
        lastCatalogPaginationTriggerID = wallpaperID
        loadNextCatalogPage()
    }

    func loadMoreCatalogWallpapers() {
        guard selectedCatalogWallpaper == nil, catalogViewModel.canLoadMore,
              catalogLoadMoreTask == nil,
              !catalogIsRefreshing || catalogViewModel.hasDeferredWallpapers else { return }
        catalogViewModel.automaticPaginationPaused = false
        catalogViewModel.loadMoreFailed = false
        lastCatalogPaginationTriggerID = filteredCatalogWallpapers.last?.id
        loadNextCatalogPage()
    }

    func applyCatalogWallpaper(_ wallpaper: CatalogWallpaper) {
        guard canDownloadCatalogWallpaper else { return }
        catalogAudioMetadata.cancel()
        catalogRefreshTask?.cancel()
        catalogLoadMoreTask?.cancel()
        catalogSearchTask?.cancel()
        // A catalog transfer must not compete with native Lock Screen/Fit
        // warm-up work. This does not stop an already-running wallpaper.
        cancelLockScreenMediaPreparation()
        catalogDownloadID = wallpaper.id
        catalogViewModel.downloadProgress = .init()
        catalogViewModel.isDownloadCancelling = false
        let downloadGeneration = UUID()
        catalogDownloadGeneration = downloadGeneration
        let requestedCacheGeneration = cacheGeneration
        let progress: CatalogDownloadProgress.Handler = { [weak self] update in
            Task { @MainActor [weak self] in
                guard let self, self.catalogDownloadGeneration == downloadGeneration,
                      self.catalogDownloadID == wallpaper.id,
                      !self.catalogViewModel.isDownloadCancelling,
                      update.sampledAt >= (self.catalogViewModel.downloadProgress?.sampledAt ?? 0) else { return }
                self.catalogViewModel.downloadProgress = update
            }
        }

        catalogDownloadTask = Task { [weak self] in
            guard let self else { return }
            defer {
                catalogDownloadID = nil
                catalogViewModel.downloadProgress = nil
                catalogViewModel.isDownloadCancelling = false
                catalogDownloadTask = nil
                scheduleLockScreenMediaPreparationForCurrentPreview()
                if selectedCatalogWallpaper?.id == wallpaper.id {
                    Task { await self.catalogPreviewPipeline.prefetch(wallpaper, priority: .selected) }
                }
                applyCatalogPreviewViewport()
            }
            do {
                let localURL = try await downloadCatalogVideo(for: wallpaper, progress: progress)
                guard !Task.isCancelled, requestedCacheGeneration == cacheGeneration else {
                    if requestedCacheGeneration != cacheGeneration {
                        try? FileManager.default.removeItem(at: localURL)
                    }
                    return
                }
                let persistenceStatus = stageCatalogWallpaperForPreview(
                    wallpaper,
                    localURL: localURL
                )
                if persistenceStatus.warningMessage == nil {
                    showSuccessBanner("Wallpaper downloaded to preview.")
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                alertMessage = "Failed to download wallpaper: \(UserFacingErrorMessage.describe(error))"
            }
        }
    }

    func cancelCatalogDownload() {
        guard catalogDownloadID != nil, !catalogViewModel.isDownloadCancelling else { return }
        catalogViewModel.isDownloadCancelling = true
        catalogViewModel.downloadProgress = .init(phase: .cancelling)
        catalogDownloadTask?.cancel()
    }

    func applyVideoSelection(_ url: URL, surfaceErrors: Bool = true) async {
        guard let controller else { return }
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }

        do {
            let prepared = try await prepareVideoURLForPlayback(url)
            let status = try await controller.setVideo(prepared.url)
            apply(status: status)
            recordBridgeSuccess()
            statusMessage = prepared.summary ?? "Wallpaper source updated."
            alertMessage = nil
        } catch {
            recordBridgeFailure(error, context: "set-video", surface: surfaceErrors)
            if surfaceErrors && bridgeFailureCount < bridgeFailureThreshold {
                alertMessage = "Failed to set video: \(UserFacingErrorMessage.describe(error))"
            }
        }
    }

    func start() {
        guard canStart else { return }
        if previewSelectionStore?.kind == .web { wallpaperEngine.start(); return }
        if previewSelectionStore?.kind == .terminal { terminalStartAction?(); return }
        lifecycleViewModel.start(
            selectedVideoURL: selectedVideoURL,
            // Moving a Lock Screen-only wallpaper to the Desktop is a new
            // install, not a resume of the paused Lock Screen route.
            hasPendingPreview: pendingPreviewVideoURL != nil || isLockScreenOnlyActive
        )
    }

    func togglePlayback() {
        guard canTogglePlayback else { return }
        // Both places follow the one the controls show.
        let pausing = !isPlaybackPausedForControls
        if terminalIsActive?() == true, (terminalScaleModel?.status.paused == true) != pausing {
            terminalScaleModel?.togglePlayback()
        }
        guard hasInstalledWallpaperSessionForControls, isPlaybackPaused != pausing else { return }
        if isPlaybackPaused {
            lifecycleViewModel.resume()
        } else {
            lifecycleViewModel.stop(selectedVideoURL: selectedVideoURL)
        }
    }

    func applyLockScreenOnly() {
        guard canApplyLockScreenOnly else { return }
        if previewSelectionStore?.kind == .terminal, movesPlayingTerminalToLockScreen {
            terminalScaleModel?.movePlaying(toLockScreenOnly: true) { [weak self] succeeded in
                guard let self, succeeded else { return }
                showOnLockScreenEnabled = true
                showSuccessBanner("Terminal Wallpaper plays only on the Lock Screen; your Desktop wallpaper is back.")
            }
            return
        }
        if previewSelectionStore?.kind == .terminal {
            terminalScaleModel?.startLockScreenOnly { [weak self] succeeded in
                guard let self else { return }
                if succeeded {
                    showOnLockScreenEnabled = true
                    showSuccessBanner("Terminal Wallpaper applied to Lock Screen only.")
                } else {
                    alertMessage = terminalScaleModel?.errorMessage
                }
            }
            return
        }
        // Keep source preparation alive. The native installer uses the same
        // source/rate/mode cache key, so an in-flight warm-up is reused by the
        // Lock transaction instead of being canceled and rebuilt on demand.
        lifecycleViewModel.applyLockScreenOnly(
            selectedVideoURL: selectedVideoURL,
            replacing: isPreviewingVideoReplacement,
            placement: desktopWallpaperKind == .video && isPreviewingVideoReplacement ? .besideDesktop : .alone
        )
    }

    func stop() {
        lifecycleViewModel.stop(selectedVideoURL: selectedVideoURL)
    }

    func clearWallpaper() {
        // Two runtimes can play at once (Desktop and Lock Screen); Remove
        // removes both.
        let videoInstalled = hasInstalledWallpaperSessionForControls
        var removedOther = false
        if wallpaperEngine.runtimeActive { wallpaperEngine.remove(); removedOther = true }
        if terminalIsActive?() == true { terminalRemoveAction?(); removedOther = true }
        if removedOther, !videoInstalled { return }
        // Preview selection starts a best-effort native Aerial cache warm-up
        // in the background. Remove must cancel that conversion first;
        // otherwise its installer mutation lock can make the button wait for
        // avconvert to finish even though the wallpaper is already being
        // removed.
        cancelPreviewPreparation()
        // A realtime Scale change may also be preparing a native Lock Screen
        // movie. Remove supersedes that work: cancel it before entering the
        // lifecycle transaction so no media update can finish against a route
        // that is being restored to the user's wallpaper.
        scaleModeUpdateGeneration &+= 1
        scaleModeUpdateTask?.cancel()
        scaleModeUpdateTask = nil
        requestedVideoScaleMode = nil
        lifecycleViewModel.clearWallpaper()
    }

    private func applyLifecycleResult(_ result: LifecycleResult) {
        if result.clearPendingPreview {
            previewViewModel.clearPendingVideo()
        }
        apply(status: result.status, refreshPreview: result.refreshPreview)
        if let previewURL = result.previewURL {
            let configuredURL = result.status.config.video_path.isEmpty
                ? previewURL
                : URL(fileURLWithPath: result.status.config.video_path)
            if previewPlayerURL != configuredURL.standardizedFileURL {
                configurePreview(for: configuredURL)
            }
        }
        statusMessage = result.statusMessage
    }

    func updateSpeed(_ speed: Double) {
        setPreviewPlaybackSpeed(speed)
        if previewSelectionStore?.kind == .terminal {
            previewSelectionStore?.setAdjustingTerminalSpeed(false)
            return
        }
        guard let controller else { return }
        guard !isBusy else { return }
        Task {
            isBusy = true
            defer { isBusy = false }
            do {
                let status = try await runAsync {
                    try await controller.setSpeed(speed)
                }
                apply(status: status)
                recordBridgeSuccess()
                statusMessage = "Speed updated."
                alertMessage = nil
            } catch {
                recordBridgeFailure(error, context: "set-speed")
                if bridgeFailureCount < bridgeFailureThreshold {
                    alertMessage = "Failed to update speed: \(UserFacingErrorMessage.describe(error))"
                }
            }
        }
    }

    func setPreviewPlaybackSpeed(_ speed: Double) {
        if previewSelectionStore?.kind == .terminal {
            if let config = previewSelectionStore?.terminalConfiguration,
               let profile = TerminalNativeSpeed.profile(for: config.command) {
                previewSelectionStore?.setTerminalNativeSpeed(profile.nativeValue(fromSlider: speed))
            }
            return
        }
        guard abs(playbackSpeed - speed) > 0.0001 else { return }
        playbackSpeed = speed
        syncPreviewPlaybackRate()
    }

    var showsPreviewSpeedControl: Bool {
        previewSelectionStore?.kind != .web && (previewSelectionStore?.kind != .terminal || terminalSpeedProfile != nil)
    }

    var previewSpeedControlValue: Double {
        guard let profile = terminalSpeedProfile,
              let config = previewSelectionStore?.terminalConfiguration else { return playbackSpeed }
        return profile.sliderValue(for: config)
    }

    private var terminalSpeedProfile: TerminalNativeSpeed? {
        guard previewSelectionStore?.kind == .terminal,
              let config = previewSelectionStore?.terminalConfiguration else { return nil }
        return TerminalNativeSpeed.profile(for: config.command)
    }

    var previewSpeedRange: ClosedRange<Double> {
        guard let profile = terminalSpeedProfile,
              let config = previewSelectionStore?.terminalConfiguration else { return 0.25...2 }
        return profile.sliderRange(for: config)
    }

    var previewSpeedLabel: String {
        guard let profile = terminalSpeedProfile,
              let config = previewSelectionStore?.terminalConfiguration else {
            return String(format: "%.2fx", playbackSpeed)
        }
        return profile.label(for: config)
    }

    var previewSpeedStep: Double { terminalSpeedProfile == nil ? 0.05 : 1 }

    func setSpeedEditing(_ editing: Bool) {
        guard previewSelectionStore?.kind == .terminal else { return }
        previewSelectionStore?.setAdjustingTerminalSpeed(editing)
    }

    var showsWallpaperVolumeControl: Bool {
        (previewSelectionStore?.kind ?? .video) == .video
    }

    func setVolumeEditing(_ editing: Bool) { isEditingVolume = editing }

    func updateVolume(_ volume: Double, immediately: Bool = false) {
        wallpaperVolume = WallpaperAudioPolicy.normalized(volume)
        syncPreviewAudio()
        volumeUpdateGeneration &+= 1
        let generation = volumeUpdateGeneration
        let requested = wallpaperVolume
        volumeUpdateTask?.cancel()
        volumeUpdateTask = nil
        guard let controller else { return }
        volumeUpdateTask = Task { [weak self] in
            do {
                if !immediately { try await Task.sleep(nanoseconds: 80_000_000) }
                try Task.checkCancellation()
                let status = try await controller.setVolume(requested)
                guard let self, generation == self.volumeUpdateGeneration else { return }
                self.volumeUpdateTask = nil
                self.apply(status: status, refreshPreview: false)
            } catch {
                guard !Task.isCancelled, let self, generation == self.volumeUpdateGeneration else { return }
                self.volumeUpdateTask = nil
                self.alertMessage = "Failed to update volume: \(UserFacingErrorMessage.describe(error))"
            }
        }
    }

    private func syncPreviewAudio() {
        // The video decoder stays silent. One audio-only player handles both
        // embedded music and an optional companion without duplicate sound.
        previewPlayer?.volume = 0
        previewPlayer?.isMuted = true
        previewViewModel.audioPlayback.update(volume: wallpaperVolume,
            visible: previewWindowVisible && !isShuttingDown
                && (previewSelectionStore?.kind ?? .video) == .video)
    }

    func toggleAutostart(_ enabled: Bool) {
        guard canToggleAutostart else { return }
        if case .terminal = scaleControlTarget {
            terminalScaleModel?.setLaunchAtLogin(enabled)
            return
        }
        if enabled && selectedVideoURL == nil && appliedVideoURL == nil && !isLockScreenOnlyActive {
            autostartEnabled = false
            alertMessage = "Choose a video before enabling launch at login."
            return
        }

        let previous = autostartEnabled
        autostartEnabled = enabled
        guard let controller else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                let status = try await runAsync { try controller.setAutostart(enabled) }
                apply(status: status)
                recordBridgeSuccess()
                if let warning = autostartWarning(for: status) {
                    statusMessage = warning
                    alertMessage = warning
                } else {
                    statusMessage = enabled
                        ? "Launch at login enabled."
                        : "Launch at login disabled."
                    alertMessage = nil
                }
            } catch {
                autostartEnabled = previous
                recordBridgeFailure(error, context: "set-autostart")
                if bridgeFailureCount < bridgeFailureThreshold {
                    alertMessage = "Failed to update launch at login: \(UserFacingErrorMessage.describe(error))"
                }
            }
        }
    }

    func toggleBlendInterpolation(_ enabled: Bool) {
        guard canToggleBlendInterpolation else { return }
        let previous = blendInterpolationEnabled
        blendInterpolationEnabled = enabled
        guard let controller else { return }
        isBusy = true
        isPreparingBlendInterpolation = enabled
        statusMessage = enabled ? "Preparing blended video frames…" : "Restoring original video frames…"
        blendInterpolationTask = Task {
            defer { isBusy = false; isPreparingBlendInterpolation = false; blendInterpolationTask = nil }
            do {
                if enabled, !hasInstalledWallpaperSessionForControls, let source = selectedVideoURL {
                    _ = try await VideoFrameBlendCache(appSupportURL: appSupportDirectoryURL).prepare(source)
                }
                let status = try await controller.setInterpolation(enabled)
                apply(status: status)
                recordBridgeSuccess()
                configurePreview(for: selectedVideoURL)
                statusMessage = enabled
                    ? "Blend interpolation enabled."
                    : "Blend interpolation disabled."
                alertMessage = nil
            } catch {
                blendInterpolationEnabled = previous
                if error is CancellationError {
                    statusMessage = "Frame blending cancelled."
                } else {
                    alertMessage = "Failed to update interpolation: \(UserFacingErrorMessage.describe(error))"
                }
            }
        }
    }

    func cancelBlendInterpolation() { blendInterpolationTask?.cancel() }

    func togglePauseOnFullscreen(_ enabled: Bool) {
        guard canTogglePauseOnFullscreen else { return }
        if case .terminal = scaleControlTarget {
            terminalScaleModel?.setPauseOnFullscreen(enabled)
            return
        }

        let previous = pauseOnFullscreenEnabled
        pauseOnFullscreenEnabled = enabled
        guard let controller else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                let status = try await runAsync { try controller.setPauseOnFullscreen(enabled) }
                apply(status: status)
                recordBridgeSuccess()
                statusMessage = enabled
                    ? "Auto-pause on fullscreen enabled."
                    : "Auto-pause on fullscreen disabled."
                alertMessage = nil
            } catch {
                pauseOnFullscreenEnabled = previous
                recordBridgeFailure(error, context: "set-fullscreen-pause")
                if bridgeFailureCount < bridgeFailureThreshold {
                    alertMessage = "Failed to update fullscreen policy: \(UserFacingErrorMessage.describe(error))"
                }
            }
        }
    }

    func toggleShowOnLockScreen(_ enabled: Bool) {
        guard canToggleShowOnLockScreen, let controller else { return }
        let previous = showOnLockScreenEnabled
        showOnLockScreenEnabled = enabled
        pendingLockScreenPlayback = enabled
        guard lockScreenPlaybackTask == nil else { return }
        isUpdatingLockScreenPlayback = true
        isBusy = true
        lockScreenPlaybackTask = Task {
            var confirmed = previous
            defer {
                lockScreenPlaybackTask = nil
                isUpdatingLockScreenPlayback = false
                isBusy = false
            }
            while let requested = pendingLockScreenPlayback {
                pendingLockScreenPlayback = nil
                do {
                    // The platform performs filesystem/provider operations.
                    // Keep those off Main Actor and serialize rapid toggles;
                    // an old response must not replace the user's latest choice.
                    let status = try await Task.detached(priority: .userInitiated) {
                        try await controller.setShowOnLockScreen(requested)
                    }.value
                    confirmed = (status.config.show_on_lock_screen ?? true)
                    apply(status: status)
                    recordBridgeSuccess()
                    if pendingLockScreenPlayback == nil {
                        showOnLockScreenEnabled = (status.config.show_on_lock_screen ?? true)
                        statusMessage = requested
                            ? "AuraFlow Lock Screen playback enabled."
                            : "Lock Screen disabled; your previous wallpaper restored."
                        alertMessage = nil
                    }
                } catch {
                    if pendingLockScreenPlayback == nil {
                        showOnLockScreenEnabled = confirmed
                        recordBridgeFailure(error, context: "set-lock-screen")
                        if bridgeFailureCount < bridgeFailureThreshold {
                            alertMessage = "Failed to update Lock Screen: \(UserFacingErrorMessage.describe(error))"
                        }
                    }
                }
            }
        }
    }

    func previewLockScreenTransition() {
        guard canPreviewLockScreen, let controller else { return }

        Task {
            isBusy = true
            isLockScreenPreviewActive = true
            defer {
                isLockScreenPreviewActive = false
                isBusy = false
            }

            do {
                _ = try await runAsync {
                    try controller.beginLockScreenPreview()
                }
                try await Task.sleep(nanoseconds: 1_500_000_000)
                let status = try await runAsync {
                    try controller.endLockScreenPreview()
                }
                apply(status: status, refreshPreview: false)
                recordBridgeSuccess()
                statusMessage = "No-flash layer test completed."
                alertMessage = nil
            } catch {
                _ = try? await runAsync {
                    try controller.endLockScreenPreview()
                }
                recordBridgeFailure(error, context: "preview-lock-screen")
                if bridgeFailureCount < bridgeFailureThreshold {
                    alertMessage = "Lock Screen preview failed: \(UserFacingErrorMessage.describe(error))"
                }
            }
        }
    }

    func startSystemScreenSaver() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        task.arguments = ["displaysleepnow"]
        do {
            try task.run()
            task.waitUntilExit()
        } catch {
            alertMessage =
                "macOS could not start the Lock Screen test."
            return
        }
        guard task.terminationStatus == 0 else {
            alertMessage =
                "macOS did not accept the Lock Screen test request."
            return
        }
        statusMessage = "Lock Screen test started. Unlock the Mac manually to return."
        alertMessage = nil
    }

    func setScaleMode(_ mode: WallpaperScaleMode) {
        guard canToggleScaleMode else { return }
        let target = scaleControlTarget
        scaleModeUpdateGeneration &+= 1
        let generation = scaleModeUpdateGeneration
        scaleModeUpdateTask?.cancel()
        scaleModeUpdateTask = nil
        requestedVideoScaleMode = nil
        if case .terminal = target {
            alertMessage = nil
            terminalScaleModel?.setScaleMode(TerminalScaleMode(rawValue: mode.rawValue) ?? .fill)
            return
        }
        guard case .video = target, let controller else { return }
        let previous = scaleMode
        requestedVideoScaleMode = mode
        scaleMode = mode
        scaleModeUpdateTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if generation == scaleModeUpdateGeneration {
                    requestedVideoScaleMode = nil
                    scaleModeUpdateTask = nil
                }
            }
            do {
                let status = try await controller.setScaleMode(mode)
                try Task.checkCancellation()
                guard generation == scaleModeUpdateGeneration, scaleControlTarget == target else { return }
                // A scale update must retain the selected preview source, even
                // when it differs from the installed wallpaper.
                apply(status: status, refreshPreview: false)
                recordBridgeSuccess()
                statusMessage = "Scale mode: \(mode.title)."
                alertMessage = nil
            } catch is CancellationError {
                return
            } catch {
                guard generation == scaleModeUpdateGeneration, scaleControlTarget == target else { return }
                scaleMode = previous
                recordBridgeFailure(error, context: "set-scale")
                if bridgeFailureCount < bridgeFailureThreshold {
                    alertMessage = "Failed to update scale mode: \(UserFacingErrorMessage.describe(error))"
                }
            }
        }
    }

    func refreshMonitoring() {
        Task {
            await refreshMonitoringSnapshot(surfaceErrors: true)
        }
    }

    func openSettings() {
        closeDownloadedWallpapers()
        closeMonitoring()
        closeTerminalWallpaper()
        isSettingsOpen = true
    }

    func closeSettings() {
        isSettingsOpen = false
    }

    func setWallpaperEffect<Value>(_ key: WritableKeyPath<WallpaperEffectsSettings, Value>, _ value: Value) {
        var settings = wallpaperEffects
        settings[keyPath: key] = value
        saveWallpaperEffects(settings)
    }

    /// One click turns an effect on, the next turns it off.
    func toggleWallpaperEffect(_ preset: WallpaperEffectsPreset) {
        saveWallpaperEffects(wallpaperEffects.toggling(preset))
    }

    func resetWallpaperEffects() {
        saveWallpaperEffects(WallpaperEffectsSettings())
    }

    private func saveWallpaperEffects(_ settings: WallpaperEffectsSettings) {
        let normalized = settings.normalized()
        guard normalized != wallpaperEffects else { return }
        do {
            try WallpaperEffectsStore(appSupportURL: appSupportDirectoryURL).save(normalized)
            wallpaperEffects = normalized
        } catch {
            alertMessage = "Could not save wallpaper effects: \(UserFacingErrorMessage.describe(error))"
        }
    }

    func openMonitoring() {
        closeDownloadedWallpapers()
        closeSettings()
        closeTerminalWallpaper()
        isMonitoringOpen = true
        monitoringSnapshot = nil
        monitoringErrorMessage = nil
        startMonitoringLoop()
    }

    func closeMonitoring() {
        isMonitoringOpen = false
        monitoringTask?.cancel()
        monitoringTask = nil
    }

    func openTerminalWallpaper() {
        isCatalogOpen = false
        selectedCatalogWallpaper = nil
        closeDownloadedWallpapers()
        closeSettings()
        closeMonitoring()
        isTerminalWallpaperOpen = true
    }

    func closeTerminalWallpaper() {
        isTerminalWallpaperOpen = false
    }

    func setOptimizationEnabled(_ enabled: Bool) {
        optimizationEnabled = enabled
        persistOptimizationSettings()
    }

    func setOptimizationAllowAV1Passthrough(_ enabled: Bool) {
        optimizationAllowAV1Passthrough = enabled
        persistOptimizationSettings()
    }

    func setOptimizationTranscodeH264ToHEVC(_ enabled: Bool) {
        optimizationTranscodeH264ToHEVC = enabled
        persistOptimizationSettings()
    }

    func setOptimizationForceSoftwareAV1Encode(_ enabled: Bool) {
        if enabled && !optimizationHardwareAV1DecodeAvailable {
            optimizationForceSoftwareAV1Encode = false
            statusMessage = "AV1 force encode unavailable: no hardware AV1 decode."
            return
        }
        optimizationForceSoftwareAV1Encode = enabled
        persistOptimizationSettings()
    }

    func setOptimizationProfile(_ profile: OptimizationProfile) {
        optimizationProfile = profile
        persistOptimizationSettings()
    }

    func clearCache() {
        if let cacheClearTask, !cacheClearTask.isCancelled {
            return
        }
        cancelLocalWallpaperImport()

        cacheClearTask = Task {
            isBusy = true
            defer {
                isBusy = false
                cacheClearTask = nil
            }

            do {
                cacheGeneration &+= 1
                catalogRefreshTask?.cancel()
                catalogLoadMoreTask?.cancel()
                catalogSearchTask?.cancel()
                catalogSearchProgressTask?.cancel()
                catalogSearchProgressTask = nil
                catalogDownloadTask?.cancel()
                catalogDownloadID = nil
                let refreshTask = catalogRefreshTask
                let loadMoreTask = catalogLoadMoreTask
                let searchTask = catalogSearchTask
                let downloadTask = catalogDownloadTask
                await refreshTask?.value
                await loadMoreTask?.value
                await searchTask?.value
                await downloadTask?.value

                let runtime = WallpaperRuntimeStore(appSupportURL: appSupportDirectoryURL)
                let installedSource = isLockScreenOnlyActive ? runtime.loadLockScreenOnlySource() : appliedVideoURL
                let appliedVideoIsManaged = hasInstalledWallpaperSessionForControls
                    && (installedSource.map(isManagedCacheURL) ?? false)
                let pendingPreviewIsManaged = pendingPreviewVideoURL.map(isManagedCacheURL) ?? false

                // A downloaded wallpaper can still be the active source. Stop
                // it before deleting the file, otherwise the daemon keeps the
                // item alive and the cache appears to survive the cleanup.
                if appliedVideoIsManaged {
                    // Clearing the active managed wallpaper also clears any
                    // preview layer; otherwise `apply(status:)` intentionally
                    // keeps a pending preview alive.
                    pendingPreviewVideoURL = nil
                } else if pendingPreviewIsManaged {
                    pendingPreviewVideoURL = nil
                }
                if appliedVideoIsManaged {
                    guard let controller else {
                        throw NativeWallpaperControllerError.unavailable(
                            "Cannot clear the active downloaded wallpaper while the wallpaper runtime is unavailable."
                        )
                    }
                    let status = try await controller.clearWallpaper()
                    apply(status: status)
                    recordBridgeSuccess()
                } else if pendingPreviewIsManaged {
                    configurePreview(for: selectedVideoURL)
                }

                catalogAudioMetadata.clear()
                try await catalogPreviewPipeline.clear()
                try await catalogRepository.clearCache()
                try clearOptimizedVideoCache()
                try clearRuntimePreviewCache()
                try clearFrameBlendCache()
                AdaptiveContrastAnalyzer.clearCache()
                URLCache.shared.removeAllCachedResponses()
                CatalogPreviewImageLoader.clearCache()

                downloadedCatalogWallpapers = []

                catalogWallpapers = []
                catalogSearchResults = []
                pendingCatalogSearchResults = []
                lastCatalogPaginationTriggerID = nil
                catalogHasMoreWallpapers = true
                selectedCatalogWallpaper = nil
                lastCatalogRefreshAt = nil
                statusMessage = "Cache and downloaded wallpapers cleared."
                alertMessage = nil
            } catch {
                alertMessage = "Failed to clear cache: \(UserFacingErrorMessage.describe(error))"
            }
        }
    }

    private func cancelLocalWallpaperImport() {
        localWallpaperImportGeneration &+= 1
        localWallpaperImportTask?.cancel()
        localWallpaperImportTask = nil
    }

    func preview() {
        configurePreview(for: selectedVideoURL)
    }

    private func currentOptimizationSettings() -> VideoOptimizationSettings {
        VideoOptimizationSettings(
            enabled: optimizationEnabled,
            allowAV1PassthroughOnHardwareDecode: optimizationAllowAV1Passthrough,
            transcodeH264ToHEVC: optimizationTranscodeH264ToHEVC,
            forceSoftwareAV1Encode: (
                optimizationForceSoftwareAV1Encode
                && optimizationHardwareAV1DecodeAvailable
            ),
            profile: optimizationProfile
        )
    }

    private func applyOptimizationSettings(_ settings: VideoOptimizationSettings) {
        optimizationEnabled = settings.enabled
        optimizationAllowAV1Passthrough = settings.allowAV1PassthroughOnHardwareDecode
        optimizationTranscodeH264ToHEVC = settings.transcodeH264ToHEVC
        optimizationForceSoftwareAV1Encode = (
            settings.forceSoftwareAV1Encode && optimizationHardwareAV1DecodeAvailable
        )
        optimizationProfile = settings.profile
    }

    private func persistOptimizationSettings() {
        optimizationStore.save(currentOptimizationSettings())
    }

    private func prepareVideoURLForPlayback(_ sourceURL: URL) async throws -> (url: URL, summary: String?) {
        if WallpaperMediaKind.forURL(sourceURL).isStaticImage {
            return (sourceURL.standardizedFileURL, nil)
        }
        var settings = currentOptimizationSettings()
        if !settings.enabled {
            // Disabling optional optimization must not disable mandatory
            // playback compatibility. Preserve compatible H.264/HEVC files,
            // but still convert WebM/VP8/VP9 and unsupported AV1.
            guard await optimizer.requiresMandatoryCompatibility(inputURL: sourceURL) else {
                return (sourceURL.standardizedFileURL, nil)
            }
            settings.enabled = true
            settings.transcodeH264ToHEVC = false
            settings.forceSoftwareAV1Encode = false
            settings.profile = .quality
        }

        optimizationInProgress = true
        optimizationProgress = 0
        optimizationLabel = "Preparing optimization..."
        defer {
            optimizationInProgress = false
            optimizationProgress = 0
            optimizationLabel = nil
        }

        let result = try await optimizer.optimizeIfNeeded(
            inputURL: sourceURL,
            settings: settings,
            progress: { [weak self] progress in
                Task { @MainActor [weak self] in
                    let value = min(max(progress, 0), 1)
                    self?.optimizationProgress = value
                    let percent = Int((value * 100).rounded())
                    self?.optimizationLabel = "Optimizing video: \(percent)%"
                }
            }
        )

        let soundtrack = WallpaperAudioAttachment.source(for: sourceURL)
        if soundtrack != sourceURL && result.outputURL.standardizedFileURL != sourceURL.standardizedFileURL {
            try WallpaperAudioAttachment.install(soundtrack, for: result.outputURL)
        }

        switch result.decision {
        case .passthrough(let reason):
            return (result.outputURL, reason)
        case .transcode(let reason):
            let summary: String
            if result.fromCache {
                summary = "Using cached optimized video. \(reason)"
            } else {
                summary = "Video optimized for macOS playback. \(reason)"
            }
            return (result.outputURL, summary)
        }
    }

    private func prepareCatalogVideoURLForPlayback(_ sourceURL: URL) async throws -> (url: URL, summary: String?) {
        if WallpaperMediaKind.forURL(sourceURL).isStaticImage {
            return (sourceURL.standardizedFileURL, nil)
        }

        if isNativePlaybackContainer(sourceURL),
           !(await optimizer.requiresMandatoryCompatibility(inputURL: sourceURL)) {
            return (sourceURL.standardizedFileURL, nil)
        }

        var settings = currentOptimizationSettings()
        settings.enabled = true
        // Catalog application should not transcode an otherwise playable
        // H.264 source just because the global optimization preference is on.
        // This flag still leaves WebM/MKV/GIF compatibility conversion active.
        settings.transcodeH264ToHEVC = false

        let result = try await optimizer.optimizeIfNeeded(
            inputURL: sourceURL,
            settings: settings,
            progress: { _ in }
        )

        let outputIsPlayable: Bool
        if WallpaperMediaKind.forURL(result.outputURL).isStaticImage {
            outputIsPlayable = true
        } else {
            outputIsPlayable = await isPreviewPlayableVideo(at: result.outputURL)
        }
        guard outputIsPlayable else {
            throw URLError(.cannotDecodeContentData)
        }

        let soundtrack = WallpaperAudioAttachment.source(for: sourceURL)
        if soundtrack != sourceURL && result.outputURL.standardizedFileURL != sourceURL.standardizedFileURL {
            try WallpaperAudioAttachment.install(soundtrack, for: result.outputURL)
        }

        switch result.decision {
        case .passthrough(let reason):
            return (result.outputURL, reason)
        case .transcode(let reason):
            let summary = result.fromCache
                ? "Using cached compatible wallpaper. \(reason)"
                : "Wallpaper converted for macOS playback. \(reason)"
            return (result.outputURL, summary)
        }
    }

    private func prepareLockScreenVideoURLForPlayback(_ sourceURL: URL) async throws -> (url: URL, summary: String?) {
        // The native Lock Screen bridge prepares a still frame with avconvert.
        // Catalog files and non-native containers must therefore go through
        // the compatibility path first; passing a raw WebM/MKV/GIF here makes
        // Lock fail even when the same source already has a usable preview.
        if WallpaperMediaKind.forURL(sourceURL).isStaticImage {
            return (sourceURL.standardizedFileURL, nil)
        }

        if isManagedCacheURL(sourceURL) || !isNativePlaybackContainer(sourceURL) {
            return try await prepareCatalogVideoURLForPlayback(sourceURL)
        }

        // Native MP4/MOV/M4V files are already valid inputs for AVPlayer and
        // the Aerial installer. Do not run the user's optional desktop
        // optimization pass on the Lock button: that pass can transcode a
        // large file before Aerial even gets a chance to use its own cached
        // HEVC preparation. The background Lock Screen warm-up handles the
        // provider-specific conversion ahead of time.
        return (sourceURL.standardizedFileURL, nil)
    }

    func apply(
        status: ControlStatus,
        refreshPreview: Bool = true,
        backgroundUpdate: Bool = false,
        reportAutostartWarning: Bool = true
    ) {
        let hasConfiguredVideo = !status.config.video_path.isEmpty
        let paused = status.paused ?? false
        let effectiveRunning = statusIndicatesActivePlayback(status)
        let lockScreenOnlyActive = status.lock_screen_only == true
            || (
                status.lock_screen_only == nil
                    && !status.running
                    && !paused
                    && status.health?.available == true
                    && status.health?.suspicious != true
            )
        let pauseSourceURL: URL?
        if lockScreenOnlyActive {
            // Lock Screen-only keeps the Desktop video_path intact. The
            // selected preview/source is the useful media identity for this
            // route; otherwise a previous Desktop image could hide a paused
            // Lock Screen video (or vice versa).
            pauseSourceURL = status.lock_screen_source.map { URL(fileURLWithPath: $0) } ?? selectedVideoURL ?? appliedVideoURL
        } else if hasConfiguredVideo {
            pauseSourceURL = URL(fileURLWithPath: status.config.video_path)
        } else {
            pauseSourceURL = appliedVideoURL ?? selectedVideoURL
        }
        let pauseSourceIsStatic = pauseSourceURL.map {
            WallpaperMediaKind.forURL($0).isStaticImage
        } ?? false
        Self.setIfChanged(&isRunning, to: status.running)
        Self.setIfChanged(&isPlaybackActive, to: effectiveRunning)
        Self.setIfChanged(
            &isPlaybackPaused,
            to: paused
                && (hasConfiguredVideo || lockScreenOnlyActive)
                && !pauseSourceIsStatic
                && !effectiveRunning
        )
        Self.setIfChanged(
            &isLockScreenOnlyActive,
            to: lockScreenOnlyActive
        )
        let lockScreenSource = status.lock_screen_source.map { URL(fileURLWithPath: $0).standardizedFileURL }
        let separate = !lockScreenOnlyActive && status.config.show_on_lock_screen != false ? lockScreenSource : nil
        Self.setIfChanged(&separateLockScreenVideoURL, to: separate)
        Self.setIfChanged(&lockScreenOnlyVideoURL, to: lockScreenOnlyActive ? lockScreenSource : nil)
        Self.setIfChanged(&previewViewModel.playbackSpeed, to: status.config.playback_speed)
        if !isEditingVolume && volumeUpdateTask == nil {
            Self.setIfChanged(&wallpaperVolume, to: WallpaperAudioPolicy.normalized(status.config.volume ?? 0))
        }
        syncPreviewAudio()
        Self.setIfChanged(&autostartEnabled, to: status.config.autostart ?? status.autostart ?? false)
        if reportAutostartWarning, let warning = autostartWarning(for: status) {
            if backgroundUpdate {
                statusMessage = warning
            } else {
                alertMessage = warning
            }
        } else {
            if alertMessage?.hasPrefix("Launch at Login is enabled, but ") == true { alertMessage = nil }
            if statusMessage?.hasPrefix("Launch at Login is enabled, but ") == true { statusMessage = nil }
        }
        let blendChanged = blendInterpolationTask == nil
            && blendInterpolationEnabled != (status.config.blend_interpolation ?? false)
        if blendInterpolationTask == nil {
            Self.setIfChanged(&blendInterpolationEnabled, to: status.config.blend_interpolation ?? false)
        }
        Self.setIfChanged(&pauseOnFullscreenEnabled, to: status.config.pause_on_fullscreen ?? true)
        if !isUpdatingLockScreenPlayback {
            Self.setIfChanged(&showOnLockScreenEnabled, to: (status.config.show_on_lock_screen ?? true))
        }
        let previousScaleMode = scaleMode
        let resolvedScaleMode = WallpaperScaleMode(rawValue: status.config.scale_mode ?? "fill") ?? .fill
        Self.setIfChanged(&appliedVideoScaleMode, to: resolvedScaleMode)
        Self.setIfChanged(&scaleMode, to: resolvedScaleMode)
        if hasConfiguredVideo {
            let currentURL = URL(fileURLWithPath: status.config.video_path)
            let hasVideoChanged = appliedVideoURL?.path != currentURL.path
            Self.setIfChanged(&appliedVideoURL, to: currentURL)
            if pendingPreviewVideoURL == nil,
               refreshPreview && (hasVideoChanged || blendChanged || previewPlayer?.currentItem == nil || previousScaleMode != scaleMode) {
                configurePreview(for: currentURL)
            }
            if pendingPreviewVideoURL == nil {
                savePreviewSeed(for: currentURL)
            }
        } else {
            if pendingPreviewVideoURL != nil {
                _ = refreshPendingPreviewFromSavedSeedIfChanged(
                    refreshPreview: refreshPreview
                )
            }
            if pendingPreviewVideoURL == nil {
                if refreshPreviewFromSavedSeedIfNeeded(refreshPreview: refreshPreview) {
                    // Lock-only intentionally keeps config.video_path empty.
                    // Re-read the persisted preview so another AuraFlow window
                    // or a completed Lock operation cannot leave this window
                    // attached to a deleted/stale player item.
                } else if let currentURL = appliedVideoURL?.standardizedFileURL,
                   FileManager.default.fileExists(atPath: currentURL.path) {
                    if refreshPreview && previewPlayer?.currentItem == nil {
                        configurePreview(for: currentURL)
                    }
                } else {
                    Self.setIfChanged(&appliedVideoURL, to: nil)
                    configurePreview(for: nil)
                }
            }
        }
        syncPreviewPlaybackRate()
        evaluateStatusContract(status, backgroundUpdate: backgroundUpdate)
        evaluateDaemonHealth(status.health, backgroundUpdate: backgroundUpdate)
    }

    private static func setIfChanged<Value: Equatable>(_ current: inout Value, to newValue: Value) {
        guard current != newValue else { return }
        current = newValue
    }

    private func startHealthMonitor() {
        healthMonitorTask?.cancel()
        healthMonitorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                await self?.recoverPlaybackIfUnexpectedlyStopped()
            }
        }
    }

    private func autostartWarning(for status: ControlStatus) -> String? {
        guard status.config.autostart == true,
              status.config.login_wallpaper_runtime != .removed,
              status.config.login_wallpaper_runtime != .terminal,
              status.autostart_plist_exists != nil
                || status.autostart_service_loaded != nil
        else {
            return nil
        }

        if status.autostart_plist_exists == false {
            return "Launch at Login is enabled, but its LaunchAgent plist is missing."
        }
        // A saved future-login registration need not be loaded or running in
        // this session. Playback health is separate from this preference.
        return nil
    }

    /// A user action owns the runtime while it runs and shortly after: Set on
    /// Lock Screen stops the Desktop player on purpose, and Stop or Remove
    /// unload the helper. Restarting playback then would undo the action.
    private var lifecycleOwnsRuntime: Bool {
        if isBusy || isLifecycleBusy || isReplacingWallpaper || isReconcilingLockScreenAtLaunch
            || lifecycleViewModel.hasActiveOrPendingLifecycleOperation { return true }
        guard let ended = lifecycleViewModel.lastOperationEndedAt else { return false }
        return ended.duration(to: .now) < .seconds(8)
    }

    func recoverPlaybackIfUnexpectedlyStopped() async {
        guard !isShuttingDown else { return }
        guard let controller else { return }
        guard !lifecycleOwnsRuntime else {
            unexpectedStopPolls = 0
            return
        }
        guard !isHealthCheckInProgress else { return }

        isHealthCheckInProgress = true
        defer { isHealthCheckInProgress = false }

        do {
            let status = try await runAsync { try controller.status() }
            // A user action that started during the read owns the result.
            guard !lifecycleOwnsRuntime else {
                unexpectedStopPolls = 0
                return
            }
            let hasVideo = !status.config.video_path.isEmpty
            let paused = status.paused ?? false
            // Lock Screen-only playback has no Desktop player to restart.
            let lockScreenOnly = status.lock_screen_only == true || isLockScreenOnlyActive
            // The first stopped reading is applied to the view, which then
            // shows playback stopped; the pending count still remembers it.
            let wasPlaying = isRunning || unexpectedStopPolls > 0
            let looksStopped = wasPlaying && !status.running && !paused && hasVideo && !lockScreenOnly
            unexpectedStopPolls = looksStopped ? unexpectedStopPolls + 1 : 0
            // One stale read is not a crash: require two polls in a row.
            let shouldRecover = looksStopped && unexpectedStopPolls >= 2
            apply(status: status, refreshPreview: false, backgroundUpdate: true)

            let healthSuspicious = status.health?.suspicious ?? false
            let shouldRecoverSuspiciousDaemon = (
                isRunning
                && status.running
                && !paused
                && hasVideo
                && healthSuspicious
                && daemonSuspiciousPolls >= daemonSuspiciousThreshold
            )

            if shouldRecover || shouldRecoverSuspiciousDaemon {
                unexpectedStopPolls = 0
                let recoveredStatus = try await runAsync {
                    try await controller.start(videoURL: nil, speed: nil)
                }
                apply(status: recoveredStatus, refreshPreview: false, backgroundUpdate: true)
                recordBridgeSuccess()
                if shouldRecoverSuspiciousDaemon {
                    statusMessage = "Daemon recovered from suspicious state."
                } else {
                    statusMessage = "Playback recovered after interruption."
                }
                alertMessage = nil
            }
        } catch {
            recordBridgeFailure(error, context: "background-health", surface: false)
        }
    }

    private func startMonitoringLoop() {
        monitoringTask?.cancel()
        monitoringTask = Task { [weak self] in
            guard let self else { return }
            await self.refreshMonitoringSnapshot(surfaceErrors: false)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard self.isMonitoringOpen else { return }
                await self.refreshMonitoringSnapshot(surfaceErrors: false)
            }
        }
    }

    private func refreshMonitoringSnapshot(surfaceErrors: Bool) async {
        guard !isShuttingDown else { return }
        guard isMonitoringOpen else { return }
        if isMonitoringRefreshing {
            return
        }

        isMonitoringRefreshing = true
        defer { isMonitoringRefreshing = false }

        do {
            let terminalSnapshot = terminalMonitoringSnapshot
            let controller = controller
            let snapshot = try await runAsync {
                if let terminal = terminalSnapshot() { return terminal }
                guard let controller else {
                    throw TerminalWallpaperControllerError.unavailable("Native wallpaper runtime unavailable.")
                }
                return WallpaperMonitoringSnapshot(metrics: try controller.metrics())
            }
            guard isMonitoringOpen, !isShuttingDown else { return }
            monitoringSnapshot = snapshot
            monitoringErrorMessage = nil
        } catch {
            monitoringSnapshot = nil
            monitoringErrorMessage = UserFacingErrorMessage.describe(error)
            if surfaceErrors {
                alertMessage = "Failed to refresh monitoring: \(UserFacingErrorMessage.describe(error))"
            }
        }
    }

    private func loadCatalogFromCache() async {
        let result = await catalogRepository.loadCatalogCache()
        if let cached = result.wallpapers, !cached.isEmpty {
            catalogViewModel.replaceCatalogForDisplay(
                with: cached,
                hasMoreRemotePages: true
            )
        }
        if let warningMessage = result.persistenceStatus.warningMessage {
            statusMessage = warningMessage
        }
    }

    private func loadDownloadedCatalogWallpapers() {
        let result = catalogRepository.loadDownloadedWallpapers(
            preserving: downloadedCatalogWallpapers
        )
        downloadedCatalogWallpapers = result.wallpapers
        if let warningMessage = result.persistenceStatus.warningMessage {
            alertMessage = warningMessage
            statusMessage = warningMessage
        }
    }

    private func refreshCatalogIfNeeded(force: Bool = false) {
        if catalogRefreshTask != nil {
            return
        }
        if !force,
           let lastCatalogRefreshAt,
           Date().timeIntervalSince(lastCatalogRefreshAt) < 60 * 60 * 6 {
            return
        }

        catalogRefreshTask = Task { [weak self] in
            guard let self else { return }
            catalogIsRefreshing = true
            catalogViewModel.hasMoreMusicWallpapers = true
            catalogViewModel.loadMoreFailed = false
            catalogViewModel.automaticPaginationPaused = false
            defer {
                catalogIsRefreshing = false
                catalogRefreshTask = nil
            }

            do {
                let refreshResult = try await catalogRepository.refreshCatalog { [weak self] partial in
                    guard let self else { return }
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        self.catalogViewModel.replaceCatalogForDisplay(
                            with: partial,
                            hasMoreRemotePages: true
                        )
                        if let selectedCatalogWallpaper = self.selectedCatalogWallpaper {
                            self.selectedCatalogWallpaper = partial.first(where: { $0.id == selectedCatalogWallpaper.id })
                        }
                    }
                }
                guard !Task.isCancelled else { return }
                let fetched = refreshResult.wallpapers
                catalogViewModel.hasMoreMusicWallpapers = await catalogRepository.hasMoreMusicCatalogPages()
                guard !Task.isCancelled else { return }
                guard !fetched.isEmpty else {
                    catalogViewModel.replaceCatalogForDisplay(
                        with: [],
                        hasMoreRemotePages: false
                    )
                    selectedCatalogWallpaper = nil
                    statusMessage = "Wallpaper catalog returned no wallpapers."
                    lastCatalogRefreshAt = Date()
                    return
                }
                catalogViewModel.replaceCatalogForDisplay(
                    with: fetched,
                    hasMoreRemotePages: true
                )
                lastCatalogPaginationTriggerID = nil
                if let selectedCatalogWallpaper {
                    self.selectedCatalogWallpaper = fetched.first(where: { $0.id == selectedCatalogWallpaper.id })
                }
                statusMessage = refreshResult.persistenceStatus.warningMessage
                alertMessage = refreshResult.persistenceStatus.warningMessage
                lastCatalogRefreshAt = Date()
            } catch {
                guard !Task.isCancelled else { return }
                if catalogWallpapers.isEmpty {
                    selectedCatalogWallpaper = nil
                }
                statusMessage = "Wallpaper catalog unavailable: \(UserFacingErrorMessage.describe(error))"
            }
        }
    }

    private func loadNextCatalogPage() {
        let musicOnly = catalogViewModel.showsMusicOnly
        let group = selectedCatalogGroup
        let query = catalogSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let visibleBefore = Set(filteredCatalogWallpapers.map(\.id))
        catalogLoadMoreTask = Task { [weak self] in
            guard let self else { return }
            catalogIsLoadingMore = true
            catalogViewModel.loadMoreFailed = false
            defer {
                catalogIsLoadingMore = false
                catalogLoadMoreTask = nil
            }

            do {
                // A filtered page can add no visible cards (silent candidates,
                // duplicates, or another category). Advance a few pages without
                // depending on the same trailing card appearing a second time.
                for _ in 0..<3 {
                    try Task.checkCancellation()
                    guard selectedCatalogWallpaper == nil,
                          catalogViewModel.showsMusicOnly == musicOnly,
                          selectedCatalogGroup == group,
                          catalogSearchText.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
                    if !query.isEmpty {
                        guard catalogViewModel.loadNextSearchPage() else { return }
                    } else if !catalogViewModel.loadNextDeferredPage() {
                        // Initial refresh owns the providers' cursors. Expanding
                        // local cards is safe, advancing those cursors is not.
                        guard !catalogIsRefreshing else {
                            lastCatalogPaginationTriggerID = nil
                            return
                        }
                        let result = try await catalogRepository.loadNextCatalogPage(
                            existing: catalogWallpapers, musicOnly: musicOnly
                        )
                        try Task.checkCancellation()
                        catalogViewModel.appendCatalogPage(
                            mergedWallpapers: result.wallpapers,
                            hasMoreRemotePages: result.hasMore,
                            musicOnly: musicOnly
                        )
                        if let warningMessage = result.persistenceStatus.warningMessage {
                            statusMessage = warningMessage
                        }
                    }
                    if filteredCatalogWallpapers.contains(where: { !visibleBefore.contains($0.id) })
                        || !catalogViewModel.canLoadMore { return }
                }
                // Keep retrying under explicit user control after three empty
                // pages; broken sites must not create an automatic request loop.
                catalogViewModel.automaticPaginationPaused = true
            } catch {
                guard !Task.isCancelled else { return }
                lastCatalogPaginationTriggerID = nil
                catalogViewModel.loadMoreFailed = true
                catalogViewModel.automaticPaginationPaused = true
                statusMessage = "More wallpapers could not be loaded: \(UserFacingErrorMessage.describe(error))"
            }
        }
    }

    private func scheduleCatalogSearch(for rawQuery: String) {
        catalogSearchGeneration &+= 1
        let generation = catalogSearchGeneration
        catalogSearchTask?.cancel()
        catalogSearchProgressTask?.cancel()
        catalogSearchProgressTask = nil
        pendingCatalogSearchResults = []
        catalogSearchResults = []
        lastCatalogPaginationTriggerID = nil
        resetCatalogPreviewViewport()
        Task { await catalogPreviewPipeline.cancelPending() }

        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else {
            catalogIsSearching = false
            catalogSearchTask = nil
            if query.isEmpty, isCatalogOpen {
                refreshCatalogIfNeeded()
            }
            return
        }

        // Search must not sit behind a provider-wide refresh or continuously
        // mutate the browsing grid while the user is interacting with it.
        catalogRefreshTask?.cancel()
        mergeDownloadedCatalogSearchMatches(for: query)

        catalogSearchTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 180_000_000)
                guard let self, !Task.isCancelled,
                      generation == catalogSearchGeneration else { return }
                catalogIsSearching = true
                defer {
                    if generation == catalogSearchGeneration {
                        catalogIsSearching = false
                        catalogSearchTask = nil
                    }
                }

                let result = try await catalogRepository.searchCatalog(
                    query: query,
                    existing: [],
                    progress: { [weak self] partial in
                        guard let self else { return }
                        await MainActor.run {
                            self.queueCatalogSearchProgress(
                                partial,
                                generation: generation,
                                query: query
                            )
                        }
                    }
                )
                guard !Task.isCancelled,
                      generation == catalogSearchGeneration,
                      catalogSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
                        .localizedCaseInsensitiveCompare(query) == .orderedSame else {
                    return
                }
                catalogSearchProgressTask?.cancel()
                catalogSearchProgressTask = nil
                flushCatalogSearchProgress(generation: generation, query: query)
                mergeCatalogSearchResults(result.wallpapers)
                if let warningMessage = result.persistenceStatus.warningMessage {
                    statusMessage = warningMessage
                }
            } catch is CancellationError {
                return
            } catch {
                guard let self, generation == self.catalogSearchGeneration else { return }
                // Local case-insensitive substring matches remain available if
                // the remote source is temporarily unreachable.
            }
        }
    }

    private func queueCatalogSearchProgress(
        _ additions: [CatalogWallpaper],
        generation: Int,
        query: String
    ) {
        guard generation == catalogSearchGeneration,
              catalogSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
                .localizedCaseInsensitiveCompare(query) == .orderedSame else {
            return
        }

        pendingCatalogSearchResults = CatalogWallpaperMerge.combining(pendingCatalogSearchResults, additions)
        guard catalogSearchProgressTask == nil else { return }

        catalogSearchProgressTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 175_000_000)
            guard let self, !Task.isCancelled else { return }
            catalogSearchProgressTask = nil
            flushCatalogSearchProgress(generation: generation, query: query)
        }
    }

    private func flushCatalogSearchProgress(generation: Int, query: String) {
        guard generation == catalogSearchGeneration,
              catalogSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
                .localizedCaseInsensitiveCompare(query) == .orderedSame else {
            pendingCatalogSearchResults = []
            return
        }
        let additions = pendingCatalogSearchResults
        pendingCatalogSearchResults = []
        mergeCatalogSearchResults(additions)
    }

    private func mergeCatalogSearchResults(_ additions: [CatalogWallpaper]) {
        catalogViewModel.appendSearchResults(additions)
    }

    private func scheduleCatalogPreviewViewportUpdate() {
        catalogPreviewViewportTask?.cancel()
        catalogPreviewViewportTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard let self, !Task.isCancelled else { return }
            self.applyCatalogPreviewViewport()
        }
    }

    private func applyCatalogPreviewViewport() {
        // Preview metadata is intentionally demand-driven. This method remains
        // as a safe cancellation boundary for existing callers after a page or
        // download changes, but it must never start work for a whole viewport.
        Task { [catalogPreviewPipeline] in
            await catalogPreviewPipeline.cancelPending()
        }
    }

    private func resetCatalogPreviewViewport() {
        catalogPreviewViewportTask?.cancel()
        catalogPreviewViewportTask = nil
        visibleCatalogPreviewIDs.removeAll()
        previousCatalogPreviewCenterIndex = nil
    }

    private func mergeDownloadedCatalogSearchMatches(for query: String) {
        var seen = Set(catalogSearchResults.map(\.id))
        let additions = downloadedCatalogWallpapers.compactMap { wallpaper -> CatalogWallpaper? in
            guard WallpaperSearchMatcher.matches(
                query: query,
                fields: [
                    wallpaper.title,
                    wallpaper.category,
                    wallpaper.attribution,
                    wallpaper.wallpaperID,
                    wallpaper.localURL.lastPathComponent,
                    wallpaper.sourcePageURL?.absoluteString ?? "",
                ]
            ), seen.insert(wallpaper.wallpaperID).inserted else {
                return nil
            }
            return CatalogWallpaper(
                id: wallpaper.wallpaperID,
                title: wallpaper.title,
                category: wallpaper.category,
                attribution: wallpaper.attribution,
                previewImageURL: wallpaper.effectivePreviewURL,
                sourcePageURL: wallpaper.sourcePageURL,
                sources: [CatalogVideoSource(url: wallpaper.localURL, width: 0, height: 0)],
                hasMusic: wallpaper.hasMusic,
                soundtrackID: wallpaper.soundtrackID
            )
        }
        guard !additions.isEmpty else { return }
        catalogViewModel.appendSearchResults(additions)
    }

    private func downloadCatalogVideo(for wallpaper: CatalogWallpaper, progress: @escaping CatalogDownloadProgress.Handler) async throws -> URL {
        try Task.checkCancellation()
        if let existingURL = catalogRepository.reusableDownloadedWallpaperURL(
            for: wallpaper.id,
            in: downloadedCatalogWallpapers
        ) {
            return try await catalogDownloadService.attachSoundtrackIfNeeded(wallpaper, to: existingURL)
        }

        let lease = await catalogPreviewPipeline.beginForegroundDownload(for: wallpaper.id)
        let startedAt = Date()
        do {
            let resolveStartedAt = Date()
            var media = try await catalogPreviewPipeline.resolvedMediaForForegroundDownload(wallpaper)
            let resolveMilliseconds = Int(Date().timeIntervalSince(resolveStartedAt) * 1_000)
            catalogTransferLogger.info(
                "provider=\(media.provider, privacy: .public) stage=resolved elapsed_ms=\(resolveMilliseconds)"
            )

            let localURL: URL
            do {
                catalogTransferLogger.info(
                    "provider=\(media.provider, privacy: .public) stage=transfer-start route=original"
                )
                localURL = try await catalogDownloadService.download(
                    wallpaper,
                    preferredSources: media.originalSources,
                    allowProviderFallbackAfterStaleRoute: false,
                    progress: progress
                )
            } catch {
                guard Self.catalogRouteNeedsRefresh(error) else { throw error }
                await catalogPreviewPipeline.invalidateResolvedMedia(for: wallpaper)
                media = try await catalogPreviewPipeline.resolvedMediaForForegroundDownload(wallpaper)
                localURL = try await catalogDownloadService.download(
                    wallpaper,
                    preferredSources: media.originalSources,
                    progress: progress
                )
            }

            await catalogPreviewPipeline.endForegroundDownload(lease)
            let attributes = try? FileManager.default.attributesOfItem(atPath: localURL.path)
            let bytes = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
            let elapsedMilliseconds = Int(Date().timeIntervalSince(startedAt) * 1_000)
            catalogTransferLogger.info(
                "provider=\(media.provider, privacy: .public) stage=complete bytes=\(bytes) elapsed_ms=\(elapsedMilliseconds) route=original"
            )
            return localURL
        } catch {
            await catalogPreviewPipeline.endForegroundDownload(lease)
            catalogTransferLogger.notice(
                "provider=\(wallpaper.attribution, privacy: .public) stage=failed reason=\(String(describing: type(of: error)), privacy: .public)"
            )
            throw error
        }
    }

    private static func catalogRouteNeedsRefresh(_ error: Error) -> Bool {
        guard let downloadError = error as? CatalogDownloadError else { return false }
        if case let .badStatus(_, statusCode) = downloadError {
            return statusCode == 403 || statusCode == 404
        }
        return false
    }

    private func hasUsableCatalogFile(at url: URL) -> Bool {
        catalogRepository.hasUsableCatalogFile(at: url)
    }


    private func isNativePlaybackContainer(_ url: URL) -> Bool {
        switch url.pathExtension.lowercased() {
        case "mp4", "mov", "m4v":
            return true
        default:
            return false
        }
    }

    private func optimizedVideosDirectoryURL() throws -> URL {
        let directory = appSupportDirectoryURL
            .appendingPathComponent("OptimizedVideos", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func scheduleLocalPreviewImageGeneration(
        for videoURL: URL,
        legacyWallpaperID: String?,
        wallpaperID: String
    ) {
        let request = CatalogRepository.PreviewGenerationRequest(
            videoURL: videoURL,
            legacyWallpaperID: legacyWallpaperID,
            wallpaperID: wallpaperID
        )
        let requestedCacheGeneration = cacheGeneration

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                guard let generatedURL = try await self.catalogRepository
                    .generatePreviewIfNeeded(for: request)
                else {
                    return
                }
                guard self.cacheGeneration == requestedCacheGeneration else {
                    self.catalogRepository.removeFile(at: generatedURL)
                    return
                }
                self.storeGeneratedPreview(generatedURL, wallpaperID: wallpaperID)
            } catch is CancellationError {
                return
            } catch {
                // Preview generation is optional; the video remains usable
                // without a generated thumbnail.
            }
        }
    }

    private func storeGeneratedPreview(_ previewURL: URL, wallpaperID: String) {
        let result = catalogRepository.updateGeneratedPreview(
            previewURL,
            wallpaperID: wallpaperID,
            in: downloadedCatalogWallpapers
        )
        downloadedCatalogWallpapers = result.wallpapers
        if let warningMessage = result.persistenceStatus.warningMessage {
            alertMessage = warningMessage
            statusMessage = warningMessage
        }
    }

    private func registerDownloadedCatalogWallpaper(
        for wallpaper: CatalogWallpaper,
        localURL: URL
    ) -> CatalogPersistenceStatus {
        let result = catalogRepository.registerDownloadedWallpaper(
            wallpaper,
            localURL: localURL,
            existing: downloadedCatalogWallpapers
        )
        downloadedCatalogWallpapers = result.wallpapers
        if let request = result.previewRequest {
            scheduleLocalPreviewImageGeneration(
                for: request.videoURL,
                legacyWallpaperID: request.legacyWallpaperID,
                wallpaperID: request.wallpaperID
            )
        }
        return result.persistenceStatus
    }

    func showSuccessBanner(_ message: String) {
        successBannerTask?.cancel()
        successBannerMessage = message
        alertMessage = nil
        successBannerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if self?.successBannerMessage == message {
                self?.successBannerMessage = nil
            }
        }
    }

    private func isManagedCacheURL(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        if catalogRepository.isManagedCacheURL(url) {
            return true
        }
        guard let optimizedDirectory = try? optimizedVideosDirectoryURL() else {
            return false
        }
        let optimizedPath = optimizedDirectory.standardizedFileURL.path
        return path == optimizedPath || path.hasPrefix(optimizedPath + "/")
    }

    private func clearOptimizedVideoCache() throws {
        let directory = try optimizedVideosDirectoryURL()
        let entries = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: []
        )

        for entry in entries {
            try FileManager.default.removeItem(at: entry)
        }
    }

    private func clearFrameBlendCache() throws {
        let cache = VideoFrameBlendCache(appSupportURL: appSupportDirectoryURL)
        guard FileManager.default.fileExists(atPath: cache.directory.path) else { return }
        let runtime = WallpaperRuntimeStore(appSupportURL: appSupportDirectoryURL)
        let pinned = hasInstalledWallpaperSessionForControls
            ? runtime.effectiveLockScreenSourceURL(for: runtime.loadConfig()) : nil
        let previewURL = (previewPlayer?.currentItem?.asset as? AVURLAsset)?.url
        let pinnedPaths = Set([pinned, previewURL].compactMap { $0?.resolvingSymlinksInPath().standardizedFileURL.path })
        for entry in try FileManager.default.contentsOfDirectory(at: cache.directory, includingPropertiesForKeys: nil) {
            if entry.lastPathComponent == "sources.json", !pinnedPaths.isEmpty { continue }
            if !pinnedPaths.contains(entry.resolvingSymlinksInPath().standardizedFileURL.path) {
                try FileManager.default.removeItem(at: entry)
            }
        }
    }

    private func clearRuntimePreviewCache() throws {
        // Active and paused Lock Screen generations still reference these files.
        // Removing them breaks the next lock/resume even when Desktop uses an external file.
        guard !hasInstalledWallpaperSessionForControls else { return }
        let fileManager = FileManager.default
        let entries = try fileManager.contentsOfDirectory(
            at: appSupportDirectoryURL,
            includingPropertiesForKeys: nil,
            options: []
        )

        for entry in entries {
            let name = entry.lastPathComponent
            let isGeneratedStillFrame = name == "last_frame.png"
                || name == "last_frame_source.json"
                || (name.hasPrefix("last_frame_") && name.hasSuffix(".png"))
                || name == "lock_screen_source_frame.png"
                || name == "lock_screen_source_frame.json"
            let isPreparedLockScreenCache = name == "LockScreenMediaCache"
            if isGeneratedStillFrame || isPreparedLockScreenCache {
                try fileManager.removeItem(at: entry)
            }
        }
    }

    private func selectVideoForPreview(
        _ url: URL,
        summary: String?,
        posterURL: URL? = nil,
        posterRefererURL: URL? = nil,
        posterTitle: String? = nil
    ) {
        previewSelectionStore?.selectVideo()
        cancelPreviewPreparation()
        previewViewModel.selectPendingVideo(url)
        previewViewModel.setPoster(
            url: posterURL,
            refererURL: posterRefererURL,
            title: posterTitle ?? url.deletingPathExtension().lastPathComponent
        )
        configurePreviewOrPrepare(for: url)
        savePreviewSeed(for: url)
        statusMessage = summary
        alertMessage = nil
    }

    @discardableResult
    func stageCatalogWallpaperForPreview(
        _ wallpaper: CatalogWallpaper,
        localURL: URL
    ) -> CatalogPersistenceStatus {
        let persistenceStatus = registerDownloadedCatalogWallpaper(
            for: wallpaper,
            localURL: localURL
        )
        selectVideoForPreview(
            localURL,
            summary: "Wallpaper downloaded to preview. Press Set on Both, Desktop or Lock Screen to apply it.",
            posterURL: wallpaper.previewImageURL,
            posterRefererURL: wallpaper.sourcePageURL,
            posterTitle: wallpaper.title
        )
        if let warningMessage = persistenceStatus.warningMessage {
            alertMessage = warningMessage
            statusMessage = warningMessage
        }
        return persistenceStatus
    }

    func selectLocalVideoForPreview(_ url: URL) {
        let normalizedURL = url.standardizedFileURL
        scheduleLocalWallpaperImport(for: normalizedURL)
        selectVideoForPreview(
            normalizedURL,
            summary: "Video loaded into preview. Press Set on Both, Desktop or Lock Screen to apply it.",
            posterTitle: normalizedURL.deletingPathExtension().lastPathComponent
        )
    }

    private func scheduleLocalWallpaperImport(for sourceURL: URL) {
        guard !isManagedCacheURL(sourceURL) else { return }

        localWallpaperImportTask?.cancel()
        let requestedGeneration = localWallpaperImportGeneration
        localWallpaperImportTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var copiedResult: CatalogRepository.LocalImportResult?

            do {
                copiedResult = try await catalogRepository.copyLocalWallpaper(
                    from: sourceURL,
                    existing: downloadedCatalogWallpapers
                )
                try Task.checkCancellation()
                guard requestedGeneration == localWallpaperImportGeneration else {
                    if copiedResult?.created == true {
                        catalogRepository.removeFile(at: copiedResult!.url)
                    }
                    return
                }
                if let copiedResult {
                    let persistenceStatus = registerLocalWallpaperCopy(
                        originalURL: sourceURL,
                        copiedURL: copiedResult.url
                    )
                    if let warningMessage = persistenceStatus.warningMessage {
                        alertMessage = warningMessage
                        statusMessage = warningMessage
                    }
                }
            } catch is CancellationError {
                if copiedResult?.created == true {
                    catalogRepository.removeFile(at: copiedResult!.url)
                }
            } catch {
                if copiedResult?.created == true {
                    catalogRepository.removeFile(at: copiedResult!.url)
                }
                guard requestedGeneration == localWallpaperImportGeneration else { return }
                statusMessage = "Wallpaper selected, but its copy could not be saved."
            }

            if requestedGeneration == localWallpaperImportGeneration {
                localWallpaperImportTask = nil
            }
        }
    }

    private func registerLocalWallpaperCopy(
        originalURL: URL,
        copiedURL: URL
    ) -> CatalogPersistenceStatus {
        let result = catalogRepository.registerLocalWallpaperCopy(
            originalURL: originalURL,
            copiedURL: copiedURL,
            existing: downloadedCatalogWallpapers
        )
        downloadedCatalogWallpapers = result.wallpapers
        if let request = result.previewRequest {
            scheduleLocalPreviewImageGeneration(
                for: request.videoURL,
                legacyWallpaperID: request.legacyWallpaperID,
                wallpaperID: request.wallpaperID
            )
        }
        return result.persistenceStatus
    }

    private func startWallpaper(
        using sourceURL: URL,
        statusSummary: String
    ) async throws {
        guard let controller else {
            throw NativeWallpaperControllerError.unavailable("Native wallpaper runtime unavailable.")
        }

        let prepared = isManagedCacheURL(sourceURL)
            ? try await prepareCatalogVideoURLForPlayback(sourceURL)
            : try await prepareVideoURLForPlayback(sourceURL)
        let finalStatus = try await runAsync {
            try await controller.start(videoURL: prepared.url, speed: nil)
        }

        previewViewModel.clearPendingVideo()
        apply(status: finalStatus, refreshPreview: false)
        let configuredPreviewURL = finalStatus.config.video_path.isEmpty
            ? prepared.url
            : URL(fileURLWithPath: finalStatus.config.video_path)
        if previewPlayerURL != configuredPreviewURL.standardizedFileURL {
            configurePreview(for: configuredPreviewURL)
        }
        recordBridgeSuccess()
        statusMessage = prepared.summary ?? statusSummary
        alertMessage = nil
        if showOnLockScreenEnabled {
            do {
                try await runAsync {
                    try await controller.syncLockScreenSaver()
                }
            } catch {
                alertMessage = "Wallpaper started, but Lock Screen sync failed: \(UserFacingErrorMessage.describe(error))"
            }
        }
    }

    private func resolveDownloadedCatalogWallpaperURL(_ wallpaper: DownloadedCatalogWallpaper) async throws -> URL {
        try catalogRepository.resolveDownloadedWallpaperURL(wallpaper)
    }

    private func isPreviewPlayableVideo(at url: URL) async -> Bool {
        if url.pathExtension.lowercased() == "gif" {
            return true
        }

        let asset = AVURLAsset(url: url)

        do {
            let playable = try await asset.load(.isPlayable)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            return playable && !tracks.isEmpty
        } catch {
            return false
        }
    }

    private func configurePreview(for url: URL?) {
        glassAnalysisTask?.cancel()
        glassAnalysisTask = nil
        glassRevealDeadlineTask?.cancel()
        glassRevealDeadlineTask = nil

        if let previewEndObserver {
            NotificationCenter.default.removeObserver(previewEndObserver.value)
            self.previewEndObserver = nil
        }
        if let previewStalledObserver {
            NotificationCenter.default.removeObserver(previewStalledObserver.value)
            self.previewStalledObserver = nil
        }
        previewItemStatusObservation?.invalidate()
        previewItemStatusObservation = nil

        guard let url else {
            previewViewModel.audioPlayback.stop()
            previewPlayer?.pause()
            previewPlayer = nil
            previewViewModel.beginVideo()
            previewViewModel.setPoster(url: nil, refererURL: nil, title: nil)
            return
        }

        // The new player stays hidden until it has a decoded frame and its
        // measurement; until then the preview keeps showing (and the
        // interface keeps the appearance of) the poster or placeholder.
        let videoToken = previewViewModel.beginVideo()

        previewPlayer?.pause()
        // Video optimization may replace the decoded file while the wallpaper
        // stays the same. Keep music on its original compatible source so that
        // changing video quality does not restart the soundtrack.
        let original = selectedVideoURL
        let audioSource = original.flatMap { source in
            isNativePlaybackContainer(source) || WallpaperAudioAttachment.source(for: source) != source ? source : nil
        } ?? url
        previewViewModel.audioPlayback.setSource(audioSource)

        let playbackURL = VideoFrameBlendCache(appSupportURL: appSupportDirectoryURL)
            .playbackURL(for: url, enabled: blendInterpolationEnabled)
        let item = AVPlayerItem(url: playbackURL)
        item.preferredForwardBufferDuration = 0.35
        // Publish a fresh player identity. PreviewLayer keeps it hidden behind
        // the poster until AVPlayerLayer confirms a decoded frame, so replacing
        // an item can never expose the layer's transient black surface.
        let player = AVPlayer(playerItem: item)
        previewPlayer = player
        syncPreviewAudio()
        player.automaticallyWaitsToMinimizeStalling = true

        previewItemStatusObservation = item.observe(
            \.status,
            options: [.initial, .new]
        ) { [weak self, weak player, weak item] _, _ in
            Task { @MainActor [weak self, weak player, weak item] in
                guard let self, let player, let item else { return }
                guard player.currentItem === item else { return }
                switch item.status {
                case .readyToPlay:
                    self.applyPreviewPlaybackRate(to: player)
                case .failed:
                    self.previewViewModel.setVideoFrameAvailable(false)
                default:
                    break
                }
            }
        }

        previewEndObserver = ObserverToken(NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            player.seek(to: .zero)
            Task { @MainActor [weak self] in
                self?.applyPreviewPlaybackRate(to: player)
            }
        })

        previewStalledObserver = ObserverToken(NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled,
            object: item,
            queue: .main
        ) { [weak self, weak player, weak item] _ in
            Task { @MainActor [weak self, weak player, weak item] in
                guard let self, let player, let item else { return }
                guard player.currentItem === item else { return }
                self.applyPreviewPlaybackRate(to: player)
            }
        })

        applyPreviewPlaybackRate(to: player)
        scheduleAdaptiveGlassMeasurement(for: url, token: videoToken)
    }

    func previewReadyForDisplayDidChange(player: AVPlayer?, isReady: Bool) {
        guard let player, previewPlayer === player else { return }
        previewViewModel.setVideoFrameAvailable(isReady)
        guard isReady, previewViewModel.isVideoMeasurementPending else { return }
        let token = previewViewModel.videoToken
        glassRevealDeadlineTask?.cancel()
        glassRevealDeadlineTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.adaptiveGlassRevealDeadline)
            guard !Task.isCancelled else { return }
            self?.previewViewModel.revealVideoWithoutMeasurement(token: token)
        }
    }

    /// Measures the file behind the preview player identified by `token`.
    /// The result is keyed to that player, not to a URL: the player may show
    /// a prepared or blended copy of the selected file.
    private func scheduleAdaptiveGlassMeasurement(for url: URL, token: UInt64) {
        glassAnalysisTask?.cancel()
        let requestedURL = url.standardizedFileURL
        glassAnalysisTask = Task.detached(priority: .userInitiated) { [weak self, requestedURL, token] in
            let measurement = await AdaptiveContrastAnalyzer.measure(url: requestedURL)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.previewViewModel.setVideoMeasurement(measurement?.profile, token: token)
                if let measurement {
                    adaptiveContrastLogger.debug(
                        "Appearance measured: samples=\(measurement.sampleCount, privacy: .public), cache_hit=\(measurement.cacheHit, privacy: .public)"
                    )
                } else {
                    adaptiveContrastLogger.debug("Appearance measurement unavailable; holding the current appearance")
                }
            }
        }
    }

    nonisolated static func adaptiveGlassAppearance(for url: URL) -> AdaptiveGlassAppearance {
        AdaptiveContrastAnalyzer.measureSynchronously(url: url)
            .map { AdaptiveContrastPolicy.appearance(for: $0.profile) }
            ?? AdaptiveGlassAppearance.safeFallback
    }

    nonisolated static func adaptiveGlassAppearance(for cgImage: CGImage) -> AdaptiveGlassAppearance {
        AdaptiveContrastAnalyzer.appearance(for: cgImage)
    }

    private func previewPlaybackRate() -> Float {
        Float(max(0.1, min(playbackSpeed, 4.0)))
    }

    private func statusIndicatesActivePlayback(_ status: ControlStatus) -> Bool {
        let paused = status.paused ?? false
        let healthSuspicious = status.health?.suspicious ?? false
        return status.running && !paused && !healthSuspicious
    }

    nonisolated static func previewPlaybackNeedsRestart(
        currentRate: Float,
        desiredRate: Float,
        timeControlStatus: AVPlayer.TimeControlStatus
    ) -> Bool {
        timeControlStatus != .playing || abs(currentRate - desiredRate) > 0.001
    }

    private func applyPreviewPlaybackRate(to player: AVPlayer) {
        syncPreviewAudio()
        guard !previewRenderingSuspended, previewWindowVisible,
              (previewSelectionStore?.kind ?? .video) == .video else {
            player.pause()
            return
        }
        let rate = previewPlaybackRate()
        guard Self.previewPlaybackNeedsRestart(
            currentRate: player.rate,
            desiredRate: rate,
            timeControlStatus: player.timeControlStatus
        ) else {
            return
        }
        player.playImmediately(atRate: rate)
    }

    private func syncPreviewPlaybackRate() {
        guard let previewPlayer else { return }
        applyPreviewPlaybackRate(to: previewPlayer)
    }

    func setPreviewWindowVisible(_ visible: Bool) {
        guard previewWindowVisible != visible else { return }
        previewWindowVisible = visible
        syncPreviewPlaybackRate()
    }

    func suspendPreviewRenderingForWindowDrag() {
        previewRenderingActivity.set(.windowDrag, active: true)
    }

    /// Resizing or zooming pauses the video like a drag, but the effects keep
    /// following the window's size instead of holding the old size's frame.
    func suspendPreviewRenderingForWindowInteraction(resizing: Bool) {
        previewRenderingActivity.set(resizing ? .windowResize : .windowDrag, active: true)
    }

    func resumePreviewRenderingAfterWindowDrag() {
        previewRenderingActivity.set(.windowDrag, active: false)
        previewRenderingActivity.set(.windowResize, active: false)
    }

    private func startFromAutostartIfNeeded(using status: ControlStatus) async {
        guard !isShuttingDown else { return }
        guard let controller else { return }
        guard !didAttemptAutostartOnLaunch else { return }
        didAttemptAutostartOnLaunch = true

        let autostart = status.config.autostart ?? status.autostart ?? false
        guard autostart else { return }
        guard !status.config.isAutostartDeferred(in: LockScreenSession.currentIdentifier()) else { return }
        guard !status.running else { return }
        // launchd can have started the helper before it publishes its PID.
        // Let that startup finish instead of reloading its decoder through
        // Start. Dedicated Lock Screen playback must also keep its mode.
        guard status.autostart_service_running != true,
              status.lock_screen_only != true else { return }
        guard !status.config.video_path.isEmpty else { return }

        do {
            let updatedStatus = try await runAsync {
                try await controller.start(videoURL: nil, speed: nil)
            }
            apply(status: updatedStatus)
            recordBridgeSuccess()
            statusMessage = "Launch at login: wallpaper started."
            alertMessage = nil
        } catch {
            recordBridgeFailure(error, context: "autostart-start")
            if bridgeFailureCount < bridgeFailureThreshold {
                alertMessage = "Launch at login error: \(UserFacingErrorMessage.describe(error))"
            }
        }
    }

    private func evaluateStatusContract(
        _ status: ControlStatus,
        backgroundUpdate: Bool
    ) {
        guard let version = status.contract_version else { return }
        guard version < expectedStatusContractVersion else { return }

        daemonSuspiciousPolls = max(daemonSuspiciousPolls, daemonSuspiciousThreshold)
        let message = "Control contract mismatch (expected \(expectedStatusContractVersion), got \(version))."
        if !backgroundUpdate {
            alertMessage = message
        } else {
            statusMessage = "Daemon contract warning."
        }
    }

    private func evaluateDaemonHealth(
        _ health: DaemonHealth?,
        backgroundUpdate: Bool
    ) {
        guard let health else {
            daemonSuspiciousPolls = 0
            lowPowerAutoPauseActive = false
            fullscreenAutoPauseActive = false
            return
        }

        let autoPausedForLowPower = health.auto_paused_for_low_power ?? false
        if autoPausedForLowPower && !lowPowerAutoPauseActive {
            lowPowerAutoPauseActive = true
            statusMessage = "Low Power Mode: wallpaper paused automatically."
        } else if !autoPausedForLowPower && lowPowerAutoPauseActive {
            lowPowerAutoPauseActive = false
            statusMessage = "Low Power Mode off: wallpaper resumed."
        }

        let autoPausedForFullscreen = health.auto_paused_for_fullscreen ?? false
        if autoPausedForFullscreen && !fullscreenAutoPauseActive {
            fullscreenAutoPauseActive = true
            statusMessage = "Fullscreen app detected: wallpaper paused."
        } else if !autoPausedForFullscreen && fullscreenAutoPauseActive {
            fullscreenAutoPauseActive = false
            statusMessage = "Fullscreen app closed: wallpaper resumed."
        }

        let suspicious = health.suspicious ?? false
        if suspicious {
            daemonSuspiciousPolls += 1
            if daemonSuspiciousPolls == daemonSuspiciousThreshold {
                let reason = normalizedDaemonReason(health.reason)
                let warning = "Daemon warning: \(reason)."
                if backgroundUpdate {
                    statusMessage = warning
                } else {
                    alertMessage = warning
                }
            }
        } else {
            daemonSuspiciousPolls = 0
        }
    }

    private func normalizedDaemonReason(_ reason: String?) -> String {
        let trimmed = reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            return "unknown issue"
        }
        return trimmed.replacingOccurrences(of: ",", with: ", ")
    }

    private func configuredVideoNeedingCompatibilityNormalization(from status: ControlStatus) -> URL? {
        let path = status.config.video_path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension.lowercased()
        if ["webm", "mkv"].contains(ext) {
            return url
        }
        return nil
    }

    private func beginShutdown() {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        previewViewModel.audioPlayback.stop()
        blendInterpolationTask?.cancel()
        volumeUpdateTask?.cancel()
        healthMonitorTask?.cancel()
        monitoringTask?.cancel()
        scaleModeUpdateTask?.cancel()
    }

    private func recordBridgeSuccess() {
        if bridgeFailureCount >= bridgeFailureThreshold {
            statusMessage = "Native wallpaper runtime recovered."
        }
        bridgeFailureCount = 0
        backgroundFailureCount = 0
    }

    private func recordBridgeFailure(
        _ error: Error,
        context: String,
        surface: Bool = true
    ) {
        let description = UserFacingErrorMessage.describe(error)
        lockScreenLifecycleLogger.error("Wallpaper action failed context=\(context, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
        // A background check that fails once, for example right after the
        // user's own Stop, is not the user's problem. Tell them only when it
        // keeps failing on its own.
        guard surface else {
            backgroundFailureCount += 1
            if backgroundFailureCount >= bridgeFailureThreshold {
                alertMessage = description
                statusMessage = "Wallpaper action could not be completed."
            }
            return
        }
        bridgeFailureCount += 1

        if bridgeFailureCount >= bridgeFailureThreshold || UserFacingErrorMessage.knownProblem(error) != nil {
            alertMessage = description
            statusMessage = "Wallpaper action could not be completed."
            return
        }

        if surface {
            alertMessage = description
        }
    }

    private func runAsync<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try work()
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func runAsync<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await work()
    }
}
