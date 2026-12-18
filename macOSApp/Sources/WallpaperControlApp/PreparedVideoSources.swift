import Foundation

/// Remembers which file each prepared playback copy was made from, so a
/// converted video keeps its wallpaper's name instead of its cache file name.
/// The runtimes keep playing the prepared copy; only names use the source.
@MainActor
final class PreparedVideoSources {
    private let fileURL: URL
    private let limit: Int
    private var sources: [String: String]

    init(fileURL: URL, limit: Int = 200) {
        self.fileURL = fileURL
        self.limit = limit
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([String: String].self, from: data) {
            sources = saved
        } else {
            sources = [:]
        }
    }

    /// Records that `prepared` plays `source`. The same file needs no entry.
    func record(prepared: URL, source: URL) {
        let preparedPath = prepared.standardizedFileURL.path
        let sourcePath = source.standardizedFileURL.path
        guard preparedPath != sourcePath, sources[preparedPath] != sourcePath else { return }
        sources[preparedPath] = sourcePath
        // Copies removed with the cache need no name.
        sources = sources.filter { FileManager.default.fileExists(atPath: $0.key) }
        for key in Array(sources.keys) where sources.count > limit && key != preparedPath {
            sources[key] = nil
        }
        guard let data = try? JSONEncoder().encode(sources) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    /// The file `url` was prepared from, or `url` itself.
    func source(for url: URL) -> URL {
        sources[url.standardizedFileURL.path].map { URL(fileURLWithPath: $0) } ?? url
    }
}
