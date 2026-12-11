import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Card posters the catalog has already shown, as small thumbnails. Reopening
/// the catalog, or the app, shows them at once without the network.
final class CatalogPosterDiskCache: @unchecked Sendable {
    static let shared = CatalogPosterDiskCache(directory: FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "AuraFlow", isDirectory: true)
        .appendingPathComponent("CatalogPosters", isDirectory: true))

    let directory: URL
    private let byteLimit: Int64
    private let queue = DispatchQueue(label: "AuraFlow.CatalogPosterDiskCache", qos: .utility)
    private var writesSinceTrim = 0

    init(directory: URL, byteLimit: Int64 = 80 * 1_024 * 1_024) {
        self.directory = directory
        self.byteLimit = byteLimit
    }

    func image(for url: URL) -> CGImage? {
        let file = fileURL(for: url)
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0,
                  [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        // Recently shown posters are the last to be trimmed.
        queue.async { try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path) }
        return image
    }

    func store(_ image: CGImage, for url: URL) {
        queue.async { [self] in
            let alpha = image.alphaInfo
            let opaque = alpha == .none || alpha == .noneSkipFirst || alpha == .noneSkipLast
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data,
                      (opaque ? UTType.jpeg : UTType.png).identifier as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(destination, image,
                [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? (data as Data).write(to: fileURL(for: url), options: .atomic)
            writesSinceTrim += 1
            if writesSinceTrim >= 40 {
                writesSinceTrim = 0
                trim()
            }
        }
    }

    func removeAll() {
        queue.sync { try? FileManager.default.removeItem(at: directory) }
    }

    /// Waits for pending writes. Tests use it to read what was just stored.
    func flush() { queue.sync {} }

    private func trim() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return }
        let entries = files.compactMap { file -> (URL, Int64, Date)? in
            guard let values = try? file.resourceValues(forKeys: Set(keys)) else { return nil }
            return (file, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast)
        }.sorted { $0.2 < $1.2 }
        var total = entries.reduce(Int64(0)) { $0 + $1.1 }
        for (file, size, _) in entries where total > byteLimit {
            try? FileManager.default.removeItem(at: file)
            total -= size
        }
    }

    private func fileURL(for url: URL) -> URL {
        let name = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name)
    }
}
