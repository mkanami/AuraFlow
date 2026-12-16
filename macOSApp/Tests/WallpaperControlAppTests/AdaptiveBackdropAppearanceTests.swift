import AppKit
import AVFoundation
import Combine
import Testing
@testable import WallpaperControlApp

// MARK: - Policy

@Test func adaptiveContrastPolicyKeepsTextReadableFromBlackToWhite() {
    for step in 0...100 {
        let luminance = CGFloat(step) / 100
        let profile = BackdropLuminanceProfile.uniform(luminance)
        let appearance = AdaptiveContrastPolicy.appearance(for: profile)
        let contrast = AdaptiveContrastPolicy.minimumTextContrast(of: appearance, over: profile)
        #expect(contrast >= AdaptiveContrastPolicy.targetContrast,
                "luminance \(luminance): \(appearance.textTone) text reaches only \(contrast):1")
        #expect(appearance.topProtectionOverlayOpacity <= AdaptiveContrastPolicy.maximumProtection)
        #expect(appearance.bottomProtectionOverlayOpacity <= AdaptiveContrastPolicy.maximumProtection)
    }
}

@Test func adaptiveContrastPolicyPicksDarkTextOnLightAndLightTextOnDarkWithoutHeavyBacking() {
    let light = AdaptiveContrastPolicy.appearance(for: .uniform(0.85))
    let dark = AdaptiveContrastPolicy.appearance(for: .uniform(0.02))

    #expect(light.textTone == .dark)
    #expect(dark.textTone == .light)
    // Neither extreme needs a protection wash; adding one is what made the
    // controls look washed out over light wallpapers.
    #expect(light.bottomProtectionOverlayOpacity == 0)
    #expect(dark.bottomProtectionOverlayOpacity == 0)
}

@Test func adaptiveContrastPolicyProtectsTheRegionThatNeedsIt() {
    // Light wallpaper with a darker band where the control panel sits.
    var profile = BackdropLuminanceProfile.uniform(0.80)
    profile.bottom = BackdropRegionLuminance(darkTextBackground: 0.12, lightTextBackground: 0.45,
                                             spread: 0.3, mean: 0.25)
    let appearance = AdaptiveContrastPolicy.appearance(for: profile)

    #expect(appearance.bottomProtectionOverlayOpacity > appearance.topProtectionOverlayOpacity)
    #expect(AdaptiveContrastPolicy.minimumTextContrast(of: appearance, over: profile) >= 4.5)
}

/// A mid-grey on which both tones need almost the same protection.
private func borderlineProfile() -> BackdropLuminanceProfile {
    let luminance = stride(from: 0.0, through: 1.0, by: 0.005).min { lhs, rhs in
        func gap(_ value: Double) -> CGFloat {
            let profile = BackdropLuminanceProfile.uniform(CGFloat(value))
            return abs(AdaptiveContrastPolicy.cost(of: .dark, for: profile)
                - AdaptiveContrastPolicy.cost(of: .light, for: profile))
        }
        return gap(lhs) < gap(rhs)
    } ?? 0.2
    let profile = BackdropLuminanceProfile.uniform(CGFloat(luminance))
    let gap = abs(AdaptiveContrastPolicy.cost(of: .dark, for: profile)
        - AdaptiveContrastPolicy.cost(of: .light, for: profile))
    #expect(gap < AdaptiveContrastPolicy.toneHysteresis)
    return profile
}

@Test func adaptiveContrastPolicyHysteresisHoldsABorderlineToneButNotAWrongOne() {
    let borderline = borderlineProfile()
    let fresh = AdaptiveContrastPolicy.preferredTone(for: borderline, previousTone: nil)
    let other: AdaptiveTextTone = fresh == .dark ? .light : .dark
    #expect(AdaptiveContrastPolicy.preferredTone(for: borderline, previousTone: other) == other)
    let held = AdaptiveContrastPolicy.appearance(for: borderline, previousTone: other)
    #expect(AdaptiveContrastPolicy.minimumTextContrast(of: held, over: borderline) >= 4.5)

    // A clearly light backdrop switches away from light text at once.
    #expect(AdaptiveContrastPolicy.preferredTone(for: .uniform(0.9), previousTone: .light) == .dark)
    #expect(AdaptiveContrastPolicy.preferredTone(for: .uniform(0.01), previousTone: .dark) == .light)
}

@Test func adaptiveContrastWorstCaseCoversEveryVideoFrame() throws {
    let bright = BackdropLuminanceProfile.uniform(0.9)
    let dim = BackdropLuminanceProfile.uniform(0.25)
    let combined = try #require(BackdropLuminanceProfile.worstCase(of: [bright, dim]))
    let appearance = AdaptiveContrastPolicy.appearance(for: combined)

    #expect(AdaptiveContrastPolicy.minimumTextContrast(of: appearance, over: bright) >= 4.5)
    #expect(AdaptiveContrastPolicy.minimumTextContrast(of: appearance, over: dim) >= 4.5)
}

// MARK: - Preview state

@MainActor
private func makePreviewModel(stillImages: [String: BackdropLuminanceProfile] = [:]) -> PreviewViewModel {
    PreviewViewModel(
        previewStateURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("adaptive-backdrop-\(UUID().uuidString).json"),
        stillImageMeasurer: { stillImages[$0.lastPathComponent] }
    )
}

/// Records every appearance the interface would draw, with whether the
/// video is visible at that moment.
@MainActor
private final class AppearanceRecorder {
    struct Entry {
        let videoVisible: Bool
        let appearance: AdaptiveGlassAppearance
    }

    private(set) var entries: [Entry] = []
    private var cancellable: AnyCancellable?
    var appearances: [AdaptiveGlassAppearance] { entries.map(\.appearance) }

    init(_ model: PreviewViewModel) {
        entries = [Entry(videoVisible: model.isPlayerReadyForDisplay, appearance: model.backdropAppearance)]
        // The model resolves visibility before it publishes the appearance,
        // so each entry pairs a new appearance with what it is drawn over.
        cancellable = model.$backdropAppearance.dropFirst().sink { [weak self, weak model] appearance in
            MainActor.assumeIsolated {
                guard let self, let model else { return }
                self.entries.append(Entry(videoVisible: model.isPlayerReadyForDisplay, appearance: appearance))
            }
        }
    }
}

@MainActor
@Test func switchingToALightVideoShowsItOnlyWithItsOwnAppearance() {
    let model = makePreviewModel()
    let darkVideo = URL(fileURLWithPath: "/tmp/dark.mp4")
    let lightVideo = URL(fileURLWithPath: "/tmp/light.mp4")
    let darkProfile = BackdropLuminanceProfile.uniform(0.02)
    let lightProfile = BackdropLuminanceProfile.uniform(0.86)
    let lightAppearance = AdaptiveContrastPolicy.appearance(for: lightProfile)

    model.selectPendingVideo(darkVideo)
    let darkToken = model.beginVideo()
    model.setVideoFrameAvailable(true)
    model.setVideoMeasurement(darkProfile, token: darkToken)
    #expect(model.isPlayerReadyForDisplay)
    #expect(model.backdropAppearance.textTone == .light)

    let recorder = AppearanceRecorder(model)
    model.selectPendingVideo(lightVideo)
    let lightToken = model.beginVideo()
    // A fast decoder: the first frame is ready before the measurement.
    model.setVideoFrameAvailable(true)
    #expect(!model.isPlayerReadyForDisplay)
    #expect(model.visibleBackdrop == .placeholder)
    #expect(model.backdropAppearance == .emptyState)

    // The old player's late result must not style the new video.
    model.setVideoMeasurement(darkProfile, token: darkToken)
    #expect(!model.isPlayerReadyForDisplay)
    #expect(model.backdropAppearance == .emptyState)

    model.setVideoMeasurement(lightProfile, token: lightToken)
    #expect(model.isPlayerReadyForDisplay)
    #expect(model.visibleBackdrop == .video(token: lightToken))
    #expect(model.backdropAppearance == lightAppearance)
    #expect(model.backdropAppearance.textTone == .dark)

    // Regression: no state between the placeholder and the measured light
    // appearance (the old code showed an unmeasured light-glass fallback first).
    #expect(recorder.appearances.dropFirst().filter { $0 != .emptyState }.allSatisfy { $0 == lightAppearance })
    #expect(recorder.appearances.last == lightAppearance)
}

@MainActor
@Test func aMeasurementThatArrivesFirstWaitsForTheFrame() {
    let model = makePreviewModel()
    model.selectPendingVideo(URL(fileURLWithPath: "/tmp/light.mp4"))
    let token = model.beginVideo()
    model.setVideoMeasurement(.uniform(0.86), token: token)
    #expect(!model.isPlayerReadyForDisplay)
    #expect(model.backdropAppearance == .emptyState)

    model.setVideoFrameAvailable(true)
    #expect(model.isPlayerReadyForDisplay)
    #expect(model.backdropAppearance.textTone == .dark)
}

@MainActor
@Test func aVideoThatCannotBeMeasuredHoldsTheCurrentAppearance() throws {
    let model = makePreviewModel()
    let image = try #require(makeSolidNSImage(white: 0.95))
    let posterURL = URL(string: "https://example.com/poster.jpg")!
    model.selectPendingVideo(URL(fileURLWithPath: "/tmp/light.mp4"))
    model.setPoster(url: posterURL, refererURL: nil, title: "Light")
    model.loadPosterIfNeeded()
    model.posterDidLoad(image, for: posterURL)
    #expect(model.visibleBackdrop == .poster(posterURL))
    let measuredPoster = model.backdropAppearance
    #expect(measuredPoster.textTone == .dark)

    // The decoded video waited past its deadline: it appears under the
    // poster's appearance, which is held rather than replaced by a guess.
    let token = model.beginVideo()
    model.setVideoFrameAvailable(true)
    model.revealVideoWithoutMeasurement(token: token)
    #expect(model.isPlayerReadyForDisplay)
    #expect(model.backdropAppearance == measuredPoster)

    // The late measurement still wins once it arrives.
    model.setVideoMeasurement(.uniform(0.02), token: token)
    #expect(model.backdropAppearance.textTone == .light)
}

@MainActor
@Test func aPosterAppearsTogetherWithItsMeasuredAppearance() throws {
    let model = makePreviewModel()
    let posterURL = URL(string: "https://example.com/light-poster.jpg")!
    let lightPoster = try #require(makeSolidNSImage(white: 0.95))
    model.selectPendingVideo(URL(fileURLWithPath: "/tmp/light.webm"))
    model.setPoster(url: posterURL, refererURL: nil, title: "Light")
    #expect(model.posterImage == nil)
    #expect(model.backdropAppearance == .emptyState)

    model.loadPosterIfNeeded()
    model.posterDidLoad(lightPoster, for: posterURL)
    #expect(model.posterImage === lightPoster)
    #expect(model.backdropAppearance.textTone == .dark)

    // A poster from an earlier request never replaces the current one.
    model.setPoster(url: URL(string: "https://example.com/other.jpg")!, refererURL: nil, title: "Other")
    model.posterDidLoad(lightPoster, for: posterURL)
    #expect(model.posterImage == nil)
    #expect(model.backdropAppearance == .emptyState)
}

@MainActor
@Test func toneHysteresisAppliesFromPosterToVideoOfTheSameWallpaperOnly() {
    let model = makePreviewModel()
    let borderline = borderlineProfile()
    let fresh = AdaptiveContrastPolicy.preferredTone(for: borderline, previousTone: nil)
    let other: AdaptiveTextTone = fresh == .dark ? .light : .dark
    let otherProfile = BackdropLuminanceProfile.uniform(other == .dark ? 0.9 : 0.01)

    let wallpaper = URL(fileURLWithPath: "/tmp/borderline.mp4")
    model.selectPendingVideo(wallpaper)
    var token = model.beginVideo()
    model.setVideoFrameAvailable(true)
    model.setVideoMeasurement(otherProfile, token: token)
    #expect(model.backdropAppearance.textTone == other)

    // Same wallpaper, re-prepared: the borderline measurement keeps the tone.
    token = model.beginVideo()
    model.setVideoFrameAvailable(true)
    model.setVideoMeasurement(borderline, token: token)
    #expect(model.backdropAppearance.textTone == other)

    // Another wallpaper gets a fresh decision.
    model.selectPendingVideo(URL(fileURLWithPath: "/tmp/another.mp4"))
    model.selectPendingVideo(wallpaper)
    token = model.beginVideo()
    model.setVideoFrameAvailable(true)
    model.setVideoMeasurement(borderline, token: token)
    #expect(model.backdropAppearance.textTone == fresh)
}

@MainActor
@Test func aStillImageIsStyledInTheSameUpdateThatSelectsIt() {
    let model = makePreviewModel(stillImages: ["light.png": .uniform(0.9), "dark.png": .uniform(0.02)])
    model.selectPendingVideo(URL(fileURLWithPath: "/tmp/dark.png"))
    #expect(model.visibleBackdrop == .stillImage(URL(fileURLWithPath: "/tmp/dark.png")))
    #expect(model.backdropAppearance.textTone == .light)

    let recorder = AppearanceRecorder(model)
    model.selectPendingVideo(URL(fileURLWithPath: "/tmp/light.png"))
    #expect(model.backdropAppearance.textTone == .dark)
    #expect(recorder.appearances.count == 2)
}

// MARK: - Real media through the application model

@MainActor
@Test func switchingFromADarkToALightVideoNeverShowsTheLightVideoUnderAnotherAppearance() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("adaptive-video-switch-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let darkURL = root.appendingPathComponent("dark.mp4")
    let lightURL = root.appendingPathComponent("light.mp4")
    try await writeGrayVideo(value: 12, to: darkURL)
    try await writeGrayVideo(value: 240, to: lightURL)

    let viewModel = AppViewModel(controller: MockNativeWallpaperController(), appSupportDirectoryURL: root)
    viewModel.selectLocalVideoForPreview(darkURL)
    viewModel.previewReadyForDisplayDidChange(player: viewModel.previewPlayer, isReady: true)
    try await waitUntil { viewModel.isPreviewReadyForDisplay }
    #expect(viewModel.adaptiveGlassAppearance.textTone == .light)

    let recorder = AppearanceRecorder(viewModel.previewViewModel)

    viewModel.selectLocalVideoForPreview(lightURL)
    viewModel.previewReadyForDisplayDidChange(player: viewModel.previewPlayer, isReady: true)
    // Until the light video is measured it stays hidden behind the dark
    // placeholder, and the interface keeps light text for that placeholder.
    if !viewModel.isPreviewReadyForDisplay {
        #expect(viewModel.adaptiveGlassAppearance == .emptyState)
    }

    try await waitUntil { viewModel.isPreviewReadyForDisplay }
    let measured = try #require(await AdaptiveContrastAnalyzer.measure(url: lightURL))
    let expected = AdaptiveContrastPolicy.appearance(for: measured.profile)
    #expect(viewModel.adaptiveGlassAppearance == expected)
    #expect(expected.textTone == .dark)
    #expect(AdaptiveContrastPolicy.minimumTextContrast(of: expected, over: measured.profile) >= 4.5)
    // Every appearance drawn over the visible light video is its own.
    for entry in recorder.entries.dropFirst() where entry.videoVisible {
        #expect(entry.appearance == expected)
    }
    #expect(recorder.entries.dropFirst().allSatisfy { $0.appearance == .emptyState || $0.appearance == expected })
}

// MARK: - Helpers

@MainActor
private func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        guard Date() < deadline else {
            Issue.record("Timed out waiting for the preview")
            return
        }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
}

private func makeSolidNSImage(white: CGFloat) -> NSImage? {
    let image = NSImage(size: NSSize(width: 32, height: 20))
    image.lockFocus()
    NSColor(white: white, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: 32, height: 20).fill()
    image.unlockFocus()
    return image
}

private func writeGrayVideo(value: UInt8, to url: URL) async throws {
    let width = 64
    let height = 40
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32ARGB),
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height,
    ])
    writer.add(input)
    #expect(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    for frameIndex in 0..<6 {
        while !input.isReadyForMoreMediaData {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32ARGB, nil, &pixelBuffer)
        let frame = try #require(pixelBuffer)
        CVPixelBufferLockBaseAddress(frame, [])
        if let base = CVPixelBufferGetBaseAddress(frame) {
            let bytesPerRow = CVPixelBufferGetBytesPerRow(frame)
            let pixels = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<height {
                for x in 0..<width {
                    let offset = y * bytesPerRow + x * 4
                    pixels[offset] = 0xFF
                    pixels[offset + 1] = value
                    pixels[offset + 2] = value
                    pixels[offset + 3] = value
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(frame, [])
        #expect(adaptor.append(frame, withPresentationTime: CMTime(value: CMTimeValue(frameIndex), timescale: 10)))
    }
    input.markAsFinished()
    await writer.finishWriting()
    #expect(writer.status == .completed)
}
