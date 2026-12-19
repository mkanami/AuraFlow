import Darwin
import Foundation

/// Owns LaunchAgent plist generation and launchctl orchestration.
///
/// `WallpaperRuntimeStore` supplies the durable config/PID facade and keeps
/// the existing public API. This component owns the state transition around
/// bootout, plist replacement, bootstrap, and rollback.
public final class LaunchAgentManager {
    static let label = "com.andrijvergeles.auraflow"

    private let store: WallpaperRuntimeStore
    private let launchAgentURL: URL
    private let launchctlRunner: LaunchctlRunner
    private let launchAgentFileRemover: (URL) throws -> Void
    private let launchAgentFileWriter: (Data, URL) throws -> Void

    public init(
        store: WallpaperRuntimeStore,
        launchAgentURL: URL? = nil,
        launchctlRunner: LaunchctlRunner? = nil,
        launchAgentFileRemover: ((URL) throws -> Void)? = nil,
        launchAgentFileWriter: ((Data, URL) throws -> Void)? = nil
    ) {
        self.store = store
        self.launchAgentURL = launchAgentURL ?? store.launchAgentURL
        self.launchctlRunner = launchctlRunner ?? Self.executeLaunchctl
        self.launchAgentFileRemover = launchAgentFileRemover ?? {
            try FileManager.default.removeItem(at: $0)
        }
        self.launchAgentFileWriter = launchAgentFileWriter ?? { data, url in
            try data.write(to: url, options: .atomic)
        }
    }

    public func launchAgentPlistExists() -> Bool {
        FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    public func launchAgentStatus() -> LaunchAgentStatus {
        let plistExists = launchAgentPlistExists()
        let result = launchctlRunner(["print", serviceName])
        return Self.status(from: result, plistExists: plistExists)
    }

    static func status(from result: LaunchctlResult, plistExists: Bool) -> LaunchAgentStatus {
        let serviceLoaded = result.succeeded
        let pidPrefix = "pid = "
        let servicePID = result.output.split(whereSeparator: \.isNewline).compactMap { line -> Int? in
            let value = line.trimmingCharacters(in: .whitespaces)
            guard value.hasPrefix(pidPrefix),
                  let pid = Int(value.dropFirst(pidPrefix.count).trimmingCharacters(in: .whitespaces)),
                  pid > 0 else { return nil }
            return pid
        }.first
        let serviceRunning = serviceLoaded
            && result.output
                .split(whereSeparator: \.isNewline)
                .contains { line in
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if trimmed == "state = running" {
                        return true
                    }
                    guard trimmed.hasPrefix("pid = "),
                          let pid = Int(
                              trimmed.dropFirst("pid = ".count)
                                  .trimmingCharacters(in: .whitespaces)
                          )
                    else {
                        return false
                    }
                    return pid > 0
                }
        return LaunchAgentStatus(
            plistExists: plistExists,
            serviceLoaded: serviceLoaded,
            serviceRunning: serviceRunning,
            pid: serviceLoaded ? servicePID : nil
        )
    }

    public func launchAgentEnabled() -> Bool {
        launchAgentStatus().enabled
    }

    /// launchd reads this registration at the next login. Do not load,
    /// unload, or replace the process serving this session's wallpaper.
    public func registerLaunchAtLogin(helperPath: String, nativeBridgePath: String? = nil) throws {
        try store.ensureDirectories()
        let arguments = launchAgentProgramArguments(helperPath: helperPath,
            configPath: store.configURL.path, nativeBridgePath: nativeBridgePath)
        let data = try launchAgentPlistData(programArguments: arguments)
        try launchAgentFileWriter(data, launchAgentURL)
    }

    public func removeLaunchAtLogin() throws {
        do { try launchAgentFileRemover(launchAgentURL) }
        catch CocoaError.fileNoSuchFile { return }
    }

    public func enableLaunchAgent(
        helperPath: String,
        nativeBridgePath: String? = nil,
        restartLoadedService: Bool = false
    ) throws {
        try store.ensureDirectories()
        let expectedArguments = launchAgentProgramArguments(
            helperPath: helperPath,
            configPath: store.configURL.path,
            nativeBridgePath: nativeBridgePath
        )
        let expectedPlist = try launchAgentPlistData(
            programArguments: expectedArguments
        )
        let previousPlistExists = launchAgentPlistExists()
        let previousPlistData = try? Data(contentsOf: launchAgentURL)
        let currentPlistMatches = launchAgentPlistMatches(
            expectedProgramArguments: expectedArguments
        )
        let loaded = launchctlRunner(["print", serviceName])
        let currentLaunchAgent = Self.status(from: loaded, plistExists: previousPlistExists)
        let previousServiceLoaded = currentLaunchAgent.serviceLoaded
        // The on-disk plist describes the next login. A loaded job can
        // still have the previous session's arguments or executable identity.
        let lines = loaded.output.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        let modeChanged = lines.contains("arguments = {")
            && lines.contains("--lock-screen-only") != expectedArguments.contains("--lock-screen-only")
        // kickstart reuses launchd's launch constraint, even with -k.
        // Re-register after replacing the executable at the same path.
        let reload = restartLoadedService || modeChanged || loaded.output.contains("spawn failed")

        // An unchanged plist and a loaded service need no migration. This is
        // the common path during every normal GUI launch and avoids restarting
        // playback merely because the controller was reconstructed.
        if currentPlistMatches, currentLaunchAgent.serviceLoaded, !reload {
            if !currentLaunchAgent.serviceRunning && !store.daemonProcessStatus.isOwned {
                let start = launchctlRunner(["kickstart", serviceName])
                guard start.succeeded else {
                    throw WallpaperRuntimeError.unavailable(
                        "Could not start the AuraFlow LaunchAgent: \(start.output)"
                    )
                }
            }
            return
        }

        if !currentPlistMatches || currentLaunchAgent.serviceLoaded {
            // A PID left on disk before reboot may now belong to another
            // process. Only wait for the helper whose ownership is verified.
            let previousPID = store.daemonProcessStatus.isOwned ? store.loadPID() : nil
            let bootout = launchctlRunner(["bootout", serviceName])
            guard bootout.succeeded || bootout.isServiceNotLoaded else {
                throw WallpaperRuntimeError.unavailable(
                    "Could not stop the existing AuraFlow LaunchAgent: \(bootout.output)"
                )
            }
            do {
                if let previousPID,
                   !DaemonProcessManager.waitForExit(pid: previousPID, timeout: 2.0) {
                    // launchctl normally waits for the job, but older agents can
                    // delay their termination handler. Never bootstrap a new job
                    // while the old process can still mutate shared runtime files.
                    guard DaemonProcessManager(
                        store: store,
                        expectedExecutableURL: URL(fileURLWithPath: helperPath)
                    ).terminate(timeout: 1.0).succeeded,
                    DaemonProcessManager.waitForExit(pid: previousPID, timeout: 1.0)
                    else {
                        throw WallpaperRuntimeError.unavailable(
                            "The existing AuraFlow wallpaper agent did not stop during migration."
                        )
                    }
                }
                try launchAgentFileWriter(expectedPlist, launchAgentURL)
                try bootstrapExpectedLaunchAgent()
            } catch let primaryError {
                throw rollbackEnableFailure(
                    primaryError: primaryError,
                    previousPlistData: previousPlistData,
                    previousPlistExists: previousPlistExists,
                    previousServiceLoaded: previousServiceLoaded
                )
            }
            return
        }

        do {
            try launchAgentFileWriter(expectedPlist, launchAgentURL)
            try bootstrapExpectedLaunchAgent()
        } catch let primaryError {
            throw rollbackEnableFailure(
                primaryError: primaryError,
                previousPlistData: previousPlistData,
                previousPlistExists: previousPlistExists,
                previousServiceLoaded: previousServiceLoaded
            )
        }
    }

    public func disableLaunchAgent() throws {
        let previousPlistData = try? Data(contentsOf: launchAgentURL)
        let bootout = launchctlRunner(["bootout", serviceName])
        guard bootout.succeeded || bootout.isServiceNotLoaded else {
            throw WallpaperRuntimeError.unavailable(
                "Could not unload the AuraFlow LaunchAgent: \(bootout.output)"
            )
        }
        do {
            try launchAgentFileRemover(launchAgentURL)
        } catch CocoaError.fileNoSuchFile {
            return
        } catch {
            var rollbackFailures: [String] = []
            if let previousPlistData {
                do {
                    try launchAgentFileWriter(previousPlistData, launchAgentURL)
                } catch {
                    rollbackFailures.append(
                        "restore plist: \(error.localizedDescription)"
                    )
                }
            } else {
                rollbackFailures.append(
                    "restore plist: previous plist could not be read"
                )
            }

            if FileManager.default.fileExists(atPath: launchAgentURL.path) {
                let restoreBootstrap = launchctlRunner([
                    "bootstrap",
                    "gui/\(getuid())",
                    launchAgentURL.path
                ])
                if !restoreBootstrap.succeeded {
                    rollbackFailures.append(
                        "restore LaunchAgent: \(restoreBootstrap.output)"
                    )
                }
            } else {
                rollbackFailures.append("restore LaunchAgent: plist is missing")
            }

            throw WallpaperRuntimeError.launchAgentDisableFailed(
                removalError: error.localizedDescription,
                rollbackFailures: rollbackFailures
            )
        }
    }

    private func bootstrapExpectedLaunchAgent() throws {
        let arguments = ["bootstrap", "gui/\(getuid())", launchAgentURL.path]
        var bootstrap = launchctlRunner(arguments)
        // bootout can return before launchd has forgotten the old job; a
        // bootstrap in that moment fails with "5: Input/output error".
        var retries = 0
        while !bootstrap.succeeded, bootstrap.isJobStillUnloading, retries < 4 {
            retries += 1
            Thread.sleep(forTimeInterval: 0.25)
            bootstrap = launchctlRunner(arguments)
        }
        guard bootstrap.succeeded else {
            throw LaunchAgentManagerError.bootstrapFailed(output: bootstrap.output)
        }
    }

    private func rollbackEnableFailure(
        primaryError: Error,
        previousPlistData: Data?,
        previousPlistExists: Bool,
        previousServiceLoaded: Bool
    ) -> WallpaperRuntimeError {
        let rollbackFailures = restorePreviousLaunchAgent(
            previousPlistData: previousPlistData,
            previousPlistExists: previousPlistExists,
            previousServiceLoaded: previousServiceLoaded
        )
        let rollbackDescription = rollbackFailures.isEmpty
            ? ""
            : "; rollback failed: " + rollbackFailures.joined(separator: "; ")

        return .unavailable(
            "Could not start the AuraFlow LaunchAgent: "
                + primaryError.localizedDescription
                + rollbackDescription
        )
    }

    private func restorePreviousLaunchAgent(
        previousPlistData: Data?,
        previousPlistExists: Bool,
        previousServiceLoaded: Bool
    ) -> [String] {
        var rollbackFailures: [String] = []
        var plistRestored = false

        if let previousPlistData {
            do {
                try launchAgentFileWriter(previousPlistData, launchAgentURL)
                plistRestored = true
            } catch {
                rollbackFailures.append(
                    "restore plist: \(error.localizedDescription)"
                )
            }
        } else if previousPlistExists {
            rollbackFailures.append("restore plist: previous plist could not be read")
        } else {
            do {
                try launchAgentFileRemover(launchAgentURL)
            } catch CocoaError.fileNoSuchFile {
                // The failed write did not leave a plist behind.
            } catch {
                rollbackFailures.append(
                    "remove failed plist: \(error.localizedDescription)"
                )
            }
        }

        guard previousServiceLoaded else {
            return rollbackFailures
        }

        guard plistRestored else {
            rollbackFailures.append("restore LaunchAgent: plist could not be restored")
            return rollbackFailures
        }

        let restoreBootstrap = launchctlRunner([
            "bootstrap",
            "gui/\(getuid())",
            launchAgentURL.path
        ])
        if !restoreBootstrap.succeeded {
            rollbackFailures.append(
                "restore LaunchAgent: \(restoreBootstrap.output)"
            )
        }
        return rollbackFailures
    }

    private var serviceName: String {
        "gui/\(getuid())/\(Self.label)"
    }

    private func launchAgentProgramArguments(
        helperPath: String,
        configPath: String,
        nativeBridgePath: String?
    ) -> [String] {
        var arguments = [helperPath, "--config", configPath]
        if let nativeBridgePath {
            arguments.append(contentsOf: ["--native-bridge-path", nativeBridgePath])
        }
        if store.isLockScreenOnlyMode() { arguments.append("--lock-screen-only") }
        return arguments
    }

    private func launchAgentPlistData(programArguments: [String]) throws -> Data {
        let plist: [String: Any] = [
            "Label": Self.label,
            "ProgramArguments": programArguments,
            "RunAtLoad": true,
            "KeepAlive": false,
        ]
        return try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        )
    }

    private func launchAgentPlistMatches(
        expectedProgramArguments: [String]
    ) -> Bool {
        guard let data = try? Data(contentsOf: launchAgentURL),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data,
                  options: [],
                  format: nil
              ) as? [String: Any],
              plist["Label"] as? String == Self.label,
              plist["ProgramArguments"] as? [String] == expectedProgramArguments,
              plist["RunAtLoad"] as? Bool == true,
              plist["KeepAlive"] as? Bool == false
        else {
            return false
        }
        return true
    }

    static func executeLaunchctl(_ arguments: [String]) -> LaunchctlResult {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = arguments
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        task.standardOutput = outputPipe
        task.standardError = errorPipe
        do {
            try task.run()
            task.waitUntilExit()
            let output = String(
                data: outputPipe.fileHandleForReading.readDataToEndOfFile()
                    + errorPipe.fileHandleForReading.readDataToEndOfFile(),
                encoding: .utf8
            ) ?? ""
            return LaunchctlResult(
                succeeded: task.terminationStatus == 0,
                output: output.trimmingCharacters(in: .whitespacesAndNewlines),
                terminationStatus: task.terminationStatus
            )
        } catch {
            return LaunchctlResult(
                succeeded: false,
                output: error.localizedDescription,
                terminationStatus: -1
            )
        }
    }
}

private enum LaunchAgentManagerError: LocalizedError {
    case bootstrapFailed(output: String)

    var errorDescription: String? {
        switch self {
        case let .bootstrapFailed(output):
            output.isEmpty ? "launchctl bootstrap failed." : output
        }
    }
}
