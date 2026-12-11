import AppKit
import Combine

/// What the menu bar menu shows. It is read when the menu opens and while it stays open.
struct AuraFlowStatusMenuState: Equatable {
    var canStart: Bool
    var canLock: Bool
    var playbackTitle: String
    var canTogglePlayback: Bool
    var canRemove: Bool
    var canChangeWallpaper: Bool
}

enum AuraFlowStatusMenuAction: Equatable {
    case openWindow, start, lock, togglePlayback, remove, chooseVideo, catalog, terminal, quit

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
        menu.addItem(item("Open AuraFlow", .openWindow))
        menu.addItem(.separator())
        menu.addItem(item("Start", .start))
        menu.addItem(item("Lock", .lock))
        menu.addItem(item("Pause", .togglePlayback))
        menu.addItem(item("Remove Wallpaper", .remove))

        let change = NSMenuItem(title: "Change Wallpaper…", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: "Change Wallpaper…")
        submenu.autoenablesItems = false
        submenu.addItem(item("Choose video or image…", .chooseVideo))
        change.submenu = submenu
        menu.addItem(change)

        menu.addItem(item("Wallpaper Catalog", .catalog))
        menu.addItem(item("Terminal Wallpaper…", .terminal))
        menu.addItem(.separator())
        menu.addItem(item("Quit AuraFlow", .quit))
        apply(state())
    }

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
            if item.submenu != nil {
                item.isEnabled = state.canChangeWallpaper
                continue
            }
            switch (item.representedObject as? ActionBox)?.action {
            case .start: item.isEnabled = state.canStart
            case .lock: item.isEnabled = state.canLock
            case .togglePlayback:
                item.title = state.playbackTitle
                item.isEnabled = state.canTogglePlayback
            case .remove: item.isEnabled = state.canRemove
            default: break
            }
        }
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
