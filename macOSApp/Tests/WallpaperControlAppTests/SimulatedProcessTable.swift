import Darwin
@testable import AuraWallpaperCore

/// A process table that answers like the kernel without touching a real
/// process: `proc_listallpids` sizes its buffer in bytes but counts PIDs,
/// lists the newest process first, and pads the estimate for a nil buffer.
final class SimulatedProcessTable: @unchecked Sendable {
    static let wallpaperAgentPath = "/System/Library/CoreServices/WallpaperAgent.app/Contents/MacOS/WallpaperAgent"
    static let saverHostPath = "/System/Library/Frameworks/ScreenSaver.framework/PlugIns/legacyScreenSaver.appex/Contents/MacOS/legacyScreenSaver"

    private(set) var newestFirst: [pid_t] = []
    private(set) var resolvedPaths: [pid_t] = []
    private var paths: [pid_t: String] = [:]
    private var lastPID: pid_t = 100
    /// Processes that start between the estimate and the listing.
    var launchesDuringNextListing = 0

    @discardableResult func launch(_ path: String) -> pid_t {
        lastPID += 1
        newestFirst.insert(lastPID, at: 0)
        paths[lastPID] = path
        return lastPID
    }

    /// Ordinary use: every process launched later is listed first.
    func launchUnrelated(_ count: Int) {
        for _ in 0..<count { launch("/Applications/Example.app/Contents/MacOS/Example") }
    }

    func terminate(_ pid: pid_t) {
        newestFirst.removeAll { $0 == pid }
        paths[pid] = nil
    }

    func isRunning(_ pid: pid_t) -> Bool { paths[pid] != nil }

    var table: ProcessTable {
        ProcessTable(
            listPIDs: { [self] buffer, bytes in
                guard let buffer else { return Int32(newestFirst.count + 20) }
                launchUnrelated(launchesDuringNextListing)
                launchesDuringNextListing = 0
                let count = min(Int(bytes) / MemoryLayout<pid_t>.stride, newestFirst.count)
                let slots = buffer.assumingMemoryBound(to: pid_t.self)
                for index in 0..<count { slots[index] = newestFirst[index] }
                return Int32(count)
            },
            executablePath: { [self] pid in
                resolvedPaths.append(pid)
                return paths[pid]
            }
        )
    }
}
