import Darwin
import Foundation
import Testing
@testable import AuraWallpaperCore
@testable import WallpaperControlApp

/// Plays back a scripted system without touching the real WallpaperAgent.
private final class ScriptedSystem {
    typealias Processes = SystemWallpaperHandoff.Processes
    private(set) var time: TimeInterval = 0
    private let steps: [(at: TimeInterval, processes: Processes)]
    private let before: Processes

    init(before: Processes, _ steps: [(at: TimeInterval, processes: Processes)]) {
        self.before = before
        self.steps = steps
    }

    /// The restore operation has finished at time zero.
    func wait() -> SystemWallpaperHandoff.Outcome {
        var restored = false
        let handoff = SystemWallpaperHandoff(
            processes: { [self] in
                restored ? (steps.last { $0.at <= time }?.processes ?? before) : before
            },
            now: { [self] in time },
            sleep: { [self] in time += $0 }
        )
        restored = true
        return handoff.waitUntilDrawn()
    }
}

@Suite struct SystemWallpaperHandoffTests {
    private let old = SystemWallpaperHandoff.Processes(agents: [10], renderers: [11])

    @Test func untouchedSystemWallpaperDoesNotDelayRemove() {
        let system = ScriptedSystem(before: old, [])
        #expect(system.wait() == .notRestarted)
        #expect(system.time <= 0.2)
    }

    // The exact failure: the new process exists, but nothing is drawn yet.
    @Test func aRunningProcessIsNotADrawnWallpaper() {
        let system = ScriptedSystem(before: old, [
            (0, .init(agents: [20])),
            (0.15, .init(agents: [20], renderers: [21])),
        ])
        #expect(system.wait() == .settled)
        #expect(system.time >= 0.15 + SystemWallpaperHandoff.settleInterval)
        #expect(system.time < SystemWallpaperHandoff.timeout)
    }

    @Test func slowRendererRestartsTheWait() {
        let system = ScriptedSystem(before: old, [
            (0, .init(agents: [20])),
            (0.1, .init(agents: [20], renderers: [21])),
            (0.8, .init(agents: [20], renderers: [21, 22])),
        ])
        #expect(system.wait() == .settled)
        #expect(system.time >= 0.8 + SystemWallpaperHandoff.settleInterval)
    }

    // launchd throttles the second respawn, so there is no process at all.
    @Test func missingAgentIsNeverTreatedAsDrawn() {
        let system = ScriptedSystem(before: old, [
            (0, .init(agents: [])),
            (2, .init(agents: [30], renderers: [31])),
        ])
        #expect(system.wait() == .settled)
        #expect(system.time >= 2 + SystemWallpaperHandoff.settleInterval)
    }

    @Test func agentThatExitsJustAfterKillallIsStillNoticed() {
        let system = ScriptedSystem(before: old, [
            (0, old),
            (0.1, .init(agents: [])),
            (0.3, .init(agents: [20], renderers: [21])),
        ])
        #expect(system.wait() == .settled)
        #expect(system.time >= 0.3 + SystemWallpaperHandoff.settleInterval)
    }

    @Test func wallpaperWithoutAnExtensionSettlesBeforeTheTimeout() {
        let system = ScriptedSystem(before: old, [(0, .init(agents: [20]))])
        #expect(system.wait() == .settled)
        #expect(system.time >= SystemWallpaperHandoff.settleIntervalWithoutRenderer)
        #expect(system.time < SystemWallpaperHandoff.timeout)
    }

    @Test func brokenSystemServiceOnlyDelaysRemove() {
        let system = ScriptedSystem(before: old, [(0, .init(agents: []))])
        #expect(system.wait() == .timedOut)
        #expect(system.time <= SystemWallpaperHandoff.timeout + SystemWallpaperHandoff.pollInterval)
    }

    @Test func processListUsesExactFamilyNames() {
        let running = SystemWallpaperHandoff.runningProcesses()
        #expect(running.agents == Set(LiveScreenSaverStoreCoordinator.wallpaperAgentPIDs()))
        #expect(running.agents == LiveScreenSaverStoreCoordinator.RestartActions.system.processes("WallpaperAgent"))
        #expect(running.agents.isDisjoint(with: running.renderers))
        #expect(!running.renderers.contains(getpid()) && !running.agents.contains(getpid()))
        // launchd starts first, so the kernel lists it after every other process.
        #expect(ProcessTable.live.processIDs().contains(1))
    }

    // An agent that has run for a while sits behind every process launched
    // since. Reading the PID count from proc_listallpids as a byte count
    // scanned only the newest sixteenth and reported no WallpaperAgent.
    @Test func processLookupScansTheWholeTable() {
        let system = SimulatedProcessTable()
        let agent = system.launch(SimulatedProcessTable.wallpaperAgentPath)
        system.launchUnrelated(800)
        #expect(system.table.processIDs(named: "WallpaperAgent") == [agent])
        #expect(Set(system.resolvedPaths) == Set(system.newestFirst), "Every process must be examined")
    }

    @Test func processLookupKeepsTheOldestProcessWhenTheTableGrowsDuringTheScan() {
        let system = SimulatedProcessTable()
        let agent = system.launch(SimulatedProcessTable.wallpaperAgentPath)
        system.launchUnrelated(800)
        system.launchesDuringNextListing = 300
        #expect(system.table.processIDs(named: "WallpaperAgent") == [agent])
    }

    @Test(arguments: [false, true])
    func webHelperStaysUntilTheSystemWallpaperIsDrawn(helperIsRunning: Bool) throws {
        let events = Events()
        try WebWallpaperController.restoreSystemWallpaperBehindHelper(
            handoff: { events.add("capture"); return { events.add("drawn") } },
            helperIsRunning: { helperIsRunning }
        ) { events.add("restore") }
        #expect(events.values == ["capture", "restore"] + (helperIsRunning ? ["drawn"] : []))
    }

    @Test func failedWebRestoreReportsItsCauseWithoutWaiting() {
        let events = Events()
        #expect(throws: CocoaError.self) {
            try WebWallpaperController.restoreSystemWallpaperBehindHelper(
                handoff: { { events.add("drawn") } }, helperIsRunning: { true }
            ) { throw CocoaError(.fileWriteUnknown) }
        }
        #expect(events.values.isEmpty)
    }
}

private final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []
    var values: [String] { lock.withLock { storage } }
    func add(_ value: String) { lock.withLock { storage.append(value) } }
}
