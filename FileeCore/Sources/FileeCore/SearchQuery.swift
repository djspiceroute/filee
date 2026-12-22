import Darwin
import Foundation

/// A disk search as typed (SPEC 7.3, phase 2a: Spotlight first). Words match names; filters narrow the results.
///
///     invoice ext:pdf in:~/Dropbox modified:<30d size:>1mb
///
/// - `word`: the name contains it (case and accents ignored). Several words: every one must match.
/// - `"two words"`: the name contains the phrase. `'exact`: the whole name. `^start`, `end$`, `*` and `?` wildcards.
/// - `!word`: the name doesn't contain it.
/// - `ext:pdf,docx` · `type:folder|image|video|audio|pdf|text|code|app|archive|word|excel|powerpoint|markdown`
/// - `in:~/Projects` (repeatable; relative to the folder the search starts from) · `size:>10mb`, `size:1mb..1gb`
/// - `modified:today|yesterday|<7d|>1y|2026-12-01|2026-01-01..2026-06-30` (units h, d, w, mo, y)
/// - `text:word` (inside the file, Spotlight only) · `path:part` · `re:regex` (on the name)
/// - `tag:Red` (a Finder tag, Spotlight only; repeatable: every tag must be on the file)
///
/// No AppKit: the predicate goes to `NSMetadataQuery`, and `LocalMatcher` runs the same query on a folder walk
/// where Spotlight doesn't look (temporary folders, network shares).
public struct SearchQuery: Equatable, Sendable {
    public enum Match: String, Equatable, Sendable { case contains, prefix, suffix, exact, glob }

    public struct NameTerm: Equatable, Sendable {
        public var text: String
        public var match: Match
        public var negated: Bool

        /// The LIKE pattern (`==` for exact), with `*`, `?` and `\` escaped except in a glob.
        public var pattern: String {
            let t = match == .glob ? text : SearchQuery.escapeLike(text)
            switch match {
            case .contains: return "*" + t + "*"
            case .prefix: return t + "*"
            case .suffix: return "*" + t
            case .exact: return text
            case .glob: return t
            }
        }
    }

    /// A `type:` family: a content type for Spotlight, extensions for the folder walk.
    public enum Kind: String, CaseIterable, Sendable {
        case folder, image, video, audio, pdf, text, code, app, archive, word, excel, powerpoint, markdown

        static let aliases: [String: Kind] = [
            "folder": .folder, "folders": .folder, "dir": .folder, "directory": .folder,
            "image": .image, "images": .image, "picture": .image, "pictures": .image, "photo": .image, "photos": .image,
            "video": .video, "videos": .video, "movie": .video, "movies": .video,
            "audio": .audio, "music": .audio, "sound": .audio,
            "pdf": .pdf, "text": .text, "code": .code, "source": .code,
            "app": .app, "apps": .app, "application": .app, "applications": .app,
            "archive": .archive, "archives": .archive, "zip": .archive,
            "word": .word, "excel": .excel, "spreadsheet": .excel, "powerpoint": .powerpoint, "slides": .powerpoint,
            "markdown": .markdown, "md": .markdown,
        ]

        /// Spotlight's content type tree holds it (nil: matched by extension instead).
        public var contentType: String? {
            switch self {
            case .folder: return "public.folder"
            case .image: return "public.image"
            case .video: return "public.movie"
            case .audio: return "public.audio"
            case .pdf: return "com.adobe.pdf"
            case .text: return "public.text"
            case .code: return "public.source-code"
            case .app: return "com.apple.application-bundle"
            case .archive: return "public.archive"
            case .word, .excel, .powerpoint, .markdown: return nil
            }
        }

        public var extensions: Set<String> {
            switch self {
            case .folder: return []
            case .image: return FileTypeFilter.images.extensions
            case .video: return FileTypeFilter.video.extensions
            case .audio: return ["mp3", "m4a", "wav", "aac", "flac", "aif", "aiff", "ogg", "opus", "caf"]
            case .pdf: return ["pdf"]
            case .text: return ["txt", "md", "markdown", "rtf", "csv", "tsv", "json", "xml", "yaml", "yml", "log", "html", "htm"]
            case .code: return ["swift", "py", "js", "ts", "tsx", "jsx", "c", "h", "m", "mm", "cpp", "hpp", "go", "rs", "java",
                                "kt", "rb", "php", "sh", "zsh", "css", "scss", "sql", "lua", "r"]
            case .app: return ["app"]
            case .archive: return ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "iso"]
            case .word: return FileTypeFilter.word.extensions
            case .excel: return FileTypeFilter.excel.extensions
            case .powerpoint: return FileTypeFilter.powerpoint.extensions
            case .markdown: return FileTypeFilter.markdown.extensions
            }
        }

        public func matches(_ item: FileItem) -> Bool {
            self == .folder ? item.isFolder : extensions.contains(item.ext)
        }
    }

    /// What was typed.
    public var raw: String
    public var names: [NameTerm] = []
    /// Lowercase, without the dot.
    public var extensions: [String] = []
    public var kinds: [Kind] = []
    /// Absolute folder paths. Empty: the whole Mac.
    public var scopes: [String] = []
    public var minSize: Int64?
    public var maxSize: Int64?
    /// Seconds since 1970.
    public var modifiedAfter: Double?
    public var modifiedBefore: Double?
    /// Words inside the files (Spotlight only).
    public var text: [String] = []
    /// `path:` parts, lowercase: matched on the full path after Spotlight (it can't query paths).
    public var paths: [String] = []
    public var regex: String?
    /// `tag:` names (Finder tags, as Finder shows them: "Red", "Work"). Spotlight only.
    public var tags: [String] = []
    /// Filters that couldn't be read ("size:big"), to show.
    public var problems: [String] = []

    /// Nothing to look for: no word and no filter (a scope alone isn't a search).
    public var isEmpty: Bool {
        names.isEmpty && extensions.isEmpty && kinds.isEmpty && minSize == nil && maxSize == nil
            && modifiedAfter == nil && modifiedBefore == nil && text.isEmpty && paths.isEmpty && regex == nil && tags.isEmpty
    }

    /// Words a folder walk can't match (they need Spotlight's content index), and tags (Spotlight keeps them).
    public var needsSpotlight: Bool { !text.isEmpty || !tags.isEmpty }

    /// `base`: the folder relative `in:` paths start from. `now`: for relative dates (tests pin it).
    public static func parse(_ raw: String, base: String = NSHomeDirectory(), now: Date = Date()) -> SearchQuery {
        var q = SearchQuery(raw: raw)
        for token in tokens(raw) {
            if !token.quoted, let colon = token.text.firstIndex(of: ":"), colon != token.text.startIndex {
                let key = token.text[..<colon].lowercased()
                let value = String(token.text[token.text.index(after: colon)...])
                if q.apply(filter: key, value: value, base: base, now: now) { continue }
            }
            if let term = nameTerm(token) { q.names.append(term) }
        }
        return q
    }

    // MARK: Parsing

    struct Token: Equatable {
        var text: String
        /// The whole token was in double quotes: a literal phrase.
        var quoted: Bool
    }

    /// Splits on spaces; double quotes keep spaces in ("annual report", in:"~/My Folder").
    static func tokens(_ s: String) -> [Token] {
        var out: [Token] = []
        var cur = ""
        var inQuote = false
        var startedQuoted = false
        var any = false
        for ch in s {
            if ch == "\"" {
                if !inQuote, cur.isEmpty { startedQuoted = true }
                inQuote.toggle()
                any = true
                continue
            }
            if ch.isWhitespace, !inQuote {
                if any, !cur.isEmpty { out.append(Token(text: cur, quoted: startedQuoted)) }
                cur = ""
                any = false
                startedQuoted = false
                continue
            }
            cur.append(ch)
            any = true
        }
        if !cur.isEmpty { out.append(Token(text: cur, quoted: startedQuoted)) }
        return out
    }

    static func nameTerm(_ token: Token) -> NameTerm? {
        if token.quoted { return token.text.isEmpty ? nil : NameTerm(text: token.text, match: .contains, negated: false) }
        var t = token.text
        var negated = false
        if t.hasPrefix("!") {
            negated = true
            t.removeFirst()
        }
        var match = Match.contains
        if t.hasPrefix("'") {
            t.removeFirst()
            match = .exact
        } else {
            let start = t.hasPrefix("^"), end = t.hasSuffix("$") && t.count > 1
            if start { t.removeFirst() }
            if end { t.removeLast() }
            match = start && end ? .exact : (start ? .prefix : (end ? .suffix : .contains))
            if match != .exact, t.contains("*") || t.contains("?") { match = .glob }
        }
        return t.isEmpty ? nil : NameTerm(text: t, match: match, negated: negated)
    }

    /// False: not a filter, the token is a word.
    private mutating func apply(filter key: String, value: String, base: String, now: Date) -> Bool {
        switch key {
        case "ext":
            let exts = value.split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased() }.filter { !$0.isEmpty }
            if exts.isEmpty { problems.append("ext:" + value) } else { extensions += exts }
        case "type", "kind":
            for v in value.split(separator: ",") {
                if let k = Kind.aliases[v.lowercased()] { if !kinds.contains(k) { kinds.append(k) } } else { problems.append("type:" + v) }
            }
        case "in":
            guard !value.isEmpty else { problems.append("in:"); return true }
            var p = value.expandingHome
            if !p.hasPrefix("/") { p = (base as NSString).appendingPathComponent(p) }
            p = (p as NSString).standardizingPath
            while p.count > 1, p.hasSuffix("/") { p.removeLast() }
            if !scopes.contains(p) { scopes.append(p) }
        case "size":
            if let r = Self.sizeRange(value) {
                if let lo = r.min { minSize = lo }
                if let hi = r.max { maxSize = hi }
            } else { problems.append("size:" + value) }
        case "modified", "mtime", "date", "changed":
            if let r = Self.dateRange(value, now: now) {
                if let a = r.after { modifiedAfter = a }
                if let b = r.before { modifiedBefore = b }
            } else { problems.append("modified:" + value) }
        case "text", "content":
            if value.isEmpty { problems.append("text:") } else { text.append(value) }
        case "path":
            if value.isEmpty { problems.append("path:") } else { paths.append(value.expandingHome.lowercased()) }
        case "tag", "tags":
            let names = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if names.isEmpty { problems.append("tag:") }
            for n in names where !tags.contains(n) { tags.append(n) }
        case "re", "regex":
            if (try? NSRegularExpression(pattern: value)) != nil, !value.isEmpty { regex = value } else { problems.append("re:" + value) }
        default:
            return false
        }
        return true
    }

    /// "10mb", ">10mb", "<1g", ">=5k", "1mb..1gb". Decimal units (1 KB = 1,000 bytes), as Finder counts.
    static func sizeRange(_ v: String) -> (min: Int64?, max: Int64?)? {
        let s = v.lowercased()
        if let dots = s.range(of: "..") {
            let lo = bytes(String(s[..<dots.lowerBound])), hi = bytes(String(s[dots.upperBound...]))
            guard lo != nil || hi != nil else { return nil }
            return (lo, hi)
        }
        for (op, isMin) in [(">=", true), ("<=", false), (">", true), ("<", false)] where s.hasPrefix(op) {
            guard let n = bytes(String(s.dropFirst(op.count))) else { return nil }
            // > and < are strict: 1 byte past the value.
            let strict = op.count == 1
            return isMin ? (strict ? n + 1 : n, nil) : (nil, strict ? n - 1 : n)
        }
        guard let n = bytes(s) else { return nil }
        return (n, nil)
    }

    static func bytes(_ s: String) -> Int64? {
        let t = s.trimmingCharacters(in: .whitespaces)
        let digits = t.prefix { $0.isNumber || $0 == "." }
        guard !digits.isEmpty, let n = Double(digits) else { return nil }
        let unit = t.dropFirst(digits.count)
        let mult: Double
        switch unit {
        case "", "b": mult = 1
        case "k", "kb": mult = 1e3
        case "m", "mb": mult = 1e6
        case "g", "gb": mult = 1e9
        case "t", "tb": mult = 1e12
        default: return nil
        }
        // Room for sizeRange's +1/-1: Int64(Double) traps when out of range.
        let v = n * mult
        guard v.isFinite, v < Double(Int64.max / 2) else { return nil }
        return Int64(v)
    }

    /// "today", "yesterday", "<7d" (newer than 7 days), ">1y" (older), "7d" (= <7d), "2026-12-01" (that day),
    /// ">2026-01-01", "<2026-01-01", "2026-01-01..2026-06-30" (both days in).
    static func dateRange(_ v: String, now: Date) -> (after: Double?, before: Double?)? {
        let s = v.lowercased()
        let cal = Calendar.current
        let today = cal.startOfDay(for: now).timeIntervalSince1970
        switch s {
        case "today": return (today, nil)
        case "yesterday": return (addDays(-1, to: today), today)
        default: break
        }
        if let dots = s.range(of: "..") {
            let a = day(String(s[..<dots.lowerBound])), b = day(String(s[dots.upperBound...]))
            guard a != nil || b != nil else { return nil }
            return (a, b.map { nextDay($0) })
        }
        var op = ""
        var rest = Substring(s)
        if rest.hasPrefix(">") || rest.hasPrefix("<") {
            op = String(rest.first!)
            rest = rest.dropFirst()
            if rest.hasPrefix("=") { rest = rest.dropFirst() }
        }
        if let d = day(String(rest)) {
            switch op {
            case ">": return (nextDay(d), nil)
            case "<": return (nil, d)
            default: return (d, nextDay(d))
            }
        }
        guard let ago = age(String(rest)) else { return nil }
        let t = now.timeIntervalSince1970 - ago
        return op == ">" ? (nil, t) : (t, nil)
    }

    /// "7d", "12h", "2w", "3mo", "1y" in seconds.
    static func age(_ s: String) -> Double? {
        let digits = s.prefix { $0.isNumber || $0 == "." }
        guard !digits.isEmpty, let n = Double(digits) else { return nil }
        switch s.dropFirst(digits.count) {
        case "h": return n * 3600
        case "d": return n * 86400
        case "w": return n * 7 * 86400
        case "mo": return n * 30 * 86400
        case "y": return n * 365 * 86400
        default: return nil
        }
    }

    /// Local midnight `n` calendar days away: a day around a daylight saving change has 23 or 25 hours.
    static func addDays(_ n: Int, to midnight: Double) -> Double {
        let d = Date(timeIntervalSince1970: midnight)
        return (Calendar.current.date(byAdding: .day, value: n, to: d) ?? d.addingTimeInterval(Double(n) * 86400)).timeIntervalSince1970
    }

    static func nextDay(_ midnight: Double) -> Double { addDays(1, to: midnight) }

    /// Local midnight of a "YYYY-MM-DD" day.
    static func day(_ s: String) -> Double? {
        let parts = s.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, s.split(separator: "-").count == 3 else { return nil }
        var c = DateComponents()
        c.year = parts[0]
        c.month = parts[1]
        c.day = parts[2]
        guard (1...12).contains(parts[1]), (1...31).contains(parts[2]), let d = Calendar.current.date(from: c) else { return nil }
        return d.timeIntervalSince1970
    }

    /// `*`, `?` and `\` are LIKE's wildcards and escape: a plain word matches them as characters.
    static func escapeLike(_ s: String) -> String {
        var out = ""
        for ch in s {
            if ch == "\\" || ch == "*" || ch == "?" { out.append("\\") }
            out.append(ch)
        }
        return out
    }

    // MARK: Spotlight

    /// The NSMetadataQuery predicate: every group must match; inside `ext:` or `type:`, any one.
    /// `path:` and `re:` aren't in it (Spotlight can't query them): `LocalMatcher.postFilter` applies them.
    public var spotlightPredicate: NSPredicate {
        var all: [NSPredicate] = []
        for n in names {
            let p = n.match == .exact
                ? NSPredicate(format: "kMDItemFSName ==[cd] %@", n.text)
                : NSPredicate(format: "kMDItemFSName LIKE[cd] %@", n.pattern)
            all.append(n.negated ? NSCompoundPredicate(notPredicateWithSubpredicate: p) : p)
        }
        if !extensions.isEmpty {
            all.append(Self.any(extensions.map { NSPredicate(format: "kMDItemFSName LIKE[c] %@", "*." + Self.escapeLike($0)) }))
        }
        if !kinds.isEmpty {
            var any: [NSPredicate] = []
            for k in kinds {
                if let uti = k.contentType {
                    any.append(NSPredicate(format: "kMDItemContentTypeTree == %@", uti))
                } else {
                    any += k.extensions.sorted().map { NSPredicate(format: "kMDItemFSName LIKE[c] %@", "*." + $0) }
                }
            }
            all.append(Self.any(any))
        }
        if let lo = minSize { all.append(NSPredicate(format: "kMDItemFSSize >= %@", NSNumber(value: lo))) }
        if let hi = maxSize { all.append(NSPredicate(format: "kMDItemFSSize <= %@", NSNumber(value: hi))) }
        if let a = modifiedAfter { all.append(NSPredicate(format: "kMDItemFSContentChangeDate >= %@", Date(timeIntervalSince1970: a) as NSDate)) }
        if let b = modifiedBefore { all.append(NSPredicate(format: "kMDItemFSContentChangeDate < %@", Date(timeIntervalSince1970: b) as NSDate)) }
        for t in text { all.append(NSPredicate(format: "kMDItemTextContent CONTAINS[cd] %@", t)) }
        for t in tags { all.append(NSPredicate(format: "kMDItemUserTags ==[c] %@", t)) }
        if all.isEmpty { all.append(NSPredicate(format: "kMDItemFSName LIKE %@", "*")) }
        return all.count == 1 ? all[0] : NSCompoundPredicate(andPredicateWithSubpredicates: all)
    }

    /// NSMetadataQuery throws on an OR of 1 (crash found by QA, 20th December 2026): 1 predicate goes alone.
    static func any(_ ps: [NSPredicate]) -> NSPredicate {
        ps.count == 1 ? ps[0] : NSCompoundPredicate(orPredicateWithSubpredicates: ps)
    }

    /// Where Spotlight never looks: temporary folders. A search there walks the folders instead.
    public static func spotlightSkips(_ path: String) -> Bool {
        let p = canonicalPath(path)
        return ["/private/var/folders", "/private/tmp", "/private/var/tmp", "/tmp", "/var/folders"].contains { p == $0 || p.hasPrefix($0 + "/") }
    }
}

/// The query applied to items in memory: the whole query on a folder walk, or `path:` and `re:` after Spotlight.
public final class LocalMatcher: @unchecked Sendable {
    public let query: SearchQuery
    private let names: [(NSPredicate, Bool)]
    private let regex: NSRegularExpression?
    private let extensions: Set<String>

    public init(_ query: SearchQuery) {
        self.query = query
        names = query.names.map { n in
            (n.match == .exact ? NSPredicate(format: "SELF ==[cd] %@", n.text) : NSPredicate(format: "SELF LIKE[cd] %@", n.pattern), n.negated)
        }
        regex = query.regex.flatMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
        extensions = Set(query.extensions)
    }

    /// Only what Spotlight couldn't check.
    public func postFilter(_ item: FileItem) -> Bool {
        if !query.paths.isEmpty {
            let p = item.path.lowercased()
            guard query.paths.allSatisfy({ p.contains($0) }) else { return false }
        }
        if let re = regex {
            let n = item.name as NSString
            guard re.firstMatch(in: item.name, range: NSRange(location: 0, length: n.length)) != nil else { return false }
        }
        return true
    }

    /// Everything but `text:` (content needs Spotlight).
    public func matches(_ item: FileItem) -> Bool {
        for (p, negated) in names where p.evaluate(with: item.name) == negated { return false }
        if !extensions.isEmpty, !extensions.contains(item.ext) { return false }
        if !query.kinds.isEmpty, !query.kinds.contains(where: { $0.matches(item) }) { return false }
        if query.minSize != nil || query.maxSize != nil {
            // A folder has no size until it's calculated: a size filter means files.
            guard !item.isFolder, item.kind != .directory else { return false }
            if let lo = query.minSize, item.size < lo { return false }
            if let hi = query.maxSize, item.size > hi { return false }
        }
        if let a = query.modifiedAfter, item.modified < a { return false }
        if let b = query.modifiedBefore, item.modified >= b { return false }
        return postFilter(item)
    }
}

/// Where a search result is, from the folder searched: "Projects/2026/Q4" for a search in ~/Work/Clients/Projects. The part
/// every result shares says nothing, and it pushed the part that differs out of the column.
public enum ResultPath {
    /// `folder` holds the result, `scopes` are the folders searched (empty: the whole Mac). A path outside them, or in 1 of
    /// 2 searched folders with the same name, shows whole, with ~ for home.
    public static func shown(_ folder: String, scopes: [String]) -> String {
        let roots = SearchWalker.disjoint(scopes)
        guard let root = roots.first(where: { $0 != "/" && (folder == $0 || folder.hasPrefix($0 + "/")) }),
              root != NSHomeDirectory() else { return folder.abbreviatingHome }
        let name = (root as NSString).lastPathComponent
        guard !roots.contains(where: { $0 != root && ($0 as NSString).lastPathComponent == name }) else { return folder.abbreviatingHome }
        return name + folder.dropFirst(root.count)
    }
}

/// The folder walk for scopes Spotlight skips: breadth first, so near results come first. Doesn't enter packages,
/// symlinks or other volumes (mount points aren't crossed, SPEC 7.1).
public enum SearchWalker {
    public struct Result: Sendable {
        public var items: [FileItem]
        /// Stopped at `limit`: there are more.
        public var truncated: Bool
        public var folders: Int
    }

    /// Scopes inside another scope go (and repeats): their files would come twice.
    public static func disjoint(_ scopes: [String]) -> [String] {
        func norm(_ p: String) -> String { p.count > 1 && p.hasSuffix("/") ? String(p.dropLast()) : p }
        let all = scopes.map(norm)
        var out: [String] = []
        for (i, s) in all.enumerated() {
            if out.contains(s) { continue }
            let inside = all.enumerated().contains { j, o in
                j != i && o != s && (o == "/" || s.hasPrefix(o + "/"))
            }
            if !inside { out.append(s) }
        }
        return out
    }

    public static func walk(_ query: SearchQuery, scopes: [String], showHidden: Bool, limit: Int,
                            cancelled: () -> Bool = { false }) -> Result {
        let matcher = LocalMatcher(query)
        var out: [FileItem] = []
        var folders = 0
        for scope in disjoint(scopes) {
            var dev: dev_t = 0
            var st = stat()
            if lstat(scope, &st) == 0 { dev = st.st_dev }
            var queue = [scope]
            var head = 0
            while head < queue.count {
                if cancelled() { return Result(items: out, truncated: true, folders: folders) }
                let folder = queue[head]
                head += 1
                folders += 1
                guard let items = try? DirectoryLister.list(folder) else { continue }
                for it in items {
                    if it.isHidden, !showHidden { continue }
                    if matcher.matches(it) {
                        out.append(it)
                        if out.count >= limit { return Result(items: out, truncated: true, folders: folders) }
                    }
                    guard it.kind == .directory, !it.isPackage else { continue }
                    let p = it.path
                    if lstat(p, &st) == 0, st.st_dev != dev { continue }
                    queue.append(p)
                }
                // The walked part of the queue goes: a wide tree kept every path it had seen.
                if head > 4096 {
                    queue.removeFirst(head)
                    head = 0
                }
            }
        }
        return Result(items: out, truncated: false, folders: folders)
    }
}
