import AuraTerminalWallpaperCore
import Testing
import AVFoundation
import AppKit
@testable import WallpaperControlApp

private func writeTinyGIF(to url: URL) throws {
    let bytes: [UInt8] = [
        0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x01, 0x00,
        0x01, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00,
        0xFF, 0xFF, 0xFF, 0x21, 0xF9, 0x04, 0x01, 0x00,
        0x00, 0x00, 0x00, 0x2C, 0x00, 0x00, 0x00, 0x00,
        0x01, 0x00, 0x01, 0x00, 0x00, 0x02, 0x02, 0x44,
        0x01, 0x00, 0x3B,
    ]
    try Data(bytes).write(to: url, options: .atomic)
}

private func solidImage(width: Int, height: Int, value: UInt8) -> CGImage {
    let bytesPerPixel = 4
    let bytesPerRow = width * bytesPerPixel
    var pixels = [UInt8](repeating: value, count: width * height * bytesPerPixel)

    for index in stride(from: 3, to: pixels.count, by: 4) {
        pixels[index] = 255
    }

    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(
        data: &pixels,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    return context.makeImage()!
}

private func horizontalSplitImage(
    width: Int,
    height: Int,
    topValue: UInt8,
    bottomValue: UInt8
) -> CGImage {
    let bytesPerPixel = 4
    let bytesPerRow = width * bytesPerPixel
    var pixels = [UInt8](repeating: 0, count: width * height * bytesPerPixel)

    for y in 0..<height {
        let value = y < height / 2 ? bottomValue : topValue
        for x in 0..<width {
            let offset = ((y * width) + x) * bytesPerPixel
            pixels[offset] = value
            pixels[offset + 1] = value
            pixels[offset + 2] = value
            pixels[offset + 3] = 255
        }
    }

    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(
        data: &pixels,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    return context.makeImage()!
}

private func solidColorImage(
    width: Int,
    height: Int,
    red: UInt8,
    green: UInt8,
    blue: UInt8
) -> CGImage {
    let bytesPerPixel = 4
    let bytesPerRow = width * bytesPerPixel
    var pixels = [UInt8](repeating: 0, count: width * height * bytesPerPixel)

    for y in 0..<height {
        for x in 0..<width {
            let offset = ((y * width) + x) * bytesPerPixel
            pixels[offset] = red
            pixels[offset + 1] = green
            pixels[offset + 2] = blue
            pixels[offset + 3] = 255
        }
    }

    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(
        data: &pixels,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    return context.makeImage()!
}

private func patternedImage(
    width: Int,
    height: Int,
    colorAt: (Int, Int) -> (UInt8, UInt8, UInt8)
) -> CGImage {
    let bytesPerPixel = 4
    let bytesPerRow = width * bytesPerPixel
    var pixels = [UInt8](repeating: 0, count: width * height * bytesPerPixel)

    for y in 0..<height {
        for x in 0..<width {
            let (red, green, blue) = colorAt(x, y)
            let offset = ((y * width) + x) * bytesPerPixel
            pixels[offset] = red
            pixels[offset + 1] = green
            pixels[offset + 2] = blue
            pixels[offset + 3] = 255
        }
    }

    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(
        data: &pixels,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    return context.makeImage()!
}

private func pngData(for image: CGImage) -> Data {
    NSBitmapImageRep(cgImage: image)
        .representation(using: .png, properties: [:])!
}

@Test func catalogOriginHeaderValueIncludesSchemeAndHost() {
    let url = URL(string: "https://moewalls.com/anime/neon-ruins-live-wallpaper/")!
    #expect(catalogOriginHeaderValue(for: url) == "https://moewalls.com")
}

@Test func catalogOriginHeaderValuePreservesExplicitPort() {
    let url = URL(string: "http://localhost:8080/path")!
    #expect(catalogOriginHeaderValue(for: url) == "http://localhost:8080")
}

@Test func bundledToolExecutableResolvesFromResourcesBin() throws {
    let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("auraflow-bundled-bin-\(UUID().uuidString)", isDirectory: true)
    let binDirectory = tempRoot.appendingPathComponent("bin", isDirectory: true)
    try FileManager.default.createDirectory(at: binDirectory, withIntermediateDirectories: true)

    let ffmpegURL = binDirectory.appendingPathComponent("ffmpeg")
    try "#!/bin/sh\nexit 0\n".data(using: .utf8)!.write(to: ffmpegURL, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ffmpegURL.path)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    #expect(auraFlowBundledToolExecutable(named: "ffmpeg", resourcesURL: tempRoot) == ffmpegURL.path)
}

@MainActor
@Test func av1InsideMP4IsConvertedWhenHardwareDecodeIsUnavailable() async throws {
    let optimizer = VideoOptimizer()
    guard !optimizer.supportsHardwareAV1Decode() else { return }

    let ffmpegCandidates = [
        "/opt/homebrew/bin/ffmpeg",
        "/usr/local/bin/ffmpeg",
    ]
    guard let ffmpeg = ffmpegCandidates.first(where: {
        FileManager.default.isExecutableFile(atPath: $0)
    }) else { return }

    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("auraflow-av1-regression-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let sourceURL = root.appendingPathComponent("av1-inside-mp4.mp4")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: ffmpeg)
    process.arguments = [
        "-y", "-hide_banner", "-loglevel", "error",
        "-f", "lavfi", "-i", "color=c=blue:s=320x180:r=6",
        "-t", "0.5", "-an", "-c:v", "libaom-av1",
        "-cpu-used", "8", "-crf", "45", "-pix_fmt", "yuv420p",
        "-movflags", "+faststart", sourceURL.path,
    ]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { return }

    #expect(await optimizer.requiresMandatoryCompatibility(inputURL: sourceURL))

    let result = try await optimizer.optimizeIfNeeded(
        inputURL: sourceURL,
        settings: VideoOptimizationSettings(
            enabled: true,
            allowAV1PassthroughOnHardwareDecode: true,
            transcodeH264ToHEVC: false,
            forceSoftwareAV1Encode: false,
            profile: .balanced
        ),
        progress: { _ in }
    )
    defer { try? FileManager.default.removeItem(at: result.outputURL) }

    #expect(result.outputURL.standardizedFileURL != sourceURL.standardizedFileURL)
    #expect(!(await optimizer.requiresMandatoryCompatibility(inputURL: result.outputURL)))
}

@MainActor
@Test func previewSetsPlayerWhenVideoSelected() throws {
    let controller = MockNativeWallpaperController()
    let viewModel = AppViewModel(controller: controller)

    let tempURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("preview-test.mp4")
    FileManager.default.createFile(atPath: tempURL.path, contents: Data(), attributes: nil)
    defer {
        try? FileManager.default.removeItem(at: tempURL)
    }
    viewModel.selectLocalVideoForPreview(tempURL)

    #expect(viewModel.previewPlayer != nil)
    #expect(viewModel.previewPlayer?.currentItem != nil)
}

@MainActor
@Test func removeCancelsBackgroundLockScreenMediaWarmUp() async throws {
    let controller = MockNativeWallpaperController()
    controller.prepareLockScreenMediaDelay = 30_000_000_000
    let viewModel = AppViewModel(controller: controller)
    let sourceURL = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("remove-cancels-lock-warm-up-\(UUID().uuidString).png")
    FileManager.default.createFile(
        atPath: sourceURL.path,
        contents: Data([0])
    )
    defer { try? FileManager.default.removeItem(at: sourceURL) }

    viewModel.selectLocalVideoForPreview(sourceURL)
    for _ in 0..<40 {
        if controller.prepareLockScreenMediaCallCount == 1 { break }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(controller.prepareLockScreenMediaCallCount == 1)

    let removalStartedAt = Date()
    viewModel.clearWallpaper()
    for _ in 0..<40 {
        if controller.clearCallCount == 1,
           !viewModel.isLifecycleBusy {
            break
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }

    #expect(controller.clearCallCount == 1)
    #expect(controller.prepareLockScreenMediaCancellationCount == 1)
    // CI runs the full Swift Testing suite concurrently, so scheduler pressure
    // can add more than a second even though the 30-second warm-up was
    // cancelled correctly. Keep the assertion focused on prompt cancellation.
    #expect(Date().timeIntervalSince(removalStartedAt) < 2.0)
}

@MainActor
@Test func startKeepsBackgroundLockScreenMediaWarmUp() async throws {
    let controller = MockNativeWallpaperController()
    controller.prepareLockScreenMediaDelay = 30_000_000_000
    let viewModel = AppViewModel(controller: controller)
    let sourceURL = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("start-cancels-lock-warm-up-\(UUID().uuidString).png")
    FileManager.default.createFile(
        atPath: sourceURL.path,
        contents: Data([0])
    )
    defer { try? FileManager.default.removeItem(at: sourceURL) }

    viewModel.selectLocalVideoForPreview(sourceURL)
    for _ in 0..<40 {
        if controller.prepareLockScreenMediaCallCount == 1 { break }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(controller.prepareLockScreenMediaCallCount == 1)

    let startBeganAt = Date()
    viewModel.start()
    for _ in 0..<40 {
        if controller.startCallCount == 1,
           !viewModel.isLifecycleBusy {
            break
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }

    #expect(controller.startCallCount == 1)
    #expect(controller.prepareLockScreenMediaCancellationCount == 0)
    #expect(Date().timeIntervalSince(startBeganAt) < 2.0)
}

@MainActor
@Test func defaultTestAppSupportDoesNotUseTheUserProfile() {
    let viewModel = AppViewModel(controller: MockNativeWallpaperController())
    let userAppSupport = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/AuraFlow", isDirectory: true)

    #expect(viewModel.appSupportDirectoryURLForTesting != userAppSupport)
}

@MainActor
@Test func localVideoSelectionStaysInPreviewUntilStart() throws {
    let controller = MockNativeWallpaperController()
    let viewModel = AppViewModel(controller: controller)

    let tempURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("local-preview-only.mp4")
    FileManager.default.createFile(atPath: tempURL.path, contents: Data(), attributes: nil)
    defer {
        try? FileManager.default.removeItem(at: tempURL)
    }

    viewModel.selectLocalVideoForPreview(tempURL)

    #expect(viewModel.previewPlayer != nil)
    #expect(viewModel.previewPlayer?.currentItem != nil)
    #expect(controller.lastConfiguredVideoURL == nil)
    #expect(controller.startCallCount == 0)
    #expect(viewModel.isRunning == false)
}

@MainActor
@Test func lockScreenToggleCanBeEnabledFromPreviewBeforeStart() throws {
    let controller = MockNativeWallpaperController()
    let viewModel = AppViewModel(controller: controller)
    let tempURL = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("lock-screen-preview-toggle.mp4")
    FileManager.default.createFile(
        atPath: tempURL.path,
        contents: Data(),
        attributes: nil
    )
    defer { try? FileManager.default.removeItem(at: tempURL) }

    #expect(viewModel.canToggleShowOnLockScreen)
    viewModel.selectLocalVideoForPreview(tempURL)

    #expect(viewModel.canToggleShowOnLockScreen)
    #expect(viewModel.canPreviewLockScreen == false)
}

@MainActor
@Test func lockScreenApplySkipsOptionalOptimizationForNativeVideo() async throws {
    let controller = MockNativeWallpaperController()
    let suiteName = "AppViewModelTests.lock-screen-skips-optimization"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    let optimizationStore = VideoOptimizationStore(defaults: defaults)
    optimizationStore.save(
        VideoOptimizationSettings(
            enabled: true,
            allowAV1PassthroughOnHardwareDecode: true,
            transcodeH264ToHEVC: true,
            forceSoftwareAV1Encode: false,
            profile: .quality
        )
    )
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let viewModel = AppViewModel(
        controller: controller,
        optimizationStore: optimizationStore
    )
    let sourceURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("lock-screen-native-source-(UUID().uuidString).mp4")
    FileManager.default.createFile(
        atPath: sourceURL.path,
        contents: Data(),
        attributes: nil
    )
    defer { try? FileManager.default.removeItem(at: sourceURL) }

    viewModel.selectLocalVideoForPreview(sourceURL)
    viewModel.applyLockScreenOnly()

    for _ in 0..<40 {
        if controller.lockCallCount == 1 { break }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(controller.lockCallCount == 1)
    #expect(viewModel.alertMessage == nil)
}

@MainActor
@Test func lastWallpaperPreviewSurvivesRestartAndRemove() async throws {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("preview-state-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let videoURL = root.appendingPathComponent("last-wallpaper.mp4")
    FileManager.default.createFile(atPath: videoURL.path, contents: Data([1, 2, 3]))
    let previewStateURL = root.appendingPathComponent("last_preview.json")

    let firstViewModel = AppViewModel(
        controller: MockNativeWallpaperController(),
        appSupportDirectoryURL: root,
        previewStateURL: previewStateURL
    )
    firstViewModel.selectLocalVideoForPreview(videoURL)

    let restartedController = MockNativeWallpaperController()
    let restartedViewModel = AppViewModel(
        controller: restartedController,
        appSupportDirectoryURL: root,
        previewStateURL: previewStateURL
    )

    #expect(restartedViewModel.currentVideoURL == videoURL.standardizedFileURL)
    #expect(restartedViewModel.previewPlayer?.currentItem != nil)

    restartedViewModel.clearWallpaper()
    for _ in 0..<20 {
        if restartedController.clearCallCount == 1 && !restartedViewModel.isBusy {
            break
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(restartedController.clearCallCount == 1)
    #expect(restartedViewModel.currentVideoURL == videoURL.standardizedFileURL)
    #expect(restartedViewModel.previewPlayer?.currentItem != nil)
}

@MainActor
@Test func downloadedPendingPreviewSurvivesRestartWithAnOlderAppliedWallpaper() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("downloaded-preview-restart-\(UUID().uuidString)", isDirectory: true)
    let downloadedDirectory = root
        .appendingPathComponent("Catalog", isDirectory: true)
        .appendingPathComponent("Downloaded Wallpapers", isDirectory: true)
    try FileManager.default.createDirectory(
        at: downloadedDirectory,
        withIntermediateDirectories: true
    )
    defer { try? FileManager.default.removeItem(at: root) }

    let appliedURL = downloadedDirectory.appendingPathComponent("applied.mp4")
    let downloadedURL = downloadedDirectory.appendingPathComponent("downloaded.mp4")
    try Data([1, 2, 3]).write(to: appliedURL, options: .atomic)
    try Data([4, 5, 6]).write(to: downloadedURL, options: .atomic)

    let runtimeStore = WallpaperRuntimeStore(appSupportURL: root)
    try runtimeStore.saveConfig(
        ControlConfig(video_path: appliedURL.path, playback_speed: 1.0)
    )
    let previewStateURL = root.appendingPathComponent("last_preview.json")
    let firstController = MockNativeWallpaperController()
    firstController.configuredVideoURL = appliedURL
    let firstViewModel = AppViewModel(
        controller: firstController,
        appSupportDirectoryURL: root,
        previewStateURL: previewStateURL
    )
    let wallpaper = CatalogWallpaper(
        id: "downloaded-preview-restart",
        title: "Downloaded Preview Restart",
        category: "Anime",
        attribution: "Fixture",
        previewImageURL: nil,
        sourcePageURL: URL(string: "https://example.com/downloaded-preview-restart"),
        sources: [
            CatalogVideoSource(
                url: URL(string: "https://example.com/downloaded-preview-restart.mp4")!,
                width: 1920,
                height: 1080
            )
        ]
    )

    firstViewModel.stageCatalogWallpaperForPreview(
        wallpaper,
        localURL: downloadedURL
    )
    #expect(firstViewModel.currentVideoURL == downloadedURL.standardizedFileURL)
    #expect(firstViewModel.previewViewModel.loadSavedSeed()?.is_pending == true)

    let restartedController = MockNativeWallpaperController()
    restartedController.configuredVideoURL = appliedURL
    let restartedViewModel = AppViewModel(
        controller: restartedController,
        appSupportDirectoryURL: root,
        previewStateURL: previewStateURL
    )

    #expect(restartedViewModel.currentVideoURL == downloadedURL.standardizedFileURL)
    await restartedViewModel.loadStatus()
    #expect(restartedViewModel.currentVideoURL == downloadedURL.standardizedFileURL)

    let legacyPreviewState = """
    {"video_path":\(String(reflecting: downloadedURL.path)),"playback_speed":1.0,"scale_mode":"fill"}
    """
    try #require(legacyPreviewState.data(using: .utf8))
        .write(to: previewStateURL, options: .atomic)
    let legacyRestartedController = MockNativeWallpaperController()
    legacyRestartedController.configuredVideoURL = appliedURL
    let legacyRestartedViewModel = AppViewModel(
        controller: legacyRestartedController,
        appSupportDirectoryURL: root,
        previewStateURL: previewStateURL
    )
    #expect(legacyRestartedViewModel.currentVideoURL == downloadedURL.standardizedFileURL)
}

@MainActor
@Test func firstLaunchWithoutWallpaperKeepsPreviewEmpty() {
    let previewStateURL = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("missing-preview-\(UUID().uuidString).json")
    let viewModel = AppViewModel(
        controller: MockNativeWallpaperController(),
        appSupportDirectoryURL: previewStateURL.deletingLastPathComponent(),
        previewStateURL: previewStateURL
    )

    #expect(viewModel.currentVideoURL == nil)
    #expect(viewModel.previewPlayer == nil)
}

@MainActor
@Test func lockOnlyStatusReloadsPreviewChangedByAnotherAppInstance() async throws {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("lock-only-preview-refresh-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let firstURL = root.appendingPathComponent("first.mp4")
    let latestURL = root.appendingPathComponent("latest.mp4")
    FileManager.default.createFile(atPath: firstURL.path, contents: Data([1]), attributes: nil)
    FileManager.default.createFile(atPath: latestURL.path, contents: Data([2]), attributes: nil)
    let previewStateURL = root.appendingPathComponent("last_preview.json")

    let viewModel = AppViewModel(
        controller: MockNativeWallpaperController(),
        appSupportDirectoryURL: root,
        previewStateURL: previewStateURL
    )
    viewModel.selectLocalVideoForPreview(firstURL)

    let controller = MockNativeWallpaperController()
    controller.statusRunning = false
    controller.statusPaused = false
    controller.statusLockScreenOnly = true
    controller.statusHealth = DaemonHealth(
        available: true,
        fresh: true,
        suspicious: false,
        reason: "lock-screen-only"
    )
    let refreshedViewModel = AppViewModel(
        controller: controller,
        appSupportDirectoryURL: root,
        previewStateURL: previewStateURL
    )
    #expect(refreshedViewModel.currentVideoURL == firstURL.standardizedFileURL)

    let externalPreview = """
    {"video_path":\(String(reflecting: latestURL.path)),"playback_speed":1.0,"scale_mode":"fill"}
    """
    try #require(externalPreview.data(using: .utf8))
        .write(to: previewStateURL, options: .atomic)

    await refreshedViewModel.loadStatus()

    #expect(refreshedViewModel.currentVideoURL == latestURL.standardizedFileURL)
    let playerAsset = try #require(refreshedViewModel.previewPlayer?.currentItem?.asset as? AVURLAsset)
    #expect(playerAsset.url.standardizedFileURL == latestURL.standardizedFileURL)
}

@MainActor
@Test func loadStatusAppliesStatusAfterLockScreenSync() async throws {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("status-after-lock-sync-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let beforeURL = root.appendingPathComponent("before.mp4")
    let afterURL = root.appendingPathComponent("after.mp4")
    FileManager.default.createFile(atPath: beforeURL.path, contents: Data([1]), attributes: nil)
    FileManager.default.createFile(atPath: afterURL.path, contents: Data([2]), attributes: nil)

    let controller = MockNativeWallpaperController()
    controller.configuredVideoURL = beforeURL
    controller.statusAfterSyncVideoURL = afterURL
    let viewModel = AppViewModel(controller: controller)

    await viewModel.loadStatus()

    #expect(controller.syncLockScreenCallCount == 1)
    #expect(viewModel.currentVideoURL == afterURL.standardizedFileURL)
}

@MainActor
@Test func localVideoSelectionReplacesTheRunningWallpaperInOneStep() async throws {
    let controller = MockNativeWallpaperController()
    let defaults = UserDefaults(suiteName: "AppViewModelTests.local-preview-start")!
    defaults.removePersistentDomain(forName: "AppViewModelTests.local-preview-start")
    let optimizationStore = VideoOptimizationStore(defaults: defaults)
    optimizationStore.save(
        VideoOptimizationSettings(
            enabled: false,
            allowAV1PassthroughOnHardwareDecode: true,
            transcodeH264ToHEVC: true,
            forceSoftwareAV1Encode: false,
            profile: .quality
        )
    )
    let viewModel = AppViewModel(controller: controller, optimizationStore: optimizationStore)

    let firstURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("local-preview-first.mp4")
    let secondURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("local-preview-second.mp4")
    FileManager.default.createFile(atPath: firstURL.path, contents: Data(), attributes: nil)
    FileManager.default.createFile(atPath: secondURL.path, contents: Data(), attributes: nil)
    defer {
        try? FileManager.default.removeItem(at: firstURL)
        try? FileManager.default.removeItem(at: secondURL)
    }

    viewModel.selectLocalVideoForPreview(firstURL)
    let firstPreviewPlayer = try #require(viewModel.previewPlayer)
    viewModel.start()

    for _ in 0..<20 {
        if controller.lastConfiguredVideoURL == firstURL && controller.startCallCount == 1 && viewModel.isRunning {
            break
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(controller.lastConfiguredVideoURL == firstURL)
    #expect(controller.startCallCount == 1)
    #expect(viewModel.isRunning)
    #expect(viewModel.previewPlayer === firstPreviewPlayer)

    viewModel.selectLocalVideoForPreview(secondURL)

    #expect(controller.lastConfiguredVideoURL == firstURL)
    #expect(controller.startCallCount == 1)
    #expect(viewModel.isRunning)
    #expect(viewModel.currentVideoURL == secondURL.standardizedFileURL)
    // A different wallpaper in the preview replaces the running one in one
    // step: no Remove, and the Desktop keeps playing until Apply.
    #expect(viewModel.isPreviewingReplacement)
    #expect(viewModel.mainPrimaryAction == .apply)
    #expect(viewModel.canPerformMainPrimaryAction)
    #expect(viewModel.canApplyLockScreenOnly)
    #expect(controller.clearCallCount == 0)

    viewModel.performMainPrimaryAction()
    for _ in 0..<40 {
        if controller.startCallCount == 2 && !viewModel.isLifecycleBusy { break }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(controller.lastConfiguredVideoURL == secondURL)
    #expect(controller.startCallCount == 2)
    #expect(controller.clearCallCount == 0)
    #expect(viewModel.isRunning)
    #expect(viewModel.isPreviewingReplacement == false)
    #expect(viewModel.mainPrimaryAction == .pause)
    #expect(viewModel.canStart == false)
}

@MainActor
@Test func localWallpaperSelectionStoresSeparateCopyAndKeepsOriginal() async throws {
    let controller = MockNativeWallpaperController()
    let viewModel = AppViewModel(controller: controller)
    let sourceURL = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("local-import-\(UUID().uuidString).mp4")
    FileManager.default.createFile(
        atPath: sourceURL.path,
        contents: Data("original-wallpaper".utf8),
        attributes: nil
    )

    var importedWallpaper: DownloadedCatalogWallpaper?
    defer {
        try? FileManager.default.removeItem(at: sourceURL)
        if let importedWallpaper {
            try? FileManager.default.removeItem(at: importedWallpaper.localURL)
            if let previewURL = importedWallpaper.localPreviewURL {
                try? FileManager.default.removeItem(at: previewURL)
            }
        }

        let manifestURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AuraFlow/Catalog/downloaded-catalog.json")
        if let data = try? Data(contentsOf: manifestURL),
           var entries = try? JSONDecoder().decode([DownloadedCatalogWallpaper].self, from: data) {
            entries.removeAll {
                $0.sourcePageURL?.standardizedFileURL.path == sourceURL.standardizedFileURL.path
            }
            if let updatedData = try? JSONEncoder().encode(entries) {
                try? updatedData.write(to: manifestURL, options: .atomic)
            }
        }
    }

    viewModel.selectLocalVideoForPreview(sourceURL)

    for _ in 0..<80 {
        importedWallpaper = viewModel.downloadedCatalogWallpapers.first {
            $0.sourcePageURL?.standardizedFileURL.path == sourceURL.standardizedFileURL.path
        }
        if importedWallpaper != nil {
            break
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    let imported = try #require(importedWallpaper)
    #expect(imported.localURL.standardizedFileURL.path != sourceURL.standardizedFileURL.path)
    #expect(FileManager.default.fileExists(atPath: sourceURL.path))
    #expect(FileManager.default.fileExists(atPath: imported.localURL.path))
    #expect(imported.attribution == "This Mac")
}

@MainActor
@Test func legacyDownloadedWallpaperMigrationRemapsSavedRuntimePaths() throws {
    let appSupportURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("auraflow-runtime-path-migration-\(UUID().uuidString)")
    let catalogURL = appSupportURL.appendingPathComponent("Catalog", isDirectory: true)
    try FileManager.default.createDirectory(at: catalogURL, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: appSupportURL) }

    let legacyURL = catalogURL.appendingPathComponent("legacy-runtime.mp4")
    try Data("legacy-wallpaper".utf8).write(to: legacyURL, options: .atomic)
    let wallpaper = DownloadedCatalogWallpaper(
        id: "legacy-runtime",
        wallpaperID: "legacy-runtime",
        title: "Legacy Runtime",
        category: "Anime",
        attribution: "Fixture",
        previewImageURL: nil,
        localPreviewPath: nil,
        sourcePageURL: nil,
        localPath: legacyURL.path,
        downloadedAt: Date()
    )
    try JSONEncoder().encode([wallpaper]).write(
        to: catalogURL.appendingPathComponent("downloaded-catalog.json"),
        options: .atomic
    )

    let runtimeStore = WallpaperRuntimeStore(appSupportURL: appSupportURL)
    try runtimeStore.saveConfig(
        ControlConfig(video_path: legacyURL.path, playback_speed: 1.25)
    )
    try runtimeStore.saveLockScreenOnlySource(legacyURL)
    let previewStateURL = appSupportURL.appendingPathComponent("last_preview.json")
    try JSONEncoder().encode(
        WallpaperPreviewSeed(
            video_path: legacyURL.path,
            playback_speed: 1.25,
            scale_mode: WallpaperScaleMode.fit.rawValue
        )
    ).write(to: previewStateURL, options: .atomic)

    let viewModel = AppViewModel(
        controller: MockNativeWallpaperController(),
        appSupportDirectoryURL: appSupportURL,
        previewStateURL: previewStateURL
    )
    let migratedURL = catalogURL
        .appendingPathComponent("Downloaded Wallpapers", isDirectory: true)
        .appendingPathComponent("legacy-runtime.mp4")

    #expect(viewModel.currentVideoURL == migratedURL.standardizedFileURL)
    #expect(runtimeStore.loadConfig().video_path == migratedURL.path)
    #expect(runtimeStore.loadLockScreenOnlySource() == migratedURL.standardizedFileURL)
    #expect(
        PreviewViewModel.validPreviewURL(
            for: try #require(viewModel.previewViewModel.loadSavedSeed())
        ) == migratedURL.standardizedFileURL
    )
    #expect(!FileManager.default.fileExists(atPath: legacyURL.path))
    #expect(FileManager.default.fileExists(atPath: migratedURL.path))
}

@MainActor
@Test func pausedWallpaperCanResumeOnlyThroughPlay() async throws {
    let controller = MockNativeWallpaperController()
    let defaults = UserDefaults(suiteName: "AppViewModelTests.paused-start-resume")!
    defaults.removePersistentDomain(forName: "AppViewModelTests.paused-start-resume")
    let optimizationStore = VideoOptimizationStore(defaults: defaults)
    optimizationStore.save(
        VideoOptimizationSettings(
            enabled: false,
            allowAV1PassthroughOnHardwareDecode: true,
            transcodeH264ToHEVC: true,
            forceSoftwareAV1Encode: false,
            profile: .quality
        )
    )
    let viewModel = AppViewModel(controller: controller, optimizationStore: optimizationStore)

    let tempURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("resume-current-wallpaper.mp4")
    FileManager.default.createFile(atPath: tempURL.path, contents: Data(), attributes: nil)
    defer {
        try? FileManager.default.removeItem(at: tempURL)
    }

    viewModel.selectLocalVideoForPreview(tempURL)
    viewModel.start()

    for _ in 0..<20 {
        if controller.startCallCount == 1 && viewModel.isRunning {
            break
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    viewModel.stop()
    for _ in 0..<20 {
        if viewModel.isPlaybackPaused {
            break
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    viewModel.start()
    try? await Task.sleep(nanoseconds: 100_000_000)

    #expect(viewModel.canStart == false)
    #expect(viewModel.canApplyLockScreenOnly == false)
    #expect(controller.resumeCallCount == 0)
    #expect(viewModel.isPlaybackPaused)

    viewModel.togglePlayback()
    for _ in 0..<20 {
        if controller.resumeCallCount == 1 && viewModel.isPlaybackActive {
            break
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(controller.startCallCount == 1)
    #expect(controller.resumeCallCount == 1)
    #expect(controller.lastConfiguredVideoURL == tempURL)
    #expect(viewModel.isPlaybackActive)
}

@MainActor
@Test func catalogDownloadStagesPreviewUntilStart() throws {
    let controller = MockNativeWallpaperController()
    let viewModel = AppViewModel(controller: controller)

    let tempURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("catalog-preview-only.mp4")
    FileManager.default.createFile(atPath: tempURL.path, contents: Data(), attributes: nil)
    defer {
        try? FileManager.default.removeItem(at: tempURL)
    }

    let wallpaper = CatalogWallpaper(
        id: "catalog-preview-only",
        title: "Catalog Preview Only",
        category: "Anime",
        attribution: "Fixture",
        previewImageURL: nil,
        sourcePageURL: URL(string: "https://example.com/catalog-preview-only"),
        sources: [CatalogVideoSource(url: URL(string: "https://example.com/catalog-preview-only.mp4")!, width: 1920, height: 1080)]
    )

    viewModel.stageCatalogWallpaperForPreview(wallpaper, localURL: tempURL)

    #expect(viewModel.previewPlayer != nil)
    #expect(viewModel.previewPlayer?.currentItem != nil)
    #expect(controller.lastConfiguredVideoURL == nil)
    #expect(controller.startCallCount == 0)
    #expect(viewModel.isRunning == false)
    #expect(
        viewModel.statusMessage
            == "Wallpaper downloaded to preview. Press Set on Both, Desktop or Lock Screen to apply it."
    )
}

@MainActor
@Test func nativeCatalogDownloadWarmsLockScreenImmediatelyAndStartsWithoutRescan() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("native-catalog-fast-start-\(UUID().uuidString)", isDirectory: true)
    let catalogDirectory = root.appendingPathComponent("Catalog", isDirectory: true)
    let downloadedDirectory = catalogDirectory
        .appendingPathComponent("Downloaded Wallpapers", isDirectory: true)
    try FileManager.default.createDirectory(
        at: downloadedDirectory,
        withIntermediateDirectories: true
    )
    defer { try? FileManager.default.removeItem(at: root) }

    let localURL = downloadedDirectory.appendingPathComponent("wallpaper.mp4")
    // The controller mock accepts the selected file. Keeping the fixture
    // deliberately minimal makes this test fail if Start reintroduces an
    // AVFoundation scan or compatibility conversion before the controller.
    try Data([0, 1, 2, 3]).write(to: localURL)

    let controller = MockNativeWallpaperController()
    let viewModel = AppViewModel(
        controller: controller,
        appSupportDirectoryURL: root
    )
    let wallpaper = CatalogWallpaper(
        id: "native-catalog-fast-start",
        title: "Native Catalog Fast Start",
        category: "Anime",
        attribution: "Fixture",
        previewImageURL: nil,
        sourcePageURL: URL(string: "https://example.com/native-catalog-fast-start"),
        sources: [
            CatalogVideoSource(
                url: URL(string: "https://example.com/native-catalog-fast-start.mp4")!,
                width: 1920,
                height: 1080
            )
        ]
    )

    viewModel.stageCatalogWallpaperForPreview(wallpaper, localURL: localURL)
    for _ in 0..<20 {
        if controller.prepareLockScreenMediaCallCount == 1 { break }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
    #expect(controller.prepareLockScreenMediaCallCount == 1)

    viewModel.start()
    for _ in 0..<40 {
        if controller.startCallCount == 1 && viewModel.isPlaybackActive { break }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }

    #expect(controller.startCallCount == 1)
    #expect(controller.lastConfiguredVideoURL == localURL.standardizedFileURL)
    #expect(viewModel.isPlaybackActive)
    #expect(viewModel.alertMessage == nil)
}

@MainActor
@Test func switchingPreviewStagesANewPlayerBehindThePoster() throws {
    let controller = MockNativeWallpaperController()
    let viewModel = AppViewModel(controller: controller)

    let firstURL = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("stable-preview-player-first.mp4")
    let secondURL = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("stable-preview-player-second.mp4")
    FileManager.default.createFile(atPath: firstURL.path, contents: Data(), attributes: nil)
    FileManager.default.createFile(atPath: secondURL.path, contents: Data(), attributes: nil)
    defer {
        try? FileManager.default.removeItem(at: firstURL)
        try? FileManager.default.removeItem(at: secondURL)
    }

    viewModel.selectLocalVideoForPreview(firstURL)
    let originalPlayer = try #require(viewModel.previewPlayer)

    viewModel.selectLocalVideoForPreview(secondURL)

    let replacementPlayer = try #require(viewModel.previewPlayer)
    #expect(replacementPlayer !== originalPlayer)
    #expect(viewModel.isPreviewReadyForDisplay == false)
    let currentAsset = try #require(replacementPlayer.currentItem?.asset as? AVURLAsset)
    #expect(currentAsset.url.standardizedFileURL == secondURL.standardizedFileURL)
}

@MainActor
@Test func speedUpdateKeepsPreviewPlayerWhenWallpaperIsOnlyInPreview() async throws {
    let controller = MockNativeWallpaperController()
    let viewModel = AppViewModel(controller: controller)

    let tempURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("preview-speed-keepalive.mp4")
    FileManager.default.createFile(atPath: tempURL.path, contents: Data(), attributes: nil)
    defer {
        try? FileManager.default.removeItem(at: tempURL)
    }

    viewModel.selectLocalVideoForPreview(tempURL)
    #expect(viewModel.previewPlayer != nil)

    viewModel.updateSpeed(1.0)

    for _ in 0..<20 {
        if viewModel.isBusy == false {
            break
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(viewModel.previewPlayer != nil)
    #expect(viewModel.previewPlayer?.currentItem != nil)
    #expect(controller.startCallCount == 0)
}

@Test func previewPlaybackNeedsRestartWhenPausedAtTargetRate() {
    #expect(
        AppViewModel.previewPlaybackNeedsRestart(
            currentRate: 1.0,
            desiredRate: 1.0,
            timeControlStatus: .paused
        )
    )
    #expect(
        AppViewModel.previewPlaybackNeedsRestart(
            currentRate: 1.0,
            desiredRate: 1.0,
            timeControlStatus: .playing
        ) == false
    )
}

@Test func adaptiveGlassAppearanceKeepsDarkWallpaperFullyTransparent() {
    let image = solidImage(width: 120, height: 68, value: 36)
    let appearance = AppViewModel.adaptiveGlassAppearance(for: image)

    #expect(appearance.topGlassAlpha == 1.0)
    #expect(appearance.bottomGlassAlpha == 1.0)
    #expect(appearance.centerGlassAlpha == 1.0)
    #expect(appearance.bottomButtonProtectionOpacity == 0.0)
    #expect(appearance.topTextTone == .light)
    #expect(appearance.bottomTextTone == .light)
    #expect(appearance.centerTextTone == .light)
}

@Test func adaptiveGlassAppearanceUsesDarkTextWithoutWhiteSlabsOnBrightFlatWallpaper() throws {
    let image = solidImage(width: 120, height: 68, value: 248)
    let appearance = AppViewModel.adaptiveGlassAppearance(for: image)
    let profile = try #require(AdaptiveContrastAnalyzer.profile(for: image))

    #expect(appearance.topTextTone == .dark)
    #expect(appearance.bottomTextTone == .dark)
    #expect(appearance.centerTextTone == .dark)
    // Dark text is already readable on a bright flat wallpaper. A white
    // protection wash on top only washes the controls out.
    #expect(AdaptiveContrastPolicy.minimumTextContrast(of: appearance, over: profile) >= 4.5)
    #expect(appearance.topProtectionOverlayOpacity <= 0.05)
    #expect(appearance.bottomProtectionOverlayOpacity <= 0.05)
    #expect(appearance.bottomButtonProtectionOpacity <= 0.05)
}

@Test func adaptiveGlassAppearanceUsesOneToneEverywhere() {
    let image = horizontalSplitImage(
        width: 120,
        height: 68,
        topValue: 248,
        bottomValue: 36
    )
    let appearance = AppViewModel.adaptiveGlassAppearance(for: image)

    #expect(appearance.textTone == appearance.topTextTone)
    #expect(appearance.textTone == appearance.bottomTextTone)
    #expect(appearance.textTone == appearance.centerTextTone)
    #expect(appearance.centerProtectionOverlayOpacity >= 0.0)
}

@Test func adaptiveGlassAppearanceUsesDarkGlassWhenNoWallpaperIsAvailable() {
    let appearance = AdaptiveGlassAppearance.emptyState

    #expect(appearance.textTone == .light)
    #expect(appearance.topTextTone == .light)
    #expect(appearance.centerTextTone == .light)
    #expect(appearance.bottomTextTone == .light)
    #expect(appearance.topProtectionOverlayOpacity < 0.20)
    #expect(appearance.centerProtectionOverlayOpacity < 0.20)
    #expect(appearance.bottomProtectionOverlayOpacity < 0.20)
    #expect(appearance.bottomButtonProtectionOpacity < 0.20)
}

@Test func adaptiveGlassAppearanceChoosesBlackForLightPastelWallpaper() throws {
    let image = solidColorImage(
        width: 144,
        height: 90,
        red: 255,
        green: 218,
        blue: 226
    )
    let appearance = AppViewModel.adaptiveGlassAppearance(for: image)

    #expect(appearance.textTone == .dark)
    #expect(appearance.topTextTone == .dark)
    #expect(appearance.centerTextTone == .dark)
    #expect(appearance.bottomTextTone == .dark)
    let profile = try #require(AdaptiveContrastAnalyzer.profile(for: image))
    #expect(AdaptiveContrastPolicy.minimumTextContrast(of: appearance, over: profile) >= 4.5)
}

@Test func adaptiveGlassMeasurementMatchesTheAspectFilledPreviewWhateverTheDesktopScaleMode() {
    // The preview always fills the window, so a bright portrait image shows
    // no black bars there. Measuring the Desktop's aspect-fit bars instead
    // gave white text over a bright preview.
    let portrait = solidImage(width: 60, height: 120, value: 248)
    #expect(AdaptiveContrastAnalyzer.appearance(for: portrait).textTone == .dark)
}

@Test func adaptiveGlassAppearanceAggregatesBrightAndDarkVideoFrames() {
    let bright = solidImage(width: 144, height: 90, value: 248)
    let dark = solidImage(width: 144, height: 90, value: 28)
    let appearance = AdaptiveContrastAnalyzer.appearance(for: [bright, dark])

    #expect(appearance.textTone == .dark)
    #expect(appearance.textTone == appearance.topTextTone)
    #expect(appearance.textTone == appearance.centerTextTone)
    #expect(appearance.textTone == appearance.bottomTextTone)
    #expect(appearance.centerProtectionOverlayOpacity >= 0.0)
}

@Test func adaptiveContrastAnalyzerHandlesWhiteGradientAndCheckerboard() {
    let white = solidColorImage(width: 144, height: 90, red: 255, green: 255, blue: 255)
    let gradient = patternedImage(width: 144, height: 90) { x, _ in
        let value = UInt8((Double(x) / 143.0 * 255.0).rounded())
        return (value, value, value)
    }
    let checkerboard = patternedImage(width: 144, height: 90) { x, y in
        let value: UInt8 = ((x / 12) + (y / 12)).isMultiple(of: 2) ? 245 : 24
        return (value, value, value)
    }

    let appearances = [
        AdaptiveContrastAnalyzer.appearance(for: white),
        AdaptiveContrastAnalyzer.appearance(for: gradient),
        AdaptiveContrastAnalyzer.appearance(for: checkerboard),
    ]

    #expect(appearances[0].textTone == .dark)
    for appearance in appearances {
        #expect(appearance.textTone == appearance.topTextTone)
        #expect(appearance.textTone == appearance.centerTextTone)
        #expect(appearance.textTone == appearance.bottomTextTone)
        #expect(appearance.topProtectionOverlayOpacity >= 0.0)
        #expect(appearance.topProtectionOverlayOpacity <= 0.68)
        #expect(appearance.centerProtectionOverlayOpacity >= 0.0)
        #expect(appearance.centerProtectionOverlayOpacity <= 0.68)
        #expect(appearance.bottomProtectionOverlayOpacity >= 0.0)
        #expect(appearance.bottomProtectionOverlayOpacity <= 0.68)
    }
}

@Test func adaptiveContrastAnalyzerCachesAndInvalidatesByContentSignature() async throws {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("adaptive-contrast-cache-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let imageURL = root.appendingPathComponent("wallpaper.png")
    try pngData(for: solidColorImage(
        width: 144,
        height: 90,
        red: 255,
        green: 218,
        blue: 226
    )).write(to: imageURL, options: .atomic)

    AdaptiveContrastAnalyzer.clearCache()
    let first = await AdaptiveContrastAnalyzer.measure(url: imageURL)
    let second = await AdaptiveContrastAnalyzer.measure(url: imageURL)
    #expect(first?.cacheHit == false)
    #expect(second?.cacheHit == true)
    #expect(first?.sourceSignature == second?.sourceSignature)

    try pngData(for: solidImage(width: 144, height: 90, value: 28))
        .write(to: imageURL, options: .atomic)
    let third = await AdaptiveContrastAnalyzer.measure(url: imageURL)

    #expect(third?.cacheHit == false)
    #expect(third?.sourceSignature != first?.sourceSignature)
    #expect(third.map { AdaptiveContrastPolicy.appearance(for: $0.profile).textTone } == .light)
}

@MainActor
@Test func adaptiveGlassAppearanceDoesNotInheritToneFromPreviousWallpaper() async throws {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("adaptive-contrast-switch-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let darkURL = root.appendingPathComponent("dark.png")
    let brightURL = root.appendingPathComponent("bright.png")
    try pngData(for: solidImage(width: 144, height: 90, value: 28))
        .write(to: darkURL, options: .atomic)
    try pngData(for: solidImage(width: 144, height: 90, value: 248))
        .write(to: brightURL, options: .atomic)

    let viewModel = AppViewModel(
        controller: MockNativeWallpaperController(),
        appSupportDirectoryURL: root
    )

    viewModel.selectLocalVideoForPreview(darkURL)
    for _ in 0..<100 {
        if viewModel.adaptiveGlassAppearance.textTone == .light { break }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(viewModel.adaptiveGlassAppearance.textTone == .light)

    viewModel.selectLocalVideoForPreview(brightURL)

    // A still image is drawn as soon as it is selected, so its own measured
    // appearance has to be in place in the same update, not a moment later.
    #expect(viewModel.adaptiveGlassAppearance.textTone == .dark)

    for _ in 0..<100 {
        if viewModel.adaptiveGlassAppearance.textTone == .dark { break }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(viewModel.adaptiveGlassAppearance.textTone == .dark)
}

@Test func adaptiveContrastAnalyzerUsesSafeFallbackForUnreadableSource() async throws {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("adaptive-contrast-invalid-\(UUID().uuidString).mp4")
    try Data("not a video".utf8).write(to: url, options: .atomic)
    defer { try? FileManager.default.removeItem(at: url) }

    #expect(await AdaptiveContrastAnalyzer.measure(url: url) == nil)
    let fallback = AppViewModel.adaptiveGlassAppearance(for: url)
    #expect(fallback.textTone == .dark)
    #expect(fallback.bottomProtectionOverlayOpacity == AdaptiveContrastPolicy.maximumProtection)
}

@MainActor
@Test func downloadedWallpaperStagesPreviewUntilExplicitStart() async throws {
    let controller = MockNativeWallpaperController()
    let defaults = UserDefaults(suiteName: "AppViewModelTests.downloaded-immediate")!
    defaults.removePersistentDomain(forName: "AppViewModelTests.downloaded-immediate")
    let optimizationStore = VideoOptimizationStore(defaults: defaults)
    optimizationStore.save(
        VideoOptimizationSettings(
            enabled: false,
            allowAV1PassthroughOnHardwareDecode: true,
            transcodeH264ToHEVC: true,
            forceSoftwareAV1Encode: false,
            profile: .quality
        )
    )
    let viewModel = AppViewModel(controller: controller, optimizationStore: optimizationStore)

    let tempURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("downloaded-immediate.gif")
    try writeTinyGIF(to: tempURL)
    defer {
        try? FileManager.default.removeItem(at: tempURL)
    }

    let wallpaper = DownloadedCatalogWallpaper(
        id: "downloaded-immediate",
        wallpaperID: "downloaded-immediate",
        title: "Immediate Apply Test",
        category: "Anime",
        attribution: "Fixture",
        previewImageURL: nil,
        localPreviewPath: nil,
        sourcePageURL: nil,
        localPath: tempURL.path,
        downloadedAt: Date()
    )

    viewModel.applyDownloadedCatalogWallpaper(wallpaper)

    for _ in 0..<20 {
        if viewModel.currentVideoURL == tempURL.standardizedFileURL {
            break
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(viewModel.currentVideoURL == tempURL.standardizedFileURL)
    #expect(controller.lastConfiguredVideoURL == nil)
    #expect(controller.startCallCount == 0)
    #expect(!viewModel.isRunning)

    viewModel.start()
    for _ in 0..<60 {
        if controller.startCallCount == 1 && viewModel.isRunning {
            break
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(controller.lastConfiguredVideoURL != nil)
    #expect(controller.startCallCount == 1)
    #expect(viewModel.isRunning)
}

@MainActor
@Test func downloadedCatalogImageUsesCachedFileWithoutRedownload() async throws {
    let controller = MockNativeWallpaperController()
    let viewModel = AppViewModel(controller: controller)
    let tempURL = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("downloaded-catalog-image.jpg")
    try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: tempURL, options: .atomic)
    defer { try? FileManager.default.removeItem(at: tempURL) }

    let wallpaper = DownloadedCatalogWallpaper(
        id: "downloaded-catalog-image",
        wallpaperID: "downloaded-catalog-image",
        title: "Catalog Image Test",
        category: "Scenic",
        attribution: "Fixture",
        previewImageURL: nil,
        localPreviewPath: nil,
        sourcePageURL: nil,
        localPath: tempURL.path,
        downloadedAt: Date()
    )

    viewModel.applyDownloadedCatalogWallpaper(wallpaper)

    for _ in 0..<20 {
        if viewModel.currentVideoURL == tempURL.standardizedFileURL {
            break
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(controller.startCallCount == 0)
    #expect(controller.lastConfiguredVideoURL == nil)
    #expect(viewModel.currentVideoURL == tempURL.standardizedFileURL)
}

@MainActor
@Test func catalogBackAllowsImmediateNextSelectionThenExitsCatalog() async throws {
    let controller = MockNativeWallpaperController()
    let firstWallpaper = CatalogWallpaper(
        id: "test-wallpaper",
        title: "Test Wallpaper",
        category: "Anime",
        attribution: "Fixture",
        previewImageURL: nil,
        sourcePageURL: URL(string: "https://example.com/test-wallpaper"),
        sources: [CatalogVideoSource(url: URL(string: "https://example.com/test-wallpaper.mp4")!, width: 1920, height: 1080)]
    )
    let secondWallpaper = CatalogWallpaper(
        id: "next-wallpaper",
        title: "Next Wallpaper",
        category: "Scenic",
        attribution: "Fixture",
        previewImageURL: nil,
        sourcePageURL: URL(string: "https://example.com/next-wallpaper"),
        sources: [CatalogVideoSource(url: URL(string: "https://example.com/next-wallpaper.mp4")!, width: 1920, height: 1080)]
    )
    let viewModel = AppViewModel(
        controller: controller,
        catalogProvider: MockCatalogProvider(wallpapers: [firstWallpaper, secondWallpaper])
    )

    viewModel.openCatalog()
    #expect(viewModel.isCatalogOpen)

    viewModel.openCatalogWallpaper(firstWallpaper)
    #expect(viewModel.selectedCatalogWallpaper == firstWallpaper)

    viewModel.navigateBackFromCatalog()
    #expect(viewModel.selectedCatalogWallpaper == nil)
    #expect(viewModel.isCatalogOpen)

    viewModel.openCatalogWallpaper(secondWallpaper)
    #expect(viewModel.selectedCatalogWallpaper == secondWallpaper)

    viewModel.navigateBackFromCatalog()
    #expect(viewModel.selectedCatalogWallpaper == nil)
    #expect(viewModel.isCatalogOpen)

    viewModel.navigateBackFromCatalog()
    #expect(viewModel.isCatalogOpen == false)
}

@Test func managedCatalogInterleavesCuratedAndLiveWallpapers() async throws {
    let liveWallpaper = CatalogWallpaper(
        id: "live-wallpaper",
        title: "Live Wallpaper",
        category: "Anime",
        attribution: "Fixture",
        previewImageURL: nil,
        sourcePageURL: URL(string: "https://example.com/live"),
        sources: [CatalogVideoSource(url: URL(string: "https://example.com/live.mp4")!, width: 1920, height: 1080)]
    )
    let secondLiveWallpaper = CatalogWallpaper(
        id: "second-live-wallpaper",
        title: "Second Live Wallpaper",
        category: "Anime",
        attribution: "Fixture",
        previewImageURL: nil,
        sourcePageURL: URL(string: "https://example.com/second-live"),
        sources: [CatalogVideoSource(url: URL(string: "https://example.com/second-live.mp4")!, width: 1920, height: 1080)]
    )
    let curatedWallpaper = CatalogWallpaper(
        id: "curated-wallpaper",
        title: "Curated Wallpaper",
        category: "Stable",
        attribution: "Fixture",
        previewImageURL: nil,
        sourcePageURL: URL(string: "https://example.com/curated"),
        sources: [CatalogVideoSource(url: URL(string: "https://example.com/curated.mp4")!, width: 1920, height: 1080)]
    )
    let secondCuratedWallpaper = CatalogWallpaper(
        id: "second-curated-wallpaper",
        title: "Second Curated Wallpaper",
        category: "Stable",
        attribution: "Fixture",
        previewImageURL: nil,
        sourcePageURL: URL(string: "https://example.com/second-curated"),
        sources: [CatalogVideoSource(url: URL(string: "https://example.com/second-curated.mp4")!, width: 1920, height: 1080)]
    )
    let provider = ManagedWallpaperCatalogProvider(
        animeProvider: MockCatalogProvider(wallpapers: [liveWallpaper, secondLiveWallpaper]),
        animeNatureProvider: MockCatalogProvider(wallpapers: []),
        scenicProvider: MockCatalogProvider(wallpapers: []),
        musicProvider: MockCatalogProvider(wallpapers: []),
        curatedCatalog: [curatedWallpaper, secondCuratedWallpaper]
    )

    let catalog = try await provider.fetchCatalog()

    #expect(catalog.map(\.id) == [
        "curated-wallpaper",
        "live-wallpaper",
        "second-curated-wallpaper",
        "second-live-wallpaper"
    ])
}

@Test func managedCatalogUsesCuratedFallbackWhenLiveProviderFails() async throws {
    let curatedWallpaper = CatalogWallpaper(
        id: "curated-wallpaper",
        title: "Curated Wallpaper",
        category: "Stable",
        attribution: "Fixture",
        previewImageURL: nil,
        sourcePageURL: URL(string: "https://example.com/curated"),
        sources: [CatalogVideoSource(url: URL(string: "https://example.com/curated.mp4")!, width: 1920, height: 1080)]
    )
    let provider = ManagedWallpaperCatalogProvider(
        animeProvider: FailingCatalogProvider(),
        animeNatureProvider: MockCatalogProvider(wallpapers: []),
        scenicProvider: MockCatalogProvider(wallpapers: []),
        musicProvider: MockCatalogProvider(wallpapers: []),
        curatedCatalog: [curatedWallpaper]
    )

    let catalog = try await provider.fetchCatalog()

    #expect(catalog.map(\.id) == ["curated-wallpaper"])
}

@Test func managedCatalogSearchCombinesSearchableSourcesAndRemovesTitleDuplicates() async throws {
    let animeResult = CatalogWallpaper(
        id: "moewalls-miku",
        title: "Hatsune Miku Live Wallpaper",
        category: "Anime",
        attribution: "MoeWalls",
        previewImageURL: nil,
        sourcePageURL: URL(string: "https://moewalls.com/miku"),
        sources: []
    )
    let duplicateMotionResult = CatalogWallpaper(
        id: "motionbgs-miku",
        title: "Hatsune Miku",
        category: "Anime Nature",
        attribution: "MotionBGS",
        previewImageURL: nil,
        sourcePageURL: URL(string: "https://motionbgs.com/miku"),
        sources: []
    )
    let secondMotionResult = CatalogWallpaper(
        id: "motionbgs-miku-stars",
        title: "Hatsune Miku Star Eyes",
        category: "Anime Nature",
        attribution: "MotionBGS",
        previewImageURL: nil,
        sourcePageURL: URL(string: "https://motionbgs.com/miku-stars"),
        sources: []
    )
    let animeProvider = SearchableCatalogProvider(initial: [], searchResults: [animeResult])
    let animeNatureProvider = SearchableCatalogProvider(
        initial: [],
        searchResults: [duplicateMotionResult, secondMotionResult]
    )
    let provider = ManagedWallpaperCatalogProvider(
        animeProvider: animeProvider,
        animeNatureProvider: animeNatureProvider,
        scenicProvider: MockCatalogProvider(wallpapers: []),
        musicProvider: MockCatalogProvider(wallpapers: []),
        curatedCatalog: []
    )

    let results = try await provider.searchCatalog(query: "miku")

    #expect(results.map(\.id) == ["moewalls-miku", "motionbgs-miku-stars"])
    #expect(await animeProvider.queries == ["miku"])
    #expect(await animeNatureProvider.queries == ["miku"])
}

@Test func defaultCatalogDoesNotBundleThirdPartyWallpapers() {
    #expect(CatalogWallpaper.defaultCatalog.isEmpty)
}

@MainActor
@Test func catalogGroupFilterConstrainsSearchResults() async throws {
    let animeWallpaper = CatalogWallpaper(
        id: "anime-rain",
        title: "Anime Rain",
        category: "Anime",
        attribution: "MoeWalls",
        previewImageURL: nil,
        sourcePageURL: URL(string: "https://moewalls.com/anime/anime-rain-live-wallpaper/"),
        sources: [CatalogVideoSource(url: URL(string: "https://example.com/anime-rain.mp4")!, width: 1920, height: 1080)]
    )
    let scenicWallpaper = CatalogWallpaper(
        id: "forest-rain",
        title: "Forest Rain",
        category: "Nature",
        attribution: "Mixkit",
        previewImageURL: nil,
        sourcePageURL: URL(string: "https://mixkit.co/free-stock-video/forest-rain/"),
        sources: [CatalogVideoSource(url: URL(string: "https://example.com/forest-rain.mp4")!, width: 1920, height: 1080)]
    )
    let viewModel = AppViewModel(
        controller: MockNativeWallpaperController(),
        catalogProvider: MockCatalogProvider(wallpapers: [animeWallpaper, scenicWallpaper])
    )

    viewModel.openCatalog()
    for _ in 0..<20 {
        if viewModel.catalogWallpapers.count == 2 {
            break
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(viewModel.filteredCatalogWallpapers.map(\.id) == ["anime-rain", "forest-rain"])

    viewModel.toggleCatalogGroup(.anime)
    viewModel.catalogSearchText = "rain"
    #expect(viewModel.filteredCatalogWallpapers.map(\.id) == ["anime-rain"])

    viewModel.catalogSearchText = "forest"
    #expect(viewModel.filteredCatalogWallpapers.isEmpty)

    viewModel.toggleCatalogGroup(.scenic)
    #expect(viewModel.filteredCatalogWallpapers.map(\.id) == ["forest-rain"])

    viewModel.toggleCatalogGroup(.scenic)
    #expect(viewModel.selectedCatalogGroup == nil)
    #expect(viewModel.filteredCatalogWallpapers.map(\.id) == ["forest-rain"])

    viewModel.toggleCatalogGroup(.anime)
    viewModel.catalogSearchText = "rain"
    viewModel.resetCatalogFilters()

    #expect(viewModel.catalogSearchText.isEmpty)
    #expect(viewModel.selectedCatalogGroup == nil)
    #expect(viewModel.filteredCatalogWallpapers.map(\.id) == ["anime-rain", "forest-rain"])
    #expect(viewModel.catalogScrollTargetID == "anime-rain")

    let firstResetGeneration = viewModel.catalogViewModel.scrollRequestGeneration
    viewModel.resetCatalogFilters()
    #expect(viewModel.catalogViewModel.scrollRequestGeneration == firstResetGeneration + 1)
    #expect(viewModel.catalogScrollTargetID == "anime-rain")
}

@MainActor
@Test func catalogPaginationRequestsEachTrailingCardOnlyOnce() async throws {
    let first = CatalogWallpaper(
        id: "anime-first",
        title: "First",
        category: "Anime",
        attribution: "MoeWalls",
        previewImageURL: nil,
        sourcePageURL: nil,
        sources: []
    )
    let second = CatalogWallpaper(
        id: "anime-second",
        title: "Second",
        category: "Anime",
        attribution: "MoeWalls",
        previewImageURL: nil,
        sourcePageURL: nil,
        sources: []
    )
    let provider = SlowPagedCatalogProvider(initial: [first], next: [second])
    let viewModel = AppViewModel(
        controller: MockNativeWallpaperController(),
        catalogProvider: provider
    )
    viewModel.catalogWallpapers = [first]

    viewModel.catalogTrailingWallpaperBecameVisible(first.id)
    viewModel.catalogTrailingWallpaperBecameVisible(first.id)
    viewModel.catalogTrailingWallpaperBecameVisible(first.id)

    for _ in 0..<40 {
        if viewModel.catalogWallpapers.count == 2 { break }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }

    #expect(viewModel.catalogWallpapers.map(\.id) == [first.id, second.id])
    #expect(await provider.pageRequestCount == 1)
}

@MainActor
@Test func cachedCatalogPagesExpandWhileMetadataRefreshIsStillRunning() async throws {
    let wallpapers = (0..<36).map { index in
        CatalogWallpaper(id: "cached-\(index)", title: "Cached \(index)", category: "Anime",
            attribution: "Test", previewImageURL: nil, sourcePageURL: nil, sources: [])
    }
    let model = AppViewModel(controller: MockNativeWallpaperController(),
        catalogProvider: MockCatalogProvider(wallpapers: wallpapers))
    for _ in 0..<100 where model.catalogWallpapers.isEmpty {
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    model.catalogViewModel.replaceCatalogForDisplay(with: wallpapers, hasMoreRemotePages: true)
    model.catalogIsRefreshing = true
    defer { model.catalogIsRefreshing = false }
    model.catalogTrailingWallpaperBecameVisible(try #require(model.catalogWallpapers.last?.id))
    for _ in 0..<100 where model.catalogWallpapers.count < 24 {
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(model.catalogWallpapers.count == 24)
    // Progress/final refreshes must not hide a page the user already reached.
    model.catalogViewModel.replaceCatalogForDisplay(with: wallpapers, hasMoreRemotePages: true)
    #expect(model.catalogWallpapers.count == 24)
    #expect(model.catalogViewModel.loadNextDeferredPage())
    #expect(model.catalogWallpapers.count == 36)
}

@MainActor
@Test func catalogSearchResultsDoNotMutateBrowsingCatalog() async throws {
    let seed = CatalogWallpaper(
        id: "seed",
        title: "Unrelated Wallpaper",
        category: "Anime",
        attribution: "MoeWalls",
        previewImageURL: nil,
        sourcePageURL: nil,
        sources: []
    )
    let match = CatalogWallpaper(
        id: "target",
        title: "Nino Target Wallpaper",
        category: "Anime",
        attribution: "MoeWalls",
        previewImageURL: nil,
        sourcePageURL: nil,
        sources: []
    )
    let provider = SearchableCatalogProvider(initial: [seed], searchResults: [match])
    let viewModel = AppViewModel(
        controller: MockNativeWallpaperController(),
        catalogProvider: provider
    )
    for _ in 0..<40 {
        if viewModel.catalogWallpapers.map(\.id) == [seed.id] { break }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }

    viewModel.catalogSearchText = "nino"

    for _ in 0..<80 {
        if viewModel.filteredCatalogWallpapers.map(\.id) == [match.id] { break }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }

    #expect(viewModel.filteredCatalogWallpapers.map(\.id) == [match.id])
    #expect(viewModel.catalogWallpapers.map(\.id) == [seed.id])

    viewModel.catalogSearchText = ""
    #expect(viewModel.filteredCatalogWallpapers.map(\.id) == [seed.id])
}

@MainActor
@Test func catalogSearchFetchesMatchesOutsideLoadedPages() async throws {
    let first = CatalogWallpaper(
        id: "first",
        title: "First Wallpaper",
        category: "Anime",
        attribution: "MoeWalls",
        previewImageURL: nil,
        sourcePageURL: nil,
        sources: []
    )
    let rei = CatalogWallpaper(
        id: "rei",
        title: "Rei Ayanami Blue Sky Neon Genesis Evangelion Live Wallpaper",
        category: "Anime",
        attribution: "MoeWalls",
        previewImageURL: nil,
        sourcePageURL: URL(string: "https://moewalls.com/anime/rei-ayanami-blue-sky/"),
        sources: []
    )
    let provider = SearchableCatalogProvider(initial: [first], searchResults: [rei])
    let viewModel = AppViewModel(
        controller: MockNativeWallpaperController(),
        catalogProvider: provider
    )

    for _ in 0..<40 {
        if viewModel.catalogWallpapers.contains(where: { $0.id == first.id }) { break }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }

    viewModel.catalogSearchText = "rEi"
    for _ in 0..<80 {
        if viewModel.filteredCatalogWallpapers.map(\.id) == [rei.id] { break }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }

    #expect(viewModel.filteredCatalogWallpapers.map(\.id) == [rei.id])
    #expect(await provider.queries == ["rEi"])
}

@MainActor
@Test func staleCatalogSearchCannotReplaceNewerResults() async throws {
    let miku = CatalogWallpaper(
        id: "miku",
        title: "Hatsune Miku",
        category: "Anime",
        attribution: "MoeWalls",
        previewImageURL: nil,
        sourcePageURL: nil,
        sources: []
    )
    let nino = CatalogWallpaper(
        id: "nino",
        title: "Nino Nakano",
        category: "Anime",
        attribution: "MoeWalls",
        previewImageURL: nil,
        sourcePageURL: nil,
        sources: []
    )
    let provider = DelayedSearchCatalogProvider(results: [
        "miku": (350_000_000, [miku]),
        "nino": (10_000_000, [nino]),
    ])
    let viewModel = AppViewModel(
        controller: MockNativeWallpaperController(),
        catalogProvider: provider
    )

    viewModel.catalogSearchText = "miku"
    try? await Task.sleep(nanoseconds: 220_000_000)
    viewModel.catalogSearchText = "NINO"

    for _ in 0..<80 {
        if viewModel.filteredCatalogWallpapers.map(\.id) == [nino.id] { break }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    try? await Task.sleep(nanoseconds: 250_000_000)

    #expect(viewModel.filteredCatalogWallpapers.map(\.id) == [nino.id])
}

@MainActor
@Test func downloadedPreviewStartsOnlyAfterExplicitStart() async throws {
    let controller = MockNativeWallpaperController()
    let defaults = UserDefaults(suiteName: "AppViewModelTests.start-preview")!
    defaults.removePersistentDomain(forName: "AppViewModelTests.start-preview")
    let optimizationStore = VideoOptimizationStore(defaults: defaults)
    optimizationStore.save(
        VideoOptimizationSettings(
            enabled: false,
            allowAV1PassthroughOnHardwareDecode: true,
            transcodeH264ToHEVC: true,
            forceSoftwareAV1Encode: false,
            profile: .quality
        )
    )
    let viewModel = AppViewModel(controller: controller, optimizationStore: optimizationStore)

    let tempURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("start-preview-test.gif")
    try writeTinyGIF(to: tempURL)
    defer {
        try? FileManager.default.removeItem(at: tempURL)
    }

    let wallpaper = DownloadedCatalogWallpaper(
        id: "start-preview-test",
        wallpaperID: "start-preview-test",
        title: "Start Preview Test",
        category: "Anime",
        attribution: "Fixture",
        previewImageURL: nil,
        localPreviewPath: nil,
        sourcePageURL: nil,
        localPath: tempURL.path,
        downloadedAt: Date()
    )

    viewModel.applyDownloadedCatalogWallpaper(wallpaper)

    for _ in 0..<20 {
        if viewModel.currentVideoURL == tempURL.standardizedFileURL {
            break
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(controller.lastConfiguredVideoURL == nil)
    #expect(controller.startCallCount == 0)

    viewModel.start()
    for _ in 0..<60 {
        if controller.startCallCount == 1 && viewModel.isRunning {
            break
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(controller.lastConfiguredVideoURL != nil)
    #expect(controller.startCallCount == 1)
    #expect(viewModel.isRunning)
}

@MainActor
@Test func startAndStopButtonsTrackRunningAndPausedWallpaperState() async throws {
    let controller = MockNativeWallpaperController()
    let defaults = UserDefaults(suiteName: "AppViewModelTests.button-state")!
    defaults.removePersistentDomain(forName: "AppViewModelTests.button-state")
    let optimizationStore = VideoOptimizationStore(defaults: defaults)
    optimizationStore.save(
        VideoOptimizationSettings(
            enabled: false,
            allowAV1PassthroughOnHardwareDecode: true,
            transcodeH264ToHEVC: true,
            forceSoftwareAV1Encode: false,
            profile: .quality
        )
    )
    let viewModel = AppViewModel(controller: controller, optimizationStore: optimizationStore)

    let tempURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("button-state-test.mp4")
    FileManager.default.createFile(atPath: tempURL.path, contents: Data(), attributes: nil)
    defer {
        try? FileManager.default.removeItem(at: tempURL)
    }

    viewModel.selectLocalVideoForPreview(tempURL)
    #expect(viewModel.isStartButtonHighlighted)
    #expect(viewModel.isStopButtonHighlighted == false)
    #expect(viewModel.canStart)
    #expect(viewModel.canStop == false)

    viewModel.start()
    #expect(viewModel.canApplyLockScreenOnly == false)
    for _ in 0..<20 {
        if viewModel.isRunning {
            break
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(viewModel.isRunning)
    #expect(viewModel.isPlaybackPaused == false)
    #expect(viewModel.isStartButtonHighlighted == false)
    #expect(viewModel.isStopButtonHighlighted == false)
    #expect(viewModel.canStart == false)
    // The destination button can move a playing wallpaper to the Lock Screen only.
    #expect(viewModel.canApplyLockScreenOnly)
    #expect(viewModel.mainPrimaryAction == .pause)
    #expect(viewModel.canStop)

    viewModel.stop()
    for _ in 0..<20 {
        if viewModel.isPlaybackPaused,
           viewModel.isRunning == false,
           !viewModel.isLifecycleBusy {
            break
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(viewModel.isRunning == false)
    #expect(viewModel.isPlaybackPaused)
    #expect(viewModel.isStartButtonHighlighted == false)
    #expect(viewModel.isStopButtonHighlighted)
    #expect(viewModel.canStart == false)
    #expect(viewModel.canApplyLockScreenOnly == false)
    #expect(viewModel.canStop == false)
    #expect(viewModel.canTogglePlayback)
    #expect(viewModel.playbackButtonTitle == "Play")
    #expect(viewModel.playbackButtonSystemImage == "play.fill")

    viewModel.togglePlayback()
    for _ in 0..<20 {
        if controller.resumeCallCount == 1,
           viewModel.isPlaybackActive,
           viewModel.canTogglePlayback {
            break
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(controller.resumeCallCount == 1)
    #expect(viewModel.isPlaybackPaused == false)
    #expect(viewModel.isPlaybackActive)
    #expect(viewModel.playbackButtonTitle == "Stop")
    #expect(viewModel.playbackButtonSystemImage == "stop.circle")
    #expect(viewModel.canTogglePlayback)
}

@MainActor
@Test func playbackToggleKeepsPlayStateWhenResumeFails() async throws {
    let controller = MockNativeWallpaperController()
    let suiteName = "AppViewModelTests.toggle-resume-failure"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    let optimizationStore = VideoOptimizationStore(defaults: defaults)
    optimizationStore.save(
        VideoOptimizationSettings(
            enabled: false,
            allowAV1PassthroughOnHardwareDecode: true,
            transcodeH264ToHEVC: true,
            forceSoftwareAV1Encode: false,
            profile: .quality
        )
    )
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let viewModel = AppViewModel(
        controller: controller,
        optimizationStore: optimizationStore
    )
    let videoURL = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("toggle-resume-failure.mp4")
    FileManager.default.createFile(atPath: videoURL.path, contents: Data(), attributes: nil)
    defer { try? FileManager.default.removeItem(at: videoURL) }

    viewModel.selectLocalVideoForPreview(videoURL)
    viewModel.start()
    for _ in 0..<80 {
        if viewModel.isPlaybackActive && viewModel.canTogglePlayback { break }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }
    viewModel.stop()
    for _ in 0..<80 {
        if viewModel.isPlaybackPaused && viewModel.canTogglePlayback { break }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    controller.resumeError = MockNativeWallpaperControllerError.resumeFailed
    viewModel.togglePlayback()
    for _ in 0..<80 {
        if controller.resumeCallCount == 1 && !viewModel.isLifecycleBusy { break }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(controller.resumeCallCount == 1)
    #expect(viewModel.isPlaybackPaused)
    #expect(viewModel.playbackButtonTitle == "Play")
    #expect(viewModel.playbackButtonSystemImage == "play.fill")
}

@MainActor
@Test func playbackToggleCoalescesRepeatedClicks() async throws {
    let controller = MockNativeWallpaperController()
    let suiteName = "AppViewModelTests.toggle-repeated-clicks"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    let optimizationStore = VideoOptimizationStore(defaults: defaults)
    optimizationStore.save(
        VideoOptimizationSettings(
            enabled: false,
            allowAV1PassthroughOnHardwareDecode: true,
            transcodeH264ToHEVC: true,
            forceSoftwareAV1Encode: false,
            profile: .quality
        )
    )
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let viewModel = AppViewModel(
        controller: controller,
        optimizationStore: optimizationStore
    )
    let videoURL = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("toggle-repeated-clicks.mp4")
    FileManager.default.createFile(atPath: videoURL.path, contents: Data(), attributes: nil)
    defer { try? FileManager.default.removeItem(at: videoURL) }

    viewModel.selectLocalVideoForPreview(videoURL)
    viewModel.start()
    for _ in 0..<80 {
        if viewModel.isPlaybackActive && viewModel.canTogglePlayback { break }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    viewModel.togglePlayback()
    viewModel.togglePlayback()
    for _ in 0..<80 {
        if viewModel.isPlaybackPaused && viewModel.canTogglePlayback { break }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(controller.stopCallCount == 1)
    #expect(viewModel.isPlaybackPaused)
}

@MainActor
@Test func lockScreenOnlyPlaybackToggleUsesPlayAfterStop() async throws {
    let controller = MockNativeWallpaperController()
    controller.configuredVideoURL = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("lock-only-toggle.mp4")
    controller.statusRunning = false
    controller.statusPaused = true
    controller.statusLockScreenOnly = true
    controller.statusShowOnLockScreen = true
    let viewModel = AppViewModel(controller: controller)

    await viewModel.loadStatus()

    #expect(viewModel.isLockScreenOnlyActive)
    #expect(viewModel.isPlaybackPaused)
    #expect(viewModel.playbackButtonTitle == "Play")
    #expect(viewModel.playbackButtonSystemImage == "play.fill")
    #expect(viewModel.canTogglePlayback)

    viewModel.togglePlayback()
    for _ in 0..<20 {
        if controller.resumeCallCount == 1 && !viewModel.isPlaybackPaused {
            break
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(controller.resumeCallCount == 1)
    #expect(viewModel.isPlaybackPaused == false)
    #expect(viewModel.playbackButtonTitle == "Stop")
    #expect(viewModel.playbackButtonSystemImage == "stop.circle")
}

@MainActor
@Test func staticWallpaperDoesNotEnablePlaybackToggle() async throws {
    let controller = MockNativeWallpaperController()
    let imageURL = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("toggle-static-wallpaper.png")
    FileManager.default.createFile(atPath: imageURL.path, contents: Data(), attributes: nil)
    defer { try? FileManager.default.removeItem(at: imageURL) }
    controller.configuredVideoURL = imageURL
    controller.statusRunning = true
    controller.statusPaused = false

    let viewModel = AppViewModel(controller: controller)
    await viewModel.loadStatus()

    #expect(viewModel.isPlaybackPaused == false)
    #expect(viewModel.canTogglePlayback == false)
    #expect(viewModel.playbackButtonTitle == "Stop")
    #expect(viewModel.playbackButtonSystemImage == "stop.circle")
}

@MainActor
@Test func destinationButtonMovesAPlayingWallpaperButNotAPausedOne() async throws {
    let controller = MockNativeWallpaperController()
    let suiteName = "AppViewModelTests.mutually-exclusive-buttons"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    let optimizationStore = VideoOptimizationStore(defaults: defaults)
    optimizationStore.save(
        VideoOptimizationSettings(
            enabled: false,
            allowAV1PassthroughOnHardwareDecode: true,
            transcodeH264ToHEVC: true,
            forceSoftwareAV1Encode: false,
            profile: .quality
        )
    )
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let viewModel = AppViewModel(
        controller: controller,
        optimizationStore: optimizationStore
    )
    let sourceURL = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("mutually-exclusive-buttons-\(UUID().uuidString).mp4")
    FileManager.default.createFile(atPath: sourceURL.path, contents: Data(), attributes: nil)
    defer { try? FileManager.default.removeItem(at: sourceURL) }

    viewModel.selectLocalVideoForPreview(sourceURL)
    #expect(viewModel.canStart)
    #expect(viewModel.canApplyLockScreenOnly)

    viewModel.start()
    for _ in 0..<40 {
        if viewModel.isRunning { break }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(viewModel.isRunning)
    #expect(viewModel.canStart == false)
    #expect(viewModel.canApplyLockScreenOnly)
    #expect(viewModel.mainSecondaryDestination == .lockScreenOnly)

    viewModel.stop()
    for _ in 0..<40 {
        if viewModel.isPlaybackPaused { break }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(viewModel.isPlaybackPaused)
    #expect(viewModel.canStart == false)
    #expect(viewModel.canApplyLockScreenOnly == false)

    viewModel.applyLockScreenOnly()
    try? await Task.sleep(nanoseconds: 100_000_000)

    #expect(viewModel.isLockScreenOnlyActive == false)

    viewModel.clearWallpaper()
    for _ in 0..<40 {
        if !viewModel.isPlaybackPaused,
           !viewModel.isRunning,
           !viewModel.isLifecycleBusy {
            break
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(viewModel.canStart)
    #expect(viewModel.canApplyLockScreenOnly)
}

@MainActor
@Test func lifecycleActionsPublishDistinctSuccessNotifications() async throws {
    let controller = MockNativeWallpaperController()
    let suiteName = "AppViewModelTests.lifecycle-success-notifications"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    let optimizationStore = VideoOptimizationStore(defaults: defaults)
    optimizationStore.save(
        VideoOptimizationSettings(
            enabled: false,
            allowAV1PassthroughOnHardwareDecode: true,
            transcodeH264ToHEVC: true,
            forceSoftwareAV1Encode: false,
            profile: .quality
        )
    )
    let appSupportURL = FileManager.default.temporaryDirectory
        .appendingPathComponent(
            "lifecycle-success-app-support-\(UUID().uuidString)",
            isDirectory: true
        )
    try FileManager.default.createDirectory(
        at: appSupportURL,
        withIntermediateDirectories: true
    )
    let viewModel = AppViewModel(
        controller: controller,
        optimizationStore: optimizationStore,
        appSupportDirectoryURL: appSupportURL
    )
    let sourceURL = FileManager.default.temporaryDirectory
        .appendingPathComponent(
            "lifecycle-success-notifications-\(UUID().uuidString).mp4"
        )
    FileManager.default.createFile(
        atPath: sourceURL.path,
        contents: Data([0, 0, 0, 0])
    )
    defer {
        try? FileManager.default.removeItem(at: sourceURL)
        try? FileManager.default.removeItem(at: appSupportURL)
        defaults.removePersistentDomain(forName: suiteName)
    }

    viewModel.selectLocalVideoForPreview(sourceURL)
    viewModel.start()
    for _ in 0..<40 {
        if viewModel.successBannerMessage == "Wallpaper started." { break }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }
    #expect(viewModel.successBannerMessage == "Wallpaper started.")

    viewModel.stop()
    for _ in 0..<40 {
        if viewModel.successBannerMessage == "Wallpaper stopped." { break }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }
    #expect(viewModel.successBannerMessage == "Wallpaper stopped.")

    viewModel.clearWallpaper()
    for _ in 0..<40 {
        if viewModel.successBannerMessage == "Wallpaper removed." { break }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }
    #expect(viewModel.successBannerMessage == "Wallpaper removed.")

    viewModel.selectLocalVideoForPreview(sourceURL)
    viewModel.applyLockScreenOnly()
    for _ in 0..<40 {
        if viewModel.successBannerMessage
            == "Wallpaper started on Lock Screen." { break }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }
    #expect(
        viewModel.successBannerMessage
            == "Wallpaper started on Lock Screen."
    )
}

@MainActor
@Test func suspiciousRunningDaemonKeepsStopAvailable() async throws {
    let controller = MockNativeWallpaperController()
    let viewModel = AppViewModel(controller: controller)

    let tempURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("suspicious-running-test.mp4")
    FileManager.default.createFile(atPath: tempURL.path, contents: Data(), attributes: nil)
    defer {
        try? FileManager.default.removeItem(at: tempURL)
    }

    controller.configuredVideoURL = tempURL
    controller.statusRunning = true
    controller.statusPaused = false
    controller.statusHealth = DaemonHealth(
        contract_version: 2,
        available: true,
        fresh: true,
        suspicious: true,
        reason: "time_stuck",
        updated_at: Date().timeIntervalSince1970,
        lag_seconds: 0,
        screens: 1,
        windows: 1,
        player_rate: 1.0,
        stall_events: 1,
        recovery_events: 0,
        consecutive_stall_polls: 1,
        paused: false,
        manual_paused: false,
        low_power_mode: false,
        auto_paused_for_low_power: false,
        pause_on_fullscreen: true,
        fullscreen_app_detected: false,
        auto_paused_for_fullscreen: false,
        blend_interpolation_enabled: false,
        blend_interpolation_active: false,
        scale_mode: "fill"
    )

    await viewModel.loadStatus()

    #expect(viewModel.isRunning)
    #expect(viewModel.isPlaybackActive == false)
    #expect(viewModel.isPlaybackPaused == false)
    #expect(viewModel.canStart == false)
    #expect(viewModel.canStop)
    #expect(viewModel.isStartButtonHighlighted == false)
    #expect(viewModel.isStopButtonHighlighted == false)
}

@MainActor
@Test func futureLoginRegistrationDoesNotRequireLoadedService() async throws {
    let controller = MockNativeWallpaperController()
    controller.statusConfigAutostart = true
    controller.statusAutostart = false
    controller.statusAutostartPlistExists = true
    controller.statusAutostartServiceLoaded = false
    controller.statusAutostartServiceRunning = false
    let viewModel = AppViewModel(controller: controller)

    await viewModel.loadStatus()

    #expect(viewModel.autostartEnabled == true)
    #expect(viewModel.alertMessage == nil)
}

@MainActor @Test
func reopeningGUIAfterCheckingFutureLoginDoesNotStartStoppedWallpaper() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("FutureLoginGUI-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let controller = MockNativeWallpaperController()
    controller.configuredVideoURL = root.appendingPathComponent("source.mp4")
    try Data("video".utf8).write(to: controller.configuredVideoURL!)
    controller.statusConfigAutostart = true
    controller.statusAutostartDeferredSessionID = LockScreenSession.currentIdentifier() ?? "unknown-login-session"
    controller.statusAutostartPlistExists = true
    controller.statusAutostartServiceLoaded = false
    let model = AppViewModel(controller: controller, appSupportDirectoryURL: root,
        previewStateURL: root.appendingPathComponent("preview.json"))
    await model.loadStatus()
    #expect(model.autostartEnabled)
    #expect(controller.startCallCount == 0)
    #expect(!model.isRunning)
    #expect(model.alertMessage == nil)
}

@MainActor
@Test func futureLoginRegistrationDoesNotRequireRunningService() async throws {
    let controller = MockNativeWallpaperController()
    controller.statusConfigAutostart = true
    controller.statusAutostart = false
    controller.statusAutostartPlistExists = true
    controller.statusAutostartServiceLoaded = true
    controller.statusAutostartServiceRunning = false
    let viewModel = AppViewModel(controller: controller)

    await viewModel.loadStatus()

    #expect(viewModel.alertMessage == nil)
}

@MainActor
@Test func toggleAutostartDoesNotHideLaunchAgentWarning() async throws {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("autostart-warning-toggle-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let videoURL = root.appendingPathComponent("wallpaper.mp4")
    try Data([1, 2, 3]).write(to: videoURL, options: .atomic)
    let controller = MockNativeWallpaperController()
    controller.statusConfigAutostart = true
    controller.statusAutostart = false
    controller.statusAutostartPlistExists = false
    controller.statusAutostartServiceLoaded = true
    controller.statusAutostartServiceRunning = false
    let viewModel = AppViewModel(
        controller: controller,
        appSupportDirectoryURL: root,
        previewStateURL: root.appendingPathComponent("preview.json")
    )
    viewModel.selectLocalVideoForPreview(videoURL)
    viewModel.toggleAutostart(true)

    for _ in 0..<40 {
        if !viewModel.isBusy,
           viewModel.alertMessage ==
                "Launch at Login is enabled, but its LaunchAgent plist is missing."
        {
            break
        }
        try await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(
        viewModel.alertMessage
            == "Launch at Login is enabled, but its LaunchAgent plist is missing."
    )
    #expect(
        viewModel.statusMessage
            == "Launch at Login is enabled, but its LaunchAgent plist is missing."
    )
}

@MainActor
@Test func savedAutostartStaysCheckedWhileLoginServiceStartsAndClearsOldWarning() async throws {
    let controller = MockNativeWallpaperController()
    controller.statusConfigAutostart = true
    controller.statusAutostart = false
    controller.statusAutostartPlistExists = true
    controller.statusAutostartServiceLoaded = true
    controller.statusAutostartServiceRunning = false
    let viewModel = AppViewModel(controller: controller)
    await viewModel.loadStatus()
    #expect(viewModel.autostartEnabled)
    #expect(viewModel.alertMessage == nil)
    // A prior app version may have left this transient message visible.
    viewModel.alertMessage = "Launch at Login is enabled, but the AuraFlow LaunchAgent is not running."
    viewModel.statusMessage = viewModel.alertMessage

    controller.statusAutostart = true
    controller.statusAutostartServiceRunning = true
    await viewModel.loadStatus()
    #expect(viewModel.autostartEnabled)
    #expect(viewModel.alertMessage == nil)
    #expect(viewModel.statusMessage == nil)
}

@MainActor
@Test func loginStartsFromSavedPreferenceEvenWhileServiceReportsNotRunning() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("AutostartPending-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let video = root.appendingPathComponent("wallpaper.mp4")
    try Data("fixture".utf8).write(to: video)
    let controller = MockNativeWallpaperController()
    controller.configuredVideoURL = video
    controller.statusConfigAutostart = true
    controller.statusAutostart = false
    controller.statusAutostartPlistExists = true
    controller.statusAutostartServiceLoaded = true
    controller.statusAutostartServiceRunning = false
    let viewModel = AppViewModel(controller: controller, appSupportDirectoryURL: root)
    await viewModel.loadStatus()
    #expect(controller.startCallCount == 1)
    #expect(viewModel.autostartEnabled)
    #expect(viewModel.isRunning)
    #expect(viewModel.alertMessage == nil)
}

@MainActor
@Test func savedAutostartIsVisibleBeforeControllerStatusArrives() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("AutostartInitial-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    var config = ControlConfig.defaultConfig
    config.autostart = true
    try JSONEncoder().encode(config).write(to: root.appendingPathComponent("config.json"))
    let viewModel = AppViewModel(controller: MockNativeWallpaperController(), catalogProvider: MockCatalogProvider(wallpapers: []), appSupportDirectoryURL: root)
    #expect(viewModel.autostartEnabled)
}

@MainActor
@Test(arguments: [true, false])
func autostartDoesNotDuplicateStartingHelperOrConvertLockOnlyMode(serviceRunning: Bool) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("AutostartHandoff-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let video = root.appendingPathComponent("wallpaper.mp4")
    try Data("fixture".utf8).write(to: video)
    let controller = MockNativeWallpaperController()
    controller.configuredVideoURL = video
    controller.statusConfigAutostart = true
    controller.statusAutostartServiceRunning = serviceRunning
    controller.statusLockScreenOnly = !serviceRunning
    let viewModel = AppViewModel(controller: controller, appSupportDirectoryURL: root)
    await viewModel.loadStatus()
    #expect(controller.startCallCount == 0)
    #expect(viewModel.autostartEnabled)
}

@MainActor
@Test func activeLockScreenOnlyWallpaperKeepsStopAvailable() async throws {
    let controller = MockNativeWallpaperController()
    controller.statusRunning = false
    controller.statusPaused = false
    controller.statusLockScreenOnly = true
    controller.statusHealth = DaemonHealth(
        available: true,
        fresh: true,
        suspicious: false,
        reason: "ok"
    )
    let viewModel = AppViewModel(controller: controller)

    await viewModel.loadStatus()

    #expect(viewModel.isLockScreenOnlyActive)
    #expect(viewModel.canStop)

    viewModel.stop()
    for _ in 0..<20 {
        if controller.stopCallCount == 1,
           viewModel.lifecycleState == .paused,
           viewModel.statusMessage == "Lock Screen wallpaper paused." {
            break
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(controller.stopCallCount == 1)
    #expect(viewModel.isLockScreenOnlyActive)
    #expect(viewModel.lifecycleState == .paused)
    #expect(viewModel.statusMessage == "Lock Screen wallpaper paused.")
}

@MainActor
@Test func lifecycleLatestRemoveWinsOverInFlightLock() async throws {
    let controller = MockNativeWallpaperController()
    controller.lockDelay = 0.15
    let defaults = UserDefaults(
        suiteName: "AppViewModelTests.lifecycle-latest-remove"
    )!
    defaults.removePersistentDomain(
        forName: "AppViewModelTests.lifecycle-latest-remove"
    )
    let optimizationStore = VideoOptimizationStore(defaults: defaults)
    optimizationStore.save(
        VideoOptimizationSettings(
            enabled: false,
            allowAV1PassthroughOnHardwareDecode: true,
            transcodeH264ToHEVC: true,
            forceSoftwareAV1Encode: false,
            profile: .quality
        )
    )
    let viewModel = AppViewModel(
        controller: controller,
        optimizationStore: optimizationStore
    )
    let sourceURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("lifecycle-latest-remove.mp4")
    FileManager.default.createFile(
        atPath: sourceURL.path,
        contents: Data([0, 0, 0, 0])
    )
    defer { try? FileManager.default.removeItem(at: sourceURL) }

    viewModel.selectLocalVideoForPreview(sourceURL)
    viewModel.applyLockScreenOnly()
    try? await Task.sleep(nanoseconds: 25_000_000)
    viewModel.clearWallpaper()

    for _ in 0..<80 {
        if controller.clearCallCount == 1,
           viewModel.lifecycleState == .idle,
           !viewModel.isLifecycleBusy {
            break
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(controller.lockCallCount <= 1)
    #expect(controller.clearCallCount == 1)
    #expect(controller.statusLockScreenOnly == false)
    #expect(viewModel.lifecycleState == .idle)
    #expect(viewModel.alertMessage == nil)
}

@MainActor
@Test func startForcesPlaybackWhenSetVideoReturnsSuspiciousRunningState() async throws {
    let controller = MockNativeWallpaperController()
    let defaults = UserDefaults(suiteName: "AppViewModelTests.suspicious-start")!
    defaults.removePersistentDomain(forName: "AppViewModelTests.suspicious-start")
    let optimizationStore = VideoOptimizationStore(defaults: defaults)
    optimizationStore.save(
        VideoOptimizationSettings(
            enabled: false,
            allowAV1PassthroughOnHardwareDecode: true,
            transcodeH264ToHEVC: true,
            forceSoftwareAV1Encode: false,
            profile: .quality
        )
    )
    let viewModel = AppViewModel(controller: controller, optimizationStore: optimizationStore)

    let tempURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("suspicious-start-test.mp4")
    FileManager.default.createFile(atPath: tempURL.path, contents: Data(), attributes: nil)
    defer {
        try? FileManager.default.removeItem(at: tempURL)
    }

    controller.setVideoStatusOverride = ControlStatus(
        running: true,
        config: ControlConfig(
            video_path: tempURL.path,
            playback_speed: 1.0,
            volume: 0.0,
            autostart: false
        ),
        pid: 1234,
        autostart: false,
        paused: false,
        health: DaemonHealth(
            contract_version: 2,
            available: true,
            fresh: true,
            suspicious: true,
            reason: "missing_heartbeat",
            updated_at: Date().timeIntervalSince1970,
            lag_seconds: 0,
            screens: 1,
            windows: 1,
            player_rate: 0,
            stall_events: 0,
            recovery_events: 0,
            consecutive_stall_polls: 0,
            paused: false,
            manual_paused: false,
            low_power_mode: false,
            auto_paused_for_low_power: false,
            pause_on_fullscreen: true,
            fullscreen_app_detected: false,
            auto_paused_for_fullscreen: false,
            blend_interpolation_enabled: false,
            blend_interpolation_active: false,
            scale_mode: "fill"
        )
    )

    viewModel.selectLocalVideoForPreview(tempURL)
    viewModel.start()

    for _ in 0..<20 {
        if controller.startCallCount == 1 && viewModel.isPlaybackActive {
            break
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    #expect(controller.lastConfiguredVideoURL == tempURL)
    #expect(controller.startCallCount == 1)
    #expect(viewModel.isPlaybackActive)
    #expect(viewModel.canStop)
}

private enum MockNativeWallpaperControllerError: Error {
    case resumeFailed
}

final class MockNativeWallpaperController: WallpaperControlling, @unchecked Sendable {
    var lockScreenCapabilities: PlatformCapabilities =
        .modernMacOS26(isAvailable: true)
    var configuredVideoURL: URL?
    var lastConfiguredVideoURL: URL?
    var startCallCount = 0
    var clearCallCount = 0
    /// Remove fails with this, leaving the video as it plays.
    var clearError: (any Error)?
    var resumeCallCount = 0
    var stopCallCount = 0
    var resumeError: Error?
    var statusRunning = false
    var statusPaused: Bool?
    var statusHealth: DaemonHealth?
    var statusVolume = 0.0
    var statusShowOnLockScreen = false
    var lockScreenPlaybackDelay: UInt64 = 0
    var lockScreenPlaybackError: Error?
    var lockScreenPlaybackRequests: [Bool] = []
    var statusLockScreenOnly = false
    var statusConfigAutostart: Bool? = false
    var statusLoginRuntime: WallpaperLoginRuntime?
    var statusAutostartDeferredSessionID: String?
    var statusAutostart: Bool? = false
    var statusAutostartPlistExists: Bool?
    var statusAutostartServiceLoaded: Bool?
    var statusAutostartServiceRunning: Bool?
    var syncLockScreenCallCount = 0
    var statusAfterSyncVideoURL: URL?
    var setVideoStatusOverride: ControlStatus?
    var lockCallCount = 0
    var releaseLockScreenCallCount = 0
    var keepLockScreenWithTerminalCallCount = 0
    var reclaimLockScreenCallCount = 0
    var statusLockScreenSource: URL?
    var lockDelay: TimeInterval = 0
    var prepareLockScreenMediaCallCount = 0
    var prepareLockScreenMediaCancellationCount = 0
    var prepareLockScreenMediaDelay: UInt64 = 0
    var nativeBridgeFailureReasons: [String] = []

    func markNativeLockScreenBridgeUnavailable(reason: String) {
        nativeBridgeFailureReasons.append(reason)
    }

    func status() throws -> ControlStatus {
        statusPayload(running: statusRunning, paused: statusPaused, health: statusHealth)
    }

    func start(videoURL: URL?, speed: Double?) throws -> ControlStatus {
        startCallCount += 1
        startKeptLockScreenVideos.append(nil)
        if let videoURL {
            configuredVideoURL = videoURL
            lastConfiguredVideoURL = videoURL
        }
        statusRunning = true
        statusPaused = false
        statusLockScreenOnly = false
        statusLockScreenSource = nil
        // As the native controller: Start keeps the saved Lock Screen setting.
        statusHealth = nil
        return statusPayload(running: true, paused: false, health: nil)
    }

    /// The Lock Screen video each Start kept, nil for a plain Start.
    var startKeptLockScreenVideos: [URL?] = []

    func start(videoURL: URL?, speed: Double?, lockScreen: DesktopVideoLockScreen) throws -> ControlStatus {
        _ = try start(videoURL: videoURL, speed: speed)
        switch lockScreen {
        case .preference: break
        case .off: statusShowOnLockScreen = false
        case .sameVideo: statusShowOnLockScreen = true
        case .keep(let url):
            statusShowOnLockScreen = true
            startKeptLockScreenVideos[startKeptLockScreenVideos.count - 1] = url
            statusLockScreenSource = url.standardizedFileURL
        }
        return try status()
    }

    func clearLockScreenVideo() async throws -> ControlStatus {
        _ = try await setShowOnLockScreen(false)
        statusLockScreenSource = nil
        return try status()
    }

    func resume() throws -> ControlStatus {
        resumeCallCount += 1
        if let resumeError {
            throw resumeError
        }
        statusRunning = true
        statusPaused = false
        statusHealth = nil
        return statusPayload(running: true, paused: false, health: nil)
    }

    func stop() throws -> ControlStatus {
        stopCallCount += 1
        statusRunning = false
        statusPaused = true
        statusHealth = nil
        return statusPayload(running: false, paused: true, health: nil)
    }

    func clearWallpaper() async throws -> ControlStatus {
        clearCallCount += 1
        if let clearError { throw clearError }
        statusRunning = false
        statusPaused = false
        configuredVideoURL = nil
        lastConfiguredVideoURL = nil
        statusHealth = nil
        statusLockScreenOnly = false
        statusLockScreenSource = nil
        return statusPayload(running: false, paused: false, health: nil)
    }

    func installLockScreenVideo(_ videoURL: URL, placement: LockScreenVideoPlacement) throws -> ControlStatus {
        lockCallCount += 1
        if lockDelay > 0 {
            Thread.sleep(forTimeInterval: lockDelay)
        }
        statusShowOnLockScreen = true
        statusLockScreenSource = videoURL.standardizedFileURL
        if placement == .besideDesktop {
            if configuredVideoURL?.standardizedFileURL == statusLockScreenSource { statusLockScreenSource = nil }
            return try status()
        }
        statusRunning = false
        statusPaused = false
        statusLockScreenOnly = true
        configuredVideoURL = nil
        statusHealth = DaemonHealth(
            available: true,
            fresh: true,
            suspicious: false,
            reason: "lock-screen-only"
        )
        return statusPayload(
            running: false,
            paused: false,
            health: statusHealth
        )
    }

    func keepLockScreenWithTerminal() throws {
        keepLockScreenWithTerminalCallCount += 1
    }

    /// The Lock Screen-only helper prepares the lock once this is true.
    var lockScreenOnlyHelperReady = true
    /// Why the helper is not ready when the wait ends; nil once ready.
    var lockScreenOnlyNotReadyReason = "its helper is still starting"
    var lockScreenOnlyReadinessWaits = 0

    func lockScreenOnlyReadiness(timeout: TimeInterval) async -> String? {
        lockScreenOnlyReadinessWaits += 1
        let deadline = Date().addingTimeInterval(timeout)
        while statusLockScreenOnly, !lockScreenOnlyHelperReady {
            guard Date() < deadline else { return lockScreenOnlyNotReadyReason }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        return nil
    }

    func releaseLockScreenToTerminal() async throws -> ControlStatus {
        releaseLockScreenCallCount += 1
        statusLockScreenSource = nil
        return statusPayload(running: statusRunning, paused: statusPaused, health: statusHealth)
    }

    func reclaimLockScreen() async throws -> ControlStatus {
        reclaimLockScreenCallCount += 1
        return statusPayload(running: statusRunning, paused: statusPaused, health: statusHealth)
    }

    func prepareLockScreenMedia(videoURL: URL) async throws {
        prepareLockScreenMediaCallCount += 1
        guard prepareLockScreenMediaDelay > 0 else { return }
        do {
            try await Task.sleep(nanoseconds: prepareLockScreenMediaDelay)
        } catch {
            prepareLockScreenMediaCancellationCount += 1
            throw error
        }
    }

    func setVideo(_ url: URL) throws -> ControlStatus {
        configuredVideoURL = url
        lastConfiguredVideoURL = url
        if let setVideoStatusOverride {
            return setVideoStatusOverride
        }
        statusRunning = false
        statusPaused = true
        statusHealth = nil
        return statusPayload(running: false, paused: true, health: nil)
    }

    func setSpeed(_ speed: Double) async throws -> ControlStatus {
        try status()
    }

    func setInterpolation(_ enabled: Bool) throws -> ControlStatus {
        try status()
    }

    func setVolume(_ volume: Double) async throws -> ControlStatus {
        statusVolume = volume
        return try status()
    }

    func setPauseOnFullscreen(_ enabled: Bool) throws -> ControlStatus {
        try status()
    }

    func setShowOnLockScreen(_ enabled: Bool) async throws -> ControlStatus {
        lockScreenPlaybackRequests.append(enabled)
        if lockScreenPlaybackDelay > 0 {
            try await Task.sleep(nanoseconds: lockScreenPlaybackDelay)
        }
        if let lockScreenPlaybackError { throw lockScreenPlaybackError }
        statusShowOnLockScreen = enabled
        return try status()
    }

    func syncLockScreenSaver() throws {
        syncLockScreenCallCount += 1
        if let statusAfterSyncVideoURL {
            configuredVideoURL = statusAfterSyncVideoURL
        }
    }

    func beginLockScreenPreview() throws -> ControlStatus {
        try status()
    }

    func endLockScreenPreview() throws -> ControlStatus {
        try status()
    }

    func setScaleMode(_ mode: WallpaperScaleMode) throws -> ControlStatus {
        try status()
    }

    func setAutostart(_ enabled: Bool) throws -> ControlStatus {
        statusConfigAutostart = enabled
        statusAutostart = enabled
        statusAutostartDeferredSessionID = enabled ? (LockScreenSession.currentIdentifier() ?? "unknown-login-session") : nil
        return try status()
    }

    func metrics() throws -> DaemonMetrics {
        DaemonMetrics(running: false)
    }

    private func statusPayload(
        running: Bool,
        paused: Bool? = nil,
        health: DaemonHealth? = nil
    ) -> ControlStatus {
        ControlStatus(
            running: running,
            config: ControlConfig(
                video_path: configuredVideoURL?.path ?? "",
                playback_speed: 1.0,
                volume: statusVolume,
                autostart: statusConfigAutostart,
                show_on_lock_screen: statusShowOnLockScreen,
                autostart_deferred_session_id: statusAutostartDeferredSessionID,
                login_wallpaper_runtime: statusLoginRuntime
            ),
            pid: running ? 1234 : nil,
            autostart: statusAutostart,
            paused: paused ?? !running,
            health: health,
            lock_screen_only: statusLockScreenOnly,
            lock_screen_source: statusLockScreenSource?.path,
            autostart_plist_exists: statusAutostartPlistExists,
            autostart_service_loaded: statusAutostartServiceLoaded,
            autostart_service_running: statusAutostartServiceRunning
        )
    }
}

actor MockCatalogProvider: WallpaperCatalogProviding {
    let wallpapers: [CatalogWallpaper]

    init(wallpapers: [CatalogWallpaper]) {
        self.wallpapers = wallpapers
    }

    func loadCachedCatalog() async -> [CatalogWallpaper]? {
        wallpapers
    }

    func fetchCatalog() async throws -> [CatalogWallpaper] {
        wallpapers
    }

    func resolveDownloadURL(for wallpaper: CatalogWallpaper) async throws -> URL {
        wallpaper.sources.first?.url ?? URL(string: "https://example.com/fallback.mp4")!
    }
}

actor SlowPagedCatalogProvider: WallpaperCatalogProviding, WallpaperCatalogPaging {
    let initial: [CatalogWallpaper]
    let next: [CatalogWallpaper]
    private(set) var pageRequestCount = 0

    init(initial: [CatalogWallpaper], next: [CatalogWallpaper]) {
        self.initial = initial
        self.next = next
    }

    func loadCachedCatalog() async -> [CatalogWallpaper]? { initial }
    func fetchCatalog() async throws -> [CatalogWallpaper] { initial }

    func resolveDownloadURL(for wallpaper: CatalogWallpaper) async throws -> URL {
        URL(string: "https://example.com/fallback.mp4")!
    }

    func fetchNextCatalogPage() async throws -> CatalogPage {
        pageRequestCount += 1
        try await Task.sleep(nanoseconds: 50_000_000)
        return CatalogPage(wallpapers: next, hasMore: true)
    }
}

actor SequencePagedCatalogProvider: WallpaperCatalogProviding, WallpaperCatalogPaging {
    let initial: [CatalogWallpaper]
    private var pages: [CatalogPage]
    private(set) var pageRequestCount = 0

    init(initial: [CatalogWallpaper], pages: [CatalogPage]) {
        self.initial = initial
        self.pages = pages
    }

    func loadCachedCatalog() async -> [CatalogWallpaper]? { initial }
    func fetchCatalog() async throws -> [CatalogWallpaper] { initial }

    func resolveDownloadURL(for wallpaper: CatalogWallpaper) async throws -> URL {
        URL(string: "https://example.com/fallback.mp4")!
    }

    func fetchNextCatalogPage() async throws -> CatalogPage {
        pageRequestCount += 1
        guard !pages.isEmpty else {
            return CatalogPage(wallpapers: [], hasMore: false)
        }
        return pages.removeFirst()
    }
}

actor SearchableCatalogProvider: WallpaperCatalogProviding, WallpaperCatalogSearching {
    let initial: [CatalogWallpaper]
    let searchResults: [CatalogWallpaper]
    private(set) var queries: [String] = []

    init(initial: [CatalogWallpaper], searchResults: [CatalogWallpaper]) {
        self.initial = initial
        self.searchResults = searchResults
    }

    func loadCachedCatalog() async -> [CatalogWallpaper]? { initial }
    func fetchCatalog() async throws -> [CatalogWallpaper] { initial }

    func resolveDownloadURL(for wallpaper: CatalogWallpaper) async throws -> URL {
        URL(string: "https://example.com/fallback.mp4")!
    }

    func searchCatalog(query: String) async throws -> [CatalogWallpaper] {
        queries.append(query)
        return searchResults
    }
}

actor DelayedSearchCatalogProvider: WallpaperCatalogProviding, WallpaperCatalogSearching {
    let results: [String: (UInt64, [CatalogWallpaper])]

    init(results: [String: (UInt64, [CatalogWallpaper])]) {
        self.results = results
    }

    func loadCachedCatalog() async -> [CatalogWallpaper]? { [] }
    func fetchCatalog() async throws -> [CatalogWallpaper] { [] }

    func resolveDownloadURL(for wallpaper: CatalogWallpaper) async throws -> URL {
        URL(string: "https://example.com/fallback.mp4")!
    }

    func searchCatalog(query: String) async throws -> [CatalogWallpaper] {
        let normalized = query.lowercased()
        guard let (delay, wallpapers) = results[normalized] else { return [] }
        try? await Task.sleep(nanoseconds: delay)
        return wallpapers
    }
}

actor FailingCatalogProvider: WallpaperCatalogProviding {
    func loadCachedCatalog() async -> [CatalogWallpaper]? {
        nil
    }

    func fetchCatalog() async throws -> [CatalogWallpaper] {
        throw URLError(.notConnectedToInternet)
    }

    func resolveDownloadURL(for wallpaper: CatalogWallpaper) async throws -> URL {
        throw URLError(.badURL)
    }
}

@Test func nativeLiquidGlassButtonProtectionDarkensBrightSurfacesForLightLabels() {
    let opacity = AuraControlSurfaceMetrics.nativeProtectionOpacity(
        tone: .light,
        adaptiveProtection: 0.68,
        isPressed: false,
        isSelected: false,
        isEmphasized: false
    )

    #expect(opacity >= 0.38)
    #expect(opacity <= 0.42)
}

@Test func freshInstallEnablesLockScreenPlaybackByDefault() {
    #expect(ControlConfig.defaultConfig.show_on_lock_screen == true)
}

@Test func nativeLiquidGlassButtonProtectionDoesNotBlowOutDarkLabels() {
    let opacity = AuraControlSurfaceMetrics.nativeProtectionOpacity(
        tone: .dark,
        adaptiveProtection: 0.68,
        isPressed: true,
        isSelected: true,
        isEmphasized: true
    )

    #expect(opacity <= 0.20)
}

@Test func nativeLiquidGlassButtonSelectionKeepsSurfaceWithinContrastLimit() {
    let normal = AuraControlSurfaceMetrics.nativeProtectionOpacity(
        tone: .light,
        adaptiveProtection: 0.10,
        isPressed: false,
        isSelected: false,
        isEmphasized: false
    )
    let selected = AuraControlSurfaceMetrics.nativeProtectionOpacity(
        tone: .light,
        adaptiveProtection: 0.10,
        isPressed: false,
        isSelected: true,
        isEmphasized: true
    )

    #expect(selected > normal)
    #expect(selected <= 0.42)
}

@MainActor
@Test func lockScreenPlaybackToggleStaysResponsiveAndLatestChoiceWins() async throws {
    let controller = MockNativeWallpaperController()
    controller.statusShowOnLockScreen = true
    controller.lockScreenPlaybackDelay = 150_000_000
    let viewModel = AppViewModel(controller: controller)
    await viewModel.loadStatus()
    viewModel.toggleShowOnLockScreen(false)
    #expect(!viewModel.showOnLockScreenEnabled)
    #expect(viewModel.isUpdatingLockScreenPlayback)
    #expect(viewModel.canToggleShowOnLockScreen)
    // Permit the first operation to start, then change the desired state while
    // its provider is still working. Polling must not undo that UI choice.
    try await Task.sleep(nanoseconds: 40_000_000)
    await viewModel.loadStatus()
    #expect(!viewModel.showOnLockScreenEnabled)
    viewModel.toggleShowOnLockScreen(true)
    #expect(viewModel.showOnLockScreenEnabled)
    for _ in 0..<60 {
        if !viewModel.isUpdatingLockScreenPlayback { break }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
    #expect(!viewModel.isUpdatingLockScreenPlayback)
    #expect(!viewModel.isBusy)
    #expect(viewModel.showOnLockScreenEnabled)
    #expect(controller.lockScreenPlaybackRequests == [false, true])
}

@MainActor
@Test func failedLockScreenPlaybackToggleRestoresConfirmedState() async throws {
    let controller = MockNativeWallpaperController()
    controller.statusShowOnLockScreen = true
    controller.lockScreenPlaybackError = CocoaError(.fileWriteNoPermission)
    let viewModel = AppViewModel(controller: controller)
    await viewModel.loadStatus()
    viewModel.toggleShowOnLockScreen(false)
    for _ in 0..<60 {
        if !viewModel.isUpdatingLockScreenPlayback { break }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
    #expect(viewModel.showOnLockScreenEnabled)
    #expect(!viewModel.isBusy)
    #expect(viewModel.alertMessage?.contains("Failed to update Lock Screen") == true)
}

// MARK: Main panel

@MainActor
private func mainPanelModel(_ name: String) -> (AppViewModel, MockNativeWallpaperController, URL, URL, () -> Void) {
    let controller = MockNativeWallpaperController()
    // A new install plays on the Lock Screen too (no saved setting means on).
    controller.statusShowOnLockScreen = true
    let suiteName = "AppViewModelTests.main-panel-\(name)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    let optimizationStore = VideoOptimizationStore(defaults: defaults)
    optimizationStore.save(VideoOptimizationSettings(enabled: false, allowAV1PassthroughOnHardwareDecode: true,
                                                     transcodeH264ToHEVC: true, forceSoftwareAV1Encode: false,
                                                     profile: .quality))
    let viewModel = AppViewModel(controller: controller, optimizationStore: optimizationStore)
    let directory = URL(fileURLWithPath: NSTemporaryDirectory())
    let first = directory.appendingPathComponent("main-panel-\(name)-first-\(UUID().uuidString).mp4")
    let second = directory.appendingPathComponent("main-panel-\(name)-second-\(UUID().uuidString).mp4")
    FileManager.default.createFile(atPath: first.path, contents: Data(), attributes: nil)
    FileManager.default.createFile(atPath: second.path, contents: Data(), attributes: nil)
    return (viewModel, controller, first, second, {
        try? FileManager.default.removeItem(at: first)
        try? FileManager.default.removeItem(at: second)
        defaults.removePersistentDomain(forName: suiteName)
    })
}

@MainActor
private func waitForLifecycle(_ viewModel: AppViewModel, until condition: () -> Bool) async {
    for _ in 0..<60 {
        if condition() && !viewModel.isLifecycleBusy && !viewModel.lifecycleViewModel.hasActiveOrPendingLifecycleOperation {
            return
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }
}

@MainActor
@Test func mainPanelMovesAWallpaperBetweenTheDesktopAndTheLockScreenOnly() async throws {
    let (viewModel, controller, first, _, cleanup) = mainPanelModel("destination")
    defer { cleanup() }

    viewModel.selectLocalVideoForPreview(first)
    #expect(viewModel.mainPrimaryAction == .setWallpaper)
    #expect(viewModel.nowPlaying.phase == .preview)
    viewModel.performMainPrimaryAction()
    await waitForLifecycle(viewModel) { viewModel.isRunning }
    #expect(viewModel.nowPlaying.phase == .playing)
    #expect(viewModel.nowPlaying.detail.hasPrefix("Desktop"))

    viewModel.performMainSecondaryAction()
    await waitForLifecycle(viewModel) { viewModel.isLockScreenOnlyActive }
    #expect(controller.lockCallCount == 1)
    #expect(controller.clearCallCount == 0)
    #expect(viewModel.isLockScreenOnlyActive)
    #expect(viewModel.nowPlaying.detail.hasPrefix("Lock Screen only"))
    // Lock Screen Only stays where it is; the small button brings it back.
    #expect(viewModel.mainSecondaryDestination == .lockScreenOnly)
    #expect(!viewModel.canPerformMainSecondaryAction)
    #expect(viewModel.canApplyLockScreenOnly == false)
    #expect(viewModel.showsReturnToDesktop && viewModel.canReturnLockScreenWallpaperToDesktop)

    viewModel.returnLockScreenWallpaperToDesktop()
    await waitForLifecycle(viewModel) { viewModel.isRunning && !viewModel.isLockScreenOnlyActive }
    #expect(!viewModel.showsReturnToDesktop)
    #expect(controller.startCallCount == 2)
    #expect(controller.resumeCallCount == 0)
    #expect(controller.lastConfiguredVideoURL == first)
    #expect(viewModel.isLockScreenOnlyActive == false)
    #expect(viewModel.mainSecondaryDestination == .lockScreenOnly)
}

@MainActor
@Test func applyingAnotherWallpaperWhilePausedStartsItFreshInsteadOfResuming() async throws {
    let (viewModel, controller, first, second, cleanup) = mainPanelModel("paused-replace")
    defer { cleanup() }

    viewModel.selectLocalVideoForPreview(first)
    viewModel.start()
    await waitForLifecycle(viewModel) { viewModel.isRunning }
    viewModel.performMainPrimaryAction()
    await waitForLifecycle(viewModel) { viewModel.isPlaybackPaused }
    #expect(viewModel.mainPrimaryAction == .resume)
    #expect(viewModel.nowPlaying.phase == .paused)
    // Paused on the same wallpaper: only Resume, no destination change.
    #expect(viewModel.canStart == false)
    #expect(viewModel.canApplyLockScreenOnly == false)

    viewModel.selectLocalVideoForPreview(second)
    #expect(viewModel.mainPrimaryAction == .apply)
    #expect(viewModel.nowPlaying.detail.contains("Previewing “"))
    viewModel.performMainPrimaryAction()
    await waitForLifecycle(viewModel) { controller.startCallCount == 2 }

    #expect(controller.lastConfiguredVideoURL == second)
    #expect(controller.resumeCallCount == 0)
    #expect(controller.clearCallCount == 0)
    #expect(viewModel.isPlaybackPaused == false)
    #expect(viewModel.mainPrimaryAction == .pause)
}

@MainActor
@Test func previewingTheAppliedWallpaperAgainKeepsOnlyPauseAndResume() async throws {
    let (viewModel, controller, first, _, cleanup) = mainPanelModel("same-preview")
    defer { cleanup() }

    viewModel.selectLocalVideoForPreview(first)
    viewModel.start()
    await waitForLifecycle(viewModel) { viewModel.isRunning }
    viewModel.selectLocalVideoForPreview(first)

    #expect(viewModel.isPreviewingReplacement == false)
    #expect(viewModel.mainPrimaryAction == .pause)
    #expect(viewModel.canStart == false)
    #expect(controller.startCallCount == 1)
}

@MainActor
@Test func nowPlayingNamesTheWallpaperAndSaysWhenNothingIsChosen() async throws {
    let (viewModel, _, first, _, cleanup) = mainPanelModel("summary")
    defer { cleanup() }

    #expect(viewModel.nowPlaying.phase == .none)
    #expect(viewModel.canPerformMainPrimaryAction == false)
    #expect(viewModel.canPerformMainSecondaryAction == false)

    viewModel.selectLocalVideoForPreview(first)
    #expect(viewModel.nowPlaying.title == viewModel.wallpaperDisplayTitle(for: viewModel.currentVideoURL))
    #expect(viewModel.nowPlaying.title.isEmpty == false)
    #expect(viewModel.nowPlaying.detail == "Preview · not applied yet")
}

private final class MenuIdleTerminal: TerminalWallpaperControlling, @unchecked Sendable {
    private let idle = TerminalWallpaperStatus(running: false, config: .defaultConfig)
    func reconcileLockScreenIfRunning() throws {}
    func reconcileDeferredRuntimeUpdateIfRunning() throws -> Bool { false }
    func ensureCanStart() throws {}
    func status() throws -> TerminalWallpaperStatus { idle }
    func start(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus { idle }
    func startLockScreenOnly(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus { idle }
    func stop() throws -> TerminalWallpaperStatus { idle }
    func setPlaybackPaused(_ paused: Bool) throws -> TerminalWallpaperStatus { idle }
    func terminate() throws -> TerminalWallpaperStatus { idle }
    func restart(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus { idle }
    func update(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus { idle }
    func updateScaleMode(_ mode: TerminalScaleMode) throws -> TerminalWallpaperStatus { idle }
    func resize(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus { idle }
    func setLaunchAtLogin(_ enabled: Bool, config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus { idle }
    func setPauseOnFullscreen(_ enabled: Bool, config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus { idle }
}

@MainActor
@Test func menuBarOffersTheThreePlacesAndAsksBeforeRemoving() async throws {
    let (viewModel, controller, first, second, cleanup) = mainPanelModel("menu-bar")
    defer { cleanup() }
    let terminal = TerminalWallpaperViewModel(controller: MenuIdleTerminal(), resolveExecutable: { _ in nil },
                                              runtimeRecoveryInterval: 0)
    func menu() -> AuraFlowStatusMenuState {
        AuraFlowApplication.statusMenuState(viewModel: viewModel, terminal: terminal)
    }

    // The same three places as the main window, each always under one name.
    viewModel.selectLocalVideoForPreview(first)
    #expect(menu().primaryTitle == "Set on Both" && menu().canPerformPrimary)
    #expect(menu().destinationTitle == "Set on Lock Screen" && menu().canChangeDestination)
    #expect(menu().returnToDesktopTitle == "Set on Desktop" && menu().showsReturnToDesktop && menu().canReturnToDesktop)
    #expect(menu().currentPlaybackTitle == nil)
    viewModel.place(.both)
    await waitForLifecycle(viewModel) { viewModel.isRunning && !viewModel.isReplacingWallpaper }
    #expect(menu().primaryTitle == "Set on Both" && !menu().canPerformPrimary, "It already plays on both")
    #expect(menu().currentPlaybackTitle == "Pause Wallpaper" && menu().canToggleCurrentPlayback)
    #expect(menu().nowPlayingDetail.hasSuffix("Playing"))

    // Another wallpaper in the preview can go to either place.
    viewModel.selectLocalVideoForPreview(second)
    #expect(menu().canPerformPrimary && menu().canChangeDestination && menu().canReturnToDesktop)
    #expect(!menu().canKeepCurrent)
    viewModel.place(.both)
    await waitForLifecycle(viewModel) { controller.startCallCount == 2 && !viewModel.isReplacingWallpaper }
    #expect(controller.lastConfiguredVideoURL == second && controller.clearCallCount == 0)

    // Remove asks first, from the menu bar as from the More button.
    #expect(menu().canRemove)
    viewModel.requestRemoveWallpaper()
    #expect(viewModel.isRemoveConfirmationPresented)
    try? await Task.sleep(nanoseconds: 100_000_000)
    #expect(controller.clearCallCount == 0)
    viewModel.confirmRemoveWallpaper()
    await waitForLifecycle(viewModel) { controller.clearCallCount == 1 }
    #expect(controller.clearCallCount == 1 && !viewModel.isRemoveConfirmationPresented)
}

@MainActor
@Test func lockOnlyWithAnotherWallpaperKeepsTheDesktopAndOnePauseCoversBoth() async throws {
    let (viewModel, controller, first, second, cleanup) = mainPanelModel("lock-beside-desktop")
    defer { cleanup() }

    viewModel.selectLocalVideoForPreview(first)
    viewModel.performMainPrimaryAction()
    await waitForLifecycle(viewModel) { viewModel.isRunning }

    // Another wallpaper in the preview goes to the Lock Screen only.
    viewModel.selectLocalVideoForPreview(second)
    #expect(viewModel.mainSecondaryDestination == .lockScreenOnly && viewModel.canPerformMainSecondaryAction)
    viewModel.performMainSecondaryAction()
    await waitForLifecycle(viewModel) { viewModel.separateLockScreenVideoURL != nil }

    #expect(controller.lockCallCount == 1 && controller.clearCallCount == 0 && controller.startCallCount == 1)
    #expect(viewModel.isRunning && !viewModel.isLockScreenOnlyActive, "The Desktop keeps playing")
    #expect(viewModel.separateLockScreenVideoURL == second.standardizedFileURL)
    #expect(!viewModel.isPreviewingReplacement, "The preview already plays on the Lock Screen")
    #expect(viewModel.mainPrimaryAction == .pause)
    #expect(viewModel.nowPlaying.detail.contains("Lock Screen: “"))
    #expect(viewModel.nowPlaying.detail.hasSuffix("Playing"))

    // One Pause covers both places.
    viewModel.performMainPrimaryAction()
    await waitForLifecycle(viewModel) { viewModel.isPlaybackPaused }
    #expect(controller.stopCallCount == 1 && viewModel.mainPrimaryAction == .resume)
    #expect(viewModel.separateLockScreenVideoURL == second.standardizedFileURL)
    viewModel.performMainPrimaryAction()
    await waitForLifecycle(viewModel) { !viewModel.isPlaybackPaused }
    #expect(controller.resumeCallCount == 1 && viewModel.isRunning)

    // Desktop + Lock Screen plays the preview on both places again.
    #expect(viewModel.mainSecondaryDestination == .desktopAndLockScreen && viewModel.canPerformMainSecondaryAction)
    viewModel.performMainSecondaryAction()
    await waitForLifecycle(viewModel) { controller.startCallCount == 2 }
    #expect(viewModel.separateLockScreenVideoURL == nil)
    #expect(controller.lastConfiguredVideoURL?.standardizedFileURL == second.standardizedFileURL)
    #expect(viewModel.mainSecondaryDestination == .lockScreenOnly)
}

@MainActor
@Test func lockScreenOnlyComparesThePreviewWithTheLockScreenVideoNotTheDesktopOne() async throws {
    let (viewModel, controller, first, second, cleanup) = mainPanelModel("lock-only-preview")
    defer { cleanup() }

    // Desktop + Lock with the first, then the second on the Lock Screen only
    // after the Desktop was removed.
    viewModel.selectLocalVideoForPreview(first)
    viewModel.performMainPrimaryAction()
    await waitForLifecycle(viewModel) { viewModel.isRunning }
    viewModel.selectLocalVideoForPreview(second)
    viewModel.applyLockScreenOnly()
    await waitForLifecycle(viewModel) { viewModel.separateLockScreenVideoURL != nil }
    viewModel.selectLocalVideoForPreview(first)
    viewModel.applyLockScreenOnly()
    await waitForLifecycle(viewModel) { viewModel.isLockScreenOnlyActive }
    #expect(controller.lockCallCount == 2)
    #expect(viewModel.lockScreenOnlyVideoURL == first.standardizedFileURL)

    // The Lock Screen's own wallpaper in the preview is not "another one".
    #expect(!viewModel.isPreviewingReplacement && viewModel.mainPrimaryAction == .pause)
    #expect(!viewModel.nowPlaying.detail.contains("Previewing"))
    #expect(viewModel.nowPlaying.detail.hasPrefix("Lock Screen only"))

    // Another one is, and Keep Current brings the Lock Screen's back.
    viewModel.selectLocalVideoForPreview(second)
    #expect(viewModel.isPreviewingReplacement && viewModel.mainPrimaryAction == .apply)
    viewModel.keepCurrentWallpaper()
    #expect(viewModel.currentVideoURL?.standardizedFileURL == first.standardizedFileURL)
    #expect(!viewModel.isPreviewingReplacement && viewModel.mainPrimaryAction == .pause)
}

@MainActor
@Test func aVideoGoesToTheLockScreenBesideAWallpaperEngineDesktop() async throws {
    let (viewModel, controller, first, _, cleanup) = mainPanelModel("web-desktop-video-lock")
    defer { cleanup() }
    let web = viewModel.wallpaperEngine
    var webRunning = true
    web.runtimeIsActive = { webRunning }
    web.runningProjectReader = { nil }
    web.removeWallpaper = { webRunning = false }
    web.refreshRuntime()
    #expect(viewModel.desktopWallpaperKind == .web && viewModel.lockScreenOnlyKind == nil)

    viewModel.selectLocalVideoForPreview(first)
    #expect(viewModel.mainSecondaryDestination == .lockScreenOnly && viewModel.placesPreviewBesideDesktop)
    #expect(viewModel.canPerformMainSecondaryAction)
    viewModel.performMainSecondaryAction()
    await waitForLifecycle(viewModel) { viewModel.isLockScreenOnlyActive }

    // The Web wallpaper keeps the Desktop.
    #expect(controller.lockCallCount == 1 && controller.startCallCount == 0 && webRunning)
    #expect(viewModel.desktopWallpaperKind == .web && viewModel.lockScreenOnlyKind == .video)
    #expect(viewModel.nowPlaying.detail.hasPrefix("Wallpaper Engine · Desktop · Lock Screen: “"))
    #expect(!viewModel.isPreviewingReplacement && viewModel.mainPrimaryAction == .pause)

    // Pause covers what can pause: the Lock Screen video.
    #expect(viewModel.canTogglePlayback)
    viewModel.togglePlayback()
    await waitForLifecycle(viewModel) { viewModel.isPlaybackPaused }
    #expect(controller.stopCallCount == 1 && webRunning)

    // Remove removes both.
    viewModel.clearWallpaper()
    await waitForLifecycle(viewModel) { controller.clearCallCount == 1 && !web.runtimeActive }
    #expect(!webRunning && controller.clearCallCount == 1)
}

@MainActor
@Test func applyWhileAWallpaperPlaysOnlyOnTheLockScreenSetsTheNewOneOnTheDesktop() async throws {
    let (viewModel, controller, first, second, cleanup) = mainPanelModel("lock-only-apply-desktop")
    defer { cleanup() }
    viewModel.selectLocalVideoForPreview(first)
    viewModel.applyLockScreenOnly()
    await waitForLifecycle(viewModel) { viewModel.isLockScreenOnlyActive }
    #expect(controller.lockCallCount == 1 && controller.startCallCount == 0)

    // Another wallpaper: Apply sets it on the Desktop and the Lock Screen;
    // the other button keeps the choice of the Lock Screen only.
    viewModel.selectLocalVideoForPreview(second)
    #expect(viewModel.mainPrimaryAction == .apply && viewModel.canPerformMainPrimaryAction)
    #expect(viewModel.mainSecondaryDestination == .lockScreenOnly && viewModel.canPerformMainSecondaryAction)
    viewModel.performMainPrimaryAction()
    await waitForLifecycle(viewModel) { controller.startCallCount == 1 }
    #expect(controller.lockCallCount == 1, "Apply must not go to the Lock Screen only again")
    #expect(!viewModel.isLockScreenOnlyActive && viewModel.isRunning)
    #expect(viewModel.nowPlaying.detail.hasPrefix("Desktop + Lock Screen"))
}

@MainActor
@Test func lockScreenOnlyStillReplacesOnlyTheLockScreenFromTheOtherButton() async throws {
    let (viewModel, controller, first, second, cleanup) = mainPanelModel("lock-only-replace-lock")
    defer { cleanup() }
    viewModel.selectLocalVideoForPreview(first)
    viewModel.applyLockScreenOnly()
    await waitForLifecycle(viewModel) { viewModel.isLockScreenOnlyActive }
    viewModel.selectLocalVideoForPreview(second)
    viewModel.performMainSecondaryAction()
    await waitForLifecycle(viewModel) { controller.lockCallCount == 2 }
    #expect(controller.startCallCount == 0 && viewModel.isLockScreenOnlyActive)
    #expect(viewModel.lockScreenOnlyVideoURL == second.standardizedFileURL)
    // The one playing there can still move to the Desktop, and the preview
    // of another wallpaper does not take its place.
    #expect(viewModel.mainSecondaryDestination == .lockScreenOnly)
    viewModel.selectLocalVideoForPreview(first)
    #expect(viewModel.canReturnLockScreenWallpaperToDesktop)
    viewModel.returnLockScreenWallpaperToDesktop()
    await waitForLifecycle(viewModel) { viewModel.isRunning && !viewModel.isLockScreenOnlyActive }
    #expect(controller.lastConfiguredVideoURL == second.standardizedFileURL)
}

@MainActor
@Test func theMainWindowShowsWallpaperEngineResults() async throws {
    let (viewModel, _, _, _, cleanup) = mainPanelModel("web-banners")
    defer { cleanup() }
    viewModel.wallpaperEngine.onRuntimeSuccess("Ocean is playing on the Desktop.")
    #expect(viewModel.successBannerMessage == "Ocean is playing on the Desktop.")
    viewModel.wallpaperEngine.onRuntimeFailure("Wallpaper Engine could not start: helper missing")
    #expect(viewModel.alertMessage == "Wallpaper Engine could not start: helper missing")
}

/// A video converted for playback keeps its wallpaper's name on the Desktop
/// and the Lock Screen, also after AuraFlow opens again. It used to show the
/// file name of the converted copy, a long hash.
@MainActor
@Test func aConvertedVideoKeepsItsWallpapersName() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("prepared-sources-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("Samurai Spirit.webm")
    let prepared = root.appendingPathComponent("OptimizedVideos/2c40bc03f998be5d.mp4")
    try FileManager.default.createDirectory(at: prepared.deletingLastPathComponent(), withIntermediateDirectories: true)
    for url in [source, prepared] { FileManager.default.createFile(atPath: url.path, contents: Data()) }
    let model = AppViewModel(controller: MockNativeWallpaperController(), catalogProvider: MockCatalogProvider(wallpapers: []), appSupportDirectoryURL: root)
    #expect(model.wallpaperDisplayTitle(for: prepared) == "2c40bc03f998be5d")
    model.preparedVideoSources.record(prepared: prepared, source: source)
    #expect(model.wallpaperDisplayTitle(for: prepared) == "Samurai Spirit")

    let reopened = AppViewModel(controller: MockNativeWallpaperController(), catalogProvider: MockCatalogProvider(wallpapers: []), appSupportDirectoryURL: root)
    #expect(reopened.wallpaperDisplayTitle(for: prepared) == "Samurai Spirit")
    #expect(reopened.preparedVideoSources.source(for: source) == source, "A source is its own source")
}

@MainActor
@Test func desktopClickDuringStartupKeepsThePreviousLockScreen() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("early-desktop-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let desktop = root.appendingPathComponent("desktop.png")
    let lock = root.appendingPathComponent("lock.png")
    try Data().write(to: desktop)
    try Data().write(to: lock)
    let controller = MockNativeWallpaperController()
    controller.statusLockScreenOnly = true
    controller.statusShowOnLockScreen = true
    controller.statusLockScreenSource = lock
    let model = AppViewModel(controllerFactory: { controller },
        catalogProvider: MockCatalogProvider(wallpapers: []), appSupportDirectoryURL: root)
    model.previewVideo(desktop)
    #expect(model.isControllerBootstrapInProgress)
    model.place(.desktop)
    await model.replacementTask?.value
    #expect(model.alertMessage == nil)
    #expect(controller.startKeptLockScreenVideos == [lock])
    #expect(model.currentArrangement == .init(desktop: .video(desktop), lockScreen: .video(lock)))
}

@MainActor
@Test func failedStartupShowsOneCauseAndCanRetryWithoutReopening() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("failed-start-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let desktop = root.appendingPathComponent("desktop.png")
    let ready = root.appendingPathComponent("available")
    try Data().write(to: desktop)
    let controller = MockNativeWallpaperController()
    let message = "The wallpaper helper quit while starting. Reopen AuraFlow and try again."
    let model = AppViewModel(controllerFactory: {
        guard FileManager.default.fileExists(atPath: ready.path) else {
            throw NativeWallpaperControllerError.unavailable(message)
        }
        return controller
    }, catalogProvider: MockCatalogProvider(wallpapers: []), appSupportDirectoryURL: root)
    model.previewVideo(desktop)
    model.place(.desktop)
    await model.replacementTask?.value
    #expect(model.controllerBootstrapFailure == message)
    #expect(model.alertMessage == nil)
    #expect(!model.isReplacingWallpaper)
    try Data().write(to: ready)
    model.retryControllerStartup()
    model.place(.desktop)
    await model.replacementTask?.value
    #expect(model.controllerBootstrapFailure == nil)
    #expect(model.alertMessage == nil)
    #expect(controller.startCallCount == 1)
    #expect(model.currentArrangement == .init(desktop: .video(desktop), lockScreen: nil))
}
