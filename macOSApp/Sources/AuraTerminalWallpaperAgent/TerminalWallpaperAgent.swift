import AppKit
import AuraTerminalRendering
import AuraTerminalWallpaperCore
import AuraWallpaperCore
import Darwin
import Foundation
import Metal
import OSLog

@MainActor
final class TerminalWallpaperAgentDelegate: NSObject, NSApplicationDelegate {
    private let logger = Logger(
        subsystem: "com.andrijvergeles.auraflow",
        category: "terminal-wallpaper"
    )
    private let store: TerminalWallpaperRuntimeStore
    private let framePublisher: TerminalLockScreenFramePublisher
    private let managesLockScreenPresentation: Bool
    private var lockScreenPresentation: TerminalLockScreenPresentation?
    private let metalDevice = MTLCreateSystemDefaultDevice()
    private var config: TerminalWallpaperConfig
    private var parserSize: (columns: Int, rows: Int)?
    private let parserQueue = DispatchQueue(label: "com.andrijvergeles.auraflow.terminal-parser", qos: .userInitiated)
    /// The parser and its bookkeeping live on `parserQueue`.
    private let parserState = TerminalParserState()
    private var childGeneration: UInt64 = 0
    private var displayGeneration: UInt64 = 0
    private var snapshotRequestInFlight = false
    private let session = TerminalPTYSession()
    private var windows: [TerminalWallpaperWindow] = []
    private var retainedLockScreenWindows: [TerminalWallpaperWindow] = []
    private var displayRecoveryPending = false
    private let screensProvider: () -> [NSScreen]
    private let desktopWindowPresenter: (NSWindow) -> Void
    private let executableFingerprint = RuntimeExecutableFingerprint.digest(at: URL(fileURLWithPath: CommandLine.arguments[0]))
    private var latestSnapshot: TerminalGridSnapshot?
    private var commandTimer: Timer?
    private var healthTimer: Timer?
    private var frameTimer: Timer?
    private var fullscreenTimer: Timer?
    private(set) var fullscreenPausePolicy = TerminalFullscreenPausePolicy()
    private let fullscreenApplicationIsActive: () -> Bool
    private var previewActivity = TerminalPreviewActivity()
    private let previewActivityUptime: () -> TimeInterval
    private let previewClientIsRunning: (Int) -> Bool
    private var lockScreenIsLocked = false
    private var lockScreenPlaybackEnabled = false
    private var outputPublication = TerminalOutputPublicationState()
    private var lastCommandID: String?
    private var frames = 0
    private var renderedFrames = 0
    private var lastError: String?
    private var childStartedAt: Date?
    private var framesAtChildStart = 0
    private var reportedNoOutput = false
    private var terminating = false
    private var publishedSharedFrameDescriptor: TerminalSharedFrameDescriptor?
    /// A second program that plays only on the Lock Screen while the
    /// Desktop windows keep this configuration's own program.
    private var lockLane: TerminalLockScreenProgramLane?

    init(configurationURL: URL, managesLockScreenPresentation: Bool = true,
         screensProvider: @escaping () -> [NSScreen] = { NSScreen.screens },
         framePublisher: TerminalLockScreenFramePublisher? = nil,
         desktopWindowPresenter: @escaping (NSWindow) -> Void = { $0.orderBack(nil); $0.orderFrontRegardless() },
         fullscreenApplicationIsActive: (() -> Bool)? = nil,
         previewActivityUptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         previewClientIsRunning: @escaping (Int) -> Bool = { value in
             guard let pid = pid_t(exactly: value), pid > 0 else { return false }
             return kill(pid, 0) == 0 || errno == EPERM
         }) {
        let supportURL = configurationURL.deletingLastPathComponent()
        store = TerminalWallpaperRuntimeStore(appSupportURL: supportURL)
        self.framePublisher = framePublisher ?? TerminalLockScreenFramePublisher(store: store)
        self.managesLockScreenPresentation = managesLockScreenPresentation
        self.screensProvider = screensProvider
        self.desktopWindowPresenter = desktopWindowPresenter
        self.fullscreenApplicationIsActive = fullscreenApplicationIsActive ?? { Self.detectFullscreenApplication() }
        self.previewActivityUptime = previewActivityUptime
        self.previewClientIsRunning = previewClientIsRunning
        config = store.loadConfig()
        fullscreenPausePolicy.manuallyPaused = store.isPlaybackPaused
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // Saved commands belong to the previous process. In particular an old
        // Stop or Update must not kill or overwrite this fresh login session.
        lastCommandID = store.loadCommand()?.id
        framePublisher.revoke()
        store.removeSharedFrameDescriptor()
        logger.info("Terminal Wallpaper agent started")
        try? store.savePID()
        installNotifications()
        lockScreenPresentation = managesLockScreenPresentation ? TerminalLockScreenPresentation() : nil
        lockScreenPresentation?.onLockStateChange = { [weak self] locked in
            self?.lockScreenIsLocked = locked
            self?.lockScreenStateChanged(locked)
        }
        syncLockScreenPlaybackPolicy()
        framePublisher.configure(maxFPS: config.render.maxFPS)
        rebuildRuntime()
        reconcileLockLane()
        startFrameTimer()
        startFullscreenMonitoring()
        commandTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollCommand() }
        }
        healthTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self, self.displayRecoveryPending, !self.screensProvider().isEmpty { self.screensChanged() }
                self?.writeHealth()
            }
        }
        writeHealth()
        DistributedNotificationCenter.default().post(
            name: TerminalWallpaperRuntimeNotifications.agentDidStart,
            object: nil,
            userInfo: nil
        )
    }

    func applicationWillTerminate(_ notification: Notification) {
        terminating = true
        lockScreenPresentation?.stop()
        commandTimer?.invalidate()
        healthTimer?.invalidate()
        frameTimer?.invalidate()
        fullscreenTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        session.stop()
        lockLane?.stop()
        lockLane = nil
        framePublisher.revoke()
        for window in windows { window.orderOut(nil) }
        windows.removeAll()
        retainedLockScreenWindows.removeAll()
        store.removePID()
        store.removeHealth()
    }

    @objc private func screensChanged() {
        guard !terminating else { return }
        guard !screensProvider().isEmpty else {
            displayRecoveryPending = true
            logger.notice("Preserving Lock Screen frames while displays are unavailable")
            return
        }
        displayRecoveryPending = false
        if config.render.columns == nil || config.render.rows == nil {
            if session.childPID != nil {
                rebuildRuntime(restartChild: false)
            } else {
                // A finished static command cannot redraw on SIGWINCH. Keep
                // its complete snapshot instead of truncating or rerunning it.
                rebuildWindows()
            }
        } else {
            rebuildWindows()
        }
        lockLane?.screensChanged(captureEnabled: lockScreenIsLocked)
        updateFullscreenPausePolicy()
        writeHealth()
    }

    @objc private func commandChanged() {
        pollCommand()
    }

    private func installNotifications() {
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(previewActivityChanged),
            name: TerminalWallpaperRuntimeNotifications.previewActivityDidChange,
            object: nil, suspensionBehavior: .deliverImmediately)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(commandChanged),
            name: TerminalWallpaperRuntimeNotifications.commandDidChange,
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(screensChanged),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        for name in [NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification,
                     NSWorkspace.screensDidWakeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(restoreDesktopPresentation), name: name, object: nil
            )
        }
    }

    @objc private func restoreDesktopPresentation() {
        guard !terminating else { return }
        updateFullscreenPausePolicy()
        // WindowServer can detach desktop windows during sleep, session and
        // Spaces transitions. Restore the existing surfaces without restarting
        // the command (which may have completed successfully) or losing pause.
        for window in windows { window.restoreDesktopPresentation() }
    }

    private func pollCommand() {
        guard !terminating,
              let command = store.loadCommand(),
              command.id != lastCommandID
        else { return }
        lastCommandID = command.id
        let previousConfiguration = config
        // Ordinary settings and compatibility login metadata must not revoke
        // or reseed the current saver publication. Only its own toggle asks
        // for an explicit fresh Lock Screen seed.
        let lockScreenSync = command.action == .syncLockScreen || (command.action == .update && command.config == nil)
        syncLockScreenPlaybackPolicy(forceSeed: lockScreenSync)
        if let commandConfig = command.config {
            let oldFPS = config.render.maxFPS
            config = commandConfig.normalized()
            try? store.saveConfig(config)
            framePublisher.configure(maxFPS: config.render.maxFPS)
            if oldFPS != config.render.maxFPS { startFrameTimer() }
        }
        fullscreenPausePolicy.manuallyPaused = store.isPlaybackPaused
        switch command.action {
        case .start, .restart:
            rebuildRuntime()
        case .update:
            var previousWithoutRate = previousConfiguration
            previousWithoutRate.playbackSpeed = config.playbackSpeed
            previousWithoutRate.nativeSpeed = config.nativeSpeed
            previousWithoutRate.render.scaleMode = config.render.scaleMode
            previousWithoutRate.behavior.launchAtLogin = config.behavior.launchAtLogin
            // This setting is applied by the pause policy below; keep the
            // existing PTY, parser, windows and Lock Screen publication.
            previousWithoutRate.behavior.pauseOnFullscreen = config.behavior.pauseOnFullscreen
            // The Lock Screen program has its own lane; the Desktop keeps
            // its PTY and windows when only that program changes.
            previousWithoutRate.lockScreenProgram = config.lockScreenProgram
            if previousWithoutRate != config {
                rebuildRuntime(restartChild: previousConfiguration.command != config.command)
            } else if previousConfiguration.render.scaleMode != config.render.scaleMode {
                // Scale belongs to presentation, not the PTY/parser or source
                // canvas. This also redraws the retained frame after EOF.
                applyLatestSnapshot()
            }
            if TerminalNativeSpeed.changed(from: previousConfiguration, to: config),
               let profile = TerminalNativeSpeed.profile(for: config.command) {
                if let input = profile.input(for: config), session.childPID != nil {
                    do { try session.writeInput(input) }
                    catch { lastError = error.localizedDescription }
                } else {
                    rebuildRuntime(preserveWindows: true)
                }
            }
        case .pause, .resume, .syncLockScreen:
            // Read the latest persisted intent, including when a newer Update
            // supersedes a Pause notification. Never recreate the PTY here.
            break
        case .resize:
            restartSessionForCurrentGeometry()
        case .stop, .terminate:
            NSApp.terminate(nil)
        }
        reconcileLockLane(restart: command.action == .restart)
        updateFullscreenPausePolicy()
        synchronizePlaybackPause()
        writeHealth()
    }

    private func rebuildRuntime(restartChild: Bool = true, preserveWindows: Bool = false) {
        if !preserveWindows { displayGeneration &+= 1 }
        snapshotRequestInFlight = false
        _ = parserState.takePendingData()
        guard !config.command.executable.isEmpty else {
            lastError = "No executable configured."
            childGeneration &+= 1
            outputPublication = TerminalOutputPublicationState()
            session.stop()
            rebuildWindows()
            return
        }
        let geometry = logicalGeometry()
        if restartChild {
            // Keep the last published image while replacing the child. The
            // Lock Screen runs in a separate process and otherwise briefly
            // loses its only content source before the new PTY paints a frame.
            childGeneration &+= 1
            session.stop()
            outputPublication = TerminalOutputPublicationState()
        }
        if restartChild || parserSize == nil {
            // Retained windows reject older revisions. A new child must begin
            // after the last displayed snapshot, even though its grid is new.
            let initialRevision = preserveWindows ? (latestSnapshot?.revision ?? 0) &+ 1 : 0
            let state = parserState, generation = childGeneration
            let snapshot = parserQueue.sync { () -> TerminalGridSnapshot? in
                state.generation = generation
                state.parser = VTParser(columns: geometry.columns, rows: geometry.rows, initialRevision: initialRevision)
                state.publishedRevision = state.parser?.grid.currentRevision
                return state.parser?.grid.snapshot()
            }
            if !preserveWindows { latestSnapshot = snapshot }
            parserSize = geometry
        } else if parserSize?.columns != geometry.columns || parserSize?.rows != geometry.rows {
            let state = parserState
            latestSnapshot = parserQueue.sync { () -> TerminalGridSnapshot? in
                state.parser?.resize(columns: geometry.columns, rows: geometry.rows)
                state.publishedRevision = state.parser?.grid.currentRevision
                return state.parser?.grid.snapshot()
            }
            if session.childPID != nil {
                try? session.resize(columns: geometry.columns, rows: geometry.rows)
            }
            parserSize = geometry
        }
        if !preserveWindows { rebuildWindows() }
        guard restartChild || session.childPID != nil else { return }
        if restartChild {
            childStartedAt = Date()
            framesAtChildStart = frames
            reportedNoOutput = false
            let generation = childGeneration
            do {
                _ = try session.start(
                    command: TerminalNativeSpeed.launchCommand(for: config),
                    columns: geometry.columns,
                    rows: geometry.rows,
                    onData: { [weak self] data in self?.consume(data, generation: generation) },
                    onExit: { [weak self] code in
                        DispatchQueue.main.async {
                            guard self?.childGeneration == generation else { return }
                            self?.childExited(code: code)
                        }
                    }
                )
                lastError = nil
                if producerPlaybackIsPaused {
                    try? session.setPaused(true)
                }
            } catch {
                lastError = error.localizedDescription
                logger.error("Could not start child process: \(error.localizedDescription, privacy: .public)")
            }
        }
        if !preserveWindows { applyLatestSnapshot() }
    }

    private func restartSessionForCurrentGeometry() {
        guard session.childPID != nil || outputPublication.exitCode == 0 else {
            rebuildRuntime()
            return
        }
        rebuildRuntime(restartChild: false)
    }

    private func consume(_ data: Data, generation: UInt64) {
        let state = parserState
        parserQueue.async {
            guard state.generation == generation else { return }
            state.parser?.feed(data)
            // Do not let the timer consume the dirty flag before the bytes
            // have entered the parser (a single static chunk may be the last).
            state.markPendingData()
        }
    }

    private func startFrameTimer() {
        frameTimer?.invalidate()
        frameTimer = nil
        guard !producerPlaybackIsPaused else { return }
        let interval = 1.0 / Double(max(config.render.maxFPS, 1))
        frameTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.publishLatestSnapshot() }
        }
        frameTimer?.tolerance = interval * 0.1
    }

    private func publishLatestSnapshot() {
        requestDesktopSeedIfNeeded()
        guard !terminating, !snapshotRequestInFlight else { return }
        guard parserState.takePendingData() else { return }
        snapshotRequestInFlight = true
        let generation = displayGeneration
        let requestedChildGeneration = childGeneration
        let state = parserState
        parserQueue.async { [weak self] in
            var snapshot: TerminalGridSnapshot?
            if let parser = state.parser,
               parser.grid.currentRevision != state.publishedRevision {
                snapshot = parser.grid.snapshot()
                state.publishedRevision = snapshot?.revision
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.displayGeneration == generation,
                      self.childGeneration == requestedChildGeneration else { return }
                self.snapshotRequestInFlight = false
                guard let snapshot,
                      snapshot.revision > (self.latestSnapshot?.revision ?? 0) ||
                      snapshot.columns != self.latestSnapshot?.columns ||
                      snapshot.rows != self.latestSnapshot?.rows
                else { return }
                self.latestSnapshot = snapshot
                self.outputPublication.receive(snapshot)
                self.frames += 1
                if self.frames == self.framesAtChildStart + 1, self.outputPublication.exitCode == nil {
                    self.lastError = nil
                    self.reportedNoOutput = false
                }
                self.applyLatestSnapshot()
            }
        }
    }

    private func childExited(code: Int32) {
        guard !terminating else { return }
        // EOF follows all PTY data. Drain the parser before deciding whether
        // this is a successful static wallpaper, even if no timer has fired.
        let previousRevision = latestSnapshot?.revision
        let state = parserState
        latestSnapshot = parserQueue.sync { () -> TerminalGridSnapshot? in
            let snapshot = state.parser?.grid.snapshot()
            state.publishedRevision = snapshot?.revision
            return snapshot
        }
        if let latestSnapshot { outputPublication.receive(latestSnapshot) }
        if latestSnapshot?.revision != previousRevision { frames += 1 }
        outputPublication.finish(code)
        lastError = outputPublication.error
        if lastError == nil {
            logger.info("Terminal program completed successfully; retaining static output")
            // A multi-chunk static program may have seeded the Lock Screen
            // with its first partial frame. Replace that seed with the final
            // snapshot, invalidating any readback still owned by the old one.
            framePublisher.beginDesktopGeneration()
            applyLatestSnapshot()
            if lockScreenPlaybackEnabled, lockLane == nil {
                windows.first?.requestLockScreenSeedCapture(refresh: true)
            }
        } else {
            logger.error("Terminal program exited with status \(code)")
        }
        writeHealth()
    }

    private func rebuildWindows() {
        let availableScreens = screensProvider()
        guard !availableScreens.isEmpty else {
            displayRecoveryPending = true
            return
        }
        guard let metalDevice else {
            lastError = "Metal is unavailable on this Mac."
            return
        }
        displayRecoveryPending = false
        displayGeneration &+= 1
        framePublisher.beginDesktopGeneration()
        // The saver may still be reading this IOSurface. Keep its owner and
        // descriptor alive until a replacement GPU frame has completed.
        if retainedLockScreenWindows.isEmpty { retainedLockScreenWindows = windows }
        for window in windows {
            window.onLockScreenFrame = nil
            window.onSharedFrame = nil
            window.orderOut(nil)
        }
        windows.removeAll()
        let screens = config.behavior.allDisplays && !config.behavior.lockScreenOnly
            ? availableScreens : Array(availableScreens.prefix(1))
        let effectsStore = WallpaperEffectsStore(appSupportURL: store.appSupportURL.deletingLastPathComponent())
        windows = screens.map {
            TerminalWallpaperWindow(screen: $0, device: metalDevice, effectsStore: effectsStore,
                desktopPresentationEnabled: !config.behavior.lockScreenOnly, desktopPresenter: desktopWindowPresenter)
        }
        wireDesktopLockScreenSource()
        for window in windows {
            window.setDesktopPresentationPaused(fullscreenPausePolicy.playbackIsPaused || config.behavior.lockScreenOnly)
            window.setRendererPaused(producerPlaybackIsPaused)
            window.setLockScreenCaptureEnabled(lockScreenIsLocked && lockLane == nil)
            if !window.isVisible { window.restoreDesktopPresentation() }
        }
        applyLatestSnapshot()
    }

    /// The first Desktop window feeds the Lock Screen and the shared surface,
    /// unless a separate Lock Screen program does.
    private func wireDesktopLockScreenSource() {
        for window in windows {
            window.onLockScreenFrame = nil
            window.onSharedFrame = nil
        }
        guard lockLane == nil, let firstWindow = windows.first else { return }
        let generation = displayGeneration
        firstWindow.onLockScreenFrame = { [weak self] bytes, width, height in
            guard let self, self.displayGeneration == generation, self.lockLane == nil,
                  self.outputPublication.canPublish(childRunning: self.session.childPID != nil) else { return }
            self.publishLockScreenFrame(bytes, width: width, height: height)
        }
        firstWindow.onSharedFrame = { [weak self] descriptor, sequence in
            guard let self, self.displayGeneration == generation, self.lockLane == nil,
                  self.outputPublication.canPublish(childRunning: self.session.childPID != nil) else { return }
            self.publishSharedFrame(descriptor, sequence: sequence)
        }
    }

    private func publishLockScreenFrame(_ bytes: Data, width: Int, height: Int) {
        guard !terminating, lockScreenPlaybackEnabled, store.lockScreenPlaybackEnabled else { return }
        if lockScreenIsLocked {
            framePublisher.publish(bytes, width: width, height: height)
        } else {
            framePublisher.publishDesktopSeed(bytes, width: width, height: height)
        }
    }

    private func publishSharedFrame(_ descriptor: TerminalSharedFrameDescriptor, sequence: UInt64) {
        guard !terminating else { return }
        if publishedSharedFrameDescriptor != descriptor {
            do {
                try store.saveSharedFrameDescriptor(descriptor)
                publishedSharedFrameDescriptor = descriptor
                retainedLockScreenWindows.removeAll()
            } catch {
                logger.error("Could not publish terminal preview surface: \(error.localizedDescription, privacy: .public)")
                return
            }
        }
        DistributedNotificationCenter.default().postNotificationName(
            TerminalWallpaperRuntimeNotifications.sharedFrameDidUpdate,
            object: nil,
            userInfo: [
                "surface_id": NSNumber(value: descriptor.surfaceID),
                "width": NSNumber(value: descriptor.width),
                "height": NSNumber(value: descriptor.height),
                "agent_pid": NSNumber(value: descriptor.agentPID),
                "generation": descriptor.generation,
                "sequence": NSNumber(value: sequence),
            ],
            deliverImmediately: true
        )
    }

    /// Starts, replaces or stops the separate Lock Screen program to match
    /// the configuration. The Desktop program, its windows and the Lock
    /// Screen presentation keep running throughout.
    private func reconcileLockLane(restart: Bool = false) {
        guard !terminating else { return }
        let wanted = config.lockScreenProgramConfig
        // Compare only the program, speed and look: Launch at Login and the
        // other Desktop settings never restart or reseed the Lock Screen.
        if !restart, lockLane.map(\.config).map(TerminalLockScreenProgram.init) == wanted.map(TerminalLockScreenProgram.init) {
            return
        }
        let hadLane = lockLane != nil
        lockLane?.stop()
        lockLane = nil
        guard let wanted else {
            guard hadLane else { return }
            // The Desktop program feeds the Lock Screen again: replace the
            // separate program's seed and surface with its current frame.
            framePublisher.beginDesktopGeneration()
            wireDesktopLockScreenSource()
            for window in windows { window.setLockScreenCaptureEnabled(lockScreenIsLocked) }
            applyLatestSnapshot()
            if lockScreenPlaybackEnabled, outputPublication.canPublish(childRunning: session.childPID != nil) {
                windows.first?.requestLockScreenSeedCapture(refresh: true)
            }
            return
        }
        guard let metalDevice else {
            lastError = "Metal is unavailable on this Mac."
            return
        }
        let lane = TerminalLockScreenProgramLane(
            config: wanted, device: metalDevice,
            effectsStore: WallpaperEffectsStore(appSupportURL: store.appSupportURL.deletingLastPathComponent()),
            screensProvider: screensProvider)
        lane.onLockScreenFrame = { [weak self] bytes, width, height in
            self?.publishLockScreenFrame(bytes, width: width, height: height)
        }
        lane.onSharedFrame = { [weak self] descriptor, sequence in
            self?.publishSharedFrame(descriptor, sequence: sequence)
        }
        lane.onSnapshotApplied = { [weak self, weak lane] in
            guard let self, let lane, self.lockLane === lane else { return }
            self.requestDesktopSeedIfNeeded()
        }
        lane.onStaticOutputCompleted = { [weak self, weak lane] in
            guard let self, let lane, self.lockLane === lane else { return }
            self.framePublisher.beginDesktopGeneration()
            if self.lockScreenPlaybackEnabled { lane.requestLockScreenSeedCapture(refresh: true) }
        }
        lockLane = lane
        // Never show the Desktop program's last frame for the new program.
        framePublisher.beginDesktopGeneration()
        wireDesktopLockScreenSource()
        for window in windows { window.setLockScreenCaptureEnabled(false) }
        lane.start(paused: producerPlaybackIsPaused, captureEnabled: lockScreenIsLocked)
        logger.notice("Terminal Lock Screen program started beside the Desktop program")
    }

    private func applyLatestSnapshot() {
        guard let latestSnapshot else { return }
        let render = TerminalWallpaperCanvas.renderConfiguration(
            command: config.command, render: config.render, snapshot: latestSnapshot)
        let background = TerminalRGBA(red: config.render.background.red * config.render.backgroundOpacity,
            green: config.render.background.green * config.render.backgroundOpacity,
            blue: config.render.background.blue * config.render.backgroundOpacity)
        for window in windows {
            window.update(snapshot: latestSnapshot, configuration: render, presentationBackground: background)
            renderedFrames += 1
        }
        requestDesktopSeedIfNeeded()
    }

    private func requestDesktopSeedIfNeeded() {
        if let lockLane {
            guard !terminating, lockScreenPlaybackEnabled, framePublisher.needsDesktopSeed,
                  store.lockScreenPlaybackEnabled else { return }
            lockLane.requestLockScreenSeedCapture()
            return
        }
        guard !terminating,
              lockScreenPlaybackEnabled,
              framePublisher.needsDesktopSeed,
              outputPublication.canPublish(childRunning: session.childPID != nil),
              store.lockScreenPlaybackEnabled,
              let firstWindow = windows.first else { return }
        firstWindow.requestLockScreenSeedCapture()
    }

    func lockScreenStateChanged(_ locked: Bool) {
        guard lockScreenPlaybackEnabled, store.lockScreenPlaybackEnabled else { return }
        lockScreenIsLocked = locked
        framePublisher.setLockScreenActive(locked)
        for window in windows { window.setLockScreenCaptureEnabled(locked && lockLane == nil) }
        lockLane?.setLockScreenCaptureEnabled(locked)
        updateFullscreenPausePolicy()
        if !locked { restoreDesktopPresentation() }
    }

    private func syncLockScreenPlaybackPolicy(forceSeed: Bool = false) {
        let enabled = store.lockScreenPlaybackEnabled
        guard enabled != lockScreenPlaybackEnabled || (enabled && forceSeed) else { return }
        let changed = enabled != lockScreenPlaybackEnabled
        lockScreenPlaybackEnabled = enabled
        if enabled {
            if changed { MainActor.assumeIsolated { lockScreenPresentation?.start() } }
            framePublisher.beginDesktopGeneration()
            if let lockLane {
                lockLane.requestLockScreenSeedCapture(refresh: true)
            } else if outputPublication.canPublish(childRunning: session.childPID != nil) {
                // A static command has already exited. Redraw its retained
                // composition rather than waiting for new PTY bytes.
                applyLatestSnapshot()
                windows.first?.requestLockScreenSeedCapture(refresh: true)
            }
            framePublisher.refreshHeartbeat()
        } else {
            MainActor.assumeIsolated { lockScreenPresentation?.stop() }
            lockScreenIsLocked = false
            framePublisher.revoke()
            for window in windows { window.setLockScreenCaptureEnabled(false) }
            lockLane?.setLockScreenCaptureEnabled(false)
            updateFullscreenPausePolicy()
        }
    }

    /// The interval of the poll that is running now, so tests can check how
    /// soon an automatic pause is released without measuring wall time.
    var activeFullscreenPollingInterval: TimeInterval? { fullscreenTimer?.timeInterval }

    private var fullscreenPollingInterval: TimeInterval {
        fullscreenPausePolicy.isPaused && !fullscreenPausePolicy.manuallyPaused ? 0.2 : 1
    }

    private var producerPlaybackIsPaused: Bool {
        let previewVisible = previewActivity.hasVisibleClient(
            at: previewActivityUptime(), processIsRunning: previewClientIsRunning)
        return fullscreenPausePolicy.manuallyPaused || store.isPlaybackPaused
            || (fullscreenPausePolicy.isPaused && !previewVisible)
    }

    @objc private func previewActivityChanged(_ notification: Notification) {
        guard !terminating,
              let message = TerminalPreviewActivityMessage(userInfo: notification.userInfo),
              message.agentPID == Int(getpid()) else { return }
        previewActivity.update(clientPID: message.clientPID, visible: message.isVisible, at: previewActivityUptime())
        synchronizePlaybackPause()
    }

    private func startFullscreenMonitoring() {
        fullscreenTimer?.invalidate()
        let timer = Timer(timeInterval: fullscreenPollingInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateFullscreenPausePolicy() }
        }
        timer.tolerance = fullscreenPollingInterval * 0.1
        fullscreenTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func updateFullscreenPausePolicy() {
        guard !terminating else { return }
        defer {
            if let fullscreenTimer, fullscreenTimer.timeInterval != fullscreenPollingInterval {
                startFullscreenMonitoring()
            }
        }
        let screenLocked = lockScreenIsLocked
        let enabled = config.behavior.pauseOnFullscreen
        let foregroundIsFullscreen = enabled && !screenLocked
            ? fullscreenApplicationIsActive()
            : false
        let changed = fullscreenPausePolicy.update(
            enabled: enabled,
            screenLocked: screenLocked,
            foregroundIsFullscreen: foregroundIsFullscreen
        )

        let playbackPaused = producerPlaybackIsPaused
        if let paused = changed, let childPID = session.childPID {
            do {
                try session.setPaused(playbackPaused)
                logger.notice("Terminal wallpaper fullscreen pause=\(paused), child=\(childPID)")
            } catch {
                logger.error("Could not change terminal process pause state: \(error.localizedDescription, privacy: .public)")
                fullscreenPausePolicy.restoreAfterFailedProcessSignal(to: !paused)
                return
            }
        }
        synchronizePlaybackPause()
    }

    private func synchronizePlaybackPause() {
        let paused = producerPlaybackIsPaused
        if session.childPID != nil {
            do { try session.setPaused(paused) }
            catch { lastError = error.localizedDescription; return }
        }
        for window in windows {
            window.setDesktopPresentationPaused(fullscreenPausePolicy.playbackIsPaused || config.behavior.lockScreenOnly)
            window.setRendererPaused(paused)
        }
        lockLane?.setPaused(paused)
        if paused {
            frameTimer?.invalidate()
            frameTimer = nil
        } else if frameTimer == nil {
            startFrameTimer()
            applyLatestSnapshot()
        }
    }

    private static func detectFullscreenApplication() -> Bool {
        MainActor.assumeIsolated { FullscreenApplicationDetector.currentIsFullscreen() }
    }

    private func logicalGeometry() -> (columns: Int, rows: Int) {
        let screen = screensProvider().first
        if screen == nil, let parserSize { return parserSize }
        let cellMetrics = TerminalFontMetrics.cellMetrics(for: config.render)
        return TerminalRenderGeometry.viewportGrid(
            configuration: config.render,
            logicalWidth: Double(screen?.frame.width ?? 1920),
            logicalHeight: Double(screen?.frame.height ?? 1080),
            cellWidth: cellMetrics.width,
            lineHeight: cellMetrics.height
        )
    }

    private func writeHealth() {
        framePublisher.refreshHeartbeat()
        let geometry = logicalGeometry()
        let childPID = session.childPID.map(Int.init)
        if let childStartedAt,
           childPID != nil,
           !producerPlaybackIsPaused,
           frames == framesAtChildStart,
           !reportedNoOutput,
           Date().timeIntervalSince(childStartedAt) >= 3 {
            lastError = "The child is running but produced no terminal output. Choose a TUI or command-line program, not a GUI app."
            reportedNoOutput = true
            logger.error("Terminal child produced no output after 3 seconds")
        }
        let health = TerminalWallpaperHealth(
            available: true,
            fresh: true,
            running: childPID != nil || outputPublication.canPublish(childRunning: false),
            childRunning: childPID != nil,
            childPID: childPID,
            screens: windows.count,
            columns: geometry.columns,
            rows: geometry.rows,
            frames: frames,
            renderedFrames: renderedFrames,
            lastError: lastError ?? lockLane?.lastError.map { "Lock Screen program: \($0)" },
            agentPID: Int(getpid()),
            executableFingerprint: executableFingerprint
        )
        try? store.saveHealth(health)
    }
}

/// Turns the stop signals into an orderly quit on the main queue.
enum TerminalAgentTermination {
    static let signals: [Int32] = [SIGTERM, SIGINT]

    static func install(signals: [Int32] = signals, queue: DispatchQueue = .main,
                        _ quit: @escaping @Sendable () -> Void) -> [DispatchSourceSignal] {
        signals.map { sig in
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: queue)
            source.setEventHandler(handler: quit)
            source.resume()
            return source
        }
    }
}

@main
struct AuraTerminalWallpaperAgentMain {
    static func main() {
        let arguments = CommandLine.arguments
        let configurationURL: URL
        if let index = arguments.firstIndex(of: "--config"), index + 1 < arguments.count {
            configurationURL = URL(fileURLWithPath: arguments[index + 1])
        } else {
            configurationURL = TerminalWallpaperRuntimeStore.defaultAppSupportURL()
                .appendingPathComponent("config.json")
        }
        let app = NSApplication.shared
        let delegate = TerminalWallpaperAgentDelegate(configurationURL: configurationURL)
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        // AuraFlow stops this helper with SIGTERM. Quit through AppKit so
        // applicationWillTerminate hands the Desktop and Lock Screen back;
        // dying on the signal would leave them on a surface nobody draws.
        let signalSources = TerminalAgentTermination.install { Task { @MainActor in NSApp.terminate(nil) } }
        withExtendedLifetime(signalSources) { app.run() }
    }
}

/// The terminal parser and its bookkeeping. Everything but the pending-data
/// flag is used only on the agent's parser queue; the flag has its own lock
/// because the main thread's frame timer consumes it.
private final class TerminalParserState: @unchecked Sendable {
    var parser: VTParser?
    var generation: UInt64 = 0
    var publishedRevision: UInt64?
    private let pendingLock = NSLock()
    private var pendingData = false

    func markPendingData() {
        pendingLock.lock(); pendingData = true; pendingLock.unlock()
    }

    /// Returns whether bytes arrived since the last call, and clears it.
    func takePendingData() -> Bool {
        pendingLock.lock(); defer { pendingLock.unlock() }
        let pending = pendingData
        pendingData = false
        return pending
    }
}
