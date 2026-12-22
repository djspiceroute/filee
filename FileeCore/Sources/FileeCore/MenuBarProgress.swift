import Foundation

/// What the menu bar icon shows while copies and moves run (SPEC 5.7, item 66): when it's there, how full its ring is,
/// and its words. The app draws it and builds its menu; the rules live here, where they're tested.
public struct MenuBarProgress: Equatable, Sendable {
    /// 1 transfer that hasn't ended.
    public struct Job: Equatable, Sendable {
        public var id: Int
        public var state: QueueState
        /// 0 to 1.
        public var fraction: Double

        public init(id: Int, state: QueueState, fraction: Double) {
            self.id = id
            self.state = state
            self.fraction = fraction
        }
    }

    /// A copy that ends sooner never shows the icon: it would only flash.
    public static let delay: TimeInterval = 1

    public private(set) var jobs: [Job] = []
    /// Transfers done since the queue was last empty: they count as full, so the ring doesn't jump back when 1 ends.
    public private(set) var finished = 0
    private var began: TimeInterval?

    public init() {}

    /// The transfers as they stand. An empty queue starts the count again.
    public mutating func update(_ jobs: [Job], now: TimeInterval) {
        self.jobs = jobs
        if jobs.isEmpty {
            finished = 0
            began = nil
        } else if began == nil {
            began = now
        }
    }

    /// A transfer was done (not cancelled, failed or stopped: those leave the count).
    public mutating func finish() { finished += 1 }

    public func visible(now: TimeInterval) -> Bool {
        guard let began else { return false }
        return now - began >= Self.delay
    }

    /// The whole queue, 0 to 1: every transfer weighs the same (a waiting one's size isn't known yet).
    public var fraction: Double {
        let total = jobs.count + finished
        guard total > 0 else { return 0 }
        return (jobs.reduce(0) { $0 + min(1, max(0, $1.fraction)) } + Double(finished)) / Double(total)
    }

    /// Nothing moves until something is resumed.
    public var paused: Bool { !jobs.isEmpty && jobs.allSatisfy { $0.state == .paused } }

    /// The icon's tooltip, and what VoiceOver reads: "Filee: 2 transfers, 45% done".
    public var words: String {
        let what = Count.of(jobs.count, "transfer", "transfers")
        return paused ? "Filee: \(what) paused at \(Self.percent(fraction))" : "Filee: \(what), \(Self.percent(fraction)) done"
    }

    /// "45%", rounded down and never 100% while something is left to do.
    public static func percent(_ fraction: Double) -> String {
        "\(min(99, max(0, Int(fraction * 100))))%"
    }

    /// A menu is as wide as its longest line: a long one loses its middle, so the start and where it's going stay.
    public static func short(_ text: String, limit: Int = 56) -> String {
        guard text.count > limit, limit > 2 else { return text }
        let tail = (limit - 1) / 2
        return text.prefix(limit - 1 - tail) + "…" + text.suffix(tail)
    }
}
