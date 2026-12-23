import Foundation
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

/// The list view's Group By (roadmap item 15, SPEC 3 Group By): the rows under collapsible headers. A header is never a
/// file: it can't be selected, renamed, dragged or dropped on (a drop there goes to the folder itself).
public enum GroupBy: String, Codable, CaseIterable, Sendable {
    case none, kind, date, size, tags

    /// The menu titles: View > Group By, the Sort ▾ button, the right-click menus, Settings.
    public var title: String {
        switch self {
        case .none: return "None"
        case .kind: return "Kind"
        case .date: return "Date Modified"
        case .size: return "Size"
        case .tags: return "Tags"
        }
    }
}

/// 1 group of rows: `id` stays the same while the folder changes (its collapsed state is kept by it).
public struct ItemGroup: Equatable, Sendable {
    public var id: String
    public var title: String
    /// Indices into the items given to `Grouping.groups`, in their order.
    public var indices: [Int]
    public init(id: String, title: String, indices: [Int]) {
        self.id = id
        self.title = title
        self.indices = indices
    }

    /// "Documents · 3": the header's words.
    public var label: String { title + " · " + indices.count.formatted() }
}

public enum Grouping {
    /// The kind families, in the order their groups show.
    public static let kindOrder = ["Folders", "Applications", "Documents", "Presentations", "Spreadsheets", "Images", "Movies",
                                   "Music", "Archives", "Code", "Other"]

    private static let kindByExt: [String: String] = {
        var m: [String: String] = [:]
        func add(_ k: String, _ exts: [String]) { for e in exts { m[e] = k } }
        add("Documents", ["pdf", "txt", "rtf", "rtfd", "pages", "epub", "tex", "log"]
            + Array(FileTypeFilter.word.extensions) + Array(FileTypeFilter.markdown.extensions))
        add("Presentations", Array(FileTypeFilter.powerpoint.extensions) + ["key"])
        add("Spreadsheets", Array(FileTypeFilter.excel.extensions) + ["numbers"])
        add("Images", Array(FileTypeFilter.images.extensions))
        add("Movies", Array(FileTypeFilter.video.extensions))
        add("Music", ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "ogg", "opus", "alac", "mid", "midi"])
        add("Archives", ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "iso", "pkg", "zst"])
        add("Code", ["swift", "py", "js", "ts", "tsx", "jsx", "json", "html", "htm", "css", "scss", "c", "h", "m", "mm",
                     "cpp", "hpp", "rs", "go", "rb", "java", "kt", "sh", "zsh", "bash", "yml", "yaml", "toml", "xml",
                     "sql", "php", "lua", "pl", "r", "ipynb", "plist", "jsonc"])
        add("Applications", ["app"])
        return m
    }()

    /// The kind family of 1 item: "Folders", "Images", "Other"…
    public static func kindFamily(_ item: FileItem) -> String {
        if item.isFolder { return "Folders" }
        let ext = item.ext
        if let k = kindByExt[ext] { return k }
        #if canImport(UniformTypeIdentifiers)
        if !ext.isEmpty, let t = UTType(filenameExtension: ext) {
            if t.conforms(to: .image) { return "Images" }
            if t.conforms(to: .movie) || (t.conforms(to: .audiovisualContent) && !t.conforms(to: .audio)) { return "Movies" }
            if t.conforms(to: .audio) { return "Music" }
            if t.conforms(to: .archive) { return "Archives" }
            if t.conforms(to: .sourceCode) { return "Code" }
            if t.conforms(to: .text) { return "Documents" }
        }
        #endif
        return "Other"
    }

    /// The size bands, largest first (Finder's words). A folder whose size isn't calculated (⌃⌘S) is in Folders, first.
    public static func sizeBand(_ size: Int64, isFolder: Bool) -> (id: String, title: String) {
        if size < 0 { return ("0-folders", isFolder ? "Folders" : "Unknown Size") }
        let mb: Int64 = 1_000_000
        if size >= 1_000 * mb { return ("1-huge", "Huge (over 1 GB)") }
        if size >= 100 * mb { return ("2-large", "Large (100 MB to 1 GB)") }
        if size >= mb { return ("3-medium", "Medium (1 to 100 MB)") }
        if size >= 100_000 { return ("4-small", "Small (100 KB to 1 MB)") }
        if size > 0 { return ("5-tiny", "Tiny (under 100 KB)") }
        return ("6-zero", "Zero bytes")
    }

    /// The date bands, newest first: Today, Yesterday, Previous 7 Days, Previous 30 Days, Earlier This Year, then each
    /// year. A date after tomorrow's midnight is "Later" (first); no date is "No Date" (last).
    public static func dateBand(_ t: Double, now: Date, calendar: Calendar = .current) -> (id: String, title: String) {
        guard t > 0 else { return ("9-none", "No Date") }
        let today = calendar.startOfDay(for: now)
        let day: Double = 86_400
        let t0 = today.timeIntervalSince1970
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)?.timeIntervalSince1970 ?? t0 + day
        if t >= tomorrow { return ("0-later", "Later") }
        if t >= t0 { return ("1-today", "Today") }
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)?.timeIntervalSince1970 ?? t0 - day
        if t >= yesterday { return ("2-yesterday", "Yesterday") }
        let week = calendar.date(byAdding: .day, value: -7, to: today)?.timeIntervalSince1970 ?? t0 - 7 * day
        if t >= week { return ("3-week", "Previous 7 Days") }
        let month = calendar.date(byAdding: .day, value: -30, to: today)?.timeIntervalSince1970 ?? t0 - 30 * day
        if t >= month { return ("4-month", "Previous 30 Days") }
        let year = calendar.component(.year, from: now)
        let y = calendar.component(.year, from: Date(timeIntervalSince1970: t))
        if y == year { return ("5-year", "Earlier This Year") }
        // Older years: newest first (the id sorts by 9999 - year).
        return ("6-" + String(format: "%04d", max(0, 9999 - y)), String(y))
    }

    /// The groups of `items` (already sorted), in display order; rows keep their order inside each group.
    /// `size` gives an item's size (folders: -1 until calculated); `firstTag` its first Finder tag (nil: none).
    public static func groups(_ items: [FileItem], by key: GroupBy, now: Date = Date(),
                              size: (FileItem) -> Int64 = { $0.isFolder ? -1 : $0.size },
                              firstTag: (FileItem) -> String? = { _ in nil }) -> [ItemGroup] {
        guard key != .none else { return [] }
        var order: [String] = []
        var byID: [String: ItemGroup] = [:]
        let cal = Calendar.current
        for (i, it) in items.enumerated() {
            let id: String, title: String
            switch key {
            case .none: return []
            case .kind:
                title = kindFamily(it)
                id = String(format: "%02d-", kindOrder.firstIndex(of: title) ?? 99) + title
            case .date: (id, title) = dateBand(it.modified, now: now, calendar: cal)
            case .size: (id, title) = sizeBand(size(it), isFolder: it.isFolder)
            case .tags:
                if let t = firstTag(it) { (id, title) = ("1-" + t.lowercased(), t) } else { (id, title) = ("2-", "No Tags") }
            }
            if byID[id] == nil {
                byID[id] = ItemGroup(id: id, title: title, indices: [])
                order.append(id)
            }
            byID[id]!.indices.append(i)
        }
        // Tags by name (natural order); every other key by its id.
        let ids: [String]
        if key == .tags {
            ids = order.sorted { a, b in
                if a.hasPrefix("2-") != b.hasPrefix("2-") { return b.hasPrefix("2-") }
                return NaturalOrder.compare(NaturalOrder.key(a), NaturalOrder.key(b)) < 0
            }
        } else {
            ids = order.sorted()
        }
        return ids.compactMap { byID[$0] }
    }
}

/// Finder tags of a file, read from its extended attribute (com.apple.metadata:_kMDItemUserTags): names in the order
/// Finder shows them. Empty when there are none or the attribute can't be read.
public enum FileTags {
    public static func names(_ path: String) -> [String] { labelled(path).map(\.name) }

    /// Reading this many files' tags takes a few milliseconds: no need for the background.
    public static let fewItems = 200

    /// Each file's first tag (nil: none), in the paths' order, read on several cores. Nil when cancelled.
    public static func firstNames(_ paths: [String], cancel: CancelToken? = nil) -> [String?]? {
        var out = [String?](repeating: nil, count: paths.count)
        let chunk = 256
        out.withUnsafeMutableBufferPointer { buffer in
            // Each chunk writes its own part of the buffer.
            let part = buffer
            DispatchQueue.concurrentPerform(iterations: (paths.count + chunk - 1) / chunk) { n in
                guard cancel?.isCancelled != true else { return }
                for i in (n * chunk)..<min(paths.count, (n + 1) * chunk) { part[i] = names(paths[i]).first }
            }
        }
        return cancel?.isCancelled == true ? nil : out
    }

    /// The tags with macOS's colour number each (0: none), as Finder wrote them.
    public static func labelled(_ path: String) -> [(name: String, label: Int)] {
        #if os(macOS)
        let attr = "com.apple.metadata:_kMDItemUserTags"
        let len = getxattr(path, attr, nil, 0, 0, XATTR_NOFOLLOW)
        guard len > 0 else { return [] }
        var data = Data(count: len)
        let read = data.withUnsafeMutableBytes { getxattr(path, attr, $0.baseAddress, len, 0, XATTR_NOFOLLOW) }
        guard read > 0 else { return [] }
        return parseLabelled(data.prefix(read))
        #else
        return []
        #endif
    }

    /// The attribute's binary plist: an array of "Name\nN" (N the colour number), or plain names.
    public static func parse(_ data: Data) -> [String] { parseLabelled(data).map(\.name) }

    static func parseLabelled(_ data: Data) -> [(name: String, label: Int)] {
        guard let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String] else { return [] }
        return list.compactMap { s in
            let parts = s.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard let name = parts.first, !name.isEmpty else { return nil }
            return (name, parts.count > 1 ? Int(parts[1]) ?? 0 : 0)
        }
    }
}
