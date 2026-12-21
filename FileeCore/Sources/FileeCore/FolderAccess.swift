import Foundation

/// Per-folder access (SPEC 3.6). Filee never asks for Full Disk Access: macOS asks once per protected folder (Desktop,
/// Documents, Downloads, a removable or network volume) the first time a pane opens it. After a refusal the pane says so
/// calmly and offers Grant Access…: an open panel on that folder. Choosing it there is the user's own pick, which macOS
/// honours, and Filee keeps it as a security-scoped bookmark in state.json (`folderGrants`) for the next launches.
public enum FolderAccess {
    /// Why a folder can't be listed.
    public enum Refusal: String, Equatable, Sendable {
        /// macOS privacy (TCC) blocks Filee: EPERM. Grant Access… can fix it.
        case privacy
        /// The folder's own permissions block this user: EACCES. Get Info shows them.
        case permissions
        /// ENOENT.
        case missing
        case other
    }

    public static func refusal(errno code: Int32) -> Refusal {
        switch code {
        case EPERM: return .privacy
        case EACCES: return .permissions
        case ENOENT, ENOTDIR: return .missing
        default: return .other
        }
    }

    /// System Settings > Privacy & Security > Files & Folders. macOS 27.3 dropped `Privacy_AllFiles` (Full Disk Access:
    /// it now opens only the top of Privacy & Security); this anchor opens the per-app folder list on every version.
    public static let privacySettingsURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"

    /// The folder Grant Access… should ask for so that `path` opens: the protected folder that holds it (~/Desktop for
    /// ~/Desktop/a/b, an app's folder in ~/Library/Containers, a volume in /Volumes), else the folder itself.
    public static func grantTarget(for path: String, home: String = NSHomeDirectory()) -> String {
        let p = DirectoryLister.normalised(path)
        let h = DirectoryLister.normalised(home)
        func under(_ root: String) -> Bool { p == root || p.hasPrefix(root + "/") }
        // The longest guarded folder first (Library/Mobile Documents before a shorter match).
        for f in PrivacyFolders.homeFolders.sorted(by: { $0.count > $1.count }) {
            let root = DirectoryLister.join(h, f)
            if under(root) { return root }
        }
        for f in PrivacyFolders.perAppParents {
            let parent = DirectoryLister.join(h, f)
            if p.hasPrefix(parent + "/") {
                let app = p.dropFirst(parent.count + 1).split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
                if !app.isEmpty { return DirectoryLister.join(parent, app) }
            }
        }
        if p.hasPrefix("/Volumes/") {
            let name = p.dropFirst(9).split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
            if !name.isEmpty { return "/Volumes/" + name }
        }
        return p
    }

    /// The granted folder that covers `path` (itself or a folder above it), or nil.
    public static func covering(_ path: String, in granted: some Collection<String>) -> String? {
        let p = DirectoryLister.normalised(path)
        return granted
            .map { DirectoryLister.normalised($0) }
            .filter { p == $0 || $0 == "/" || p.hasPrefix($0 + "/") }
            .max { $0.count < $1.count }
    }
}
