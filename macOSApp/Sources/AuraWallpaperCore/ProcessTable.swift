import Darwin

/// Finds running processes by executable name without launching `pgrep`.
///
/// `proc_listallpids` takes its buffer size in bytes but returns a number of
/// PIDs, and the kernel lists the newest processes first. Mixing those units
/// scanned only the newest sixteenth of the table, so a WallpaperAgent that
/// had been running for a while looked absent. Lookups share this one
/// enumeration so their unit handling cannot drift apart again.
struct ProcessTable: Sendable {
    /// Same contract as `proc_listallpids`; a nil buffer returns an estimate.
    var listPIDs: @Sendable (UnsafeMutableRawPointer?, Int32) -> Int32
    /// Nil once the process has exited.
    var executablePath: @Sendable (pid_t) -> String?

    static let live = ProcessTable(listPIDs: proc_listallpids, executablePath: Self.liveExecutablePath)

    /// Every process ID, newest first.
    func processIDs() -> [pid_t] {
        var capacity = Int(listPIDs(nil, 0))
        var attempts = 0
        while capacity > 0 {
            attempts += 1
            // Leave room for processes launched since the last count.
            capacity += 64
            var pids = [pid_t](repeating: 0, count: capacity)
            let count = Int(pids.withUnsafeMutableBytes { listPIDs($0.baseAddress, Int32($0.count)) })
            // A full buffer can cut off the oldest processes, which come last.
            if count < capacity || attempts == 3 {
                return pids.prefix(max(0, min(count, capacity))).filter { $0 > 0 }
            }
            capacity = count * 2
        }
        return []
    }

    /// Every process whose executable path could be read, with its file name.
    func executables() -> [(pid: pid_t, name: Substring)] {
        processIDs().compactMap { pid in
            guard let path = executablePath(pid) else { return nil }
            let name = path.lastIndex(of: "/").map { path[path.index(after: $0)...] } ?? path[...]
            return (pid: pid, name: name)
        }
    }

    /// Processes whose executable file is exactly `name`, such as `WallpaperAgent`.
    func processIDs(named name: String) -> Set<pid_t> {
        Set(executables().lazy.filter { $0.name == name }.map { $0.pid })
    }

    private static func liveExecutablePath(_ pid: pid_t) -> String? {
        // 4 × MAXPATHLEN is PROC_PIDPATHINFO_MAXSIZE, which Swift does not import.
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4 * Int(MAXPATHLEN)) { buffer in
            let length = proc_pidpath(pid, buffer.baseAddress, UInt32(buffer.count))
            guard length > 0 else { return nil }
            return String(decoding: UnsafeRawBufferPointer(start: buffer.baseAddress, count: Int(length)), as: UTF8.self)
        }
    }
}
