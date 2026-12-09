import AuraWallpaperCore
import SwiftUI

struct WallpaperEffectsSettingsSection: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.adaptiveGlassAppearance) private var adaptiveGlassAppearance
    @State private var isExpanded: Bool

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        _isExpanded = State(initialValue: viewModel.wallpaperEffects.enabled)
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
            Toggle("Enable wallpaper effects", isOn: binding(\.enabled))
                .toggleStyle(.switch)
            Text("Applies to the Desktop, Lock Screen and this preview, for photos, videos, terminal and web wallpapers.")
                .font(.system(size: 13))
                .foregroundStyle(adaptiveGlassAppearance.centerTextTone.secondaryTextColor)

            if viewModel.wallpaperEffects.enabled {
                AuraGlassContentGroup(spacing: 8) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 8)], alignment: .leading, spacing: 8) {
                        ForEach(WallpaperEffectsPreset.allCases) { preset in
                            Button(preset.title) { viewModel.applyWallpaperEffectsPreset(preset) }
                                .buttonStyle(AuraGlassButtonStyle(fillWidth: true))
                                .help(preset.detail)
                        }
                    }
                }

                Toggle("React to cursor", isOn: binding(\.reactsToCursor))
                    .help("Follow the cursor on its display. Turn off for gentle automatic motion.")
                effectSlider("Smoothing", value: \.smoothing)
                effectSlider("Ambient speed", value: \.ambientSpeed)

                Toggle("Water", isOn: binding(\.waterEnabled))
                if viewModel.wallpaperEffects.waterEnabled {
                    effectSlider("Max water level", value: \.waterLevel)
                    Text("Water rises from the bottom up to this level · 0% empty · 100% full screen")
                        .font(.system(size: 12)).foregroundStyle(adaptiveGlassAppearance.centerTextTone.secondaryTextColor)
                    effectSlider("Wave strength", value: \.waterStrength)
                    effectSlider("Cursor radius", value: \.waterCursorRadius)
                    Text("A tiny air pocket follows the cursor underwater. Set to 0% to turn the pocket off.")
                        .font(.system(size: 12)).foregroundStyle(adaptiveGlassAppearance.centerTextTone.secondaryTextColor)
                    Text("Drop the cursor into the water like a stone: the faster it plunges, the deeper the crater, the higher the splash and the stronger the rings. A slow touch only ripples. Move underwater to stir waves.")
                        .font(.system(size: 13)).foregroundStyle(adaptiveGlassAppearance.centerTextTone.secondaryTextColor)
                }
                Toggle("Sand", isOn: binding(\.sandEnabled))
                if viewModel.wallpaperEffects.sandEnabled {
                    effectSlider("Sand depth", value: \.sandDepth)
                    effectSlider("Brush radius", value: \.sandCursorRadius)
                    Text("Grains scatter around the cursor and gradually settle back into place.")
                        .font(.system(size: 13)).foregroundStyle(adaptiveGlassAppearance.centerTextTone.secondaryTextColor)
                }

                Divider()
                Toggle("Frost", isOn: binding(\.edgeEffectEnabled))
                if viewModel.wallpaperEffects.edgeEffectEnabled {
                    effectSlider("Edge intensity", value: \.edgeIntensity)
                    effectSlider(viewModel.wallpaperEffects.edgeMaterial == .frost ? "Freeze reach" : "Edge reach", value: \.edgeCoverage)
                    Text("Thin rim at 0% · Full screen at 100%")
                        .font(.system(size: 12)).foregroundStyle(adaptiveGlassAppearance.centerTextTone.secondaryTextColor)
                    effectSlider("Melt radius", value: \.edgeCursorSize)
                    Text("Controls how much the cursor clears, from a small spot to a wide circle.")
                        .font(.system(size: 12)).foregroundStyle(adaptiveGlassAppearance.centerTextTone.secondaryTextColor)
                    effectSlider("Recovery speed", value: \.edgeRecovery)
                    Text(viewModel.wallpaperEffects.edgeMaterial.detail)
                        .font(.system(size: 13)).foregroundStyle(adaptiveGlassAppearance.centerTextTone.secondaryTextColor)
                }

                Toggle("Parallax", isOn: binding(\.parallaxEnabled))
                if viewModel.wallpaperEffects.parallaxEnabled {
                    effectSlider("Depth", value: \.parallaxAmount)
                    Text("Adds a slight crop so movement keeps the edges covered.")
                        .font(.system(size: 13)).foregroundStyle(adaptiveGlassAppearance.centerTextTone.secondaryTextColor)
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
                    Text("Three depth layers, gentle wind gusts and lighting sampled from the wallpaper. Cursor movement adds a small parallax.")
                        .font(.system(size: 13)).foregroundStyle(adaptiveGlassAppearance.centerTextTone.secondaryTextColor)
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
                    Text("Wet glass refracts both the wallpaper and Falling Rain. Sliding drops collect beads, merge and leave connected water trails.")
                        .font(.system(size: 13)).foregroundStyle(adaptiveGlassAppearance.centerTextTone.secondaryTextColor)
                }

                Text("Parallax moves the wallpaper, distant light and foreground particles at different depths. Flat media uses simulated depth.")
                    .font(.system(size: 13)).foregroundStyle(adaptiveGlassAppearance.centerTextTone.secondaryTextColor)

                Text("Effects pause with playback, sleep and Reduce Motion. Low Power Mode uses 30 fps. The Desktop and Lock Screen share these settings.")
                    .font(.system(size: 13)).foregroundStyle(adaptiveGlassAppearance.centerTextTone.secondaryTextColor)
                Button("Reset effects") { viewModel.resetWallpaperEffects() }
                    .buttonStyle(AuraGlassButtonStyle(fillWidth: false))
            }
        }
        .font(.system(size: 15, weight: .medium))
        .toggleStyle(.checkbox)
        .padding(.top, 8)
        .padding(.leading, 4)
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
