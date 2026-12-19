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
                let plays = desktop.kind == .web ? wallpaperEngine.ownsLockScreen
                    : showOnLockScreenEnabled && lockScreenCapabilities.supportsLockScreen
                lock = plays ? desktop : nil
            }
        }
        return WallpaperArrangement(desktop: desktop, lockScreen: lock)
    }

    private func sameVideo(_ lhs: URL, _ rhs: URL) -> Bool {
        preparedVideoSources.source(for: lhs).standardizedFileURL
            == preparedVideoSources.source(for: rhs).standardizedFileURL
    }

    private func matches(_ actual: PlacedWallpaper?, _ wanted: PlacedWallpaper?) -> Bool {
        if case .video(let a) = actual, case .video(let b) = wanted { return sameVideo(a, b) }
        return actual == wanted
    }

    /// The wallpaper in the preview, ready to be placed.
    var previewWallpaper: PlacedWallpaper? {
        switch previewSelectionStore?.kind ?? .video {
        case .video:
            guard let url = selectedVideoURL else { return nil }
            // Reuse an installed playback copy when the preview names its
            // original, including after a restart.
            let current = currentArrangement
            for case .video(let active)? in [current.desktop, current.lockScreen]
                where sameVideo(active, url) {
                return .video(active)
            }
            return .video(url)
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
        return arrangement(placing: preview, on: place)
    }

    private func arrangement(placing preview: PlacedWallpaper, on place: WallpaperPlace) -> WallpaperArrangement {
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

    /// WebKit runs on the Desktop. Its independent Lock Screen still
    /// uses the same placement and recovery path as a local photo.
    private func normalized(_ arrangement: WallpaperArrangement) -> WallpaperArrangement {
        guard case .web(let id) = arrangement.lockScreen, arrangement.desktop != arrangement.lockScreen,
              let frame = wallpaperEngine.lockFrameURL(for: id) else { return arrangement }
        return .init(desktop: arrangement.desktop, lockScreen: .video(frame))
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
        case .video(let url):
            return wallpaperEngine.projectForLockFrame(url)?.title ?? wallpaperDisplayTitle(for: url)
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
            if let project = wallpaperEngine.projectForLockFrame(url) { wallpaperEngine.select(project) }
            else { previewVideo(url) }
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
        let still = preview.kind == .web && place != .desktop ? ". The Lock Screen shows a still frame." : ""
        return .init(enabled: canChangeArrangement && isControllerAvailable, isCurrent: false, help: help + still)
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
        guard placementState(place).enabled, let preview = previewWallpaper else { return }
        arrange { $0.arrangement(placing: preview, on: place) }
    }

    func clear(_ slot: WallpaperSlot) {
        guard canClear(slot) else { return }
        arrange { $0.arrangement(clearing: slot) }
    }

    // MARK: Making an arrangement

    /// Serialize a single two-slot transition. Only an explicit change to
    /// both places may remove both runtimes before starting a replacement.
    private func arrange(_ resolve: @escaping @MainActor (AppViewModel) -> WallpaperArrangement) {
        guard canChangeArrangement else { return }
        alertMessage = nil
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
                if self.isControllerBootstrapInProgress { _ = await self.awaitController() }
                try Task.checkCancellation()
                guard self.controllerBootstrapFailure == nil else { return }
                let current = self.currentArrangement
                let target = resolve(self)
                guard target != current else { return }
                if let reason = self.unsupportedReason(for: target) {
                    throw PlacementError.unsupported(reason)
                }
                placementLogger.notice(
                    "Arrange desktop=\(current.desktop?.kind.rawValue ?? "none", privacy: .public) lock=\(current.lockScreen?.kind.rawValue ?? "none", privacy: .public) -> desktop=\(target.desktop?.kind.rawValue ?? "none", privacy: .public) lock=\(target.lockScreen?.kind.rawValue ?? "none", privacy: .public)"
                )
                try await self.perform(from: current, to: target)
                let actual = self.currentArrangement
                guard self.matches(actual.desktop, target.desktop), self.matches(actual.lockScreen, target.lockScreen) else {
                    throw PlacementError.unsupported(
                        "The playing wallpapers differ from your selection. Check Desktop and Lock Screen, then set the missing wallpaper again.")
                }
                if self.alertMessage == nil { self.showSuccessBanner(self.arrangementMessage(actual)) }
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
        if case .video(let frame) = target.lockScreen, target.lockScreen != lock,
           let project = wallpaperEngine.projectForLockFrame(frame) {
            try await wallpaperEngine.saveLockFrame(for: project.id, to: frame)
            if desktop != target.desktop, lock == .web(project.id) {
                // Commit the independent copy before retiring the Web helper.
                try await changeLockScreen(to: .video(frame), desktop: desktop, current: lock)
                try await perform(from: currentArrangement, to: target)
                return
            }
        }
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
            if let lock, lock.kind != wanted.kind { try await removeEverything() }
            try await startLockScreenOnly(wanted)
            return
        }
        if desktop.kind == .web {
            if wanted == desktop {
                if let lock { try await removeRuntime(of: lock) }
                try await wallpaperEngine.setLockScreen(true)
            } else if lock == desktop {
                try await wallpaperEngine.setLockScreen(false)
                if let wanted {
                    do { try await placeOnLockScreen(wanted, beside: desktop) }
                    catch {
                        if lockScreenOnlyKind == nil { try? await wallpaperEngine.setLockScreen(true) }
                        throw error
                    }
                }
            } else if let wanted {
                try await placeOnLockScreen(wanted, beside: desktop)
            } else if let lock {
                try await removeRuntime(of: lock)
            }
            return
        }
        // Change only the Lock Screen route. Never reload the Desktop,
        // even when the two places are joining or splitting.
        if desktop.kind == .video, lock?.kind != .terminal, wanted?.kind != .terminal {
            if case .video(let url) = wanted {
                try await installVideoOnLockScreen(url, placement: .besideDesktop)
            } else {
                guard let controller = await awaitController() else {
                    throw PlacementError.unsupported("AuraFlow could not reach the wallpaper helper. Reopen AuraFlow and try again.")
                }
                let status = try await controller.clearLockScreenVideo()
                apply(status: status, refreshPreview: false)
            }
            return
        }
        if let wanted, wanted == desktop {
            // The Desktop's wallpaper takes the Lock Screen back.
            if lock == nil {
                try await setLockScreenPlayback(true)
            } else if desktop.kind == .terminal, lock?.kind == .terminal {
                try await terminalStep({ $0.removeLockScreenProgram(onCompletion: $1) })
            } else if desktop.kind == .terminal, lock?.kind == .video {
                // Removing the dedicated video returns the route to the
                // already running Desktop animation.
                lifecycleViewModel.clearWallpaper()
                try await finishVideoChange()
            } else if desktop.kind == .video, lock?.kind == .terminal, let controller {
                terminalRemoveAction?()
                try await waitUntil("the Lock Screen animation to stop") { self.terminalIsActive?() != true }
                let status = try await Task.detached(priority: .userInitiated) {
                    try await controller.reclaimLockScreen()
                }.value
                apply(status: status)
            } else {
                throw PlacementError.unsupported(
                    "AuraFlow could not reach the wallpaper helper. Reopen AuraFlow and try again.")
            }
            return
        }
        if let wanted {
            try await placeOnLockScreen(wanted, beside: desktop)
            return
        }
        // The user's own Lock Screen beside the Desktop wallpaper.
        guard let lock else { return }
        if lock != desktop {
            if desktop.kind == .terminal, lock.kind == .terminal {
                try await setLockScreenPlayback(false)
                try await terminalStep({ $0.removeLockScreenProgram(onCompletion: $1) })
            } else if lock.kind == .terminal {
                terminalRemoveAction?()
                try await waitUntil("the Lock Screen animation to stop") { self.lockScreenOnlyKind == nil }
            } else if lockScreenOnlyKind == .video {
                try await setLockScreenPlayback(false)
                lifecycleViewModel.clearWallpaper()
                try await finishVideoChange()
            }
        }
        try await setLockScreenPlayback(false)
    }

    /// The user's own wallpaper on the Desktop; the Lock Screen keeps `lock`.
    private func clearDesktop(keeping lock: PlacedWallpaper?, current: WallpaperArrangement) async throws {
        guard let lock else { try await removeEverything(); return }
        guard let desktop = current.desktop else { return }
        if desktop.kind != lock.kind {
            // Different helpers. Do not stop or reinstall the surviving one.
            try await removeRuntime(of: desktop)
        } else if desktop.kind == .terminal && desktop == lock {
            try await terminalStep({ $0.movePlaying(toLockScreenOnly: true, onCompletion: $1) })
        } else {
            // One helper served both slots. Move the actual Lock Screen
            // source to its dedicated mode, irrespective of the preview.
            try await startLockScreenOnly(lock)
        }
    }

    /// Starts or replaces the Desktop video while a Terminal animation keeps
    /// the Lock Screen. The animation is never stopped, so a lock at any
    /// moment of the change shows it.
    private func startDesktopVideoBesideLockScreenTerminal(_ url: URL) async throws {
        guard let controller = await awaitController() else {
            throw PlacementError.unsupported("AuraFlow could not reach the wallpaper helper. Reopen AuraFlow and try again.")
        }
        try controller.keepLockScreenWithTerminal()
        try await startDesktopVideo(url, lockScreen: .preference)
    }

    private func finishVideoChange() async throws {
        await lifecycleViewModel.waitForCompletion()
        try Task.checkCancellation()
        if lifecycleState == .failed {
            throw PlacementError.unsupported(alertMessage ?? "The wallpaper helper could not apply the change. Try again.")
        }
    }

    private func startDesktopVideo(_ url: URL, lockScreen: DesktopVideoLockScreen) async throws {
        lifecycleViewModel.start(selectedVideoURL: url, hasPendingPreview: true, lockScreen: lockScreen)
        try await finishVideoChange()
        guard matches(currentArrangement.desktop, .video(url)) else {
            throw PlacementError.unsupported("The Desktop did not switch to the selected video. Choose Set on Desktop again.")
        }
    }

    private func installVideoOnLockScreen(_ url: URL, placement: LockScreenVideoPlacement) async throws {
        lifecycleViewModel.applyLockScreenOnly(selectedVideoURL: url, replacing: true, placement: placement)
        try await finishVideoChange()
        guard matches(currentArrangement.lockScreen, .video(url)) else {
            throw PlacementError.unsupported("The Lock Screen did not switch to the selected video. Choose Set on Lock Screen again.")
        }
        if placement == .alone { try await waitUntilLockScreenVideoShows(.video(url)) }
    }

    /// One wallpaper on the Desktop and the Lock Screen.
    private func playOnBoth(_ wallpaper: PlacedWallpaper, current: WallpaperArrangement) async throws {
        try startable(wallpaper)
        if current.lockScreen == wallpaper {
            // The user selected the Lock Screen wallpaper for the Desktop.
            // Retain its helper when the previous Desktop used another one.
            if let desktop = current.desktop, desktop.kind != wallpaper.kind {
                try await removeRuntime(of: desktop)
            }
            if wallpaper.kind == .terminal, lockScreenOnlyKind == .terminal, desktopWallpaperKind == nil {
                try await terminalStep({ $0.movePlaying(toLockScreenOnly: false, onCompletion: $1) })
            } else {
                try await startOnDesktop(wallpaper, enablingLockScreen: true)
            }
            return
        }
        if case .video(let url) = wallpaper, hasInstalledVideoSessionForControls {
            try await startDesktopVideo(url, lockScreen: .sameVideo)
            return
        }
        if installedWallpaperKind != nil { try await removeEverything() }
        try await startOnDesktop(wallpaper, enablingLockScreen: true)
    }

    /// The Desktop changes. If its helper also served the Lock Screen,
    /// detach the surviving selection before replacing that helper.
    private func placeDesktop(_ wallpaper: PlacedWallpaper, keeping lock: PlacedWallpaper?,
                              current: WallpaperArrangement) async throws {
        try startable(wallpaper)
        if let desktop = current.desktop, desktop.kind != wallpaper.kind || desktop.kind == .web {
            if let lock, desktop.kind == lock.kind {
                try await clearDesktop(keeping: lock, current: current)
            } else {
                try await removeRuntime(of: desktop)
            }
        }
        switch (wallpaper, lock) {
        case (.video(let url), nil):
            try await startDesktopVideo(url, lockScreen: .off)
        case (.video(let url), .video(let kept)):
            try await startDesktopVideo(url, lockScreen: .keep(kept))
        case (.video(let url), .terminal):
            try await startDesktopVideoBesideLockScreenTerminal(url)
        case (.terminal(var next), .terminal(let kept)):
            next.behavior.lockScreenOnly = false
            next.lockScreenProgram = TerminalLockScreenProgram(kept)
            let config = next
            try await terminalStep({ $0.start(config: config, onCompletion: $1) })
        case (_, .web):
            throw PlacementError.unsupported("The Web wallpaper has no saved frame. Open its preview and try again.")
        default:
            if lock == nil, wallpaper.kind == .terminal { try await setLockScreenPlayback(false) }
            try await startOnDesktop(wallpaper, enablingLockScreen: false)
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
            try await waitUntil("Wallpaper Engine to stop") { !self.wallpaperEngine.isBusy }
            if wallpaperEngine.runtimeActive {
                throw PlacementError.unsupported(alertMessage ?? "The Web wallpaper is still running. Try Remove again.")
            }
        case .terminal:
            terminalRemoveAction?()
            try await waitUntil("the Terminal animation to stop") { self.terminalIsActive?() != true }
        case .video:
            lifecycleViewModel.clearWallpaper()
            try await finishVideoChange()
        }
    }

    private func setLockScreenPlayback(_ enabled: Bool) async throws {
        guard showOnLockScreenEnabled != enabled, lockScreenCapabilities.supportsLockScreen else { return }
        try await waitUntil("AuraFlow to finish its current change") { self.canToggleShowOnLockScreen }
        guard canToggleShowOnLockScreen else {
            throw PlacementError.unsupported("The Lock Screen setting can't change right now. Try again in a moment.")
        }
        toggleShowOnLockScreen(enabled)
        try await waitUntil("the Lock Screen setting") { !self.isUpdatingLockScreenPlayback }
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

    private func startOnDesktop(_ wallpaper: PlacedWallpaper, enablingLockScreen: Bool) async throws {
        if enablingLockScreen, wallpaper.kind != .video { try await setLockScreenPlayback(true) }
        switch wallpaper {
        case .video(let url):
            try await startDesktopVideo(url, lockScreen: enablingLockScreen ? .sameVideo : .off)
        case .terminal(var config):
            config.behavior.lockScreenOnly = false
            config.lockScreenProgram = nil
            let next = config
            try await terminalStep({ $0.start(config: next, onCompletion: $1) })
        case .web:
            try startable(wallpaper)
            wallpaperEngine.start(includeLockScreen: enablingLockScreen)
            try await waitUntil("Wallpaper Engine to start") { !self.wallpaperEngine.isBusy }
        }
        guard desktopWallpaperKind == wallpaper.kind else {
            throw PlacementError.unsupported(alertMessage ?? "“\(displayTitle(wallpaper))” did not start.")
        }
    }

    private func startLockScreenOnly(_ wallpaper: PlacedWallpaper) async throws {
        switch wallpaper {
        case .video(let url):
            try await installVideoOnLockScreen(url, placement: .alone)
        case .terminal(var config):
            try await setLockScreenPlayback(true)
            config.behavior.lockScreenOnly = true
            config.lockScreenProgram = nil
            let next = config
            try await terminalStep({ $0.start(config: next, onCompletion: $1) })
        case .web:
            throw PlacementError.unsupported("Wallpaper Engine wallpapers can't play on the Lock Screen alone.")
        }
        guard matches(currentArrangement.lockScreen, wallpaper), currentArrangement.desktop == nil else {
            throw PlacementError.unsupported(alertMessage ?? "“\(displayTitle(wallpaper))” did not start on the Lock Screen.")
        }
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
                try await finishVideoChange()
            }
            try await terminalStep({ $0.startLockScreenProgram(config: config, onCompletion: $1) })
        case (.video, .video(let url)):
            // The video runtime plays a separate Lock Screen video itself.
            if lockScreenOnlyKind == .terminal {
                terminalRemoveAction?()
                try await waitUntil("the Lock Screen animation to stop") { self.terminalIsActive?() != true }
            }
            try await installVideoOnLockScreen(url, placement: .besideDesktop)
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
            try await installVideoOnLockScreen(url, placement: .alone)
        case (_, .terminal(var config)):
            if lockScreenOnlyKind == .video {
                lifecycleViewModel.clearWallpaper()
                try await finishVideoChange()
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
        guard matches(currentArrangement.lockScreen, wallpaper) else {
            throw PlacementError.unsupported(alertMessage ?? "“\(displayTitle(wallpaper))” did not start on the Lock Screen.")
        }
    }
}
