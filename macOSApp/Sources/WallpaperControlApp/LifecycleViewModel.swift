import Combine
import Foundation
import OSLog

enum WallpaperLifecycleState: String, Equatable {
    case idle
    case preparing
    case ready
    case paused
    case removing
    case failed
}

/// Desktop starts carry their entire Lock Screen intent through preparation.
/// Only legacy Start uses the saved checkbox.
enum DesktopVideoLockScreen: Equatable, Sendable {
    case preference, off, sameVideo, keep(URL)
}

/// A URL never decides whether the Desktop is being removed.
enum LockScreenVideoPlacement: Sendable {
    case alone, besideDesktop
}

enum WallpaperLifecycleIntent: Equatable {
    case start(URL, resume: Bool, lockScreen: DesktopVideoLockScreen = .preference)
    case resume
    case lock(URL, placement: LockScreenVideoPlacement)
    case stop(lockScreenOnly: Bool, staticImage: Bool)
    case remove(lockScreenOnly: Bool)

    var name: String {
        switch self {
        case .start: return "start"
        case .resume: return "resume"
        case .lock: return "lock"
        case .stop: return "stop"
        case .remove: return "remove"
        }
    }
}

struct PreparedLifecycleVideo: Sendable {
    let url: URL
    let summary: String?
}

struct LifecycleRequest: Equatable, Sendable {
    let id: UInt64
    let intent: WallpaperLifecycleIntent
}

struct LifecycleResult: Sendable {
    let status: ControlStatus
    let state: WallpaperLifecycleState
    let statusMessage: String
    let successMessage: String?
    let previewURL: URL?
    let clearPendingPreview: Bool
    let refreshPreview: Bool
    /// A problem that did not stop the operation, such as a Lock Screen that
    /// fell back to the screen saver. Shown instead of clearing the alert.
    var warningMessage: String? = nil
}

struct LifecycleViewModelDependencies {
    let controller: @MainActor @Sendable () -> WallpaperControlling?
    let prepareVideo: @MainActor @Sendable (URL) async throws -> PreparedLifecycleVideo
    let prepareCatalogVideo: @MainActor @Sendable (URL) async throws -> PreparedLifecycleVideo
    let prepareLockScreenVideo: @MainActor @Sendable (URL) async throws -> PreparedLifecycleVideo
    let isManagedCacheURL: @MainActor @Sendable (URL) -> Bool
    /// The runtime is still starting at launch. Requests are accepted and
    /// wait for it instead of being dropped.
    var controllerIsStarting: @MainActor @Sendable () -> Bool = { false }
    var awaitController: @MainActor @Sendable () async -> WallpaperControlling? = { nil }
}

struct LifecycleViewModelCallbacks {
    var applyResult: (LifecycleResult) -> Void = { _ in }
    var setStatusMessage: (String?) -> Void = { _ in }
    var setAlertMessage: (String?) -> Void = { _ in }
    var recordBridgeSuccess: () -> Void = {}
    var recordBridgeFailure: (Error, String) -> Void = { _, _ in }
    var showSuccessBanner: (String) -> Void = { _ in }
    var scheduleFallbackRetry: () -> Void = {}
}

private let lifecycleViewModelLogger = Logger(
    subsystem: "com.andrijvergeles.auraflow",
    category: "LifecycleViewModel"
)

/// Owns the serialized wallpaper lifecycle state machine.
///
/// The app view model supplies platform/preparation dependencies and handles
/// app-wide presentation. Queueing, coalescing, cancellation and the actual
/// start/lock/stop/remove decisions live here so lifecycle behavior has one
/// owner and can be tested without constructing the whole app composition.
@MainActor
final class LifecycleViewModel: ObservableObject {
    @Published var isRunning = false
    @Published var isPlaybackActive = false
    @Published var isPlaybackPaused = false
    @Published var isLockScreenOnlyActive = false
    @Published var isLockScreenPreviewActive = false
    @Published var state: WallpaperLifecycleState = .idle
    @Published var isBusy = false

    private var dependencies: LifecycleViewModelDependencies?
    private var callbacks = LifecycleViewModelCallbacks()
    private var lifecycleTask: Task<Void, Never>?
    private var activeLifecycleIntent: WallpaperLifecycleIntent? {
        didSet { if activeLifecycleIntent == nil, oldValue != nil { lastOperationEndedAt = .now } }
    }
    /// When the last Start, Lock, Stop, Resume or Remove finished. Background
    /// health checks leave the runtime alone shortly after one: its helpers
    /// are still being replaced and their status is in flux.
    private(set) var lastOperationEndedAt: ContinuousClock.Instant?
    private var pendingLifecycleRequest: LifecycleRequest?
    private var latestLifecycleOperationID: UInt64 = 0

    var activeIntentName: String? {
        activeLifecycleIntent?.name
    }

    var pendingIntentName: String? {
        pendingLifecycleRequest?.intent.name
    }

    var hasActiveOrPendingLifecycleOperation: Bool {
        activeLifecycleIntent != nil || pendingLifecycleRequest != nil
    }

    func configure(
        dependencies: LifecycleViewModelDependencies,
        callbacks: LifecycleViewModelCallbacks = LifecycleViewModelCallbacks()
    ) {
        self.dependencies = dependencies
        self.callbacks = callbacks
    }

    func start(selectedVideoURL: URL?, hasPendingPreview: Bool, lockScreen: DesktopVideoLockScreen = .preference) {
        guard !isPlaybackRunningForControls || hasPendingPreview else { return }
        guard let selectedVideoURL else {
            callbacks.setAlertMessage("Choose a video before starting.")
            return
        }

        submitLifecycle(
            .start(
                selectedVideoURL,
                resume: isPlaybackPaused && !hasPendingPreview && lockScreen == .preference,
                lockScreen: lockScreen
            )
        )
    }

    private var controllerIsUsable: Bool {
        guard let dependencies else { return false }
        return dependencies.controller() != nil || dependencies.controllerIsStarting()
    }

    func resume() {
        guard controllerIsUsable,
              isPlaybackPaused,
              !hasActiveOrPendingLifecycleOperation
        else {
            return
        }
        submitLifecycle(.resume)
    }

    func applyLockScreenOnly(selectedVideoURL: URL?, replacing: Bool = false,
                             placement: LockScreenVideoPlacement = .alone) {
        guard !isLockScreenOnlyActive || replacing,
              activeLifecycleIntent?.name != "lock",
              pendingLifecycleRequest?.intent.name != "lock"
        else {
            return
        }
        guard let selectedVideoURL else {
            callbacks.setAlertMessage(
                "Choose a video before applying it to the Lock Screen."
            )
            return
        }
        guard controllerIsUsable else {
            callbacks.setAlertMessage("Native wallpaper runtime unavailable.")
            return
        }
        submitLifecycle(.lock(selectedVideoURL, placement: placement))
    }

    func stop(selectedVideoURL: URL?) {
        guard controllerIsUsable else { return }
        guard isPlaybackRunningForControls
                || isLockScreenOnlyActive
                || activeLifecycleIntent?.name == "lock"
                || pendingLifecycleRequest?.intent.name == "lock"
        else {
            return
        }

        let stoppingLockScreenOnly = isLockScreenOnlyActive
            || activeLifecycleIntent?.name == "lock"
            || pendingLifecycleRequest?.intent.name == "lock"
        let staticImage = stoppingLockScreenOnly
            && selectedVideoURL.map {
                WallpaperMediaKind.forURL($0).isStaticImage
            } == true
        submitLifecycle(
            .stop(
                lockScreenOnly: stoppingLockScreenOnly,
                staticImage: staticImage
            )
        )
    }

    func clearWallpaper() {
        guard controllerIsUsable else { return }
        submitLifecycle(.remove(lockScreenOnly: isLockScreenOnlyActive))
    }

    /// Placement waits for the queued operation itself. A previous video
    /// already playing is not evidence that its replacement succeeded.
    func waitForCompletion() async {
        await lifecycleTask?.value
    }

    func cancel() {
        latestLifecycleOperationID &+= 1
        pendingLifecycleRequest = nil
        activeLifecycleIntent = nil
        lifecycleTask?.cancel()
        lifecycleTask = nil
        isBusy = false
    }

    deinit {
        lifecycleTask?.cancel()
    }

    private var isPlaybackRunningForControls: Bool {
        isRunning && !isPlaybackPaused
    }

    private func submitLifecycle(_ intent: WallpaperLifecycleIntent) {
        if activeLifecycleIntent == intent,
           pendingLifecycleRequest == nil {
            return
        }
        if pendingLifecycleRequest?.intent == intent {
            return
        }

        latestLifecycleOperationID &+= 1
        let request = LifecycleRequest(
            id: latestLifecycleOperationID,
            intent: intent
        )
        pendingLifecycleRequest = request
        // Publish the busy state synchronously with queueing. The lifecycle
        // task starts on the next actor turn, which otherwise leaves a brief
        // window where SwiftUI can still render Lock as enabled after Start
        // was pressed.
        isBusy = true
        lifecycleViewModelLogger.notice(
            "Queued operation=\(request.id, privacy: .public) intent=\(intent.name, privacy: .public)"
        )
        if intent.name == "remove", activeLifecycleIntent != nil {
            // Remove is destructive cleanup and must not wait for a stale
            // Start/Lock preparation (for example, a media conversion) to
            // finish. The active operation checks cancellation before every
            // commit; its defer below immediately drains this request.
            lifecycleTask?.cancel()
        }
        switch intent {
        case .remove:
            state = .removing
            callbacks.setStatusMessage("Removing wallpaper…")
        case .stop:
            callbacks.setStatusMessage("Pausing wallpaper…")
        case .resume:
            callbacks.setStatusMessage("Resuming wallpaper…")
        case .start:
            state = .preparing
            callbacks.setStatusMessage("Starting wallpaper…")
        case .lock:
            state = .preparing
            callbacks.setStatusMessage("Preparing Lock Screen wallpaper…")
        }
        callbacks.setAlertMessage(nil)

        guard lifecycleTask == nil else { return }
        lifecycleTask = Task { [weak self] in
            await self?.drainLifecycleQueue()
        }
    }

    private func drainLifecycleQueue() async {
        isBusy = true
        defer {
            activeLifecycleIntent = nil
            lifecycleTask = nil
            isBusy = pendingLifecycleRequest != nil
            callbacks.scheduleFallbackRetry()
            if pendingLifecycleRequest != nil {
                lifecycleTask = Task { [weak self] in
                    await self?.drainLifecycleQueue()
                }
            }
        }

        while !Task.isCancelled,
              let request = pendingLifecycleRequest {
            pendingLifecycleRequest = nil
            activeLifecycleIntent = request.intent
            let startedAt = ContinuousClock.now
            lifecycleViewModelLogger.notice(
                "Started operation=\(request.id, privacy: .public) intent=\(request.intent.name, privacy: .public)"
            )
            do {
                let result = try await executeLifecycle(request)
                guard request.id == latestLifecycleOperationID,
                      pendingLifecycleRequest == nil
                else {
                    lifecycleViewModelLogger.notice(
                        "Superseded operation=\(request.id, privacy: .public) intent=\(request.intent.name, privacy: .public)"
                    )
                    activeLifecycleIntent = nil
                    continue
                }
                callbacks.applyResult(result)
                callbacks.recordBridgeSuccess()
                state = result.state
                callbacks.setAlertMessage(result.warningMessage)
                if let successMessage = result.successMessage {
                    callbacks.showSuccessBanner(successMessage)
                }
                let elapsed = startedAt.duration(to: .now)
                lifecycleViewModelLogger.notice(
                    "Completed operation=\(request.id, privacy: .public) intent=\(request.intent.name, privacy: .public) elapsed=\(String(describing: elapsed), privacy: .public)"
                )
            } catch is CancellationError {
                lifecycleViewModelLogger.notice(
                    "Cancelled operation=\(request.id, privacy: .public) intent=\(request.intent.name, privacy: .public)"
                )
            } catch {
                guard request.id == latestLifecycleOperationID,
                      pendingLifecycleRequest == nil
                else {
                    activeLifecycleIntent = nil
                    continue
                }
                state = .failed
                let context: String
                switch request.intent {
                case .start: context = "start"
                case .lock: context = "lock-screen-only"
                case .stop: context = "pause"
                case .resume: context = "resume"
                case .remove: context = "clear-wallpaper"
                }
                callbacks.recordBridgeFailure(error, context)
                callbacks.setAlertMessage(
                    "Failed to \(request.intent.name): \(UserFacingErrorMessage.describe(error))"
                )
                lifecycleViewModelLogger.error(
                    "Failed operation=\(request.id, privacy: .public) intent=\(request.intent.name, privacy: .public) error=\(error.localizedDescription, privacy: .public)"
                )
            }
            activeLifecycleIntent = nil
        }
    }

    private func executeLifecycle(
        _ request: LifecycleRequest
    ) async throws -> LifecycleResult {
        guard let dependencies else {
            throw NativeWallpaperControllerError.unavailable(
                "Native wallpaper runtime unavailable."
            )
        }
        var available = dependencies.controller()
        if available == nil { available = await dependencies.awaitController() }
        guard let controller = available else {
            throw NativeWallpaperControllerError.unavailable(
                "Native wallpaper runtime unavailable."
            )
        }

        switch request.intent {
        case .start(let sourceURL, let resume, let lockScreen):
            if resume {
                return try await executeResume(using: controller)
            }
            let prepared = dependencies.isManagedCacheURL(sourceURL)
                ? try await dependencies.prepareCatalogVideo(sourceURL)
                : try await dependencies.prepareVideo(sourceURL)
            try ensureLifecycleMayCommit(request)
            let status = try await runAsync {
                try await controller.start(
                    videoURL: prepared.url, speed: nil, lockScreen: lockScreen)
            }
            return LifecycleResult(
                status: status,
                state: .ready,
                statusMessage: prepared.summary ?? "Wallpaper started.",
                successMessage: "Wallpaper started.",
                previewURL: prepared.url,
                clearPendingPreview: true,
                refreshPreview: false,
                warningMessage: controller.lockScreenNotice
            )

        case .resume:
            return try await executeResume(using: controller)

        case .lock(let sourceURL, let placement):
            let prepared = try await dependencies.prepareLockScreenVideo(sourceURL)
            try ensureLifecycleMayCommit(request)
            let status = try await runAsync {
                try await controller.installLockScreenVideo(prepared.url, placement: placement)
            }
            return LifecycleResult(
                status: status,
                state: .ready,
                statusMessage: prepared.summary.map {
                    "Lock Screen wallpaper confirmed. \($0)"
                } ?? "Lock Screen wallpaper confirmed by macOS.",
                successMessage: "Wallpaper started on Lock Screen.",
                previewURL: nil,
                clearPendingPreview: false,
                refreshPreview: false,
                warningMessage: controller.lockScreenNotice
            )

        case .stop(let lockScreenOnly, let staticImage):
            try ensureLifecycleMayCommit(request)
            let status = try await runAsync { try controller.stop() }
            return LifecycleResult(
                status: status,
                state: staticImage ? .ready : .paused,
                statusMessage: staticImage
                    ? "Static Lock Screen wallpaper is already still."
                    : lockScreenOnly
                        ? "Lock Screen wallpaper paused."
                        : "Paused on current frame.",
                successMessage: "Wallpaper stopped.",
                previewURL: nil,
                clearPendingPreview: false,
                refreshPreview: true
            )

        case .remove:
            try ensureLifecycleMayCommit(request)
            let status = try await controller.clearWallpaper()
            let removalStatusMessage: String
            let removalSuccessMessage: String?
            switch status.wallpaper_restore_status {
            case .restored:
                removalStatusMessage = "Original wallpaper restored."
                removalSuccessMessage = "Wallpaper removed."
            case .failed:
                removalStatusMessage = "Wallpaper removed, but the original wallpaper could not be restored. AuraFlow will retry on the next launch."
                removalSuccessMessage = nil
            case .notNeeded, .none:
                removalStatusMessage = "Wallpaper removed."
                removalSuccessMessage = "Wallpaper removed."
            }
            return LifecycleResult(
                status: status,
                state: .idle,
                statusMessage: removalStatusMessage,
                successMessage: removalSuccessMessage,
                previewURL: nil,
                clearPendingPreview: false,
                refreshPreview: true
            )
        }
    }

    private func executeResume(
        using controller: WallpaperControlling
    ) async throws -> LifecycleResult {
        // Start owns both surfaces for Desktop playback. Lock Screen-only
        // playback already has its own native/legacy route and must not be
        // migrated through the Desktop Lock Screen setting while resuming.
        if !isLockScreenOnlyActive {
            _ = try await runAsync {
                try await controller.setShowOnLockScreen(true)
            }
        }
        let status = try await runAsync { try controller.resume() }
        return LifecycleResult(
            status: status,
            state: .ready,
            statusMessage: "Wallpaper resumed.",
            successMessage: "Wallpaper resumed.",
            previewURL: nil,
            clearPendingPreview: false,
            refreshPreview: true
        )
    }

    private func ensureLifecycleMayCommit(
        _ request: LifecycleRequest
    ) throws {
        guard request.id == latestLifecycleOperationID,
              pendingLifecycleRequest == nil,
              !Task.isCancelled
        else {
            throw CancellationError()
        }
    }

    private func runAsync<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try work()
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func runAsync<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await work()
    }
}
