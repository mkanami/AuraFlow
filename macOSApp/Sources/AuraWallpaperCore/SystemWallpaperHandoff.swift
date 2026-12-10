import Darwin
import Foundation
import os

private let systemWallpaperHandoffLogger = Logger(
    subsystem: "com.andrijvergeles.auraflow",
    category: "SystemWallpaperHandoff"
)

/// Tells AuraFlow when its own Desktop cover may go away.
///
/// Restoring the user's wallpaper restarts WallpaperAgent. A live process is
/// not a drawn wallpaper: the new generation still launches its wallpaper
/// extensions and renders a first frame, and until then the Desktop is plain
/// grey. macOS publishes no "drawn" event that works without Screen Recording
/// access, so wait until the wallpaper processes have stopped changing for
/// longer than that first frame takes.
///
/// The wait is bounded and never fails: it can only delay closing the cover.
/// It deliberately knows nothing about the Lock Screen, so manual and
/// OS-initiated locks, sleep and wake can neither extend nor skip it.
public struct SystemWallpaperHandoff {
    public struct Processes: Equatable, Sendable {
        public var agents: Set<pid_t>
        public var renderers: Set<pid_t>

        public init(agents: Set<pid_t>, renderers: Set<pid_t> = []) {
            self.agents = agents
            self.renderers = renderers
        }
    }

    public enum Outcome: Equatable, Sendable {
        case notRestarted
        case settled
        case timedOut
    }

    /// A provider without an extension (for example a plain colour) is drawn
    /// by WallpaperAgent itself, so a missing extension cannot hold the cover
    /// until the timeout.
    static let settleInterval: TimeInterval = 0.9
    static let settleIntervalWithoutRenderer: TimeInterval = 1.8
    static let timeout: TimeInterval = 4
    static let terminationGrace: TimeInterval = 0.15
    static let pollInterval: TimeInterval = 0.1

    private let initialAgents: Set<pid_t>
    private let processes: () -> Processes
    private let now: () -> TimeInterval
    private let sleep: (TimeInterval) -> Void

    /// Create this before the operation that may restart WallpaperAgent.
    public init(
        processes: @escaping () -> Processes = Self.runningProcesses,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sleep: @escaping (TimeInterval) -> Void = Thread.sleep
    ) {
        self.processes = processes
        self.now = now
        self.sleep = sleep
        self.initialAgents = processes().agents
    }

    /// Captures the current generation and returns the matching wait.
    @Sendable public static func begin() -> @Sendable () -> Void {
        let initialAgents = runningProcesses().agents
        return {
            let startedAt = ProcessInfo.processInfo.systemUptime
            let outcome = SystemWallpaperHandoff(initialAgents: initialAgents).waitUntilDrawn()
            let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
            systemWallpaperHandoffLogger.notice(
                "Cover release outcome=\(String(describing: outcome), privacy: .public) waited=\(elapsed, privacy: .public)"
            )
        }
    }

    private init(initialAgents: Set<pid_t>) {
        self.initialAgents = initialAgents
        self.processes = Self.runningProcesses
        self.now = { ProcessInfo.processInfo.systemUptime }
        self.sleep = Thread.sleep
    }

    @discardableResult
    public func waitUntilDrawn() -> Outcome {
        let deadline = now() + Self.timeout
        var current = processes()
        if current.agents == initialAgents {
            // `killall` returns before the signalled process is gone.
            sleep(Self.terminationGrace)
            current = processes()
            guard current.agents != initialAgents else { return .notRestarted }
        }
        var stableSince = now()
        while now() < deadline {
            sleep(Self.pollInterval)
            let next = processes()
            if next != current {
                current = next
                stableSince = now()
                continue
            }
            guard !current.agents.isEmpty else { continue }
            let required = current.renderers.isEmpty
                ? Self.settleIntervalWithoutRenderer : Self.settleInterval
            if now() - stableSince >= required { return .settled }
        }
        return .timedOut
    }

    /// Every system wallpaper provider is an executable named
    /// `Wallpaper…Extension`; matching the family avoids listing providers
    /// that differ between macOS releases.
    @Sendable public static func runningProcesses() -> Processes {
        let capacity = proc_listallpids(nil, 0)
        guard capacity > 0 else { return Processes(agents: []) }
        // Leave room for processes launched between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(capacity) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard count > 0 else { return Processes(agents: []) }

        var result = Processes(agents: [])
        var path = [Int8](repeating: 0, count: 4_096)
        for pid in pids.prefix(Int(count)) where pid > 0 {
            let length = proc_pidpath(pid, &path, UInt32(path.count))
            guard length > 0 else { continue }
            let bytes = path.prefix(Int(length)).map { UInt8(bitPattern: $0) }
            let name = (String(decoding: bytes, as: UTF8.self) as NSString).lastPathComponent
            if name == WallpaperPlatformConstants.wallpaperAgentProcessName {
                result.agents.insert(pid)
            } else if name.hasPrefix("Wallpaper"), name.hasSuffix("Extension") {
                result.renderers.insert(pid)
            }
        }
        return result
    }
}
