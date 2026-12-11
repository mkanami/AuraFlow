import CoreGraphics
import QuartzCore

/// A string of lights along the screen edges. It sits above every other
/// effect, so ice, water and rain on glass all stay behind it.
final class WallpaperLightsLayer: CALayer {
    private let halos = CALayer()
    private let wires = WallpaperLightsEdge.allCases.map { _ in (line: CAShapeLayer(), shine: CAShapeLayer()) }
    private let string = CALayer()

    private struct Swing {
        var offset = 0.0
        var velocity = 0.0
    }
    private struct Slot {
        let halo: CALayer
        let body: CALayer
        let glow: CALayer
    }
    private struct Look: Equatable {
        var colors: [WallpaperLightsColor]
        var onFrost: Bool
    }

    private var slots: [Slot] = []
    private var swings: [Swing] = []
    private var layout: WallpaperLightsLayout?
    private var layoutKey: WallpaperLightsLayout.Key?
    private var look: Look?
    private var textures: [WallpaperLightsColor: WallpaperLightsTexture.Bulb] = [:]
    private var lastTime: Double?
    private var phase = 0.0
    private var previousCursor: CGPoint?
    private static let lightInterval = 1.0 / 30 - 0.004
    private(set) var updateCount = 0
    private(set) var textureGeneration = 0
    private(set) var layoutGeneration = 0

    var insets = WallpaperLightsInsets()
    var bulbCount: Int { isHidden ? 0 : layout?.bulbs.count ?? 0 }
    var bulbEdges: Set<WallpaperLightsEdge> { isHidden ? [] : Set(layout?.bulbs.map(\.edge) ?? []) }
    /// Degree of light of each bulb, for status and tests.
    var bulbLevels: [Float] { slots.prefix(bulbCount).map(\.glow.opacity) }
    var maximumSwing: Double { swings.map { abs($0.offset) }.max() ?? 0 }

    override init() {
        super.init()
        name = "lights"
        masksToBounds = true
        isHidden = true
        addSublayer(halos)
        for wire in wires {
            for shape in [wire.line, wire.shine] { shape.fillColor = nil; shape.lineCap = .round; addSublayer(shape) }
        }
        addSublayer(string)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func stop() {
        lastTime = nil
        previousCursor = nil
        swings = swings.map { _ in Swing() }
    }

    func render(settings: WallpaperEffectsSettings, size: CGSize, time: Double, cursor: CGPoint?) {
        guard settings.showsLights, size.width > 0, size.height > 0 else {
            if !isHidden { isHidden = true; stop() }
            return
        }
        isHidden = false
        let changed = configure(settings: settings, size: size)
        guard let layout else { return }
        // Slow light looks the same at 30 fps and leaves the display half as
        // much to composite. A swinging bulb still gets every frame.
        if !changed, swings.allSatisfy({ $0.offset == 0 }), let lastTime,
           time >= lastTime, time - lastTime < Self.lightInterval { return }
        updateCount &+= 1
        let dt = lastTime.map { min(0.1, max(0, time - $0)) } ?? 0
        lastTime = time
        phase += dt * WallpaperLightsPattern.cyclesPerSecond(speed: settings.lightsSpeed)
        advanceSwings(layout: layout, size: size, dt: dt,
            cursor: settings.reactsToCursor ? cursor : nil)
        let lit = 0.30 + settings.lightsBrightness * 0.70
        // Ice scatters light, so the same bulb glows wider behind frost.
        let halo = settings.lightsBrightness * (settings.showsFrost ? 1 : 0.8)
        for (index, bulb) in layout.bulbs.enumerated() {
            let level = settings.lightsPattern.brightness(bulb: index, phase: phase)
            slots[index].glow.opacity = Float(level * lit)
            slots[index].halo.opacity = Float(level * halo)
            let idle = sin(time * 0.9 + Double(index) * 1.7) * 0.035
            slots[index].body.setAffineTransform(CGAffineTransform(rotationAngle: bulb.angle + swings[index].offset + idle))
        }
    }

    /// Draws the garland into a movie frame. `render(in:)` composes every faded
    /// bulb through an offscreen buffer of its own, which takes many times longer
    /// than the rest of the frame.
    func drawGarland(in context: CGContext) {
        guard !isHidden, let layout else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: bounds)
        let visible = slots.prefix(layout.bulbs.count)
        for slot in visible where slot.halo.opacity > 0 {
            draw(slot.halo, in: slot.halo.frame, alpha: CGFloat(slot.halo.opacity), context: context)
        }
        context.setAlpha(1)
        context.setLineCap(.round); context.setLineJoin(.miter)
        for wire in wires {
            for shape in [wire.line, wire.shine] {
                guard let path = shape.path, let color = shape.strokeColor else { continue }
                context.addPath(path)
                context.setLineWidth(shape.lineWidth); context.setStrokeColor(color)
                context.strokePath()
            }
        }
        for slot in visible {
            let size = slot.body.bounds.size
            let rect = CGRect(x: -size.width * slot.body.anchorPoint.x, y: -size.height * slot.body.anchorPoint.y,
                width: size.width, height: size.height)
            context.saveGState()
            context.translateBy(x: slot.body.position.x, y: slot.body.position.y)
            context.concatenate(slot.body.affineTransform())
            draw(slot.body, in: rect, alpha: 1, context: context)
            draw(slot.glow, in: rect, alpha: CGFloat(slot.glow.opacity), context: context)
            context.restoreGState()
        }
    }

    private func draw(_ layer: CALayer, in rect: CGRect, alpha: CGFloat, context: CGContext) {
        guard let contents = layer.contents else { return }
        context.setAlpha(alpha)
        context.draw(contents as! CGImage, in: rect)
    }

    /// A passing cursor nudges the bulbs it brushes; they swing back on their own.
    private func advanceSwings(layout: WallpaperLightsLayout, size: CGSize, dt: Double, cursor: CGPoint?) {
        let point = cursor.map { CGPoint(x: ($0.x + 1) * 0.5 * size.width, y: ($0.y + 1) * 0.5 * size.height) }
        defer { previousCursor = point }
        guard dt > 0 else { return }
        let reach = layout.bulbLength * 2.4
        let velocity = point.flatMap { now in previousCursor.map { CGVector(dx: (now.x - $0.x) / dt, dy: (now.y - $0.y) / dt) } }
        for index in swings.indices {
            var swing = swings[index]
            if let point, let velocity {
                let bulb = layout.bulbs[index]
                let distance = hypot(point.x - bulb.center.x, point.y - bulb.center.y)
                if distance < reach {
                    let tangent = CGVector(dx: cos(bulb.angle), dy: sin(bulb.angle))
                    let push = (velocity.dx * tangent.dx + velocity.dy * tangent.dy) / layout.bulbLength
                    swing.velocity += min(40, max(-40, push)) * (1 - distance / reach) * dt * 14
                }
            }
            guard abs(swing.offset) > 0.0005 || abs(swing.velocity) > 0.005 else {
                swings[index] = Swing()
                continue
            }
            swing.velocity += (-58 * swing.offset - 3 * swing.velocity) * dt
            swing.velocity = min(9, max(-9, swing.velocity))
            swing.offset += swing.velocity * dt
            if abs(swing.offset) > 0.95 { swing.offset = swing.offset > 0 ? 0.95 : -0.95; swing.velocity *= -0.3 }
            swings[index] = swing
        }
    }

    /// Returns whether anything but the light itself changed.
    private func configure(settings: WallpaperEffectsSettings, size: CGSize) -> Bool {
        let key = WallpaperLightsLayout.Key(size: size, edges: settings.lightsEdges, bulbSize: settings.lightsSize, insets: insets)
        let nextLook = Look(colors: settings.lightsPalette.colors(custom: settings.lightsColor), onFrost: settings.showsFrost)
        guard key != layoutKey || nextLook != look else { return false }
        let next: WallpaperLightsLayout
        if key == layoutKey, let layout { next = layout } else {
            next = WallpaperLightsLayout(key)
            layoutGeneration += 1
        }
        layoutKey = key; layout = next; look = nextLook
        frame = CGRect(origin: .zero, size: size)
        // Dragging the color well must not keep every color it passed through.
        textures = textures.filter { nextLook.colors.contains($0.key) }
        for color in nextLook.colors where textures[color] == nil {
            textures[color] = WallpaperLightsTexture.make(color: color)
            textureGeneration += 1
        }

        let length = next.bulbLength
        for (index, wire) in wires.enumerated() {
            let path = index < next.wires.count ? next.wires[index] : nil
            wire.line.path = path; wire.shine.path = path
            wire.line.lineWidth = max(1, length * 0.085)
            wire.line.strokeColor = CGColor(srgbRed: 0.05, green: 0.11, blue: 0.07, alpha: 0.92)
            wire.shine.lineWidth = max(0.5, length * (nextLook.onFrost ? 0.045 : 0.025))
            wire.shine.strokeColor = nextLook.onFrost
                ? CGColor(srgbRed: 0.90, green: 0.96, blue: 1, alpha: 0.75)
                : CGColor(srgbRed: 0.62, green: 0.80, blue: 0.66, alpha: 0.30)
        }

        while slots.count < next.bulbs.count {
            let halo = CALayer(), body = CALayer(), glow = CALayer()
            body.anchorPoint = CGPoint(x: 0.5, y: 1)
            for layer in [halo, body, glow] { layer.contentsGravity = .resize; layer.minificationFilter = .trilinear }
            body.addSublayer(glow)
            halos.addSublayer(halo); string.addSublayer(body)
            slots.append(Slot(halo: halo, body: body, glow: glow))
        }
        swings = (0..<next.bulbs.count).map { $0 < swings.count ? swings[$0] : Swing() }
        let bulbBounds = CGRect(x: 0, y: 0, width: length * WallpaperLightsTexture.aspect, height: length)
        let haloSide = length * (nextLook.onFrost ? 6.6 : 5) * WallpaperLightsTexture.haloCrop
        for (index, slot) in slots.enumerated() {
            let visible = index < next.bulbs.count
            slot.halo.isHidden = !visible; slot.body.isHidden = !visible
            guard visible else { continue }
            let bulb = next.bulbs[index]
            let texture = textures[nextLook.colors[index % nextLook.colors.count]]
            slot.halo.bounds = CGRect(x: 0, y: 0, width: haloSide, height: haloSide)
            slot.halo.position = bulb.center
            slot.halo.contents = texture?.halo
            slot.body.bounds = bulbBounds
            slot.body.position = bulb.anchor
            slot.body.contents = texture?.body
            slot.glow.frame = bulbBounds
            slot.glow.contents = texture?.glow
        }
        return true
    }
}
