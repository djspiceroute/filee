import Foundation

/// A folder the path field offers while you type (SPEC 4.4).
public struct PathSuggestion: Equatable, Sendable {
    public let path: String
    /// One of the folders you opened lately: these come first.
    public let isRecent: Bool

    public init(path: String, isRecent: Bool) {
        self.path = path
        self.isRecent = isRecent
    }

    public var name: String { path == "/" ? "/" : (path as NSString).lastPathComponent }
}

/// What the path field suggests: the folders inside the typed path, or for a plain word the folders here with that name.
/// Recent folders come first. The ranking is from an idea in Strata Files (MIT, © 2026 Cristian Pufu).
public enum PathSuggest {
    public struct Query: Equatable, Sendable {
        /// The folder to look in.
        public let folder: String
        /// What the names start with ("" lists them all).
        public let prefix: String
        /// A path ("~/Pro", "Sub/fo"): recent folders must be inside `folder`. A plain word looks at every recent folder.
        public let isPath: Bool

        /// Invisible folders show only once a "." is typed.
        public var wantsHidden: Bool { prefix.hasPrefix(".") }
    }

    /// `current`: the folder the pane shows; words and relative paths start there.
    public static func query(_ text: String, current: String) -> Query {
        let t = String(text.drop { $0.isWhitespace }).replacingOccurrences(of: "\\ ", with: " ")
        if t == "~" { return Query(folder: NSHomeDirectory(), prefix: "", isPath: true) }
        guard let slash = t.lastIndex(of: "/") else { return Query(folder: current, prefix: t, isPath: false) }
        let before = String(t[...slash]), prefix = String(t[t.index(after: slash)...])
        let full = before.hasPrefix("/") || before.hasPrefix("~") ? before.expandingHome : DirectoryLister.join(current, before)
        // Spelled as the panes spell their folders (canonicalFolder: "/private/tmp" is "/tmp"), so the recent folders match.
        return Query(folder: DirectoryLister.normalised((full as NSString).standardizingPath), prefix: prefix, isPath: true)
    }

    /// The recent folders that match, newest first, without `current` (you are there already).
    public static func recents(_ query: Query, recent: [String], current: String) -> [String] {
        let base = query.folder == "/" ? "/" : query.folder + "/"
        return recent.filter { r in
            guard r != current, r != query.folder else { return false }
            guard query.isPath else { return query.prefix.isEmpty || starts((r as NSString).lastPathComponent, query.prefix) }
            guard starts(r, base) else { return false }
            // Any depth: "~/Pro" offers ~/Projects/filee too.
            return query.prefix.isEmpty || starts(String(r.dropFirst(base.count)), query.prefix)
        }
    }

    /// The list: up to `maxRecent` recent folders, then the folders in `query.folder` whose names start with what's typed,
    /// then those that hold it further on. `names`: the folders in `query.folder`.
    public static func rank(_ query: Query, recents: [String], names: [String], maxRecent: Int = 5, limit: Int = 60) -> [PathSuggestion] {
        var out = recents.prefix(maxRecent).map { PathSuggestion(path: $0, isRecent: true) }
        // Nothing typed at all: the recent folders are the whole answer.
        guard query.isPath || !query.prefix.isEmpty else { return out }
        let have = Set(out.map(\.path))
        var first: [String] = [], later: [String] = []
        for n in names where !have.contains(DirectoryLister.join(query.folder, n)) {
            if query.prefix.isEmpty || starts(n, query.prefix) {
                first.append(n)
            } else if n.range(of: query.prefix, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                later.append(n)
            }
        }
        func sorted(_ list: [String]) -> [String] {
            list.map { ($0, NaturalOrder.key($0)) }.sorted { NaturalOrder.compare($0.1, $1.1) < 0 }.map(\.0)
        }
        for n in (sorted(first) + sorted(later)).prefix(max(0, limit - out.count)) {
            out.append(PathSuggestion(path: DirectoryLister.join(query.folder, n), isRecent: false))
        }
        return out
    }

    private static func starts(_ s: String, _ prefix: String) -> Bool {
        s.range(of: prefix, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
    }
}

/// The path row's room (SPEC 3): the current folder's name stays whole; the item count and the Git branch give way first.
public enum PathRowFit {
    /// The longest forms that leave the path `least` points. `counts`: the item count's widths, whole, without the free
    /// space, hidden (0). `branches`: the branch's widths, whole, its icon alone, hidden (0). The answer: 1 index in each.
    /// The free space goes first, then the branch's name, then the count, then the branch.
    public static func pick(room: Double, least: Double, counts: [Double], branches: [Double]) -> (count: Int, branch: Int) {
        for (c, b) in [(0, 0), (1, 0), (1, 1), (2, 1)] where counts[c] <= room / 2 && room - counts[c] - branches[b] >= least {
            return (c, b)
        }
        return (2, 2)
    }
}
