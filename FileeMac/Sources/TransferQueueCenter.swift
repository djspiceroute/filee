import AppKit
import FileeCore

/// 1 copy or move in the queue (SPEC 5.7): its transfer, the disks it uses, and where its row is.
final class TransferJob {
    private static var lastID = 0
    /// QA: every job still in memory, to see that ended ones go.
    static let qaAlive = NSHashTable<TransferJob>.weakObjects()
    let id: Int
    let transfer: Transfer
    let disks: Set<String>
    /// The folders its items come from, each once.
    private(set) lazy var sourceFolders = Array(Set(transfer.sources.map { ($0 as NSString).deletingLastPathComponent }))
    /// Where it's going ("DJ_SSD", "Projects"), read once: the disk may be gone by the time the row needs its name.
    let place: String
    /// False for a move within 1 disk (renames), which never waits.
    let needsLane: Bool
    var state: QueueState = .waiting {
        didSet {
            let now = ProcessInfo.processInfo.systemUptime
            if state == .running { clock.start(now) } else { clock.stop(now) }
        }
    }
    private var clock = WorkClock()
    /// The seconds it has worked, for its speed: not the wait for its turn, not its pauses.
    var elapsed: TimeInterval { clock.elapsed(ProcessInfo.processInfo.systemUptime) }
    /// Its transfer has begun (a paused or resumed job has a thread waiting at the pause gate).
    var started = false
    /// Paused by Pause All, so Resume All resumes it and not the ones paused by hand.
    var pausedByAll = false
    weak var panel: TransferPanel?
    let completion: (([String]) -> Void)?
    /// A job that isn't a copy ends its own way (an undo, a new item: SlowSteps), with no History and no undo step of its
    /// own. Called on the main thread, once, with why it was stopped from outside and the panel its row is in now.
    let ended: ((String?, TransferPanel?) -> Void)?
    /// The names it makes in its folder, so what other apps put there meanwhile still glows (item 31).
    let names: TransferNames
    let added = Date()
    var startedAt: Date?

    init(_ t: Transfer, disks: Set<String>, needsLane: Bool, panel: TransferPanel?, completion: (([String]) -> Void)?,
         ended: ((String?, TransferPanel?) -> Void)? = nil) {
        Self.lastID += 1
        id = Self.lastID
        transfer = t
        self.disks = disks
        place = OperationCenter.placeName(t.destinationFolder)
        self.needsLane = needsLane
        self.panel = panel
        self.completion = completion
        self.ended = ended
        // A Quick Action names its files its own way.
        names = TransferNames(sources: t.sources, anyName: t.work != nil)
        if ProcessInfo.processInfo.environment["FILEE_QA"] != nil { Self.qaAlive.add(self) }
    }

    var slot: QueueSlot { QueueSlot(id: id, disks: disks, state: state, needsLane: needsLane) }

    /// The place a running row names. A Quick Action's job writes beside its originals: no place to name.
    var rowPlace: String? { transfer.workTitle == nil ? place : nil }

    /// "Copy 3 items to DJ_SSD", "Move “Raw” to Backup".
    var what: String {
        let t = transfer
        let items = t.sources.count == 1 ? "“\((t.sources[0] as NSString).lastPathComponent.singleLine)”" : Format.items(t.sources.count)
        if let title = t.workTitle { return "\(title): \(items)" }
        return "\(t.mode == .copy ? "Copy" : "Move") \(items) to \(place)"
    }
}

/// The transfer queue (SPEC 5.7): 1 copy or move per disk at a time, the others wait in order; Pause, Resume,
/// Move Up, Retry; a bounded History. The rules are FileeCore's TransferLanes; this is the app's side.
extension OperationCenter {
    // MARK: Adding and starting

    /// False when it was refused and never queued. `ended`: see TransferJob.
    @discardableResult
    func enqueue(_ t: Transfer, panel: TransferPanel?, needsLane lane: Bool = true, completion: (([String]) -> Void)?,
                 ended: ((String?, TransferPanel?) -> Void)? = nil) -> Bool {
        guard !refuseIfReadOnly(t.destinations + (t.work == nil ? [] : t.sources)) else { return false }
        let archiveSources = t.sources.filter { ArchiveCache.shared.isInsideResolved($0) }
        if t.mode == .move, !archiveSources.isEmpty {
            guard archiveSources.count == t.sources.count else {
                window?.showMessage("Archive items can only be copied. Copy this mixed selection instead.", error: true)
                return false
            }
            transfer(.copy, t.sources, into: t.destinationFolder, completion: completion)
            return true
        }
        if !archiveSources.isEmpty { t.journal = nil }
        let dest = disk(of: t.destinationFolder)
        var disks = Set(t.destinations.map { disk(of: $0) })
        for s in t.sources { disks.insert(disk(of: (s as NSString).deletingLastPathComponent)) }
        // A move within 1 disk is a rename: nothing to wait for.
        let needsLane = lane && !(t.mode == .move && disks == [dest])
        let job = TransferJob(t, disks: disks, needsLane: needsLane, panel: panel, completion: completion, ended: ended)
        jobs.append(job)
        if let panel { addRow(of: job, to: panel) }
        pumpQueue()
        LiveState.publish()
        return true
    }

    /// A transfer's row in a window's panel, with its ✕ and its right-click menu.
    private func addRow(of job: TransferJob, to panel: TransferPanel) {
        let t = job.transfer
        let start = OperationProgress(title: t.workTitle ?? (t.mode == .copy ? "Copying" : "Moving"), currentName: "", itemsDone: 0,
                                      itemsTotal: t.sources.count, bytesDone: 0, bytesTotal: 0)
        panel.update(t, t.lastProgress ?? start, place: job.rowPlace, elapsed: job.elapsed) { [weak self, id = job.id] in self?.cancelJob(id) }
        panel.setMenu(t) { [weak self, weak job] in job.flatMap { self?.menu(for: $0) } }
    }

    /// Shows a transfer's row in this window's panel: its own window was closed (the menu bar's Show in Filee).
    func showRow(of job: TransferJob, in panel: TransferPanel) {
        guard job.panel !== panel, jobs.contains(where: { $0 === job }) else { return }
        job.panel = panel
        addRow(of: job, to: panel)
        refreshQueueRows()
    }

    /// The disk a folder is on: its volume's root ("/" for the startup disk). QA's `qaDisks` stands in for others.
    func disk(of folder: String) -> String {
        if let hit = qaDisks.keys.filter({ folder == $0 || folder.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) {
            return qaDisks[hit]!
        }
        // Folders under /Volumes: the volume by its path, without a stat that could hang on a share.
        let parts = folder.split(separator: "/", omittingEmptySubsequences: true)
        if parts.count >= 2, parts[0] == "Volumes" { return "/Volumes/" + parts[1] }
        return (try? URL(fileURLWithPath: folder).resourceValues(forKeys: [.volumeURLKey]))?.volume?.path ?? "/"
    }

    /// The started jobs writing into `folder` or a folder above it. `inside` is then the item of the job's own folder
    /// that holds `folder`, nil when it is that folder.
    func writers(into folder: String) -> [(names: TransferNames, inside: String?)] {
        guard !jobs.isEmpty else { return [] }
        let target = canonicalFolder(folder)
        return jobs.compactMap { job -> (names: TransferNames, inside: String?)? in
            guard job.started else { return nil }
            let dests = job.transfer.destinations.map { canonicalFolder($0) }
            if dests.contains(target) { return (job.names, nil) }
            for dest in dests {
                let above = dest == "/" ? "/" : dest + "/"
                guard target.hasPrefix(above) else { continue }
                return (job.names, target.dropFirst(above.count).split(separator: "/").first.map(String.init))
            }
            return nil
        }
    }

    /// Starts or resumes what may run now, drops waiting jobs that were cancelled, and says what the rest wait for.
    func pumpQueue() {
        // Cancelled before they started: out of the queue first, all at once, then finished without pumping again
        // (each end would pump and finish the others a 2nd time).
        let dropped = jobs.filter { !$0.started && $0.transfer.cancel.isCancelled }
        if !dropped.isEmpty {
            jobs.removeAll { j in dropped.contains { $0 === j } }
            for job in dropped { end(job, record: nil, startedNever: true, pump: false) }
            runWaiters()
        }
        let ready = Set(TransferLanes.startable(jobs.map(\.slot), oneAtATime: Theme.settings.transferQueue))
        for job in jobs where ready.contains(job.id) {
            job.state = .running
            // A job paused before it started has its gate shut too: open it either way.
            job.transfer.pause.resume()
            if job.started {
                job.panel?.release(job.transfer)
            } else {
                begin(job)
            }
        }
        refreshQueueRows()
        Self.refreshFlows()
        LiveState.publish()
        MenuBarTransfers.shared.refresh()
    }

    /// The line between the panes of each window follows the copies that go across it (SPEC 3, The Spine).
    private static func refreshFlows() {
        for w in AppDelegate.shared.windows { w.refreshFlow() }
    }

    private func begin(_ job: TransferJob) {
        let guarded = job.transfer
        let paths = guarded.destinations + (guarded.mode == .move || guarded.work != nil ? guarded.sources : [])
        // A queued destination may have been replaced with a link since it was accepted.
        guard !refuseIfReadOnly(paths) else {
            guarded.cancel.cancel()
            end(job, record: nil, startedNever: true, pump: false)
            DispatchQueue.main.async { [weak self] in self?.pumpQueue(); self?.runWaiters() }
            return
        }
        job.started = true
        job.startedAt = Date()
        let t = job.transfer
        job.panel?.release(t)
        var lastUpdate: TimeInterval = 0
        // The rows of the item being copied now (source and target) fill with its progress (calm motion).
        var filling: [String] = []
        func fill(_ p: OperationProgress?) {
            var values: [String: Double?] = [:]
            for path in filling { values[path] = .some(nil) }
            filling = p.map { [$0.currentSource, $0.currentTarget].filter { !$0.isEmpty } } ?? []
            if let p { for path in filling { values[path] = p.currentFraction } }
            RowProgress.set(values)
        }
        // The transfer holds this closure and the job holds the transfer: the closure must not hold the job, or neither is
        // ever freed.
        t.onProgress = { [weak self, weak job] p in
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastUpdate > 0.1 || p.itemsDone == p.itemsTotal else { return }
            lastUpdate = now
            DispatchQueue.main.async {
                guard let job else { return }
                // The job's panel now: Show in Filee can move the row to another window.
                job.panel?.update(t, p, place: job.rowPlace, elapsed: job.elapsed) { [weak self, id = job.id] in self?.cancelJob(id) }
                fill(p)
                Self.refreshFlows()
            }
        }
        queue.async { [weak self] in
            let record = t.run()
            DispatchQueue.main.async {
                fill(nil)
                self?.end(job, record: record, startedNever: false)
            }
        }
    }

    /// A job ended (finished, failed, cancelled, or cancelled before it started): its row says how, History keeps
    /// it, the next job on its disks starts.
    private func end(_ job: TransferJob, record: UndoRecord?, startedNever: Bool, pump: Bool = true) {
        let t = job.transfer
        let panel = job.panel
        let folder = t.destinationFolder
        jobs.removeAll { $0 === job }
        let stopped = stopReasons.removeValue(forKey: ObjectIdentifier(t))
        if let ended = job.ended {
            ended(stopped, panel)
            guard pump else { return }
            pumpQueue()
            runWaiters()
            return
        }
        // The finished row offers this copy's own Undo.
        let undo: (step: Int, run: () -> Void)? = record.map { r in
            (undoStack.push(r), Self.undoFromRow(panel))
        }
        let verb = t.mode == .copy ? "Copied" : "Moved"
        // A Quick Action's job (SPEC 5.10) is started again from its menu, not retried as a copy.
        let unfinished = startedNever ? t.sources : t.unfinished
        let retry: (() -> Void)? = unfinished.isEmpty || t.work != nil ? nil : { [weak self, weak panel, mode = t.mode] in
            self?.retry(mode, unfinished, into: folder, panel: panel)
        }
        var errors = t.errors.map { ArchiveCache.shared.displayText($0) }
        if let stopped { errors.insert(ArchiveCache.shared.displayText(stopped), at: 0) }
        let outcome: TransferHistoryEntry.Outcome
        if stopped != nil || t.stoppedReason != nil {
            // A waiting job too: its disk went away, nobody cancelled it.
            outcome = .stopped
        } else if startedNever {
            outcome = .cancelled
        } else if !t.errors.isEmpty {
            outcome = .failed
        } else {
            outcome = t.cancel.isCancelled ? .cancelled : .done
        }
        let entry = TransferHistoryEntry(mode: t.workTitle ?? (t.mode == .copy ? "copy" : "move"), sources: t.sources, destination: folder,
                                         destinationName: job.place, outcome: outcome,
                                         started: job.startedAt ?? job.added, ended: Date(),
                                         bytes: t.lastProgress?.bytesDone ?? 0, itemsDone: t.results.count, errors: errors,
                                         unfinished: unfinished)
        if outcome == .done { MenuBarTransfers.shared.finishedOne() }
        for w in AppDelegate.shared.windows { w.flowEnded(job, done: outcome == .done && !t.results.isEmpty) }
        // The transfer row already shows the result in place — no need for a second, duplicate toast.
        switch outcome {
        case .failed, .stopped:
            // "Copy of 2 items to DJ_SSD failed: 1 of 2 done", and why under an empty track.
            var reason = errors.prefix(3).joined(separator: " · ")
            if errors.count > 3 { reason += " · and \((errors.count - 3).formatted()) more" }
            panel?.finish(t, .failed, text: entry.title.singleLine, reason: reason.singleLine,
                          tip: errors.prefix(20).joined(separator: "\n"), sticky: true, retry: retry)
        case .cancelled:
            panel?.finish(t, .cancelled, text: startedNever ? "Cancelled before it started: \(job.what)" : entry.title.singleLine)
        case .done:
            if let title = t.workTitle {
                var text = t.results.isEmpty ? "\(title): nothing to do" : "✅ \(title): made \(Format.items(t.results.count))"
                if !t.skippedNotes.isEmpty { text += " · " + t.skippedNotes.prefix(2).map { ArchiveCache.shared.displayText($0) }.joined(separator: " · ") }
                panel?.finish(t, .done, text: text, sticky: !t.skippedNotes.isEmpty, undo: undo)
            } else {
                var text = "✅ \(verb) \(Format.items(t.results.count)) to \(folder.abbreviatingHome)"
                // SPEC 5.9: every item checked against its original.
                if t.verified > 0 { text += t.verified >= t.results.count ? ", verified" : ", \(t.verified.formatted()) verified" }
                panel?.finish(t, .done, text: text, undo: undo)
            }
        }
        remember(entry)
        if !startedNever {
            var arrived: [String] = []
            var seen = Set<String>()
            for path in (record?.arrivals ?? []) + t.results where !path.isEmpty && seen.insert(path).inserted {
                arrived.append(path)
            }
            if !arrived.isEmpty {
                // A Quick Action's new files glow too, but "Undo this copy" would be wrong for them: their Undo is on their row in Transfers.
                ArrivalGlow.land(arrived, step: t.work == nil ? undo?.step : nil, isMove: t.mode == .move)
            }
            touched([folder] + (t.mode == .move && t.work == nil ? job.sourceFolders : []))
            job.completion?(t.results)
        }
        guard pump else { return }
        pumpQueue()
        runWaiters()
    }

    // MARK: Pause, resume, reorder, cancel

    func job(_ id: Int) -> TransferJob? { jobs.first { $0.id == id } }

    /// Pause: a running job stops at the next chunk or item and gives up its disk; a waiting one won't start.
    func pauseJob(_ id: Int, all: Bool = false) {
        guard let job = job(id), job.state != .paused else { return }
        job.transfer.pause.pause()
        job.state = .paused
        job.pausedByAll = all
        pumpQueue()
    }

    /// Resume: the job waits for its disk again, and goes on from where it paused (the same byte of the same file).
    func resumeJob(_ id: Int) {
        guard let job = job(id), job.state == .paused else { return }
        job.state = .waiting
        job.pausedByAll = false
        pumpQueue()
    }

    func pauseAll() {
        for j in jobs where j.state != .paused { pauseJob(j.id, all: true) }
    }

    func resumeAll() {
        for j in jobs where j.state == .paused { resumeJob(j.id) }
    }

    /// ✕ on a row: a waiting job goes at once; a running or paused one stops cleanly (its partial item removed).
    func cancelJob(_ id: Int) {
        guard let job = job(id) else { return }
        job.transfer.cancel.cancel()
        pumpQueue()
    }

    /// Move Up, Move Down, Move to Top: the order waiting jobs start in. Running jobs keep running.
    func moveJob(_ id: Int, to index: Int) {
        let order = TransferLanes.move(id, to: index, in: jobs.map(\.id))
        jobs = order.compactMap { i in jobs.first { $0.id == i } }
        for w in AppDelegate.shared.windows { w.transfers.reorder(jobs.map(\.transfer)) }
        pumpQueue()
    }

    /// Resumes paused jobs, for a quit or an eject that chose to wait for them (else it would wait for ever).
    func resumePaused(_ transfers: [Transfer]) {
        for j in jobs where j.state == .paused && transfers.contains(where: { $0 === j.transfer }) { resumeJob(j.id) }
    }

    /// Retry: the items a job didn't do, as a new job. Items that are gone since are left out.
    func retry(_ mode: Transfer.Mode, _ sources: [String], into folder: String, panel: TransferPanel? = nil) {
        let fm = FileManager.default
        let left = sources.filter { fm.fileExists(atPath: $0) || (try? fm.destinationOfSymbolicLink(atPath: $0)) != nil }
        guard !left.isEmpty else {
            window?.showMessage("❌ Nothing to retry: the items are gone", error: true)
            return
        }
        if left.count < sources.count {
            window?.showMessage("Retrying \(Format.items(left.count)): \(Format.items(sources.count - left.count)) are gone")
        }
        transfer(mode, left, into: folder) { [weak self] r in self?.window?.selectInPanes(r) }
    }

    func retry(_ e: TransferHistoryEntry) {
        retry(e.mode == "move" ? .move : .copy, e.unfinished, into: e.destination)
    }

    // MARK: History

    private func remember(_ e: TransferHistoryEntry) {
        history.add(e)
        saveHistory()
    }

    func clearHistory() {
        history.clear()
        saveHistory()
    }

    func forgetHistory(_ id: String) {
        history.remove(id: id)
        saveHistory()
    }

    private func saveHistory() {
        let h = TransferHistory(entries: history.entries.filter { entry in
            !ArchiveCache.shared.isInside(entry.destination) && !entry.unfinished.contains(where: { ArchiveCache.shared.isInside($0) })
                && !entry.errors.contains(where: { $0.contains("filee-archives") })
        })
        let url = AppDelegate.shared.config.transferHistoryURL
        // 1 serial writer: snapshots land in the order they were taken (a Clear History never comes back).
        if !readOnly { Self.historyWriter.async { try? h.save(to: url) } }
        for w in AppDelegate.shared.windows { w.transfers.historyChanged() }
    }

    private static let historyWriter = DispatchQueue(label: "filee.transfer-history", qos: .utility)

    // MARK: Rows

    /// Each row's words and button as its job stands: Pause while it runs, Resume when paused, Move Up while it waits.
    func refreshQueueRows() {
        let slots = jobs.map(\.slot)
        let waiting = jobs.filter { $0.state == .waiting }
        for job in jobs {
            guard let panel = job.panel else { continue }
            let t = job.transfer
            let cancel: () -> Void = { [weak self] in self?.cancelJob(job.id) }
            switch job.state {
            case .running:
                panel.setAction(t, "Pause") { [weak self] in self?.pauseJob(job.id) }
            case .paused:
                let p = t.lastProgress
                let title = "Paused · " + (job.started ? "\(job.what) · \(min((p?.itemsDone ?? 0) + 1, t.sources.count)) of \(t.sources.count)" : job.what)
                panel.hold(t, title: title, detail: job.pausedByAll ? "paused (Pause All)" : "paused by you",
                           fraction: p?.fraction, onCancel: cancel)
                panel.setAction(t, "Resume") { [weak self] in self?.resumeJob(job.id) }
            case .waiting:
                var detail = "waiting"
                if let b = TransferLanes.blocker(of: job.id, in: slots), let other = self.job(b) {
                    detail = other.state == .running ? "waiting for \(other.what)" : "after \(other.what)"
                }
                panel.hold(t, title: (job.started ? "Resuming · " : "Waiting · ") + job.what, detail: detail,
                           fraction: t.lastProgress?.fraction, onCancel: cancel)
                // Move Up for a waiting job that has another waiting job ahead of it.
                if let i = waiting.firstIndex(where: { $0 === job }), i > 0, let at = jobs.firstIndex(where: { $0 === waiting[i - 1] }) {
                    panel.setAction(t, "Move Up") { [weak self] in self?.moveJob(job.id, to: at) }
                } else {
                    panel.setAction(t, nil, nil)
                }
            }
        }
        for w in AppDelegate.shared.windows { w.transfers.headerChanged() }
    }

    /// A row's right-click menu: Pause or Resume, the moves, Cancel, and the History.
    func menu(for job: TransferJob) -> NSMenu? {
        guard jobs.contains(where: { $0 === job }) else { return nil }
        let id = job.id
        var items: [(String, () -> Void)?] = []
        if job.state == .paused {
            items.append(("Resume", { [weak self] in self?.resumeJob(id) }))
        } else {
            items.append(("Pause", { [weak self] in self?.pauseJob(id) }))
        }
        if job.state != .running, jobs.count > 1 {
            items.append(nil)
            items.append(("Move to Top", { [weak self] in self?.moveJob(id, to: 0) }))
            if let i = jobs.firstIndex(where: { $0 === job }) {
                if i > 0 { items.append(("Move Up", { [weak self] in self?.moveJob(id, to: i - 1) })) }
                if i < jobs.count - 1 { items.append(("Move Down", { [weak self] in self?.moveJob(id, to: i + 1) })) }
            }
        }
        items.append(nil)
        items.append(("Cancel", { [weak self] in self?.cancelJob(id) }))
        items.append(("Show History", { [weak job] in job?.panel?.show(history: true) }))
        return TransferPanel.menu(items)
    }

    /// A History row's right-click menu.
    func historyMenu(for e: TransferHistoryEntry) -> NSMenu {
        var items: [(String, () -> Void)?] = []
        if e.canRetry { items.append(("Retry", { [weak self] in self?.retry(e) })) }
        items.append(("Show Destination", { [weak self] in self?.window?.activePane.navigate(to: e.destination) }))
        items.append(nil)
        items.append(("Remove from History", { [weak self] in self?.forgetHistory(e.id) }))
        items.append(("Clear History", { [weak self] in self?.clearHistory() }))
        return TransferPanel.menu(items)
    }

    /// Wires a window's panel to the queue and the history.
    func connect(_ panel: TransferPanel) {
        panel.historyEntries = { [weak self] in self?.history.entries ?? [] }
        panel.queueCounts = { [weak self] in
            let jobs = self?.jobs ?? []
            return (jobs.count, jobs.filter { $0.state == .paused }.count)
        }
        panel.onPauseAll = { [weak self] in self?.pauseAll() }
        panel.onResumeAll = { [weak self] in self?.resumeAll() }
        panel.onClearHistory = { [weak self] in self?.clearHistory() }
        panel.onRetry = { [weak self] e in self?.retry(e) }
        panel.historyMenu = { [weak self] e in self?.historyMenu(for: e) }
        panel.headerChanged()
    }
}
