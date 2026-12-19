import AuraTerminalWallpaperCore
import AuraWallpaperCore
import Foundation
import Darwin
import AuraWallpaperEngineCore
import IOSurface

protocol TerminalWallpaperControlling: Sendable {
    func reconcileLockScreenIfRunning() throws
    func reconcileDeferredRuntimeUpdateIfRunning() throws -> Bool
    func ensureCanStart() throws
    func status() throws -> TerminalWallpaperStatus
    func start(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus
    func startLockScreenOnly(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus
    /// Plays another program on the Lock Screen while the running one keeps
    /// the Desktop. The same helper runs both.
    func startLockScreenProgram(_ program: TerminalLockScreenProgram) throws -> TerminalWallpaperStatus
    /// The Desktop program plays on the Lock Screen again.
    func removeLockScreenProgram() throws -> TerminalWallpaperStatus
    func stop() throws -> TerminalWallpaperStatus
    func setPlaybackPaused(_ paused: Bool) throws -> TerminalWallpaperStatus
    func terminate() throws -> TerminalWallpaperStatus
    func restart(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus
    func update(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus
    func updateScaleMode(_ mode: TerminalScaleMode) throws -> TerminalWallpaperStatus
    func resize(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus
    func setLaunchAtLogin(_ enabled: Bool, config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus
    func setPauseOnFullscreen(_ enabled: Bool, config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus
}

protocol TerminalLockScreenCoordinating: Sendable {
    func activate() throws
    func restore() throws
    func restoreUserWallpaper() throws
}

extension TerminalLockScreenCoordinating {
    func restoreUserWallpaper() throws { try restore() }
}

/// The Lock Screen route of a runtime store that is not the user's own (a
/// test fixture): it must never reach the system wallpaper store or the
/// screen-saver selection.
final class IsolatedTerminalLockScreenCoordinator: TerminalLockScreenCoordinating, @unchecked Sendable {
    func activate() throws {}
    func restore() throws {}
}

enum TerminalLockScreenCoordinatorDefaults {
    /// Only the user's own Terminal runtime store drives the system route.
    static func coordinator(for store: TerminalWallpaperRuntimeStore) -> any TerminalLockScreenCoordinating {
        store.appSupportURL.standardizedFileURL
            == TerminalWallpaperRuntimeStore.defaultAppSupportURL().standardizedFileURL
            ? SystemTerminalLockScreenCoordinator(store: store)
            : IsolatedTerminalLockScreenCoordinator()
    }
}

private final class SystemTerminalLockScreenCoordinator: TerminalLockScreenCoordinating, @unchecked Sendable {
    private let installer = LockScreenSaverInstaller()
    private let store: TerminalWallpaperRuntimeStore

    init(store: TerminalWallpaperRuntimeStore) { self.store = store }

    func activate() throws {
        // The config is saved before activation, so it names where the
        // animation plays now. The saver backs the Desktop route only while
        // it shows the Desktop's own animation.
        try installer.activateForTerminal(includeDesktop: store.loadConfig().lockScreenSharesDesktop)
        DistributedNotificationCenter.default().postNotificationName(
            TerminalWallpaperRuntimeNotifications.lockScreenRouteDidChange,
            object: nil, userInfo: nil, deliverImmediately: true
        )
    }
    func restore() throws {
        try installer.restoreAfterTerminal(preferCurrentDesktop: !store.loadConfig().behavior.lockScreenOnly)
    }
    func restoreUserWallpaper() throws { try restore() }
}

extension TerminalWallpaperControlling {
    func startLockScreenOnly(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus {
        var config = config
        config.behavior.lockScreenOnly = true
        return try start(config: config)
    }
    func reconcileDeferredRuntimeUpdateIfRunning() throws -> Bool { false }
    func startLockScreenProgram(_ program: TerminalLockScreenProgram) throws -> TerminalWallpaperStatus {
        throw TerminalWallpaperControllerError.unavailable("A separate Lock Screen animation is unavailable.")
    }
    func removeLockScreenProgram() throws -> TerminalWallpaperStatus {
        throw TerminalWallpaperControllerError.unavailable("A separate Lock Screen animation is unavailable.")
    }
    func setPauseOnFullscreen(_ enabled: Bool, config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus {
        throw TerminalWallpaperControllerError.unavailable("Fullscreen pause controls are unavailable.")
    }
    func ensureCanStart() throws {}
    func reconcileLockScreenIfRunning() throws {}
    func setPlaybackPaused(_ paused: Bool) throws -> TerminalWallpaperStatus {
        throw TerminalWallpaperControllerError.unavailable("Playback controls are unavailable.")
    }
    func updateScaleMode(_ mode: TerminalScaleMode) throws -> TerminalWallpaperStatus {
        throw TerminalWallpaperControllerError.unavailable("Scale updates are unavailable.")
    }
}

/// The names in the shared Lock Screen owner record.
enum LockScreenOwnerName {
    static let video = "video"
    static let terminal = "terminal"
}

enum TerminalWallpaperControllerError: LocalizedError, Equatable {
    case unavailable(String)
    case videoWallpaperAlreadyRunning
    case lockScreenVideoAlreadyRunning
    case lockScreenFrameNotReady
    case guiApplicationNotSupported

    var errorDescription: String? {
        switch self {
        case .unavailable(let message): return message
        case .videoWallpaperAlreadyRunning:
            return "Stop the video wallpaper before starting Terminal Wallpaper."
        case .lockScreenVideoAlreadyRunning:
            return "Stop the Lock Screen-only video before using Terminal Wallpaper on the Lock Screen."
        case .lockScreenFrameNotReady:
            return "The Terminal animation did not draw its first Lock Screen frame within \(Int(NativeTerminalWallpaperController.lockScreenFrameTimeout)) seconds. Try again; if it keeps failing, choose the animation again in Terminal."
        case .guiApplicationNotSupported:
            return "A GUI .app cannot be rendered as a terminal wallpaper. Choose a command-line executable or TUI app."
        }
    }
}

final class NativeTerminalWallpaperController: TerminalWallpaperControlling, @unchecked Sendable {
    private let store: TerminalWallpaperRuntimeStore
    private let helperURL: URL
    private let videoRuntimeIsRunning: () -> Bool
    private let lockScreenVideoIsActive: () -> Bool
    private let lockScreenCoordinator: any TerminalLockScreenCoordinating
    private let lockScreenFrameReadinessWaiter: (TimeInterval, String?) -> Bool
    private let runningAgentNeedsReplacement: () -> Bool
    private let sessionIsLocked: () -> Bool?
    private let systemWallpaperHandoff: @Sendable () -> (@Sendable () -> Void)
    private let applicationStore: WallpaperRuntimeStore?
    private let autostartManager: AutostartManager?
    private struct PendingRuntimeRearm {
        let pid: Int
        let startedAt: TimeInterval
        let previousFrameRevision: String?
    }
    private var pendingRuntimeRearm: PendingRuntimeRearm?
    // Preview speed updates use a separate controller instance. Serialize them
    // with Start/Remove so a stale slider event cannot restore an old command.
    private static let runtimeMutationLock = NSRecursiveLock()
    private var lockScreenOperationLock: NSRecursiveLock { Self.runtimeMutationLock }

    init(
        store: TerminalWallpaperRuntimeStore = TerminalWallpaperRuntimeStore(),
        helperURL: URL? = nil,
        videoRuntimeIsRunning: (() -> Bool)? = nil,
        lockScreenVideoIsActive: (() -> Bool)? = nil,
        lockScreenCoordinator: (any TerminalLockScreenCoordinating)? = nil,
        lockScreenFrameReadinessWaiter: ((TimeInterval, String?) -> Bool)? = nil,
        runningAgentNeedsReplacement: (() -> Bool)? = nil,
        sessionIsLocked: @escaping () -> Bool? = { LockScreenSession.currentIsLocked() },
        systemWallpaperHandoff: @escaping @Sendable () -> (@Sendable () -> Void) =
            SystemWallpaperHandoff.begin
    ) throws {
        self.store = store
        self.systemWallpaperHandoff = systemWallpaperHandoff
        let resolvedHelper = try Self.resolveHelperURL(explicitURL: helperURL)
        self.helperURL = resolvedHelper
        if store.appSupportURL.lastPathComponent == "terminal-wallpaper" {
            let applicationStore = WallpaperRuntimeStore(appSupportURL: store.appSupportURL.deletingLastPathComponent(),
                launchAgentURL: store.launchAgentFileURL.deletingLastPathComponent().appendingPathComponent("com.andrijvergeles.auraflow.plist"))
            self.applicationStore = applicationStore
            self.autostartManager = AutostartManager(store: applicationStore,
                helperURL: applicationStore.appSupportURL.appendingPathComponent("Runtime/AuraWallpaperAgent"),
                terminalHelperURL: resolvedHelper)
        } else {
            self.applicationStore = nil
            self.autostartManager = nil
        }
        self.sessionIsLocked = sessionIsLocked
        self.runningAgentNeedsReplacement = runningAgentNeedsReplacement ?? {
            Self.helperNeedsReplacement(in: store, expectedExecutable: resolvedHelper)
        }
        self.videoRuntimeIsRunning = videoRuntimeIsRunning ?? {
            WallpaperRuntimeStore().status().running
        }
        self.lockScreenVideoIsActive = lockScreenVideoIsActive ?? {
            let videoStore = WallpaperRuntimeStore()
            return videoStore.loadConfig().show_on_lock_screen != false
                && videoStore.loadLockScreenOnlySource() != nil
        }
        self.lockScreenCoordinator = lockScreenCoordinator
            ?? TerminalLockScreenCoordinatorDefaults.coordinator(for: store)
        self.lockScreenFrameReadinessWaiter = lockScreenFrameReadinessWaiter ?? {
            [store] startedAt, previousRevision in
            Self.waitForLockScreenFrame(
                in: store,
                startedAt: startedAt,
                previousRevision: previousRevision
            )
        }
    }

    static func helperNeedsReplacement(in store: TerminalWallpaperRuntimeStore, expectedExecutable: URL) -> Bool {
        guard expectedExecutable.lastPathComponent == "AuraTerminalWallpaperAgent",
              let pid = store.loadPID(), store.processIsAlive(pid: pid),
              let expected = RuntimeExecutableFingerprint.digest(at: expectedExecutable, allowCachedRead: true) else { return false }
        // processIsAlive validates the saved PID and process start time.
        // After an atomic helper update proc_pidpath can no longer resolve
        // the old executable, even though that verified process is still live.
        let health = store.loadHealth()
        return health?.agentPID != pid || health?.executableFingerprint != expected
    }

    func status() throws -> TerminalWallpaperStatus {
        var status = store.status()
        if let applicationStore, applicationStore.loadConfig().login_wallpaper_runtime != nil {
            status.config.behavior.launchAtLogin = WallpaperLoginSelection.enabled(in: applicationStore)
        }
        return status
    }

    func start(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus {
        try start(config: config, explicitlyApplyingLockScreen: false)
    }

    func startLockScreenOnly(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus {
        var config = config
        config.behavior.lockScreenOnly = true
        return try start(config: config, explicitlyApplyingLockScreen: true)
    }

    private func start(config: TerminalWallpaperConfig, explicitlyApplyingLockScreen: Bool) throws -> TerminalWallpaperStatus {
        lockScreenOperationLock.lock()
        defer { lockScreenOperationLock.unlock() }
        var normalized = try validated(config)
        if let applicationStore, FileManager.default.fileExists(atPath: applicationStore.configURL.path) {
            normalized.behavior.launchAtLogin = WallpaperLoginSelection.enabled(in: applicationStore)
        }
        // An existing dedicated video stays on the Lock Screen when a
        // Desktop animation starts beside it. Reject conflicting lock requests.
        let keepsVideo = !normalized.behavior.lockScreenOnly && normalized.lockScreenProgram == nil
            && applicationStore?.loadLockScreenOnlySource() != nil && lockScreenVideoIsActive()
        try ensureCanStart(lockScreenOnly: normalized.behavior.lockScreenOnly, keepingVideo: keepsVideo)
        // Beside another Desktop wallpaper, Launch at Login stays with it.
        let keepsLoginRuntime = normalized.behavior.lockScreenOnly
            && (videoRuntimeIsRunning() || WebWallpaperRuntime.active)
        let previousOwner = store.lockScreenOwner
        if !normalized.behavior.lockScreenOnly {
            try store.setLockScreenOwner(keepsVideo ? LockScreenOwnerName.video : nil)
        }
        let wasRunning = store.processIsAlive(pid: store.loadPID())
        let previousConfig = store.loadConfig()
        // Moving the playing animation between the Desktop and the Lock
        // Screen keeps its process and current screen. A restart would wait
        // for new output, which an animation paused behind a full-screen app
        // never draws, so no fresh Lock Screen frame would arrive.
        let movesPlacementOnly: Bool = {
            guard previousConfig.behavior.lockScreenOnly != normalized.behavior.lockScreenOnly else { return false }
            var moved = previousConfig
            moved.behavior.lockScreenOnly = normalized.behavior.lockScreenOnly
            moved.behavior.launchAtLogin = normalized.behavior.launchAtLogin
            moved.lockScreenProgram = normalized.lockScreenProgram
            return moved == normalized
        }()
        let previousLockScreenPreference = applicationStore?.loadConfig().show_on_lock_screen
        var enabledLockScreenPreference = false
        let startedAt = Date().timeIntervalSince1970
        let previousFrameRevision = Self.lockScreenFrameRevision(in: store)
        do {
            // Lock is an explicit application request, even when the shared
            // playback checkbox was previously off. Ordinary Start/Login do
            // not override that preference.
            if explicitlyApplyingLockScreen, let applicationStore,
               !store.lockScreenPlaybackEnabled {
                var shared = applicationStore.loadConfig()
                shared.show_on_lock_screen = true
                try applicationStore.saveConfig(shared)
                enabledLockScreenPreference = true
            }
            try store.setPlaybackPaused(false)
            try store.saveConfig(normalized)
            if !keepsLoginRuntime { try applyLaunchAtLogin(normalized) }
            if wasRunning, runningAgentNeedsReplacement() {
                try replaceRunningAgent(config: normalized)
            } else if wasRunning {
                try send(movesPlacementOnly ? .update : .restart, config: normalized)
            } else {
                try launchAgent()
                try send(.start, config: normalized)
            }
            // Match the ordinary wallpaper Start sequence: first make the new
            // source available, then re-arm WallpaperAgent so its secure
            // Lock Screen surface binds to that source instead of a stale one.
            if store.lockScreenPlaybackEnabled {
                guard lockScreenFrameReadinessWaiter(startedAt, previousFrameRevision) else {
                    throw TerminalWallpaperControllerError.lockScreenFrameNotReady
                }
                try lockScreenCoordinator.activate()
            }
            if !keepsLoginRuntime { try autostartManager?.selectRuntime(.terminal) }
        } catch {
            if !wasRunning && !keepsVideo { try? lockScreenCoordinator.restore() }
            if !normalized.behavior.lockScreenOnly { try? store.setLockScreenOwner(previousOwner) }
            if wasRunning, movesPlacementOnly {
                // The animation stays where it played.
                try? store.saveConfig(previousConfig)
                try? send(.update, config: previousConfig)
            }
            if normalized.behavior.lockScreenOnly, !wasRunning {
                _ = store.terminateAgent(timeout: 2)
                store.removeCommand()
                store.removeHealth()
                store.removeSharedFrameDescriptor()
                store.removeLockScreenPublication()
                try? store.saveConfig(previousConfig)
            }
            if enabledLockScreenPreference, let applicationStore {
                var shared = applicationStore.loadConfig()
                shared.show_on_lock_screen = previousLockScreenPreference
                try? applicationStore.saveConfig(shared)
            }
            throw error
        }
        return store.status()
    }

    func setPlaybackPaused(_ paused: Bool) throws -> TerminalWallpaperStatus {
        lockScreenOperationLock.lock()
        defer { lockScreenOperationLock.unlock() }
        guard store.processIsAlive(pid: store.loadPID()) else { return store.status() }
        let previous = store.isPlaybackPaused
        guard previous != paused else { return store.status() }
        try store.setPlaybackPaused(paused)
        do {
            try send(paused ? .pause : .resume, config: store.loadConfig())
        } catch {
            try? store.setPlaybackPaused(previous)
            throw error
        }
        return store.status()
    }

    func stop() throws -> TerminalWallpaperStatus {
        lockScreenOperationLock.lock()
        defer { lockScreenOperationLock.unlock() }
        try restoreSystemWallpaperBehindRenderer()
        if store.processIsAlive(pid: store.loadPID()) {
            try send(.stop, config: store.loadConfig())
            guard store.terminateAgent(timeout: 2) else {
                throw TerminalWallpaperControllerError.unavailable(
                    "The Terminal Wallpaper agent did not stop."
                )
            }
        }
        try store.setPlaybackPaused(false)
        store.removeCommand()
        store.removeHealth()
        store.removeSharedFrameDescriptor()
        store.removeLockScreenPublication()
        // The Desktop video, if any, takes the Lock Screen back.
        if store.lockScreenOwner == LockScreenOwnerName.terminal { try? store.setLockScreenOwner(nil) }
        if let applicationStore, WallpaperLoginSelection.runtime(in: applicationStore) == .terminal {
            try autostartManager?.selectRuntime(.removed)
        }
        return store.status()
    }

    /// Keeps the Desktop window and published frame alive until macOS has
    /// drawn its own wallpaper again. Closing them earlier exposes
    /// WallpaperAgent's empty grey surface during its stop/start transaction.
    private func restoreSystemWallpaperBehindRenderer() throws {
        let coversDesktop = store.processIsAlive(pid: store.loadPID())
            && !store.loadConfig().behavior.lockScreenOnly
        let waitUntilDrawn = systemWallpaperHandoff()
        // A video on the Lock Screen owns that route; this animation already
        // gave it back when the video took it.
        if store.lockScreenOwner != LockScreenOwnerName.video {
            try lockScreenCoordinator.restore()
        }
        if coversDesktop { waitUntilDrawn() }
    }

    func terminate() throws -> TerminalWallpaperStatus {
        lockScreenOperationLock.lock()
        defer { lockScreenOperationLock.unlock() }
        try restoreSystemWallpaperBehindRenderer()
        if store.processIsAlive(pid: store.loadPID()) {
            try send(.terminate, config: store.loadConfig())
            guard store.terminateAgent(timeout: 2) else {
                throw TerminalWallpaperControllerError.unavailable(
                    "The Terminal Wallpaper agent did not terminate."
                )
            }
        }
        try store.setPlaybackPaused(false)
        store.removeCommand()
        store.removeHealth()
        store.removeSharedFrameDescriptor()
        store.removeLockScreenPublication()
        if store.lockScreenOwner == LockScreenOwnerName.terminal { try? store.setLockScreenOwner(nil) }
        return store.status()
    }

    func restart(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus {
        lockScreenOperationLock.lock()
        defer { lockScreenOperationLock.unlock() }
        return try start(config: keepingLockScreenProgram(config))
    }

    /// Settings of the Desktop program never drop the Lock Screen's own one.
    private func keepingLockScreenProgram(_ config: TerminalWallpaperConfig) -> TerminalWallpaperConfig {
        var result = config
        if result.lockScreenProgram == nil, !result.behavior.lockScreenOnly {
            result.lockScreenProgram = store.loadConfig().lockScreenProgram
        }
        return result.normalized()
    }

    func startLockScreenProgram(_ program: TerminalLockScreenProgram) throws -> TerminalWallpaperStatus {
        lockScreenOperationLock.lock()
        defer { lockScreenOperationLock.unlock() }
        let previous = store.loadConfig()
        guard store.processIsAlive(pid: store.loadPID()), !previous.behavior.lockScreenOnly else {
            throw TerminalWallpaperControllerError.unavailable(
                "Start a Terminal animation on the Desktop first, then choose another one for the Lock Screen.")
        }
        var next = previous
        next.lockScreenProgram = program
        next = next.normalized()
        guard let lockConfig = next.lockScreenProgramConfig else {
            throw TerminalWallpaperControllerError.unavailable(
                "This animation already plays on the Desktop and the Lock Screen.")
        }
        _ = try validated(lockConfig)
        if lockScreenVideoIsActive() { throw TerminalWallpaperControllerError.lockScreenVideoAlreadyRunning }
        // This animation takes the Lock Screen from a Desktop video, if any.
        if store.lockScreenOwner != nil { try? store.setLockScreenOwner(nil) }
        let previousLockScreenPreference = applicationStore?.loadConfig().show_on_lock_screen
        var enabledLockScreenPreference = false
        let startedAt = Date().timeIntervalSince1970
        let previousFrameRevision = Self.lockScreenFrameRevision(in: store)
        do {
            // An explicit Lock Screen choice, like Lock Screen Only.
            if let applicationStore, !store.lockScreenPlaybackEnabled {
                var shared = applicationStore.loadConfig()
                shared.show_on_lock_screen = true
                try applicationStore.saveConfig(shared)
                enabledLockScreenPreference = true
            }
            try store.saveConfig(next)
            try send(.update, config: next)
            guard lockScreenFrameReadinessWaiter(startedAt, previousFrameRevision) else {
                throw TerminalWallpaperControllerError.lockScreenFrameNotReady
            }
            try lockScreenCoordinator.activate()
        } catch {
            // The Desktop keeps its animation; the Lock Screen keeps what it showed.
            try? store.saveConfig(previous)
            try? send(.update, config: previous)
            if enabledLockScreenPreference, let applicationStore {
                var shared = applicationStore.loadConfig()
                shared.show_on_lock_screen = previousLockScreenPreference
                try? applicationStore.saveConfig(shared)
            } else if store.lockScreenPlaybackEnabled {
                try? lockScreenCoordinator.activate()
            }
            throw error
        }
        return store.status()
    }

    func removeLockScreenProgram() throws -> TerminalWallpaperStatus {
        lockScreenOperationLock.lock()
        defer { lockScreenOperationLock.unlock() }
        var next = store.loadConfig()
        guard next.lockScreenProgram != nil else { return store.status() }
        let previous = next
        next.lockScreenProgram = nil
        do {
            try store.saveConfig(next)
            if store.processIsAlive(pid: store.loadPID()) {
                try send(.update, config: next)
                if store.lockScreenPlaybackEnabled { try lockScreenCoordinator.activate() }
            }
        } catch {
            try? store.saveConfig(previous)
            try? send(.update, config: previous)
            throw error
        }
        return store.status()
    }

    func update(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus {
        lockScreenOperationLock.lock()
        defer { lockScreenOperationLock.unlock() }
        let normalized = try validated(keepingLockScreenProgram(config))
        let previous = store.loadConfig()
        try store.saveConfig(normalized)
        if store.processIsAlive(pid: store.loadPID()) {
            let action: TerminalWallpaperCommandAction = previous.command == normalized.command
                ? .update
                : .restart
            try send(action, config: normalized)
        }
        return store.status()
    }

    func updateScaleMode(_ mode: TerminalScaleMode) throws -> TerminalWallpaperStatus {
        lockScreenOperationLock.lock()
        defer { lockScreenOperationLock.unlock() }
        // Read the applied configuration under the same lock as Start/Remove.
        // A late scale event must neither apply preview drafts nor revive an agent.
        let previous = store.loadConfig()
        guard store.processIsAlive(pid: store.loadPID()), previous.render.scaleMode != mode else {
            return store.status()
        }
        var current = previous
        current.render.scaleMode = mode
        try store.saveConfig(current)
        do {
            try send(.update, config: current)
        } catch {
            try? store.saveConfig(previous)
            throw error
        }
        return store.status()
    }

    func updateNativeSpeed(_ speed: Double, matching command: TerminalCommandConfiguration) throws -> TerminalWallpaperStatus {
        lockScreenOperationLock.lock()
        defer { lockScreenOperationLock.unlock() }
        var current = store.loadConfig()
        guard TerminalNativeSpeed.profile(for: command) != nil, store.processIsAlive(pid: store.loadPID()) else {
            return store.status()
        }
        if current.command != command, var program = current.lockScreenProgram, program.command == command {
            // The separate Lock Screen animation in the preview.
            let previousProgram = program
            program.nativeSpeed = speed
            current.lockScreenProgram = program
            current = current.normalized()
            guard current.lockScreenProgram != previousProgram else { return store.status() }
            try store.saveConfig(current)
            try send(.update, config: current)
            return store.status()
        }
        guard current.command == command else { return store.status() }
        let previousSpeed = current.nativeSpeed
        current.nativeSpeed = speed
        current = current.normalized()
        guard current.nativeSpeed != previousSpeed else { return store.status() }
        try store.saveConfig(current)
        try send(.update, config: current)
        return store.status()
    }

    func resize(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus {
        lockScreenOperationLock.lock()
        defer { lockScreenOperationLock.unlock() }
        let normalized = try validated(keepingLockScreenProgram(config))
        try store.saveConfig(normalized)
        if store.processIsAlive(pid: store.loadPID()) {
            try send(.resize, config: normalized)
        }
        return store.status()
    }

    func setLaunchAtLogin(_ enabled: Bool, config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus {
        lockScreenOperationLock.lock()
        defer { lockScreenOperationLock.unlock() }
        let running = store.processIsAlive(pid: store.loadPID())
        let previous = store.loadConfig()
        let previousRegistration = store.launchAgentEnabled()
        var normalized = (running ? previous : config).normalized()
        if enabled { normalized = try validated(normalized) }
        normalized.behavior.launchAtLogin = enabled
        do {
            try store.saveConfig(normalized)
            if let autostartManager {
                _ = try autostartManager.setEnabled(enabled, runtime: .terminal)
            } else if enabled { try store.enableLaunchAgent(helperPath: helperURL.path) }
            else { try store.removeLoginLaunchAgent() }
            // This preference changes future registration only. In particular,
            // do not send a renderer update that could reseed its saver frame.
            return store.status()
        } catch {
            try? store.saveConfig(previous)
            if previousRegistration { try? store.enableLaunchAgent(helperPath: helperURL.path) }
            else { try? store.removeLoginLaunchAgent() }
            throw error
        }
    }

    private func applyLaunchAtLogin(_ config: TerminalWallpaperConfig) throws {
        if config.behavior.launchAtLogin {
            try store.enableLaunchAgent(helperPath: helperURL.path)
        } else if store.launchAgentEnabled() {
            store.disableLaunchAgent()
        }
    }

    func setPauseOnFullscreen(_ enabled: Bool, config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus {
        lockScreenOperationLock.lock()
        defer { lockScreenOperationLock.unlock() }
        let running = store.processIsAlive(pid: store.loadPID())
        let previous = store.loadConfig()
        var updated = (running ? previous : config).normalized()
        updated.behavior.pauseOnFullscreen = enabled
        do {
            try store.saveConfig(updated)
            if running { try send(.update, config: updated) }
            return store.status()
        } catch {
            try? store.saveConfig(previous)
            throw error
        }
    }

    func ensureCanStart() throws {
        try ensureCanStart(lockScreenOnly: false)
    }

    /// A Lock Screen-only terminal animation may run beside a Web wallpaper
    /// or a Desktop video that left the Lock Screen to it.
    private func ensureCanStart(lockScreenOnly: Bool, keepingVideo: Bool = false) throws {
        if WebWallpaperRuntime.active, !lockScreenOnly {
            throw TerminalWallpaperControllerError.unavailable("Remove the Web wallpaper before starting Terminal Wallpaper.")
        }
        if videoRuntimeIsRunning(), !(lockScreenOnly && store.lockScreenOwner == LockScreenOwnerName.terminal) {
            throw TerminalWallpaperControllerError.videoWallpaperAlreadyRunning
        }
        if !keepingVideo && lockScreenVideoIsActive() {
            throw TerminalWallpaperControllerError.lockScreenVideoAlreadyRunning
        }
    }

    func reconcileLockScreenIfRunning() throws {
        lockScreenOperationLock.lock()
        defer { lockScreenOperationLock.unlock() }
        guard store.processIsAlive(pid: store.loadPID()) else { return }
        guard store.lockScreenPlaybackEnabled else { return }
        try ensureCanStart()
        let updated = try reconcileRuntimeUpdateIfRunning(requiresOwnedHealth: false)
        if !updated, pendingRuntimeRearm == nil { try lockScreenCoordinator.activate() }
    }

    // A GUI opened while locked/paused may have installed a new helper file
    // without replacing the running process. Retry that update after unlock;
    // a healthy helper must not re-arm providers on every session poll.
    func reconcileDeferredRuntimeUpdateIfRunning() throws -> Bool {
        try reconcileRuntimeUpdateIfRunning(requiresOwnedHealth: true)
    }

    private func reconcileRuntimeUpdateIfRunning(requiresOwnedHealth: Bool) throws -> Bool {
        lockScreenOperationLock.lock()
        defer { lockScreenOperationLock.unlock() }
        guard let pid = store.loadPID(), store.processIsAlive(pid: pid), !store.isPlaybackPaused,
              sessionIsLocked() == false else { return false }
        if let pending = pendingRuntimeRearm, pending.pid != pid { pendingRuntimeRearm = nil }
        if pendingRuntimeRearm == nil {
            // A fresh helper can publish its PID before its initial health.
            // Missing health is not proof of an outdated executable.
            if requiresOwnedHealth {
                guard let health = store.loadHealth(), health.agentPID == pid,
                      health.executableFingerprint?.isEmpty == false else { return false }
            }
            guard runningAgentNeedsReplacement() else { return false }
            try ensureCanStart()
            let startedAt = Date().timeIntervalSince1970
            let previousRevision = Self.lockScreenFrameRevision(in: store)
            let config = store.loadConfig()
            guard sessionIsLocked() == false, !store.isPlaybackPaused else { return false }
            try replaceRunningAgent(config: config)
            guard let replacementPID = store.loadPID(), store.processIsAlive(pid: replacementPID) else {
                throw TerminalWallpaperControllerError.unavailable("The updated Terminal helper did not start.")
            }
            pendingRuntimeRearm = .init(pid: replacementPID, startedAt: startedAt, previousFrameRevision: previousRevision)
        }
        guard let pending = pendingRuntimeRearm else { return false }
        try ensureCanStart()
        if store.lockScreenPlaybackEnabled {
            guard Self.hasReadySharedFrame(in: store, pid: pending.pid)
                    || lockScreenFrameReadinessWaiter(pending.startedAt, pending.previousFrameRevision) else {
                throw TerminalWallpaperControllerError.lockScreenFrameNotReady
            }
            // A slow first frame or provider failure must remain retryable
            // after the new helper's fingerprint already matches the file.
            guard sessionIsLocked() == false, !store.isPlaybackPaused else { return false }
            if store.lockScreenPlaybackEnabled { try lockScreenCoordinator.activate() }
        }
        pendingRuntimeRearm = nil
        return true
    }

    // The caller persists the shared checkbox before notifying the helper.
    // Leave its desktop PTY and preview surface alive on either transition.
    func setShowOnLockScreen(_ enabled: Bool) throws {
        lockScreenOperationLock.lock()
        defer { lockScreenOperationLock.unlock() }
        guard store.processIsAlive(pid: store.loadPID()) else { return }
        let startedAt = Date().timeIntervalSince1970
        let previousRevision = Self.lockScreenFrameRevision(in: store)
        // Update without a Terminal preset is understood by older running
        // helpers too. A new enum value would be silently ignored until the
        // helper could safely be replaced after unlock/resume.
        try send(.update)
        if enabled {
            if let pid = store.loadPID(), Self.hasReadySharedFrame(in: store, pid: pid) {
                // OFF only hides this source; the desktop's completed GPU
                // surface remains owned by the same live helper. Reuse it
                // immediately instead of waiting for another PNG readback.
                try store.saveLockScreenHeartbeat(.init(pid: pid))
            } else if !lockScreenFrameReadinessWaiter(startedAt, previousRevision) {
                throw TerminalWallpaperControllerError.lockScreenFrameNotReady
            }
            try lockScreenCoordinator.activate()
        } else {
            store.removeLockScreenPublication()
            try lockScreenCoordinator.restoreUserWallpaper()
        }
    }

    private static func hasReadySharedFrame(in store: TerminalWallpaperRuntimeStore, pid: Int) -> Bool {
        guard store.processIsAlive(pid: pid),
              let health = store.loadHealth(), health.agentPID == pid,
              health.available, health.running, health.lastError == nil,
              let descriptor = store.loadSharedFrameDescriptor(), descriptor.agentPID == pid,
              descriptor.width > 0, descriptor.height > 0,
              let surface = IOSurfaceLookup(descriptor.surfaceID) else { return false }
        return IOSurfaceGetWidth(surface) == descriptor.width && IOSurfaceGetHeight(surface) == descriptor.height
    }

    private func validated(_ config: TerminalWallpaperConfig) throws -> TerminalWallpaperConfig {
        let normalized = config.normalized()
        guard !normalized.command.executable.isEmpty else {
            throw TerminalWallpaperControllerError.unavailable("Enter an executable command first.")
        }
        if normalized.command.executable.lowercased().hasSuffix(".app") {
            throw TerminalWallpaperControllerError.guiApplicationNotSupported
        }
        if let catalogItemID = normalized.command.catalogItemID,
           let catalogItem = TerminalWallpaperCatalog.item(id: catalogItemID),
           catalogItem.resolvedExecutable() == nil {
            throw TerminalWallpaperControllerError.unavailable(
                "\(catalogItem.title) is not installed or is no longer available."
            )
        }
        return normalized
    }

    private func send(_ action: TerminalWallpaperCommandAction, config: TerminalWallpaperConfig? = nil) throws {
        try store.saveCommand(TerminalWallpaperRuntimeCommand(action: action, config: config))
        DistributedNotificationCenter.default().post(
            name: TerminalWallpaperRuntimeNotifications.commandDidChange,
            object: nil,
            userInfo: nil
        )
    }

    private func replaceRunningAgent(config: TerminalWallpaperConfig) throws {
        guard store.terminateAgent(timeout: 2) else {
            throw TerminalWallpaperControllerError.unavailable("The previous Terminal Wallpaper helper did not stop for its update.")
        }
        try launchAgent()
        try send(.start, config: config)
    }

    private func launchAgent() throws {
        let task = Process()
        task.executableURL = helperURL
        task.arguments = ["--config", store.configURL.path]
        do {
            try task.run()
            try store.savePID(task.processIdentifier)
        } catch {
            throw TerminalWallpaperControllerError.unavailable(
                "Could not launch Terminal Wallpaper agent: \(error.localizedDescription)"
            )
        }
    }

    /// How long a Start waits for the helper's first Lock Screen frame. A
    /// helper launched just now loads AppKit and Metal and starts its program
    /// first; right after login or wake, beside a video that is starting too,
    /// that takes well over the few seconds a running helper needs.
    static let lockScreenFrameTimeout: TimeInterval = 20

    static func waitForLockScreenFrame(
        in store: TerminalWallpaperRuntimeStore,
        startedAt: TimeInterval,
        previousRevision: String?,
        timeout: TimeInterval = lockScreenFrameTimeout,
        now: () -> Date = Date.init,
        sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
    ) -> Bool {
        let deadline = now().addingTimeInterval(timeout)
        repeat {
            let time = now().timeIntervalSince1970
            // No frame can come without a live helper.
            guard let expectedPID = store.loadPID(), store.processIsAlive(pid: expectedPID) else { return false }
            let heartbeat = store.loadLockScreenHeartbeat()
            let revision = lockScreenFrameRevision(in: store)
            if let heartbeat,
               heartbeat.pid == expectedPID,
               heartbeat.updatedAt > startedAt,
               heartbeat.isFresh(at: time),
               revision != nil,
               revision != previousRevision {
                return true
            }
            // Nor after the helper reported that its program failed.
            if let health = store.loadHealth(), health.agentPID == expectedPID,
               health.updatedAt > startedAt, health.lastError != nil {
                return false
            }
            sleep(0.05)
        } while now() < deadline
        return false
    }

    private static func lockScreenFrameRevision(in store: TerminalWallpaperRuntimeStore) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(
            atPath: store.lockScreenFrameURL.path
        ),
              let modifiedAt = attributes[.modificationDate] as? Date else { return nil }
        let fileNumber = String(describing: attributes[.systemFileNumber] ?? "?")
        let size = String(describing: attributes[.size] ?? "?")
        return "\(fileNumber):\(size):\(modifiedAt.timeIntervalSince1970)"
    }

    static func resolveHelperURL(explicitURL: URL?) throws -> URL {
        if let explicitURL {
            guard FileManager.default.isExecutableFile(atPath: explicitURL.path) else {
                throw TerminalWallpaperControllerError.unavailable(
                    "Terminal Wallpaper agent is not executable: \(explicitURL.path)"
                )
            }
            return explicitURL
        }
        if let override = ProcessInfo.processInfo.environment["AURAFLOW_TERMINAL_AGENT_PATH"],
           FileManager.default.isExecutableFile(atPath: override) {
            return URL(fileURLWithPath: override)
        }
        let bundleCandidate = bundledHelperURL(in: Bundle.main.bundleURL)
        if FileManager.default.isExecutableFile(atPath: bundleCandidate.path) {
            return try installLoginHelperBundle(from: Bundle.main.bundleURL
                .appendingPathComponent("Contents/Helpers/AuraTerminalWallpaperAgent.app"),
                runtimeDirectory: WallpaperRuntimeStore.defaultAppSupportURL().appendingPathComponent("Runtime"))
        }
        let sibling = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent()
            .appendingPathComponent("AuraTerminalWallpaperAgent")
        if FileManager.default.isExecutableFile(atPath: sibling.path) {
            return sibling
        }
        throw TerminalWallpaperControllerError.unavailable(
            "Terminal Wallpaper agent is not bundled with AuraFlow."
        )
    }

    static func bundledHelperURL(in appURL: URL) -> URL {
        appURL.appendingPathComponent(
            "Contents/Helpers/AuraTerminalWallpaperAgent.app/Contents/MacOS/AuraTerminalWallpaperAgent"
        )
    }

    static func installLoginHelperBundle(from source: URL, runtimeDirectory: URL) throws -> URL {
        let target = runtimeDirectory.appendingPathComponent("AuraTerminalWallpaperAgent.app")
        let relative = "Contents/MacOS/AuraTerminalWallpaperAgent"
        let executable = target.appendingPathComponent(relative)
        if let sourceDigest = RuntimeExecutableFingerprint.digest(at: source.appendingPathComponent(relative)),
           sourceDigest == RuntimeExecutableFingerprint.digest(at: executable) {
            // A copy installed by an earlier build may still carry the mark.
            DownloadQuarantine.clear(at: target)
            return executable
        }
        try FileManager.default.createDirectory(at: runtimeDirectory, withIntermediateDirectories: true)
        let staging = runtimeDirectory.appendingPathComponent(".terminal-login-\(UUID()).app")
        try FileManager.default.copyItem(at: source, to: staging)
        defer { try? FileManager.default.removeItem(at: staging) }
        DownloadQuarantine.clear(at: staging)
        if FileManager.default.fileExists(atPath: target.path) {
            _ = try FileManager.default.replaceItemAt(target, withItemAt: staging)
        } else {
            try FileManager.default.moveItem(at: staging, to: target)
        }
        return executable
    }
}
