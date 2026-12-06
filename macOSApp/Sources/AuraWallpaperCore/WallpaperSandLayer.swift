import AppKit
import QuartzCore

/// Cached granular bed, a small erosion field and a bounded pool of flying grains.
final class WallpaperSandLayer: CALayer {
    private let bed = CALayer()
    private let erosionMask = CALayer()
    private let slope = CAGradientLayer()
    private var recovery: WallpaperEdgeRecovery?
    private var coverage: [UInt8] = []
    private var configuredSize = CGSize.zero
    private var configuredDepth = -1.0
    private var previousCursor: CGPoint?
    private var lastTime: Double?
    private var nextEmission = 0.0
    private struct Grain {
        var position: CGPoint
        var velocity: CGPoint
        var life: Double
        var duration: Double
    }
    private var grains: [Grain] = []
    private var particles: [CALayer] = []
    private var serial = 1.0
    private(set) var textureGeneration = 0
    var activeGrainCount: Int { grains.filter { $0.life > 0 }.count }

    override init() {
        super.init()
        name = "sand"; masksToBounds = true; isHidden = true
        bed.mask = erosionMask; bed.contentsGravity = .resize
        erosionMask.contentsGravity = .resize; erosionMask.magnificationFilter = .linear
        slope.colors = [NSColor.black.withAlphaComponent(0.20).cgColor, NSColor.clear.cgColor,
            NSColor(red: 1, green: 0.88, blue: 0.62, alpha: 0.18).cgColor]
        slope.locations = [0, 0.55, 1]
        slope.startPoint = CGPoint(x: 0.5, y: 0); slope.endPoint = CGPoint(x: 0.5, y: 1)
        bed.addSublayer(slope)
        addSublayer(bed)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    static func surface(x: Double, depth: Double) -> Double {
        guard depth > 0 else { return 0 }
        return depth * (0.92 + sin(x * 7 + 0.5) * 0.07 + sin(x * 19) * 0.025)
    }

    func stop() {
        recovery = nil; coverage = []; configuredSize = .zero
        previousCursor = nil; lastTime = nil; nextEmission = 0
        grains.removeAll(keepingCapacity: true)
        particles.forEach { $0.isHidden = true }
    }

    func render(settings: WallpaperEffectsSettings, size: CGSize, time: Double, cursor: CGPoint?) {
        guard settings.enabled, settings.sandEnabled, settings.sandDepth > 0, size.width > 0, size.height > 0 else {
            if !isHidden { isHidden = true; stop() }
            return
        }
        isHidden = false
        if bed.contents == nil { bed.contents = makeTexture(); textureGeneration += 1 }
        let geometryChanged = configuredSize != size
        if geometryChanged {
            configuredSize = size; frame = CGRect(origin: .zero, size: size)
            bed.frame = bounds; erosionMask.frame = bounds
            recovery = WallpaperEdgeRecovery(size: size)
            previousCursor = nil
        }
        var coverageChanged = geometryChanged || configuredDepth != settings.sandDepth
        if coverageChanged, let recovery {
            configuredDepth = settings.sandDepth
            slope.frame = CGRect(x: 0, y: 0, width: size.width, height: size.height * settings.sandDepth)
            coverage = (0..<recovery.width * recovery.height).map { index in
                let x = Double(index % recovery.width) / Double(max(1, recovery.width - 1))
                let y = 1 - Double(index / recovery.width) / Double(max(1, recovery.height - 1))
                let d = Self.surface(x: x, depth: settings.sandDepth) - y
                return UInt8(min(1, max(0, d * Double(recovery.height) / 1.2)) * 255)
            }
        }
        let dt = lastTime.map { min(0.1, max(0, time - $0)) } ?? 0
        lastTime = time
        let pointer = settings.reactsToCursor ? cursor.flatMap { p -> CGPoint? in
            guard abs(p.x) <= 1, abs(p.y) <= 1 else { return nil }
            let point = CGPoint(x: (p.x + 1) * 0.5, y: (p.y + 1) * 0.5)
            return point.y < Self.surface(x: point.x, depth: settings.sandDepth) ? p : nil
        } : nil
        var brush = settings
        brush.edgeCursorSize = settings.sandCursorRadius * 0.6
        brush.edgeRecovery = 0.18
        if recovery?.advance(cursor: pointer, deltaTime: dt, settings: brush) == true { coverageChanged = true }
        if coverageChanged { erosionMask.contents = recovery?.image(coverage: coverage) }
        let moved = pointer.map { p in previousCursor.map { hypot(p.x - $0.x, p.y - $0.y) > 0.003 } ?? true } ?? false
        if let pointer, moved, dt > 0, time >= nextEmission {
            emit(at: pointer, previous: previousCursor, size: size, dt: dt)
            nextEmission = time + 0.035
        }
        previousCursor = pointer
        for index in grains.indices where grains[index].life > 0 {
            grains[index].life -= dt
            grains[index].velocity.y -= dt * size.height * 0.7
            grains[index].position.x += grains[index].velocity.x * dt
            grains[index].position.y += grains[index].velocity.y * dt
            let particle = particles[index]
            particle.position = grains[index].position
            particle.opacity = Float(min(1, max(0, grains[index].life) / 0.25))
            particle.isHidden = grains[index].life <= 0
        }
    }

    private func emit(at cursor: CGPoint, previous: CGPoint?, size: CGSize, dt: Double) {
        let center = CGPoint(x: (cursor.x + 1) * 0.5 * size.width, y: (cursor.y + 1) * 0.5 * size.height)
        let vx = previous.map { (cursor.x - $0.x) * size.width / max(dt, 0.001) * 0.12 } ?? 0
        for _ in 0..<18 {
            let slot: Int
            if let idle = grains.firstIndex(where: { $0.life <= 0 }) { slot = idle }
            else if grains.count < 240 {
                slot = grains.count
                grains.append(Grain(position: .zero, velocity: .zero, life: 0, duration: 1))
                let layer = CALayer(); layer.cornerRadius = 0.5
                layer.backgroundColor = NSColor(red: 0.83, green: 0.66, blue: 0.39, alpha: 1).cgColor
                addSublayer(layer); particles.append(layer)
            } else { break }
            serial += 1
            let angle = fraction(serial * 0.61803398875) * .pi * 2
            let speed = min(size.width, size.height) * (0.15 + fraction(serial * 0.4142) * 0.45)
            let life = 0.5 + fraction(serial * 0.37) * 0.65
            let grain = Grain(position: CGPoint(x: center.x + cos(angle) * 9, y: center.y + sin(angle) * 9),
                velocity: CGPoint(x: cos(angle) * speed + vx, y: abs(sin(angle)) * speed * 0.7 + speed * 0.18), life: life, duration: life)
            grains[slot] = grain
            let radius = 0.8 + fraction(serial * 0.7548) * 1.3
            particles[slot].bounds = CGRect(x: 0, y: 0, width: radius, height: radius * 0.75)
            particles[slot].isHidden = false
        }
    }

    private func makeTexture() -> CGImage? {
        guard let context = CGContext(data: nil, width: 1024, height: 512, bitsPerComponent: 8, bytesPerRow: 4096,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(red: 0.66, green: 0.48, blue: 0.27, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1024, height: 512))
        for i in 0..<90_000 {
            let seed = UInt64(i + 1) * 3
            let x = random(seed) * 1024
            let y = random(seed + 1) * 512
            let light = random(seed + 2)
            context.setFillColor(red: 0.43 + light * 0.48, green: 0.30 + light * 0.45, blue: 0.15 + light * 0.35, alpha: 0.72)
            context.fill(CGRect(x: x, y: y, width: 0.45 + light * 0.9, height: 0.45 + light * 0.6))
        }
        return context.makeImage()
    }
    private func fraction(_ value: Double) -> Double { value - floor(value) }
    private func random(_ seed: UInt64) -> Double {
        var value = seed &+ 0x9e3779b97f4a7c15
        value = (value ^ (value >> 30)) &* 0xbf58476d1ce4e5b9
        value = (value ^ (value >> 27)) &* 0x94d049bb133111eb
        return Double((value ^ (value >> 31)) >> 11) / 9_007_199_254_740_992
    }
}
