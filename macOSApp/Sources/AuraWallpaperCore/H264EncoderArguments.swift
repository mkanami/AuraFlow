import Foundation

/// ffmpeg arguments for AuraFlow's H.264 output, encoded by the Mac's own
/// VideoToolbox encoder. Every Mac that runs AuraFlow has it, and it lets
/// the bundled ffmpeg go without x264 (so it is LGPL, not GPL).
///
/// On Apple Silicon VideoToolbox encodes at a constant quality. Measured on
/// downloaded 720p, 1080p and 4K wallpapers, quality 75 matched x264
/// `-preset slow -crf 17` in SSIM and quality 70 matched `-preset medium
/// -crf 19`, at a few times the speed and somewhat larger files. ffmpeg
/// built for Intel refuses that mode, so Intel Macs (and an app running
/// under Rosetta, which starts the Intel ffmpeg) get an average bitrate.
public enum H264EncoderArguments {
    public enum Purpose: Sendable, Equatable {
        /// A short, small catalog preview.
        case preview
        /// A compatible copy scaled to at most 1080p.
        case balanced
        /// A compatible copy at the source resolution.
        case quality
        /// A 60 fps blended copy at the source resolution.
        case frameBlend
    }

    /// The encoder is chosen when the app is built, matching the ffmpeg
    /// slice the app's own architecture starts.
    public static var constantQualityAvailable: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    public static func quality(for purpose: Purpose) -> Int {
        switch purpose {
        case .preview: return 50
        case .balanced: return 70
        case .quality, .frameBlend: return 75
        }
    }

    /// Bits per second for the bitrate mode. A known output size scales it;
    /// otherwise it covers the largest output the purpose allows.
    public static func bitrate(for purpose: Purpose, width: Int? = nil, height: Int? = nil,
                               framesPerSecond: Double? = nil) -> Int {
        let bitsPerPixel: Double
        let fallback: Int
        switch purpose {
        case .preview: bitsPerPixel = 0.1; fallback = 3_000_000
        case .balanced: bitsPerPixel = 0.2; fallback = 16_000_000
        case .quality: bitsPerPixel = 0.25; fallback = 40_000_000
        case .frameBlend: bitsPerPixel = 0.2; fallback = 60_000_000
        }
        guard let width, let height, width > 0, height > 0 else { return fallback }
        let fps = purpose == .frameBlend ? 60 : min(max(framesPerSecond ?? 30, 1), 120)
        let bits = Double(width * height) * fps * bitsPerPixel
        return Int(min(max(bits, 2_000_000), 120_000_000))
    }

    public static func arguments(
        for purpose: Purpose,
        width: Int? = nil,
        height: Int? = nil,
        framesPerSecond: Double? = nil,
        constantQuality: Bool = constantQualityAvailable
    ) -> [String] {
        // allow_sw keeps an older Intel Mac without a hardware encoder working.
        var args = ["-c:v", "h264_videotoolbox", "-allow_sw", "1", "-profile:v", "high"]
        if constantQuality {
            args += ["-q:v", String(quality(for: purpose))]
        } else {
            let bitrate = bitrate(for: purpose, width: width, height: height, framesPerSecond: framesPerSecond)
            args += ["-b:v", String(bitrate), "-maxrate", String(bitrate * 3 / 2), "-bufsize", String(bitrate * 2)]
        }
        return args
    }
}
