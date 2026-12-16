import CoreFoundation
import AuraWallpaperCore
import AuraTerminalWallpaperCore
import Foundation
import OSLog

private let lockScreenSaverInstallerLogger = Logger(
    subsystem: "com.andrijvergeles.auraflow",
    category: "LockScreenSaverInstaller"
)

enum LockScreenSaverInstallerError: LocalizedError {
    case componentNotBundled
    case videoMissing(String)
    case componentSignatureInvalid(String)
    case preferenceUpdateFailed
    case installationRollbackFailed(String)
    case userSelectionUnavailable

    var errorDescription: String? {
        switch self {
        case .componentNotBundled:
            return "AuraFlow Lock Screen component is not bundled with this build."
        case .videoMissing(let path):
            return "Lock Screen video was not found: \(path)"
        case .componentSignatureInvalid(let detail):
            return "Lock Screen component has an invalid signature: \(detail)"
        case .preferenceUpdateFailed:
            return "macOS did not accept AuraFlow as the active screen saver."
        case .installationRollbackFailed(let detail):
            return "AuraFlow could not restore the previous screen saver component: \(detail)"
        case .userSelectionUnavailable:
            return "The saved user screen saver selection is unavailable. No replacement was selected."
        }
    }
}

struct ScreenSaverModulePreference: Codable, Equatable {
    var moduleName: String
    var path: String
    var type: Int

    func pointsTo(_ url: URL) -> Bool {
        URL(fileURLWithPath: path).standardizedFileURL.path
            == url.standardizedFileURL.path
    }

    var propertyList: [String: Any] {
        [
            "moduleName": moduleName,
            "path": path,
            "type": type,
        ]
    }
}

protocol ScreenSaverPreferenceManaging: AnyObject {
    var selectedModule: ScreenSaverModulePreference? { get }
    var idleTime: Int { get }

    @discardableResult
    func apply(
        module: ScreenSaverModulePreference?,
        idleTime: Int?
    ) -> Bool
}

final class HostScreenSaverPreferences: ScreenSaverPreferenceManaging {
    private let applicationID =
        WallpaperPlatformConstants.screenSaverApplicationID as CFString

    var selectedModule: ScreenSaverModulePreference? {
        guard let dictionary = copyValue(forKey: "moduleDict") as? [String: Any],
              let moduleName = dictionary["moduleName"] as? String,
              let path = dictionary["path"] as? String
        else {
            return nil
        }

        let type = (dictionary["type"] as? NSNumber)?.intValue
            ?? dictionary["type"] as? Int
            ?? 0
        return ScreenSaverModulePreference(
            moduleName: moduleName,
            path: path,
            type: type
        )
    }

    var idleTime: Int {
        if let value = copyValue(forKey: "idleTime") as? NSNumber {
            return value.intValue
        }
        return copyValue(forKey: "idleTime") as? Int ?? 0
    }

    @discardableResult
    func apply(
        module: ScreenSaverModulePreference?,
        idleTime: Int?
    ) -> Bool {
        CFPreferencesSetValue(
            "moduleDict" as CFString,
            module?.propertyList as CFPropertyList?,
            applicationID,
            kCFPreferencesCurrentUser,
            kCFPreferencesCurrentHost
        )
        if let idleTime {
            CFPreferencesSetValue(
                "idleTime" as CFString,
                NSNumber(value: idleTime),
                applicationID,
                kCFPreferencesCurrentUser,
                kCFPreferencesCurrentHost
            )
        }
        return CFPreferencesSynchronize(
            applicationID,
            kCFPreferencesCurrentUser,
            kCFPreferencesCurrentHost
        )
    }

    private func copyValue(forKey key: String) -> Any? {
        CFPreferencesCopyValue(
            key as CFString,
            applicationID,
            kCFPreferencesCurrentUser,
            kCFPreferencesCurrentHost
        )
    }
}

struct ScreenSaverSelectionCoordinator {
    private struct Backup: Codable {
        var module: ScreenSaverModulePreference?
        var idleTime: Int
    }

    private let fileManager: FileManager
    private let preferences: ScreenSaverPreferenceManaging
    private let destinationURL: URL
    private let backupURL: URL

    init(
        fileManager: FileManager,
        preferences: ScreenSaverPreferenceManaging,
        destinationURL: URL,
        backupURL: URL
    ) {
        self.fileManager = fileManager
        self.preferences = preferences
        self.destinationURL = destinationURL
        self.backupURL = backupURL
    }

    var isSelected: Bool {
        preferences.selectedModule?.pointsTo(destinationURL) == true
    }

    /// This route changed the user's selection and keeps what to restore.
    var holdsBackup: Bool {
        fileManager.fileExists(atPath: backupURL.path)
    }

    func activate() throws {
        let previousModule = preferences.selectedModule
        let previousIdleTime = preferences.idleTime
        var createdBackup = false
        if previousModule?.pointsTo(destinationURL) != true,
           !fileManager.fileExists(atPath: backupURL.path) {
            let backup = Backup(
                module: previousModule,
                idleTime: previousIdleTime
            )
            let data = try JSONEncoder.auraFlowPretty.encode(backup)
            try fileManager.createDirectory(
                at: backupURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: backupURL, options: .atomic)
            createdBackup = true
        }

        let desiredModule = ScreenSaverModulePreference(
            moduleName: "AuraFlowLockScreen",
            path: destinationURL.standardizedFileURL.path,
            type: 0
        )
        // Selecting AuraFlow must never change the user's screen-saver
        // timeout. In particular, an idleTime of zero means "Never" and
        // silently replacing it with a positive timeout can lock the Mac
        // without any AuraFlow action from the user.
        let accepted = preferences.apply(
            module: desiredModule,
            idleTime: nil
        )
        let verified = accepted
            && preferences.selectedModule?.pointsTo(destinationURL) == true
            && preferences.idleTime == previousIdleTime
        guard verified else {
            _ = preferences.apply(
                module: previousModule,
                idleTime: previousIdleTime
            )
            if createdBackup {
                try? fileManager.removeItem(at: backupURL)
            }
            throw LockScreenSaverInstallerError.preferenceUpdateFailed
        }
    }

    func restoreIfNeeded() throws {
        let preferencesSelectAuraFlow =
            preferences.selectedModule?.pointsTo(destinationURL) == true
        guard preferencesSelectAuraFlow else {
            try? fileManager.removeItem(at: backupURL)
            return
        }

        guard let data = try? Data(contentsOf: backupURL),
              let backup = try? JSONDecoder().decode(Backup.self, from: data)
        else { throw LockScreenSaverInstallerError.userSelectionUnavailable }
        let previousModule = backup.module
        let previousIdleTime = backup.idleTime
        guard preferences.apply(
            module: previousModule,
            idleTime: previousIdleTime
        ),
        preferences.selectedModule == previousModule,
        preferences.idleTime == previousIdleTime
        else {
            throw LockScreenSaverInstallerError.preferenceUpdateFailed
        }
        try? fileManager.removeItem(at: backupURL)
    }

    /// Terminal wallpaper only restores a selection that it actually changed.
    /// If AuraFlow was already selected, there is no terminal-owned backup.
    func restoreIfOwned() throws {
        guard fileManager.fileExists(atPath: backupURL.path) else { return }
        try restoreIfNeeded()
    }
}

final class LockScreenSaverInstaller: LockScreenSaverInstalling {
    private let fileManager: FileManager
    private let templateURL: URL?
    private let destinationURL: URL
    private let selectionCoordinator: ScreenSaverSelectionCoordinator
    private let terminalSelectionCoordinator: ScreenSaverSelectionCoordinator
    private let terminalWallpaperStore: any TerminalScreenSaverStoreCoordinating
    private let webSelectionCoordinator: ScreenSaverSelectionCoordinator
    private let webWallpaperStore: any TerminalScreenSaverStoreCoordinating
    private let signatureVerifier: (URL) throws -> Void
    /// Takes the user's native Desktop descriptors; the returned action puts
    /// back any WallpaperAgent replaced with its placeholder. Tests inject a
    /// fake: the real one edits the system wallpaper store.
    private let captureDesktopDescriptors: () -> (() throws -> Bool)?
    private let operationLock = NSLock()

    init(
        fileManager: FileManager = .default,
        templateURL: URL? = LockScreenSaverInstaller.bundledTemplateURL(),
        destinationURL: URL? = nil,
        preferences: ScreenSaverPreferenceManaging = HostScreenSaverPreferences(),
        preferenceBackupURL: URL? = nil,
        terminalPreferenceBackupURL: URL? = nil,
        terminalWallpaperStore: (any TerminalScreenSaverStoreCoordinating)? = nil,
        signatureVerifier: ((URL) throws -> Void)? = nil,
        webWallpaperStore: (any TerminalScreenSaverStoreCoordinating)? = nil,
        captureDesktopDescriptors: (() -> (() throws -> Bool)?)? = nil
    ) {
        self.fileManager = fileManager
        self.templateURL = templateURL
        // Only the production installer edits the real system store.
        let usesSystemWallpaperStore = destinationURL == nil && terminalWallpaperStore == nil
            && webWallpaperStore == nil && preferenceBackupURL == nil
        self.captureDesktopDescriptors = captureDesktopDescriptors ?? {
            guard usesSystemWallpaperStore, let snapshot = DesktopDescriptorSnapshot.capture(),
                  !snapshot.isEmpty else { return nil }
            return { try snapshot.restoreReplacedDesktops() }
        }
        let resolvedDestinationURL = destinationURL
            ?? fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Screen Savers", isDirectory: true)
                .appendingPathComponent("AuraFlowLockScreen.saver", isDirectory: true)
        self.destinationURL = resolvedDestinationURL
        self.signatureVerifier =
            signatureVerifier ?? Self.verifyBundleSignature
        let resolvedBackupURL = preferenceBackupURL
            ?? WallpaperRuntimeStore.defaultAppSupportURL()
                .appendingPathComponent("screen_saver_backup.json")
        self.selectionCoordinator = ScreenSaverSelectionCoordinator(
            fileManager: fileManager,
            preferences: preferences,
            destinationURL: resolvedDestinationURL,
            backupURL: resolvedBackupURL
        )
        self.terminalSelectionCoordinator = ScreenSaverSelectionCoordinator(
            fileManager: fileManager,
            preferences: preferences,
            destinationURL: resolvedDestinationURL,
            backupURL: terminalPreferenceBackupURL
                ?? TerminalWallpaperRuntimeStore.defaultAppSupportURL()
                    .appendingPathComponent("screen-saver-selection-backup.json")
        )
        self.terminalWallpaperStore = terminalWallpaperStore
            ?? TerminalScreenSaverStoreCoordinator(saverURL: resolvedDestinationURL)
        let webRoot = resolvedBackupURL.deletingLastPathComponent().appendingPathComponent("wallpaper-engine/runtime")
        self.webSelectionCoordinator = ScreenSaverSelectionCoordinator(
            fileManager: fileManager, preferences: preferences, destinationURL: resolvedDestinationURL,
            backupURL: webRoot.appendingPathComponent("screen-saver-selection-backup.json")
        )
        self.webWallpaperStore = webWallpaperStore ?? TerminalScreenSaverStoreCoordinator(
            journalURL: webRoot.appendingPathComponent("screen-saver-wallpaper-store-backup.json"), saverURL: resolvedDestinationURL
        )
    }

    var isInstalled: Bool {
        fileManager.fileExists(atPath: destinationURL.path)
    }

    var installationConfirmed: Bool {
        isInstalled && selectionCoordinator.isSelected
    }

    func install(videoURL: URL) async throws {
        try withOperationLock {
            try installLocked(videoURL: videoURL, selection: selectionCoordinator)
        }
    }

    /// Terminal and Web routes own the Lock Screen (a Terminal animation on
    /// both also backs the Desktop route with its saver). Each of their
    /// changes restarts WallpaperAgent, whose exit flush can leave its
    /// placeholder in place of the user's Desktop: put back the exact
    /// descriptor afterwards, whether the change succeeded or not.
    private func keepingUserDesktop(_ context: String, _ operation: () throws -> Void) throws {
        let restore = captureDesktopDescriptors()
        defer {
            if let restore {
                do {
                    if try restore() {
                        lockScreenSaverInstallerLogger.notice(
                            "Desktop wallpaper restored after \(context, privacy: .public)")
                    }
                } catch {
                    lockScreenSaverInstallerLogger.error(
                        "Desktop wallpaper not restored after \(context, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        try operation()
    }

    /// `includeDesktop` is set while the animation plays on the Desktop and
    /// the Lock Screen: the saver then also backs the Desktop route.
    func activateForTerminal(includeDesktop: Bool = false) throws {
        try keepingUserDesktop("Terminal Lock Screen activation") {
            try activateForTerminalLocked(includeDesktop: includeDesktop)
        }
    }

    private func activateForTerminalLocked(includeDesktop: Bool) throws {
        try withOperationLock {
            if isInstalled {
                try refreshInstalledCompatibilityComponentLocked()
                try terminalSelectionCoordinator.activate()
            } else {
                try installLocked(videoURL: nil, selection: terminalSelectionCoordinator)
            }
            do {
                try terminalWallpaperStore.activate(includeDesktop: includeDesktop)
            } catch {
                try? terminalSelectionCoordinator.restoreIfOwned()
                throw error
            }
        }
    }

    func restoreAfterTerminal(preferCurrentDesktop: Bool = false) throws {
        try keepingUserDesktop("Terminal Lock Screen removal") {
            try restoreAfterTerminalLocked(preferCurrentDesktop: preferCurrentDesktop)
        }
    }

    private func restoreAfterTerminalLocked(preferCurrentDesktop: Bool) throws {
        try withOperationLock {
            if preferCurrentDesktop {
                try terminalWallpaperStore.restoreCurrentDesktopIfOwned()
            } else {
                try terminalWallpaperStore.restoreIfOwned()
            }
            try terminalSelectionCoordinator.restoreIfOwned()
        }
    }

    func activateForWeb() throws {
        try keepingUserDesktop("Web wallpaper Lock Screen activation") { try activateForWebLocked() }
    }

    private func activateForWebLocked() throws {
        try withOperationLock {
            if isInstalled {
                try refreshInstalledCompatibilityComponentLocked()
                try webSelectionCoordinator.activate()
            } else { try installLocked(videoURL: nil, selection: webSelectionCoordinator) }
            do { try webWallpaperStore.activate() }
            catch { try? webSelectionCoordinator.restoreIfOwned(); throw error }
        }
    }

    func restoreAfterWeb() throws {
        try keepingUserDesktop("Web wallpaper removal") { try restoreAfterWebLocked() }
    }

    private func restoreAfterWebLocked() throws {
        try withOperationLock {
            try webWallpaperStore.restoreIfOwned()
            try webSelectionCoordinator.restoreIfOwned()
        }
    }

    func refreshInstalledCompatibilityComponentIfNeeded() {
        guard isInstalled else { return }
        do {
            try withOperationLock {
                try refreshInstalledCompatibilityComponentLocked()
            }
        } catch {
            lockScreenSaverInstallerLogger.error(
                "Could not refresh the installed Lock Screen saver: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    private func withOperationLock<T>(
        _ operation: () throws -> T
    ) rethrows -> T {
        operationLock.lock()
        defer { operationLock.unlock() }
        return try operation()
    }

    private func installLocked(
        videoURL: URL?,
        selection: ScreenSaverSelectionCoordinator
    ) throws {
        guard let templateURL,
              fileManager.fileExists(atPath: templateURL.path)
        else {
            throw LockScreenSaverInstallerError.componentNotBundled
        }
        if let videoURL, !fileManager.fileExists(atPath: videoURL.path) {
            throw LockScreenSaverInstallerError.videoMissing(videoURL.path)
        }
        // The saver resolves the current video, fallback frame, and scale mode
        // from AuraFlow's Application Support runtime files. Never inject
        // per-wallpaper data into the bundle: changing a nested bundle after
        // release signing would invalidate its Developer ID/notarization.
        let parentURL = destinationURL.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: parentURL,
            withIntermediateDirectories: true
        )

        let stagingURL = parentURL.appendingPathComponent(
            ".AuraFlowLockScreen.\(UUID().uuidString).saver",
            isDirectory: true
        )
        let previousInstallationURL = parentURL.appendingPathComponent(
            ".AuraFlowLockScreen.previous.\(UUID().uuidString).saver",
            isDirectory: true
        )
        defer {
            try? fileManager.removeItem(at: stagingURL)
            try? fileManager.removeItem(at: previousInstallationURL)
        }

        try fileManager.copyItem(at: templateURL, to: stagingURL)
        DownloadQuarantine.clear(at: stagingURL)
        try signatureVerifier(stagingURL)

        let hadExistingInstallation =
            fileManager.fileExists(atPath: destinationURL.path)
        if hadExistingInstallation {
            try fileManager.moveItem(
                at: destinationURL,
                to: previousInstallationURL
            )
        }
        do {
            try fileManager.moveItem(at: stagingURL, to: destinationURL)
        } catch {
            try restorePreviousInstallation(
                from: previousInstallationURL,
                hadExistingInstallation: hadExistingInstallation
            )
            throw error
        }
        do {
            try selection.activate()
        } catch {
            try restorePreviousInstallation(
                from: previousInstallationURL,
                hadExistingInstallation: hadExistingInstallation
            )
            throw error
        }
    }

    private func refreshInstalledCompatibilityComponentLocked() throws {
        guard let templateURL,
              fileManager.fileExists(atPath: templateURL.path),
              fileManager.fileExists(atPath: destinationURL.path)
        else {
            return
        }

        let templateExecutable = templateURL
            .appendingPathComponent("Contents/MacOS/AuraFlowLockScreen")
        let installedExecutable = destinationURL
            .appendingPathComponent("Contents/MacOS/AuraFlowLockScreen")
        guard fileManager.fileExists(atPath: templateExecutable.path),
              fileManager.fileExists(atPath: installedExecutable.path)
        else {
            return
        }
        let components = ["Contents/MacOS/AuraFlowLockScreen", "Contents/Frameworks/libAuraWallpaperEffects.dylib"]
        guard components.contains(where: { relative in
            let source = templateURL.appendingPathComponent(relative)
            let installed = destinationURL.appendingPathComponent(relative)
            return fileManager.fileExists(atPath: source.path)
                && !fileManager.contentsEqual(atPath: source.path, andPath: installed.path)
        }) else { return }

        let parentURL = destinationURL.deletingLastPathComponent()
        let stagingURL = parentURL.appendingPathComponent(
            ".AuraFlowLockScreen.refresh.\(UUID().uuidString).saver",
            isDirectory: true
        )
        let previousInstallationURL = parentURL.appendingPathComponent(
            ".AuraFlowLockScreen.previous.\(UUID().uuidString).saver",
            isDirectory: true
        )
        defer {
            try? fileManager.removeItem(at: stagingURL)
            try? fileManager.removeItem(at: previousInstallationURL)
        }

        try fileManager.copyItem(at: templateURL, to: stagingURL)
        DownloadQuarantine.clear(at: stagingURL)
        try signatureVerifier(stagingURL)
        try fileManager.moveItem(
            at: destinationURL,
            to: previousInstallationURL
        )
        do {
            try fileManager.moveItem(at: stagingURL, to: destinationURL)
        } catch {
            try restorePreviousInstallation(
                from: previousInstallationURL,
                hadExistingInstallation: true
            )
            throw error
        }
    }

    func uninstall() throws {
        operationLock.lock()
        defer { operationLock.unlock() }
        // A Terminal or Web route that took the Lock Screen from the video
        // selected AuraFlow itself and keeps the user's saver in its own
        // backup. It restores that saver when it stops, and its animation
        // still needs the saver bundle until then.
        if selectionCoordinator.isSelected, !selectionCoordinator.holdsBackup,
           terminalSelectionCoordinator.holdsBackup || webSelectionCoordinator.holdsBackup {
            lockScreenSaverInstallerLogger.notice(
                "Video removal left the screen saver to the Terminal or Web route that selected it")
            return
        }
        try selectionCoordinator.restoreIfNeeded()
        guard fileManager.fileExists(atPath: destinationURL.path) else { return }
        // This is AuraFlow's own installed copy. Removing it directly avoids
        // asking Finder to process a Trash operation during Lock rollback.
        try fileManager.removeItem(at: destinationURL)
    }

    /// Async counterpart used by lifecycle orchestration. The transaction
    /// itself is still synchronous because it consists of local file and
    /// preference updates, but the suspension keeps it off a caller's Main
    /// Actor and preserves the same lock used by synchronous clients.
    func uninstallAsync() async throws {
        await Task.yield()
        try uninstall()
    }

    func uninstallLockScreenOnlyPreservingCurrentDesktopAsync() async throws {
        await Task.yield()
        try uninstallLockScreenOnlyPreservingCurrentDesktop()
    }

    private static func verifyBundleSignature(at url: URL) throws {
        let process = Process()
        let errorPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = [
            "--verify",
            "--deep",
            "--strict",
            url.path,
        ]
        process.standardError = errorPipe
        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let data = errorPipe.fileHandleForReading.readDataToEndOfFile()
            let detail = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                ?? "exit \(process.terminationStatus)"
            throw LockScreenSaverInstallerError.componentSignatureInvalid(detail)
        }
    }

    private func restorePreviousInstallation(
        from previousInstallationURL: URL,
        hadExistingInstallation: Bool
    ) throws {
        do {
            if fileManager.fileExists(atPath: destinationURL.path) {
                try fileManager.removeItem(at: destinationURL)
            }
            if hadExistingInstallation {
                try fileManager.moveItem(
                    at: previousInstallationURL,
                    to: destinationURL
                )
            }
        } catch {
            throw LockScreenSaverInstallerError.installationRollbackFailed(
                error.localizedDescription
            )
        }
    }

    private static func bundledTemplateURL() -> URL? {
        let candidates = [
            Bundle.main.builtInPlugInsURL?
                .appendingPathComponent(
                    "AuraFlowLockScreen.saver",
                    isDirectory: true
                ),
            Bundle.main.resourceURL?
                .appendingPathComponent(
                    "AuraFlowLockScreen.saver",
                    isDirectory: true
                ),
        ].compactMap { $0 }

        return candidates.first {
            FileManager.default.fileExists(atPath: $0.path)
        }
    }
}

private extension JSONEncoder {
    static var auraFlowPretty: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}
