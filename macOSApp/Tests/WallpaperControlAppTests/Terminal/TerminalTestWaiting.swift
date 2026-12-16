import Darwin
import Foundation

/// Upper bound for state that a test waits on. A full parallel run can keep
/// the main actor, utility queues and child processes busy for seconds, while
/// the passing case returns as soon as the condition holds. Only a real
/// failure ever spends this long.
let terminalTestWaitLimit: TimeInterval = 20

/// Polls `condition` on the caller's actor until it holds or the limit
/// passes. Returns the last result so the caller can `#expect` on it with
/// its own message.
@discardableResult
func terminalEventually(
    timeout: TimeInterval = terminalTestWaitLimit,
    pollNanoseconds: UInt64 = 10_000_000,
    isolation: isolated (any Actor)? = #isolation,
    _ condition: () throws -> Bool
) async throws -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while true {
        if try condition() { return true }
        if Date() >= deadline { return false }
        try await Task.sleep(nanoseconds: pollNanoseconds)
    }
}

/// The same wait for code that runs AppKit timers and display passes: a real
/// agent runs inside NSApplication.run, so tests pump the main run loop while
/// they wait.
@MainActor @discardableResult
func terminalEventuallyPumpingAppKit(
    timeout: TimeInterval = terminalTestWaitLimit,
    _ condition: () throws -> Bool
) async throws -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while true {
        if try condition() { return true }
        if Date() >= deadline { return false }
        terminalPumpMainRunLoop()
        try await Task.sleep(nanoseconds: 10_000_000)
    }
}

/// One short pass of the main run loop. Synchronous, because a run loop
/// cannot be driven directly from an async context.
@MainActor func terminalPumpMainRunLoop() {
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
}

/// Blocking variant for synchronous tests that watch a background thread.
@discardableResult
func terminalEventuallyBlocking(
    timeout: TimeInterval = terminalTestWaitLimit,
    _ condition: () -> Bool
) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while true {
        if condition() { return true }
        if Date() >= deadline { return false }
        Thread.sleep(forTimeInterval: 0.01)
    }
}

/// SIGSTOP is asynchronous, and bytes a child wrote just before it stopped
/// can still sit in the PTY or on the session's read queue. Returns once the
/// child is stopped, the PTY is empty and the delivered byte count held still
/// across two polls, so a test can then require that nothing more arrives.
func terminalStoppedOutputDrains(
    pid: pid_t,
    master: Int32,
    isolation: isolated (any Actor)? = #isolation,
    deliveredBytes: () -> Int
) async throws -> Bool {
    var last = -1
    return try await terminalEventually(pollNanoseconds: 50_000_000) {
        guard terminalProcessIsStopped(pid), terminalPendingPTYBytes(master) == 0 else {
            last = -1
            return false
        }
        let current = deliveredBytes()
        defer { last = current }
        return current == last
    }
}

func terminalProcessIsStopped(_ pid: pid_t) -> Bool {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return false }
    return Int32(info.kp_proc.p_stat) == SSTOP
}

func terminalPendingPTYBytes(_ descriptor: Int32) -> Int32 {
    // FIONREAD is a function-like C macro: _IOR('f', 127, int).
    let fionread: UInt = 0x4004_667F
    var count: Int32 = 0
    return ioctl(descriptor, fionread, &count) == 0 ? count : -1
}

/// A manually advanced clock for code that throttles by elapsed time, so a
/// throttle window cannot open or close because the machine is slow.
final class TerminalTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: TimeInterval

    init(_ start: TimeInterval = 1000) { current = start }

    var now: TimeInterval { lock.withLock { current } }

    func advance(by seconds: TimeInterval) { lock.withLock { current += seconds } }

    func set(_ value: TimeInterval) { lock.withLock { current = value } }
}
