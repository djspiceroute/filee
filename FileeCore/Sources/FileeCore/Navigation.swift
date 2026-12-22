import Foundation

/// The sidebar's Locations (SPEC 6): cloud folders, then disks, then the Trash. No AppKit: the names and the
/// order come from here, the icons from the app.
public enum CloudLocation {
    public struct Entry: Equatable, Sendable {
        /// The folder.
        public var path: String
        /// "Google Drive", "OneDrive", "Dropbox", "iCloud Drive".
        public var provider: String
        /// What tells 2 folders of 1 provider apart, in grey after the name ("me@gmail.com", "Personal"). "" when none.
        public var account: String

        public init(path: String, provider: String, account: String) {
            self.path = path
            self.provider = provider
            self.account = account
        }

        /// The full name, for the tooltip.
        public var title: String { account.isEmpty ? provider : provider + " (" + account + ")" }
    }

    /// Providers whose folder name packs words together ("GoogleDrive"), by that name, lowercased.
    static let providers: [String: String] = [
        "googledrive": "Google Drive", "onedrive": "OneDrive", "dropbox": "Dropbox", "box": "Box",
        "pcloud": "pCloud", "pclouddrive": "pCloud Drive", "icloud": "iCloud Drive", "iclouddrive": "iCloud Drive", "nextcloud": "Nextcloud",
        "synologydrive": "Synology Drive", "proton": "Proton Drive", "protondrive": "Proton Drive", "megadrive": "MEGA",
        "mega": "MEGA", "sync": "Sync", "egnyte": "Egnyte", "seafile": "Seafile", "owncloud": "ownCloud",
    ]

    /// A folder under ~/Library/CloudStorage, by its name: macOS names them `<Provider>-<account>`
    /// ("GoogleDrive-me@gmail.com", "OneDrive-Personal", "OneDrive-SharedLibraries-Acme", "Dropbox").
    public static func parse(folderName name: String) -> (provider: String, account: String) {
        let dash = name.firstIndex(of: "-")
        let head = dash.map { String(name[..<$0]) } ?? name
        var account = dash.map { String(name[name.index(after: $0)...]) } ?? ""
        // "Box-Box": the account repeats the provider and says nothing.
        if account.caseInsensitiveCompare(head) == .orderedSame { account = "" }
        if let date = oldCopyDate(head: head, account: account) { return ("Old iCloud", date) }
        account = account.replacingOccurrences(of: "-", with: " ")
        let provider = providers[head.lowercased()] ?? spaced(head)
        return (provider, account)
    }

    /// "iCloudDrive-iCloudDrive (8-2-26 5:34 PM)": a dated copy of iCloud Drive macOS left behind. It no longer syncs, but
    /// can hold files, so it keeps a row, named apart from the real iCloud Drive. Its date as macOS wrote it, else nil.
    static func oldCopyDate(head: String, account: String) -> String? {
        let start = head + " ("
        guard head.lowercased() == "iclouddrive", account.lowercased().hasPrefix(start.lowercased()), account.hasSuffix(")") else { return nil }
        let date = String(account.dropFirst(start.count).dropLast())
        return date.isEmpty ? nil : date
    }

    /// Locations' icon for a provider (icons.json): Google Drive, Dropbox, OneDrive and Proton Drive have their own mark in
    /// Phosphor's line style (DJ, 21st December 2026), iCloud Drive and every other provider the plain cloud.
    public static func symbol(provider: String) -> String {
        switch provider {
        case "Google Drive": return "cloud.googleDrive"
        case "Dropbox": return "cloud.dropbox"
        case "OneDrive": return "cloud.oneDrive"
        case "Proton Drive": return "cloud.protonDrive"
        default: return "icloud"
        }
    }

    /// "SynologyDrive" -> "Synology Drive": a space before a capital that follows a small letter.
    static func spaced(_ s: String) -> String {
        var out = ""
        var previousLower = false
        for ch in s {
            if ch.isUppercase, previousLower { out.append(" ") }
            out.append(ch)
            previousLower = ch.isLowercase
        }
        return out.isEmpty ? s : out
    }

    /// iCloud Drive's folder, under the home folder.
    public static func iCloudDrive(home: String) -> String {
        (home as NSString).appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
    }

    /// The cloud folders, A to Z by provider: every folder in ~/Library/CloudStorage, iCloud Drive when it's on, and
    /// a plain ~/Dropbox (legacy Dropbox) when CloudStorage has no Dropbox. Only names: nothing inside is read, so no
    /// provider's privacy prompt shows (macOS asks when a folder's files are opened, not when its name is listed).
    public static func list(home: String = NSHomeDirectory(), fileManager fm: FileManager = .default) -> [Entry] {
        let storage = (home as NSString).appendingPathComponent("Library/CloudStorage")
        var out: [Entry] = []
        for name in (try? fm.contentsOfDirectory(atPath: storage)) ?? [] where !name.hasPrefix(".") {
            let p = (storage as NSString).appendingPathComponent(name)
            var dir: ObjCBool = false
            guard fm.fileExists(atPath: p, isDirectory: &dir), dir.boolValue else { continue }
            let (provider, account) = parse(folderName: name)
            out.append(Entry(path: p, provider: provider, account: account))
        }
        let icloud = iCloudDrive(home: home)
        if fm.fileExists(atPath: icloud) { out.append(Entry(path: icloud, provider: "iCloud Drive", account: "")) }
        let legacy = (home as NSString).appendingPathComponent("Dropbox")
        var dir: ObjCBool = false
        if !out.contains(where: { $0.provider == "Dropbox" }), fm.fileExists(atPath: legacy, isDirectory: &dir), dir.boolValue {
            out.append(Entry(path: legacy, provider: "Dropbox", account: ""))
        }
        return sorted(out)
    }

    /// A to Z by provider, then by account.
    public static func sorted(_ entries: [Entry]) -> [Entry] {
        entries.sorted {
            let a = $0.provider.localizedCaseInsensitiveCompare($1.provider)
            return a == .orderedSame ? $0.account.localizedCaseInsensitiveCompare($1.account) == .orderedAscending : a == .orderedAscending
        }
    }
}

/// The drive bar's memory (SPEC 3, drive bar): the last folder each volume showed, so a click on a drive goes back
/// to where you were on it. Kept in state.json (`volumeFolders`), by mount point.
public enum VolumeMemory {
    /// The volume a path is on: the longest mount point it starts with, else "/" (the startup disk).
    public static func root(of path: String, roots: [String]) -> String {
        var best = "/"
        for r in roots where r != "/" {
            let base = r.hasSuffix("/") ? String(r.dropLast()) : r
            if (path == base || path.hasPrefix(base + "/")), base.count > best.count { best = base }
        }
        return best
    }

    /// The folder a click on the drive at `root` opens. `current`: the folder the pane shows. On another drive: the last
    /// folder shown there, if it's still there, else the top of the drive (the home folder for the startup disk).
    /// Already on that drive: its top (a second click climbs out).
    public static func target(root: String, current: String, roots: [String], memory: [String: String], home: String,
                              exists: (String) -> Bool) -> String {
        let top = root == "/" ? home : root
        if Self.root(of: current, roots: roots) == root {
            return current == top ? (root == "/" ? "/" : root) : top
        }
        if let last = memory[root], exists(last), Self.root(of: last, roots: roots) == root { return last }
        return top
    }

    /// The memory after showing `path`: at most `limit` volumes, the one just used kept.
    public static func remember(_ path: String, roots: [String], in memory: [String: String], limit: Int = 30) -> [String: String] {
        var m = memory
        m[root(of: path, roots: roots)] = path
        if m.count > limit {
            // Volumes that aren't mounted now go first.
            for k in m.keys.sorted() where !roots.contains(k) && m.count > limit { m[k] = nil }
        }
        return m
    }
}

/// The Recent folders (SPEC 6): 1 list for both panes, newest first, without repeats.
public enum RecentFolders {
    /// `path` first, as given (state.json keeps "~/..."), the same folder elsewhere in the list gone, at most `limit`.
    public static func add(_ path: String, to list: [String], limit: Int = 30) -> [String] {
        var out = list.filter { $0 != path }
        out.insert(path, at: 0)
        if out.count > limit { out.removeLast(out.count - limit) }
        return out
    }

    /// The folders the sidebar and Go > Recent Folders show: the first `count` that still exist.
    public static func shown(_ list: [String], count: Int = 10, exists: (String) -> Bool) -> [String] {
        Array(list.lazy.filter(exists).prefix(count))
    }
}

/// Finder's 7 tag colours, in Finder's sidebar order (SPEC 6, Tags).
public enum FinderTags {
    /// The label numbers macOS uses (NSWorkspace.fileLabels: 0 none, 1 grey, 2 green, 3 purple, 4 blue, 5 yellow, 6 red,
    /// 7 orange), in the order Finder's sidebar lists them.
    public static let sidebarOrder = [6, 7, 5, 2, 4, 3, 1]

    /// The disk search that lists the files with this tag ("tag:Red", quoted when the name has a space).
    public static func searchText(_ name: String) -> String {
        name.contains(where: \.isWhitespace) ? "tag:\"" + name + "\"" : "tag:" + name
    }
}
