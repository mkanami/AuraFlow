import CoreGraphics
import Foundation

/// Small, reusable sprites. Motion and intensity never regenerate pixels.
enum WallpaperAtmosphereTexture {
    static func make(style: WallpaperAtmosphere, variant: Int) -> CGImage? {
        let width = style == .fireflies ? 64 : 256
        let height = style == .fireflies ? 64 : 128
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let color: (Double, Double, Double)
        switch style {
        case .aurora: color = [(0.23, 0.91, 0.77), (0.50, 0.43, 0.94), (0.36, 0.68, 0.94)][variant % 3]
        case .sunlight: color = (1, 0.87 + Double(variant % 3) * 0.035, 0.63 + Double(variant % 3) * 0.08)
        case .fireflies: color = variant == 0 ? (1, 0.85, 0.4) : (0.87, 1, 0.65)
        case .mist: color = (0.79, 0.86, 0.91)
        case .none: return nil
        }
        for row in 0..<height {
            let y = Double(row) / Double(height - 1)
            for column in 0..<width {
                let x = Double(column) / Double(width - 1)
                let alpha: Double
                switch style {
                case .aurora:
                    let center = 0.48 + sin(x * 5.2 + Double(variant) * 1.7) * 0.13
                        + sin(x * 11.0 + Double(variant)) * 0.035
                    let d = (y - center) / 0.11
                    let folds = 0.78 + sin(x * 32 + Double(variant)) * 0.12 + sin(x * 59) * 0.06
                    alpha = exp(-d * d * 1.6) * pow(sin(.pi * x), 1.2) * folds * 0.68
                case .sunlight:
                    let spread = 0.035 + y * 0.39
                    let d = (x - 0.5) / spread
                    let fade = pow(sin(.pi * y), 0.7)
                    alpha = exp(-d * d * 3) * fade * 0.44
                case .fireflies:
                    let radius = hypot(x - 0.5, y - 0.5) * 2
                    alpha = exp(-radius * radius * 95) * 0.92 + exp(-radius * radius * 7) * 0.12
                case .mist:
                    let wave = sin(x * 10 + Double(variant) * 2) * 0.08 + sin(x * 23) * 0.025
                    let d = (y - 0.5 - wave) / 0.20
                    let wisps = 0.72 + sin(x * 17 + y * 4 + Double(variant)) * 0.18
                    alpha = exp(-d * d * 2) * pow(sin(.pi * x), 1.4) * wisps * 0.42
                case .none: alpha = 0
                }
                let a = min(1, max(0, alpha))
                let offset = (row * width + column) * 4
                pixels[offset] = UInt8(color.0 * a * 255)
                pixels[offset + 1] = UInt8(color.1 * a * 255)
                pixels[offset + 2] = UInt8(color.2 * a * 255)
                pixels[offset + 3] = UInt8(a * 255)
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
