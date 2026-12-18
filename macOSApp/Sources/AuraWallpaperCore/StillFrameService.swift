import AppKit
import AVFoundation
import Foundation

/// Captures and caches the still image used by the legacy/Desktop fallback.
///
/// The service owns only frame generation and its source-revision cache. The
/// runtime store remains the compatibility facade for the public file URLs and
/// desktop wallpaper operations.
public final class StillFrameService {
    private struct LastFrameSourceRevision: Codable, Equatable {
        var path: String
        var size: UInt64?
        var modifiedAt: Double?
    }

    public let appSupportURL: URL

    public init(appSupportURL: URL) {
        self.appSupportURL = appSupportURL
    }

    public var lastFrameURL: URL {
        appSupportURL.appendingPathComponent("last_frame.png")
    }

    public var lastFrameSourceURL: URL {
        appSupportURL.appendingPathComponent("last_frame_source.json")
    }

    /// The Lock Screen's own video's frame while the Desktop plays another
    /// video; `last_frame.png` stays the Desktop's.
    public var lockScreenSourceFrameURL: URL {
        appSupportURL.appendingPathComponent("lock_screen_source_frame.png")
    }

    public var lockScreenSourceFrameRecordURL: URL {
        appSupportURL.appendingPathComponent("lock_screen_source_frame.json")
    }

    public func captureStillFrame(
        from videoURL: URL,
        time: CMTime = CMTime(seconds: 0.2, preferredTimescale: 600)
    ) throws -> URL {
        try captureStillFrame(from: videoURL, time: time, to: lastFrameURL, record: lastFrameSourceURL)
    }

    public func ensureCurrentStillFrame(from videoURL: URL) throws -> URL {
        try ensureStillFrame(from: videoURL, at: lastFrameURL, record: lastFrameSourceURL)
    }

    /// Keeps a frame of the separate Lock Screen video for the Lock Screen
    /// saver to show while that video's first frame decodes.
    @discardableResult
    public func ensureLockScreenSourceFrame(from videoURL: URL) throws -> URL {
        try ensureStillFrame(from: videoURL, at: lockScreenSourceFrameURL, record: lockScreenSourceFrameRecordURL)
    }

    public func removeLockScreenSourceFrame() {
        try? FileManager.default.removeItem(at: lockScreenSourceFrameRecordURL)
        try? FileManager.default.removeItem(at: lockScreenSourceFrameURL)
    }

    private func ensureStillFrame(from videoURL: URL, at frameURL: URL, record recordURL: URL) throws -> URL {
        let expectedRevision = sourceRevision(for: videoURL)
        let savedRevision: LastFrameSourceRevision? = try? readJSON(
            LastFrameSourceRevision.self,
            from: recordURL
        )
        if FileManager.default.fileExists(atPath: frameURL.path),
           savedRevision == expectedRevision {
            return frameURL
        }
        return try captureStillFrame(
            from: videoURL,
            time: CMTime(seconds: 0.2, preferredTimescale: 600),
            to: frameURL,
            record: recordURL
        )
    }

    private func captureStillFrame(from videoURL: URL, time: CMTime, to frameURL: URL, record recordURL: URL) throws -> URL {
        try ensureAppSupportDirectory()

        let image: CGImage
        if WallpaperMediaKind.forURL(videoURL).isStaticImage {
            guard let sourceImage = NSImage(contentsOf: videoURL),
                  let decodedImage = sourceImage.cgImage(
                      forProposedRect: nil,
                      context: nil,
                      hints: nil
                  )
            else {
                throw WallpaperRuntimeError.unavailable(
                    "Could not decode wallpaper image."
                )
            }
            image = decodedImage
        } else {
            let asset = AVURLAsset(url: videoURL)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 3840, height: 2160)
            image = try generator.copyCGImage(at: time, actualTime: nil)
        }

        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw WallpaperRuntimeError.unavailable("Could not encode wallpaper frame.")
        }
        // The record names the frame's video only once the frame is in place.
        try? FileManager.default.removeItem(at: recordURL)
        try data.write(to: frameURL, options: .atomic)
        try writeJSON(sourceRevision(for: videoURL), to: recordURL)
        return frameURL
    }

    public func removeManagedFallback() {
        try? FileManager.default.removeItem(at: lastFrameURL)
        try? FileManager.default.removeItem(at: lastFrameSourceURL)
    }

    private func ensureAppSupportDirectory() throws {
        try FileManager.default.createDirectory(
            at: appSupportURL,
            withIntermediateDirectories: true
        )
    }

    private func readJSON<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(type, from: data)
    }

    private func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
        try ensureAppSupportDirectory()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(value)
        let tempURL = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        try data.write(to: tempURL, options: .atomic)
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
        } else {
            try FileManager.default.moveItem(at: tempURL, to: url)
        }
    }

    private func sourceRevision(for videoURL: URL) -> LastFrameSourceRevision {
        let standardizedURL = videoURL.standardizedFileURL
        let attributes = try? FileManager.default.attributesOfItem(
            atPath: standardizedURL.path
        )
        return LastFrameSourceRevision(
            path: standardizedURL.path,
            size: (attributes?[.size] as? NSNumber)?.uint64Value,
            modifiedAt: (attributes?[.modificationDate] as? Date)?
                .timeIntervalSince1970
        )
    }
}
