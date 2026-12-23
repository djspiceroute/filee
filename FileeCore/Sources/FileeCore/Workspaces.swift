import Foundation

/// Workspaces (SPEC 3.7, roadmap item 7): a saved pane setup. Each workspace owns its tabs (folder, view, sort) and the
/// window's widths (dual or single pane, the divider, the sidebar, the preview), so opening one puts the window back
/// exactly as it was saved, whatever each folder's own memory says since. A folder that is gone, on a disk that isn't
/// connected, or that macOS refuses keeps its tab, with a message that says why (`MissingFolder`), never a silent drop.
/// Kept in state.json `workspaces`, in the user's order.
public struct Workspace: Codable, Equatable, Sendable {
    public var name: String
    /// Both panes' tabs, each with the view and sort it was saved with (TabState.view, .sort, .ascending).
    public var panes: [PaneState]
    public var activePane: Int
    public var dualPane: Bool
    /// The left pane's share of the room (PaneSplit).
    public var paneSplit: Double
    public var sidebarVisible: Bool
    public var sidebarWidth: Double
    public var previewVisible: Bool
    /// When it was saved or last updated (seconds since 1970), shown in Settings > Window > Workspaces.
    public var saved: Double

    public init(name: String, panes: [PaneState], activePane: Int = 0, dualPane: Bool = true, paneSplit: Double = PaneSplit.equal,
                sidebarVisible: Bool = true, sidebarWidth: Double = 260, previewVisible: Bool = false, saved: Double = 0) {
        self.name = name
        self.panes = panes
        self.activePane = activePane
        self.dualPane = dualPane
        self.paneSplit = PaneSplit.clamp(paneSplit)
        self.sidebarVisible = sidebarVisible
        self.sidebarWidth = sidebarWidth
        self.previewVisible = previewVisible
        self.saved = saved
    }

    /// Every field but the name may be missing or wrong (a hand-edited state.json): it falls back, never fails.
    public init(from decoder: Decoder) throws {
        let d = Workspace(name: "", panes: [])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        panes = (try? c.decodeIfPresent([PaneState].self, forKey: .panes)) ?? d.panes
        activePane = min(1, max(0, (try? c.decodeIfPresent(Int.self, forKey: .activePane)) ?? d.activePane))
        dualPane = (try? c.decodeIfPresent(Bool.self, forKey: .dualPane)) ?? d.dualPane
        paneSplit = PaneSplit.clamp((try? c.decodeIfPresent(Double.self, forKey: .paneSplit)) ?? d.paneSplit)
        sidebarVisible = (try? c.decodeIfPresent(Bool.self, forKey: .sidebarVisible)) ?? d.sidebarVisible
        sidebarWidth = (try? c.decodeIfPresent(Double.self, forKey: .sidebarWidth)) ?? d.sidebarWidth
        previewVisible = (try? c.decodeIfPresent(Bool.self, forKey: .previewVisible)) ?? d.previewVisible
        saved = (try? c.decodeIfPresent(Double.self, forKey: .saved)) ?? d.saved
    }

    /// Every tab's folder, left pane first, without repeats.
    public var folders: [String] {
        var seen = Set<String>()
        return panes.flatMap(\.tabs).map(\.path).filter { seen.insert($0).inserted }
    }

    /// "3 tabs · 2 panes": Settings > Window > Workspaces' second column and the sidebar row's tooltip.
    public var summary: String {
        let tabs = panes.prefix(dualPane ? 2 : 1).reduce(0) { $0 + $1.tabs.count }
        return Count.of(tabs, "tab", "tabs") + " · " + (dualPane ? "2 panes" : "1 pane")
    }
}

/// The list's rules: names, saving over a name, renaming, order. Pure, so the menu, the sidebar and Settings agree.
public enum WorkspaceList {
    public static let maxCount = 30
    public static let maxNameLength = 60

    /// A name as typed made safe: 1 line, trimmed, at most 60 characters. Nil when nothing is left.
    public static func clean(_ name: String) -> String? {
        let one = name.split(whereSeparator: \.isNewline).joined(separator: " ")
        let words = one.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !words.isEmpty else { return nil }
        return String(words.prefix(maxNameLength)).trimmingCharacters(in: .whitespaces)
    }

    /// The workspace with this name, case and accents ignored ("clients" finds "Clients").
    public static func index(of name: String, in list: [Workspace]) -> Int? {
        let key = fold(name)
        return list.firstIndex { fold($0.name) == key }
    }

    /// The same workspace name, case and accents ignored.
    public static func same(_ a: String, _ b: String) -> Bool { fold(a) == fold(b) }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// `base`, or "base 2", "base 3"… if a workspace already has that name.
    public static func unique(_ base: String, in list: [Workspace]) -> String {
        let b = clean(base) ?? "Workspace"
        guard index(of: b, in: list) != nil else { return b }
        // The number always fits: the base gives up room so the name stays within maxNameLength.
        func numbered(_ n: Int) -> String {
            let suffix = " \(n)"
            let room = String(b.prefix(maxNameLength - suffix.count)).trimmingCharacters(in: .whitespaces)
            return room + suffix
        }
        var n = 2
        while index(of: numbered(n), in: list) != nil { n += 1 }
        return numbered(n)
    }

    /// Save Workspace…'s suggestion: the active pane's folder name ("Clients"), made unique.
    public static func suggestedName(activeFolder: String, in list: [Workspace]) -> String {
        let name = activeFolder == "/" ? "Macintosh HD" : (activeFolder as NSString).lastPathComponent
        return unique(name.isEmpty ? "Workspace" : name, in: list)
    }

    /// Saves `ws`: over the one with the same name (in its place), else at the end. Nil when the list is full.
    public static func saving(_ ws: Workspace, in list: [Workspace]) -> [Workspace]? {
        var out = list
        if let i = index(of: ws.name, in: list) {
            out[i] = ws
            return out
        }
        guard list.count < maxCount else { return nil }
        out.append(ws)
        return out
    }

    /// Renames 1 workspace. Nil when the new name is empty or another workspace has it (a change of case is fine).
    public static func renaming(_ old: String, to new: String, in list: [Workspace]) -> [Workspace]? {
        guard let i = index(of: old, in: list), let name = clean(new) else { return nil }
        if let j = index(of: name, in: list), j != i { return nil }
        var out = list
        out[i].name = name
        return out
    }

    public static func removing(_ name: String, from list: [Workspace]) -> [Workspace] {
        guard let i = index(of: name, in: list) else { return list }
        var out = list
        out.remove(at: i)
        return out
    }

    /// Settings > Window > Workspaces after an edit of its names column: `before` the names the rows showed, `after` the names
    /// they show now. The table makes 1 edit at a time: ↑ ↓ (the same names, moved), − (1 fewer) or a cell renamed in
    /// place (the same count, the same places).
    public static func edited(_ list: [Workspace], before: [String], after: [String]) -> [Workspace] {
        let sameNames = before.count == after.count && before.map(fold).sorted() == after.map(fold).sorted()
        let rows: [(old: String, name: String)]
        if before.count == after.count, !sameNames {
            rows = Array(zip(before, after)).map { (old: $0.0, name: $0.1) }
        } else {
            rows = after.map { (old: $0, name: $0) }
        }
        return reordered(list, rows: rows)
    }

    /// Settings > Window > Workspaces' rows after an edit (↑ ↓, −, a renamed cell): each row names the workspace it showed
    /// (`old`) and the name in its cell now. A row whose new name is empty or taken by another row keeps the old name.
    public static func reordered(_ list: [Workspace], rows: [(old: String, name: String)]) -> [Workspace] {
        let wanted = rows.map { clean($0.name) ?? $0.old }
        var out: [Workspace] = []
        for (n, r) in rows.enumerated() {
            guard let i = index(of: r.old, in: list), index(of: list[i].name, in: out) == nil else { continue }
            var ws = list[i]
            let clash = wanted.enumerated().contains { $0.offset != n && fold($0.element) == fold(wanted[n]) }
            if !clash { ws.name = wanted[n] }
            guard index(of: ws.name, in: out) == nil else { continue }
            out.append(ws)
        }
        return out
    }
}

/// Why a tab's folder can't be shown when the folder isn't there (ENOENT), and where to go instead.
public struct MissingFolder: Equatable, Sendable {
    /// What happened, in a few words: the message's first line.
    public let title: String
    /// Where the folder was, on its own line (~ for the home folder).
    public let path: String
    /// What to do about it.
    public let hint: String
    /// The disk's name when the folder is on a disk that isn't connected (/Volumes/<name> is gone).
    public let disk: String?
    /// The nearest folder above it that is there (the home folder for a disk that isn't connected).
    public let nearest: String

    /// The whole message, 1 part a line.
    public var text: String { [title, path, hint].joined(separator: "\n") }

    /// `exists`: whether a folder is there (FileManager in the app, a set in the tests).
    public static func explain(_ path: String, home: String = NSHomeDirectory(), exists: (String) -> Bool) -> MissingFolder {
        let p = DirectoryLister.normalised(path)
        let shown = abbreviate(p, home: home).singleLine
        if p.hasPrefix("/Volumes/") {
            let disk = p.dropFirst(9).split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
            if !disk.isEmpty, !exists("/Volumes/" + disk) {
                return MissingFolder(title: "Disk not connected", path: shown,
                                     hint: "Connect “\(disk.singleLine)”, then click Try Again. The tab keeps its place.",
                                     disk: disk, nearest: home)
            }
        }
        var up = (p as NSString).deletingLastPathComponent
        while up.count > 1, !exists(up) { up = (up as NSString).deletingLastPathComponent }
        if up.isEmpty { up = "/" }
        return MissingFolder(title: "Folder moved or unavailable", path: shown,
                             hint: "The tab keeps its place: Try Again shows the folder if it comes back.",
                             disk: nil, nearest: up)
    }

    private static func abbreviate(_ p: String, home: String) -> String {
        let h = DirectoryLister.normalised(home)
        if p == h { return "~" }
        return p.hasPrefix(h + "/") ? "~" + p.dropFirst(h.count) : p
    }
}
