import AuraWallpaperCore
import Foundation
import Testing

// A Desktop video and another Lock Screen video play from one agent. The
// agent covers the Desktop; macOS shows the Lock Screen saver, so the saver
// must play the Lock Screen's own video and never the Desktop's.

@Test func lockScreenSaverPlaysTheLockScreensOwnVideoBesideTheDesktopVideo() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("AuraLockSource-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let saver = package.appendingPathComponent("Sources/AuraFlowLockScreenSaver")
    let rendering = package.appendingPathComponent("Sources/AuraLockScreenRendering")
    let fixture = try #require(Bundle.module.url(forResource: "LockScreenSourceProbe", withExtension: "m"))
    let executable = root.appendingPathComponent("probe")
    let compile = Process()
    compile.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    compile.arguments = ["clang", "-fobjc-arc", "-fmodules", "-Wno-deprecated-declarations",
        "-I" + saver.path, "-I" + rendering.appendingPathComponent("include").path,
        "-framework", "AppKit", "-framework", "ScreenSaver", "-framework", "AVFoundation",
        "-framework", "ImageIO", "-framework", "QuartzCore", "-framework", "Metal", "-framework", "IOSurface",
        fixture.path, saver.appendingPathComponent("AuraFlowLockScreen.m").path,
        rendering.appendingPathComponent("AuraFlowTerminalSurface.m").path, "-o", executable.path]
    try await runSourceProbeProcess(compile)
    try #require(compile.terminationStatus == 0)
    let process = Process(), output = Pipe()
    process.executableURL = executable
    process.arguments = [root.appendingPathComponent("support").path]
    process.standardOutput = output
    let execution = Task { try await runSourceProbeProcess(process) }
    let result = await Task.detached { output.fileHandleForReading.readDataToEndOfFile() }.value
    try await execution.value
    #expect(process.terminationStatus == 0)
    #expect(String(decoding: result, as: UTF8.self).hasPrefix("lock-screen-source-resolved"))
}

@Test func separateLockScreenVideoKeepsItsOwnStillFrameAndTheDesktopsFrameStays() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("AuraLockSourceFrame-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let movie = try #require(Bundle.module.url(forResource: "wallpaper-without-audio", withExtension: "mp4"))
    let desktop = root.appendingPathComponent("desktop.mp4")
    let lock = root.appendingPathComponent("lock.mp4")
    try FileManager.default.copyItem(at: movie, to: desktop)
    try FileManager.default.copyItem(at: movie, to: lock)
    let store = WallpaperRuntimeStore(appSupportURL: root)
    let frames = StillFrameService(appSupportURL: root)

    _ = try store.ensureCurrentStillFrame(from: desktop)
    let desktopFrame = try Data(contentsOf: frames.lastFrameURL)
    try store.saveDesktopLockScreenSource(lock)

    // The Lock Screen's frame is recorded for its own video.
    #expect(FileManager.default.fileExists(atPath: frames.lockScreenSourceFrameURL.path))
    let record = try JSONSerialization.jsonObject(with: Data(contentsOf: frames.lockScreenSourceFrameRecordURL)) as? [String: Any]
    #expect(record?["path"] as? String == lock.standardizedFileURL.path)
    #expect(store.loadDesktopLockScreenSource() == lock.standardizedFileURL)
    // The Desktop's frame and its record never change on the way.
    #expect(try Data(contentsOf: frames.lastFrameURL) == desktopFrame)
    let desktopRecord = try JSONSerialization.jsonObject(with: Data(contentsOf: frames.lastFrameSourceURL)) as? [String: Any]
    #expect(desktopRecord?["path"] as? String == desktop.standardizedFileURL.path)

    // Both places' effective sources stay apart.
    var config = store.loadConfig()
    config.video_path = desktop.path
    #expect(store.effectiveLockScreenSourceURL(for: config)?.standardizedFileURL == lock.standardizedFileURL)

    // The Lock Screen back to the Desktop's video: its frame leaves with it.
    store.clearDesktopLockScreenSource()
    #expect(!FileManager.default.fileExists(atPath: frames.lockScreenSourceFrameURL.path))
    #expect(!FileManager.default.fileExists(atPath: frames.lockScreenSourceFrameRecordURL.path))
    #expect(store.effectiveLockScreenSourceURL(for: config)?.standardizedFileURL == desktop.standardizedFileURL)
    #expect(FileManager.default.fileExists(atPath: frames.lastFrameURL.path))
}

@Test func unreadableLockScreenVideoLeavesNoFrameOfAnotherVideo() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("AuraLockSourceBroken-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let movie = try #require(Bundle.module.url(forResource: "wallpaper-without-audio", withExtension: "mp4"))
    let first = root.appendingPathComponent("first.mp4")
    try FileManager.default.copyItem(at: movie, to: first)
    let broken = root.appendingPathComponent("broken.mp4")
    try Data("not a movie".utf8).write(to: broken)
    let store = WallpaperRuntimeStore(appSupportURL: root)
    let frames = StillFrameService(appSupportURL: root)

    try store.saveDesktopLockScreenSource(first)
    #expect(FileManager.default.fileExists(atPath: frames.lockScreenSourceFrameURL.path))
    // The source itself is still saved; the saver then shows the user's
    // wallpaper while decoding, not the first video's frame.
    try store.saveDesktopLockScreenSource(broken)
    #expect(store.loadDesktopLockScreenSource() == broken.standardizedFileURL)
    #expect(!FileManager.default.fileExists(atPath: frames.lockScreenSourceFrameRecordURL.path))
}

private func runSourceProbeProcess(_ process: Process) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        process.terminationHandler = { _ in continuation.resume() }
        do { try process.run() }
        catch {
            process.terminationHandler = nil
            continuation.resume(throwing: error)
        }
    }
}
