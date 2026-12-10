import CoreGraphics
import Foundation

/// Small bulb sprites. Size, pattern and brightness never regenerate pixels.
enum WallpaperLightsTexture {
    struct Bulb {
        /// Socket and unlit glass.
        let body: CGImage
        /// Lit glass, faded in over the body.
        let glow: CGImage
        let halo: CGImage
    }

    static let aspect: CGFloat = 0.6
    private static let width = 96
    private static let height = 160

    static func make(color: WallpaperLightsColor) -> Bulb? {
        guard let body = drawBody(color), let glow = drawGlow(color), let halo = drawHalo(color) else { return nil }
        return Bulb(body: body, glow: glow, halo: halo)
    }

    /// A pointed glass bulb, hanging from the top edge of the image.
    private static var glass: CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 34, y: 126))
        path.addCurve(to: CGPoint(x: 48, y: 4), control1: CGPoint(x: -4, y: 92), control2: CGPoint(x: 26, y: 22))
        path.addCurve(to: CGPoint(x: 62, y: 126), control1: CGPoint(x: 70, y: 22), control2: CGPoint(x: 100, y: 92))
        path.closeSubpath()
        return path
    }

    private static func drawBody(_ color: WallpaperLightsColor) -> CGImage? {
        guard let context = makeContext() else { return nil }
        let dark = color.mixed(with: .init(red: 0.02, green: 0.03, blue: 0.04), by: 0.62)
        context.saveGState()
        context.addPath(glass); context.clip()
        fill(context, from: cg(dark.mixed(with: .init(red: 1, green: 1, blue: 1), by: 0.14), 0.94), to: cg(dark, 0.94),
             center: CGPoint(x: 38, y: 92), radius: 92)
        highlight(context, alpha: 0.42)
        context.restoreGState()
        // Socket, with the two ridges that read as metal at a small size.
        let socket = CGPath(roundedRect: CGRect(x: 31, y: 120, width: 34, height: 38), cornerWidth: 7, cornerHeight: 7, transform: nil)
        context.saveGState()
        context.addPath(socket); context.clip()
        if let gradient = CGGradient(colorsSpace: space, colors: [
            CGColor(srgbRed: 0.05, green: 0.10, blue: 0.08, alpha: 1), CGColor(srgbRed: 0.25, green: 0.33, blue: 0.28, alpha: 1),
            CGColor(srgbRed: 0.06, green: 0.11, blue: 0.09, alpha: 1)] as CFArray, locations: [0, 0.36, 1]) {
            context.drawLinearGradient(gradient, start: CGPoint(x: 31, y: 0), end: CGPoint(x: 65, y: 0), options: [])
        }
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.32))
        context.fill([CGRect(x: 31, y: 129, width: 34, height: 3), CGRect(x: 31, y: 139, width: 34, height: 3)])
        context.restoreGState()
        return context.makeImage()
    }

    private static func drawGlow(_ color: WallpaperLightsColor) -> CGImage? {
        guard let context = makeContext() else { return nil }
        context.addPath(glass); context.clip()
        let white = WallpaperLightsColor(red: 1, green: 1, blue: 1)
        if let gradient = CGGradient(colorsSpace: space, colors: [
            cg(color.mixed(with: white, by: 0.88), 1), cg(color.mixed(with: white, by: 0.42), 1),
            cg(color, 1), cg(color.mixed(with: .init(red: 0, green: 0, blue: 0), by: 0.16), 1)] as CFArray,
            locations: [0, 0.26, 0.62, 1]) {
            let center = CGPoint(x: 48, y: 84)
            context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: 84,
                options: [.drawsAfterEndLocation])
        }
        highlight(context, alpha: 0.55)
        return context.makeImage()
    }

    private static func highlight(_ context: CGContext, alpha: CGFloat) {
        context.saveGState()
        context.translateBy(x: 31, y: 88); context.rotate(by: 0.10)
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha))
        context.fillEllipse(in: CGRect(x: -4, y: -24, width: 8, height: 48))
        context.restoreGState()
    }

    static let haloCrop = 0.72

    private static func drawHalo(_ color: WallpaperLightsColor) -> CGImage? {
        let side = 128
        let tint = color.mixed(with: .init(red: 1, green: 1, blue: 1), by: 0.12)
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for row in 0..<side {
            for column in 0..<side {
                let x = (Double(column) + 0.5) / Double(side) * 2 - 1, y = (Double(row) + 0.5) / Double(side) * 2 - 1
                guard hypot(x, y) < 1 else { continue }
                // The glow is already invisible past this radius. Drawing it
                // would blend twice the pixels for nothing.
                let radius = hypot(x, y) * haloCrop
                let edge = 1 - radius
                let alpha = min(1, (exp(-radius * radius * 26) * 0.60 + exp(-radius * radius * 5) * 0.52) * edge * edge)
                let offset = (row * side + column) * 4
                pixels[offset] = UInt8(tint.red * alpha * 255)
                pixels[offset + 1] = UInt8(tint.green * alpha * 255)
                pixels[offset + 2] = UInt8(tint.blue * alpha * 255)
                pixels[offset + 3] = UInt8(alpha * 255)
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private static func fill(_ context: CGContext, from inner: CGColor, to outer: CGColor, center: CGPoint, radius: CGFloat) {
        guard let gradient = CGGradient(colorsSpace: space, colors: [inner, outer] as CFArray, locations: [0, 1]) else { return }
        context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius,
            options: [.drawsAfterEndLocation])
    }

    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static func cg(_ color: WallpaperLightsColor, _ alpha: CGFloat) -> CGColor {
        CGColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: alpha)
    }
    private static func makeContext() -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
}
