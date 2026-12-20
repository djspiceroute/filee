import Foundation

/// Folders macOS guards with a privacy prompt (TCC) or with Full Disk Access (SPEC 3.5). A size walk that starts
/// above one of them skips it, so sizing `~` never asks for Desktop, Documents, Downloads or other apps' data.
/// Going into a skipped folder starts a walk there: then the prompt comes from a folder Nic chose.
public enum PrivacyFolders {
    /// Under the home folder. Each is skipped as a whole.
    public static let homeFolders = [
        "Desktop", "Documents", "Downloads", "Library/Mobile Documents",
        "Library/Mail", "Library/Messages", "Library/Safari", "Library/Calendars", "Library/Reminders",
        "Library/HomeKit", "Library/Suggestions", "Library/Cookies", "Library/IdentityServices", "Library/Metadata/CoreSpotlight",
        "Library/Application Support/AddressBook", "Library/Application Support/CallHistoryDB",
        "Library/Application Support/CallHistoryTransactions", "Library/Application Support/com.apple.TCC",
        "Library/Application Support/FileProvider", "Library/Application Support/Knowledge",
        "Library/Application Support/MobileSync", "Library/CloudStorage", "Library/Biome",
    ]

    /// Folders whose every sub-folder belongs to another app ("Filee would like to access data from other apps").
    public static let perAppParents = ["Library/Containers", "Library/Group Containers"]

    /// A test for `SizeTree.build(skip:)`. `ownContainers` are the names under the per-app parents that stay in the
    /// walk (Filee's own container). `extra` adds folders (settings `sizeSkipFolders`, "~" allowed).
    /// `privacy` false (settings `sizeSkipPrivateFolders`) leaves only `extra`.
    public static func skipper(home: String = NSHomeDirectory(), privacy: Bool = true, ownContainers: Set<String> = [],
                               extra: [String] = []) -> (String) -> Bool {
        let h = DirectoryLister.normalised(home)
        var exact = privacy ? Set(homeFolders.map { DirectoryLister.join(h, $0) }) : []
        for p in extra where !p.isEmpty {
            exact.insert(DirectoryLister.normalised(p == "~" ? h : p.hasPrefix("~/") ? DirectoryLister.join(h, String(p.dropFirst(2))) : p))
        }
        let parents = privacy ? Set(perAppParents.map { DirectoryLister.join(h, $0) }) : []
        return { path in
            if exact.contains(path) { return true }
            let parent = (path as NSString).deletingLastPathComponent
            return parents.contains(parent) && !ownContainers.contains((path as NSString).lastPathComponent)
        }
    }
}
