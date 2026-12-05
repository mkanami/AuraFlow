import CoreGraphics
import Foundation

/// A bounded heat field. Only swept brush bounds and still-recovering cells
/// are visited; an untouched pane has no simulation work.
struct WallpaperEdgeRecovery {
    let width: Int
    let height: Int
    private let aspect: CGSize
    private let xs: [Double]
    private let ys: [Double]
    private var heat: [Double]
    private var heldUntil: [Double]
    private var activeFlags: [Bool]
    private var active: [Int] = []
    private var time = 0.0
    private var previousCursor: CGPoint?
    private(set) var pixels: [UInt8]
    private(set) var visitedCells = 0

    init(size: CGSize) {
        let longest = max(1, size.width, size.height)
        let width = max(2, Int((size.width / longest * 240).rounded()))
        let height = max(2, Int((size.height / longest * 240).rounded()))
        self.width = width; self.height = height
        let unit = max(1, min(size.width, size.height))
        let aspect = CGSize(width: size.width / unit, height: size.height / unit)
        self.aspect = aspect
        xs = (0..<width).map { (Double($0) + 0.5) / Double(width) * aspect.width }
        ys = (0..<height).map { (1 - (Double($0) + 0.5) / Double(height)) * aspect.height }
        let count = width * height
        heat = .init(repeating: 0, count: count)
        heldUntil = .init(repeating: 0, count: count)
        activeFlags = .init(repeating: false, count: count)
        pixels = .init(repeating: 255, count: count)
    }

    mutating func advance(cursor: CGPoint?, deltaTime: Double, settings: WallpaperEffectsSettings) -> Bool {
        visitedCells = 0
        let dt = deltaTime.isFinite ? min(0.1, max(0, deltaTime)) : 0
        let pointer = settings.reactsToCursor ? cursor.map {
            CGPoint(x: ($0.x + 1) * 0.5 * aspect.width, y: ($0.y + 1) * 0.5 * aspect.height)
        } : nil
        defer { previousCursor = pointer }
        guard dt > 0 else { return false }
        time += dt
        if let pointer {
            let cellWidth = aspect.width / Double(width), cellHeight = aspect.height / Double(height)
            let radius = max(0.008, max(cellWidth, cellHeight) * 1.5) + pow(settings.edgeCursorSize, 1.8) * 0.6
            let start = previousCursor ?? pointer
            let vx = pointer.x - start.x, vy = pointer.y - start.y
            let length = vx * vx + vy * vy, radiusSquared = radius * radius
            let left = max(0, Int(floor((min(start.x, pointer.x) - radius) / cellWidth)))
            let right = min(width - 1, Int(floor((max(start.x, pointer.x) + radius) / cellWidth)))
            let top = max(0, Int(floor((aspect.height - max(start.y, pointer.y) - radius) / cellHeight)))
            let bottom = min(height - 1, Int(floor((aspect.height - min(start.y, pointer.y) + radius) / cellHeight)))
            let response = 1 - exp(-dt * 32)
            if left <= right, top <= bottom {
                for row in top...bottom {
                    for column in left...right {
                        visitedCells += 1
                        let px = xs[column] - start.x, py = ys[row] - start.y
                        let t = length > 0 ? min(1, max(0, (px * vx + py * vy) / length)) : 0
                        let dx = px - t * vx, dy = py - t * vy
                        let distanceSquared = dx * dx + dy * dy
                        guard distanceSquared < radiusSquared else { continue }
                        let feather = max(0, (sqrt(distanceSquared) / radius - 0.5) * 2)
                        let target = 1 - feather * feather * (3 - 2 * feather)
                        guard target > 0.01 else { continue }
                        let index = row * width + column
                        heat[index] += max(0, target - heat[index]) * response
                        heldUntil[index] = time + 0.25
                        if !activeFlags[index] { activeFlags[index] = true; active.append(index) }
                    }
                }
            }
        }
        var changed = false, position = 0
        let recovery = dt * (0.12 + settings.edgeRecovery * 0.65)
        while position < active.count {
            visitedCells += 1
            let index = active[position]
            if time > heldUntil[index] { heat[index] = max(0, heat[index] - recovery) }
            let alpha = UInt8((max(0, min(1, 1 - heat[index])) * 255).rounded())
            if pixels[index] != alpha { pixels[index] = alpha; changed = true }
            if heat[index] == 0 {
                activeFlags[index] = false
                active.swapAt(position, active.count - 1); active.removeLast()
            } else { position += 1 }
        }
        return changed
    }

    func opacity(at cursor: CGPoint) -> Double {
        let x = min(width - 1, max(0, Int((cursor.x + 1) * 0.5 * Double(width))))
        let y = min(height - 1, max(0, Int((1 - cursor.y) * 0.5 * Double(height))))
        return Double(pixels[y * width + x]) / 255
    }

    func image(coverage: [UInt8]? = nil) -> CGImage? {
        var imagePixels = [UInt8](repeating: 255, count: pixels.count * 2)
        for index in pixels.indices {
            let alpha = coverage.map { UInt8((Int($0[index]) * Int(pixels[index]) + 127) / 255) } ?? pixels[index]
            imagePixels[index * 2] = alpha
            imagePixels[index * 2 + 1] = alpha
        }
        guard let provider = CGDataProvider(data: Data(imagePixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 16,
            bytesPerRow: width * 2, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
