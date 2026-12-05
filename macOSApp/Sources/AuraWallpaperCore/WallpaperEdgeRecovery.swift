import CoreGraphics
import Foundation

/// A small, display-independent heat field covering the entire pane;
/// the full-resolution material texture is never repainted by pointer motion.
struct WallpaperEdgeRecovery {
    private struct Cell {
        var index: Int
        var point: CGPoint
        var heat = 0.0
        var age = 0.0
    }
    let width: Int
    let height: Int
    private let aspect: CGSize
    private var cells: [Cell] = []
    private var previousCursor: CGPoint?
    private(set) var pixels: [UInt8]

    init(size: CGSize) {
        let longest = max(1, size.width, size.height)
        width = max(2, Int((size.width / longest * 240).rounded()))
        height = max(2, Int((size.height / longest * 240).rounded()))
        let unit = max(1, min(size.width, size.height))
        aspect = CGSize(width: size.width / unit, height: size.height / unit)
        pixels = [UInt8](repeating: 255, count: width * height)
        for row in 0..<height {
            for column in 0..<width {
                let p = CGPoint(x: (Double(column) + 0.5) / Double(width) * aspect.width,
                                y: (1 - (Double(row) + 0.5) / Double(height)) * aspect.height)
                cells.append(Cell(index: row * width + column, point: p))
            }
        }
    }

    mutating func advance(cursor: CGPoint?, deltaTime: Double, settings: WallpaperEffectsSettings) -> Bool {
        let dt = deltaTime.isFinite ? min(0.1, max(0, deltaTime)) : 0
        let pointer = settings.reactsToCursor ? cursor.map {
            CGPoint(x: ($0.x + 1) * 0.5 * aspect.width, y: ($0.y + 1) * 0.5 * aspect.height)
        } : nil
        defer { previousCursor = pointer }
        guard dt > 0 else { return false }
        let cellSpan = max(aspect.width / Double(width), aspect.height / Double(height))
        // Even the smallest spot must contain a fully cleared mask cell;
        // otherwise subpixel cursor positions leave ice at the brush center.
        let radius = max(0.008, cellSpan * 1.5) + pow(settings.edgeCursorSize, 1.8) * 0.6
        let response = 1 - exp(-dt * 32)
        var changed = false
        for index in cells.indices {
            var cell = cells[index]
            var target = 0.0
            if let pointer {
                let start = previousCursor ?? pointer
                let vx = pointer.x - start.x, vy = pointer.y - start.y
                let length = vx * vx + vy * vy
                let t = length > 0 ? min(1, max(0,
                    ((cell.point.x - start.x) * vx + (cell.point.y - start.y) * vy) / length)) : 0
                let dx = cell.point.x - start.x - t * vx, dy = cell.point.y - start.y - t * vy
                let distance = sqrt(dx * dx + dy * dy) / radius
                let feather = min(1, max(0, (distance - 0.5) / 0.5))
                target = 1 - feather * feather * (3 - 2 * feather)
            }
            if target > 0.01 {
                cell.heat += max(0, target - cell.heat) * response
                cell.age = 0
            } else {
                cell.age += dt
                if cell.age > 0.25 {
                    cell.heat = max(0, cell.heat - dt * (0.12 + settings.edgeRecovery * 0.65))
                }
            }
            let alpha = UInt8((max(0, min(1, 1 - cell.heat)) * 255).rounded())
            if pixels[cell.index] != alpha { pixels[cell.index] = alpha; changed = true }
            cells[index] = cell
        }
        return changed
    }

    func opacity(at cursor: CGPoint) -> Double {
        let x = min(width - 1, max(0, Int((cursor.x + 1) * 0.5 * Double(width))))
        let y = min(height - 1, max(0, Int((1 - cursor.y) * 0.5 * Double(height))))
        return Double(pixels[y * width + x]) / 255
    }

    func image() -> CGImage? {
        // Gray + alpha keeps the upload small and works with both Core Animation
        // and its offscreen movie renderer, which expects a color-bearing image.
        var imagePixels = [UInt8](repeating: 255, count: pixels.count * 2)
        for index in pixels.indices {
            imagePixels[index * 2] = pixels[index]
            imagePixels[index * 2 + 1] = pixels[index]
        }
        guard let provider = CGDataProvider(data: Data(imagePixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 16,
            bytesPerRow: width * 2, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
