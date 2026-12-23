import AppKit
import FileeCore

/// SPEC 5.6: transfers that survive a crash, and quit, eject and disconnect that ask first while one runs.
/// The record itself (the journal) and what recovering means are in FileeCore (TransferJournal.swift).
extension OperationCenter {
    // MARK: What's running

    /// The running transfers as the questions describe them; only those touching `volume` when given.
    func snapshots(on volume: String? = nil) -> [SafeQuit.Running] {
        transfers(on: volume).map { t in
            let p = t.lastProgress
            let name = (p?.currentName.isEmpty == false ? p!.currentName : (t.sources.first.map { ($0 as NSString).lastPathComponent } ?? ""))
            let left = max(1, t.sources.count - (p?.itemsDone ?? 0))
            return SafeQuit.Running(copying: t.mode == .copy, items: left, currentName: name,
                                    destination: Self.placeName(t.destinationFolder), fraction: p?.fraction ?? 0)
        }
    }

    /// The running transfers that read from or write to the volume mounted at `volume` (all of them for nil).
    func transfers(on volume: String?) -> [Transfer] {
        guard let volume else { return running }
        return running.filter { t in
            t.destinations.contains { SafeQuit.path($0, isOn: volume) } || t.sources.contains { SafeQuit.path($0, isOn: volume) }
        }
    }

    /// "DJ_SSD" for a folder on an external disk, else the folder's own name ("Projects").
    static func placeName(_ folder: String) -> String {
        if folder.hasPrefix("/Volumes/") { return TransferJournal.volumeName(folder) }
        return (folder as NSString).lastPathComponent
    }

    /// Runs the waiters whose transfers have stopped.
    func runWaiters() {
        var ready: [() -> Void] = []
        waiters = waiters.filter { w in
            guard w.ready() else { return true }
            ready.append(w.run)
            return false
        }
        ready.forEach { $0() }
    }

    // MARK: Eject and disconnect

    enum WaitAnswer: String {
        /// Wait for the transfers, then go on.
        case wait
        /// Cancel them cleanly (each removes its half-copied item), then go on.
        case cancel
        /// Don't go on.
        case keep
    }

    /// Before an eject: with transfers on the volume, asks whether to wait for them or cancel them; `go` runs
    /// once none is left (at once when none runs).
    /// `qaAnswer` answers without a dialog.
    func whenSafeToEject(_ volume: String, name: String, qaAnswer: WaitAnswer? = nil, go: @escaping () -> Void) {
        let busy = transfers(on: volume)
        guard !busy.isEmpty else { return go() }
        let answer = qaAnswer ?? SafetyAlert.ask(SafetyAlert.eject(snapshots(on: volume), name: name))
        switch answer {
        case .keep: return
        case .cancel:
            busy.forEach { $0.cancel.cancel() }
            pumpQueue()
        case .wait:
            // A paused copy would never finish: waiting resumes it (SPEC 5.7).
            resumePaused(busy)
            AppDelegate.shared.activeWindow?.showMessage("⏏ \(name) ejects when its copies finish")
        }
        waiters.append((ready: { [weak self] in self?.transfers(on: volume).isEmpty ?? true }, run: go))
        // The transfers may have ended while the question was open: look again on the next turn.
        DispatchQueue.main.async { [weak self] in self?.runWaiters() }
    }

    /// A volume going away from outside Filee (Finder's eject, a share that disconnects, a cable pulled):
    /// the transfers on it stop cleanly now, instead of failing on each item, and say why.
    func watchUnmounts() {
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willUnmountNotification, NSWorkspace.didUnmountNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self, let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
                let volumeName = url.lastPathComponent
                for t in self.transfers(on: url.path) where !t.cancel.isCancelled {
                    self.stopReasons[ObjectIdentifier(t)] = "\(volumeName) was ejected"
                    t.cancel.cancel()
                }
                self.pumpQueue()
            }
        }
    }

    // MARK: Recovery after a crash

    /// At launch: each transfer an earlier launch didn't finish gets a row above the status bar, with what
    /// happened and what Filee can do (SPEC 5.6). Nothing changes on disk until a button is clicked.
    func offerRecovery(in window: BrowserWindowController) {
        for r in journal.interrupted() { showRecovery(r, in: window) }
    }

    func showRecovery(_ r: InterruptedTransfer, in window: BrowserWindowController) {
        let panel = window.transfers
        let id = r.plan.id
        let base1000 = Theme.settings.sizeUnitBase1000
        var detail = r.summary(base1000: base1000)
        var actions: [(title: String, primary: Bool, run: () -> Void)] = []
        let done: () -> Void = { [weak panel] in panel?.removeRecovery(id: id) }
        if let problem = r.destinationProblem() {
            // The disk isn't there, or another one is at its path: nothing is touched. Later asks again.
            detail += " " + problem + "."
            actions.append(("Forget", false, { r.forget(); done() }))
        } else {
            let hasPartial = r.partial != nil || r.unfinishedReplace != nil
            let firstTitle = r.movedItemAside ? "Put Back" : hasPartial ? "Remove Partial Copy" : "Forget"
            actions.append((firstTitle, false, { [weak self, weak window] in
                guard let self, !self.readOnlyRefused(window) else { return }
                // Checked again: another disk may be at the path now, and its items are never ours to remove.
                if let problem = r.destinationProblem() {
                    window?.showMessage("❌ \(problem)", error: true)
                    return
                }
                do {
                    try r.cleanUp()
                    done()
                    window?.showMessage(r.movedItemAside ? "Put the moved item back" : hasPartial ? "🗑 Moved the partial copy to the Trash" : "Forgot the stopped transfer")
                    self.touched([r.plan.destinationFolder])
                } catch {
                    window?.showMessage("❌ \(error.localizedDescription)", error: true)
                }
            }))
            if !r.remaining.isEmpty || r.unfinishedReplace != nil || r.sourceProblem != nil {
                actions.append(("Resume", true, { [weak self, weak window] in
                    guard let self, !self.readOnlyRefused(window) else { return }
                    // Checked again: the disk may have gone since the row was shown.
                    if let problem = r.destinationProblem() ?? r.sourceProblem {
                        window?.showMessage("❌ \(problem)", error: true)
                        return
                    }
                    do {
                        let hadPartial = r.partial != nil
                        let again = try r.prepareResume()
                        done()
                        self.touched([r.plan.destinationFolder])
                        if let kept = r.originalKept {
                            window?.showMessage("✅ Replaced “\((kept as NSString).lastPathComponent.singleLine)”. The original wasn't removed",
                                                detail: "It's still at \(kept.singleLine)")
                        } else if again.isEmpty, hadPartial {
                            window?.showMessage("The original isn't there any more. The partial copy is in the Trash")
                        } else if again.isEmpty {
                            window?.showMessage("✅ Finished the stopped transfer")
                        }
                        if !again.isEmpty {
                            self.transfer(r.plan.mode == "move" ? .move : .copy, again, into: r.plan.destinationFolder)
                        }
                    } catch {
                        window?.showMessage("❌ \(error.localizedDescription)", error: true)
                    }
                }))
            }
        }
        panel.showRecovery(id: id, title: r.title, detail: detail, actions: actions, onLater: done)
    }

    private func readOnlyRefused(_ window: BrowserWindowController?) -> Bool {
        let ro = ProcessInfo.processInfo.environment["FILEE_READONLY"] == "1"
        if ro { window?.showMessage("Read-only mode (FILEE_READONLY=1): nothing was changed", error: true) }
        return ro
    }
}

/// The quit and eject questions (SPEC 5.6). Return waits (the default), Cancel Copies stops them cleanly.
enum SafetyAlert {
    static func quit(_ running: [SafeQuit.Running]) -> NSAlert {
        make(running, doing: "Quitting", wait: "Wait, Then Quit", keep: "Don't Quit")
    }

    static func eject(_ running: [SafeQuit.Running], name: String) -> NSAlert {
        make(running, doing: "Ejecting \(name)", wait: "Wait, Then Eject", keep: "Don't Eject")
    }

    private static func make(_ running: [SafeQuit.Running], doing: String, wait: String, keep: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = SafeQuit.title(running)
        alert.informativeText = SafeQuit.detail(running, doing: doing)
        alert.addButton(withTitle: wait)
        alert.addButton(withTitle: "Cancel Copies")
        alert.addButton(withTitle: keep)
        alert.buttons[2].keyEquivalent = "\u{1b}"
        return alert
    }

    static func ask(_ alert: NSAlert) -> OperationCenter.WaitAnswer {
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .wait
        case .alertSecondButtonReturn: return .cancel
        default: return .keep
        }
    }
}

extension AppDelegate {
    /// Quit while transfers run (SPEC 5.6): asks to wait or cancel them; either way Filee quits once they've
    /// stopped. `qaAnswer` answers without a dialog, and QA never really quits (`qaWouldQuit` instead).
    func quitDecision(qaAnswer: OperationCenter.WaitAnswer? = nil) -> NSApplication.TerminateReply {
        let ops = OperationCenter.shared
        if quitWhenIdle || ops.running.isEmpty { return .terminateNow }
        let answer = qaAnswer ?? SafetyAlert.ask(SafetyAlert.quit(ops.snapshots()))
        switch answer {
        case .keep: return .terminateCancel
        case .cancel: ops.cancelAll()
        case .wait:
            ops.resumePaused(ops.running)
            activeWindow?.showMessage("Filee quits when the copies finish")
        }
        // The app stays live meanwhile (✕ on a row still cancels it); the quit runs again once they've stopped.
        let qa = qaAnswer != nil
        ops.waiters.append((ready: { ops.running.isEmpty }, run: { [weak self] in
            guard let self else { return }
            if qa {
                self.qaWouldQuit = true
                return
            }
            self.quitWhenIdle = true
            NSApp.terminate(nil)
        }))
        // The transfers may have ended while the question was open: look again once this quit has been cancelled.
        DispatchQueue.main.async { ops.runWaiters() }
        return .terminateCancel
    }
}
