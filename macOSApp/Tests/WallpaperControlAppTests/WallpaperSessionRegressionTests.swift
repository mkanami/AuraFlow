import AppKit
import AVFoundation
@testable import AuraWallpaperCore
import QuartzCore
import Testing
@testable import AuraWallpaperAgent
@testable import WallpaperControlApp

@MainActor
private final class WallpaperSessionFixture {
    let root: URL
    let store: WallpaperRuntimeStore
    var locked = false
    var agent: WallpaperAgentDelegate?
    let launchctlCalls: SessionLaunchctlCalls
    let presentWindow: ((NSWindow, WallpaperPresentationMode) -> Void)?
    let screensProvider: () -> [NSScreen]
    let fullscreenApplicationIsActive: @MainActor () -> Bool
    let displaysAreAsleep: @MainActor () -> Bool?
    let uptime: () -> TimeInterval

    init(presentWindow: ((NSWindow, WallpaperPresentationMode) -> Void)? = nil,
         screensProvider: @escaping () -> [NSScreen] = { NSScreen.screens },
         fullscreenApplicationIsActive: @escaping @MainActor () -> Bool = { false },
         displaysAreAsleep: @escaping @MainActor () -> Bool? = { false },
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) throws {
        self.presentWindow = presentWindow
        self.screensProvider = screensProvider
        self.fullscreenApplicationIsActive = fullscreenApplicationIsActive
        self.displaysAreAsleep = displaysAreAsleep
        self.uptime = uptime
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory.appendingPathComponent("AuraSessionRegression-\(UUID())")
        let calls = SessionLaunchctlCalls()
        launchctlCalls = calls
        store = WallpaperRuntimeStore(appSupportURL: root, launchAgentURL: root.appendingPathComponent("login.plist"),
            launchctlRunner: { arguments in
                calls.values.append(arguments)
                return LaunchctlResult(succeeded: arguments.first != "print", output: "not loaded")
            })
        try store.ensureDirectories()
    }

    func start(stalePauseCommand: Bool = false, pauseOnFullscreen: Bool = false) async throws -> WallpaperAgentDelegate {
        let movie = root.appendingPathComponent("animated.mp4")
        try await makeSessionRegressionMovie(movie)
        let config = ControlConfig(video_path: movie.path, playback_speed: 1, autostart: true,
            pause_on_fullscreen: pauseOnFullscreen, show_on_lock_screen: true)
        try store.saveConfig(config)
        // Both files really survive a process/OS restart. The cached first
        // frame must not become the final presentation or replay an old Pause.
        _ = try store.ensureCurrentStillFrame(from: movie)
        if stalePauseCommand { try store.saveCommand(.init(operationID: 10, action: .pause, config: config)) }
        let agent = WallpaperAgentDelegate(store: store, lockScreenPlatform: UnsupportedAdapter(),
            presentWindow: presentWindow,
            screensProvider: screensProvider,
            displaysAreAsleep: displaysAreAsleep, uptime: uptime,
            observesSystemEvents: false, sessionIsLocked: { [weak self] in self?.locked },
            fullscreenApplicationIsActive: fullscreenApplicationIsActive)
        self.agent = agent
        agent.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        agent.pollCommand()
        return agent
    }

    func cleanup() {
        agent?.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        agent = nil
        try? FileManager.default.removeItem(at: root)
    }

    func setLocked(_ value: Bool) {
        locked = value
        agent?.handleSessionNotification(expectedLocked: value)
    }
}

// These cases use real decoded frames, but intercept every window ordering
// operation. The fixture never presents its wallpaper on the user's Desktop.
@Suite(.serialized)
struct HiddenLoginPlaybackTests {
    @Test @MainActor
    func installedDesktopAgentReceivesEffectsWithoutThePreviewOrPlaybackCommands() async throws {
        let fixture = try WallpaperSessionFixture(presentWindow: { _, _ in })
        defer { fixture.cleanup() }
        let effectsStore = WallpaperEffectsStore(appSupportURL: fixture.root)
        try effectsStore.save(WallpaperEffectsPreset.sunlight.settings)
        let agent = try await fixture.start()
        let views = agent.windows.compactMap { $0.contentView as? WallpaperEffectsView }
        let view = try #require(views.first)
        let player = agent.player
        let command = fixture.store.loadCommand()
        #expect(view.status.surface == "desktop" && view.settings == WallpaperEffectsPreset.sunlight.settings)
        var settings = WallpaperEffectsPreset.aurora.settings
        settings.parallaxAmount = 0.8
        settings.flareEnabled = true
        settings.rainEnabled = true
        settings.rainColor = .red
        try effectsStore.save(settings)
        let deadline = Date().addingTimeInterval(2)
        while view.settings != settings, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(view.settings == settings)
        agent.samplePlaybackHealth()
        let status = try #require(fixture.store.loadHealth()?.effects?.first)
        #expect(status.surface == "desktop" && status.enabled && status.pauseReason == "hidden")
        #expect(agent.player === player && fixture.store.loadCommand() == command)
        #expect(agent.windows.allSatisfy { !$0.isVisible })
    }

    @Test @MainActor
    func loginBeforeDisplaysAreReadyRecoversAWindowWithoutRestartingTheDecoder() async throws {
        var displaysAvailable = false
        let fixture = try WallpaperSessionFixture(presentWindow: { _, _ in },
            screensProvider: { displaysAvailable ? NSScreen.screens : [] })
        defer { fixture.cleanup() }
        let agent = try await fixture.start()
        let player = try #require(agent.player)
        #expect(agent.windows.isEmpty)
        displaysAvailable = true
        agent.samplePlaybackHealth()
        try await requireAdvancingWallpaper(agent)
        #expect(agent.player === player)
        #expect(!agent.windows.isEmpty && agent.windows.allSatisfy { !$0.isVisible })
    }

    @Test @MainActor
    func loginPreferenceChangesFutureJobsWhileDecodedPlaybackContinues() async throws {
        let fixture = try WallpaperSessionFixture(presentWindow: { _, _ in })
        defer { fixture.cleanup() }
        let agent = try await fixture.start()
        try await requireAdvancingWallpaper(agent)
        let player = agent.player
        let pid = fixture.store.loadPID()
        let command = fixture.store.loadCommand()
        let manager = AutostartManager(store: fixture.store, helperURL: fixture.root.appendingPathComponent("helper"))
        for enabled in [false, true] {
            _ = try manager.setEnabled(enabled)
            try await requireAdvancingWallpaper(agent)
            #expect(agent.player === player)
            #expect(fixture.store.loadPID() == pid && fixture.store.loadCommand() == command)
            #expect(agent.windows.allSatisfy { !$0.isVisible })
            #expect(fixture.launchctlCalls.values.allSatisfy { $0.first == "print" })
        }
    }

    @Test @MainActor
    func loginDecodesMotionBeforePresentingAndNeverUsesACachedDesktopStill() async throws {
        var presentations = 0
        let fixture = try WallpaperSessionFixture(presentWindow: { _, _ in presentations += 1 })
        defer { fixture.cleanup() }
        let agent = try await fixture.start(stalePauseCommand: true)
        #expect(presentations == 0)
        #expect(agent.windows.allSatisfy { !$0.isVisible })
        #expect(agent.windows.allSatisfy { $0.contentView?.layer?.contents == nil })
        try await requireAdvancingWallpaper(agent)
        #expect(presentations > 0)
        #expect(agent.windows.allSatisfy { !$0.isVisible })
        let player = agent.player
        fixture.setLocked(true)
        fixture.setLocked(false)
        try await requireAdvancingWallpaper(agent)
        #expect(agent.player === player)
        #expect(agent.windows.allSatisfy { !$0.isVisible })
    }
}

// Changing wallpaper must never expose the desktop underneath. Window ordering
// is intercepted, so nothing appears on the user's Desktop.
@Suite(.serialized)
struct WallpaperHandoffTests {
    enum LockPath: CaseIterable { case none, manualLock, idleSaverWithDelayedNotification, missedNotification, sleepAndWake }

    @MainActor private func reload(_ fixture: WallpaperSessionFixture, _ agent: WallpaperAgentDelegate, to name: String) throws {
        var config = fixture.store.loadConfig()
        let next = fixture.root.appendingPathComponent(name)
        if name.hasSuffix(".mp4"), !FileManager.default.fileExists(atPath: next.path), name != "broken.mp4" {
            try FileManager.default.copyItem(at: URL(fileURLWithPath: config.video_path), to: next)
        }
        config.video_path = next.path
        try fixture.store.saveCommand(.init(action: .reload, config: config))
        agent.pollCommand()
    }

    @MainActor private func waitForHandoff(_ agent: WallpaperAgentDelegate) async throws {
        let deadline = Date().addingTimeInterval(6)
        while !agent.outgoingWindows.isEmpty {
            try #require(Date() < deadline, "The old wallpaper must leave once the new one is on screen")
            pumpSessionRegressionAppKit()
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test(arguments: LockPath.allCases) @MainActor
    func previousWallpaperStaysUntilTheNextOneIsOnScreen(path: LockPath) async throws {
        var presented: [ObjectIdentifier] = []
        let fixture = try WallpaperSessionFixture(presentWindow: { window, _ in presented.append(ObjectIdentifier(window)) })
        defer { fixture.cleanup() }
        let agent = try await fixture.start()
        try await requireAdvancingWallpaper(agent)
        let old = agent.windows
        presented.removeAll()
        try reload(fixture, agent, to: "next.mp4")
        #expect(agent.outgoingWindows.elementsEqual(old, by: { $0 === $1 }), "Nothing may be ordered out before the next frame is decoded")
        #expect(!agent.windows.contains { window in old.contains { $0 === window } })
        #expect(presented.isEmpty)

        // The replacement cannot be presented behind a secure session, however
        // macOS got there, and the old wallpaper must still cover the unlock.
        switch path {
        case .none: break
        case .manualLock: fixture.setLocked(true)
        case .idleSaverWithDelayedNotification, .missedNotification: fixture.locked = true
        case .sleepAndWake: agent.systemWillSleep(); fixture.setLocked(true)
        }
        if path != .none {
            let until = Date().addingTimeInterval(0.6)
            while Date() < until { pumpSessionRegressionAppKit(); try await Task.sleep(for: .milliseconds(10)) }
            if path == .idleSaverWithDelayedNotification { agent.handleSessionNotification(expectedLocked: true) }
            #expect(presented.isEmpty && agent.outgoingWindows.elementsEqual(old, by: { $0 === $1 }))
            if path == .missedNotification {
                fixture.locked = false
                agent.samplePlaybackHealth()
            } else {
                if path == .sleepAndWake { agent.systemDidWake() }
                fixture.setLocked(false)
            }
        }
        try await requireAdvancingWallpaper(agent)
        try await waitForHandoff(agent)
        #expect(!agent.windows.isEmpty && agent.windows.allSatisfy { presented.contains(ObjectIdentifier($0)) })
        #expect(old.allSatisfy { !$0.isVisible })
    }

    @Test @MainActor
    func repeatedChangesKeepOnlyTheWallpaperThatWasActuallyVisible() async throws {
        let fixture = try WallpaperSessionFixture(presentWindow: { _, _ in })
        defer { fixture.cleanup() }
        let agent = try await fixture.start()
        try await requireAdvancingWallpaper(agent)
        let old = agent.windows
        for name in ["second.mp4", "third.mp4", "fourth.mp4"] { try reload(fixture, agent, to: name) }
        #expect(agent.outgoingWindows.elementsEqual(old, by: { $0 === $1 }))
        try await requireAdvancingWallpaper(agent)
        try await waitForHandoff(agent)
        // A watchdog rebuild or termination must not leave a stale window.
        agent.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        #expect(agent.windows.isEmpty && agent.outgoingWindows.isEmpty)
    }

    // Remove has already taken the Lock Screen route back, and the window only
    // stays to hide macOS redrawing the user's wallpaper. Locking right then,
    // by hand or by macOS, must neither drop the cover nor outlive Remove.
    @Test(arguments: LockPath.allCases) @MainActor
    func removalCoverSurvivesEveryLockPathAndLeavesWithTheAgent(path: LockPath) async throws {
        var presented: [NSWindow] = []
        let fixture = try WallpaperSessionFixture(presentWindow: { window, _ in presented.append(window) })
        defer { fixture.cleanup() }
        let agent = try await fixture.start()
        try await requireAdvancingWallpaper(agent)
        let cover = agent.windows
        #expect(!cover.isEmpty)
        // Remove clears the command before restoring the system wallpaper.
        fixture.store.removeCommand()
        switch path {
        case .none: break
        case .manualLock: fixture.setLocked(true)
        case .idleSaverWithDelayedNotification, .missedNotification: fixture.locked = true
        case .sleepAndWake: agent.systemWillSleep(); fixture.setLocked(true)
        }
        for _ in 0..<3 {
            agent.pollCommand()
            agent.samplePlaybackHealth()
            if path == .idleSaverWithDelayedNotification { agent.handleSessionNotification(expectedLocked: true) }
            pumpSessionRegressionAppKit()
            #expect(agent.windows.elementsEqual(cover, by: { $0 === $1 }))
        }
        if path != .none {
            if path == .missedNotification {
                fixture.locked = false
                agent.samplePlaybackHealth()
            } else {
                if path == .sleepAndWake { agent.systemDidWake() }
                fixture.setLocked(false)
            }
            #expect(agent.windows.elementsEqual(cover, by: { $0 === $1 }))
        }
        #expect(fixture.store.loadCommand() == nil)
        agent.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        #expect(agent.windows.isEmpty && cover.allSatisfy { !$0.isVisible })
    }

    @Test(arguments: ["missing.png", "broken.mp4"]) @MainActor
    func unplayableReplacementDoesNotKeepTheOldWallpaperForever(name: String) async throws {
        let fixture = try WallpaperSessionFixture(presentWindow: { _, _ in })
        defer { fixture.cleanup() }
        let agent = try await fixture.start()
        try await requireAdvancingWallpaper(agent)
        agent.outgoingSurfaceTimeout = 0.2
        if name == "broken.mp4" { try Data("not a movie".utf8).write(to: fixture.root.appendingPathComponent(name)) }
        try reload(fixture, agent, to: name)
        try await waitForHandoff(agent)
    }
}

private final class SessionLaunchctlCalls { var values: [[String]] = [] }

@Suite(.serialized)
struct WallpaperWakeRecoveryTests {
    @Test @MainActor
    func newlyAvailableDisplayGetsADecodedFrameWhileManuallyStopped() async throws {
        var displaysAvailable = false
        let fixture = try WallpaperSessionFixture(presentWindow: { _, _ in },
            screensProvider: { displaysAvailable ? NSScreen.screens : [] })
        defer { fixture.cleanup() }
        let agent = try await fixture.start()
        let player = try #require(agent.player)
        let deadline = Date().addingTimeInterval(4)
        while player.currentItem?.status != .readyToPlay || player.currentTime().seconds < 0.2 {
            try #require(Date() < deadline)
            try await Task.sleep(for: .milliseconds(10))
        }
        fixture.store.markPaused(true)
        try fixture.store.saveCommand(.init(action: .pause, config: fixture.store.loadConfig()))
        agent.pollCommand()
        let position = player.currentTime().seconds
        displaysAvailable = true
        agent.samplePlaybackHealth()
        while !agent.playerLayers.allSatisfy(\.isReadyForDisplay) {
            try #require(Date() < deadline, "A new display needs a frame even while Stop remains active")
            pumpSessionRegressionAppKit()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!agent.playerLayers.isEmpty && agent.player === player)
        #expect(player.rate == 0 && fixture.store.isPaused())
        #expect(abs(player.currentTime().seconds - position) < 0.1)
        #expect(agent.windows.allSatisfy { !$0.isVisible })
    }

    @Test(arguments: [false, true]) @MainActor
    func displayChangesKeepTheDecodedSurfaceWhileStoppedOrCovered(manualStop: Bool) async throws {
        let covering = TestState(false)
        var displaysAvailable = true
        let fixture = try WallpaperSessionFixture(presentWindow: { _, _ in },
            screensProvider: { displaysAvailable ? NSScreen.screens : [] },
            fullscreenApplicationIsActive: { covering.value })
        defer { fixture.cleanup() }
        let agent = try await fixture.start(pauseOnFullscreen: true)
        try await requireAdvancingWallpaper(agent)
        let player = try #require(agent.player)
        let windows = agent.windows
        let layers = agent.playerLayers
        if manualStop {
            fixture.store.markPaused(true)
            try fixture.store.saveCommand(.init(action: .pause, config: fixture.store.loadConfig()))
            agent.pollCommand()
        } else {
            covering.value = true
            agent.startFullscreenMonitoring()
            let deadline = Date().addingTimeInterval(3)
            while player.rate > 0 {
                try #require(Date() < deadline)
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        for _ in 0..<3 {
            displaysAvailable = false
            agent.screensChanged()
            displaysAvailable = true
            agent.screensChanged()
            agent.samplePlaybackHealth()
            #expect(agent.player === player && player.rate == 0)
            #expect(agent.windows.elementsEqual(windows, by: { $0 === $1 }))
            #expect(agent.playerLayers.elementsEqual(layers, by: { $0 === $1 }))
            #expect(layers.allSatisfy { $0.isReadyForDisplay }, "A paused wallpaper must retain its decoded frame across lid/display changes")
            #expect(fixture.store.isPaused() == manualStop)
        }
        #expect(agent.windows.allSatisfy { !$0.isVisible })
    }

    @Test @MainActor
    func watchdogRepairsLostWindowGeometryAndLayerAttachmentWithoutRestartingVideo() async throws {
        var presentations = 0
        let fixture = try WallpaperSessionFixture(presentWindow: { _, mode in
            #expect(mode == .desktop)
            presentations += 1
        })
        defer { fixture.cleanup() }
        let agent = try await fixture.start()
        try await requireAdvancingWallpaper(agent)
        let player = agent.player
        let window = try #require(agent.windows.first)
        let layer = try #require(agent.playerLayers.first)
        let originalFrame = window.frame
        window.setFrame(NSRect(x: originalFrame.minX, y: originalFrame.minY, width: 40, height: 30), display: false)
        layer.removeFromSuperlayer()
        layer.player = nil
        let previousPresentations = presentations
        // No display, Space or wake notification is delivered.
        agent.samplePlaybackHealth()
        #expect(agent.player === player && agent.windows.first === window && agent.playerLayers.first === layer)
        #expect(window.frame == originalFrame)
        #expect(layer.superlayer === (window.contentView as? WallpaperEffectsView)?.wallpaperContent.layer)
        #expect(layer.player === player)
        try await requireAdvancingWallpaper(agent)
        #expect(presentations > previousPresentations)
        #expect(fixture.store.loadHealth()?.recovery_events == 0)
        #expect(agent.windows.allSatisfy { !$0.isVisible })
    }

    @Test(arguments: [false, true]) @MainActor
    func missingWakeNotificationCannotLeaveDesktopPermanentlyAsleep(displaySleep: Bool) async throws {
        var now: TimeInterval = 100
        let asleep = TestState<Bool?>(false)
        let fixture = try WallpaperSessionFixture(presentWindow: { _, _ in },
            displaysAreAsleep: { asleep.value }, uptime: { now })
        defer { fixture.cleanup() }
        let agent = try await fixture.start()
        try await requireAdvancingWallpaper(agent)
        let player = try #require(agent.player)
        if displaySleep { agent.screensWillSleep() } else { agent.systemWillSleep() }
        #expect(player.rate == 0)
        now += 1
        agent.samplePlaybackHealth()
        #expect(player.rate == 0, "willSleep arrives before the display actually sleeps")
        now += 2
        asleep.value = true
        agent.samplePlaybackHealth()
        #expect(player.rate == 0)
        asleep.value = nil
        agent.samplePlaybackHealth()
        #expect(player.rate == 0, "A missing display list is not proof of wake")
        asleep.value = false
        agent.samplePlaybackHealth()
        try await requireAdvancingWallpaper(agent)
        #expect(agent.player === player && fixture.store.loadHealth()?.recovery_events == 0)
        #expect(agent.windows.allSatisfy { !$0.isVisible })
    }

    @Test @MainActor
    func missingSleepAndWakeNotificationsUseActualDisplayStateWithoutChangingTheSelection() async throws {
        var now: TimeInterval = 100
        let asleep = TestState(false)
        let fixture = try WallpaperSessionFixture(presentWindow: { _, _ in },
            displaysAreAsleep: { asleep.value }, uptime: { now })
        defer { fixture.cleanup() }
        let agent = try await fixture.start()
        try await requireAdvancingWallpaper(agent)
        let player = try #require(agent.player)
        let config = fixture.store.loadConfig()
        asleep.value = true
        agent.samplePlaybackHealth()
        #expect(player.rate == 0 && fixture.store.loadHealth()?.reason == "sleeping")
        now += 30
        agent.samplePlaybackHealth()
        #expect(agent.player === player && fixture.store.loadHealth()?.recovery_events == 0)
        asleep.value = false
        agent.samplePlaybackHealth()
        try await requireAdvancingWallpaper(agent)
        #expect(agent.player === player && fixture.store.loadConfig() == config)
        #expect(!fixture.store.isPaused() && agent.windows.allSatisfy { !$0.isVisible })
    }

    @Test(arguments: [false, true], [false, true]) @MainActor
    func wakeSharesManualAndAutomaticLockRecoveryWithoutPromotingDesktopWindows(automatic: Bool, manualStop: Bool) async throws {
        var presentations = 0
        let fixture = try WallpaperSessionFixture(presentWindow: { _, mode in
            #expect(mode == .desktop, "Desktop windows must never be raised over the secure surface")
            presentations += 1
        })
        defer { fixture.cleanup() }
        let agent = try await fixture.start()
        try await requireAdvancingWallpaper(agent)
        let player = try #require(agent.player)
        let layers = agent.playerLayers
        if manualStop {
            fixture.store.markPaused(true)
            try fixture.store.saveCommand(.init(action: .pause, config: fixture.store.loadConfig()))
            agent.pollCommand()
        }
        for _ in 0..<2 {
            // Idle saver/shield before password lock must not imply lock.
            agent.lockShieldDidRaise(.init(name: .init("com.apple.shieldWindowRaised")))
            agent.systemWillSleep()
            let pausedPosition = player.currentTime().seconds
            if automatic { fixture.locked = true } // Both distributed events are missing.
            else { fixture.setLocked(true) }
            let beforeWake = presentations
            agent.screensChanged()
            agent.systemDidWake()
            agent.screensDidWake() // Duplicate late notification.
            agent.samplePlaybackHealth()
            #expect(presentations == beforeWake)
            #expect(agent.player === player && agent.playerLayers.elementsEqual(layers, by: { $0 === $1 }))
            #expect(fixture.store.loadHealth()?.recovery_events == 0)
            if automatic {
                fixture.locked = false
                agent.samplePlaybackHealth() // Unlock notification is missing too.
                agent.handleSessionNotification(expectedLocked: true) // Delayed stale lock event.
            } else { fixture.setLocked(false) }
            if manualStop {
                #expect(player.rate == 0 && fixture.store.isPaused())
                #expect(abs(player.currentTime().seconds - pausedPosition) < 0.1)
            }
            else { try await requireAdvancingWallpaper(agent) }
        }
        #expect(agent.windows.allSatisfy { !$0.isVisible })
    }
}

@Suite(.serialized)
struct FullscreenResumeRegressionTests {
    @Test @MainActor
    func videoPreviewRemainsAnimatedDuringFullscreenAutoPause() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AuraVideoPreviewPause-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let movie = root.appendingPathComponent("preview.mp4")
        try await makeSessionRegressionMovie(movie)
        let controller = MockNativeWallpaperController()
        controller.configuredVideoURL = movie
        controller.statusRunning = true
        controller.statusPaused = true
        controller.statusHealth = .init(available: true, fresh: true, suspicious: false, reason: "ok",
            paused: true, manual_paused: false, pause_on_fullscreen: true,
            fullscreen_app_detected: true, auto_paused_for_fullscreen: true)
        let model = AppViewModel(controller: controller, appSupportDirectoryURL: root)
        await model.loadStatus()
        model.setPreviewWindowVisible(true)
        defer { model.setPreviewWindowVisible(false) }
        let player = try #require(model.previewPlayer)
        let deadline = Date().addingTimeInterval(4)
        while player.currentItem?.status != .readyToPlay || player.rate <= 0 || player.timeControlStatus != .playing {
            try #require(Date() < deadline)
            try await Task.sleep(for: .milliseconds(10))
        }
        let first = player.currentTime().seconds
        try await Task.sleep(for: .milliseconds(300))
        #expect(player.currentTime().seconds > first + 0.1)
        #expect(controller.statusPaused == true)
        #expect(controller.startCallCount == 0 && controller.resumeCallCount == 0,
            "Preview playback must not resume Desktop playback")
    }

    @Test(arguments: [false, true]) @MainActor
    func videoResumesPromptlyWhenTheCoveringWindowLeaves(spaceChanged: Bool) async throws {
        let coveringWindow = TestState(true)
        let fixture = try WallpaperSessionFixture(presentWindow: { _, _ in },
            fullscreenApplicationIsActive: { coveringWindow.value })
        defer { fixture.cleanup() }
        let agent = try await fixture.start(pauseOnFullscreen: true)
        let player = try #require(agent.player)
        agent.startFullscreenMonitoring()
        try await requireAdvancingWallpaper(agent)
        let pauseDeadline = Date().addingTimeInterval(4)
        while player.rate > 0 {
            try #require(Date() < pauseDeadline, "A covering window must still auto-pause playback")
            try await Task.sleep(for: .milliseconds(10))
        }
        if spaceChanged {
            agent.activeSpaceDidChange()
            #expect(player.rate == 0, "A Space change must keep playback paused while the Desktop remains covered")
        }
        coveringWindow.value = false
        if spaceChanged { agent.activeSpaceDidChange() }
        let resumeDeadline = Date().addingTimeInterval(0.75)
        while player.rate == 0 {
            try #require(Date() < resumeDeadline, "An exposed Desktop must not wait for two slow fullscreen polls or the Spaces pause grace period")
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(agent.player === player)
        #expect(agent.windows.allSatisfy { !$0.isVisible })
        try await requireAdvancingWallpaper(agent)

        fixture.store.markPaused(true)
        try fixture.store.saveCommand(.init(action: .pause, config: fixture.store.loadConfig()))
        agent.pollCommand()
        agent.activeSpaceDidChange()
        try await Task.sleep(for: .milliseconds(350))
        #expect(player.rate == 0 && fixture.store.isPaused(), "Visibility changes must preserve the user's explicit Stop")
    }
}

@Suite(.serialized)
struct WallpaperSessionRegressionTests {
    @Test @MainActor
    func issue5LoginCheckboxDoesNotStopRestartOrPauseCurrentWallpaper() async throws {
        let fixture = try WallpaperSessionFixture()
        defer { fixture.cleanup() }
        let agent = try await fixture.start()
        try await requireAdvancingWallpaper(agent)
        let originalPlayer = try #require(agent.player)
        let originalPID = fixture.store.loadPID()
        let command = fixture.store.loadCommand()
        fixture.store.markLockScreenAgentReady(true)
        try Data("existing login registration".utf8).write(to: fixture.store.launchAgentURL)
        let manager = AutostartManager(store: fixture.store, helperURL: fixture.root.appendingPathComponent("helper"))
        let disabled = try manager.setEnabled(false)
        try #require(fixture.launchctlCalls.values.allSatisfy { $0.first == "print" },
            "The login checkbox must not bootout, bootstrap, kickstart, or signal current playback")
        #expect(disabled.config.autostart == false)
        #expect(!fixture.store.launchAgentPlistExists())
        try await requireAdvancingWallpaper(agent)
        let enabled = try manager.setEnabled(true)
        #expect(enabled.config.autostart == true)
        #expect(fixture.store.launchAgentPlistExists())
        #expect(fixture.launchctlCalls.values.allSatisfy { $0.first == "print" })
        #expect(fixture.store.loadPID() == originalPID)
        #expect(agent.player === originalPlayer)
        #expect(fixture.store.loadCommand() == command)
        #expect(fixture.store.isLockScreenAgentReady())
        #expect(!fixture.store.isPaused())
        try await requireAdvancingWallpaper(agent)
    }

    @Test @MainActor
    func issue2LoginStartsDecodedAnimationInsteadOfLeavingCachedStillFrame() async throws {
        let fixture = try WallpaperSessionFixture()
        defer { fixture.cleanup() }
        let agent = try await fixture.start(stalePauseCommand: true)
        try await requireAdvancingWallpaper(agent)
        #expect(fixture.store.loadConfig().autostart == true)
        #expect(!fixture.store.isPaused())
        #expect(!agent.windows.isEmpty)
        #expect(agent.windows.allSatisfy { $0.isVisible })
    }

    @Test @MainActor
    func issue3UnlockResumesDecodedAnimationAfterSystemSuspendsDesktopPlayer() async throws {
        let fixture = try WallpaperSessionFixture()
        defer { fixture.cleanup() }
        let agent = try await fixture.start()
        try await requireAdvancingWallpaper(agent)
        let originalPlayer = try #require(agent.player)
        let originalLayers = agent.playerLayers
        for _ in 0..<5 {
            fixture.setLocked(true)
            // Model the observed system boundary: Desktop decoding can be
            // suspended while the separate secure provider owns the display.
            originalPlayer.pause()
            for _ in 0..<5 { agent.samplePlaybackHealth() }
            #expect(agent.player === originalPlayer)
            #expect(fixture.store.loadHealth()?.recovery_events == 0)
            fixture.setLocked(false)
            try await requireAdvancingWallpaper(agent)
            #expect(agent.player === originalPlayer)
            #expect(agent.playerLayers.elementsEqual(originalLayers, by: { $0 === $1 }))
            #expect(agent.windows.allSatisfy { $0.isVisible })
            #expect(fixture.store.loadHealth()?.presentation_mode == "desktop")
        }
    }
}

@MainActor
private func requireAdvancingWallpaper(_ agent: WallpaperAgentDelegate) async throws {
    let player = try #require(agent.player)
    try #require(!agent.playerLayers.isEmpty)
    let deadline = Date().addingTimeInterval(6)
    while player.currentItem?.status != .readyToPlay || !agent.playerLayers.allSatisfy(\.isReadyForDisplay) {
        try #require(Date() < deadline, "Wallpaper must decode and attach a ready video layer; a running PID or nonzero rate is insufficient")
        pumpSessionRegressionAppKit()
        try await Task.sleep(for: .milliseconds(10))
    }
    let item = try #require(player.currentItem)
    let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    item.add(output)
    defer { item.remove(output) }
    let firstTime = player.currentTime().seconds
    try #require(firstTime.isFinite)
    var decodedPixels: Set<UInt32> = []
    while player.currentTime().seconds - firstTime < 0.2 || decodedPixels.count < 2 {
        try #require(Date() < deadline, "Wallpaper must advance time and decode two different frames instead of retaining a still")
        if let buffer = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: nil) {
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            if let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) {
                decodedPixels.insert(UInt32(base[0]) | UInt32(base[1]) << 8 | UInt32(base[2]) << 16)
            }
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        }
        pumpSessionRegressionAppKit()
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(player.currentTime().seconds - firstTime >= 0.2)
    #expect(decodedPixels.count >= 2)
    #expect(player.rate > 0)
    #expect(agent.playerLayers.allSatisfy { $0.player === player && $0.isReadyForDisplay })
}

@MainActor private func pumpSessionRegressionAppKit() {
    CATransaction.flush()
    let deadline = Date().addingTimeInterval(0.005)
    while let event = NSApp.nextEvent(matching: .any, until: deadline, inMode: .default, dequeue: true) {
        NSApp.sendEvent(event)
    }
    NSApp.updateWindows()
}

@MainActor private func makeSessionRegressionMovie(_ url: URL) async throws {
    let width = 64, height = 48
    let fps: Int32 = 12
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
        sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
    writer.add(input)
    try #require(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<180 {
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
        var buffer: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess)
        let pixels = try #require(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        let base = try #require(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * CVPixelBufferGetBytesPerRow(pixels) + x * 4
                base[offset] = UInt8((frame * 7) % 256)
                base[offset + 1] = UInt8((x + frame) % 256)
                base[offset + 2] = UInt8((y + frame * 3) % 256)
                base[offset + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        try #require(adaptor.append(pixels, withPresentationTime: CMTime(value: Int64(frame), timescale: fps)))
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(value: 180, timescale: fps))
    await writer.finishWriting()
    try #require(writer.status == .completed)
}
