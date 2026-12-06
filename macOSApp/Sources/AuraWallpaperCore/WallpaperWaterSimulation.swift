import CoreGraphics
import Foundation
import simd

/// Bottom-left normalized coordinates, independent of presentation and GPU timing.
struct WallpaperWaterSimulation {
    struct Ripple: Equatable {
        var center: CGPoint
        var born: Double
        var strength: Double
    }
    private(set) var time = 0.0
    private(set) var ripples: [Ripple] = []
    private var previousCursor: CGPoint?
    private var nextEmission = 0.0
    private(set) var emitted = 0

    static func surface(x: Double, time: Double, settings: WallpaperEffectsSettings) -> Double {
        let level = settings.waterLevel
        guard level > 0, level < 1 else { return level }
        return level + (sin(x * 15 + time * 1.6) + sin(x * 31 - time * 1.2) * 0.35)
            * 0.008 * settings.waterStrength
    }

    mutating func advance(deltaTime: Double, cursor: CGPoint?, settings: WallpaperEffectsSettings) {
        guard settings.enabled, settings.waterEnabled, settings.waterLevel > 0 else { self = Self(); return }
        let dt = deltaTime.isFinite ? min(0.1, max(0, deltaTime)) : 0
        time += dt
        ripples.removeAll { time - $0.born > 3.5 }
        guard settings.reactsToCursor, let cursor, abs(cursor.x) <= 1, abs(cursor.y) <= 1 else {
            previousCursor = nil; return
        }
        let point = CGPoint(x: (cursor.x + 1) * 0.5, y: (cursor.y + 1) * 0.5)
        guard point.y <= Self.surface(x: point.x, time: time, settings: settings) else {
            previousCursor = nil; return
        }
        let distance = previousCursor.map { hypot(point.x - $0.x, point.y - $0.y) } ?? 0.02
        defer { previousCursor = point }
        guard dt > 0, distance > 0.001, time >= nextEmission else { return }
        nextEmission = time + 0.075
        ripples.append(Ripple(center: point, born: time, strength: min(1, 0.35 + distance / max(dt, 0.001) * 0.7)))
        if ripples.count > 16 { ripples.removeFirst(ripples.count - 16) }
        emitted += 1
    }

    func uniforms(settings: WallpaperEffectsSettings, size: CGSize) -> [SIMD4<Float>] {
        var result = [SIMD4<Float>(Float(settings.waterLevel), Float(settings.waterStrength), Float(time), Float(size.width / max(1, size.height))),
            SIMD4<Float>(Float(size.width), Float(size.height), Float(ripples.count), 0)]
        result += ripples.map { SIMD4<Float>(Float($0.center.x), Float($0.center.y), Float($0.born), Float($0.strength)) }
        return result
    }
}
