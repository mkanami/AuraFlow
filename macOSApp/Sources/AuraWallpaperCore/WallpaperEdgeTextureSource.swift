import CoreGraphics
import Foundation

/// Main-queue state, with one worker and one replaceable latest request.
/// Resize/scroll bursts cannot enqueue a backlog of obsolete artwork.
final class WallpaperEdgeTextureSource: @unchecked Sendable {
    struct Key: Equatable, Sendable {
        var size: CGSize
        var scale: CGFloat
        var material: WallpaperEdgeMaterial
    }
    typealias Factory = @Sendable (Key) -> CGImage?
    private static let sharedQueue = DispatchQueue(label: "com.andrijvergeles.auraflow.edge-texture", qos: .userInitiated)
    private let factory: Factory
    private let queue: DispatchQueue
    private var running = false
    private var wanted: Key?
    private var completion: ((CGImage?) -> Void)?
    private var cachedKey: Key?
    private var cachedImage: CGImage?
    var isPreparing: Bool { running }

    /// Every edge shares one worker; a test passes its own queue so artwork
    /// from other surfaces cannot delay it.
    init(queue: DispatchQueue = sharedQueue, factory: @escaping Factory = {
        WallpaperEdgeTexture.make(size: $0.size, scale: $0.scale, material: $0.material, coverage: 1)
    }) { self.queue = queue; self.factory = factory }

    func request(_ key: Key, completion: @escaping (CGImage?) -> Void) {
        wanted = key
        self.completion = completion
        if cachedKey == key { completion(cachedImage); return }
        if !running { start(key) }
    }

    func cancel() { wanted = nil; completion = nil }

    private func start(_ key: Key) {
        running = true
        let factory = factory
        queue.async { [weak self] in
            let image = autoreleasepool { factory(key) }
            DispatchQueue.main.async { self?.finished(key, image: image) }
        }
    }

    private func finished(_ key: Key, image: CGImage?) {
        running = false
        cachedKey = key; cachedImage = image
        guard let wanted else { return }
        if wanted == key { completion?(image) }
        else { start(wanted) }
    }
}
