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
    /// An item's Finder tags or comment changed (the preview's details): its path, before and after.
    case tags(String, from: [String], to: [String])
    case comment(String, from: String, to: String)
    /// These items were hidden (true) or shown (false) by their invisible flag.
    case hidden([String], Bool)
    /// Files of this content type open with another app: the apps' paths, before and after.
    case defaultApp(String, from: String, to: String)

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
        case .tags: return "Change Tags"
        case .comment: return "Change Comment"
        case .hidden(let p, let hidden): return (hidden ? "Hide " : "Show ") + (p.count == 1 ? "Item" : Count.of(p.count, "Item", "Items"))
        case .defaultApp: return "Change Default App"
        }
    }

    /// Runs the inverse. Returns the record that redoes it. Throws `UndoIncomplete` when a part of it can't be done.
    /// `work`: progress and Cancel, for an inverse that copies between 2 disks (`crossesDisks`).
    public func revert(_ work: StepWork? = nil) throws -> UndoRecord {
        switch self {
        case .moved(let pairs): return try Self.moveBack(pairs, work)
        case .created(let paths):
            var done: [Pair] = []
            var left: [String] = []
            var failed: [Error] = []
            for p in paths {
                do {
                    let t = try FileOps.trash(p)
                    done.append(Pair(p, t))
                } catch {
                    failed.append(error)
                    // A volume without a Trash never takes it, and an item already gone has nothing to undo.
                    if case OperationError.noTrash = error { continue }
                    if !FileOps.isGone(p) { left.append(p) }
                }
            }
            if let first = failed.first {
                throw UndoIncomplete(done: done.isEmpty ? nil : .trashed(done), left: left.isEmpty ? nil : .created(left),
                                     reason: Self.reason(first, failed.count, of: paths.count, "not moved to the Trash, the others were"))
            }
            return .trashed(done)
        case .trashed(let pairs):
            var done: [String] = []
            var left: [Pair] = []
            var failed: [Error] = []
            // 1 item that can't come back (its name is taken, the Trash was emptied) doesn't leave the others there.
            for p in pairs {
                do {
                    guard !p.to.isEmpty else { throw OperationError.failed((p.from as NSString).lastPathComponent, "Filee doesn't know where it is in the Trash") }
                    if let work { try work.move(p.to, to: p.from) } else { try FileOps.moveItem(p.to, to: p.from) }
                    done.append(p.from)
                } catch {
                    failed.append(error)
                    if !p.to.isEmpty, !FileOps.isGone(p.to) { left.append(p) }
                }
            }
            if let first = failed.first {
                throw UndoIncomplete(done: done.isEmpty ? nil : .created(done), left: left.isEmpty ? nil : .trashed(left),
                                     reason: Self.reason(first, failed.count, of: pairs.count, "not put back, the others were"))
            }
            return .created(done)
        case .group(let records):
            var redo: [UndoRecord] = []
            for (i, r) in records.enumerated().reversed() {
                do {
                    redo.append(try r.revert(work))
                } catch {
                    // The records before this one count on it (a new folder goes only once its items are out): they wait.
                    let part = error as? UndoIncomplete ?? UndoIncomplete(done: nil, left: r, reason: error.localizedDescription)
                    if let d = part.done { redo.append(d) }
                    let left = Array(records[..<i]) + (part.left.map { [$0] } ?? [])
                    throw UndoIncomplete(done: redo.isEmpty ? nil : .group(redo), left: left.isEmpty ? nil : .group(left), reason: part.reason)
                }
            }
            return .group(redo)
        case .mode(let path, let from, let to):
            try orKeep(path) { try FileOps.setMode(path, FileMode(from)) }
            return .mode(path, from: to, to: from)
        case .tags(let path, let from, let to):
            try orKeep(path) { try FileTags.set(path, from) }
            return .tags(path, from: to, to: from)
        case .comment(let path, let from, let to):
            try orKeep(path) { if let later = FinderComment.setLater { later(path, from) } else { try FinderComment.set(path, from) } }
            return .comment(path, from: to, to: from)
        case .hidden(let paths, let hidden):
            var left: [String] = [], done: [String] = []
            var failed: [Error] = []
            for p in paths {
                do {
                    try FileOps.setHidden(p, !hidden)
                    done.append(p)
                } catch {
                    failed.append(error)
                    if !FileOps.isGone(p) { left.append(p) }
                }
            }
            if let first = failed.first {
                throw UndoIncomplete(done: done.isEmpty ? nil : .hidden(done, !hidden), left: left.isEmpty ? nil : .hidden(left, hidden),
                                     reason: Self.reason(first, failed.count, of: paths.count, "not changed back, the others were"))
            }
            return .hidden(paths, !hidden)
        case .defaultApp(let type, let from, let to):
            // The app answers later: `UndoStack.settled` puts the step back when macOS refuses it.
            DefaultApp.set?(type, from)
            return .defaultApp(type, from: to, to: from)
        }
    }

    /// Moves every item back, last first. 1 that can't go back (its old name is taken) doesn't hold up the others.
    private static func moveBack(_ pairs: [Pair], _ work: StepWork?) throws -> UndoRecord {
        // Names passed on in 1 batch rename ("1" to "2", "2" to "3", or a swap): an old name can still be held by
        // another item of the step. Those holders step aside first, under a hidden name.
        // Compared as the disk does: "a" and "B" that became "b" and "A" hold each other's names too.
        let olds = pairs.map { FileOps.comparable($0.from) }, news = pairs.map { FileOps.comparable($0.to) }
        let wanted = Dictionary(zip(olds, pairs.indices), uniquingKeysWith: { first, _ in first })
        let token = UUID().uuidString.prefix(8)
        var aside: [Int: String] = [:]
        for (i, p) in pairs.enumerated() where (wanted[news[i]] ?? i) != i {
            let t = ((p.to as NSString).deletingLastPathComponent as NSString).appendingPathComponent(".filee-undo-\(token)-\(i)")
            if (try? FileOps.moveItem(p.to, to: t)) != nil { aside[i] = t }
        }
        var done: [Int] = [], left: Set<Int> = []
        var firstError: Error?
        for (i, p) in pairs.enumerated().reversed() {
            // A merged move took its emptied folder away: undo puts the folder back first.
            let parent = (p.from as NSString).deletingLastPathComponent
            if !FileManager.default.fileExists(atPath: parent) {
                try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
            }
            do {
                if let work { try work.move(aside[i] ?? p.to, to: p.from, original: p.to) } else { try FileOps.moveItem(aside[i] ?? p.to, to: p.from) }
                aside[i] = nil
                done.append(i)
            } catch {
                firstError = firstError ?? error
                left.insert(i)
            }
        }
        var kept = pairs
        // What couldn't go back keeps the name it had. When an item that did go back took that name, it waits too: it
        // returns to its new name first. So a later Undo and Redo still know every name of the rename.
        func keepsItsName(_ i: Int, at now: String) {
            let name = kept[i].to
            if let k = done.firstIndex(where: { olds[$0] == FileOps.comparable(name) }) {
                let holder = done.remove(at: k)
                left.insert(holder)
                keepsItsName(holder, at: name)
            }
            if (try? FileOps.moveItem(now, to: name)) != nil { return }
            // Something else took the name meanwhile: a free one next to it, never a hidden item.
            let folder = (name as NSString).deletingLastPathComponent
            let free = (folder as NSString).appendingPathComponent(FileOps.uniqueName((name as NSString).lastPathComponent, in: folder))
            kept[i].to = (try? FileOps.moveItem(now, to: free)) != nil ? free : now
        }
        for (i, hidden) in aside.sorted(by: { $0.key < $1.key }) { keepsItsName(i, at: hidden) }
        let back = done.map { Pair(kept[$0].to, kept[$0].from) }
        guard let first = firstError else { return .moved(back) }
        // An item that's gone can't be moved back later either.
        let again = left.sorted().map { kept[$0] }.filter { !FileOps.isGone($0.to) }
        throw UndoIncomplete(done: back.isEmpty ? nil : .moved(back), left: again.isEmpty ? nil : .moved(again),
                             reason: reason(first, left.count, of: pairs.count, "not put back, the others were"))
    }

    /// A change to 1 item: when it fails, the whole step is left (none when the item is gone).
    private func orKeep(_ path: String, _ change: () throws -> Void) throws {
        do { try change() } catch {
            throw UndoIncomplete(done: nil, left: FileOps.isGone(path) ? nil : self, reason: error.localizedDescription)
        }
    }

    private static func reason(_ first: Error, _ failed: Int, of count: Int, _ what: String) -> String {
        if count == 1 { return first.localizedDescription }
        if failed == count { return "\(Count.of(count, "item", "items")): \(first.localizedDescription)" }
        return "\(failed) of \(count) items: \(what). \(first.localizedDescription)"
    }

    /// The paths to select after the record ran (or after its inverse ran, for the redo record).
    public var resultPaths: [String] {
        switch self {
        case .moved(let p): return p.map(\.to)
        case .created(let p): return p
        case .trashed: return []
        case .group(let r): return r.last?.resultPaths ?? []
        case .mode(let p, _, _), .tags(let p, _, _), .comment(let p, _, _): return [p]
        case .hidden(let p, _): return p
        case .defaultApp: return []
        }
    }

    /// Paths made by a copy or moved into place (never trashed items): what glows as a new arrival.
    public var arrivals: [String] {
        switch self {
        case .created(let p): return p
        case .moved(let p): return p.map(\.to)
        case .group(let r): return r.flatMap(\.arrivals)
        default: return []
        }
    }
}

/// An undo or redo that couldn't do all of its step: what it did, what is left to try again (nil: nothing can be).
public struct UndoIncomplete: Error, LocalizedError {
    /// Undoes the part that was done.
    public var done: UndoRecord?
    public var left: UndoRecord?
    public var reason: String

    public init(done: UndoRecord?, left: UndoRecord?, reason: String) {
        self.done = done
        self.left = left
        self.reason = reason
    }
    public var errorDescription: String? { reason }
}

/// The session's undo and redo stacks, 50 steps.
public final class UndoStack: @unchecked Sendable {
    public private(set) var undo: [UndoRecord] = []
    public private(set) var redo: [UndoRecord] = []
    public let limit = 50
    /// Each undo step's number, in step with `undo`: a message keeps the number of the step it reports, so its Undo
    /// button never reverts another one. Numbers are never used twice.
    private var steps: [Int] = []
    public private(set) var lastStep = 0
    /// After every change to the undo steps: buttons whose step is no longer the next to undo go.
    public var onChange: (() -> Void)?
    public init() {}

    /// An Undo or Redo whose change is still on its way when it returns: Finder saves a comment, macOS changes a default app.
    private struct Late {
        var record: UndoRecord
        var made: UndoRecord
        /// The undo step's number: the one undone, or the one a Redo made.
        var step: Int
        var isRedo: Bool
        /// Undone or redone again before it was settled: the next one's outcome counts, not this one's.
        var isPast = false
    }
    private var late: [Late] = []
    /// The number of the step `popUndo` took last: `endUndo` ends that one.
    private var taken = 0

    private func remember(_ l: Late) {
        if let i = late.lastIndex(where: { $0.isRedo != l.isRedo && $0.made == l.record }) { late[i].isPast = true }
        switch l.record {
        case .comment, .defaultApp: late.append(l)
        default: break
        }
    }

    /// Such a change is done, or it failed: then its step is back where it was, to try again (bug 50). `matches` finds the
    /// record that was undone or redone; `gone`: its file isn't there anymore, so there's nothing to try.
    public func settled(failed: Bool, gone: Bool = false, _ matches: (UndoRecord) -> Bool) {
        guard let i = late.firstIndex(where: { matches($0.record) }) else { return }
        let l = late.remove(at: i)
        guard failed, !l.isPast else { return }
        if l.isRedo {
            guard let u = steps.lastIndex(of: l.step) else { return }
            let isLast = u == steps.count - 1
            undo.remove(at: u)
            steps.remove(at: u)
            // Newer work since then has emptied Redo, as always.
            if isLast, !gone { redo.append(l.record) }
        } else {
            if let r = redo.lastIndex(of: l.made) { redo.remove(at: r) }
            if !gone {
                // Below any newer step.
                let at = steps.firstIndex { $0 > l.step } ?? steps.count
                undo.insert(l.record, at: at)
                steps.insert(l.step, at: at)
            }
        }
        onChange?()
    }

    /// Adds a step and returns its number.
    @discardableResult
    public func push(_ r: UndoRecord) -> Int {
        redo.removeAll()
        return add(r)
    }

    /// Whether Undo would revert this step now (it's the latest one, not undone yet).
    public func isNext(_ step: Int) -> Bool { steps.last == step }

    private func add(_ r: UndoRecord) -> Int {
        lastStep += 1
        undo.append(r)
        steps.append(lastStep)
        if undo.count > limit {
            undo.removeFirst()
            steps.removeFirst()
        }
        onChange?()
        return lastStep
    }

    public func popUndo() -> UndoRecord? {
        guard let r = undo.popLast() else { return nil }
        taken = steps.removeLast()
        onChange?()
        return r
    }

    /// Undoes the next step and keeps it for Redo. What fails stays the next step, so another Undo tries it again and
    /// never reaches an older one instead. Nil: nothing to undo.
    public func runUndo() throws -> (undone: UndoRecord, redo: UndoRecord)? {
        guard let r = popUndo() else { return nil }
        return try endUndo(of: r, Result { try r.revert() })
    }

    /// The end of an undo whose step was taken with `popUndo` and reverted elsewhere (a copy back between 2 disks).
    /// `since`: `lastStep` when it was taken. Steps added meanwhile end Redo, as any new step does.
    public func endUndo(of r: UndoRecord, _ result: Result<UndoRecord, Error>, since: Int? = nil) throws -> (undone: UndoRecord, redo: UndoRecord) {
        let keepsRedo = since == nil || since == lastStep
        do {
            let back = try result.get()
            if keepsRedo { pushRedo(back) }
            remember(Late(record: r, made: back, step: taken, isRedo: false))
            return (r, back)
        } catch {
            let part = error as? UndoIncomplete ?? UndoIncomplete(done: nil, left: r, reason: error.localizedDescription)
            if let done = part.done, keepsRedo { pushRedo(done) }
            if let left = part.left { pushUndoKeepingRedo(left) }
            throw part
        }
    }

    /// The same for Redo. `step`: the number of the undo step it made.
    public func runRedo() throws -> (redone: UndoRecord, undo: UndoRecord, step: Int)? {
        guard let r = popRedo() else { return nil }
        return try endRedo(of: r, Result { try r.revert() })
    }

    /// The end of a redo reverted elsewhere: `endUndo`'s other half.
    public func endRedo(of r: UndoRecord, _ result: Result<UndoRecord, Error>, since: Int? = nil) throws -> (redone: UndoRecord, undo: UndoRecord, step: Int) {
        let keepsRedo = since == nil || since == lastStep
        do {
            let back = try result.get()
            let step = pushUndoKeepingRedo(back)
            remember(Late(record: r, made: back, step: step, isRedo: true))
            return (r, back, step)
        } catch {
            let part = error as? UndoIncomplete ?? UndoIncomplete(done: nil, left: r, reason: error.localizedDescription)
            if let done = part.done { pushUndoKeepingRedo(done) }
            if let left = part.left, keepsRedo { pushRedo(left) }
            throw part
        }
    }

    public func popRedo() -> UndoRecord? { redo.popLast() }
    public func pushRedo(_ r: UndoRecord) { redo.append(r) }
    /// Redo's step back: the other redo steps stay. Returns its number.
    @discardableResult
    public func pushUndoKeepingRedo(_ r: UndoRecord) -> Int { add(r) }
}

/// Copies or moves several items into 1 folder: totals, conflicts, progress, cancel, undo record.
public final class Transfer: @unchecked Sendable {
    public enum Mode: Sendable { case copy, move }

    public let mode: Mode
    public let sources: [String]
    public let destinationFolder: String
    public let cancel = CancelToken()
    /// Called on the transfer's thread. Return the choice for 1 conflicting name. `applyToAll` is the user's tick.
    /// It gets both items' details (the clash sheet, SPEC 5.8).
    public var resolveClash: ((Clash) -> (ConflictChoice, Bool))?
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
    /// Where a Replace sends the old item. Replaced by tests and QA.
    public var trash: (String) throws -> String = { try FileOps.trash($0) }
    /// Whether the volume holding a folder has a Trash (a network share often doesn't). Replaced by tests and QA.
    public var hasTrash: (String) -> Bool = FileOps.hasTrash
    /// How many items were checked and matched.
    public private(set) var verified = 0
    /// The destination volume's UUID, read when the transfer starts. `volumeID` is replaced by tests.
    public var volumeID: (String) -> String? = TransferJournal.volumeID

    public init(mode: Mode, sources: [String], into folder: String) {
        self.mode = mode
        self.sources = sources
        destinationFolder = folder
    }

    /// A queued job that isn't a copy or a move (Quick Actions' Make Video Smaller, SPEC 5.10): its title in the
    /// queue ("Make Video Smaller") and its work, run in place of the copy, on the transfer's thread. The work makes
    /// new files only: it reports through `report`, `made`, `skipped` and `failed`, and checks `cancel` and `pause`.
    public var workTitle: String?
    public var work: ((Transfer) -> Void)?
    /// The other folders the work writes into, when they're more than `destinationFolder`: an undo that puts items back
    /// on several disks. The queue and the eject question count their disks too.
    public var otherDestinations: [String] = []
    /// Every folder it writes into.
    public var destinations: [String] { [destinationFolder] + otherDestinations }
    /// What the work left alone, and why ("clip.mov is already 720p or smaller").
    public private(set) var skippedNotes: [String] = []

    public func report(_ p: OperationProgress) {
        keep(p)
        onProgress?(p)
    }

    public func made(_ path: String) { results.append(path) }
    public func skipped(_ note: String) { skippedNotes.append(note) }
    public func failed(_ error: String, source: String) {
        errors.append(error)
        unfinished.append(source)
    }

    /// Runs to the end, synchronously. Returns the undo record, or nil when nothing changed.
    public func run() -> UndoRecord? {
        if let work {
            work(self)
            return results.isEmpty ? nil : .created(results)
        }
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

        // "Apply to all", kept apart for files and for folders (a folder's Merge means nothing to a file). A merge
        // starts with the answers of the level around it; a tick inside a merge lasts until that merge ends.
        // `deletes`: the ticked sheet said that Replace deletes for good (no Trash there).
        struct Policy { var items: ConflictChoice?; var folders: ConflictChoice?; var deletes = false }
        var policies: [Policy] = [Policy()]
        /// Emptied folders a merged move took away, to the Trash (so Undo brings them back), in the order removed.
        var removedFolders: [UndoRecord.Pair] = []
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

        // The transfer's own clashes, counted up front for the sheet's "Do this for the other 4 clashes".
        var clashesLeft = sources.filter { s in
            let t = (destinationFolder as NSString).appendingPathComponent((s as NSString).lastPathComponent)
            return t != s && Self.exists(t)
        }.count

        // A stack of work: the transfer's own items, and the children of a folder being merged (SPEC 5.8), which
        // keep their parent's index. A merged folder's children go on top, then a marker that ends the merge.
        var work: [WorkItem] = sources.enumerated().reversed().map { WorkItem(index: $0.offset, source: $0.element, folder: destinationFolder) }
        var mergeFailed: Set<Int> = []

        // Asked once per folder: the answer comes from its volume.
        var trashThere: [String: Bool] = [:]

        items: while let item = work.popLast() {
            let index = item.index
            let source = item.source
            let folder = item.folder
            if let merged = item.endsMerge {
                if policies.count > 1 { policies.removeLast() }
                // Every item of a merged folder is done: a move takes the emptied folder away (only if empty, and
                // to the Trash so Undo can put it back; a volume without a Trash removes it).
                if mode == .move, !cancel.isCancelled, Self.isEmptyFolder(source) {
                    if let inTrash = try? FileOps.trash(source), !inTrash.isEmpty {
                        removedFolders.append(.init(source, inTrash))
                    } else {
                        _ = Darwin.rmdir(source)
                    }
                }
                if item.child {
                    record?.begin(item: index, target: "", landing: "")
                } else {
                    record?.finishItem(failed: mergeFailed.contains(index))
                    // A merge with a failed item inside stays unfinished: Retry merges it again.
                    if !mergeFailed.contains(index) { settled.insert(index) }
                    results.append(merged)
                    bytesBefore = item.base + sizes[index]
                    progress.bytesDone = bytesBefore
                    progress.itemsDone += 1
                    publish(progress)
                }
                continue
            }
            if !item.child, pauseBeforeEachItem > 0 {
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
            var target = (folder as NSString).appendingPathComponent(name)
            var replacing = false
            /// The old item is deleted for good, as the sheet said: its volume has no Trash.
            var deletesOld = false
            progress.currentName = name
            publish(progress)

            /// A top-level folder that couldn't be read for a merge: failed, counted, Resume tries it again.
            func finishedUnread() {
                record?.finishItem(failed: true)
                bytesBefore += sizes[index]
                progress.bytesDone = bytesBefore
                progress.itemsDone += 1
                publish(progress)
            }

            /// The item is done without a change: Skip, or a move onto itself.
            func skipped() {
                if item.child {
                    record?.begin(item: index, target: "", landing: "")
                } else {
                    progress.itemsDone += 1
                    record?.skip(item: index)
                    settled.insert(index)
                }
            }

            if Self.exists(target) {
                if target == source, mode == .copy {
                    // Copy into its own folder: always a duplicate.
                    target = (folder as NSString).appendingPathComponent(FileOps.uniqueName(name, in: folder))
                } else if target == source {
                    skipped()
                    continue
                } else {
                    var clash = Clash.read(source: source, target: target, remaining: item.child ? 0 : max(0, clashesLeft - 1),
                                           insideMerge: item.child)
                    if !item.child { clashesLeft -= 1 }
                    let inTrash = trashThere[folder] ?? hasTrash(folder)
                    trashThere[folder] = inTrash
                    clash.deletesTarget = !inTrash
                    let policy = policies[policies.count - 1]
                    var choice: ConflictChoice
                    if item.child, name == ".DS_Store" {
                        // Finder's view settings: the folder already there keeps its own, never a question.
                        choice = .skip
                    } else if let all = clash.bothFolders ? policy.folders : policy.items, inTrash || policy.deletes || !clash.replaces(all) {
                        choice = all
                    } else {
                        // The folders a ticked "Do this for the others" would answer too: the sheet says what happens to them.
                        clash.remainingFolders = work.filter { w in
                            guard w.endsMerge == nil, w.child == item.child, w.folder == folder else { return false }
                            let there = (folder as NSString).appendingPathComponent((w.source as NSString).lastPathComponent)
                            return there != w.source && Clash.Side.isRealFolder(there) && Clash.Side.isRealFolder(w.source)
                        }.count
                        let (c, all) = resolveClash?(clash) ?? (.keepBoth, false)
                        choice = c
                        if all {
                            policies[policies.count - 1].deletes = clash.deletesTarget
                            if clash.bothFolders {
                                policies[policies.count - 1].folders = c.forFolders
                                if c != .merge { policies[policies.count - 1].items = c.forItems }
                            } else {
                                policies[policies.count - 1].items = c.forItems
                                policies[policies.count - 1].folders = c.forFolders
                            }
                        }
                    }
                    choice = clash.bothFolders ? choice.forFolders : choice.forItems
                    if choice == .keepNewer { choice = clash.keepNewerResult }
                    switch choice {
                    case .stop:
                        // Out of the loop: going on would reach the end of the folder being merged and count it as done.
                        cancel.cancel()
                        break items
                    case .skip:
                        skipped()
                        continue
                    case .keepBoth:
                        target = (folder as NSString).appendingPathComponent(FileOps.uniqueName(name, in: folder))
                    case .replace:
                        // The old item stays until the new one is complete (see below).
                        replacing = true
                        deletesOld = clash.deletesTarget
                    case .merge:
                        if target.hasPrefix(source + "/") {
                            errors.append(OperationError.intoItself(name).localizedDescription)
                            if !item.child { mergeFailed.insert(index) }
                            skipped()
                            continue
                        }
                        let children: [String]
                        do {
                            children = try FileManager.default.contentsOfDirectory(atPath: source).sorted()
                        } catch {
                            // An unreadable folder is a failure, not an empty merge.
                            errors.append(OperationError.failed(name, error.localizedDescription).localizedDescription)
                            mergeFailed.insert(index)
                            if item.child { record?.begin(item: index, target: "", landing: "") } else { finishedUnread() }
                            continue
                        }
                        policies.append(policies[policies.count - 1])
                        work.append(WorkItem(index: index, source: source, folder: folder, child: item.child, endsMerge: target, base: bytesBefore))
                        for c in children.reversed() {
                            work.append(WorkItem(index: index, source: (source as NSString).appendingPathComponent(c), folder: target, child: true))
                        }
                        record?.begin(item: index, target: "", landing: "")
                        continue
                    case .keepNewer:
                        continue // Resolved above.
                    }
                }
            }

            let base = bytesBefore
            progress.currentSource = source
            progress.currentTarget = target
            progress.currentFraction = 0
            // A merged folder's items weren't sized one by one: their progress counts on from the folder's start.
            let itemBytes = item.child ? 0 : sizes[index]
            var lastDone: Int64 = 0
            let report: (Int64) -> Void = { [pause = self.pause, cancel = self.cancel] done in
                // Called from copyfile's callback: waiting here pauses the copy mid-file.
                pause.wait(cancel: cancel)
                lastDone = done
                var p = progress
                p.bytesDone = base + done
                p.currentFraction = itemBytes > 0 ? min(1, Double(done) / Double(itemBytes)) : 0
                publish(p)
            }
            // SPEC 5.9: the copy is checked before anything is removed (the original of a move, the item a Replace
            // replaces). A mismatch removes the copy and leaves both as they were.
            let crossVolumeMove = mode == .move && !FileOps.sameVolume(source, folder)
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
            /// The item is done (or failed): the journal moves on, the counts too. A merged folder's item only
            /// adds its bytes: the folder counts as 1 item when its merge ends.
            func finished(failed: Bool) {
                if item.child {
                    record?.begin(item: index, target: "", landing: "")
                    if failed { mergeFailed.insert(index) }
                    bytesBefore += lastDone
                } else {
                    record?.finishItem(failed: failed)
                    if !failed { settled.insert(index) }
                    bytesBefore += sizes[index]
                    progress.itemsDone += 1
                    progress.currentFraction = 1
                }
                progress.bytesDone = bytesBefore
                publish(progress)
            }
            /// A move to another disk whose copy is whole and in place, but whose original stayed: done, with the reason.
            func copiedOnly(_ error: Error) {
                // Undo takes the copy away only while the original is whole.
                if case OperationError.sourceKept = error { copiedNotMoved.append(target) }
                if !item.child { results.append(target) }
                errors.append(error.localizedDescription)
                finished(failed: false)
            }
            do {
                // A Replace copies or moves to a hidden name next to the target first, so a failure or a
                // cancel leaves the old item untouched. Only then does the old item go to the Trash.
                let landing = replacing ? Self.stagingPath(for: name, in: folder) : target
                // An item inside a merge names its own source, so recovery judges it (and not the merged folder)
                // and Resume goes back to the merged folder rather than past it.
                record?.begin(item: index, target: target, landing: landing, itemSource: item.child ? source : nil,
                              crossVolume: crossVolumeMove)
                let sourceGoes: () -> Void = { record?.phase(.removingSource) }
                if mode == .copy {
                    try FileOps.copyItem(source, to: landing, cancel: cancel, progress: report)
                    if checks { try check(source, landing) }
                } else if replacing, crossVolumeMove {
                    // To another disk: the original goes last, once the new item has the old one's place.
                    let before = try SourceSnapshot(source, cancel: cancel)
                    try FileOps.copyItem(source, to: landing, cancel: cancel, progress: report)
                    if checks { try check(source, landing) }
                    record?.phase(.replacing)
                    try finishReplace(staged: landing, target: target, source: source, stagedIsCopy: true, deletesOld: deletesOld).map { replaced.append($0) }
                    do {
                        try before.remove(copy: target, willRemove: sourceGoes)
                    } catch OperationError.cancelled {
                        // The new item has its place already, so it stays, and the original too.
                        copiedOnly(OperationError.sourceKept(name, "the move was cancelled"))
                        break
                    } catch {
                        copiedOnly(error)
                        continue
                    }
                    moved.append(.init(source, target))
                    if !item.child { results.append(target) }
                    finished(failed: false)
                    continue
                } else {
                    do {
                        try FileOps.moveItem(source, to: landing, cancel: cancel, progress: report, verify: checks ? check : nil,
                                            willRemoveSource: sourceGoes)
                    } catch let e as OperationError where e.copyIsWhole {
                        copiedOnly(e)
                        continue
                    }
                }
                if replacing {
                    // From here the new item is whole: a crash leaves it at the landing, and recovery finishes the Replace.
                    record?.phase(.replacing)
                    if let pair = try finishReplace(staged: landing, target: target, source: source, deletesOld: deletesOld) {
                        replaced.append(pair)
                    }
                }
                if mode == .copy { created.append(target) } else { moved.append(.init(source, target)) }
                if !item.child { results.append(target) }
                finished(failed: false)
            } catch OperationError.cancelled {
                break
            } catch {
                errors.append(error.localizedDescription)
                finished(failed: true)
            }
        }
        let main: UndoRecord? = mode == .copy ? (created.isEmpty ? nil : .created(created))
                                              : (moved.isEmpty ? nil : .moved(moved))
        // Undo reverts a group last first: the new items go away, then the replaced ones come back from the Trash.
        var records: [UndoRecord] = []
        if !replaced.isEmpty { records.append(.trashed(replaced)) }
        if !copiedNotMoved.isEmpty { records.append(.created(copiedNotMoved)) }
        if let main { records.append(main) }
        // Reverted first (a group undoes last first), the outer folder before the ones inside it.
        if !removedFolders.isEmpty { records.append(.trashed(removedFolders.reversed())) }
        if records.isEmpty { return nil }
        return records.count == 1 ? records[0] : .group(records)
    }

    /// 1 item of work: 1 of the transfer's own items, or an item inside a folder being merged (`child`).
    /// `endsMerge` marks the end of a merge: `source` is the merged folder, `endsMerge` the folder it went into.
    private struct WorkItem {
        var index: Int
        var source: String
        var folder: String
        var child = false
        var endsMerge: String?
        /// Bytes done when the merge started.
        var base: Int64 = 0
    }

    static func isEmptyFolder(_ path: String) -> Bool {
        ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? ["?"]).filter { $0 != ".DS_Store" }.isEmpty
    }

    /// Something is at `path`, a broken symbolic link included.
    static func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path) || (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
    }

    /// A hidden, unused name in `folder` for an item on its way to replace `name` (kept for the call sites' clarity).
    static func stagingPath(for name: String, in folder: String) -> String {
        let short = String(UUID().uuidString.prefix(8))
        // A fixed, short name: the original may already be at the volume's name length limit.
        return (folder as NSString).appendingPathComponent(".filee-replace-\(short)")
    }

    /// Puts the staged item in place of `target`: the old item to the Trash, then the staged one renamed.
    /// On failure the old item is back where it was and the staged item is removed (a move goes back to `source`).
    /// `deletesOld`: the sheet said that there is no Trash, so when the Trash really refuses the old item, it's deleted once
    /// the new one is in place.
    private func finishReplace(staged: String, target: String, source: String, stagedIsCopy: Bool = false,
                               deletesOld: Bool = false) throws -> UndoRecord.Pair? {
        let isMove = mode == .move && !stagedIsCopy
        let undoStage = {
            if isMove { try? FileOps.moveItem(staged, to: source) } else { try? FileManager.default.removeItem(atPath: staged) }
        }
        let inTrash: String
        do {
            inTrash = try trash(target)
        } catch OperationError.noTrash where deletesOld {
            do {
                try FileOps.replaceForGood(target, with: staged)
            } catch let kept as OperationError {
                if case .oldItemKept = kept { errors.append(kept.localizedDescription) } else { undoStage(); throw kept }
            } catch {
                undoStage()
                throw error
            }
            return nil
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
