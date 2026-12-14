import SwiftUI

/// Expand normally in small windows, then taper toward a comfortable desktop width.
enum MainControlPanelMetrics {
    /// The “now playing” line: one line of callout text.
    static let statusLineHeight: CGFloat = 18

    static func width(availableWidth: CGFloat) -> CGFloat {
        let available = max(0, availableWidth)
        let extra = max(0, available - 900)
        return min(available, 900 + 280 * extra / (280 + extra))
    }

    static func buttonHeight(panelWidth: CGFloat, isVeryCompactByHeight: Bool) -> CGFloat {
        guard !isVeryCompactByHeight else { return 22 }
        let progress = min(max((panelWidth - 900) / 200, 0), 1)
        let eased = progress * progress * (3 - 2 * progress)
        // Large windows need only a little extra breathing room, not oversized controls.
        return 22 + 2 * eased
    }
}

private struct MainControlButtonHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat = 22
}

extension EnvironmentValues {
    var mainControlButtonHeight: CGFloat {
        get { self[MainControlButtonHeightKey.self] }
        set { self[MainControlButtonHeightKey.self] = newValue }
    }
}

/// Two stable rows below the status line.
/// - actions: main action, destination, optional extras | more menu, Settings
/// - sources: optional label, then four equal source buttons
struct MainControlRowLayout: Layout {
    enum Row { case actions, sources }

    static let buttonHeight: CGFloat = 22
    static let moreButtonWidth: CGFloat = 32
    static let sourceLabelWidth: CGFloat = 118
    static let spacing: CGFloat = 8
    let row: Row
    var height: CGFloat = buttonHeight
    /// Sources row only: whether the first subview (its label) is shown.
    var showsLabel = true
    /// Actions row: how many leading actions share one width.
    var leadingCount = 2

    static func usesCompactTitles(contentWidth: CGFloat) -> Bool {
        contentWidth < 900
    }

    /// `idealWidths` are the measured widths of the actions row's subviews;
    /// the sources row ignores them.
    func frames(width: CGFloat, idealWidths: [CGFloat]) -> [CGRect] {
        let width = max(0, width)
        let spacing = Self.spacing
        switch row {
        case .actions:
            let leading = max(1, leadingCount)
            guard idealWidths.count >= leading + 2 else { return [] }
            let count = idealWidths.count
            let settingsWidth = max(idealWidths[count - 1], 96)
            let trailing = Self.moreButtonWidth + spacing + settingsWidth
            // Extras keep their own width, at least an icon button's, after
            // the leading actions.
            let extras = idealWidths[leading..<(count - 2)].map { max($0, Self.moreButtonWidth) }
            let extrasSpace = extras.reduce(0) { $0 + $1 + spacing }
            let leadingSpace = max(0, width - trailing - spacing * 2 - extrasSpace)
            // The leading actions share one comfortable width.
            let preferred = max(140, idealWidths[0..<leading].max() ?? 0)
            let actionWidth = min(preferred, max(0, (leadingSpace - spacing * CGFloat(leading - 1)) / CGFloat(leading)))
            var frames = (0..<leading).map {
                CGRect(x: CGFloat($0) * (actionWidth + spacing), y: 0, width: actionWidth, height: height)
            }
            var x = (actionWidth + spacing) * CGFloat(leading)
            for extra in extras {
                frames.append(CGRect(x: x, y: 0, width: extra, height: height))
                x += extra + spacing
            }
            return frames + [
                CGRect(x: width - trailing, y: 0, width: Self.moreButtonWidth, height: height),
                CGRect(x: width - settingsWidth, y: 0, width: settingsWidth, height: height),
            ]
        case .sources:
            let labelWidth = showsLabel ? Self.sourceLabelWidth : 0
            let start = showsLabel ? labelWidth + spacing : 0
            let buttonWidth = max(0, (width - start - spacing * 3) / 4)
            let label = CGRect(x: 0, y: 0, width: labelWidth, height: showsLabel ? height : 0)
            return [label] + (0..<4).map {
                CGRect(x: start + CGFloat($0) * (buttonWidth + spacing), y: 0, width: buttonWidth, height: height)
            }
        }
    }

    struct Cache {
        var idealWidths: [CGFloat]?
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        // SwiftUI invalidates this when labels, fonts or enabled states change.
        cache.idealWidths = nil
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        // The window supplies a width during scrolling/resizing. Do not walk
        // every glass button's intrinsic layout just to return that same width.
        if let width = proposal.width { return CGSize(width: width, height: height) }
        return CGSize(width: idealWidths(subviews, cache: &cache).reduce(0, +)
                      + Self.spacing * CGFloat(max(0, subviews.count - 1)), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        // Source allocations depend only on the available width, not labels.
        let widths = row == .sources ? Array(repeating: CGFloat.zero, count: subviews.count)
            : idealWidths(subviews, cache: &cache)
        let frames = frames(width: bounds.width, idealWidths: widths)
        for (subview, frame) in zip(subviews, frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          anchor: .topLeading,
                          proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }

    private func idealWidths(_ subviews: Subviews, cache: inout Cache) -> [CGFloat] {
        if let widths = cache.idealWidths { return widths }
        let widths = subviews.map { $0.sizeThatFits(.unspecified).width }
        cache.idealWidths = widths
        return widths
    }
}
