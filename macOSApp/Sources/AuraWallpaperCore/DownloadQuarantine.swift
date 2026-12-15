import Darwin
import Foundation

/// AuraFlow copies its own helpers out of the app bundle into Application
/// Support. Copying keeps the "downloaded from the internet" mark that Safari
/// put on the app, so macOS asked again for every helper and blocked the
/// Lock Screen bridge outright, at every launch, although the user had
/// already opened AuraFlow itself. The copies are AuraFlow's own signed
/// files, so the mark is removed from them only.
public enum DownloadQuarantine {
    public static let attribute = "com.apple.quarantine"

    /// Removes the mark from the file, or from a bundle and everything in it.
    public static func clear(at url: URL) {
        remove(url.path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
        else { return }
        for case let item as URL in items { remove(item.path) }
    }

    public static func isMarked(_ url: URL) -> Bool {
        getxattr(url.path, attribute, nil, 0, 0, XATTR_NOFOLLOW) >= 0
    }

    private static func remove(_ path: String) {
        _ = removexattr(path, attribute, XATTR_NOFOLLOW)
    }
}
