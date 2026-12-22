import Darwin
import Foundation

/// Which folders are on a network drive (SMB, NFS, AFP, WebDAV…), from the kernel's own mount table. It never asks the
/// drive: `volumeIsLocal` on a share that stopped answering waits as long as the share does.
public enum NetworkVolumes {
    public struct Mount: Equatable, Sendable {
        public var path: String
        public var isNetwork: Bool
        public init(_ path: String, isNetwork: Bool) {
            self.path = path
            self.isNetwork = isNetwork
        }
    }

    /// The mounts now, as last known (MNT_NOWAIT: no volume is asked).
    public static func mounts() -> [Mount] {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return [] }
        // A few spare: a volume can mount between the 2 calls.
        var table = [statfs](repeating: statfs(), count: Int(count) + 4)
        let got = getfsstat(&table, Int32(table.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        guard got > 0 else { return [] }
        return table.prefix(Int(got)).map { fs in
            let path = text(fs.f_mntonname), type = text(fs.f_fstypename)
            // autofs is macOS's own placeholder for a drive not mounted yet: not a drive.
            return Mount(path, isNetwork: fs.f_flags & UInt32(MNT_LOCAL) == 0 && type != "autofs")
        }
    }

    /// A C string in a fixed-size field.
    private static func text<T>(_ field: T) -> String {
        withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// The mount that holds `path`: the longest one it's under.
    public static func mount(of path: String, in mounts: [Mount]) -> Mount? {
        mounts.filter { $0.path == "/" || path == $0.path || path.hasPrefix($0.path + "/") }
            .max { $0.path.utf8.count < $1.path.utf8.count }
    }

    /// Whether `folder` is on a network drive, also through a link in a local folder (~/NAS -> /Volumes/NAS).
    /// `resolve` follows links, and is asked only while a network drive is connected.
    public static func contains(_ folder: String, in mounts: [Mount], resolve: (String) -> String?) -> Bool {
        guard mounts.contains(where: \.isNetwork) else { return false }
        if mount(of: folder, in: mounts)?.isNetwork == true { return true }
        guard let real = resolve(folder), real != folder else { return false }
        return mount(of: real, in: mounts)?.isNetwork == true
    }
}

/// When a folder that is slow to list shows what it has (roadmap item 22). A folder that lists in time shows whole.
public enum SlowFolder {
    /// The grey rows and the first files show after this long, so an ordinary folder never flashes them.
    public static let delay: TimeInterval = 0.3

    /// How long opening a folder may hold the window for its listing. On a network drive only a moment: the window answers
    /// while the drive thinks.
    public static func hold(network: Bool) -> TimeInterval { network ? 0.05 : delay }

    /// The pause before the next update: each one sorts and draws every row again, so a long listing updates less and less often.
    public static func pause(afterUpdate n: Int) -> TimeInterval { min(2, 0.25 * pow(1.5, Double(max(0, n)))) }

    /// How many grey rows follow the `rows` that arrived: they fill the rest of the view, and never fewer than 3.
    public static func placeholders(rows: Int, fitting: Int) -> Int { min(200, max(3, fitting - rows)) }
}
