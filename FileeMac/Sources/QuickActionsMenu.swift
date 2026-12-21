import AppKit
import FileeCore

/// Make Video Smaller's estimates (SPEC 5.10): each video's size, length and bit rates, read once in the background
/// and kept by path and date changed. Main thread only.
final class VideoInfoCache {
    static let shared = VideoInfoCache()
    private struct Entry { var modified: Date; var info: VideoInfo }
    private var entries: [String: Entry] = [:]
    private var loading: Set<String> = []
    private let queue = DispatchQueue(label: "filee.video-info", qos: .userInitiated)

    private func modified(_ path: String) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date) ?? .distantPast
    }

    /// The video's info when read already (a video that can't be read counts as 0 x 0: nothing to shrink).
    func info(_ path: String) -> VideoInfo? {
        guard let e = entries[path], e.modified == modified(path) else { return nil }
        return e.info
    }

    /// Reads the videos not known yet, then calls `done` on the main thread (once, after the last).
    func load(_ paths: [String], done: @escaping () -> Void) {
        let todo = paths.filter { info($0) == nil && !loading.contains($0) }
        guard !todo.isEmpty else { return }
        loading.formUnion(todo)
        queue.async { [weak self] in
            var read: [(String, Date, VideoInfo)] = []
            for p in todo {
                let m = self?.modified(p) ?? .distantPast
                let info = (try? QuickWork.videoInfo(p))
                    ?? VideoInfo(width: 0, height: 0, duration: 0, videoBitRate: 0, audioBitRate: 0, bytes: 0)
                read.append((p, m, info))
            }
            DispatchQueue.main.async {
                guard let self else { return }
                for (p, m, info) in read {
                    self.entries[p] = Entry(modified: m, info: info)
                    self.loading.remove(p)
                }
                if self.entries.count > 500 { self.entries.removeAll() }
                done()
            }
        }
    }

    var isLoading: Bool { !loading.isEmpty }
}

extension BrowserWindowController {
    /// The kind of each item, for Quick Actions (SPEC 5.10).
    static func quickKinds(_ items: [FileItem]) -> [QuickFileKind] {
        items.map { QuickFileKind.of(name: $0.name, isFolder: $0.isFolder) }
    }

    /// The right-click menu's Quick Actions submenu: only the actions that work on every selected item, nil when
    /// none does (or Settings > Actions has them off).
    func quickActionsItem(for items: [FileItem]) -> NSMenuItem? {
        guard Theme.settings.quickActions else { return nil }
        let actions = QuickAction.available(for: Self.quickKinds(items))
        guard !actions.isEmpty else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ id: String, args: String? = nil, to target: NSMenu) {
            let it = NSMenuItem(title: title, action: #selector(runCommand(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = [id] + (args.map { [$0] } ?? [])
            it.image = Icons.symbol(Self.quickIcon(id), size: 14)
            target.addItem(it)
        }
        let count = items.count > 1 ? " (\(items.count) files)" : ""
        for a in actions {
            switch a {
            case .resizeImages:
                let sizes = NSMenu()
                sizes.autoenablesItems = false
                for s in ImageSize.allCases { add(s.title, a.command, args: String(s.rawValue), to: sizes) }
                let it = NSMenuItem(title: a.title, action: nil, keyEquivalent: "")
                it.image = Icons.symbol(Self.quickIcon(a.command), size: 14)
                it.submenu = sizes
                menu.addItem(it)
            case .makeVideoSmaller:
                let it = NSMenuItem(title: a.title, action: nil, keyEquivalent: "")
                it.image = Icons.symbol(Self.quickIcon(a.command), size: 14)
                it.submenu = videoSizesMenu(items.map(\.path))
                menu.addItem(it)
            case .convertToJPEG:
                add(a.title + count, a.command, to: menu)
            default:
                add(a.title, a.command, to: menu)
            }
        }
        let item = NSMenuItem(title: "Quick Actions", action: nil, keyEquivalent: "")
        item.image = Icons.symbol("bolt", size: 14)
        item.submenu = menu
        return item
    }

    /// 1080p, 720p, 480p, each with the estimated size of the new files. Estimates not read yet say "estimating…"
    /// and fill in while the menu is open.
    private func videoSizesMenu(_ paths: [String]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        var items: [(VideoTarget, NSMenuItem)] = []
        let cache = VideoInfoCache.shared
        func refresh() {
            let infos = paths.map { cache.info($0) }
            for (t, it) in items {
                it.title = VideoInfo.menuTitle(t, videos: infos)
                // Every video already at this size or smaller: nothing to do.
                it.isEnabled = !infos.allSatisfy { $0 != nil } || infos.contains { t.encodeSize(width: $0!.width, height: $0!.height) != nil }
            }
        }
        for t in VideoTarget.allCases {
            let it = NSMenuItem(title: t.title, action: #selector(runCommand(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = [QuickAction.makeVideoSmaller.command, String(t.rawValue)]
            it.image = Icons.symbol("film", size: 14)
            menu.addItem(it)
            items.append((t, it))
        }
        refresh()
        cache.load(paths) { refresh() }
        return menu
    }

    static func quickIcon(_ command: String) -> String {
        switch command {
        case "quick.shrinkPDF": return "arrow.down.doc"
        case "quick.combinePDFs": return "doc.on.doc"
        case "convertToJPEG": return "photo"
        case "quick.resizeImages": return "photo.fill"
        case "quick.removeLocation": return "map"
        case "createPDF": return "doc.text"
        case "quick.makeVideoSmaller": return "film"
        default: return "bolt"
        }
    }

    /// Runs a Quick Action on the active pane's selection: "quick.shrinkPDF", "quick.combinePDFs",
    /// "quick.resizeImages" (args: the longest side), "quick.removeLocation", "quick.makeVideoSmaller" (args: 1080,
    /// 720 or 480). Only on the items it works on; false for an unknown id.
    func performQuickAction(_ id: String, args: String?) -> Bool {
        guard id.hasPrefix("quick."), let action = QuickAction(rawValue: String(id.dropFirst(6))) else { return false }
        guard Theme.settings.quickActions else {
            showMessage("Quick Actions are off: turn them on in Settings > Actions")
            return true
        }
        let sel = activePane.selectedItems
        let kinds = Self.quickKinds(sel)
        guard QuickAction.available(for: kinds).contains(action) else {
            NSSound.beep()
            showMessage("\(action.title) works on " + (action == .makeVideoSmaller ? "videos" : action == .shrinkPDF || action == .combinePDFs ? "PDFs" : "images") + " only")
            return true
        }
        let paths = sel.map(\.path)
        let ops = OperationCenter.shared
        let select: ([String]) -> Void = { [weak self] out in if !out.isEmpty { self?.selectInPanes(out) } }
        switch action {
        case .shrinkPDF:
            ops.runQuick("Shrank", "Shrinking", paths, each: QuickWork.shrinkPDF, completion: select)
        case .combinePDFs:
            ops.runQuick("Combined", "Combining", [paths], each: { group in .made(try QuickWork.combinePDFs(group)) }, completion: select)
        case .resizeImages:
            let side = Int(args ?? "") ?? ImageSize.medium.rawValue
            ops.runQuick("Resized", "Resizing", paths, each: { try QuickWork.resizeImage($0, longestSide: side) }, completion: select)
        case .removeLocation:
            ops.runQuick("Removed the location from", "Removing the location from", paths, each: QuickWork.removeLocation, completion: select)
        case .makeVideoSmaller:
            let target = VideoTarget(rawValue: Int(args ?? "") ?? 720) ?? .p720
            ops.makeVideosSmaller(paths, target: target, completion: select)
        case .convertToJPEG, .createPDF:
            return false
        }
        return true
    }
}

extension OperationCenter {
    /// Quick Actions running in the background now (not videos: those are in the queue). QA waits for 0.
    static var quickBusy = 0

    /// A Quick Action over several items (or groups of them) in the background: each a new file, never a change to
    /// the original. 1 Undo for all of them (it moves the new files to the Trash).
    func runQuick<Item>(_ done: String, _ doing: String, _ items: [Item], each: @escaping (Item) throws -> QuickOutcome,
                        completion: @escaping ([String]) -> Void) {
        guard !items.isEmpty, !refuseIfReadOnly() else { return }
        window?.showMessage("\(doing) \(Format.items(items.count))…")
        Self.quickBusy += 1
        queue.async { [weak self] in
            var result = QuickResult()
            for item in items {
                do {
                    switch try each(item) {
                    case .made(let p): result.created.append(p)
                    case .skipped(let note): result.skipped.append(note)
                    }
                } catch {
                    result.errors.append(error.localizedDescription)
                }
            }
            DispatchQueue.main.async {
                Self.quickBusy -= 1
                if !result.created.isEmpty { self?.undoStack.push(.created(result.created)) }
                let m = result.message(done: done)
                self?.window?.showMessage(m.text, error: m.error)
                self?.touched(Array(Set(result.created.map { ($0 as NSString).deletingLastPathComponent })))
                completion(result.created)
            }
        }
    }

    /// Make Video Smaller: 1 job in the transfer queue (SPEC 5.7) for the videos, with progress, Pause and Cancel.
    /// Each video is encoded in turn; the new files land next to the originals.
    func makeVideosSmaller(_ paths: [String], target: VideoTarget, completion: (([String]) -> Void)? = nil) {
        guard !paths.isEmpty, !refuseIfReadOnly() else { return }
        let t = Transfer(mode: .copy, sources: paths, into: (paths[0] as NSString).deletingLastPathComponent)
        let title = "Make Video Smaller"
        t.workTitle = title
        let sizes = paths.map { ((try? FileManager.default.attributesOfItem(atPath: $0))?[.size] as? NSNumber)?.int64Value ?? 0 }
        let total = sizes.reduce(0, +)
        let pauseFirst = qaPauseBeforeItem
        t.work = { t in
            var before: Int64 = 0
            for (i, p) in paths.enumerated() {
                if pauseFirst > 0 { Thread.sleep(forTimeInterval: pauseFirst) }
                t.pause.wait(cancel: t.cancel)
                if t.cancel.isCancelled { break }
                var last: TimeInterval = 0
                func report(_ f: Double) {
                    var pr = OperationProgress(title: title, currentName: (p as NSString).lastPathComponent, itemsDone: i,
                                               itemsTotal: paths.count, bytesDone: before + Int64(Double(sizes[i]) * f), bytesTotal: total)
                    pr.currentSource = p
                    pr.currentFraction = f
                    t.report(pr)
                }
                report(0)
                do {
                    let outcome = try QuickWork.shrinkVideo(p, to: target, cancel: t.cancel, pause: t.pause) { f in
                        let now = ProcessInfo.processInfo.systemUptime
                        guard now - last > 0.1 else { return }
                        last = now
                        report(f)
                    }
                    switch outcome {
                    case .made(let out): t.made(out)
                    case .skipped(let note): t.skipped(note)
                    }
                } catch OperationError.cancelled {
                    break
                } catch {
                    t.failed(error.localizedDescription, source: p)
                }
                before += sizes[i]
            }
            var end = OperationProgress(title: title, currentName: "", itemsDone: paths.count, itemsTotal: paths.count,
                                        bytesDone: total, bytesTotal: total)
            end.currentFraction = 1
            t.report(end)
        }
        enqueue(t, panel: window?.transfers, completion: completion)
    }
}
