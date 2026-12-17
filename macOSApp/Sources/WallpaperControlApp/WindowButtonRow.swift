import AppKit
import SwiftUI

/// Where the close, minimize and zoom buttons sit: inset from the window's
/// rounded top-left corner the way macOS 26 toolbar windows place them,
/// at every window size, independent of the panels below.
enum WindowButtonRowMetrics {
    /// From the window's top edge to the buttons' centre.
    static let centerFromTop: CGFloat = 23
    /// From the window's left edge to the close button's left edge.
    static let closeLeading: CGFloat = 15
    /// From the window's left edge to the zoom button's right edge: the
    /// three 14 pt buttons span 60 pt at macOS's native pitch.
    static let rowTrailing: CGFloat = closeLeading + 60
}

/// Where the close, minimize and zoom buttons go and how tall the title bar
/// container must be to hold them.
struct WindowButtonRowLayout: Equatable {
    /// Height of the title bar container that holds the buttons.
    var containerHeight: CGFloat
    /// Distance from the window's top edge to the buttons' centre.
    var buttonCenterFromTop: CGFloat

    /// Below the buttons the container keeps this much room, so their hover
    /// and click area is never cut off.
    static let bottomMargin: CGFloat = 8

    /// - Parameters:
    ///   - rowCenterFromTop: the buttons' centre, from the window top.
    ///   - nativeTitlebarHeight: the title bar height macOS uses for this window.
    ///   - nativeButtonCenterFromTop: where macOS centres the buttons itself.
    ///   - buttonHeight: height of one window button.
    static func resolve(
        rowCenterFromTop: CGFloat?,
        nativeTitlebarHeight: CGFloat,
        nativeButtonCenterFromTop: CGFloat,
        buttonHeight: CGFloat
    ) -> WindowButtonRowLayout {
        // Whole points keep the buttons sharp. The buttons never rise above
        // the place macOS gives them, and never leave the title bar empty.
        let center = max(nativeButtonCenterFromTop, (rowCenterFromTop ?? nativeButtonCenterFromTop).rounded())
        let height = max(nativeTitlebarHeight, (center + buttonHeight / 2 + bottomMargin).rounded(.up))
        return WindowButtonRowLayout(containerHeight: height, buttonCenterFromTop: center)
    }
}

/// Keeps a window's own buttons at their corner inset while the window is
/// resized, zoomed or restored. The buttons stay AppKit's: they keep their
/// hover symbols, the key/inactive look and accessibility. AppKit puts them
/// back at its default place on every title bar layout, so every layout pass
/// is answered by moving them again.
@MainActor
final class WindowButtonRowAligner {
    private static var aligners: [ObjectIdentifier: WindowButtonRowAligner] = [:]

    static func install(on window: NSWindow) {
        let id = ObjectIdentifier(window)
        guard aligners[id] == nil else { return }
        aligners[id] = WindowButtonRowAligner(window: window)
    }

    static func aligner(for window: NSWindow) -> WindowButtonRowAligner? {
        aligners[ObjectIdentifier(window)]
    }

    private weak var window: NSWindow?
    private var observers: [NSObjectProtocol] = []
    private var isApplying = false
    private var nativeTitlebarHeight: CGFloat?
    private var nativeButtonCenterFromTop: CGFloat?
    private var isFullScreen = false

    /// The buttons' centre from the window top; nil keeps macOS's place.
    var rowCenterFromTop: CGFloat? = WindowButtonRowMetrics.centerFromTop {
        didSet { if rowCenterFromTop != oldValue { apply() } }
    }
    /// The close button's left edge from the window's left edge; nil keeps
    /// macOS's place. The other buttons keep their native pitch beside it.
    var closeLeading: CGFloat? = WindowButtonRowMetrics.closeLeading {
        didSet { if closeLeading != oldValue { apply() } }
    }
    private var nativeMinX: [NSWindow.ButtonType: CGFloat] = [:]

    private static let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

    private init(window: NSWindow) {
        self.window = window
        guard let close = window.standardWindowButton(.closeButton),
              let titlebar = close.superview,
              let container = titlebar.superview
        else { return }
        nativeTitlebarHeight = container.frame.height
        nativeButtonCenterFromTop = titlebar.bounds.height - close.frame.midY
        for type in Self.buttonTypes {
            if let button = window.standardWindowButton(type) { nativeMinX[type] = button.frame.minX }
        }

        let center = NotificationCenter.default
        var views: [NSView] = [container, titlebar]
        views += Self.buttonTypes.compactMap { window.standardWindowButton($0) }
        for view in views {
            view.postsFrameChangedNotifications = true
            observers.append(center.addObserver(
                forName: NSView.frameDidChangeNotification, object: view, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.apply() } })
        }
        let windowEvents: [(Notification.Name, Bool?)] = [
            (NSWindow.didResizeNotification, nil),
            (NSWindow.willEnterFullScreenNotification, true),
            (NSWindow.didExitFullScreenNotification, false),
            (NSWindow.didDeminiaturizeNotification, nil),
            (NSWindow.didChangeScreenNotification, nil),
        ]
        for (name, fullScreen) in windowEvents {
            observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if let fullScreen { self?.isFullScreen = fullScreen }
                    self?.apply()
                }
            })
        }
        isFullScreen = window.styleMask.contains(.fullScreen)
        apply()
    }

    /// Moves the buttons to their place. In full screen macOS shows them in its
    /// own sliding title bar, which keeps its native layout.
    func apply() {
        guard !isApplying, !isFullScreen,
              let window, !window.styleMask.contains(.fullScreen),
              let close = window.standardWindowButton(.closeButton),
              let titlebar = close.superview,
              let container = titlebar.superview,
              let nativeTitlebarHeight, let nativeButtonCenterFromTop
        else { return }
        isApplying = true
        defer { isApplying = false }

        let layout = WindowButtonRowLayout.resolve(
            rowCenterFromTop: rowCenterFromTop,
            nativeTitlebarHeight: nativeTitlebarHeight,
            nativeButtonCenterFromTop: nativeButtonCenterFromTop,
            buttonHeight: close.frame.height
        )
        let containerFrame = NSRect(
            x: 0,
            y: window.frame.height - layout.containerHeight,
            width: window.frame.width,
            height: layout.containerHeight
        )
        if container.frame != containerFrame { container.frame = containerFrame }
        let shift = closeLeading.flatMap { leading in nativeMinX[.closeButton].map { leading - $0 } } ?? 0
        for type in Self.buttonTypes {
            guard let button = window.standardWindowButton(type) else { continue }
            let y = (titlebar.bounds.height - layout.buttonCenterFromTop - button.frame.height / 2).rounded()
            let x = ((nativeMinX[type] ?? button.frame.minX) + shift).rounded()
            if button.frame.origin != NSPoint(x: x, y: y) { button.setFrameOrigin(NSPoint(x: x, y: y)) }
        }
    }
}
