import Foundation

public enum WallpaperEffectsTint: String, Codable, CaseIterable, Identifiable, Sendable {
    case pearl, warm, aurora
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .pearl: return "Pearl"
        case .warm: return "Warm"
        case .aurora: return "Aurora"
        }
    }
}

/// Desktop presentation preferences, deliberately separate from playback and login registration.
public struct WallpaperEffectsSettings: Codable, Equatable, Sendable {
    public var enabled = false
    public var reactsToCursor = true
    public var smoothing = 0.55
    public var parallaxEnabled = true
    public var parallaxAmount = 0.35
    public var glowEnabled = true
    public var glowIntensity = 0.35
    public var glowSize = 0.5
    public var flareEnabled = false
    public var flareIntensity = 0.35
    public var reflectionEnabled = false
    public var reflectionIntensity = 0.3
    public var bloomEnabled = false
    public var bloomIntensity = 0.35
    public var bloomRadius = 0.4
    public var blurEnabled = false
    public var blurAmount = 0.15
    public var sparkleEnabled = false
    public var sparkleAmount = 0.35
    public var rainEnabled = false
    public var rainAmount = 0.45
    public var rainSpeed = 0.5
    public var rainAngle = 0.5
    public var rainBlur = 0.25
    public var glassRainEnabled = false
    public var glassRainSlidingEnabled = true
    public var glassRainIntensity = 0.45
    public var glassRainSpeed = 0.35
    public var glassRainWind = 0.5
    public var glassRainBlur = 0.2
    public var glassRainRefraction = 0.5
    public var edgeEffectEnabled = false
    public var edgeMaterial: WallpaperEdgeMaterial = .frost
    public var edgeIntensity = 0.75
    public var edgeCoverage = 0.45
    public var edgeCursorSize = 0.45
    public var edgeRecovery = 0.45
    public var atmosphere: WallpaperAtmosphere = .none
    public var atmosphereIntensity = 0.55
    public var lightsEnabled = false
    public var lightsEdges: [WallpaperLightsEdge] = [.top]
    public var lightsPattern: WallpaperLightsPattern = .twinkle
    public var lightsPalette: WallpaperLightsPalette = .multicolor
    public var lightsColor = WallpaperLightsColor(red: 1, green: 0.42, blue: 0.22)
    public var lightsBrightness = 0.8
    public var lightsSpeed = 0.35
    public var lightsSize = 0.45
    public var bubblesEnabled = false
    public var bubblesAmount = 0.45
    public var bubblesSize = 0.45
    public var bubblesSpeed = 0.35
    public var waterEnabled = false
    public var waterLevel = 0.28
    public var waterStrength = 0.55
    public var waterCursorRadius = 0.20
    public var rainColor: WallpaperRainColor = .blue
    public var ambientSpeed = 0.3
    public var tint: WallpaperEffectsTint = .pearl

    public init() {}

    public var hasVisibleEffects: Bool {
        hasAnimatedEffects || (enabled && ((bloomEnabled && bloomIntensity > 0) || (blurEnabled && blurAmount > 0)))
    }

    public var hasAnimatedEffects: Bool {
        enabled && ((parallaxEnabled && parallaxAmount > 0)
            || (glowEnabled && glowIntensity > 0)
            || (flareEnabled && flareIntensity > 0)
            || (reflectionEnabled && reflectionIntensity > 0)
            || (sparkleEnabled && sparkleAmount > 0)
            || (rainEnabled && rainAmount > 0)
            || (glassRainEnabled && glassRainIntensity > 0)
            || (atmosphere != .none && atmosphereIntensity > 0)
            || showsLights
            || showsBubbles
            || (waterEnabled && waterLevel > 0)
            || (edgeEffectEnabled && edgeIntensity > 0))
    }

    var showsLights: Bool { enabled && lightsEnabled && lightsBrightness > 0 && !lightsEdges.isEmpty }
    var showsBubbles: Bool { enabled && bubblesEnabled && bubblesAmount > 0 }
    var showsFrost: Bool { enabled && edgeEffectEnabled && edgeIntensity > 0 }

    public func normalized() -> Self {
        var result = self
        // One canonical order, so equal choices always compare and save alike.
        let edges = WallpaperLightsEdge.allCases.filter(lightsEdges.contains)
        result.lightsEdges = edges.isEmpty ? [.top] : edges
        result.lightsColor = lightsColor.normalized()
        let defaults = Self()
        for key in Self.numericKeys {
            let value = self[keyPath: key]
            result[keyPath: key] = value.isFinite ? min(1, max(0, value)) : defaults[keyPath: key]
        }
        return result
    }

    private static var numericKeys: [WritableKeyPath<Self, Double>] { [
        \.smoothing, \.parallaxAmount, \.glowIntensity, \.glowSize,
        \.flareIntensity, \.reflectionIntensity, \.bloomIntensity, \.bloomRadius, \.blurAmount,
        \.sparkleAmount, \.rainAmount, \.rainSpeed, \.rainAngle, \.rainBlur, \.ambientSpeed,
        \.glassRainIntensity, \.glassRainSpeed, \.glassRainWind, \.glassRainBlur, \.glassRainRefraction,
        \.edgeIntensity, \.edgeCoverage, \.edgeCursorSize, \.edgeRecovery, \.atmosphereIntensity,
        \.lightsBrightness, \.lightsSpeed, \.lightsSize, \.bubblesAmount, \.bubblesSize, \.bubblesSpeed,
        \.waterLevel, \.waterStrength, \.waterCursorRadius
    ] }

    private enum CodingKeys: String, CodingKey {
        case enabled, reactsToCursor, smoothing, parallaxEnabled, parallaxAmount
        case glowEnabled, glowIntensity, glowSize, flareEnabled, flareIntensity
        case reflectionEnabled, reflectionIntensity, bloomEnabled, bloomIntensity, bloomRadius, blurEnabled, blurAmount
        case sparkleEnabled, sparkleAmount, ambientSpeed, tint
        case rainEnabled, rainAmount, rainSpeed, rainAngle, rainColor, rainBlur
        case glassRainEnabled, glassRainSlidingEnabled, glassRainIntensity, glassRainSpeed, glassRainWind, glassRainBlur, glassRainRefraction
        case edgeEffectEnabled, edgeMaterial, edgeIntensity, edgeCoverage, edgeCursorSize, edgeRecovery
        case atmosphere, atmosphereIntensity
        case lightsEnabled, lightsEdges, lightsPattern, lightsPalette, lightsColor, lightsBrightness, lightsSpeed, lightsSize
        case bubblesEnabled, bubblesAmount, bubblesSize, bubblesSpeed
        case waterEnabled, waterLevel, waterStrength, waterCursorRadius
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? enabled
        reactsToCursor = try values.decodeIfPresent(Bool.self, forKey: .reactsToCursor) ?? reactsToCursor
        smoothing = try values.decodeIfPresent(Double.self, forKey: .smoothing) ?? smoothing
        parallaxEnabled = try values.decodeIfPresent(Bool.self, forKey: .parallaxEnabled) ?? parallaxEnabled
        parallaxAmount = try values.decodeIfPresent(Double.self, forKey: .parallaxAmount) ?? parallaxAmount
        glowEnabled = try values.decodeIfPresent(Bool.self, forKey: .glowEnabled) ?? glowEnabled
        glowIntensity = try values.decodeIfPresent(Double.self, forKey: .glowIntensity) ?? glowIntensity
        glowSize = try values.decodeIfPresent(Double.self, forKey: .glowSize) ?? glowSize
        flareEnabled = try values.decodeIfPresent(Bool.self, forKey: .flareEnabled) ?? flareEnabled
        flareIntensity = try values.decodeIfPresent(Double.self, forKey: .flareIntensity) ?? flareIntensity
        reflectionEnabled = try values.decodeIfPresent(Bool.self, forKey: .reflectionEnabled) ?? reflectionEnabled
        reflectionIntensity = try values.decodeIfPresent(Double.self, forKey: .reflectionIntensity) ?? reflectionIntensity
        bloomEnabled = try values.decodeIfPresent(Bool.self, forKey: .bloomEnabled) ?? bloomEnabled
        bloomIntensity = try values.decodeIfPresent(Double.self, forKey: .bloomIntensity) ?? bloomIntensity
        bloomRadius = try values.decodeIfPresent(Double.self, forKey: .bloomRadius) ?? bloomRadius
        blurEnabled = try values.decodeIfPresent(Bool.self, forKey: .blurEnabled) ?? blurEnabled
        blurAmount = try values.decodeIfPresent(Double.self, forKey: .blurAmount) ?? blurAmount
        sparkleEnabled = try values.decodeIfPresent(Bool.self, forKey: .sparkleEnabled) ?? sparkleEnabled
        sparkleAmount = try values.decodeIfPresent(Double.self, forKey: .sparkleAmount) ?? sparkleAmount
        rainEnabled = try values.decodeIfPresent(Bool.self, forKey: .rainEnabled) ?? rainEnabled
        rainAmount = try values.decodeIfPresent(Double.self, forKey: .rainAmount) ?? rainAmount
        rainSpeed = try values.decodeIfPresent(Double.self, forKey: .rainSpeed) ?? rainSpeed
        rainAngle = try values.decodeIfPresent(Double.self, forKey: .rainAngle) ?? rainAngle
        rainBlur = try values.decodeIfPresent(Double.self, forKey: .rainBlur) ?? rainBlur
        glassRainEnabled = try values.decodeIfPresent(Bool.self, forKey: .glassRainEnabled) ?? glassRainEnabled
        glassRainSlidingEnabled = try values.decodeIfPresent(Bool.self, forKey: .glassRainSlidingEnabled) ?? glassRainSlidingEnabled
        glassRainIntensity = try values.decodeIfPresent(Double.self, forKey: .glassRainIntensity) ?? glassRainIntensity
        glassRainSpeed = try values.decodeIfPresent(Double.self, forKey: .glassRainSpeed) ?? glassRainSpeed
        glassRainWind = try values.decodeIfPresent(Double.self, forKey: .glassRainWind) ?? glassRainWind
        glassRainBlur = try values.decodeIfPresent(Double.self, forKey: .glassRainBlur) ?? glassRainBlur
        glassRainRefraction = try values.decodeIfPresent(Double.self, forKey: .glassRainRefraction) ?? glassRainRefraction
        edgeEffectEnabled = try values.decodeIfPresent(Bool.self, forKey: .edgeEffectEnabled) ?? edgeEffectEnabled
        edgeIntensity = try values.decodeIfPresent(Double.self, forKey: .edgeIntensity) ?? edgeIntensity
        edgeCoverage = try values.decodeIfPresent(Double.self, forKey: .edgeCoverage) ?? edgeCoverage
        edgeCursorSize = try values.decodeIfPresent(Double.self, forKey: .edgeCursorSize) ?? edgeCursorSize
        edgeRecovery = try values.decodeIfPresent(Double.self, forKey: .edgeRecovery) ?? edgeRecovery
        if let raw = try values.decodeIfPresent(String.self, forKey: .edgeMaterial) {
            edgeMaterial = WallpaperEdgeMaterial(rawValue: raw) ?? .frost
        }
        if let raw = try values.decodeIfPresent(String.self, forKey: .atmosphere) {
            atmosphere = WallpaperAtmosphere(rawValue: raw) ?? .none
        }
        atmosphereIntensity = try values.decodeIfPresent(Double.self, forKey: .atmosphereIntensity) ?? atmosphereIntensity
        lightsEnabled = try values.decodeIfPresent(Bool.self, forKey: .lightsEnabled) ?? lightsEnabled
        if let raw = try values.decodeIfPresent([String].self, forKey: .lightsEdges) {
            lightsEdges = raw.compactMap(WallpaperLightsEdge.init(rawValue:))
        }
        if let raw = try values.decodeIfPresent(String.self, forKey: .lightsPattern) {
            lightsPattern = WallpaperLightsPattern(rawValue: raw) ?? lightsPattern
        }
        if let raw = try values.decodeIfPresent(String.self, forKey: .lightsPalette) {
            lightsPalette = WallpaperLightsPalette(rawValue: raw) ?? lightsPalette
        }
        lightsColor = try values.decodeIfPresent(WallpaperLightsColor.self, forKey: .lightsColor) ?? lightsColor
        lightsBrightness = try values.decodeIfPresent(Double.self, forKey: .lightsBrightness) ?? lightsBrightness
        lightsSpeed = try values.decodeIfPresent(Double.self, forKey: .lightsSpeed) ?? lightsSpeed
        lightsSize = try values.decodeIfPresent(Double.self, forKey: .lightsSize) ?? lightsSize
        bubblesEnabled = try values.decodeIfPresent(Bool.self, forKey: .bubblesEnabled) ?? bubblesEnabled
        bubblesAmount = try values.decodeIfPresent(Double.self, forKey: .bubblesAmount) ?? bubblesAmount
        bubblesSize = try values.decodeIfPresent(Double.self, forKey: .bubblesSize) ?? bubblesSize
        bubblesSpeed = try values.decodeIfPresent(Double.self, forKey: .bubblesSpeed) ?? bubblesSpeed
        waterEnabled = try values.decodeIfPresent(Bool.self, forKey: .waterEnabled) ?? waterEnabled
        waterLevel = try values.decodeIfPresent(Double.self, forKey: .waterLevel) ?? waterLevel
        waterStrength = try values.decodeIfPresent(Double.self, forKey: .waterStrength) ?? waterStrength
        waterCursorRadius = try values.decodeIfPresent(Double.self, forKey: .waterCursorRadius) ?? waterCursorRadius
        // Retired edge materials become the new atmosphere effects. Existing
        // Frost preferences, including its cursor and coverage controls, stay intact.
        if edgeMaterial != .frost {
            if edgeEffectEnabled {
                if atmosphere == .none { atmosphere = edgeMaterial == .embers ? .sunlight : .fireflies }
                edgeEffectEnabled = false
            }
            edgeMaterial = .frost
        }
        if let rawRainColor = try values.decodeIfPresent(String.self, forKey: .rainColor) {
            rainColor = WallpaperRainColor(rawValue: rawRainColor) ?? .blue
        }
        ambientSpeed = try values.decodeIfPresent(Double.self, forKey: .ambientSpeed) ?? ambientSpeed
        if let rawTint = try values.decodeIfPresent(String.self, forKey: .tint) {
            tint = WallpaperEffectsTint(rawValue: rawTint) ?? .pearl
        }
        self = normalized()
    }
}

public enum WallpaperEffectsPreset: String, CaseIterable, Identifiable, Sendable {
    case aurora, sunlight, fireflies, frost, mist, drizzle
    case lights, water, bubbles
    public static let allCases: [Self] = [.frost, .lights, .water, .bubbles]
    public var id: String { rawValue }
    public var title: String { self == .lights ? "Garland" : rawValue.capitalized }

    public var settings: WallpaperEffectsSettings {
        var result = WallpaperEffectsSettings()
        result.enabled = true
        switch self {
        case .aurora:
            result.atmosphere = .aurora
            result.atmosphereIntensity = 0.62
            result.ambientSpeed = 0.16
            result.smoothing = 0.8
        case .sunlight:
            result.atmosphere = .sunlight
            result.atmosphereIntensity = 0.65
            result.ambientSpeed = 0.18
            result.tint = .warm
        case .fireflies:
            result.atmosphere = .fireflies
            result.atmosphereIntensity = 0.7
            result.ambientSpeed = 0.28
        case .mist:
            result.atmosphere = .mist
            result.atmosphereIntensity = 0.5
            result.ambientSpeed = 0.2
        case .drizzle:
            result.rainEnabled = true
            result.rainAmount = 0.18
            result.rainSpeed = 0.18
            result.rainAngle = 0.54
            result.rainBlur = 0.12
            result.rainColor = .white
        case .frost:
            result.edgeEffectEnabled = true
        case .lights:
            result.lightsEnabled = true
        case .bubbles:
            result.bubblesEnabled = true
        case .water:
            result.waterEnabled = true
        }
        result.parallaxEnabled = false
        result.glowEnabled = false
        return result
    }

    public var detail: String {
        switch self {
        case .frost: return WallpaperEdgeMaterial.frost.detail
        case .drizzle: return "Fine, lightly windblown rain with a clear view of the wallpaper."
        case .lights: return "A garland of lights along any edge of the screen. Combine it with Frost, Water or Bubbles."
        case .bubbles: return "Soap bubbles drift upward. Nudge them with the cursor, or flick through one to pop it."
        case .water: return "Water fills from below to the level you choose. Drop the cursor in like a stone: a faster plunge makes a bigger splash and stronger rings."
        default: return settings.atmosphere.detail
        }
    }
}

public extension WallpaperEffectsSettings {
    /// Whether the effect behind a one-click button is on.
    func isActive(_ preset: WallpaperEffectsPreset) -> Bool {
        guard enabled else { return false }
        switch preset {
        case .frost: return edgeEffectEnabled
        case .lights: return lightsEnabled
        case .water: return waterEnabled
        case .bubbles: return bubblesEnabled
        case .drizzle: return rainEnabled
        case .aurora, .sunlight, .fireflies, .mist: return atmosphere == preset.settings.atmosphere
        }
    }

    /// Effects that are only reachable under More Effects.
    var usesAdvancedEffects: Bool {
        enabled && (parallaxEnabled || glowEnabled || flareEnabled || reflectionEnabled || bloomEnabled
            || blurEnabled || sparkleEnabled || rainEnabled || glassRainEnabled)
    }

    /// Turns a one-click effect on or off. Garland hangs in front of Frost,
    /// Water or Bubbles; those three replace each other and leave it hanging.
    /// Sliders keep their values, so returning to an effect never loses its tuning.
    func toggling(_ preset: WallpaperEffectsPreset) -> Self {
        var result = self
        guard !isActive(preset) else {
            result.set(preset, false)
            return result
        }
        let scenes: [WallpaperEffectsPreset] = [.frost, .water, .bubbles]
        let hasScene = scenes.contains(where: isActive)
        let hasGarland = isActive(.lights)
        let joins = preset == .lights ? hasScene : scenes.contains(preset) && hasGarland && !hasScene
        if !joins {
            result.parallaxEnabled = false; result.glowEnabled = false
            result.flareEnabled = false; result.reflectionEnabled = false
            result.bloomEnabled = false; result.blurEnabled = false
            result.sparkleEnabled = false; result.rainEnabled = false; result.glassRainEnabled = false
            result.edgeEffectEnabled = false; result.waterEnabled = false; result.bubblesEnabled = false
            result.lightsEnabled = scenes.contains(preset) && hasGarland
            result.atmosphere = .none
        }
        result.enabled = true
        result.set(preset, true)
        return result
    }

    private mutating func set(_ preset: WallpaperEffectsPreset, _ on: Bool) {
        switch preset {
        case .frost: edgeEffectEnabled = on
        case .lights: lightsEnabled = on
        case .water: waterEnabled = on
        case .bubbles: bubblesEnabled = on
        case .drizzle: rainEnabled = on
        case .aurora, .sunlight, .fireflies, .mist: atmosphere = on ? preset.settings.atmosphere : .none
        }
    }
}
