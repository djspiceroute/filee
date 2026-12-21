import Foundation

/// A sort: a key and its direction. Written in settings.json as "added descending", "name" or "size ascending";
/// a key alone takes its natural direction (names A to Z, dates and sizes newest or largest first).
public struct FileSortOrder: Equatable, Sendable {
    public var key: SortKey
    public var ascending: Bool

    public init(_ key: SortKey, ascending: Bool) {
        self.key = key
        self.ascending = ascending
    }

    public init(_ key: SortKey) { self.init(key, ascending: Self.defaultAscending(key)) }

    public static let name = FileSortOrder(.name, ascending: true)

    /// The direction a key starts in: names A to Z; sizes, dates and counts largest or newest first.
    public static func defaultAscending(_ key: SortKey) -> Bool {
        switch key {
        case .name, .kind, .ext: return true
        case .size, .modified, .added, .created, .items: return false
        }
    }

    /// "added descending", "added", "Name Ascending", "added desc". Nil for anything else.
    public init?(parsing text: String) {
        let words = text.lowercased().split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        guard (1...2).contains(words.count), let key = SortKey(rawValue: words[0]) else { return nil }
        if words.count == 1 {
            self.init(key)
        } else if ["ascending", "asc"].contains(words[1]) {
            self.init(key, ascending: true)
        } else if ["descending", "desc"].contains(words[1]) {
            self.init(key, ascending: false)
        } else {
            return nil
        }
    }

    /// settings.json's form: always both words.
    public var text: String { key.rawValue + (ascending ? " ascending" : " descending") }
}

/// Which rule gave a folder its sort (roadmap item 39): its own (a header click or Sort By, kept in state.json),
/// a settings.json `folderSorts` rule, or the default for all folders (`sortBy`).
public enum FolderSortSource: String, Equatable, Sendable {
    case own, rule, `default`
}

public enum FolderSort {
    /// The rules Filee starts with: Downloads newest first, as most people look for what just arrived.
    public static let defaultRules: [String: String] = ["~/Downloads": "added descending"]

    /// A folder's sort: its own if it has 1, else a `folderSorts` rule for exactly that folder (path with or without
    /// `~`, a trailing slash ignored), else the default. A rule that doesn't parse is skipped.
    public static func resolve(path: String, own: FolderView?, rules: [String: String], fallback: FileSortOrder)
        -> (order: FileSortOrder, source: FolderSortSource) {
        if let key = own?.sort {
            return (FileSortOrder(key, ascending: own?.ascending ?? FileSortOrder.defaultAscending(key)), .own)
        }
        let want = normalised(path)
        for (folder, text) in rules where normalised(folder) == want {
            if let order = FileSortOrder(parsing: text) { return (order, .rule) }
        }
        return (fallback, .default)
    }

    /// `~` expanded, symlinks resolved (so /var and /private/var match), no trailing slash.
    static func normalised(_ path: String) -> String {
        var p = (path.expandingHome as NSString).resolvingSymlinksInPath
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        // resolvingSymlinksInPath drops /private only for paths that exist: drop it always.
        for top in ["/var", "/tmp", "/etc"] where p == "/private" + top || p.hasPrefix("/private" + top + "/") {
            p.removeFirst("/private".count)
        }
        return p
    }

    /// The menu's grey line under Sort By: where this folder's sort comes from.
    public static func describe(_ source: FolderSortSource) -> String {
        switch source {
        case .own: return "Kept for This Folder"
        case .rule: return "From a Folder Rule (settings.json)"
        case .default: return "Default for All Folders"
        }
    }
}

public extension Settings {
    /// `sortBy` as a sort (it's checked when the file is read, so this is never the fallback by accident).
    var defaultSort: FileSortOrder { FileSortOrder(parsing: sortBy) ?? .name }

    /// A folder's sort, from its saved view in state.json and these settings.
    func sort(for path: String, own: FolderView?) -> (order: FileSortOrder, source: FolderSortSource) {
        FolderSort.resolve(path: path, own: own, rules: folderSorts, fallback: defaultSort)
    }
}
