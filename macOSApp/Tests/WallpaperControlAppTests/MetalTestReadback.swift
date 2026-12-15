import AuraTerminalRendering
import Metal

/// Storage for a test's render target that the test reads back. Intel Macs
/// without unified memory render nothing into shared textures.
let cpuReadableStorage: MTLStorageMode =
    MTLCreateSystemDefaultDevice()?.auraCPUVisibleTextureStorage ?? .shared

/// One queue for every readback. A new queue per read made the Intel
/// runner's GPU driver report leaked contexts and crash in that report.
nonisolated(unsafe) private let readbackQueue = MTLCreateSystemDefaultDevice()?.makeCommandQueue()

extension MTLTexture {
    /// getBytes after the GPU's finished writes are made visible to the CPU,
    /// which a managed texture needs on a GPU without unified memory.
    func readBytes(_ bytes: UnsafeMutableRawPointer, bytesPerRow: Int, from region: MTLRegion, mipmapLevel: Int) {
        if storageMode == .managed,
           let queue = readbackQueue?.device === device ? readbackQueue : device.makeCommandQueue(),
           let command = queue.makeCommandBuffer() {
            command.auraSynchronizeForCPU(self)
            command.commit()
            command.waitUntilCompleted()
        }
        getBytes(bytes, bytesPerRow: bytesPerRow, from: region, mipmapLevel: mipmapLevel)
    }
}
