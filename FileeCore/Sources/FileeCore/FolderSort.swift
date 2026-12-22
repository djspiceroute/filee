import Foundation

/// A sort: a key and its direction, with an optional second sort to break ties. Written in settings.json as
/// "added descending", "kind ascending, modified descending", "name" or "kind, modified"; a key alone takes its
/// natural direction (names A to Z, dates and sizes newest or largest first).
public struct FileSortOrder: Equatable, Sendable {
    public struct Then: Equatable, Sendable {
        public var key: SortKey
        public var ascending: Bool

        public init(_ key: SortKey, ascending: Bool) {
            self.key = key
            self.ascending = ascending
        }

        public init(_ key: SortKey) {
            self.init(key, ascending: FileSortOrder.defaultAscending(key))
        }

        /// "modified descending", "modified", "Size Asc". Nil for anything else, or for more than 1 key.
        public init?(parsing text: String) {
            guard let order = FileSortOrder(parsing: text), order.then == nil else { return nil }
            self.init(order.key, ascending: order.ascending)
        }

        public var text: String { key.rawValue + (ascending ? " ascending" : " descending") }
    }

    public var key: SortKey
    public var ascending: Bool
    public var then: Then?

    public init(_ key: SortKey, ascending: Bool, then: Then? = nil) {
        self.key = key
        self.ascending = ascending
        self.then = then?.key == key ? nil : then
    }

    public init(_ key: SortKey, then: Then? = nil) {
        self.init(key, ascending: Self.defaultAscending(key), then: then)
    }

    public static let name = FileSortOrder(.name, ascending: true)

    /// The direction a key starts in: names A to Z; sizes, dates and counts largest or newest first.
    public static func defaultAscending(_ key: SortKey) -> Bool {
        switch key {
        case .name, .kind, .ext: return true
        case .size, .modified, .added, .created, .items: return false
        }
    }

    /// Sort By > a key: a different key starts over (dropping the second sort); the first key keeps both direction and second.
    public func picking(_ key: SortKey) -> FileSortOrder {
        key == self.key ? self : FileSortOrder(key)
    }

    /// Plain click on a heading: a different key starts over (dropping the second sort); the first key flips direction and keeps the second.
    public func clicking(_ key: SortKey) -> FileSortOrder {
        key == self.key ? FileSortOrder(key, ascending: !ascending, then: then) : FileSortOrder(key)
    }

    /// Shift-click on a heading: on the first key flips it (keeping the second); on the second flips it; on another makes it the second in its own direction.
    public func shiftClicking(_ key: SortKey) -> FileSortOrder {
        if key == self.key { return FileSortOrder(key, ascending: !ascending, then: then) }
        if key == then?.key { return FileSortOrder(self.key, ascending: ascending, then: Then(key, ascending: !then!.ascending)) }
        return FileSortOrder(self.key, ascending: ascending, then: Then(key))
    }

    /// Then Sort By > None or a key: nil clears the second; the first key is ignored; the current second keeps its direction; another takes its own.
    public func thenPicking(_ key: SortKey?) -> FileSortOrder {
        guard let key else { return FileSortOrder(self.key, ascending: ascending, then: nil) }
        if key == self.key || key == then?.key { return self }
        return FileSortOrder(self.key, ascending: ascending, then: Then(key))
    }

    /// Sort By > Ascending / Descending: changes the first key's direction and keeps the second.
    public func directed(ascending: Bool) -> FileSortOrder {
        FileSortOrder(key, ascending: ascending, then: then)
    }

    /// Then Sort By > Ascending / Descending: changes the second key's direction (no effect with no second sort).
    public func thenDirected(ascending: Bool) -> FileSortOrder {
        guard let then else { return self }
        return FileSortOrder(key, ascending: self.ascending, then: Then(then.key, ascending: ascending))
    }

    /// "added descending", "added", "Name Ascending", "added desc", "name, desc", or 2 keys ("kind ascending, modified descending", "kind, modified"). Nil for anything else.
    public init?(parsing text: String) {
        let words = text.lowercased().split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        guard !words.isEmpty else { return nil }
        var i = 0
        func parsePart() -> (SortKey, Bool)? {
            guard i < words.count, let key = SortKey(rawValue: words[i]) else { return nil }
            i += 1
            if i < words.count {
                if ["ascending", "asc"].contains(words[i]) {
                    i += 1
                    return (key, true)
                } else if ["descending", "desc"].contains(words[i]) {
                    i += 1
                    return (key, false)
                }
            }
            return (key, Self.defaultAscending(key))
        }
        guard let first = parsePart() else { return nil }
        if i == words.count {
            self.init(first.0, ascending: first.1)
            return
        }
        guard let second = parsePart(), i == words.count, second.0 != first.0 else { return nil }
        self.init(first.0, ascending: first.1, then: Then(second.0, ascending: second.1))
    }

    /// settings.json's form: always both words per key, separated by ", " when there is a second sort.
    public var text: String {
        let first = key.rawValue + (ascending ? " ascending" : " descending")
        guard let then else { return first }
        return first + ", " + then.text
    }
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
            // A second sort this build doesn't know is left out.
            let then = own?.then.flatMap { FileSortOrder.Then(parsing: $0) }
            return (FileSortOrder(key, ascending: own?.ascending ?? FileSortOrder.defaultAscending(key), then: then), .own)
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
