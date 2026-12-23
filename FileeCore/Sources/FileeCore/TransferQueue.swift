import Foundation

// The transfer queue (SPEC 5.7, roadmap R5b): one copy per disk at a time, pause, resume, retry, reorder,
// and a bounded history. The app owns the jobs and the panel; the rules live here, where they're tested.

/// Pauses a transfer: between items, and inside a copy (copyfile's callback waits here, so the copy goes on
/// from the same byte when resumed). Cancel always wins: a paused transfer that is cancelled stops at once.
public final class PauseGate: @unchecked Sendable {
    private let lock = NSLock()
    private var paused = false
    public init() {}

    public var isPaused: Bool {
        lock.lock()
        defer { lock.unlock() }
        return paused
    }

    public func pause() { set(true) }
    public func resume() { set(false) }

    private func set(_ value: Bool) {
        lock.lock()
        paused = value
        lock.unlock()
    }

    /// Blocks while paused, until resumed or cancelled. Returns at once when not paused.
    public func wait(cancel: CancelToken) {
        while isPaused && !cancel.isCancelled { usleep(20_000) }
    }
}

/// What the queue shows for a job that hasn't ended.
public enum QueueState: String, Codable, Sendable {
    /// Not running: never started, or resumed and waiting for its disk to be free.
    case waiting
    case running
    /// Paused by the user. A paused job gives up its disks, so the next job on them can start.
    case paused
}

/// 1 job as the scheduler sees it.
public struct QueueSlot: Equatable, Sendable {
    public var id: Int
    /// The disks the job reads from and writes to (volume roots, or any stable name).
    public var disks: Set<String>
    public var state: QueueState
    /// False for a move within 1 disk (renames: no data moves), which never waits.
    public var needsLane: Bool

    public init(id: Int, disks: Set<String>, state: QueueState, needsLane: Bool = true) {
        self.id = id
        self.disks = disks
        self.state = state
        self.needsLane = needsLane
    }
}

/// Which jobs run: 1 per disk at a time, in queue order.
public enum TransferLanes {
    /// The waiting jobs that may start now, in queue order. A running job holds its disks; a paused one gives
    /// them up. A waiting job that can't start keeps its disks, so a later job on the same disk doesn't jump
    /// ahead of it. `oneAtATime` false (Settings off): every waiting job starts.
    public static func startable(_ slots: [QueueSlot], oneAtATime: Bool = true) -> [Int] {
        var busy = Set<String>()
        for s in slots where s.state == .running && s.needsLane { busy.formUnion(s.disks) }
        var out: [Int] = []
        for s in slots where s.state == .waiting {
            if !oneAtATime || !s.needsLane {
                out.append(s.id)
            } else if busy.isDisjoint(with: s.disks) {
                out.append(s.id)
                busy.formUnion(s.disks)
            } else {
                busy.formUnion(s.disks)
            }
        }
        return out
    }

    /// What a waiting job waits for: the first running job on one of its disks, else the first job ahead of it
    /// in the queue that waits for one of them. Nil when nothing holds it back.
    public static func blocker(of id: Int, in slots: [QueueSlot]) -> Int? {
        guard let me = slots.first(where: { $0.id == id }), me.state == .waiting, me.needsLane else { return nil }
        if let r = slots.first(where: { $0.state == .running && $0.needsLane && !$0.disks.isDisjoint(with: me.disks) }) {
            return r.id
        }
        for s in slots {
            if s.id == id { break }
            if s.state == .waiting && s.needsLane && !s.disks.isDisjoint(with: me.disks) { return s.id }
        }
        return nil
    }

    /// The queue's order with `id` moved to `index` (clamped). Unknown ids leave the order as it is.
    public static func move(_ id: Int, to index: Int, in order: [Int]) -> [Int] {
        guard let from = order.firstIndex(of: id) else { return order }
        var out = order
        out.remove(at: from)
        out.insert(id, at: max(0, min(index, out.count)))
        return out
    }
}

/// 1 finished transfer, as History shows it and Retry needs it.
public struct TransferHistoryEntry: Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Sendable {
        case done, failed, cancelled
        /// Stopped from outside: its disk was ejected, or another disk mounted at its path.
        case stopped
    }

    public var id: String
    /// "copy" or "move".
    public var mode: String
    /// The first item's name and how many items the job had.
    public var firstName: String
    public var count: Int
    public var destination: String
    /// "DJ_SSD" or the folder's own name.
    public var destinationName: String
    public var outcome: Outcome
    public var started: Date
    public var ended: Date
    public var bytes: Int64
    public var itemsDone: Int
    /// The first errors, with what failed and why.
    public var errors: [String]
    /// The items not done (failed, stopped or not started), for Retry. Bounded: `unfinishedCount` has them all.
    public var unfinished: [String]
    public var unfinishedCount: Int

    public static let errorLimit = 5
    public static let unfinishedLimit = 2000

    public init(id: String = UUID().uuidString, mode: String, sources: [String], destination: String, destinationName: String,
                outcome: Outcome, started: Date, ended: Date, bytes: Int64, itemsDone: Int, errors: [String], unfinished: [String]) {
        self.id = id
        self.mode = mode
        firstName = sources.first.map { ($0 as NSString).lastPathComponent } ?? ""
        count = sources.count
        self.destination = destination
        self.destinationName = destinationName
        self.outcome = outcome
        self.started = started
        self.ended = ended
        self.bytes = bytes
        self.itemsDone = itemsDone
        self.errors = Array(errors.prefix(Self.errorLimit))
        self.unfinished = Array(unfinished.prefix(Self.unfinishedLimit))
        unfinishedCount = unfinished.count
    }

    /// Retry is offered for a job that didn't finish and left items to do.
    /// Not for a Quick Action's job (`mode` is its title, such as "Make Video Smaller"): it's started again from its menu.
    public var canRetry: Bool { outcome != .done && !unfinished.isEmpty && !isWork }

    /// A queued Quick Action (SPEC 5.10), not a copy or a move: `mode` holds its title.
    public var isWork: Bool { mode != "copy" && mode != "move" }

    private var what: String { count == 1 ? "“\(firstName)”" : Count.of(count, "item", "items") }

    /// "Copied 3 items to DJ_SSD", "Copy to DJ_SSD failed: 2 of 3 done".
    public var title: String {
        let copy = mode == "copy"
        if isWork {
            switch outcome {
            case .done: return "\(mode): \(what) done"
            case .failed: return "\(mode) of \(what) failed: \(itemsDone) of \(count) done"
            case .cancelled: return "\(mode) of \(what) cancelled: \(itemsDone) of \(count) done"
            case .stopped: return "\(mode) of \(what) stopped: \(itemsDone) of \(count) done"
            }
        }
        switch outcome {
        case .done: return "\(copy ? "Copied" : "Moved") \(what) to \(destinationName)"
        case .failed: return "\(copy ? "Copy" : "Move") of \(what) to \(destinationName) failed: \(itemsDone) of \(count) done"
        case .cancelled: return "\(copy ? "Copy" : "Move") of \(what) to \(destinationName) cancelled: \(itemsDone) of \(count) done"
        case .stopped: return "\(copy ? "Copy" : "Move") of \(what) to \(destinationName) stopped: \(itemsDone) of \(count) done"
        }
    }

    /// "today 11:04 · 1.20 GB · 40 s · why it failed".
    public func detail(base1000: Bool? = nil) -> String {
        var parts = [Format.date(ended.timeIntervalSince1970)]
        if bytes > 0 { parts.append(Format.size(bytes, base1000: base1000)) }
        let secs = max(0, ended.timeIntervalSince(started))
        parts.append(secs < 60 ? "\(max(1, Int(secs.rounded()))) s" : "\(Int((secs / 60).rounded())) min")
        if let e = errors.first { parts.append(e) }
        return parts.joined(separator: " · ")
    }
}

/// The last 100 transfers, newest first, kept in `~/.filee/run/transfer-history.json`.
public struct TransferHistory: Codable, Equatable, Sendable {
    public static let limit = 100
    public private(set) var entries: [TransferHistoryEntry] = []

    public init(entries: [TransferHistoryEntry] = []) {
        self.entries = Array(entries.prefix(Self.limit))
    }

    public mutating func add(_ e: TransferHistoryEntry) {
        entries.insert(e, at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
    }

    public mutating func remove(id: String) { entries.removeAll { $0.id == id } }
    public mutating func clear() { entries.removeAll() }

    /// A missing or damaged file is an empty history.
    public static func load(from url: URL) -> TransferHistory {
        guard let data = try? Data(contentsOf: url) else { return TransferHistory() }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (try? d.decode(TransferHistory.self, from: data)).map { TransferHistory(entries: $0.entries) } ?? TransferHistory()
    }

    /// Atomic, readable by the user only (it names files and folders).
    public func save(to url: URL) throws {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try e.encode(self).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// How long a transfer has really worked: the wait for its turn and its pauses don't count, so its speed and the time
/// left are those of the copy itself.
public struct WorkClock: Sendable, Equatable {
    private var worked: TimeInterval = 0
    private var since: TimeInterval?

    public init() {}

    /// It works from `now` on. No change when it already does.
    public mutating func start(_ now: TimeInterval) { if since == nil { since = now } }

    public mutating func stop(_ now: TimeInterval) {
        worked = elapsed(now)
        since = nil
    }

    public func elapsed(_ now: TimeInterval) -> TimeInterval { worked + (since.map { max(0, now - $0) } ?? 0) }
}
