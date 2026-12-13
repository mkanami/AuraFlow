import AppKit
import AuraTerminalRendering
import AuraTerminalWallpaperCore
import AuraWallpaperCore
import Foundation
import Metal
import OSLog

/// The second program of a helper whose Desktop plays another one: its own
/// PTY, parser and one hidden producer window, like a Lock Screen-only
/// helper. The delegate keeps the Lock Screen presentation, frame
/// publication and pause policy, which stay shared by every source.
@MainActor
final class TerminalLockScreenProgramLane {
    private let logger = Logger(subsystem: "com.andrijvergeles.auraflow", category: "terminal-wallpaper")
    private(set) var config: TerminalWallpaperConfig
    private let device: MTLDevice
    private let effectsStore: WallpaperEffectsStore
    private let screensProvider: () -> [NSScreen]
    private let session = TerminalPTYSession()
    private let parserQueue = DispatchQueue(label: "com.andrijvergeles.auraflow.terminal-lock-parser", qos: .userInitiated)
    private let parserState = TerminalLaneParserState()
    private var childGeneration: UInt64 = 0
    private var displayGeneration: UInt64 = 0
    private var snapshotRequestInFlight = false
    private var latestSnapshot: TerminalGridSnapshot?
    private var frameTimer: Timer?
    private var paused = false
    private var stopped = false
    private(set) var window: TerminalWallpaperWindow?
    private(set) var outputPublication = TerminalOutputPublicationState()
    private(set) var lastError: String?
    var childPID: Int32? { session.childPID }
    var canPublish: Bool { outputPublication.canPublish(childRunning: session.childPID != nil) }

    /// Wired by the delegate to its shared Lock Screen publication.
    var onLockScreenFrame: ((Data, Int, Int) -> Void)?
    var onSharedFrame: ((TerminalSharedFrameDescriptor, UInt64) -> Void)?
    /// The program completed with static output: reseed the Lock Screen.
    var onStaticOutputCompleted: (() -> Void)?
    /// New output reached the producer: the Lock Screen may need its first seed.
    var onSnapshotApplied: (() -> Void)?

    init(config: TerminalWallpaperConfig, device: MTLDevice, effectsStore: WallpaperEffectsStore,
         screensProvider: @escaping () -> [NSScreen]) {
        self.config = config
        self.device = device
        self.effectsStore = effectsStore
        self.screensProvider = screensProvider
    }

    func start(paused: Bool, captureEnabled: Bool) {
        self.paused = paused
        rebuildWindow(captureEnabled: captureEnabled)
        startChild()
        startFrameTimer()
    }

    func stop() {
        stopped = true
        childGeneration &+= 1
        frameTimer?.invalidate()
        frameTimer = nil
        session.stop()
        window?.onLockScreenFrame = nil
        window?.onSharedFrame = nil
        window?.orderOut(nil)
        window = nil
    }

    /// The Desktop's display set changed. The hidden producer follows the
    /// first display; a finished static program keeps its snapshot.
    func screensChanged(captureEnabled: Bool) {
        guard !stopped, !screensProvider().isEmpty else { return }
        let geometry = logicalGeometry()
        let state = parserState
        latestSnapshot = parserQueue.sync { () -> TerminalGridSnapshot? in
            state.parser?.resize(columns: geometry.columns, rows: geometry.rows)
            state.publishedRevision = state.parser?.grid.currentRevision
            return state.parser?.grid.snapshot()
        }
        if session.childPID != nil { try? session.resize(columns: geometry.columns, rows: geometry.rows) }
        rebuildWindow(captureEnabled: captureEnabled)
    }

    func setPaused(_ paused: Bool) {
        guard !stopped else { return }
        self.paused = paused
        if session.childPID != nil {
            do { try session.setPaused(paused) } catch { lastError = error.localizedDescription }
        }
        window?.setRendererPaused(paused)
        if paused {
            frameTimer?.invalidate()
            frameTimer = nil
        } else if frameTimer == nil {
            startFrameTimer()
            applyLatestSnapshot()
        }
    }

    func setLockScreenCaptureEnabled(_ enabled: Bool) {
        window?.setLockScreenCaptureEnabled(enabled)
    }

    func requestLockScreenSeedCapture(refresh: Bool = false) {
        guard canPublish else { return }
        if refresh { applyLatestSnapshot() }
        window?.requestLockScreenSeedCapture(refresh: refresh)
    }

    private func rebuildWindow(captureEnabled: Bool) {
        guard let screen = screensProvider().first else { return }
        displayGeneration &+= 1
        window?.onLockScreenFrame = nil
        window?.onSharedFrame = nil
        window?.orderOut(nil)
        // Lock Screen only: the window is solely an offscreen IOSurface
        // producer and is never ordered onto the Desktop.
        let window = TerminalWallpaperWindow(screen: screen, device: device, effectsStore: effectsStore,
            desktopPresentationEnabled: false, desktopPresenter: { _ in })
        let generation = displayGeneration
        window.onLockScreenFrame = { [weak self] bytes, width, height in
            guard let self, !self.stopped, self.displayGeneration == generation, self.canPublish else { return }
            self.onLockScreenFrame?(bytes, width, height)
        }
        window.onSharedFrame = { [weak self] descriptor, sequence in
            guard let self, !self.stopped, self.displayGeneration == generation, self.canPublish else { return }
            self.onSharedFrame?(descriptor, sequence)
        }
        window.setDesktopPresentationPaused(true)
        window.setRendererPaused(paused)
        window.setLockScreenCaptureEnabled(captureEnabled)
        self.window = window
        applyLatestSnapshot()
    }

    private func startChild() {
        guard !config.command.executable.isEmpty else {
            lastError = "No executable configured for the Lock Screen."
            return
        }
        let geometry = logicalGeometry()
        childGeneration &+= 1
        let generation = childGeneration
        let state = parserState
        latestSnapshot = parserQueue.sync { () -> TerminalGridSnapshot? in
            state.generation = generation
            state.parser = VTParser(columns: geometry.columns, rows: geometry.rows, initialRevision: 0)
            state.publishedRevision = state.parser?.grid.currentRevision
            return state.parser?.grid.snapshot()
        }
        outputPublication = TerminalOutputPublicationState()
        do {
            _ = try session.start(
                command: TerminalNativeSpeed.launchCommand(for: config),
                columns: geometry.columns,
                rows: geometry.rows,
                onData: { [weak self] data in self?.consume(data, generation: generation) },
                onExit: { [weak self] code in
                    DispatchQueue.main.async { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self, self.childGeneration == generation else { return }
                            self.childExited(code: code)
                        }
                    }
                }
            )
            lastError = nil
            if paused { try? session.setPaused(true) }
        } catch {
            lastError = error.localizedDescription
            logger.error("Could not start the Lock Screen program: \(error.localizedDescription, privacy: .public)")
        }
        applyLatestSnapshot()
    }

    private nonisolated func consume(_ data: Data, generation: UInt64) {
        let state = parserState
        parserQueue.async {
            guard state.generation == generation else { return }
            state.parser?.feed(data)
            state.markPendingData()
        }
    }

    private func startFrameTimer() {
        frameTimer?.invalidate()
        frameTimer = nil
        guard !paused, !stopped else { return }
        let interval = 1.0 / Double(max(config.render.maxFPS, 1))
        frameTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.publishLatestSnapshot() }
        }
        frameTimer?.tolerance = interval * 0.1
    }

    private func publishLatestSnapshot() {
        guard !stopped, !snapshotRequestInFlight, parserState.takePendingData() else { return }
        snapshotRequestInFlight = true
        let requestedChildGeneration = childGeneration
        let state = parserState
        parserQueue.async { [weak self] in
            var snapshot: TerminalGridSnapshot?
            if let parser = state.parser, parser.grid.currentRevision != state.publishedRevision {
                snapshot = parser.grid.snapshot()
                state.publishedRevision = snapshot?.revision
            }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.childGeneration == requestedChildGeneration else { return }
                    self.snapshotRequestInFlight = false
                    guard let snapshot,
                          snapshot.revision > (self.latestSnapshot?.revision ?? 0)
                            || snapshot.columns != self.latestSnapshot?.columns
                            || snapshot.rows != self.latestSnapshot?.rows else { return }
                    self.latestSnapshot = snapshot
                    self.outputPublication.receive(snapshot)
                    self.applyLatestSnapshot()
                    self.onSnapshotApplied?()
                }
            }
        }
    }

    private func childExited(code: Int32) {
        guard !stopped else { return }
        let state = parserState
        latestSnapshot = parserQueue.sync { () -> TerminalGridSnapshot? in
            let snapshot = state.parser?.grid.snapshot()
            state.publishedRevision = snapshot?.revision
            return snapshot
        }
        if let latestSnapshot { outputPublication.receive(latestSnapshot) }
        outputPublication.finish(code)
        lastError = outputPublication.error
        if lastError == nil {
            applyLatestSnapshot()
            onStaticOutputCompleted?()
        } else {
            logger.error("Lock Screen terminal program exited with status \(code)")
        }
    }

    private func applyLatestSnapshot() {
        guard let latestSnapshot, let window else { return }
        let render = TerminalWallpaperCanvas.renderConfiguration(
            command: config.command, render: config.render, snapshot: latestSnapshot)
        let background = TerminalRGBA(red: config.render.background.red * config.render.backgroundOpacity,
            green: config.render.background.green * config.render.backgroundOpacity,
            blue: config.render.background.blue * config.render.backgroundOpacity)
        window.update(snapshot: latestSnapshot, configuration: render, presentationBackground: background)
    }

    private func logicalGeometry() -> (columns: Int, rows: Int) {
        let screen = screensProvider().first
        let cellMetrics = TerminalFontMetrics.cellMetrics(for: config.render)
        return TerminalRenderGeometry.viewportGrid(
            configuration: config.render,
            logicalWidth: Double(screen?.frame.width ?? 1920),
            logicalHeight: Double(screen?.frame.height ?? 1080),
            cellWidth: cellMetrics.width,
            lineHeight: cellMetrics.height
        )
    }
}

/// The Lock Screen program's parser, used only on its lane's parser queue
/// except for the pending-data flag, which the main-thread timer consumes.
private final class TerminalLaneParserState: @unchecked Sendable {
    var parser: VTParser?
    var generation: UInt64 = 0
    var publishedRevision: UInt64?
    private let pendingLock = NSLock()
    private var pendingData = false

    func markPendingData() {
        pendingLock.lock(); pendingData = true; pendingLock.unlock()
    }

    func takePendingData() -> Bool {
        pendingLock.lock(); defer { pendingLock.unlock() }
        let pending = pendingData
        pendingData = false
        return pending
    }
}
