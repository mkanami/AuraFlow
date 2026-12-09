import CoreGraphics
import Foundation
import simd

/// A side-on tank of water whose surface is solved as independent standing
/// modes with the finite-depth gravity–capillary dispersion of a real pond.
/// Because long waves outrun short ones, an impact spreads as a train of
/// rings, the way water answers a thrown stone. Coordinates are bottom-left
/// normalized; no window or GPU state is involved.
struct WallpaperWaterSimulation {
    struct Ripple: Equatable {
        var center: CGPoint
        var born: Double
        var strength: Double
    }
    struct Droplet: Equatable {
        var position: CGPoint
        var velocity: CGPoint
        var radius: Double
        var age = 0.0
    }
    struct SplashInstance {
        var geometry: SIMD4<Float>
        var motion: SIMD4<Float>
    }
    /// How the cursor last broke the surface, measured from its real motion.
    struct Impact: Equatable {
        /// Entry speed in screen heights per second, mostly the downward part.
        var speed: Double
        /// 0 for a gentle touch, 1 for a hard throw.
        var energy: Double
        var x: Double
        var time: Double
    }

    static let sampleCount = 192
    static let modeCount = 160
    /// Gravity in screen heights per second squared; droplets share it.
    static let gravity = 3.2
    /// Entry speed, in screen heights per second, that counts as a full throw.
    static let fullThrowSpeed = 2.4
    /// Below this the cursor only touches the water.
    static let touchSpeed = 0.04

    private(set) var heights = [Double](repeating: 0, count: sampleCount)
    private var amplitudes = [Double](repeating: 0, count: modeCount + 1)
    private var rates = [Double](repeating: 0, count: modeCount + 1)
    private(set) var droplets: [Droplet] = []
    private(set) var time = 0.0
    private(set) var ripples: [Ripple] = []
    /// The water rises or drains toward the chosen maximum instead of jumping.
    private(set) var fillLevel: Double?
    private(set) var lastImpact: Impact?
    private var trail: [(time: Double, point: CGPoint)] = []
    private var previousWet = false
    private(set) var submergedCursor: CGPoint?
    private(set) var pocketCenter = CGPoint.zero
    private(set) var pocketPresence = 0.0
    private(set) var stirringEnergy = 0.0
    private var nextEmission = 0.0
    private var nextSpray = 0.0
    /// Right after a plunge the impact alone shapes the splash; the cursor's
    /// continued descent must not keep pumping it.
    private var impactSettlesAt = 0.0
    private struct Rebound {
        var x: Double
        var due: Double
        var momentum: Double
        var energy: Double
        var width: Double
    }
    private var rebounds: [Rebound] = []
    private var dropletRemainder = 0.0
    private var serial: UInt64 = 1
    private(set) var emitted = 0
    private(set) var splashCount = 0
    var peakDisplacement: Double { heights.map(abs).max() ?? 0 }

    func level(settings: WallpaperEffectsSettings) -> Double { fillLevel ?? settings.waterLevel }

    static func surface(x: Double, time: Double, level: Double, strength: Double) -> Double {
        guard level > 0, level < 1 else { return level }
        return level + (sin(x * 15 + time * 1.6) + sin(x * 31 - time * 1.2) * 0.35) * 0.004 * strength
    }

    func surfaceHeight(x: Double, settings: WallpaperEffectsSettings) -> Double {
        let level = level(settings: settings)
        guard level > 0, level < 1 else { return level }
        let position = min(1, max(0, x)) * Double(Self.sampleCount - 1)
        let index = min(Self.sampleCount - 2, Int(position)), t = position - Double(index)
        let a = heights[max(0, index - 1)], b = heights[index]
        let c = heights[index + 1], d = heights[min(Self.sampleCount - 1, index + 2)]
        let displacement = b + 0.5 * t * (c - a + t * (2*a - 5*b + 4*c - d + t * (3*(b-c) + d-a)))
        return min(1, max(0, Self.surface(x: x, time: time, level: level, strength: settings.waterStrength) + displacement))
    }

    /// Maps how fast the cursor plunged in to a 0...1 impact energy.
    static func impactEnergy(entrySpeed: Double) -> Double {
        guard entrySpeed.isFinite, entrySpeed > touchSpeed else { return 0 }
        return pow(min(1, (entrySpeed - touchSpeed) / (fullThrowSpeed - touchSpeed)), 0.7)
    }

    mutating func advance(deltaTime: Double, cursor: CGPoint?, settings: WallpaperEffectsSettings, aspect: Double = 16.0/9) {
        guard settings.enabled, settings.waterEnabled, settings.waterLevel > 0 else {
            if time > 0 || !droplets.isEmpty || fillLevel != nil { self = Self() }
            return
        }
        let dt = deltaTime.isFinite ? min(0.1, max(0, deltaTime)) : 0
        guard dt > 0 else { return }
        let aspect = aspect.isFinite ? max(0.25, aspect) : 16.0/9
        time += dt
        fill(toward: settings.waterLevel, dt: dt)
        ripples.removeAll { time - $0.born > 3.5 }
        submergedCursor = nil
        interact(cursor: cursor, dt: dt, settings: settings, aspect: aspect)
        if let submergedCursor { pocketCenter = submergedCursor }
        let pocketTarget = submergedCursor == nil ? 0.0 : 1.0
        pocketPresence += (pocketTarget-pocketPresence) * (1-exp(-dt*28))
        stirringEnergy *= exp(-dt*6)
        var pending = 0
        while pending < rebounds.count {
            if rebounds[pending].due > time { pending += 1; continue }
            let rebound = rebounds.remove(at: pending)
            // The crater walls close in and lift a soft mound where the
            // cursor entered; only hard throws break it into a few drops.
            impulse(x: rebound.x, amount: (0.2 + 0.6 * rebound.energy) * settings.waterStrength,
                width: rebound.width * 0.8, hat: true)
            if rebound.energy > 0.55 {
                jet(x: rebound.x, momentum: rebound.momentum, energy: rebound.energy, settings: settings, aspect: aspect)
            }
        }
        evolve(dt: dt, aspect: aspect)
        reconstruct()
        dropletRemainder += dt
        let step = 1.0 / 240
        while dropletRemainder + 1e-10 >= step {
            moveDroplets(dt: step, settings: settings)
            dropletRemainder -= step
        }
    }

    private mutating func fill(toward target: Double, dt: Double) {
        guard let current = fillLevel else { fillLevel = target; return }
        let difference = target - current
        guard abs(difference) > 0.0005 else { fillLevel = target; return }
        let step = difference * (1 - exp(-dt * 3))
        fillLevel = current + min(0.35 * dt, max(-0.35 * dt, step))
    }

    /// Recent cursor velocity in screen heights per second, x scaled by aspect.
    private func cursorVelocity(aspect: Double) -> CGPoint? {
        guard let last = trail.last, let first = trail.first, last.time - first.time > 1e-6 else { return nil }
        let span = last.time - first.time
        return CGPoint(x: (last.point.x - first.point.x) * aspect / span, y: (last.point.y - first.point.y) / span)
    }

    private mutating func interact(cursor: CGPoint?, dt: Double, settings: WallpaperEffectsSettings, aspect: Double) {
        guard settings.reactsToCursor, let cursor, abs(cursor.x) <= 1, abs(cursor.y) <= 1 else {
            trail.removeAll(); previousWet = false; return
        }
        let point = CGPoint(x: (cursor.x + 1) * 0.5, y: (cursor.y + 1) * 0.5)
        let previous = trail.last?.point
        trail.append((time, point))
        // A short window smooths coalesced mouse events without hiding a flick.
        while trail.count > 2, time - trail[0].time > 0.05 { trail.removeFirst() }
        let velocity = cursorVelocity(aspect: aspect) ?? .zero
        let surface = surfaceHeight(x: point.x, settings: settings)
        // Hysteresis: the surface bobbing around a cursor resting at the
        // waterline must not count as a stream of new plunges and exits.
        let wet = point.y <= surface + (previousWet ? 0.012 : 0)
        if wet { submergedCursor = point }
        let dx = point.x - (previous?.x ?? point.x), dy = point.y - (previous?.y ?? point.y)
        let distance = hypot(dx * aspect, dy)
        let speed = min(5, hypot(velocity.x, velocity.y))
        defer { previousWet = wet }
        let moving = distance > 0.0004
        if wet && !previousWet, let previous {
            var impactX = point.x
            if previous.y > surfaceHeight(x: previous.x, settings: settings) {
                var low = 0.0, high = 1.0
                for _ in 0..<10 {
                    let t = (low + high) * 0.5
                    let x = previous.x + dx*t, y = previous.y + dy*t
                    if y > surfaceHeight(x: x, settings: settings) { low = t } else { high = t }
                }
                impactX = previous.x + dx*high
            }
            plunge(x: impactX, velocity: velocity, settings: settings, aspect: aspect)
        } else if !wet && previousWet && moving && velocity.y > 0 {
            let rising = max(0, velocity.y)
            let amount = min(1.1, 0.15 + rising * 0.3) * settings.waterStrength
            impulse(x: point.x, amount: 0.8 * amount, width: 0.04, hat: true)
            if rising > 0.4 {
                spray(x: point.x, momentum: velocity.x / aspect, amount: amount * 0.65, settings: settings, aspect: aspect)
            }
        }
        guard wet, moving || previous == nil else { return }
        let depth = max(0, surface - point.y)
        let coupling = (0.42 + exp(-depth * 7) * 0.58) * settings.waterStrength
        stirringEnergy = max(stirringEnergy, min(1, speed*0.7))
        // A moving submerged cursor transfers momentum to the free surface.
        let horizontal = min(4, max(-4, velocity.x / aspect))
        let vertical = min(4, max(-4, velocity.y))
        let settling = time < impactSettlesAt ? 0.15 : 1.0
        let force = dt * coupling * 16 * settling
        impulse(x: point.x + 0.03, amount: horizontal * force, width: 0.04, hat: false)
        impulse(x: point.x - 0.03, amount: -horizontal * force, width: 0.04, hat: false)
        impulse(x: point.x, amount: vertical * force * 0.35, width: 0.04, hat: true)
        if speed > 0.30, time >= nextSpray, time >= impactSettlesAt {
            spray(x: point.x, momentum: horizontal, amount: min(0.65, speed * 0.22) * coupling, settings: settings, aspect: aspect)
            nextSpray = time + 0.12
        }
        if time >= nextEmission {
            nextEmission = time + 0.075
            addRipple(Ripple(center: point, born: time, strength: min(1, 0.3 + speed * 0.7)))
            emitted += 1
        }
    }

    /// The cursor hits the water like a thrown stone: the downward speed at
    /// the moment of entry decides how deep the crater is, how high the crown
    /// and the central jet rise, and how strong the outgoing rings are.
    private mutating func plunge(x: Double, velocity: CGPoint, settings: WallpaperEffectsSettings, aspect: Double) {
        let downward = max(0, -velocity.y)
        let sideways = abs(velocity.x)
        // Oblique throws count, but water rising over a resting cursor barely does.
        let entrySpeed = downward > 0 ? hypot(downward, sideways * 0.35) : 0
        let energy = Self.impactEnergy(entrySpeed: entrySpeed)
        lastImpact = Impact(speed: entrySpeed, energy: energy, x: x, time: time)
        impactSettlesAt = time + 0.3
        let strength = settings.waterStrength
        // Broad, shallow profiles keep the surface rolling instead of spiking.
        let width = 0.035 + 0.035 * energy
        impulse(x: x, amount: -(0.15 + 0.9 * energy) * strength, width: width, hat: true)
        addRipple(Ripple(center: CGPoint(x: x, y: surfaceHeight(x: x, settings: settings)), born: time,
            strength: 0.2 + 0.5 * energy))
        let momentum = velocity.x / aspect
        if energy > 0.25 { crown(x: x, width: width, momentum: momentum, energy: energy, settings: settings, aspect: aspect) }
        if rebounds.count < 16 {
            rebounds.append(Rebound(x: x, due: time + 0.11 - 0.04 * energy, momentum: momentum, energy: energy, width: width))
        }
    }

    private mutating func addRipple(_ ripple: Ripple) {
        ripples.append(ripple)
        if ripples.count > 16 { ripples.removeFirst(ripples.count - 16) }
    }

    /// Adds a vertical velocity impulse to the surface. A plain gaussian
    /// pushes water up or down; a hat profile digs or lifts the centre while
    /// its rim moves the other way, so local volume is kept.
    private mutating func impulse(x: Double, amount: Double, width: Double, hat: Bool) {
        guard amount.isFinite, amount != 0, width > 0 else { return }
        let theta = Double.pi * min(1, max(0, x))
        let scale = 2 * width * (2 * Double.pi).squareRoot() * amount
        let twice = 2 * cos(theta)
        var previous = 1.0, current = cos(theta)
        for mode in 1...Self.modeCount {
            let kw = Double(mode) * Double.pi * width
            let spectrum = exp(-kw*kw*0.5) * (hat ? kw*kw : 1)
            rates[mode] += scale * spectrum * current
            (previous, current) = (current, twice * current - previous)
        }
    }

    /// Advances every mode exactly as a damped oscillator. Frequencies follow
    /// ω² = (g·k + σ·k³)·tanh(k·depth), with k measured in screen heights.
    private mutating func evolve(dt: Double, aspect: Double) {
        let depth = max(0.005, fillLevel ?? 0.3)
        for mode in 1...Self.modeCount {
            let k = Double(mode) * Double.pi / aspect
            let omegaSquared = (Self.gravity * k + 0.0001 * k*k*k) * tanh(k * depth)
            let omega = omegaSquared.squareRoot()
            let damping = min(0.95 * omega, 0.35 + 0.00025 * k * k)
            let damped = (omegaSquared - damping*damping).squareRoot()
            let decay = exp(-damping * dt), c = cos(damped * dt), s = sin(damped * dt)
            let a = amplitudes[mode], b = rates[mode]
            amplitudes[mode] = decay * (a * c + (b + damping * a) / damped * s)
            rates[mode] = decay * (b * c - (omegaSquared * a + damping * b) / damped * s)
            if !amplitudes[mode].isFinite || !rates[mode].isFinite { amplitudes[mode] = 0; rates[mode] = 0 }
        }
    }

    private mutating func reconstruct() {
        let level = fillLevel ?? 0.3
        let lower = -min(0.18, level * 0.85), upper = min(0.22, (1 - level) * 0.85)
        let table = Self.cosineTable
        for i in heights.indices {
            var sum = 0.0
            let row = i * Self.modeCount
            for mode in 1...Self.modeCount { sum += amplitudes[mode] * table[row + mode - 1] }
            // Saturate softly so big waves round off instead of being cut flat.
            if sum >= 0 { heights[i] = upper > 0 ? upper * tanh(sum / upper) : 0 }
            else { heights[i] = lower < 0 ? lower * tanh(sum / lower) : 0 }
        }
        // The cursor displaces water; it must not change the tank's volume.
        let mean = heights.reduce(0, +) / Double(Self.sampleCount)
        for i in heights.indices { heights[i] -= mean }
    }

    private static let cosineTable: [Double] = {
        var table = [Double](repeating: 0, count: sampleCount * modeCount)
        for i in 0..<sampleCount {
            let x = Double(i) / Double(sampleCount - 1)
            for mode in 1...modeCount { table[i * modeCount + mode - 1] = cos(Double(mode) * Double.pi * x) }
        }
        return table
    }()

    /// The rim of the crater thrown outward and up, leaning with the throw.
    private mutating func crown(x: Double, width: Double, momentum: Double, energy: Double,
                                settings: WallpaperEffectsSettings, aspect: Double) {
        guard level(settings: settings) < 0.99 else { return }
        splashCount += 1
        let y = surfaceHeight(x: x, settings: settings)
        let lean = min(2, max(-2, momentum)) * 0.12
        for _ in 0..<Int(2 + energy * 9) where droplets.count < 128 {
            let side = random() < 0.5 ? -1.0 : 1.0
            let outward = (0.10 + random() * 0.25) * (0.4 + energy)
            let upward = (0.35 + random() * 0.45) * (0.3 + energy * 0.7)
            droplets.append(Droplet(position: CGPoint(x: min(1, max(0, x + side * width * (1.2 + random()))), y: y + 0.003),
                velocity: CGPoint(x: side * outward / aspect + lean, y: upward),
                radius: 0.002 + pow(random(), 1.5) * (0.003 + 0.005 * energy)))
        }
    }

    /// The Worthington jet: a few heavy drops shot almost straight up.
    private mutating func jet(x: Double, momentum: Double, energy: Double, settings: WallpaperEffectsSettings, aspect: Double) {
        guard level(settings: settings) < 0.99 else { return }
        splashCount += 1
        let y = surfaceHeight(x: x, settings: settings)
        for index in 0..<Int(1 + energy * 3) where droplets.count < 128 {
            let height = Double(index) / max(1, 1 + energy * 3)
            droplets.append(Droplet(position: CGPoint(x: x + (random() - 0.5) * 0.004, y: y + 0.004),
                velocity: CGPoint(x: (random() - 0.5) * 0.08 / aspect + min(2, max(-2, momentum)) * 0.05,
                    y: (0.45 + energy * 0.65) * (1 - height * 0.35)),
                radius: 0.003 + random() * (0.003 + 0.006 * energy)))
        }
    }

    private mutating func spray(x: Double, momentum: Double, amount: Double, settings: WallpaperEffectsSettings, aspect: Double) {
        guard amount > 0.03, level(settings: settings) < 0.99 else { return }
        splashCount += 1
        let y = surfaceHeight(x: x, settings: settings)
        for _ in 0..<Int(3 + min(1.5, amount) * 8) where droplets.count < 128 {
            let spread = random() - 0.5
            let upward = (0.45 + random() * 0.45) * sqrt(amount)
            droplets.append(Droplet(position: CGPoint(x: min(1, max(0, x + spread * 0.04)), y: y + 0.003),
                velocity: CGPoint(x: spread * 0.65 / aspect + min(2, max(-2, momentum)) * 0.12, y: upward),
                radius: 0.0025 + pow(random(), 1.5) * 0.0075))
        }
    }

    private mutating func moveDroplets(dt: Double, settings: WallpaperEffectsSettings) {
        var i = 0
        while i < droplets.count {
            droplets[i].age += dt
            droplets[i].velocity.y -= Self.gravity * dt
            droplets[i].position.x += droplets[i].velocity.x * dt
            droplets[i].position.y += droplets[i].velocity.y * dt
            let drop = droplets[i]
            let landed = drop.velocity.y < 0 && drop.position.y <= surfaceHeight(x: drop.position.x, settings: settings)
            if landed || drop.age > 2 || drop.position.x < -0.1 || drop.position.x > 1.1 {
                if landed {
                    impulse(x: drop.position.x, amount: -drop.radius * abs(drop.velocity.y) * 10, width: 0.02, hat: true)
                }
                droplets.swapAt(i, droplets.count-1); droplets.removeLast()
            } else { i += 1 }
        }
    }

    var splashInstances: [SplashInstance] {
        droplets.map { drop in
            SplashInstance(geometry: SIMD4(Float(drop.position.x), Float(drop.position.y), Float(drop.radius), Float(1 + min(1.8, abs(drop.velocity.y)*0.7))),
                motion: SIMD4(Float(drop.velocity.x), Float(drop.velocity.y), Float(min(1, (2-drop.age)*3)), 0))
        }
    }

    func uniforms(settings: WallpaperEffectsSettings, size: CGSize) -> [SIMD4<Float>] {
        var result = [SIMD4<Float>(Float(level(settings: settings)), Float(settings.waterStrength), Float(time), Float(size.width / max(1, size.height))),
            SIMD4<Float>(Float(size.width), Float(size.height), Float(ripples.count), Float(Self.sampleCount)),
            SIMD4<Float>(Float(pocketCenter.x), Float(pocketCenter.y), Float(pocketRadius(settings: settings, size: size)), Float(stirringEnergy))]
        for i in stride(from: 0, to: Self.sampleCount, by: 4) {
            result.append(SIMD4(Float(heights[i]), Float(heights[i+1]), Float(heights[i+2]), Float(heights[i+3])))
        }
        result += ripples.map { SIMD4<Float>(Float($0.center.x), Float($0.center.y), Float($0.born), Float($0.strength)) }
        return result
    }

    func pocketRadius(settings: WallpaperEffectsSettings, size: CGSize) -> Double {
        guard settings.reactsToCursor, settings.waterCursorRadius > 0 else { return 0 }
        let radius = 0.006 + pow(settings.waterCursorRadius,1.2)*0.034
        return radius * min(size.width,size.height)/max(1,size.height) * pocketPresence
    }

    private mutating func random() -> Double {
        serial &+= 0x9e3779b97f4a7c15
        var value = serial
        value = (value ^ (value >> 30)) &* 0xbf58476d1ce4e5b9
        value = (value ^ (value >> 27)) &* 0x94d049bb133111eb
        return Double((value ^ (value >> 31)) >> 11) / 9_007_199_254_740_992
    }
}
