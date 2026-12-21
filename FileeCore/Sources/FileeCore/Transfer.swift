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

        var allChoice: ConflictChoice?
        var moved: [UndoRecord.Pair] = []
        var created: [String] = []
        /// Items that a Replace moved to the Trash: (original path, path in the Trash).
        var replaced: [UndoRecord.Pair] = []
        /// Moves across volumes that copied but couldn't remove their source: copies, as far as undo is concerned.
        var copiedNotMoved: [String] = []
        var bytesBefore: Int64 = 0

        for (index, source) in sources.enumerated() {
            if cancel.isCancelled { break }
            let name = (source as NSString).lastPathComponent
            var target = (destinationFolder as NSString).appendingPathComponent(name)
            var replacing = false
            progress.currentName = name
            onProgress?(progress)

            if FileManager.default.fileExists(atPath: target) || (try? FileManager.default.destinationOfSymbolicLink(atPath: target)) != nil {
                if target == source, mode == .copy {
                    // Copy into its own folder: always a duplicate.
                    target = (destinationFolder as NSString).appendingPathComponent(FileOps.uniqueName(name, in: destinationFolder))
                } else if target == source {
                    progress.itemsDone += 1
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
            let report: (Int64) -> Void = { [weak self] done in
                var p = progress
                p.bytesDone = base + done
                p.currentFraction = itemBytes > 0 ? min(1, Double(done) / Double(itemBytes)) : 0
                self?.onProgress?(p)
            }
            do {
                // A Replace copies or moves to a hidden name next to the target first, so a failure or a
                // cancel leaves the old item untouched. Only then does the old item go to the Trash.
                let landing = replacing ? Self.stagingPath(for: name, in: destinationFolder) : target
                if mode == .copy {
                    try FileOps.copyItem(source, to: landing, cancel: cancel, progress: report)
                } else if replacing {
                    do {
                        try FileOps.moveItem(source, to: landing, cancel: cancel, progress: report)
                    } catch OperationError.sourceKept(let n, let reason) {
                        // The copy is complete (a failed copy removes its own partial target), only the
                        // original stayed. Finish the Replace with the copy and report the original.
                        try finishReplace(staged: landing, target: target, source: source, stagedIsCopy: true).map { replaced.append($0) }
                        copiedNotMoved.append(target)
                        results.append(target)
                        errors.append(OperationError.sourceKept(n, reason).localizedDescription)
                        bytesBefore += sizes[index]
                        progress.bytesDone = bytesBefore
                        progress.itemsDone += 1
                        onProgress?(progress)
                        continue
                    }
                } else {
                    try FileOps.moveItem(source, to: landing, cancel: cancel, progress: report)
                }
                if replacing {
                    if let pair = try finishReplace(staged: landing, target: target, source: source) {
                        replaced.append(pair)
                    }
                }
                if mode == .copy { created.append(target) } else { moved.append(.init(source, target)) }
                results.append(target)
            } catch OperationError.cancelled {
                break
            } catch {
                errors.append(error.localizedDescription)
            }
            bytesBefore += sizes[index]
            progress.bytesDone = bytesBefore
            progress.itemsDone += 1
            progress.currentFraction = 1
            onProgress?(progress)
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
