import CoreGraphics
import Foundation

/// A bounded heat field. Only swept brush bounds and still-recovering cells
/// are visited; an untouched pane has no simulation work.
///
/// The two loops below run on the main thread next to scrolling, so they use
/// plain pointers, and only cells whose alpha moved touch the finished mask.
struct WallpaperEdgeRecovery {
    private struct Cell {
        var heat = 0.0
        var heldUntil = 0.0
        var isActive = false
    }
    private struct Brush {
        var start: CGPoint
        var end: CGPoint
        var radius: Double
        var left: Int
        var right: Int
        var top: Int
        var bottom: Int
        var response: Double
        var holdUntil: Double
    }

    let width: Int
    let height: Int
    private let aspect: CGSize
    private let xs: [Double]
    private let ys: [Double]
    private var cells: [Cell]
    /// Indices of melting cells, in the first `activeCount` places.
    private var active: [Int]
    private var activeCount = 0
    private var time = 0.0
    private var previousCursor: CGPoint?
    /// Ice before melting. Bare cells are never simulated or uploaded.
    private var coverage: [UInt8]
    private var pixels: [UInt8]
    /// Gray and alpha of the finished mask, kept up to date cell by cell.
    private var maskPixels: [UInt8]
    private(set) var visitedCells = 0

    /// Melting by squared distance from the center of the brush, so the brush needs no square roots.
    private static let falloff: [Double] = (0...256).map { step in
        let feather = max(0, ((Double(step) / 256).squareRoot() - 0.5) * 2)
        let target = 1 - feather * feather * (3 - 2 * feather)
        return target > 0.01 ? target : 0
    }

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
        cells = .init(repeating: Cell(), count: count)
        active = .init(repeating: 0, count: count)
        coverage = .init(repeating: 255, count: count)
        pixels = .init(repeating: 255, count: count)
        maskPixels = .init(repeating: 255, count: count * 2)
    }

    /// Only a slider or a new size changes coverage, so it may visit every cell.
    mutating func setCoverage(_ next: [UInt8]) {
        guard next.count == pixels.count else { return }
        coverage = next
        for index in next.indices {
            let alpha = UInt8((Int(next[index]) * Int(pixels[index]) + 127) / 255)
            maskPixels[index * 2] = alpha
            maskPixels[index * 2 + 1] = alpha
        }
    }

    /// Returns whether the visible mask changed.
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
            let brush = Brush(start: start, end: pointer, radius: radius,
                left: max(0, Int(floor((min(start.x, pointer.x) - radius) / cellWidth))),
                right: min(width - 1, Int(floor((max(start.x, pointer.x) + radius) / cellWidth))),
                top: max(0, Int(floor((aspect.height - max(start.y, pointer.y) - radius) / cellHeight))),
                bottom: min(height - 1, Int(floor((aspect.height - min(start.y, pointer.y) + radius) / cellHeight))),
                response: 1 - exp(-dt * 32), holdUntil: time + 0.25)
            visitedCells += Self.melt(brush, width: width, xs: xs, ys: ys, falloff: Self.falloff,
                coverage: coverage, cells: &cells, active: &active, activeCount: &activeCount)
        }
        guard activeCount > 0 else { return false }
        visitedCells += activeCount
        return Self.recover(amount: dt * (0.12 + settings.edgeRecovery * 0.65), time: time, coverage: coverage,
            cells: &cells, active: &active, activeCount: &activeCount, pixels: &pixels, mask: &maskPixels)
    }

    private static func melt(_ brush: Brush, width: Int, xs: UnsafePointer<Double>, ys: UnsafePointer<Double>,
                             falloff: UnsafePointer<Double>, coverage: UnsafePointer<UInt8>,
                             cells: UnsafeMutablePointer<Cell>, active: UnsafeMutablePointer<Int>,
                             activeCount: inout Int) -> Int {
        guard brush.left <= brush.right, brush.top <= brush.bottom else { return 0 }
        let startX = Double(brush.start.x), startY = Double(brush.start.y)
        let vx = Double(brush.end.x) - startX, vy = Double(brush.end.y) - startY
        let length = vx * vx + vy * vy
        let inverseLength = length > 0 ? 1 / length : 0
        let radiusSquared = brush.radius * brush.radius, scale = 256 / radiusSquared
        var count = activeCount
        var row = brush.top
        while row <= brush.bottom {
            let py = ys[row] - startY
            var index = row * width + brush.left
            var column = brush.left
            while column <= brush.right {
                if coverage[index] != 0 {
                    let px = xs[column] - startX
                    var t = (px * vx + py * vy) * inverseLength
                    if t < 0 { t = 0 } else if t > 1 { t = 1 }
                    let dx = px - t * vx, dy = py - t * vy
                    let distanceSquared = dx * dx + dy * dy
                    if distanceSquared < radiusSquared {
                        let target = falloff[Int(distanceSquared * scale)]
                        if target > 0 {
                            let heat = cells[index].heat
                            if target > heat { cells[index].heat = heat + (target - heat) * brush.response }
                            cells[index].heldUntil = brush.holdUntil
                            if !cells[index].isActive {
                                cells[index].isActive = true
                                active[count] = index
                                count += 1
                            }
                        }
                    }
                }
                column += 1
                index += 1
            }
            row += 1
        }
        activeCount = count
        return (brush.right - brush.left + 1) * (brush.bottom - brush.top + 1)
    }

    private static func recover(amount: Double, time: Double, coverage: UnsafePointer<UInt8>,
                                cells: UnsafeMutablePointer<Cell>, active: UnsafeMutablePointer<Int>,
                                activeCount: inout Int, pixels: UnsafeMutablePointer<UInt8>,
                                mask: UnsafeMutablePointer<UInt8>) -> Bool {
        var changed = false, position = 0, count = activeCount
        while position < count {
            let index = active[position]
            var heat = cells[index].heat
            if time > cells[index].heldUntil {
                heat -= amount
                if heat < 0 { heat = 0 }
                cells[index].heat = heat
            }
            let alpha = UInt8((heat < 1 ? 1 - heat : 0) * 255 + 0.5)
            if pixels[index] != alpha {
                pixels[index] = alpha
                let visible = UInt8((Int(coverage[index]) * Int(alpha) + 127) / 255)
                if mask[index * 2] != visible {
                    mask[index * 2] = visible
                    mask[index * 2 + 1] = visible
                    changed = true
                }
            }
            if heat == 0 {
                cells[index].isActive = false
                count -= 1
                active[position] = active[count]
            } else { position += 1 }
        }
        activeCount = count
        return changed
    }

    func opacity(at cursor: CGPoint) -> Double {
        let x = min(width - 1, max(0, Int((cursor.x + 1) * 0.5 * Double(width))))
        let y = min(height - 1, max(0, Int((1 - cursor.y) * 0.5 * Double(height))))
        return Double(pixels[y * width + x]) / 255
    }

    func image() -> CGImage? {
        guard let provider = CGDataProvider(data: Data(maskPixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 16,
            bytesPerRow: width * 2, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
