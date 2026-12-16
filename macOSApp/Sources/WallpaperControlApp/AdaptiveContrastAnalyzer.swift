import AVFoundation
import AppKit
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Measurement

/// The parts of the preview that carry text. Rectangles are normalized and
/// measured from the top-left of the aspect-filled preview, which is how the
/// preview always draws (see `PreviewLayer`), whatever the Desktop scale mode.
enum BackdropRegion: CaseIterable, Sendable {
    /// Speed and Volume bars.
    case top
    /// Status notices and popups.
    case center
    /// The main control panel.
    case bottom

    var rectFromTop: CGRect {
        switch self {
        case .top:
            return CGRect(x: 0.03, y: 0.02, width: 0.94, height: 0.18)
        case .center:
            return CGRect(x: 0.12, y: 0.18, width: 0.76, height: 0.56)
        case .bottom:
            return CGRect(x: 0.03, y: 0.66, width: 0.94, height: 0.32)
        }
    }
}

/// Linear (WCAG) luminance statistics of what sits behind one UI region.
struct BackdropRegionLuminance: Equatable, Sendable {
    /// The background dark text has to stand out from: weighted toward the
    /// region's darker pixels, because that is where dark text gets lost.
    var darkTextBackground: CGFloat
    /// The background light text has to stand out from: weighted toward the
    /// region's brighter pixels.
    var lightTextBackground: CGFloat
    /// Interquartile range. Busy backgrounds get a little extra backing.
    var spread: CGFloat
    var mean: CGFloat

    static func uniform(_ luminance: CGFloat) -> BackdropRegionLuminance {
        BackdropRegionLuminance(
            darkTextBackground: luminance,
            lightTextBackground: luminance,
            spread: 0,
            mean: luminance
        )
    }

    /// The worst case of two measurements of the same region (for example
    /// two frames of one video): text has to stay readable over both.
    func worstCase(with other: BackdropRegionLuminance) -> BackdropRegionLuminance {
        BackdropRegionLuminance(
            darkTextBackground: min(darkTextBackground, other.darkTextBackground),
            lightTextBackground: max(lightTextBackground, other.lightTextBackground),
            spread: max(spread, other.spread),
            mean: (mean + other.mean) / 2
        )
    }
}

/// What is behind every text-bearing region of the interface. One profile
/// describes one visible backdrop: a still image, a poster, or a whole video
/// (the worst case over frames sampled across its duration, so a video whose
/// brightness changes keeps one appearance instead of flickering).
struct BackdropLuminanceProfile: Equatable, Sendable {
    var top: BackdropRegionLuminance
    var center: BackdropRegionLuminance
    var bottom: BackdropRegionLuminance

    subscript(region: BackdropRegion) -> BackdropRegionLuminance {
        switch region {
        case .top: return top
        case .center: return center
        case .bottom: return bottom
        }
    }

    static func uniform(_ luminance: CGFloat) -> BackdropLuminanceProfile {
        let region = BackdropRegionLuminance.uniform(luminance)
        return BackdropLuminanceProfile(top: region, center: region, bottom: region)
    }

    static func worstCase(of profiles: [BackdropLuminanceProfile]) -> BackdropLuminanceProfile? {
        guard var result = profiles.first else { return nil }
        for profile in profiles.dropFirst() {
            result = BackdropLuminanceProfile(
                top: result.top.worstCase(with: profile.top),
                center: result.center.worstCase(with: profile.center),
                bottom: result.bottom.worstCase(with: profile.bottom)
            )
        }
        return result
    }
}

// MARK: - Policy

/// Turns a measured backdrop into the interface appearance. Pure and
/// deterministic: the same profile (and the same previous tone) always gives
/// the same appearance.
///
/// One text tone is shared by every surface. For each tone the policy
/// computes, region by region, the smallest protection overlay that gives
/// both primary and secondary text at least `targetContrast` (WCAG AA for
/// body text) against the region's worst-case background, and picks the tone
/// that needs the least protection. Compositing is modelled the way the
/// surfaces draw: the forced-dark clear glass tint, then the protection
/// overlay (white behind dark text, black behind light text), then the
/// translucent text colour, all blended in sRGB.
enum AdaptiveContrastPolicy {
    static let targetContrast: CGFloat = 4.5
    /// The strongest protection overlay any glass surface draws. Rendering
    /// clamps to the same value, so what the policy promises is what is drawn.
    static let maximumProtection: CGFloat = 0.36
    /// While one wallpaper stays selected (poster → video, a re-measurement),
    /// the current tone is kept unless the other tone needs this much less
    /// protection. A newly selected wallpaper always gets a fresh decision.
    static let toneHysteresis: CGFloat = 0.08
    /// Main surfaces use dark clear glass in both system appearances. Model
    /// its tint as a light black wash: it costs dark text some contrast and
    /// is ignored for light text, so both estimates stay conservative.
    static let glassTint: CGFloat = 0.08

    private static let protectionStep: CGFloat = 0.005

    struct TextColor: Equatable {
        let value: CGFloat
        let opacity: CGFloat
    }

    static func primaryText(for tone: AdaptiveTextTone) -> TextColor {
        tone == .dark ? TextColor(value: 0, opacity: 0.92) : TextColor(value: 1, opacity: 0.98)
    }

    static func secondaryText(for tone: AdaptiveTextTone) -> TextColor {
        tone == .dark ? TextColor(value: 0, opacity: 0.72) : TextColor(value: 1, opacity: 0.90)
    }

    static func appearance(
        for profile: BackdropLuminanceProfile,
        previousTone: AdaptiveTextTone? = nil
    ) -> AdaptiveGlassAppearance {
        let tone = preferredTone(for: profile, previousTone: previousTone)
        func protection(_ region: BackdropRegion) -> CGFloat {
            let stats = profile[region]
            let required = requiredProtection(tone: tone, background: background(of: stats, for: tone))
                ?? maximumProtection
            let texture = 0.08 * normalized(stats.spread, lower: 0.12, upper: 0.55)
            return min(maximumProtection, required + texture)
        }
        let top = protection(.top)
        let center = protection(.center)
        let bottom = protection(.bottom)
        return AdaptiveGlassAppearance(
            topGlassAlpha: max(0.84, 1.0 - (0.40 * top)),
            bottomGlassAlpha: max(0.80, 1.0 - (0.50 * bottom)),
            centerGlassAlpha: max(0.82, 1.0 - (0.50 * center)),
            topProtectionOverlayOpacity: top,
            bottomProtectionOverlayOpacity: bottom,
            centerProtectionOverlayOpacity: center,
            bottomButtonProtectionOpacity: min(maximumProtection, bottom * 0.96),
            bottomButtonHighlightOpacity: max(0.012, 0.055 - (0.12 * bottom)),
            textTone: tone
        )
    }

    static func preferredTone(
        for profile: BackdropLuminanceProfile,
        previousTone: AdaptiveTextTone?
    ) -> AdaptiveTextTone {
        let darkCost = cost(of: .dark, for: profile)
        let lightCost = cost(of: .light, for: profile)
        let best: AdaptiveTextTone
        if abs(darkCost - lightCost) > 0.000_1 {
            best = darkCost < lightCost ? .dark : .light
        } else {
            // Both tones are equally cheap: take the one with more contrast
            // before any protection is added.
            best = unprotectedContrast(.dark, profile) >= unprotectedContrast(.light, profile)
                ? .dark : .light
        }
        guard let previousTone, previousTone != best else { return best }
        let previousCost = previousTone == .dark ? darkCost : lightCost
        let bestCost = best == .dark ? darkCost : lightCost
        return previousCost <= bestCost + toneHysteresis ? previousTone : best
    }

    /// The protection a tone needs in its hardest region. A tone that cannot
    /// reach the target even at full protection costs more than any tone
    /// that can, ordered by how far short it falls.
    static func cost(of tone: AdaptiveTextTone, for profile: BackdropLuminanceProfile) -> CGFloat {
        BackdropRegion.allCases.map { region in
            let background = background(of: profile[region], for: tone)
            if let required = requiredProtection(tone: tone, background: background) {
                return required
            }
            let shortfall = targetContrast - textContrast(
                tone: tone, background: background, protection: maximumProtection
            )
            return 1.0 + max(shortfall, 0)
        }.max() ?? 0
    }

    static func background(of stats: BackdropRegionLuminance, for tone: AdaptiveTextTone) -> CGFloat {
        tone == .dark ? stats.darkTextBackground : stats.lightTextBackground
    }

    /// The smallest overlay opacity that gives primary and secondary text the
    /// target contrast, or nil if even `maximumProtection` is not enough.
    static func requiredProtection(tone: AdaptiveTextTone, background: CGFloat) -> CGFloat? {
        var protection: CGFloat = 0
        while protection <= maximumProtection + 0.000_1 {
            if textContrast(tone: tone, background: background, protection: protection) >= targetContrast {
                return protection
            }
            protection += protectionStep
        }
        return nil
    }

    /// The lower of the primary and secondary text contrast ratios over a
    /// background of the given linear luminance.
    static func textContrast(
        tone: AdaptiveTextTone,
        background: CGFloat,
        protection: CGFloat
    ) -> CGFloat {
        let surface = surfaceLuminance(tone: tone, background: background, protection: protection)
        return min(
            contrast(text: primaryText(for: tone), over: surface),
            contrast(text: secondaryText(for: tone), over: surface)
        )
    }

    /// The linear luminance behind the text once glass and protection are drawn.
    static func surfaceLuminance(
        tone: AdaptiveTextTone,
        background: CGFloat,
        protection: CGFloat
    ) -> CGFloat {
        var encoded = encodeSRGB(clamp(background))
        if tone == .dark {
            encoded *= (1 - glassTint)
        }
        let overlay: CGFloat = tone == .dark ? 1 : 0
        let amount = clamp(protection)
        encoded = (encoded * (1 - amount)) + (overlay * amount)
        return decodeSRGB(encoded)
    }

    static func contrast(text: TextColor, over surfaceLuminance: CGFloat) -> CGFloat {
        let surfaceEncoded = encodeSRGB(surfaceLuminance)
        let textEncoded = (text.value * text.opacity) + (surfaceEncoded * (1 - text.opacity))
        let textLuminance = decodeSRGB(textEncoded)
        let lighter = max(textLuminance, surfaceLuminance)
        let darker = min(textLuminance, surfaceLuminance)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// The contrast an appearance actually gives over a profile, region by
    /// region. Used by tests to check the policy's promise.
    static func minimumTextContrast(
        of appearance: AdaptiveGlassAppearance,
        over profile: BackdropLuminanceProfile
    ) -> CGFloat {
        let tone = appearance.textTone
        let protections: [BackdropRegion: CGFloat] = [
            .top: appearance.topProtectionOverlayOpacity,
            .center: appearance.centerProtectionOverlayOpacity,
            .bottom: appearance.bottomProtectionOverlayOpacity,
        ]
        return BackdropRegion.allCases.map { region in
            textContrast(
                tone: tone,
                background: background(of: profile[region], for: tone),
                protection: min(protections[region] ?? 0, maximumProtection)
            )
        }.min() ?? 0
    }

    private static func unprotectedContrast(
        _ tone: AdaptiveTextTone,
        _ profile: BackdropLuminanceProfile
    ) -> CGFloat {
        BackdropRegion.allCases.map {
            textContrast(tone: tone, background: background(of: profile[$0], for: tone), protection: 0)
        }.min() ?? 0
    }

    static func encodeSRGB(_ linear: CGFloat) -> CGFloat {
        let value = clamp(linear)
        return value <= 0.003_130_8 ? value * 12.92 : (1.055 * pow(value, 1 / 2.4)) - 0.055
    }

    static func decodeSRGB(_ encoded: CGFloat) -> CGFloat {
        let value = clamp(encoded)
        return value <= 0.040_45 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    private static func clamp(_ value: CGFloat) -> CGFloat {
        min(max(value, 0), 1)
    }

    private static func normalized(_ value: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
        guard upper > lower else { return 0 }
        return min(max((value - lower) / (upper - lower), 0), 1)
    }
}

// MARK: - Analyzer

struct AdaptiveContrastMeasurement: Sendable {
    let profile: BackdropLuminanceProfile
    let sourceSignature: String
    let sampleCount: Int
    let cacheHit: Bool
}

/// Measures what the preview actually shows: still images, posters and video
/// frames, always aspect-filled like the preview itself.
enum AdaptiveContrastAnalyzer {
    static let version = "adaptive-contrast-v5"

    private final class ProfileCache: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: BackdropLuminanceProfile] = [:]

        func profile(forKey key: String) -> BackdropLuminanceProfile? {
            lock.lock()
            defer { lock.unlock() }
            return storage[key]
        }

        func set(_ profile: BackdropLuminanceProfile, forKey key: String) {
            lock.lock()
            if storage.count > 256 { storage.removeAll() }
            storage[key] = profile
            lock.unlock()
        }

        func removeAll() {
            lock.lock()
            storage.removeAll()
            lock.unlock()
        }
    }

    private static let cache = ProfileCache()
    private static let signatureChunkSize = 256 * 1024
    static let pixelWidth = 144
    static let pixelHeight = 90

    static func clearCache() {
        cache.removeAll()
    }

    // MARK: Sources

    /// Measures a video or image file. Video frames are sampled across the
    /// whole duration and combined into one worst-case profile.
    static func measure(url: URL) async -> AdaptiveContrastMeasurement? {
        guard let signature = sourceSignature(for: url) else { return nil }
        if let cached = cache.profile(forKey: signature) {
            return AdaptiveContrastMeasurement(profile: cached, sourceSignature: signature,
                                               sampleCount: 0, cacheHit: true)
        }
        let frames: [CGImage]
        if let image = thumbnail(forImageAt: url) {
            frames = [image]
        } else {
            let asset = AVURLAsset(url: url)
            let duration = (try? await asset.load(.duration))?.seconds ?? 0
            frames = sampleVideoFrames(for: asset, duration: duration)
        }
        return store(frames: frames, signature: signature)
    }

    /// Synchronous variant for still images, which the preview draws as soon
    /// as they are selected: their appearance has to be ready at that moment.
    static func measureSynchronously(url: URL) -> AdaptiveContrastMeasurement? {
        guard let signature = sourceSignature(for: url) else { return nil }
        if let cached = cache.profile(forKey: signature) {
            return AdaptiveContrastMeasurement(profile: cached, sourceSignature: signature,
                                               sampleCount: 0, cacheHit: true)
        }
        let frames = thumbnail(forImageAt: url).map { [$0] }
            ?? sampleVideoFrames(for: AVURLAsset(url: url), duration: 0)
        return store(frames: frames, signature: signature)
    }

    private static func store(frames: [CGImage], signature: String) -> AdaptiveContrastMeasurement? {
        guard let profile = profile(for: frames) else { return nil }
        cache.set(profile, forKey: signature)
        return AdaptiveContrastMeasurement(profile: profile, sourceSignature: signature,
                                           sampleCount: frames.count, cacheHit: false)
    }

    static func profile(for image: NSImage) -> BackdropLuminanceProfile? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        return profile(for: cgImage)
    }

    static func profile(for image: CGImage) -> BackdropLuminanceProfile? {
        profile(for: [image])
    }

    static func profile(for images: [CGImage]) -> BackdropLuminanceProfile? {
        BackdropLuminanceProfile.worstCase(of: images.compactMap(frameProfile(for:)))
    }

    // MARK: Compatibility

    static func appearance(for cgImage: CGImage) -> AdaptiveGlassAppearance {
        appearance(for: [cgImage])
    }

    static func appearance(for frames: [CGImage]) -> AdaptiveGlassAppearance {
        profile(for: frames).map { AdaptiveContrastPolicy.appearance(for: $0) } ?? .safeFallback
    }

    /// Identifies a file's current contents cheaply enough to run on every
    /// selection: its identity, size and modification date, plus a hash of
    /// its first and last chunks. Replacing the file in place changes it.
    static func sourceSignature(for url: URL) -> String? {
        var hasher = SHA256()
        hasher.update(data: Data(version.utf8))

        guard url.isFileURL else {
            hasher.update(data: Data(url.absoluteString.utf8))
            return hexString(hasher.finalize())
        }

        guard let values = try? url.resourceValues(forKeys: [
            .isRegularFileKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .fileResourceIdentifierKey,
        ]), values.isRegularFile == true else {
            return nil
        }

        let size = UInt64(max(values.fileSize ?? 0, 0))
        let modificationDate = values.contentModificationDate?.timeIntervalSince1970 ?? 0
        let resourceID = values.fileResourceIdentifier.map(String.init(describing:)) ?? "none"
        hasher.update(data: Data("|\(url.standardizedFileURL.path)|size=\(size)|mtime=\(modificationDate)|id=\(resourceID)".utf8))

        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        if let first = try? handle.read(upToCount: signatureChunkSize), !first.isEmpty {
            hasher.update(data: first)
        }
        if size > UInt64(signatureChunkSize * 2) {
            try? handle.seek(toOffset: size - UInt64(signatureChunkSize))
            if let last = try? handle.read(upToCount: signatureChunkSize), !last.isEmpty {
                hasher.update(data: last)
            }
        }
        return hexString(hasher.finalize())
    }

    // MARK: Decoding

    private static func thumbnail(forImageAt url: URL) -> CGImage? {
        guard WallpaperMediaKind.forURL(url).isStaticImage
                || UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 512,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return thumbnail
        }
        return NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    private static func sampleVideoFrames(for asset: AVAsset, duration: Double) -> [CGImage] {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = NSSize(width: 512, height: 512)

        let fractions: [Double] = [0.0, 0.12, 0.30, 0.50, 0.70, 0.90]
        let seconds: [Double]
        if duration.isFinite, duration > 0.001 {
            seconds = fractions.map { min(max(duration * $0, 0), max(duration - 0.001, 0)) }
            // Nearby keyframes are as representative as exact frames and
            // decode far faster, which keeps the switch to a new wallpaper
            // prompt. The first frame stays exact: it is what appears first.
            let tolerance = CMTime(seconds: min(max(duration * 0.05, 0.1), 2.0), preferredTimescale: 600)
            generator.requestedTimeToleranceBefore = tolerance
            generator.requestedTimeToleranceAfter = tolerance
        } else {
            seconds = [0.0, 0.05, 0.20, 0.50]
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
        }

        var frames: [CGImage] = []
        var seenTimes = Set<Int64>()
        for second in seconds {
            let time = CMTime(seconds: second, preferredTimescale: 600)
            guard seenTimes.insert(time.value).inserted else { continue }
            if let image = try? generator.copyCGImage(at: time, actualTime: nil) {
                frames.append(image)
            }
        }

        // Some containers reject an exact zero timestamp even though they can
        // decode a nearby keyframe. Keep the first valid frame in that case.
        if frames.isEmpty {
            let fallbackTime = CMTime(seconds: 0.05, preferredTimescale: 600)
            if let image = try? generator.copyCGImage(at: fallbackTime, actualTime: nil) {
                frames.append(image)
            }
        }
        return frames
    }

    // MARK: Statistics

    private static func frameProfile(for image: CGImage) -> BackdropLuminanceProfile? {
        guard let pixels = aspectFilledPixels(from: image) else { return nil }
        func stats(_ region: BackdropRegion) -> BackdropRegionLuminance {
            luminanceStats(pixels: pixels, region: region.rectFromTop)
        }
        return BackdropLuminanceProfile(top: stats(.top), center: stats(.center), bottom: stats(.bottom))
    }

    /// Draws the image the way the preview does: scaled uniformly to cover
    /// the canvas and cropped symmetrically.
    private static func aspectFilledPixels(from cgImage: CGImage) -> [UInt8]? {
        let width = pixelWidth
        let height = pixelHeight
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard cgImage.width > 0, cgImage.height > 0,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: &pixels,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: width * 4,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        context.interpolationQuality = .medium
        // The preview draws over black; transparent pixels read as black.
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let scale = max(CGFloat(width) / CGFloat(cgImage.width), CGFloat(height) / CGFloat(cgImage.height))
        let rendered = CGSize(width: CGFloat(cgImage.width) * scale, height: CGFloat(cgImage.height) * scale)
        context.draw(cgImage, in: CGRect(
            x: (CGFloat(width) - rendered.width) / 2,
            y: (CGFloat(height) - rendered.height) / 2,
            width: rendered.width,
            height: rendered.height
        ))
        return pixels
    }

    private static func luminanceStats(pixels: [UInt8], region: CGRect) -> BackdropRegionLuminance {
        let width = pixelWidth
        let height = pixelHeight
        let minX = max(Int(CGFloat(width) * region.minX), 0)
        let maxX = min(Int(CGFloat(width) * region.maxX), width)
        // CGContext rows start at the bottom of the image.
        let minY = max(Int(CGFloat(height) * (1.0 - region.maxY)), 0)
        let maxY = min(Int(CGFloat(height) * (1.0 - region.minY)), height)
        guard minX < maxX, minY < maxY else { return .uniform(0) }

        var values: [CGFloat] = []
        values.reserveCapacity((maxX - minX) * (maxY - minY))
        for y in minY..<maxY {
            for x in minX..<maxX {
                let offset = ((y * width) + x) * 4
                let red = AdaptiveContrastPolicy.decodeSRGB(CGFloat(pixels[offset]) / 255.0)
                let green = AdaptiveContrastPolicy.decodeSRGB(CGFloat(pixels[offset + 1]) / 255.0)
                let blue = AdaptiveContrastPolicy.decodeSRGB(CGFloat(pixels[offset + 2]) / 255.0)
                values.append((0.2126 * red) + (0.7152 * green) + (0.0722 * blue))
            }
        }
        values.sort()
        let lowerQuartile = percentile(values, at: 0.25)
        let median = percentile(values, at: 0.50)
        let upperQuartile = percentile(values, at: 0.75)
        // Glass blurs what is behind it, so text meets roughly the local
        // average; weighting toward the quartile keeps a margin for the
        // darker (or brighter) parts it can still land on.
        return BackdropRegionLuminance(
            darkTextBackground: (lowerQuartile * 0.70) + (median * 0.30),
            lightTextBackground: (upperQuartile * 0.70) + (median * 0.30),
            spread: upperQuartile - lowerQuartile,
            mean: values.reduce(0, +) / CGFloat(values.count)
        )
    }

    private static func percentile(_ values: [CGFloat], at fraction: CGFloat) -> CGFloat {
        guard !values.isEmpty else { return 0 }
        let index = Int((CGFloat(values.count - 1) * min(max(fraction, 0), 1)).rounded())
        return values[min(max(index, 0), values.count - 1)]
    }

    private static func hexString(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
