import AppKit
import Combine

private extension NSFont {
    func withWeight(_ weight: NSFont.Weight) -> NSFont {
        let descriptor = fontDescriptor.addingAttributes([.traits: [NSFontDescriptor.TraitKey.weight: weight]])
        return NSFont(descriptor: descriptor, size: pointSize) ?? self
    }
}

/// What the menu bar menu shows. It is read when the menu opens and while it
/// stays open. It mirrors the main window: what plays and where, the one main
/// action, where it plays, and where to find another wallpaper.
struct AuraFlowStatusMenuState: Equatable {
    var nowPlayingTitle: String
    var nowPlayingDetail: String
    var primaryTitle: String
    var canPerformPrimary: Bool
    var destinationTitle: String
    var canChangeDestination: Bool
    /// "Pause Current Wallpaper" or "Resume Current Wallpaper" while another
    /// wallpaper is in the preview; nil hides the item.
    var currentPlaybackTitle: String? = nil
    var canToggleCurrentPlayback = false
    /// Shown while a wallpaper plays only on the Lock Screen and the Desktop
    /// shows the user's own wallpaper.
    var showsReturnToDesktop = false
    var returnToDesktopTitle = "Back on the Desktop"
    var canReturnToDesktop = false
    /// Shown while another wallpaper is in the preview.
    var canKeepCurrent = false
    var canChooseWallpaper: Bool
    var canOpenSettings: Bool
    var canOpenPerformance: Bool
    var canRemove: Bool
}

enum AuraFlowStatusMenuAction: Equatable {
    case openWindow, primary, destination, returnToDesktop, currentPlayback, keepCurrent, catalog, downloaded, terminal
    case chooseVideo
    case settings, performance, remove, quit

    /// Opening the window and quitting work at once. The other items ignore a
    /// click that lands while the menu is still opening.
    var waitsForOpenMenu: Bool { self != .openWindow && self != .quit }
}

/// The AuraFlow item in the menu bar.
///
/// SwiftUI's MenuBarExtra set its image again whenever the system redrew the
/// item's snapshot, and setting the image redrew the snapshot: a loop that held
/// the main thread for up to 43 ms at a time and made scrolling stutter in every
/// window. This item's image is set once, and the menu reads the app's state
/// only while it is open, so nothing in the menu bar runs while the app is in use.
@MainActor
final class AuraFlowStatusMenu: NSObject, NSMenuDelegate {
    static let settleInterval: TimeInterval = 0.35
    /// The name macOS keeps the item's place and visibility under: the one the
    /// earlier SwiftUI item had, so the item stays where the user put it, and
    /// stays hidden if they hid it. macOS reads these when the item is created,
    /// so this must be the app's first status item.
    static let autosaveName = "Item-0"

    let menu = NSMenu(title: "AuraFlow")
    private let state: () -> AuraFlowStatusMenuState
    private let perform: (AuraFlowStatusMenuAction) -> Void
    private let willOpen: () -> Void
    private let changes: AnyPublisher<Void, Never>
    private let now: () -> Date
    private var openedAt = Date.distantPast
    private var statusItem: NSStatusItem?
    private var changeSubscription: AnyCancellable?
    private var refreshScheduled = false
    private(set) var isOpen = false

    init(
        state: @escaping () -> AuraFlowStatusMenuState,
        perform: @escaping (AuraFlowStatusMenuAction) -> Void,
        willOpen: @escaping () -> Void = {},
        changes: AnyPublisher<Void, Never> = Empty().eraseToAnyPublisher(),
        now: @escaping () -> Date = Date.init
    ) {
        self.state = state
        self.perform = perform
        self.willOpen = willOpen
        self.changes = changes
        self.now = now
        super.init()
        menu.autoenablesItems = false
        menu.delegate = self
    }

    /// Adds the item to the menu bar. Tests never call this, so they leave the
    /// user's menu bar alone.
    func install(in statusBar: NSStatusBar = .system) {
        guard statusItem == nil else { return }
        // As wide as the icon, like the earlier item.
        let item = statusBar.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = Self.autosaveName
        item.button?.image = Self.icon
        item.button?.setAccessibilityLabel("AuraFlow")
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        rebuild()
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        openedAt = now()
        isOpen = true
        // An open menu follows the app, as a wallpaper starts or stops; a
        // burst of changes updates it once.
        changeSubscription = changes
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.scheduleRefresh() } }
        willOpen()
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        isOpen = false
        changeSubscription = nil
    }

    func rebuild() {
        menu.removeAllItems()
        let nowPlaying = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        nowPlaying.isEnabled = false
        nowPlaying.identifier = Self.nowPlayingID
        menu.addItem(nowPlaying)
        menu.addItem(.separator())
        menu.addItem(item("Set Wallpaper", .primary))
        menu.addItem(item("Lock Screen Only", .destination))
        menu.addItem(item("Back on the Desktop", .returnToDesktop))
        menu.addItem(item("Pause Current Wallpaper", .currentPlayback))
        menu.addItem(item("Keep Current Wallpaper", .keepCurrent))
        menu.addItem(.separator())
        menu.addItem(heading("Choose Wallpaper"))
        menu.addItem(item("Wallpaper Catalog", .catalog))
        menu.addItem(item("Downloaded Wallpapers", .downloaded))
        menu.addItem(item("Terminal Animations…", .terminal))
        menu.addItem(item("Open File…", .chooseVideo))
        menu.addItem(.separator())
        menu.addItem(item("Open AuraFlow", .openWindow))
        menu.addItem(item("Settings…", .settings))
        menu.addItem(item("Performance", .performance))
        menu.addItem(item("Remove Wallpaper…", .remove))
        menu.addItem(.separator())
        menu.addItem(item("Quit AuraFlow", .quit))
        apply(state())
    }

    private static let nowPlayingID = NSUserInterfaceItemIdentifier("auraflow.nowPlaying")

    private func scheduleRefresh() {
        guard isOpen, !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshScheduled = false
                if self.isOpen { self.apply(self.state()) }
            }
        }
    }

    private func apply(_ state: AuraFlowStatusMenuState) {
        for item in menu.items {
            if item.identifier == Self.nowPlayingID {
                item.attributedTitle = Self.nowPlayingTitle(state)
                continue
            }
            switch (item.representedObject as? ActionBox)?.action {
            case .primary:
                item.title = state.primaryTitle
                item.isEnabled = state.canPerformPrimary
            case .destination:
                item.title = state.destinationTitle
                item.isEnabled = state.canChangeDestination
            case .returnToDesktop:
                item.isHidden = !state.showsReturnToDesktop
                item.title = state.returnToDesktopTitle
                item.isEnabled = state.canReturnToDesktop
            case .currentPlayback:
                item.isHidden = state.currentPlaybackTitle == nil
                item.title = state.currentPlaybackTitle ?? "Pause Current Wallpaper"
                item.isEnabled = state.canToggleCurrentPlayback
            case .keepCurrent:
                item.isHidden = !state.canKeepCurrent
                item.isEnabled = state.canKeepCurrent
            case .catalog, .downloaded, .chooseVideo: item.isEnabled = state.canChooseWallpaper
            case .settings: item.isEnabled = state.canOpenSettings
            case .performance: item.isEnabled = state.canOpenPerformance
            case .remove: item.isEnabled = state.canRemove
            default: break
            }
        }
    }

    /// The wallpaper's name over where it plays, like the main window's status line.
    private static func nowPlayingTitle(_ state: AuraFlowStatusMenuState) -> NSAttributedString {
        let text = NSMutableAttributedString(string: state.nowPlayingTitle, attributes: [
            .font: NSFont.menuFont(ofSize: 0).withWeight(.semibold),
            .foregroundColor: NSColor.labelColor,
        ])
        text.append(NSAttributedString(string: "\n" + state.nowPlayingDetail, attributes: [
            .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        return text
    }

    private func heading(_ title: String) -> NSMenuItem {
        if #available(macOS 14.0, *) { return NSMenuItem.sectionHeader(title: title) }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    /// Runs an item's action as a click on it does.
    func choose(_ action: AuraFlowStatusMenuAction) {
        guard !action.waitsForOpenMenu || now().timeIntervalSince(openedAt) > Self.settleInterval else { return }
        perform(action)
    }

    @objc private func chooseItem(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? ActionBox else { return }
        choose(box.action)
    }

    private func item(_ title: String, _ action: AuraFlowStatusMenuAction) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(chooseItem(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = ActionBox(action)
        return item
    }

    private final class ActionBox: NSObject {
        let action: AuraFlowStatusMenuAction
        init(_ action: AuraFlowStatusMenuAction) { self.action = action }
    }

    static let icon: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setStroke()

            let frame = NSBezierPath(roundedRect: NSRect(x: 2.4, y: 7.3, width: 13.2, height: 8.1), xRadius: 2.4, yRadius: 2.4)
            frame.lineWidth = 1.75
            frame.lineCapStyle = .round
            frame.lineJoinStyle = .round
            frame.stroke()

            let wave = NSBezierPath()
            wave.move(to: NSPoint(x: 3.6, y: 11.2))
            wave.curve(to: NSPoint(x: 14.4, y: 11.2),
                       controlPoint1: NSPoint(x: 5.5, y: 12.9),
                       controlPoint2: NSPoint(x: 8.8, y: 9.4))
            wave.lineWidth = 1.65
            wave.lineCapStyle = .round
            wave.lineJoinStyle = .round
            wave.stroke()

            let loop = NSBezierPath()
            loop.appendArc(withCenter: NSPoint(x: 9.0, y: 5.4), radius: 2.7, startAngle: 208, endAngle: 18, clockwise: false)
            loop.lineWidth = 1.65
            loop.lineCapStyle = .round
            loop.lineJoinStyle = .round
            loop.stroke()

            let arrow = NSBezierPath()
            arrow.move(to: NSPoint(x: 7.2, y: 2.95))
            arrow.line(to: NSPoint(x: 6.25, y: 3.95))
            arrow.move(to: NSPoint(x: 7.2, y: 2.95))
            arrow.line(to: NSPoint(x: 8.45, y: 3.15))
            arrow.lineWidth = 1.65
            arrow.lineCapStyle = .round
            arrow.lineJoinStyle = .round
            arrow.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "AuraFlow"
        return image
    }()
}
