import SwiftUI

/// Put this around the rows inside a ScrollView, as in the catalog. The rows
/// share a glass compositor; the scroll view itself stays outside the group.
struct AuraGlassContentGroup<Content: View>: View {
    let spacing: CGFloat
    private let content: Content

    init(spacing: CGFloat = 12, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// Shared search surface used by the wallpaper catalog and terminal catalog.
/// Keeping one implementation prevents the two controls from drifting visually.
struct AuraCatalogSearchField: View {
    @Binding var text: String
    let placeholder: String
    let accessibilityLabel: String
    var maxWidth: CGFloat = 260

    @Environment(\.adaptiveGlassAppearance) private var adaptiveGlassAppearance

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.body.weight(.semibold))
                .foregroundStyle(adaptiveGlassAppearance.bottomTextTone.secondaryTextColor)

            ZStack(alignment: .leading) {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .font(.body.weight(.medium))
                    .foregroundStyle(adaptiveGlassAppearance.bottomTextTone.primaryTextColor)
                    .accessibilityLabel(accessibilityLabel)

                if text.isEmpty {
                    Text(placeholder)
                        .font(.body.weight(.medium))
                        .foregroundStyle(adaptiveGlassAppearance.bottomTextTone.secondaryTextColor)
                        .allowsHitTesting(false)
                }
            }
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 12)
        .background(AuraGlassInsetCard(emphasized: true))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(
                    adaptiveGlassAppearance.bottomTextTone.primaryTextColor.opacity(0.12),
                    lineWidth: 0.9
                )
        )
        .frame(maxWidth: maxWidth)
    }
}

/// Input surface for terminal settings that deliberately matches the catalog search control.
struct AuraTerminalTextField: View {
    @Binding var text: String
    let placeholder: String
    var monospaced = false
    @Environment(\.adaptiveGlassAppearance) private var adaptiveGlassAppearance

    var body: some View {
        ZStack(alignment: .leading) {
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(monospaced ? .system(.body, design: .monospaced) : .body)
                .foregroundStyle(adaptiveGlassAppearance.bottomTextTone.primaryTextColor)

            if text.isEmpty {
                Text(placeholder)
                    .font(monospaced ? .system(.body, design: .monospaced) : .body)
                    .foregroundStyle(adaptiveGlassAppearance.bottomTextTone.secondaryTextColor)
                    .allowsHitTesting(false)
            }
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 12)
        .background(AuraGlassInsetCard(emphasized: true))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(
                    adaptiveGlassAppearance.bottomTextTone.primaryTextColor.opacity(0.12),
                    lineWidth: 0.9
                )
        )
    }
}

/// Multiline companion to `AuraTerminalTextField` for arguments and environment lines.
struct AuraTerminalTextEditor: View {
    @Binding var text: String
    let placeholder: String
    var minHeight: CGFloat = 64

    var body: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(.vertical, 5)
                .padding(.horizontal, 7)

            if text.isEmpty {
                Text(placeholder)
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.top, 12)
                    .padding(.leading, 12)
                    .allowsHitTesting(false)
            }
        }
        .frame(minHeight: minHeight)
        .background(AuraGlassInsetCard(emphasized: true))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.white.opacity(0.12), lineWidth: 0.9)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// The same lightweight dashed slider used by the main playback speed control.
/// The callbacks keep it usable for settings that do not own playback speed.
struct AuraLegacySpeedSlider: View {
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let onValueChanged: (Double) -> Void
    let onEditingChanged: (Bool) -> Void
    var textTone: AdaptiveTextTone? = nil
    /// Larger, higher-contrast settings use the same dashed track and glass thumb.
    var isEmphasized = false

    @Environment(\.adaptiveGlassAppearance) private var adaptiveGlassAppearance
    @State private var isDragging = false

    private var normalizedValue: CGFloat {
        guard range.upperBound > range.lowerBound else { return 0 }
        let fraction = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
        return min(max(CGFloat(fraction), 0), 1)
    }

    var body: some View {
        GeometryReader { proxy in
            let trackHeight: CGFloat = isEmphasized ? 8 : 4
            let knobSize = isEmphasized ? CGSize(width: 14, height: 30) : CGSize(width: 10, height: 24)
            let knobShape = RoundedRectangle(cornerRadius: knobSize.width * 0.5, style: .continuous)
            let usableWidth = max(proxy.size.width - knobSize.width, 1)
            let knobX = normalizedValue * usableWidth

            ZStack(alignment: .leading) {
                AuraLegacySliderDashes(tone: textTone ?? adaptiveGlassAppearance.topTextTone,
                    isEmphasized: isEmphasized)
                    .equatable()
                    .frame(height: trackHeight)

                Group {
                    #if compiler(>=6.2)
                    if #available(macOS 26.0, *) {
                        knobShape
                            .fill(Color.clear)
                            .glassEffect(.clear.interactive(), in: knobShape)
                    } else {
                        knobShape
                            .fill(Color.white.opacity(0.78))
                    }
                    #else
                    knobShape
                        .fill(Color.white.opacity(0.78))
                    #endif
                }
                .frame(width: knobSize.width, height: knobSize.height)
                .background(AuraPanelShadow(cornerRadius: knobSize.width * 0.5, opacity: isEmphasized ? 0.34 : 0.20,
                    radius: isEmphasized ? 3 : 2, y: 1, fixedSize: knobSize))
                .overlay {
                    if isEmphasized {
                        knobShape.strokeBorder(Color.white.opacity(0.55), lineWidth: 0.6).padding(1)
                    }
                }
                .overlay(
                    knobShape
                        .stroke(
                            (textTone ?? adaptiveGlassAppearance.topTextTone).primaryTextColor.opacity(
                                isEmphasized ? (isDragging ? 0.64 : 0.48) : (isDragging ? 0.34 : 0.24)
                            ),
                            lineWidth: isEmphasized ? 1.1 : 0.8
                        )
                )
                .offset(x: knobX, y: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        onValueChanged(value(at: gesture.location.x, usableWidth: usableWidth, knobWidth: knobSize.width))
                    }
                    .onEnded { gesture in
                        onValueChanged(value(at: gesture.location.x, usableWidth: usableWidth, knobWidth: knobSize.width))
                        isDragging = false
                        onEditingChanged(false)
                    }
            )
        }
        .frame(height: isEmphasized ? 34 : 24)
    }

    private func value(at location: CGFloat, usableWidth: CGFloat, knobWidth: CGFloat) -> Double {
        let position = min(max(location - (knobWidth * 0.5), 0), usableWidth)
        let fraction = position / usableWidth
        let rawValue = range.lowerBound + Double(fraction) * (range.upperBound - range.lowerBound)
        return snapped(rawValue)
    }

    private func snapped(_ value: Double) -> Double {
        guard step > 0 else { return value }
        let snappedValue = (value / step).rounded() * step
        return min(max(snappedValue, range.lowerBound), range.upperBound)
    }
}

/// All dashes in one shape. A view per dash gave every slider 130 layers with
/// a blurred shadow each, which the display had to blur again while scrolling.
///
/// Not a SwiftUI Canvas: Canvas renders through RenderBox's precompiled Metal
/// archive, and Metal aborts the app while loading it on a GPU that reports no
/// architecture, as Intel Macs in virtual machines do. A shape is drawn the way
/// every other control is.
struct AuraLegacySliderDashes: View, Equatable {
    let tone: AdaptiveTextTone
    var isEmphasized = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tone == rhs.tone && lhs.isEmphasized == rhs.isEmphasized
    }

    var body: some View {
        let dashes = AuraLegacySliderDashShape(isEmphasized: isEmphasized)
        ZStack {
            if isEmphasized {
                // The former 0.8 pt contrast shadow, drawn as a soft outline
                // so the moving preview behind it is never blurred again.
                let halo = tone.contrastSurfaceColor
                dashes.stroke(halo.opacity(0.1), lineWidth: 2.5)
                dashes.stroke(halo.opacity(0.1), lineWidth: 1)
                dashes.fill(halo.opacity(0.15))
            }
            dashes.fill(tone.primaryTextColor.opacity(isEmphasized ? 0.64 : 0.28))
        }
        .clipShape(Capsule())
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    nonisolated static func path(in size: CGSize, isEmphasized: Bool) -> Path {
        let width: CGFloat = isEmphasized ? 1.5 : 1
        let count = max(38, Int(size.width / 4.2))
        let height = max(size.height + 4, 8)
        let spacing = max((size.width - CGFloat(count) * width) / CGFloat(max(count - 1, 1)), 1)
        let start = (size.width - CGFloat(count) * width - CGFloat(count - 1) * spacing) / 2
        return Path { path in
            for index in 0..<count {
                // On half points every dash is crisp on a Retina display.
                let x = ((start + CGFloat(index) * (width + spacing)) * 2).rounded() / 2
                path.addRoundedRect(in: CGRect(x: x, y: (size.height - height) / 2, width: width, height: height),
                    cornerSize: CGSize(width: width / 2, height: width / 2))
            }
        }
    }
}

struct AuraLegacySliderDashShape: Shape {
    var isEmphasized: Bool

    func path(in rect: CGRect) -> Path {
        AuraLegacySliderDashes.path(in: rect.size, isEmphasized: isEmphasized)
            .offsetBy(dx: rect.minX, dy: rect.minY)
    }
}
