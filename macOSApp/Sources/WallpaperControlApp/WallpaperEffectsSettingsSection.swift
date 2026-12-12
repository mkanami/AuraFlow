import AuraWallpaperCore
import SwiftUI

struct WallpaperEffectsSettingsSection: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.adaptiveGlassAppearance) private var adaptiveGlassAppearance
    @State private var isExpanded: Bool
    @State private var showsMoreEffects: Bool

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        _isExpanded = State(initialValue: viewModel.wallpaperEffects.enabled)
        _showsMoreEffects = State(initialValue: viewModel.wallpaperEffects.usesAdvancedEffects)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            effectControls
        } label: {
            HStack {
                Label("Wallpaper Effects", systemImage: "sparkles")
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                Text(viewModel.wallpaperEffects.enabled ? "On" : "Off")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(adaptiveGlassAppearance.centerTextTone.secondaryTextColor)
            }
        }
        .accessibilityIdentifier("wallpaper-effects-settings")
    }

    private var effectControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            rightAlignedSwitch("Enable wallpaper effects", isOn: binding(\.enabled))
            note("Applies to the Desktop, Lock Screen and this preview, for photos, videos, terminal and web wallpapers.")

            if viewModel.wallpaperEffects.enabled {
                effectPicker
                if viewModel.wallpaperEffects.isActive(.frost) { frostPanel }
                if viewModel.wallpaperEffects.isActive(.lights) { garlandPanel }
                if viewModel.wallpaperEffects.isActive(.water) { waterPanel }
                if viewModel.wallpaperEffects.isActive(.bubbles) { bubblesPanel }

                rightAlignedSwitch("React to cursor", isOn: binding(\.reactsToCursor))
                    .help("Let effects respond to the cursor on its display. Turn off for gentle automatic motion.")

                DisclosureGroup(isExpanded: $showsMoreEffects) {
                    moreEffects
                } label: {
                    Text("More Effects")
                        .font(.system(size: 15, weight: .semibold))
                }
                .accessibilityIdentifier("wallpaper-effects-more")

                note("Effects pause with playback, sleep and Reduce Motion. Low Power Mode uses 30 fps. The Desktop and Lock Screen share these settings.")
                Button("Reset effects") { viewModel.resetWallpaperEffects() }
                    .buttonStyle(AuraGlassButtonStyle(fillWidth: false))
            }
        }
        .font(.system(size: 15, weight: .medium))
        .toggleStyle(.checkbox)
        .padding(.top, 8)
        .padding(.leading, 4)
    }

    // MARK: - Main effects

    private var effectPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(WallpaperEffectsPreset.allCases) { preset in
                    let isActive = viewModel.wallpaperEffects.isActive(preset)
                    Button { viewModel.toggleWallpaperEffect(preset) } label: {
                        VStack(spacing: 4) {
                            Image(systemName: preset.symbolName)
                                .font(.system(size: 18, weight: .medium))
                                .frame(height: 22)
                            Text(preset.title)
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(WallpaperEffectsChoiceButtonStyle(isSelected: isActive))
                    .help(preset.detail)
                    .accessibilityLabel(preset.title)
                    .accessibilityAddTraits(isActive ? .isSelected : [])
                    .accessibilityIdentifier("wallpaper-effect-\(preset.rawValue)")
                }
            }
            note(pickerHint)
        }
    }

    private var pickerHint: String {
        let effects = viewModel.wallpaperEffects
        let scene = [WallpaperEffectsPreset.frost, .water, .bubbles].first(where: effects.isActive)
        switch (scene, effects.isActive(.lights)) {
        case (.frost?, true): return "Frost and Garland are on together: the lights glow through the ice."
        case (let scene?, true): return "\(scene.title) and Garland are on together."
        case (.frost?, false): return "Add Garland to hang lights over the ice."
        case (let scene?, false): return "\(scene.detail) Add Garland to hang lights in front."
        case (nil, true): return "Add Frost, Water or Bubbles behind the lights."
        case (nil, false): return "Choose an effect. Garland can be on together with any other."
        }
    }

    private var frostPanel: some View {
        panel(.frost) {
            effectSlider("Ice intensity", value: \.edgeIntensity)
            effectSlider("Freeze reach", value: \.edgeCoverage)
            note("Thin rim at 0% · Full screen at 100%")
            effectSlider("Melt radius", value: \.edgeCursorSize)
            effectSlider("Refreeze speed", value: \.edgeRecovery)
        }
    }

    private var garlandPanel: some View {
        panel(.lights) {
            settingRow("Placement") {
                ViewThatFits(in: .horizontal) {
                    edgeButtons.labelStyle(.titleAndIcon)
                    edgeButtons.labelStyle(.iconOnly)
                }
            }
            settingRow("Color") {
                HStack(spacing: 8) {
                    ForEach(WallpaperLightsPalette.allCases) { palette in swatch(palette) }
                    if viewModel.wallpaperEffects.lightsPalette == .custom {
                        ColorPicker("Custom garland color", selection: garlandColor, supportsOpacity: false)
                            .labelsHidden()
                    }
                    ViewThatFits(in: .horizontal) {
                        Text(viewModel.wallpaperEffects.lightsPalette.title)
                            .font(.system(size: 13))
                            .foregroundStyle(adaptiveGlassAppearance.centerTextTone.secondaryTextColor)
                            .fixedSize()
                        // The swatches name themselves on hover when there is no room.
                        Color.clear.frame(width: 0, height: 0)
                    }
                }
            }
            settingRow("Mode") {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) { patternButtons }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 62), spacing: 5)], spacing: 5) { patternButtons }
                }
            }
            effectSlider("Brightness", value: \.lightsBrightness)
            if viewModel.wallpaperEffects.lightsPattern != .steady {
                effectSlider("Blink speed", value: \.lightsSpeed)
            }
            effectSlider("Bulb size", value: \.lightsSize)
            note("Bulbs swing when the cursor brushes past them.")
        }
    }

    private var edgeButtons: some View {
        HStack(spacing: 6) {
            ForEach(WallpaperLightsEdge.allCases) { edge in
                let isOn = viewModel.wallpaperEffects.lightsEdges.contains(edge)
                Button { toggleGarland(edge) } label: {
                    Label(edge.title, systemImage: edge.symbolName)
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.vertical, 5)
                }
                .buttonStyle(WallpaperEffectsChoiceButtonStyle(isSelected: isOn, isGlass: false))
                .help(isOn && viewModel.wallpaperEffects.lightsEdges.count == 1
                    ? "The garland needs at least one edge." : "Hang lights along the \(edge.rawValue) edge.")
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }

    private var patternButtons: some View {
        ForEach(WallpaperLightsPattern.allCases) { pattern in
            let isOn = viewModel.wallpaperEffects.lightsPattern == pattern
            Button { viewModel.setWallpaperEffect(\.lightsPattern, pattern) } label: {
                Text(pattern.title)
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.vertical, 5)
            }
            .buttonStyle(WallpaperEffectsChoiceButtonStyle(isSelected: isOn, isGlass: false))
            .help(pattern.detail)
            .accessibilityAddTraits(isOn ? .isSelected : [])
        }
    }

    private var waterPanel: some View {
        panel(.water) {
            effectSlider("Max water level", value: \.waterLevel)
            note("Water rises from the bottom up to this level · 0% empty · 100% full screen")
            effectSlider("Wave strength", value: \.waterStrength)
            effectSlider("Cursor radius", value: \.waterCursorRadius)
            note("A tiny air pocket follows the cursor underwater. Set to 0% to turn the pocket off.")
        }
    }

    private var bubblesPanel: some View {
        panel(.bubbles) {
            effectSlider("Amount", value: \.bubblesAmount)
            effectSlider("Bubble size", value: \.bubblesSize)
            effectSlider("Rise speed", value: \.bubblesSpeed)
        }
    }

    /// The last edge stays on: a garland that hangs nowhere looks broken.
    private func toggleGarland(_ edge: WallpaperLightsEdge) {
        var edges = viewModel.wallpaperEffects.lightsEdges
        if let index = edges.firstIndex(of: edge) {
            guard edges.count > 1 else { return }
            edges.remove(at: index)
        } else { edges.append(edge) }
        viewModel.setWallpaperEffect(\.lightsEdges, edges)
    }

    private var garlandColor: Binding<Color> {
        Binding(get: { Color(viewModel.wallpaperEffects.lightsColor) }, set: { color in
            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
            viewModel.setWallpaperEffect(\.lightsColor, WallpaperLightsColor(red: rgb.redComponent,
                green: rgb.greenComponent, blue: rgb.blueComponent))
        })
    }

    private func swatch(_ palette: WallpaperLightsPalette) -> some View {
        let isOn = viewModel.wallpaperEffects.lightsPalette == palette
        let colors = palette.colors(custom: viewModel.wallpaperEffects.lightsColor).map { Color($0) }
        // Hard stops show the actual bulbs instead of blending them.
        let stops = colors.enumerated().flatMap { index, color in [
            Gradient.Stop(color: color, location: Double(index) / Double(colors.count)),
            Gradient.Stop(color: color, location: Double(index + 1) / Double(colors.count))] }
        return Button { viewModel.setWallpaperEffect(\.lightsPalette, palette) } label: {
            Circle()
                .fill(AngularGradient(gradient: Gradient(stops: stops), center: .center))
                .frame(width: 20, height: 20)
                .overlay {
                    if palette == .custom {
                        Image(systemName: "eyedropper").font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white).shadow(color: .black.opacity(0.7), radius: 1)
                    }
                }
                .padding(3)
                .overlay {
                    Circle().stroke(isOn ? Color.accentColor
                        : adaptiveGlassAppearance.centerTextTone.primaryTextColor.opacity(0.18), lineWidth: isOn ? 2.5 : 1)
                }
                .contentShape(Circle())
        }
        .buttonStyle(AuraPlainPressButtonStyle())
        .help(palette.title)
        .accessibilityLabel(palette.title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func settingRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 128, alignment: .leading)
                .shadow(color: adaptiveGlassAppearance.centerTextTone.textShadowColor, radius: 0.6)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func panel<Content: View>(_ preset: WallpaperEffectsPreset, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(preset.title, systemImage: preset.symbolName)
                .font(.system(size: 15, weight: .semibold))
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background {
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            shape.fill(adaptiveGlassAppearance.centerTextTone.primaryTextColor.opacity(0.05))
                .overlay { shape.stroke(adaptiveGlassAppearance.centerTextTone.primaryTextColor.opacity(0.10), lineWidth: 0.8) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(preset.title)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(adaptiveGlassAppearance.centerTextTone.secondaryTextColor)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - More effects

    private var moreEffects: some View {
            VStack(alignment: .leading, spacing: 14) {
                effectSlider("Smoothing", value: \.smoothing)
                effectSlider("Ambient speed", value: \.ambientSpeed)

                Toggle("Parallax", isOn: binding(\.parallaxEnabled))
                if viewModel.wallpaperEffects.parallaxEnabled {
                    effectSlider("Depth", value: \.parallaxAmount)
                    note("Adds a slight crop so movement keeps the edges covered.")
                }

                lightColorMenu
                Toggle("Soft glow", isOn: binding(\.glowEnabled))
                if viewModel.wallpaperEffects.glowEnabled {
                    effectSlider("Glow intensity", value: \.glowIntensity)
                    effectSlider("Glow size", value: \.glowSize)
                }

                Toggle("Lens flare", isOn: binding(\.flareEnabled))
                if viewModel.wallpaperEffects.flareEnabled {
                    effectSlider("Flare intensity", value: \.flareIntensity)
                }

                Toggle("Light reflections", isOn: binding(\.reflectionEnabled))
                if viewModel.wallpaperEffects.reflectionEnabled {
                    effectSlider("Reflection", value: \.reflectionIntensity)
                }

                Toggle("Bloom", isOn: binding(\.bloomEnabled))
                if viewModel.wallpaperEffects.bloomEnabled {
                    effectSlider("Bloom intensity", value: \.bloomIntensity)
                    effectSlider("Bloom radius", value: \.bloomRadius)
                }

                Toggle("Blur", isOn: binding(\.blurEnabled))
                if viewModel.wallpaperEffects.blurEnabled {
                    effectSlider("Blur amount", value: \.blurAmount)
                }

                Toggle("Sparkles", isOn: binding(\.sparkleEnabled))
                if viewModel.wallpaperEffects.sparkleEnabled {
                    effectSlider("Sparkle density", value: \.sparkleAmount)
                }

                Toggle("Falling Rain", isOn: binding(\.rainEnabled))
                if viewModel.wallpaperEffects.rainEnabled {
                    rainColorMenu
                    effectSlider("Rain density", value: \.rainAmount)
                    effectSlider("Rain speed", value: \.rainSpeed)
                    effectSlider("Wind direction", value: \.rainAngle)
                    effectSlider("Rain blur", value: \.rainBlur)
                    note("Three depth layers, gentle wind gusts and lighting sampled from the wallpaper. Cursor movement adds a small parallax.")
                }

                Toggle("Rain on Glass", isOn: binding(\.glassRainEnabled))
                if viewModel.wallpaperEffects.glassRainEnabled {
                    effectSlider("Glass intensity", value: \.glassRainIntensity)
                    Toggle("Sliding drops", isOn: binding(\.glassRainSlidingEnabled))
                        .help("Let large drops collect water and run down the glass. Turn off to keep beads still.")
                    if viewModel.wallpaperEffects.glassRainSlidingEnabled {
                        effectSlider("Sliding speed", value: \.glassRainSpeed)
                        effectSlider("Glass wind", value: \.glassRainWind)
                    }
                    effectSlider("Glass blur", value: \.glassRainBlur)
                    effectSlider("Refraction", value: \.glassRainRefraction)
                    note("Wet glass refracts both the wallpaper and Falling Rain. Sliding drops collect beads, merge and leave connected water trails.")
                }

                note("Parallax moves the wallpaper, distant light and foreground particles at different depths. Flat media uses simulated depth.")
            }
            .padding(.top, 10)
    }

    private var lightColorMenu: some View {
        colorMenu("Light color", selection: binding(\.tint), options: WallpaperEffectsTint.allCases, name: { $0.title })
    }

    private var rainColorMenu: some View {
        let rgb = viewModel.wallpaperEffects.rainColor.rgb
        return colorMenu("Rain color", selection: binding(\.rainColor), options: WallpaperRainColor.allCases,
            name: { $0.title }, swatch: Color(red: rgb.red, green: rgb.green, blue: rgb.blue))
    }

    private func colorMenu<Value: Identifiable & Hashable>(_ title: String, selection: Binding<Value>,
        options: [Value], name: @escaping (Value) -> String, swatch: Color? = nil) -> some View {
        HStack(spacing: 10) {
            Text(title)
            if let swatch {
                Circle().fill(swatch).frame(width: 9, height: 9).accessibilityHidden(true)
            }
            Menu {
                Picker(title, selection: selection) {
                    ForEach(options) { option in Text(name(option)).tag(option) }
                }
                .pickerStyle(.inline)
            } label: {
                Text(name(selection.wrappedValue))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .modifier(AuraGlassInsetCardModifier(cornerRadius: 9))
            .fixedSize()
            .accessibilityLabel(title)
            .accessibilityValue(name(selection.wrappedValue))
        }
    }

    /// Settings switches share one column on the right edge, as in the other sections.
    private func rightAlignedSwitch(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .tint(.accentColor)
    }

    private func binding<Value>(_ key: WritableKeyPath<WallpaperEffectsSettings, Value>) -> Binding<Value> {
        Binding(get: { viewModel.wallpaperEffects[keyPath: key] },
                set: { viewModel.setWallpaperEffect(key, $0) })
    }

    private func effectSlider(_ title: String, value key: WritableKeyPath<WallpaperEffectsSettings, Double>) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 128, alignment: .leading)
                .shadow(color: adaptiveGlassAppearance.centerTextTone.textShadowColor, radius: 0.6)
            AuraLegacySpeedSlider(value: viewModel.wallpaperEffects[keyPath: key], range: 0...1, step: 0.01,
                onValueChanged: { viewModel.setWallpaperEffect(key, $0) }, onEditingChanged: { _ in },
                textTone: adaptiveGlassAppearance.centerTextTone, isEmphasized: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityValue(Text(viewModel.wallpaperEffects[keyPath: key], format: .percent.precision(.fractionLength(0))))
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: adjust(key, by: 0.01)
                    case .decrement: adjust(key, by: -0.01)
                    @unknown default: break
                    }
                }
                .focusable()
                .modifier(WallpaperEffectsFocusAppearance())
                .onMoveCommand { direction in
                    switch direction {
                    case .right, .up: adjust(key, by: 0.01)
                    case .left, .down: adjust(key, by: -0.01)
                    default: break
                    }
                }
            Text(viewModel.wallpaperEffects[keyPath: key], format: .percent.precision(.fractionLength(0)))
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .foregroundStyle(adaptiveGlassAppearance.centerTextTone.primaryTextColor)
                .shadow(color: adaptiveGlassAppearance.centerTextTone.textShadowColor, radius: 0.6)
                .frame(width: 48, alignment: .trailing)
        }
    }

    private func adjust(_ key: WritableKeyPath<WallpaperEffectsSettings, Double>, by amount: Double) {
        viewModel.setWallpaperEffect(key, min(1, max(0, viewModel.wallpaperEffects[keyPath: key] + amount)))
    }
}

private struct WallpaperEffectsFocusAppearance: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content.focusEffectDisabled()
        } else {
            content
        }
    }
}

/// A selectable tile or chip. Selection is a solid fill, so it stays clear on
/// any wallpaper behind the glass.
private struct WallpaperEffectsChoiceButtonStyle: ButtonStyle {
    let isSelected: Bool
    var isGlass = true

    func makeBody(configuration: Configuration) -> some View {
        Choice(configuration: configuration, isSelected: isSelected, isGlass: isGlass)
    }

    private struct Choice: View {
        let configuration: Configuration
        let isSelected: Bool
        let isGlass: Bool
        @Environment(\.adaptiveGlassAppearance) private var appearance

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: isGlass ? 12 : 8, style: .continuous)
            let text = appearance.centerTextTone.primaryTextColor
            configuration.label
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 6)
                .foregroundStyle(isSelected ? Color.white : text)
                .background {
                    if isSelected { shape.fill(Color.accentColor) }
                    else if !isGlass { shape.fill(text.opacity(0.08)) }
                }
                .modifier(AuraGlassInsetCardModifier(cornerRadius: 12, enabled: isGlass))
                .contentShape(shape)
                .opacity(configuration.isPressed ? 0.75 : 1)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.18), value: isSelected)
        }
    }
}

private extension Color {
    init(_ color: WallpaperLightsColor) {
        self.init(.sRGB, red: color.red, green: color.green, blue: color.blue)
    }
}

private extension WallpaperEffectsPreset {
    var symbolName: String {
        switch self {
        case .frost: return "snowflake"
        case .lights: return "lightbulb.fill"
        case .water: return "drop.fill"
        case .bubbles: return "bubbles.and.sparkles.fill"
        default: return "sparkles"
        }
    }
}

private extension WallpaperLightsEdge {
    var symbolName: String {
        switch self {
        case .top: return "rectangle.topthird.inset.filled"
        case .bottom: return "rectangle.bottomthird.inset.filled"
        case .left: return "rectangle.leftthird.inset.filled"
        case .right: return "rectangle.rightthird.inset.filled"
        }
    }
}

private extension WallpaperLightsPattern {
    var detail: String {
        switch self {
        case .steady: return "Every bulb stays lit."
        case .twinkle: return "Each bulb shimmers at its own pace."
        case .chase: return "Light runs along the garland."
        case .blink: return "Neighboring bulbs take turns."
        case .fade: return "The whole garland breathes slowly."
        }
    }
}
