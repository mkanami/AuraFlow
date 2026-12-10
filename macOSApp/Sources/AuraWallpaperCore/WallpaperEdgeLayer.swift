import QuartzCore

final class WallpaperEdgeLayer: CALayer {
    private let recoveryMask = CALayer()
    private let textureSource = WallpaperEdgeTextureSource()
    private var textureKey: WallpaperEdgeTextureSource.Key?
    private var recovery: WallpaperEdgeRecovery?
    private var coverage: WallpaperEdgeCoverage?
    private var coverageReach: Double?
    private var coverageMaterial: WallpaperEdgeMaterial?
    /// Encoder frames need their pixels immediately, without a UI run loop.
    var rendersSynchronously = false
    private var previousTime = 0.0
    private var previousCursor: CGPoint?
    /// Ice that only refreezes changes too slowly to need every display frame.
    private static let refreezeInterval = 1.0 / 30 - 0.004
    private var pendingMask = false
    private var lastMaskTime = 0.0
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
            stop()
            return
        }
        isHidden = false
        let next = WallpaperEdgeTextureSource.Key(size: size, scale: scale, material: settings.edgeMaterial)
        if textureKey != next {
            let geometryChanged = textureKey?.size != size
            textureKey = next
            frame = CGRect(origin: .zero, size: size)
            recoveryMask.frame = bounds
            if geometryChanged { resetInteraction() }
            if rendersSynchronously {
                contents = WallpaperEdgeTexture.make(size: size, scale: scale, material: next.material, coverage: 1)
                textureGeneration += 1
            } else {
                textureSource.request(next) { [weak self] image in
                    guard let self, self.textureKey == next else { return }
                    CATransaction.begin(); CATransaction.setDisableActions(true)
                    self.contents = image
                    self.textureGeneration += 1
                    CATransaction.commit()
                }
            }
        }
        if recovery == nil {
            recovery = WallpaperEdgeRecovery(size: size)
            if let recovery { coverage = WallpaperEdgeCoverage(width: recovery.width, height: recovery.height) }
        }
        var maskChanged = false
        if coverageReach != settings.edgeCoverage || coverageMaterial != settings.edgeMaterial {
            coverage?.update(reach: settings.edgeCoverage, material: settings.edgeMaterial)
            if let coverage { recovery?.setCoverage(coverage.pixels) }
            coverageReach = settings.edgeCoverage; coverageMaterial = settings.edgeMaterial
            maskChanged = true
        }
        let dt = max(0, time - previousTime)
        previousTime = time
        if recovery?.advance(cursor: cursor, deltaTime: dt, settings: settings) == true { pendingMask = true }
        let cursorMoved = cursor != previousCursor
        previousCursor = cursor
        if maskChanged || (pendingMask && (cursorMoved || time - lastMaskTime >= Self.refreezeInterval)) {
            recoveryMask.contents = recovery?.image()
            maskGeneration += 1
            pendingMask = false
            lastMaskTime = time
        }
        let pulse = settings.edgeMaterial == .frost ? 1 : 0.94 + sin(time * 1.4) * 0.06
        opacity = Float(settings.edgeIntensity * pulse)
    }

    func resetInteraction() {
        guard recovery != nil else { return }
        recovery = nil
        coverage = nil
        coverageReach = nil; coverageMaterial = nil
        previousTime = 0
        previousCursor = nil; pendingMask = false; lastMaskTime = 0
        recoveryMask.contents = nil
    }

    func stop() {
        textureSource.cancel()
        textureKey = nil
        resetInteraction()
    }
}
