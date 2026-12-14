import AuraWallpaperCore
import Foundation
import Testing

/// AuraFlow's bundled ffmpeg has no x264: every H.264 it writes goes through
/// VideoToolbox, at a constant quality on Apple Silicon and at a bitrate on
/// Intel, where ffmpeg refuses -q:v.
struct H264EncoderArgumentsTests {
    private let purposes: [H264EncoderArguments.Purpose] = [.preview, .balanced, .quality, .frameBlend]

    @Test
    func everyPurposeUsesTheMacsOwnEncoderAndNeverX264() {
        for purpose in purposes {
            for constantQuality in [true, false] {
                let args = H264EncoderArguments.arguments(for: purpose, constantQuality: constantQuality)
                #expect(args.starts(with: ["-c:v", "h264_videotoolbox"]))
                #expect(!args.contains("libx264") && !args.contains("-crf") && !args.contains("-preset"))
                #expect(args.contains("-allow_sw"), "An Intel Mac without a hardware encoder must still convert")
            }
        }
    }

    @Test
    func appleSiliconUsesTheMeasuredQualities() {
        func q(_ purpose: H264EncoderArguments.Purpose) -> String? {
            let args = H264EncoderArguments.arguments(for: purpose, constantQuality: true)
            #expect(!args.contains("-b:v"))
            return args.firstIndex(of: "-q:v").map { args[$0 + 1] }
        }
        #expect(q(.quality) == "75")
        #expect(q(.frameBlend) == "75")
        #expect(q(.balanced) == "70")
        #expect(q(.preview) == "50")
    }

    @Test
    func intelUsesABitrateBecauseItsFFmpegRefusesConstantQuality() {
        for purpose in purposes {
            let args = H264EncoderArguments.arguments(for: purpose, constantQuality: false)
            #expect(!args.contains("-q:v"))
            let bitrate = try? #require(args.firstIndex(of: "-b:v").flatMap { Int(args[$0 + 1]) })
            #expect((bitrate ?? 0) >= 2_000_000)
        }
    }

    @Test
    func aKnownSizeScalesTheBitrateWithinBounds() {
        let hd = H264EncoderArguments.bitrate(for: .frameBlend, width: 1920, height: 1080)
        let uhd = H264EncoderArguments.bitrate(for: .frameBlend, width: 3840, height: 2160)
        #expect(hd < uhd)
        #expect(uhd <= 120_000_000)
        #expect(H264EncoderArguments.bitrate(for: .preview, width: 16, height: 16) == 2_000_000)
        #expect(H264EncoderArguments.bitrate(for: .quality) == 40_000_000)
    }

    @Test
    func theModeFollowsTheArchitectureTheAppWasBuiltFor() {
        #if arch(arm64)
        #expect(H264EncoderArguments.constantQualityAvailable)
        #else
        #expect(!H264EncoderArguments.constantQualityAvailable)
        #endif
    }
}
