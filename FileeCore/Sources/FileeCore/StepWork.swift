import Foundation

/// An undo, a redo or a new item whose files have to be copied between 2 disks: it runs off the main thread as a job of
/// the transfer queue (SPEC 5.1), so it has a row with progress, Pause and Cancel like any copy. This is what the work
/// reports to and asks: each move goes through `move`, which counts the bytes and stops on Cancel.
public final class StepWork: @unchecked Sendable {
    private let job: Transfer
    private let title: String
    private let sizes: [String: Int64]
    private let total: Int64
    private var bytesBefore: Int64 = 0
    private var itemsDone = 0

    /// Measures the job's sources first (off the main thread: a folder is walked).
    public init(_ job: Transfer) {
        self.job = job
        title = job.workTitle ?? ""
        var sizes: [String: Int64] = [:]
        for s in job.sources { sizes[s] = FileOps.measure([s], cancel: job.cancel).bytes }
        self.sizes = sizes
        total = sizes.values.reduce(0, +)
    }

    public var isCancelled: Bool { job.cancel.isCancelled }

    /// `FileOps.moveItem` with this job's progress and Cancel. `original`: the item's name when the job was queued, when
    /// it has stepped aside since.
    public func move(_ source: String, to destination: String, original: String? = nil) throws {
        try run(source, size: sizes[original ?? source] ?? 0, name: destination) { progress in
            try FileOps.moveItem(source, to: destination, cancel: job.cancel, progress: progress)
        }
    }

    /// `FileOps.copyItem`, the same way.
    public func copy(_ source: String, to destination: String) throws {
        try run(source, size: sizes[source] ?? 0, name: destination) { progress in
            try FileOps.copyItem(source, to: destination, cancel: job.cancel, progress: progress)
        }
    }

    private func run(_ source: String, size: Int64, name: String, _ body: (@escaping (Int64) -> Void) throws -> Void) throws {
        if job.pauseBeforeEachItem > 0 { Thread.sleep(forTimeInterval: job.pauseBeforeEachItem) }
        job.pause.wait(cancel: job.cancel)
        if isCancelled { throw OperationError.cancelled }
        let report: (Int64) -> Void = { [self] bytes in
            var p = OperationProgress(title: title, currentName: (name as NSString).lastPathComponent, itemsDone: itemsDone,
                                      itemsTotal: job.sources.count, bytesDone: min(total, bytesBefore + bytes), bytesTotal: total)
            p.currentSource = source
            p.currentTarget = name
            p.currentFraction = size > 0 ? min(1, Double(bytes) / Double(size)) : 0
            job.report(p)
        }
        report(0)
        try body { [self] bytes in
            job.pause.wait(cancel: job.cancel)
            report(bytes)
        }
        bytesBefore += size
        itemsDone += 1
    }
}

extension UndoRecord {
    /// Whether the inverse copies files from 1 disk to another, which takes as long as the files are large. Any other
    /// inverse is a rename or a flag, done at once.
    public var crossesDisks: Bool {
        switch self {
        case .moved(let pairs), .trashed(let pairs):
            // 1 item stands for the others that go between the same 2 folders.
            var seen = Set<[String]>()
            for p in pairs where !p.to.isEmpty {
                let folder = (p.from as NSString).deletingLastPathComponent
                let key = [(p.to as NSString).deletingLastPathComponent, folder]
                guard !seen.contains(key), FileOps.itemExists(p.to) else { continue }
                seen.insert(key)
                if !FileOps.sameVolume(p.to, folder) { return true }
            }
            return false
        case .group(let records): return records.contains(where: \.crossesDisks)
        default: return false
        }
    }

    /// The items the inverse moves, where they are now: a queued undo's sources.
    public var movedNow: [String] {
        switch self {
        case .moved(let pairs), .trashed(let pairs): return pairs.map(\.to).filter { !$0.isEmpty }
        case .group(let records): return records.flatMap(\.movedNow)
        default: return []
        }
    }

    /// The folders the inverse puts its items back in, each once, the first item's first: where a queued undo is going.
    public var homeFolders: [String] {
        var seen = Set<String>()
        return homes.filter { seen.insert($0).inserted }
    }

    private var homes: [String] {
        switch self {
        case .moved(let pairs), .trashed(let pairs):
            return pairs.filter { !$0.to.isEmpty }.map { ($0.from as NSString).deletingLastPathComponent }
        case .group(let records): return records.flatMap(\.homes)
        default: return []
        }
    }
}
