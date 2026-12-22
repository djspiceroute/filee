import AppKit
import FileeCore

/// Runs file operations off the main thread, shows progress in the status bar, keeps the undo stack.
final class OperationCenter {
    static let shared = OperationCenter()

    let undoStack = UndoStack()
    private let duplicatesQueue = DispatchQueue(label: "filee.duplicates.trash", qos: .utility)
    let queue = DispatchQueue(label: "filee.ops", qos: .userInitiated, attributes: .concurrent)
    /// Every copy and move not ended yet, in queue order: running, paused and waiting (SPEC 5.7).
    var jobs: [TransferJob] = []
    /// The transfers of those jobs: what quit and eject wait for (SPEC 5.6).
    var running: [Transfer] { jobs.map(\.transfer) }
    /// The last 100 transfers (SPEC 5.7), loaded at the first use.
    lazy var history = TransferHistory.load(from: AppDelegate.shared.config.transferHistoryURL)
    /// Set by QA: folders (by prefix) that stand for other disks, so the queue's lanes can be tested on 1 disk.
    var qaDisks: [String: String] = [:]
    /// Set by QA: answer every name conflict without a dialog.
    var autoConflict: ConflictChoice? = {
        switch ProcessInfo.processInfo.environment["FILEE_QA_CONFLICT"] {
        case "replace": return .replace
        case "skip": return .skip
        case "keepBoth": return .keepBoth
        default: return nil
        }
    }()

    /// Set by QA: items in these folders act as if their volume had no Trash.
    var qaNoTrashFolders: Set<String> = []
    /// Set by QA: answers the "Delete immediately?" question without a dialog.
    var qaConfirmDelete: Bool?
    /// Set by QA: a pause before each item of a transfer, so a step finds it still running.
    var qaPauseBeforeItem: TimeInterval = 0
    /// QA: the next transfers change a byte of each copy before it is verified (startTransfer "corruptCopy").
    var qaCorruptCopy = false

    /// The record of running transfers, for recovery after a crash (SPEC 5.6).
    lazy var journal = TransferJournal(folder: AppDelegate.shared.config.journalURL)
    /// Run when the transfers they wait for have stopped: a quit or an eject that chose to wait (SPEC 5.6).
    var waiters: [(ready: () -> Bool, run: () -> Void)] = []
    /// Why a transfer was stopped from outside (its disk is being ejected), shown on its row.
    var stopReasons: [ObjectIdentifier: String] = [:]

    init() {
        watchUnmounts()
        undoStack.onChange = {
            for w in AppDelegate.shared.windows {
                w.toast.undoStepsChanged()
                w.transfers.undoStepsChanged()
            }
        }
    }

    var window: BrowserWindowController? { AppDelegate.shared.activeWindow }

    var readOnly: Bool { ProcessInfo.processInfo.environment["FILEE_READONLY"] == "1" }

    func refuseIfReadOnly(_ paths: [String]) -> Bool {
        if let path = paths.first(where: { ArchiveCache.shared.isInsideResolved($0) }) {
            window?.showMessage(ArchiveRules.refusal(path), error: true)
            return true
        }
        if readOnly { window?.showMessage("Read-only mode (FILEE_READONLY=1): nothing was changed", error: true) }
        return readOnly
    }

    /// Reloads every pane that shows 1 of these folders, now rather than at the next disk event.
    func touched(_ folders: [String]) {
        let set = Set(folders.map { canonicalFolder($0) })
        for w in AppDelegate.shared.windows {
            for p in w.panes {
                if p.folderModel.isSearch { p.folderModel.searchTouched(set) } else if set.contains(p.path) { p.reload() }
            }
        }
    }

    // MARK: Copy and move

    func transfer(_ mode: Transfer.Mode, _ sources: [String], into folder: String, completion: (([String]) -> Void)? = nil) {
        guard !sources.isEmpty, !refuseIfReadOnly([folder]) else { return }
        let archiveSources = sources.filter { ArchiveCache.shared.isInsideResolved($0) }
        if mode == .move, !archiveSources.isEmpty, archiveSources.count != sources.count {
            window?.showMessage("Archive items can only be copied. Copy this mixed selection instead.", error: true)
            return
        }
        let mode: Transfer.Mode = archiveSources.isEmpty ? mode : .copy
        let t = Transfer(mode: mode, sources: sources, into: folder)
        if Theme.settings.transferRecovery, archiveSources.isEmpty { t.journal = journal }
        t.pauseBeforeEachItem = qaPauseBeforeItem
        t.verify = VerifyMode(rawValue: Theme.settings.verifyCopies) ?? .off
        t.verifyAlgorithm = ChecksumAlgorithm(rawValue: Theme.settings.verifyAlgorithm) ?? .sha256
        if qaCorruptCopy { t.willVerify = Self.corrupt }
        let askIn = window?.window
        t.resolveClash = { [weak self, weak t] clash in
            if let c = self?.autoConflict ?? Theme.settings.defaultConflictChoice { return (c, true) }
            guard let t else { return (.stop, false) }
            return Self.askClash(clash, mode: mode, in: askIn, cancel: t.cancel)
        }
        // The progress row lives in the window the transfer started from. The queue decides when it starts.
        enqueue(t, panel: window?.transfers, completion: completion)
    }

    /// QA: changes 1 byte of a copy just before it's verified (the first file, for a folder), so the check fails.
    static func corrupt(_ copy: String) {
        var path = copy
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: copy, isDirectory: &isDir), isDir.boolValue {
            let e = FileManager.default.enumerator(atPath: copy)
            while let rel = e?.nextObject() as? String {
                let p = (copy as NSString).appendingPathComponent(rel)
                var d: ObjCBool = false
                if FileManager.default.fileExists(atPath: p, isDirectory: &d), !d.boolValue { path = p; break }
            }
        }
        guard let h = FileHandle(forUpdatingAtPath: path) else { return }
        defer { try? h.close() }
        let first = (try? h.read(upToCount: 1)) ?? Data()
        try? h.seek(toOffset: 0)
        try? h.write(contentsOf: Data([(first.first ?? 0) ^ 0xFF]))
    }

    func cancelAll() {
        running.forEach { $0.cancel.cancel() }
        pumpQueue()
    }

    /// Called on the transfer's thread: asks on main and waits. The clash sheet (SPEC 5.8) on the transfer's window,
    /// or the short question when `clashSheetDetails` is off. A transfer cancelled meanwhile (its ✕) closes the sheet.
    static func askClash(_ clash: Clash, mode: Transfer.Mode, in window: NSWindow?, cancel: CancelToken) -> (ConflictChoice, Bool) {
        let lock = NSLock()
        var answer: (ConflictChoice, Bool)?
        let ready = DispatchSemaphore(value: 0)
        var sheet: ClashSheet?
        DispatchQueue.main.async {
            guard Theme.settings.clashSheetDetails else {
                let a = Self.askConflict(clash, mode: mode)
                lock.lock()
                answer = a
                lock.unlock()
                ready.signal()
                return
            }
            sheet = ClashSheet.ask(clash, mode: mode, in: window?.isVisible == true ? window : nil) { c, all in
                lock.lock()
                answer = (c, all)
                lock.unlock()
                ready.signal()
            }
        }
        while ready.wait(timeout: .now() + 0.1) == .timedOut {
            if cancel.isCancelled {
                DispatchQueue.main.async { sheet?.finish(.stop) }
            }
        }
        lock.lock()
        defer { lock.unlock() }
        return answer ?? (.stop, false)
    }

    /// The short question: the same answers as the sheet, without the 2 items' details.
    static func askConflict(_ clash: Clash, mode: Transfer.Mode) -> (ConflictChoice, Bool) {
        let alert = NSAlert()
        alert.messageText = ClashSheet.title(clash)
        alert.informativeText = [ClashSheet.replaceNote(clash), clash.folderNote].compactMap { $0 }.joined(separator: "\n\n")
        let choices: [ConflictChoice] = [.keepBoth, .replace, .skip, clash.bothFolders ? .merge : .keepNewer, .stop]
        for c in choices {
            switch c {
            case .keepBoth: alert.addButton(withTitle: "Keep Both")
            case .replace: alert.addButton(withTitle: "Replace")
            case .skip: alert.addButton(withTitle: "Skip")
            case .merge: alert.addButton(withTitle: "Merge")
            case .keepNewer: alert.addButton(withTitle: "Keep Newer")
            case .stop: alert.addButton(withTitle: "Stop")
            }
        }
        alert.showsSuppressionButton = clash.insideMerge || clash.remaining > 0
        alert.suppressionButton?.title = "Apply to all"
        let r = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        let all = alert.suppressionButton?.state == .on
        let c = choices.indices.contains(r) ? choices[r] : .stop
        return (c, c == .stop ? false : all)
    }

    // MARK: Simple operations (fast: run on main, errors shown)

    @discardableResult
    func trash(_ paths: [String]) -> Bool {
        guard !paths.isEmpty, !refuseIfReadOnly(paths) else { return false }
        var pairs: [UndoRecord.Pair] = []
        var errors: [String] = []
        var noTrash: [String] = []
        for p in paths {
            do {
                if qaNoTrashFolders.contains((p as NSString).deletingLastPathComponent) {
                    throw OperationError.noTrash((p as NSString).lastPathComponent)
                }
                pairs.append(.init(p, try FileOps.trash(p)))
            } catch OperationError.noTrash {
                noTrash.append(p)
            } catch {
                errors.append(error.localizedDescription)
            }
        }
        let step = pairs.isEmpty ? nil : undoStack.push(.trashed(pairs))
        // Like Finder: a volume without a Trash (a network share) deletes for good, after a question.
        var deleted = 0
        if !noTrash.isEmpty, confirmDelete(noTrash) {
            for p in noTrash {
                do {
                    try FileOps.delete(p)
                    deleted += 1
                } catch {
                    errors.append(error.localizedDescription)
                }
            }
        }
        if !errors.isEmpty {
            window?.showMessage("❌ " + errors.prefix(2).joined(separator: " · "), error: true)
        } else if deleted > 0 {
            window?.showMessage("🗑 Deleted \(Format.items(deleted)) for good" + (pairs.isEmpty ? "" : " · moved \(Format.items(pairs.count)) to the Trash"), undo: step)
        } else if !pairs.isEmpty {
            window?.showMessage("🗑 Moved \(Format.items(pairs.count)) to the Trash · ⌘Z puts back", undo: step)
        }
        touched(paths.map { ($0 as NSString).deletingLastPathComponent })
        return !pairs.isEmpty || deleted > 0
    }

    /// Duplicates never offer permanent deletion, even on a volume without a Trash.
    func trashDuplicates(_ sets: [DuplicateSet], in browser: BrowserWindowController,
                         done: @escaping (Set<String>) -> Void) {
        guard !refuseIfReadOnly(sets.flatMap { $0.files.map(\.path) }) else { done([]); return }
        let noTrashFolders = qaNoTrashFolders
        duplicatesQueue.async { [weak self, weak browser] in
            var pairs: [UndoRecord.Pair] = []
            var changed = 0, noTrash = 0
            var errors: [String] = []
            for set in sets where set.ticked {
                let safe = Set(set.safeCopies().map(\.path))
                let keeper = set.files.first { $0.path == set.kept }
                for file in set.copies {
                    // Recheck immediately before each move too: an earlier Trash operation may take time.
                    guard safe.contains(file.path), file.isUnchanged,
                          keeper?.isUnchanged == true else { changed += 1; continue }
                    do {
                        if noTrashFolders.contains(canonicalFolder((file.path as NSString).deletingLastPathComponent)) {
                            throw OperationError.noTrash(file.path)
                        }
                        pairs.append(.init(file.path, try FileOps.trash(file.path)))
                    } catch OperationError.noTrash { noTrash += 1 }
                    catch { errors.append(error.localizedDescription) }
                }
            }
            DispatchQueue.main.async {
                guard let self else { done(Set(pairs.map(\.from))); return }
                let step = pairs.isEmpty ? nil : self.undoStack.push(.trashed(pairs))
                var text = pairs.isEmpty ? "Nothing moved to the Trash"
                    : "🗑 Moved \(Count.of(pairs.count, "copy", "copies")) to the Trash · ⌘Z puts back"
                if changed > 0 { text += " · \(changed) skipped because they changed or are gone" }
                if noTrash > 0 { text += " · \(noTrash) left in place: this volume has no Trash" }
                if !errors.isEmpty { text += " · " + errors.prefix(2).joined(separator: " · ") }
                browser?.showMessage(text, error: !errors.isEmpty || noTrash > 0, undo: step)
                self.touched(pairs.map { ($0.from as NSString).deletingLastPathComponent })
                done(Set(pairs.map(\.from)))
            }
        }
    }

    /// File > Delete Immediately (⌥⌘⌫): deletes for good, after a question whose default button is Cancel.
    /// Refuses the startup disk, the home folder and volumes before asking. The deletes run off the main queue
    /// (a big folder takes a while); `done` gets whether anything went.
    @discardableResult
    func deleteImmediately(_ paths: [String], done: @escaping (Bool) -> Void = { _ in }) -> Bool {
        guard !paths.isEmpty, !refuseIfReadOnly(paths) else { return false }
        let roots = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []).map(\.path)
        if let refusal = paths.lazy.compactMap({ FileOps.deleteImmediatelyRefusal($0, volumeRoots: roots) }).first {
            window?.showMessage("❌ " + refusal, error: true)
            return false
        }
        let yes: Bool
        if let answer = qaConfirmDelete { yes = answer } else { yes = DeleteNowAlert.make(paths).runModal() == .alertSecondButtonReturn }
        guard yes else { return false }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var deleted: [String] = []
            var errors: [String] = []
            for p in paths {
                do {
                    try FileOps.delete(p)
                    deleted.append(p)
                } catch {
                    errors.append(error.localizedDescription)
                }
            }
            DispatchQueue.main.async {
                if !errors.isEmpty {
                    self?.window?.showMessage("❌ " + errors.prefix(2).joined(separator: " · "), error: true)
                } else {
                    self?.window?.showMessage("🗑 Deleted \(Format.items(deleted.count)) for good")
                }
                if !deleted.isEmpty { AppDelegate.shared.removeFromStack(deleted) }
                self?.touched(paths.map { ($0 as NSString).deletingLastPathComponent })
                done(!deleted.isEmpty)
            }
        }
        return true
    }

    /// Asks before items on a volume without a Trash are deleted: that can't be undone.
    private func confirmDelete(_ paths: [String]) -> Bool {
        if let answer = qaConfirmDelete { return answer }
        let url = URL(fileURLWithPath: paths[0])
        let volume = (try? url.resourceValues(forKeys: [.volumeNameKey]))?.volumeName ?? "this volume"
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = paths.count == 1
            ? "Delete “\(url.lastPathComponent)” immediately?"
            : "Delete \(Format.items(paths.count)) immediately?"
        alert.informativeText = "“\(volume)” has no Trash, so Filee deletes \(paths.count == 1 ? "it" : "them") for good. You can't undo this."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Get Info's Permissions: sets 1 item's mode (never recursive), with Undo. Returns the mode it has now, nil on failure.
    func setMode(_ path: String, _ mode: FileMode) -> FileMode? {
        guard !refuseIfReadOnly([path]) else { return nil }
        do {
            let old = try FileOps.setMode(path, mode)
            if old != mode {
                let step = undoStack.push(.mode(path, from: old.bits, to: mode.bits))
                window?.showMessage("🔒 Permissions of “\((path as NSString).lastPathComponent)”: \(mode.symbolic(folder: false).dropFirst()) (\(mode.octal))", undo: step)
            }
            touched([(path as NSString).deletingLastPathComponent])
            detailsChanged()
            return mode
        } catch {
            window?.showMessage("❌ \(error.localizedDescription)", error: true)
            return nil
        }
    }

    func rename(_ path: String, to name: String) -> String? {
        guard !refuseIfReadOnly([path, ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(name)]) else { return nil }
        do {
            let target = try FileOps.rename(path, to: name)
            undoStack.push(.moved([.init(path, target)]))
            touched([(path as NSString).deletingLastPathComponent])
            return target
        } catch {
            window?.showMessage("❌ \(error.localizedDescription)", error: true)
            return nil
        }
    }

    func apply(_ plan: RenamePlan) -> [String] {
        guard !refuseIfReadOnly(plan.entries.flatMap { [$0.path, (($0.path as NSString).deletingLastPathComponent as NSString).appendingPathComponent($0.newName)] }) else { return [] }
        do {
            let pairs = try Renamer.apply(plan)
            let step = pairs.isEmpty ? nil : undoStack.push(.moved(pairs))
            window?.showMessage("✅ Renamed \(Format.items(pairs.count))", undo: step)
            touched(pairs.map { ($0.from as NSString).deletingLastPathComponent })
            return pairs.map(\.to)
        } catch {
            window?.showMessage("❌ Rename failed, nothing changed: \(error.localizedDescription)", error: true)
            return []
        }
    }

    func newFolder(in folder: String, moving items: [String] = []) -> String? {
        guard !refuseIfReadOnly([folder] + items) else { return nil }
        do {
            let path = try FileOps.newFolder(in: folder, name: items.isEmpty ? "untitled folder" : "New Folder With Items")
            var pairs: [UndoRecord.Pair] = []
            for p in items {
                let target = (path as NSString).appendingPathComponent((p as NSString).lastPathComponent)
                try FileOps.moveItem(p, to: target)
                pairs.append(.init(p, target))
            }
            // 1 undo step: the items move back, then the folder goes to the Trash.
            undoStack.push(pairs.isEmpty ? .created([path]) : .group([.created([path]), .moved(pairs)]))
            touched([folder])
            return path
        } catch {
            window?.showMessage("❌ \(error.localizedDescription)", error: true)
            return nil
        }
    }

    func newFile(in folder: String, name: String = "untitled.txt") -> String? {
        guard !refuseIfReadOnly([folder]) else { return nil }
        do {
            let path = try FileOps.newFile(in: folder, name: name)
            undoStack.push(.created([path]))
            touched([folder])
            return path
        } catch {
            window?.showMessage("❌ \(error.localizedDescription)", error: true)
            return nil
        }
    }

    func newFromTemplate(_ templateURL: URL, baseName: String, ext: String, in folder: String) -> String? {
        guard !refuseIfReadOnly([folder]) else { return nil }
        do {
            let path = try FileOps.copyTemplate(templateURL, baseName: baseName, ext: ext, in: folder)
            undoStack.push(.created([path]))
            touched([folder])
            return path
        } catch {
            window?.showMessage("❌ \(error.localizedDescription)", error: true)
            return nil
        }
    }

    /// 1 of the person's own templates (~/.filee/templates), copied under its own name.
    func newFromOwnTemplate(_ path: String, in folder: String) -> String? {
        guard !refuseIfReadOnly([folder]) else { return nil }
        do {
            let made = try FileOps.newFromTemplate(path, in: folder)
            undoStack.push(.created([made]))
            touched([folder])
            return made
        } catch {
            window?.showMessage("❌ \(error.localizedDescription)", error: true)
            return nil
        }
    }

    func makeSymlinks(_ paths: [String], in folder: String) {
        guard !refuseIfReadOnly([folder]) else { return }
        var made: [String] = []
        for p in paths {
            let name = FileOps.uniqueName((p as NSString).lastPathComponent + " link", in: folder)
            let link = (folder as NSString).appendingPathComponent(name)
            if (try? FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: p)) != nil { made.append(link) }
        }
        if !made.isEmpty { undoStack.push(.created(made)) }
        touched([folder])
    }

    // MARK: Zip

    func compress(_ paths: [String], completion: @escaping (String?) -> Void) {
        guard !paths.isEmpty, !refuseIfReadOnly(paths) else { return }
        window?.showMessage("Compressing \(Format.items(paths.count))…")
        queue.async { [weak self] in
            let result = Result { try Archive.compress(paths) }
            DispatchQueue.main.async {
                switch result {
                case .success(let zip):
                    let step = self?.undoStack.push(.created([zip]))
                    self?.window?.showMessage("✅ \((zip as NSString).lastPathComponent)", undo: step)
                    self?.touched([(zip as NSString).deletingLastPathComponent])
                    completion(zip)
                case .failure(let e):
                    self?.window?.showMessage("❌ \(e.localizedDescription)", error: true)
                    completion(nil)
                }
            }
        }
    }

    func createPDF(from paths: [String], completion: @escaping (String?) -> Void) {
        guard !paths.isEmpty, !refuseIfReadOnly(paths) else { return }
        window?.showMessage("Creating PDF from \(Format.items(paths.count))…")
        queue.async { [weak self] in
            let result = Result { try PDFBuilder.fromImages(paths) }
            DispatchQueue.main.async {
                switch result {
                case .success(let pdf):
                    let step = self?.undoStack.push(.created([pdf]))
                    self?.window?.showMessage("✅ \((pdf as NSString).lastPathComponent)", undo: step)
                    self?.touched([(pdf as NSString).deletingLastPathComponent])
                    completion(pdf)
                case .failure(let e):
                    self?.window?.showMessage("❌ \(e.localizedDescription)", error: true)
                    completion(nil)
                }
            }
        }
    }

    func extract(_ zips: [String], completion: @escaping ([String]) -> Void) {
        var seen = Set<String>()
        let zips = zips.map { ArchiveCache.shared.sourceZip($0) ?? $0 }.filter { seen.insert($0).inserted }
        guard !zips.isEmpty, !refuseIfReadOnly(zips.map { ($0 as NSString).deletingLastPathComponent }) else { return }
        window?.showMessage("Extracting \(Format.items(zips.count))…")
        queue.async { [weak self] in
            var out: [String] = []
            var errors: [String] = []
            var locked: [String] = []
            for z in zips {
                do { out.append(try Archive.extract(z)) }
                catch ZipProblem.encrypted { locked.append(z) }
                catch { errors.append("\((z as NSString).lastPathComponent): \(error.localizedDescription)") }
            }
            DispatchQueue.main.async {
                let step = out.isEmpty ? nil : self?.undoStack.push(.created(out))
                // Filee can't ask for a zip's password: Archive Utility can.
                if !locked.isEmpty { OperationCenter.openInArchiveUtility(locked) }
                if !errors.isEmpty {
                    self?.window?.showMessage("❌ " + errors.joined(separator: " · "), error: true)
                } else if !locked.isEmpty {
                    let what = locked.count == 1 ? (locked[0] as NSString).lastPathComponent : Format.items(locked.count)
                    self?.window?.showMessage("🔒 \(what) has a password: opened in Archive Utility", undo: step)
                } else {
                    self?.window?.showMessage("✅ Extracted \(Format.items(out.count))", undo: step)
                }
                self?.touched(zips.map { ($0 as NSString).deletingLastPathComponent })
                completion(out)
            }
        }
    }

    /// Archive Utility by bundle id, not the zip's default app: that may be Filee, which would extract it again.
    /// QA never launches it.
    static func openInArchiveUtility(_ zips: [String]) {
        guard ProcessInfo.processInfo.environment["FILEE_QA"] == nil,
              let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.archiveutility") else { return }
        NSWorkspace.shared.open(zips.map { URL(fileURLWithPath: $0) }, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    func convertToJPEG(_ paths: [String], completion: @escaping ([String]) -> Void) {
        guard !paths.isEmpty, !refuseIfReadOnly(paths) else { return }
        window?.showMessage("Converting \(Format.items(paths.count))…")
        queue.async { [weak self] in
            var out: [String] = []
            var errors: [String] = []
            for p in paths {
                do { out.append(try ImageConvert.toJPEG(p)) } catch { errors.append(error.localizedDescription) }
            }
            DispatchQueue.main.async {
                let step = out.isEmpty ? nil : self?.undoStack.push(.created(out))
                if errors.isEmpty {
                    self?.window?.showMessage("✅ Converted \(Format.items(out.count))", undo: step)
                } else {
                    self?.window?.showMessage("❌ " + errors.prefix(2).joined(separator: " · "), error: true)
                }
                self?.touched(paths.map { ($0 as NSString).deletingLastPathComponent })
                completion(out)
            }
        }
    }

    // MARK: Undo

    func undo() -> [String]? {
        waitForComment()
        guard !refuseIfReadOnly(undoStack.undo.last.map(pathsOf) ?? []) else { return nil }
        guard let r = undoStack.popUndo() else {
            window?.showMessage("Nothing to undo")
            return nil
        }
        do {
            let redo = try r.revert()
            undoStack.pushRedo(redo)
            window?.showMessage("↩︎ Undid: \(r.title)")
            touched(foldersOf(r) + foldersOf(redo))
            detailsChanged()
            if Self.changesMode(r) { InfoPanel.shared.refreshMode() }
            return redo.resultPaths
        } catch {
            window?.showMessage("❌ Undo failed: \(error.localizedDescription)", error: true)
            return nil
        }
    }

    func redo() -> [String]? {
        waitForComment()
        guard !refuseIfReadOnly(undoStack.redo.last.map(pathsOf) ?? []) else { return nil }
        guard let r = undoStack.popRedo() else {
            window?.showMessage("Nothing to redo")
            return nil
        }
        do {
            let back = try r.revert()
            let step = undoStack.pushUndoKeepingRedo(back)
            window?.showMessage("↪︎ Redid: \(back.title)", undo: step)
            touched(foldersOf(r) + foldersOf(back))
            detailsChanged()
            if Self.changesMode(r) { InfoPanel.shared.refreshMode() }
            return back.resultPaths
        } catch {
            window?.showMessage("❌ Redo failed: \(error.localizedDescription)", error: true)
            return nil
        }
    }

    /// Whether the record changes an item's permissions: Get Info then shows the mode again.
    private static func changesMode(_ r: UndoRecord) -> Bool {
        switch r {
        case .mode: return true
        case .group(let records): return records.contains(where: changesMode)
        default: return false
        }
    }

    /// Undo checks both ends before it changes anything, including paths reached through links.
    private func pathsOf(_ record: UndoRecord) -> [String] {
        switch record {
        case .moved(let pairs), .trashed(let pairs): return pairs.flatMap { [$0.from, $0.to] }
        case .created(let paths), .hidden(let paths, _): return paths
        case .mode(let path, _, _), .tags(let path, _, _), .comment(let path, _, _): return [path]
        case .group(let records): return records.flatMap(pathsOf)
        case .defaultApp: return []
        }
    }

    private func foldersOf(_ r: UndoRecord) -> [String] {
        switch r {
        case .moved(let p): return p.flatMap { [($0.from as NSString).deletingLastPathComponent, ($0.to as NSString).deletingLastPathComponent] }
        case .created(let p): return p.map { ($0 as NSString).deletingLastPathComponent }
        case .trashed(let p): return p.map { ($0.from as NSString).deletingLastPathComponent }
        case .group(let r): return r.flatMap { foldersOf($0) }
        case .mode(let p, _, _), .tags(let p, _, _), .comment(let p, _, _): return [(p as NSString).deletingLastPathComponent]
        case .hidden(let p, _): return p.map { ($0 as NSString).deletingLastPathComponent }
        case .defaultApp: return []
        }
    }
}
