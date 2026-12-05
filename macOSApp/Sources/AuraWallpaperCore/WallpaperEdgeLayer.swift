import QuartzCore

final class WallpaperEdgeLayer: CALayer {
    private struct TextureKey: Equatable {
        var size: CGSize
        var scale: CGFloat
        var material: WallpaperEdgeMaterial
        var coverage: Double
    }
    private let recoveryMask = CALayer()
    private var textureKey: TextureKey?
    private var recovery: WallpaperEdgeRecovery?
    private var previousTime = 0.0
    private(set) var textureGeneration = 0
    private(set) var maskGeneration = 0

    override init() {
        super.init()
        name = "interactive-edges"
        zPosition = 2
        mask = recoveryMask
        contentsGravity = .resize
        recoveryMask.contentsGravity = .resize
        recoveryMask.magnificationFilter = .linear
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func render(settings: WallpaperEffectsSettings, size: CGSize, scale: CGFloat, time: Double, cursor: CGPoint?) {
        guard settings.enabled, settings.edgeEffectEnabled, settings.edgeIntensity > 0,
              size.width > 0, size.height > 0 else {
            isHidden = true
            resetInteraction()
            return
        }
        isHidden = false
        let next = TextureKey(size: size, scale: scale, material: settings.edgeMaterial, coverage: settings.edgeCoverage)
        if textureKey != next {
            let geometryChanged = textureKey?.size != size
            textureKey = next
            frame = CGRect(origin: .zero, size: size)
            recoveryMask.frame = bounds
            contents = WallpaperEdgeTexture.make(size: size, scale: scale, material: next.material, coverage: next.coverage)
            textureGeneration += 1
            if geometryChanged { resetInteraction() }
        }
        if recovery == nil {
            recovery = WallpaperEdgeRecovery(size: size)
            recoveryMask.contents = recovery?.image()
            maskGeneration += 1
        }
        let dt = max(0, time - previousTime)
        previousTime = time
        if recovery?.advance(cursor: cursor, deltaTime: dt, settings: settings) == true {
            recoveryMask.contents = recovery?.image()
            maskGeneration += 1
        }
        let pulse = settings.edgeMaterial == .frost ? 1 : 0.94 + sin(time * 1.4) * 0.06
        opacity = Float(settings.edgeIntensity * pulse)
    }

    func resetInteraction() {
        guard recovery != nil else { return }
        recovery = nil
        previousTime = 0
        recoveryMask.contents = nil
    }
}
