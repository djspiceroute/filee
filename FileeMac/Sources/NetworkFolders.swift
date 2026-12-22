import AppKit
import FileeCore

/// Folders on network drives (item 21): their files get no thumbnails and no side preview unless Settings > Browser says so
/// (`networkPreviews`). The answer comes from the mount table (FileeCore's NetworkVolumes), so it never waits for the drive.
/// Main thread only.
enum NetworkFolders {
    /// QA: folders that count as on a network drive (fixtures can't be).
    static var qaFolders = Set<String>()
    private static var mounts: [NetworkVolumes.Mount] = []
    private static var readAt: TimeInterval = -1
    private static var known: [String: Bool] = [:]

    static func contains(_ folder: String) -> Bool {
        if !qaFolders.isEmpty, qaFolders.contains(where: { folder == $0 || folder.hasPrefix($0 + "/") }) { return true }
        // Asked for every tile drawn: the mounts are read at most once a second.
        let now = ProcessInfo.processInfo.systemUptime
        if readAt < 0 || now - readAt > 1 {
            readAt = now
            let read = NetworkVolumes.mounts()
            if read != mounts || known.count > 2_000 { known = [:] }
            mounts = read
        }
        if let hit = known[folder] { return hit }
        let answer = NetworkVolumes.contains(folder, in: mounts) { p in
            guard let real = realpath(p, nil) else { return nil }
            defer { free(real) }
            return String(cString: real)
        }
        known[folder] = answer
        return answer
    }

    /// No thumbnail and no preview for this file unless the user asks for it.
    static func previewsOff(for item: FileItem) -> Bool {
        guard !Theme.settings.networkPreviews, !item.isFolder else { return false }
        // A link's contents are where it points.
        return contains(item.kind == .symlink ? item.path : item.parent)
    }

    static func previewsOff(in folder: String) -> Bool { !Theme.settings.networkPreviews && contains(folder) }
}
