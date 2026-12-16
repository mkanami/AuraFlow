import AuraWallpaperCore
import Foundation
import Testing

@MainActor
private final class PresentationQueueFixture {
    final class Surface {
        let id: UInt64
        init(_ id: UInt64) { self.id = id }
    }
    var requests: [LockScreenPresentationQueue<Surface>.Request] = []
    var waiters: [CheckedContinuation<Surface, Error>] = []
    var applied: [UInt64] = []
    var completed: Set<UInt64> = []
    var errors = 0
    lazy var queue: LockScreenPresentationQueue<Surface> = {
        let queue = LockScreenPresentationQueue<Surface> { [unowned self] request, _ in
            requests.append(request)
            defer { completed.insert(request.id) }
            return try await withCheckedThrowingContinuation { waiters.append($0) }
        }
        queue.onApplied = { [unowned self] in applied.append($0.id) }
        queue.onFailure = { [unowned self] _, _ in errors += 1 }
        return queue
    }()
    func waitUntil(_ condition: () -> Bool) async throws {
        // A fixed number of yields does not guarantee worker progress on CI.
        // Wait for the observed state, but fail if the queue stops making progress.
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while !condition() {
            try #require(clock.now < deadline, "Presentation queue did not reach the expected state")
            try await Task.sleep(for: .milliseconds(1))
        }
    }
    func succeed(_ id: UInt64) { waiters.removeFirst().resume(returning: Surface(id)) }
    func fail() { waiters.removeFirst().resume(throwing: CocoaError(.fileReadUnknown)) }
}

@Suite(.serialized)
struct LockScreenPresentationQueueTests {
    @Test @MainActor func repeatedUnlockedHealthChecksKeepTheCommittedIdleSurface() async throws {
        let fixture = PresentationQueueFixture()
        let queue = fixture.queue
        defer { queue.stop() }
        #expect(queue.requestUnlockedIfNeeded(), "The first idle surface is always requested")
        try await fixture.waitUntil { fixture.requests.count == 1 }
        fixture.succeed(fixture.requests[0].id)
        try await fixture.waitUntil { fixture.applied.count == 1 }
        #expect(queue.appliedLocked == false)

        // The agent's two-second health check and repeated unlock callbacks
        // must not take a new system assertion each time.
        for _ in 0..<10 { #expect(!queue.requestUnlockedIfNeeded()) }
        try await Task.sleep(for: .milliseconds(20))
        #expect(fixture.requests.count == 1)

        // A real lock, sleep/wake or idle-saver transition commits the locked
        // surface; the following unlock (manual or OS-initiated) restores the
        // idle one once.
        let locked = queue.request(locked: true)
        try await fixture.waitUntil { fixture.requests.last?.id == locked }
        fixture.succeed(locked)
        try await fixture.waitUntil { fixture.applied.last == locked }
        #expect(queue.requestUnlockedIfNeeded())
        try await fixture.waitUntil { fixture.requests.count == 3 }
        #expect(!queue.requestUnlockedIfNeeded(), "An unlock already in flight is not requested twice")
        fixture.succeed(fixture.requests[2].id)
        try await fixture.waitUntil { fixture.applied.count == 3 }
        #expect(!queue.requestUnlockedIfNeeded())

        // A delayed or missing notification can leave a lock request in
        // flight: the unlock must still supersede it.
        let lateLock = queue.request(locked: true)
        try await fixture.waitUntil { fixture.requests.last?.id == lateLock }
        #expect(queue.requestUnlockedIfNeeded())
        fixture.succeed(lateLock)
        try await fixture.waitUntil { fixture.requests.count == 5 }
        fixture.succeed(fixture.requests[4].id)
        try await fixture.waitUntil { queue.appliedLocked == false && fixture.applied.last == fixture.requests[4].id }

        // A failed idle commit is retried by the next check, and a new
        // route (a new wallpaper) always takes a fresh surface.
        queue.request(locked: false, reloadRoute: true)
        try await fixture.waitUntil { fixture.requests.count == 6 }
        fixture.fail()
        try await fixture.waitUntil { fixture.errors == 1 }
        #expect(queue.requestUnlockedIfNeeded(), "The new route is not committed yet")
        try await fixture.waitUntil { fixture.requests.count == 7 }
        fixture.succeed(fixture.requests[6].id)
        try await fixture.waitUntil { fixture.applied.last == fixture.requests[6].id }
        #expect(!queue.requestUnlockedIfNeeded())
    }

    @Test @MainActor func retainsCommittedSurfaceAcrossSlowAndFailedLidWakeRebind() async throws {
        let fixture = PresentationQueueFixture()
        let queue = fixture.queue
        defer { queue.stop() }
        let first = queue.request(locked: true)
        try await fixture.waitUntil { fixture.requests.last?.id == first }
        fixture.succeed(first)
        try await fixture.waitUntil { fixture.applied.last == first }
        let retained = WeakReference(queue.surface)
        #expect(retained.object != nil)

        let failed = queue.request(locked: true, reloadRoute: true)
        try await fixture.waitUntil { fixture.requests.last?.id == failed }
        #expect(queue.surface === retained.object)
        fixture.fail()
        try await fixture.waitUntil { fixture.errors == 1 }
        #expect(queue.surface === retained.object)
        #expect(fixture.errors == 1)

        let replacement = queue.request(locked: true, reloadRoute: true)
        try await fixture.waitUntil { fixture.requests.last?.id == replacement }
        #expect(queue.surface === retained.object)
        fixture.succeed(replacement)
        try await fixture.waitUntil { fixture.applied.last == replacement }
        #expect(queue.surface?.id == replacement)
        #expect(retained.object == nil)
    }

    @Test @MainActor func serializesUncancellableIdleCallBeforeLatestLockAndCoalescesWakeEvents() async throws {
        let fixture = PresentationQueueFixture()
        let queue = fixture.queue
        defer { queue.stop() }
        let idle = queue.request(locked: false)
        try await fixture.waitUntil { fixture.requests.last?.id == idle }
        queue.request(locked: true, reloadRoute: true)
        queue.request(locked: false)
        let lock = queue.request(locked: true)
        #expect(fixture.requests.count == 1)
        fixture.succeed(idle)
        try await fixture.waitUntil { fixture.requests.last?.id == lock }
        #expect(queue.surface == nil)
        #expect(fixture.applied.isEmpty)
        #expect(fixture.requests.count == 2)
        let latest = try #require(fixture.requests.last)
        #expect(latest.id == lock)
        #expect(latest.locked)
        // A lock received while a route reload is pending must not reuse an
        // assertion bound to the previous saver, even when coalesced.
        #expect(latest.reloadRoute)
        fixture.succeed(lock)
        try await fixture.waitUntil { fixture.applied.last == lock }
        #expect(fixture.applied == [lock])
        #expect(queue.surface?.id == lock)
    }

    @Test @MainActor func lateCompletionAfterStopCannotReviveSurfaceOrClearRestartedWorker() async throws {
        let fixture = PresentationQueueFixture()
        let queue = fixture.queue
        let stale = queue.request(locked: true)
        try await fixture.waitUntil { fixture.requests.last?.id == stale }
        queue.stop()
        let current = queue.request(locked: false)
        try await fixture.waitUntil { fixture.requests.last?.id == current }
        fixture.succeed(stale)
        try await fixture.waitUntil { fixture.completed.contains(stale) }
        #expect(queue.surface == nil)
        #expect(fixture.applied.isEmpty)
        fixture.succeed(current)
        try await fixture.waitUntil { fixture.applied.last == current }
        #expect(queue.surface?.id == current)
        #expect(fixture.applied == [current])
        queue.stop()
    }

    @Test @MainActor func lockUnlockWakeStressKeepsLastSurfaceUntilFinalRequestCompletes() async throws {
        let fixture = PresentationQueueFixture()
        let queue = fixture.queue
        defer { queue.stop() }
        var committed = queue.request(locked: false)
        try await fixture.waitUntil { fixture.requests.last?.id == committed }
        fixture.succeed(committed)
        try await fixture.waitUntil { fixture.applied.last == committed }
        for _ in 0..<1_000 {
            let stale = queue.request(locked: false, reloadRoute: true)
            try await fixture.waitUntil { fixture.requests.last?.id == stale }
            queue.request(locked: true)
            queue.request(locked: false)
            let latest = queue.request(locked: true, reloadRoute: true)
            #expect(queue.surface?.id == committed)
            fixture.succeed(stale)
            try await fixture.waitUntil { fixture.requests.last?.id == latest }
            #expect(queue.surface?.id == committed)
            fixture.succeed(latest)
            try await fixture.waitUntil { fixture.applied.last == latest }
            #expect(queue.surface?.id == latest)
            committed = latest
        }
        #expect(fixture.errors == 0)
    }
}

@Test func lockSessionNeverInfersUnlockFromUnavailableOrPartialWindowServerState() {
    #expect(LockScreenSession.isLocked(in: nil) == nil)
    #expect(LockScreenSession.isLocked(in: [:]) == nil)
    #expect(LockScreenSession.isLocked(in: ["kCGSSessionOnConsoleKey": true]) == nil)
    #expect(LockScreenSession.isLocked(in: ["kCGSSessionOnConsoleKey": true, "kCGSessionLoginDoneKey": true]) == false)
    #expect(LockScreenSession.isLocked(in: ["CGSSessionScreenIsLocked": true, "kCGSSessionOnConsoleKey": true, "kCGSessionLoginDoneKey": true]) == true)
    #expect(LockScreenSession.isLocked(in: ["CGSSessionScreenIsLocked": false]) == false)
}
