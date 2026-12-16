import Foundation

/// Serializes opaque system presentation calls, which may finish even after
/// cancellation. The last committed surface stays retained until a complete,
/// current replacement is ready; failures and stale completions never clear it.
@MainActor
public final class LockScreenPresentationQueue<Surface> {
    public struct Request: Equatable, Sendable {
        public let id: UInt64
        public let locked: Bool
        public let routeRevision: UInt64
        public let reloadRoute: Bool
    }

    public private(set) var surface: Surface?
    /// Whether the committed surface is the locked or the idle one; nil
    /// before the first commit.
    public private(set) var appliedLocked: Bool?
    public var onApplied: ((Request) -> Void)?
    public var onFailure: ((Request, Error) -> Void)?
    private let prepare: @MainActor (Request, Surface?) async throws -> Surface
    private var generation: UInt64 = 0
    private var routeRevision: UInt64 = 0
    private var preparedRouteRevision: UInt64 = 0
    private var pending: Request?
    private var task: Task<Void, Never>?
    private var workerID: UInt64 = 0
    /// The newest request, and whether it failed: an idle request that is
    /// in flight or committed needs no second one.
    private var latestLocked: Bool?
    private var latestFailed = false

    /// No request is waiting or being prepared, and every completion
    /// callback for the last one has run.
    public var isIdle: Bool { task == nil && pending == nil }

    public init(prepare: @escaping @MainActor (Request, Surface?) async throws -> Surface) {
        self.prepare = prepare
    }

    @discardableResult
    public func request(locked: Bool, reloadRoute: Bool = false) -> UInt64 {
        if reloadRoute { routeRevision &+= 1 }
        generation &+= 1
        latestLocked = locked
        latestFailed = false
        pending = Request(id: generation, locked: locked, routeRevision: routeRevision,
                          reloadRoute: reloadRoute || preparedRouteRevision != routeRevision)
        guard task == nil else { return generation }
        workerID &+= 1
        let worker = workerID
        task = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled, self.workerID == worker, let request = self.pending {
                self.pending = nil
                do {
                    let next = try await self.prepare(request, self.surface)
                    guard !Task.isCancelled, self.workerID == worker else { return }
                    guard self.isCurrent(request.id) else { continue }
                    self.surface = next
                    self.appliedLocked = request.locked
                    self.preparedRouteRevision = request.routeRevision
                    self.onApplied?(request)
                } catch {
                    guard !Task.isCancelled, self.workerID == worker else { return }
                    guard self.isCurrent(request.id) else { continue }
                    self.latestFailed = true
                    self.onFailure?(request, error)
                }
            }
            if self.workerID == worker { self.task = nil }
        }
        return generation
    }

    /// Requests the idle (unlocked) surface unless the newest request
    /// already is an idle one that is in flight or committed. Unlock and the agent's
    /// periodic health check both ask for it; taking a new system assertion
    /// every time made WallpaperAgent re-present the wallpaper every two
    /// seconds. Returns whether a request was made.
    @discardableResult
    public func requestUnlockedIfNeeded() -> Bool {
        if latestLocked == false, !latestFailed { return false }
        request(locked: false)
        return true
    }

    public func isCurrent(_ requestID: UInt64) -> Bool { generation == requestID }

    public func stop() {
        generation &+= 1
        workerID &+= 1
        task?.cancel()
        task = nil
        pending = nil
        surface = nil
        appliedLocked = nil
        latestLocked = nil
        latestFailed = false
        preparedRouteRevision = routeRevision
    }
}
