import AuraTerminalWallpaperCore
import Foundation
import OSLog

private let placementLogger = Logger(subsystem: "com.andrijvergeles.auraflow", category: "Placement")

/// A wallpaper as the main panel places it: what plays, not how.
enum PlacedWallpaper: Equatable {
    case video(URL)
    case terminal(TerminalWallpaperConfig)
    case web(String)

    var kind: WallpaperPreviewKind {
        switch self {
        case .video: return .video
        case .terminal: return .terminal
        case .web: return .web
        }
    }

    /// Two placements show the same wallpaper: the same file, program or
    /// project. Settings such as speed do not make another wallpaper.
    static func == (lhs: PlacedWallpaper, rhs: PlacedWallpaper) -> Bool {
        switch (lhs, rhs) {
        case let (.video(a), .video(b)): return a.standardizedFileURL == b.standardizedFileURL
        case let (.terminal(a), .terminal(b)):
            return a.command.executable == b.command.executable && a.command.arguments == b.command.arguments
        case let (.web(a), .web(b)): return a == b
        default: return false
        }
    }
}

/// What plays on each place. nil is the user's own wallpaper there.
struct WallpaperArrangement: Equatable {
    var desktop: PlacedWallpaper?
    var lockScreen: PlacedWallpaper?
}

/// Where a button puts the wallpaper in the preview. The other place keeps
/// what it shows.
enum WallpaperPlace: CaseIterable {
    case both, desktop, lockScreen

    func title(compact: Bool) -> String {
        switch self {
        case .both: return compact ? "Both" : "Set on Both"
        case .desktop: return compact ? "Desktop" : "Set on Desktop"
        case .lockScreen: return compact ? "Lock Screen" : "Set on Lock Screen"
        }
    }

    var systemImage: String {
        switch self {
        case .both: return "rectangle.on.rectangle"
        case .desktop: return "desktopcomputer"
        case .lockScreen: return "lock.display"
        }
    }
}

/// One of the two places in the main panel's status line.
enum WallpaperSlot { case desktop, lockScreen }

struct WallpaperSlotSummary: Equatable {
    var title: String
    /// “Your wallpaper”, “Same as Desktop” and such: nothing of AuraFlow's own plays.
    var isUserWallpaper: Bool
    var phase: NowPlayingPhase
}

struct WallpaperPlacementButtonState: Equatable {
    var enabled: Bool
    /// The preview already plays where this button would put it.
    var isCurrent: Bool
    var help: String
}

extension AppViewModel {
    // MARK: What plays where

    /// The terminal configuration of the animation on the Desktop.
    private var desktopTerminalConfig: TerminalWallpaperConfig? {
        guard var config = terminalScaleModel?.status.config, !config.behavior.lockScreenOnly else { return nil }
        config.lockScreenProgram = nil
        return config
    }

    var currentArrangement: WallpaperArrangement {
        var desktop: PlacedWallpaper?
        switch desktopWallpaperKind {
        case .web: desktop = wallpaperEngine.runningProject.map { .web($0.id) }
        case .terminal: desktop = desktopTerminalConfig.map { .terminal($0) }
        case .video: desktop = (appliedVideoURL ?? activeWallpaperURLForControls).map { .video($0) }
        case nil: desktop = nil
        }
        var lock: PlacedWallpaper?
        switch lockScreenOnlyKind {
        case .terminal:
            if let config = terminalScaleModel?.status.config {
                lock = .terminal(config.lockScreenProgramConfig ?? config)
            }
        case .video:
            lock = (lockScreenOnlyVideoURL ?? activeWallpaperURLForControls).map { .video($0) }
        default:
            if let separate = separateLockScreenVideoURL {
                lock = .video(separate)
            } else if let desktop {
                // A Web wallpaper always leaves its still frame on the Lock Screen.
                let plays = desktop.kind == .web
                    || showOnLockScreenEnabled && lockScreenCapabilities.supportsLockScreen
                lock = plays ? desktop : nil
            }
        }
        return WallpaperArrangement(desktop: desktop, lockScreen: lock)
    }

    /// The wallpaper in the preview, ready to be placed.
    var previewWallpaper: PlacedWallpaper? {
        switch previewSelectionStore?.kind ?? .video {
        case .video:
            return selectedVideoURL.map { .video($0) }
        case .terminal:
            guard terminalScaleModel != nil, terminalCanStart?() == true,
                  let selected = previewSelectionStore?.terminalConfiguration else { return nil }
            // The terminal editor holds the look the user set for it.
            if let draft = terminalScaleModel?.draftConfig, PlacedWallpaper.terminal(draft) == .terminal(selected) {
                return .terminal(draft)
            }
            return .terminal(selected)
        case .web:
            return wallpaperEngine.selectedProject.map { .web($0.id) }
        }
    }

    /// What the arrangement becomes when the preview goes to `place`.
    func arrangement(placingPreviewOn place: WallpaperPlace) -> WallpaperArrangement? {
        guard let preview = previewWallpaper else { return nil }
        let current = currentArrangement
        var target: WallpaperArrangement
        switch place {
        case .both: target = .init(desktop: preview, lockScreen: preview)
        case .desktop: target = .init(desktop: preview, lockScreen: current.lockScreen)
        case .lockScreen: target = .init(desktop: current.desktop, lockScreen: preview)
        }
        return normalized(target)
    }

    /// What the arrangement becomes without AuraFlow's wallpaper on `slot`.
    func arrangement(clearing slot: WallpaperSlot) -> WallpaperArrangement {
        let current = currentArrangement
        switch slot {
        case .desktop: return normalized(.init(desktop: nil, lockScreen: current.lockScreen))
        case .lockScreen: return normalized(.init(desktop: current.desktop, lockScreen: nil))
        }
    }

    /// A Web wallpaper on the Desktop always shows its still frame on the
    /// Lock Screen unless another wallpaper plays there.
    private func normalized(_ arrangement: WallpaperArrangement) -> WallpaperArrangement {
        var result = arrangement
        if let desktop = result.desktop, desktop.kind == .web, result.lockScreen == nil { result.lockScreen = desktop }
        return result
    }

    /// Why an arrangement cannot be made, if it cannot.
    func unsupportedReason(for target: WallpaperArrangement) -> String? {
        if let lock = target.lockScreen, lock != target.desktop {
            if lock.kind == .web {
                return "Wallpaper Engine wallpapers play on the Desktop; the Lock Screen shows their still frame. Use Set on Both."
            }
            if !lockScreenCapabilities.supportsLockScreenOnly {
                return "This Mac can't play a separate wallpaper on the Lock Screen."
            }
        }
        if target.lockScreen != nil, !lockScreenCapabilities.supportsLockScreen {
            return "This Mac can't play wallpapers on the Lock Screen."
        }
        return nil
    }

    private var canChangeArrangement: Bool {
        !isReplacingWallpaper && isIdleForReplacement && !isUpdatingLockScreenPlayback
    }

    // MARK: Status line

    func slotSummary(_ slot: WallpaperSlot) -> WallpaperSlotSummary {
        let current = currentArrangement
        let paused = isPlaybackPausedForControls
        let phase: NowPlayingPhase = paused ? .paused : .playing
        switch slot {
        case .desktop:
            guard let desktop = current.desktop else {
                return .init(title: "Your wallpaper", isUserWallpaper: true, phase: .none)
            }
            return .init(title: displayTitle(desktop), isUserWallpaper: false, phase: phase)
        case .lockScreen:
            guard let lock = current.lockScreen else {
                return .init(title: "Your Lock Screen", isUserWallpaper: true, phase: .none)
            }
            if lock == current.desktop {
                return .init(title: "Same as Desktop", isUserWallpaper: false, phase: phase)
            }
            return .init(title: displayTitle(lock), isUserWallpaper: false, phase: phase)
        }
    }

    func displayTitle(_ wallpaper: PlacedWallpaper) -> String {
        switch wallpaper {
        case .video(let url): return wallpaperDisplayTitle(for: url)
        case .terminal(let config):
            return TerminalPreviewAppearanceModel.title(for: config.command) ?? "Terminal wallpaper"
        case .web(let id):
            if wallpaperEngine.runningProject?.id == id, let title = wallpaperEngine.runningProject?.title { return title }
            if wallpaperEngine.selectedProject?.id == id, let title = wallpaperEngine.selectedProject?.title { return title }
            return "Wallpaper Engine"
        }
    }

    /// Shows a slot's wallpaper in the preview, so it can be paused or placed.
    func previewSlot(_ slot: WallpaperSlot) {
        let current = currentArrangement
        guard let wallpaper = slot == .desktop ? current.desktop : current.lockScreen else { return }
        switch wallpaper {
        case .terminal(let config):
            previewSelectionStore?.selectTerminal(config)
            terminalScaleModel?.loadDraft(config)
        case .video(let url):
            previewVideo(url)
        case .web:
            wallpaperEngine.previewRunningProject()
        }
        alertMessage = nil
    }

    /// The status line shows both places once a wallpaper of AuraFlow's plays.
    var showsPlacementSlots: Bool {
        let current = currentArrangement
        return nowPlaying.phase != .working && (current.desktop != nil || current.lockScreen != nil)
    }

    /// Pause and Resume act on what plays; Wallpaper Engine has no pause.
    var showsPlaybackToggle: Bool {
        guard let installed = installedWallpaperKind, installed != .web else { return false }
        return !isStaticWallpaperForControls || installed == .terminal
    }

    // MARK: Buttons

    func placementState(_ place: WallpaperPlace) -> WallpaperPlacementButtonState {
        guard let preview = previewWallpaper, let target = arrangement(placingPreviewOn: place) else {
            return .init(enabled: false, isCurrent: false, help: "Choose a wallpaper first")
        }
        let name = displayTitle(preview)
        if target == currentArrangement {
            let where_: String
            switch place {
            case .both: where_ = "on the Desktop and the Lock Screen"
            case .desktop: where_ = "on the Desktop"
            case .lockScreen: where_ = "on the Lock Screen"
            }
            return .init(enabled: false, isCurrent: true, help: "“\(name)” already plays \(where_)")
        }
        if let reason = unsupportedReason(for: target) {
            return .init(enabled: false, isCurrent: false, help: reason)
        }
        let help: String
        switch place {
        case .both:
            help = "Play “\(name)” on the Desktop and the Lock Screen"
        case .desktop:
            help = "Play “\(name)” on the Desktop; the Lock Screen keeps "
                + (target.lockScreen.map { $0 == preview ? "it too" : "“\(displayTitle($0))”" } ?? "your own wallpaper")
        case .lockScreen:
            help = "Play “\(name)” on the Lock Screen; the Desktop keeps "
                + (target.desktop.map { $0 == preview ? "it too" : "“\(displayTitle($0))”" } ?? "your own wallpaper")
        }
        return .init(enabled: canChangeArrangement && isControllerAvailable, isCurrent: false, help: help)
    }

    func canClear(_ slot: WallpaperSlot) -> Bool {
        let current = currentArrangement
        guard (slot == .desktop ? current.desktop : current.lockScreen) != nil else { return false }
        let target = arrangement(clearing: slot)
        return target != current && unsupportedReason(for: target) == nil && canChangeArrangement
    }

    func clearHelp(_ slot: WallpaperSlot) -> String {
        slot == .desktop ? "Show your own wallpaper on the Desktop; the Lock Screen keeps what it plays"
            : "Show your own Lock Screen; the Desktop keeps what it plays"
    }

    func place(_ place: WallpaperPlace) {
        guard placementState(place).enabled, let target = arrangement(placingPreviewOn: place) else { return }
        arrange(target)
    }

    func clear(_ slot: WallpaperSlot) {
        guard canClear(slot) else { return }
        arrange(arrangement(clearing: slot))
    }

    // MARK: Making an arrangement

    /// Moves from what plays now to `target` along the shortest way the
    /// runtimes support; otherwise removes everything and starts both places
    /// again. Nothing that stays changes when a shorter way exists.
    func arrange(_ target: WallpaperArrangement) {
        guard canChangeArrangement else { return }
        let current = currentArrangement
        guard target != current else { return }
        placementLogger.notice(
            "Arrange desktop=\(current.desktop?.kind.rawValue ?? "none", privacy: .public) lock=\(current.lockScreen?.kind.rawValue ?? "none", privacy: .public) -> desktop=\(target.desktop?.kind.rawValue ?? "none", privacy: .public) lock=\(target.lockScreen?.kind.rawValue ?? "none", privacy: .public)"
        )
        isReplacingWallpaper = true
        arrangementInProgress = true
        replacementTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.replacementTask = nil
                self.isReplacingWallpaper = false
                self.arrangementInProgress = false
            }
            do {
                try await self.perform(from: current, to: target)
                self.showSuccessBanner(self.arrangementMessage(target))
            } catch is CancellationError {
            } catch {
                if self.alertMessage == nil { self.alertMessage = UserFacingErrorMessage.describe(error) }
            }
        }
    }

    private func arrangementMessage(_ target: WallpaperArrangement) -> String {
        switch (target.desktop, target.lockScreen) {
        case let (desktop?, lock?) where desktop == lock:
            return "“\(displayTitle(desktop))” plays on the Desktop and the Lock Screen."
        case let (desktop?, lock?):
            return "Desktop: “\(displayTitle(desktop))”. Lock Screen: “\(displayTitle(lock))”."
        case let (desktop?, nil):
            return "“\(displayTitle(desktop))” plays on the Desktop; the Lock Screen shows your own wallpaper."
        case let (nil, lock?):
            return "“\(displayTitle(lock))” plays on the Lock Screen; the Desktop shows your own wallpaper."
        case (nil, nil):
            return "Your own wallpapers are back."
        }
    }

    private func perform(from current: WallpaperArrangement, to target: WallpaperArrangement) async throws {
        let desktop = current.desktop, lock = current.lockScreen
        if target.desktop == desktop {
            try await changeLockScreen(to: target.lockScreen, desktop: desktop, current: lock)
            return
        }
        guard let newDesktop = target.desktop else {
            try await clearDesktop(keeping: target.lockScreen, current: current)
            return
        }
        if target.lockScreen == newDesktop {
            try await playOnBoth(newDesktop, current: current)
            return
        }
        try await placeDesktop(newDesktop, keeping: target.lockScreen, current: current)
    }

    /// The Desktop stays; only the Lock Screen changes.
    private func changeLockScreen(to wanted: PlacedWallpaper?, desktop: PlacedWallpaper?,
                                  current lock: PlacedWallpaper?) async throws {
        guard let desktop else {
            // Nothing on the Desktop: a Lock Screen-only wallpaper, or none.
            guard let wanted else { try await removeEverything(); return }
            if let lock, lock.kind == wanted.kind {
                try await startLockScreenOnly(wanted, replacing: true)
            } else {
                if lock != nil { try await removeEverything() }
                try await startLockScreenOnly(wanted, replacing: false)
            }
            return
        }
        if let wanted, wanted == desktop {
            // The Desktop's wallpaper takes the Lock Screen back.
            if lock == nil {
                try await setLockScreenPlayback(true)
            } else if desktop.kind == .terminal, lock?.kind == .terminal {
                try await terminalStep({ $0.removeLockScreenProgram(onCompletion: $1) })
            } else if case .video(let url) = desktop, lock?.kind == .video {
                try await startVideoOnBoth(url)
            } else if desktop.kind == .video, lock?.kind == .terminal, let controller {
                terminalRemoveAction?()
                try await waitUntil("the Lock Screen animation to stop") { self.terminalIsActive?() != true }
                let status = try await Task.detached(priority: .userInitiated) {
                    try await controller.reclaimLockScreen()
                }.value
                apply(status: status)
            } else {
                try await rebuild(desktop: desktop, lockScreen: desktop)
            }
            return
        }
        if let wanted {
            if lock == nil, !showOnLockScreenEnabled { try await setLockScreenPlayback(true) }
            try await placeOnLockScreen(wanted, beside: desktop)
            return
        }
        // The user's own Lock Screen beside the Desktop wallpaper.
        guard let lock else { return }
        if lock != desktop {
            if desktop.kind == .terminal, lock.kind == .terminal {
                try await terminalStep({ $0.removeLockScreenProgram(onCompletion: $1) })
            } else if lock.kind == .terminal {
                terminalRemoveAction?()
                try await waitUntil("the Lock Screen animation to stop") { self.lockScreenOnlyKind == nil }
            } else if lockScreenOnlyKind == .video {
                lifecycleViewModel.clearWallpaper()
                try await waitUntil("the Lock Screen video to stop") { self.lockScreenOnlyKind == nil }
            } else if case .video(let url) = desktop {
                try await startVideoOnBoth(url)
            }
        }
        try await setLockScreenPlayback(false)
    }

    /// The user's own wallpaper on the Desktop; the Lock Screen keeps `lock`.
    private func clearDesktop(keeping lock: PlacedWallpaper?, current: WallpaperArrangement) async throws {
        guard let lock else { try await removeEverything(); return }
        if lock == current.desktop {
            // One wallpaper on both moves to the Lock Screen.
            switch lock {
            case .terminal:
                try await terminalStep({ $0.movePlaying(toLockScreenOnly: true, onCompletion: $1) })
            case .video(let url):
                try await startLockScreenOnly(.video(url), replacing: false)
            case .web:
                throw PlacementError.unsupported("Wallpaper Engine wallpapers can't play on the Lock Screen alone.")
            }
            return
        }
        switch (current.desktop?.kind, lock.kind) {
        case (.terminal?, .terminal):
            try await startLockScreenOnly(lock, replacing: true)
        case (.web?, _):
            wallpaperEngine.remove()
            try await waitUntil("Wallpaper Engine to stop") { !self.wallpaperEngine.runtimeActive }
        case (.terminal?, .video):
            terminalRemoveAction?()
            try await waitUntil("the Desktop animation to stop") { self.terminalIsActive?() != true }
        case (.video?, .video):
            try await startLockScreenOnly(lock, replacing: true)
        case (.video?, .terminal) where lockScreenOnlyKind == .terminal:
            // The animation already plays on its own helper; only the
            // Desktop video stops, and the Lock Screen is never left empty.
            try await removeDesktopVideo()
        default:
            try await removeEverything()
            try await startLockScreenOnly(lock, replacing: false)
        }
    }

    /// Starts or replaces the Desktop video while a Terminal animation keeps
    /// the Lock Screen. The animation is never stopped, so a lock at any
    /// moment of the change shows it.
    private func startDesktopVideoBesideLockScreenTerminal(_ url: URL) async throws {
        guard let controller = await awaitController() else {
            throw PlacementError.unsupported("Native wallpaper runtime unavailable. Quit and reopen AuraFlow, then try again.")
        }
        try controller.keepLockScreenWithTerminal()
        lifecycleViewModel.start(selectedVideoURL: url, hasPendingPreview: true)
        try await waitUntil("the video to start") {
            self.desktopWallpaperKind == .video || self.lifecycleState == .failed
        }
        guard desktopWallpaperKind == .video else {
            throw PlacementError.unsupported(alertMessage ?? "“\(displayTitle(.video(url)))” did not start.")
        }
        // Start installs the shared Desktop and Lock Screen route; the Lock
        // Screen part goes back to the animation's route at once.
        let status = try await Task.detached(priority: .userInitiated) {
            try await controller.releaseLockScreenToTerminal()
        }.value
        apply(status: status)
    }

    private func startDesktopVideo(_ url: URL, keepingLockScreenVideo lockURL: URL) async throws {
        lifecycleViewModel.start(selectedVideoURL: url, hasPendingPreview: true, keepingLockScreenVideo: lockURL)
        try await waitUntil("the video to start") {
            self.desktopWallpaperKind == .video || self.lifecycleState == .failed
        }
        guard desktopWallpaperKind == .video else {
            throw PlacementError.unsupported(alertMessage ?? "“\(displayTitle(.video(url)))” did not start.")
        }
        guard currentArrangement.lockScreen == .video(lockURL) else {
            throw PlacementError.unsupported(alertMessage
                ?? "The Lock Screen video did not stay. Choose it again with Set on Lock Screen.")
        }
    }

    /// Stops the video runtime alone while another runtime keeps the Lock
    /// Screen. A failed removal reports its own cause at once.
    private func removeDesktopVideo() async throws {
        lifecycleViewModel.clearWallpaper()
        try await waitUntil("the Desktop video to stop") {
            !self.hasInstalledWallpaperSessionForControls || self.lifecycleState == .failed
        }
        if hasInstalledWallpaperSessionForControls {
            throw PlacementError.unsupported(alertMessage ?? "The Desktop video did not stop.")
        }
    }

    /// One wallpaper on the Desktop and the Lock Screen.
    private func playOnBoth(_ wallpaper: PlacedWallpaper, current: WallpaperArrangement) async throws {
        if current.desktop == nil, current.lockScreen == wallpaper, canReturnLockScreenWallpaperToDesktop {
            returnLockScreenWallpaperToDesktop()
            try await waitUntil("the wallpaper to reach the Desktop") { self.currentArrangement.desktop == wallpaper }
            return
        }
        if case .video(let url) = wallpaper, hasInstalledVideoSessionForControls, !playsTwoRuntimes {
            // The video runtime replaces its own video in place.
            if !showOnLockScreenEnabled { try await setLockScreenPlayback(true) }
            try await startVideoOnBoth(url)
            return
        }
        try await rebuild(desktop: wallpaper, lockScreen: wallpaper)
    }

    /// A new Desktop wallpaper; the Lock Screen keeps `lock`.
    private func placeDesktop(_ wallpaper: PlacedWallpaper, keeping lock: PlacedWallpaper?,
                              current: WallpaperArrangement) async throws {
        guard let lock else {
            // The user's own Lock Screen beside the new Desktop wallpaper.
            if current.desktop != nil || current.lockScreen != nil { try await removeEverything() }
            try await setLockScreenPlayback(false)
            try await startOnBoth(wallpaper, enablingLockScreen: false)
            return
        }
        // The Lock Screen's wallpaper runs on its own runtime, so the
        // Desktop's can stop and start beside it.
        let lockRunsAlone = current.lockScreen == lock && lock != current.desktop
            && lockScreenOnlyKind != nil && lock.kind != current.desktop?.kind
        switch (wallpaper, lock) {
        case let (.terminal(config), .terminal(lockConfig)):
            // One helper plays both animations.
            if let desktop = current.desktop, desktop.kind != .terminal { try await removeRuntime(of: desktop) }
            var next = config
            next.behavior.lockScreenOnly = false
            next.lockScreenProgram = TerminalLockScreenProgram(lockConfig)
            try await terminalStep({ $0.start(config: next, onCompletion: $1) })
        case (.web, _) where lockRunsAlone || current.desktop == nil && current.lockScreen == lock:
            // Wallpaper Engine takes the Desktop beside a Lock Screen-only wallpaper.
            if let desktop = current.desktop { try await removeRuntime(of: desktop) }
            try await startOnBoth(wallpaper, enablingLockScreen: false)
        case (.video(let url), .terminal) where lockScreenOnlyKind == .terminal
            && (lockRunsAlone || current.desktop == nil && current.lockScreen == lock):
            // The Lock Screen animation keeps playing on its own helper the
            // whole time; only the Desktop changes.
            if let desktop = current.desktop, desktop.kind != .video { try await removeRuntime(of: desktop) }
            try await startDesktopVideoBesideLockScreenTerminal(url)
        case (.video(let url), .video(let lockURL)) where current.lockScreen == lock
            && (lockScreenOnlyKind == .video || separateLockScreenVideoURL != nil || current.desktop == lock):
            // The video runtime starts the Desktop's new video with the Lock
            // Screen's own one already in place, so a lock at any moment of
            // the change never shows the new Desktop video there.
            if let desktop = current.desktop, desktop.kind != .video { try await removeRuntime(of: desktop) }
            try await startDesktopVideo(url, keepingLockScreenVideo: lockURL)
        case (.terminal, .video) where lockScreenOnlyKind == .video
            && (lockRunsAlone || current.desktop == nil && current.lockScreen == lock):
            // A Desktop animation keeps the route of a Lock Screen-only video.
            if let desktop = current.desktop { try await removeRuntime(of: desktop) }
            try await startOnBoth(wallpaper, enablingLockScreen: false)
        default:
            if current.desktop != nil, current.lockScreen == lock, wallpaper.kind != lock.kind, lock.kind != .web {
                // Another kind on the Desktop: the Lock Screen's wallpaper
                // first plays there alone on its own runtime, then the
                // Desktop changes beside it. Removing everything and
                // starting the new wallpaper on both places first showed it
                // on the Lock Screen, and a failure there lost both.
                try await clearDesktop(keeping: lock, current: current)
                try await placeDesktop(wallpaper, keeping: lock, current: currentArrangement)
                return
            }
            try await rebuild(desktop: wallpaper, lockScreen: lock)
        }
    }

    /// Removes everything, then starts the Desktop wallpaper and the Lock
    /// Screen's own one beside it.
    private func rebuild(desktop: PlacedWallpaper, lockScreen: PlacedWallpaper?) async throws {
        try startable(desktop)
        if let lockScreen { try startable(lockScreen) }
        if installedWallpaperKind != nil { try await removeEverything() }
        if lockScreen == nil { try await setLockScreenPlayback(false) }
        try await startOnBoth(desktop, enablingLockScreen: lockScreen != nil)
        if let lockScreen, lockScreen != desktop {
            try await placeOnLockScreen(lockScreen, beside: desktop)
        }
    }

    // MARK: Steps

    enum PlacementError: LocalizedError {
        case unsupported(String)
        case timedOut(String)

        var errorDescription: String? {
            switch self {
            case .unsupported(let message): return message
            case .timedOut(let what):
                return "AuraFlow stopped waiting for \(what). Check what plays now in the main window, then try again."
            }
        }
    }

    /// Only the wallpaper in the preview or one that plays now can be started again.
    private func startable(_ wallpaper: PlacedWallpaper) throws {
        if case .web(let id) = wallpaper, wallpaperEngine.selectedProject?.id != id {
            throw PlacementError.unsupported(
                "Select the Wallpaper Engine wallpaper again in the preview, then choose where it plays.")
        }
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 45,
                           _ condition: @MainActor () -> Bool) async throws {
        await Task.yield()
        let deadline = Date().addingTimeInterval(timeout)
        while !(condition() && isIdleForReplacement && !isUpdatingLockScreenPlayback) {
            try Task.checkCancellation()
            guard Date() < deadline else { throw PlacementError.timedOut(what) }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private func removeEverything() async throws {
        let removesVideo = hasInstalledWallpaperSessionForControls
        clearWallpaper()
        // A failed video removal reports its own cause; waiting would only
        // end in a timeout that hides it.
        try await waitUntil("the playing wallpaper to stop") {
            self.installedWallpaperKind == nil || removesVideo && self.lifecycleState == .failed
        }
        if installedWallpaperKind != nil {
            throw PlacementError.unsupported(alertMessage ?? "The playing wallpaper did not stop.")
        }
    }

    /// Stops the runtime of one place's wallpaper while the other place's
    /// runtime keeps playing.
    private func removeRuntime(of wallpaper: PlacedWallpaper) async throws {
        switch wallpaper.kind {
        case .web:
            wallpaperEngine.remove()
            try await waitUntil("Wallpaper Engine to stop") { !self.wallpaperEngine.runtimeActive }
        case .terminal:
            terminalRemoveAction?()
            try await waitUntil("the Terminal animation to stop") { self.terminalIsActive?() != true }
        case .video:
            lifecycleViewModel.clearWallpaper()
            try await waitUntil("the video to stop") { !self.hasInstalledWallpaperSessionForControls }
        }
    }

    private func setLockScreenPlayback(_ enabled: Bool) async throws {
        guard showOnLockScreenEnabled != enabled, lockScreenCapabilities.supportsLockScreen else { return }
        try await waitUntil("AuraFlow to finish its current change") { self.canToggleShowOnLockScreen }
        guard canToggleShowOnLockScreen else {
            throw PlacementError.unsupported("The Lock Screen setting can't change right now. Try again in a moment.")
        }
        toggleShowOnLockScreen(enabled)
        try await waitUntil("the Lock Screen setting") { self.showOnLockScreenEnabled == enabled }
        if showOnLockScreenEnabled != enabled {
            throw PlacementError.unsupported(alertMessage ?? "The Lock Screen setting did not change.")
        }
    }

    /// Runs one Terminal operation and waits for its result.
    private func terminalStep(
        _ operation: (TerminalWallpaperViewModel, @escaping (Bool) -> Void) -> Void
    ) async throws {
        guard let terminal = terminalScaleModel else {
            throw PlacementError.unsupported("Terminal Wallpaper is unavailable.")
        }
        // A busy Terminal model ignores a new operation without answering.
        try await waitUntil("Terminal Wallpaper to finish its current change") { !terminal.isBusy }
        let succeeded = await withCheckedContinuation { continuation in
            operation(terminal) { continuation.resume(returning: $0) }
        }
        guard succeeded else {
            throw PlacementError.unsupported(terminal.errorMessage ?? "Terminal Wallpaper could not change.")
        }
        try await waitUntil("Terminal Wallpaper") { true }
    }

    private func startVideoOnBoth(_ url: URL) async throws {
        lifecycleViewModel.start(selectedVideoURL: url, hasPendingPreview: true)
        try await waitUntil("the video to start") {
            self.desktopWallpaperKind == .video && self.separateLockScreenVideoURL == nil
                && self.lockScreenOnlyKind == nil
        }
        if desktopWallpaperKind != .video { throw PlacementError.unsupported(alertMessage ?? "The video did not start.") }
    }

    private func startOnBoth(_ wallpaper: PlacedWallpaper, enablingLockScreen: Bool) async throws {
        if enablingLockScreen { try await setLockScreenPlayback(true) }
        switch wallpaper {
        case .video(let url):
            lifecycleViewModel.start(selectedVideoURL: url, hasPendingPreview: true)
            try await waitUntil("the video to start") { self.desktopWallpaperKind == .video }
        case .terminal(var config):
            config.behavior.lockScreenOnly = false
            let next = config
            try await terminalStep({ $0.start(config: next, onCompletion: $1) })
        case .web:
            try startable(wallpaper)
            wallpaperEngine.start()
            try await waitUntil("Wallpaper Engine to start") { self.wallpaperEngine.runtimeActive }
        }
        guard desktopWallpaperKind == wallpaper.kind else {
            throw PlacementError.unsupported(alertMessage ?? "“\(displayTitle(wallpaper))” did not start.")
        }
    }

    private func startLockScreenOnly(_ wallpaper: PlacedWallpaper, replacing: Bool) async throws {
        try await setLockScreenPlayback(true)
        switch wallpaper {
        case .video(let url):
            lifecycleViewModel.applyLockScreenOnly(selectedVideoURL: url, replacing: replacing)
            try await waitUntil("the Lock Screen video") {
                self.lockScreenOnlyKind == .video && self.currentArrangement.lockScreen == wallpaper
            }
        case .terminal(var config):
            config.behavior.lockScreenOnly = true
            config.lockScreenProgram = nil
            let next = config
            try await terminalStep({ $0.start(config: next, onCompletion: $1) })
        case .web:
            throw PlacementError.unsupported("Wallpaper Engine wallpapers can't play on the Lock Screen alone.")
        }
        guard currentArrangement.lockScreen == wallpaper, currentArrangement.desktop == nil else {
            throw PlacementError.unsupported(alertMessage ?? "“\(displayTitle(wallpaper))” did not start on the Lock Screen.")
        }
        try await waitUntilLockScreenVideoShows(wallpaper)
    }

    /// A video on the Lock Screen alone plays from its own helper, which
    /// prepares the lock a few seconds after the route is installed. Until
    /// then a lock shows the user's own wallpaper, as if the Lock Screen's
    /// wallpaper were gone, so the change is not done before it is ready.
    private func waitUntilLockScreenVideoShows(_ wallpaper: PlacedWallpaper) async throws {
        guard case .video = wallpaper, lockScreenOnlyKind == .video, let controller else { return }
        let timeout = lockScreenOnlyReadyTimeout
        let reason = await Task.detached(priority: .userInitiated) {
            await controller.lockScreenOnlyReadiness(timeout: timeout)
        }.value
        try Task.checkCancellation()
        if let reason {
            placementLogger.error("Lock Screen video not ready: \(reason, privacy: .public)")
            throw PlacementError.unsupported(
                "“\(displayTitle(wallpaper))” is set on the Lock Screen, but it can't show there yet: \(reason). "
                    + "Wait a few seconds before locking the Mac. If the Lock Screen still shows your own wallpaper, "
                    + "choose Set on Lock Screen again.")
        }
    }

    /// Plays `wallpaper` on the Lock Screen while `desktop` keeps the Desktop.
    private func placeOnLockScreen(_ wallpaper: PlacedWallpaper, beside desktop: PlacedWallpaper) async throws {
        let lock = currentArrangement.lockScreen
        switch (desktop.kind, wallpaper) {
        case (.terminal, .terminal(let config)):
            // The same helper plays a second animation; a Lock Screen video leaves first.
            if lockScreenOnlyKind == .video {
                lifecycleViewModel.clearWallpaper()
                try await waitUntil("the Lock Screen video to stop") { self.lockScreenOnlyKind != .video }
            }
            try await terminalStep({ $0.startLockScreenProgram(config: config, onCompletion: $1) })
        case (.video, .video(let url)):
            // The video runtime plays a separate Lock Screen video itself.
            if lockScreenOnlyKind == .terminal {
                terminalRemoveAction?()
                try await waitUntil("the Lock Screen animation to stop") { self.terminalIsActive?() != true }
            }
            lifecycleViewModel.applyLockScreenOnly(selectedVideoURL: url, replacing: true)
            try await waitUntil("the Lock Screen video") { self.separateLockScreenVideoURL != nil }
        case (_, .video(let url)):
            if lock != nil, lock != desktop, lockScreenOnlyKind == .terminal {
                if desktop.kind == .terminal {
                    // Only the second animation leaves; the Desktop one keeps playing.
                    try await terminalStep({ $0.removeLockScreenProgram(onCompletion: $1) })
                } else {
                    terminalRemoveAction?()
                    try await waitUntil("the Lock Screen animation to stop") { self.lockScreenOnlyKind == nil }
                }
            }
            lifecycleViewModel.applyLockScreenOnly(selectedVideoURL: url, replacing: true)
            try await waitUntil("the Lock Screen video") { self.lockScreenOnlyKind == .video }
        case (_, .terminal(var config)):
            if lockScreenOnlyKind == .video {
                lifecycleViewModel.clearWallpaper()
                try await waitUntil("the Lock Screen video to stop") { self.lockScreenOnlyKind == nil }
            }
            if desktop.kind == .video, let controller {
                let status = try await Task.detached(priority: .userInitiated) {
                    try await controller.releaseLockScreenToTerminal()
                }.value
                apply(status: status)
            }
            config.behavior.lockScreenOnly = true
            config.lockScreenProgram = nil
            let next = config
            do {
                try await terminalStep({ $0.start(config: next, onCompletion: $1) })
            } catch {
                if desktop.kind == .video { reclaimLockScreenForDesktopVideo() }
                throw error
            }
        case (_, .web):
            throw PlacementError.unsupported(
                "Wallpaper Engine wallpapers play on the Desktop; the Lock Screen shows their still frame. Use Set on Both.")
        }
        if !showOnLockScreenEnabled { showOnLockScreenEnabled = true }
        guard currentArrangement.lockScreen == wallpaper else {
            throw PlacementError.unsupported(alertMessage ?? "“\(displayTitle(wallpaper))” did not start on the Lock Screen.")
        }
    }
}
