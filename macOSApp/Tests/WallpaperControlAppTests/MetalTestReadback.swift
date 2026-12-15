import AuraTerminalRendering
import Metal

/// Storage for a test's render target that the test reads back. Intel Macs
/// without unified memory render nothing into shared textures.
let cpuReadableStorage: MTLStorageMode =
    MTLCreateSystemDefaultDevice()?.auraCPUVisibleTextureStorage ?? .shared

extension MTLTexture {
    /// getBytes after the GPU's finished writes are made visible to the CPU,
    /// which a managed texture needs on a GPU without unified memory.
    func readBytes(_ bytes: UnsafeMutableRawPointer, bytesPerRow: Int, from region: MTLRegion, mipmapLevel: Int) {
        if storageMode == .managed, let command = device.makeCommandQueue()?.makeCommandBuffer() {
            command.auraSynchronizeForCPU(self)
            command.commit()
            command.waitUntilCompleted()
        }
        getBytes(bytes, bytesPerRow: bytesPerRow, from: region, mipmapLevel: mipmapLevel)
    }
}
