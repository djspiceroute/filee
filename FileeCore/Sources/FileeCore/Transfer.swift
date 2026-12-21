import Foundation

/// 1 step on the undo stack. Each case holds what its inverse needs.
public enum UndoRecord: Sendable, Equatable {
    /// Items moved or renamed: (from, to).
    case moved([Pair])
    /// Items created by a copy, a new folder or an extract: undo moves them to the Trash.
    case created([String])
    /// Items moved to the Trash: (original path, path in the Trash).
    case trashed([Pair])
    /// Several records undone as 1 step, last first.
    indirect case group([UndoRecord])
    /// An item's permissions changed (Get Info): its path, the mode bits before and after.
    case mode(String, from: Int, to: Int)

    public struct Pair: Sendable, Equatable {
        public var from: String
        public var to: String
        public init(_ from: String, _ to: String) {
            self.from = from
            self.to = to
        }
    }

    public var title: String {
        switch self {
        case .moved(let p): return p.count == 1 ? "Move" : "Move \(Count.of(p.count, "Item", "Items"))"
        case .created(let p): return p.count == 1 ? "Create" : "Create \(Count.of(p.count, "Item", "Items"))"
        case .trashed(let p): return p.count == 1 ? "Move to Trash" : "Move \(Count.of(p.count, "Item", "Items")) to Trash"
        case .group(let r):
            // A Replace groups the replaced items' Trash record with the copy or move: name it after the copy or move.
            let main = r.first { if case .trashed = $0 { return false } else { return true } }
            return (main ?? r.first)?.title ?? "Change"
        case .mode: return "Change Permissions"
        }
    }

    /// Runs the inverse. Returns the record that redoes it.
    public func revert() throws -> UndoRecord {
        switch self {
        case .moved(let pairs):
            var done: [Pair] = []
            for p in pairs.reversed() {
                try FileOps.moveItem(p.to, to: p.from)
                done.append(Pair(p.to, p.from))
            }
            return .moved(done)
        case .created(let paths):
            var done: [Pair] = []
            for p in paths {
                let t = try FileOps.trash(p)
                done.append(Pair(p, t))
            }
            return .trashed(done)
        case .trashed(let pairs):
            var done: [String] = []
            for p in pairs where !p.to.isEmpty {
                try FileOps.moveItem(p.to, to: p.from)
                done.append(p.from)
            }
            return .created(done)
        case .group(let records):
            var redo: [UndoRecord] = []
            for r in records.reversed() { redo.append(try r.revert()) }
            return .group(redo)
        case .mode(let path, let from, let to):
            try FileOps.setMode(path, FileMode(from))
            return .mode(path, from: to, to: from)
        }
    }

    /// The paths to select after the record ran (or after its inverse ran, for the redo record).
    public var resultPaths: [String] {
        switch self {
        case .moved(let p): return p.map(\.to)
        case .created(let p): return p
        case .trashed: return []
        case .group(let r): return r.last?.resultPaths ?? []
        case .mode(let p, _, _): return [p]
        }
    }
}

/// The session's undo and redo stacks, 50 steps.
public final class UndoStack: @unchecked Sendable {
    public private(set) var undo: [UndoRecord] = []
    public private(set) var redo: [UndoRecord] = []
    public let limit = 50
    public init() {}

    public func push(_ r: UndoRecord) {
        undo.append(r)
        if undo.count > limit { undo.removeFirst() }
        redo.removeAll()
    }

    public func popUndo() -> UndoRecord? { undo.popLast() }
    public func popRedo() -> UndoRecord? { redo.popLast() }
    public func pushRedo(_ r: UndoRecord) { redo.append(r) }
    public func pushUndoKeepingRedo(_ r: UndoRecord) { undo.append(r) }
}

/// Copies or moves several items into 1 folder: totals, conflicts, progress, cancel, undo record.
public final class Transfer: @unchecked Sendable {
    public enum Mode: Sendable { case copy, move }

    public let mode: Mode
    public let sources: [String]
    public let destinationFolder: String
    public let cancel = CancelToken()
    /// Called on the transfer's thread. Return the choice for 1 conflicting name. `applyToAll` is the user's tick.
    public var resolveConflict: ((String) -> (ConflictChoice, Bool))?
    public var onProgress: ((OperationProgress) -> Void)?

    public private(set) var errors: [String] = []
    public private(set) var results: [String] = []
    /// The sources not done when the transfer ended (failed, stopped or never started): what Retry copies again.
    public private(set) var unfinished: [String] = []
    /// Pause and Resume (SPEC 5.7): the transfer waits between items and inside a copy while paused.
    public let pause = PauseGate()

    /// Where the transfer records what it's doing, so a crash can be recovered (SPEC 5.6). Nil: no record.
    public var journal: TransferJournal?
    /// Why the transfer stopped by itself ("the destination disk changed"), nil when it didn't.
    public private(set) var stoppedReason: String?
    /// The latest progress, for the quit and eject questions (read on the main thread).
    public var lastProgress: OperationProgress? {
        progressLock.lock()
        defer { progressLock.unlock() }
        return latest
    }
    private var latest: OperationProgress?
    private let progressLock = NSLock()
    private func keep(_ p: OperationProgress) {
        progressLock.lock()
        latest = p
        progressLock.unlock()
    }
    /// QA: a pause before each item, so a transfer is still running when a step looks at it.
    public var pauseBeforeEachItem: TimeInterval = 0
    /// Which items are checked against their original once copied (SPEC 5.9): settings.json `verifyCopies`.
    public var verify: VerifyMode = .off
    public var verifyAlgorithm: ChecksumAlgorithm = .sha256
    /// Tests and QA: runs on the copy just before it's checked (to change a byte of it).
    public var willVerify: ((String) -> Void)?
    /// How many items were checked and matched.
    public private(set) var verified = 0
    /// The destination volume's UUID, read when the transfer starts. `volumeID` is replaced by tests.
    public var volumeID: (String) -> String? = TransferJournal.volumeID

    public init(mode: Mode, sources: [String], into folder: String) {
        self.mode = mode
        self.sources = sources
        destinationFolder = folder
    }

    /// Runs to the end, synchronously. Returns the undo record, or nil when nothing changed.
    public func run() -> UndoRecord? {
        let title = mode == .copy ? "Copying" : "Moving"
        var progress = OperationProgress(title: title, currentName: "", itemsDone: 0, itemsTotal: sources.count, bytesDone: 0, bytesTotal: 0)
        // Totals in bytes only when data really moves (copy, or move to another volume).
        let needsBytes = mode == .copy || sources.contains { !FileOps.sameVolume($0, destinationFolder) }
        var sizes: [Int64] = Array(repeating: 0, count: sources.count)
        if needsBytes {
            for (i, s) in sources.enumerated() { sizes[i] = FileOps.measure([s], cancel: cancel).bytes }
            progress.bytesTotal = sizes.reduce(0, +)
        }
        onProgress?(progress)
        keep(progress)

        // The destination's disk, by UUID: if another disk mounts at the same path mid-way (the first was
        // ejected and a second plugged in), the transfer stops rather than carry on into it.
        let destinationVolume = volumeID(destinationFolder)
        let record = journal?.writer(JournalPlan(mode: mode == .copy ? "copy" : "move", sources: sources,
                                                 destinationFolder: destinationFolder, destinationVolume: destinationVolume,
                                                 destinationVolumeName: TransferJournal.volumeName(destinationFolder)))
        defer { record?.close() }
        let userProgress = onProgress
        let publish: (OperationProgress) -> Void = { [weak self] p in
            self?.keep(p)
            record?.progress(done: p.bytesDone, total: p.bytesTotal)
            userProgress?(p)
        }

        var allChoice: ConflictChoice?
        var moved: [UndoRecord.Pair] = []
        var created: [String] = []
        /// Items that a Replace moved to the Trash: (original path, path in the Trash).
        var replaced: [UndoRecord.Pair] = []
        /// Moves across volumes that copied but couldn't remove their source: copies, as far as undo is concerned.
        var copiedNotMoved: [String] = []
        var bytesBefore: Int64 = 0
        /// The items done or skipped: every other one is `unfinished` at the end.
        var settled = Set<Int>()
        defer { unfinished = sources.enumerated().filter { !settled.contains($0.offset) }.map(\.element) }

        for (index, source) in sources.enumerated() {
            if pauseBeforeEachItem > 0 {
                let until = Date().addingTimeInterval(pauseBeforeEachItem)
                while Date() < until, !cancel.isCancelled { Thread.sleep(forTimeInterval: 0.02) }
            }
            pause.wait(cancel: cancel)
            if cancel.isCancelled { break }
            if let want = destinationVolume, volumeID(destinationFolder) != want {
                stoppedReason = "The destination disk changed: Filee stopped rather than copy onto another disk"
                errors.append(stoppedReason!)
                cancel.cancel()
                break
            }
            let name = (source as NSString).lastPathComponent
            var target = (destinationFolder as NSString).appendingPathComponent(name)
            var replacing = false
            progress.currentName = name
            publish(progress)

            if FileManager.default.fileExists(atPath: target) || (try? FileManager.default.destinationOfSymbolicLink(atPath: target)) != nil {
                if target == source, mode == .copy {
                    // Copy into its own folder: always a duplicate.
                    target = (destinationFolder as NSString).appendingPathComponent(FileOps.uniqueName(name, in: destinationFolder))
                } else if target == source {
                    progress.itemsDone += 1
                    record?.skip(item: index)
                    settled.insert(index)
                    continue
                } else {
                    var choice = allChoice
                    if choice == nil {
                        let (c, all) = resolveConflict?(name) ?? (.keepBoth, false)
                        choice = c
                        if all { allChoice = c }
                    }
                    switch choice! {
                    case .stop:
                        cancel.cancel()
                        continue
                    case .skip:
                        progress.itemsDone += 1
                        record?.skip(item: index)
                        settled.insert(index)
                        continue
                    case .keepBoth:
                        target = (destinationFolder as NSString).appendingPathComponent(FileOps.uniqueName(name, in: destinationFolder))
                    case .replace:
                        // The old item stays until the new one is complete (see below).
                        replacing = true
                    }
                }
            }

            let base = bytesBefore
            progress.currentSource = source
            progress.currentTarget = target
            progress.currentFraction = 0
            let itemBytes = sizes[index]
            let report: (Int64) -> Void = { [pause = self.pause, cancel = self.cancel] done in
                // Called from copyfile's callback: waiting here pauses the copy mid-file.
                pause.wait(cancel: cancel)
                var p = progress
                p.bytesDone = base + done
                p.currentFraction = itemBytes > 0 ? min(1, Double(done) / Double(itemBytes)) : 0
                publish(p)
            }
            // SPEC 5.9: the copy is checked before anything is removed (the original of a move, the item a Replace
            // replaces). A mismatch removes the copy and leaves both as they were.
            let crossVolumeMove = mode == .move && !FileOps.sameVolume(source, destinationFolder)
            let checks = verify.verifies(copy: mode == .copy, crossVolumeMove: crossVolumeMove, replacing: replacing)
            let check: (String, String) throws -> Void = { [self] original, copy in
                var p = progress
                p.title = "Verifying"
                p.bytesDone = base + itemBytes
                p.currentFraction = 0
                publish(p)
                willVerify?(copy)
                do {
                    try CopyVerifier.verify(original, copy: copy, algorithm: verifyAlgorithm, cancelled: { [cancel] in cancel.isCancelled }) { done in
                        var q = p
                        q.currentFraction = itemBytes > 0 ? min(1, Double(done) / Double(itemBytes)) : 1
                        publish(q)
                    }
                } catch VerifyError.cancelled {
                    try? FileManager.default.removeItem(atPath: copy)
                    throw OperationError.cancelled
                } catch {
                    try? FileManager.default.removeItem(atPath: copy)
                    throw OperationError.notVerified(name, error.localizedDescription)
                }
                verified += 1
            }
            do {
                // A Replace copies or moves to a hidden name next to the target first, so a failure or a
                // cancel leaves the old item untouched. Only then does the old item go to the Trash.
                let landing = replacing ? Self.stagingPath(for: name, in: destinationFolder) : target
                record?.begin(item: index, target: target, landing: landing)
                let sourceGoes: () -> Void = { record?.phase(.removingSource) }
                if mode == .copy {
                    try FileOps.copyItem(source, to: landing, cancel: cancel, progress: report)
                    if checks { try check(source, landing) }
                } else if replacing {
                    do {
                        try FileOps.moveItem(source, to: landing, cancel: cancel, progress: report, verify: checks ? check : nil,
                                            willRemoveSource: { record?.phase(.replacing) })
                    } catch OperationError.sourceKept(let n, let reason) {
                        // The copy is complete (a failed copy removes its own partial target), only the
                        // original stayed. Finish the Replace with the copy and report the original.
                        record?.phase(.replacing)
                        try finishReplace(staged: landing, target: target, source: source, stagedIsCopy: true).map { replaced.append($0) }
                        record?.finishItem()
                        copiedNotMoved.append(target)
                        results.append(target)
                        settled.insert(index)
                        errors.append(OperationError.sourceKept(n, reason).localizedDescription)
                        bytesBefore += sizes[index]
                        progress.bytesDone = bytesBefore
                        progress.itemsDone += 1
                        publish(progress)
                        continue
                    }
                } else {
                    try FileOps.moveItem(source, to: landing, cancel: cancel, progress: report, verify: checks ? check : nil,
                                        willRemoveSource: sourceGoes)
                }
                if replacing {
                    // From here the new item is whole: a crash leaves it at the landing, and recovery finishes the Replace.
                    record?.phase(.replacing)
                    if let pair = try finishReplace(staged: landing, target: target, source: source) {
                        replaced.append(pair)
                    }
                }
                if mode == .copy { created.append(target) } else { moved.append(.init(source, target)) }
                results.append(target)
                settled.insert(index)
                record?.finishItem()
            } catch OperationError.cancelled {
                break
            } catch {
                errors.append(error.localizedDescription)
                record?.finishItem(failed: true)
            }
            bytesBefore += sizes[index]
            progress.bytesDone = bytesBefore
            progress.itemsDone += 1
            progress.currentFraction = 1
            publish(progress)
        }
        let main: UndoRecord? = mode == .copy ? (created.isEmpty ? nil : .created(created))
                                              : (moved.isEmpty ? nil : .moved(moved))
        // Undo reverts a group last first: the new items go away, then the replaced ones come back from the Trash.
        var records: [UndoRecord] = []
        if !replaced.isEmpty { records.append(.trashed(replaced)) }
        if !copiedNotMoved.isEmpty { records.append(.created(copiedNotMoved)) }
        if let main { records.append(main) }
        if records.isEmpty { return nil }
        return records.count == 1 ? records[0] : .group(records)
    }

    /// A hidden, unused name in `folder` for an item on its way to replace `name` (kept for the call sites' clarity).
    static func stagingPath(for name: String, in folder: String) -> String {
        let short = String(UUID().uuidString.prefix(8))
        // A fixed, short name: the original may already be at the volume's name length limit.
        return (folder as NSString).appendingPathComponent(".filee-replace-\(short)")
    }

    /// Puts the staged item in place of `target`: the old item to the Trash, then the staged one renamed.
    /// On failure the old item is back where it was and the staged item is removed (a move goes back to `source`).
    private func finishReplace(staged: String, target: String, source: String, stagedIsCopy: Bool = false) throws -> UndoRecord.Pair? {
        let isMove = mode == .move && !stagedIsCopy
        let undoStage = {
            if isMove { try? FileOps.moveItem(staged, to: source) } else { try? FileManager.default.removeItem(atPath: staged) }
        }
        let inTrash: String
        do {
            inTrash = try FileOps.trash(target)
        } catch {
            undoStage()
            throw error
        }
        do {
            try FileManager.default.moveItem(atPath: staged, toPath: target)
        } catch {
            if !inTrash.isEmpty { try? FileManager.default.moveItem(atPath: inTrash, toPath: target) }
            undoStage()
            throw OperationError.failed((target as NSString).lastPathComponent, error.localizedDescription)
        }
        return inTrash.isEmpty ? nil : UndoRecord.Pair(target, inTrash)
    }
}
