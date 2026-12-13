import SwiftUI

/// The main panel answers three questions in order: what is playing and
/// where, what is the one thing to do now, and where to find another
/// wallpaper. Rare actions live in the “⋯” menu.
struct ControlPanel: View {
    @Environment(\.adaptiveGlassAppearance) private var appearance
    @ObservedObject var viewModel: AppViewModel
    @Binding var isAdjustingSpeed: Bool
    @Binding var showsWallpaperSourcePicker: Bool
    let panelWidth: CGFloat
    let isCompactBySize: Bool
    let isVeryCompactByHeight: Bool
    @State private var showsMoreMenu = false

    private var horizontalInset: CGFloat { isCompactBySize ? 18 : 22 }
    private var verticalInset: CGFloat { isVeryCompactByHeight ? 10 : (isCompactBySize ? 12 : 14) }
    private var rowSpacing: CGFloat { isVeryCompactByHeight ? 8 : (isCompactBySize ? 10 : 12) }
    private var buttonHeight: CGFloat {
        MainControlPanelMetrics.buttonHeight(panelWidth: panelWidth, isVeryCompactByHeight: isVeryCompactByHeight)
    }
    private var contentWidth: CGFloat { panelWidth - horizontalInset * 2 }
    private var compactTitles: Bool {
        MainControlRowLayout.usesCompactTitles(contentWidth: contentWidth)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: rowSpacing) {
            NowPlayingLine(summary: viewModel.nowPlaying)
                .frame(height: MainControlPanelMetrics.statusLineHeight)

            MainControlRowLayout(row: .actions, height: buttonHeight) {
                primaryButton
                destinationButton
                if viewModel.showsReturnToDesktop {
                    returnToDesktopButton
                }
                if let action = viewModel.currentPlaybackAction {
                    currentPlaybackButton(action)
                }
                if viewModel.canKeepCurrentWallpaper {
                    keepCurrentButton
                }
                moreMenu
                settingsButton
            }

            MainControlRowLayout(row: .sources, height: buttonHeight,
                                 showsLabel: !compactTitles) {
                Text("Choose wallpaper")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.bottomTextTone.secondaryTextColor)
                    .lineLimit(1)
                    .opacity(compactTitles ? 0 : 1)
                    .accessibilityHidden(true)
                catalogButton
                downloadedButton
                terminalButton
                filesButton
            }

            if !isVeryCompactByHeight, panelWidth >= 820, viewModel.optimizationInProgress {
                VStack(alignment: .leading, spacing: 6) {
                    if let label = viewModel.optimizationLabel {
                        Text(UserFacingMessageFormatter.format(label))
                            .font(.caption)
                            .foregroundStyle(appearance.bottomTextTone.secondaryTextColor)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    ProgressView(value: viewModel.optimizationProgress)
                        .progressViewStyle(.linear)
                }
            }
        }
        .controlSize(.regular)
        .padding(.vertical, verticalInset)
        .padding(.horizontal, horizontalInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AuraGlassRoundedSurface(
            cornerRadius: 14,
            material: .clear,
            alphaMultiplier: appearance.bottomGlassAlpha,
            protectionOverlayOpacity: appearance.bottomProtectionOverlayOpacity,
            protectionOverlayColor: appearance.bottomTextTone.contrastSurfaceColor
        ))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(Color.white.opacity(0.14), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .background(AuraPanelShadow(cornerRadius: 14, opacity: 0.18, radius: 4, y: 2))
        .environment(\.colorScheme, .dark)
        .environment(\.mainControlButtonHeight, buttonHeight)
    }

    private var primaryButton: some View {
        let action = viewModel.mainPrimaryAction
        return MainPanelActionButton(action.title, icon: action.systemImage, id: "primary",
                                     help: action.help, enabled: viewModel.canPerformMainPrimaryAction,
                                     prominent: true) {
            viewModel.performMainPrimaryAction()
        }
    }

    private var destinationButton: some View {
        let destination = viewModel.mainSecondaryDestination
        return MainPanelActionButton(destination.title(compact: compactTitles), icon: destination.systemImage,
                                     id: "destination", help: destination.help,
                                     enabled: viewModel.canPerformMainSecondaryAction) {
            viewModel.performMainSecondaryAction()
        }
    }

    /// Puts the wallpaper that plays only on the Lock Screen back on the
    /// Desktop; it stays on the Lock Screen.
    private var returnToDesktopButton: some View {
        MainPanelActionButton("Back on the Desktop", icon: "arrow.uturn.backward", id: "returnToDesktop",
                              help: "Play the Lock Screen wallpaper on the Desktop too; it stays on the Lock Screen",
                              enabled: viewModel.canReturnLockScreenWallpaperToDesktop, iconOnly: true) {
            viewModel.returnLockScreenWallpaperToDesktop()
        }
    }

    /// Pauses or resumes the playing wallpaper while Apply waits for the
    /// one in the preview.
    private func currentPlaybackButton(_ action: MainPanelPrimaryAction) -> some View {
        let pausing = action == .pause
        return MainPanelActionButton(pausing ? "Pause Current" : "Resume Current",
                                     icon: pausing ? "pause.fill" : "play.fill", id: "currentPlayback",
                                     help: pausing ? "Pause the wallpaper that is playing now"
                                         : "Resume the wallpaper that is playing now",
                                     enabled: viewModel.canToggleCurrentPlayback, iconOnly: true) {
            viewModel.toggleCurrentPlayback()
        }
    }

    private var keepCurrentButton: some View {
        MainPanelActionButton(compactTitles ? "Keep" : "Keep Current", icon: "arrow.uturn.backward",
                              id: "keepCurrent",
                              help: "Leave the playing wallpaper as it is and close the preview of the other one",
                              accessibilityTitle: "Keep Current") {
            viewModel.keepCurrentWallpaper()
        }
    }

    private var moreMenu: some View {
        MainPanelActionButton("More", icon: "ellipsis", id: "more", help: "Performance and Remove",
                              iconOnly: true) {
            showsMoreMenu.toggle()
        }
        .popover(isPresented: $showsMoreMenu, arrowEdge: .top) {
            VStack(spacing: 8) {
                Button {
                    showsMoreMenu = false
                    viewModel.openMonitoring()
                } label: {
                    Label("Performance", systemImage: "gauge.with.dots.needle.67percent")
                }
                .buttonStyle(AuraGlassButtonStyle())
                .disabled(!viewModel.canOpenMonitoring)
                .accessibilityIdentifier("mainPanel.monitoring")
                Button {
                    showsMoreMenu = false
                    viewModel.requestRemoveWallpaper()
                } label: {
                    Label("Remove Wallpaper…", systemImage: "trash")
                }
                .buttonStyle(AuraGlassButtonStyle(tone: .destructive))
                .disabled(!viewModel.canClearWallpaper)
                .accessibilityIdentifier("mainPanel.remove")
            }
            .padding(12)
            .frame(width: 220)
        }
    }

    private var settingsButton: some View {
        MainPanelActionButton("Settings", icon: "gearshape", id: "settings", help: "Settings",
                              enabled: !viewModel.isBusy) {
            viewModel.openSettings()
        }
    }

    private var catalogButton: some View {
        MainPanelActionButton(compactTitles ? "Catalog" : "Wallpaper Catalog", icon: "photo.stack", id: "catalog",
                              help: "Browse and download wallpapers", enabled: viewModel.canClearWallpaper,
                              accessibilityTitle: "Wallpaper Catalog") {
            viewModel.openCatalog()
        }
    }

    private var downloadedButton: some View {
        MainPanelActionButton("Downloaded", icon: "arrow.down.circle", id: "downloaded",
                              help: "Wallpapers you downloaded or imported", enabled: viewModel.canClearWallpaper,
                              accessibilityTitle: "Downloaded Wallpapers") {
            viewModel.openDownloadedWallpapers()
        }
    }

    private var terminalButton: some View {
        MainPanelActionButton(compactTitles ? "Terminal" : "Terminal Animations", icon: "terminal", id: "terminal",
                              help: "Animated terminal programs as wallpaper", accessibilityTitle: "Terminal Wallpaper") {
            viewModel.openTerminalWallpaper()
        }
    }

    private var filesButton: some View {
        MainPanelActionButton("Open File…", icon: "folder", id: "change",
                              help: "Use your own video or image, or import a Wallpaper Engine project",
                              enabled: viewModel.canClearWallpaper,
                              accessibilityTitle: "Change Wallpaper") {
            showsWallpaperSourcePicker.toggle()
        }
        .anchorPreference(key: WallpaperSourceButtonAnchorKey.self, value: .bounds) { $0 }
    }
}

/// “● Title · where · state” in one line that never grows the panel.
struct NowPlayingLine: View {
    @Environment(\.adaptiveGlassAppearance) private var appearance
    let summary: NowPlayingSummary

    private var dotColor: Color {
        switch summary.phase {
        case .playing: return .green
        case .paused: return .orange
        case .working: return .yellow
        case .preview: return .blue
        case .none: return appearance.bottomTextTone.secondaryTextColor
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if summary.phase == .working {
                    ProgressView().controlSize(.mini)
                } else {
                    Circle().fill(dotColor).frame(width: 8, height: 8)
                }
            }
            .frame(width: 12, height: 12)
            .accessibilityHidden(true)
            Text(summary.title)
                .font(.callout.weight(.semibold))
                .foregroundStyle(appearance.bottomTextTone.primaryTextColor)
                .layoutPriority(1)
            Text(summary.detail)
                .font(.callout)
                .foregroundStyle(appearance.bottomTextTone.secondaryTextColor)
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("mainPanel.nowPlaying")
    }
}

/// Sizing is inside the button style so the entire compact glass surface is clickable.
struct MainPanelActionButton: View {
    @Environment(\.mainControlButtonHeight) private var buttonHeight
    let title: String
    var icon: String? = nil
    let id: String
    let help: String
    var enabled = true
    var iconOnly = false
    var prominent = false
    var role: ButtonRole? = nil
    var accessibilityTitle: String? = nil
    let action: () -> Void

    init(_ title: String, icon: String? = nil, id: String, help: String,
         enabled: Bool = true, iconOnly: Bool = false, prominent: Bool = false, role: ButtonRole? = nil,
         accessibilityTitle: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.id = id
        self.help = help
        self.enabled = enabled
        self.iconOnly = iconOnly
        self.prominent = prominent
        self.role = role
        self.accessibilityTitle = accessibilityTitle
        self.action = action
    }

    var body: some View {
        Button(role: role, action: action) {
            Group {
                if let icon {
                    if iconOnly { Image(systemName: icon) }
                    else { Label(title, systemImage: icon).imageScale(.medium) }
                } else { Text(title) }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(AuraPanelButtonStyle(height: buttonHeight,
                                        horizontalPadding: iconOnly ? 0 : 12,
                                        cornerRadius: buttonHeight / 2,
                                        prominent: prominent))
        .disabled(!enabled)
        .help(help)
        .accessibilityLabel(accessibilityTitle ?? title)
        .accessibilityIdentifier("mainPanel.\(id)")
    }
}
