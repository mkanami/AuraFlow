import Foundation

/// Cached noise at mask resolution. Coverage sliders update only these small
/// alpha values; full-size grain and crystal artwork remain unchanged.
struct WallpaperEdgeCoverage {
    private let distances: [Double]
    private let clouds: [Double]
    private(set) var pixels: [UInt8]

    init(width: Int, height: Int) {
        let unit = Double(min(width, height))
        var distances: [Double] = [], clouds: [Double] = []
        distances.reserveCapacity(width * height); clouds.reserveCapacity(width * height)
        for row in 0..<height {
            for column in 0..<width {
                distances.append(Double(min(column, row, width - 1 - column, height - 1 - row)) / unit)
                clouds.append(WallpaperEdgeTexture.cloud(x: Double(column) / unit, y: Double(row) / unit))
            }
        }
        self.distances = distances; self.clouds = clouds
        pixels = .init(repeating: 255, count: width * height)
    }

    mutating func update(reach: Double, material: WallpaperEdgeMaterial) {
        let depth = 0.003 + 0.64 * pow(reach, 2.7)
        let fill = min(1, max(0, (reach - 0.8) / 0.2))
        let fullScreen = fill * fill * (3 - 2 * fill)
        let exponent = material == .frost ? 0.8 : (material == .embers ? 1.2 : 1.4)
        for index in pixels.indices {
            let irregular = depth * (0.25 + clouds[index] * 1.25)
            let contour = irregular + (depth - irregular) * fullScreen
            let falloff = min(1, max(0, (contour - distances[index]) / min(contour, 0.12)))
            pixels[index] = falloff <= 0 ? 0 : (falloff >= 1 ? 255 : UInt8(pow(falloff, exponent) * 255))
        }
    }
}
