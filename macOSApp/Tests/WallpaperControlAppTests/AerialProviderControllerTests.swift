import Foundation
import Testing
@testable import AuraWallpaperCore

/// The native Aerial route's control of WallpaperAgent and its provider.
/// Every runtime here is simulated; no test touches a real process.
@Suite struct AerialProviderControllerTests {
    typealias Runtime = SimulatedWallpaperRuntime

    // Reading the PID count from proc_listallpids as a byte count scanned only
    // the newest sixteenth of the table, so a runtime running since login
    // looked absent. Warm-up then reopened the running agent, waited five
    // seconds for a new PID and failed the lock or unlock step.
    @Test func prewarmKeepsTheRuntimeThatHasRunSinceLogin() throws {
        let runtime = Runtime()
        let (owner, provider) = (runtime.owner, runtime.provider)
        try runtime.controller.prewarmLockScreenProvider(shouldProceed: { true })
        #expect(runtime.actions.isEmpty)
        #expect(runtime.elapsed == 0)
        #expect(runtime.owner == owner && runtime.provider == provider)
    }

    @Test func prewarmLaunchesAMissingRuntimeOnce() throws {
        let runtime = Runtime(running: false)
        try runtime.controller.prewarmLockScreenProvider(shouldProceed: { true })
        #expect(runtime.actions == [Runtime.launchOwner])
        #expect(runtime.owner != nil)
        #expect(runtime.elapsed < 1)
    }

    @Test func prewarmReportsARuntimeThatNeverStarts() {
        let runtime = Runtime(running: false)
        runtime.ownerLaunch = nil
        #expect(Self.failsToRestart { try runtime.controller.prewarmLockScreenProvider(shouldProceed: { true }) })
        #expect(runtime.actions == [Runtime.launchOwner])
        #expect(runtime.elapsed >= 5)
    }

    // A generation change restarts the owner. The old owner writes its cached
    // store on the way out, so the restart waits for it; launchd keeps the
    // provider running, so it is stopped on its own before the new owner.
    @Test func lockRearmStopsTheRunningOwnerAndProviderBeforeTheNewOwner() throws {
        let runtime = Runtime()
        let (oldOwner, oldProvider) = (runtime.owner, runtime.provider)
        try runtime.controller.refreshLockScreenProvider(shouldProceed: { true })
        #expect(runtime.actions == Runtime.restart)
        #expect(runtime.runningAtLaunch == [], "The old owner and provider must be gone before the new owner")
        #expect(runtime.running(oldOwner, oldProvider).isEmpty)
        #expect(runtime.owner != nil && runtime.owner != oldOwner)
    }

    // Shared Remove commits the user's store only after the old owner has
    // flushed and exited. Its provider does not exit with the owner; waiting
    // for it without stopping it would fail Remove after two seconds.
    @Test(arguments: [true, false])
    func sharedRemoveStopsTheOrphanedProviderBeforeCommittingTheStore(providerStops: Bool) throws {
        let runtime = Runtime()
        if !providerStops { runtime.providerExit = nil }
        let (oldOwner, oldProvider) = (runtime.owner, runtime.provider)
        var runningAtCommit: Set<pid_t>?
        try runtime.controller.refreshDesktopWallpaperProvider(prepareForLaunch: {
            runningAtCommit = runtime.running(oldOwner, oldProvider)
            #expect(runtime.actions == [Runtime.stopOwner, Runtime.stopProvider])
        }, shouldProceed: { true })
        // A provider that ignores its stop gets a bounded drain; it does not
        // write the store, so Remove goes on.
        #expect(runningAtCommit == (providerStops ? [] : runtime.running(oldProvider)))
        #expect(runtime.actions == Runtime.restart)
        #expect(runtime.elapsed < 2)
    }

    @Test func sharedRemoveKeepsTheStoreWhileTheOldOwnerIsRunning() {
        let runtime = Runtime()
        runtime.ownerExit = nil
        var committed = false
        #expect(Self.failsToRestart {
            try runtime.controller.refreshDesktopWallpaperProvider(
                prepareForLaunch: { committed = true }, shouldProceed: { true })
        })
        #expect(!committed, "The old owner could still overwrite the restored store")
        #expect(runtime.actions == [Runtime.stopOwner])
    }

    private static func failsToRestart(_ body: () throws -> Void) -> Bool {
        do {
            try body()
            return false
        } catch AerialLockScreenInstallerError.aerialProviderRestartFailed {
            return true
        } catch {
            return false
        }
    }
}
