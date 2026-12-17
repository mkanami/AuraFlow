import AppKit
import AuraWallpaperCore
import Testing
@testable import AuraWallpaperAgent

private final class FirstFrameTrace {
    var locked: Bool? = false
    var promoted = false
    var events: [String] = []
    var holdPreparation = false
    var preparation: (@Sendable (Bool) -> Void)?
}

private final class FirstFramePlatform: LockScreenSaverInstalling {
    let trace: FirstFrameTrace
    let requiresLockScreenSessionPromotion: Bool
    let isInstalled = true
    var capabilities: PlatformCapabilities { .modernMacOS26(isAvailable: true) }
    init(_ trace: FirstFrameTrace, promotionRequired: Bool) {
        self.trace = trace
        requiresLockScreenSessionPromotion = promotionRequired
        trace.promoted = !promotionRequired
    }
    func install(videoURL: URL) async throws {}
    func uninstall() throws {}
    func activateLockScreenForCurrentSession() throws -> Bool {
        guard !trace.promoted else { return false }
        trace.promoted = true
        trace.events.append("promote")
        return true
    }
}

private final class FirstFrameBridge: NativeLockScreenBridging {
    let trace: FirstFrameTrace
    var isReady = true
    var onFailure: (@Sendable (String) -> Void)?
    init(_ trace: FirstFrameTrace) { self.trace = trace }
    func prepare(completion: @escaping @Sendable (Bool) -> Void) {
        if trace.holdPreparation { trace.preparation = completion }
        else { completion(true) }
    }
    func showForLockTransition(completion: (@Sendable (Bool) -> Void)?) {
        trace.events.append(trace.promoted ? "show-aura" : "show-before-promotion")
        completion?(true)
    }
    func hideAfterUnlock() {}
    func pause() {}
    func resumeAfterPause() {}
    func invalidatePreparation() {}
    func shutdown() {}
}

@Suite(.serialized)
struct LockScreenFirstFrameHandoffTests {
    @Test(arguments: [false, true]) @MainActor
    func lockOnlyPromotesItsSourceBeforeTheEarlySecureFrame(automatic: Bool) async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AuraLockOnlyFirstFrame-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WallpaperRuntimeStore(appSupportURL: root, launchAgentURL: root.appendingPathComponent("login.plist"))
        let movie = root.appendingPathComponent("fixture.mp4")
        try store.ensureDirectories()
        try Data("unopened mock media".utf8).write(to: movie)
        try store.saveConfig(.init(video_path: "", playback_speed: 1, show_on_lock_screen: true))
        try store.saveLockScreenOnlySource(movie)
        let trace = FirstFrameTrace()
        let agent = WallpaperAgentDelegate(store: store,
            lockScreenPlatform: FirstFramePlatform(trace, promotionRequired: true),
            nativeLockScreenBridge: FirstFrameBridge(trace), presentWindow: { _, _ in },
            screensProvider: { [] }, observesSystemEvents: false, lockScreenOnlyMode: true,
            sessionIsLocked: { trace.locked })
        defer { agent.applicationWillTerminate(.init(name: NSApplication.willTerminateNotification)) }
        agent.applicationDidFinishLaunching(.init(name: NSApplication.didFinishLaunchingNotification))
        let deadline = Date().addingTimeInterval(3)
        while !store.isLockScreenAgentReady() {
            try #require(Date() < deadline)
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(trace.events.isEmpty, "Startup on the active Desktop must not promote or show a secure source")
        if automatic {
            // Idle saver before password lock, followed by a missing/delayed
            // secure notification. Only confirmed CGSession may promote.
            agent.lockShieldDidRaise(.init(name: .init("com.apple.shieldWindowRaised")))
            trace.locked = nil
            try await Task.sleep(for: .milliseconds(30))
            #expect(trace.events.isEmpty)
        }
        trace.locked = true
        agent.lockShieldDidRaise(.init(name: .init("com.apple.shieldWindowRaised")))
        try #require(trace.events.contains("show-aura"), "The early handoff must bind Aura, not the user's Desktop")
        #expect(Array(trace.events.prefix(2)) == ["promote", "show-aura"])
        agent.handleSessionNotification(expectedLocked: true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(!trace.events.contains("show-before-promotion"))
        #expect(agent.windows.isEmpty)
        trace.locked = false
        agent.handleSessionNotification(expectedLocked: false)
    }

    @Test(arguments: [false, true]) @MainActor
    func sharedReadinessBelongsToTheCommittedSourceAcrossManualAndDelayedAutomaticLocks(automatic: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AuraSharedReady-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WallpaperRuntimeStore(appSupportURL: root)
        try store.ensureDirectories()
        let movie = root.appendingPathComponent("fixture.mp4")
        try Data("unopened mock media".utf8).write(to: movie)
        let config = ControlConfig(video_path: movie.path, playback_speed: 1, show_on_lock_screen: true)
        try store.saveConfig(config)
        try store.savePID()
        store.markPaused(true) // Preparation may run while the decoded Desktop stays paused.
        let trace = FirstFrameTrace()
        trace.holdPreparation = true
        let agent = WallpaperAgentDelegate(store: store,
            lockScreenPlatform: FirstFramePlatform(trace, promotionRequired: false),
            nativeLockScreenBridge: FirstFrameBridge(trace),
            presentWindow: { _, _ in }, observesSystemEvents: false, sessionIsLocked: { trace.locked })
        try store.saveCommand(.init(operationID: 42, action: .rearmLockScreen, config: config))
        agent.pollCommand()
        #expect(trace.preparation != nil && !store.isLockScreenAgentReady(operationID: 42))
        if automatic {
            trace.locked = nil
            agent.lockShieldDidRaise(Notification(name: .init("com.apple.shieldWindowRaised")))
            try await Task.sleep(for: .milliseconds(20))
            trace.locked = true // The normal session notification is missing.
            try await Task.sleep(for: .milliseconds(150))
        } else {
            trace.locked = true
            agent.handleSessionNotification(expectedLocked: true)
        }
        trace.preparation?(true)
        trace.preparation = nil
        let deadline = Date().addingTimeInterval(1)
        while !store.isLockScreenAgentReady(operationID: 42), Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(store.isLockScreenAgentReady(operationID: 42))
        #expect(!store.isLockScreenAgentReady(operationID: 41))
        #expect(trace.events.contains("show-aura"))
        trace.locked = false
        agent.handleSessionNotification(expectedLocked: false)
    }

    @Test @MainActor
    func disabledLockScreenDoesNotStartEarlyNativePresentation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AuraDisabledFirstFrame-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WallpaperRuntimeStore(appSupportURL: root)
        try store.saveConfig(.init(video_path: "fixture.mp4", playback_speed: 1, show_on_lock_screen: false))
        let trace = FirstFrameTrace()
        trace.locked = true
        let agent = WallpaperAgentDelegate(store: store,
            lockScreenPlatform: FirstFramePlatform(trace, promotionRequired: true),
            nativeLockScreenBridge: FirstFrameBridge(trace), observesSystemEvents: false,
            sessionIsLocked: { trace.locked })
        agent.lockShieldDidRaise(Notification(name: .init("com.apple.shieldWindowRaised")))
        #expect(trace.events.isEmpty)
    }

    @Test @MainActor
    func confirmedShieldPromotesAuraBeforeBindingTheFirstSecureFrame() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AuraFirstFrame-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WallpaperRuntimeStore(appSupportURL: root)
        try store.saveConfig(.init(video_path: "fixture.mp4", playback_speed: 1, show_on_lock_screen: true))
        let trace = FirstFrameTrace()
        trace.locked = true
        let agent = WallpaperAgentDelegate(store: store,
            lockScreenPlatform: FirstFramePlatform(trace, promotionRequired: true),
            nativeLockScreenBridge: FirstFrameBridge(trace), observesSystemEvents: false,
            sessionIsLocked: { trace.locked })
        // No application launch, real windows, processes, or system store.
        for _ in 0..<10 {
            agent.lockShieldDidRaise(Notification(name: .init("com.apple.shieldWindowRaised")))
            agent.handleSessionNotification(expectedLocked: true)
        }
        #expect(trace.events == ["promote", "show-aura"])
    }

    @Test @MainActor
    func shieldConfirmationDoesNotWaitForTwoSecondHealthPollWhenPromotionIsNotNeeded() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AuraFirstFramePoll-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WallpaperRuntimeStore(appSupportURL: root)
        try store.saveConfig(.init(video_path: "fixture.mp4", playback_speed: 1, show_on_lock_screen: true))
        let trace = FirstFrameTrace()
        let agent = WallpaperAgentDelegate(store: store,
            lockScreenPlatform: FirstFramePlatform(trace, promotionRequired: false),
            nativeLockScreenBridge: FirstFrameBridge(trace), observesSystemEvents: false,
            sessionIsLocked: { trace.locked })
        agent.lockShieldDidRaise(Notification(name: .init("com.apple.shieldWindowRaised")))
        #expect(trace.events.isEmpty)
        try await Task.sleep(for: .milliseconds(30))
        #expect(trace.events.isEmpty)
        trace.locked = true
        try await Task.sleep(for: .milliseconds(250))
        #expect(trace.events == ["show-aura"])
        _ = agent // Retain the agent through the confirmation poll.
    }

    @Test @MainActor
    func lockConfirmationReadsTheSessionFastBeforeLoginwindowChoosesItsBackground() {
        let delays = WallpaperAgentDelegate.lockConfirmationDelays
        var elapsed: UInt64 = 0
        for delay in delays where elapsed < 300_000_000 {
            #expect(delay <= 15_000_000, "loginwindow reads the saver state about 0.2 s after the shield")
            elapsed += delay
        }
        let total = delays.reduce(0, +)
        #expect(total >= 2_500_000_000 && total <= 3_500_000_000, "A missing lock stays bounded")
    }

    /// A shield that arrives before CGSession reports the lock, with the
    /// session notification missing (manual lock on a busy Mac, or an
    /// automatic lock after the idle saver): the confirming poll itself hands
    /// the Lock Screen-only source to the bridge.
    @Test(arguments: [false, true]) @MainActor
    func lockOnlyConfirmationHandsOffWithoutASessionNotification(automatic: Bool) async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AuraLockOnlyConfirm-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WallpaperRuntimeStore(appSupportURL: root, launchAgentURL: root.appendingPathComponent("login.plist"))
        let movie = root.appendingPathComponent("fixture.mp4")
        try store.ensureDirectories()
        try Data("unopened mock media".utf8).write(to: movie)
        try store.saveConfig(.init(video_path: "", playback_speed: 1, show_on_lock_screen: true))
        try store.saveLockScreenOnlySource(movie)
        let trace = FirstFrameTrace()
        let agent = WallpaperAgentDelegate(store: store,
            lockScreenPlatform: FirstFramePlatform(trace, promotionRequired: false),
            nativeLockScreenBridge: FirstFrameBridge(trace), presentWindow: { _, _ in },
            screensProvider: { [] }, observesSystemEvents: false, lockScreenOnlyMode: true,
            sessionIsLocked: { trace.locked })
        defer { agent.applicationWillTerminate(.init(name: NSApplication.willTerminateNotification)) }
        agent.applicationDidFinishLaunching(.init(name: NSApplication.didFinishLaunchingNotification))
        var deadline = Date().addingTimeInterval(3)
        while !store.isLockScreenAgentReady() {
            try #require(Date() < deadline)
            try await Task.sleep(for: .milliseconds(5))
        }
        trace.locked = automatic ? nil : false
        agent.lockShieldDidRaise(.init(name: .init("com.apple.shieldWindowRaised")))
        try await Task.sleep(for: .milliseconds(30))
        #expect(trace.events.isEmpty, "Nothing shows before CGSession confirms the lock")
        trace.locked = true
        deadline = Date().addingTimeInterval(2)
        while !trace.events.contains("show-aura") {
            try #require(Date() < deadline, "The confirming poll must hand off without a session notification")
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(trace.events == ["show-aura"])
        #expect(agent.windows.isEmpty)
        trace.locked = false
        agent.handleSessionNotification(expectedLocked: false)
    }

    @Test(arguments: [false, nil] as [Bool?]) @MainActor
    func unconfirmedShieldNeverPromotesOrShowsASecureSurface(locked: Bool?) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AuraUnconfirmedFrame-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WallpaperRuntimeStore(appSupportURL: root)
        try store.saveConfig(.init(video_path: "fixture.mp4", playback_speed: 1, show_on_lock_screen: true))
        let trace = FirstFrameTrace()
        trace.locked = locked
        let agent = WallpaperAgentDelegate(store: store,
            lockScreenPlatform: FirstFramePlatform(trace, promotionRequired: true),
            nativeLockScreenBridge: FirstFrameBridge(trace), observesSystemEvents: false,
            sessionIsLocked: { trace.locked })
        agent.lockShieldDidRaise(Notification(name: .init("com.apple.shieldWindowRaised")))
        #expect(trace.events.isEmpty)
    }
}
