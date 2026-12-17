import Foundation
import Testing
@testable import WallpaperControlApp

/// The background health check restarts playback that died on its own. It
/// must not undo the user's own action: Set on Lock Screen stops the Desktop
/// player on purpose, and Stop or Remove unload the helper.
@MainActor
private func makeRecoveryApp() throws -> (AppViewModel, MockNativeWallpaperController, URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("AuraHealthRecovery-\(UUID())")
    try WallpaperRuntimeStore(appSupportURL: root).ensureDirectories()
    let controller = MockNativeWallpaperController()
    controller.configuredVideoURL = root.appendingPathComponent("scene.mp4")
    controller.statusRunning = true
    let app = AppViewModel(controller: controller, appSupportDirectoryURL: root)
    return (app, controller, root)
}

@Test @MainActor
func healthRecoveryRestartsPlaybackOnlyAfterTwoStoppedReadings() async throws {
    let (app, controller, root) = try makeRecoveryApp()
    defer { try? FileManager.default.removeItem(at: root) }
    app.isRunning = true
    controller.statusRunning = false // The helper died on its own.
    controller.statusPaused = false
    await app.recoverPlaybackIfUnexpectedlyStopped()
    #expect(controller.startCallCount == 0, "One stale reading is not a crash")
    // The first reading already shows playback stopped in the view; the
    // second must still count as the same interruption.
    #expect(!app.isRunning)
    await app.recoverPlaybackIfUnexpectedlyStopped()
    #expect(controller.startCallCount == 1)
}

@Test @MainActor
func healthRecoveryLeavesLockScreenOnlyPlaybackAlone() async throws {
    let (app, controller, root) = try makeRecoveryApp()
    defer { try? FileManager.default.removeItem(at: root) }
    controller.statusRunning = false
    controller.statusPaused = false
    controller.statusLockScreenOnly = true
    app.isRunning = true
    for _ in 0..<3 {
        await app.recoverPlaybackIfUnexpectedlyStopped()
    }
    #expect(controller.startCallCount == 0, "Lock Screen-only playback has no Desktop player to restart")
}

@Test(arguments: ["lock", "stop"]) @MainActor
func healthRecoveryLeavesTheRuntimeToARecentUserAction(action: String) async throws {
    let (app, controller, root) = try makeRecoveryApp()
    defer { try? FileManager.default.removeItem(at: root) }
    let video = root.appendingPathComponent("scene.mp4")
    try Data("movie".utf8).write(to: video)
    app.isRunning = true
    if action == "lock" { app.lifecycleViewModel.applyLockScreenOnly(selectedVideoURL: video) }
    else { app.lifecycleViewModel.stop(selectedVideoURL: video) }
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while app.lifecycleViewModel.lastOperationEndedAt == nil {
        try #require(ContinuousClock.now < deadline, "The user action did not finish")
        try await Task.sleep(for: .milliseconds(5))
    }
    let starts = controller.startCallCount
    // The action left the Desktop player stopped while the view still
    // remembers it playing.
    controller.statusRunning = false
    controller.statusLockScreenOnly = false
    controller.statusPaused = false
    app.isRunning = true
    for _ in 0..<3 {
        await app.recoverPlaybackIfUnexpectedlyStopped()
    }
    #expect(controller.startCallCount == starts, "A deliberate stop is not a crash")
    #expect(app.alertMessage == nil)
}
