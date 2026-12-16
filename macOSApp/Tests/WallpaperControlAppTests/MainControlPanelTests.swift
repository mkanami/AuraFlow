import AppKit
import SwiftUI
import Testing
@testable import WallpaperControlApp

@Suite(.serialized)
@MainActor
struct MainControlPanelTests {
    @Test func repeatedMovementAndLiveResizeHaveOneInteractionLifetime() async throws {
        let activity = WindowInteractionActivity()
        var starts = 0
        var ends = 0
        activity.onStart = { _ in starts += 1 }
        activity.onEnd = { ends += 1 }
        activity.begin()
        for _ in 0..<500 {
            activity.begin()
            activity.moved()
        }
        #expect(starts == 1 && ends == 0)
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(!activity.isActive && ends == 1)
        activity.begin(resizing: true)
        activity.moved()
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(activity.isActive && starts == 2 && ends == 1)
        activity.end()
        activity.end()
        #expect(!activity.isActive && ends == 2)
    }

    @Test func interactionTimerDoesNotRetainClosedWindowActivity() async throws {
        var activity: WindowInteractionActivity? = WindowInteractionActivity()
        let released = WeakReference(activity)
        var ends = 0
        activity?.onEnd = { ends += 1 }
        activity?.begin()
        activity?.moved()
        activity = nil
        #expect(released.object == nil)
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(ends == 0)
    }

    @Test(arguments: [676.0, 899, 900, 901, 1036, 1396])
    func rowFramesStayInsideAvailableWidth(width: Double) {
        let compact = MainControlRowLayout.usesCompactTitles(contentWidth: width)
        #expect(compact == (width < 900))

        let actions = MainControlRowLayout(row: .actions).frames(width: width, idealWidths: [118, 104, 32, 92])
        #expect(actions.count == 4)
        #expect(actions.allSatisfy { $0.minX >= 0 && $0.maxX <= width + 0.01 && $0.height == 22 })
        for pair in zip(actions, actions.dropFirst()) { #expect(pair.0.maxX + 8 <= pair.1.minX + 0.01) }
        // The main action and the destination share one width on the left;
        // More and Settings sit on the right edge.
        #expect(actions[0].minX == 0 && actions[0].width == actions[1].width && actions[0].width >= 140)
        #expect(actions[2].size == CGSize(width: 32, height: 22))
        #expect(actions[3].maxX == width && actions[3].width >= 96)

        let sources = MainControlRowLayout(row: .sources, showsLabel: !compact).frames(width: width, idealWidths: [])
        #expect(sources.count == 5)
        #expect(sources[0].width == (compact ? 0 : MainControlRowLayout.sourceLabelWidth))
        let buttons = Array(sources.dropFirst())
        #expect(buttons.allSatisfy { abs($0.width - buttons[0].width) < 0.01 && $0.height == 22 })
        #expect(abs(buttons[3].maxX - width) < 0.01)
        for pair in zip(buttons, buttons.dropFirst()) { #expect(abs(pair.0.maxX + 8 - pair.1.minX) < 0.01) }
    }

    @Test
    func measuredActionTitleWidthIsRespectedInsteadOfShrinkingText() {
        let frames = MainControlRowLayout(row: .actions).frames(width: 676, idealWidths: [150, 176, 32, 110])
        #expect(frames[0].width == 176 && frames[1].width == 176)
        #expect(frames[3].width == 110 && frames[3].maxX == 676)
        #expect(frames[1].maxX + 8 <= frames[2].minX)
    }

    @Test(arguments: [676.0, 900, 1396])
    func previewExtrasSitAfterTheDestinationWithoutCoveringMoreOrSettings(width: Double) {
        // Pause Current (icon) and Keep Current, while another wallpaper is in the preview.
        let frames = MainControlRowLayout(row: .actions).frames(width: width, idealWidths: [118, 104, 20, 120, 32, 92])
        #expect(frames.count == 6)
        #expect(frames.allSatisfy { $0.minX >= 0 && $0.maxX <= width + 0.01 })
        for pair in zip(frames, frames.dropFirst()) { #expect(pair.0.maxX + 8 <= pair.1.minX + 0.01) }
        #expect(frames[2].width == 32 && frames[3].width == 120)
        #expect(frames[4].width == 32 && frames[5].maxX == width)
    }

    @Test(arguments: [22.0, 23, 24])
    func hostedGlassButtonsStayInTwoRowsAndMatchLayoutDuringResize(height: Double) async throws {
        let state = PanelState()
        let hosting = NSHostingView(rootView: RowsFixture(state: state, height: height))
        let window = makeWindow(hosting)
        defer { window.orderOut(nil); window.close() }

        for width in [676.0, 899, 900, 901, 1036, 1396, 676] {
            window.setContentSize(NSSize(width: width, height: height * 2 + 8))
            try await settle(hosting)
            #expect(state.frames.count == 8)
            for (row, ids) in [(0, 0..<4), (1, 1..<5)] {
                let frames = try ids.map { try #require(state.frames["\(row)-\($0)"]) }
                #expect(frames.allSatisfy { $0.minX >= -0.1 && $0.maxX <= width + 0.1 })
                #expect(frames.allSatisfy { abs($0.height - height) < 0.1 && abs($0.minY - frames[0].minY) < 0.1 })
                for pair in zip(frames, frames.dropFirst()) { #expect(pair.0.maxX < pair.1.minX) }
                if row == 1 {
                    #expect(abs(frames[0].width - frames[3].width) < 0.1)
                    #expect(abs(frames[3].maxX - width) < 0.1)
                } else {
                    #expect(abs(frames[2].width - 32) < 0.1)
                    #expect(abs(frames[3].maxX - width) < 0.1)
                }
            }
            #expect(abs(try #require(state.frames["0-0"]).minY) < 0.1)
            #expect(abs(try #require(state.frames["1-1"]).minY - (height + 8)) < 0.1)
        }
    }

    @Test(arguments: [false, true])
    func entireGlassSurfaceIsClickableAndDisabledActionsDoNotFire(iconOnly: Bool) async throws {
        var count = 0
        let width: CGFloat = iconOnly ? 32 : 160
        let makeButton = { (enabled: Bool) in
            MainPanelActionButton("Settings", icon: "slider.horizontal.3", id: "settings",
                                  help: "Playback Settings", enabled: enabled, iconOnly: iconOnly) { count += 1 }
                .frame(width: width, height: 22)
        }
        let hosting = NSHostingView(rootView: makeButton(true))
        let window = makeWindow(hosting)
        defer { window.orderOut(nil); window.close() }
        window.setContentSize(NSSize(width: width, height: 22))
        try await settle(hosting)
        for (index, point) in [NSPoint(x: 4, y: 11), NSPoint(x: width / 2, y: 3),
                               NSPoint(x: width - 4, y: 11), NSPoint(x: width / 2, y: 19)].enumerated() {
            try click(point, window: window, eventNumber: index * 2)
            #expect(count == index + 1)
        }
        hosting.rootView = makeButton(false)
        try await settle(hosting)
        try click(NSPoint(x: width / 2, y: 11), window: window, eventNumber: 20)
        #expect(count == 4)
    }

    @Test
    func minimumPanelKeepsSourceAndUtilityActionsAndDisabledStates() async throws {
        let controller = MockNativeWallpaperController()
        let model = AppViewModel(controller: controller, catalogProvider: MockCatalogProvider(wallpapers: []))
        let state = PanelState()
        let hosting = NSHostingView(rootView: PanelFixture(model: model, state: state))
        let window = makeWindow(hosting)
        defer { window.orderOut(nil); window.close() }
        window.setContentSize(NSSize(width: 760, height: 480))
        try await settle(hosting)

        // Actual panel buttons at the minimum window size, in window
        // coordinates: sources at y 45, actions at y 75.
        try click(NSPoint(x: 636, y: 45), window: window, eventNumber: 0)
        #expect(state.showsSourcePicker)
        try click(NSPoint(x: 667, y: 75), window: window, eventNumber: 2)
        #expect(model.isSettingsOpen)
        model.closeSettings()
        try click(NSPoint(x: 465, y: 45), window: window, eventNumber: 4)
        #expect(model.isTerminalWallpaperOpen)
        model.closeTerminalWallpaper()
        try click(NSPoint(x: 123, y: 45), window: window, eventNumber: 6)
        #expect(model.isCatalogOpen)
        model.navigateBackFromCatalog()
        try click(NSPoint(x: 294, y: 45), window: window, eventNumber: 8)
        #expect(model.isDownloadedWallpapersOpen)
        model.closeDownloadedWallpapers()
        // Nothing is chosen yet, so the main action and destination do nothing.
        try click(NSPoint(x: 112, y: 75), window: window, eventNumber: 10)
        try click(NSPoint(x: 260, y: 75), window: window, eventNumber: 12)
        #expect(controller.startCallCount == 0)
        #expect(controller.clearCallCount == 0)

        model.isBusy = true
        model.isPlaybackPaused = true
        try await settle(hosting)
        try click(NSPoint(x: 667, y: 75), window: window, eventNumber: 14)
        #expect(!model.isSettingsOpen)
        #expect(!model.canTogglePlayback)
        #expect(try #require(state.frames["panel"]).height == 98)

        model.isBusy = false
        model.statusMessage = String(repeating: "Status ", count: 100)
        model.optimizationInProgress = true
        model.optimizationLabel = String(repeating: "Progress ", count: 100)
        try await settle(hosting)
        #expect(try #require(state.frames["panel"]).height == 98)
    }

    @Test
    func panelGrowthTapersSmoothlyWithoutFlatteningTallWindows() {
        #expect(MainControlPanelMetrics.width(availableWidth: 712) == 712)
        #expect(MainControlPanelMetrics.width(availableWidth: 900) == 900)
        #expect(MainControlPanelMetrics.width(availableWidth: 1180) == 1040)
        #expect(MainControlPanelMetrics.buttonHeight(panelWidth: 900, isVeryCompactByHeight: false) == 22)
        #expect(MainControlPanelMetrics.buttonHeight(panelWidth: 1000, isVeryCompactByHeight: false) == 23)
        #expect(MainControlPanelMetrics.buttonHeight(panelWidth: 1100, isVeryCompactByHeight: false) == 24)
        for width in [1180.0, 1920, 2560, 3840, 7680] {
            #expect(MainControlPanelMetrics.buttonHeight(panelWidth: width, isVeryCompactByHeight: false) == 24)
            #expect(MainControlPanelMetrics.buttonHeight(panelWidth: width, isVeryCompactByHeight: true) == 22)
        }
        #expect(MainControlPanelMetrics.buttonHeight(panelWidth: 1180, isVeryCompactByHeight: true) == 22)
        var previousWidth: CGFloat = 900
        var previousGrowth: CGFloat = 1
        var previousHeight: CGFloat = 22
        for available in stride(from: CGFloat(901), through: 4000, by: 1) {
            let width = MainControlPanelMetrics.width(availableWidth: available)
            let growth = width - previousWidth
            let height = MainControlPanelMetrics.buttonHeight(panelWidth: width, isVeryCompactByHeight: false)
            #expect(width <= available && width < 1180)
            #expect(growth > 0 && growth <= previousGrowth + 0.00001)
            #expect(height >= previousHeight && height <= 24)
            previousWidth = width
            previousGrowth = growth
            previousHeight = height
        }
    }

    @Test
    func resizingPanelKeepsOneStatusLineAndTwoRows() async throws {
        let model = AppViewModel(controller: MockNativeWallpaperController(),
                                 catalogProvider: MockCatalogProvider(wallpapers: []))
        model.statusMessage = nil
        let state = PanelState()
        let hosting = NSHostingView(rootView: PanelFixture(model: model, state: state)
            .environment(\.terminalPreviewTitle, String(repeating: "Wallpaper title ", count: 30)))
        let window = makeWindow(hosting)
        defer { window.orderOut(nil); window.close() }

        for size in [
            CGSize(width: 760, height: 480),
            CGSize(width: 984, height: 620),
            CGSize(width: 1440, height: 900),
            CGSize(width: 2000, height: 1200),
            CGSize(width: 2000, height: 480),
            CGSize(width: 760, height: 480),
        ] {
            window.setContentSize(size)
            try await settle(hosting)
            let panel = try #require(state.frames["panel"])
            let width = MainControlPanelMetrics.width(availableWidth: size.width - 48)
            let short = size.height - 48 < 560
            let compact = width < 1080 || size.height - 48 < 620
            let buttonHeight = MainControlPanelMetrics.buttonHeight(panelWidth: width, isVeryCompactByHeight: short)
            let expectedHeight = MainControlPanelMetrics.statusLineHeight + buttonHeight * 2
                + (short ? 8 : (compact ? 10 : 12)) * 2 + (short ? 20 : (compact ? 24 : 28))
            // One status line, two button rows and the insets: a long title
            // truncates instead of adding a row.
            #expect(abs(panel.height - expectedHeight) < 0.1)
            #expect(abs(panel.width - width) < 0.1)
        }
    }

    @Test
    func sourceMenuStaysAnchoredAndInsideSmallAndWideWindows() {
        for size in [CGSize(width: 760, height: 480), CGSize(width: 900, height: 600),
                     CGSize(width: 984, height: 620), CGSize(width: 1440, height: 900)] {
            let button = CGRect(x: size.width - 270, y: size.height - 86, width: 228, height: 22)
            let menu = WallpaperSourceMenuLayout.frame(button: button, container: size)
            #expect(menu.minX >= 12 && menu.maxX <= size.width - 12)
            #expect(menu.minY >= 12 && menu.maxY <= size.height - 12)
            #expect(menu.midX == button.midX)
            #expect(menu.width == 288)
            #expect(menu.maxY == button.minY - 10)
        }
    }

    @Test
    func sourceMenuCentersWithoutShiftingAtEitherWindowEdge() {
        let size = CGSize(width: 760, height: 480)
        for button in [CGRect(x: 42, y: 394, width: 228, height: 22),
                       CGRect(x: 266, y: 394, width: 228, height: 22),
                       CGRect(x: 490, y: 394, width: 228, height: 22)] {
            let menu = WallpaperSourceMenuLayout.frame(button: button, container: size)
            #expect(menu.midX == button.midX)
            #expect(menu.minX >= 12 && menu.maxX <= size.width - 12)
            #expect(menu.width == (button.midX == size.width / 2 ? 300 : 288))
            #expect(menu.height == 116)
            #expect(menu.maxY == button.minY - 10)
        }
    }

    private func makeWindow<Content: View>(_ hosting: NSHostingView<Content>) -> NSWindow {
        hosting.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 480),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        return window
    }

    private func settle(_ hosting: NSView) async throws {
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 50_000_000)
        hosting.layoutSubtreeIfNeeded()
    }

    private func click(_ point: NSPoint, window: NSWindow, eventNumber: Int) throws {
        for (offset, type) in [NSEvent.EventType.leftMouseDown, .leftMouseUp].enumerated() {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point,
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber + offset,
                clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            window.sendEvent(event)
        }
    }
}

@MainActor
private final class PanelState: ObservableObject {
    @Published var showsSourcePicker = false
    var frames: [String: CGRect] = [:]
}

private struct ButtonFramesKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct RowsFixture: View {
    let state: PanelState
    var height: CGFloat = 22

    var body: some View {
        GeometryReader { proxy in
            let compact = MainControlRowLayout.usesCompactTitles(contentWidth: proxy.size.width)
            VStack(spacing: 8) {
                MainControlRowLayout(row: .actions, height: height) {
                    recordedButton("Pause", icon: "pause.fill", id: "0-0")
                    recordedButton(compact ? "Lock Only" : "Lock Screen Only", icon: "lock.display", id: "0-1")
                    recordedButton("More", icon: "ellipsis", id: "0-2", iconOnly: true)
                    recordedButton("Settings", icon: "gearshape", id: "0-3")
                }
                MainControlRowLayout(row: .sources, height: height, showsLabel: !compact) {
                    Text("Choose wallpaper")
                    recordedButton(compact ? "Catalog" : "Wallpaper Catalog", icon: "photo.stack", id: "1-1")
                    recordedButton("Downloaded", icon: "arrow.down.circle", id: "1-2")
                    recordedButton(compact ? "Terminal" : "Terminal Animations", icon: "terminal", id: "1-3")
                    recordedButton("Open File…", icon: "folder", id: "1-4")
                }
            }
            .environment(\.mainControlButtonHeight, height)
            .coordinateSpace(name: "controls")
            .onPreferenceChange(ButtonFramesKey.self) { state.frames = $0 }
        }
    }

    private func recordedButton(_ title: String, icon: String? = nil, id: String, iconOnly: Bool = false) -> some View {
        MainPanelActionButton(title, icon: icon, id: id, help: title, iconOnly: iconOnly) {}
            .background(GeometryReader { proxy in
                Color.clear.preference(key: ButtonFramesKey.self,
                                       value: [id: proxy.frame(in: .named("controls"))])
            })
    }
}

private struct PanelFixture: View {
    @ObservedObject var model: AppViewModel
    @ObservedObject var state: PanelState

    var body: some View {
        GeometryReader { proxy in
            let width = MainControlPanelMetrics.width(availableWidth: proxy.size.width - 48)
            let height = proxy.size.height - 48
            ControlPanel(viewModel: model, isAdjustingSpeed: .constant(false),
                         showsWallpaperSourcePicker: $state.showsSourcePicker,
                         panelWidth: width, isCompactBySize: width < 1080 || height < 620,
                         isVeryCompactByHeight: height < 560)
                .frame(width: width)
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: ButtonFramesKey.self,
                                           value: ["panel": proxy.frame(in: .local)])
                })
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 24)
                .onPreferenceChange(ButtonFramesKey.self) { state.frames = $0 }
        }
    }
}
