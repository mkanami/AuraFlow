import AppKit
import AuraWallpaperCore
import AVFoundation
import Foundation
import notify
import OSLog
import QuartzCore

private let wallpaperAgentLifecycleLogger = Logger(
    subsystem: "com.andrijvergeles.auraflow",
    category: "LockScreenLifecycle"
)

private let wallpaperPlaybackLogger = Logger(
    subsystem: "com.andrijvergeles.auraflow",
    category: "WallpaperPlayback"
)

private final class WallpaperLayerView: NSView {
    override var isOpaque: Bool { true }

    override func makeBackingLayer() -> CALayer {
        CALayer()
    }
}

private actor LockScreenRepairGate {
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

private struct LockScreenRearmToken: Equatable, Sendable {
    let sessionGeneration: UInt64
    let wallpaperRevision: UInt64
    let videoPath: String
}

private struct WallpaperAgentRearmGuardState: Sendable {
    var sessionGeneration: UInt64 = 0
    var wallpaperRevision: UInt64 = 0
    var sessionInactive = false
    var showOnLockScreen = false
    var terminating = false
    var lastSessionTransitionUptime = -Double.infinity
}

/// Synchronous, lock-protected state used by platform callbacks that may run
/// off the main actor. The agent publishes snapshots on Main Actor; callbacks
/// only read this value and never reach into AppKit or the delegate itself.
private final class WallpaperAgentRearmGuard: @unchecked Sendable {
    private let lock = NSLock()
    private let store: WallpaperRuntimeStore
    private let sessionIsLocked: () -> Bool?
    private var state = WallpaperAgentRearmGuardState()

    init(store: WallpaperRuntimeStore, sessionIsLocked: @escaping () -> Bool?) {
        self.store = store
        self.sessionIsLocked = sessionIsLocked
    }

    func update(_ newState: WallpaperAgentRearmGuardState) {
        lock.lock()
        state = newState
        lock.unlock()
    }

    func snapshot() -> WallpaperAgentRearmGuardState {
        lock.lock()
        let snapshot = state
        lock.unlock()
        return snapshot
    }

    func canProceed(
        token: LockScreenRearmToken,
        videoURL: URL,
        allowRecentTransition: Bool
    ) -> Bool {
        let snapshot = self.snapshot()
        guard !snapshot.terminating,
              snapshot.sessionGeneration == token.sessionGeneration,
              snapshot.wallpaperRevision == token.wallpaperRevision,
              !snapshot.sessionInactive,
              snapshot.showOnLockScreen,
              store.loadConfig().show_on_lock_screen != false,
              videoURL.path == token.videoPath,
              sessionIsLocked() == false
        else {
            return false
        }
        return allowRecentTransition
            || ProcessInfo.processInfo.systemUptime
                - snapshot.lastSessionTransitionUptime > 1.0
    }

    func canProceed(
        token: LockScreenRearmToken,
        videoURL: URL
    ) -> Bool {
        let snapshot = self.snapshot()
        return !snapshot.terminating
            && snapshot.sessionGeneration == token.sessionGeneration
            && snapshot.wallpaperRevision == token.wallpaperRevision
            && !snapshot.sessionInactive
            && snapshot.showOnLockScreen
            && store.loadConfig().show_on_lock_screen != false
            && videoURL.path == token.videoPath
            && sessionIsLocked() == false
    }

    func canRestoreDesktop(sessionGeneration: UInt64) -> Bool {
        let snapshot = self.snapshot()
        return !snapshot.terminating
            && snapshot.sessionGeneration == sessionGeneration
            && !snapshot.sessionInactive
            && snapshot.showOnLockScreen
            && store.loadConfig().show_on_lock_screen != false
            && sessionIsLocked() == false
    }
}

private final class WallpaperAgentLifecycleGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var operationID: UInt64?
    private var terminating = false

    func update(operationID: UInt64?, terminating: Bool) {
        lock.lock()
        self.operationID = operationID
        self.terminating = terminating
        lock.unlock()
    }

    func markTerminating() {
        lock.lock()
        terminating = true
        lock.unlock()
    }

    func isCurrent(_ operationID: UInt64) -> Bool {
        lock.lock()
        let result = !terminating && self.operationID == operationID
        lock.unlock()
        return result
    }
}

/// Keeps the platform existential behind an explicit compatibility boundary.
/// Platform adapters predate Swift concurrency and are deliberately not
/// declared Sendable themselves; asynchronous provider mutations use the
/// executor below while AppKit-facing reads stay on Main Actor.
private final class LockScreenPlatformBox: @unchecked Sendable {
    let platform: LockScreenPlatformOperating

    init(platform: LockScreenPlatformOperating) {
        self.platform = platform
    }

    func repairLockScreenOnlyGeneration(
        videoURL: URL,
        shouldProceed: @escaping @Sendable () -> Bool
    ) async throws -> Bool {
        try await platform.repairLockScreenOnlyGeneration(
            videoURL: videoURL,
            shouldProceed: shouldProceed
        )
    }

    func repair(
        videoURL: URL,
        shouldProceed: @escaping @Sendable () -> Bool
    ) async throws -> Bool {
        try await platform.repair(
            videoURL: videoURL,
            shouldProceed: shouldProceed
        )
    }

    func rearmForNextLock(
        videoURL: URL,
        shouldProceed: @escaping @Sendable () -> Bool
    ) async throws -> Bool {
        try await platform.rearmForNextLock(
            videoURL: videoURL,
            shouldProceed: shouldProceed
        )
    }

    func pauseLockScreenOnlyPlayback(videoURL: URL) async throws -> Bool {
        try await platform.pauseLockScreenOnlyPlayback(videoURL: videoURL)
    }

    func resumeLockScreenOnlyPlayback(videoURL: URL) async throws -> Bool {
        try await platform.resumeLockScreenOnlyPlayback(videoURL: videoURL)
    }

}

/// Owns the compatibility wrapper behind an actor boundary. The delegate
/// remains Main Actor-isolated while long-running provider work can suspend
/// away from it without transferring the platform existential itself.
private actor LockScreenPlatformExecutor {
    private let platformBox: LockScreenPlatformBox
    private let operationGate = LockScreenRepairGate()

    init(platformBox: LockScreenPlatformBox) {
        self.platformBox = platformBox
    }

    func repairLockScreenOnlyGeneration(
        videoURL: URL,
        shouldProceed: @escaping @Sendable () -> Bool
    ) async throws -> Bool {
        try await withExclusivePlatformOperation {
            try await platformBox.repairLockScreenOnlyGeneration(
                videoURL: videoURL,
                shouldProceed: shouldProceed
            )
        }
    }

    func repair(
        videoURL: URL,
        allowCachedSignatures: Bool = false,
        shouldProceed: @escaping @Sendable () -> Bool
    ) async throws -> Bool {
        try await AerialFileSignatureValidation.$allowsCachedRead.withValue(allowCachedSignatures) {
            try await withExclusivePlatformOperation {
                try await platformBox.repair(
                    videoURL: videoURL,
                    shouldProceed: shouldProceed
                )
            }
        }
    }

    func rearmForNextLock(
        videoURL: URL,
        shouldProceed: @escaping @Sendable () -> Bool
    ) async throws -> Bool {
        try await withExclusivePlatformOperation {
            try await platformBox.rearmForNextLock(
                videoURL: videoURL,
                shouldProceed: shouldProceed
            )
        }
    }

    func pauseLockScreenOnlyPlayback(videoURL: URL) async throws -> Bool {
        try await withExclusivePlatformOperation {
            try await platformBox.pauseLockScreenOnlyPlayback(
                videoURL: videoURL
            )
        }
    }

    func resumeLockScreenOnlyPlayback(videoURL: URL) async throws -> Bool {
        try await withExclusivePlatformOperation {
            try await platformBox.resumeLockScreenOnlyPlayback(
                videoURL: videoURL
            )
        }
    }

    func activateLockScreenForCurrentSession() async throws -> Bool {
        try await withExclusivePlatformOperation {
            try platformBox.platform.activateLockScreenForCurrentSession()
        }
    }

    func restoreDesktopAfterLockScreenSession(
        shouldProceed: @escaping @Sendable () -> Bool
    ) async throws -> Bool {
        try await withExclusivePlatformOperation {
            guard shouldProceed() else { return false }
            return try await platformBox.platform
                .restoreDesktopAfterLockScreenSessionAsync()
        }
    }

    private func withExclusivePlatformOperation<T>(
        _ operation: () async throws -> T
    ) async throws -> T {
        try await operationGate.acquire()
        do {
            let result = try await operation()
            await operationGate.release()
            return result
        } catch {
            await operationGate.release()
            throw error
        }
    }
}

private func agentSystemSessionIsLocked() -> Bool? {
    LockScreenSession.currentIsLocked()
}

@MainActor
final class WallpaperAgentDelegate: NSObject, NSApplicationDelegate {
    private let store: WallpaperRuntimeStore
    private let observesSystemEvents: Bool
    private let sessionIsLocked: () -> Bool?
    private let fullscreenApplicationIsActive: (@MainActor () -> Bool)?
    private let applicationWindows: @MainActor () -> DesktopApplicationWindows.State
    private let lockScreenOnlyMode: Bool
    private let lockScreenPlatform: LockScreenPlatformOperating
    private let nativeLockScreenBridge: NativeLockScreenBridging
    private let presentWindow: ((NSWindow, WallpaperPresentationMode) -> Void)?
    private let screensProvider: () -> [NSScreen]
    private let displaysAreAsleep: @MainActor () -> Bool?
    private let uptime: () -> TimeInterval
    private let lockScreenRepairGate = LockScreenRepairGate()
    private let lockScreenPlatformExecutor: LockScreenPlatformExecutor
    private let rearmGuard: WallpaperAgentRearmGuard
    private let lifecycleGuard = WallpaperAgentLifecycleGuard()
    private var config: ControlConfig
    private(set) var windows: [NSWindow] = []
    private(set) var playerLayers: [AVPlayerLayer] = []
    /// The previous wallpaper stays on screen until its replacement has a
    /// decoded frame, so changing wallpaper never exposes the desktop below.
    private struct OutgoingSurface {
        let window: NSWindow
        let displayID: UInt32?
        let player: AVQueuePlayer?
        let looper: AVPlayerLooper?
    }
    private var outgoingSurfaces: [OutgoingSurface] = []
    var outgoingWindows: [NSWindow] { outgoingSurfaces.map(\.window) }
    var outgoingSurfaceTimeout: TimeInterval = 8
    private var outgoingExpiryTask: Task<Void, Never>?
    private var presentedWindows: Set<ObjectIdentifier> = []
    private var firstFrameObservers: [ObjectIdentifier: NSKeyValueObservation] = [:]
    private var windowDisplayIDs: [ObjectIdentifier: UInt32] = [:]
    private var audioScreenSaverActive = false
    private var audioDisplaySleeping = false
    private var applicationWindowState = DesktopApplicationWindows.State.unknown
    private let music = WallpaperAudioPlayback()
    private var fallbackImage: CGImage?
    private(set) var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var playbackTimeObserver: Any?
    private var commandTimer: Timer?
    private var healthTimer: Timer?
    private var fullscreenTimer: Timer?
    private let lockShieldQueue = DispatchQueue(
        label: "com.auraflow.lock-shield",
        qos: .userInitiated
    )
    private var lockShieldNotificationTokens: [Int32] = []
    private var lockConfirmationTask: Task<Void, Never>?
    private var earlyLockScreenHandoffArmed = false
    private var lastLoggedHealthReason: String?
    private var earlyLockScreenHandoffGeneration: UInt64 = 0
    private var lastCommandID: String?
    private var lastCommandOperationID: UInt64?
    private var manualPaused = false
    private var sleeping = false
    private var lastSleepSignalUptime = -Double.infinity
    private var displaySleepRestorePending = false
    private var displaySleepLockObserved = false
    private var sessionInactive = false
    private var autoPausedForFullscreen = false
    private var fullscreenAppDetected = false
    private var consecutiveFullscreenSamples = 0
    private var lastSpaceChangeUptime = -Double.infinity
    private var signalSources: [DispatchSourceSignal] = []
    private var lockScreenState: LockScreenStateMachine
    private var transitionGeneration = 0
    private var lockSessionGeneration: UInt64 = 0
    private var wallpaperRevision: UInt64 = 0
    private var pendingRearmToken: LockScreenRearmToken?
    private var lastRearmedToken: LockScreenRearmToken?
    private var lockScreenBridgeNeedsPreparation = false
    private var lastSessionTransitionUptime = -Double.infinity
    private var lockTransitionCount = 0
    private var lastLockTransitionMilliseconds: Double?
    private var lastPlaybackProgressUptime: TimeInterval?
    private var lastObservedPlaybackTime: CMTime?
    private var waitingForVideoSurfaceSince: TimeInterval?
    private var consecutiveStallPolls = 0
    private var stallEvents = 0
    private var recoveryEvents = 0
    private var lockScreenRepairInProgress = false
    private var lockScreenLifecycleCoordinator = LockScreenLifecycleCoordinator()
    private var lockScreenOnlyRepairInProgress = false
    private var lockScreenPlaybackMutationTask: Task<Void, Never>?
    // Keep the operation object alongside its ID so a stale repair completion
    // can immediately re-run the currently desired operation after clearing
    // the shared repair gate. Without this, a superseded repair could leave
    // the gate permanently set and make later Lock requests no-ops.
    private var currentLockScreenLifecycleOperation: LockScreenLifecycleOperation?
    private var lastAppliedLockScreenLifecycleOperationID: UInt64?
    private var lastLockScreenOnlyStatus = LockScreenOnlyGenerationStatus()
    private var isTerminating = false
    private var terminationHealthReason: String?

    private let spaceTransitionGracePeriod: TimeInterval = 0.75
    private let fullscreenConfirmationSamples = 2
    private let stallRecoveryThreshold = 2

    override convenience init() {
        self.init(store: WallpaperRuntimeStore())
    }

    init(
        store: WallpaperRuntimeStore,
        lockScreenPlatform: LockScreenPlatformOperating? = nil,
        nativeLockScreenBridge: NativeLockScreenBridging? = nil,
        presentWindow: ((NSWindow, WallpaperPresentationMode) -> Void)? = nil,
        screensProvider: @escaping () -> [NSScreen] = { NSScreen.screens },
        displaysAreAsleep: @escaping @MainActor () -> Bool? = {
            let ids = NSScreen.screens.compactMap {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            }
            return ids.isEmpty ? nil : ids.allSatisfy { CGDisplayIsAsleep($0) != 0 }
        },
        uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        observesSystemEvents: Bool = true,
        lockScreenOnlyMode: Bool = CommandLine.arguments.contains("--lock-screen-only"),
        sessionIsLocked: @escaping () -> Bool? = { agentSystemSessionIsLocked() },
        fullscreenApplicationIsActive: (@MainActor () -> Bool)? = nil,
        applicationWindows: @escaping @MainActor () -> DesktopApplicationWindows.State = { DesktopApplicationWindows.currentState() }
    ) {
        self.store = store
        self.observesSystemEvents = observesSystemEvents
        self.lockScreenOnlyMode = lockScreenOnlyMode
        self.sessionIsLocked = sessionIsLocked
        self.rearmGuard = WallpaperAgentRearmGuard(store: store, sessionIsLocked: sessionIsLocked)
        self.fullscreenApplicationIsActive = fullscreenApplicationIsActive
        self.applicationWindows = applicationWindows
        self.presentWindow = presentWindow
        self.screensProvider = screensProvider
        self.displaysAreAsleep = displaysAreAsleep
        self.uptime = uptime
        let nativeBridgeURL = Self.nativeBridgeURLFromArguments()
        let platform = lockScreenPlatform ?? LockScreenPlatformFactory.makeAgentPlatform(
            nativeBridgeURL: nativeBridgeURL
        )
        self.lockScreenPlatform = platform
        let platformBox = LockScreenPlatformBox(platform: platform)
        self.lockScreenPlatformExecutor = LockScreenPlatformExecutor(
            platformBox: platformBox
        )
        self.config = Self.applyingLockScreenOwner(store.loadConfig(), store: store)
        self.lockScreenState = LockScreenStateMachine(
            isEnabled: self.config.show_on_lock_screen ?? false
        )
        self.nativeLockScreenBridge = nativeLockScreenBridge ?? NativeLockScreenWallpaperBridge(
            executableURL: nativeBridgeURL
        )
        super.init()
        self.nativeLockScreenBridge.onFailure = { [weak self] reason in
            Task { @MainActor [weak self] in
                self?.handleNativeLockScreenBridgeFailure(reason: reason)
            }
        }
    }

    private static func nativeBridgeURLFromArguments() -> URL? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--native-bridge-path"),
              arguments.indices.contains(index + 1)
        else {
            return nil
        }
        return URL(fileURLWithPath: arguments[index + 1])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ProcessInfo.processInfo.disableAutomaticTermination(
            "AuraFlow wallpaper agent is active"
        )
        // Without a visible window (Lock Screen only) macOS naps the agent
        // and delivers the lock edge too late for loginwindow's choice.
        LockEdgeResponsiveness.beginForProcessLifetime(
            reason: "Answer the Lock Screen edge before loginwindow chooses its background"
        )
        NSApp.setActivationPolicy(.accessory)
        // Commands belong to the process/session that received them. A saved
        // reload or termination from before reboot must not replay over the
        // fresh config, restart the decoder, or shut the new login helper down.
        let previousCommand = store.loadCommand()
        lastCommandID = previousCommand?.id
        lastCommandOperationID = previousCommand?.operationID
        config = Self.applyingLockScreenOwner(store.loadConfig(), store: store)
        guard lockScreenOnlyMode || (!config.video_path.isEmpty && FileManager.default.fileExists(atPath: config.video_path)) else {
            terminationHealthReason = "missing-video"
            isTerminating = true
            NSApp.terminate(nil)
            return
        }
        lockScreenState = LockScreenStateMachine(isEnabled: config.show_on_lock_screen ?? false)
        // Claim the runtime before any startup cleanup. This lets the same
        // ownership check protect the legacy fallback path below when an old
        // helper is terminating during LaunchAgent migration.
        do {
            try store.savePID()
        } catch {
            // An agent without durable PID/identity metadata cannot safely
            // touch the shared wallpaper state. In particular, do not leave
            // a second helper alive when the app's runtime directory is full.
            terminationHealthReason = "runtime-identity-persistence-failed"
            isTerminating = true
            NSApp.terminate(nil)
            return
        }
        if lockScreenOnlyMode,
           !lockScreenPlatform.capabilities.supportsLockScreenOnly {
            // The legacy screen saver is managed by the main app. An old
            // launch command must not keep a native-only agent alive after a
            // downgrade or removal of the macOS 26 provider.
            terminateLockScreenOnlyAgent(
                reason: "lock-screen-agent-disabled-for-platform",
                notifyController: true
            )
            return
        }
        publishRearmGuardState()
        // Stop is persistent across a helper restart. Clearing the marker here
        // would let a newly launched lock-only agent resume the Aerial provider
        // before the user explicitly presses Resume.
        let persistedManualPause = store.isPaused()
        manualPaused = persistedManualPause
        if !persistedManualPause {
            store.markPaused(false)
        }
        if observesSystemEvents { installSignalHandlers() }
        if systemSessionIsLocked() == false {
            // A shutdown can interrupt the normal unlock restoration. Keep
            // the user's Desktop as the base before presenting Aura again.
            restoreDesktopStoreAfterSessionSynchronously()
        }
        if !lockScreenOnlyMode {
            rebuildPlayback(from: config, keepPaused: false)
        } else {
            store.markLockScreenAgentReady(false)
        }
        if observesSystemEvents { startTimers() }
        if lockScreenOnlyMode {
            // This marker only means that the agent process is initialized
            // and can accept lifecycle work. The separate ready marker is
            // reserved for the validated generation and native bridge.
            store.markLockScreenAgentStarted(true)
            // Recover the user's Desktop first, then pre-arm WallpaperAgent's
            // next assertion without leaving the Aerial route in Index.plist.
            // This can touch the system store, so it deliberately happens
            // after the startup marker and never delays process discovery.
            restoreDesktopStoreAfterSessionSynchronously()
            // Do this before advertising the agent as ready. The Apply button
            // waits for this handshake so an immediate direct-lock cannot
            // arrive while the first provider rearm is still in flight.
            if persistedManualPause {
                // A previous Stop may have been followed by an agent restart.
                // Freeze the independent Apple provider again before it gets
                // a chance to replay the animated asset.
                freezeLockScreenOnlyPlayback()
            } else {
                requestLockScreenLifecycle(
                    .healthCheck,
                    reason: "startup"
                )
            }
        } else if config.show_on_lock_screen == true,
                  lockScreenPlatform.capabilities.supportsSecureLockScreen,
                  lockScreenPlatform.isInstalled {
            // Start owns both surfaces. Prepare the native bridge in advance
            // so Stop can freeze the Lock Screen layer without installing or
            // removing anything at the time of the click.
            prepareNativeLockScreenBridgeForStart()
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            self?.reconcileSystemSessionState()
            if self?.lockScreenOnlyMode == false {
                self?.rearmModernLockScreenForNextSession()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // LaunchAgent migration can replace one helper process with another.
        // Only the process that still owns the persisted PID may clear shared
        // runtime state; an old termination callback must never erase the
        // replacement agent's PID or lock-only marker.
        let ownsRuntimePID = store.ownsRuntimeProcess()
        isTerminating = true
        lockConfirmationTask?.cancel()
        lockConfirmationTask = nil
        lifecycleGuard.markTerminating()
        let preserveCurrentDesktop =
            store.loadCommand()?.action == .terminatePreservingDesktop
        if ownsRuntimePID, lockScreenOnlyMode, !preserveCurrentDesktop {
            // NSApplicationDelegate termination is synchronous. At this point
            // the lifecycle guard is already closed, so no new provider
            // repair can start and this final owned cleanup can complete
            // before the process exits.
            restoreDesktopStoreAfterSessionSynchronously()
        }
        if lockScreenOnlyMode {
            nativeLockScreenBridge.shutdown()
        }
        lockScreenPlaybackMutationTask?.cancel()
        lockScreenPlaybackMutationTask = nil
        transitionGeneration += 1
        lockSessionGeneration &+= 1
        if ownsRuntimePID {
            publishRearmGuardState()
        }
        pendingRearmToken = nil
        if ownsRuntimePID {
            writeHealth(reason: terminationHealthReason ?? "terminating")
        }
        DistributedNotificationCenter.default().removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        commandTimer?.invalidate()
        healthTimer?.invalidate()
        fullscreenTimer?.invalidate()
        commandTimer = nil
        healthTimer = nil
        fullscreenTimer = nil
        for source in signalSources {
            source.cancel()
        }
        signalSources.removeAll()
        for token in lockShieldNotificationTokens {
            notify_cancel(token)
        }
        lockShieldNotificationTokens.removeAll()
        if lockScreenOnlyMode, ownsRuntimePID {
            store.markLockScreenAgentReady(false)
            store.markLockScreenAgentStarted(false)
        }
        lockScreenLifecycleCoordinator.invalidate()
        tearDownPlayback()
        if ownsRuntimePID {
            store.removePID()
            store.markPaused(false)
            if lockScreenOnlyMode {
                store.markLockScreenOnlyAgent(false)
            }
        }
        ProcessInfo.processInfo.enableAutomaticTermination(
            "AuraFlow wallpaper agent is active"
        )
    }

    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                Task { @MainActor in
                    NSApp.terminate(nil)
                }
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private func startTimers() {
        for name in ["com.apple.screensaver.didstart", "com.apple.screensaver.didstop"] {
            DistributedNotificationCenter.default().addObserver(self,
                selector: #selector(audioSaverDidChange(_:)), name: Notification.Name(name),
                object: nil, suspensionBehavior: .deliverImmediately)
        }
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(runtimeCommandDidChange),
            name: WallpaperRuntimeNotifications.commandDidChange,
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(sessionDidResignActive),
            name: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(sessionDidBecomeActive),
            name: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        // loginwindow raises the secure shield before WallpaperAgent resolves
        // the wallpaper for the lock surface. This notification is earlier
        // than screenIsLocked and is the only reliable hand-off point for the
        // temporary Aerial route on current macOS versions.
        for name in [
            Notification.Name("com.apple.shieldWindowRaised"),
            Notification.Name("com.apple.sessionagent.shieldWindowRaised"),
        ] {
            DistributedNotificationCenter.default().addObserver(
                self,
                selector: #selector(lockShieldDidRaise),
                name: name,
                object: nil,
                suspensionBehavior: .deliverImmediately
            )
        }
        registerLockShieldDarwinNotifications()

        // Cross-process notifications handle the normal fast path. This low-frequency
        // timer is only a safety net for a notification missed during process startup.
        commandTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollCommand()
            }
        }
        commandTimer?.tolerance = 0.20
        healthTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.samplePlaybackHealth()
            }
        }
        healthTimer?.tolerance = 0.30
        startFullscreenMonitoring()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(activeSpaceDidChange),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self,
                selector: #selector(applicationWindowsDidChange), name: name, object: nil)
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(sessionDidResignActive),
            name: NSWorkspace.sessionDidResignActiveNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(sessionDidBecomeActive),
            name: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(systemWillSleep),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(systemDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(screensWillSleep),
            name: NSWorkspace.screensDidSleepNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(screensDidWake),
            name: NSWorkspace.screensDidWakeNotification,
            object: nil
        )
        writeHealth(reason: "ok")
    }

    @objc private func runtimeCommandDidChange(_ notification: Notification) {
        pollCommand()
    }

    @objc private func applicationWindowsDidChange(_ notification: Notification) {
        applyFullscreenPolicy()
    }

    @objc func screensChanged() {
        guard !isTerminating else { return }
        reconcileSystemSessionState()
        if !lockScreenOnlyMode {
            rebuildWindows()
            showWindows(forceOrder: true)
        }
        writeHealth(reason: "screen-change")
    }

    @objc func activeSpaceDidChange() {
        guard !isTerminating else { return }
        if lockScreenOnlyMode {
            requestLockScreenLifecycle(
                .activeSpaceChanged,
                reason: "space-change"
            )
            return
        }
        lastSpaceChangeUptime = ProcessInfo.processInfo.systemUptime
        consecutiveFullscreenSamples = 0
        applyFullscreenPolicy()
        showWindows(forceOrder: true)
        let generation = transitionGeneration

        // WindowServer can briefly detach desktop-level windows while the
        // Spaces animation is finishing. Reassert them on the next run-loop
        // pass as well, without rebuilding the player or its layers.
        Task { @MainActor [weak self] in
            guard let self,
                  !self.isTerminating,
                  self.transitionGeneration == generation
            else {
                return
            }
            self.applyFullscreenPolicy()
            self.showWindows(forceOrder: true)
        }
    }

    @objc private func sessionDidResignActive() {
        // NSWorkspace can emit resign-active while the helper/app is merely
        // restarting. Starting the screen saver before CGSession confirms a
        // real lock would lock the Mac as a side effect of launching AuraFlow.
        if systemSessionIsLocked() == true {
            requestLockScreenLifecycle(
                .shieldRaised,
                reason: "session-resign-active"
            )
        }
        handleSessionNotification(expectedLocked: true)
    }

    @objc private func sessionDidBecomeActive() {
        handleSessionNotification(expectedLocked: false)
    }

    @objc func lockShieldDidRaise(_ notification: Notification) {
        guard !isTerminating else { return }
        beginEarlyLockScreenHandoff(reason: "shield-raised")
        if isConfirmedLockScreenSession() {
            requestLockScreenLifecycle(
                .shieldRaised,
                reason: "shield-raised"
            )
        } else {
            // A shield notification can be delivered before CGSession is
            // updated. Keep the intent alive and confirm the session instead
            // of dropping the only hand-off event.
            scheduleLockConfirmation(reason: "shield-raised")
        }
    }

    private func registerLockShieldDarwinNotifications() {
        for name in [
            "com.apple.shieldWindowRaised",
            "com.apple.sessionagent.shieldWindowRaised",
        ] {
            var token: Int32 = 0
            let status = name.withCString { namePointer in
                notify_register_dispatch(
                    namePointer,
                    &token,
                    lockShieldQueue
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, !self.isTerminating else { return }
                        self.beginEarlyLockScreenHandoff(
                            reason: "darwin-shield-raised"
                        )
                        if self.isConfirmedLockScreenSession() {
                            self.requestLockScreenLifecycle(
                                .shieldRaised,
                                reason: "darwin-shield-raised"
                            )
                        } else {
                            self.scheduleLockConfirmation(
                                reason: "darwin-shield-raised"
                            )
                        }
                    }
                }
            }
            if status == NOTIFY_STATUS_OK {
                lockShieldNotificationTokens.append(token)
            }
        }
    }

    func handleSessionNotification(expectedLocked: Bool) {
        guard !isTerminating else { return }
        let actualLocked = systemSessionIsLocked()
        if expectedLocked {
            if actualLocked == true {
                applySystemSessionState(locked: true)
            } else if actualLocked == nil {
                // An inactive-session notification is not proof of a real
                // Lock Screen transition. CGSession can be temporarily
                // unavailable while the helper starts or restarts; treating
                // nil as locked can trigger a false handoff and gray surface.
                // Keep the bounded confirmation poll and wait for an explicit
                // locked value.
                scheduleLockConfirmation(reason: "session-notification")
            } else {
                scheduleLockConfirmation(reason: "session-notification")
            }
        } else if actualLocked == false,
                  sessionInactive || lockConfirmationTask == nil {
            applySystemSessionState(locked: false)
        }

        // CGSession can lag either notification center by a run-loop turn.
        // Reconcile again instead of permanently dropping a valid transition.
        for delay in [0.10, 0.35, 1.0] {
            Task { @MainActor [weak self] in
                try? await Task.sleep(
                    nanoseconds: UInt64(delay * 1_000_000_000)
                )
                guard !Task.isCancelled else { return }
                self?.reconcileSystemSessionState()
            }
        }
    }

    func reconcileSystemSessionState() {
        guard !isTerminating,
              let locked = systemSessionIsLocked()
        else {
            return
        }
        // A shield can lead CGSession. Periodic health/delayed polls must not
        // cancel its early surface while the bounded confirmation is pending.
        if !locked, !sessionInactive, lockConfirmationTask != nil { return }
        applySystemSessionState(locked: locked)
    }

    /// `shieldWindowRaised` can arrive one or more run-loop turns before
    /// CoreGraphics publishes `CGSessionScreenIsLocked`. The old one-shot
    /// check dropped that transition permanently, leaving the installed
    /// Lock-only route invisible. Poll briefly on Main Actor so the session
    /// confirmation and AppKit hand-off remain ordered, while keeping a
    /// bounded timeout for stale or unrelated shield notifications. Shared
    /// Start needs the same confirmation window so its source promotion and
    /// native presentation can start as soon as the session is confirmed.
    /// Nanoseconds between CGSession reads after a lock signal. loginwindow
    /// decides about 0.2 s after the shield whether a saver is running; if
    /// not, its password UI keeps the Desktop picture. Poll fast at first so
    /// a lagging CGSession still lets the Lock Screen saver start in time,
    /// then settle to the slow poll, about 3 s in all.
    static let lockConfirmationDelays: [UInt64] =
        Array(repeating: 15_000_000, count: 20) + Array(repeating: 100_000_000, count: 28)

    private func scheduleLockConfirmation(reason: String) {
        guard !isTerminating else { return }
        if !lockScreenOnlyMode {
            guard config.show_on_lock_screen == true,
                  lockScreenPlatform.capabilities.supportsSecureLockScreen
            else {
                return
            }
        }
        guard lockConfirmationTask == nil else { return }

        let delays = Self.lockConfirmationDelays
        lockConfirmationTask = Task { @MainActor [weak self] in
            for (attempt, delay) in delays.enumerated() {
                guard let self,
                      !self.isTerminating,
                      !Task.isCancelled
                else {
                    return
                }

                if self.systemSessionIsLocked() == true {
                    self.lockConfirmationTask = nil
                    wallpaperAgentLifecycleLogger.notice(
                        "Lock confirmed reason=\(reason, privacy: .public) attempt=\(attempt, privacy: .public)"
                    )
                    self.applySystemSessionState(locked: true)
                    self.requestLockScreenLifecycle(
                        .shieldRaised,
                        reason: "confirmed-" + reason
                    )
                    return
                }

                if attempt < delays.count - 1 {
                    do {
                        try await Task.sleep(nanoseconds: delay)
                    } catch {
                        return
                    }
                }
            }

            guard let self, !self.isTerminating, !Task.isCancelled else {
                return
            }
            self.lockConfirmationTask = nil
            self.cancelEarlyLockScreenHandoff()
            self.writeHealth(reason: "lock-shield-unconfirmed")
        }
    }

    /// Keep the idle surface prewarmed, but wait for WindowServer confirmation
    /// before sending Show. Otherwise a cancelled early Show could still be
    /// armed when the real lock arrives, suppressing its confirmed handoff.
    private func beginEarlyLockScreenHandoff(reason: String) {
        guard !isTerminating, !earlyLockScreenHandoffArmed,
              systemSessionIsLocked() == true else { return }

        if !lockScreenOnlyMode {
            guard config.show_on_lock_screen == true,
                  lockScreenPlatform.capabilities.supportsSecureLockScreen else { return }
            // The shared source must be promoted before the native bridge
            // binds its Locked assertion. Going straight to Show here can
            // bind the old Desktop route and leave the secure surface black
            // until the subsequent session notification repairs it.
            applySystemSessionState(locked: true)
            return
        }

        if lockScreenOnlyMode {
            guard lockScreenPlatform.capabilities.supportsLockScreenOnly,
                  store.isLockScreenAgentReady(),
                  nativeLockScreenBridge.isReady,
                  isLockScreenGenerationReady(lastLockScreenOnlyStatus)
            else {
                return
            }

            // Refresh the cheap signature/store contract at the hand-off edge.
            // This never repairs or starts a provider, but prevents a cached-ready
            // generation from being shown after macOS replaced its Aerial asset.
            guard let videoURL = effectiveLockScreenVideoURL() else { return }
            let liveStatus = lockScreenPlatform.lockScreenOnlyStatus(
                videoURL: videoURL
            )
            guard isLockScreenGenerationReady(liveStatus),
                  liveStatus.generation == lastLockScreenOnlyStatus.generation
            else {
                lastLockScreenOnlyStatus = liveStatus
                return
            }
            lastLockScreenOnlyStatus = liveStatus
        }

        // The fast Lock-only path can run before the normal session callback.
        // Promote its live source before the bridge binds a Locked assertion;
        // a later lifecycle repair cannot replace that already-bound source.
        promoteModernLockScreenForCurrentSession()
        earlyLockScreenHandoffArmed = true
        earlyLockScreenHandoffGeneration &+= 1
        let handoffGeneration = earlyLockScreenHandoffGeneration
        nativeLockScreenBridge.showForLockTransition { [weak self] shown in
            Task { @MainActor [weak self] in
                guard let self,
                      !self.isTerminating,
                      self.earlyLockScreenHandoffArmed,
                      self.earlyLockScreenHandoffGeneration == handoffGeneration
                else {
                    return
                }
                guard shown else {
                    self.earlyLockScreenHandoffArmed = false
                    if self.lockScreenOnlyMode {
                        self.store.markLockScreenAgentReady(false)
                    }
                    self.writeHealth(reason: "early-lock-handoff-failed")
                    return
                }
                self.writeHealth(reason: "early-lock-handoff-ready: " + reason)
            }
        }
    }

    private func cancelEarlyLockScreenHandoff() {
        earlyLockScreenHandoffGeneration &+= 1
        earlyLockScreenHandoffArmed = false
        nativeLockScreenBridge.hideAfterUnlock()
    }

    private func applySystemSessionState(locked: Bool) {
        lockConfirmationTask?.cancel()
        lockConfirmationTask = nil
        if locked {
            guard !sessionInactive else { return }
            lockSessionGeneration &+= 1
            pendingRearmToken = nil
            sessionInactive = true
            lastSessionTransitionUptime =
                ProcessInfo.processInfo.systemUptime
            displaySleepLockObserved = true
            publishRearmGuardState()
            if !lockScreenOnlyMode,
               config.show_on_lock_screen == true,
               lockScreenPlatform.requiresLockScreenSessionPromotion {
                do {
                    _ = try lockScreenPlatform
                        .activateLockScreenForCurrentSession()
                } catch {
                    writeHealth(
                        reason:
                            "lock-session-promotion-failed: "
                            + error.localizedDescription
                    )
                }
            }
            syncLockScreenSetting(reason: "lock-setting")
            handleLockScreenEvent(.sessionLocked, reason: "session-locked")
            if lockScreenOnlyMode {
                requestLockScreenLifecycle(
                    .sessionLocked,
                    reason: "session-locked"
                )
            } else if lockScreenPlatform.capabilities.supportsSecureLockScreen,
                      !earlyLockScreenHandoffArmed {
                nativeLockScreenBridge.showForLockTransition()
            }
            writeHealth(reason: "session-inactive")
            return
        }

        let hadEarlyLockScreenHandoff = earlyLockScreenHandoffArmed
        // An unconfirmed quick lock must still cancel its queued native show.
        // For a real shared session, keep the secure surface until the Aura
        // Desktop window has been presented below it during the unlock path.
        if hadEarlyLockScreenHandoff,
           lockScreenOnlyMode || !sessionInactive {
            cancelEarlyLockScreenHandoff()
        }
        guard sessionInactive else { return }
        lockSessionGeneration &+= 1
        sessionInactive = false
        lastSessionTransitionUptime =
            ProcessInfo.processInfo.systemUptime
        publishRearmGuardState()
        restoreDesktopStoreAfterSession()
        if lockScreenOnlyMode,
           !store.isLockScreenAgentReady() {
            // The app can be relaunched while the Mac is already locked. The
            // initial preparation is intentionally skipped in that state, so
            // complete the provider warm-up as soon as the first unlock
            // arrives before advertising the next Lock transition as ready.
            requestLockScreenLifecycle(
                .healthCheck,
                reason: "unlock-preparation"
            )
        }
        handleLockScreenEvent(.sessionUnlocked, reason: "session-unlocked")
        if lockScreenOnlyMode {
            requestLockScreenLifecycle(
                .sessionUnlocked,
                reason: "session-unlocked"
            )
        } else {
            LockScreenTransitionHandoff.completeSharedUnlock {
                showWindows(forceOrder: true)
                applyPlaybackRate()
            } releaseNativeLockSurface: {
                guard lockScreenPlatform.capabilities.supportsSecureLockScreen
                else { return }
                if hadEarlyLockScreenHandoff {
                    cancelEarlyLockScreenHandoff()
                } else {
                    nativeLockScreenBridge.hideAfterUnlock()
                }
            }
        }
        writeHealth(reason: "session-active")
        scheduleDesktopStoreRestoration()
        rearmModernLockScreenForNextSession()
    }

    private func restoreDesktopStoreAfterSession() {
        guard ownsRuntimeState(),
              config.show_on_lock_screen == true,
              lockScreenPlatform.requiresLockScreenSessionPromotion
        else {
            return
        }
        let sessionGeneration = lockSessionGeneration
        let rearmGuard = self.rearmGuard
        let platformExecutor = lockScreenPlatformExecutor
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await platformExecutor.restoreDesktopAfterLockScreenSession(
                    shouldProceed: {
                        rearmGuard.canRestoreDesktop(
                            sessionGeneration: sessionGeneration
                        )
                    }
                )
                guard rearmGuard.canRestoreDesktop(
                    sessionGeneration: sessionGeneration
                ) else {
                    return
                }
                self.displaySleepRestorePending = false
                self.displaySleepLockObserved = false
            } catch {
                self.writeHealth(
                    reason:
                        "desktop-store-restoration-failed: "
                        + error.localizedDescription
                )
            }
        }
    }

    private func restoreDesktopStoreAfterSessionSynchronously() {
        guard ownsRuntimeState(),
              config.show_on_lock_screen == true,
              lockScreenPlatform.requiresLockScreenSessionPromotion
        else {
            return
        }
        do {
            _ = try lockScreenPlatform.restoreDesktopAfterLockScreenSession()
            displaySleepRestorePending = false
            displaySleepLockObserved = false
        } catch {
            writeHealth(
                reason:
                    "desktop-store-restoration-failed: "
                    + error.localizedDescription
            )
        }
    }

    private func promoteModernLockScreenForCurrentSession() {
        guard !isTerminating, isConfirmedLockScreenSession(),
              config.show_on_lock_screen == true,
              !manualPaused, !store.isPaused(),
              lockScreenPlatform.requiresLockScreenSessionPromotion else { return }
        do {
            _ = try lockScreenPlatform.activateLockScreenForCurrentSession()
        } catch {
            writeHealth(reason: "lock-session-promotion-failed: " + error.localizedDescription)
        }
    }

    private func scheduleDesktopStoreRestoration() {
        guard config.show_on_lock_screen == true,
              lockScreenPlatform.requiresLockScreenSessionPromotion
        else {
            return
        }
        for delay in [0.15, 0.5] {
            Task { @MainActor [weak self] in
                try? await Task.sleep(
                    nanoseconds: UInt64(delay * 1_000_000_000)
                )
                guard !Task.isCancelled else { return }
                guard let self,
                      !self.isTerminating,
                      !self.sessionInactive,
                      self.systemSessionIsLocked() == false
                else {
                    return
                }
                self.restoreDesktopStoreAfterSession()
            }
        }
    }

    @objc func systemWillSleep() {
        guard !isTerminating, !sleeping else { return }
        lastSleepSignalUptime = uptime()
        if lockScreenOnlyMode {
            // On a display-sleep lock, macOS sends willSleep before it raises
            // the secure Lock Screen. Keep the prewarmed player running so
            // the first visible frame is already available when the display
            // wakes to the password surface.
            displaySleepRestorePending = true
            let lockConfirmed = isConfirmedLockScreenSession()
            displaySleepLockObserved = lockConfirmed
            if lockConfirmed {
                requestLockScreenLifecycle(
                    .shieldRaised,
                    reason: "display-sleep-before-lock"
                )
                writeHealth(reason: "display-sleep-before-lock")
            } else {
                writeHealth(reason: "display-sleep-without-lock")
            }
            return
        }
        sleeping = true
        applyAudioSettings()
        player?.pause()
        writeHealth(reason: "sleeping")
    }

    @objc func screensWillSleep() {
        guard !isTerminating else { return }
        lastSleepSignalUptime = uptime()
        audioDisplaySleeping = true
        applyAudioSettings()
        if !lockScreenOnlyMode { systemWillSleep() }
        guard !isTerminating, lockScreenOnlyMode else { return }
        displaySleepRestorePending = true
        let lockConfirmed = isConfirmedLockScreenSession()
        displaySleepLockObserved = lockConfirmed
        if lockConfirmed {
            requestLockScreenLifecycle(
                .shieldRaised,
                reason: "screens-sleep-before-lock"
            )
            writeHealth(reason: "screens-sleep-before-lock")
        } else {
            writeHealth(reason: "screens-sleep-without-lock")
        }
    }

    @objc func systemDidWake() {
        recoverAfterWake(reason: "wake")
    }

    @objc func screensDidWake() {
        recoverAfterWake(reason: "screens-wake")
    }

    private func recoverAfterWake(reason: String) {
        guard !isTerminating else { return }
        let wasSuspended = sleeping || audioDisplaySleeping
        sleeping = false
        audioDisplaySleeping = false
        lastPlaybackProgressUptime = nil
        lastObservedPlaybackTime = nil
        waitingForVideoSurfaceSince = nil
        // Sleep may swallow both distributed lock notifications. Establish
        // the current session intent before .wake can enqueue an idle repair
        // and hide the prepared secure surface.
        reconcileSystemSessionState()
        // Waking an already locked session is not a new sessionLocked event.
        // Reassert the selected source even when CGSession never transitioned.
        promoteModernLockScreenForCurrentSession()
        if lockScreenOnlyMode {
            // A display-sleep lock can reset SystemWallpaperURL while the
            // password surface is waking. Reassert the dedicated Aerial
            // route after wake, while the secure session still owns the
            // screen; otherwise loginwindow falls back to the user's static
            // Lock Screen background even though Index.plist is correct.
            if sessionInactive || systemSessionIsLocked() == true {
                requestLockScreenLifecycle(
                    .wake,
                    reason: "wake-while-locked"
                )
            }
            scheduleDesktopRestoreAfterDisplayWake()
            requestLockScreenLifecycle(.wake, reason: reason)
        } else {
            reconcileDesktopWindows()
            // WindowServer may discard the displayed video buffer during
            // sleep even though AVFoundation still reports the layer ready.
            // Request the current frame again without resetting position or
            // the separate music player. Duplicate wake events do not seek.
            if wasSuspended, let player, player.currentItem?.status == .readyToPlay {
                let time = player.currentTime()
                if time.isNumeric { player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) }
            }
            showWindows(forceOrder: true)
            applyPlaybackRate()
        }
        applyFullscreenPolicy()
        writeHealth(reason: reason)
    }

    private func reconcileDisplaySleepState() {
        let displayState = displaysAreAsleep()
        if displayState == true, !sleeping, !audioDisplaySleeping {
            // The sleep notification can be lost too. Use the same suspend
            // path, including music, when every connected display is asleep.
            screensWillSleep()
        }
        // Lid transitions can lose didWake/screensDidWake. A stale local flag
        // must not suppress playback and its watchdog for the entire session.
        // Keep a short grace period because willSleep precedes display sleep.
        guard sleeping || audioDisplaySleeping,
              uptime() - lastSleepSignalUptime >= 2,
              displayState == false else { return }
        wallpaperPlaybackLogger.notice("Display is awake without a wake notification; resuming the existing wallpaper")
        recoverAfterWake(reason: "wake-notification-missed")
    }

    private func scheduleDesktopRestoreAfterDisplayWake() {
        guard lockScreenOnlyMode, displaySleepRestorePending else {
            return
        }
        // A display-sleep lock does not reliably emit screenIsUnlocked. Poll
        // the session state after wake instead, but never restore while the
        // secure Lock Screen still owns the session.
        pollDesktopRestoreAfterDisplayWake()
    }

    private func pollDesktopRestoreAfterDisplayWake() {
        guard !isTerminating, displaySleepRestorePending else {
            return
        }
        if !displaySleepLockObserved,
           !sessionInactive,
           systemSessionIsLocked() == false {
            displaySleepRestorePending = false
            return
        }
        guard displaySleepLockObserved,
              !sessionInactive,
              systemSessionIsLocked() == false
        else {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled else { return }
                self?.pollDesktopRestoreAfterDisplayWake()
            }
            return
        }
        restoreDesktopStoreAfterSession()
    }

    func pollCommand() {
        guard !isTerminating else { return }
        guard ownsRuntimeState() else {
            terminationHealthReason = "runtime-ownership-lost"
            isTerminating = true
            lifecycleGuard.markTerminating()
            NSApp.terminate(nil)
            return
        }

        guard let command = store.loadCommand(), command.id != lastCommandID else { return }
        if let operationID = command.operationID,
           let lastCommandOperationID,
           operationID <= lastCommandOperationID {
            return
        }
        lastCommandID = command.id
        if let operationID = command.operationID {
            lastCommandOperationID = operationID
        }
        let blendWasEnabled = config.blend_interpolation == true
        let lockScreenWasEnabled = config.show_on_lock_screen == true
        if let newConfig = command.config {
            config = Self.applyingLockScreenOwner(store.normalized(newConfig), store: store)
            publishRearmGuardState()
        }
        let wallpaperReloaded =
            command.action == .reload && !config.video_path.isEmpty
        if wallpaperReloaded {
            // A rearm is tied to the exact video, not just the lock-session
            // generation. Every reload gets a new revision so even replacing
            // a file in-place cannot let an older provider completion win.
            wallpaperRevision &+= 1
            publishRearmGuardState()
            pendingRearmToken = nil
            lastRearmedToken = nil
        }

        switch command.action {
        case .updateVolume:
            applyFullscreenPolicy()
        case .reload:
            _ = lockScreenState.apply(
                .setEnabled(config.show_on_lock_screen ?? false)
            )
            manualPaused = false
            store.markPaused(false)
            nativeLockScreenBridge.resumeAfterPause()
            if lockScreenOnlyMode {
                restoreDesktopStoreAfterSession()
            } else {
                rebuildPlayback(from: config, keepPaused: false)
            }
            if lockScreenOnlyMode {
                // Lock-only media lives in its dedicated source marker, so
                // config.video_path is intentionally empty. Do not use
                // wallpaperReloaded as the readiness gate: applying a new
                // Lock Screen source sends reload with an empty video_path,
                // and otherwise the agent stays permanently not-ready.
                store.markLockScreenAgentReady(false)
                if config.show_on_lock_screen == true {
                    prepareLockScreenOnlyAgent()
                }
            } else if wallpaperReloaded, config.show_on_lock_screen == true {
                repairModernLockScreenIfNeeded(force: true)
                rearmModernLockScreenForNextSession()
            }
        case .update, .rearmLockScreen:
            if blendWasEnabled != (config.blend_interpolation == true) {
                if !lockScreenOnlyMode { rebuildPlayback(from: config, keepPaused: manualPaused) }
                nativeLockScreenBridge.invalidatePreparation()
                if manualPaused { freezeLockScreenOnlyPlayback() }
            }
            applyRuntimeSettings()
            if (!lockScreenWasEnabled || blendWasEnabled != (config.blend_interpolation == true)
                || command.action == .rearmLockScreen),
               config.show_on_lock_screen == true {
                // OFF discarded the native presentation and restored the
                // user's Idle provider. Enabling must bind the new route,
                // not just change the lock-session state machine.
                lastRearmedToken = nil
                pendingRearmToken = nil
                if lockScreenOnlyMode {
                    store.markLockScreenAgentReady(false)
                    prepareLockScreenOnlyAgent()
                } else {
                    wallpaperRevision &+= 1
                    publishRearmGuardState()
                    nativeLockScreenBridge.invalidatePreparation()
                    store.markLockScreenAgentReady(false)
                    lockScreenBridgeNeedsPreparation = true
                    if manualPaused || store.isPaused() || systemSessionIsLocked() == true {
                        lockScreenBridgeNeedsPreparation = false
                        prepareNativeLockScreenBridgeForStart()
                    } else {
                        // Bind the presentation only after the selected Idle
                        // provider is restored. A prepared old assertion does
                        // not prove that the new Lock Screen source is ready.
                        rearmModernLockScreenForNextSession()
                    }
                }
            }
            if lockScreenOnlyMode {
                restoreDesktopStoreAfterSession()
            }
        case .resume:
            if lockScreenOnlyMode {
                // Keep the native presentation frozen on its last valid frame
                // until the paused Aerial asset has been replaced by the
                // animated generation and its provider has finished rearming.
                // Releasing it first exposes the provider's empty transition
                // frame as a visible grey flash.
                manualPaused = false
                store.markPaused(false)
                restoreLockScreenOnlyPlaybackAfterResume(
                    resumeNativeSurfaceWhenReady: true
                )
            } else {
                nativeLockScreenBridge.resumeAfterPause()
                showWindows()
                manualPaused = false
                store.markPaused(false)
                applyPlaybackRate()
                if config.show_on_lock_screen == true,
                   lockScreenPlatform.capabilities.supportsSecureLockScreen,
                   lockScreenPlatform.isInstalled {
                    restoreLockScreenOnlyPlaybackAfterResume()
                }
            }
        case .pause:
            nativeLockScreenBridge.pause()
            if lockScreenOnlyMode {
                manualPaused = true
                store.markPaused(true)
                freezeLockScreenOnlyPlayback()
            } else {
                pauseAndCommitStillFrame()
                if config.show_on_lock_screen == true,
                   lockScreenPlatform.capabilities.supportsSecureLockScreen,
                   lockScreenPlatform.isInstalled {
                    freezeLockScreenOnlyPlayback()
                }
            }
        case .previewLock:
            syncLockScreenSetting(reason: "lock-setting")
            handleLockScreenEvent(.beginPreview, reason: "lock-preview")
        case .previewUnlock:
            syncLockScreenSetting(reason: "lock-setting")
            handleLockScreenEvent(.endPreview, reason: "lock-preview-ended")
            rearmModernLockScreenForNextSession()
        case .terminate:
            NSApp.terminate(nil)
        case .terminatePreservingDesktop:
            NSApp.terminate(nil)
        }

        writeHealth(reason: "ok")
    }

    private func freezeLockScreenOnlyPlayback() {
        lockScreenPlaybackMutationTask?.cancel()
        guard let videoURL = effectiveLockScreenVideoURL() else {
            writeHealth(reason: "paused-source-missing")
            return
        }
        let platformExecutor = lockScreenPlatformExecutor
        lockScreenPlaybackMutationTask = Task { @MainActor [weak self] in
            do {
                _ = try await platformExecutor.pauseLockScreenOnlyPlayback(
                    videoURL: videoURL
                )
                guard let self, !self.isTerminating else { return }
                self.writeHealth(reason: "paused")
            } catch is CancellationError {
                return
            } catch {
                // The portable pause marker and the legacy saver remain valid
                // even if a native still asset cannot be written (for example,
                // on a full disk). Keep the failure visible in diagnostics;
                // do not turn Stop into a blocking UI operation.
                self?.writeHealth(
                    reason: "lock-screen-freeze-failed: "
                        + error.localizedDescription
                )
            }
        }
    }

    private func restoreLockScreenOnlyPlaybackAfterResume(
        resumeNativeSurfaceWhenReady: Bool = false
    ) {
        lockScreenPlaybackMutationTask?.cancel()
        guard let videoURL = effectiveLockScreenVideoURL() else {
            writeHealth(reason: "resume-source-missing")
            return
        }
        let platformExecutor = lockScreenPlatformExecutor
        lockScreenPlaybackMutationTask = Task { @MainActor [weak self] in
            do {
                if resumeNativeSurfaceWhenReady {
                    _ = try await LockScreenPlaybackResumeHandoff.complete(
                        restoreAnimatedGeneration: {
                            try await platformExecutor
                                .resumeLockScreenOnlyPlayback(videoURL: videoURL)
                        },
                        isCurrent: { [weak self] in
                            guard let self else { return false }
                            return !self.isTerminating && !self.manualPaused
                        },
                        revealAnimatedSurface: { [weak self] in
                            self?.nativeLockScreenBridge.resumeAfterPause()
                        }
                    )
                } else {
                    _ = try await platformExecutor
                        .resumeLockScreenOnlyPlayback(videoURL: videoURL)
                }
                guard let self, !self.isTerminating else { return }
                self.writeHealth(reason: "resumed")
            } catch is CancellationError {
                return
            } catch {
                if resumeNativeSurfaceWhenReady,
                   let self,
                   !self.isTerminating,
                   !self.manualPaused {
                    // The animated generation never became safe to reveal.
                    // Keep Stop's valid frame and state instead of publishing
                    // an empty provider surface or reporting false playback.
                    self.manualPaused = true
                    self.store.markPaused(true)
                }
                self?.writeHealth(
                    reason: "lock-screen-resume-failed: "
                        + error.localizedDescription
                )
            }
        }
    }

    private func prepareNativeLockScreenBridgeForStart() {
        guard !lockScreenOnlyMode,
              lockScreenPlatform.capabilities.supportsSecureLockScreen
        else { return }
        let token = currentRearmToken()
        let operationID = lastCommandOperationID
        nativeLockScreenBridge.prepare { [weak self] succeeded in
            Task { @MainActor [weak self] in
                guard let self, !self.isTerminating,
                      self.currentRearmToken().wallpaperRevision == token.wallpaperRevision,
                      self.currentRearmToken().videoPath == token.videoPath,
                      self.config.show_on_lock_screen == true,
                      self.store.loadConfig().show_on_lock_screen == true
                else { return }
                self.store.markLockScreenAgentReady(succeeded, operationID: operationID)
                if succeeded, self.systemSessionIsLocked() == true {
                    self.nativeLockScreenBridge.showForLockTransition()
                }
                self.writeHealth(
                    reason: succeeded
                        ? "native-lock-bridge-ready"
                        : "native-lock-bridge-not-ready"
                )
            }
        }
    }

    private func handleNativeLockScreenBridgeFailure(reason: String) {
        guard ownsRuntimeState(), !isTerminating else { return }
        let healthReason = "native-lock-bridge-unavailable: " + reason
        wallpaperAgentLifecycleLogger.error("Native bridge failed in agent pid=\(getpid(), privacy: .public): \(reason, privacy: .public)")
        writeHealth(reason: healthReason)
        if lockScreenOnlyMode {
            terminateLockScreenOnlyAgent(
                reason: healthReason,
                notifyController: true
            )
        } else if observesSystemEvents {
            // Desktop playback can continue, but the controller must get an
            // immediate chance to retry the native route and refresh UI state.
            DistributedNotificationCenter.default().post(
                name: WallpaperRuntimeNotifications
                    .lockScreenProviderBecameUnavailable,
                object: nil,
                userInfo: WallpaperRuntimeNotifications.lockScreenFailureInfo(
                    reason: healthReason, appSupportURL: store.appSupportURL)
            )
        }
    }

    private func requestLockScreenLifecycle(
        _ event: LockScreenLifecycleEvent,
        reason: String
    ) {
        guard lockScreenOnlyMode,
              !isTerminating,
              ownsRuntimeState(),
              config.show_on_lock_screen == true,
              !manualPaused,
              !store.isPaused()
        else { return }
        if event == .shieldRaised || event == .sessionLocked,
           !isConfirmedLockScreenSession() {
            return
        }
        guard lockScreenPlatform.capabilities.supportsLockScreenOnly else {
            terminateLockScreenOnlyAgent(
                reason: "lock-screen-provider-unavailable",
                notifyController: true
            )
            return
        }
        guard let operation = lockScreenLifecycleCoordinator.enqueue(event)
        else {
            return
        }
        setCurrentLockScreenLifecycleOperation(operation.operationID)
        currentLockScreenLifecycleOperation = operation
        reconcileLockScreenLifecycle(operation, reason: reason)
    }

    private func isConfirmedLockScreenSession() -> Bool {
        // A delayed unlock notification must not let cached state override
        // WindowServer's explicit unlocked state.
        systemSessionIsLocked() ?? sessionInactive
    }

    private func reconcileLockScreenLifecycle(
        _ operation: LockScreenLifecycleOperation,
        reason: String
    ) {
        guard lockScreenOnlyMode,
              !isTerminating,
              isCurrentLockScreenLifecycleOperation(operation.operationID)
        else {
            return
        }

        // A queued shield/wake operation can outlive the session transition
        // that created it. Never call into the native bridge unless the
        // secure session is still confirmed locked.
        guard !operation.expectedLocked || isConfirmedLockScreenSession()
        else {
            lockScreenLifecycleCoordinator.markSessionUnlocked()
            nativeLockScreenBridge.hideAfterUnlock()
            store.markLockScreenAgentReady(false)
            finishLockScreenLifecycle(operation, reason: "unconfirmed-lock")
            return
        }

        guard let videoURL = effectiveLockScreenVideoURL() else {
            lastLockScreenOnlyStatus = LockScreenOnlyGenerationStatus()
            terminateLockScreenOnlyAgent(
                reason: "lock-screen-source-missing",
                notifyController: true
            )
            return
        }

        // A shield can precede CGSession. An older idle preparation or wake
        // must not hide its early surface while confirmation is still pending.
        if !operation.expectedLocked, earlyLockScreenHandoffArmed,
           lockConfirmationTask != nil {
            finishLockScreenLifecycle(operation, reason: "awaiting-lock-confirmation")
            return
        }
        let status = lockScreenPlatform.lockScreenOnlyStatus(
            videoURL: videoURL
        )
        lastLockScreenOnlyStatus = status
        guard status.providerAvailable else {
            terminateLockScreenOnlyAgent(
                reason: "lock-screen-provider-unavailable",
                notifyController: true
            )
            return
        }
        let generationReady = isLockScreenGenerationReady(status)
        if !operation.expectedLocked {
            nativeLockScreenBridge.hideAfterUnlock()
        }

        // A locked transition is shown exactly once, from
        // completeReadyLockScreenLifecycle(), after the bridge preparation
        // callback has completed. Calling show here as well races the second
        // async assertion and can publish the ready marker before the secure
        // surface is actually ready, producing a gray/blank first frame.
        guard !generationReady else {
            completeReadyLockScreenLifecycle(
                operation,
                status: status,
                reason: reason
            )
            return
        }

        guard !lockScreenOnlyRepairInProgress else { return }
        lockScreenOnlyRepairInProgress = true
        let startedAt = CACurrentMediaTime()
        let lifecycleGuard = self.lifecycleGuard
        let platformExecutor = self.lockScreenPlatformExecutor
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.lockScreenRepairGate.acquire()
            } catch {
                self.lockScreenOnlyRepairInProgress = false
                return
            }
            var repairError: Error?
            do {
                _ = try await platformExecutor
                    .repairLockScreenOnlyGeneration(
                        videoURL: videoURL,
                        shouldProceed: {
                            lifecycleGuard.isCurrent(operation.operationID)
                                && WallpaperRuntimeStore().loadConfig().show_on_lock_screen != false
                        }
                    )
            } catch {
                repairError = error
            }
            await self.lockScreenRepairGate.release()
            self.lockScreenOnlyRepairInProgress = false

            if let installerError = repairError
                as? AerialLockScreenInstallerError,
               case .aerialAssetReplacedBySystem = installerError {
                self.terminateLockScreenOnlyAgent(
                    reason: "lock-screen-asset-replaced-by-system",
                    notifyController: true
                )
                return
            }

            guard self.isCurrentLockScreenLifecycleOperation(
                operation.operationID
            ) else {
                // The repair finished after a newer lifecycle operation
                // superseded it. The result is stale, but the gate must
                // still be released and the latest operation must get a
                // chance to validate or repair its own generation.
                if let currentOperation = self.currentLockScreenLifecycleOperation {
                    self.reconcileLockScreenLifecycle(
                        currentOperation,
                        reason: "stale-repair-completed"
                    )
                }
                return
            }
            let repairedStatus = self.lockScreenPlatform
                .lockScreenOnlyStatus(videoURL: videoURL)
            self.lastLockScreenOnlyStatus = repairedStatus
            guard repairedStatus.providerAvailable else {
                self.terminateLockScreenOnlyAgent(
                    reason: "lock-screen-provider-unavailable",
                    notifyController: true
                )
                return
            }
            self.store.markLockScreenAgentReady(
                self.isLockScreenGenerationReady(repairedStatus)
            )
            let duration = (CACurrentMediaTime() - startedAt) * 1_000
            if let repairError {
                self.writeHealth(
                    reason:
                        "lock-screen-repair-failed: "
                        + repairError.localizedDescription
                )
            } else {
                self.writeHealth(
                    reason:
                        self.isLockScreenGenerationReady(repairedStatus)
                        ? "lock-screen-repaired"
                        : "lock-screen-repair-pending"
                )
            }
            self.logLockScreenLifecycle(
                reason: reason,
                operation: operation,
                status: repairedStatus,
                durationMilliseconds: duration,
                repairError: repairError
            )
            self.completeReadyLockScreenLifecycle(
                operation,
                status: repairedStatus,
                reason: reason
            )
        }
    }

    private func completeReadyLockScreenLifecycle(
        _ operation: LockScreenLifecycleOperation,
        status: LockScreenOnlyGenerationStatus,
        reason: String
    ) {
        nativeLockScreenBridge.prepare { [weak self] prepared in
            Task { @MainActor [weak self] in
                guard let self,
                      self.isCurrentLockScreenLifecycleOperation(
                          operation.operationID
                      )
                else {
                    return
                }
                guard prepared else {
                    self.store.markLockScreenAgentReady(false)
                    self.writeHealth(reason: "lock-screen-bridge-not-ready")
                    self.finishLockScreenLifecycle(operation, reason: reason)
                    return
                }
                guard operation.expectedLocked == self.lockScreenLifecycleCoordinator.desiredLocked else {
                    self.finishLockScreenLifecycle(operation, reason: "superseded-" + reason)
                    return
                }
                guard operation.expectedLocked else {
                    if self.earlyLockScreenHandoffArmed, self.lockConfirmationTask != nil {
                        self.finishLockScreenLifecycle(operation, reason: "awaiting-lock-confirmation")
                        return
                    }
                    self.nativeLockScreenBridge.hideAfterUnlock()
                    self.store.markLockScreenAgentReady(
                        self.isLockScreenGenerationReady(status)
                    )
                    self.finishLockScreenLifecycle(operation, reason: reason)
                    return
                }

                guard self.isConfirmedLockScreenSession() else {
                    self.lockScreenLifecycleCoordinator.markSessionUnlocked()
                    self.nativeLockScreenBridge.hideAfterUnlock()
                    self.store.markLockScreenAgentReady(false)
                    self.finishLockScreenLifecycle(
                        operation,
                        reason: "unconfirmed-lock"
                    )
                    return
                }

                self.promoteModernLockScreenForCurrentSession()
                self.nativeLockScreenBridge.showForLockTransition { [weak self] shown in
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.isCurrentLockScreenLifecycleOperation(
                                  operation.operationID
                              )
                        else {
                            return
                        }
                        self.store.markLockScreenAgentReady(
                            self.isLockScreenGenerationReady(status) && shown
                        )
                        self.writeHealth(
                            reason: self.isLockScreenGenerationReady(status) && shown
                                ? "lock-screen-presented"
                                : "lock-screen-fallback-active"
                        )
                        self.finishLockScreenLifecycle(
                            operation,
                            reason: reason
                        )
                    }
                }
            }
        }
    }

    private func finishLockScreenLifecycle(
        _ operation: LockScreenLifecycleOperation,
        reason: String
    ) {
        guard isCurrentLockScreenLifecycleOperation(operation.operationID) else { return }
        guard let next = lockScreenLifecycleCoordinator.finish(
            operationID: operation.operationID
        ) else {
            lastAppliedLockScreenLifecycleOperationID = operation.operationID
            setCurrentLockScreenLifecycleOperation(nil)
            currentLockScreenLifecycleOperation = nil
            return
        }
        lastAppliedLockScreenLifecycleOperationID = operation.operationID
        setCurrentLockScreenLifecycleOperation(next.operationID)
        currentLockScreenLifecycleOperation = next
        Task { @MainActor [weak self] in
            self?.reconcileLockScreenLifecycle(
                next,
                reason: "coalesced-" + reason
            )
        }
    }

    private func terminateLockScreenOnlyAgent(
        reason: String,
        notifyController: Bool = true
    ) {
        wallpaperAgentLifecycleLogger.notice(
            "Lock Screen-only agent stopping reason=\(reason, privacy: .public)"
        )
        guard lockScreenOnlyMode,
              ownsRuntimeState(),
              !isTerminating
        else { return }
        terminationHealthReason = reason
        isTerminating = true
        lifecycleGuard.markTerminating()
        store.markLockScreenAgentReady(false)
        writeHealth(reason: reason)
        if notifyController && observesSystemEvents {
            DistributedNotificationCenter.default().post(
                name: WallpaperRuntimeNotifications
                    .lockScreenProviderBecameUnavailable,
                object: nil,
                userInfo: WallpaperRuntimeNotifications.lockScreenFailureInfo(
                    reason: reason, appSupportURL: store.appSupportURL)
            )
        }
        NSApp.terminate(nil)
    }

    private func ownsRuntimeState() -> Bool {
        store.ownsRuntimeProcess()
    }

    private func setCurrentLockScreenLifecycleOperation(
        _ operationID: UInt64?
    ) {
        lifecycleGuard.update(
            operationID: operationID,
            terminating: isTerminating
        )
    }

    private func isCurrentLockScreenLifecycleOperation(
        _ operationID: UInt64
    ) -> Bool {
        lifecycleGuard.isCurrent(operationID)
    }

    private func isLockScreenGenerationReady(
        _ status: LockScreenOnlyGenerationStatus
    ) -> Bool {
        // A valid marker/store is not enough for an immediate Lock. The
        // provider must be alive as well; otherwise loginwindow can resolve
        // the route before WallpaperAerialsExtension owns the generation and
        // silently display the system wallpaper.
        status.isReady && status.providerRunning
    }

    private func logLockScreenLifecycle(
        reason: String,
        operation: LockScreenLifecycleOperation,
        status: LockScreenOnlyGenerationStatus,
        durationMilliseconds: Double,
        repairError: Error?
    ) {
        let outcome = repairError == nil
            ? (isLockScreenGenerationReady(status) ? "ready" : "degraded")
            : "failed"
        let event = String(describing: operation.event)
        let operationID = String(operation.operationID)
        let generation = String(status.generation ?? 0)
        let duration = String(durationMilliseconds)
        let fallback = String(!isLockScreenGenerationReady(status))
        let message = "Lock Screen lifecycle event="
            + event
            + " reason=" + reason
            + " operation=" + operationID
            + " generation=" + generation
            + " duration_ms=" + duration
            + " outcome=" + outcome
            + " fallback=" + fallback
            + " source_hash=" + (status.sourceSignature ?? "none")
            + " route_valid=" + String(status.wallpaperStoreValid)
            + " asset_valid=" + String(status.assetValid)
            + " provider_available=" + String(status.providerAvailable)
            + " provider_running=" + String(status.providerRunning)
            + " saver_selected=" + String(status.screenSaverSelected)
        wallpaperAgentLifecycleLogger.notice("\(message, privacy: .public)")
    }

    private func prepareLockScreenOnlyAgent() {
        requestLockScreenLifecycle(
            .healthCheck,
            reason: "lock-screen-preparation"
        )
    }

    private func rebuildPlayback(from config: ControlConfig, keepPaused: Bool) {
        tearDownPlayback(preserveMusic: true, keepsVisibleSurface: !lockScreenOnlyMode)
        let url: URL
        if lockScreenOnlyMode {
            guard let lockScreenURL = effectiveLockScreenVideoURL() else {
                music.setSource(nil)
                writeHealth(reason: "missing-lock-screen-video")
                return
            }
            url = lockScreenURL
        } else {
            guard !config.video_path.isEmpty else {
                music.setSource(nil)
                retireOutgoingSurfaces()
                writeHealth(reason: "missing-video")
                return
            }
            url = VideoFrameBlendCache(appSupportURL: store.appSupportURL).playbackURL(
                for: URL(fileURLWithPath: config.video_path), enabled: config.blend_interpolation == true)
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            music.setSource(nil)
            retireOutgoingSurfaces()
            writeHealth(reason: "missing-video")
            return
        }

        prepareFallbackImage(from: url)
        music.setSource(lockScreenOnlyMode || WallpaperMediaKind.forURL(url).isStaticImage
            ? nil : URL(fileURLWithPath: config.video_path))
        if WallpaperMediaKind.forURL(url).isStaticImage {
            rebuildWindows()
            if keepPaused || manualPaused {
                showWindows()
            }
            lastPlaybackProgressUptime = nil
            writeHealth(reason: "ok")
            return
        }

        let item = AVPlayerItem(url: url)
        let player = AVQueuePlayer(items: [])
        player.actionAtItemEnd = .none
        player.volume = 0
        player.isMuted = true
        player.automaticallyWaitsToMinimizeStalling = false
        looper = AVPlayerLooper(player: player, templateItem: item)
        self.player = player
        applyAudioSettings()
        lastPlaybackProgressUptime = uptime()
        playbackTimeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self, weak player] time in
            Task { @MainActor [weak self, weak player] in
                guard let self, let player, self.player === player,
                      time.isNumeric, self.lastObservedPlaybackTime != time else { return }
                self.lastObservedPlaybackTime = time
                self.lastPlaybackProgressUptime = self.uptime()
            }
        }
        rebuildWindows()

        if keepPaused || manualPaused {
            player.pause()
        } else {
            applyPlaybackRate()
        }
    }

    private func rebuildWindows() {
        let screens = screensProvider()
        guard !screens.isEmpty else { return }
        let existingPlayer = player
        guard existingPlayer != nil || fallbackImage != nil else { return }
        var remainingWindows = windows
        let oldLayers = Dictionary(uniqueKeysWithValues: zip(windows, playerLayers).map {
            (ObjectIdentifier($0.0), $0.1)
        })
        windows = []
        playerLayers = []
        var addedVideoLayer = false
        let behavior: NSWindow.CollectionBehavior = [
            .canJoinAllSpaces,
            .stationary,
            .ignoresCycle,
            .fullScreenAuxiliary
        ]

        for screen in screens {
            let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            if let index = remainingWindows.firstIndex(where: {
                if let displayID { return windowDisplayIDs[ObjectIdentifier($0)] == displayID }
                return $0.frame == screen.frame
            }) {
                // Keep the already decoded frame while AppKit rebuilds its
                // screen objects after lid/dock/scale changes. Replacing this
                // layer while paused can leave its replacement empty forever.
                let window = remainingWindows.remove(at: index)
                if window.frame != screen.frame { window.setFrame(screen.frame, display: true) }
                windows.append(window)
                if let layer = oldLayers[ObjectIdentifier(window)] {
                    playerLayers.append(layer)
                    if let content = (window.contentView as? WallpaperEffectsView)?.wallpaperContent,
                       layer.superlayer !== content.layer {
                        content.layer?.addSublayer(layer)
                    }
                    if layer.player !== existingPlayer { layer.player = existingPlayer }
                }
                continue
            }
            let window = NSWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.backgroundColor = .black
            window.level = windowLevel(for: lockScreenState.presentationMode)
            window.isOpaque = true
            window.hasShadow = false
            window.collectionBehavior = behavior
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            window.hidesOnDeactivate = false
            window.canHide = false
            window.isExcludedFromWindowsMenu = true

            let content = WallpaperLayerView(
                frame: NSRect(origin: .zero, size: screen.frame.size)
            )
            content.wantsLayer = true
            content.autoresizingMask = [.width, .height]
            content.layer?.contents = fallbackImage
            content.layer?.contentsGravity = fallbackContentsGravity(
                for: config.scale_mode
            )
            if let existingPlayer {
                let playerLayer = AVPlayerLayer(player: existingPlayer)
                playerLayer.frame = content.bounds
                playerLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
                playerLayer.videoGravity = videoGravity(for: config.scale_mode)
                content.layer?.addSublayer(playerLayer)
                playerLayers.append(playerLayer)
                addedVideoLayer = true
                firstFrameObservers[ObjectIdentifier(window)] = playerLayer.observe(\.isReadyForDisplay, options: [.new]) { [weak self, weak window] layer, _ in
                    guard layer.isReadyForDisplay else { return }
                    Task { @MainActor [weak self, weak window] in
                        guard let self, let window, !self.isTerminating,
                              self.windows.contains(where: { $0 === window }) else { return }
                        self.present(window, as: self.lockScreenState.presentationMode)
                    }
                }
            }
            let effects = WallpaperEffectsView(content: content, store: WallpaperEffectsStore(appSupportURL: store.appSupportURL))
            effects.playbackIsPaused = { [weak self] in
                guard let self else { return true }
                return self.manualPaused || self.autoPausedForFullscreen || self.sleeping
            }
            window.contentView = effects

            windows.append(window)
            if let displayID { windowDisplayIDs[ObjectIdentifier(window)] = displayID }
            present(window, as: lockScreenState.presentationMode)
        }
        for window in remainingWindows {
            window.orderOut(nil)
            presentedWindows.remove(ObjectIdentifier(window))
            firstFrameObservers.removeValue(forKey: ObjectIdentifier(window))
            windowDisplayIDs.removeValue(forKey: ObjectIdentifier(window))
        }
        if addedVideoLayer, let existingPlayer, existingPlayer.rate == 0 {
            // A newly connected display also needs a decoded frame during
            // Stop/fullscreen pause. Seeking the current position primes it
            // without playing, changing the saved pause, or restarting music.
            let time = existingPlayer.currentTime()
            if time.isNumeric { existingPlayer.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) }
        }
    }

    private func tearDownPlayback(preserveMusic: Bool = false, keepsVisibleSurface: Bool = false) {
        if !preserveMusic { music.stop() }
        if keepsVisibleSurface {
            // Paused, the old layer keeps its last frame without competing
            // with the new video for the decoder.
            for window in windows where presentedWindows.contains(ObjectIdentifier(window)) {
                outgoingSurfaces.append(OutgoingSurface(window: window,
                    displayID: windowDisplayIDs[ObjectIdentifier(window)], player: player, looper: looper))
            }
            scheduleOutgoingExpiry()
        } else {
            retireOutgoingSurfaces()
        }
        player?.pause()
        if let playbackTimeObserver, let player {
            player.removeTimeObserver(playbackTimeObserver)
        }
        playbackTimeObserver = nil
        looper = nil
        for window in windows where !outgoingSurfaces.contains(where: { $0.window === window }) {
            window.orderOut(nil)
        }
        windows.removeAll()
        presentedWindows.removeAll()
        playerLayers.removeAll()
        firstFrameObservers.removeAll()
        windowDisplayIDs.removeAll()
        player = nil
        lastPlaybackProgressUptime = nil
        lastObservedPlaybackTime = nil
        waitingForVideoSurfaceSince = nil
        consecutiveStallPolls = 0
    }

    private func retireOutgoingSurfaces() {
        outgoingExpiryTask?.cancel()
        outgoingExpiryTask = nil
        let retired = outgoingSurfaces
        outgoingSurfaces.removeAll()
        for surface in retired {
            surface.window.orderOut(nil)
            surface.player?.pause()
        }
    }

    /// The replacement is ordered in front, so the old window can go as soon
    /// as the compositor has shown the new one.
    private func retireOutgoingSurface(replacedBy window: NSWindow) {
        guard !outgoingSurfaces.isEmpty else { return }
        let displayID = windowDisplayIDs[ObjectIdentifier(window)]
        let allPresented = windows.allSatisfy { presentedWindows.contains(ObjectIdentifier($0)) }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard let self,
                  self.windows.contains(where: { $0 === window }) else { return }
            if allPresented { self.retireOutgoingSurfaces(); return }
            guard let displayID else { return }
            for surface in self.outgoingSurfaces where surface.displayID == displayID {
                surface.window.orderOut(nil)
            }
            self.outgoingSurfaces.removeAll { $0.displayID == displayID }
        }
    }

    /// A wallpaper that never produces a frame must not leave the previous one
    /// on screen forever. A locked session cannot present its replacement, so
    /// the old surface waits there for the unlock.
    private func scheduleOutgoingExpiry() {
        guard !outgoingSurfaces.isEmpty, outgoingExpiryTask == nil else { return }
        let timeout = outgoingSurfaceTimeout
        outgoingExpiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            while !Task.isCancelled, let self, !self.outgoingSurfaces.isEmpty {
                if self.systemSessionIsLocked() == false, self.lockScreenState.sessionState == .unlocked {
                    self.retireOutgoingSurfaces()
                    return
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            if !Task.isCancelled { self?.outgoingExpiryTask = nil }
        }
    }

    private func showWindows(forceOrder: Bool = false) {
        for window in windows {
            guard forceOrder || !window.isVisible else { continue }
            present(window, as: lockScreenState.presentationMode)
        }
    }

    private func reconcileDesktopWindows() {
        guard !isTerminating, !lockScreenOnlyMode, !sleeping,
              !screensProvider().isEmpty,
              player != nil || fallbackImage != nil else { return }
        // Login can start the decoder before AppKit has a display list. A
        // missed display notification must not leave a healthy, advancing
        // player invisible for the rest of the session.
        rebuildWindows()
        // An advancing player does not imply a visible window. WindowServer
        // can order a Desktop surface out without changing the display list.
        if systemSessionIsLocked() == false { showWindows() }
    }

    private func handleLockScreenEvent(
        _ event: LockScreenStateEvent,
        reason: String
    ) {
        guard !isTerminating else { return }
        let previousMode = lockScreenState.presentationMode
        let stateChanged = lockScreenState.apply(event)
        applyAudioSettings()
        let modeChanged = previousMode != lockScreenState.presentationMode

        guard stateChanged else { return }
        if modeChanged {
            applyPresentationMode(reason: reason)
        } else {
            writeHealth(reason: reason)
        }
    }

    private func syncLockScreenSetting(reason: String) {
        let previousMode = lockScreenState.presentationMode
        let stateChanged = lockScreenState.apply(
            .setEnabled(config.show_on_lock_screen ?? false)
        )
        guard stateChanged else { return }
        if previousMode != lockScreenState.presentationMode {
            applyPresentationMode(reason: reason)
        } else {
            writeHealth(reason: reason)
        }
    }

    private func applyPresentationMode(reason: String) {
        let startedAt = CACurrentMediaTime()
        transitionGeneration += 1
        let mode = lockScreenState.presentationMode

        // Reuse the existing AVQueuePlayer and AVPlayerLayers. Changing only the
        // window level keeps playback time continuous and avoids a black startup
        // frame during lock and unlock transitions.
        for window in windows {
            present(window, as: mode)
        }

        lockTransitionCount += 1
        lastLockTransitionMilliseconds = (CACurrentMediaTime() - startedAt) * 1_000
        if mode == .lockScreen {
            applyPlaybackRate()
        } else {
            applyFullscreenPolicy()
        }
        writeHealth(reason: reason)
    }

    private func present(
        _ window: NSWindow,
        as mode: WallpaperPresentationMode
    ) {
        if let index = windows.firstIndex(where: { $0 === window }),
           playerLayers.indices.contains(index), !playerLayers[index].isReadyForDisplay {
            return
        }
        // Display/KVO callbacks can precede the distributed lock event.
        // Preserve the existing Desktop level until the real session is known.
        if lockScreenState.sessionState == .unlocked, systemSessionIsLocked() != false { return }
        // macOS renders the secure surface through its Aerial/legacy route.
        // In shared Start, leave the already-visible Aura Desktop window at
        // its existing desktop level underneath that surface. Ordering it out
        // exposes the user's system wallpaper for a compositor frame on both
        // lock and unlock. Never raise it to screenSaver level here.
        if LockScreenTransitionHandoff.retainsDesktopSurface(
            sessionIsLocked: lockScreenState.sessionState == .locked,
            lockScreenOnlyMode: lockScreenOnlyMode
        ) {
            return
        }
        guard lockScreenState.sessionState != .locked else {
            window.orderOut(nil)
            return
        }
        window.level = windowLevel(for: mode)
        if let presentWindow {
            presentWindow(window, mode)
        } else {
            switch mode {
            case .desktop:
                window.orderBack(nil)
                window.orderFrontRegardless()
            case .lockScreen:
                window.orderFrontRegardless()
            }
        }
        if presentedWindows.insert(ObjectIdentifier(window)).inserted {
            retireOutgoingSurface(replacedBy: window)
            // Start waits for this before it restarts the system wallpaper
            // service, which leaves a grey desktop until it is back.
            writeHealth(reason: "ok")
        }
    }

    private func windowLevel(
        for mode: WallpaperPresentationMode
    ) -> NSWindow.Level {
        switch mode {
        case .desktop:
            return NSWindow.Level(
                rawValue: Int(CGWindowLevelForKey(.desktopWindow))
            )
        case .lockScreen:
            return .screenSaver
        }
    }

    private func pauseAndCommitStillFrame() {
        manualPaused = true
        store.markPaused(true)
        player?.pause()
        showWindows()
    }

    @objc private func audioSaverDidChange(_ notification: Notification) {
        audioScreenSaverActive = notification.name.rawValue == "com.apple.screensaver.didstart"
        applyAudioSettings()
    }

    private func applyAudioSettings() {
        let volume = WallpaperAudioPolicy.desktopVolume(config.volume ?? 0,
            lockScreenOnly: lockScreenOnlyMode, sessionInactive: sessionInactive,
            systemLocked: systemSessionIsLocked() != false, sleeping: sleeping || audioDisplaySleeping,
            screenSaverActive: audioScreenSaverActive, paused: manualPaused || autoPausedForFullscreen,
            desktopObstructed: applicationWindowState.blocksMusic || windows.isEmpty || isTerminating)
        music.update(volume: volume)
        player?.volume = 0
        player?.isMuted = true
    }

    private func applyPlaybackRate() {
        applyAudioSettings()
        guard !manualPaused && !sleeping && !store.isPaused() else { return }
        if lockScreenState.presentationMode != .lockScreen {
            guard !autoPausedForFullscreen else { return }
        }
        let rate = Float(max(0.1, min(config.playback_speed, 4.0)))
        player?.playImmediately(atRate: rate)
    }

    private func prepareFallbackImage(from videoURL: URL) {
        let image: NSImage?
        if WallpaperMediaKind.forURL(videoURL).isStaticImage {
            image = NSImage(contentsOf: videoURL)
        } else {
            image = nil
        }
        guard let image,
              let cgImage = image.cgImage(
                  forProposedRect: nil,
                  context: nil,
                  hints: nil
              )
        else {
            fallbackImage = nil
            return
        }

        fallbackImage = cgImage
    }

    private func fallbackContentsGravity(
        for rawMode: String?
    ) -> CALayerContentsGravity {
        switch WallpaperScaleMode(rawValue: rawMode ?? "") ?? .fill {
        case .fill:
            return .resizeAspectFill
        case .fit:
            return .resizeAspect
        case .stretch:
            return .resize
        }
    }

    private func applyRuntimeSettings() {
        if config.show_on_lock_screen == false {
            lockScreenPlaybackMutationTask?.cancel()
            pendingRearmToken = nil
            lockScreenBridgeNeedsPreparation = false
            store.markLockScreenAgentReady(false)
            nativeLockScreenBridge.invalidatePreparation()
        }
        syncLockScreenSetting(reason: "lock-setting")
        applyAudioSettings()
        let gravity = videoGravity(for: config.scale_mode)
        for layer in playerLayers {
            layer.videoGravity = gravity
        }
        if manualPaused {
            player?.pause()
        } else {
            applyPlaybackRate()
        }
        applyFullscreenPolicy()
    }

    private var fullscreenPollingInterval: TimeInterval {
        ((config.volume ?? 0) > 0 && !manualPaused && !sleeping) || (autoPausedForFullscreen && !manualPaused) ? 0.2 : 1
    }

    func startFullscreenMonitoring() {
        fullscreenTimer?.invalidate()
        let timer = Timer(timeInterval: fullscreenPollingInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.applyFullscreenPolicy() }
        }
        timer.tolerance = fullscreenPollingInterval * 0.1
        fullscreenTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func applyFullscreenPolicy() {
        defer { applyAudioSettings() }
        guard !isTerminating, !lockScreenOnlyMode else { return }
        applicationWindowState = applicationWindows()
        defer {
            if let fullscreenTimer, fullscreenTimer.timeInterval != fullscreenPollingInterval {
                startFullscreenMonitoring()
            }
        }
        if WallpaperMediaKind.forURL(URL(fileURLWithPath: config.video_path)).isStaticImage {
            fullscreenAppDetected = false
            consecutiveFullscreenSamples = 0
            writeHealth(reason: "ok")
            return
        }

        if lockScreenState.presentationMode == .lockScreen {
            fullscreenAppDetected = false
            consecutiveFullscreenSamples = 0
            if autoPausedForFullscreen {
                autoPausedForFullscreen = false
            }
            applyPlaybackRate()
            return
        }

        let shouldPauseForFullscreen = config.pause_on_fullscreen ?? true
        guard shouldPauseForFullscreen else {
            fullscreenAppDetected = false
            consecutiveFullscreenSamples = 0
            if autoPausedForFullscreen {
                autoPausedForFullscreen = false
                applyPlaybackRate()
            }
            return
        }

        let uptime = ProcessInfo.processInfo.systemUptime
        let canEnterPause = uptime - lastSpaceChangeUptime >= spaceTransitionGracePeriod

        fullscreenAppDetected = fullscreenApplicationIsActive?() ?? applicationWindowState.fullscreen
        if fullscreenAppDetected {
            consecutiveFullscreenSamples = canEnterPause ? min(
                consecutiveFullscreenSamples + 1,
                fullscreenConfirmationSamples
            ) : 0
        } else {
            consecutiveFullscreenSamples = 0
        }

        let shouldAutoPause =
            fullscreenAppDetected &&
            consecutiveFullscreenSamples >= fullscreenConfirmationSamples &&
            !manualPaused
        // Spaces grace protects entering pause only. Once the Desktop is
        // exposed, waiting for another windowed sample leaves a visible still.
        let shouldResume = !fullscreenAppDetected

        if shouldAutoPause && !autoPausedForFullscreen {
            autoPausedForFullscreen = true
            player?.pause()
        } else if shouldResume && autoPausedForFullscreen {
            autoPausedForFullscreen = false
            applyPlaybackRate()
        }
    }

    private func writeHealth(reason: String) {
        // The health file is the only other record, and Remove deletes it.
        if reason != lastLoggedHealthReason {
            lastLoggedHealthReason = reason
            wallpaperAgentLifecycleLogger.notice(
                "Health reason=\(reason, privacy: .public) lockOnly=\(self.lockScreenOnlyMode, privacy: .public)"
            )
        }
        let paused = manualPaused || autoPausedForFullscreen
        let health = DaemonHealth(
            available: true,
            fresh: true,
            suspicious: consecutiveStallPolls >= 2,
            reason: reason,
            updated_at: Date().timeIntervalSince1970,
            lag_seconds: 0,
            screens: NSScreen.screens.count,
            windows: windows.count,
            player_rate: Double(player?.rate ?? 0),
            stall_events: stallEvents,
            recovery_events: recoveryEvents,
            consecutive_stall_polls: consecutiveStallPolls,
            paused: paused,
            manual_paused: manualPaused,
            low_power_mode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            auto_paused_for_low_power: false,
            pause_on_fullscreen: config.pause_on_fullscreen ?? true,
            fullscreen_app_detected: fullscreenAppDetected,
            auto_paused_for_fullscreen: autoPausedForFullscreen,
            lock_screen_enabled: lockScreenState.isEnabled,
            session_inactive: sessionInactive,
            lock_screen_preview_active: lockScreenState.previewState == .active,
            presentation_mode: lockScreenState.presentationMode.rawValue,
            lock_transition_count: lockTransitionCount,
            last_lock_transition_ms: lastLockTransitionMilliseconds,
            blend_interpolation_enabled: config.blend_interpolation ?? false,
            blend_interpolation_active: config.blend_interpolation == true && (store.effectiveLockScreenSourceURL(for: config).map {
                $0.deletingLastPathComponent() == VideoFrameBlendCache(appSupportURL: store.appSupportURL).directory
            } ?? false),
            scale_mode: config.scale_mode,
            visible_desktop_windows: windows.filter(\.isVisible).count,
            native_lock_state: lockScreenOnlyMode
                ? (sessionInactive ? "locked" : (paused ? "paused" : "idle"))
                : nil,
            active_source_signature: lockScreenOnlyMode
                ? lastLockScreenOnlyStatus.sourceSignature
                : nil,
            applied_operation_id: lockScreenOnlyMode
                ? lastAppliedLockScreenLifecycleOperationID
                : nil,
            active_generation: lockScreenOnlyMode
                ? lastLockScreenOnlyStatus.generation
                : nil,
            audio_rate: Double(music.rate),
            audio_time: music.time,
            audio_paused_for_windows: applicationWindowState.blocksMusic,
            visible_application_windows: applicationWindowState.known ? applicationWindowState.count : nil,
            audio_prepared: music.isPrepared,
            effects: windows.compactMap { ($0.contentView as? WallpaperEffectsView)?.status }
        )
        try? store.saveHealth(health)
    }

    func samplePlaybackHealth() {
        reconcileSystemSessionState()

        guard ownsRuntimeState() else {
            terminationHealthReason = "runtime-ownership-lost"
            isTerminating = true
            lifecycleGuard.markTerminating()
            NSApp.terminate(nil)
            return
        }

        reconcileDisplaySleepState()

        if lockScreenOnlyMode {
            // Stop is a manual pause for the native Lock Screen route too.
            // Do not let the periodic generation health-check repair/rearm
            // the provider while paused: that can recreate the secure layer
            // and make the video continue after the user pressed Stop.
            if manualPaused || store.isPaused() {
                manualPaused = true
                writeHealth(reason: "paused")
                return
            }
            requestLockScreenLifecycle(
                .healthCheck,
                reason: "health-check"
            )
            return
        }

        // Stop writes its marker before the .pause command arrives here. Do
        // not repair or rearm the independent Lock Screen provider while the
        // session is paused: those operations can restart playback even when
        // the Desktop player is already frozen.
        reconcileDesktopWindows()
        if manualPaused || store.isPaused() {
            manualPaused = true
            lastPlaybackProgressUptime = nil
            waitingForVideoSurfaceSince = nil
            consecutiveStallPolls = 0
            writeHealth(reason: "paused")
            return
        }

        guard !sleeping else {
            lastPlaybackProgressUptime = nil
            lastObservedPlaybackTime = nil
            waitingForVideoSurfaceSince = nil
            consecutiveStallPolls = 0
            writeHealth(reason: "sleeping")
            return
        }

        // SystemWallpaperURL may be reset after the wake notification has
        // already completed. Keep checking the locked session as well.
        if !sleeping { promoteModernLockScreenForCurrentSession() }
        repairModernLockScreenIfNeeded()
        rearmModernLockScreenForNextSession()

        if WallpaperMediaKind.forURL(URL(fileURLWithPath: config.video_path)).isStaticImage {
            consecutiveStallPolls = 0
            writeHealth(reason: "ok")
            return
        }

        guard !manualPaused,
              !sleeping,
              !sessionInactive,
              !autoPausedForFullscreen,
              !screensProvider().isEmpty
        else {
            // macOS can suspend decoding for Desktop layers hidden behind
            // the secure Lock Screen. That is not a stalled visible player;
            // keep it intact and resume/check progress after unlock.
            lastPlaybackProgressUptime = nil
            consecutiveStallPolls = 0
            waitingForVideoSurfaceSince = nil
            writeHealth(reason: "ok")
            return
        }

        let uptime = uptime()
        var failureReason = "playback-stall"
        if let player {
            let itemStatus = player.currentItem?.status
            if itemStatus == .readyToPlay, player.rate <= 0 {
                applyPlaybackRate()
                failureReason = "playback-rate-zero"
            } else if itemStatus == .failed {
                failureReason = "playback-item-failed"
            } else if itemStatus != .readyToPlay {
                failureReason = "playback-item-not-ready"
            }
            let surfaceReady = !playerLayers.isEmpty && playerLayers.count == windows.count && zip(windows, playerLayers).allSatisfy { window, layer in
                if let id = windowDisplayIDs[ObjectIdentifier(window)], CGDisplayIsAsleep(id) != 0 { return true }
                return layer.player === player && layer.superlayer != nil && layer.isReadyForDisplay
            }
            if surfaceReady {
                waitingForVideoSurfaceSince = nil
            } else if !screensProvider().isEmpty {
                if waitingForVideoSurfaceSince == nil { waitingForVideoSurfaceSince = uptime }
                if itemStatus == .readyToPlay,
                   uptime - (waitingForVideoSurfaceSince ?? uptime) < 8 {
                    consecutiveStallPolls = 0
                    writeHealth(reason: "waiting-for-video-surface")
                    return
                }
                failureReason = "playback-surface-not-ready"
            }
            if itemStatus == .readyToPlay, surfaceReady,
               player.rate > 0,
               let lastProgress = lastPlaybackProgressUptime,
               uptime - lastProgress < 3.5 {
                consecutiveStallPolls = 0
                writeHealth(reason: "ok")
                return
            }
        } else {
            failureReason = "playback-player-missing"
        }

        if lastPlaybackProgressUptime == nil {
            lastPlaybackProgressUptime = uptime
        }

        consecutiveStallPolls += 1
        guard consecutiveStallPolls >= stallRecoveryThreshold else {
            writeHealth(reason: "\(failureReason)-suspected")
            return
        }

        stallEvents += 1
        recoveryEvents += 1
        wallpaperPlaybackLogger.warning("Rebuilding stalled wallpaper cause=\(failureReason, privacy: .public) ready_layers=\(self.playerLayers.filter(\.isReadyForDisplay).count, privacy: .public)/\(self.playerLayers.count, privacy: .public)")
        consecutiveStallPolls = 0
        lastPlaybackProgressUptime = nil
        rebuildPlayback(from: config, keepPaused: false)
        writeHealth(reason: "playback-stall-recovered")
    }

    private func repairModernLockScreenIfNeeded(force: Bool = false) {
        guard !lockScreenOnlyMode,
              !manualPaused,
              !store.isPaused(),
              config.show_on_lock_screen == true,
              let videoURL = effectiveLockScreenVideoURL(),
              lockScreenPlatform.isInstalled,
              !lockScreenRepairInProgress,
              !sessionInactive,
              lockScreenState.sessionState == .unlocked,
              systemSessionIsLocked() == false,
              force
                || ProcessInfo.processInfo.systemUptime
                    - lastSessionTransitionUptime > 1.0
        else {
            return
        }

        let token = currentRearmToken()
        lockScreenRepairInProgress = true
        let rearmGuard = self.rearmGuard
        let platformExecutor = self.lockScreenPlatformExecutor
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.lockScreenRepairGate.acquire()
            } catch {
                self.lockScreenRepairInProgress = false
                return
            }
            let repairError: Error?
            var didRepair = false
            do {
                didRepair = try await platformExecutor.repair(
                    videoURL: videoURL,
                    allowCachedSignatures: !force,
                    shouldProceed: {
                        rearmGuard.canProceed(
                            token: token,
                            videoURL: videoURL,
                            allowRecentTransition: force
                        )
                    }
                )
                repairError = nil
            } catch {
                repairError = error
            }
            await self.lockScreenRepairGate.release()
            self.lockScreenRepairInProgress = false
            if didRepair, !self.isTerminating, !self.sessionInactive,
               self.config.show_on_lock_screen == true,
               self.systemSessionIsLocked() == false {
                // Repair may replace either the provider or its rendered asset.
                // Retire that assertion; Desktop decoding remains untouched.
                self.nativeLockScreenBridge.invalidatePreparation()
                self.prepareNativeLockScreenBridgeForStart()
            }
            if let repairError {
                self.writeHealth(
                    reason:
                        "lock-screen-repair-failed: "
                        + repairError.localizedDescription
                )
            }
            if let pendingToken = self.pendingRearmToken,
               pendingToken == self.currentRearmToken() {
                self.pendingRearmToken = nil
                self.rearmModernLockScreenForNextSession()
            }
        }
    }

    private func rearmModernLockScreenForNextSession() {
        guard !lockScreenOnlyMode,
              !manualPaused,
              !store.isPaused(),
              config.show_on_lock_screen == true,
              let videoURL = effectiveLockScreenVideoURL(),
              lockScreenPlatform.isInstalled,
              !sessionInactive,
              lockScreenState.sessionState == .unlocked,
              lockScreenState.previewState == .inactive,
              systemSessionIsLocked() == false
        else {
            return
        }
        let token = currentRearmToken()
        if lockScreenRepairInProgress {
            pendingRearmToken = token
            return
        }
        guard pendingRearmToken != token,
              lastRearmedToken != token
        else {
            return
        }
        pendingRearmToken = token
        lockScreenRepairInProgress = true
        let rearmGuard = self.rearmGuard
        let platformExecutor = self.lockScreenPlatformExecutor
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.lockScreenRepairGate.acquire()
            } catch {
                self.lockScreenRepairInProgress = false
                if self.pendingRearmToken == token {
                    self.pendingRearmToken = nil
                }
                return
            }
            let didRearm: Bool
            let rearmError: Error?
            do {
                didRearm = try await platformExecutor.rearmForNextLock(
                    videoURL: videoURL,
                    shouldProceed: {
                        rearmGuard.canProceed(
                            token: token,
                            videoURL: videoURL
                        )
                    }
                )
                rearmError = nil
            } catch {
                didRearm = false
                rearmError = error
            }
            await self.lockScreenRepairGate.release()
            self.lockScreenRepairInProgress = false
            if self.pendingRearmToken == token {
                self.pendingRearmToken = nil
            }
            if didRearm,
               self.currentRearmToken() == token,
               !self.sessionInactive {
                self.lastRearmedToken = token
            }
            if self.lockScreenPlatform.requiresLockScreenSessionPromotion,
               !self.sessionInactive,
               self.systemSessionIsLocked() == false {
                do {
                    _ = try await platformExecutor
                        .restoreDesktopAfterLockScreenSession(
                            shouldProceed: {
                                rearmGuard.canRestoreDesktop(
                                    sessionGeneration: token.sessionGeneration
                                )
                            }
                        )
                } catch {
                    self.writeHealth(
                        reason:
                            "desktop-store-restoration-failed: "
                            + error.localizedDescription
                    )
                }
            }
            if let rearmError {
                self.writeHealth(
                    reason:
                        "lock-screen-rearm-failed: "
                        + rearmError.localizedDescription
                )
            }
            if didRearm,
               self.currentRearmToken() == token,
               self.config.show_on_lock_screen == true,
               self.store.loadConfig().show_on_lock_screen == true,
               self.lockScreenBridgeNeedsPreparation {
                self.lockScreenBridgeNeedsPreparation = false
                self.prepareNativeLockScreenBridgeForStart()
            }
            if let pendingToken = self.pendingRearmToken,
               pendingToken == self.currentRearmToken() {
                self.pendingRearmToken = nil
                self.rearmModernLockScreenForNextSession()
            }
        }
    }

    private func currentRearmToken() -> LockScreenRearmToken {
        LockScreenRearmToken(
            sessionGeneration: lockSessionGeneration,
            wallpaperRevision: wallpaperRevision,
            videoPath: effectiveLockScreenVideoURL()?.path ?? ""
        )
    }

    static func applyingLockScreenOwner(_ config: ControlConfig, store: WallpaperRuntimeStore) -> ControlConfig {
        store.agentConfig(config)
    }

    private func effectiveLockScreenVideoURL() -> URL? {
        guard let sourceURL = store.effectiveLockScreenSourceURL(for: config),
              FileManager.default.fileExists(atPath: sourceURL.path)
        else {
            return nil
        }
        return sourceURL
    }

    private func publishRearmGuardState() {
        rearmGuard.update(
            WallpaperAgentRearmGuardState(
            sessionGeneration: lockSessionGeneration,
            wallpaperRevision: wallpaperRevision,
            sessionInactive: sessionInactive,
            showOnLockScreen: config.show_on_lock_screen == true,
            terminating: isTerminating,
            lastSessionTransitionUptime: lastSessionTransitionUptime
            )
        )
    }

    private func currentRearmGuardState() -> WallpaperAgentRearmGuardState {
        rearmGuard.snapshot()
    }

    private func backgroundRepairCanProceed(
        token: LockScreenRearmToken,
        videoURL: URL,
        allowRecentTransition: Bool
    ) -> Bool {
        rearmGuard.canProceed(
            token: token,
            videoURL: videoURL,
            allowRecentTransition: allowRecentTransition
        )
    }

    private func backgroundRearmCanProceed(
        token: LockScreenRearmToken,
        videoURL: URL
    ) -> Bool {
        rearmGuard.canProceed(token: token, videoURL: videoURL)
    }

    private func systemSessionIsLocked() -> Bool? {
        sessionIsLocked()
    }

    private func videoGravity(for rawMode: String?) -> AVLayerVideoGravity {
        switch WallpaperScaleMode(rawValue: rawMode ?? "") ?? .fill {
        case .fill:
            return .resizeAspectFill
        case .fit:
            return .resizeAspect
        case .stretch:
            return .resize
        }
    }
}

if CommandLine.arguments.contains("--recover-wallpaper-session") {
    let result: Int32 = {
        let store = WallpaperRuntimeStore()
        try? store.ensureDirectories()
        try? String(getpid()).write(to: store.sessionRecoveryPIDURL, atomically: true, encoding: .utf8)
        defer {
            if (try? String(contentsOf: store.sessionRecoveryPIDURL)) == String(getpid()) {
                try? FileManager.default.removeItem(at: store.sessionRecoveryPIDURL)
            }
        }
        do {
            _ = try WallpaperSessionRecovery(store: store).reconcile()
            return 0
        } catch {
            fputs("AuraFlow session recovery deferred: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }()
    if result != 0 { exit(result) }
} else {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        let delegate = WallpaperAgentDelegate()
        app.delegate = delegate
        app.run()
    }
}
