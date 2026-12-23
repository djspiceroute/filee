import AppKit
import FileeCore

/// Undo, Redo, New Folder with Selection and New from a template, when they have to copy files between 2 disks: each
/// runs as a job of the transfer queue (SPEC 5.1 and 5.7), never on the main thread. On 1 disk they are renames, done at once.
extension OperationCenter {
    enum StepWay {
        case undo, redo
        var verb: String { self == .undo ? "Undo" : "Redo" }
    }

    // MARK: Undo and Redo

    /// Undoes the last step. `then`: the paths to select, at once or when the copy back is done.
    func undo(then: @escaping ([String]) -> Void = { _ in }) { runStep(.undo, then) }
    func redo(then: @escaping ([String]) -> Void = { _ in }) { runStep(.redo, then) }

    private func runStep(_ way: StepWay, _ then: @escaping ([String]) -> Void) {
        waitForComment()
        // An older step can count on the one that is still being put back.
        if let busy = slowStep {
            window?.showMessage("\(busy) isn't done yet", detail: "Wait for it, or cancel it on its row above the status bar")
            return
        }
        guard let r = way == .undo ? undoStack.undo.last : undoStack.redo.last else {
            window?.showMessage("Nothing to \(way.verb.lowercased())")
            return
        }
        guard !refuseIfReadOnly(pathsOf(r)) else { return }
        guard r.crossesDisks, let first = r.movedNow.first else {
            _ = way == .undo ? undoStack.popUndo() : undoStack.popRedo()
            stepEnded(way, r, Result { try r.revert() }, since: undoStack.lastStep, then)
            return
        }
        let t = Transfer(mode: .copy, sources: r.movedNow, into: r.homeFolder ?? (first as NSString).deletingLastPathComponent)
        t.workTitle = "\(way.verb) \(r.title)"
        t.pauseBeforeEachItem = qaPauseBeforeItem
        var result: Result<UndoRecord, Error> = .failure(UndoIncomplete(done: nil, left: r, reason: "Cancelled before it started"))
        t.work = { t in
            let work = StepWork(t)
            result = Result { try r.revert(work) }
        }
        let panel = window?.transfers
        _ = way == .undo ? undoStack.popUndo() : undoStack.popRedo()
        let since = undoStack.lastStep
        slowStep = t.workTitle
        let queued = enqueue(t, panel: panel, completion: nil) { [weak self, weak panel, unowned t] stopped in
            guard let self else { return }
            self.slowStep = nil
            self.stepEnded(way, r, result, since: since, row: (t, panel, stopped), then)
        }
        if !queued {
            slowStep = nil
            stepEnded(way, r, result, since: since, then)
        }
    }

    /// The step's record goes on the other stack, what couldn't be done stays, and the row or a message says so.
    private func stepEnded(_ way: StepWay, _ r: UndoRecord, _ result: Result<UndoRecord, Error>, since: Int,
                           row: (t: Transfer, panel: TransferPanel?, stopped: String?)? = nil, _ then: ([String]) -> Void) {
        do {
            let back: UndoRecord, text: String, step: Int?
            switch way {
            case .undo:
                back = try undoStack.endUndo(of: r, result, since: since).redo
                text = "↩︎ Undid: \(r.title)"
                step = nil
            case .redo:
                let done = try undoStack.endRedo(of: r, result, since: since)
                back = done.undo
                text = "↪︎ Redid: \(back.title)"
                step = done.step
            }
            if let row {
                row.panel?.finish(row.t, .done, text: text, undo: step.map { ($0, Self.undoFromRow(row.panel)) })
            } else {
                window?.showMessage(text, undo: step)
            }
            touched(foldersOf(r) + foldersOf(back))
            detailsChanged()
            if Self.changesMode(r) { InfoPanel.shared.refreshMode() }
            then(back.resultPaths)
        } catch {
            if let row {
                if row.t.cancel.isCancelled, row.stopped == nil {
                    row.panel?.finish(row.t, .cancelled, text: "\(way.verb) cancelled: what was left stays where it was")
                } else {
                    row.panel?.finish(row.t, .failed, text: "\(way.verb) failed", reason: (row.stopped ?? error.localizedDescription).singleLine,
                                      tip: error.localizedDescription, sticky: true)
                }
            } else {
                window?.showMessage("❌ \(way.verb) failed: \(error.localizedDescription)", error: true)
            }
            // A part of it may be done.
            touched(foldersOf(r))
            detailsChanged()
        }
    }

    /// A finished row's Undo button, in the row's own window.
    static func undoFromRow(_ panel: TransferPanel?) -> () -> Void {
        { [weak panel] in
            (AppDelegate.shared.windows.first { $0.transfers === panel } ?? AppDelegate.shared.activeWindow)?.perform("undo")
        }
    }

    // MARK: New items from another disk

    /// A new folder with these items moved into it. `then`: its path, and whether it took so long that the person has
    /// moved on (the folder is then selected, not renamed).
    func newFolder(in folder: String, moving items: [String], then: @escaping (_ path: String, _ late: Bool) -> Void) {
        guard !refuseIfReadOnly([folder] + items) else { return }
        makeNewItem("New Folder With Items", from: items, in: folder, lane: true, { work in
            let made = try FileOps.newFolder(in: folder, name: "New Folder With Items", moving: items, work: work)
            return NewItem(path: made.path, record: .group([.created([made.path]), .moved(made.moved)]),
                           problem: made.errors.first.map { "⚠️ \(Format.items(items.count - made.moved.count)) not moved: \($0)" },
                           touched: [folder] + made.moved.map { ($0.from as NSString).deletingLastPathComponent })
        }, then: then)
    }

    /// 1 of the person's own templates (~/.filee/templates), copied under its own name.
    func newFromOwnTemplate(_ path: String, in folder: String, then: @escaping (_ path: String, _ late: Bool) -> Void) {
        guard !refuseIfReadOnly([folder]) else { return }
        // A link in the templates folder stands for what it points to.
        let source = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        // Beside a copy, not after it: a new document is wanted now.
        makeNewItem("New “\((path as NSString).lastPathComponent)”", from: [source], in: folder, lane: false, { work in
            let made = try FileOps.newFromTemplate(path, in: folder, work: work)
            return NewItem(path: made, record: .created([made]), problem: nil, touched: [folder])
        }, then: then)
    }

    private struct NewItem {
        var path: String
        /// 1 undo step for all of it.
        var record: UndoRecord
        var problem: String?
        var touched: [String]
    }

    private func makeNewItem(_ title: String, from sources: [String], in folder: String, lane: Bool,
                             _ make: @escaping (StepWork?) throws -> NewItem, then: @escaping (String, Bool) -> Void) {
        func made(_ item: NewItem, late: Bool, row: (Transfer, TransferPanel?)?) {
            let step = undoStack.push(item.record)
            if let row {
                row.1?.finish(row.0, item.problem == nil ? .done : .failed,
                              text: item.problem ?? "✅ Made “\((item.path as NSString).lastPathComponent.singleLine)”",
                              undo: (step, Self.undoFromRow(row.1)))
            } else if let problem = item.problem {
                window?.showMessage(problem, undo: step)
            }
            ArrivalGlow.ignore(item.path)
            touched(item.touched)
            then(item.path, late)
        }
        guard sources.contains(where: { !FileOps.sameVolume($0, folder) }) else {
            do { made(try make(nil), late: false, row: nil) } catch {
                window?.showMessage("❌ \(error.localizedDescription)", error: true)
            }
            return
        }
        let t = Transfer(mode: .copy, sources: sources, into: folder)
        t.workTitle = title
        t.pauseBeforeEachItem = qaPauseBeforeItem
        var result: Result<NewItem, Error> = .failure(OperationError.cancelled)
        t.work = { t in result = Result { try make(StepWork(t)) } }
        let panel = window?.transfers
        let started = ProcessInfo.processInfo.systemUptime
        enqueue(t, panel: panel, needsLane: lane, completion: nil) { [weak panel, unowned t] stopped in
            switch result {
            case .success(let item):
                made(item, late: ProcessInfo.processInfo.systemUptime - started > 1, row: (t, panel))
            case .failure(let error):
                if t.cancel.isCancelled, stopped == nil {
                    panel?.finish(t, .cancelled, text: "Cancelled: \(title)")
                } else {
                    panel?.finish(t, .failed, text: "\(title) failed", reason: (stopped ?? error.localizedDescription).singleLine,
                                  tip: error.localizedDescription, sticky: true)
                }
            }
        }
    }
}

private extension UndoRecord {
    /// The folder the inverse puts its items back in: where a queued undo is going.
    var homeFolder: String? {
        switch self {
        case .moved(let pairs), .trashed(let pairs): return pairs.first.map { ($0.from as NSString).deletingLastPathComponent }
        case .group(let records): return records.lazy.compactMap(\.homeFolder).first
        default: return nil
        }
    }
}
