import CoreGraphics
import Foundation
import QuartzCore

/// Soap bubbles that rise through the screen. A slow cursor nudges them aside;
/// a quick flick pops them. The pool is bounded and no pixels are redrawn.
final class WallpaperBubblesLayer: CALayer {
    private struct Bubble {
        var position = CGPoint.zero
        var velocity = CGVector.zero
        var radius = 0.0
        /// Nearer bubbles are larger, faster and clearer.
        var depth = 1.0
        var seed = 0.0
        var age = 0.0
        var squash = 0.0
        /// Seconds until a popped or finished bubble returns.
        var delay = 0.0
        var alive = false
    }
    private struct Droplet {
        var position = CGPoint.zero
        var velocity = CGVector.zero
        var life = 0.0
    }
    private struct Slot {
        let root: CALayer
        let film: CALayer
        let shine: CALayer
        let ring: CALayer
    }

    static let maximumBubbles = 30
    static let maximumDroplets = 72
    private var bubbles: [Bubble] = []
    private var slots: [Slot] = []
    private var rings: [Double] = []
    private var droplets: [Droplet] = []
    private var dropletLayers: [CALayer] = []
    private var films: [CGImage] = []
    private var shine: CGImage?
    private var ring: CGImage?
    private var configuredSize = CGSize.zero
    private var configuredBubbleSize = -1.0
    private var lastTime: Double?
    private var previousCursor: CGPoint?
    private var serial = 0.0
    private(set) var textureGeneration = 0
    private(set) var poppedCount = 0
    var visibleBubbles: [(center: CGPoint, radius: Double)] {
        isHidden ? [] : bubbles.filter(\.alive).map { ($0.position, $0.radius) }
    }
    var activeDropletCount: Int { droplets.filter { $0.life > 0 }.count }

    override init() {
        super.init()
        name = "bubbles"
        masksToBounds = true
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func stop() {
        bubbles.removeAll(keepingCapacity: true)
        rings = rings.map { _ in 0 }
        for index in droplets.indices { droplets[index].life = 0 }
        for layer in dropletLayers { layer.isHidden = true }
        for slot in slots { slot.root.isHidden = true; slot.ring.isHidden = true }
        lastTime = nil
        previousCursor = nil
    }

    func render(settings: WallpaperEffectsSettings, size: CGSize, time: Double, cursor: CGPoint?) {
        guard settings.showsBubbles, size.width > 0, size.height > 0 else {
            if !isHidden { isHidden = true; stop() }
            return
        }
        isHidden = false
        if films.isEmpty {
            films = (0..<3).compactMap { WallpaperBubblesTexture.film(variant: $0) }
            shine = WallpaperBubblesTexture.shine()
            ring = WallpaperBubblesTexture.ring()
            textureGeneration += 1
        }
        guard !films.isEmpty else { return }
        if configuredSize != size || configuredBubbleSize != settings.bubblesSize {
            let resized = configuredSize != size
            configuredSize = size
            configuredBubbleSize = settings.bubblesSize
            frame = CGRect(origin: .zero, size: size)
            if resized { stop() }
            for index in bubbles.indices { bubbles[index].radius = radius(bubbles[index], settings: settings, size: size) }
        }
        let dt = lastTime.map { min(0.1, max(0, time - $0)) } ?? 0
        lastTime = time
        populate(count: Int((6 + settings.bubblesAmount * Double(Self.maximumBubbles - 6)).rounded()), settings: settings, size: size)
        let point = settings.reactsToCursor
            ? cursor.map { CGPoint(x: ($0.x + 1) * 0.5 * size.width, y: ($0.y + 1) * 0.5 * size.height) } : nil
        advance(settings: settings, size: size, time: time, dt: dt, cursor: point)
        previousCursor = point
        present(time: time)
    }

    private func populate(count: Int, settings: WallpaperEffectsSettings, size: CGSize) {
        if bubbles.count > count { bubbles.removeLast(bubbles.count - count) }
        let first = bubbles.isEmpty
        while bubbles.count < count {
            var bubble = Bubble()
            // The first set is already spread over the screen: an effect that
            // starts empty looks broken.
            spawn(&bubble, settings: settings, size: size, anywhere: first)
            bubbles.append(bubble)
        }
    }

    private func spawn(_ bubble: inout Bubble, settings: WallpaperEffectsSettings, size: CGSize, anywhere: Bool) {
        bubble.seed = random()
        bubble.depth = 0.45 + random() * 0.55
        bubble.radius = radius(bubble, settings: settings, size: size)
        bubble.position = CGPoint(x: (0.04 + random() * 0.92) * size.width,
            y: anywhere ? (0.04 + random() * 0.86) * size.height : -bubble.radius * 1.2)
        bubble.velocity = .zero
        bubble.age = 0
        bubble.squash = 0
        bubble.delay = anywhere ? random() * 0.35 : random() * 1.6
        bubble.alive = bubble.delay <= 0
    }

    private func radius(_ bubble: Bubble, settings: WallpaperEffectsSettings, size: CGSize) -> Double {
        let unit = min(size.width, size.height)
        return max(4, unit * (0.016 + settings.bubblesSize * 0.05) * (0.45 + bubble.seed * 0.75) * (0.55 + bubble.depth * 0.45))
    }

    private func advance(settings: WallpaperEffectsSettings, size: CGSize, time: Double, dt: Double, cursor: CGPoint?) {
        let unit = min(size.width, size.height)
        let sweep = cursor.flatMap { now in previousCursor.map { CGVector(dx: now.x - $0.x, dy: now.y - $0.y) } }
        let speed = dt > 0 ? sweep.map { hypot($0.dx, $0.dy) / dt } ?? 0 : 0
        for index in bubbles.indices {
            var bubble = bubbles[index]
            defer { bubbles[index] = bubble }
            guard bubble.alive else {
                bubble.delay -= dt
                if bubble.delay <= 0 { bubble.alive = true; bubble.age = 0 }
                continue
            }
            bubble.age += dt
            let rise = unit * (0.025 + settings.bubblesSpeed * 0.13) * (0.35 + bubble.depth * 0.65)
            let drift = sin(time * (0.35 + bubble.seed * 0.4) + bubble.seed * 40) * unit * 0.016
            // Air drag brings a pushed bubble back to its own slow drift.
            let drag = 1 - exp(-dt * 1.8)
            bubble.velocity.dx += (drift - bubble.velocity.dx) * drag
            bubble.velocity.dy += (rise - bubble.velocity.dy) * drag
            bubble.squash += (0 - bubble.squash) * (1 - exp(-dt * 6))
            if let cursor {
                let nearest = closest(to: bubble.position, from: previousCursor ?? cursor, to: cursor)
                let dx = bubble.position.x - nearest.x, dy = bubble.position.y - nearest.y
                let distance = max(0.001, hypot(dx, dy))
                if distance < bubble.radius, speed > unit * 0.85 {
                    pop(bubble, index: index, sweep: sweep ?? .zero, size: size)
                    spawn(&bubble, settings: settings, size: size, anywhere: false)
                    bubble.delay = 0.5 + random() * 2
                    bubble.alive = false
                    continue
                }
                let reach = bubble.radius * 1.5
                if distance < reach {
                    let push = (1 - distance / reach) * unit * 2.6 * dt
                    bubble.velocity.dx += dx / distance * push
                    bubble.velocity.dy += dy / distance * push
                    bubble.squash = max(bubble.squash, (1 - distance / reach) * 0.16)
                }
            }
            let limit = unit * 0.7
            let pace = hypot(bubble.velocity.dx, bubble.velocity.dy)
            if pace > limit { bubble.velocity.dx *= limit / pace; bubble.velocity.dy *= limit / pace }
            bubble.position.x += bubble.velocity.dx * dt
            bubble.position.y += bubble.velocity.dy * dt
            if bubble.position.y > size.height + bubble.radius * 1.2 || bubble.position.x < -bubble.radius * 2
                || bubble.position.x > size.width + bubble.radius * 2 {
                spawn(&bubble, settings: settings, size: size, anywhere: false)
            }
        }
        for index in rings.indices where rings[index] > 0 { rings[index] -= dt }
        for index in droplets.indices where droplets[index].life > 0 {
            droplets[index].life -= dt
            droplets[index].velocity.dy -= unit * 0.9 * dt
            droplets[index].position.x += droplets[index].velocity.dx * dt
            droplets[index].position.y += droplets[index].velocity.dy * dt
        }
    }

    private func pop(_ bubble: Bubble, index: Int, sweep: CGVector, size: CGSize) {
        poppedCount += 1
        while rings.count <= index { rings.append(0) }
        rings[index] = Self.ringDuration
        if index < slots.count {
            slots[index].ring.position = bubble.position
            let side = bubble.radius * 2
            slots[index].ring.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        }
        let unit = min(size.width, size.height), length = max(1, hypot(sweep.dx, sweep.dy))
        for number in 0..<9 {
            let slot: Int
            if let idle = droplets.firstIndex(where: { $0.life <= 0 }) { slot = idle }
            else if droplets.count < Self.maximumDroplets {
                slot = droplets.count
                droplets.append(Droplet())
                let layer = CALayer()
                layer.backgroundColor = CGColor(srgbRed: 0.90, green: 0.96, blue: 1, alpha: 0.85)
                addSublayer(layer); dropletLayers.append(layer)
            } else { return }
            let angle = (Double(number) + random() * 0.8) / 9 * 2 * .pi
            let pace = unit * (0.06 + random() * 0.16)
            droplets[slot] = Droplet(
                position: CGPoint(x: bubble.position.x + cos(angle) * bubble.radius * 0.92,
                                  y: bubble.position.y + sin(angle) * bubble.radius * 0.92),
                velocity: CGVector(dx: cos(angle) * pace + sweep.dx / length * unit * 0.08,
                                   dy: sin(angle) * pace + sweep.dy / length * unit * 0.08),
                life: 0.28 + random() * 0.30)
            let diameter = max(1.5, bubble.radius * (0.035 + random() * 0.05))
            dropletLayers[slot].bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            dropletLayers[slot].cornerRadius = diameter / 2
        }
    }

    private static let ringDuration = 0.22

    private func present(time: Double) {
        while slots.count < bubbles.count {
            let root = CALayer(), film = CALayer(), glare = CALayer(), burst = CALayer()
            for layer in [film, glare, burst] { layer.contentsGravity = .resize; layer.minificationFilter = .trilinear }
            film.contents = films[slots.count % films.count]
            glare.contents = shine; burst.contents = ring
            root.addSublayer(film); root.addSublayer(glare)
            addSublayer(root); addSublayer(burst)
            slots.append(Slot(root: root, film: film, shine: glare, ring: burst))
        }
        for (index, slot) in slots.enumerated() {
            let left = index < rings.count ? max(0, rings[index]) : 0
            slot.ring.isHidden = left <= 0
            if left > 0 {
                let progress = 1 - left / Self.ringDuration
                slot.ring.opacity = Float((1 - progress) * 0.9)
                slot.ring.setAffineTransform(CGAffineTransform(scaleX: 1 + progress * 0.28, y: 1 + progress * 0.28))
            }
            guard index < bubbles.count, bubbles[index].alive else { slot.root.isHidden = true; continue }
            let bubble = bubbles[index]
            slot.root.isHidden = false
            let side = bubble.radius * 2
            let bounds = CGRect(x: 0, y: 0, width: side, height: side)
            if slot.root.bounds != bounds {
                slot.root.bounds = bounds
                for layer in [slot.film, slot.shine] {
                    layer.bounds = bounds
                    layer.position = CGPoint(x: side / 2, y: side / 2)
                }
            }
            slot.root.position = bubble.position
            let grow = min(1, bubble.age / 0.45), eased = grow * grow * (3 - 2 * grow)
            let wobble = sin(time * (1.5 + bubble.seed) + bubble.seed * 60) * 0.022 + bubble.squash
            slot.root.setAffineTransform(CGAffineTransform(scaleX: eased * (1 + wobble), y: eased * (1 - wobble)))
            slot.root.opacity = Float(eased * (0.55 + bubble.depth * 0.45))
            // Only the soap film turns; the reflection stays with the light.
            slot.film.setAffineTransform(CGAffineTransform(rotationAngle: time * (0.12 + bubble.seed * 0.2) + bubble.seed * 6))
        }
        for (index, layer) in dropletLayers.enumerated() {
            let droplet = droplets[index]
            layer.isHidden = droplet.life <= 0
            guard droplet.life > 0 else { continue }
            layer.position = droplet.position
            layer.opacity = Float(min(1, droplet.life / 0.2))
        }
    }

    private func closest(to point: CGPoint, from start: CGPoint, to end: CGPoint) -> CGPoint {
        let dx = end.x - start.x, dy = end.y - start.y
        let length = dx * dx + dy * dy
        guard length > 0 else { return end }
        let t = min(1, max(0, ((point.x - start.x) * dx + (point.y - start.y) * dy) / length))
        return CGPoint(x: start.x + dx * t, y: start.y + dy * t)
    }

    private func random() -> Double {
        serial += 1
        let value = sin(serial * 12.9898) * 43758.5453
        return value - floor(value)
    }
}

/// Bubble sprites, built once and shared by every bubble size.
enum WallpaperBubblesTexture {
    /// The iridescent soap film: nearly clear in the middle, colorful at the rim.
    static func film(variant: Int) -> CGImage? {
        image(side: 224) { x, y in
            let radius = hypot(x, y), angle = atan2(y, x)
            guard radius < 1 else { return (0, 0, 0, 0) }
            let edge = min(1, (1 - radius) * 55)
            let swirl = sin(angle * 2 + Double(variant) * 2.1 + radius * 3) * 0.16
                + sin(angle * 3 - radius * 5 + Double(variant)) * 0.09
            let hue = radius * 1.55 + swirl + Double(variant) * 0.31
            func band(_ shift: Double) -> Double { 0.72 + 0.28 * cos((hue + shift) * 2 * .pi) }
            let rim = pow(radius, 9) * 0.46
            let bands = exp(-pow((radius - 0.84) / 0.16, 2)) * (0.13 + swirl * 0.35)
            let alpha = min(0.72, max(0, 0.030 + rim + bands)) * edge
            return (band(0), band(0.33), band(0.67), alpha)
        }
    }

    /// Reflections of a window: a bright one above, a faint inverted one below.
    static func shine() -> CGImage? {
        image(side: 224) { x, y in
            let radius = hypot(x, y)
            guard radius < 0.97 else { return (0, 0, 0, 0) }
            func spot(_ cx: Double, _ cy: Double, _ along: Double, _ across: Double, _ turn: Double) -> Double {
                let dx = x - cx, dy = y - cy
                let u = dx * cos(turn) + dy * sin(turn), v = -dx * sin(turn) + dy * cos(turn)
                return exp(-pow(u / along, 2) - pow(v / across, 2))
            }
            // A broad soft patch hugging the rim, with a small hard core.
            let crescent = exp(-pow((radius - 0.80) / 0.07, 2))
            let upper = spot(-0.46, 0.50, 0.28, 0.16, 0.75) * 0.34 + spot(-0.43, 0.51, 0.12, 0.055, 0.75) * 0.60
            let upperRim = crescent * exp(-pow((atan2(y, x) - 2.35) / 0.42, 2)) * 0.24
            let lowerRim = crescent * exp(-pow((atan2(y, x) + 0.80) / 0.50, 2)) * 0.22
            return (1, 1, 1, min(0.92, upper + upperRim + lowerRim))
        }
    }

    static func ring() -> CGImage? {
        image(side: 160) { x, y in
            let radius = hypot(x, y)
            return (0.94, 0.98, 1, exp(-pow((radius - 0.90) / 0.045, 2)) * 0.9)
        }
    }

    /// Straight color and alpha in, premultiplied image out. `y` points up.
    private static func image(side: Int, _ color: (Double, Double) -> (Double, Double, Double, Double)) -> CGImage? {
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for row in 0..<side {
            let y = 1 - (Double(row) + 0.5) / Double(side) * 2
            for column in 0..<side {
                let x = (Double(column) + 0.5) / Double(side) * 2 - 1
                let (red, green, blue, alpha) = color(x, y)
                let offset = (row * side + column) * 4
                pixels[offset] = UInt8(min(1, red) * alpha * 255)
                pixels[offset + 1] = UInt8(min(1, green) * alpha * 255)
                pixels[offset + 2] = UInt8(min(1, blue) * alpha * 255)
                pixels[offset + 3] = UInt8(alpha * 255)
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
