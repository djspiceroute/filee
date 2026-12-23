import Foundation

/// Tracks recently arrived paths so each glows once when first shown on screen, and remembers its undo step while
/// that step is still recent. Times come in from the caller's monotonic clock and are never read here.
public struct Arrivals: Sendable {
    /// How long an arrival's glow lasts once started.
    public static let glow: TimeInterval = 2
    /// How long an arrival stays eligible to glow, to offer Undo on its row, and to carry VoiceOver's note.
    public static let wait: TimeInterval = 60

    private static let futureSkew: Double = 10
    private static let partialSuffixes: [[UInt8]] = [
        Array(".crdownload".utf8),
        Array(".download".utf8),
        Array(".part".utf8),
        Array(".partial".utf8),
        Array(".opdownload".utf8),
        Array(".aria2".utf8),
        Array(".!ut".utf8),
    ]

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

    /// Earliest expiry time among current entries, so the caller can schedule one purge timer for all of them.
    public func nextExpiry(after now: TimeInterval) -> TimeInterval? {
        var earliest: TimeInterval?
        for entry in entries.values {
            let expiry = entry.landedAt + Self.wait
            if let current = earliest {
                if expiry < current { earliest = expiry }
            } else {
                earliest = expiry
            }
        }
        return earliest
    }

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
    /// Fast path returns `[]` with zero allocations when nothing in `new` is recent and no partial in `old` could have completed.
    public static func found(old: [FileItem], new: [FileItem], now: Double, sinceLast: TimeInterval) -> [String] {
        var hasCandidate = false
        for item in new {
            if item.isHidden || isPartial(item.name) { continue }
            if isRecentCandidate(item, now: now, sinceLast: sinceLast) {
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
        for item in old where !item.isHidden {
            oldByName[item.name] = item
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

    /// Zero-allocation case-insensitive suffix check for partial download extensions, ignoring dot-prefixed bare names.
    static func isPartial(_ name: String) -> Bool {
        let bytes = name.utf8
        let total = bytes.count
        for suffix in partialSuffixes {
            let len = suffix.count
            guard total > len else { continue }
            var idx = bytes.index(bytes.endIndex, offsetBy: -len)
            var matched = true
            for expected in suffix {
                var b = bytes[idx]
                if b >= 0x41 && b <= 0x5A { b += 0x20 }
                if b != expected {
                    matched = false
                    break
                }
                idx = bytes.index(after: idx)
            }
            if matched { return true }
        }
        return false
    }
}
