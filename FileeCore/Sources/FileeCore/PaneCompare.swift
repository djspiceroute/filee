import Foundation

/// Compare Panes (roadmap item 8, SPEC 3.8): the 2 panes' folders side by side by name, presence, size and date.
/// Metadata only: nothing is read inside a file, nothing is copied. The app marks each row with the result.
public enum PaneCompare {
    /// What 1 item is, next to the item of the same name in the other pane.
    public enum Mark: UInt8, Sendable, CaseIterable {
        /// Files whose details match: name, size and date (within `Options.tolerance`). Their contents aren't read.
        case same
        /// 2 folders (or packages) of the same name: what is inside them isn't compared.
        case notCompared
        /// Nothing of that name in the other pane.
        case onlyHere
        /// Changed later than the other pane's copy.
        case newer
        /// Changed earlier than the other pane's copy.
        case older
        /// The same date, but not the same size; or a file on one side and a folder on the other.
        case differs

        /// A difference: Select Differences picks it, Show Differences Only keeps it.
        public var isDifference: Bool { self != .same && self != .notCompared }

        public var title: String {
            switch self {
            case .same: return "Matching details"
            case .notCompared: return "Folder contents not compared"
            case .onlyHere: return "Only here"
            case .newer: return "Newer here"
            case .older: return "Older here"
            case .differs: return "Differs"
            }
        }
    }

    public struct Options: Equatable, Sendable {
        /// Files of different sizes differ.
        public var sizes: Bool
        /// Files changed at different times are newer or older (settings.json `compareDates`).
        public var dates: Bool
        /// "Report.pdf" and "report.pdf" are the same name, as on APFS and HFS+ by default (`compareIgnoreCase`).
        public var ignoreCase: Bool
        /// Seconds 2 dates may be apart and still match: FAT and exFAT keep times to 2 s, SMB servers round them.
        public var tolerance: Double

        public init(sizes: Bool = true, dates: Bool = true, ignoreCase: Bool = true, tolerance: Double = 2) {
            self.sizes = sizes
            self.dates = dates
            self.ignoreCase = ignoreCase
            self.tolerance = tolerance
        }
    }

    public struct Counts: Equatable, Sendable {
        public var same = 0, notCompared = 0, onlyHere = 0, newer = 0, older = 0, differs = 0
        public init() {}
        public var differences: Int { onlyHere + newer + older + differs }
        public var total: Int { same + notCompared + differences }
        mutating func add(_ m: Mark) {
            switch m {
            case .same: same += 1
            case .notCompared: notCompared += 1
            case .onlyHere: onlyHere += 1
            case .newer: newer += 1
            case .older: older += 1
            case .differs: differs += 1
            }
        }

        /// The compare bar's first line: "2 only here · 1 newer". Parts that are 0 are left out.
        public var differenceSummary: String {
            guard total > 0 else { return "Nothing to compare" }
            guard differences > 0 else { return "No differences" }
            var parts: [String] = []
            if onlyHere > 0 { parts.append("\(onlyHere.formatted()) only here") }
            if newer > 0 { parts.append("\(newer.formatted()) newer") }
            if older > 0 { parts.append("\(older.formatted()) older") }
            if differs > 0 { parts.append("\(differs.formatted()) \(differs == 1 ? "differs" : "differ")") }
            return parts.joined(separator: " · ")
        }

        /// Its second line: "40 with matching details · 3 folders, contents not compared". Empty with neither.
        public var matchSummary: String {
            var parts: [String] = []
            if same > 0 { parts.append("\(same.formatted()) with matching details") }
            if notCompared > 0 { parts.append("\(notCompared.formatted()) \(notCompared == 1 ? "folder" : "folders"), contents not compared") }
            return parts.joined(separator: " · ")
        }

        /// Both lines as 1.
        public var summary: String { [differenceSummary, matchSummary].filter { !$0.isEmpty }.joined(separator: " · ") }
    }

    public struct Result: Equatable, Sendable {
        /// By item name, for each side.
        public var left: [String: Mark] = [:]
        public var right: [String: Mark] = [:]
        private var leftTwins: [String: String] = [:]
        private var rightTwins: [String: String] = [:]
        public var leftCounts = Counts()
        public var rightCounts = Counts()
        public init() {}

        public func marks(_ side: Int) -> [String: Mark] { side == 0 ? left : right }
        /// Most pairs have the same spelling, so only exceptions need another name.
        public func twin(of name: String, side: Int) -> String? {
            guard let mark = marks(side)[name], mark != .onlyHere else { return nil }
            return (side == 0 ? leftTwins[name] : rightTwins[name]) ?? name
        }

        fileprivate mutating func pair(_ left: String, _ right: String) {
            if !left.utf8.elementsEqual(right.utf8) {
                leftTwins[left] = right
                rightTwins[right] = left
            }
        }

        public func counts(_ side: Int) -> Counts { side == 0 ? leftCounts : rightCounts }
        /// No difference found on either side: nothing is only here, newer, older or different.
        public var identical: Bool { leftCounts.differences == 0 && rightCounts.differences == 0 }

        /// The message when Compare Panes starts, seen from pane `side`. Each pane counts its own items: 1 file that is
        /// newer on one side is a difference in both, so 1 total would count it twice.
        public func message(from side: Int) -> String {
            let here = counts(side), there = counts(1 - side)
            if here.total + there.total == 0 { return "Nothing to compare" }
            if identical {
                return here.same > 0 ? "No differences: matching details in both panes" : "No differences: the same folder names in both panes"
            }
            return "Different items: \(here.differences.formatted()) here, \(there.differences.formatted()) there"
        }
    }

    /// The key 2 names match by: Unicode-normalised (NFD and NFC names are the same name on APFS), and case-folded
    /// unless `ignoreCase` is off.
    public static func key(_ name: String, ignoreCase: Bool) -> String {
        let n = name.precomposedStringWithCanonicalMapping
        return ignoreCase ? n.folding(options: [.caseInsensitive], locale: nil) : n
    }

    /// Compares 2 listings. On a case-sensitive disk 2 names can share a key ("A" and "a"): an exact name matches
    /// first, the rest pair up in order, and what is left over is only here.
    public static func compare(_ left: [FileItem], _ right: [FileItem], options: Options = Options()) -> Result {
        var r = Result()
        var rightByKey: [String: [Int]] = [:]
        rightByKey.reserveCapacity(right.count)
        for (i, it) in right.enumerated() { rightByKey[key(it.name, ignoreCase: options.ignoreCase), default: []].append(i) }
        var rightUsed = [Bool](repeating: false, count: right.count)
        var leftByKey: [String: [Int]] = [:]
        leftByKey.reserveCapacity(left.count)
        for (i, it) in left.enumerated() { leftByKey[key(it.name, ignoreCase: options.ignoreCase), default: []].append(i) }
        for (k, lefts) in leftByKey {
            var rights = (rightByKey[k] ?? []).filter { !rightUsed[$0] }
            var pairs: [(Int, Int)] = []
            var unpaired: [Int] = []
            // Exact names first, then the rest in order.
            for l in lefts {
                if let j = rights.firstIndex(where: { right[$0].name == left[l].name }) {
                    pairs.append((l, rights.remove(at: j)))
                } else {
                    unpaired.append(l)
                }
            }
            for l in unpaired {
                if !rights.isEmpty { pairs.append((l, rights.removeFirst())) } else { set(&r, side: 0, left[l].name, .onlyHere) }
            }
            for (l, ri) in pairs {
                r.pair(left[l].name, right[ri].name)
                rightUsed[ri] = true
                let (a, b) = marks(left[l], right[ri], options)
                set(&r, side: 0, left[l].name, a)
                set(&r, side: 1, right[ri].name, b)
            }
        }
        for (i, it) in right.enumerated() where !rightUsed[i] { set(&r, side: 1, it.name, .onlyHere) }
        return r
    }

    private static func set(_ r: inout Result, side: Int, _ name: String, _ m: Mark) {
        if side == 0 { r.left[name] = m; r.leftCounts.add(m) } else { r.right[name] = m; r.rightCounts.add(m) }
    }

    /// A folder (or a package or a link to a folder) is compared by presence only: its date changes with every file
    /// added inside it, and its size isn't known without a walk.
    static func isContainer(_ it: FileItem) -> Bool { it.isFolder || it.kind == .directory }

    /// The marks of 2 items with the same name: (left's, right's).
    public static func marks(_ a: FileItem, _ b: FileItem, _ o: Options) -> (Mark, Mark) {
        let ca = isContainer(a), cb = isContainer(b)
        if ca != cb { return (.differs, .differs) }
        if ca { return (.notCompared, .notCompared) }
        if o.dates, a.modified > 0, b.modified > 0, abs(a.modified - b.modified) > o.tolerance {
            return a.modified > b.modified ? (.newer, .older) : (.older, .newer)
        }
        if o.sizes, a.size != b.size { return (.differs, .differs) }
        return (.same, .same)
    }

    /// The tooltip for a marked row: what differs, in words. `other` is the item of the same name in the other pane.
    public static func detail(_ mark: Mark, item: FileItem, other: FileItem?, options o: Options = Options()) -> String {
        guard let other else { return "Only in this pane" }
        switch mark {
        case .same:
            // Only what the settings compare.
            let what = ["name"] + (o.sizes ? ["size"] : []) + (o.dates ? ["date"] : [])
            let list = what.count == 1 ? what[0] : what.dropLast().joined(separator: ", ") + " and " + what[what.count - 1]
            return "Matching details in both panes: \(list). What's inside the file isn't compared"
        case .notCompared: return "In both panes. Folder contents not compared"
        case .onlyHere: return "Only in this pane"
        case .newer, .older:
            var s = mark == .newer ? "Newer than the other pane's copy" : "Older than the other pane's copy"
            if item.size != other.size, !isContainer(item) {
                s += item.size > other.size ? ", and bigger" : ", and smaller"
            }
            return s
        case .differs:
            if isContainer(item) != isContainer(other) {
                return isContainer(item) ? "A folder here, a file in the other pane" : "A file here, a folder in the other pane"
            }
            return item.size > other.size ? "The same date, but bigger than the other pane's copy"
                : "The same date, but smaller than the other pane's copy"
        }
    }
}

public extension Settings {
    /// Compare Panes' rules from settings.json.
    var compareOptions: PaneCompare.Options {
        PaneCompare.Options(sizes: true, dates: compareDates, ignoreCase: compareIgnoreCase)
    }
}
