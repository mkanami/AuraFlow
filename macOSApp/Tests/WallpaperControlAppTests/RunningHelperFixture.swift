import Foundation

enum RunningHelperFixture {
    /// Copies `/bin/sleep` to `destination` as a stand-in helper binary.
    ///
    /// A verbatim copy keeps Apple's platform signature. macOS kills a
    /// platform binary started outside the system volume with SIGKILL a
    /// moment after launch, so tests that wait for that process would flake.
    /// An ad-hoc signature makes the copy a non-platform binary, like a
    /// locally built AuraFlow helper.
    static func installSleepExecutable(at destination: URL) throws {
        try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: destination.path)
        let codesign = Process()
        codesign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        codesign.arguments = ["--force", "--sign", "-", destination.path]
        let output = Pipe()
        codesign.standardOutput = output
        codesign.standardError = output
        try codesign.run()
        codesign.waitUntilExit()
        guard codesign.terminationStatus == 0 else {
            let message = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw CocoaError(.executableLoad, userInfo: [
                NSFilePathErrorKey: destination.path,
                NSLocalizedFailureReasonErrorKey: "codesign exited with \(codesign.terminationStatus): \(message)",
            ])
        }
    }
}
