import AppKit
import AuraTerminalWallpaperCore
import Combine
import SwiftUI

@MainActor
final class AuraFlowApplication {
    static let shared = AuraFlowApplication()

    let previewSelectionStore: WallpaperPreviewSelectionStore
    let terminalWallpaperViewModel: TerminalWallpaperViewModel
    let terminalPreviewModel: TerminalWallpaperPreviewModel
    let viewModel: AppViewModel
    private var mainWindow: NSWindow?
    private var previewVisibilityMonitor: WallpaperPreviewVisibilityMonitor?
    private var statusMenu: AuraFlowStatusMenu?

    private init() {
        let previewStore = WallpaperPreviewSelectionStore()
        let runtimeStore = TerminalWallpaperRuntimeStore()
        if !previewStore.hasSavedSelection,
           let status = try? NativeTerminalWallpaperController().status(),
           status.running {
            previewStore.selectTerminal(status.config)
        }
        previewSelectionStore = previewStore
        let previewModel = TerminalWallpaperPreviewModel(
            selectionStore: previewStore,
            runtimeStore: runtimeStore
        )
        terminalPreviewModel = previewModel
        terminalWallpaperViewModel = TerminalWallpaperViewModel(
            previewSelectionStore: previewStore,
            libraryStore: TerminalAnimationLibraryStore(url: TerminalAnimationLibraryStore.defaultURL),
            programSearchProvider: SystemTerminalProgramSearchProvider(),
            previewReady: { [weak previewModel] configuration, operationID in
                guard let previewModel else { throw CancellationError() }
                try await previewModel.waitUntilReady(configuration: configuration, operationID: operationID)
            }
        )
        viewModel = AppViewModel(previewSelectionStore: previewStore)
        viewModel.connectTerminalScaleControls(terminalWallpaperViewModel)
        viewModel.terminalStartAction = { [weak terminalWallpaperViewModel] in terminalWallpaperViewModel?.start() }
        viewModel.terminalRemoveAction = { [weak terminalWallpaperViewModel] in terminalWallpaperViewModel?.stop() }
        viewModel.terminalCanStart = { [weak terminalWallpaperViewModel] in terminalWallpaperViewModel?.canStart == true }
        viewModel.terminalIsActive = { [weak terminalWallpaperViewModel] in terminalWallpaperViewModel?.status.running == true }
        previewVisibilityMonitor = WallpaperPreviewVisibilityMonitor { [weak viewModel, weak previewModel] visible in
            viewModel?.setPreviewWindowVisible(visible)
            previewModel?.previewVisibilityDidChange()
        }
    }

    func showMainWindow() {
        let window = mainWindow ?? makeMainWindow()
        mainWindow = window

        removeDuplicateMainWindows(keeping: window)
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        if window.isMiniaturized {
            window.deminiaturize(nil)
        }

        if !window.isVisible {
            ensureWindowIsVisibleOnScreen(window)
            window.orderFrontRegardless()
        }

        ensureWindowIsVisibleOnScreen(window)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func installStatusMenu() {
        guard statusMenu == nil else { return }
        let menu = AuraFlowStatusMenu(
            state: { [unowned self] in statusMenuState() },
            perform: { [weak self] in self?.performStatusMenuAction($0) },
            willOpen: { [weak terminalWallpaperViewModel] in terminalWallpaperViewModel?.refresh() },
            changes: Publishers.Merge3(
                viewModel.objectWillChange.map { _ in () },
                terminalWallpaperViewModel.objectWillChange.map { _ in () },
                previewSelectionStore.objectWillChange.map { _ in () }
            ).eraseToAnyPublisher()
        )
        menu.install()
        statusMenu = menu
    }

    func statusMenuState() -> AuraFlowStatusMenuState {
        Self.statusMenuState(viewModel: viewModel, terminal: terminalWallpaperViewModel)
    }

    static func statusMenuState(viewModel: AppViewModel, terminal: TerminalWallpaperViewModel) -> AuraFlowStatusMenuState {
        let removeTarget = WallpaperMenuActionPolicy.removeTarget(
            terminalRuntimeActive: terminal.status.running,
            videoRuntimeActive: viewModel.hasInstalledWallpaperSessionForControls,
            webRuntimeActive: viewModel.wallpaperEngine.runtimeActive
        )
        let removeDisabled = removeTarget == .none
            || viewModel.wallpaperEngine.isBusy
            || (removeTarget == .video && (!viewModel.canClearWallpaper || viewModel.isBusy || viewModel.isLifecycleBusy))
            || (removeTarget == .terminal && terminal.isBusy)
        let nowPlaying = viewModel.nowPlaying
        let primary = viewModel.mainPrimaryAction
        let startsSomething = primary == .setWallpaper || primary == .apply
        return AuraFlowStatusMenuState(
            nowPlayingTitle: nowPlaying.title,
            nowPlayingDetail: nowPlaying.detail,
            primaryTitle: primary.title,
            canPerformPrimary: viewModel.canPerformMainPrimaryAction && !(startsSomething && terminal.isBusy),
            destinationTitle: viewModel.mainSecondaryDestination == .lockScreenOnly
                ? "Lock Screen Only" : "Desktop + Lock Screen",
            canChangeDestination: viewModel.canPerformMainSecondaryAction && !terminal.isBusy,
            currentPlaybackTitle: viewModel.currentPlaybackAction.map {
                $0 == .pause ? "Pause Current Wallpaper" : "Resume Current Wallpaper"
            },
            canToggleCurrentPlayback: viewModel.canToggleCurrentPlayback,
            showsReturnToDesktop: viewModel.showsReturnToDesktop,
            canReturnToDesktop: viewModel.canReturnLockScreenWallpaperToDesktop && !terminal.isBusy,
            canKeepCurrent: viewModel.canKeepCurrentWallpaper,
            canChooseWallpaper: viewModel.canClearWallpaper,
            canOpenSettings: !viewModel.isBusy,
            canOpenPerformance: viewModel.canOpenMonitoring,
            canRemove: !removeDisabled
        )
    }

    private func performStatusMenuAction(_ action: AuraFlowStatusMenuAction) {
        let viewModel = viewModel
        // Wallpaper commands run once the menu has closed; window commands
        // first bring the window up.
        func afterMenuCloses(_ work: @escaping @MainActor () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { MainActor.assumeIsolated { work() } }
        }
        func inWindow(_ work: @escaping @MainActor () -> Void) {
            showMainWindow()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { MainActor.assumeIsolated { work() } }
        }
        switch action {
        case .openWindow: showMainWindow()
        case .primary: afterMenuCloses { viewModel.performMainPrimaryAction() }
        case .destination: afterMenuCloses { viewModel.performMainSecondaryAction() }
        case .returnToDesktop: afterMenuCloses { viewModel.returnLockScreenWallpaperToDesktop() }
        case .currentPlayback: afterMenuCloses { viewModel.toggleCurrentPlayback() }
        case .keepCurrent: afterMenuCloses { viewModel.keepCurrentWallpaper() }
        case .chooseVideo: inWindow { viewModel.chooseVideoFromMenuBar() }
        case .catalog: inWindow { viewModel.openCatalogFromMenuBar() }
        case .downloaded: inWindow { viewModel.openDownloadedWallpapers() }
        case .settings: inWindow { viewModel.openSettings() }
        case .performance: inWindow { viewModel.openMonitoring() }
        // Remove asks in the window first, as it does from the More button.
        case .remove: inWindow { viewModel.requestRemoveWallpaper() }
        case .terminal:
            inWindow { viewModel.openTerminalWallpaper() }
            NSApp.activate(ignoringOtherApps: true)
        case .quit: NSApp.terminate(nil)
        }
    }

    private func makeMainWindow() -> NSWindow {
        let size = preferredWindowSize()
        let visibleFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = CGPoint(
            x: visibleFrame.midX - (size.width * 0.5),
            y: visibleFrame.midY - (size.height * 0.5)
        )
        let window = NSWindow(
            contentRect: NSRect(origin: origin, size: size).integral,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "AuraFlow"
        window.contentViewController = NSHostingController(rootView: ContentView(
            viewModel: self.viewModel,
            terminalWallpaperViewModel: terminalWallpaperViewModel,
            terminalPreviewModel: terminalPreviewModel,
            previewSelectionStore: previewSelectionStore
        ))
        configureWindowForClientDecorations(window)
        return window
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSWindow.allowsAutomaticWindowTabbing = false
        AuraFlowApplication.shared.installStatusMenu()
        scheduleMainWindowReveal()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard !hasVisibleAuraFlowMainWindow() else { return }
        scheduleMainWindowReveal()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        scheduleMainWindowReveal()
        return false
    }

    private func scheduleMainWindowReveal(attempt: Int = 0) {
        let revealDelay = attempt == 0 ? 0.05 : 0.15
        DispatchQueue.main.asyncAfter(deadline: .now() + revealDelay) {
            if bringMainWindowToFront() {
                return
            }
            AuraFlowApplication.shared.showMainWindow()
            guard attempt < 20 else {
                return
            }
            self.scheduleMainWindowReveal(attempt: attempt + 1)
        }
    }
}

/// AppKit runs AuraFlow: its window and its menu bar item are AppKit objects.
/// A SwiftUI App needs at least one scene, and each kind brought something of
/// its own: MenuBarExtra a menu bar item that redrew itself in a loop, Settings
/// an empty window that macOS could open and then restore at every launch.
@main
enum WallpaperControlApp {
    static func main() {
        let verifyResources = CommandLine.arguments.contains("--verify-resources")
        do {
            let bundle = try AppResources.validate()
            if verifyResources {
                // Exit before constructing controllers: archive checks must not
                // change wallpaper, login registration, or user preferences.
                #if arch(x86_64)
                let architecture = "x86_64"
                #else
                let architecture = "arm64"
                #endif
                let report = [
                    "architecture": architecture,
                    "resourceBundlePath": bundle.bundleURL.path,
                ]
                let data = try JSONEncoder().encode(report)
                print(String(decoding: data, as: UTF8.self))
                exit(EXIT_SUCCESS)
            }
        } catch {
            if verifyResources {
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            } else {
                MainActor.assumeIsolated {
                    _ = NSApplication.shared
                    let alert = NSAlert()
                    alert.messageText = "AuraFlow could not open"
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                }
            }
            exit(EXIT_FAILURE)
        }
        MainActor.assumeIsolated {
            let application = NSApplication.shared
            let delegate = AppDelegate()
            application.delegate = delegate
            AuraFlowMainMenu().install(in: application)
            withExtendedLifetime(delegate) { application.run() }
        }
    }
}
