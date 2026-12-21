import Foundation

/// The search field's Names / Contents switch (roadmap item 5). Contents is the same search with every plain word
/// sent as `text:` (inside the files, from Spotlight's index): the switch rewrites what was typed, so history, the
/// results title and `filee` see the ordinary query language.
extension SearchQuery {
    public enum Field: String, Sendable { case names, contents }

    /// The filter keys `parse` reads: `key:value` with another key is a word.
    static let filterKeys: Set<String> = ["ext", "type", "kind", "in", "size", "modified", "mtime", "date", "changed",
                                          "text", "content", "path", "tag", "tags", "re", "regex"]

    /// Names to Contents: each plain word and each "quoted phrase" becomes `text:`. Name syntax (`!word`, `'exact`,
    /// `^start`, `end$`, wildcards) and filters stay as typed.
    ///
    ///     invoice "Q1 total" ext:pdf  ->  text:invoice text:"Q1 total" ext:pdf
    public static func contentsText(_ raw: String) -> String {
        tokens(raw).map { t in
            if let (key, value) = filter(t) { return key + ":" + quoted(value) }
            return isPlainWord(t) ? "text:" + quoted(t.text) : word(t)
        }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Contents to Names: `text:` terms back to plain words. Everything else stays.
    public static func namesText(_ raw: String) -> String {
        tokens(raw).map { t in
            guard let (key, value) = filter(t) else { return word(t) }
            if key.lowercased() == "text" || key.lowercased() == "content" { return quoted(value, always: needsQuotes(value)) }
            return key + ":" + quoted(value)
        }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// What the switch shows for a search typed earlier: Contents when it looks inside files and has no plain word
    /// for names. `!word`, wildcards and filters don't count: they stay name syntax in both.
    public static func field(of raw: String) -> Field {
        let ts = tokens(raw)
        let hasText = ts.contains { t in filter(t).map { ["text", "content"].contains($0.0.lowercased()) && !$0.1.isEmpty } ?? false }
        let hasWords = ts.contains { filter($0) == nil && isPlainWord($0) }
        return hasText && !hasWords ? .contents : .names
    }

    /// Where a contents search finds nothing whatever is typed: Spotlight never indexes temporary folders, and
    /// network shares only when their server indexes them. Nil: the folder is searched (or the whole Mac).
    public static func contentsBlindSpot(scopes: [String], isLocal: (String) -> Bool) -> String? {
        scopes.first { spotlightSkips($0) || !isLocal($0) }
    }

    // MARK: Helpers

    private static func filter(_ t: Token) -> (String, String)? {
        guard !t.quoted, let colon = t.text.firstIndex(of: ":"), colon != t.text.startIndex else { return nil }
        let key = String(t.text[..<colon])
        guard filterKeys.contains(key.lowercased()) else { return nil }
        return (key, String(t.text[t.text.index(after: colon)...]))
    }

    /// A word that matches names by "contains": the words Contents moves inside the files.
    private static func isPlainWord(_ t: Token) -> Bool {
        guard let n = nameTerm(t) else { return false }
        return n.match == .contains && !n.negated
    }

    private static func word(_ t: Token) -> String { t.quoted ? "\"" + t.text + "\"" : t.text }

    /// Would read as name syntax or a filter without quotes.
    private static func needsQuotes(_ v: String) -> Bool {
        v.contains { $0.isWhitespace } || v.hasPrefix("!") || v.hasPrefix("'") || v.hasPrefix("^") || v.hasSuffix("$")
            || v.contains("*") || v.contains("?") || v.contains(":")
    }

    private static func quoted(_ v: String, always: Bool = false) -> String {
        always || v.contains(where: { $0.isWhitespace }) ? "\"" + v + "\"" : v
    }
}
