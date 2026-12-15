import AuraWallpaperCore
import Darwin
import Foundation
import Testing
@testable import WallpaperControlApp

/// AuraFlow 1.3.6 (18), downloaded with Safari, made macOS ask about
/// AuraWallpaperAgent and block AuraWallpaperNativeBridge at every launch:
/// the helpers copied into Application Support kept the app's quarantine
/// mark. Only those copies lose it; the app bundle keeps its own.
@Suite struct DownloadQuarantineTests {
    private func mark(_ url: URL) {
        let value = "0183;6b21bd8f;Safari;FCFFA101-792E-410E-BDB1-2AFF6355770F"
        _ = setxattr(url.path, DownloadQuarantine.attribute, value, value.utf8.count, 0, XATTR_NOFOLLOW)
    }

    private func executable(at url: URL, text: String = "#!/bin/sh\nexit 0\n") throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    @Test func clearsAFileAndEveryFileOfABundle() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AuraQuarantine-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = root.appendingPathComponent("Helper.app")
        let binary = bundle.appendingPathComponent("Contents/MacOS/Helper")
        try executable(at: binary)
        for url in [bundle, bundle.appendingPathComponent("Contents"), binary] { mark(url) }
        #expect(DownloadQuarantine.isMarked(binary))
        DownloadQuarantine.clear(at: bundle)
        #expect(!DownloadQuarantine.isMarked(bundle))
        #expect(!DownloadQuarantine.isMarked(bundle.appendingPathComponent("Contents")))
        #expect(!DownloadQuarantine.isMarked(binary))
        DownloadQuarantine.clear(at: root.appendingPathComponent("missing"))
    }

    @Test func runtimeHelpersAreInstalledWithoutTheDownloadMarkAndOldCopiesAreCleared() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AuraQuarantine-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let bundled = root.appendingPathComponent("Downloads/AuraFlow.app/Contents/MacOS/AuraWallpaperNativeBridge")
        try executable(at: bundled)
        mark(bundled)
        let runtime = root.appendingPathComponent("Runtime")
        let first = try NativeWallpaperController.installRuntimeBinary(
            from: bundled, named: "AuraWallpaperNativeBridge", runtimeDirectory: runtime)
        #expect(first.didUpdateInstalledCopy)
        #expect(!DownloadQuarantine.isMarked(first.url))
        #expect(DownloadQuarantine.isMarked(bundled), "The app bundle keeps its own mark")
        // As build 18 left it: the same helper, still marked.
        mark(first.url)
        let again = try NativeWallpaperController.installRuntimeBinary(
            from: bundled, named: "AuraWallpaperNativeBridge", runtimeDirectory: runtime)
        #expect(!again.didUpdateInstalledCopy, "An unchanged helper is not copied again")
        #expect(!DownloadQuarantine.isMarked(again.url))
    }

    @Test func terminalLoginHelperIsInstalledWithoutTheDownloadMark() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AuraQuarantine-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = root.appendingPathComponent("Downloads/AuraFlow.app/Contents/Helpers/AuraTerminalWallpaperAgent.app")
        let binary = bundle.appendingPathComponent("Contents/MacOS/AuraTerminalWallpaperAgent")
        try executable(at: binary)
        for url in [bundle, binary] { mark(url) }
        let runtime = root.appendingPathComponent("Runtime")
        let installed = try NativeTerminalWallpaperController.installLoginHelperBundle(from: bundle, runtimeDirectory: runtime)
        let installedBundle = runtime.appendingPathComponent("AuraTerminalWallpaperAgent.app")
        #expect(!DownloadQuarantine.isMarked(installed))
        #expect(!DownloadQuarantine.isMarked(installedBundle))
        for url in [installedBundle, installed] { mark(url) }
        #expect(try NativeTerminalWallpaperController.installLoginHelperBundle(from: bundle, runtimeDirectory: runtime) == installed)
        #expect(!DownloadQuarantine.isMarked(installed))
        #expect(!DownloadQuarantine.isMarked(installedBundle))
    }
}
