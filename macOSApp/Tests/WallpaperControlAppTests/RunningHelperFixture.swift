import Foundation

enum RunningHelperFixture {
    /// Build a local Mach-O so replacing the file exercises the same process
    /// identity checks as a real helper update. A relocated system executable
    /// can be killed by macOS before the test even records its PID.
    static func start(at destination: URL) throws -> Process {
        let source = destination.appendingPathExtension("c")
        defer { try? FileManager.default.removeItem(at: source) }
        try """
        #include <unistd.h>
        int main(void) {
            if (write(STDOUT_FILENO, "R", 1) != 1) return 1;
            sleep(60);
            return 0;
        }
        """.write(to: source, atomically: true, encoding: .utf8)
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        compiler.arguments = ["--sdk", "macosx", "clang", source.path, "-o", destination.path]
        try compiler.run()
        compiler.waitUntilExit()
        guard compiler.terminationStatus == 0 else { throw CocoaError(.executableLoad) }

        let process = Process()
        let ready = Pipe()
        process.executableURL = destination
        process.standardOutput = ready
        try process.run()
        guard ready.fileHandleForReading.readData(ofLength: 1) == Data("R".utf8) else {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            throw CocoaError(.executableLoad)
        }
        return process
    }
}
