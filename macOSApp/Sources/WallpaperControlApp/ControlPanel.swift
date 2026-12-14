import SwiftUI

/// The main panel answers three questions in order: what plays on the
/// Desktop and on the Lock Screen, where the wallpaper in the preview should
/// go, and where to find another wallpaper. Rare actions live in the “⋯” menu.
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
            Group {
                if viewModel.showsPlacementSlots {
                    PlacementSlotsLine(viewModel: viewModel)
                } else {
                    NowPlayingLine(summary: viewModel.nowPlaying)
                }
            }
            .frame(height: MainControlPanelMetrics.statusLineHeight)

            // Where the wallpaper in the preview goes. Each button always
            // means the same place; the other place keeps what it shows.
            MainControlRowLayout(row: .actions, height: buttonHeight, leadingCount: 3) {
                placementButton(.both)
                placementButton(.desktop)
                placementButton(.lockScreen)
                if viewModel.showsPlaybackToggle {
                    playbackButton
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

    private func placementButton(_ place: WallpaperPlace) -> some View {
        let state = viewModel.placementState(place)
        // “Set on …” fits beside More and Settings down to a narrow window;
        // the short form only where it would not.
        let title = place.title(compact: contentWidth < 700)
        return MainPanelActionButton(title, icon: state.isCurrent ? "checkmark" : place.systemImage,
                                     id: "place.\(place)", help: state.help, enabled: state.enabled,
                                     prominent: place == .both && state.enabled,
                                     accessibilityTitle: place.title(compact: false)) {
            viewModel.place(place)
        }
    }

    /// Pauses or resumes what plays on both places.
    private var playbackButton: some View {
        let paused = viewModel.isPlaybackPausedForControls
        return MainPanelActionButton(paused ? "Resume" : "Pause", icon: paused ? "play.fill" : "pause.fill",
                                     id: "playback", help: paused ? "Continue playing the wallpaper"
                                         : "Pause the wallpaper on its current frame",
                                     enabled: viewModel.canTogglePlayback, iconOnly: true) {
            viewModel.togglePlayback()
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

/// “Desktop: ● lavat ×   Lock Screen: ● cmatrix ×”: what plays on each place.
/// A name shows that wallpaper in the preview; × gives the place back to the
/// user's own wallpaper.
struct PlacementSlotsLine: View {
    @Environment(\.adaptiveGlassAppearance) private var appearance
    @ObservedObject var viewModel: AppViewModel

    var body: some View {
        HStack(spacing: 18) {
            slot(.desktop, label: "Desktop", icon: "desktopcomputer")
            slot(.lockScreen, label: "Lock Screen", icon: "lock.display")
            Spacer(minLength: 0)
            // The orange dots alone are easy to miss.
            if viewModel.slotSummary(.desktop).phase == .paused || viewModel.slotSummary(.lockScreen).phase == .paused {
                Label("Paused", systemImage: "pause.circle.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Color.orange)
                    .help("Press Resume to play the wallpaper again")
                    .accessibilityIdentifier("mainPanel.places.paused")
            }
        }
        .lineLimit(1)
        .accessibilityIdentifier("mainPanel.places")
    }

    private func slot(_ slot: WallpaperSlot, label: String, icon: String) -> some View {
        let summary = viewModel.slotSummary(slot)
        return HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(appearance.bottomTextTone.secondaryTextColor)
                .accessibilityHidden(true)
            Text(label)
                .foregroundStyle(appearance.bottomTextTone.secondaryTextColor)
            if !summary.isUserWallpaper {
                Circle().fill(summary.phase == .paused ? Color.orange : Color.green)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
            }
            Button {
                viewModel.previewSlot(slot)
            } label: {
                Text(summary.title)
                    .font(.callout.weight(summary.isUserWallpaper ? .regular : .semibold))
                    .foregroundStyle(summary.isUserWallpaper ? appearance.bottomTextTone.secondaryTextColor
                                     : appearance.bottomTextTone.primaryTextColor)
                    .truncationMode(.tail)
            }
            .buttonStyle(.plain)
            .disabled(summary.isUserWallpaper)
            .help(summary.isUserWallpaper ? "" : "Show it in the preview")
            .accessibilityIdentifier("mainPanel.places.\(slot).title")
            if viewModel.canClear(slot) || !summary.isUserWallpaper {
                Button {
                    viewModel.clear(slot)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(appearance.bottomTextTone.secondaryTextColor)
                }
                .buttonStyle(.plain)
                .disabled(!viewModel.canClear(slot))
                .help(viewModel.clearHelp(slot))
                .accessibilityLabel(slot == .desktop ? "Remove from Desktop" : "Remove from Lock Screen")
                .accessibilityIdentifier("mainPanel.places.\(slot).clear")
            }
        }
        .font(.callout)
        .accessibilityElement(children: .contain)
    }
}
