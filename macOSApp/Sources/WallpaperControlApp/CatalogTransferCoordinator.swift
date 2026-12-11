import Foundation

struct CatalogForegroundDownloadLease: Sendable, Equatable {
    fileprivate let token: UUID
}

/// A download the user asked for comes first. Speculative work, such as
/// size lookups for other cards and audio inspection, waits until it is done.
/// The preview on screen is a few megabytes and keeps playing.
actor CatalogTransferCoordinator {
    private var foregroundToken: UUID?

    func beginForegroundDownload() -> CatalogForegroundDownloadLease {
        let token = UUID()
        foregroundToken = token
        return CatalogForegroundDownloadLease(token: token)
    }

    func endForegroundDownload(_ lease: CatalogForegroundDownloadLease) {
        guard foregroundToken == lease.token else { return }
        foregroundToken = nil
    }

    func permitsBackgroundMedia() -> Bool {
        foregroundToken == nil
    }
}
