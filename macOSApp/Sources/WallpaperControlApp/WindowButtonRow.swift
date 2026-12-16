import AppKit
import SwiftUI

/// The row the window buttons share with the Speed/Volume bar.
enum WindowButtonRowMetrics {
    /// The bar's height before it has been measured.
    static let defaultPlaybackBarHeight: CGFloat = 40

    static func rowCenterFromTop(topOverlayPadding: CGFloat, playbackBarHeight: CGFloat) -> CGFloat {
        (topOverlayPadding + playbackBarHeight / 2).rounded()
    }
}

struct PlaybackBarHeightKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = nextValue() ?? value
    }
}

/// Where the close, minimize and zoom buttons go so that they sit on the same
/// line as the playback bar, the way macOS centres them in a toolbar.
struct WindowButtonRowLayout: Equatable {
    /// Height of the title bar container that holds the buttons.
    var containerHeight: CGFloat
    /// Distance from the window's top edge to the buttons' centre.
    var buttonCenterFromTop: CGFloat

    /// Below the buttons the container keeps this much room, so their hover
    /// and click area is never cut off.
    static let bottomMargin: CGFloat = 8

    /// - Parameters:
    ///   - rowCenterFromTop: the playback bar's centre, from the window top.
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

/// Keeps a window's own buttons centred on the playback bar while the window
/// is resized, zoomed or restored. The buttons stay AppKit's: they keep their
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

    /// The playback bar's centre from the window top; nil keeps macOS's place.
    var rowCenterFromTop: CGFloat? {
        didSet { if rowCenterFromTop != oldValue { apply() } }
    }

    private static let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

    private init(window: NSWindow) {
        self.window = window
        guard let close = window.standardWindowButton(.closeButton),
              let titlebar = close.superview,
              let container = titlebar.superview
        else { return }
        nativeTitlebarHeight = container.frame.height
        nativeButtonCenterFromTop = titlebar.bounds.height - close.frame.midY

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
    }

    /// Moves the buttons to the row. In full screen macOS shows them in its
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
        for type in Self.buttonTypes {
            guard let button = window.standardWindowButton(type) else { continue }
            let y = (titlebar.bounds.height - layout.buttonCenterFromTop - button.frame.height / 2).rounded()
            if button.frame.minY != y { button.setFrameOrigin(NSPoint(x: button.frame.minX, y: y)) }
        }
    }
}
