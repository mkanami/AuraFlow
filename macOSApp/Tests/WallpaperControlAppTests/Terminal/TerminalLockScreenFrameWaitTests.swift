import AuraTerminalWallpaperCore
import Foundation
import Testing
@testable import AuraTerminalWallpaperAgent
@testable import WallpaperControlApp

/// A helper launched cold (right after login or wake, beside a video that is
/// starting too) needs many seconds for its first Lock Screen frame. Start
/// must wait for it, yet stop at once when no frame can come.
@Suite(.serialized)
struct TerminalLockScreenFrameWaitTests {
    private final class FakeClock {
        var date = Date()
        var sleeps = 0
    }

    private func makeStore() -> (TerminalWallpaperRuntimeStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AuraFrameWait-\(UUID())")
        let store = TerminalWallpaperRuntimeStore(appSupportURL: root.appendingPathComponent("terminal-wallpaper"),
            launchAgentURL: root.appendingPathComponent("terminal-login.plist"))
        return (store, root)
    }

    @Test
    func aColdHelperWhoseFirstFrameTakesSecondsIsWaitedFor() throws {
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try store.ensureDirectories()
        try store.savePID(getpid())
        let clock = FakeClock()
        let startedAt = clock.date.timeIntervalSince1970
        let firstFrameAfter: TimeInterval = 9
        let ready = NativeTerminalWallpaperController.waitForLockScreenFrame(
            in: store, startedAt: startedAt, previousRevision: nil,
            now: { clock.date },
            sleep: { interval in
                clock.date.addTimeInterval(max(interval, 0.5))
                clock.sleeps += 1
                if clock.date.timeIntervalSince1970 - startedAt >= firstFrameAfter,
                   store.loadLockScreenHeartbeat() == nil {
                    try? Data([1, 2, 3]).write(to: store.lockScreenFrameURL)
                    try? store.saveLockScreenHeartbeat(.init(pid: Int(getpid()),
                        updatedAt: clock.date.timeIntervalSince1970))
                }
            })
        #expect(ready, "A first frame after \(firstFrameAfter) s must still count")
        #expect(clock.date.timeIntervalSince1970 - startedAt >= firstFrameAfter)
    }

    @Test
    func withoutALiveHelperTheWaitEndsAtOnce() {
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = FakeClock()
        let ready = NativeTerminalWallpaperController.waitForLockScreenFrame(
            in: store, startedAt: clock.date.timeIntervalSince1970, previousRevision: nil,
            now: { clock.date }, sleep: { clock.date.addTimeInterval($0); clock.sleeps += 1 })
        #expect(!ready)
        #expect(clock.sleeps == 0)
    }

    @Test
    func aHelperReportingAFailedProgramEndsTheWait() throws {
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try store.ensureDirectories()
        try store.savePID(getpid())
        let clock = FakeClock()
        let startedAt = clock.date.timeIntervalSince1970
        try store.saveHealth(.init(available: true, running: true,
            lastError: "The terminal program exited with status 1.",
            updatedAt: startedAt + 1, agentPID: Int(getpid())))
        let ready = NativeTerminalWallpaperController.waitForLockScreenFrame(
            in: store, startedAt: startedAt, previousRevision: nil,
            now: { clock.date }, sleep: { clock.date.addTimeInterval($0); clock.sleeps += 1 })
        #expect(!ready)
        #expect(clock.sleeps == 0)
    }

    @Test
    func anErrorFromBeforeThisStartDoesNotEndTheWait() throws {
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try store.ensureDirectories()
        try store.savePID(getpid())
        let clock = FakeClock()
        let startedAt = clock.date.timeIntervalSince1970
        try store.saveHealth(.init(lastError: "An earlier failure.", updatedAt: startedAt - 5,
            agentPID: Int(getpid())))
        let ready = NativeTerminalWallpaperController.waitForLockScreenFrame(
            in: store, startedAt: startedAt, previousRevision: nil, timeout: 2,
            now: { clock.date }, sleep: { clock.date.addTimeInterval($0); clock.sleeps += 1 })
        #expect(!ready)
        #expect(clock.sleeps > 0)
        #expect(clock.date.timeIntervalSince1970 - startedAt >= 2)
    }

    @Test
    func noFrameEndsTheWaitAtTheDeadline() throws {
        let (store, root) = makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try store.ensureDirectories()
        try store.savePID(getpid())
        let clock = FakeClock()
        let startedAt = clock.date.timeIntervalSince1970
        let ready = NativeTerminalWallpaperController.waitForLockScreenFrame(
            in: store, startedAt: startedAt, previousRevision: nil,
            now: { clock.date }, sleep: { clock.date.addTimeInterval($0); clock.sleeps += 1 })
        #expect(!ready)
        let waited = clock.date.timeIntervalSince1970 - startedAt
        #expect(waited >= NativeTerminalWallpaperController.lockScreenFrameTimeout)
        #expect(waited < NativeTerminalWallpaperController.lockScreenFrameTimeout + 1)
    }

    @Test
    func theMessageNamesTheCauseAndAStepThatExists() {
        let message = TerminalWallpaperControllerError.lockScreenFrameNotReady.errorDescription ?? ""
        #expect(message.contains("first Lock Screen frame"))
        #expect(message.contains("\(Int(NativeTerminalWallpaperController.lockScreenFrameTimeout)) seconds"))
        #expect(!message.contains("Runtime health"), "No such place exists in the app")
    }
}

/// A helper stopped with SIGTERM must quit through AppKit, so its teardown
/// gives the Desktop and Lock Screen back instead of leaving a black surface.
@Suite(.serialized)
struct TerminalAgentTerminationTests {
    @Test
    func theAgentQuitsOnTheSignalsAuraFlowStopsItWith() {
        #expect(TerminalAgentTermination.signals.contains(SIGTERM))
        #expect(TerminalAgentTermination.signals.contains(SIGINT))
    }

    @Test
    func aStopSignalRunsTheOrderlyQuitInsteadOfKillingTheProcess() {
        // SIGUSR2 stands in for SIGTERM and stays ignored afterwards: a late
        // default action would end the test process.
        let quit = DispatchSemaphore(value: 0)
        let queue = DispatchQueue(label: "terminal-agent-termination-test")
        let sources = TerminalAgentTermination.install(signals: [SIGUSR2], queue: queue) { quit.signal() }
        defer { sources.forEach { $0.cancel() } }
        kill(getpid(), SIGUSR2)
        #expect(quit.wait(timeout: .now() + terminalTestWaitLimit) == .success)
    }
}
