import Metal

public extension MTLDevice {
    /// Storage for a texture that the CPU, an IOSurface or another process
    /// reads or writes. A GPU without unified memory, as in Intel Macs with
    /// discrete graphics or Intel virtual machines, leaves a shared texture
    /// empty when it renders into it; a managed texture works once synchronized
    /// after the GPU writes it.
    var auraCPUVisibleTextureStorage: MTLStorageMode {
        hasUnifiedMemory ? .shared : .managed
    }
}

public extension MTLCommandBuffer {
    /// Makes this command buffer's GPU writes to a managed texture visible to
    /// the CPU and to IOSurface readers. A shared texture needs nothing.
    func auraSynchronizeForCPU(_ texture: MTLTexture) {
        guard texture.storageMode == .managed, let blit = makeBlitCommandEncoder() else { return }
        blit.synchronize(resource: texture)
        blit.endEncoding()
    }
}
