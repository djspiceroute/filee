import Foundation

/// Edit > Select by Pattern… (roadmap item 4): which names in the folder a typed pattern selects.
///
/// - Wildcards (the default): `*` any run of characters, `?` 1 character, `[abc]` or `[a-z]` 1 of them (`[!abc]`
///   none of them). Several patterns with `;` between them: any one matches (`*.jpg; *.png`). A pattern without a
///   wildcard matches names that contain it. Case and accents are ignored; the whole name must match.
/// - Regular expression: ICU syntax (`NSRegularExpression`), case ignored unless asked, found anywhere in the name
///   (anchor with `^` and `$`). Each name gets at most `nameBudget` of matching time, and all names together
///   `totalBudget`: a pattern that backtracks without end (`(a+)+$`) stops and says so instead of hanging Filee.
public struct SelectPattern {
    public enum Mode: String, CaseIterable, Sendable { case wildcard, regex }

    public enum Problem: Equatable, Sendable {
        /// Not a valid regular expression (the message from ICU, if any).
        case invalid(String)
        /// Longer than `maxLength`.
        case tooLong
    }

    /// Longer patterns are refused: nobody types them, and they only cost time.
    public static let maxLength = 1000
    /// Matching time for 1 name and for every name (seconds).
    public static let nameBudget: Double = 0.05
    public static let totalBudget: Double = 1.0

    public let text: String
    public let mode: Mode
    public let caseSensitive: Bool
    private let globs: [[GlobToken]]
    private let regex: NSRegularExpression?

    /// Throws `PatternError` for a bad regular expression or a pattern past `maxLength`. An empty pattern matches nothing.
    public init(_ text: String, mode: Mode, caseSensitive: Bool = false) throws {
        self.text = text
        self.mode = mode
        self.caseSensitive = caseSensitive
        guard text.count <= Self.maxLength else { throw PatternError(problem: .tooLong) }
        switch mode {
        case .wildcard:
            regex = nil
            globs = text.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                .map { Self.compileGlob(Self.fold($0, caseSensitive: caseSensitive)) }
        case .regex:
            globs = []
            if text.isEmpty {
                regex = nil
            } else {
                do {
                    regex = try NSRegularExpression(pattern: text, options: caseSensitive ? [] : [.caseInsensitive])
                } catch {
                    throw PatternError(problem: .invalid(error.localizedDescription))
                }
            }
        }
    }

    public struct PatternError: Error, Equatable { public let problem: Problem }

    public var isEmpty: Bool { mode == .wildcard ? globs.isEmpty : regex == nil }

    public struct Result: Equatable, Sendable {
        /// Indices into the names given, in order.
        public var matches: [Int]
        /// The time budget ran out (a regular expression that backtracks): `matches` holds what was found before.
        public var timedOut: Bool
    }

    /// The names that match. `cancelled` is checked between names (a newer keystroke replaces this run).
    public func match(_ names: [String], cancelled: () -> Bool = { false }) -> Result {
        var out: [Int] = []
        guard !isEmpty else { return Result(matches: [], timedOut: false) }
        let start = Date()
        for (i, name) in names.enumerated() {
            if cancelled() { return Result(matches: out, timedOut: false) }
            switch matches(name, deadline: start.addingTimeInterval(Self.totalBudget)) {
            case true?: out.append(i)
            case false?: break
            case nil: return Result(matches: out, timedOut: true)
            }
        }
        return Result(matches: out, timedOut: false)
    }

    /// 1 name. Nil: out of time.
    public func matches(_ name: String, deadline: Date = .distantFuture) -> Bool? {
        switch mode {
        case .wildcard:
            let folded = Array(Self.fold(name, caseSensitive: caseSensitive))
            return globs.contains { Self.globMatch($0, folded) }
        case .regex:
            guard let regex else { return false }
            let end = min(deadline, Date().addingTimeInterval(Self.nameBudget))
            var found = false, outOfTime = false
            // reportProgress: ICU calls back while a long match runs, so a backtracking pattern can be stopped.
            regex.enumerateMatches(in: name, options: [.reportProgress], range: NSRange(location: 0, length: (name as NSString).length)) { result, _, stop in
                if result != nil {
                    found = true
                    stop.pointee = true
                } else if Date() > end {
                    outOfTime = true
                    stop.pointee = true
                }
            }
            return found ? true : (outOfTime ? nil : false)
        }
    }

    // MARK: Wildcards

    enum GlobToken: Equatable, Sendable {
        case char(Character)
        case any
        case star
        /// `[...]`: single characters and ranges; `negated` for `[!...]` or `[^...]`.
        case set([ClosedRange<Character>], negated: Bool)
    }

    static func fold(_ s: String, caseSensitive: Bool) -> String {
        // Names on disk are often decomposed (NFD): precomposed form first, so é matches é.
        let c = s.precomposedStringWithCanonicalMapping
        return caseSensitive ? c : c.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    static func compileGlob(_ p: String) -> [GlobToken] {
        let chars = Array(p)
        var out: [GlobToken] = []
        var i = 0
        let wild = p.contains("*") || p.contains("?") || p.contains("[")
        // No wildcard: "report" selects every name with "report" in it, as the filter does.
        if !wild { return [.star] + chars.map { .char($0) } + [.star] }
        while i < chars.count {
            let ch = chars[i]
            switch ch {
            case "*":
                if out.last != .star { out.append(.star) }
            case "?":
                out.append(.any)
            case "[":
                // A closing ] right after [ or [! is a literal ]. No closing ]: [ is a plain character.
                var j = i + 1
                var negated = false
                if j < chars.count, chars[j] == "!" || chars[j] == "^" { negated = true; j += 1 }
                let first = j
                var ranges: [ClosedRange<Character>] = []
                var closed = false
                while j < chars.count {
                    if chars[j] == "]", j > first { closed = true; break }
                    if j + 2 < chars.count, chars[j + 1] == "-", chars[j + 2] != "]" {
                        let lo = chars[j], hi = chars[j + 2]
                        ranges.append(lo <= hi ? lo...hi : hi...lo)
                        j += 3
                    } else {
                        ranges.append(chars[j]...chars[j])
                        j += 1
                    }
                }
                if closed {
                    out.append(.set(ranges, negated: negated))
                    i = j
                } else {
                    out.append(.char("["))
                }
            default:
                out.append(.char(ch))
            }
            i += 1
        }
        return out
    }

    /// Linear-time wildcard match (backtracks only to the last `*`).
    static func globMatch(_ p: [GlobToken], _ s: [Character]) -> Bool {
        var pi = 0, si = 0
        var starP = -1, starS = 0
        func one(_ t: GlobToken, _ c: Character) -> Bool {
            switch t {
            case .char(let x): return x == c
            case .any: return true
            case .star: return false
            case .set(let ranges, let negated): return ranges.contains { $0.contains(c) } != negated
            }
        }
        while si < s.count {
            if pi < p.count, p[pi] == .star {
                starP = pi
                starS = si
                pi += 1
            } else if pi < p.count, one(p[pi], s[si]) {
                pi += 1
                si += 1
            } else if starP >= 0 {
                pi = starP + 1
                starS += 1
                si = starS
            } else {
                return false
            }
        }
        while pi < p.count, p[pi] == .star { pi += 1 }
        return pi == p.count
    }
}
