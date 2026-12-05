import CoreGraphics
import Foundation

/// Deterministic cloudy ice, crystal fronds and two alternate living materials.
/// Built only when geometry, material or coverage changes, never per frame.
enum WallpaperEdgeTexture {
    static func cloud(x: Double, y: Double) -> Double {
        noise(x * 12 + 19, y * 12 + 7) * 0.6 + noise(x * 33, y * 33) * 0.27 + noise(x * 87, y * 87) * 0.13
    }
    static func make(size: CGSize, scale: CGFloat, material: WallpaperEdgeMaterial, coverage: Double) -> CGImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let factor = min(max(1, scale), 1600 / max(size.width, size.height))
        let width = max(2, Int(size.width * factor)), height = max(2, Int(size.height * factor))
        let unit = Double(min(width, height))
        let reach = min(1, max(0, coverage))
        // Keep the default near the original shallow rim, while letting the
        // last part of the slider carry the freeze front through the center.
        let depth = 0.003 + 0.64 * pow(reach, 2.7)
        let fill = min(1, max(0, (reach - 0.8) / 0.2))
        let fullScreen = fill * fill * (3 - 2 * fill)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for row in 0..<height {
            for column in 0..<width {
                let x = Double(column) / unit, y = Double(row) / unit
                let distance = Double(min(column, row, width - 1 - column, height - 1 - row)) / unit
                guard distance < depth * 1.5 else { continue }
                let cloud = cloud(x: x, y: y)
                let irregularContour = depth * (0.25 + cloud * 1.25)
                let contour = irregularContour + (depth - irregularContour) * fullScreen
                let falloff = min(1, max(0, (contour - distance) / min(contour, 0.12)))
                let grain = noise(x * 430, y * 430)
                let alpha: Double
                let color: (Double, Double, Double)
                switch material {
                case .frost:
                    alpha = pow(falloff, 0.8) * (0.57 + cloud * 0.37 + grain * 0.15)
                    color = (0.87 + grain * 0.10, 0.94 + grain * 0.05, 1)
                case .embers:
                    alpha = pow(falloff, 1.2) * (0.35 + grain * 0.5)
                    let hot = pow(max(0, (grain - 0.4) / 0.6), 2)
                    color = (0.18 + hot * 0.82, 0.045 + hot * 0.32, 0.025 + hot * 0.04)
                case .moss:
                    alpha = pow(falloff, 1.4) * (0.35 + grain * 0.55)
                    color = (0.07 + grain * 0.13, 0.25 + grain * 0.42, 0.14 + grain * 0.21)
                }
                let offset = (row * width + column) * 4
                pixels[offset] = UInt8(min(255, color.0 * alpha * 255))
                pixels[offset + 1] = UInt8(min(255, color.1 * alpha * 255))
                pixels[offset + 2] = UInt8(min(255, color.2 * alpha * 255))
                pixels[offset + 3] = UInt8(min(255, alpha * 255))
            }
        }
        let space = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let fog = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(fog, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
        context.setLineCap(.round)
        var random = Generator()
        let short = min(size.width, size.height)
        for side in 0..<4 {
            let span = side.isMultiple(of: 2) ? size.width : size.height
            var along: CGFloat = -6
            while along < span {
                let length = short * min(depth, 0.14) * (0.2 + random.next() * 0.9)
                let root: CGPoint
                let angle: Double
                switch side {
                case 0: root = CGPoint(x: along, y: -2); angle = .pi / 2
                case 1: root = CGPoint(x: size.width + 2, y: along); angle = .pi
                case 2: root = CGPoint(x: along, y: size.height + 2); angle = -.pi / 2
                default: root = CGPoint(x: -2, y: along); angle = 0
                }
                frond(context, root: root, angle: angle + (random.next() - 0.5) * 1.3,
                    length: length, material: material, random: &random)
                along += 5 + random.next() * 23
            }
        }
        if reach > 0.55 {
            // Fine crystals also grow across the pane as the freeze front
            // advances. Cap their size independently of the coverage radius.
            let count = min(800, Int(size.width * size.height / (short * short) * 220 * (reach - 0.55)))
            for _ in 0..<count {
                let root = CGPoint(x: random.next() * size.width, y: random.next() * size.height)
                let column = min(width - 1, Int(root.x / size.width * Double(width)))
                let row = min(height - 1, Int((1 - root.y / size.height) * Double(height)))
                guard pixels[(row * width + column) * 4 + 3] > 80 else { continue }
                frond(context, root: root, angle: random.next() * .pi * 2,
                    length: short * (0.012 + random.next() * 0.035), material: material, random: &random)
            }
        }
        return context.makeImage()
    }

    private static func frond(_ context: CGContext, root: CGPoint, angle: Double, length: Double,
                              material: WallpaperEdgeMaterial, random: inout Generator) {
        if material == .embers {
            emberCluster(context, root: root, angle: angle, length: length, random: &random)
            return
        }
        let dx = cos(angle), dy = sin(angle)
        let strength = 0.2 + random.next() * 0.5
        switch material {
        case .frost: context.setStrokeColor(red: 0.88, green: 0.96, blue: 1, alpha: strength)
        case .embers: context.setStrokeColor(red: 1, green: 0.31, blue: 0.055, alpha: strength)
        case .moss: context.setStrokeColor(red: 0.22, green: 0.76, blue: 0.48, alpha: strength)
        }
        context.setLineWidth(material == .frost ? 0.55 : 0.8)
        context.move(to: root)
        context.addLine(to: CGPoint(x: root.x + dx * length, y: root.y + dy * length))
        context.strokePath()
        let count = max(3, Int(length / 3))
        for index in 1...count {
            let t = Double(index) / Double(count + 1)
            let p = CGPoint(x: root.x + dx * length * t, y: root.y + dy * length * t)
            for sign in [-1.0, 1.0] {
                let branch = length * (1 - t) * (0.17 + random.next() * 0.24)
                let direction = angle + sign * (0.65 + random.next() * 0.4)
                let tip = CGPoint(x: p.x + cos(direction) * branch, y: p.y + sin(direction) * branch)
                context.move(to: p); context.addLine(to: tip); context.strokePath()
                if material == .moss {
                    let radius = 1 + random.next() * 1.6
                    context.setFillColor(red: 0.2, green: 0.8, blue: 0.48, alpha: strength * 0.65)
                    context.fillEllipse(in: CGRect(x: tip.x, y: tip.y, width: radius, height: radius * 0.5))
                } else {
                    // Secondary barbs give feathered ice rather than a repeated snowflake stamp.
                    let middle = CGPoint(x: p.x + (tip.x - p.x) * 0.55, y: p.y + (tip.y - p.y) * 0.55)
                    context.move(to: middle)
                    context.addLine(to: CGPoint(x: middle.x + cos(direction + sign * 0.7) * branch * 0.32,
                                               y: middle.y + sin(direction + sign * 0.7) * branch * 0.32))
                    context.strokePath()
                }
            }
        }
    }

    private static func emberCluster(_ context: CGContext, root: CGPoint, angle: Double, length: Double,
                                     random: inout Generator) {
        context.saveGState()
        defer { context.restoreGState() }
        let orange = CGColor(red: 1, green: 0.24, blue: 0.015, alpha: 0.8)
        for _ in 0..<max(4, Int(length / 2)) {
            let distance = random.next() * length
            let across = (random.next() - 0.5) * length * 0.4
            let p = CGPoint(x: root.x + cos(angle) * distance - sin(angle) * across,
                            y: root.y + sin(angle) * distance + cos(angle) * across)
            let radius = 1.2 + random.next() * 3.7
            let path = CGMutablePath()
            for corner in 0..<6 {
                let a = Double(corner) * .pi / 3
                let r = radius * (0.5 + random.next() * 0.5)
                let vertex = CGPoint(x: p.x + cos(a) * r, y: p.y + sin(a) * r)
                if corner == 0 { path.move(to: vertex) } else { path.addLine(to: vertex) }
            }
            path.closeSubpath()
            let heat = 0.2 + random.next() * 0.65
            context.setShadow(offset: .zero, blur: 3, color: orange)
            context.setFillColor(red: 0.1, green: 0.025, blue: 0.015, alpha: 0.75)
            context.setStrokeColor(red: 1, green: 0.22 + heat * 0.35, blue: 0.035, alpha: heat)
            context.setLineWidth(0.55)
            context.addPath(path); context.drawPath(using: .fillStroke)
        }
    }

    private struct Generator {
        var state: UInt64 = 0xA8F10C3
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 33) / Double(UInt32.max >> 1)
        }
    }

    private static func hash(_ x: Int, _ y: Int) -> Double {
        var value = UInt32(truncatingIfNeeded: x) &* 374761393 &+ UInt32(truncatingIfNeeded: y) &* 668265263
        value = (value ^ (value >> 13)) &* 1274126177
        return Double(value ^ (value >> 16)) / Double(UInt32.max)
    }

    private static func noise(_ x: Double, _ y: Double) -> Double {
        let ix = Int(floor(x)), iy = Int(floor(y))
        let fx = x - floor(x), fy = y - floor(y)
        let sx = fx * fx * (3 - 2 * fx), sy = fy * fy * (3 - 2 * fy)
        let a = hash(ix, iy), b = hash(ix + 1, iy), c = hash(ix, iy + 1), d = hash(ix + 1, iy + 1)
        return (a + (b - a) * sx) * (1 - sy) + (c + (d - c) * sx) * sy
    }
}
