import AppKit
import AuraWallpaperCore
import QuartzCore
import Testing
@testable import AuraWallpaperNativeBridge

@MainActor
private final class SecurePresentationFixture {
    let root: URL
    let store: WallpaperRuntimeStore
    let window: NSWindow
    let layer = CALayer()
    var locked: Bool? = false
    var requests: [(locked: Bool, reload: Bool)] = []
    var saverStarts: [Bool?] = []
    var saverSources: [URL?] = []
    /// What macOS reports about the system saver; nil is unknown.
    var saverRunning: Bool?
    /// Whether a start makes macOS report the saver as running.
    var startMarksRunning = false
    /// What SACScreenSaverStartNow returns; nonzero is a refused start.
    var startResults: [Int32] = []
    var holdNextLockedAssertion = false
    var pendingAssertion: CheckedContinuation<Void, Never>?
    lazy var bridge = NativeLockScreenWallpaperBridge(sessionIsLocked: { [weak self] in self?.locked },
        startScreenSaver: { [weak self] in
            guard let self else { return nil }
            self.saverStarts.append(self.locked)
            self.saverSources.append(self.store.effectiveLockScreenSourceURL(for: self.store.loadConfig()))
            let result = self.startResults.isEmpty ? 0 : self.startResults.removeFirst()
            if self.startMarksRunning, result == 0 { self.saverRunning = true }
            return result
        }, screenSaverIsRunning: { [weak self] in self?.saverRunning },
        store: store, hasDisplays: { true }, surfacePreparer: { [weak self] request, _ in
            guard let self else { throw CancellationError() }
            self.requests.append((request.locked, request.reloadRoute))
            if request.locked, self.holdNextLockedAssertion {
                self.holdNextLockedAssertion = false
                await withCheckedContinuation { self.pendingAssertion = $0 }
            }
            return NativeLockScreenWallpaperBridge.PresentationSurface(display: nil, presentation: nil,
                window: self.window, layer: self.layer)
        })

    init() throws {
        _ = NSApplication.shared
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 64, height: 48),
            styleMask: .borderless, backing: .buffered, defer: false)
        root = FileManager.default.temporaryDirectory.appendingPathComponent("AuraSecureSession-\(UUID())")
        store = WallpaperRuntimeStore(appSupportURL: root, launchAgentURL: root.appendingPathComponent("login.plist"))
        try store.saveConfig(.init(video_path: "fixture.mp4", playback_speed: 1, show_on_lock_screen: true))
        window.isReleasedWhenClosed = false
    }

    func prepare() async throws {
        var completed = false
        bridge.prepare { success, _ in completed = success }
        try await eventually { completed && self.bridge.isReady }
    }

    /// Installs the live-effects marker that selects the live saver route.
    func useLiveRoute() throws {
        let marker: [String: Any] = ["path": "fixture.mp4", "signature": "fixture", "generation": 1]
        try JSONSerialization.data(withJSONObject: marker)
            .write(to: root.appendingPathComponent("live-lock-screen-effects.json"))
    }

    func releaseAssertion() {
        pendingAssertion?.resume()
        pendingAssertion = nil
    }

    func cleanup() {
        bridge.shutdown()
        releaseAssertion()
        window.orderOut(nil)
        try? FileManager.default.removeItem(at: root)
    }
}

@Suite(.serialized)
struct NativeLockScreenSessionRegressionTests {
    /// With the video on the Lock Screen alone, the agent's Show came about
    /// 0.2 s after the shield, but loginwindow had chosen the Desktop picture
    /// 70 ms after it. The bridge starts the Live saver from the shield
    /// signal once the session confirms the lock, and the agent's Show keeps
    /// that saver. Manual lock: the session may trail the shield.
    @Test(arguments: [false, true]) @MainActor
    func theShieldStartsTheLiveSaverBeforeTheAgentAsks(sessionLagsTheShield: Bool) async throws {
        let fixture = try SecurePresentationFixture()
        defer { fixture.cleanup() }
        try fixture.useLiveRoute()
        fixture.saverRunning = false
        try await fixture.prepare()
        fixture.locked = sessionLagsTheShield ? false : true
        fixture.bridge.handleLockShieldRaised()
        if sessionLagsTheShield {
            try await Task.sleep(for: .milliseconds(30))
            #expect(fixture.saverStarts.isEmpty, "Nothing starts before the session confirms the lock")
            fixture.locked = true
        }
        try await eventually { fixture.saverStarts == [true] }
        // macOS has not reported the saver running yet; the agent's Show
        // must not start it a second time.
        fixture.bridge.showForLockTransition()
        try await eventually { fixture.bridge.hasLockedPresentation }
        #expect(fixture.saverStarts == [true])
        // Unlock, then a lock whose shield signal never arrived: the Show
        // path alone starts the saver, so an earlier edge start never leaks.
        fixture.locked = false
        fixture.bridge.hideAfterUnlock()
        fixture.locked = true
        fixture.bridge.showForLockTransition()
        try await eventually { fixture.bridge.hasLockedPresentation }
        #expect(fixture.saverStarts == [true, true])
        #expect(!fixture.window.isVisible)
    }

    /// A shield that WindowServer never confirms as a lock (stale or
    /// unrelated) must not start the saver: that would lock an unlocked Mac.
    @Test @MainActor
    func anUnconfirmedShieldNeverStartsTheSaver() async throws {
        let fixture = try SecurePresentationFixture()
        defer { fixture.cleanup() }
        try fixture.useLiveRoute()
        fixture.saverRunning = false
        try await fixture.prepare()
        for state in [false, nil] as [Bool?] {
            fixture.locked = state
            fixture.bridge.handleLockShieldRaised()
            try await Task.sleep(for: .milliseconds(400))
        }
        fixture.locked = true // A later confirmation after the window passed.
        try await Task.sleep(for: .milliseconds(50))
        #expect(fixture.saverStarts.isEmpty)
    }

    /// OS-initiated lock: the idle saver that becomes the password lock is
    /// already the Lock Screen and is never started again.
    @Test @MainActor
    func theShieldKeepsTheIdleSaverThatBecameThePasswordLock() async throws {
        let fixture = try SecurePresentationFixture()
        defer { fixture.cleanup() }
        try fixture.useLiveRoute()
        try await fixture.prepare()
        fixture.saverRunning = true
        fixture.locked = true
        fixture.bridge.handleLockShieldRaised()
        try await Task.sleep(for: .milliseconds(50))
        fixture.bridge.showForLockTransition()
        try await eventually { fixture.bridge.hasLockedPresentation }
        #expect(fixture.saverStarts.isEmpty)
    }

    /// The shield only starts the saver for a video that owns the Lock
    /// Screen on the Live route: not when Lock Screen playback is off, when
    /// the Terminal animation owns it, or on an Aerial route.
    @Test(arguments: ["disabled", "terminal", "aerial"]) @MainActor
    func theShieldLeavesOtherLockScreensAlone(owner: String) async throws {
        let fixture = try SecurePresentationFixture()
        defer { fixture.cleanup() }
        if owner != "aerial" { try fixture.useLiveRoute() }
        if owner == "disabled" {
            try fixture.store.saveConfig(.init(video_path: "fixture.mp4", playback_speed: 1, show_on_lock_screen: false))
        }
        if owner == "terminal" { try fixture.store.saveLockScreenOwner(.terminal) }
        fixture.saverRunning = false
        try await fixture.prepare()
        fixture.locked = true
        fixture.bridge.handleLockShieldRaised()
        try await Task.sleep(for: .milliseconds(80))
        #expect(fixture.saverStarts.isEmpty)
    }

    /// Sleep while locked stops the saver; wake still rebinds and starts it
    /// after an edge start, and an unlock during wake starts nothing.
    @Test(arguments: [false, true]) @MainActor
    func aLockEdgeStartSurvivesSleepWakeAndUnlock(unlockDuringWake: Bool) async throws {
        let fixture = try SecurePresentationFixture()
        defer { fixture.cleanup() }
        try fixture.useLiveRoute()
        fixture.saverRunning = false
        fixture.startMarksRunning = true
        try await fixture.prepare()
        fixture.locked = true
        fixture.bridge.handleLockShieldRaised()
        try await eventually { fixture.saverStarts == [true] }
        fixture.bridge.showForLockTransition()
        try await eventually { fixture.bridge.hasLockedPresentation }
        fixture.saverRunning = false // Sleep.
        fixture.holdNextLockedAssertion = true
        fixture.bridge.recoverAfterSystemChange() // Wake.
        try await eventually { fixture.pendingAssertion != nil }
        if unlockDuringWake {
            fixture.locked = false
            fixture.releaseAssertion()
            try await eventually { !fixture.bridge.hasLockedPresentation }
            fixture.bridge.hideAfterUnlock()
            try await Task.sleep(for: .milliseconds(50))
            #expect(fixture.saverStarts == [true])
        } else {
            fixture.releaseAssertion()
            try await eventually { fixture.bridge.hasLockedPresentation && fixture.saverStarts.count == 2 }
            #expect(fixture.saverStarts == [true, true])
        }
        #expect(fixture.saverStarts.allSatisfy { $0 == true })
    }

    @Test(arguments: [false, true]) @MainActor
    func liveEffectsStartTheWarmIdleRouteAtManualAndAutomaticLocks(automatic: Bool) async throws {
        let fixture = try SecurePresentationFixture()
        defer { fixture.cleanup() }
        let marker: [String: Any] = ["path": "fixture.mp4", "signature": "fixture", "generation": 1]
        try JSONSerialization.data(withJSONObject: marker).write(to: fixture.root.appendingPathComponent("live-lock-screen-effects.json"))
        try await fixture.prepare()
        #expect(fixture.requests.last?.locked == false && fixture.saverStarts.isEmpty)
        fixture.locked = true
        if automatic { fixture.bridge.recoverAfterSystemChange() }
        else { fixture.bridge.showForLockTransition() }
        try await eventually { fixture.bridge.hasLockedPresentation && fixture.saverStarts.count == 1 }
        // Nothing about the route changes at the secure edge, so a lock keeps
        // the warm display and starts the saver before the password UI loads.
        // Recovery without a lock notification (wake, display change)
        // rebinds a fresh display.
        #expect(fixture.requests.last?.locked == true && fixture.requests.last?.reload == automatic)
        fixture.locked = false
        fixture.bridge.hideAfterUnlock()
        fixture.bridge.showForLockTransition()
        #expect(fixture.saverStarts == [true] && !fixture.window.isVisible)
    }

    @Test(arguments: [false, true], [false, true]) @MainActor
    func manualAndIdleLocksRecoverThroughUnknownSessionSleepWakeAndUnlock(
        automatic: Bool, clearDesktop: Bool
    ) async throws {
        let fixture = try SecurePresentationFixture()
        defer { fixture.cleanup() }
        let store = fixture.store
        let desktop = fixture.root.appendingPathComponent("desktop.mp4").standardizedFileURL
        let lock = fixture.root.appendingPathComponent("lock.mp4").standardizedFileURL
        try Data("desktop".utf8).write(to: desktop)
        try Data("lock".utf8).write(to: lock)
        var config = ControlConfig(video_path: desktop.path, playback_speed: 1, show_on_lock_screen: true)
        try store.saveConfig(config)
        try store.saveDesktopLockScreenSource(lock)
        if clearDesktop {
            try store.saveLockScreenOnlySource(lock)
            store.clearDesktopLockScreenSource()
            config.video_path = ""
            try store.saveConfig(config)
        }
        try await fixture.prepare()
        // An idle saver before its password deadline is not a secure lock.
        fixture.bridge.recoverAfterSystemChange()
        try await eventually { fixture.requests.count >= 2 }
        #expect(fixture.requests.last?.locked == false && fixture.saverStarts.isEmpty)
        fixture.locked = nil
        fixture.bridge.recoverAfterSystemChange()
        try await Task.sleep(for: .milliseconds(150))
        #expect(fixture.saverStarts.isEmpty)
        fixture.locked = true
        if !automatic { fixture.bridge.showForLockTransition() }
        // The automatic path has no session notification: the wake/recovery
        // reconciler must read the now-confirmed WindowServer session itself.
        try await eventually { fixture.bridge.hasLockedPresentation && !fixture.saverStarts.isEmpty }
        let previousStarts = fixture.saverStarts.count
        fixture.holdNextLockedAssertion = true
        fixture.bridge.recoverAfterSystemChange()
        try await eventually { fixture.pendingAssertion != nil }
        fixture.locked = false // Unlock before a delayed wake completion.
        fixture.releaseAssertion()
        try await eventually { !fixture.bridge.hasLockedPresentation }
        fixture.bridge.hideAfterUnlock()
        fixture.bridge.showForLockTransition()
        #expect(fixture.saverStarts.count == previousStarts)
        #expect(fixture.saverStarts.allSatisfy { $0 == true })
        #expect(fixture.saverSources.allSatisfy { $0 == lock })
        #expect(store.loadConfig().video_path == config.video_path)
        #expect(!fixture.window.isVisible, "All native window ordering and system actions stay intercepted")
    }

    @Test @MainActor
    func issue1PreparedHelperNeverRelocksAfterStaleShowsOrLateRecovery() async throws {
        let fixture = try SecurePresentationFixture()
        defer { fixture.cleanup() }
        try await fixture.prepare()
        fixture.locked = true
        fixture.bridge.showForLockTransition()
        try await eventually { fixture.bridge.hasLockedPresentation }
        let previousStarts = fixture.saverStarts.count
        fixture.holdNextLockedAssertion = true
        fixture.bridge.recoverAfterSystemChange()
        try await eventually { fixture.pendingAssertion != nil }
        // WindowServer already says unlocked, but the IPC unlock notification
        // is lost. The pending native operation must not revive the lock.
        fixture.locked = false
        fixture.releaseAssertion()
        try await eventually { !fixture.bridge.hasLockedPresentation }
        for _ in 0..<1_000 {
            fixture.bridge.showForLockTransition { success, reason in
                #expect(!success)
                #expect(NativeLockScreenBridgeResponse.isExpectedPresentationCancellation(reason))
            }
        }
        let previousRequests = fixture.requests.count
        fixture.bridge.recoverAfterSystemChange()
        try await eventually {
            fixture.requests.count > previousRequests
                && fixture.requests.last?.reload == true && fixture.requests.last?.locked == false
        }
        #expect(fixture.saverStarts.count == previousStarts)
        #expect(fixture.saverStarts.allSatisfy { $0 == true })
        #expect(fixture.bridge.isReady)
    }

    @Test(arguments: [false, true]) @MainActor
    func issue4LockScreenWaitsForPreparedSecureSurfaceAfterLogin(automaticRecovery: Bool) async throws {
        let fixture = try SecurePresentationFixture()
        defer { fixture.cleanup() }
        try await fixture.prepare()
        #expect(fixture.requests.map(\.locked) == [false])
        #expect(fixture.saverStarts.isEmpty)
        fixture.locked = true
        fixture.holdNextLockedAssertion = true
        var showCompleted = false
        if automaticRecovery {
            fixture.bridge.recoverAfterSystemChange()
        } else {
            fixture.bridge.showForLockTransition { success, _ in showCompleted = success }
        }
        try await eventually { fixture.pendingAssertion != nil }
        #expect(!showCompleted)
        #expect(!fixture.bridge.hasLockedPresentation)
        #expect(fixture.saverStarts.isEmpty, "Starting the saver against an idle assertion can show the system image or black instead of Aura")
        fixture.releaseAssertion()
        try await eventually { fixture.bridge.hasLockedPresentation && fixture.saverStarts.count == 1 }
        #expect(fixture.requests.last?.locked == true)
        if !automaticRecovery { #expect(showCompleted) }
        #expect(fixture.saverStarts == [true])
        // Duplicate lock events must reuse this committed surface.
        fixture.bridge.showForLockTransition()
        fixture.bridge.showForLockTransition()
        #expect(fixture.saverStarts.count == 1)
    }

    /// loginwindow decides whether the password UI keeps a running saver
    /// about 0.2 s after the shield, so the live route must not wait for its
    /// Locked assertion to commit before starting the saver.
    @Test(arguments: [false, true]) @MainActor
    func liveLockStartsTheSaverBeforeASlowLockedAssertionCommits(sessionLagsTheShield: Bool) async throws {
        let fixture = try SecurePresentationFixture()
        defer { fixture.cleanup() }
        try fixture.useLiveRoute()
        fixture.saverRunning = false
        fixture.startMarksRunning = true
        try await fixture.prepare()
        fixture.holdNextLockedAssertion = true
        if sessionLagsTheShield {
            // The shield arrives before CGSession reports the lock: nothing
            // starts until the session itself confirms it.
            fixture.locked = nil
            fixture.bridge.showForLockTransition()
            fixture.locked = false
            fixture.bridge.showForLockTransition()
            #expect(fixture.saverStarts.isEmpty && fixture.pendingAssertion == nil)
        }
        fixture.locked = true
        fixture.bridge.showForLockTransition()
        #expect(fixture.saverStarts == [true], "The saver starts at the lock edge, not after the commit")
        try await eventually { fixture.pendingAssertion != nil }
        fixture.releaseAssertion()
        try await eventually { fixture.bridge.hasLockedPresentation }
        #expect(fixture.saverStarts == [true], "A running saver is never restarted by the commit")
        #expect(!fixture.window.isVisible)
    }

    /// The idle saver that turned into the password lock (an OS-initiated
    /// lock) is already showing the Lock Screen; a second start would flash.
    @Test @MainActor
    func liveLockKeepsTheIdleSaverThatBecameThePasswordLock() async throws {
        let fixture = try SecurePresentationFixture()
        defer { fixture.cleanup() }
        try fixture.useLiveRoute()
        try await fixture.prepare()
        // The idle saver runs on an unlocked session first.
        fixture.saverRunning = true
        fixture.bridge.showForLockTransition()
        try await Task.sleep(for: .milliseconds(50))
        #expect(fixture.saverStarts.isEmpty && !fixture.bridge.hasLockedPresentation,
            "An idle saver is not a secure lock")
        // Its password deadline passes: the same session notification path.
        fixture.locked = true
        fixture.bridge.showForLockTransition()
        try await eventually { fixture.bridge.hasLockedPresentation }
        #expect(fixture.saverStarts.isEmpty)
        // Unlock, then a later manual lock with the saver stopped.
        fixture.locked = false
        fixture.saverRunning = false
        fixture.bridge.hideAfterUnlock()
        fixture.startMarksRunning = true
        fixture.locked = true
        fixture.bridge.showForLockTransition()
        try await eventually { fixture.bridge.hasLockedPresentation }
        #expect(fixture.saverStarts == [true])
    }

    /// The saver takes a moment to report running after a start, and a warm
    /// display commits within milliseconds: a successful start is never
    /// repeated, which would flash it.
    @Test @MainActor
    func liveLockNeverRepeatsASuccessfulStartThatMacOSHasNotReportedYet() async throws {
        let fixture = try SecurePresentationFixture()
        defer { fixture.cleanup() }
        try fixture.useLiveRoute()
        fixture.saverRunning = false
        try await fixture.prepare()
        fixture.locked = true
        fixture.bridge.showForLockTransition()
        try await eventually { fixture.bridge.hasLockedPresentation }
        #expect(fixture.saverStarts == [true])
    }

    @Test @MainActor
    func liveLockRetriesARefusedStartWhenTheLockedAssertionCommits() async throws {
        let fixture = try SecurePresentationFixture()
        defer { fixture.cleanup() }
        try fixture.useLiveRoute()
        fixture.saverRunning = false
        fixture.startResults = [-1] // loginwindow refused the first start.
        fixture.startMarksRunning = true
        try await fixture.prepare()
        fixture.locked = true
        fixture.bridge.showForLockTransition()
        try await eventually { fixture.bridge.hasLockedPresentation }
        #expect(fixture.saverStarts == [true, true])
        #expect(fixture.saverRunning == true)
    }

    /// Sleep while locked stops the saver; wake rebinds the display and
    /// starts it again, and an unlock during that rebind starts nothing.
    @Test(arguments: [false, true]) @MainActor
    func liveLockSurvivesSleepWakeAndUnlock(unlockDuringWake: Bool) async throws {
        let fixture = try SecurePresentationFixture()
        defer { fixture.cleanup() }
        try fixture.useLiveRoute()
        fixture.saverRunning = false
        fixture.startMarksRunning = true
        try await fixture.prepare()
        fixture.locked = true
        fixture.bridge.showForLockTransition()
        try await eventually { fixture.bridge.hasLockedPresentation }
        #expect(fixture.saverStarts == [true])
        fixture.saverRunning = false // Sleep.
        fixture.holdNextLockedAssertion = true
        fixture.bridge.recoverAfterSystemChange() // Wake.
        try await eventually { fixture.pendingAssertion != nil }
        if unlockDuringWake {
            fixture.locked = false
            fixture.releaseAssertion()
            try await eventually { !fixture.bridge.hasLockedPresentation }
            fixture.bridge.hideAfterUnlock()
            #expect(fixture.saverStarts == [true], "An unlocked desktop must never start the saver")
        } else {
            fixture.releaseAssertion()
            try await eventually { fixture.bridge.hasLockedPresentation && fixture.saverStarts.count == 2 }
            #expect(fixture.saverStarts == [true, true])
            fixture.locked = false
            fixture.bridge.hideAfterUnlock()
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(fixture.saverStarts.allSatisfy { $0 == true })
        #expect(!fixture.window.isVisible)
    }

    @Test @MainActor
    func liveLockUnlockedBeforeTheCommitNeverStartsTheSaverAgain() async throws {
        let fixture = try SecurePresentationFixture()
        defer { fixture.cleanup() }
        try fixture.useLiveRoute()
        fixture.saverRunning = false
        try await fixture.prepare()
        fixture.holdNextLockedAssertion = true
        fixture.locked = true
        fixture.bridge.showForLockTransition()
        try await eventually { fixture.pendingAssertion != nil }
        #expect(fixture.saverStarts == [true])
        // Unlock (or a sleep that ends unlocked) before the commit.
        fixture.locked = false
        fixture.bridge.hideAfterUnlock()
        fixture.releaseAssertion()
        try await Task.sleep(for: .milliseconds(100))
        #expect(fixture.saverStarts == [true], "An unlocked desktop must never start the saver")
        #expect(!fixture.bridge.hasLockedPresentation)
        #expect(!fixture.window.isVisible)
    }
}

@MainActor
private func eventually(_ predicate: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(3)
    while !predicate() {
        try #require(Date() < deadline, "Timed out waiting for the native presentation contract")
        try await Task.sleep(for: .milliseconds(5))
    }
}
