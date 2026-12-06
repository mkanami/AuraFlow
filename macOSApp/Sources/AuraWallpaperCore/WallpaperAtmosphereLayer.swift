import Foundation
import QuartzCore

/// A bounded sprite pool; each frame changes only transforms and opacity.
final class WallpaperAtmosphereLayer: CALayer {
    private var sprites: [CALayer] = []
    private var textures: [WallpaperAtmosphere: [CGImage]] = [:]
    private var configuredStyle: WallpaperAtmosphere = .none
    private var configuredSize = CGSize.zero
    private(set) var textureGeneration = 0

    override init() {
        super.init()
        name = "atmosphere"
        masksToBounds = true
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func render(settings: WallpaperEffectsSettings, motion: WallpaperEffectsMotion, size: CGSize) {
        guard settings.enabled, settings.atmosphere != .none, settings.atmosphereIntensity > 0,
              size.width > 0, size.height > 0 else {
            isHidden = true
            return
        }
        let style = settings.atmosphere
        configure(style: style, size: size)
        isHidden = false
        opacity = Float(settings.atmosphereIntensity)
        let t = motion.time
        let pointer = settings.reactsToCursor ? motion.pointer : .zero
        let focus = CGPoint(x: (pointer.x + 1) * 0.5, y: (pointer.y + 1) * 0.5)
        let presence = settings.reactsToCursor ? motion.presence : 0
        for (index, sprite) in sprites.enumerated() where !sprite.isHidden {
            let i = Double(index), seed = i + 1
            switch style {
            case .aurora:
                sprite.position = CGPoint(x: size.width * (0.46 + sin(t * 0.18 + i * 2) * 0.045 + pointer.x * 0.025),
                    y: size.height * (0.66 - i * 0.14 + sin(t * 0.22 + i) * 0.045 + pointer.y * 0.025))
                sprite.setAffineTransform(CGAffineTransform(rotationAngle: -0.15 + i * 0.11 + sin(t * 0.12 + i) * 0.05))
                sprite.opacity = Float(0.65 + sin(t * 0.35 + i * 2) * 0.16)
            case .sunlight:
                sprite.position = CGPoint(x: size.width * (0.12 + i * 0.15 + pointer.x * 0.012), y: size.height * 1.10)
                sprite.setAffineTransform(CGAffineTransform(rotationAngle: 0.32 + i * 0.10 + sin(t * 0.16) * 0.035 + pointer.x * 0.025))
                sprite.opacity = Float(0.70 + sin(t * 0.25 + i * 1.3) * 0.10)
            case .fireflies:
                var x = fraction(seed * 0.61803398875) + sin(t * 0.42 + seed * 2.4) * 0.026
                let phase = fraction(seed * 0.41421356237 + t * (0.005 + fraction(seed * 0.31) * 0.004))
                var y = 0.08 + phase * 0.76
                let dx = x - focus.x, dy = y - focus.y
                let push = exp(-(dx * dx + dy * dy) * 32) * presence
                x += dx * push * 0.42; y += dy * push * 0.42
                sprite.position = CGPoint(x: x * size.width, y: y * size.height)
                let pulse = (sin(t * (0.65 + fraction(seed * 0.71) * 0.55) + seed * 2.1) + 1) * 0.5
                let fade = min(1, min(phase, 1 - phase) * 10)
                sprite.opacity = Float((0.12 + pow(pulse, 2) * 0.80) * fade)
            case .mist:
                var x = 0.12 + i * 0.24 + sin(t * 0.12 + i * 2) * 0.13
                var y = 0.04 + fraction(seed * 0.37) * 0.20 + sin(t * 0.17 + i) * 0.025
                let dx = x - focus.x, dy = y - focus.y
                let push = exp(-(dx * dx + dy * dy) * 12) * presence
                x += dx * push * 0.16; y += dy * push * 0.16
                sprite.position = CGPoint(x: x * size.width, y: y * size.height)
                sprite.setAffineTransform(CGAffineTransform(rotationAngle: sin(t * 0.1 + i) * 0.04))
                sprite.opacity = Float((0.6 + sin(t * 0.2 + i * 1.8) * 0.15) * (1 - push * 0.35))
            case .none: break
            }
        }
    }

    private func configure(style: WallpaperAtmosphere, size: CGSize) {
        guard configuredStyle != style || configuredSize != size else { return }
        configuredStyle = style; configuredSize = size
        frame = CGRect(origin: .zero, size: size)
        if textures[style] == nil {
            let variants = style == .fireflies ? 2 : 3
            textures[style] = (0..<variants).compactMap { WallpaperAtmosphereTexture.make(style: style, variant: $0) }
            textureGeneration += 1
        }
        guard let images = textures[style], !images.isEmpty else { return }
        let count = style == .fireflies ? 28 : (style == .mist ? 4 : 3)
        while sprites.count < count {
            let sprite = CALayer()
            sprite.contentsGravity = .resize
            sprite.minificationFilter = .trilinear
            sprite.magnificationFilter = .linear
            addSublayer(sprite); sprites.append(sprite)
        }
        let unit = min(size.width, size.height)
        for (index, sprite) in sprites.enumerated() {
            sprite.isHidden = index >= count
            guard index < count else { continue }
            sprite.name = style.rawValue + "-" + String(index)
            sprite.contents = images[index % images.count]
            sprite.anchorPoint = style == .sunlight ? CGPoint(x: 0.5, y: 1) : CGPoint(x: 0.5, y: 0.5)
            let dimensions: CGSize
            switch style {
            case .aurora: dimensions = CGSize(width: size.width * 1.4, height: unit * 0.70)
            case .sunlight: dimensions = CGSize(width: unit * (0.48 + Double(index) * 0.12), height: size.height * 1.65)
            case .fireflies:
                let diameter = max(8, unit * (0.018 + fraction(Double(index + 1) * 0.7548) * 0.025))
                dimensions = CGSize(width: diameter, height: diameter)
            case .mist: dimensions = CGSize(width: size.width * 0.95, height: unit * 0.50)
            case .none: dimensions = .zero
            }
            sprite.bounds = CGRect(origin: .zero, size: dimensions)
        }
    }

    private func fraction(_ value: Double) -> Double { value - floor(value) }
}
