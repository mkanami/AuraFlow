import Foundation
import Testing
@testable import WallpaperControlApp

@MainActor
private func makeLifecycleViewModel(
    controller: MockNativeWallpaperController,
    prepareVideo: (@MainActor @Sendable (URL) async throws -> PreparedLifecycleVideo)? = nil,
    setAlertMessage: @escaping (String?) -> Void = { _ in }
) -> LifecycleViewModel {
    let viewModel = LifecycleViewModel()
    let prepare: @MainActor @Sendable (URL) async throws -> PreparedLifecycleVideo = prepareVideo ?? { url in
        PreparedLifecycleVideo(url: url, summary: nil)
    }

    viewModel.configure(
        dependencies: LifecycleViewModelDependencies(
            controller: { controller },
            prepareVideo: prepare,
            prepareCatalogVideo: prepare,
            prepareLockScreenVideo: prepare,
            isManagedCacheURL: { _ in false }
        ),
        callbacks: LifecycleViewModelCallbacks(
            applyResult: { [weak viewModel] result in
                viewModel?.isRunning = result.status.running
                viewModel?.isPlaybackPaused = result.status.paused ?? false
                viewModel?.isLockScreenOnlyActive =
                    result.status.lock_screen_only ?? false
            },
            setAlertMessage: setAlertMessage
        )
    )
    return viewModel
}

@MainActor
private final class LifecyclePreparationGate {
    private(set) var callCount = 0
    private var waiters: [(URL, CheckedContinuation<PreparedLifecycleVideo, Never>)] = []

    func prepare(_ url: URL) async -> PreparedLifecycleVideo {
        callCount += 1
        // Deliberately finish even after cancellation: the lifecycle must also
        // reject a stale result from preparation that cannot be interrupted.
        return await withCheckedContinuation { waiters.append((url, $0)) }
    }

    func waitUntilStarted() async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while waiters.isEmpty {
            try #require(ContinuousClock.now < deadline, "Lifecycle preparation did not start")
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    func finish() {
        let pending = waiters
        waiters.removeAll()
        for (url, continuation) in pending {
            continuation.resume(returning: PreparedLifecycleVideo(url: url, summary: nil))
        }
    }
}

@Test @MainActor
func lifecycleFailureShowsTheStorageCauseInsteadOfAnInternalRuntimeWarning() async {
    let controller = MockNativeWallpaperController()
    controller.resumeError = CocoaError(.fileWriteOutOfSpace)
    var alert: String?
    let model = makeLifecycleViewModel(controller: controller, setAlertMessage: { alert = $0 })
    model.isPlaybackPaused = true
    model.resume()
    await waitForLifecycleToBecomeIdle(model)
    #expect(model.state == .failed)
    #expect(alert?.contains("Not enough disk space") == true)
    #expect(alert?.contains("Free up space") == true)
    #expect(alert?.contains("runtime unstable") == false)
}

@MainActor
private func waitForLifecycleToBecomeIdle(_ viewModel: LifecycleViewModel) async {
    for _ in 0..<100 {
        if !viewModel.isBusy,
           !viewModel.hasActiveOrPendingLifecycleOperation {
            return
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
}

@Test @MainActor
func lifecycleViewModelOwnsStartLockStopAndRemoveOperations() async {
    let controller = MockNativeWallpaperController()
    let viewModel = makeLifecycleViewModel(controller: controller)
    let videoURL = URL(fileURLWithPath: "/tmp/lifecycle-view-model.mp4")

    viewModel.start(selectedVideoURL: videoURL, hasPendingPreview: false)
    await waitForLifecycleToBecomeIdle(viewModel)
    #expect(controller.startCallCount == 1)
    #expect(viewModel.state == .ready)

    viewModel.stop(selectedVideoURL: videoURL)
    await waitForLifecycleToBecomeIdle(viewModel)
    #expect(controller.stopCallCount == 1)
    #expect(viewModel.state == .paused)

    viewModel.applyLockScreenOnly(selectedVideoURL: videoURL)
    await waitForLifecycleToBecomeIdle(viewModel)
    #expect(controller.lockCallCount == 1)
    #expect(viewModel.isLockScreenOnlyActive)

    viewModel.clearWallpaper()
    await waitForLifecycleToBecomeIdle(viewModel)
    #expect(controller.clearCallCount == 1)
    #expect(viewModel.state == .idle)
    #expect(!viewModel.isBusy)
}

@Test @MainActor
func lifecycleViewModelCoalescesDuplicatesAndSupersedesStalePreparation() async throws {
    let controller = MockNativeWallpaperController()
    let preparation = LifecyclePreparationGate()
    let viewModel = makeLifecycleViewModel(
        controller: controller,
        prepareVideo: { await preparation.prepare($0) }
    )
    defer { preparation.finish(); viewModel.cancel() }
    let videoURL = URL(fileURLWithPath: "/tmp/lifecycle-coalescing.mp4")

    viewModel.start(selectedVideoURL: videoURL, hasPendingPreview: false)
    viewModel.start(selectedVideoURL: videoURL, hasPendingPreview: false)
    #expect(viewModel.pendingIntentName == "start")
    try await preparation.waitUntilStarted()
    #expect(viewModel.activeIntentName == "start")
    // Cover duplicate requests both before and during preparation.
    viewModel.start(selectedVideoURL: videoURL, hasPendingPreview: false)
    #expect(preparation.callCount == 1)
    #expect(viewModel.pendingIntentName == nil)
    viewModel.clearWallpaper()
    #expect(viewModel.pendingIntentName == "remove")
    #expect(controller.startCallCount == 0)
    preparation.finish()
    await waitForLifecycleToBecomeIdle(viewModel)

    #expect(preparation.callCount == 1)
    #expect(controller.startCallCount == 0)
    #expect(controller.clearCallCount == 1)
    #expect(viewModel.state == .idle)
    #expect(!viewModel.hasActiveOrPendingLifecycleOperation)
}

@Test @MainActor
func lifecycleViewModelCancellationClearsQueuedWork() async {
    let controller = MockNativeWallpaperController()
    let viewModel = makeLifecycleViewModel(controller: controller)
    let videoURL = URL(fileURLWithPath: "/tmp/lifecycle-cancellation.mp4")

    viewModel.start(selectedVideoURL: videoURL, hasPendingPreview: false)
    viewModel.cancel()
    await waitForLifecycleToBecomeIdle(viewModel)

    #expect(controller.startCallCount == 0)
    #expect(!viewModel.isBusy)
    #expect(!viewModel.hasActiveOrPendingLifecycleOperation)
}

@Test @MainActor
func lifecycleViewModelIgnoresLockWhenLockScreenOnlyIsAlreadyActive() async {
    let controller = MockNativeWallpaperController()
    let viewModel = makeLifecycleViewModel(controller: controller)
    viewModel.isLockScreenOnlyActive = true

    viewModel.applyLockScreenOnly(
        selectedVideoURL: URL(fileURLWithPath: "/tmp/already-locked.mp4")
    )
    await waitForLifecycleToBecomeIdle(viewModel)

    #expect(controller.lockCallCount == 0)
    #expect(!viewModel.hasActiveOrPendingLifecycleOperation)
}

/// The runtime prepares in the background at launch. A Start or Lock Screen
/// request made before it is ready waits for it instead of being dropped.
@Test(arguments: [false, true]) @MainActor
func lifecycleRequestsMadeWhileTheRuntimeStartsWaitForIt(lockScreen: Bool) async throws {
    @MainActor final class Runtime {
        var ready: MockNativeWallpaperController?
        var waiting: CheckedContinuation<Void, Never>?
        var alerts: [String] = []
    }
    let controller = MockNativeWallpaperController()
    let runtime = Runtime()
    let viewModel = LifecycleViewModel()
    let prepare: @MainActor @Sendable (URL) async throws -> PreparedLifecycleVideo = { url in
        PreparedLifecycleVideo(url: url, summary: nil)
    }
    viewModel.configure(
        dependencies: LifecycleViewModelDependencies(
            controller: { runtime.ready },
            prepareVideo: prepare,
            prepareCatalogVideo: prepare,
            prepareLockScreenVideo: prepare,
            isManagedCacheURL: { _ in false },
            controllerIsStarting: { runtime.ready == nil },
            awaitController: {
                await withCheckedContinuation { runtime.waiting = $0 }
                return runtime.ready
            }
        ),
        callbacks: LifecycleViewModelCallbacks(setAlertMessage: { if let message = $0 { runtime.alerts.append(message) } })
    )
    let videoURL = URL(fileURLWithPath: "/tmp/lifecycle-starting-runtime.mp4")
    if lockScreen { viewModel.applyLockScreenOnly(selectedVideoURL: videoURL) }
    else { viewModel.start(selectedVideoURL: videoURL, hasPendingPreview: false) }
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while runtime.waiting == nil {
        try #require(ContinuousClock.now < deadline, "The request did not wait for the runtime")
        try await Task.sleep(for: .milliseconds(1))
    }
    #expect(viewModel.hasActiveOrPendingLifecycleOperation)
    #expect(controller.startCallCount == 0 && controller.lockCallCount == 0)
    runtime.ready = controller
    runtime.waiting?.resume()
    await waitForLifecycleToBecomeIdle(viewModel)
    #expect(lockScreen ? controller.lockCallCount == 1 : controller.startCallCount == 1)
    #expect(viewModel.state != .failed)
    #expect(runtime.alerts.allSatisfy { !$0.contains("unavailable") })
}
