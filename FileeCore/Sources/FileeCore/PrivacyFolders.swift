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
    /// `root`: the walk's root as the pane spells it. Through a symlink (a link to the home folder) its paths don't
    /// match the guarded folders' spelling, so each is also tested under the root's resolved path. The listed folders
    /// count under their resolved path too.
    public static func skipper(home: String = NSHomeDirectory(), privacy: Bool = true, ownContainers: Set<String> = [],
                               extra: [String] = [], root: String? = nil) -> (String) -> Bool {
        let h = DirectoryLister.normalised(home)
        func spellings(_ p: String) -> [String] {
            let c = canonicalPath(p)
            return c == p ? [p] : [p, c]
        }
        var exact = Set<String>()
        if privacy { for f in homeFolders { exact.formUnion(spellings(DirectoryLister.join(h, f))) } }
        for p in extra where !p.isEmpty {
            exact.formUnion(spellings(DirectoryLister.normalised(p == "~" ? h : p.hasPrefix("~/") ? DirectoryLister.join(h, String(p.dropFirst(2))) : p)))
        }
        var parents = Set<String>()
        if privacy { for f in perAppParents { parents.formUnion(spellings(DirectoryLister.join(h, f))) } }
        let test = { (path: String) -> Bool in
            if exact.contains(path) { return true }
            let parent = (path as NSString).deletingLastPathComponent
            return parents.contains(parent) && !ownContainers.contains((path as NSString).lastPathComponent)
        }
        guard let root, root != "/" else { return test }
        let resolvedRoot = canonicalPath(root)
        guard resolvedRoot != root else { return test }
        return { path in
            if test(path) { return true }
            guard path.hasPrefix(root), path.count == root.count || path.dropFirst(root.count).first == "/" else { return false }
            return test(resolvedRoot + path.dropFirst(root.count))
        }
    }
}
