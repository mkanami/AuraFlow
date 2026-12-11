import Darwin
import Foundation

internal enum AerialLockScreenOperationAbort: Error {
    case sessionChanged
    case storeChanged
}

/// Restarts or warms Apple's wallpaper runtime: WallpaperAgent, which owns
/// Index.plist, and the WallpaperAerialsExtension provider it hosts.
///
/// launchd, not WallpaperAgent, is the provider's parent. Stopping the owner
/// therefore does not stop the provider, and an orphaned provider can keep
/// the previous Aerial asset in memory.
internal struct AerialProviderController {
    /// Every system call the controller makes; tests replace all of them.
    struct System {
        var processes: ProcessTable
        /// True while the process exists, including another user's process.
        var isRunning: (pid_t) -> Bool
        var run: (_ executable: String, _ arguments: [String]) -> Void
        var now: () -> Date
        var sleep: (TimeInterval) -> Void

        static var live: Self {
            Self(
                processes: .live,
                isRunning: { Darwin.kill($0, 0) == 0 || errno == EPERM },
                run: AerialProviderController.runProcess,
                now: Date.init,
                sleep: Thread.sleep(forTimeInterval:)
            )
        }
    }

    var system: System

    static var live: Self { Self(system: .live) }

    /// Running WallpaperAgent processes.
    func ownerIDs() -> Set<pid_t> {
        system.processes.processIDs(
            named: WallpaperPlatformConstants.wallpaperAgentProcessName
        )
    }

    /// Running WallpaperAerialsExtension processes.
    func providerIDs() -> Set<pid_t> {
        system.processes.processIDs(
            named: WallpaperPlatformConstants.aerialExtensionProcessName
        )
    }

    func refreshWallpaperProcesses(shouldProceed: () -> Bool) throws {
        for (executable, arguments) in [
            (
                "/usr/bin/pkill",
                ["-x", WallpaperPlatformConstants.aerialExtensionProcessName]
            ),
            ("/usr/bin/pkill", ["-x", "legacyScreenSaver"]),
            (
                "/usr/bin/killall",
                [WallpaperPlatformConstants.wallpaperAgentProcessName]
            ),
        ] {
            guard shouldProceed() else {
                throw AerialLockScreenOperationAbort.sessionChanged
            }
            system.run(executable, arguments)
        }
    }

    /// Reloads only the process that owns the Desktop wallpaper provider.
    ///
    /// Shared Remove uses this after restoring a safe pre-Aura store and
    /// before asking NSWorkspace to select the user's latest image. Restarting
    /// Dock here produces a grey Desktop flash, while restarting every Aerial
    /// helper is unnecessary once the original asset is already back on disk.
    func refreshDesktopWallpaperProvider(
        prepareForLaunch: () throws -> Void,
        shouldProceed: () -> Bool
    ) throws {
        try stopRuntime(shouldProceed: shouldProceed)
        // The old WallpaperAgent can rewrite Index.plist while exiting. The
        // caller therefore commits the complete Files-backed image route only
        // after the old owner is gone and before the new owner is launched.
        try prepareForLaunch()
        guard shouldProceed() else {
            throw AerialLockScreenOperationAbort.sessionChanged
        }
        system.run(
            "/usr/bin/open",
            ["-gja", WallpaperPlatformConstants.wallpaperAgentApplicationPath]
        )
        // `open` is the handoff point. WallpaperAgent and its ExtensionKit
        // provider continue registering asynchronously; waiting here for a
        // fresh PID recreated the old 5-second foreground stall. The agent's
        // two-second health timer validates the new generation and performs a
        // bounded repair if macOS is still draining the old process.
    }

    func refreshLockScreenProvider(shouldProceed: () -> Bool) throws {
        // Restart the owner, not the extension by itself. ExtensionKit does
        // not reliably relaunch an orphaned provider on the next lock, which
        // produces a black screen. WallpaperAgent immediately creates a fresh
        // provider with a new state machine.
        let (owners, providers) = try stopRuntime(shouldProceed: shouldProceed)
        system.run(
            "/usr/bin/open",
            ["-gja", WallpaperPlatformConstants.wallpaperAgentApplicationPath]
        )
        guard waitForFreshRuntime(
            excludingOwners: owners,
            excludingProviders: providers
        ) else {
            throw AerialLockScreenInstallerError.aerialProviderRestartFailed
        }
    }

    /// Keeps an already-installed provider warm without killing it. This is
    /// used while the user is unlocked, when the Desktop route must remain
    /// untouched. The lock handoff also keeps the existing provider alive;
    /// the route promotion is written directly to the store before loginwindow
    /// resolves the secure Lock Screen.
    func prewarmLockScreenProvider(shouldProceed: () -> Bool) throws {
        guard shouldProceed() else {
            throw AerialLockScreenOperationAbort.sessionChanged
        }
        guard !isRuntimeRunning() else { return }

        system.run(
            "/usr/bin/open",
            ["-gja", WallpaperPlatformConstants.wallpaperAgentApplicationPath]
        )
        guard poll(timeout: 5, interval: 0.1, until: isRuntimeRunning) else {
            throw AerialLockScreenInstallerError.aerialProviderRestartFailed
        }
    }

    /// Stops WallpaperAgent, then the provider it hosted, and returns the
    /// stopped processes.
    ///
    /// The owner writes its cached Index.plist on the way out, so its exit is
    /// required. The provider does not write the store, but it can outlive
    /// the owner and keep the previous asset. It is stopped explicitly and
    /// gets a bounded drain that never fails the caller.
    @discardableResult
    private func stopRuntime(
        shouldProceed: () -> Bool
    ) throws -> (owners: Set<pid_t>, providers: Set<pid_t>) {
        guard shouldProceed() else {
            throw AerialLockScreenOperationAbort.sessionChanged
        }
        let providers = providerIDs()
        let owners = ownerIDs()
        guard shouldProceed() else {
            throw AerialLockScreenOperationAbort.sessionChanged
        }
        system.run(
            "/usr/bin/killall",
            [WallpaperPlatformConstants.wallpaperAgentProcessName]
        )
        // Drain the old owner before touching the provider. Waiting for a
        // *new* owner here was the slow path: it could consume five seconds
        // while the stale provider was still alive.
        guard waitForExit(owners, timeout: 2) else {
            throw AerialLockScreenInstallerError.aerialProviderRestartFailed
        }
        guard shouldProceed() else {
            throw AerialLockScreenOperationAbort.sessionChanged
        }
        system.run(
            "/usr/bin/pkill",
            ["-x", WallpaperPlatformConstants.aerialExtensionProcessName]
        )
        _ = waitForExit(providers, timeout: 1)
        return (owners, providers)
    }

    private func isRuntimeRunning() -> Bool {
        !providerIDs().isEmpty || !ownerIDs().isEmpty
    }

    private func waitForFreshRuntime(
        excludingOwners owners: Set<pid_t>,
        excludingProviders providers: Set<pid_t>
    ) -> Bool {
        poll(timeout: 5, interval: 0.1) {
            let currentProviders = providerIDs()
            if !currentProviders.isEmpty,
               currentProviders.isDisjoint(with: providers) {
                return true
            }
            let currentOwners = ownerIDs()
            return !currentOwners.isEmpty && currentOwners.isDisjoint(with: owners)
        }
    }

    private func waitForExit(_ processIDs: Set<pid_t>, timeout: TimeInterval) -> Bool {
        poll(timeout: timeout, interval: 0.05) {
            !processIDs.contains(where: system.isRunning)
        }
    }

    /// Checks `condition` until it holds, with one last check at the deadline.
    private func poll(
        timeout: TimeInterval,
        interval: TimeInterval,
        until condition: () -> Bool
    ) -> Bool {
        let deadline = system.now().addingTimeInterval(timeout)
        while !condition() {
            guard system.now() < deadline else { return false }
            system.sleep(interval)
        }
        return true
    }

    internal static func waitForProcessExit(
        _ process: Process,
        timeout: TimeInterval
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        guard process.isRunning else { return true }
        process.terminate()
        return false
    }

    internal static func runProcess(
        _ executable: String,
        _ arguments: [String]
    ) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            _ = waitForProcessExit(process, timeout: 1.0)
        } catch {
            return
        }
    }
}
