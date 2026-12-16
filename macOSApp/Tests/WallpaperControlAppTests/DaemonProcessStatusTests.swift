import Darwin
import Foundation
import Testing
@testable import AuraWallpaperCore

private func makeDaemonStatusStore() throws -> (root: URL, store: WallpaperRuntimeStore) {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("AuraFlowDaemonStatusTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let store = WallpaperRuntimeStore(
        appSupportURL: root.appendingPathComponent("Support", isDirectory: true),
        launchAgentURL: root.appendingPathComponent("LaunchAgents/agent.plist"),
        launchctlRunner: { _ in LaunchctlResult(succeeded: true) }
    )
    try store.ensureDirectories()
    return (root, store)
}

private func launchStatusFixtureProcess() throws -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    process.arguments = ["-c", "exec /usr/bin/tail -f /dev/null"]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()

    var executablePath = [Int8](repeating: 0, count: 4_096)
    for _ in 0..<100 {
        if proc_pidpath(
            process.processIdentifier,
            &executablePath,
            UInt32(executablePath.count)
        ) > 0,
           stringFromNullTerminated(executablePath) == "/usr/bin/tail" {
            return process
        }
        usleep(10_000)
    }

    kill(process.processIdentifier, SIGKILL)
    process.waitUntilExit()
    throw CocoaError(.fileReadUnknown)
}

private func stopStatusFixtureProcess(_ process: Process) {
    if process.isRunning {
        kill(process.processIdentifier, SIGKILL)
    }
    process.waitUntilExit()
}

@Test func statusAndMetricsRejectLiveForeignProcess() throws {
    let fixture = try makeDaemonStatusStore()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    let process = try launchStatusFixtureProcess()
    defer { stopStatusFixtureProcess(process) }

    try fixture.store.savePID(process.processIdentifier)
    let manager = DaemonProcessManager(store: fixture.store)
    #expect(manager.processStatus == .owned)
    #expect(manager.isRunning)

    let foreignIdentity = """
    {"executablePath":"/definitely/not/auraflow","startTimeMicros":1}
    """
    try Data(foreignIdentity.utf8)
        .write(to: fixture.store.daemonIdentityURL, options: .atomic)

    #expect(manager.processStatus == .identityMismatch)
    #expect(manager.isRunning == false)

    let status = fixture.store.status()
    #expect(status.running == false)
    #expect(status.pid == nil)
    #expect(status.health?.available == false)
    #expect(status.health?.reason == "identity-mismatch")

    let metrics = fixture.store.metrics()
    #expect(metrics.running == false)
    #expect(metrics.pid == nil)
    #expect(metrics.daemon_pids == [])
    #expect(metrics.process_count == 0)
    #expect(metrics.health?.available == false)
    #expect(metrics.health?.reason == "identity-mismatch")
}

@Test func orphanCleanupPreservesLoginHandshakeRecoveryWorkerAndRuntimeOwner() throws {
    let fixture = try makeDaemonStatusStore()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let process = try launchStatusFixtureProcess()
    defer { stopStatusFixtureProcess(process) }
    let pid = Int(process.processIdentifier)
    let manager = DaemonProcessManager(store: fixture.store,
        expectedExecutableURL: URL(fileURLWithPath: "/usr/bin/tail"))
    // A newly started helper is allowed to finish publishing its identity.
    #expect(manager.terminateOrphanedProcesses(minimumAge: 60, processIDs: [pid]).isEmpty)
    #expect(process.isRunning)
    // launchd's PID is protected even before that identity file exists.
    #expect(manager.terminateOrphanedProcesses(minimumAge: 0, processIDs: [pid], protectedPIDs: [pid]).isEmpty)
    try String(pid).write(to: fixture.store.sessionRecoveryPIDURL, atomically: true, encoding: .utf8)
    #expect(manager.terminateOrphanedProcesses(minimumAge: 0, processIDs: [pid]).isEmpty)
    try FileManager.default.removeItem(at: fixture.store.sessionRecoveryPIDURL)
    try fixture.store.savePID(process.processIdentifier)
    #expect(manager.terminateOrphanedProcesses(minimumAge: 0, processIDs: [pid]).isEmpty)
    fixture.store.removePID()
    // An actual unowned helper with the same executable is still cleaned up.
    #expect(manager.terminateOrphanedProcesses(timeout: 0.2, minimumAge: 0, processIDs: [pid]) == [pid])
}

@Test func metricsExposeOwnedProcessResources() throws {
    let fixture = try makeDaemonStatusStore()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    let process = try launchStatusFixtureProcess()
    defer { stopStatusFixtureProcess(process) }

    try fixture.store.savePID(process.processIdentifier)
    let metrics = fixture.store.metrics()

    #expect(metrics.pid == Int(process.processIdentifier))
    #expect(metrics.process_count == 1)
    #expect(metrics.cpu_percent != nil)
    #expect(metrics.memory_mb != nil)
    #expect(metrics.memory_mb ?? 0 > 0)
    #expect(metrics.virtual_memory_mb != nil)
    #expect(metrics.virtual_memory_mb ?? 0 > 0)
    #expect(metrics.thread_count != nil)
    #expect(metrics.thread_count ?? 0 > 0)
}

@Test func daemonProcessStatusDistinguishesUnknownStaleAndMissingPID() throws {
    let fixture = try makeDaemonStatusStore()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    let process = try launchStatusFixtureProcess()
    try fixture.store.savePID(process.processIdentifier)
    let manager = DaemonProcessManager(store: fixture.store)

    try FileManager.default.removeItem(at: fixture.store.daemonIdentityURL)
    #expect(manager.processStatus == .unknown)
    #expect(manager.isRunning == false)

    stopStatusFixtureProcess(process)
    #expect(manager.processStatus == .stalePID)
    #expect(manager.isRunning == false)

    fixture.store.removePID()
    #expect(manager.processStatus == .noPID)
    #expect(manager.isRunning == false)
}

@Test func lockScreenAgentStartedMarkerIsIndependentFromGenerationReadyMarker() throws {
    let fixture = try makeDaemonStatusStore()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    #expect(fixture.store.isLockScreenAgentStarted() == false)
    #expect(fixture.store.isLockScreenAgentReady() == false)

    fixture.store.markLockScreenAgentStarted(true)
    #expect(fixture.store.isLockScreenAgentStarted())
    #expect(fixture.store.isLockScreenAgentReady() == false)

    fixture.store.markLockScreenAgentReady(true)
    fixture.store.markLockScreenAgentStarted(false)
    #expect(fixture.store.isLockScreenAgentStarted() == false)
    #expect(fixture.store.isLockScreenAgentReady())

    fixture.store.markLockScreenOnlyAgent(false)
    #expect(fixture.store.isLockScreenAgentReady() == false)
}

/// A new AuraFlow version installs its runtime helper over the running one
/// with FileManager.replaceItemAt. macOS then stops resolving the running
/// helper's path; before this was handled, the helper quit as if it had lost
/// ownership and the app, seeing no helper, did not restart it, so updating
/// AuraFlow stopped the wallpaper.
@Test func theRunningHelperStaysOwnedAfterItsExecutableIsReplaced() throws {
    let fixture = try makeDaemonStatusStore()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let runtime = fixture.root.appendingPathComponent("Runtime", isDirectory: true)
    try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true)
    let helper = runtime.appendingPathComponent("AuraWallpaperAgent")
    // A program of our own: macOS 15 kills a re-signed copy of a system
    // binary such as /usr/bin/tail right after it starts.
    let source = fixture.root.appendingPathComponent("helper.c")
    try Data("#include <unistd.h>\nint main(void) { for (;;) pause(); }\n".utf8).write(to: source)
    let compile = Process()
    compile.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    compile.arguments = ["clang", "-o", helper.path, source.path]
    compile.standardOutput = FileHandle.nullDevice
    compile.standardError = FileHandle.nullDevice
    try compile.run()
    compile.waitUntilExit()
    try #require(compile.terminationStatus == 0)

    let process = Process()
    process.executableURL = helper
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    defer { stopStatusFixtureProcess(process) }
    let manager = DaemonProcessManager(store: fixture.store)
    var observed: ObservedDaemonProcess?
    for _ in 0..<100 {
        observed = manager.observedProcess(for: Int(process.processIdentifier))
        if observed?.executablePath != nil { break }
        usleep(10_000)
    }
    try #require(observed?.executablePath != nil)
    try fixture.store.savePID(process.processIdentifier)
    #expect(manager.processStatus == .owned)
    #expect(fixture.store.ownsRuntimeProcess(process.processIdentifier))

    let update = runtime.appendingPathComponent(".AuraWallpaperAgent.update.tmp")
    try FileManager.default.copyItem(at: helper, to: update)
    try Data("new version".utf8).write(to: update)
    _ = try FileManager.default.replaceItemAt(helper, withItemAt: update)

    let afterUpdate = manager.observedProcess(for: Int(process.processIdentifier))
    #expect(afterUpdate?.processName == "AuraWallpaperAgent")
    #expect(manager.processStatus == .owned, "The helper that is still running must not look gone")
    #expect(manager.isRunning)
    #expect(fixture.store.ownsRuntimeProcess(process.processIdentifier),
            "The helper must not give up its wallpaper because a newer copy was installed")
    #expect(manager.terminate(timeout: 2).succeeded, "The app can stop it to start the new version")
}

@Test func aReplacedExecutableIsMatchedOnlyByStartTimeAndName() {
    let expected = DaemonProcessIdentity(
        executablePath: "/Users/u/Library/Application Support/AuraFlow/Runtime/AuraWallpaperAgent",
        startTimeMicros: 1_797_290_372_887_814)
    func observed(_ path: String?, _ name: String, _ start: Int64 = 1_797_290_372_887_814) -> ObservedDaemonProcess {
        ObservedDaemonProcess(executablePath: path, processName: name, startTimeMicros: start)
    }
    #expect(observed(expected.executablePath, "AuraWallpaperAgent").matches(expected))
    #expect(observed(nil, "AuraWallpaperAgent").matches(expected))
    #expect(observed(nil, "AuraWallpaperAge").matches(expected), "Short process names are truncated")
    #expect(!observed(nil, "AuraWallpaperAgent", 1).matches(expected), "A reused PID started at another time")
    #expect(!observed(nil, "tail").matches(expected))
    #expect(!observed(nil, "").matches(expected))
    #expect(!observed("/usr/bin/tail", "AuraWallpaperAgent").matches(expected), "A readable path must match")
}

/// `String(cString:)` on an array is deprecated: read up to the terminator.
private func stringFromNullTerminated(_ buffer: [CChar]) -> String {
    String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
}
