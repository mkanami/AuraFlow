import SwiftUI

/// A titled group of settings rows on one Liquid Glass inset card.
struct SettingsSection<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder var content: () -> Content
    @Environment(\.adaptiveGlassAppearance) private var appearance

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .textCase(.uppercase)
                .foregroundStyle(appearance.centerTextTone.secondaryTextColor)
                .padding(.leading, 4)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .background(SettingsGlassPane())
        }
    }
}

/// A pane of glass laid on the Liquid Glass card. It has no lens of its own:
/// refracting the wallpaper a second time right under the text makes rows
/// hard to read, so it keeps only a light veil, a top sheen and a bright rim.
struct SettingsGlassPane: View {
    var cornerRadius: CGFloat = 12
    @Environment(\.adaptiveGlassAppearance) private var appearance

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let tone = appearance.centerTextTone
        let veil = min(0.30, 0.12 + boundedAdaptiveSurfaceProtectionOpacity(appearance.centerProtectionOverlayOpacity) * 0.6)
        shape
            .fill(tone.contrastSurfaceColor.opacity(veil))
            .overlay(
                LinearGradient(colors: [
                    tone.contrastHighlightColor.opacity(0.10),
                    tone.contrastHighlightColor.opacity(0.02),
                    .clear,
                ], startPoint: .top, endPoint: .bottom)
                .clipShape(shape)
            )
            .overlay(
                shape.strokeBorder(LinearGradient(colors: [
                    Color.white.opacity(0.34),
                    Color.white.opacity(0.10),
                    Color.white.opacity(0.18),
                ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
            )
            .allowsHitTesting(false)
    }
}

/// One setting: an icon, a title with a short explanation, and its control on
/// the right edge, so every control lines up in one column.
struct SettingsRow<Accessory: View>: View {
    let title: String
    var detail: String? = nil
    let systemImage: String
    var showsDivider = true
    @ViewBuilder var accessory: () -> Accessory
    @Environment(\.adaptiveGlassAppearance) private var appearance
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let tone = appearance.centerTextTone
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(isEnabled ? tone.primaryTextColor : tone.disabledTextColor)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isEnabled ? tone.primaryTextColor : tone.disabledTextColor)
                if let detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(isEnabled ? tone.secondaryTextColor : tone.disabledTextColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            accessory()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) {
            if showsDivider {
                Rectangle()
                    .fill(tone.primaryTextColor.opacity(0.10))
                    .frame(height: 1)
                    .padding(.leading, 48)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A switch for a settings row, labelled for VoiceOver by the row's title.
struct SettingsSwitch: View {
    let title: String
    let isOn: Bool
    let onChange: @MainActor @Sendable (Bool) -> Void

    var body: some View {
        Toggle(title, isOn: Binding(get: { isOn }, set: { value in onChange(value) }))
            .labelsHidden()
            .toggleStyle(.switch)
            .tint(.accentColor)
    }
}

/// A segmented choice whose selection is a solid accent pill, so the chosen
/// option stays clear on glass, and stays readable while disabled.
struct SettingsSegmentedControl<Option: Identifiable & Hashable>: View {
    let options: [Option]
    let selection: Option
    var segmentWidth: CGFloat = 72
    let title: (Option) -> String
    let onSelect: (Option) -> Void

    @Environment(\.adaptiveGlassAppearance) private var adaptiveGlassAppearance
    @Environment(\.isEnabled) private var isEnabled
    @GestureState private var dragTranslation: CGFloat = 0
    @State private var dragOriginIndex: Int?

    private let segmentHeight: CGFloat = 26

    private var selectedIndex: Int {
        options.firstIndex(of: selection) ?? 0
    }

    var body: some View {
        let originIndex = dragOriginIndex ?? selectedIndex
        let maximumIndicatorOffset = CGFloat(max(options.count - 1, 0)) * segmentWidth
        let indicatorOffset = min(
            max(CGFloat(originIndex) * segmentWidth + dragTranslation, 0),
            maximumIndicatorOffset
        )
        let displayedIndex = dragOriginIndex == nil
            ? selectedIndex
            : Int((indicatorOffset / segmentWidth).rounded())

        ZStack(alignment: .leading) {
            ForEach(1..<max(options.count, 1), id: \.self) { dividerIndex in
                Rectangle()
                    .fill(adaptiveGlassAppearance.centerTextTone.primaryTextColor.opacity(0.18))
                    .frame(width: 1, height: 16)
                    .offset(x: CGFloat(dividerIndex) * segmentWidth - 0.5)
                    .allowsHitTesting(false)
            }

            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.accentColor)
                .frame(width: segmentWidth - 4, height: segmentHeight - 4)
                .offset(x: indicatorOffset + 2)
                .allowsHitTesting(false)

            HStack(spacing: 0) {
                ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                    Button {
                        guard option != selection else { return }
                        onSelect(option)
                    } label: {
                        Text(title(option))
                            .font(.callout.weight(index == displayedIndex ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundStyle(
                                index == displayedIndex
                                    ? Color.white
                                    : adaptiveGlassAppearance.centerTextTone.primaryTextColor
                            )
                            .frame(width: segmentWidth, height: segmentHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(AuraPlainPressButtonStyle())
                    .accessibilityValue(index == displayedIndex ? "Selected" : "")
                }
            }
        }
        .frame(width: CGFloat(options.count) * segmentWidth, height: segmentHeight)
        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .highPriorityGesture(selectionDragGesture)
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(adaptiveGlassAppearance.centerTextTone.primaryTextColor.opacity(0.08))
                .allowsHitTesting(false)
        )
        .opacity(isEnabled ? 1.0 : 0.55)
        .animation(
            dragOriginIndex == nil ? .easeInOut(duration: 0.18) : nil,
            value: selection
        )
    }

    private var selectionDragGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .local)
            .updating($dragTranslation) { value, translation, _ in
                guard dragOriginIndex != nil else { return }
                translation = value.translation.width
            }
            .onChanged { value in
                guard dragOriginIndex == nil else { return }
                let pillMinimumX = CGFloat(selectedIndex) * segmentWidth
                let pillMaximumX = pillMinimumX + segmentWidth
                guard value.startLocation.x >= pillMinimumX,
                      value.startLocation.x <= pillMaximumX else {
                    return
                }
                dragOriginIndex = selectedIndex
            }
            .onEnded { value in
                guard let originIndex = dragOriginIndex else { return }
                let rawIndex = CGFloat(originIndex) + value.translation.width / segmentWidth
                let targetIndex = min(max(Int(rawIndex.rounded()), 0), options.count - 1)
                let target = options[targetIndex]
                if target != selection {
                    onSelect(target)
                }
                dragOriginIndex = nil
            }
    }
}
