import Foundation

/// Tracks recently arrived paths so each glows once when first shown on screen, and remembers its undo step while
/// that step is still recent. Times come in from the caller's monotonic clock and are never read here.
public struct Arrivals: Sendable {
    /// How long an arrival's glow lasts once started.
    public static let glow: TimeInterval = 2
    /// How long an arrival stays eligible to glow, to offer Undo on its row, and to carry VoiceOver's note.
    public static let wait: TimeInterval = 60

    private static let futureSkew: Double = 10
    private static let partialExtensions: Set<String> = ["crdownload", "download", "part", "partial", "opdownload", "aria2", "!ut"]
    /// The last letters of those extensions, in both cases: most names are ruled out by 1 byte.
    private static let partialEndings = Set("dtl2DTL".utf8)

    private struct Entry: Sendable {
        var landedAt: TimeInterval
        var startedAt: TimeInterval?
        var step: Int?
        var ignored: Bool

        var isWaiting: Bool { !ignored && startedAt == nil }
    }

    private var entries: [String: Entry] = [:]
    private var waitingCount = 0

    public init() {}

    public var isEmpty: Bool { entries.isEmpty }
    /// True while at least one non-ignored entry has not started glowing yet. O(1).
    public var waiting: Bool { waitingCount > 0 }

    /// Filee's own copy or move: always a fresh entry, replacing any older one for the path.
    public mutating func land(_ paths: [String], step: Int?, at now: TimeInterval) {
        for path in paths where !path.isEmpty {
            set(path, Entry(landedAt: now, startedAt: nil, step: step, ignored: false))
        }
    }

    /// Items found by a folder listing. Leaves any non-expired entry (including ignored or already started) alone.
    public mutating func notice(_ paths: [String], at now: TimeInterval) {
        for path in paths where !path.isEmpty {
            if let existing = entries[path], now - existing.landedAt < Self.wait { continue }
            set(path, Entry(landedAt: now, startedAt: nil, step: nil, ignored: false))
        }
    }

    /// Marks a path made by New Folder, New File or templates so a later listing never glows it.
    public mutating func ignore(_ path: String, at now: TimeInterval) {
        guard !path.isEmpty else { return }
        set(path, Entry(landedAt: now, startedAt: nil, step: nil, ignored: true))
    }

    /// Returns when this path's glow started, starting it now if needed. Nil when absent, ignored, expired or finished.
    public mutating func start(_ path: String, at now: TimeInterval) -> TimeInterval? {
        guard var entry = entries[path], !entry.ignored, now - entry.landedAt < Self.wait else { return nil }
        if let s = entry.startedAt {
            return now - s < Self.glow ? s : nil
        }
        entry.startedAt = now
        set(path, entry)
        return now
    }

    /// Same as `start`, without starting an unstarted glow.
    public func started(_ path: String, at now: TimeInterval) -> TimeInterval? {
        guard let entry = entries[path], !entry.ignored, now - entry.landedAt < Self.wait,
              let s = entry.startedAt, now - s < Self.glow else { return nil }
        return s
    }

    /// The undo step that brought `path`, until `wait` seconds after it landed.
    public func step(of path: String, at now: TimeInterval) -> Int? {
        guard let entry = entries[path], !entry.ignored, now - entry.landedAt < Self.wait else { return nil }
        return entry.step
    }

    /// True while `path` is a non-ignored arrival within `wait` seconds of landing.
    public func isRecent(_ path: String, at now: TimeInterval) -> Bool {
        guard let entry = entries[path], !entry.ignored else { return false }
        return now - entry.landedAt < Self.wait
    }

    /// When the oldest entry expires, so 1 purge timer serves them all.
    public var nextExpiry: TimeInterval? { entries.values.map(\.landedAt).min().map { $0 + Self.wait } }

    /// Drops entries at least `wait` seconds old.
    public mutating func purge(at now: TimeInterval) {
        guard !entries.isEmpty else { return }
        var removedWaiting = 0
        entries = entries.filter { _, entry in
            let keep = now - entry.landedAt < Self.wait
            if !keep && entry.isWaiting { removedWaiting += 1 }
            return keep
        }
        waitingCount -= removedWaiting
    }

    private mutating func set(_ path: String, _ entry: Entry) {
        if let old = entries[path], old.isWaiting { waitingCount -= 1 }
        if entry.isWaiting { waitingCount += 1 }
        entries[path] = entry
    }

    // MARK: Listing diff

    private struct RenameKey: Hashable {
        let kind: FileItem.Kind
        let created: Double
        let size: Int64
    }

    /// Pure diff for folder listings, safe to call off the main thread.
    /// When nothing in `new` is recent and `old` had no partial download, it stops before it compares any names.
    public static func found(old: [FileItem], new: [FileItem], now: Double, sinceLast: TimeInterval) -> [String] {
        var hasCandidate = false
        for item in new {
            // The dates first: comparing 2 numbers rules out nearly every item.
            if isRecentCandidate(item, now: now, sinceLast: sinceLast), !item.isHidden, !isPartial(item.name) {
                hasCandidate = true
                break
            }
        }
        var hasPartialInOld = false
        for item in old {
            if !item.isHidden && item.created > 0 && isPartial(item.name) {
                hasPartialInOld = true
                break
            }
        }
        guard hasCandidate || hasPartialInOld else { return [] }

        var newNames = Set<String>()
        newNames.reserveCapacity(new.count)
        for item in new where !item.isHidden {
            newNames.insert(item.name)
        }

        var oldByName: [String: FileItem] = [:]
        oldByName.reserveCapacity(old.count)
        var gonePartialCreated = Set<Double>()
        var goneKeys = Set<RenameKey>()
        for item in old {
            // A hidden file that is shown now was there before. One renamed to a visible name is how rsync and others
            // finish a download, so it doesn't count as a rename.
            oldByName[item.name] = item
            if item.isHidden { continue }
            if !newNames.contains(item.name) && item.created > 0 {
                if isPartial(item.name) {
                    gonePartialCreated.insert(item.created)
                } else {
                    goneKeys.insert(RenameKey(kind: item.kind, created: item.created, size: item.size))
                }
            }
        }

        var arrivals: [String] = []
        for item in new where !item.isHidden && !isPartial(item.name) {
            if !gonePartialCreated.isEmpty && item.created > 0 && gonePartialCreated.contains(item.created) {
                if let prev = oldByName[item.name] {
                    if prev.created != item.created || prev.size == 0 {
                        arrivals.append(item.path)
                    }
                } else {
                    arrivals.append(item.path)
                }
                continue
            }
            guard isRecentCandidate(item, now: now, sinceLast: sinceLast) else { continue }
            if oldByName[item.name] != nil { continue }
            if item.created > 0 && goneKeys.contains(RenameKey(kind: item.kind, created: item.created, size: item.size)) {
                continue
            }
            arrivals.append(item.path)
        }
        return arrivals
    }

    private static func isRecentCandidate(_ item: FileItem, now: Double, sinceLast: TimeInterval) -> Bool {
        if item.added > 0 {
            return now - item.added <= wait && item.added - now <= futureSkew
        }
        return sinceLast < wait
    }

    /// A download still being written, by its extension (any case).
    static func isPartial(_ name: String) -> Bool {
        guard let last = name.utf8.last, partialEndings.contains(last) else { return false }
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        return partialExtensions.contains(name[name.index(after: dot)...].lowercased())
    }
}

/// The names a copy or move gives the items it makes in its folder: its sources' names, and "name 2" when both are kept.
/// Built once, when first asked, on the caller's thread.
public final class TransferNames: @unchecked Sendable {
    private let sources: [String]
    private let anyName: Bool
    private let lock = NSLock()
    private var bases: Set<String>?

    /// `anyName`: the names can't be told beforehand, so every name counts as the transfer's.
    public init(sources: [String], anyName: Bool = false) {
        self.sources = sources
        self.anyName = anyName
    }

    /// True when the transfer may be making an item called `name`.
    public func covers(_ name: String) -> Bool {
        if anyName { return true }
        lock.lock()
        defer { lock.unlock() }
        let known = bases ?? Set(sources.map { Self.base(($0 as NSString).lastPathComponent) })
        bases = known
        return known.contains(Self.base(name))
    }

    /// "Report 2.txt" -> "report.txt", as FileOps.uniqueName counts, in lower case like the disk compares.
    private static func base(_ name: String) -> String {
        let ns = name.lowercased() as NSString
        let ext = ns.pathExtension
        var stem = ns.deletingPathExtension
        if let space = stem.lastIndex(of: " "), space != stem.startIndex, let n = Int(stem[stem.index(after: space)...]), n >= 2 {
            stem = String(stem[..<space])
        }
        return ext.isEmpty ? stem : stem + "." + ext
    }
}
