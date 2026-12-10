import CoreGraphics
import Foundation

/// The screen edges a string of lights can hang on.
public enum WallpaperLightsEdge: String, Codable, CaseIterable, Identifiable, Sendable {
    case top, bottom, left, right
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

public enum WallpaperLightsPattern: String, Codable, CaseIterable, Identifiable, Sendable {
    case steady, twinkle, chase, blink, fade
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }

    /// The fastest cycle stays at half the three-flashes-per-second limit
    /// that WCAG sets for photosensitive viewers.
    static let maximumCyclesPerSecond = 1.5
    static func cyclesPerSecond(speed: Double) -> Double {
        0.12 + min(1, max(0, speed)) * (maximumCyclesPerSecond - 0.12)
    }

    /// Brightness of one bulb, from almost dark to fully lit. `phase` counts cycles.
    func brightness(bulb: Int, phase: Double) -> Double {
        switch self {
        case .steady:
            return 1
        case .twinkle:
            // Every bulb keeps its own pace, so the string never pulses as one.
            let seed = Double(bulb + 1) * 0.61803398875
            let pace = 0.45 + (seed * 7 - floor(seed * 7)) * 0.55
            let wave = 0.5 + 0.5 * cos((phase * pace + seed) * 2 * .pi)
            return 0.20 + 0.80 * pow(wave, 1.15)
        case .chase:
            let wave = 0.5 + 0.5 * cos((Double(bulb) / 6 - phase) * 2 * .pi)
            return 0.10 + 0.90 * pow(wave, 2.4)
        case .blink:
            let wave = sin((phase + (bulb.isMultiple(of: 2) ? 0 : 0.5)) * 2 * .pi)
            let ramp = min(1, max(0, (wave + 0.3) / 0.6))
            return 0.10 + 0.90 * ramp * ramp * (3 - 2 * ramp)
        case .fade:
            return 0.12 + 0.88 * (0.5 - 0.5 * cos(phase * 2 * .pi))
        }
    }
}

public struct WallpaperLightsColor: Codable, Equatable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red; self.green = green; self.blue = blue
    }

    func normalized() -> Self {
        func clamp(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 1 }
        return Self(red: clamp(red), green: clamp(green), blue: clamp(blue))
    }

    func mixed(with other: Self, by amount: Double) -> Self {
        Self(red: red + (other.red - red) * amount, green: green + (other.green - green) * amount,
             blue: blue + (other.blue - blue) * amount)
    }
}

public enum WallpaperLightsPalette: String, Codable, CaseIterable, Identifiable, Sendable {
    case multicolor, warm, ice, candy, custom
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .multicolor: return "Multicolor"
        case .warm: return "Warm white"
        case .ice: return "Icy blue"
        case .candy: return "Candy cane"
        case .custom: return "Custom color"
        }
    }

    public func colors(custom: WallpaperLightsColor) -> [WallpaperLightsColor] {
        switch self {
        case .multicolor: return [
            .init(red: 1, green: 0.16, blue: 0.18), .init(red: 1, green: 0.70, blue: 0.12),
            .init(red: 0.18, green: 0.86, blue: 0.34), .init(red: 0.20, green: 0.50, blue: 1),
            .init(red: 0.86, green: 0.28, blue: 0.95)]
        case .warm: return [.init(red: 1, green: 0.80, blue: 0.46)]
        case .ice: return [.init(red: 0.55, green: 0.84, blue: 1), .init(red: 0.88, green: 0.96, blue: 1)]
        case .candy: return [.init(red: 1, green: 0.13, blue: 0.17), .init(red: 1, green: 0.96, blue: 0.92)]
        case .custom: return [custom.normalized()]
        }
    }
}

/// Space the menu bar and Dock take from each side of a Desktop window.
struct WallpaperLightsInsets: Equatable {
    var top: CGFloat = 0
    var left: CGFloat = 0
    var bottom: CGFloat = 0
    var right: CGFloat = 0
}

/// Pure geometry: where every bulb hangs and how the wire bows between them.
struct WallpaperLightsLayout {
    struct Key: Equatable {
        var size: CGSize
        var edges: [WallpaperLightsEdge]
        var bulbSize: Double
        var insets: WallpaperLightsInsets
    }

    struct Bulb {
        var edge: WallpaperLightsEdge
        /// Where the socket meets the wire.
        var anchor: CGPoint
        /// Rotation of a bulb drawn pointing down, counterclockwise.
        var angle: CGFloat
        /// The middle of the glass, where its halo is centered.
        var center: CGPoint
    }

    static let maximumBulbsPerEdge = 72
    static let bulbsPerSwag = 6
    let bulbLength: CGFloat
    let bulbs: [Bulb]
    /// One path per edge: a path around the whole screen would blend a full-screen surface.
    let wires: [CGPath]

    init(_ key: Key) {
        let area = CGRect(x: key.insets.left, y: key.insets.bottom,
            width: max(1, key.size.width - key.insets.left - key.insets.right),
            height: max(1, key.size.height - key.insets.top - key.insets.bottom))
        let length = max(5, min(key.size.width, key.size.height) * (0.014 + 0.034 * key.bulbSize))
        bulbLength = length
        var wires: [CGPath] = []
        var bulbs: [Bulb] = []
        // Walk the screen clockwise from the top left, so a pattern that runs
        // along one edge continues onto the next one.
        for edge in [WallpaperLightsEdge.top, .right, .bottom, .left] where key.edges.contains(edge) {
            let corner = length * 1.9
            let start: CGPoint, end: CGPoint, inward: CGVector, angle: CGFloat, bow: CGFloat
            switch edge {
            case .top:
                start = CGPoint(x: area.minX, y: area.maxY); end = CGPoint(x: area.maxX, y: area.maxY)
                inward = CGVector(dx: 0, dy: -1); angle = 0; bow = length * 1.3
            case .right:
                start = CGPoint(x: area.maxX, y: area.maxY - (key.edges.contains(.top) ? corner : 0))
                end = CGPoint(x: area.maxX, y: area.minY + (key.edges.contains(.bottom) ? corner : 0))
                inward = CGVector(dx: -1, dy: 0); angle = -.pi * 0.36; bow = length * 0.5
            case .bottom:
                start = CGPoint(x: area.maxX, y: area.minY); end = CGPoint(x: area.minX, y: area.minY)
                inward = CGVector(dx: 0, dy: 1); angle = .pi; bow = length * 0.5
            case .left:
                start = CGPoint(x: area.minX, y: area.minY + (key.edges.contains(.bottom) ? corner : 0))
                end = CGPoint(x: area.minX, y: area.maxY - (key.edges.contains(.top) ? corner : 0))
                inward = CGVector(dx: 1, dy: 0); angle = .pi * 0.36; bow = length * 0.5
            }
            let run = hypot(end.x - start.x, end.y - start.y)
            guard run > length * 2 else { continue }
            let spacing = max(length * 1.75, run / CGFloat(Self.maximumBulbsPerEdge))
            let swags = max(1, Int((run / (spacing * CGFloat(Self.bulbsPerSwag))).rounded()))
            let count = swags * Self.bulbsPerSwag
            let inset = length * 0.10
            func point(_ along: CGFloat, _ depth: CGFloat) -> CGPoint {
                CGPoint(x: start.x + (end.x - start.x) * along + inward.dx * (inset + depth),
                        y: start.y + (end.y - start.y) * along + inward.dy * (inset + depth))
            }
            let path = CGMutablePath()
            path.move(to: point(0, 0))
            for swag in 0..<swags {
                let from = CGFloat(swag) / CGFloat(swags), to = CGFloat(swag + 1) / CGFloat(swags)
                // A quadratic curve reaches half its control point's depth.
                path.addQuadCurve(to: point(to, 0), control: point((from + to) / 2, bow * 2))
            }
            wires.append(path)
            for index in 0..<count {
                let along = (CGFloat(index) + 0.5) / CGFloat(count)
                let u = (along * CGFloat(swags)).truncatingRemainder(dividingBy: 1)
                let anchor = point(along, bow * 4 * u * (1 - u))
                // Hand-hung bulbs never line up perfectly.
                let lean = CGFloat((Double(bulbs.count + 1) * 0.7548).truncatingRemainder(dividingBy: 1) - 0.5) * 0.22
                let direction = angle + lean
                let drop = CGVector(dx: CGFloat(sin(Double(direction))) * length * 0.6,
                                    dy: CGFloat(-cos(Double(direction))) * length * 0.6)
                bulbs.append(Bulb(edge: edge, anchor: anchor, angle: direction,
                    center: CGPoint(x: anchor.x + drop.dx, y: anchor.y + drop.dy)))
            }
        }
        self.bulbs = bulbs
        self.wires = wires
    }
}
