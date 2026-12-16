import SwiftUI
import AuraWallpaperEngineCore
import AVKit
import AppKit
import QuartzCore

private struct AdaptiveGlassAppearanceEnvironmentKey: EnvironmentKey {
    static let defaultValue = AdaptiveGlassAppearance.default
}

extension EnvironmentValues {
    var adaptiveGlassAppearance: AdaptiveGlassAppearance {
        get { self[AdaptiveGlassAppearanceEnvironmentKey.self] }
        set { self[AdaptiveGlassAppearanceEnvironmentKey.self] = newValue }
    }
}

extension AdaptiveTextTone {
    var glassColorScheme: ColorScheme {
        self == .dark ? .light : .dark
    }

    /// A low-opacity tint that improves contrast without turning Liquid Glass
    /// into an opaque panel. Dark text gets a light lift; light text gets a
    /// dark lift. Every button and inset surface uses the same tone.
    var contrastSurfaceColor: Color {
        switch self {
        case .dark:
            return Color.white
        case .light:
            return Color.black
        }
    }

    var contrastHighlightColor: Color {
        switch self {
        case .dark:
            return Color.white
        case .light:
            return Color.white
        }
    }

    var primaryTextColor: Color {
        switch self {
        case .dark:
            return Color.black.opacity(0.92)
        case .light:
            return Color.white.opacity(0.98)
        }
    }

    var secondaryTextColor: Color {
        switch self {
        case .dark:
            return Color.black.opacity(0.72)
        case .light:
            return Color.white.opacity(0.90)
        }
    }

    var disabledTextColor: Color {
        switch self {
        case .dark:
            return Color.black.opacity(0.42)
        case .light:
            return Color.white.opacity(0.58)
        }
    }

    /// Disabled controls should read as quiet, inactive glass instead of
    /// catching a bright system highlight over light wallpaper.
    var disabledControlSurfaceColor: Color {
        switch self {
        case .dark:
            return Color.black.opacity(0.08)
        case .light:
            return Color.black.opacity(0.20)
        }
    }

    var textShadowColor: Color {
        switch self {
        case .dark:
            return Color.white.opacity(0.24)
        case .light:
            return Color.black.opacity(0.26)
        }
    }
}

// The policy never asks for more than this, and rendering clamps to the same
// value, so the contrast it computes is the contrast that is drawn. Anything
// stronger makes a glass surface read as a solid white or black panel.
private let maximumAdaptiveSurfaceProtectionOpacity = AdaptiveContrastPolicy.maximumProtection

func boundedAdaptiveSurfaceProtectionOpacity(_ value: CGFloat) -> CGFloat {
    min(max(value, 0.0), maximumAdaptiveSurfaceProtectionOpacity)
}

/// A button already sits on top of a protected glass panel, so repeating the
/// panel's full protection value on every control makes native Liquid Glass
/// bloom into an opaque white highlight. Keep the local layer directional:
/// light labels receive a dark clamp, while dark labels receive only a small
/// light lift.
struct AuraControlSurfaceMetrics {
    static func nativeProtectionOpacity(
        tone: AdaptiveTextTone,
        adaptiveProtection: CGFloat,
        isPressed: Bool,
        isSelected: Bool,
        isEmphasized: Bool
    ) -> CGFloat {
        let adaptive = boundedAdaptiveSurfaceProtectionOpacity(adaptiveProtection)
        let interactionBoost: CGFloat = isPressed ? 0.025 : 0.0
        let selectionBoost: CGFloat = isSelected ? 0.018 : (isEmphasized ? 0.010 : 0.0)

        switch tone {
        case .light:
            // Native clear glass can produce a strong white specular highlight
            // over bright video. A dark local clamp keeps white labels legible
            // without replacing the system glass material.
            return min(0.42, 0.20 + (adaptive * 0.68) + interactionBoost + selectionBoost)
        case .dark:
            // A white lift is useful behind dark labels, but it must stay well
            // below the level where the whole control reads as overexposed.
            return min(0.20, 0.045 + (adaptive * 0.42) + interactionBoost + selectionBoost)
        }
    }
}

struct WallpaperSourceButtonAnchorKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

enum WallpaperSourceMenuLayout {
    static func frame(button: CGRect, container: CGSize) -> CGRect {
        let inset: CGFloat = 12
        // Keep the source picker centered over its button, including near a
        // window edge. Reduce its width symmetrically instead of shifting it.
        let availableHalfWidth = max(0, min(button.midX - inset, container.width - inset - button.midX))
        let width = min(300, availableHalfWidth * 2)
        let height: CGFloat = 116
        let x = button.midX - width / 2
        let y = min(max(inset, button.minY - height - 10), max(inset, container.height - height - inset))
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

private struct WallpaperSourceMenu: View {
    @ObservedObject var viewModel: AppViewModel
    @Binding var isPresented: Bool
    @Environment(\.adaptiveGlassAppearance) private var appearance

    var body: some View {
        VStack(spacing: 10) {
            Button {
                isPresented = false
                viewModel.chooseVideo()
            } label: { Label("Choose video or image…", systemImage: "photo.on.rectangle") }
            .buttonStyle(AuraGlassButtonStyle())
            Button {
                isPresented = false
                viewModel.wallpaperEngine.chooseImport()
            } label: { Label("Import Wallpaper Engine…", systemImage: "square.and.arrow.down") }
            .buttonStyle(AuraGlassButtonStyle())
            .disabled(viewModel.wallpaperEngine.isImporting)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AuraGlassRoundedSurface(
            cornerRadius: 16,
            material: .clear,
            alphaMultiplier: appearance.bottomGlassAlpha,
            protectionOverlayOpacity: appearance.bottomProtectionOverlayOpacity,
            protectionOverlayColor: appearance.bottomTextTone.contrastSurfaceColor
        ))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.14)))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Change Wallpaper")
        .background {
            Button("Close wallpaper source menu") { isPresented = false }
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .onExitCommand { isPresented = false }
    }
}

struct ContentView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var terminalWallpaperViewModel: TerminalWallpaperViewModel
    let terminalPreviewModel: TerminalWallpaperPreviewModel
    @ObservedObject var previewSelectionStore: WallpaperPreviewSelectionStore
    @State private var isAdjustingSpeed: Bool = false
    @State private var window: NSWindow?
    /// Height of the Speed/Volume bar, kept while it is hidden so the window
    /// buttons stay on the same row in every panel.
    @State private var playbackBarHeight: CGFloat = WindowButtonRowMetrics.defaultPlaybackBarHeight
    @State private var showsWallpaperSourcePicker = false

    private var effectiveGlassAppearance: AdaptiveGlassAppearance {
        if previewSelectionStore.kind == .web { return TerminalPreviewAppearanceModel.fallback(for: nil) }
        return TerminalPreviewAppearanceModel.resolved(
            kind: previewSelectionStore.kind,
            video: viewModel.adaptiveGlassAppearance,
            terminal: TerminalPreviewAppearanceModel.fixedAppearance
        )
    }

    private var sourceMenuIsAvailable: Bool {
        !viewModel.isCatalogOpen && !viewModel.isSettingsOpen && !viewModel.isMonitoringOpen
            && !viewModel.isDownloadedWallpapersOpen && !viewModel.isTerminalWallpaperOpen
    }
    private let dragTitlebarTopOffset: CGFloat = -40

    /// The custom title bar reaches from the window's top edge down to the
    /// playback panels, and at least to the bottom of the native title bar, so a
    /// click anywhere above the panels drags or zooms the same way at every
    /// window size. The panels are drawn above it and keep their own clicks.
    private func dragTitlebarHeight(topOverlayPadding: CGFloat) -> CGFloat {
        let nativeTitlebarHeight = window.map { max(0, $0.frame.height - $0.contentLayoutRect.maxY) } ?? 0
        return max(topOverlayPadding, nativeTitlebarHeight) - dragTitlebarTopOffset
    }

    var body: some View {
        GeometryReader { proxy in
            let horizontalPadding: CGFloat = 24
            let availableWidth = max(proxy.size.width - (horizontalPadding * 2), 0)
            let availableHeight = max(proxy.size.height - 48, 0)
            let controlPanelMaxWidth: CGFloat = 1440
            let controlPanelWidth = MainControlPanelMetrics.width(availableWidth: availableWidth)
            let isCompactBySize = min(availableWidth, controlPanelMaxWidth) < 1080 || availableHeight < 620
            let isVeryCompactByHeight = availableHeight < 560
            let catalogMaxWidth: CGFloat = 1040
            let overlayWidth = viewModel.isCatalogOpen
                ? min(availableWidth, catalogMaxWidth)
                : min(availableWidth, controlPanelMaxWidth)
            let topOverlayPadding = resolvedTopOverlayPadding()
            let bottomOverlayPadding = resolvedBottomOverlayPadding()
            let buttonRowCenter = WindowButtonRowMetrics.rowCenterFromTop(
                topOverlayPadding: topOverlayPadding, playbackBarHeight: playbackBarHeight)

            ZStack {
                mainContent(
                    proxy: proxy,
                    availableWidth: availableWidth,
                    overlayWidth: overlayWidth,
                    controlPanelWidth: controlPanelWidth,
                    horizontalPadding: horizontalPadding,
                    topOverlayPadding: topOverlayPadding,
                    bottomOverlayPadding: bottomOverlayPadding,
                    isCompactBySize: isCompactBySize,
                    isVeryCompactByHeight: isVeryCompactByHeight
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
            .onPreferenceChange(PlaybackBarHeightKey.self) { height in
                if let height, height > 0 { playbackBarHeight = height }
            }
            .onAppear { alignWindowButtons(rowCenterFromTop: buttonRowCenter) }
            .onChange(of: buttonRowCenter) { center in alignWindowButtons(rowCenterFromTop: center) }
            .onChange(of: window) { _ in alignWindowButtons(rowCenterFromTop: buttonRowCenter) }
            .confirmationDialog("Remove the wallpaper?", isPresented: $viewModel.isRemoveConfirmationPresented,
                                titleVisibility: .visible) {
                Button("Remove Wallpaper", role: .destructive) { viewModel.confirmRemoveWallpaper() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("AuraFlow stops it and puts back the Desktop and Lock Screen wallpaper you had before. Downloaded wallpapers stay in Downloaded.")
            }
            .overlay {
                if viewModel.isSettingsOpen {
                    SettingsPopupOverlay(viewModel: viewModel)
                }
            }
            .overlay {
                if viewModel.isMonitoringOpen {
                    MonitoringPopupOverlay(viewModel: viewModel)
                }
            }
            .overlay {
                if viewModel.isDownloadedWallpapersOpen {
                    DownloadedWallpapersOverlay(viewModel: viewModel)
                }
            }
            .overlay {
                if viewModel.isTerminalWallpaperOpen {
                    TerminalWallpaperOverlay(
                        viewModel: viewModel,
                        terminalWallpaperViewModel: terminalWallpaperViewModel
                    )
                }
            }
            .overlayPreferenceValue(WallpaperSourceButtonAnchorKey.self) { anchor in
                GeometryReader { menuProxy in
                    if showsWallpaperSourcePicker, sourceMenuIsAvailable, let anchor {
                        let frame = WallpaperSourceMenuLayout.frame(button: menuProxy[anchor], container: menuProxy.size)
                        ZStack(alignment: .topLeading) {
                            Color.clear
                                .contentShape(Rectangle())
                                .onTapGesture { showsWallpaperSourcePicker = false }
                                .accessibilityHidden(true)
                            WallpaperSourceMenu(viewModel: viewModel, isPresented: $showsWallpaperSourcePicker)
                                .frame(width: frame.width, height: frame.height)
                                .position(x: frame.midX, y: frame.midY)
                        }
                    }
                }
            }
        }
        .ignoresSafeArea()
        .frame(minWidth: 760, minHeight: 480)
        .background(Color.clear)
        .onExitCommand { showsWallpaperSourcePicker = false }
        .onChange(of: sourceMenuIsAvailable) { available in
            if !available { showsWallpaperSourcePicker = false }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in viewModel.wallpaperEngine.discover(url) }
            }
            return true
        }
        .sheet(isPresented: Binding(get: { viewModel.wallpaperEngine.showsProjectPicker }, set: { viewModel.wallpaperEngine.showsProjectPicker = $0 })) {
            WallpaperEngineProjectPicker(model: viewModel.wallpaperEngine)
        }
        .sheet(isPresented: Binding(get: { viewModel.wallpaperEngine.showsProperties }, set: { viewModel.wallpaperEngine.showsProperties = $0 })) {
            WallpaperEnginePropertiesEditor(model: viewModel.wallpaperEngine)
        }
        .overlay(alignment: .top) {
            if let error = viewModel.wallpaperEngine.error {
                HStack {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                    Button("Dismiss") { viewModel.wallpaperEngine.error = nil }
                }
                .font(.callout).padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 30).padding(.top, 78)
            }
        }
        .overlay(
            WindowAccessor(
                window: $window,
                onInteractionStart: beginWindowInteraction(resizing:),
                onInteractionEnd: endWindowDrag
            )
            .allowsHitTesting(false)
        )
        .overlay(alignment: .top) {
            if !viewModel.isCatalogOpen, viewModel.catalogDownloadID != nil {
                CatalogDownloadProgressView(viewModel: viewModel)
                    .padding(14)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .frame(maxWidth: 480)
                    .padding(.horizontal, 24)
                    .padding(.top, 82)
            }
        }
        .task {
            await viewModel.loadStatus()
        }
        .environment(\.adaptiveGlassAppearance, effectiveGlassAppearance)
        .environment(\.wallpaperPreviewGlassKind, previewSelectionStore.kind)
        .environment(\.terminalPreviewTitle, previewSelectionStore.kind == .terminal
            ? TerminalPreviewAppearanceModel.title(for: previewSelectionStore.terminalConfiguration?.command)
            : (previewSelectionStore.kind == .web ? viewModel.wallpaperEngine.selectedProject?.title : nil))
        .transformEnvironment(\.colorScheme) { scheme in
            if previewSelectionStore.kind == .terminal { scheme = .dark }
        }
        // Keep every text-bearing control on the same adaptive polarity. The
        // individual surfaces still choose their own backing strength below.
        .foregroundStyle(effectiveGlassAppearance.textTone.primaryTextColor)
    }

    @ViewBuilder
    private func mainContent(
        proxy: GeometryProxy,
        availableWidth: CGFloat,
        overlayWidth: CGFloat,
        controlPanelWidth: CGFloat,
        horizontalPadding: CGFloat,
        topOverlayPadding: CGFloat,
        bottomOverlayPadding: CGFloat,
        isCompactBySize: Bool,
        isVeryCompactByHeight: Bool
    ) -> some View {
        ZStack(alignment: .top) {
            Color.clear

            PreviewLayer(
                previewSelectionStore: previewSelectionStore,
                terminalPreviewModel: terminalPreviewModel,
                wallpaperEngine: viewModel.wallpaperEngine,
                renderingActivity: viewModel.previewRenderingActivity,
                player: viewModel.previewPlayer,
                wallpaperURL: viewModel.currentVideoURL ?? viewModel.appliedVideoURL,
                isVideoReadyForDisplay: viewModel.isPreviewReadyForDisplay,
                posterURL: viewModel.previewPosterURL,
                posterImage: viewModel.previewPosterImage,
                posterTitle: viewModel.previewPosterTitle,
                effects: viewModel.wallpaperEffects,
                onPosterNeeded: { viewModel.previewViewModel.loadPosterIfNeeded() },
                onVideoReadyForDisplayChange: { player, isReady in
                    viewModel.previewReadyForDisplayDidChange(
                        player: player,
                        isReady: isReady
                    )
                }
            )
            .equatable()
            .frame(
                width: proxy.size.width,
                height: proxy.size.height
            )
            .clipped()
            .ignoresSafeArea()

            TitlebarInteractionOverlay(
                window: window,
                onDragStateChange: { dragging in
                    if dragging {
                        beginWindowInteraction(resizing: false)
                    } else {
                        endWindowDrag()
                    }
                }
            )
            .frame(height: dragTitlebarHeight(topOverlayPadding: topOverlayPadding))
            .offset(y: dragTitlebarTopOffset)

            optimizedGlassControls(
                containerWidth: proxy.size.width,
                containerHeight: proxy.size.height,
                availableWidth: availableWidth,
                overlayWidth: overlayWidth,
                controlPanelWidth: controlPanelWidth,
                horizontalPadding: horizontalPadding,
                topOverlayPadding: topOverlayPadding,
                bottomOverlayPadding: bottomOverlayPadding,
                isCompactBySize: isCompactBySize,
                isVeryCompactByHeight: isVeryCompactByHeight
            )
        }
    }

    @ViewBuilder
    private func optimizedGlassControls(
        containerWidth: CGFloat,
        containerHeight: CGFloat,
        availableWidth: CGFloat,
        overlayWidth: CGFloat,
        controlPanelWidth: CGFloat,
        horizontalPadding: CGFloat,
        topOverlayPadding: CGFloat,
        bottomOverlayPadding: CGFloat,
        isCompactBySize: Bool,
        isVeryCompactByHeight: Bool
    ) -> some View {
        // The two glass surfaces are far apart and do not morph into one another.
        // A full-window GlassEffectContainer reorders their background passes above
        // the controls on macOS 27, washing out labels without reducing useful work.
        glassControlContents(
            containerWidth: containerWidth,
            containerHeight: containerHeight,
            availableWidth: availableWidth,
            overlayWidth: overlayWidth,
            controlPanelWidth: controlPanelWidth,
            horizontalPadding: horizontalPadding,
            topOverlayPadding: topOverlayPadding,
            bottomOverlayPadding: bottomOverlayPadding,
            isCompactBySize: isCompactBySize,
            isVeryCompactByHeight: isVeryCompactByHeight
        )
    }

    private func glassControlContents(
        containerWidth: CGFloat,
        containerHeight: CGFloat,
        availableWidth: CGFloat,
        overlayWidth: CGFloat,
        controlPanelWidth: CGFloat,
        horizontalPadding: CGFloat,
        topOverlayPadding: CGFloat,
        bottomOverlayPadding: CGFloat,
        isCompactBySize: Bool,
        isVeryCompactByHeight: Bool
    ) -> some View {
        Color.clear
            .frame(
                width: containerWidth,
                height: containerHeight,
                alignment: .top
            )
            .overlay(alignment: .top) {
            if !viewModel.isCatalogOpen && viewModel.showsPreviewSpeedControl {
                WallpaperPlaybackOverlay(
                    viewModel: viewModel,
                    isAdjustingSpeed: $isAdjustingSpeed,
                    availableWidth: availableWidth
                )
                .background(GeometryReader { bar in
                    Color.clear.preference(key: PlaybackBarHeightKey.self, value: bar.size.height)
                })
                .frame(maxWidth: .infinity)
                .padding(.horizontal, horizontalPadding)
                .padding(.top, topOverlayPadding)
            }
        }
        .overlay(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                if let success = viewModel.successBannerMessage {
                    SuccessBanner(text: success)
                }

                if let alert = viewModel.alertMessage {
                    ErrorBanner(text: alert)
                }

                if viewModel.isCatalogOpen {
                    WallpaperCatalogView(
                        viewModel: viewModel,
                        isCompactLayout: isCompactBySize
                    )
                } else {
                    ControlPanel(
                        viewModel: viewModel,
                        isAdjustingSpeed: $isAdjustingSpeed,
                        showsWallpaperSourcePicker: $showsWallpaperSourcePicker,
                        panelWidth: controlPanelWidth,
                        isCompactBySize: controlPanelWidth < 1080 || containerHeight - 48 < 620,
                        isVeryCompactByHeight: isVeryCompactByHeight
                    )
                    .frame(width: controlPanelWidth)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .disabled(viewModel.controllerBootstrapFailure != nil)
                    .overlay(
                        Group {
                            if let failure = viewModel.controllerBootstrapFailure {
                                DisabledOverlay(message: failure)
                            }
                        }
                    )
                }
            }
            .frame(width: overlayWidth, alignment: .leading)
            .padding(.horizontal, horizontalPadding)
            .padding(.bottom, bottomOverlayPadding)
        }
        .clipped()
    }
}

struct TitlebarInteractionOverlay: View {
    let window: NSWindow?
    let onDragStateChange: (Bool) -> Void

    var body: some View {
        TitlebarInteractionView(window: window, onDragStateChange: onDragStateChange)
    }
}

struct TitlebarInteractionView: NSViewRepresentable {
    let window: NSWindow?
    let onDragStateChange: (Bool) -> Void

    func makeNSView(context: Context) -> TitlebarInteractionNSView {
        let view = TitlebarInteractionNSView()
        view.windowReference = window
        view.onDragStateChange = onDragStateChange
        return view
    }

    func updateNSView(_ nsView: TitlebarInteractionNSView, context: Context) {
        nsView.windowReference = window
        nsView.onDragStateChange = onDragStateChange
    }
}

/// The whole strip above the playback panels, including the part over them:
/// the panels are drawn above this view, so they still receive their own clicks.
final class TitlebarInteractionNSView: NSView {
    weak var windowReference: NSWindow?
    var onDragStateChange: ((Bool) -> Void)?

    override var mouseDownCanMoveWindow: Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        guard let targetWindow = windowReference ?? window else {
            super.mouseDown(with: event)
            return
        }

        if event.clickCount == 2 {
            performTitlebarDoubleClick(targetWindow)
            return
        }

        onDragStateChange?(true)
        targetWindow.performDrag(with: event)
        onDragStateChange?(false)
    }
}

struct PreviewLayer: View, Equatable {
    @ObservedObject var previewSelectionStore: WallpaperPreviewSelectionStore
    let terminalPreviewModel: TerminalWallpaperPreviewModel
    @ObservedObject var wallpaperEngine: WallpaperEngineViewModel
    let renderingActivity: PreviewRenderingActivity
    let player: AVPlayer?
    let wallpaperURL: URL?
    let isVideoReadyForDisplay: Bool
    let posterURL: URL?
    /// Drawn only once measured: see `PreviewViewModel.posterImage`.
    let posterImage: NSImage?
    let posterTitle: String
    var effects = WallpaperEffectsSettings()
    let onPosterNeeded: () -> Void
    let onVideoReadyForDisplayChange: (AVPlayer?, Bool) -> Void
    private let selectionIdentity: ObjectIdentifier
    private let engineIdentity: ObjectIdentifier

    init(previewSelectionStore: WallpaperPreviewSelectionStore, terminalPreviewModel: TerminalWallpaperPreviewModel,
         wallpaperEngine: WallpaperEngineViewModel, renderingActivity: PreviewRenderingActivity,
         player: AVPlayer?, wallpaperURL: URL?, isVideoReadyForDisplay: Bool,
         posterURL: URL?, posterImage: NSImage?, posterTitle: String,
         effects: WallpaperEffectsSettings = WallpaperEffectsSettings(),
         onPosterNeeded: @escaping () -> Void = {},
         onVideoReadyForDisplayChange: @escaping (AVPlayer?, Bool) -> Void) {
        _previewSelectionStore = ObservedObject(wrappedValue: previewSelectionStore)
        _wallpaperEngine = ObservedObject(wrappedValue: wallpaperEngine)
        selectionIdentity = ObjectIdentifier(previewSelectionStore)
        engineIdentity = ObjectIdentifier(wallpaperEngine)
        self.terminalPreviewModel = terminalPreviewModel
        self.renderingActivity = renderingActivity
        self.player = player
        self.wallpaperURL = wallpaperURL
        self.isVideoReadyForDisplay = isVideoReadyForDisplay
        self.posterURL = posterURL
        self.posterImage = posterImage
        self.posterTitle = posterTitle
        self.effects = effects
        self.onPosterNeeded = onPosterNeeded
        self.onVideoReadyForDisplayChange = onVideoReadyForDisplayChange
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.selectionIdentity == rhs.selectionIdentity && lhs.engineIdentity == rhs.engineIdentity &&
        lhs.terminalPreviewModel === rhs.terminalPreviewModel &&
        lhs.renderingActivity === rhs.renderingActivity && lhs.player === rhs.player &&
        lhs.wallpaperURL == rhs.wallpaperURL && lhs.isVideoReadyForDisplay == rhs.isVideoReadyForDisplay &&
        lhs.posterURL == rhs.posterURL && lhs.posterImage === rhs.posterImage &&
        lhs.posterTitle == rhs.posterTitle && lhs.effects == rhs.effects
    }

    var body: some View {
        GeometryReader { viewport in
            WallpaperEffectsPreview(settings: effects, renderingActivity: renderingActivity,
                imageURL: previewSelectionStore.kind == .terminal || previewSelectionStore.kind == .web ? nil
                    : wallpaperURL.flatMap { WallpaperMediaKind.forURL($0).isStaticImage ? $0 : nil }) {
                previewContent(in: viewport.size)
            }
                .frame(width: viewport.size.width, height: viewport.size.height)
                .background(Color.black)
        }
        .clipped()
    }

    // Scale uniformly to cover the actual window, not the monitor. No stretching
    // or letterboxing; excess content is cropped symmetrically at the edges.
    private func previewContent(in size: CGSize) -> some View {
        Group {
            if previewSelectionStore.kind == .terminal {
                TerminalWallpaperPreviewSurface(model: terminalPreviewModel)
            } else if previewSelectionStore.kind == .web {
                WebWallpaperPreviewSurface(model: wallpaperEngine)
            } else if let wallpaperURL,
               WallpaperMediaKind.forURL(wallpaperURL).isStaticImage,
               let image = NSImage(contentsOf: wallpaperURL) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Group {
                        if let posterImage {
                            Image(nsImage: posterImage)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        } else {
                            CatalogPreviewPlaceholder(title: posterTitle)
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .task(id: posterURL) { onPosterNeeded() }

                    VideoPreview(
                        player: player,
                        videoGravity: .resizeAspectFill,
                        onReadyForDisplayChange: { isReady in
                            onVideoReadyForDisplayChange(player, isReady)
                        }
                    )
                    .opacity(isVideoReadyForDisplay ? 1 : 0)
                }
            }
        }
    }
}

struct SettingsPopupOverlay: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.adaptiveGlassAppearance) private var adaptiveGlassAppearance

    var body: some View {
        GeometryReader { proxy in
            let popupHeight = min(520, max(proxy.size.height - 48, 1))

            ZStack {
                Color.black.opacity(colorScheme == .dark ? 0.42 : 0.28)
                    .ignoresSafeArea()
                    .onTapGesture {
                        viewModel.closeSettings()
                    }

                SettingsPopupCard(viewModel: viewModel, maximumHeight: popupHeight)
                    .frame(
                        maxWidth: min(620, max(proxy.size.width - 48, 1)),
                        maxHeight: popupHeight
                    )
                    .padding(.horizontal, 24)
                    .padding(.vertical, 24)
                    .transition(.asymmetric(insertion: .scale(scale: 0.94).combined(with: .opacity), removal: .opacity))
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.86), value: viewModel.isSettingsOpen)
        .zIndex(50)
    }
}

/// Settings are split by what people come to change, so each page stays
/// short enough to read without scrolling past unrelated options.
enum SettingsTab: String, CaseIterable, Identifiable, Hashable {
    case general
    case playback
    case effects
    case videos

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .playback: return "Playback"
        case .effects: return "Effects"
        case .videos: return "Videos & Storage"
        }
    }

    var shortTitle: String {
        switch self {
        case .videos: return "Storage"
        default: return title
        }
    }
}

struct SettingsPopupCard: View {
    @ObservedObject var viewModel: AppViewModel
    var maximumHeight: CGFloat = 520
    @Environment(\.adaptiveGlassAppearance) private var adaptiveGlassAppearance
    @State private var contentHeight: CGFloat = 0
    @State private var selectedTab: SettingsTab
    @State private var confirmsClearCache = false

    init(viewModel: AppViewModel, maximumHeight: CGFloat = 520, initialTab: SettingsTab = .general) {
        self.viewModel = viewModel
        self.maximumHeight = maximumHeight
        _selectedTab = State(initialValue: initialTab)
    }

    private var tone: AdaptiveTextTone { adaptiveGlassAppearance.centerTextTone }

    var body: some View {
        ScrollView(.vertical) {
            settingsContents
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: SettingsPopupContentHeightKey.self, value: proxy.size.height)
                })
        }
        .frame(height: min(max(maximumHeight, 1), contentHeight > 0 ? contentHeight : maximumHeight))
        .frame(maxWidth: .infinity, alignment: .top)
        .onPreferenceChange(SettingsPopupContentHeightKey.self) { height in
            if abs(contentHeight - height) > 0.5 { contentHeight = height }
        }
        .font(.system(size: 15, weight: .medium))
        .foregroundStyle(tone.primaryTextColor)
        .background(
            AuraGlassRoundedSurface(
                cornerRadius: 18,
                material: .clear,
                alphaMultiplier: adaptiveGlassAppearance.centerGlassAlpha,
                protectionOverlayOpacity: adaptiveGlassAppearance.centerProtectionOverlayOpacity,
                protectionOverlayColor: tone.contrastSurfaceColor
            )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1.0)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .background(AuraPanelShadow(cornerRadius: 18, opacity: 0.30, radius: 14, y: 8))
        .environment(\.colorScheme, tone.glassColorScheme)
    }

    private var settingsContents: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            HStack {
                Spacer(minLength: 0)
                SettingsSegmentedControl(options: SettingsTab.allCases, selection: selectedTab,
                                         segmentWidth: 128, title: \.title) { tab in
                    selectedTab = tab
                }
                .accessibilityIdentifier("settings.tabs")
                Spacer(minLength: 0)
            }
            switch selectedTab {
            case .general:
                generalSection
            case .playback:
                playbackSection
            case .effects:
                WallpaperEffectsSettingsSection(viewModel: viewModel)
                    .padding(12)
                    .background(SettingsGlassPane())
            case .videos:
                optimizationSection
                storageSection
            }
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 20)
        .confirmationDialog("Delete downloaded wallpapers?", isPresented: $confirmsClearCache,
                            titleVisibility: .visible) {
            Button("Delete Downloads & Cache", role: .destructive) { viewModel.clearCache() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes every wallpaper downloaded from the catalog and the cached previews. You can download them again later. Your own files are not touched.")
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "gearshape.2.fill")
                .font(.system(size: 20, weight: .semibold))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Settings")
                    .font(.system(size: 20, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text(headerDetail)
                    .font(.system(size: 12))
                    .foregroundStyle(tone.secondaryTextColor)
            }
            Spacer()
            Button {
                viewModel.closeSettings()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title2)
                    .contentShape(Circle())
            }
            .buttonStyle(AuraPlainPressButtonStyle())
            .keyboardShortcut(.cancelAction)
            .help("Close Settings")
            .accessibilityLabel("Close Settings")
        }
    }

    private var headerDetail: String {
        switch selectedTab {
        case .general: return "Startup, full-screen apps and the Lock Screen"
        case .playback: return "Smoothness and how the wallpaper fits"
        case .effects: return "Layers drawn over the wallpaper"
        case .videos: return "Imported video optimization and disk space"
        }
    }

    private var generalSection: some View {
        SettingsSection(title: "General", systemImage: "switch.2") {
            SettingsRow(title: "Launch at login",
                        detail: "Start AuraFlow and your wallpaper when you sign in.",
                        systemImage: "power") {
                SettingsSwitch(title: "Launch at login", isOn: viewModel.settingsAutostartEnabled) {
                    viewModel.toggleAutostart($0)
                }
            }
            .disabled(!viewModel.canToggleAutostart)
            .help("Automatically starts the configured wallpaper when you sign in to your Mac.")

            SettingsRow(title: "Pause for full-screen apps",
                        detail: "Saves power while an app window covers the desktop.",
                        systemImage: "pause.rectangle.fill") {
                SettingsSwitch(title: "Pause for full-screen apps", isOn: viewModel.settingsPauseOnFullscreenEnabled) {
                    viewModel.togglePauseOnFullscreen($0)
                }
            }
            .disabled(!viewModel.canTogglePauseOnFullscreen)
            .help("Pause wallpaper while any visible app window covers a display's working area, even behind another window. Resume when the desktop is uncovered.")

            SettingsRow(title: "Play on Lock Screen",
                        detail: "Show AuraFlow while your Mac is locked.",
                        systemImage: "lock.display", showsDivider: false) {
                SettingsSwitch(title: "Play AuraFlow on Lock Screen", isOn: viewModel.showOnLockScreenEnabled) {
                    viewModel.toggleShowOnLockScreen($0)
                }
            }
            .disabled(!viewModel.canToggleShowOnLockScreen)
        }
    }

    private var playbackSection: some View {
        SettingsSection(title: "Playback", systemImage: "play.rectangle") {
            SettingsRow(title: "Blend Interpolation",
                        detail: "Smooths videos below 60 fps by blending frames.",
                        systemImage: "sparkles.tv") {
                SettingsSwitch(title: "Blend Interpolation", isOn: viewModel.blendInterpolationEnabled) {
                    viewModel.toggleBlendInterpolation($0)
                }
            }
            .disabled(!viewModel.canToggleBlendInterpolation)
            .help(viewModel.blendInterpolationHelp)

            if viewModel.isPreparingBlendInterpolation {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Preparing blended video frames…")
                        .font(.system(size: 13))
                        .foregroundStyle(tone.secondaryTextColor)
                    Spacer()
                    Button("Cancel") { viewModel.cancelBlendInterpolation() }
                        .buttonStyle(AuraGlassButtonStyle(fillWidth: false))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .padding(.leading, 40)
            }

            SettingsRow(title: "Scaling",
                        detail: "How the wallpaper fits each screen.",
                        systemImage: "aspectratio.fill", showsDivider: false) {
                SettingsSegmentedControl(options: WallpaperScaleMode.allCases, selection: viewModel.settingsScaleMode,
                                         title: \.title) { viewModel.setScaleMode($0) }
                    .disabled(!viewModel.canToggleScaleMode)
                    .accessibilityLabel("Scale Algorithm")
            }
        }
    }

    private var optimizationSection: some View {
        let editable = viewModel.canChangeOptimizationSettings
        let enabled = viewModel.optimizationEnabled
        return SettingsSection(title: "Video Optimization", systemImage: "wand.and.stars") {
            SettingsRow(title: "Auto optimization",
                        detail: "Re-encodes newly imported local videos so they play lighter. Installed and terminal wallpapers stay as they are.",
                        systemImage: "wand.and.stars", showsDivider: enabled || viewModel.optimizationInProgress) {
                SettingsSwitch(title: "Enable Auto Optimization", isOn: enabled) {
                    viewModel.setOptimizationEnabled($0)
                }
            }
            .disabled(!editable)

            if enabled {
                SettingsRow(title: "Convert H.264 to HEVC",
                            detail: "Smaller files at the same quality.",
                            systemImage: "arrow.triangle.2.circlepath") {
                    SettingsSwitch(title: "H.264 → HEVC", isOn: viewModel.optimizationTranscodeH264ToHEVC) {
                        viewModel.setOptimizationTranscodeH264ToHEVC($0)
                    }
                }
                .disabled(!editable)

                SettingsRow(title: "Keep AV1 videos",
                            detail: "Plays AV1 as it is when this Mac decodes it in hardware.",
                            systemImage: "film") {
                    SettingsSwitch(title: "Keep AV1 (HW Decode)", isOn: viewModel.optimizationAllowAV1Passthrough) {
                        viewModel.setOptimizationAllowAV1Passthrough($0)
                    }
                }
                .disabled(!editable)

                SettingsRow(title: "Force AV1 encoding",
                            detail: UserFacingMessageFormatter.format(viewModel.optimizationHardwareAV1DecodeAvailable
                                ? "Uses software ffmpeg, because Macs have no AV1 hardware encoder. It can keep the CPU busy."
                                : "Unavailable: this Mac has no hardware AV1 decode, so AV1 videos would not play smoothly."),
                            systemImage: "cpu") {
                    SettingsSwitch(title: "Force AV1 Encode (Software)", isOn: viewModel.optimizationForceSoftwareAV1Encode) {
                        viewModel.setOptimizationForceSoftwareAV1Encode($0)
                    }
                }
                .disabled(!editable || !viewModel.optimizationHardwareAV1DecodeAvailable)

                SettingsRow(title: "Profile",
                            detail: "Quality keeps the full resolution; Balanced limits videos to 1080p.",
                            systemImage: "slider.horizontal.3",
                            showsDivider: viewModel.optimizationInProgress) {
                    SettingsSegmentedControl(options: OptimizationProfile.allCases, selection: viewModel.optimizationProfile,
                                             segmentWidth: 96, title: \.shortTitle) { viewModel.setOptimizationProfile($0) }
                        .disabled(!editable)
                        .accessibilityLabel("Optimization Profile")
                }
            }

            if viewModel.optimizationInProgress {
                VStack(alignment: .leading, spacing: 6) {
                    if let label = viewModel.optimizationLabel {
                        Text(UserFacingMessageFormatter.format(label))
                            .font(.system(size: 13))
                            .foregroundStyle(tone.secondaryTextColor)
                    }
                    ProgressView(value: viewModel.optimizationProgress)
                        .progressViewStyle(.linear)
                }
                .padding(12)
            }
        }
    }

    private var storageSection: some View {
        SettingsSection(title: "Storage", systemImage: "internaldrive") {
            SettingsRow(title: "Clear cache & downloads",
                        detail: "Deletes downloaded wallpapers and cached previews. A downloaded wallpaper that is playing stops.",
                        systemImage: "trash.fill", showsDivider: false) {
                Button("Clear…") { confirmsClearCache = true }
                    .buttonStyle(AuraGlassButtonStyle(fillWidth: false))
                    .accessibilityLabel("Clear Cache & Downloads")
            }
            .disabled(!viewModel.canClearCache)
        }
    }
}

extension OptimizationProfile {
    /// Fits the settings segment; `title` keeps the codec for other places.
    var shortTitle: String {
        switch self {
        case .quality: return "Quality"
        case .balanced: return "Balanced"
        }
    }
}

struct SettingsPopupContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct MonitoringPopupOverlay: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Color.black.opacity(colorScheme == .dark ? 0.42 : 0.28)
                .ignoresSafeArea()
                .onTapGesture {
                    viewModel.closeMonitoring()
                }

            MonitoringPopupCard(viewModel: viewModel)
                .frame(maxWidth: 620)
                .padding(.horizontal, 24)
                .transition(.asymmetric(insertion: .scale(scale: 0.94).combined(with: .opacity), removal: .opacity))
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.86), value: viewModel.isMonitoringOpen)
        .zIndex(60)
    }
}

struct MonitoringPopupCard: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.adaptiveGlassAppearance) private var adaptiveGlassAppearance

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Wallpaper Monitoring", systemImage: "chart.bar.xaxis")
                    .font(.headline.weight(.semibold))
                Spacer()
                Button {
                    viewModel.closeMonitoring()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                }
                .buttonStyle(AuraPlainPressButtonStyle())
            }

            Divider()

            if let snapshot = viewModel.monitoringSnapshot {
                let metrics = snapshot.metrics
                let cpu = metrics.cpu_percent.map { String(format: "%.1f%%", $0) } ?? "n/a"
                let memory = metrics.memory_mb.map { String(format: "%.1f MB", $0) } ?? "n/a"
                let virtualMemory = metrics.virtual_memory_mb.map { String(format: "%.1f MB", $0) } ?? "n/a"
                let threads = metrics.thread_count.map(String.init) ?? "n/a"
                let processCount = metrics.process_count ?? metrics.daemon_pids?.count ?? (metrics.pid == nil ? 0 : 1)
                let screens = metrics.health?.screens.map(String.init) ?? "n/a"
                let windows = metrics.health?.windows.map(String.init) ?? "n/a"
                let rate = metrics.health?.player_rate.map { String(format: "%.2fx", $0) } ?? "n/a"

                if let program = snapshot.terminalProgram {
                    MonitoringRow(label: "Wallpaper", value: "Terminal · \(program)")
                }
                MonitoringRow(label: snapshot.isTerminal ? "Agent PID" : "Daemon PID", value: metrics.pid.map(String.init) ?? "n/a")
                MonitoringRow(label: snapshot.isTerminal ? "Wallpaper Processes" : "Daemon Processes", value: "\(processCount)")
                MonitoringRow(label: "Running", value: metrics.running ? "Yes" : "No")
                MonitoringRow(label: "CPU", value: cpu)
                MonitoringRow(label: "Memory", value: memory)
                MonitoringRow(label: "Virtual Memory", value: virtualMemory)
                MonitoringRow(label: "Threads", value: threads)
                MonitoringRow(label: "Screens/Windows", value: "\(screens)/\(windows)")
                if snapshot.isTerminal {
                    if let health = snapshot.terminalHealth {
                        MonitoringRow(label: "Terminal Grid", value: "\(health.columns.map(String.init) ?? "n/a") × \(health.rows.map(String.init) ?? "n/a")")
                    }
                } else {
                    MonitoringRow(label: "Player Rate", value: rate)
                }

                if let reason = metrics.health?.reason, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(UserFacingMessageFormatter.format("Health: \(reason)"))
                        .font(.caption)
                        .foregroundStyle(adaptiveGlassAppearance.centerTextTone.secondaryTextColor)
                        .padding(.top, 4)
                }
            } else {
                Text("Collecting wallpaper metrics...")
                    .font(.caption)
                    .foregroundStyle(adaptiveGlassAppearance.centerTextTone.secondaryTextColor)
            }

            if let error = viewModel.monitoringErrorMessage {
                Text(UserFacingMessageFormatter.format(error))
                    .font(.caption)
                    .foregroundColor(.red)
            }

            HStack {
                Button {
                    viewModel.refreshMonitoring()
                } label: {
                    if viewModel.isMonitoringRefreshing {
                        Label("Refreshing…", systemImage: "arrow.clockwise")
                    } else {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(AuraGlassButtonStyle(fillWidth: false))
                .disabled(viewModel.isMonitoringRefreshing)

                Spacer()
            }
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 20)
        .foregroundStyle(adaptiveGlassAppearance.centerTextTone.primaryTextColor)
        .background(
            AuraGlassRoundedSurface(
                cornerRadius: 18,
                material: .clear,
                alphaMultiplier: adaptiveGlassAppearance.centerGlassAlpha,
                protectionOverlayOpacity: adaptiveGlassAppearance.centerProtectionOverlayOpacity,
                protectionOverlayColor: adaptiveGlassAppearance.centerTextTone.contrastSurfaceColor
            )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1.0)
        )
        .background(AuraPanelShadow(cornerRadius: 18, opacity: 0.30, radius: 14, y: 8))
        .environment(\.colorScheme, adaptiveGlassAppearance.centerTextTone.glassColorScheme)
    }
}

struct MonitoringRow: View {
    let label: String
    let value: String
    @Environment(\.adaptiveGlassAppearance) private var adaptiveGlassAppearance

    var body: some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(adaptiveGlassAppearance.centerTextTone.secondaryTextColor)
            Spacer()
            Text(value)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
        }
    }
}

struct DownloadedWallpapersOverlay: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Color.black.opacity(colorScheme == .dark ? 0.42 : 0.28)
                .ignoresSafeArea()
                .onTapGesture {
                    viewModel.closeDownloadedWallpapers()
                }

            DownloadedWallpapersCard(viewModel: viewModel)
                .frame(maxWidth: 760)
                .padding(.horizontal, 24)
                .transition(
                    .asymmetric(
                        insertion: .scale(scale: 0.94).combined(with: .opacity),
                        removal: .opacity
                    )
                )
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.86), value: viewModel.isDownloadedWallpapersOpen)
        .zIndex(70)
    }
}

struct DownloadedWallpapersCard: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.adaptiveGlassAppearance) private var adaptiveGlassAppearance

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            WallpaperEngineLibrarySwitch(model: viewModel.wallpaperEngine)
            HStack {
                Label("Downloaded Wallpapers", systemImage: "arrow.down.circle.fill")
                    .font(.headline.weight(.semibold))
                Spacer()
                Text("\(viewModel.wallpaperEngine.libraryIsSelected ? viewModel.wallpaperEngine.libraryCount : viewModel.catalogViewModel.visibleDownloadedWallpapers.count)")
                    .font(.caption)
                    .foregroundStyle(adaptiveGlassAppearance.centerTextTone.secondaryTextColor)
                Button {
                    viewModel.closeDownloadedWallpapers()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                }
                .buttonStyle(AuraPlainPressButtonStyle())
            }

            Divider()

            if viewModel.wallpaperEngine.libraryIsSelected {
                WallpaperEngineLibraryRows(model: viewModel.wallpaperEngine)
            } else if viewModel.catalogViewModel.visibleDownloadedWallpapers.isEmpty {
                Text(UserFacingMessageFormatter.format(
                    "No downloaded wallpapers yet. Use Download to Preview in the catalog."
                ))
                    .font(.caption)
                    .foregroundStyle(adaptiveGlassAppearance.centerTextTone.secondaryTextColor)
            } else {
                DownloadedWallpaperRows(wallpapers: viewModel.catalogViewModel.visibleDownloadedWallpapers,
                    viewModel: viewModel).equatable()
            }
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 20)
        .foregroundStyle(adaptiveGlassAppearance.centerTextTone.primaryTextColor)
        .background(
            AuraGlassRoundedSurface(
                cornerRadius: 18,
                material: .clear,
                alphaMultiplier: adaptiveGlassAppearance.centerGlassAlpha,
                protectionOverlayOpacity: adaptiveGlassAppearance.centerProtectionOverlayOpacity,
                protectionOverlayColor: adaptiveGlassAppearance.centerTextTone.contrastSurfaceColor
            )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1.0)
        )
        .background(AuraPanelShadow(cornerRadius: 18, opacity: 0.30, radius: 14, y: 8))
        .environment(\.colorScheme, adaptiveGlassAppearance.centerTextTone.glassColorScheme)
    }
}

/// Runtime status changes do not invalidate every downloaded row while scrolling.
struct DownloadedWallpaperRow: View, Equatable {
    let wallpaper: DownloadedCatalogWallpaper
    let viewModel: AppViewModel
    @Environment(\.adaptiveGlassAppearance) private var adaptiveGlassAppearance

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.wallpaper == rhs.wallpaper && lhs.viewModel === rhs.viewModel
    }

    var body: some View {
        HStack(spacing: 12) {
            CatalogPreviewImage(
                url: wallpaper.effectivePreviewURL,
                title: wallpaper.title,
                referer: wallpaper.sourcePageURL
            )
            .frame(width: 140, height: 80)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(wallpaper.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text("\(wallpaper.category) • \(wallpaper.attribution)")
                    .font(.caption)
                    .foregroundStyle(adaptiveGlassAppearance.centerTextTone.secondaryTextColor)
                CatalogWallpaperAudioBadge(id: wallpaper.wallpaperID, metadata: viewModel.catalogAudioMetadata)
                Text(wallpaper.localURL.lastPathComponent)
                    .font(.caption2)
                    .foregroundStyle(adaptiveGlassAppearance.centerTextTone.secondaryTextColor)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 10)

            VStack(spacing: 6) {
                Button {
                    viewModel.applyDownloadedCatalogWallpaper(wallpaper)
                } label: {
                    Label("Preview", systemImage: "play.rectangle")
                }
                .buttonStyle(AuraGlassButtonStyle(fillWidth: true))

                Button {
                    viewModel.revealDownloadedCatalogWallpaperInFinder(wallpaper)
                } label: {
                    Label("Open in Finder", systemImage: "folder")
                }
                .buttonStyle(AuraGlassButtonStyle(fillWidth: true))
            }
            .frame(width: 142)
        }
        .padding(8)
        .modifier(AuraGlassInsetCardModifier())
        .task(id: wallpaper.localURL) {
            // A row crossed by a fast scroll should not open a media asset.
            do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
            await viewModel.catalogAudioMetadata.inspectLocal(id: wallpaper.wallpaperID, url: wallpaper.localURL,
                source: wallpaper.sourcePageURL?.absoluteString ?? wallpaper.wallpaperID)
        }
    }
}

/// Keep the lazy container itself stable across unrelated runtime publications.
struct DownloadedWallpaperRows: View, Equatable {
    let wallpapers: [DownloadedCatalogWallpaper]
    let viewModel: AppViewModel

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.wallpapers == rhs.wallpapers && lhs.viewModel === rhs.viewModel
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(wallpapers) { wallpaper in
                    DownloadedWallpaperRow(wallpaper: wallpaper, viewModel: viewModel).equatable()
                }
            }
        }
        .frame(maxHeight: 360)
    }
}

struct WallpaperCatalogView: View {
    let viewModel: AppViewModel
    let isCompactLayout: Bool
    @ObservedObject private var catalogViewModel: CatalogViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.adaptiveGlassAppearance) private var adaptiveGlassAppearance

    init(viewModel: AppViewModel, isCompactLayout: Bool) {
        self.viewModel = viewModel
        self.isCompactLayout = isCompactLayout
        _catalogViewModel = ObservedObject(wrappedValue: viewModel.catalogViewModel)
    }

    private var isDetailOpened: Bool {
        catalogViewModel.selectedWallpaper != nil
    }

    private var detailBottomTrim: CGFloat {
        isCompactLayout ? 18 : 20
    }

    private var catalogCountText: String {
        let filteredCount = catalogViewModel.filteredWallpapers.count
        let query = catalogViewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            return "\(filteredCount)"
        }
        if catalogViewModel.showsMusicOnly { return "\(filteredCount)\(catalogViewModel.canLoadMore ? "+" : "") Music" }
        if let selectedGroup = catalogViewModel.selectedGroup {
            let groupCount = catalogViewModel.count(in: selectedGroup)
            let moreSuffix = selectedGroup == .anime && catalogViewModel.hasMoreWallpapers ? "+" : ""
            guard filteredCount != groupCount else {
                return "\(groupCount)\(moreSuffix) \(selectedGroup.title)"
            }
            return "\(filteredCount)/\(groupCount)\(moreSuffix) \(selectedGroup.title)"
        }

        let totalCount = catalogViewModel.wallpapers.count
        let moreSuffix = catalogViewModel.hasMoreWallpapers ? "+" : ""
        guard filteredCount != totalCount else { return "\(totalCount)\(moreSuffix)" }
        return "\(filteredCount)/\(totalCount)\(moreSuffix)"
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            catalogBrowser
                .opacity(isDetailOpened ? 0 : 1)
                .allowsHitTesting(!isDetailOpened)
                .accessibilityHidden(isDetailOpened)

            if let wallpaper = catalogViewModel.selectedWallpaper {
                WallpaperCatalogDetailView(
                    viewModel: viewModel,
                    wallpaper: wallpaper,
                    isCompactLayout: isCompactLayout
                )
                .zIndex(0)
            }
        }
        .padding(
            .vertical,
            isDetailOpened ? (isCompactLayout ? 8 : 10) : 14
        )
        .padding(.horizontal, isDetailOpened && isCompactLayout ? 16 : 18)
        .frame(
            maxWidth: .infinity,
            maxHeight: isDetailOpened
                ? (isCompactLayout ? 300 : 350) - detailBottomTrim
                : 320,
            alignment: .topLeading
        )
        .background {
            AuraGlassRoundedSurface(
                cornerRadius: 14,
                material: .clear,
                alphaMultiplier: adaptiveGlassAppearance.bottomGlassAlpha,
                protectionOverlayOpacity: adaptiveGlassAppearance.bottomProtectionOverlayOpacity,
                protectionOverlayColor: adaptiveGlassAppearance.bottomTextTone.contrastSurfaceColor
            )
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1.0)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .background(AuraPanelShadow(cornerRadius: 14, opacity: 0.26, radius: 12, y: 7))
        .environment(\.colorScheme, adaptiveGlassAppearance.bottomTextTone.glassColorScheme)
    }

    private var catalogBrowser: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Button {
                    viewModel.navigateBackFromCatalog()
                } label: {
                    Label("Close", systemImage: "xmark")
                }
                .buttonStyle(AuraGlassButtonStyle(fillWidth: false))
                .keyboardShortcut(.escape, modifiers: [])

                Text("Wallpaper Catalog")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(adaptiveGlassAppearance.bottomTextTone.primaryTextColor)

                Spacer()

                if catalogViewModel.isRefreshing || catalogViewModel.isSearching {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(catalogCountText)
                    .font(.caption2)
                    .foregroundStyle(adaptiveGlassAppearance.bottomTextTone.secondaryTextColor)
            }
            .zIndex(10)

            if catalogViewModel.downloadID != nil {
                CatalogDownloadProgressView(viewModel: viewModel)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    HStack(spacing: 10) { catalogGroupFilterButtons }.fixedSize()
                    Spacer(minLength: 8)
                    catalogSearchField.frame(minWidth: 130)
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) { catalogGroupFilterButtons }
                    catalogSearchField
                }
            }
            .zIndex(9)

            WallpaperCatalogGridView(
                viewModel: viewModel,
                catalogViewModel: catalogViewModel
            )
            .zIndex(0)
        }
    }

    private var catalogSearchField: some View {
        AuraCatalogSearchField(
            text: Binding(
                get: { catalogViewModel.searchText },
                set: { viewModel.catalogSearchText = $0 }
            ),
            placeholder: "Search catalog",
            accessibilityLabel: "Search catalog"
        )
    }

    @ViewBuilder
    private var catalogGroupFilterButtons: some View {
        ForEach(CatalogWallpaperGroup.allCases) { group in
            CatalogGroupFilterButton(
                group: group,
                count: catalogViewModel.count(in: group),
                isSelected: catalogViewModel.selectedGroup == group
            ) {
                viewModel.toggleCatalogGroup(group)
            }
        }

        Button {
            viewModel.toggleCatalogMusic()
        } label: {
            Label("Music", systemImage: "music.note")
                .font(.caption2.weight(.semibold)).lineLimit(1)
        }
        .buttonStyle(AuraPanelButtonStyle(fillWidth: false, emphasized: catalogViewModel.showsMusicOnly,
            selected: catalogViewModel.showsMusicOnly, region: .center))
        .accessibilityLabel("Music wallpapers")
        .accessibilityValue(catalogViewModel.showsMusicOnly ? "Selected, \(catalogViewModel.musicCount)" : "\(catalogViewModel.musicCount)")
        .accessibilityIdentifier("catalog.music")

        Button {
            viewModel.resetCatalogFilters()
        } label: {
            Image(systemName: "arrow.counterclockwise")
                .font(.caption2.weight(.semibold))
        }
        .buttonStyle(AuraPanelButtonStyle(fillWidth: false, region: .center))
        .help("Reset search and category, then scroll to top")
        .accessibilityLabel("Reset catalog and scroll to top")
    }
}

struct CatalogGroupFilterButton: View {
    let group: CatalogWallpaperGroup
    let count: Int
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: group.systemImage)
                    .font(.caption2.weight(.semibold))
                Text(group.title)
                    .lineLimit(1)
            }
            .font(.caption2.weight(.semibold))
        }
        .buttonStyle(
            AuraPanelButtonStyle(
                fillWidth: false,
                emphasized: isSelected,
                selected: isSelected,
                region: .center
            )
        )
        .accessibilityLabel("\(group.title) wallpapers")
        .accessibilityValue(isSelected ? "Selected, \(count)" : "\(count)")
    }
}

struct WallpaperCatalogDetailView: View {
    @ObservedObject var viewModel: AppViewModel
    let wallpaper: CatalogWallpaper
    let isCompactLayout: Bool
    @Environment(\.adaptiveGlassAppearance) private var adaptiveGlassAppearance
    @State private var resolvedMedia: CatalogResolvedMedia?
    @StateObject private var mediaPreviewModel: CatalogDetailMediaPreviewModel

    init(
        viewModel: AppViewModel,
        wallpaper: CatalogWallpaper,
        isCompactLayout: Bool
    ) {
        self.viewModel = viewModel
        self.wallpaper = wallpaper
        self.isCompactLayout = isCompactLayout
        _mediaPreviewModel = StateObject(
            wrappedValue: CatalogDetailMediaPreviewModel(
                pipeline: viewModel.catalogPreviewPipeline
            )
        )
    }

    var body: some View {
        GeometryReader { geometry in
            let spacing: CGFloat = isCompactLayout ? 12 : 14
            let minimumSidebarWidth: CGFloat = isCompactLayout ? 240 : 270
            let fittedPreviewWidth = geometry.size.height * 16.0 / 9.0
            let adaptiveSidebarWidth = geometry.size.width
                - spacing
                - fittedPreviewWidth
            let sidebarWidth = min(
                max(minimumSidebarWidth, adaptiveSidebarWidth),
                geometry.size.width * 0.45
            )
            let previewWidth = max(0, geometry.size.width - sidebarWidth - spacing)
            let previewHeight = min(geometry.size.height, previewWidth * 9.0 / 16.0)
            let previewVerticalInset = max(0, (geometry.size.height - previewHeight) / 2.0)

            HStack(alignment: .top, spacing: spacing) {
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        viewModel.navigateBackFromCatalog()
                    } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                    .buttonStyle(AuraGlassButtonStyle(fillWidth: false))
                    .keyboardShortcut(.escape, modifiers: [])
                    .zIndex(10)

                    VStack(alignment: .leading, spacing: isCompactLayout ? 6 : 8) {
                        Text(wallpaper.title)
                            .font(
                                isCompactLayout
                                    ? .headline.weight(.semibold)
                                    : .title3.weight(.semibold)
                            )
                            .foregroundStyle(adaptiveGlassAppearance.bottomTextTone.primaryTextColor)
                            .lineLimit(isCompactLayout ? 2 : 3)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        Text(wallpaper.category)
                            .font(.body.weight(.medium))
                            .foregroundStyle(adaptiveGlassAppearance.bottomTextTone.secondaryTextColor)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if viewModel.catalogAudioMetadata.audio[wallpaper.id] == true { WallpaperAudioBadge() }

                        Text(resolutionSummary ?? " ")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(adaptiveGlassAppearance.bottomTextTone.secondaryTextColor)
                            .lineLimit(1)

                        Text(mediaSummary)
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(adaptiveGlassAppearance.bottomTextTone.secondaryTextColor)
                            .lineLimit(1)

                        if let track = CatalogSoundtracks.track(wallpaper.soundtrackID) {
                            Link("Music: \(track.title) · \(track.author) · CC0", destination: track.page)
                                .font(.subheadline)
                                .foregroundStyle(adaptiveGlassAppearance.bottomTextTone.secondaryTextColor)
                                .lineLimit(2)
                        }
                        Text("by \(wallpaper.attribution)")
                            .font(.subheadline)
                            .foregroundStyle(adaptiveGlassAppearance.bottomTextTone.secondaryTextColor)
                            .lineLimit(1)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                    .padding(.top, isCompactLayout ? 12 : 16)

                    Spacer(minLength: isCompactLayout ? 8 : 10)

                    if viewModel.catalogDownloadID != nil {
                        CatalogDownloadProgressView(viewModel: viewModel)
                    } else {
                        HStack(spacing: 8) {
                            Button {
                                // The preview keeps playing while the wallpaper downloads.
                                viewModel.applyCatalogWallpaper(wallpaper)
                            } label: {
                                Text("Download")
                            }
                            .buttonStyle(AuraGlassButtonStyle(fillWidth: true, compact: isCompactLayout))
                            .frame(maxWidth: .infinity)
                            .disabled(!viewModel.canDownloadCatalogWallpaper)

                            if let sourceURL = wallpaper.sourcePageURL {
                                Button {
                                    NSWorkspace.shared.open(sourceURL)
                                } label: {
                                    Image(systemName: "link")
                                }
                                .accessibilityLabel("Open Source")
                                .help("Open Source")
                                .buttonStyle(AuraGlassButtonStyle(fillWidth: false, compact: isCompactLayout))
                                .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.top, isCompactLayout ? 2 : 4)
                .padding(.bottom, previewVerticalInset)
                .frame(width: sidebarWidth)
                .frame(maxHeight: .infinity, alignment: .top)

                CatalogDetailMediaPreview(wallpaper: wallpaper, model: mediaPreviewModel)
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .layoutPriority(1)
            }
        }
        .frame(
            maxWidth: .infinity,
            minHeight: isCompactLayout ? 230 : 260,
            maxHeight: isCompactLayout ? 280 : 320
        )
        .task(id: wallpaper.id) {
            resolvedMedia = nil
            guard let media = try? await viewModel.catalogPreviewPipeline
                .resolvedMediaForForegroundDownload(wallpaper)
            else {
                return
            }
            resolvedMedia = media
            if let enriched = try? await viewModel.catalogPreviewPipeline
                .enrichResolvedMediaForDisplay(
                    wallpaper,
                    resolvedMedia: media
                ),
               !Task.isCancelled {
                resolvedMedia = enriched
            }
        }
        .task(id: "audio-\(wallpaper.id)") {
            await viewModel.catalogAudioMetadata.inspect(wallpaper,
                localURL: viewModel.downloadedCatalogWallpapers.first { $0.wallpaperID == wallpaper.id }?.localURL)
        }
    }

    private var preferredOriginalSource: CatalogVideoSource? {
        let resolvedSources = resolvedMedia?.originalSources ?? []
        let candidates = resolvedSources.isEmpty ? wallpaper.sources : resolvedSources
        return candidates.max {
            ($0.width * $0.height) < ($1.width * $1.height)
        }
    }

    private var resolutionSummary: String? {
        guard let source = preferredOriginalSource,
              source.width > 0,
              source.height > 0 else {
            return nil
        }
        var parts = ["\(source.width)×\(source.height)"]
        if let framesPerSecond = resolvedMedia?.framesPerSecond,
           framesPerSecond > 0 {
            parts.append("\(Self.compactNumber(framesPerSecond)) FPS")
        }
        return parts.joined(separator: "   ")
    }

    private var mediaSummary: String {
        var parts = [mediaKind]
        if let fileSizeMB = resolvedMedia?.fileSizeMB,
           fileSizeMB > 0 {
            parts.append("\(Self.compactNumber(fileSizeMB)) MB")
        }
        return parts.joined(separator: "   ")
    }

    private var mediaKind: String {
        let imageExtensions: Set<String> = [
            "bmp", "gif", "heic", "heif", "jpeg", "jpg", "png", "tif", "tiff", "webp",
        ]
        guard let source = preferredOriginalSource else { return "Video" }
        return imageExtensions.contains(source.url.pathExtension.lowercased()) ? "Image" : "Video"
    }

    private static func compactNumber(_ value: Double) -> String {
        value.rounded() == value
            ? String(Int(value))
            : String(format: "%.1f", value)
    }
}

private struct CatalogDownloadProgressView: View {
    let viewModel: AppViewModel
    @ObservedObject private var catalog: CatalogViewModel
    @Environment(\.adaptiveGlassAppearance) private var appearance

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        _catalog = ObservedObject(wrappedValue: viewModel.catalogViewModel)
    }

    var body: some View {
        let progress = catalog.downloadProgress ?? .init()
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(progress.label)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(appearance.bottomTextTone.primaryTextColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityIdentifier("catalog.downloadProgress")
                Spacer(minLength: 0)
                Button("Cancel") { viewModel.cancelCatalogDownload() }
                    .buttonStyle(AuraGlassButtonStyle(fillWidth: false, compact: true))
                    .disabled(catalog.isDownloadCancelling)
                    .accessibilityIdentifier("catalog.cancelDownload")
            }
            if let fraction = progress.fraction {
                ProgressView(value: fraction)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CatalogDetailMediaPreview: View {
    let wallpaper: CatalogWallpaper
    @ObservedObject var model: CatalogDetailMediaPreviewModel
    @Environment(\.adaptiveGlassAppearance) private var adaptiveGlassAppearance

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.black.opacity(0.72)

            if let player = model.player {
                VideoPreview(player: player, videoGravity: .resizeAspectFill)
            }

            if let streamingVideoURL = model.streamingVideoURL {
                CatalogStreamingVideoPreview(
                    url: streamingVideoURL,
                    referer: wallpaper.sourcePageURL,
                    onStarted: {
                        model.streamingPreviewDidStart(url: streamingVideoURL)
                    },
                    onFailed: {
                        model.streamingPreviewDidFail(url: streamingVideoURL, wallpaper: wallpaper)
                    }
                )
            }

            CatalogPreviewImage(
                url: model.imageURL ?? wallpaper.previewImageURL,
                title: wallpaper.title,
                referer: wallpaper.sourcePageURL,
                contentMode: .fit,
                fallbackURL: wallpaper.previewImageURL
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(model.isVideoVisible ? 0 : 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(adaptiveGlassAppearance.bottomTextTone.primaryTextColor.opacity(0.14), lineWidth: 1)
        )
        .task(id: wallpaper.id) {
            await model.load(wallpaper)
        }
        .onDisappear {
            model.stop()
        }
    }
}

struct SpeedOverlay: View {
    @ObservedObject var viewModel: AppViewModel
    @Binding var isAdjustingSpeed: Bool
    let availableWidth: CGFloat
    var widthOverride: CGFloat? = nil
    @Environment(\.adaptiveGlassAppearance) private var adaptiveGlassAppearance

    private var pillWidth: CGFloat {
        widthOverride ?? WallpaperPlaybackOverlayLayout.width(available: availableWidth, includesVolume: false)
    }

    private var compactControlSize: ControlSize {
        availableWidth < 900 ? .small : .regular
    }

    var body: some View {
        HStack(spacing: 4) {
            Label("Speed", systemImage: "speedometer")
                .labelStyle(.titleAndIcon)
                .font(.body.weight(.semibold))
                .foregroundStyle(adaptiveGlassAppearance.topTextTone.primaryTextColor)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            AuraLegacySpeedSlider(
                value: viewModel.previewSpeedControlValue,
                range: viewModel.previewSpeedRange,
                step: viewModel.previewSpeedStep,
                onValueChanged: { newValue in
                    viewModel.setPreviewPlaybackSpeed(newValue)
                },
                onEditingChanged: { editing in
                    isAdjustingSpeed = editing
                    viewModel.setSpeedEditing(editing)
                    if !editing {
                        viewModel.updateSpeed(viewModel.previewSpeedControlValue)
                    }
                }
            )
            .frame(maxWidth: .infinity)

            Text(viewModel.previewSpeedLabel)
                .font(.body.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(adaptiveGlassAppearance.topTextTone.secondaryTextColor)
                .lineLimit(1)
                .frame(minWidth: 32, alignment: .trailing)
        }
        .controlSize(compactControlSize)
        .padding(.vertical, WallpaperPlaybackOverlayLayout.verticalPadding)
        .padding(.horizontal, WallpaperPlaybackOverlayLayout.horizontalPadding)
        .frame(width: pillWidth)
        .modifier(WallpaperPlaybackPillGlass())
    }

}

struct VideoPreview: NSViewRepresentable {
    let player: AVPlayer?
    let videoGravity: AVLayerVideoGravity
    var onReadyForDisplayChange: ((Bool) -> Void)? = nil

    func makeNSView(context: Context) -> AuraPreviewPlayerView {
        let view = AuraPreviewPlayerView()
        view.update(
            player: player,
            videoGravity: videoGravity,
            onReadyForDisplayChange: onReadyForDisplayChange
        )
        return view
    }

    func updateNSView(_ nsView: AuraPreviewPlayerView, context: Context) {
        nsView.update(
            player: player,
            videoGravity: videoGravity,
            onReadyForDisplayChange: onReadyForDisplayChange
        )
    }
}

final class AuraPreviewPlayerView: NSView {
    override var isOpaque: Bool {
        false
    }

    private var readyForDisplayObservation: NSKeyValueObservation?
    private var readyForDisplayHandler: ((Bool) -> Void)?

    private var playerLayer: AVPlayerLayer {
        guard let layer = self.layer as? AVPlayerLayer else {
            let fallback = AVPlayerLayer()
            self.layer = fallback
            return fallback
        }
        return layer
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    override func makeBackingLayer() -> CALayer {
        AVPlayerLayer()
    }

    private func commonInit() {
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        playerLayer.backgroundColor = NSColor.clear.cgColor
        playerLayer.needsDisplayOnBoundsChange = false
    }

    func update(
        player: AVPlayer?,
        videoGravity: AVLayerVideoGravity,
        onReadyForDisplayChange: ((Bool) -> Void)? = nil
    ) {
        readyForDisplayHandler = onReadyForDisplayChange
        if playerLayer.player !== player {
            readyForDisplayObservation?.invalidate()
            readyForDisplayObservation = nil
            onReadyForDisplayChange?(false)
            playerLayer.player = player
            if player != nil {
                readyForDisplayObservation = playerLayer.observe(
                    \.isReadyForDisplay,
                    options: [.initial, .new]
                ) { [weak self] layer, _ in
                    let ready = layer.isReadyForDisplay
                    DispatchQueue.main.async { [weak self] in
                        self?.readyForDisplayHandler?(ready)
                    }
                }
            }
        }
        if playerLayer.videoGravity != videoGravity {
            playerLayer.videoGravity = videoGravity
        }
    }

    deinit {
        readyForDisplayObservation?.invalidate()
    }
}

struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode
    var state: NSVisualEffectView.State

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        view.isEmphasized = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
    }
}

struct DisabledOverlay: View {
    @Environment(\.adaptiveGlassAppearance) private var adaptiveGlassAppearance
    let message: String

    var body: some View {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
            .fill(Color.black.opacity(0.5))
            .overlay(
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.title3.weight(.semibold))
                    Text(message)
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(adaptiveGlassAppearance.centerTextTone.primaryTextColor)
                }
                .padding(14)
            )
    }
}

struct AuraPanelButtonStyle: ButtonStyle {
    enum Region {
        case bottom
        case center
    }

    var fillWidth = true
    var emphasized = false
    var selected = false
    var region: Region = .bottom
    var height: CGFloat? = nil
    var horizontalPadding: CGFloat? = nil
    var cornerRadius: CGFloat = 10
    /// The panel's main action: accent-tinted glass with white text.
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        AuraPanelButton(
            configuration: configuration,
            fillWidth: fillWidth,
            emphasized: emphasized,
            prominent: prominent,
            selected: selected,
            region: region,
            height: height,
            horizontalPadding: horizontalPadding,
            cornerRadius: cornerRadius
        )
    }
}

private struct AuraPanelButton: View {
    let configuration: ButtonStyle.Configuration
    let fillWidth: Bool
    let emphasized: Bool
    let prominent: Bool
    let selected: Bool
    let region: AuraPanelButtonStyle.Region
    let height: CGFloat?
    let horizontalPadding: CGFloat?
    let cornerRadius: CGFloat

    @Environment(\.adaptiveGlassAppearance) private var adaptiveGlassAppearance
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    private var usesNativeLiquidGlass: Bool {
        if #available(macOS 26.0, *) {
            return true
        }
        return false
    }

    private var baseSurfaceOpacity: CGFloat {
        guard isEnabled else { return 0.028 }
        if configuration.isPressed {
            return usesNativeLiquidGlass ? 0.12 : 0.10
        }
        if isHovering {
            return usesNativeLiquidGlass ? 0.095 : 0.085
        }
        return usesNativeLiquidGlass ? 0.055 : 0.05
    }

    private var protectionOpacity: CGFloat {
        let adaptive = boundedAdaptiveSurfaceProtectionOpacity(
            adaptiveProtectionOpacity
        )
        return (usesNativeLiquidGlass ? 0.035 : 0.10) + adaptive
    }

    private var topHighlightOpacity: CGFloat {
        guard isEnabled else { return 0.035 }
        let adaptive = region == .bottom
            ? adaptiveGlassAppearance.bottomButtonHighlightOpacity
            : max(0.012, 0.055 - (0.050 * adaptiveGlassAppearance.centerProtectionOverlayOpacity))
        return min(0.22, (usesNativeLiquidGlass ? 0.105 : 0.075) + adaptive)
    }

    private var adaptiveProtectionOpacity: CGFloat {
        switch region {
        case .bottom:
            return adaptiveGlassAppearance.bottomButtonProtectionOpacity
        case .center:
            return adaptiveGlassAppearance.centerProtectionOverlayOpacity
        }
    }

    private var labelColor: Color {
        let tone = adaptiveGlassAppearance.bottomTextTone
        guard isEnabled else { return tone.disabledTextColor }
        if prominent { return .white.opacity(configuration.isPressed ? 0.92 : 1.0) }
        if !fillWidth {
            let crispColor: Color = tone == .dark ? .black : .white
            return crispColor.opacity(configuration.isPressed ? 0.94 : 1.0)
        }
        return tone.primaryTextColor.opacity(configuration.isPressed ? 0.96 : 1.0)
    }

    private var textTone: AdaptiveTextTone {
        adaptiveGlassAppearance.bottomTextTone
    }

    @ViewBuilder
    private var labelContent: some View {
        if fillWidth {
            configuration.label
                .frame(maxWidth: .infinity, alignment: .center)
        } else {
            configuration.label
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    var body: some View {
        labelContent
            .font(fillWidth ? .body.weight(.semibold) : .caption2.weight(.semibold))
            .foregroundStyle(labelColor)
            .shadow(
                color: adaptiveGlassAppearance.bottomTextTone.textShadowColor.opacity(
                    fillWidth && isEnabled ? 1.0 : 0.0
                ),
                radius: fillWidth ? 1 : 0,
                x: 0,
                y: 1
            )
            .padding(.vertical, fillWidth ? 3 : 6)
            .padding(.horizontal, horizontalPadding ?? (fillWidth ? 12 : 9))
            .frame(height: height)
            .background {
                ZStack {
                    #if compiler(>=6.2)
                    if !isEnabled {
                        shape.fill(textTone.disabledControlSurfaceColor)
                    } else if prominent {
                        if #available(macOS 26.0, *) {
                            shape
                                .fill(Color.clear)
                                .glassEffect(.clear.tint(Color.accentColor.opacity(0.62)).interactive(), in: shape)
                        } else {
                            shape.fill(Color.accentColor.opacity(0.82))
                        }
                        shape.fill(Color.black.opacity(configuration.isPressed ? 0.14 : (isHovering ? 0.0 : 0.06)))
                    } else if #available(macOS 26.0, *) {
                        shape
                            .fill(Color.clear)
                            .glassEffect(.clear.interactive(), in: shape)
                        shape.fill(
                            textTone.contrastSurfaceColor.opacity(
                                AuraControlSurfaceMetrics.nativeProtectionOpacity(
                                    tone: textTone,
                                    adaptiveProtection: adaptiveProtectionOpacity,
                                    isPressed: configuration.isPressed,
                                    isSelected: selected,
                                    isEmphasized: emphasized
                                )
                            )
                        )
                    } else {
                        shape.fill(textTone.contrastSurfaceColor.opacity(protectionOpacity))
                        shape.fill(textTone.contrastHighlightColor.opacity(baseSurfaceOpacity))
                        LinearGradient(
                            colors: [
                                textTone.contrastHighlightColor.opacity(topHighlightOpacity),
                                textTone.contrastHighlightColor.opacity(isEnabled ? 0.045 : 0.018),
                                textTone.contrastSurfaceColor.opacity(isEnabled ? 0.035 : 0.06),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .clipShape(shape)
                    }
                    #else
                    if !isEnabled {
                        shape.fill(textTone.disabledControlSurfaceColor)
                    } else if prominent {
                        shape.fill(Color.accentColor.opacity(configuration.isPressed ? 0.92 : 0.82))
                    } else {
                        shape.fill(textTone.contrastSurfaceColor.opacity(protectionOpacity))
                        shape.fill(textTone.contrastHighlightColor.opacity(baseSurfaceOpacity))
                        LinearGradient(
                            colors: [
                                textTone.contrastHighlightColor.opacity(topHighlightOpacity),
                                textTone.contrastHighlightColor.opacity(0.045),
                                textTone.contrastSurfaceColor.opacity(0.035),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .clipShape(shape)
                    }
                    #endif
                }
            }
            .overlay {
                if #available(macOS 26.0, *) {
                    shape.strokeBorder(
                        adaptiveGlassAppearance.bottomTextTone.primaryTextColor.opacity(
                            isEnabled
                                ? (selected
                                    ? 0.28
                                    : (emphasized ? 0.22 : (isHovering ? 0.24 : 0.16)))
                                : 0.08
                        ),
                        lineWidth: 0.8
                    )
                } else {
                    shape.strokeBorder(
                        textTone.primaryTextColor.opacity(
                            isEnabled ? (isHovering ? 0.24 : 0.17) : 0.08
                        ),
                        lineWidth: 0.8
                    )
                }
            }
            .contentShape(shape)
            .clipShape(shape)
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .offset(y: configuration.isPressed ? 0.5 : 0)
            .onHover { hovering in
                isHovering = hovering
            }
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: isHovering)
    }
}

struct AuraGlassButtonStyle: ButtonStyle {
    enum Tone {
        case secondary
        case accent
        case destructive
    }

    var tone: Tone = .secondary
    var fillWidth = true
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        AuraGlassButton(
            configuration: configuration,
            tone: tone,
            fillWidth: fillWidth,
            compact: compact
        )
    }
}

struct AuraPlainPressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        AuraPlainPressButton(configuration: configuration)
    }
}

private struct AuraGlassButton: View {
    let configuration: ButtonStyle.Configuration
    let tone: AuraGlassButtonStyle.Tone
    let fillWidth: Bool
    let compact: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.adaptiveGlassAppearance) private var adaptiveGlassAppearance

    private var baseTint: Color {
        switch tone {
        case .secondary:
            return adaptiveGlassAppearance.centerTextTone.contrastHighlightColor
                .opacity(colorScheme == .dark ? 0.08 : 0.06)
        case .accent:
            return Color(red: 0.67, green: 0.28, blue: 0.78)
        case .destructive:
            return Color(red: 0.82, green: 0.28, blue: 0.40)
        }
    }

    private var tintOpacity: CGFloat {
        switch tone {
        case .secondary:
            return 0.22
        case .accent:
            return 0.66
        case .destructive:
            return 0.52
        }
    }

    private var borderOpacity: CGFloat {
        switch tone {
        case .secondary:
            return 0.16
        case .accent:
            return 0.40
        case .destructive:
            return 0.34
        }
    }

    private var backdropColor: Color {
        switch tone {
        case .secondary:
            return adaptiveGlassAppearance.centerTextTone.contrastSurfaceColor.opacity(
                colorScheme == .dark ? 0.24 : 0.20
            )
        case .accent:
            return Color.black.opacity(colorScheme == .dark ? 0.18 : 0.14)
        case .destructive:
            return Color.black.opacity(colorScheme == .dark ? 0.18 : 0.14)
        }
    }

    private var foregroundColor: Color {
        let textTone = adaptiveGlassAppearance.centerTextTone
        switch tone {
        case .secondary:
            return textTone.primaryTextColor
        case .accent, .destructive:
            return textTone.primaryTextColor.opacity(isEnabled ? 1.0 : 0.86)
        }
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
    }

    private var pressedOverlayColor: Color {
        adaptiveGlassAppearance.centerTextTone.contrastHighlightColor.opacity(
            configuration.isPressed ? 0.10 : 0.0
        )
    }

    @ViewBuilder
    private var labelContent: some View {
        if fillWidth {
            configuration.label
                .frame(maxWidth: .infinity, alignment: .center)
        } else {
            configuration.label
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var buttonContent: some View {
        labelContent
            .font(compact ? .subheadline.weight(.semibold) : .body.weight(.semibold))
            .foregroundStyle(foregroundColor)
            .shadow(
                color: adaptiveGlassAppearance.centerTextTone.textShadowColor.opacity(tone == .secondary ? 0.55 : 0.80),
                radius: 1,
                x: 0,
                y: 1
            )
            .padding(.vertical, compact ? 2 : 3)
            .padding(.horizontal, compact ? 10 : 12)
            .background {
                ZStack {
                    #if compiler(>=6.2)
                    if !isEnabled {
                        shape.fill(adaptiveGlassAppearance.centerTextTone.disabledControlSurfaceColor)
                    } else if #available(macOS 26.0, *) {
                        shape.fill(
                            adaptiveGlassAppearance.centerTextTone.contrastSurfaceColor.opacity(
                                min(
                                    0.34,
                                    0.045
                                        + (boundedAdaptiveSurfaceProtectionOpacity(
                                            adaptiveGlassAppearance.centerProtectionOverlayOpacity
                                        ) * 0.80)
                                        + (configuration.isPressed ? 0.025 : 0.0)
                                    )
                            )
                        )
                    } else {
                        shape.fill(backdropColor)
                        shape.fill(
                            baseTint.opacity(tintOpacity)
                        )
                        LinearGradient(
                            colors: [
                                adaptiveGlassAppearance.centerTextTone.contrastHighlightColor.opacity(0.12),
                                adaptiveGlassAppearance.centerTextTone.contrastHighlightColor.opacity(0.04),
                                adaptiveGlassAppearance.centerTextTone.contrastSurfaceColor.opacity(0.025),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .clipShape(shape)
                    }
                    #else
                    if !isEnabled {
                        shape.fill(adaptiveGlassAppearance.centerTextTone.disabledControlSurfaceColor)
                    } else {
                        shape.fill(backdropColor)
                        shape.fill(baseTint.opacity(tintOpacity))
                        LinearGradient(
                            colors: [
                                adaptiveGlassAppearance.centerTextTone.contrastHighlightColor.opacity(0.12),
                                adaptiveGlassAppearance.centerTextTone.contrastHighlightColor.opacity(0.04),
                                adaptiveGlassAppearance.centerTextTone.contrastSurfaceColor.opacity(0.025),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .clipShape(shape)
                    }
                    #endif
                    if isEnabled {
                        shape.fill(pressedOverlayColor)
                    }
                }
                .clipShape(shape)
            }
    }

    @ViewBuilder
    private var buttonSurface: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), isEnabled {
            // Glass must own the complete label. A separate background glass
            // view can sample the text, causing blurred or missing glyphs in
            // scrolling glass containers.
            buttonContent.glassEffect(.clear.interactive(), in: shape)
        } else {
            buttonContent
        }
        #else
        buttonContent
        #endif
    }

    var body: some View {
        buttonSurface
            .overlay {
                if #available(macOS 26.0, *) {
                    let opacity: CGFloat = tone == .secondary ? 0.16 : 0.24
                    shape.stroke(
                        adaptiveGlassAppearance.centerTextTone.primaryTextColor.opacity(
                            isEnabled ? opacity : 0.08
                        ),
                        lineWidth: 0.8
                    )
                } else {
                    shape.stroke(
                        adaptiveGlassAppearance.centerTextTone.primaryTextColor.opacity(
                            isEnabled ? borderOpacity : 0.08
                        ),
                        lineWidth: 1.0
                    )
                }
            }
            .clipShape(shape)
            .opacity(isEnabled ? 1.0 : 0.62)
            .scaleEffect(configuration.isPressed ? 0.965 : 1.0)
            .offset(y: configuration.isPressed ? 1 : 0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

private struct AuraPlainPressButton: View {
    let configuration: ButtonStyle.Configuration
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .opacity(isEnabled ? (configuration.isPressed ? 0.72 : 1.0) : 0.5)
            .scaleEffect(configuration.isPressed ? 0.94 : 1.0)
            .offset(y: configuration.isPressed ? 1 : 0)
            .shadow(
                color: Color.black.opacity(configuration.isPressed ? 0.18 : 0.0),
                radius: configuration.isPressed ? 2 : 0,
                x: 0,
                y: configuration.isPressed ? 1 : 0
            )
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

enum AuraSurfaceMaterial: Equatable {
    case regular
    case clear

    func forPreviewKind(_ kind: WallpaperPreviewKind) -> Self {
        // Video and terminal share the existing Liquid Glass material. Keep
        // the web preview's established regular backing independently.
        kind == .web ? .regular : self
    }
}

struct AuraGlassRoundedSurface: View {
    @Environment(\.wallpaperPreviewGlassKind) private var previewGlassKind
    @Environment(\.adaptiveGlassAppearance) private var terminalAppearance
    let cornerRadius: CGFloat
    var material: AuraSurfaceMaterial = .clear
    var washColor: Color = .clear
    var alphaMultiplier: CGFloat = 1.0
    var protectionOverlayOpacity: CGFloat = 0.0
    var protectionOverlayColor: Color = .black

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    var body: some View {
        let strength = min(max(Double(alphaMultiplier), 0), 1)
        let effectiveProtectionOpacity = boundedAdaptiveSurfaceProtectionOpacity(
            protectionOverlayOpacity
        )

        Group {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                shape
                    .fill(Color.clear)
                    .glassEffect(material.forPreviewKind(previewGlassKind).systemGlass, in: shape)
            } else {
                // SwiftUI Material maps to the efficient system visual-effect blur
                // used by macOS 13–15; no custom Core Image filters are involved.
                shape
                    .fill(material.forPreviewKind(previewGlassKind).legacyMaterial)
                    .opacity(strength)
            }
            #else
            shape
                .fill(material.forPreviewKind(previewGlassKind).legacyMaterial)
                .opacity(strength)
            #endif
        }
        .overlay {
            if washColor != .clear {
                shape.fill(washColor)
            }
        }
        .overlay {
            if effectiveProtectionOpacity > 0.001 {
                shape.fill(protectionOverlayColor.opacity(effectiveProtectionOpacity))
            }
        }
        .clipShape(shape)
        .transformEnvironment(\.colorScheme) { scheme in
            if previewGlassKind != .video {
                scheme = terminalAppearance.textTone == .dark ? .light : .dark
            }
        }
    }
}

private struct AuraGlassCapsuleSurface: View {
    @Environment(\.wallpaperPreviewGlassKind) private var previewGlassKind
    @Environment(\.adaptiveGlassAppearance) private var terminalAppearance
    var material: AuraSurfaceMaterial = .clear
    var washColor: Color = .clear
    var alphaMultiplier: CGFloat = 1.0
    var protectionOverlayOpacity: CGFloat = 0.0
    var protectionOverlayColor: Color = .black

    var body: some View {
        let shape = Capsule()
        let strength = min(max(Double(alphaMultiplier), 0), 1)
        let effectiveProtectionOpacity = boundedAdaptiveSurfaceProtectionOpacity(
            protectionOverlayOpacity
        )

        Group {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                shape
                    .fill(Color.clear)
                    .glassEffect(material.forPreviewKind(previewGlassKind).systemGlass, in: shape)
            } else {
                shape
                    .fill(material.forPreviewKind(previewGlassKind).legacyMaterial)
                    .opacity(strength)
            }
            #else
            shape
                .fill(material.forPreviewKind(previewGlassKind).legacyMaterial)
                .opacity(strength)
            #endif
        }
        .overlay {
            if washColor != .clear {
                shape.fill(washColor)
            }
        }
        .overlay {
            if effectiveProtectionOpacity > 0.001 {
                shape.fill(protectionOverlayColor.opacity(effectiveProtectionOpacity))
            }
        }
        .clipShape(shape)
        .transformEnvironment(\.colorScheme) { scheme in
            if previewGlassKind != .video {
                scheme = terminalAppearance.textTone == .dark ? .light : .dark
            }
        }
    }
}

private extension AuraSurfaceMaterial {
    var legacyMaterial: Material {
        switch self {
        case .regular:
            return .regularMaterial
        case .clear:
            return .ultraThinMaterial
        }
    }
}

#if compiler(>=6.2)
@available(macOS 26.0, *)
private extension AuraSurfaceMaterial {
    var systemGlass: Glass {
        switch self {
        case .regular:
            return .regular
        case .clear:
            return .clear
        }
    }
}
#endif

struct AuraGlassInsetCard: View {
    var cornerRadius: CGFloat = 10
    var emphasized: Bool = false
    @Environment(\.adaptiveGlassAppearance) private var adaptiveGlassAppearance

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let textTone = adaptiveGlassAppearance.centerTextTone
        let protectionOpacity = boundedAdaptiveSurfaceProtectionOpacity(
            adaptiveGlassAppearance.centerProtectionOverlayOpacity
        )

        ZStack {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                shape
                    .fill(Color.clear)
                    .glassEffect(.clear.interactive(), in: shape)
                shape.fill(
                    textTone.contrastSurfaceColor.opacity(
                        min(
                            0.34,
                            (emphasized ? 0.08 : 0.06)
                                + (protectionOpacity * 0.75)
                        )
                    )
                )
            } else {
                shape.fill(
                    textTone.contrastSurfaceColor.opacity(
                        min(
                            0.44,
                            (emphasized ? 0.30 : 0.22)
                                + (protectionOpacity * 0.30)
                        )
                    )
                )
            }
            #else
            shape.fill(
                textTone.contrastSurfaceColor.opacity(
                    min(
                        0.44,
                        (emphasized ? 0.30 : 0.22)
                            + (protectionOpacity * 0.30)
                    )
                )
            )
            #endif
            LinearGradient(
                colors: [
                    textTone.contrastHighlightColor.opacity(emphasized ? 0.10 : 0.065),
                    textTone.contrastHighlightColor.opacity(0.018),
                    textTone.contrastSurfaceColor.opacity(0.012),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .clipShape(shape)
        }
        .overlay(
            shape
                .stroke(textTone.primaryTextColor.opacity(emphasized ? 0.14 : 0.10), lineWidth: 0.9)
        )
        .clipShape(shape)
    }
}

/// Attach glass to the complete row, keeping its text, images and controls in
/// the foreground. Each row groups its own controls so glass textures stay
/// bounded by that row instead of the height of the entire scrolling list.
struct AuraGlassInsetCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 10
    var enabled = true
    @Environment(\.adaptiveGlassAppearance) private var appearance

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            AuraGlassContentGroup {
                #if compiler(>=6.2)
                if #available(macOS 26.0, *) {
                    content
                        .background {
                            shape.fill(appearance.centerTextTone.contrastSurfaceColor.opacity(
                                min(0.34, 0.06 + boundedAdaptiveSurfaceProtectionOpacity(
                                    appearance.centerProtectionOverlayOpacity) * 0.75)
                            ))
                            LinearGradient(colors: [
                                appearance.centerTextTone.contrastHighlightColor.opacity(0.065),
                                appearance.centerTextTone.contrastHighlightColor.opacity(0.018),
                                appearance.centerTextTone.contrastSurfaceColor.opacity(0.012),
                            ], startPoint: .top, endPoint: .bottom)
                            .clipShape(shape)
                        }
                        .glassEffect(.clear, in: shape)
                        .overlay {
                            shape.stroke(appearance.centerTextTone.primaryTextColor.opacity(0.10), lineWidth: 0.9)
                                .allowsHitTesting(false)
                        }
                } else {
                    content.background(AuraGlassInsetCard(cornerRadius: cornerRadius))
                }
                #else
                content.background(AuraGlassInsetCard(cornerRadius: cornerRadius))
                #endif
            }
        } else {
            content
        }
    }
}

struct ErrorBanner: View {
    let text: String

    var body: some View {
        AuraNotificationBanner(
            text: text,
            systemImage: "exclamationmark.triangle.fill",
            iconColor: .yellow
        )
    }
}

struct SuccessBanner: View {
    let text: String

    var body: some View {
        AuraNotificationBanner(
            text: text,
            systemImage: "checkmark.circle.fill",
            iconColor: .green
        )
    }
}

private struct AuraNotificationBanner: View {
    let text: String
    let systemImage: String
    let iconColor: Color
    @Environment(\.adaptiveGlassAppearance) private var adaptiveGlassAppearance

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(iconColor)
            Text(UserFacingMessageFormatter.format(text))
                .font(.callout)
                .foregroundStyle(adaptiveGlassAppearance.bottomTextTone.primaryTextColor)
                .lineLimit(2)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 14)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            AuraGlassRoundedSurface(
                cornerRadius: 14,
                material: .clear,
                alphaMultiplier: adaptiveGlassAppearance.bottomGlassAlpha,
                protectionOverlayOpacity: adaptiveGlassAppearance.bottomProtectionOverlayOpacity,
                protectionOverlayColor: adaptiveGlassAppearance.bottomTextTone.contrastSurfaceColor
            )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1.0)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: Color.black.opacity(0.18), radius: 4, x: 0, y: 2)
        .environment(\.colorScheme, adaptiveGlassAppearance.bottomTextTone.glassColorScheme)
    }
}

@MainActor
struct WindowAccessor: NSViewRepresentable {
    @Binding var window: NSWindow?
    var onInteractionStart: (_ resizing: Bool) -> Void = { _ in }
    var onInteractionEnd: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    func makeNSView(context: Context) -> NSView {
        let view = WindowAccessorView()
        view.onWindowChange = { currentWindow in
            guard let currentWindow else { return }
            context.coordinator.attachIfNeeded(
                currentWindow,
                onInteractionStart: onInteractionStart,
                onInteractionEnd: onInteractionEnd
            )
            if window !== currentWindow {
                window = currentWindow
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let accessorView = nsView as? WindowAccessorView else { return }
        accessorView.onWindowChange = { currentWindow in
            guard let currentWindow else { return }
            context.coordinator.attachIfNeeded(
                currentWindow,
                onInteractionStart: onInteractionStart,
                onInteractionEnd: onInteractionEnd
            )
            if window !== currentWindow {
                window = currentWindow
            }
        }
        if let currentWindow = nsView.window {
            context.coordinator.attachIfNeeded(
                currentWindow,
                onInteractionStart: onInteractionStart,
                onInteractionEnd: onInteractionEnd
            )
            if window !== currentWindow {
                window = currentWindow
            }
        }
    }

    @MainActor final class Coordinator {
        private weak var configuredWindow: NSWindow?
        private var observers: [NotificationObserverLifetime] = []
        private let interaction = WindowInteractionActivity()

        @MainActor
        func attachIfNeeded(
            _ window: NSWindow,
            onInteractionStart: @escaping (_ resizing: Bool) -> Void,
            onInteractionEnd: @escaping () -> Void
        ) {
            interaction.onStart = onInteractionStart
            interaction.onEnd = onInteractionEnd
            if configuredWindow !== window {
                interaction.end()
                detachObservers()
                configuredWindow = window
                let center = NotificationCenter.default
                observers.append(
                    NotificationObserverLifetime(center.addObserver(forName: NSWindow.willMoveNotification, object: window, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.interaction.begin() }
                    })
                )
                observers.append(
                    NotificationObserverLifetime(center.addObserver(forName: NSWindow.didMoveNotification, object: window, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.interaction.moved() }
                    })
                )
                observers.append(
                    NotificationObserverLifetime(center.addObserver(forName: NSWindow.willStartLiveResizeNotification, object: window, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.interaction.begin(resizing: true) }
                    })
                )
                observers.append(
                    NotificationObserverLifetime(center.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: window, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.interaction.end() }
                    })
                )
                configureWindowForClientDecorations(window)
            }
        }

        private func detachObservers() {
            observers.removeAll()
            // Notification tokens can be torn down off-actor during deinit.
            // The activity owns its timer and invalidates it on release.
        }

        func detach() {
            interaction.end()
            detachObservers()
            configuredWindow = nil
        }

    }
}

@MainActor
private final class WindowAccessorView: NSView {
    var onWindowChange: ((NSWindow?) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?(window)
    }
}

private extension ContentView {
    func alignWindowButtons(rowCenterFromTop: CGFloat) {
        guard let window else { return }
        WindowButtonRowAligner.aligner(for: window)?.rowCenterFromTop = rowCenterFromTop
    }

    func resolvedTopOverlayPadding() -> CGFloat {
        resolvedOverlayPadding().top
    }

    func resolvedBottomOverlayPadding() -> CGFloat {
        resolvedOverlayPadding().bottom
    }

    /// Eased by how close the window is to filling its screen, so the panels
    /// move with every step of a zoom rather than snapping into place at its end.
    func resolvedOverlayPadding() -> WindowOverlayPadding {
        guard let window else { return .windowed }
        if window.styleMask.contains(.fullScreen) { return .fullScreen }
        guard let visibleFrame = window.screen?.visibleFrame else {
            return window.isZoomed ? .zoomed : .windowed
        }
        return .eased(zoomProgress: windowZoomProgress(window.frame, visibleFrame: visibleFrame))
    }

    func beginWindowInteraction(resizing: Bool) {
        viewModel.suspendPreviewRenderingForWindowInteraction(resizing: resizing)
    }

    func endWindowDrag() {
        viewModel.resumePreviewRenderingAfterWindowDrag()
    }
}
