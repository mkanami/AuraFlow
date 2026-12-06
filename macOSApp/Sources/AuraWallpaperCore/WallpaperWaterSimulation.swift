import CoreGraphics
import Foundation
import simd

/// A damped surface wave equation with cursor momentum and ballistic spray.
/// Coordinates are bottom-left normalized; no window or GPU state is involved.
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
    static let sampleCount = 192
    private(set) var heights = [Double](repeating: 0, count: sampleCount)
    private var velocities = [Double](repeating: 0, count: sampleCount)
    private(set) var droplets: [Droplet] = []
    private(set) var time = 0.0
    private(set) var ripples: [Ripple] = []
    private var previousCursor: CGPoint?
    private var previousWet = false
    private(set) var submergedCursor: CGPoint?
    private(set) var pocketCenter = CGPoint.zero
    private(set) var pocketPresence = 0.0
    private(set) var stirringEnergy = 0.0
    private var nextEmission = 0.0
    private var nextSpray = 0.0
    private struct Rebound {
        var x: Double
        var due: Double
        var momentum: Double
        var strength: Double
    }
    private var rebounds: [Rebound] = []
    private var remainder = 0.0
    private var serial: UInt64 = 1
    private(set) var emitted = 0
    private(set) var splashCount = 0
    var peakDisplacement: Double { heights.map(abs).max() ?? 0 }

    static func surface(x: Double, time: Double, settings: WallpaperEffectsSettings) -> Double {
        let level = settings.waterLevel
        guard level > 0, level < 1 else { return level }
        return level + (sin(x * 15 + time * 1.6) + sin(x * 31 - time * 1.2) * 0.35)
            * 0.004 * settings.waterStrength
    }

    func surfaceHeight(x: Double, settings: WallpaperEffectsSettings) -> Double {
        guard settings.waterLevel > 0, settings.waterLevel < 1 else { return settings.waterLevel }
        let position = min(1, max(0, x)) * Double(Self.sampleCount - 1)
        let index = min(Self.sampleCount - 2, Int(position)), t = position - Double(index)
        let a = heights[max(0, index - 1)], b = heights[index]
        let c = heights[index + 1], d = heights[min(Self.sampleCount - 1, index + 2)]
        let displacement = b + 0.5 * t * (c - a + t * (2*a - 5*b + 4*c - d + t * (3*(b-c) + d-a)))
        return min(1, max(0, Self.surface(x: x, time: time, settings: settings) + displacement))
    }

    mutating func advance(deltaTime: Double, cursor: CGPoint?, settings: WallpaperEffectsSettings, aspect: Double = 16.0/9) {
        guard settings.enabled, settings.waterEnabled, settings.waterLevel > 0 else {
            if time > 0 || !droplets.isEmpty { self = Self() }
            return
        }
        let dt = deltaTime.isFinite ? min(0.1, max(0, deltaTime)) : 0
        guard dt > 0 else { return }
        time += dt
        ripples.removeAll { time - $0.born > 3.5 }
        submergedCursor = nil
        interact(cursor: cursor, dt: dt, settings: settings, aspect: max(0.25, aspect))
        if let submergedCursor { pocketCenter = submergedCursor }
        let pocketTarget = submergedCursor == nil ? 0.0 : 1.0
        pocketPresence += (pocketTarget-pocketPresence) * (1-exp(-dt*28))
        stirringEnergy *= exp(-dt*6)
        var pending = 0
        while pending < rebounds.count {
            if rebounds[pending].due > time { pending += 1; continue }
            let rebound = rebounds.remove(at: pending)
            // The impact first makes a hollow. Displaced water then closes
            // inward, producing the narrow upward jet behind the cursor.
            kick(x: rebound.x, amount: rebound.strength * 4.8, width: 0.016)
            spray(x: rebound.x, momentum: rebound.momentum, amount: rebound.strength * 0.75,
                settings: settings, aspect: max(0.25, aspect))
        }
        remainder += dt
        let step = 1.0 / 240
        while remainder + 1e-10 >= step {
            integrate(dt: step, settings: settings)
            remainder -= step
        }
    }

    private mutating func interact(cursor: CGPoint?, dt: Double, settings: WallpaperEffectsSettings, aspect: Double) {
        guard settings.reactsToCursor, let cursor, abs(cursor.x) <= 1, abs(cursor.y) <= 1 else {
            previousCursor = nil; previousWet = false; return
        }
        let point = CGPoint(x: (cursor.x + 1) * 0.5, y: (cursor.y + 1) * 0.5)
        let surface = surfaceHeight(x: point.x, settings: settings)
        let wet = point.y <= surface
        if wet { submergedCursor = point }
        let previous = previousCursor
        let dx = point.x - (previous?.x ?? point.x), dy = point.y - (previous?.y ?? point.y)
        let distance = hypot(dx * aspect, dy)
        let speed = min(5, distance / dt)
        defer { previousCursor = point; previousWet = wet }
        let moving = distance > 0.0004
        if wet && !previousWet && (moving || previous == nil) {
            var impactX = point.x
            if let previous, previous.y > surfaceHeight(x: previous.x, settings: settings) {
                var low = 0.0, high = 1.0
                for _ in 0..<10 {
                    let t = (low + high) * 0.5
                    let x = previous.x + dx*t, y = previous.y + dy*t
                    if y > surfaceHeight(x: x, settings: settings) { low = t } else { high = t }
                }
                impactX = previous.x + dx*high
            }
            let impact = min(1.7, 0.75 + speed * 0.35) * settings.waterStrength
            kick(x: impactX, amount: -3.4 * impact, width: 0.022)
            spray(x: impactX, momentum: dx / dt, amount: impact, settings: settings, aspect: aspect)
            if rebounds.count < 16 {
                rebounds.append(Rebound(x: impactX, due: time + 0.075, momentum: dx/dt, strength: impact))
            }
        } else if !wet && previousWet && moving {
            let amount = min(1.1, 0.3 + speed * 0.2) * settings.waterStrength
            kick(x: point.x, amount: 1.4 * amount, width: 0.026)
            spray(x: point.x, momentum: dx / dt, amount: amount * 0.65, settings: settings, aspect: aspect)
        }
        guard wet, moving || previous == nil else { return }
        let depth = max(0, surface - point.y)
        let coupling = (0.42 + exp(-depth * 7) * 0.58) * settings.waterStrength
        stirringEnergy = max(stirringEnergy, min(1, speed*0.7))
        // A moving submerged cursor transfers momentum to the free surface.
        let horizontal = min(4, max(-4, dx / dt))
        let vertical = min(4, max(-4, dy / dt))
        let force = dt * coupling * 23
        push(x: point.x + 0.022, amount: horizontal * force, width: 0.027)
        push(x: point.x - 0.022, amount: -horizontal * force, width: 0.027)
        kick(x: point.x, amount: vertical * force * 0.9, width: 0.027)
        if speed > 0.30, time >= nextSpray {
            spray(x: point.x, momentum: horizontal, amount: min(0.65, speed * 0.22) * coupling, settings: settings, aspect: aspect)
            nextSpray = time + 0.12
        }
        if time >= nextEmission {
            nextEmission = time + 0.075
            ripples.append(Ripple(center: point, born: time, strength: min(1, 0.3 + speed * 0.7)))
            if ripples.count > 16 { ripples.removeFirst(ripples.count - 16) }
            emitted += 1
        }
    }

    private mutating func push(x: Double, amount: Double, width: Double) {
        let left = max(0, Int((x - width*4) * Double(Self.sampleCount-1)))
        let right = min(Self.sampleCount-1, Int((x + width*4) * Double(Self.sampleCount-1)))
        guard left <= right else { return }
        for i in left...right {
            let r = (Double(i)/Double(Self.sampleCount-1) - x) / width
            velocities[i] += amount * exp(-r*r*0.5)
        }
    }

    private mutating func kick(x: Double, amount: Double, width: Double) {
        let left = max(0, Int((x - width*4) * Double(Self.sampleCount-1)))
        let right = min(Self.sampleCount-1, Int((x + width*4) * Double(Self.sampleCount-1)))
        guard left <= right else { return }
        for i in left...right {
            let r = (Double(i)/Double(Self.sampleCount-1) - x) / width
            velocities[i] += amount * (1-r*r) * exp(-r*r*0.5)
        }
    }

    private mutating func spray(x: Double, momentum: Double, amount: Double, settings: WallpaperEffectsSettings, aspect: Double) {
        guard amount > 0.03, settings.waterLevel < 0.99 else { return }
        splashCount += 1
        let y = surfaceHeight(x: x, settings: settings)
        for _ in 0..<Int(8 + min(1.5, amount) * 18) where droplets.count < 128 {
            let spread = random() - 0.5
            let upward = (0.55 + random() * 0.80) * sqrt(amount)
            droplets.append(Droplet(position: CGPoint(x: min(1, max(0, x + spread * 0.04)), y: y + 0.003),
                velocity: CGPoint(x: spread * 0.65 / aspect + min(2, max(-2, momentum)) * 0.12, y: upward),
                radius: 0.0025 + pow(random(), 1.5) * 0.0075))
        }
    }

    private mutating func integrate(dt: Double, settings: WallpaperEffectsSettings) {
        let coefficient = pow(0.38 * Double(Self.sampleCount-1), 2)
        for i in heights.indices {
            let left = heights[max(0, i-1)], right = heights[min(Self.sampleCount-1, i+1)]
            let acceleration = (left - 2*heights[i] + right) * coefficient
            velocities[i] = min(5, max(-5, (velocities[i] + acceleration * dt) * exp(-dt * 1.05)))
        }
        let lower = -min(0.18, settings.waterLevel * 0.85)
        let upper = min(0.22, (1-settings.waterLevel) * 0.85)
        for i in heights.indices {
            let proposed = heights[i] + velocities[i] * dt
            heights[i] = min(upper, max(lower, proposed))
            if heights[i] != proposed { velocities[i] *= 0.35 }
        }
        // The cursor displaces water; it must not change the tank's volume.
        let mean = heights.reduce(0,+) / Double(Self.sampleCount)
        let drift = velocities.reduce(0,+) / Double(Self.sampleCount)
        for i in heights.indices { heights[i] -= mean; velocities[i] -= drift }
        var i = 0
        while i < droplets.count {
            droplets[i].age += dt
            droplets[i].velocity.y -= 3.2 * dt
            droplets[i].position.x += droplets[i].velocity.x * dt
            droplets[i].position.y += droplets[i].velocity.y * dt
            let drop = droplets[i]
            let landed = drop.velocity.y < 0 && drop.position.y <= surfaceHeight(x: drop.position.x, settings: settings)
            if landed || drop.age > 2 || drop.position.x < -0.1 || drop.position.x > 1.1 {
                if landed { kick(x: min(1, max(0, drop.position.x)), amount: -drop.radius * abs(drop.velocity.y) * 18, width: 0.012) }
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
        var result = [SIMD4<Float>(Float(settings.waterLevel), Float(settings.waterStrength), Float(time), Float(size.width / max(1, size.height))),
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
