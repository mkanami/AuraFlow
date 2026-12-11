import Foundation
import Testing
@testable import AuraWallpaperCore

/// Apple's wallpaper runtime without a real process: WallpaperAgent and the
/// Aerial provider have run since login, so the kernel lists both behind
/// hundreds of newer processes. launchd parents the provider, so it keeps
/// running after its owner exits until it is stopped itself. Time passes only
/// while the controller sleeps, so a wait costs nothing.
final class SimulatedWallpaperRuntime: @unchecked Sendable {
    static let providerPath =
        "/System/Library/ExtensionKit/Extensions/WallpaperAerialsExtension.appex/Contents/MacOS/WallpaperAerialsExtension"
    static let stopOwner = ["/usr/bin/killall", "WallpaperAgent"]
    static let stopProvider = ["/usr/bin/pkill", "-x", "WallpaperAerialsExtension"]
    static let launchOwner = ["/usr/bin/open", "-gja", WallpaperPlatformConstants.wallpaperAgentApplicationPath]
    static let restart = [stopOwner, stopProvider, launchOwner]

    let processes = SimulatedProcessTable()
    /// The owner and provider that have not been asked to stop.
    private(set) var owner: pid_t?
    private(set) var provider: pid_t?
    private(set) var actions: [[String]] = []
    private(set) var elapsed: TimeInterval = 0
    /// Wallpaper processes still running when the owner was last launched.
    private(set) var runningAtLaunch: Set<pid_t>?
    /// Seconds a process needs to exit once stopped; nil ignores the stop.
    var ownerExit: TimeInterval? = 0.3
    var providerExit: TimeInterval? = 0.1
    /// Seconds `open` needs to start a missing owner; nil never starts it.
    var ownerLaunch: TimeInterval? = 0.2
    private var wallpaperProcesses: [pid_t] = []
    private var pending: [(time: TimeInterval, event: () -> Void)] = []

    init(running: Bool = true) {
        if running {
            owner = launch(SimulatedProcessTable.wallpaperAgentPath)
            provider = launch(Self.providerPath)
        }
        age()
    }

    /// Ordinary use launches processes that the kernel lists first.
    func age() { processes.launchUnrelated(800) }

    func clearLog() {
        actions = []
        elapsed = 0
        runningAtLaunch = nil
    }

    func running(_ pids: pid_t?...) -> Set<pid_t> {
        Set(pids.compactMap { $0 }.filter(processes.isRunning))
    }

    var controller: AerialProviderController {
        AerialProviderController(system: .init(
            processes: processes.table,
            isRunning: { [self] in processes.isRunning($0) },
            run: { [self] in perform([$0] + $1) },
            now: { [self] in Date(timeIntervalSinceReferenceDate: elapsed) },
            sleep: { [self] in advance(by: $0) }
        ))
    }

    private func perform(_ command: [String]) {
        actions.append(command)
        switch command {
        case Self.stopOwner:
            if let owner { stop(owner, after: ownerExit) }
            owner = nil
        case Self.stopProvider:
            if let provider { stop(provider, after: providerExit) }
            provider = nil
        case Self.launchOwner:
            runningAtLaunch = Set(wallpaperProcesses.filter(processes.isRunning))
            // Launch Services only reopens an owner that is still running.
            guard owner == nil, let ownerLaunch else { return }
            after(ownerLaunch) { [self] in
                owner = launch(SimulatedProcessTable.wallpaperAgentPath)
                if provider == nil { provider = launch(Self.providerPath) }
            }
        default:
            Issue.record("Unexpected system action: \(command.joined(separator: " "))")
        }
    }

    private func launch(_ path: String) -> pid_t {
        let pid = processes.launch(path)
        wallpaperProcesses.append(pid)
        return pid
    }

    private func stop(_ pid: pid_t, after delay: TimeInterval?) {
        guard let delay else { return }
        after(delay) { [self] in processes.terminate(pid) }
    }

    private func after(_ delay: TimeInterval, _ event: @escaping () -> Void) {
        pending.append((elapsed + delay, event))
        pending.sort { $0.time < $1.time }
    }

    private func advance(by interval: TimeInterval) {
        elapsed += interval
        while let next = pending.first, next.time <= elapsed {
            pending.removeFirst()
            next.event()
        }
    }
}
