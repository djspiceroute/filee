import AppKit
import FileeCore
import QuickLookThumbnailing

/// Scripted checks, used only when FILEE_QA points to a script (JSON steps). Drives the real app: key
/// events go through the same path as the keyboard. Writes report.json and screenshots to FILEE_QA_OUT.
final class QAHarness {
    /// settings.json before and after the settingsFile step broke it.
    private var goodSettings = "", brokenSettings = ""
    static private(set) var isRunning = false
    /// The app `detailMenu`'s pickOtherApp chose.
    private var qaPicked = ""
    private static var instance: QAHarness?

    private var steps: [[String: Any]]
    private var index = 0
    private var records: [[String: Any]] = []
    private let out: URL
    private var failures = 0
    /// An eject that `ejectAsk` asked about would have gone ahead (SPEC 5.6).
    private var qaEjected = false
    /// The seconds the 1st job had worked at the last queue step.
    private var queueWorked: TimeInterval = 0
    private var queueAway: TransferPanel?
    /// The command palette's top edge at the last paletteList step.
    private var paletteTop: CGFloat = 0

    static func startIfRequested() {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["FILEE_QA"], let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let steps = (try? JSONC.object(from: data)) as? [[String: Any]] else { return }
        // QA's private pasteboard outlives the app: start each run with it empty, as a fresh login would.
        Clipboard.board.clearContents()
        let out = URL(fileURLWithPath: env["FILEE_QA_OUT"] ?? NSTemporaryDirectory() + "filee-qa")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        isRunning = true
        // QA never reads, downloads or evicts a real cloud file: the `cloudStatus` op feeds the badges instead.
        CloudStatusCache.shared.source = StubCloudSource()
        _ = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Filee QA")
        instance = QAHarness(steps: steps, out: out)
        // A tiling window manager (Nic runs Amethyst) resizes new windows to a screen tile: 1920x2129 cost the
        // budgets 30-40 MB. A window that can't be resized keeps the QA size.
        if let w = AppDelegate.shared.activeWindow?.window {
            w.styleMask.remove(.resizable)
            w.setFrame(NSRect(x: 80, y: 80, width: 1400, height: 900), display: true)
            // README screenshots: an active window has coloured traffic lights.
            if env["FILEE_QA_ACTIVATE"] == "1" {
                NSApp.activate(ignoringOtherApps: true)
                w.makeKeyAndOrderFront(nil)
                w.standardWindowButton(.zoomButton)?.isEnabled = true
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { instance?.next() }
    }

    private init(steps: [[String: Any]], out: URL) {
        self.steps = steps
        self.out = out
    }

    private var wc: BrowserWindowController { AppDelegate.shared.activeWindow! }

    private func pane(_ step: [String: Any]) -> PaneController {
        if let i = step["pane"] as? Int { return wc.panes[i] }
        return wc.activePane
    }

    private func next() {
        guard index < steps.count else {
            finish()
            return
        }
        let step = steps[index]
        // The test window is on screen, so a stray click can close it: a failed step that says so, not a crash.
        guard AppDelegate.shared.activeWindow != nil else {
            record(step, ok: false, ["error": "the test window was closed from outside: run the suite again"])
            finish()
            return
        }
        index += 1
        Keymap.qaWindow = wc.window
        let delay = (step["after"] as? Double) ?? 0.12
        run(step) { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self?.next() }
        }
    }

    /// The clash sheets' answers, for sheets a `clash` step put up itself.
    private var qaClashAnswers: [[String: Any]] = []
    /// The plain window under Filee's while a step tests the glass sidebar.
    private var qaBehind: NSWindow?
    /// windowShot "sidebar": the colour of a plain spot of the sidebar in each picture, by its name.
    private var qaShotColours: [String: [Double]] = [:]
    /// The menu of a transfer row, opened by the "rowMenu" step.
    private var qaRowMenu: NSMenu?
    private var archiveCacheBefore: Set<String> = []

    /// Archive checks compare contents too: a refused command must leave the snapshot intact.
    private func archiveSnapshot(_ root: String) -> [String: Data] {
        var result: [String: Data] = [:]
        guard let walker = FileManager.default.enumerator(atPath: root) else { return result }
        for case let relative as String in walker {
            let path = (root as NSString).appendingPathComponent(relative)
            if let link = try? FileManager.default.destinationOfSymbolicLink(atPath: path) {
                result[relative] = Data(("link:" + link).utf8)
            } else if let value = try? Data(contentsOf: URL(fileURLWithPath: path)) {
                result[relative] = value
            } else { result[relative] = Data("folder".utf8) }
        }
        return result
    }

    private func archiveCacheFiles() -> Set<String> {
        let root = ArchiveCache.shared.sessionPath
        guard let walker = FileManager.default.enumerator(atPath: root) else { return [] }
        return Set(walker.allObjects.compactMap { $0 as? String })
    }

    /// The size of the text drawn now: the file list's rows, tiles or columns (every pane must agree, else 0), or the sidebar's rows.
    private func textSizeDrawn(_ sidebar: Bool) -> CGFloat {
        func size(_ v: NSView) -> CGFloat? {
            if v.isHidden || v.visibleRect.isEmpty { return nil }
            if let c = v as? NameCellView { return c.name.font?.pointSize }
            if let c = v as? SidebarCell { return c.name.font?.pointSize }
            // The names under thumbnails are 1 pt smaller.
            if let c = v as? ThumbTile {
                return (c.subviews.lazy.compactMap { $0 as? NSTextField }.first?.font?.pointSize).map { $0 == 10 ? min(11, Theme.listSize) : $0 + 1 }
            }
            return v.subviews.lazy.compactMap(size).first
        }
        let all = sidebar ? [size(wc.sidebar.outline) ?? 0] : wc.panes.compactMap { size($0.fileView.root) }
        return Set(all).count == 1 ? all[0] : 0
    }

    /// The rows on screen have been laid out and drawn since their size changed.
    private var textDrawn: Bool {
        func done(_ v: NSView) -> Bool {
            if v.isHidden || v.visibleRect.isEmpty { return true }
            return !v.needsLayout && !v.needsDisplay && v.subviews.allSatisfy(done)
        }
        return done(wc.sidebar.outline) && wc.panes.allSatisfy { done($0.fileView.root) }
    }

    /// The row that must stay where it is: the selected one on screen, else the first; and how far under the list's top it is
    /// (its middle, or the top edge for the first row). `end`: it is the last one in full view, where a pane whose head grows holds it.
    private func textPlace(_ p: PaneController) -> (row: Int, y: Double, end: Bool) {
        guard let table = (p.fileView as? ListView)?.outline ?? (p.fileView as? ColumnsView)?.qaTables.first,
              let clip = table.enclosingScrollView?.contentView else { return (0, 0, false) }
        let top = clip.bounds.minY + clip.contentInsets.top
        // A list that fits, or is at its top, has nowhere to go: its first row is its place.
        if table.frame.height <= clip.bounds.height - clip.contentInsets.top || top <= 0 { return (0, 0, false) }
        let rows = table.rows(in: NSRect(x: 0, y: top + 1, width: 1, height: max(1, clip.bounds.height - clip.contentInsets.top - 1)))
        if let r = Range(rows), let i = table.selectedRowIndexes.first(where: { r.contains($0) }) {
            let r = table.rect(ofRow: i)
            return (i, Double(r.midY - top), r.maxY >= clip.bounds.maxY - 1.5)
        }
        return (rows.location, 0, false)
    }

    private func record(_ step: [String: Any], ok: Bool = true, _ extra: [String: Any] = [:]) {
        var r: [String: Any] = ["op": step["op"] ?? "", "label": step["label"] ?? "", "ok": ok]
        for (k, v) in extra { r[k] = v }
        if !ok { failures += 1 }
        records.append(r)
        writeReport()
    }

    private func writeReport() {
        let report: [String: Any] = ["steps": records, "failures": failures, "launch_ms": AppDelegate.shared.launchMilliseconds]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: out.appendingPathComponent("report.json"))
        }
    }

    /// Where a background thread read the settings (bug 59), once for each place.
    private static var backgroundReads = Set<String>()
    private static let backgroundLock = NSLock()

    static func noteBackgroundRead() {
        let calls = Thread.callStackSymbols.dropFirst(2).prefix(4).map { line in
            line.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).joined(separator: " ")
        }
        backgroundLock.withLock { _ = backgroundReads.insert(calls.joined(separator: " < ")) }
    }

    private func finish() {
        let reads = Self.backgroundLock.withLock { Self.backgroundReads.sorted() }
        if !reads.isEmpty { record(["op": "settingsThread", "label": "the settings are read on the main thread only"], ok: false, ["reads": reads]) }
        writeReport()
        QAHarness.isRunning = false
        if ProcessInfo.processInfo.environment["FILEE_QA_KEEP_OPEN"] != "1" { NSApp.terminate(nil) }
    }

    /// Runs the item with this title (in submenus too), as a click in the open menu does. Nil title: nothing picked.
    @discardableResult
    /// "Group By > Size" picks Size inside the Group By submenu only (Sort By has a Size too).
    private func pick(_ menu: NSMenu, _ title: String?) -> Bool {
        guard let title else { return true }
        menu.update()
        if let r = title.range(of: " > ") {
            let parent = String(title[..<r.lowerBound]), rest = String(title[r.upperBound...])
            for item in menu.items {
                if item.title == parent, let sub = item.submenu, pick(sub, rest) { return true }
                if let sub = item.submenu, item.title != parent, pick(sub, title) { return true }
            }
            return false
        }
        for (i, item) in menu.items.enumerated() {
            if item.title == title, item.isEnabled, item.submenu == nil {
                menu.performActionForItem(at: i)
                return true
            }
            if let sub = item.submenu, pick(sub, title) { return true }
        }
        return false
    }

    /// A menu drawn off screen (`menuPicture`) in light and dark: <name>-light.png, -dark.png.
    private func shootMenu(_ menu: NSMenu, _ name: String) {
        for look in ["light", "dark"] {
            let view = Self.menuPicture(menu, dark: look == "dark")
            let scale: CGFloat = 2
            if let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale),
                                          pixelsHigh: Int(view.bounds.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                          hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
                rep.size = view.bounds.size
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("\(name)-\(look).png"))
            }
        }
    }

    private func names(_ items: [FileItem]) -> [String] { items.map(\.name) }

    /// Every item title in a menu, including submenus (Copy As, Naming, Tools, New, Open With…).
    /// The titles a person sees: hidden items left out, submenus included.
    private func menuItem(_ title: String, in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items {
            if item.title == title { return item }
            if let sub = item.submenu, let found = menuItem(title, in: sub) { return found }
        }
        return nil
    }

    /// A menu item's key as the key map writes it ("shift+cmd+p"), "" without one.
    private func shortcut(_ item: NSMenuItem) -> String {
        guard !item.keyEquivalent.isEmpty else { return "" }
        let m = item.keyEquivalentModifierMask
        var s = ""
        if m.contains(.control) { s += "ctrl+" }
        if m.contains(.shift) || item.keyEquivalent != item.keyEquivalent.lowercased() { s += "shift+" }
        if m.contains(.option) { s += "alt+" }
        if m.contains(.command) { s += "cmd+" }
        return s + item.keyEquivalent.lowercased()
    }

    private func visibleTitles(_ menu: NSMenu) -> [String] {
        menu.items.filter { !$0.isHidden && !$0.isSeparatorItem }.flatMap { item -> [String] in
            [item.title] + (item.submenu.map(visibleTitles) ?? [])
        }
    }

    /// After a click that navigates: the active pane's listing, now, so the next step sees it.
    private func p0Load() { wc.activePane.folderModel.load(sync: true) }

    private func menuTitles(_ menu: NSMenu) -> [String] {
        menu.items.flatMap { item -> [String] in
            var titles = [item.title]
            if let sub = item.submenu { titles += menuTitles(sub) }
            return titles
        }
    }

    /// A window's corner answer: the 3 px square mask, none (AppKit's rounded shape), or no override at all where
    /// the macOS isn't tested (the round fallback).
    private func cornersAsExpected(_ w: NSWindow, square: Bool) -> Bool {
        guard WindowCorners.installed else { return !WindowCorners.overrides(w) }
        guard WindowCorners.overrides(w) else { return false }
        let mask = w.perform(WindowCorners.maskSelector)?.takeUnretainedValue() as? NSImage
        return square ? mask?.size == NSSize(width: 3, height: 3) : mask == nil
    }

    /// A right-click menu, built as a right-click builds it: "menu" is "selection" (the pane's selected items: a file, a
    /// folder, several), "empty" (the empty area), "folder" (a path crumb's menu for the pane's folder), "tab" (the
    /// active tab), "sidebar" ("row" in "section"), "drive" (the drive bar's "name", else its first drive) or
    /// "header" (the list's group header "title", while grouped).
    private func qaContextMenu(_ step: [String: Any]) -> NSMenu? {
        let p = pane(step)
        switch step["menu"] as? String ?? "selection" {
        case "selection": return wc.contextMenu(for: p.selectedItems, in: p)
        case "empty": return wc.contextMenu(for: [], in: p)
        case "folder": return wc.folderMenu(p.path, in: p)
        case "tab": return p.tabMenu(p.activeTab)
        case "sidebar": return wc.sidebar.qaMenu(step["row"] as? String ?? "", in: step["section"] as? String ?? "Locations")
        case "drive":
            guard let name = step["drive"] as? String ?? step["name"] as? String ?? p.driveBar.drives.first?.name else { return nil }
            return p.driveBar.qaMenu(name)
        case "header": return (p.fileView as? ListView)?.qaHeaderMenu(step["title"] as? String ?? "")
        default: return nil
        }
    }

    /// The items of a right-click menu and its submenus, without the menus that bring their own icons (Share's
    /// services, Open With's apps, filled as they open).
    private func qaMenuItems(_ menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { item -> [NSMenuItem] in
            guard let sub = item.submenu, item.tag != ShareMenu.tag, !(sub is OpenWithMenu) else { return [item] }
            return [item] + qaMenuItems(sub)
        }
    }

    /// A menu as a picture (the menuShot op): a row per item with its own image (a template tinted like a menu's
    /// text) and title, its check mark, submenus indented under their item, separators as lines, on the menu's
    /// background in light or dark. Choice lists (no icons) and Open With (filled when it opens) show as they are.
    static func menuPicture(_ menu: NSMenu, dark: Bool) -> NSView {
        var rows: [(item: NSMenuItem, level: Int)] = []
        func walk(_ m: NSMenu, _ level: Int) {
            for it in m.items where !it.isHidden {
                rows.append((it, level))
                if let sub = it.submenu, !(sub is OpenWithMenu), it.tag != ShareMenu.tag, level < 2 { walk(sub, level + 1) }
            }
        }
        walk(menu, 0)
        let rowH: CGFloat = 24, sepH: CGFloat = 11, width: CGFloat = 340, pad: CGFloat = 8
        let subH: CGFloat = 14
        func hasSubtitle(_ it: NSMenuItem) -> Bool { !(it.subtitle ?? "").isEmpty }
        let height = rows.reduce(pad * 2) { $0 + ($1.item.isSeparatorItem ? sepH : rowH + (hasSubtitle($1.item) ? subH : 0)) }
        let view = FlippedView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.wantsLayer = true
        view.appearance?.performAsCurrentDrawingAppearance {
            view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            view.layer?.cornerRadius = 10
        }
        var y = pad
        for (it, level) in rows {
            let x = 12 + CGFloat(level) * 18
            if it.isSeparatorItem {
                let line = NSBox(frame: NSRect(x: x, y: y + 5, width: width - x - 12, height: 1))
                line.boxType = .separator
                view.addSubview(line)
                y += sepH
                continue
            }
            if it.state == .on {
                let check = NSTextField(labelWithString: "✓")
                check.frame = NSRect(x: x - 12, y: y + 3, width: 12, height: 18)
                view.addSubview(check)
            }
            if let img = it.image {
                let iv = NSImageView(frame: NSRect(x: x + 2, y: y + 4, width: 16, height: 16))
                iv.image = img
                iv.contentTintColor = it.isEnabled ? .labelColor : .tertiaryLabelColor
                view.addSubview(iv)
            }
            let label = NSTextField(labelWithString: it.title + (it.submenu != nil ? "  ›" : ""))
            label.font = .menuFont(ofSize: 0)
            label.textColor = it.isEnabled ? .labelColor : .tertiaryLabelColor
            label.frame = NSRect(x: x + 26, y: y + 3, width: width - x - 34, height: 18)
            label.lineBreakMode = .byTruncatingTail
            view.addSubview(label)
            y += rowH
            if hasSubtitle(it) {
                let sub = NSTextField(labelWithString: it.subtitle ?? "")
                sub.font = .menuFont(ofSize: NSFont.smallSystemFontSize)
                sub.textColor = .secondaryLabelColor
                sub.frame = NSRect(x: x + 26, y: y - 4, width: width - x - 34, height: 15)
                sub.lineBreakMode = .byTruncatingTail
                view.addSubview(sub)
                y += subH
            }
        }
        view.layoutSubtreeIfNeeded()
        return view
    }

    /// Every item of a menu and its submenus.
    private func allItems(_ menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { [$0] + ($0.submenu.map(allItems) ?? []) }
    }

    /// A gray copy of an image at a fixed size, for comparing 2 renderings.
    private func grayPixels(_ cg: CGImage, side: Int = 128) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: side * side)
        px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return px
    }

    // MARK: Steps

    private func run(_ step: [String: Any], done: @escaping () -> Void) {
        let op = step["op"] as? String ?? ""
        switch op {
        case "archive":
            // Only fixtures are written. External opening stops at the locked-copy preparation step.
            let p = pane(step)
            let cache = ArchiveCache.shared
            wc.activate(pane: p.index)
            let action = step["action"] as? String ?? "check"
            if action == "wait" {
                let deadline = Date().addingTimeInterval(20)
                func poll() {
                    if p.tab.archiveOpening == nil || Date() >= deadline {
                        p.folderModel.load(sync: true)
                        self.record(step, ok: p.tab.archiveOpening == nil, ["path": cache.displayPath(p.path)])
                        done()
                    } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: poll) }
                }
                poll()
                return
            }
            var ok = true
            switch action {
            case "cacheMark": archiveCacheBefore = archiveCacheFiles()
            case "cacheUnchanged": ok = archiveCacheBefore == archiveCacheFiles()
            case "check":
                let display = cache.displayPath(p.path)
                if let expected = step["path"] as? String { ok = ok && display == canonicalFolder(expected) }
                if let expected = step["bar"] as? String {
                    ok = ok && !p.archiveBar.isHidden && p.archiveBar.text.stringValue == expected
                    ok = ok && p.archiveBar.extractButton.title == "Extract All"
                    p.archiveBar.layoutSubtreeIfNeeded()
                    ok = ok && p.archiveBar.extractButton.frame.minX >= 0
                        && p.archiveBar.extractButton.frame.maxX <= p.archiveBar.bounds.width
                }
                if let expected = step["tab"] as? String { ok = ok && p.tabStrip.titles[p.activeTab] == expected }
                if let expected = step["contains"] as? [String] { ok = ok && expected.allSatisfy(names(p.folderModel.visible).contains) }
                if let expected = step["selected"] as? [String] { ok = ok && names(p.selectedItems) == expected }
                if let expected = step["fileText"] as? [String: String] {
                    for (name, text) in expected {
                        ok = ok && (try? String(contentsOfFile: (p.path as NSString).appendingPathComponent(name), encoding: .utf8)) == text
                    }
                }
                if let expected = step["inside"] as? Bool { ok = ok && cache.isInside(p.path) == expected }
                if step["noTemporaryPaths"] as? Bool == true {
                    let text = [p.pathField.stringValue, p.tabStrip.toolTip ?? "", wc.window?.title ?? "", wc.statusBar.left.stringValue].joined(separator: "\n")
                    ok = ok && !text.contains("filee-archives")
                }
            case "refuse", "directRename", "drop":
                let before = archiveSnapshot(p.path)
                let undoBefore = OperationCenter.shared.undoStack.undo.count
                if action == "refuse" {
                    let command = step["id"] as? String ?? ""
                    ok = !wc.canRun(command)
                    _ = wc.perform(command)
                    ok = ok && (wc.qaLastMessage ?? "").contains("read-only here")
                } else if action == "directRename" {
                    guard let item = p.selectedItems.first else { record(step, ok: false); done(); return }
                    ok = OperationCenter.shared.rename(item.path, to: "must-not-change.txt") == nil
                        && (wc.qaLastMessage ?? "").contains("read-only here")
                } else {
                    let urls = (step["paths"] as? [String] ?? []).map { URL(fileURLWithPath: $0) }
                    ok = !wc.drop(urls: urls, into: p.path, copy: true)
                }
                ok = ok && before == archiveSnapshot(p.path) && undoBefore == OperationCenter.shared.undoStack.undo.count
            case "crumb":
                let title = step["title"] as? String
                if let folder = PathCrumbs.crumbs(for: p.path).last(where: { $0.title == title })?.path { p.crumbs.onGo?(folder) } else { ok = false }
            case "extractBar":
                ok = !p.archiveBar.isHidden
                p.archiveBar.extractButton.performClick(nil)
            case "openCopy":
                guard let item = p.selectedItems.first else { record(step, ok: false); done(); return }
                if let urls = ArchiveUI.externalURLs([item.path], window: wc), let url = urls.first {
                    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
                    let mode = (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? -1
                    ok = url.path != item.path && url.lastPathComponent == item.name && mode >= 0 && mode & 0o222 == 0
                    if let expected = step["quarantine"] as? String {
                        let n = getxattr(url.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW)
                        var value = Data(count: max(0, n))
                        let got = value.withUnsafeMutableBytes { getxattr(url.path, "com.apple.quarantine", $0.baseAddress, max(0, n), 0, XATTR_NOFOLLOW) }
                        ok = ok && got == n && n >= 0 && value == Data(expected.utf8)
                    }
                } else { ok = false }
            case "quarantine":
                guard let path = step["path"] as? String, let expected = step["value"] as? String else {
                    record(step, ok: false); done(); return
                }
                let n = getxattr(path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW)
                var value = Data(count: max(0, n))
                let got = value.withUnsafeMutableBytes { getxattr(path, "com.apple.quarantine", $0.baseAddress, max(0, n), 0, XATTR_NOFOLLOW) }
                ok = got == n && n >= 0 && value == Data(expected.utf8)
            case "state":
                AppDelegate.shared.saveState()
                let url = AppDelegate.shared.config.home.appendingPathComponent("state.json")
                let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                ok = !text.isEmpty && !text.contains("filee-archives")
            case "replace":
                if let source = step["source"] as? String, let target = step["path"] as? String,
                   (source as NSString).deletingLastPathComponent == (target as NSString).deletingLastPathComponent {
                    do { try Data(contentsOf: URL(fileURLWithPath: source)).write(to: URL(fileURLWithPath: target)) }
                    catch { ok = false }
                } else { ok = false }
            case "cancel":
                if let zip = step["path"] as? String {
                    p.openArchive(zip)
                    p.navigate(to: (zip as NSString).deletingLastPathComponent)
                } else { ok = false }
            default: ok = false
            }
            record(step, ok: ok, ["path": cache.displayPath(p.path), "bar": p.archiveBar.text.stringValue])
            done()

        case "navigate":
            let p = pane(step)
            wc.activate(pane: p.index)
            p.navigate(to: (step["path"] as? String ?? "~").expandingHome)
            p.folderModel.load(sync: true)
            p.focusContent()
            record(step, ["path": p.path])
            done()

        case "window":
            // The worst-case pass: the window at another size (the Prompter, the portrait Dell). It stays not resizable.
            guard let w = wc.window else { record(step, ok: false); done(); return }
            let size = NSSize(width: step["width"] as? Double ?? 1400, height: step["height"] as? Double ?? 900)
            w.setFrame(NSRect(origin: w.frame.origin, size: size), display: true)
            wc.layoutAll()
            w.contentView?.layoutSubtreeIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self.record(step, ok: w.frame.size == size, ["frame": NSStringFromRect(w.frame)])
                done()
            }

        case "theme":
            // "light" or "dark", set in the step: a snapshot never takes the system appearance by accident.
            // "quiet": true switches without the "Dark theme" message, so a message already up stays (the pill's own test).
            AppDelegate.shared.setTheme(step["theme"] as? String ?? "light", announce: step["quiet"] as? Bool != true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self.record(step, ok: AppDelegate.shared.isDark == (step["theme"] as? String == "dark"))
                done()
            }

        case "query":
            // A filter query set directly: text the QA key path can't type (accents, NFC against NFD names).
            let p = pane(step)
            p.folderModel.query = step["text"] as? String ?? ""
            record(step, ["visible": names(p.folderModel.visible)])
            done()

        case "measureOpen":
            // Open a folder to rows on screen: navigate, list, build the view, lay out and draw the visible rows.
            let p = pane(step)
            wc.activate(pane: p.index)
            let start = ProcessInfo.processInfo.systemUptime
            // navigate lists a folder it hasn't loaded on the calling thread (load(sync:)): no second listing here.
            p.navigate(to: (step["path"] as? String ?? "~").expandingHome)
            p.container.layoutSubtreeIfNeeded()
            p.container.displayIfNeeded()
            let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
            // 0: no budget (JSON has no infinity).
            let budget = step["budgetMs"] as? Double ?? 0
            record(step, ok: budget == 0 || ms < budget, ["items": p.folderModel.items.count, "open_ms": ms.rounded(), "budget_ms": budget])
            done()

        case "measureScroll":
            // Scroll the list from the top to the end, 1 page per frame, and time each page (layout, row views, draw).
            let p = pane(step)
            guard let list = p.fileView as? ListView else { record(step, ok: false, ["error": "not the list view"]); done(); return }
            let outline = list.outline
            // "rowsPerFrame": a flick moves a few rows per frame; without it, every frame jumps a whole page (the scroller drag).
            let page = max(1, Int(list.scroll.contentSize.height / max(1, outline.rowHeight)))
            let perFrame = step["rowsPerFrame"] as? Int ?? page
            let pages = min(step["pages"] as? Int ?? 200, max(1, outline.numberOfRows / perFrame))
            var times: [Double] = []
            let clip = list.scroll.contentView
            for i in 1...pages {
                let t = ProcessInfo.processInfo.systemUptime
                let y = perFrame == page ? CGFloat(i * outline.numberOfRows / pages) * outline.rowHeight
                                         : CGFloat(i * perFrame) * outline.rowHeight
                clip.scroll(to: NSPoint(x: 0, y: min(y, max(0, outline.frame.height - clip.bounds.height))))
                list.scroll.reflectScrolledClipView(clip)
                list.scroll.layoutSubtreeIfNeeded()
                list.scroll.displayIfNeeded()
                times.append((ProcessInfo.processInfo.systemUptime - t) * 1000)
            }
            times.sort()
            let p50 = times[times.count / 2], p95 = times[min(times.count - 1, Int(Double(times.count) * 0.95))], worst = times.last ?? 0
            let budget = step["budgetMs"] as? Double ?? 0
            outline.scrollRowToVisible(0)
            record(step, ok: budget == 0 || p95 < budget, ["rows": outline.numberOfRows, "pages": pages, "rows_per_frame": perFrame, "p50_ms": (p50 * 10).rounded() / 10,
                                           "p95_ms": (p95 * 10).rounded() / 10, "max_ms": (worst * 10).rounded() / 10, "budget_ms": budget])
            done()

        case "url":
            // A filee:// URL straight into the router (agent interface), without LaunchServices.
            if let u = URL(string: step["url"] as? String ?? "") { AppDelegate.shared.route(u) }
            record(step, ["path": wc.activePane.path])
            done()

        case "revealPath":
            // Simulates a real OS-triggered reveal (Finder's "Reveal in Filee", or any app handing Filee
            // a path) — calls AppDelegate.reveal(_:) directly, the way application(_:open:) does, bypassing
            // the filee:// router entirely (the "url" op above is the CLI's own path, a different test).
            if let path = step["path"] as? String {
                AppDelegate.shared.reveal(URL(fileURLWithPath: path.expandingHome), front: true)
            }
            record(step)
            done()

        case "revealPaths":
            // Several paths at once (Finder's "Reveal in Filee" on a multi-file selection) —
            // calls AppDelegate.revealAll(_:) directly, the way application(_:open:) does with several URLs.
            if let paths = step["paths"] as? [String] {
                AppDelegate.shared.revealAll(paths.map { URL(fileURLWithPath: $0.expandingHome) }, front: true)
            }
            record(step)
            done()

        case "infoClose":
            InfoPanel.shared.close()
            record(step)
            done()

        case "command":
            // "pauseMs": a pause before each item a slow step copies (undo between 2 disks), so later steps find it running.
            // "groupsNow": the list's groups the moment the command returns.
            OperationCenter.shared.qaPauseBeforeItem = (step["pauseMs"] as? Double ?? 0) / 1000
            var ok = wc.perform(step["id"] as? String ?? "", args: step["args"] as? String)
            OperationCenter.shared.qaPauseBeforeItem = 0
            let groups = (pane(step).fileView as? ListView)?.qaGroups ?? []
            if let want = step["groupsNow"] as? [String] { ok = ok && groups == want }
            record(step, ok: ok, step["groupsNow"] == nil ? [:] : ["groupsNow": groups])
            done()

        case "newFolderWith":
            // New Folder with Selection for "paths" in "into", as from search results on another disk. "pauseMs" before each.
            OperationCenter.shared.qaPauseBeforeItem = (step["pauseMs"] as? Double ?? 0) / 1000
            var made = ""
            OperationCenter.shared.newFolder(in: step["into"] as? String ?? "", moving: step["paths"] as? [String] ?? []) { path, _ in made = path }
            OperationCenter.shared.qaPauseBeforeItem = 0
            // Between 2 disks the folder isn't there yet: the main thread didn't wait for it.
            record(step, ok: made.isEmpty == (step["later"] as? Bool ?? false), ["made": made])
            done()

        case "key":
            // "cmd+5", "enter", "tab", "down": through the key map, then the first responder, like a real key.
            let keys = (step["keys"] as? String ?? "").split(separator: " ").map(String.init)
            for k in keys { sendKey(k) }
            record(step, ["keys": keys])
            done()

        case "type":
            let text = step["text"] as? String ?? ""
            for ch in text { sendKey(String(ch)) }
            record(step, ["text": text])
            done()

        case "select":
            let p = pane(step)
            // Search results come from many folders: a name is looked up among them.
            let want = (step["names"] as? [String] ?? []).map { name in
                p.folderModel.isSearch ? (p.folderModel.visible.first { $0.name == name }?.path ?? name)
                    : (p.targetFolder as NSString).appendingPathComponent(name)
            }
            p.fileView.select(paths: want, scroll: true)
            p.focusContent()
            record(step, ok: p.selectedItems.count == want.count, ["selected": names(p.selectedItems)])
            done()

        case "selectAll":
            let p = pane(step)
            p.focusContent()
            wc.perform("selectAll")
            record(step, ["count": p.selectedItems.count])
            done()

        case "wait":
            let ms = step["ms"] as? Double ?? 300
            DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000) {
                self.record(step)
                done()
            }

        case "noTrash":
            // Items in "folder" act as if their volume had no Trash; "confirm" answers the delete question.
            let ops = OperationCenter.shared
            ops.qaNoTrashFolders = (step["folder"] as? String).map { [canonicalFolder($0.expandingHome)] } ?? []
            ops.qaConfirmDelete = step["confirm"] as? Bool
            record(step)
            done()

        case "mainMenu":
            // A menu of the menu bar ("menu": "File"), updated as when it opens: "has" and "lacks" are visible titles,
            // "enabled" titles must be enabled. "keys": title -> shortcut ("cmd+k") the item shows.
            // "shot" draws the items as a list in light and dark.
            guard let menu = NSApp.mainMenu?.item(withTitle: step["menu"] as? String ?? "")?.submenu else {
                record(step, ok: false, ["error": "no such menu"])
                done()
                return
            }
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
            let shown = visibleTitles(menu)
            var ok = (step["has"] as? [String] ?? []).allSatisfy(shown.contains)
                && !(step["lacks"] as? [String] ?? []).contains(where: shown.contains)
            for title in step["enabled"] as? [String] ?? [] {
                ok = ok && menu.items.contains { $0.title == title && !$0.isHidden && $0.isEnabled }
            }
            var keys: [String: String] = [:]
            for (title, want) in step["keys"] as? [String: String] ?? [:] {
                let got = menuItem(title, in: menu).map(shortcut) ?? "missing"
                keys[title] = got
                ok = ok && got == want
            }
            record(step, ok: ok, ["items": shown, "keys": keys])
            done()

        case "alertShot":
            // A question drawn without being shown (QA never brings Filee forward), in light and dark:
            // "kind" deleteNow (the selection) or connect. "defaultButton": the title Return presses.
            let alert: NSAlert
            switch step["kind"] as? String {
            case "connect": alert = ConnectToServer.shared.make(address: step["address"] as? String ?? "")
            case "quit": alert = SafetyAlert.quit(OperationCenter.shared.snapshots())
            case "eject": alert = SafetyAlert.eject(OperationCenter.shared.snapshots(), name: step["volume"] as? String ?? "DJ_SSD")
            default: alert = DeleteNowAlert.make(pane(step).selectedItems.map(\.path))
            }
            alert.layout()
            let name = step["name"] as? String ?? "alert-\(index)"
            if let v = alert.window.contentView {
                for (suffix, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                    alert.window.appearance = NSAppearance(named: look)
                    v.layoutSubtreeIfNeeded()
                    v.display()
                    screenshot("\(name)-\(suffix)", of: v, background: .windowBackgroundColor)
                }
            }
            let def = DeleteNowAlert.defaultButtonTitle(alert)
            let ok = (step["defaultButton"] as? String).map { $0 == def } ?? true
            record(step, ok: ok, ["defaultButton": def as Any, "title": alert.messageText, "buttons": alert.buttons.map(\.title)])
            done()

        case "connectServer":
            // Connect to Server's address, as typed and Connect pressed: checked and remembered, never mounted.
            let c = ConnectToServer.shared
            c.qaDryRun = true
            let ok = c.connect(step["address"] as? String ?? "", in: wc)
            let want = step["accepted"] as? Bool ?? true
            let recent = AppDelegate.shared.state.recentServers
            var pass = ok == want
            if let first = step["recentFirst"] as? String { pass = pass && recent.first == first }
            if let lacks = step["recentLacks"] as? String { pass = pass && !recent.contains { $0.contains(lacks) } }
            record(step, ok: pass, ["accepted": ok, "recent": recent, "mounted": c.qaLastURL as Any])
            done()

        case "startTransfer":
            // A copy or move started as a paste or drop would ("mode" copy or move, "paths", "into"), each item
            // after "pauseMs", so the next steps find it running. Doesn't wait for it.
            let ops = OperationCenter.shared
            // "corruptCopy": a byte of each copy changes before it's verified (SPEC 5.9), so the check must fail.
            ops.qaPauseBeforeItem = (step["pauseMs"] as? Double ?? 0) / 1000
            ops.qaCorruptCopy = step["corruptCopy"] as? Bool ?? false
            let mode: Transfer.Mode = step["mode"] as? String == "move" ? .move : .copy
            ops.transfer(mode, step["paths"] as? [String] ?? [], into: (step["into"] as? String ?? "").expandingHome)
            ops.qaPauseBeforeItem = 0
            ops.qaCorruptCopy = false
            record(step, ok: !ops.running.isEmpty)
            done()

        case "volumeGone":
            // As if the disk at "path" was ejected outside Filee (SPEC 5.6): macOS's own notification, nothing unmounted.
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didUnmountNotification, object: nil, userInfo: [
                NSWorkspace.volumeURLUserInfoKey: URL(fileURLWithPath: (step["path"] as? String ?? "").expandingHome),
            ])
            record(step)
            done()

        case "waitTransfers":
            // Until no copy or move runs (at most "ms", default 10 s).
            let limit = Date().addingTimeInterval((step["ms"] as? Double ?? 10000) / 1000)
            func poll() {
                if OperationCenter.shared.running.isEmpty || Date() > limit {
                    record(step, ok: OperationCenter.shared.running.isEmpty)
                    done()
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: poll)
                }
            }
            poll()

        case "safety":
            // SPEC 5.6, as it stands: "running" transfers, "journalFiles" in run/journal, "wouldQuit" (a quit that
            // waited went through), "ejected" (an eject that waited went through), "recoveries" rows shown.
            let ops = OperationCenter.shared
            let files = ((try? FileManager.default.contentsOfDirectory(atPath: ops.journal.folder.path)) ?? []).sorted()
            let rows = wc.transfers.qaRecoveries
            var seen: [String: Any] = ["running": ops.running.count, "journalFiles": files, "wouldQuit": AppDelegate.shared.qaWouldQuit,
                                       "ejected": qaEjected, "recoveries": rows.map { r -> [String: Any] in ["title": r.title, "detail": r.detail, "buttons": r.buttons] }]
            var ok = true
            if let n = step["running"] as? Int { ok = ok && ops.running.count == n }
            if let n = step["journalFiles"] as? Int { ok = ok && files.count == n }
            if let b = step["wouldQuit"] as? Bool { ok = ok && AppDelegate.shared.qaWouldQuit == b }
            if let b = step["ejected"] as? Bool { ok = ok && qaEjected == b }
            if let n = step["recoveries"] as? Int { ok = ok && rows.count == n }
            if let text = step["detailContains"] as? String { ok = ok && rows.contains { $0.detail.contains(text) } }
            if let want = step["buttons"] as? [String] { ok = ok && rows.first?.buttons == want }
            if let text = step["journalContains"] as? String {
                let all = files.compactMap { try? String(contentsOfFile: (ops.journal.folder.path as NSString).appendingPathComponent($0), encoding: .utf8) }
                ok = ok && all.contains { $0.contains(text) }
            }
            seen["checked"] = step["label"] ?? ""
            record(step, ok: ok, seen)
            done()

        case "quitAsk":
            // Quit while transfers run, answered "wait", "cancel" or "keep" without the dialog. QA never quits:
            // `safety` reads wouldQuit once they've stopped. "reply": now, cancel (Filee stays for now).
            let answer = OperationCenter.WaitAnswer(rawValue: step["answer"] as? String ?? "") ?? .keep
            AppDelegate.shared.qaWouldQuit = false
            let reply = AppDelegate.shared.quitDecision(qaAnswer: answer)
            let got = reply == .terminateNow ? "now" : "cancel"
            record(step, ok: (step["reply"] as? String).map { $0 == got } ?? true, ["reply": got])
            done()

        case "ejectAsk":
            // An eject of the volume at "root" (any folder stands for a volume here: QA never ejects), answered
            // "wait", "cancel" or "keep". `safety` reads ejected once it would have gone ahead.
            qaEjected = false
            let root = (step["root"] as? String ?? "").expandingHome
            OperationCenter.shared.whenSafeToEject(root, name: (root as NSString).lastPathComponent,
                                                   qaAnswer: OperationCenter.WaitAnswer(rawValue: step["answer"] as? String ?? "")) { [weak self] in
                self?.qaEjected = true
            }
            record(step, ok: true, ["ejectedAtOnce": qaEjected])
            done()

        case "recovery":
            // Clicks a recovery row's button ("press": Resume, Remove Partial Copy, Forget or Later) on the row
            // at "index" (default 0).
            let rows = wc.transfers.qaRecoveries
            let i = step["index"] as? Int ?? 0
            guard i < rows.count, let press = step["press"] as? String else {
                record(step, ok: step["press"] == nil, ["rows": rows.count])
                done()
                return
            }
            let ok = wc.transfers.qaPress(recovery: rows[i].id, press)
            record(step, ok: ok, ["pressed": press, "title": rows[i].title, "detail": rows[i].detail])
            done()

        case "queue":
            // The transfer queue (SPEC 5.7). First what to do, then what to check, on the active window's panel:
            // "disks" {folder: name} makes folders stand for other disks; "press" clicks the queue's button on row
            // "row" (default 0); "header" clicks Queue, History, Pause All, Resume All or Clear History; "retry"
            // clicks Retry on History row n; "move" [row, to] reorders. Checks: "jobs", "states" (queue order),
            // "rows" (count), "titles"/"details"/"actions" (prefix match per row), "history" (count), "historyTitle"
            // (first row contains), "headerShown", "tabs", "showingHistory", "pauseAll", "resumeAll", "menu" (titles of
            // row 0's right-click menu).
            let ops = OperationCenter.shared
            let panel = wc.transfers
            if let d = step["disks"] as? [String: String] {
                ops.qaDisks = Dictionary(uniqueKeysWithValues: d.map { ($0.key.expandingHome, $0.value) })
            }
            var pressed: Any = NSNull()
            var ok = true
            if let press = step["press"] as? String {
                let got = panel.qaPressAction(row: step["row"] as? Int ?? 0)
                ok = ok && got == press
                pressed = got as Any
            }
            if let h = step["header"] as? String { ok = ok && panel.qaPressHeader(h) }
            if let n = step["retry"] as? Int { ok = ok && panel.qaPressHistoryRetry(n) }
            // "cancel": the ✕ of job n.
            if let n = step["cancel"] as? Int { if n < ops.jobs.count { ops.cancelJob(ops.jobs[n].id) } else { ok = false } }
            if let m = step["move"] as? [Int], m.count == 2, m[0] < ops.jobs.count { ops.moveJob(ops.jobs[m[0]].id, to: m[1]) }
            // "awayRow": job 0's row goes to another window's panel, as when its own window is closed and Show in Filee
            // is chosen. "awayText": how that row ended (contains).
            if step["awayRow"] as? Bool == true {
                if let job = ops.jobs.first {
                    let away = TransferPanel()
                    queueAway = away
                    ops.showRow(of: job, in: away)
                    panel.finish(job.transfer, .done, text: "Shown in another window")
                } else { ok = false }
            }
            if let t = step["awayText"] as? String { ok = ok && (queueAway?.qaLastFinishedText?.contains(t) ?? false) }
            let rows = panel.qaRows
            let hist = panel.qaHistoryRows
            let header = panel.qaHeader
            let states = ops.jobs.map(\.state.rawValue)
            let menu = ops.jobs.first.flatMap { ops.menu(for: $0) }?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
            func prefixes(_ want: [String]?, _ got: [String]) -> Bool {
                guard let want else { return true }
                return want.count <= got.count && zip(want, got).allSatisfy { $1.hasPrefix($0) || $1.contains($0) }
            }
            if let n = step["jobs"] as? Int { ok = ok && ops.jobs.count == n }
            // "alive": the jobs still in memory, ended ones too.
            let alive = TransferJob.qaAlive.allObjects.count
            if let n = step["alive"] as? Int { ok = ok && alive == n }
            if let want = step["states"] as? [String] { ok = ok && states == want }
            if let n = step["rows"] as? Int { ok = ok && rows.count == n }
            ok = ok && prefixes(step["titles"] as? [String], rows.map { $0.title })
            // "anyTitle": 1 of the rows has it, wherever it is (failed rows from before stay above).
            if let t = step["anyTitle"] as? String { ok = ok && rows.contains { $0.title.contains(t) } }
            ok = ok && prefixes(step["details"] as? [String], rows.map { $0.detail })
            if let want = step["actions"] as? [String] { ok = ok && want == rows.map { $0.action ?? "" } }
            // "looks": "failed", "empty" or "filled" per row (TransferPanel.qaLooks).
            let looks = panel.qaLooks
            if let want = step["looks"] as? [String] { ok = ok && want == looks }
            if let n = step["history"] as? Int { ok = ok && ops.history.entries.count == n }
            // "historyBytes": the last transfer's bytes. "workedStill": the 1st job has worked no longer
            // than at the queue step before (it was paused all along).
            if let n = step["historyBytes"] as? Int { ok = ok && ops.history.entries.first?.bytes == Int64(n) }
            let worked = ops.jobs.first?.elapsed ?? 0
            if step["workedStill"] as? Bool == true { ok = ok && worked > 0 && worked - queueWorked < 0.05 }
            queueWorked = worked
            if let t = step["historyTitle"] as? String { ok = ok && (hist.first?.title.contains(t) ?? false) }
            if let b = step["historyRetry"] as? Bool { ok = ok && (hist.first?.retry ?? false) == b }
            for key in ["headerShown", "showingHistory", "pauseAll", "resumeAll", "clearHistory"] {
                let k = key == "headerShown" ? "shown" : key == "showingHistory" ? "history" : key
                if let b = step[key] as? Bool { ok = ok && (header[k] as? Bool) == b }
            }
            if let want = step["tabs"] as? [String] { ok = ok && (header["tabs"] as? [String]) == want }
            if let want = step["menu"] as? [String] { ok = ok && menu == want }
            record(step, ok: ok, ["pressed": pressed, "alive": alive, "states": states, "looks": looks, "menu": menu, "header": header,
                                  "worked": worked, "bytes": ops.history.entries.first?.bytes ?? 0,
                                  "rows": rows.map { ["title": $0.title, "detail": $0.detail, "action": $0.action ?? ""] },
                                  "historyRows": hist.prefix(5).map { ["title": $0.title, "detail": $0.detail, "retry": $0.retry] as [String: Any] }])
            done()

        case "menuBar":
            // The menu bar icon of the transfers (SPEC 5.7). "allow": QA may put the real icon in the menu bar.
            // "orphan" {paths, into, pauseMs}: a copy whose window was closed (no panel holds its row). "open": the menu
            // is made as macOS makes it when it opens, and stays open for the next steps; "close" closes it. "press"
            // [titles]: clicks an item, through its submenus. Checks: "shown", "words" (the tooltip contains), "paused",
            // "titles" (the menu's lines, prefix each, the same number), "sub" (line 0's submenu), "details" (contains,
            // per line), "icons" (every item has one), "rowTitles" (the window's Transfers rows contain). "shot": the
            // icon and the open menu in light and dark.
            let bar = MenuBarTransfers.shared
            let ops = OperationCenter.shared
            var ok = true
            if let a = step["allow"] as? Bool { bar.qaAllowed = a }
            if let o = step["orphan"] as? [String: Any] {
                let t = Transfer(mode: .copy, sources: o["paths"] as? [String] ?? [], into: o["into"] as? String ?? "")
                t.pauseBeforeEachItem = (o["pauseMs"] as? Double ?? 0) / 1000
                ops.enqueue(t, panel: nil, completion: nil)
            }
            if step["open"] as? Bool == true {
                bar.menuNeedsUpdate(bar.menu)
                bar.menuWillOpen(bar.menu)
            }
            if let path = step["press"] as? [String] {
                var menu: NSMenu? = bar.menu
                for (n, title) in path.enumerated() {
                    guard let m = menu, let i = m.items.firstIndex(where: { $0.title.hasPrefix(title) }) else { ok = false; break }
                    if n == path.count - 1 { m.performActionForItem(at: i) } else { menu = m.items[i].submenu }
                }
            }
            if step["close"] as? Bool == true { bar.menuDidClose(bar.menu) }
            let items = bar.menu.items.filter { !$0.isSeparatorItem }
            let words = bar.item?.button?.toolTip ?? ""
            let rowTitles = wc.transfers.qaRows.map(\.title)
            if let b = step["shown"] as? Bool { ok = ok && (bar.item?.button?.image != nil) == b }
            if let s = step["words"] as? String { ok = ok && words.contains(s) && bar.item?.button?.accessibilityLabel() == words }
            if let b = step["paused"] as? Bool { ok = ok && bar.progress.paused == b }
            if let want = step["titles"] as? [String] {
                ok = ok && want.count == items.count && zip(want, items).allSatisfy { $1.title.hasPrefix($0) }
            }
            if let want = step["sub"] as? [String] { ok = ok && items.first?.submenu?.items.map(\.title) == want }
            if let want = step["details"] as? [String] {
                ok = ok && want.count <= items.count && zip(want, items).allSatisfy { ($1.subtitle ?? "").contains($0) }
            }
            if step["icons"] as? Bool == true { ok = ok && allItems(bar.menu).allSatisfy { $0.isSeparatorItem || $0.image != nil } }
            if let want = step["rowTitles"] as? [String] { ok = ok && want.allSatisfy { w in rowTitles.contains { $0.contains(w) } } }
            if let name = step["shot"] as? String {
                for look in ["light", "dark"] {
                    let picture = Self.menuPicture(bar.menu, dark: look == "dark")
                    let icon = NSImageView(frame: NSRect(x: 12, y: 8, width: 54, height: 54))
                    // 3 times its size in the menu bar.
                    icon.image = MenuBarTransfers.ring(bar.progress.fraction, paused: bar.progress.paused, size: 54)
                    icon.contentTintColor = .labelColor
                    let view = FlippedView(frame: NSRect(x: 0, y: 0, width: picture.frame.width, height: picture.frame.height + 70))
                    view.appearance = picture.appearance
                    view.wantsLayer = true
                    view.layer?.backgroundColor = picture.layer?.backgroundColor
                    picture.frame.origin.y = 70
                    view.addSubview(icon)
                    view.addSubview(picture)
                    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2),
                                                     pixelsHigh: Int(view.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
                    else { ok = false; continue }
                    rep.size = view.bounds.size
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("\(name)-\(look).png"))
                }
            }
            record(step, ok: ok, ["shown": bar.item != nil, "words": words, "fraction": bar.progress.fraction,
                                  "items": items.map { ["title": $0.title, "detail": $0.subtitle ?? "",
                                                        "sub": $0.submenu?.items.map(\.title) ?? []] as [String: Any] },
                                  "states": ops.jobs.map(\.state.rawValue), "rows": rowTitles])
            done()

        case "rowMenu":
            // A transfer row's right-click menu, kept open across steps: "open" takes the menu of row n, "pick" clicks
            // one of its items later, whatever happened to the row since.
            var ok = true
            if let n = step["open"] as? Int { qaRowMenu = wc.transfers.qaMenu(row: n) }
            if let title = step["pick"] as? String {
                let i = qaRowMenu?.indexOfItem(withTitle: title) ?? -1
                if i >= 0 { qaRowMenu?.performActionForItem(at: i) } else { ok = false }
            }
            record(step, ok: ok && qaRowMenu != nil, ["items": qaRowMenu?.items.map(\.title) ?? []])
            done()

        case "settingsControls":
            // Settings' controls as drawn, against "want" (setting id -> value: a switch's Bool, a menu's value, a number).
            let ctl = SettingsWindowController.shared
            // "asIs": what is on screen now, without reading the settings again first.
            if step["asIs"] as? Bool != true { ctl.refresh() }
            let want = step["want"] as? [String: Any] ?? [:]
            var drawn: [String: Any] = [:]
            for k in want.keys { drawn[k] = ctl.qaValue(k) }
            var ok = want.allSatisfy { k, v in (drawn[k] as? NSObject)?.isEqual(v) == true }
            // "hidden": setting id -> whether its row is. "spoken": id -> its control's name and value for VoiceOver.
            // "glassNote": words in the line on why the sidebar is solid ("" for no line).
            let hidden = step["hidden"] as? [String: Bool] ?? [:], spoken = step["spoken"] as? [String: [String]] ?? [:]
            for (k, v) in hidden { ok = ok && ctl.qaHidden(k) == v }
            for (k, v) in spoken { ok = ok && ctl.qaSpoken(k) == v }
            if let words = step["glassNote"] as? String { ok = ok && (words.isEmpty ? ctl.qaGlassNote.isEmpty : ctl.qaGlassNote.contains(words)) }
            ok = ok && !(want.isEmpty && hidden.isEmpty && spoken.isEmpty)
            record(step, ok: ok, ["drawn": drawn, "note": ctl.qaGlassNote, "spoken": spoken.keys.map { ctl.qaSpoken($0) }])
            done()

        case "settingsList":
            // The list of settings against the window: each has 1 control on its page and a finished sentence, every key it
            // names is a command's, and it is found by its own name. "captions": id -> words its sentence must hold (its key).
            let ctl = SettingsWindowController.shared
            var wrong = ctl.qaProblems()
            for p in SettingsCatalog.places where !ctl.qaSearch(p.item.title).contains(p.item.id) { wrong.append("\(p.item.id): search doesn't find it") }
            for p in SettingsCatalog.places {
                // The menus' way in: the setting is on screen and tinted.
                ctl.show(setting: p.item.id)
                let at = ctl.qaPointsAt(p.item.id)
                if !at.visible || !at.glowing || ctl.currentPane != p.section.id { wrong.append("\(p.item.id): Settings doesn't open on it (visible \(at.visible), tinted \(at.glowing))") }
            }
            for (id, words) in step["captions"] as? [String: String] ?? [:] where ctl.qaCaption(id)?.contains(words) != true {
                wrong.append("\(id): \"\(ctl.qaCaption(id) ?? "")\" lacks \"\(words)\"")
            }
            record(step, ok: wrong.isEmpty, ["settings": SettingsCatalog.places.count, "wrong": wrong])
            done()

        case "settingsAt":
            // Where Settings is after a menu or a search: "setting" on screen and tinted, on "pane".
            let ctl = SettingsWindowController.shared
            let id = step["setting"] as? String ?? ""
            let at = ctl.qaPointsAt(id)
            // "tinted": false checks that the tint has gone.
            var ok = at.visible && at.glowing == (step["tinted"] as? Bool ?? true) && ctl.window?.isVisible == true
            if let p = step["pane"] as? String { ok = ok && ctl.currentPane == p }
            record(step, ok: ok, ["visible": at.visible, "tinted": at.glowing, "pane": ctl.currentPane, "last": ctl.lastSetting ?? ""])
            done()

        case "transferRow":
            // The last finished transfer row's text in the window's Transfers panel contains "contains".
            let text = wc.transfers.qaLastFinishedText ?? ""
            var ok = text.contains(step["contains"] as? String ?? "")
            if let lacks = step["lacks"] as? String { ok = ok && !text.contains(lacks) }
            record(step, ok: ok, ["text": text])
            done()
        case "clash":
            // The name-clash sheet (SPEC 5.8). "source" and "target": shows a sheet for those 2 items (nothing is
            // copied; "mode" copy or move, "remaining" and "remainingFolders" the counts). Without them: waits up to "ms" for the sheet a
            // running transfer put up. "expect": values its words must contain ({"sourceBadge": "NEWER"}, "buttons"
            // a list to equal). "shot": Light and Dark pictures. "press": a button's title, "all" the tick.
            let limit = Date().addingTimeInterval((step["ms"] as? Double ?? 5000) / 1000)
            if let src = step["source"] as? String, let dst = step["target"] as? String {
                let c = Clash.read(source: src.expandingHome, target: dst.expandingHome, remaining: step["remaining"] as? Int ?? 0,
                                   remainingFolders: step["remainingFolders"] as? Int ?? 0,
                                   insideMerge: step["insideMerge"] as? Bool ?? false)
                ClashSheet.ask(c, mode: step["mode"] as? String == "move" ? .move : .copy, in: wc.window) { [weak self] choice, all in
                    self?.qaClashAnswers.append(["choice": choice.rawValue, "all": all])
                }
            }
            func poll() {
                guard let sheet = ClashSheet.open.last else {
                    if Date() < limit { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: poll); return }
                    record(step, ok: false, ["error": "no clash sheet"])
                    done()
                    return
                }
                let seen = sheet.qaState
                var ok = true
                var misses: [String] = []
                for (k, want) in step["expect"] as? [String: Any] ?? [:] {
                    let have = seen[k]
                    let match: Bool
                    if let w = want as? String { match = w.isEmpty ? (have as? String) == "" : (have as? String)?.contains(w) == true } else if let w = want as? [String] {
                        match = (have as? [String]) == w
                    } else if let w = want as? Bool { match = (have as? Bool) == w } else { match = false }
                    if !match { ok = false; misses.append(k) }
                }
                if let name = step["shot"] as? String, let v = sheet.panel.contentView {
                    for (suffix, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                        sheet.panel.appearance = NSAppearance(named: look)
                        v.layoutSubtreeIfNeeded()
                        v.display()
                        screenshot("\(name)-\(suffix)", of: v, background: .windowBackgroundColor)
                    }
                    sheet.panel.appearance = nil
                }
                if let title = step["press"] as? String {
                    if !sheet.qaPress(title, all: step["all"] as? Bool ?? false) { ok = false; misses.append("press \(title)") }
                }
                var extra = seen
                extra["misses"] = misses
                extra["answers"] = qaClashAnswers
                extra["open"] = ClashSheet.open.count
                record(step, ok: ok, extra)
                done()
            }
            poll()

        case "autoConflict":
            // Overrides OperationCenter.shared.autoConflict for a step (normally fixed for the run by
            // FILEE_QA_CONFLICT) so a test can clear it and exercise the settings-driven fallback, or
            // set it back afterward.
            OperationCenter.shared.autoConflict = (step["set"] as? String).flatMap(ConflictChoice.init(rawValue:))
            record(step)
            done()

        case "settings":
            // Writes keys into settings.json, as Nic would in an editor, and waits for Filee to reload it.
            let url = AppDelegate.shared.config.settingsURL
            let set = step["set"] as? [String: Any] ?? [:]
            var json = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            json.merge(set) { _, new in new }
            if let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted]) { try? data.write(to: url) }
            let start = Date()
            func poll() {
                let s = Theme.settings
                let loaded = set.allSatisfy { k, v in
                    switch k {
                    case "windowCorners": return s.windowCorners == v as? String
                    case "cornerRadius": return s.cornerRadius == (v as? NSNumber)?.doubleValue
                    case "defaultConflictChoice": return s.defaultConflictChoice?.rawValue == v as? String
                    case "revealInNewTab": return s.revealInNewTab == v as? Bool
                    case "hideSingleTabBar": return s.hideSingleTabBar == v as? Bool
                    case "sizeSkipFolders": return s.sizeSkipFolders == v as? [String]
                    case "sizeSkipPrivateFolders": return s.sizeSkipPrivateFolders == v as? Bool
                    case "searchScope": return s.searchScope == v as? String
                    case "searchEngine": return s.searchEngine == v as? String
                    case "searchLimit": return s.searchLimit == (v as? NSNumber)?.intValue
                    case "selectPatternMode": return s.selectPatternMode == v as? String
                    case "colourTheme": return s.colourTheme == v as? String
                    case "locationColours": return s.locationColours == v as? [String: String]
                    case "openZipsInFilee": return s.openZipsInFilee == v as? Bool
                    case "activePaneEdge": return s.activePaneEdge == v as? Bool
                    case "sizeThreeDigits": return s.sizeThreeDigits == v as? Bool
                    case "calmMotion": return s.calmMotion == v as? Bool
                    case "gitStatus": return s.gitStatus == v as? Bool
                    case "iconSet": return s.iconSet == v as? String
                    case "iconWeight": return s.iconWeight == v as? String
                    case "duotoneSymbols": return s.duotoneSymbols == v as? Bool
                    case "menuIcons": return s.menuIcons == v as? Bool
                    case "deleteImmediately": return s.deleteImmediately == v as? Bool
                    case "quickActions": return s.quickActions == v as? Bool
                    case "transferQueue": return s.transferQueue == v as? Bool
                    case "menuBarTransfers": return s.menuBarTransfers == v as? Bool
                    case "driveBar": return s.driveBar == v as? Bool
                    case "sidebarLocations": return s.sidebarLocations == v as? Bool
                    case "locationProviderIcons": return s.locationProviderIcons == v as? Bool
                    case "sidebarRecent": return s.sidebarRecent == v as? Bool
                    case "sidebarTags": return s.sidebarTags == v as? Bool
                    case "glassSidebar": return s.glassSidebar == v as? Bool
                    case "glassStrength": return s.glassStrength == (v as? NSNumber)?.intValue
                    case "sidebarWorkspaces": return s.sidebarWorkspaces == v as? Bool
                    case "infoChecksumAlgorithm": return s.infoChecksumAlgorithm == v as? String
                    case "cloudBadges": return s.cloudBadges == v as? Bool
                    case "networkPreviews": return s.networkPreviews == v as? Bool
                    case "groupBy": return s.groupBy == v as? String
                    case "compareDates": return s.compareDates == v as? Bool
                    case "compareIgnoreCase": return s.compareIgnoreCase == v as? Bool
                    case "compareDifferencesOnly": return s.compareDifferencesOnly == v as? Bool
                    // "name" alone is read as "name ascending".
                    case "sortBy": return s.sortBy == (v as? String).flatMap { FileSortOrder(parsing: $0)?.text }
                    case "folderSorts": return s.folderSorts == v as? [String: String]
                    default: return true
                    }
                }
                if loaded || Date().timeIntervalSince(start) > 5 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        self.record(step, ok: loaded)
                        done()
                    }
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: poll)
                }
            }
            poll()

        case "waitIdle":
            // Until no operation runs (copy, move), then 1 more turn for the reload.
            let start = Date()
            func poll() {
                if OperationCenter.shared.running.isEmpty || Date().timeIntervalSince(start) > 30 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        for p in self.wc.panes { p.folderModel.load(sync: true) }
                        self.record(step, ["ms": Int(Date().timeIntervalSince(start) * 1000)])
                        done()
                    }
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: poll)
                }
            }
            poll()

        case "cornersAll":
            // The square-corner crash test (roadmap item 3): every Filee window and panel open now answers as
            // settings.json and the macOS gate say. "installed": whether the override must be in place (false on an
            // untested macOS: FILEE_QA_MACOS). "note": whether Settings shows the "not tested" line under Window corners.
            let square = Theme.settings.windowCorners == "square"
            let mine = NSApp.windows.filter { $0 is FileeWindow || $0 is FileePanel }
            let wrong = mine.filter { !cornersAsExpected($0, square: square) }.map { String(describing: type(of: $0)) + " " + $0.title }
            var ok = wrong.isEmpty && mine.count >= (step["atLeast"] as? Int ?? 1)
            if let v = step["installed"] as? Bool { ok = ok && WindowCorners.installed == v }
            if let v = step["effective"] as? String { ok = ok && (WindowCorners.square ? "square" : "rounded") == v }
            // The note's words, and (once Settings exists) the line under the menu.
            let note = WindowCorners.unavailableNote
            let line = SettingsWindowController.shared.qaCornersLine
            if let v = step["note"] as? Bool { ok = ok && (note != nil) == v && (line == nil || line == note) }
            record(step, ok: ok, ["windows": mine.map { String(describing: type(of: $0)) + " " + $0.title }, "wrong": wrong,
                                  "installed": WindowCorners.installed, "macOS": WindowCorners.system.description,
                                  "effective": WindowCorners.square ? "square" : "rounded", "note": note ?? "", "settingsLine": line ?? ""])
            done()

        case "menuImages":
            // Menu icons on macOS 27 (roadmap item 6): every item in the menu bar's tree hides its image (text only),
            // every item of the right-click menus (on the selection, on the empty area) shows it, and those menus do
            // have icons. Before macOS 27 there is nothing to set: "unsupported", and the step passes.
            guard MenuImages.supported, let bar = NSApp.mainMenu else {
                record(step, ["visibility": "unsupported", "macOS": WindowCorners.system.description])
                done()
                return
            }
            // Menus filled when they open, as a click would.
            for top in bar.items { if let m = top.submenu { m.delegate?.menuNeedsUpdate?(m); m.update() } }
            if let go = bar.item(withTitle: "Go")?.submenu, let recent = go.item(withTitle: "Recent Folders")?.submenu {
                RecentFoldersMenu.shared.fill(recent)
            }
            let barItems = allItems(bar).filter { !$0.isSeparatorItem }
            let barShown = barItems.filter { MenuImages.visibility(of: $0) != "hidden" }.map(\.title)
            let p = pane(step)
            var context: [NSMenuItem] = []
            for menu in [wc.contextMenu(for: p.selectedItems, in: p), wc.contextMenu(for: [], in: p)] {
                context += allItems(menu).filter { !$0.isSeparatorItem }
            }
            let contextHidden = context.filter { MenuImages.visibility(of: $0) != "visible" }.map(\.title)
            let withIcons = context.filter { $0.image != nil }.count
            let ok = barShown.isEmpty && contextHidden.isEmpty && withIcons >= (step["iconsAtLeast"] as? Int ?? 1)
            record(step, ok: ok, ["menuBarItems": barItems.count, "menuBarNotHidden": Array(barShown.prefix(20)),
                                  "contextItems": context.count, "contextNotVisible": Array(contextHidden.prefix(20)),
                                  "contextWithIcons": withIcons, "macOS": WindowCorners.system.description])
            done()

        case "menuIcons":
            // Right-click menu icons (roadmap R15): every item of a right-click menu ("menu": selection, empty, folder,
            // tab, sidebar, drive; see qaContextMenu) and of its submenus has an icon, except the choices of a list
            // (Sort By's keys, Group By's groups). "off": true checks the opposite: settings.json menuIcons false
            // leaves no icon of Filee's own (Share's and Open With's apps keep theirs). The menu bar stays text only.
            guard let menu = qaContextMenu(step) else { record(step, ok: false, ["error": "no menu"]); done(); return }
            let items = qaMenuItems(menu).filter { !$0.isSeparatorItem && !$0.isHidden && !$0.title.isEmpty }
            let ours = items.filter { item in
                guard item.tag != ShareMenu.tag, let name = MenuIcons.symbol(command: MenuImages.command(of: item), title: item.title),
                      let img = item.image else { return false }
                return img === Icons.symbol(name, size: MenuImages.iconSize)
            }
            let choices = items.filter { MenuIcons.isChoice(command: MenuImages.command(of: $0)) }
            // A greyed line that only says something (Sort By's "Kept for This Folder") is a label, not an item: no icon.
            let missing = items.filter { $0.image == nil && !MenuIcons.isChoice(command: MenuImages.command(of: $0))
                && ($0.action != nil || $0.submenu != nil) }.map(\.title)
            let choiceWithIcon = choices.filter { $0.image != nil }.map(\.title)
            let bar = NSApp.mainMenu.map { allItems($0).filter { !$0.isSeparatorItem } } ?? []
            let barOurs = bar.filter { item in
                guard item.tag != ShareMenu.tag, let name = MenuIcons.symbol(command: MenuImages.command(of: item), title: item.title), let img = item.image else { return false }
                return img === Icons.symbol(name, size: MenuImages.iconSize)
            }.map(\.title)
            let ok: Bool
            if step["off"] as? Bool == true {
                ok = ours.isEmpty
            } else {
                ok = missing.isEmpty && choiceWithIcon.isEmpty && barOurs.isEmpty && ours.count >= (step["iconsAtLeast"] as? Int ?? 1)
            }
            record(step, ok: ok, ["items": items.count, "withIcons": ours.count, "missing": missing, "choices": choices.count,
                                  "choicesWithIcon": choiceWithIcon, "menuBarWithOurIcons": Array(barOurs.prefix(20)),
                                  "titles": items.map(\.title)])
            done()

        case "menuShot":
            // A right-click menu (qaContextMenu's "menu") drawn off screen, in light and dark (<name>-light.png,
            // -dark.png): each item's own icon and title as the menu has them, submenus indented under their item,
            // greyed items grey. Off screen on purpose: a real menu would open over the person's screen, and macOS 26
            // draws a menu's items and its glass in 2 windows that no window picture holds.
            guard let menu = qaContextMenu(step) else { record(step, ok: false, ["error": "no menu"]); done(); return }
            shootMenu(menu, step["name"] as? String ?? "menu-\(index)")
            record(step, ["items": menu.numberOfItems])
            done()

        case "detailMenu":
            // A ▾ row of the preview's details ("row": Tags, Opens with, Permissions), as a click opens it: "has" and
            // "lacks" are titles, "checked" the titles with a check mark, exactly. "shot" draws it in light and dark,
            // "pick" clicks an item ("Everyone: Read only > Read & write" goes into a submenu).
            // "none": true when the row must not be changeable.
            let menu = wc.qaDetails?.qaMenu(step["row"] as? String ?? "")
            if step["none"] as? Bool == true { record(step, ok: menu == nil); done(); return }
            guard let menu else { record(step, ok: false, ["error": "no menu", "preview": wc.qaPreviewText]); done(); return }
            let titles = menuTitles(menu)
            func checkedTitles(_ m: NSMenu) -> [String] {
                m.items.flatMap { ($0.state == .on ? [$0.title] : []) + ($0.submenu.map(checkedTitles) ?? []) }
            }
            let checked = checkedTitles(menu)
            var ok = (step["has"] as? [String] ?? []).allSatisfy(titles.contains)
                && !(step["lacks"] as? [String] ?? []).contains(where: titles.contains)
            if let want = step["checked"] as? [String] { ok = ok && want == checked }
            if let name = step["shot"] as? String { shootMenu(menu, name) }
            if step["pickOtherApp"] as? Bool == true {
                // The first app listed that isn't the default: which apps there are depends on the Mac.
                let i = menu.items.firstIndex { $0.isEnabled && $0.state == .off && $0.image != nil && !$0.isSeparatorItem } ?? -1
                if i >= 0 { menu.performActionForItem(at: i) } else { ok = false }
                qaPicked = i >= 0 ? menu.items[i].title : ""
            } else {
                ok = pick(menu, step["pick"] as? String) && ok
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
                record(step, ok: ok, ["items": titles, "checked": checked, "preview": wc.qaPreviewText])
                done()
            }

        case "comment":
            // The preview's comment, typed: "end" is return, escape, or stay (still typing). "undoNow": ⌘Z straight after it.
            let ok = wc.qaDetails?.qaComment(step["text"] as? String ?? "", end: step["end"] as? String ?? "return") == true
            if step["undoNow"] as? Bool == true { OperationCenter.shared.undo() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [self] in
                let typing = (wc.window?.firstResponder as? NSTextView)?.isFieldEditor == true
                record(step, ok: ok && typing == (step["end"] as? String == "stay"), ["typing": typing, "preview": wc.qaPreviewText])
                done()
            }

        case "ask":
            // The sheet that asks for a name (New > Other…, New Tag…): "initial" is what it starts with, "text" is typed,
            // "shot" draws it in light and dark, "press" clicks a button by its title.
            guard let (alert, field) = wc.qaAsk else { record(step, ok: false, ["error": "no sheet"]); done(); return }
            var ok = (step["title"] as? String).map { $0 == alert.messageText } ?? true
            let initial = field.stringValue
            if let want = step["initial"] as? String { ok = ok && initial == want }
            if let text = step["text"] as? String { field.stringValue = text }
            if let name = step["shot"] as? String, let v = alert.window.contentView {
                for (suffix, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                    alert.window.appearance = NSAppearance(named: look)
                    v.layoutSubtreeIfNeeded()
                    v.display()
                    screenshot("\(name)-\(suffix)", of: v, background: .windowBackgroundColor)
                }
            }
            if let title = step["press"] as? String {
                if let b = alert.buttons.first(where: { $0.title == title }) { b.performClick(nil) } else { ok = false }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [self] in
                record(step, ok: ok, ["initial": initial, "message": wc.toast.text])
                done()
            }

        case "fileIs":
            // A file on disk: "tags" (names), "comment", "hidden" (its invisible flag), "mode" ("644"), "bytes",
            // "startsWith" (its first bytes as text), "sameBytes" (as another file), "newerThan" (seconds old at most).
            let path = (step["path"] as? String ?? "").expandingHome
            let tags = FileTags.names(path), comment = FinderComment.read(path)
            var st = stat()
            var ok = lstat(path, &st) == 0
            let hidden = st.st_flags & UInt32(UF_HIDDEN) != 0
            let mode = FileOps.mode(path)?.octal ?? ""
            let data = FileManager.default.contents(atPath: path)
            if let want = step["tags"] as? [String] { ok = ok && tags == want }
            if let want = step["comment"] as? String { ok = ok && comment == want }
            if let want = step["hidden"] as? Bool { ok = ok && hidden == want }
            if let want = step["mode"] as? String { ok = ok && mode == want }
            if let want = step["bytes"] as? Int { ok = ok && data?.count == want }
            if let want = step["startsWith"] as? String { ok = ok && data?.starts(with: Data(want.utf8)) == true }
            if let other = step["sameBytes"] as? String { ok = ok && data != nil && data == FileManager.default.contents(atPath: other) }
            if let age = step["newerThan"] as? Double { ok = ok && Date().timeIntervalSince1970 - Double(st.st_mtimespec.tv_sec) < age }
            record(step, ok: ok, ["tags": tags, "comment": comment, "hidden": hidden, "mode": mode, "bytes": data?.count ?? -1])
            done()

        case "opensWith":
            // The preview's Opens with row: "picked": true is the app the last pickOtherApp chose, false another one.
            let shown = wc.qaPreviewText.components(separatedBy: "\n").first { $0.hasPrefix("Opens with: ") } ?? ""
            let same = !qaPicked.isEmpty && shown.contains(qaPicked)
            record(step, ok: !shown.isEmpty && !qaPicked.isEmpty && same == (step["picked"] as? Bool ?? true), ["shown": shown, "picked": qaPicked])
            done()

        case "newMenu":
            // File > New's items, filled as when it opens; "has", "lacks", "pick".
            let file = NSApp.mainMenu?.item(withTitle: "File")?.submenu
            guard let menu = file?.item(withTitle: "New")?.submenu else { record(step, ok: false, ["error": "no menu"]); done(); return }
            menu.delegate?.menuNeedsUpdate?(menu)
            let titles = menuTitles(menu)
            let ok = (step["has"] as? [String] ?? []).allSatisfy(titles.contains)
                && !(step["lacks"] as? [String] ?? []).contains(where: titles.contains)
                && pick(menu, step["pick"] as? String)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.record(step, ok: ok, ["items": titles]); done() }

        case "quickLookMarkdown":
            // Quick Look's Markdown (roadmap item 22): the same text as "<name>.md" and "<name>.txt", each drawn by
            // Quick Look. Where it renders Markdown (macOS 27.3+: headings, lists, no "#"), the 2 pictures differ;
            // as plain text they'd match. Both are saved (<shot>-md.png, <shot>-txt.png). Before 27.3 the step only
            // records what it saw. "path": the .md file; the .txt copy goes beside the report.
            let md = URL(fileURLWithPath: (step["path"] as? String ?? "").expandingHome)
            let txt = out.appendingPathComponent(md.deletingPathExtension().lastPathComponent + ".txt")
            try? FileManager.default.removeItem(at: txt)
            try? FileManager.default.copyItem(at: md, to: txt)
            let shot = step["name"] as? String ?? "quicklook-markdown"
            let expectRendered = MacOSCompat.quickLookRendersMarkdown(on: WindowCorners.system)
            var images: [String: CGImage] = [:]
            var kinds: [String: String] = [:]
            let group = DispatchGroup()
            for (tag, url) in [("md", md), ("txt", txt)] {
                group.enter()
                let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 256, height: 256), scale: 2,
                                                           representationTypes: .thumbnail)
                QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in
                    DispatchQueue.main.async {
                        if let rep {
                            images[tag] = rep.cgImage
                            kinds[tag] = rep.type == .thumbnail ? "thumbnail" : rep.type == .lowQualityThumbnail ? "lowQuality" : "icon"
                        }
                        group.leave()
                    }
                }
            }
            group.notify(queue: .main) {
                var info: [String: Any] = ["kinds": kinds, "macOS": WindowCorners.system.description, "expectRendered": expectRendered]
                var ok = images["md"] != nil
                for (tag, cg) in images {
                    let rep = NSBitmapImageRep(cgImage: cg)
                    try? rep.representation(using: .png, properties: [:])?.write(to: self.out.appendingPathComponent("\(shot)-\(tag).png"))
                }
                if let a = images["md"], let b = images["txt"] {
                    let x = self.grayPixels(a), y = self.grayPixels(b)
                    let differ = Swift.zip(x, y).filter { abs(Int($0) - Int($1)) > 24 }.count
                    let share = Double(differ) / Double(x.count)
                    info["differentPixels"] = (share * 1000).rounded() / 1000
                    if expectRendered { ok = ok && share > (step["minDifference"] as? Double ?? 0.01) }
                } else if expectRendered {
                    ok = false
                }
                // The side preview shows the same file through QLPreviewView.
                if let want = step["previewPath"] as? String {
                    let got = self.wc.qaPreviewPath
                    info["previewPath"] = got ?? ""
                    ok = ok && got == URL(fileURLWithPath: want.expandingHome).path
                }
                self.record(step, ok: ok, info)
                done()
            }

        case "leaveVolume":
            // What Eject does to the panes first, for a folder that stands for a disk ("path").
            wc.leave((step["path"] as? String ?? "").expandingHome)
            record(step, ok: true, ["paths": wc.panes.map(\.path)])
            done()

        case "message":
            // A message at the bottom of the window ("text"), as after an operation.
            wc.showMessage(step["text"] as? String ?? "")
            record(step)
            done()

        case "thumbGrey":
            // A selected tile ("name") of the pane that isn't active takes the grey of Filee's theme, not the Mac's.
            record(step, ok: (pane(step).fileView as? ThumbnailsView)?.qaGreyFollowsTheme(step["name"] as? String ?? "") == true)
            done()

        case "slowFolder":
            // Fixtures can't be on a slow network drive (items 21, 22). "network" makes a folder count as on one, "slow" lists it
            // "batch" items every "delayMs"; "open" goes there as a click does, without waiting for the listing, and records
            // how long the window was held ("heldMs": the most it may be). "clear": both off again.
            if step["clear"] as? Bool == true {
                NetworkFolders.qaFolders = []
                FolderModel.qaSlow = [:]
            }
            if let n = step["network"] as? String { NetworkFolders.qaFolders.insert(canonicalFolder(n.expandingHome)) }
            if let s = step["slow"] as? String {
                FolderModel.qaSlow[canonicalFolder(s.expandingHome)] = (step["batch"] as? Int ?? 10, (step["delayMs"] as? Double ?? 200) / 1000)
            }
            var held = 0.0
            if let o = step["open"] as? String {
                let p = pane(step)
                wc.activate(pane: p.index)
                let t = ProcessInfo.processInfo.systemUptime
                p.navigate(to: o.expandingHome)
                held = (ProcessInfo.processInfo.systemUptime - t) * 1000
                p.focusContent()
            }
            // "run" a command, or "select" a folder in Columns: what opens a slow folder inside the view.
            if step["run"] != nil || step["select"] != nil {
                let p = pane(step), t = ProcessInfo.processInfo.systemUptime
                if let id = step["run"] as? String { _ = wc.perform(id) }
                if let name = step["select"] as? String { p.fileView.select(paths: [(p.path as NSString).appendingPathComponent(name)], scroll: true) }
                p.container.layoutSubtreeIfNeeded()
                p.container.displayIfNeeded()
                held = (ProcessInfo.processInfo.systemUptime - t) * 1000
            }
            record(step, ok: held <= step["heldMs"] as? Double ?? .infinity, ["held_ms": held.rounded()])
            done()

        case "waitLoaded":
            // Until the pane's folder is listed. "sawPlaceholders": grey rows showed on the way, or never did.
            // "arrived": only until this file shows, while the rest may still be on its way.
            let p = pane(step)
            let arrived = step["arrived"] as? String
            let start = Date()
            var most = 0
            func poll() {
                most = max(most, Self.placeholders(p))
                if let arrived, p.folderModel.visible.contains(where: { $0.name == arrived }) {
                    record(step, ok: true, ["loading": !p.folderModel.loaded])
                    done()
                } else if p.folderModel.loaded || Date().timeIntervalSince(start) > 20 {
                    var ok = p.folderModel.loaded && Self.placeholders(p) == 0
                    if let saw = step["sawPlaceholders"] as? Bool { ok = ok && saw == (most > 0) }
                    record(step, ok: ok, ["placeholders": most, "ms": Int(Date().timeIntervalSince(start) * 1000)])
                    done()
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.02, execute: poll)
                }
            }
            poll()

        case "showPreview":
            // A click on Show Preview, where previews are off (a network drive).
            let off = wc.qaPreviewOff
            wc.qaClickShowPreview()
            record(step, ok: off)
            done()

        case "folderAccess":
            // Per-folder access (SPEC 3.6). QA can't answer macOS's prompt, so "deny" lists a folder as macOS privacy
            // refuses it (EPERM), "grant" keeps a folder as Grant Access… would (a security-scoped bookmark, no panel),
            // "revoke" forgets it as Settings > General's − does. The panes then list again.
            if let d = step["deny"] as? String { FolderModel.qaDenied.insert(canonicalFolder(d.expandingHome)) }
            if let a = step["allow"] as? String { FolderModel.qaDenied.remove(canonicalFolder(a.expandingHome)) }
            var ok = true
            if let g = step["grant"] as? String {
                let path = canonicalFolder(g.expandingHome)
                ok = FolderGrants.shared.add(URL(fileURLWithPath: path, isDirectory: true))
                // A granted folder is no longer refused, like a real grant.
                FolderModel.qaDenied = FolderModel.qaDenied.filter { FolderAccess.covering($0, in: [path]) == nil }
            }
            if let r = step["revoke"] as? String { FolderGrants.shared.remove(canonicalFolder(r.expandingHome)) }
            for w in AppDelegate.shared.windows {
                for p in w.panes { p.folderModel.load(sync: true) }
            }
            record(step, ok: ok, ["grants": FolderGrants.shared.paths, "denied": Array(FolderModel.qaDenied)])
            done()

        case "quick":
            // Quick Actions (SPEC 5.10). "fixtures": a folder to fill with scan.pdf, letter.pdf, plain.pdf (no images), photo.jpg and pic.png
            // (both with a location), clip.mov (1920 x 1080, 2 s) and notes.txt. "videoTitles": the right-click menu's
            // Make Video Smaller sizes once their estimates are read (prefix per row). "run": a command id ("args",
            // "pauseMs" before each video), waiting for the work unless it's a video (that's the queue's). "file": a
            // path to check: "location" (has GPS), "pixels" [w, h] (images and videos), "pages" (PDFs).
            if let folder = (step["fixtures"] as? String)?.expandingHome {
                do {
                    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                    func f(_ n: String) -> String { (folder as NSString).appendingPathComponent(n) }
                    try QuickFixtures.pdf(f("scan.pdf"), pages: 2)
                    try QuickFixtures.pdf(f("letter.pdf"), pages: 1)
                    try QuickFixtures.plainPDF(f("plain.pdf"))
                    try QuickFixtures.photo(f("photo.jpg"), width: 2000, height: 1000, gps: true)
                    try QuickFixtures.photo(f("pic.png"), width: 800, height: 600, gps: true, type: .png)
                    try QuickFixtures.video(f("clip.mov"), width: 1920, height: 1080, seconds: 2)
                    try "notes".write(toFile: f("notes.txt"), atomically: true, encoding: .utf8)
                    pane(step).folderModel.load(sync: true)
                    record(step, ok: true)
                } catch {
                    record(step, ok: false, ["error": error.localizedDescription])
                }
                done()
                return
            }
            if let want = step["videoTitles"] as? [String] {
                let start = Date()
                func poll() {
                    let titles = wc.contextMenu(for: pane(step).selectedItems, in: pane(step)).items
                        .first { $0.title == "Quick Actions" }?.submenu?.items
                        .first { $0.title == "Make Video Smaller" }?.submenu?.items.map(\.title) ?? []
                    let ready = !VideoInfoCache.shared.isLoading && !titles.contains { $0.contains("estimating") }
                    if ready || Date().timeIntervalSince(start) > 20 {
                        let ok = ready && want.count == titles.count && zip(want, titles).allSatisfy { $1.hasPrefix($0) }
                        record(step, ok: ok, ["titles": titles])
                        done()
                    } else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: poll)
                    }
                }
                poll()
                return
            }
            if let id = step["run"] as? String {
                let ops = OperationCenter.shared
                ops.qaPauseBeforeItem = (step["pauseMs"] as? Double ?? 0) / 1000
                let ok = wc.perform(id, args: step["args"] as? String)
                ops.qaPauseBeforeItem = 0
                let start = Date()
                func poll() {
                    if OperationCenter.quickBusy == 0 || Date().timeIntervalSince(start) > 30 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            for p in self.wc.panes { p.folderModel.load(sync: true) }
                            let msg = self.wc.qaLastMessage ?? ""
                            let said = (step["said"] as? String).map { msg.contains($0) } ?? true
                            self.record(step, ok: ok && said && OperationCenter.quickBusy == 0, ["message": msg])
                            done()
                        }
                    } else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: poll)
                    }
                }
                poll()
                return
            }
            let path = (step["file"] as? String ?? "").expandingHome
            var seen: [String: Any] = ["exists": FileManager.default.fileExists(atPath: path)]
            var ok = FileManager.default.fileExists(atPath: path)
            if let want = step["location"] as? Bool {
                let has = QuickWork.hasLocation(path)
                seen["location"] = has
                ok = ok && has == want
            }
            if let want = step["pixels"] as? [Int] {
                var got: [Int] = []
                if let px = QuickWork.pixelSize(path) {
                    got = [px.width, px.height]
                } else if let v = try? QuickWork.videoInfo(path) {
                    got = [v.width, v.height]
                }
                seen["pixels"] = got
                ok = ok && got == want
            }
            if let want = step["pages"] as? Int {
                let got = CGPDFDocument(URL(fileURLWithPath: path) as CFURL)?.numberOfPages ?? -1
                seen["pages"] = got
                ok = ok && got == want
            }
            record(step, ok: ok, seen)
            done()

        case "expect":
            record(step, ok: check(step), observed(step))
            done()

        case "menu":
            // A main menu item by its titles ("path": ["View", "Sort By", "Size"]; the last 1 a prefix, so "Undo" finds
            // "Undo Create 2 Items"). Validated as AppKit does when the menu opens, then checked: "enabled", "checked",
            // "titlePrefix". "press": true clicks it, the mouse route, through the item's own target and action.
            let titles = step["path"] as? [String] ?? []
            var parent: NSMenu? = NSApp.mainMenu
            var item: NSMenuItem?
            var index = -1
            for (n, title) in titles.enumerated() {
                guard let m = parent else { item = nil; break }
                m.update()
                let last = n == titles.count - 1
                index = m.items.firstIndex { last ? $0.title.hasPrefix(title) : $0.title == title } ?? -1
                item = index >= 0 ? m.items[index] : nil
                if !last { parent = item?.submenu }
            }
            guard let item, let parent, index >= 0 else {
                record(step, ok: false, ["error": "no menu item", "path": titles]); done(); return
            }
            var ok = true
            if let v = step["enabled"] as? Bool { ok = ok && item.isEnabled == v }
            if let v = step["checked"] as? Bool { ok = ok && (item.state == .on) == v }
            if let v = step["titlePrefix"] as? String { ok = ok && item.title.hasPrefix(v) }
            let info: [String: Any] = ["title": item.title, "enabled": item.isEnabled, "checked": item.state == .on,
                                       "key": item.keyEquivalent, "siblings": parent.items.map(\.title)]
            if step["press"] as? Bool == true {
                if item.isEnabled { parent.performActionForItem(at: index) } else { ok = false }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.record(step, ok: ok, info); done() }

        case "waitSizeWalk":
            // Until the Size Browser's walk, and any FSEvents refresh, has ended. "budgetMs": the walk's own time.
            let start = Date()
            let budget = step["budgetMs"] as? Double ?? 0
            func poll() {
                let v = self.pane(step).fileView as? SizeView
                if v?.isBusy == false || Date().timeIntervalSince(start) > 30 {
                    let ms = v?.lastWalkMs ?? -1
                    let ok = v?.isBusy == false && (budget == 0 || (ms >= 0 && ms <= budget))
                    self.record(step, ok: ok, ["walk_ms": ms.rounded(), "budget_ms": budget, "refreshes": v?.refreshCount ?? -1,
                                               "size_status": v?.statusText ?? ""])
                    done()
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: poll)
                }
            }
            poll()

        case "edit":
            // Edit menu actions, as ⌘D / ⌘X / ⌘F reach them through the menu.
            switch step["action"] as? String {
            case "copy": wc.copy(nil)
            case "cut": wc.cut(nil)
            case "paste": wc.paste(nil)
            case "clear":
                // Another app emptied the clipboard: Paste in an empty folder goes away.
                Clipboard.board.clearContents()
                wc.clipboardChanged()
            default: break
            }
            record(step)
            done()

        case "rename":
            let ok = RenameSheet.qaApply(base: step["base"] as? String ?? "")
            record(step, ok: ok)
            done()

        case "palette":
            wc.showPalette()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                var ok = self.wc.palette?.isVisible ?? false
                if let name = step["screenshot"] as? String { self.screenshot(name, of: self.wc.palette?.contentView) }
                if step["shortcutsFit"] as? Bool == true { ok = ok && (self.wc.palette?.shortcutsFit ?? false) }
                self.wc.palette?.close()
                self.record(step, ok: ok)
                done()
            }

        case "progressGlide":
            // A copy's bar and the panel's slide (roadmap item 25), measured on screen: ProgressQA. "motion": what to expect.
            ProgressQA.run(wc.transfers, motion: step["motion"] as? Bool ?? true) { [weak self] problems, seen in
                self?.record(step, ok: problems.isEmpty, ["problems": problems, "seen": seen])
                done()
            }

        case "transferDemo":
            // A copy halfway through, for the screenshot: real copies on APFS are clones and finish at once.
            // "keep": the row stays, for a capture.
            let key = NSObject()
            wc.transfers.update(key, OperationProgress(title: "Copying", currentName: step["file"] as? String ?? "260320-world-summit-keynote.mov", itemsDone: 1,
                                                       itemsTotal: 3, bytesDone: 1_288_490_188, bytesTotal: 4_294_967_296), place: "Videos") {}
            if step["keep"] as? Bool == true {
                record(step)
                done()
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self.screenshot(step["name"] as? String ?? "transfer")
                self.wc.transfers.finish(key, .done, text: "✅ Copied 3 items to ~/Videos")
                self.record(step, ok: self.wc.transfers.rows.count >= 1)
                done()
            }

        case "paletteOpen":
            wc.showPalette()
            wc.palette?.qaType(step["text"] as? String ?? "")
            record(step, ok: wc.palette?.qaPanel.isVisible ?? false)
            done()

        case "paletteList":
            // The open palette's results after typing "text" (left alone without it): "first" (title) and its "key", "count",
            // "countAtLeast", the height ("fits": true) and the top edge ("sameTop": as at the last paletteList step).
            // "screenshot": a picture of the panel.
            guard let pal = wc.palette, pal.isVisible else {
                record(step, ok: false)
                done()
                return
            }
            if let t = step["text"] as? String { pal.qaType(t) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                let titles = pal.qaTitles
                var ok = true
                if let f = step["first"] as? String { ok = ok && titles.first == f }
                if let k = step["key"] as? String { ok = ok && pal.qaDetails.first == k }
                if let n = step["count"] as? Int { ok = ok && titles.count == n }
                if let n = step["countAtLeast"] as? Int { ok = ok && titles.count >= n }
                if step["fits"] as? Bool == true { ok = ok && pal.qaFits }
                if step["sameTop"] as? Bool == true { ok = ok && abs(pal.qaTop - self.paletteTop) < 0.5 }
                self.paletteTop = pal.qaTop
                if let name = step["screenshot"] as? String { self.screenshot(name, of: pal.contentView) }
                self.record(step, ok: ok, ["first": titles.first ?? "", "results": titles.count, "height": Double(pal.qaHeight), "top": Double(pal.qaTop)])
                done()
            }

        case "tabClose":
            // Every tab's × against its name, measured on the drawn tabs: at least "gap" points between them (default 4).
            // "screenshot": a picture of the window with the × showing on every tab.
            let p = pane(step)
            p.container.layoutSubtreeIfNeeded()
            let gaps = p.tabStrip.qaCloseGaps()
            let least = step["gap"] as? Double ?? 4
            let ok = !gaps.isEmpty && gaps.allSatisfy { $0.map { Double($0) >= least } ?? false }
            if let name = step["screenshot"] as? String {
                p.tabStrip.qaHoverAll(true)
                p.container.layoutSubtreeIfNeeded()
                screenshot(name)
                p.tabStrip.qaHoverAll(false)
            }
            record(step, ok: ok, ["gaps": gaps.map { Double($0 ?? -999) }, "fontSize": Double(Theme.listSize)])
            done()

        case "paletteClose":
            wc.palette?.close()
            record(step)
            done()

        case "paletteKey":
            // A key pressed in the open palette, with the keyboard in the "field" or the "list" (after a click on a row).
            guard let panel = wc.palette?.qaPanel, panel.isVisible, let ev = keyEvent(step["keys"] as? String ?? "", window: panel) else {
                record(step, ok: false)
                done()
                return
            }
            if step["focus"] as? String == "list" { wc.palette?.qaFocusList() }
            // As NSApplication does: the key window's key equivalents first, then the first responder.
            if !(ev.modifierFlags.contains(.command) && panel.performKeyEquivalent(with: ev)) { panel.sendEvent(ev) }
            record(step)
            done()

        case "paletteResign":
            // Another window or app takes the keyboard (a click outside the palette).
            wc.palette?.qaPanel.resignKey()
            record(step)
            done()

        case "crumb":
            // A click on a folder in the pane's path ("" for the free space after it), or a drop of "drop" paths on it.
            let p = pane(step)
            let title = step["title"] as? String ?? ""
            var ok: Bool
            if let paths = step["drop"] as? [String] {
                ok = p.crumbs.qaDrop(paths.map { $0.expandingHome }, on: title, copy: step["copy"] as? Bool ?? false)
                if step["refused"] as? Bool == true { ok = !ok }
            } else {
                ok = p.crumbs.qaClick(title)
            }
            record(step, ok: ok, ["crumbs": p.crumbs.titles])
            done()

        case "renameFill":
            record(step, ok: RenameSheet.qaFill(base: step["base"] as? String ?? ""))
            done()

        case "renameCancel":
            RenameSheet.qaCancel()
            record(step)
            done()

        case "panelSize":
            // A resizable panel ("panel": settings, info or rename) set to "size" [w, h] as a drag of its edge would.
            // Records its content size and what state.json keeps; "expect" [w, h] checks the size it ended at
            // (a size under the minimum stops at the minimum). Rename also records its list's size ("list").
            let id = step["panel"] as? String ?? "settings"
            if step["forget"] as? Bool == true {
                // Back to the panel's own size, as on a first launch: later suites draw it as they always have.
                AppDelegate.shared.forgetPanelSize(id)
                if id == "settings" { SettingsWindowController.shared.qaForgetSize() }
                record(step)
                done()
                return
            }
            let want = (step["size"] as? [NSNumber]).flatMap { $0.count == 2 ? NSSize(width: $0[0].doubleValue, height: $0[1].doubleValue) : nil }
            var ok = true
            var size: NSSize?
            var extra: [String: Any] = [:]
            switch id {
            case "settings":
                if let want { SettingsWindowController.shared.qaResize(to: want) }
                size = SettingsWindowController.shared.qaContentSize
            case "info":
                if let want { InfoPanel.shared.qaResize(to: want) }
                size = InfoPanel.shared.qaContentSize
            case "rename":
                if let want { ok = RenameSheet.qaResize(to: want) }
                size = RenameSheet.qaContentSize
                if let l = RenameSheet.qaListSize { extra["list"] = [l.width, l.height] }
            default: ok = false
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                if let s = size { extra["size"] = [s.width, s.height] }
                extra["saved"] = AppDelegate.shared.state.panelSizes[id] ?? ""
                if let e = step["expect"] as? [NSNumber], e.count == 2 {
                    ok = ok && size.map { abs($0.width - CGFloat(e[0].doubleValue)) <= 1 && abs($0.height - CGFloat(e[1].doubleValue)) <= 1 } == true
                }
                if let l = step["listAtLeast"] as? [NSNumber], l.count == 2, let have = RenameSheet.qaListSize {
                    ok = ok && have.width >= CGFloat(l[0].doubleValue) && have.height >= CGFloat(l[1].doubleValue)
                }
                if let saved = step["saved"] as? String { ok = ok && AppDelegate.shared.state.panelSizes[id] == saved }
                self.record(step, ok: ok, extra)
                done()
            }

        case "settingsFit":
            // Settings at its current size: every section is in the list (it fits, or the list scrolls to it), and
            // every pane's content can be reached (it fits, or the pane scrolls to its last row).
            let ctl = SettingsWindowController.shared
            let reach = ctl.qaPanesReachable()
            let allSections = ctl.qaSectionsAllListed
            var ok = !reach.isEmpty && reach.values.allSatisfy { $0 } && allSections
            // "listsAtLeast": the Favourites and Jumps lists stretched to at least this width.
            if let w = step["listsAtLeast"] as? NSNumber { ok = ok && ctl.qaListWidths.allSatisfy { $0 >= CGFloat(w.doubleValue) } && !ctl.qaListWidths.isEmpty }
            record(step, ok: ok, ["sectionsAllListed": allSections, "unreachable": reach.filter { !$0.value }.map(\.key).sorted(),
                                  "lists": ctl.qaListWidths])
            done()

        case "settingsFind":
            // The Settings search field: "query" typed as a user would. "listed" checks the whole list (sections, or the
            // settings found, in order), "first" its first row, "has" some of it, "place" the first row's second line.
            // Then "click" picks a row as a mouse click does, or "return" presses ↩; "shown" is the page after it.
            let ctl = SettingsWindowController.shared
            let found = ctl.qaSearch(step["query"] as? String ?? "")
            var ok = true
            if let want = step["listed"] as? [String] { ok = found == want }
            if let want = step["first"] as? String { ok = ok && found.first == want }
            if let want = step["has"] as? [String] { ok = ok && Set(want).isSubset(of: found) }
            let place = found.first.flatMap { ctl.qaResultPlace($0) }
            if let want = step["place"] as? String { ok = ok && place == want }
            if let id = step["click"] as? String { ok = ctl.qaClickRow(id) && ok }
            if step["return"] as? Bool == true { ok = ctl.qaReturn() && ok }
            if let want = step["shown"] as? String { ok = ok && ctl.currentPane == want }
            record(step, ok: ok, ["listed": found, "place": place ?? "", "shown": ctl.currentPane, "title": ctl.window?.title ?? ""])
            done()

        case "demoVolumes":
            // [{"name", "free", "local", "internal"}]: the sidebar shows these instead of the mounted volumes.
            let list = step["volumes"] as? [[String: Any]] ?? []
            wc.sidebar.demoVolumes = list.map { v in
                let name = v["name"] as? String ?? ""
                return (path: v["path"] as? String ?? "/Volumes/" + name,
                        info: SidebarController.VolumeInfo(name: name, free: v["free"] as? String ?? "", isLocal: v["local"] as? Bool ?? true,
                                                 isInternal: v["internal"] as? Bool ?? false))
            }
            // Locations' cloud folders: these ([{"provider", "account", "path"}]), or none, never this Mac's accounts.
            wc.sidebar.demoClouds = (step["clouds"] as? [[String: Any]] ?? []).map { c in
                CloudLocation.Entry(path: (c["path"] as? String ?? "/").expandingHome, provider: c["provider"] as? String ?? "",
                                    account: c["account"] as? String ?? "")
            }
            // The panes show the startup volume's made-up free space, not this Mac's.
            PaneController.demoFreeSpace = list.first { $0["path"] as? String == "/" }?["free"] as? String
            for p in wc.panes { p.reload() }
            record(step)
            done()

        case "renderView":
            // README close-up: the type filter and the item count under it, drawn at "scale" (3) times, so it stays sharp
            // on a 1x screen.
            let p = pane(step)
            let scale = step["scale"] as? Double ?? 3
            let u = p.typeBar.frame.union(p.countLabel.frame)
            let r = NSRect(x: u.minX - 12, y: p.typeBar.frame.minY + 1, width: u.width + 18, height: p.countLabel.frame.maxY + 3 - (p.typeBar.frame.minY + 1))
                .intersection(p.container.bounds)
            if let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(r.width * scale), pixelsHigh: Int(r.height * scale),
                                          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                          bytesPerRow: 0, bitsPerPixel: 0) {
                rep.size = r.size
                p.container.cacheDisplay(in: r, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("\(step["name"] as? String ?? "view").png"))
            }
            record(step)
            done()

        case "capture":
            // README screenshots (screenshots.py): the window ids and frames go to <name>.capture.json, screenshots.py
            // captures them with screencapture and writes <name>.done. Then the script goes on.
            let name = step["name"] as? String ?? "capture-\(index)"
            var seen = Set<Int>()
            let windows = ([wc.window] + (wc.window?.childWindows ?? []) + [wc.window?.attachedSheet])
                .compactMap { $0 }.filter { $0.isVisible && seen.insert($0.windowNumber).inserted }
            let list = windows.map { w -> [String: Any] in
                ["id": w.windowNumber, "x": w.frame.minX, "y": w.frame.minY, "w": w.frame.width, "h": w.frame.height,
                 "scale": w.backingScaleFactor]
            }
            let doneFile = out.appendingPathComponent("\(name).done")
            try? FileManager.default.removeItem(at: doneFile)
            // Active again, in case another app took the focus: the traffic lights only show their colours then.
            if ProcessInfo.processInfo.environment["FILEE_QA_ACTIVATE"] == "1" && !NSApp.isActive {
                NSApp.activate(ignoringOtherApps: true)
                Thread.sleep(forTimeInterval: 0.3)
            }
            if let data = try? JSONSerialization.data(withJSONObject: ["windows": list]) {
                try? data.write(to: out.appendingPathComponent("\(name).capture.json"))
            }
            let start = Date()
            func poll() {
                if FileManager.default.fileExists(atPath: doneFile.path) || Date().timeIntervalSince(start) > 60 {
                    record(step, ok: FileManager.default.fileExists(atPath: doneFile.path))
                    done()
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: poll)
                }
            }
            poll()

        case "foldFavourite":
            // The chevron of 1 favourite, as a click on it.
            let ok = wc.sidebar.toggle(path: (step["path"] as? String ?? "").expandingHome)
            record(step, ok: ok, ["favourites": wc.sidebar.favouritesOutline])
            done()

        case "click":
            // "titleCopy" or "pathField": mouse down and up at the view's centre, through NSWindow.sendEvent.
            guard let window = wc.window else { record(step, ok: false); done(); return }
            let p = pane(step)
            let targets: [String: NSView] = ["titleCopy": wc.topBar.title.copyButton, "titleTheme": wc.statusBar.themeButton]
            let target = step["target"] as? String ?? ""
            let typeButton = target.hasPrefix("type:") ? FileTypeFilter(rawValue: String(target.dropFirst(5))).flatMap { p.typeBar.button(for: $0) } : nil
            let view = targets[target] ?? typeButton ?? (p.pathField.isHidden ? p.crumbs : p.pathField)
            // The path: the free space after the last folder, where a click opens it for typing.
            let point = view.convert(NSPoint(x: view === p.crumbs ? view.bounds.maxX - 2 : view.bounds.midX, y: view.bounds.midY), to: nil)
            Clipboard.board.clearContents()
            func mouse(_ type: NSEvent.EventType) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            if let up = mouse(.leftMouseUp) { NSApp.postEvent(up, atStart: false) }
            if let down = mouse(.leftMouseDown) { window.sendEvent(down) }
            record(step, ["clipboard": Clipboard.board.string(forType: .string) ?? ""])
            done()

        case "addTabs":
            // New tabs in 1 pane, as ⌘T opens them: the tab overflow (worst suite, 40 tabs).
            let p = pane(step)
            for _ in 0..<(step["count"] as? Int ?? 1) { p.newTab() }
            p.container.layoutSubtreeIfNeeded()
            record(step, ["tabs": p.tabs.count])
            done()

        case "tabOverflow":
            // The chevron's menu of hidden tabs. "choose": "first" or "last" picks that item, as a click in the menu does.
            let p = pane(step)
            p.container.layoutSubtreeIfNeeded()
            let menu = p.tabStrip.overflowMenu()
            let listed = menu.items.map(\.tag)
            var ok = listed == p.tabStrip.hiddenTabs && !listed.contains(p.activeTab)
            var chosen = -1
            if let pick = step["choose"] as? String {
                let item = pick == "last" ? menu.items.last : menu.items.first
                if let item { chosen = item.tag; p.tabStrip.choseHidden(item) } else { ok = false }
                p.container.layoutSubtreeIfNeeded()
                ok = ok && p.activeTab == chosen && p.tabStrip.activeTabInView && !p.tabStrip.hiddenTabs.contains(chosen)
            }
            record(step, ok: ok, ["listed": listed.count, "chosen": chosen, "activeTab": p.activeTab, "hidden": p.tabStrip.hiddenTabs.count])
            done()

        case "touch":
            // A file that appears in the folder from outside Filee (Dropbox, a script): FSEvents reloads the pane.
            // "text" fills it; "bytes" gives it a size (zeros), as the Size Browser's FSEvents test needs.
            let path = (step["path"] as? String ?? "").expandingHome
            let ok = FileManager.default.createFile(atPath: path, contents: (step["text"] as? String).map { Data($0.utf8) } ?? Data(count: step["bytes"] as? Int ?? 0))
            record(step, ok: ok)
            done()

        case "remove":
            // A file or folder that goes away outside Filee. Only in QA's own folder.
            let path = (step["path"] as? String ?? "").expandingHome
            record(step, ok: path.contains("/filee-qa") && (try? FileManager.default.removeItem(atPath: path)) != nil)
            done()

        case "settingsFile":
            // settings.json as an editor leaves it: "do": "break" (a typing mistake at its end), "same" (still exactly that),
            // "fix" (the text from before).
            let url = AppDelegate.shared.config.settingsURL
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            var ok = true
            switch step["do"] as? String {
            case "break":
                goodSettings = text
                brokenSettings = text + "}, oops"
                ok = (try? brokenSettings.write(to: url, atomically: true, encoding: .utf8)) != nil
            case "same": ok = !brokenSettings.isEmpty && text == brokenSettings
            default: ok = (try? goodSettings.write(to: url, atomically: true, encoding: .utf8)) != nil
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                self.record(step, ok: ok)
                done()
            }

        case "pastePath":
            // What ⌘V does in the open path field, without the real pasteboard.
            let editor = pane(step).pathField.currentEditor() as? NSTextView
            editor?.insertText(step["text"] as? String ?? "", replacementRange: editor?.selectedRange() ?? NSRange())
            record(step, ok: editor != nil)
            done()

        case "screenshot":
            // "target": "info" draws the Get Info panel instead of the window.
            screenshot(step["name"] as? String ?? "shot-\(index)", of: shotTarget(step), background: shotBackground(step))
            record(step)
            done()

        case "measure":
            let p = pane(step)
            let start = ProcessInfo.processInfo.systemUptime
            p.folderModel.load(sync: true)
            let listMs = (ProcessInfo.processInfo.systemUptime - start) * 1000
            // Filter: 1 keystroke over the folder's items.
            let fStart = ProcessInfo.processInfo.systemUptime
            p.folderModel.query = step["query"] as? String ?? "a"
            let filterMs = (ProcessInfo.processInfo.systemUptime - fStart) * 1000
            p.folderModel.query = ""
            let before = Double(AppDelegate.memoryFootprint()) / 1_048_576
            if step["relief"] as? Bool == true { malloc_zone_pressure_relief(nil, 0) }
            let mem = Double(AppDelegate.memoryFootprint()) / 1_048_576
            // "budgetMs": the reload on screen (listing, rows, the selection carried over) must fit in it.
            let listBudget = step["budgetMs"] as? Double ?? 0
            record(step, ok: listBudget == 0 || listMs <= listBudget, ["path": p.path, "items": p.folderModel.items.count, "list_ms": listMs.rounded(), "lister_ms": p.folderModel.loadMilliseconds, "filter_ms": filterMs.rounded(),
                          "memory_mb": mem.rounded(), "memory_before_relief_mb": before.rounded(),
                          "memory_peak_mb": (Double(AppDelegate.memoryFootprintPeak()) / 1_048_576).rounded(), "launch_ms": AppDelegate.shared.launchMilliseconds])
            done()

        case "dividerGrip":
            // The pointer over the line between the panes (`hover`), or a double-click on it (`doubleClick`).
            if let h = step["hover"] as? Bool { wc.qaDividerHover(h) }
            if step["doubleClick"] as? Bool == true { wc.qaDividerDoubleClick() }
            record(step)
            done()

        case "ticks":
            DifferenceTicksQA.run(step, window: wc) { ok, extra in
                self.record(step, ok: ok, extra)
                done()
            }

        case "spine":
            // The Spine (SPEC 3). First "press": "copy" or "move", a click where the button is drawn. Then the checks, tried
            // until they hold or "ms" (default 0) is over: "offered", "toLeft", "copyTip"/"moveTip" (contains), "canMove",
            // "placed" (centred on the line and the grip, on top there, with the rest of the line left to the divider),
            // "flow" (a copy fills the line), "atLeast"/"below" (its share on screen), "held" (paused, grey).
            let s = wc.spine
            var pressed = true
            if let press = step["press"] as? String {
                let b = press == "move" ? s.moveButton : s.copyButton
                let at = b.convert(NSPoint(x: b.bounds.midX, y: b.bounds.midY), to: wc.root.superview)
                pressed = wc.root.hitTest(at) === b
                if pressed { b.performClick(nil) }
            }
            let limit = Date().addingTimeInterval((step["ms"] as? Double ?? 0) / 1000)
            func placed() -> Bool {
                guard let grip = wc.qaDividerGrip, s.qaOffered else { return false }
                func hit(_ p: NSPoint) -> NSView? { wc.root.hitTest(wc.root.convert(p, to: wc.root.superview)) }
                let card = s.convert(s.qaCapsule, to: wc.root), copy = s.copyButton.convert(s.copyButton.bounds, to: wc.root)
                let move = s.moveButton.convert(s.moveButton.bounds, to: wc.root)
                return abs(card.midX - grip.midX) < 1 && abs(card.midY - grip.midY) < 1 && copy.maxY <= grip.minY && move.minY >= grip.maxY
                    && hit(NSPoint(x: copy.midX, y: copy.midY)) === s.copyButton && hit(NSPoint(x: move.midX, y: move.midY)) === s.moveButton
                    && hit(NSPoint(x: grip.midX, y: grip.midY)) is ResizeHandle && hit(NSPoint(x: grip.midX, y: card.minY - 30)) is ResizeHandle
                    && !(hit(NSPoint(x: card.minX + 2, y: card.minY - 30)) is ResizeHandle)
            }
            func check() -> Bool {
                var ok = pressed
                if let v = step["offered"] as? Bool { ok = ok && s.qaOffered == v }
                if let v = step["toLeft"] as? Bool { ok = ok && s.copyButton.toLeft == v && s.moveButton.toLeft == v }
                if let v = step["copyTip"] as? String { ok = ok && (s.copyButton.toolTip ?? "").contains(v) }
                if let v = step["moveTip"] as? String { ok = ok && (s.moveButton.toolTip ?? "").contains(v) }
                if let v = step["canMove"] as? Bool { ok = ok && s.moveButton.isEnabled == v }
                if let v = step["placed"] as? Bool { ok = ok && placed() == v }
                if let v = step["flow"] as? Bool { ok = ok && (s.qaFlow != nil) == v }
                if let v = step["atLeast"] as? Double { ok = ok && (s.qaFlow ?? -1) >= v }
                if let v = step["below"] as? Double { ok = ok && (s.qaFlow ?? 2) < v }
                if let v = step["held"] as? Bool { ok = ok && s.qaFlowHeld == v }
                return ok
            }
            func look() {
                let ok = check()
                guard !ok, pressed, Date() < limit else {
                    record(step, ok: ok, ["pressed": pressed, "offered": s.qaOffered, "toLeft": s.copyButton.toLeft as Any, "copyTip": s.copyButton.toolTip ?? "",
                                          "moveTip": s.moveButton.toolTip ?? "", "canMove": s.moveButton.isEnabled, "placed": placed(),
                                          "flow": s.qaFlow as Any, "held": s.qaFlowHeld])
                    return done()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.01, execute: look)
            }
            look()

        case "dragDivider":
            // The divider between the panes, dragged (the handle's path) to `at` points from the left of the panes' room,
            // or to `fraction` of it.
            let room = Double(wc.panesW) - PaneSplit.divider
            let at = (step["at"] as? NSNumber)?.doubleValue ?? ((step["fraction"] as? NSNumber)?.doubleValue ?? 0.5) * room
            wc.setPaneSplit(PaneSplit.ratio(forDividerAt: at, total: Double(wc.panesW)), save: false)
            record(step)
            done()

        case "action":
            ActionRunner.shared.run(named: step["name"] as? String ?? "", in: wc)
            DispatchQueue.main.asyncAfter(deadline: .now() + ((step["wait"] as? Double) ?? 1500) / 1000) {
                self.record(step)
                done()
            }

        // MARK: UX ops: the mouse paths, without a real mouse

        case "bar":
            // A click on a top bar button by id ("cut", "viewColumns"…), as the capsule sends it; a group AppKit has put in
            // the » overflow menu is clicked there ("via": "overflow"). "toggleFilter" is the filter field's own
            // button: it arms the filter (the old Filter button). Menu buttons: "barMenu".
            let id = step["id"] as? String ?? ""
            if id == "toggleFilter" {
                guard wc.topBar.searchItem != nil else { record(step, ok: false, ["error": "no filter field"]); done(); return }
                wc.perform("toggleFilter")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.record(step); done() }
                return
            }
            guard let via = wc.topBar.qaClick(id) else {
                record(step, ok: false, ["error": "no enabled button", "layout": wc.topBar.qaLayout.items]); done(); return
            }
            if !id.hasPrefix("toggle"), (wc.window?.firstResponder as? NSTextView)?.isFieldEditor != true { wc.activePane.focusContent() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.record(step, ["via": via]); done() }

        case "barMouse":
            // A press on a top bar button with mouse events, let go on it or, with "out", below the bar (nothing happens then).
            // Checks: "voice": what VoiceOver gets for it (role, on or off, enabled), from
            // the element it read before the press: it doesn't ask for the buttons again.
            guard let (seg, i) = wc.topBar.qaSegments(step["id"] as? String ?? ""), let w = seg.window else {
                record(step, ok: false, ["error": "no button"]); done(); return
            }
            let e = seg.accessibilityChildren()?[i] as? NSAccessibilityElement
            let at = seg.convert(NSPoint(x: seg.rects[i].midX, y: seg.rects[i].midY), to: nil)
            func event(_ type: NSEvent.EventType, _ p: NSPoint) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            var ok = seg.superview.map { seg.hitTest($0.convert(at, from: nil)) === seg } ?? false
            if let down = event(.leftMouseDown, at) {
                let out = step["out"] as? Bool == true ? NSPoint(x: at.x, y: at.y - 200) : at
                // Greyed: nothing waits for the button to come up.
                if seg.isEnabled(forSegment: i) {
                    if out != at, let drag = event(.leftMouseDragged, out) { NSApp.postEvent(drag, atStart: false) }
                    if let up = event(.leftMouseUp, out) { NSApp.postEvent(up, atStart: false) }
                }
                seg.mouseDown(with: down)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                let voice: [String: Any] = ["role": e?.accessibilityRole()?.rawValue ?? "", "label": e?.accessibilityLabel() ?? "",
                                            "enabled": e?.isAccessibilityEnabled() ?? false, "on": (e?.accessibilityValue() as? Int) == 1]
                if let want = step["voice"] as? [String: Any] { ok = ok && want.allSatisfy { ($0.value as? NSObject) == (voice[$0.key] as? NSObject) } }
                self.record(step, ok: ok, ["voice": voice])
                done()
            }

        case "barFront":
            // Draws the top bar's buttons as in the front window ("on"), for a picture: QA never brings Filee to the front.
            TopBarSegments.drawsAsMain = step["on"] as? Bool ?? true
            wc.topBar.styleChanged()
            record(step, [:]); done()

        case "barMenu":
            // A top bar menu button ("newMenu", "typeMenu", "sortMenu", "stackMenu") and the item picked in its menu.
            let id = step["id"] as? String ?? ""
            guard wc.topBar.qaSegments(id) != nil, let menu = wc.commandBarMenu(id) else {
                record(step, ok: false, ["error": "no menu"]); done(); return
            }
            let titles = menuTitles(menu)
            let ok = pick(menu, step["pick"] as? String)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.record(step, ok: ok, ["items": titles]); done() }

        case "barLayout":
            // The top bar at this width: every default group in it, in order, the folder title and Back/Forward
            // on screen, and whatever doesn't fit in AppKit's » overflow menu (never off the window's edge).
            let tb = wc.topBar
            tb.toolbar.validateVisibleItems()
            wc.window?.layoutIfNeeded()
            let (items, overflow) = tb.qaLayout
            let defaults = TopBarLayout.defaultOrder
            var ok = defaults.allSatisfy(items.contains) && wc.toolbarVisible
            ok = ok && !overflow.contains("nav") && !overflow.contains(TopBarLayout.title)
            if let w = step["maxOverflow"] as? Int { ok = ok && overflow.count <= w }
            if let w = step["minOverflow"] as? Int { ok = ok && overflow.count >= w }
            // Every capsule on screen sits inside the window, and no 2 overlap.
            var frames: [String: NSRect] = [:]
            for (gid, seg) in tb.segments where seg.window != nil && !overflow.contains(gid) {
                frames[gid] = seg.convert(seg.bounds, to: nil)
            }
            let width = wc.window?.frame.width ?? 0
            let outside = frames.filter { $0.value.minX < 0 || $0.value.maxX > width + 0.5 }.map(\.key)
            var overlaps: [String] = []
            let ids = frames.keys.sorted()
            for (i, a) in ids.enumerated() {
                for b in ids[(i + 1)...] where frames[a]!.insetBy(dx: 0.5, dy: 0.5).intersects(frames[b]!) { overlaps.append("\(a)+\(b)") }
            }
            // Each group on its own glass: macOS joins items that touch into 1 long capsule.
            var joined: [String] = []
            let row = frames.sorted { $0.value.minX < $1.value.minX }
            for (a, b) in zip(row, row.dropFirst()) where b.value.minX - a.value.maxX < 4 { joined.append("\(a.key)+\(b.key)") }
            ok = ok && outside.isEmpty && overlaps.isEmpty && joined.isEmpty
            record(step, ok: ok, ["items": items, "overflow": overflow, "outside": outside, "overlaps": overlaps, "joined": joined,
                                  "filter": wc.topBar.searchItem.map { NSStringFromRect($0.searchField.convert($0.searchField.bounds, to: nil)) } ?? "",
                                  "frames": frames.mapValues { NSStringFromRect($0) }, "height": wc.titleBarHeight])
            done()

        case "windowShot":
            // The window as macOS draws it, glass and traffic lights included: qa.py runs `screencapture -l` for the
            // request file and writes <name>.png. Without Screen Recording permission no picture comes: "captured" false.
            // "sidebar": the colour of an empty spot of the sidebar in it, 0 to 255, "apart" from another picture's by 1 or more,
            // or the "same" (within 1).
            let name = step["name"] as? String ?? "window-\(index)"
            let png = out.appendingPathComponent(name + ".png")
            let request = out.appendingPathComponent(name + ".capture")
            try? FileManager.default.removeItem(at: png)
            let wid = "\(wc.window?.windowNumber ?? 0)"
            try? wid.write(to: request, atomically: true, encoding: .utf8)
            var start = ProcessInfo.processInfo.systemUptime, again = step["sidebar"] != nil
            func poll() {
                let have = FileManager.default.fileExists(atPath: png.path)
                    && !FileManager.default.fileExists(atPath: request.path)
                if have || ProcessInfo.processInfo.systemUptime - start > 6 {
                    try? FileManager.default.removeItem(at: request)
                    guard let what = step["sidebar"] as? [String: Any] else {
                        self.record(step, ["captured": have])
                        return done()
                    }
                    // A colour that wasn't seen isn't right: 1 more try, then the step fails.
                    if !have {
                        guard again else {
                            self.record(step, ok: false, ["captured": false, "error": "no picture came"])
                            return done()
                        }
                        again = false
                        start = ProcessInfo.processInfo.systemUptime
                        try? wid.write(to: request, atomically: true, encoding: .utf8)
                        return DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: poll)
                    }
                    var ok = false, now: [Double] = []
                    if let w = self.wc.window, let c = Self.colour(png, NSRect(x: 100, y: 700, width: 40, height: 40), of: w.frame.size) {
                        now = c
                        self.qaShotColours[name] = c
                        ok = true
                        for (key, far) in [("apart", true), ("same", false)] {
                            guard let other = what[key] as? String else { continue }
                            guard let then = self.qaShotColours[other] else { ok = false; continue }
                            let by = zip(c, then).map { abs($0 - $1) }.max() ?? 0
                            ok = ok && (far ? by >= what["by"] as? Double ?? 3 : by <= 1)
                        }
                    }
                    self.record(step, ok: ok, ["captured": true, "colour": now])
                    done()
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: poll)
                }
            }
            poll()

        case "toolbarMenu":
            // The right-click menu on a capsule ("group", default views): Icon Only, Icon and Text, Customize Toolbar…,
            // the mode checked, and "pick" chosen as a click would.
            let gid = step["group"] as? String ?? "views"
            guard let menu = wc.topBar.segments[gid]?.menu else { record(step, ok: false, ["error": "no capsule"]); done(); return }
            menu.delegate?.menuNeedsUpdate?(menu)
            let checked = menu.items.filter { $0.state == .on }.map(\.title)
            let titles = menuTitles(menu)
            var ok = ["Icon Only", "Icon and Text", "Customize Toolbar…"].allSatisfy(titles.contains)
            if let want = step["checked"] as? String { ok = ok && checked == [want] }
            if let p = step["pick"] as? String { ok = ok && pick(menu, p) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.record(step, ok: ok, ["items": titles, "checked": checked]); done() }

        case "filterField":
            // Typing in the top bar's filter field, 1 character at a time as the field sends each; "" clears it.
            guard let field = wc.topBar.searchItem?.searchField, let action = field.action else {
                record(step, ok: false, ["error": "no filter field"]); done(); return
            }
            let text = step["text"] as? String ?? ""
            var typed = ""
            for c in text {
                typed.append(c)
                field.stringValue = typed
                NSApp.sendAction(action, to: field.target, from: field)
            }
            if text.isEmpty {
                field.stringValue = ""
                NSApp.sendAction(action, to: field.target, from: field)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.record(step); done() }

        case "toolbarItems":
            // Customize Toolbar without the sheet: groups dragged in ("add") or out ("remove").
            wc.topBar.qaInsert(step["add"] as? [String] ?? [])
            wc.topBar.qaRemove(step["remove"] as? [String] ?? [])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self.wc.refreshCommandBar()
                self.record(step, ["items": self.wc.topBar.qaLayout.items])
                done()
            }

        case "typePath":
            // Types into the path field as the keyboard does ("text" replaces what's there), then waits for the suggestions.
            let p = pane(step)
            if !p.pathField.isEditable { p.editPath() }
            guard let editor = p.pathField.currentEditor() as? NSTextView else { record(step, ok: false, ["error": "no editor"]); done(); return }
            editor.insertText(step["text"] as? String ?? "", replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            // Whatever ↓ chose before, new text starts with nothing chosen, before its folders are in.
            let stale = p.suggestions.chosen?.name
            waitSuggestions(p) { ok in
                self.record(step, ok: ok && stale == nil, ["staleChoice": stale ?? "", "suggestions": p.suggestions.items.map(\.name)])
                done()
            }

        case "pathKey":
            // A key in the path field: down, up, return, tab or escape.
            let p = pane(step)
            let keys: [String: Selector] = ["down": #selector(NSResponder.moveDown(_:)), "up": #selector(NSResponder.moveUp(_:)),
                                            "return": #selector(NSResponder.insertNewline(_:)), "tab": #selector(NSResponder.insertTab(_:)),
                                            "escape": #selector(NSResponder.cancelOperation(_:))]
            guard let editor = p.pathField.currentEditor() as? NSTextView, let key = keys[step["key"] as? String ?? ""] else {
                record(step, ok: false, ["error": "no editor or key"]); done(); return
            }
            editor.doCommand(by: key)
            waitSuggestions(p) { ok in
                p.folderModel.load(sync: true)
                self.record(step, ok: ok, ["text": p.pathField.stringValue, "path": p.path])
                done()
            }

        case "suggestClick":
            // The mouse on a suggested folder: down and up through NSWindow.sendEvent.
            let p = pane(step)
            guard let window = wc.window, let point = p.suggestions.qaPoint(of: step["name"] as? String ?? "") else {
                record(step, ok: false, ["suggestions": p.suggestions.items.map(\.name)]); done(); return
            }
            func mouse(_ type: NSEvent.EventType) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            if let up = mouse(.leftMouseUp) { NSApp.postEvent(up, atStart: false) }
            if let down = mouse(.leftMouseDown) { window.sendEvent(down) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                p.folderModel.load(sync: true)
                self.record(step, ["path": p.path])
                done()
            }

        case "gitExpect":
            // As "expect", once Git has answered: checks again until it holds, at most "ms" (default 8 s).
            let limit = Date().addingTimeInterval((step["ms"] as? Double ?? 8000) / 1000)
            func poll() {
                let ok = GitCenter.shared.qaIdle && check(step)
                if ok || Date() > limit {
                    record(step, ok: ok, observed(step).merging(gitObserved(pane(step))) { a, _ in a })
                    done()
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { poll() }
                }
            }
            poll()

        case "gitMenu":
            // The branch's menu: "contains" these titles, "pick" one.
            let p = pane(step)
            let menu = p.gitBranch.branchMenu()
            let titles = menuTitles(menu)
            var ok = !p.gitBranch.isHidden
            if let want = step["contains"] as? [String] { ok = ok && want.allSatisfy(titles.contains) }
            if step["pick"] != nil { ok = ok && pick(menu, step["pick"] as? String) }
            p.folderModel.load(sync: true)
            record(step, ok: ok, ["items": titles, "path": p.path, "clipboard": Clipboard.board.string(forType: .string) ?? ""])
            done()

        case "crumbMenu":
            // The ">" after a folder in the path: the folders inside it, and the one picked.
            let p = pane(step)
            guard let menu = p.crumbs.qaChildrenMenu(after: step["title"] as? String ?? "") else {
                record(step, ok: false, ["crumbs": p.crumbs.titles]); done(); return
            }
            let titles = menuTitles(menu)
            var ok = true
            if let want = step["contains"] as? [String] { ok = want.allSatisfy(titles.contains) }
            if step["pick"] != nil { ok = ok && pick(menu, step["pick"] as? String) }
            p.folderModel.load(sync: true)
            record(step, ok: ok, ["items": titles, "path": p.path])
            done()

        case "historyMenu":
            // Right-click on Back or Forward: the folders, newest first, and the one picked.
            let p = pane(step)
            guard let menu = p.qaHistoryMenu(back: step["back"] as? Bool ?? true) else { record(step, ok: false); done(); return }
            let titles = menuTitles(menu)
            var ok = true
            if let want = step["items"] as? [String] { ok = titles == want }
            if step["pick"] != nil { ok = ok && pick(menu, step["pick"] as? String) }
            record(step, ok: ok, ["items": titles, "path": p.path])
            done()

        case "tab":
            // A tab's mouse actions: "select" (a click), "close" (its ✕), "move" (a drag to index "to"), "drop" (files dropped on it),
            // "menu" (right-click, then "pick").
            let p = pane(step)
            let i = step["tab"] as? Int ?? 0
            var ok = p.tabs.indices.contains(i)
            var extra: [String: Any] = [:]
            switch step["action"] as? String ?? "" {
            case "select": if ok { p.tabStrip.select(i) }
            case "close": if ok { p.tabStrip.close(i) }
            case "move": if ok { p.tabStrip.onMove?(i, step["to"] as? Int ?? 0) }
            case "drop":
                let paths = (step["paths"] as? [String] ?? []).map { $0.expandingHome }
                // "refused": true for a tab that takes no drop.
                let took = ok && p.tabStrip.drop(on: i, urls: paths.map { URL(fileURLWithPath: $0) }, copy: step["copy"] as? Bool ?? false)
                let refused = step["refused"] as? Bool ?? false
                ok = ok && took != refused && (p.tabStrip.folder(of: i) == nil) == refused
            case "menu":
                if ok, let menu = p.tabStrip.menu(forTab: i) {
                    extra["items"] = menuTitles(menu)
                    if step["pick"] != nil { ok = pick(menu, step["pick"] as? String) }
                } else { ok = false }
            default: ok = false
            }
            extra["tabs"] = p.tabs.map { ($0.path as NSString).lastPathComponent }
            record(step, ok: ok, extra)
            done()

        case "sidebarOpen":
            // A click on a sidebar row by name ("row") in a section ("section": "Locations", "Tags", "Recent").
            let ok = wc.sidebar.qaOpen(step["row"] as? String ?? "", in: step["section"] as? String ?? "Locations")
            p0Load()
            record(step, ok: ok, ["path": wc.activePane.path, "search": wc.activePane.folderModel.search?.text ?? ""])
            done()

        case "sidebarMenu":
            // A sidebar row's right-click menu: its items ("items", exact) and the one picked. No "row": the section title's own.
            let section = step["section"] as? String ?? "Locations"
            guard let menu = (step["row"] as? String).map({ wc.sidebar.qaMenu($0, in: section) }) ?? wc.sidebar.qaHeaderMenu(section) else {
                record(step, ok: false); done(); return
            }
            let titles = menuTitles(menu)
            var ok = true
            if let want = step["items"] as? [String] { ok = titles == want }
            if step["pick"] != nil { ok = ok && pick(menu, step["pick"] as? String) }
            p0Load()
            record(step, ok: ok, ["items": titles, "path": wc.activePane.path])
            done()

        case "drive":
            // The drive bar of a pane: "click" a drive by name, "drop" paths on it, or its right-click "menu" (and "pick").
            let p = pane(step)
            let name = step["name"] as? String ?? ""
            var ok: Bool
            var extra: [String: Any] = [:]
            switch step["action"] as? String ?? "click" {
            case "drop":
                ok = p.driveBar.qaDrop((step["paths"] as? [String] ?? []).map { $0.expandingHome }, on: name, copy: step["copy"] as? Bool ?? true)
                if step["refused"] as? Bool == true { ok = !ok }
            case "menu":
                if let menu = p.driveBar.qaMenu(name) {
                    extra["items"] = menuTitles(menu)
                    ok = (step["items"] as? [String]).map { $0 == menuTitles(menu) } ?? true
                    if let want = step["checked"] as? [String] {
                        func on(_ m: NSMenu) -> [String] { m.items.flatMap { ($0.state == .on ? [$0.title] : []) + ($0.submenu.map(on) ?? []) } }
                        extra["checked"] = on(menu)
                        ok = ok && on(menu) == want
                    }
                    if step["pick"] != nil { ok = ok && pick(menu, step["pick"] as? String) }
                } else { ok = false }
            default:
                ok = p.driveBar.qaClick(name)
            }
            p.folderModel.load(sync: true)
            extra["path"] = p.path
            extra["drives"] = p.driveBar.qaShown
            record(step, ok: ok, extra)
            done()

        case "recentMenu":
            // Go > Recent Folders, filled as when it opens: its items ("items" exact, "starts") and the one picked.
            guard let go = NSApp.mainMenu?.item(withTitle: "Go")?.submenu, let menu = go.item(withTitle: "Recent Folders")?.submenu else {
                record(step, ok: false); done(); return
            }
            RecentFoldersMenu.shared.fill(menu)
            let titles = menu.items.map(\.title)
            var ok = true
            if let want = step["items"] as? [String] { ok = titles == want }
            if let want = step["starts"] as? [String] { ok = ok && Array(titles.prefix(want.count)) == want }
            if step["pick"] != nil { ok = ok && pick(menu, step["pick"] as? String) }
            p0Load()
            record(step, ok: ok, ["items": titles, "path": wc.activePane.path])
            done()

        case "sidebarButton":
            // A section header button, by the start of its tooltip.
            let ok = wc.sidebar.qaHeaderButton(step["tip"] as? String ?? "")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.record(step, ok: ok, ["favourites": self.wc.sidebar.favouritesOutline]); done() }

        case "sidebarDrop":
            // Files dropped on a folder row of the sidebar ("copy": with ⌥).
            let paths = (step["paths"] as? [String] ?? []).map { $0.expandingHome }
            var ok = wc.sidebar.qaDrop(paths, onRow: canonicalFolder((step["row"] as? String ?? "").expandingHome), copy: step["copy"] as? Bool ?? false)
            if step["refused"] as? Bool == true { ok = !ok }
            record(step, ok: ok)
            done()

        case "toastAction":
            // A click on the message pill's action (Undo).
            let title = wc.toast.qaActionTitle
            let ok = wc.toast.qaRunAction()
            record(step, ok: ok, ["action": title])
            done()

        case "previewFold":
            // A click on the preview's Technical details row.
            let was = wc.qaPreviewTechnical
            wc.qaClickPreviewFold()
            record(step, ok: wc.qaPreviewTechnical != was, ["open": wc.qaPreviewTechnical])
            done()

        case "previewRemake":
            // The preview made while AppKit draws in the other theme: Filee Light on a Dark Mac, whatever this Mac uses.
            let other: NSAppearance.Name = AppDelegate.shared.isDark ? .aqua : .darkAqua
            wc.qaRemakePreview(drawingIn: NSAppearance(named: other)!)
            record(step, ok: wc.previewVisible)
            done()

        case "messageAction":
            // A click on a button under the message: `index` 0 (default) is the first, 1 the second (Paste).
            let p = pane(step)
            let i = (step["index"] as? NSNumber)?.intValue ?? 0
            let titles = p.qaMessageActions
            let title = i < titles.count ? titles[i] : ""
            let ok = p.qaRunMessageAction(index: i)
            record(step, ok: ok, ["action": title])
            done()

        case "infoLink":
            // A click on a link in the Get Info panel: "copy", "reveal", "finder" or "show" (Where).
            let want = step["link"] as? String ?? ""
            let links = InfoPanel.shared.qaLinks
            // "last": the last one of that name (Points to, after Where).
            let same = links.filter { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.path == want }
            guard let link = step["last"] as? Bool == true ? same.last : same.first else {
                record(step, ok: false, ["links": links.map(\.absoluteString)]); done(); return
            }
            var ok = InfoPanel.shared.qaClick(link)
            // "then": a 2nd link clicked in the same main-queue turn, before any background result can arrive
            // (Calculate then Cancel: a 48 MB checksum takes less than the 0.2 s wait).
            if let then = step["then"] as? String {
                if let next = InfoPanel.shared.qaLinks.first(where: { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.path == then }) {
                    ok = InfoPanel.shared.qaClick(next) && ok
                } else {
                    ok = false
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                self.pane(step).folderModel.load(sync: true)
                self.record(step, ok: ok, ["links": links.map(\.absoluteString)])
                done()
            }

        case "infoMenu":
            // A ▾ link in Get Info ("algorithm", "access" with "who": owner, group or everyone, "executable"): its menu's
            // titles (the checked 1 marked ✓; "titles" checks them), then "pick" chosen as a click in the open menu would.
            let want = step["link"] as? String ?? ""
            let who = step["who"] as? String
            let links = InfoPanel.shared.qaLinks
            guard let link = links.first(where: { u in
                let c = URLComponents(url: u, resolvingAgainstBaseURL: false)
                return c?.path == want && (who == nil || c?.queryItems?.first(where: { $0.name == "who" })?.value == who)
            }) else {
                record(step, ok: false, ["links": links.map(\.absoluteString)]); done(); return
            }
            let titles = InfoPanel.shared.qaMenuTitles(link)
            var ok = (step["titles"] as? [String]).map { $0 == titles } ?? true
            if let pick = step["pick"] as? String { ok = InfoPanel.shared.qaPick(link, pick) && ok }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self.pane(step).folderModel.load(sync: true)
                self.record(step, ok: ok, ["titles": titles, "mode": InfoPanel.shared.qaMode.map { String($0, radix: 8) } ?? ""])
                done()
            }

        case "waitChecksum":
            // Waits (up to "ms", default 15 s) for Get Info's checksum to finish. "state": done (default), failed or idle;
            // "digest": the digest it must give.
            let limit = (step["ms"] as? Double ?? 15000) / 1000
            let start = ProcessInfo.processInfo.systemUptime
            func poll() {
                let c = InfoPanel.shared.qaChecksum
                if c.state != "running" || ProcessInfo.processInfo.systemUptime - start > limit {
                    var ok = c.state == (step["state"] as? String ?? "done")
                    if let d = step["digest"] as? String { ok = ok && c.value == d }
                    let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
                    self.record(step, ok: ok, ["state": c.state, "value": c.value, "ms": ms])
                    done()
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: poll)
                }
            }
            poll()

        case "setClipboard":
            // Text on the (private) clipboard, as a copy from another app would put it there.
            Clipboard.board.clearContents()
            Clipboard.board.setString((step["text"] as? String ?? "").expandingHome, forType: .string)
            record(step)
            done()

        case "cancelCut":
            // The ✕ after "N items cut" in the status bar.
            let b = wc.statusBar.cutCancel
            let ok = !b.isHidden
            if ok { b.performClick(nil) }
            record(step, ok: ok)
            done()

        case "inlineRename":
            // Rename in place (the command bar's Rename, a slow click): the field opens over the name. With "name":
            // the new name typed and Return pressed; with "cancel": Esc.
            // "start": false types into a field that is already open (New Folder opens one). "leave": the name typed, then a
            // click in the other pane: the keyboard stays there. "hold": typed and left open. "reload": false leaves the folder as the view shows it.
            let ok = step["start"] as? Bool == false ? true : wc.perform("rename")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                let editor = self.wc.window?.firstResponder as? NSTextView
                var opened = ok && editor?.isFieldEditor == true
                if let name = step["name"] as? String, let editor {
                    editor.selectAll(nil)
                    editor.insertText(name, replacementRange: editor.selectedRange())
                    if step["leave"] as? Bool == true { self.wc.otherPane.focusContent() } else if step["hold"] == nil { editor.insertNewline(nil) }
                } else if step["cancel"] as? Bool == true, let editor {
                    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
                }
                if step["hold"] == nil, step["name"] != nil || step["cancel"] != nil { opened = opened && !(self.wc.window?.firstResponder is NSTextView) }
                // Where the field sits: a field under the rows is open but can't be seen.
                var extra: [String: Any] = [:]
                // "visible": the field shows on top: not hidden, fully inside its visible rect, and a click at its
                // centre lands on it (no row or overlay above it). cacheDisplay can't draw it in columns and
                // thumbnails, so this is the check that it is really there for the user.
                if step["visible"] as? Bool == true {
                    var seen = false
                    // visibleRect can reach past the bounds (views don't clip since macOS 14): the bounds must lie inside it.
                    // hitTest takes a point in the superview's coordinates: the content view is flipped, its theme frame isn't.
                    if let field = editor?.delegate as? NSTextField, let content = self.wc.window?.contentView, let frame = content.superview,
                       !field.isHiddenOrHasHiddenAncestor, field.alphaValue > 0.99, field.visibleRect.intersection(field.bounds) == field.bounds {
                        let centre = field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
                        let hit = content.hitTest(frame.convert(centre, from: nil))
                        seen = hit.map { $0 === field || $0.isDescendant(of: field) } ?? false
                    }
                    opened = opened && seen
                    extra["seen"] = seen
                }
                if let field = editor?.delegate as? NSTextField, let sup = field.superview {
                    extra["field"] = ["in": String(describing: type(of: sup)), "frame": NSStringFromRect(field.frame),
                                      "index": sup.subviews.firstIndex(of: field) ?? -1, "of": sup.subviews.count,
                                      "visible": NSStringFromRect(field.visibleRect)]
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    if step["reload"] as? Bool != false {
                        for p in self.wc.panes { p.folderModel.load(sync: true) }
                    }
                    self.record(step, ok: opened, extra)
                    done()
                }
            }

        case "renameField":
            // A name is still being typed: "text" as typed so far, in the list's text size, its field over the name.
            let editor = wc.window?.firstResponder as? NSTextView, field = editor?.delegate as? NSTextField
            let view = wc.activePane.fileView
            let spot = (view as? ColumnsView)?.renameSpot ?? (view as? ThumbnailsView)?.renameSpot
            var ok = editor?.isFieldEditor == true && editor?.string == step["text"] as? String && field != nil
            let want = spot?.font.pointSize ?? Theme.listSize
            ok = ok && field?.font?.pointSize == want && editor?.font?.pointSize == want
            if let spot { ok = ok && field.map { NSEqualRects($0.frame, spot.rect) } == true } else { ok = ok && view is ListView }
            if let field { ok = ok && field.visibleRect.height >= min(field.bounds.height, field.bounds.width) - 1 }
            record(step, ok: ok, ["typed": editor?.string ?? "", "fieldFont": Double(field?.font?.pointSize ?? 0), "editorFont": Double(editor?.font?.pointSize ?? 0),
                                  "want": Double(want), "frame": NSStringFromRect(field?.frame ?? .zero), "spot": NSStringFromRect(spot?.rect ?? .zero)])
            done()

        // MARK: Disk search (SPEC 7.3)

        case "search":
            // A search run as the search box runs it ("walk": true is Search Without Spotlight), then wait for the results.
            let p = pane(step)
            wc.activate(pane: p.index)
            p.search(SearchSpec(text: step["text"] as? String ?? "", base: (step["base"] as? String)?.expandingHome ?? p.path,
                                walk: step["walk"] as? Bool == true))
            waitSearch(step, p, done: done)

        case "searchBox":
            // The search box as typed: ⌥⌘S's field (or the path field with "path": true), the text, then Return.
            let p = pane(step)
            wc.activate(pane: p.index)
            if step["path"] as? Bool == true { p.editPath() } else { p.editSearch(prefill: step["prefill"] as? String) }
            // "contents": a click on the Names / Contents switch beside the box first.
            if let c = step["contents"] as? Bool { clickSearchSwitch(p, contents: c) }
            guard let editor = p.pathField.currentEditor() as? NSTextView else { record(step, ok: false, ["error": "no editor"]); done(); return }
            if let t = step["text"] as? String { editor.string = t }
            _ = p.control(p.pathField, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
            waitSearch(step, p, done: done)

        case "waitSearch":
            waitSearch(step, pane(step), done: done)

        case "searchSwitch":
            // The Names / Contents switch beside an open search box, clicked: "contents": true or false.
            let p = pane(step)
            let shown = !p.searchSwitch.isHidden
            if shown { clickSearchSwitch(p, contents: step["contents"] as? Bool ?? true) }
            // A turn later: the box must still be edited (it closed on the click once).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                let ok = shown && p.editingSearch && p.pathField.currentEditor() != nil
                self.record(step, ok: ok, ["segment": p.searchSwitch.selectedSegment, "editing": p.editingSearch,
                                           "firstResponder": String(describing: self.wc.window?.firstResponder.map { type(of: $0) })])
                done()
            }

        case "duplicates":
            // Starts on "path", waits for completion, then uses the same selection and Trash buttons as a click.
            if let path = step["path"] as? String { DuplicatesWindow.show(path.expandingHome, in: wc) }
            if step["stop"] as? Bool == true { DuplicatesWindow.current?.stopSearch() }
            let limit = Date().addingTimeInterval(30)
            func pollDuplicates() {
                if let d = DuplicatesWindow.current, d.isRunning || d.applying, Date() < limit {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: pollDuplicates)
                    return
                }
                guard let d = DuplicatesWindow.current else {
                    self.record(step, ok: step["closed"] as? Bool == true, ["closed": true])
                    done()
                    return
                }
                if let tick = step["tick"] as? Int { d.qaTick(tick, step["value"] as? Bool ?? true) }
                if let index = step["keepSet"] as? Int, let path = step["keep"] as? String { d.qaKeep(index, path.expandingHome) }
                var ok = !d.isRunning && !d.applying
                let sets = d.selection.sets
                if let n = step["sets"] as? Int { ok = ok && sets.count == n }
                if let paths = step["kept"] as? [String] { ok = ok && sets.map(\.kept) == paths.map(\.expandingHome) }
                if let n = step["ticked"] as? Int { ok = ok && d.selection.totals.files == n }
                if let title = step["button"] as? String { ok = ok && d.buttonTitle == title }
                if let text = step["statusContains"] as? String { ok = ok && d.statusText.contains(text) }
                // A key pressed in the window: "stays" is whether the window keeps it from the menu bar.
                if let keys = step["keys"] as? String, let window = d.window, let ev = self.keyEvent(keys, window: window) {
                    ok = ok && window.performKeyEquivalent(with: ev) == (step["stays"] as? Bool ?? true)
                }
                // Menu items while this window has the keyboard: these are off, those stay on.
                for (key, want) in [("menuBlocked", false), ("menuAllowed", true)] {
                    for path in step[key] as? [[String]] ?? [] {
                        var items = NSApp.mainMenu?.items ?? []
                        for title in path.dropLast() { items = items.first { $0.title == title }?.submenu?.items ?? [] }
                        let item = items.first { $0.title.hasPrefix(path.last ?? "") }
                        ok = ok && DuplicatesWindow.qaWithKeyboard { item.map { AppDelegate.shared.validateMenuItem($0) } } == want
                    }
                }
                if let name = step["shot"] as? String, let view = d.window?.contentView {
                    let appearance = d.window?.appearance
                    for (suffix, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                        d.window?.appearance = NSAppearance(named: look)
                        view.layoutSubtreeIfNeeded()
                        self.screenshot(name + "-" + suffix, of: view, background: Theme.bg)
                    }
                    d.window?.appearance = appearance
                }
                let info: [String: Any] = ["sets": sets.count, "kept": sets.map(\.kept), "ticked": d.selection.totals.files,
                                           "status": d.statusText, "button": d.buttonTitle]
                func finishDuplicates() {
                    if step["close"] as? Bool == true { d.close() }
                    self.record(step, ok: ok, info)
                    done()
                }
                if step["apply"] as? Bool == true {
                    d.apply()
                    func waitForTrash() {
                        if d.applying, Date() < limit {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: waitForTrash)
                        } else { ok = ok && !d.applying; finishDuplicates() }
                    }
                    waitForTrash()
                } else { finishDuplicates() }
            }
            pollDuplicates()

        case "selectPattern":
            // Edit > Select by Pattern…: opened if it isn't ("open": "menu" clicks the menu item, else the command),
            // filled as typed ("text", "regex", "add", "caseSensitive"), counted, drawn ("shot", light and dark), then
            // "apply": true clicks Select, "cancel": true clicks Cancel.
            let p = pane(step)
            wc.activate(pane: p.index)
            if !SelectPatternSheet.isOpen { _ = wc.perform("selectPattern") }
            var ok = SelectPatternSheet.isOpen
            if let t = step["text"] as? String {
                ok = ok && SelectPatternSheet.qaFill(t, regex: step["regex"] as? Bool == true, add: step["add"] as? Bool == true,
                                                     caseSensitive: step["caseSensitive"] as? Bool == true)
            }
            // "typeAndSelect": typed, and Select clicked before the count.
            if let t = step["typeAndSelect"] as? String { ok = ok && SelectPatternSheet.qaTypeAndSelect(t) }
            let status = SelectPatternSheet.qaStatus ?? "", button = SelectPatternSheet.qaButtonTitle ?? ""
            if let want = step["statusContains"] as? String { ok = ok && status.contains(want) }
            if let want = step["button"] as? String { ok = ok && button == want }
            func finish() {
                if step["apply"] as? Bool == true { ok = SelectPatternSheet.qaApply() && ok }
                if step["cancel"] as? Bool == true { SelectPatternSheet.qaCancel() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    self.record(step, ok: ok, ["status": status, "button": button, "selected": self.names(p.selectedItems)])
                    done()
                }
            }
            guard let name = step["shot"] as? String, let v = SelectPatternSheet.qaContentView else { return finish() }
            for (suffix, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                v.window?.appearance = NSAppearance(named: look)
                v.layoutSubtreeIfNeeded()
                screenshot(name + "-" + suffix, of: v, background: .windowBackgroundColor)
            }
            v.window?.appearance = nil
            finish()

        case "compareBar":
            // A click on a button of a pane's compare bar: "select" (Select Differences), "only" (Differences Only), "end".
            let p = pane(step)
            let ok = CompareQA.click(step["click"] as? String ?? "", pane: p)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                self.record(step, ok: ok, ["compare": CompareQA.observed(self.wc), "selected": self.names(p.selectedItems)])
                done()
            }

        case "contextPick":
            // A right-click menu item on the selection (or the empty area with "empty": true), picked as a click does.
            let p = pane(step)
            let menu = wc.contextMenu(for: step["empty"] as? Bool == true ? [] : p.selectedItems, in: p)
            let titles = menuTitles(menu)
            let shown = visibleTitles(menu)
            let has = (step["has"] as? [String] ?? []).allSatisfy(shown.contains)
            let lacks = !(step["lacks"] as? [String] ?? []).contains(where: shown.contains)
            // "once": titles that show exactly 1 time, submenus included. "separatorBefore": items right under a separator.
            let once = (step["once"] as? [String] ?? []).allSatisfy { t in shown.filter { $0 == t }.count == 1 }
            let apart = (step["separatorBefore"] as? [String] ?? []).allSatisfy { t in
                menu.items.firstIndex { $0.title == t }.map { $0 > 0 && menu.items[$0 - 1].isSeparatorItem } ?? false
            }
            // "greyed": an item that shows but can't be clicked, "tip" part of its tooltip.
            var greyed = true
            if let title = step["greyed"] as? String {
                menu.update()
                let item = menuItem(title, in: menu)
                greyed = item?.isEnabled == false && (step["tip"] as? String).map { item?.toolTip?.contains($0) == true } ?? true
            }
            let ok = pick(menu, step["pick"] as? String) && has && lacks && once && apart && greyed
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                p.folderModel.load(sync: true)
                self.record(step, ok: ok, ["items": titles, "path": p.path])
                done()
            }

        case "folderMenuPick":
            // The right-click menu of a folder (a crumb, a tab): `folder`, and the item picked.
            let p = pane(step)
            let menu = wc.folderMenu((step["folder"] as? String ?? p.path).expandingHome, in: p)
            let ok = pick(menu, step["pick"] as? String)
            record(step, ok: ok, ["items": menuTitles(menu)])
            done()

        case "settingsPane":
            // A whole Settings page, as tall as it is, drawn off screen in light and dark: <name>-light.png and
            // <name>-dark.png. The switches animate to their new state: the page is drawn 0.6 s after the refresh.
            let name = step["name"] as? String ?? "settings-\(index)"
            guard let pane = SettingsWindowController.shared.qaPane(step["id"] as? String ?? "general") else {
                record(step, ok: false, ["error": "no such pane"])
                done()
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                for (suffix, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                    guard let appearance = NSAppearance(named: look) else { continue }
                    pane.appearance = appearance
                    pane.layoutSubtreeIfNeeded()
                    guard let rep = pane.bitmapImageRepForCachingDisplay(in: pane.bounds),
                          let canvas = pane.bitmapImageRepForCachingDisplay(in: pane.bounds) else { continue }
                    pane.cacheDisplay(in: pane.bounds, to: rep)
                    // cacheDisplay leaves the window's background out: paint it under the pane.
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvas)
                    appearance.performAsCurrentDrawingAppearance {
                        NSColor.windowBackgroundColor.setFill()
                        NSRect(origin: .zero, size: pane.bounds.size).fill()
                    }
                    rep.draw(in: NSRect(origin: .zero, size: pane.bounds.size), from: .zero, operation: .sourceOver,
                             fraction: 1, respectFlipped: true, hints: nil)
                    NSGraphicsContext.restoreGraphicsState()
                    try? canvas.representation(using: .png, properties: [:])?.write(to: self.out.appendingPathComponent("\(name)-\(suffix).png"))
                }
                pane.appearance = nil
                SettingsWindowController.shared.qaPaneDone()
                self.record(step, ["height": pane.stack.fittingSize.height])
                done()
            }

        case "shots":
            // The window in light, then in dark: <name>-light.png and <name>-dark.png. The theme goes back after.
            // Quietly: setTheme would show "Dark theme" over the message pill the step is there to capture.
            let name = step["name"] as? String ?? "shot-\(index)"
            let before = AppDelegate.shared.state.theme
            let frame = shotTarget(step) ?? wc.window?.contentView?.superview
            themed("light", frame) { light in
                self.screenshot(name + "-light", of: self.shotTarget(step), background: self.shotBackground(step), frame: true)
                self.themed("dark", frame) { dark in
                    self.screenshot(name + "-dark", of: self.shotTarget(step), background: self.shotBackground(step), frame: true)
                    AppDelegate.shared.setTheme(before, announce: false)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        self.record(step, ok: light && dark, self.themes(light, dark))
                        done()
                    }
                }
            }

        case "settingsShots":
            // Settings window pane "pane" drawn in light, then dark: <name>-light.png and <name>-dark.png.
            // The window comes up behind, without the focus (QA never activates Filee), and closes after.
            let name = step["name"] as? String ?? "settings-\(index)"
            let ctl = SettingsWindowController.shared
            guard ctl.qaShow(pane: step["pane"] as? String ?? "general") != nil else { record(step, ok: false); done(); return }
            let before = AppDelegate.shared.state.theme
            func shoot(_ suffix: String) {
                if let v = ctl.window?.contentView {
                    v.layoutSubtreeIfNeeded()
                    screenshot(name + suffix, of: v, background: .windowBackgroundColor)
                }
            }
            themed("light", ctl.window?.contentView) { light in
                shoot("-light")
                self.themed("dark", ctl.window?.contentView) { dark in
                    shoot("-dark")
                    AppDelegate.shared.setTheme(before, announce: false)
                    if step["keepOpen"] as? Bool != true { ctl.close() }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        self.record(step, ok: light && dark, self.themes(light, dark))
                        done()
                    }
                }
            }

        case "settingsSet":
            // A Settings window control set as a click would: "key" (a setting's id, column.<id>, favourites, jumps,
            // workspaceRows, accessRows) and "value".
            let ok = SettingsWindowController.shared.qaSet(step["key"] as? String ?? "", step["value"] ?? true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self.record(step, ok: ok)
                done()
            }

        case "settingsShow":
            // A pane of the Settings window, for a screenshot ("target": "settings"); not ordered in front.
            // Not "settingsPane": that op (the zip suite's) comes first in this switch and takes "id".
            let ok = SettingsWindowController.shared.qaShow(pane: step["pane"] as? String ?? "general") != nil
            record(step, ok: ok)
            done()

        case "settingsMemory":
            // What Settings costs, "rounds" times over: the memory held before it opens, open, after each section's page, after
            // it closes; and the ms to open it. Closing must drop the window ("alive" 0) and give its memory back: what is
            // held after the last close is at most "keepsMB" over the first close (the first open also loads macOS's own parts, once).
            // "opensUnderMB": what the window with 1 page may add. No pictures here: they are 20 MB each.
            let rounds = step["rounds"] as? Int ?? 3
            let sections = SettingsCatalog.sections.map(\.id)
            var log: [[String: Any]] = []
            var adds: [Double] = []
            var closed: [Double] = []
            var dropped = true
            func held() -> Double { (Double(AppDelegate.memoryHeld()) / 1_048_576 * 10).rounded() / 10 }
            func later(_ then: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: then) }
            func round(_ n: Int) {
                guard n < rounds else {
                    var ok = dropped
                    if let most = step["keepsMB"] as? Double, let first = closed.first, let last = closed.last { ok = ok && last - first <= most }
                    if let most = step["opensUnderMB"] as? Double, let last = adds.last { ok = ok && last <= most }
                    record(step, ok: ok, ["rounds": log, "dropped": dropped])
                    done()
                    return
                }
                let before = held()
                let start = CACurrentMediaTime()
                _ = SettingsWindowController.shared.qaShow(pane: sections[0])
                SettingsWindowController.shared.window?.displayIfNeeded()
                let ms = ((CACurrentMediaTime() - start) * 1000).rounded()
                var pages: [String] = []
                func page(_ i: Int) {
                    guard i < sections.count else {
                        SettingsWindowController.shared.close()
                        later {
                            closed.append(held())
                            dropped = dropped && SettingsWindowController.alive == 0
                            log.append(["before": before, "opened": before + (adds.last ?? 0), "openMs": ms, "pages": pages, "closed": closed.last ?? 0,
                                        "alive": SettingsWindowController.alive])
                            round(n + 1)
                        }
                        return
                    }
                    _ = SettingsWindowController.shared.qaShow(pane: sections[i])
                    SettingsWindowController.shared.window?.displayIfNeeded()
                    later {
                        pages.append("\(sections[i]) \(held())")
                        page(i + 1)
                    }
                }
                later {
                    adds.append(held() - before)
                    page(1)
                }
            }
            if SettingsWindowController.created { SettingsWindowController.shared.close() }
            later { round(0) }

        case "settingsTimes":
            // How long Settings takes, from the click to the drawn window (ms), "rounds" times: opening it as ⌘, does ("make" the
            // window, "show" it with its page, "draw"), a click on each section, then on each again. "underMs": the most any
            // of them may take after the first round (the first also loads macOS's own parts). "warm": the pages are made ahead, as
            // in the app, and "keepFor" keeps the closed window as long as the app does. Each click has its own turn of the run loop.
            let rounds = step["rounds"] as? Int ?? 3
            let sections = SettingsCatalog.sections.map(\.id)
            var log: [[String: Any]] = []
            var slowest = 0.0
            let usual = SettingsWindowController.keepFor
            // macOS slows a program that isn't in front (QA never is), as the app in use never is: this asks for full speed.
            // "cpuMs", the same sum each round, shows whether it got it: a round where that rises says nothing about Settings.
            let fullSpeed = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Timing Settings")
            func cpu() -> Double {
                var x: UInt64 = 1
                let t = ms { for i in 0..<20_000_000 { x = (x &* 6_364_136_223_846_793_005) &+ UInt64(i) } }
                return x == 0 ? -1 : t
            }
            SettingsWindowController.warms = step["warm"] as? Bool ?? false
            SettingsWindowController.keepFor = step["keepFor"] as? Double ?? 0
            func ms(_ work: () -> Void) -> Double {
                let start = CACurrentMediaTime()
                work()
                return ((CACurrentMediaTime() - start) * 10_000).rounded() / 10
            }
            func draw() {
                SettingsWindowController.shared.window?.contentView?.layoutSubtreeIfNeeded()
                SettingsWindowController.shared.window?.displayIfNeeded()
                CATransaction.flush()
            }
            func later(_ then: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: then) }
            func round(_ n: Int) {
                guard n < rounds else {
                    let most = step["underMs"] as? Double ?? .infinity
                    SettingsWindowController.warms = false
                    SettingsWindowController.keepFor = usual
                    ProcessInfo.processInfo.endActivity(fullSpeed)
                    record(step, ok: slowest <= most, ["rounds": log, "slowestMs": slowest])
                    done()
                    return
                }
                let cpuBefore = cpu()
                let make = ms { _ = SettingsWindowController.shared }
                let show = ms { SettingsWindowController.shared.show() }
                let drawn = ms(draw)
                let start = SettingsWindowController.shared.currentPane
                var times: [Double] = [make + show + drawn]
                var clicks: [String] = []
                // Every other section, back to the first one, then all of them again.
                let order = sections.filter { $0 != start } + [start]
                let visits = order.map { ($0, "first") } + order.map { ($0, "again") }
                func visit(_ i: Int) {
                    guard i < visits.count else {
                        let refresh = ms { SettingsWindowController.shared.refresh() }
                        log.append(["open": times[0], "make": make, "show": show, "draw": drawn, "refreshAll": refresh, "clicks": clicks, "cpuMs": [cpuBefore, cpu()]])
                        if n > 0 { slowest = max(slowest, times.max() ?? 0) }
                        SettingsWindowController.shared.close()
                        later { round(n + 1) }
                        return
                    }
                    let t = ms {
                        _ = SettingsWindowController.shared.qaClickRow(visits[i].0)
                        draw()
                    }
                    times.append(t)
                    clicks.append("\(visits[i].0) \(i == order.count - 1 ? "again" : visits[i].1) \(t)")
                    later { visit(i + 1) }
                }
                // The pages made ahead come 0.15 s apart.
                DispatchQueue.main.asyncAfter(deadline: .now() + (SettingsWindowController.warms ? 2.5 : 0.25)) { visit(0) }
            }
            if SettingsWindowController.created { SettingsWindowController.shared.close() }
            later { round(0) }

        case "scrollRows":
            // The active pane's list, or the sidebar ("table"), scrolled by "notches" of a mouse wheel, down and back up. The rows that
            // scrolled away must be given back ("keepsRows": the most alive after, 3 times what fits by default), and every
            // reused row must be its file's alone: its path, name and icon, the file a drag takes, its selection, no fade and no pointer's tint from the last one.
            let table: NSTableView? = step["table"] as? String == "sidebar" ? wc.sidebar.outline : (pane(step).fileView as? ListView)?.outline
            guard let table, let scroll = table.enclosingScrollView else {
                record(step, ok: false)
                return done()
            }
            let notches = step["notches"] as? Int ?? 200, rows = NSHashTable<NSTableRowView>.weakObjects(), seen = NSMutableSet()
            var turn = 0
            Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { timer in
                turn += 1
                autoreleasepool {
                    if let e = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: turn <= notches ? -3 : 3, wheel2: 0, wheel3: 0),
                       let event = NSEvent(cgEvent: e) { scroll.scrollWheel(with: event) }
                    table.enumerateAvailableRowViews { rv, row in
                        rows.add(rv)
                        seen.add(row)
                    }
                }
                guard turn >= notches * 2 else { return }
                timer.invalidate()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    let alive = autoreleasepool { rows.allObjects.count }
                    let most = step["keepsRows"] as? Int ?? table.rows(in: table.visibleRect).length * 3
                    var wrong: [Int] = []
                    table.enumerateAvailableRowViews { rv, row in
                        var fine = rv.alphaValue == 1 && rv.isSelected == table.selectedRowIndexes.contains(row)
                        if let r = rv as? FileRowView, let node = (table as? NSOutlineView)?.item(atRow: row) as? ListNode {
                            fine = fine && r.path == node.item.path && r.accessibilityLabel()?.contains(node.item.name) == true
                            let cell = r.view(atColumn: table.column(withIdentifier: NSUserInterfaceItemIdentifier("name"))) as? NameCellView
                            let dragged = (self.pane(step).fileView as? ListView)?.outlineView(table as! NSOutlineView, pasteboardWriterForItem: node) as? NSURL
                            fine = fine && cell?.name.stringValue == node.item.name.singleLine && cell?.icon.image != nil && dragged?.path == node.item.path
                        }
                        if let r = rv as? any PointedRow { fine = fine && !r.hoverTint.isShown }
                        if !fine { wrong.append(row) }
                    }
                    self.record(step, ok: alive <= most && wrong.isEmpty && seen.count > 10, ["rowsShown": seen.count, "rowsAlive": alive, "most": most, "wrongRows": wrong,
                                                                                         "heldMB": (Double(AppDelegate.memoryHeld()) / 1_048_576).rounded()])
                    done()
                }
            }

        case "settingsReopen":
            // Settings closed as its red button does, then opened as ⌘, does, on the section it was left on and at the size it was
            // left at. "keepFor": the seconds a closed window waits (the app's own: 60; QA's: 0), "after": the seconds until it's
            // opened again; "dropped": whether that makes a new window. "field" and "typed": words typed in a field and not
            // yet sent are kept by the close.
            let ctl = SettingsWindowController.shared
            var ok = true
            if let id = step["field"] as? String { ok = ctl.qaType(id, step["typed"] as? String ?? "") }
            let pane = ctl.currentPane, size = ctl.qaContentSize
            let usual = SettingsWindowController.keepFor
            if let s = step["keepFor"] as? Double { SettingsWindowController.keepFor = s }
            ctl.window?.performClose(nil)
            SettingsWindowController.keepFor = usual
            DispatchQueue.main.asyncAfter(deadline: .now() + (step["after"] as? Double ?? 0.5)) {
                let gone = !SettingsWindowController.created
                SettingsWindowController.shared.show()
                let again = SettingsWindowController.shared
                var kept = ""
                if let id = step["field"] as? String { kept = again.qaValue(id) as? String ?? "" }
                ok = ok && gone == (step["dropped"] as? Bool ?? true)
                ok = ok && again.currentPane == pane && again.qaContentSize == size && again.window?.isVisible == true
                ok = ok && kept == (step["typed"] as? String ?? "")
                self.record(step, ok: ok, ["wasDropped": gone, "pane": again.currentPane, "kept": kept,
                                           "size": again.qaContentSize.map { [$0.width, $0.height] } ?? []])
                done()
            }

        case "sizePause":
            // Calculate Folder Sizes waits this long before each folder, so the next steps find it running.
            FolderModel.qaPauseBeforeSize = (step["ms"] as? Double ?? 0) / 1000
            record(step)
            done()

        case "previewLate":
            // The file "name" chosen, then nothing: its details, read in the background, must not appear.
            let p = pane(step)
            let item = p.folderModel.visible.first { $0.name == step["name"] as? String }
            if let item { wc.qaPreviewLate(item) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                let text = self.wc.qaPreviewText
                self.record(step, ok: item != nil && text.isEmpty, ["text": text])
                done()
            }

        case "thumbnailTwice":
            // 2 tiles ask for the same picture (2 panes on 1 folder): both get it.
            let p = pane(step)
            guard let item = p.folderModel.visible.first(where: { $0.name == step["name"] as? String }) else {
                record(step, ok: false)
                done()
                return
            }
            var got = [0, 0]
            for i in 0..<2 {
                // A size nothing else asks for: never in the cache already.
                if ThumbnailCache.shared.image(for: item, size: 77, scale: 1, done: { _ in got[i] += 1 }) != nil { got[i] = -1 }
            }
            let until = Date().addingTimeInterval(10)
            func poll() {
                if got != [1, 1], Date() < until { return DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: poll) }
                record(step, ok: got == [1, 1], ["got": got])
                done()
            }
            poll()

        case "workspaceColumns":
            // Settings > Window > Workspaces: which columns can be typed in ("editable").
            let editable = SettingsWindowController.shared.qaWorkspaceColumnsEditable
            record(step, ok: editable == step["editable"] as? [Bool], ["editable": editable])
            done()

        case "keyWindow":
            // The window as key or not (QA never activates Filee, so its window counts as key by default).
            wc.qaKey = step["value"] as? Bool
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                self.record(step)
                done()
            }

        case "reduceMotion":
            // Stands in for System Settings > Accessibility > Display > Reduce motion (true, false; absent: the Mac's own).
            Theme.qaReduceMotion = step["value"] as? Bool
            RowProgress.set([:])
            NotificationCenter.default.post(name: RowProgress.changed, object: nil)
            record(step, ok: true, ["motion": Theme.motion])
            done()

        case "columnFit":
            // The lists' column widths as they are, against those from going through the whole folder again: the same.
            wc.window?.contentView?.layoutSubtreeIfNeeded()
            var off: [String] = []
            for (i, l) in wc.panes.map({ $0.fileView as? ListView }).enumerated() {
                guard let l else { continue }
                let now = l.qaWidths
                l.autosize()
                let whole = l.qaWidths
                for (c, w) in whole.sorted(by: { $0.key < $1.key }) where abs(w - (now[c] ?? -1)) > 0.5 {
                    off.append("pane \(i), \(c): \(now[c] ?? -1), measured again \(w)")
                }
            }
            record(step, ok: off.isEmpty, ["off": off, "widths": wc.panes.map { ($0.fileView as? ListView)?.qaWidths ?? [:] }])
            done()

        case "dividerDrag":
            // The divider between the panes, dragged from one share of the room to another ("from", "to") in 40 moves, each drawn.
            // Each list goes through its whole folder once at most, not at every move.
            let from = step["from"] as? Double ?? 0.35, to = step["to"] as? Double ?? 0.65, moves = 40
            let lists = wc.panes.compactMap { $0.fileView as? ListView }
            wc.setPaneSplit(from, save: false)
            wc.window?.displayIfNeeded()
            let before = lists.reduce(0) { $0 + $1.qaMeasures }
            var times: [Double] = []
            for k in 1...moves {
                let t = PanelSlides.now
                wc.setPaneSplit(from + (to - from) * Double(k) / Double(moves), save: false)
                wc.window?.displayIfNeeded()
                times.append((PanelSlides.now - t) * 1000)
            }
            let measured = lists.reduce(0) { $0 + $1.qaMeasures } - before
            times.sort()
            record(step, ok: measured <= lists.count && !lists.isEmpty, ["measured": measured, "msMedian": (times[moves / 2] * 10).rounded() / 10,
                                                              "msWorst": (times[moves - 1] * 10).rounded() / 10])
            done()

        case "slide":
            // A command that opens or shuts the sidebar or the preview, with its slide as a person sees it (other steps move
            // the panels at once). With a display on, a slide from end to end draws 8 frames or more; not asked of a step with
            // a "shot", which stops the slide while it draws, nor of GitHub's Macs. "again": ms after which the command runs
            // a 2nd time, which turns the slide round.
            // Each list goes through its whole folder once at most, not at every frame.
            // "moves" false: Reduce motion, so there at once. "shot": a picture of the window on its way.
            let id = step["command"] as? String ?? "toggleSidebar"
            func edge() -> CGFloat { id == "togglePreview" ? wc.qaPreviewEdge : wc.panesX }
            let start = edge(), began = PanelSlides.now, linkBefore = wc.slides.qaLinkFrames
            let lists = wc.panes.compactMap { $0.fileView as? ListView }, measuredBefore = lists.reduce(0) { $0 + $1.qaMeasures }
            var seen: [(ms: Double, x: CGFloat)] = [], turnedAt: CGFloat?, shot = step["shot"] as? String
            let onFrame = wc.slides.onFrame
            wc.slides.onFrame = {
                onFrame?()
                seen.append(((PanelSlides.now - began) * 1000, edge()))
                if let name = shot, seen.count >= 2, abs(edge() - start) > 60 {
                    shot = nil
                    self.screenshot(name, frame: true)
                }
            }
            PanelSlides.qaSlides = true
            // The main thread's own time, whatever else the Mac does: what a frame costs.
            func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6 }
            let cpuBefore = cpu()
            wc.perform(id)
            let first = edge()
            if let ms = step["again"] as? Double {
                DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000) {
                    turnedAt = edge()
                    self.wc.perform(id)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                PanelSlides.qaSlides = false
                self.wc.slides.onFrame = onFrame
                let end = edge(), moves = step["moves"] as? Bool ?? true
                let between = seen.filter { abs($0.x - start) > 1 && (step["again"] != nil || abs($0.x - end) > 1) }
                let cost = (cpu() - cpuBefore) / Double(max(1, seen.count))
                let last = seen.last?.ms ?? 0, linked = self.wc.slides.qaLinkFrames - linkBefore
                let gaps = zip(seen.dropFirst(), seen).map { $0.ms - $1.ms }
                let smooth = linked > 0 && CGDisplayIsAsleep(CGMainDisplayID()) == 0 && step["shot"] == nil
                    && ProcessInfo.processInfo.environment["CI"] == nil
                var ok = shot == nil || step["shot"] == nil
                if !moves {
                    ok = ok && seen.isEmpty && abs(first - end) < 1 && abs(end - start) > 30
                } else if step["again"] != nil {
                    // Back where it started, never having reached the other end.
                    ok = ok && !between.isEmpty && abs(end - start) < 1 && turnedAt.map { abs($0 - start) > 1 } == true && last < 700
                } else {
                    ok = ok && between.count >= (smooth ? 8 : 2) && abs(first - start) < 1 + abs(end - start) * 0.5 && abs(end - start) > 30 && last >= 150 && last < 700
                }
                let measured = lists.reduce(0) { $0 + $1.qaMeasures } - measuredBefore
                ok = ok && measured <= lists.count
                self.record(step, ok: ok, ["from": start, "to": end, "frames": seen.count, "measured": measured, "between": between.count, "ms": last.rounded(),
                                           "linkFrames": linked, "cpuMsPerFrame": (cost * 10).rounded() / 10, "longestGapMs": (gaps.max() ?? 0).rounded(),
                                           "turnedAt": turnedAt ?? -1, "path": seen.map { "\(Int($0.ms)): \(Int($0.x))" }])
                done()
            }

        case "glass":
            // The sidebar's glass ("on"), which other steps leave solid: their pictures can't draw it. "reduceTransparency"
            // stands in for macOS's own switch. "behind": a plain window under Filee's (white, black, stripes or a picture), so a
            // windowShot shows the worst a desktop picture can do. "isGlass": what must be there after. "appActive" false:
            // another app is in front, so the sidebar must be solid; true: glass again. Its text must never be dimmed. "veil": how
            // strong the sidebar's own colour is over the glass.
            if let on = step["on"] as? Bool { SidebarPanel.qaGlass = on }
            if step.keys.contains("reduceTransparency") { SidebarPanel.qaReduceTransparency = step["reduceTransparency"] as? Bool }
            if let active = step["appActive"] as? Bool {
                SidebarPanel.qaAppActive = active
                wc.sidebarPanel.appActiveChanged()
            }
            let heldBefore = Double(AppDelegate.memoryHeld()) / 1_048_576, footBefore = Double(AppDelegate.memoryFootprint()) / 1_048_576
            wc.sidebarPanel.refresh()
            wc.layoutAll()
            qaBehind?.orderOut(nil)
            qaBehind = nil
            if let what = step["behind"] as? String, let w = wc.window {
                let under = NSWindow(contentRect: w.frame.insetBy(dx: -20, dy: -20), styleMask: [.borderless], backing: .buffered, defer: false)
                under.isReleasedWhenClosed = false
                under.contentView = QABackdrop(what)
                under.collectionBehavior = w.collectionBehavior
                under.order(.below, relativeTo: w.windowNumber)
                qaBehind = under
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                let glass = self.wc.sidebarPanel.isGlass, clear = self.wc.window?.isOpaque == false
                var ok = (step["isGlass"] as? Bool).map { $0 == glass && $0 == clear } ?? true
                let covered = self.wc.sidebarPanel.qaCovered
                if let active = step["appActive"] as? Bool, glass { ok = ok && covered != active }
                let veil = self.wc.sidebarPanel.qaVeil
                if let want = (step["veil"] as? NSNumber)?.doubleValue { ok = ok && abs(veil - want) < 0.005 }
                // macOS dims through the layers of a row's text and icons (a source list in a window behind another app's).
                var dimmed = 0
                self.wc.sidebar.outline.enumerateAvailableRowViews { row, _ in
                    for cell in row.subviews { dimmed += cell.subviews.filter { ($0 as? NSTextField)?.layer.map { $0.opacity < 1 } ?? false }.count }
                }
                ok = ok && dimmed == 0
                self.record(step, ok: ok, ["glass": glass, "veil": veil, "covered": covered, "dimmedTexts": dimmed, "macReducesTransparency": NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
                                           "macIncreasesContrast": NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast, "heldMB": [heldBefore, Double(AppDelegate.memoryHeld()) / 1_048_576],
                                           "footprintMB": [footBefore, Double(AppDelegate.memoryFootprint()) / 1_048_576]])
                done()
            }

        case "textSize":
            // The text sizes there are: "list" and "zoom" as drawn, "label" and "knob" in Settings, "file" in settings.json, the
            // list's columns ("shown") and the least width of its names. "whole": sidebar labels that must not be cut.
            wc.window?.contentView?.layoutSubtreeIfNeeded()
            let ctl = SettingsWindowController.shared, p = pane(step)
            var info: [String: Any] = ["drawn": Double(textSizeDrawn(false)), "side": Double(textSizeDrawn(true)), "zoom": Theme.zoomSteps,
                                       "label": ctl.qaStepName("fontSize"), "knob": (ctl.qaInput("fontSize") as? NSSlider)?.doubleValue ?? -1]
            let saved = (try? String(contentsOf: AppDelegate.shared.config.settingsURL, encoding: .utf8)) ?? ""
            if let list = p.fileView as? ListView {
                let cols = list.outline.tableColumns.filter { !$0.isHidden }
                info["shown"] = cols.map(\.identifier.rawValue)
                info["name"] = Double(cols.first { $0.identifier.rawValue == "name" }?.width ?? 0)
                info["icon"] = (list.outline.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NameCellView).map { $0.layoutSubtreeIfNeeded(); return Double($0.icon.frame.width) } ?? 0
                info["heading"] = Double((cols.first?.headerCell.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize ?? 0)
            }
            // Every cell on screen, in both panes, is as wide as its column, and no size is cut.
            var off: [String] = []
            for list in wc.panes.compactMap({ $0.fileView as? ListView }) {
                let t = list.outline
                t.enumerateAvailableRowViews { rv, row in
                    guard rv.frame.intersects(t.visibleRect), t.item(atRow: row) is ListNode else { return }
                    for (i, col) in t.tableColumns.enumerated() where !col.isHidden && i < rv.numberOfColumns {
                        let want = t.frameOfCell(atColumn: i, row: row)
                        if let n = rv.view(atColumn: i) as? NameCellView, abs(n.frame.width - want.width) > 0.5 || abs(n.frame.minX - want.minX) > 0.5 {
                            off.append("name \(row): \(n.frame), column \(want)")
                        }
                        guard let c = rv.view(atColumn: i) as? TextCellView else { continue }
                        let cut = !c.unit.isHidden && c.text.frame.width < (c.text.cell?.cellSize.width ?? 0)
                        if cut || abs(c.frame.width - want.width) > 0.5 || abs(c.frame.minX - want.minX) > 0.5 {
                            off.append("\(col.identifier.rawValue) \(row): \(c.frame.minX) \(c.frame.width), column \(want.minX) \(want.width), number \(c.text.frame.width), unit \(c.unit.frame.minX) \(c.unit.frame.width)")
                        }
                    }
                }
            }
            info["off"] = Array(off.prefix(4))
            func same(_ key: String, _ got: String) -> Bool { (step[key] as? NSNumber).map { $0.doubleValue == info[got] as? Double } ?? true }
            var ok = off.isEmpty && same("list", "drawn") && same("sidebar", "side") && same("knob", "knob") && same("icon", "icon") && same("heading", "heading")
            if let z = step["zoom"] as? Int { ok = ok && Theme.zoomSteps == z }
            if let l = step["label"] as? String, step["checkLabel"] as? Bool == true { ok = ok && ctl.qaStepName("fontSize") == l }
            if let n = step["file"] as? Int { ok = ok && saved.contains("\"fontSize\" : \(n)") }
            if let c = step["shown"] as? [String] { ok = ok && info["shown"] as? [String] == c }
            if let n = step["nameAtLeast"] as? Double { ok = ok && (info["name"] as? Double ?? 0) >= n }
            if let want = step["sidebarFont"] as? String {
                var fonts = Set<String>()
                wc.sidebar.outline.enumerateAvailableRowViews { rv, _ in
                    if rv.numberOfColumns > 0, let c = rv.view(atColumn: 0) as? SidebarCell, let f = c.name.font { fonts.insert(f.fontName) }
                }
                info["sidebarFonts"] = fonts.sorted()
                ok = ok && fonts == [want]
            }
            if let words = step["whole"] as? [String] {
                var seen = Set<String>(), cut: [String] = []
                func walk(_ v: NSView) {
                    if v.isHidden { return }
                    if let l = v as? NSTextField, words.contains(l.stringValue) {
                        seen.insert(l.stringValue)
                        let need = l.cell?.cellSize.width ?? 0
                        if l.frame.width + 0.5 < need || l.frame.minX + need > (l.superview?.bounds.width ?? 0) + 4 { cut.append("\(l.stringValue): \(l.frame.width) of \(need)") }
                    }
                    v.subviews.forEach(walk)
                }
                walk(wc.sidebar.outline)
                ok = ok && seen.count == words.count && cut.isEmpty
                info["cut"] = cut
                info["seen"] = seen.sorted()
            }
            record(step, ok: ok, info)
            done()

        case "textPlace":
            // "row": the pane's list scrolled to it, as its first row. "keys": pressed 1 by 1, and every pane's place stays (`textPlace`).
            if let row = step["row"] as? Int, let list = pane(step).fileView as? ListView {
                let clip = list.scroll.contentView
                clip.scroll(to: NSPoint(x: 0, y: list.outline.rect(ofRow: row).minY - clip.contentInsets.top))
                list.scroll.reflectScrolledClipView(clip)
            }
            let start = wc.panes.map(textPlace)
            var moved: [String] = []
            for k in step["keys"] as? [String] ?? [] {
                sendKey(k)
                let now = wc.panes.map(textPlace)
                if !zip(start, now).allSatisfy({ $0.row == $1.row && (abs($0.y - $1.y) <= 1.5 || $0.end || $1.end) }) { moved.append("\(k): \(start) to \(now)") }
            }
            record(step, ok: moved.isEmpty, ["moved": moved, "place": start.map { [Double($0.row), $0.y] }])
            done()

        case "thumbNames":
            // Thumbnails: every name on screen is drawn to its last letter, or has "…" and its whole extension. "cut": at least
            // this many have. Drawn twice, as the tile does and with all the lines it wants: the same ink, or letters are missing.
            wc.window?.contentView?.layoutSubtreeIfNeeded()
            func ink(_ from: NSTextField, lines: Int) -> Int {
                let l = NSTextField(labelWithString: from.stringValue)
                l.font = from.font
                l.alignment = from.alignment
                l.lineBreakMode = lines == 0 ? .byWordWrapping : from.lineBreakMode
                l.maximumNumberOfLines = lines
                l.cell?.wraps = true
                l.drawsBackground = true
                l.backgroundColor = .white
                l.textColor = .black
                l.appearance = NSAppearance(named: .aqua)
                l.frame = NSRect(x: 0, y: 0, width: from.frame.width, height: lines == 0 ? 1000 : from.frame.height)
                guard let rep = l.bitmapImageRepForCachingDisplay(in: l.bounds) else { return -1 }
                l.cacheDisplay(in: l.bounds, to: rep)
                guard let data = rep.bitmapData else { return -1 }
                var dark = 0
                for y in 0..<rep.pixelsHigh {
                    for x in 0..<rep.pixelsWide where data[y * rep.bytesPerRow + x * rep.samplesPerPixel] < 128 { dark += 1 }
                }
                return dark
            }
            var lost: [String] = [], cut: [String] = [], seen = 0
            for v in wc.panes.compactMap({ $0.fileView as? ThumbnailsView }) {
                for case let cell as ThumbItem in v.grid.visibleItems() {
                    guard let ip = v.grid.indexPath(for: cell), let it = v.item(at: ip.item) else { continue }
                    seen += 1
                    let shown = cell.name.stringValue, whole = it.name.singleLine
                    let ext = it.isFolder ? "" : (whole as NSString).pathExtension
                    if shown != whole { cut.append(shown) }
                    let marked = shown == whole || (shown.contains("…") && shown.hasSuffix(ext) && (cell.view.accessibilityLabel() ?? "").hasPrefix(whole))
                    if !marked || abs(ink(cell.name, lines: 2) - ink(cell.name, lines: 0)) > 0 { lost.append(shown) }
                }
            }
            record(step, ok: seen > 0 && lost.isEmpty && cut.count >= (step["cut"] as? Int ?? 0), ["seen": seen, "lost": lost, "cut": cut, "size": Double(Theme.listSize)])
            done()

        case "textDrag":
            // Settings' text size sliders moved as a hand does, with mouse events: pressed on the knob, dragged through every whole
            // size to "to", let go. Each number and each size must show before the mouse is let go. "maxMs": the longest a step may
            // take, from the mouse's move to the frame with the new size. "fast": moves every 4 ms, the text may skip sizes but must
            // be on the last one 150 ms after the last move. The rows' places are compared before and after.
            let id = step["id"] as? String ?? "fontSize", side = id != "fontSize", fast = step["fast"] as? Bool == true
            let ctl = SettingsWindowController.shared
            guard let slider = ctl.qaInput(id) as? NSSlider, let win = slider.window else { record(step, ok: false); return done() }
            slider.scrollToVisible(slider.bounds)
            let from = Int(slider.doubleValue.rounded()), to = step["to"] as? Int ?? 14
            let way = from == to ? [] : Array(stride(from: from + (to - from).signum(), through: to, by: (to - from).signum()))
            func post(_ type: NSEvent.EventType, _ n: Int) {
                // The knob's centre stops half a knob from each end.
                let x = 10 + (slider.bounds.width - 20) * CGFloat((Double(n) - slider.minValue) / (slider.maxValue - slider.minValue))
                if let e = NSEvent.mouseEvent(with: type, location: slider.convert(NSPoint(x: x, y: slider.bounds.midY), to: nil), modifierFlags: [],
                                              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                                              context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { win.sendEvent(e) }
            }
            let before = wc.panes.map(textPlace), asked = wc.sidebar.qaReloads, fromFile = AppDelegate.shared.qaSettingsFromFile
            var labels: [String] = [], movedAt: [Int: Double] = [:], drawn: [Int: Double] = [:], lastMove = 0.0, letGo = false
            // Right after Core Animation's commit (order 2,000,000), at the end of each turn of the run loop.
            let watch = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 2_500_000) { _, _ in
                let n = Int(self.textSizeDrawn(side))
                if !letGo, movedAt[n] != nil, drawn[n] == nil, self.textDrawn { drawn[n] = PanelSlides.now * 1000 }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), watch, .commonModes)
            let gap = fast ? 0.004 : step["gap"] as? Double ?? 0.12
            for (i, n) in way.enumerated() {
                RunLoop.main.add(Timer(timeInterval: 0.1 + Double(i) * gap, repeats: false) { _ in
                    lastMove = PanelSlides.now * 1000
                    movedAt[n] = lastMove
                    post(.leftMouseDragged, n)
                    labels.append(ctl.qaStepName(id))
                }, forMode: .common)
            }
            let end = 0.1 + Double(way.count) * gap + 0.3
            RunLoop.main.add(Timer(timeInterval: end, repeats: false) { _ in
                letGo = true
                let live = Int(self.textSizeDrawn(side)) == to
                post(.leftMouseUp, to)
                CFRunLoopRemoveObserver(CFRunLoopGetMain(), watch, .commonModes)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    let ms = way.compactMap { n in drawn[n].map { $0 - (movedAt[n] ?? 0) } }.sorted()
                    let after = self.wc.panes.map(self.textPlace)
                    let last = drawn[to].map { $0 - lastMove } ?? 9999
                    var ok = live && labels == way.map { "\($0)" } && Int(self.textSizeDrawn(side)) == to
                    ok = ok && (fast ? last < 150 : ms.count == way.count)
                    if let most = step["maxMs"] as? Double { ok = ok && (ms.last ?? 9999) <= most }
                    // The same row at the same height: the selected one, else the first. Not at the list's very end.
                    let kept = zip(before, after).allSatisfy { a, b in a.row == b.row && (abs(a.y - b.y) <= 1.5 || a.end || b.end) }
                    if step["place"] as? Bool != false { ok = ok && kept }
                    // No step reads the sidebar's volumes and folders again. 1 or 2 in the whole drag are the Mac's own: a disk's free space changed.
                    let reloads = self.wc.sidebar.qaReloads - asked
                    ok = ok && reloads < min(3, way.count)
                    // Every step saves settings.json, and Filee reads it back: never as a change, which would move the slider.
                    let readBack = AppDelegate.shared.qaSettingsFromFile - fromFile
                    ok = ok && readBack == 0
                    self.record(step, ok: ok, ["from": from, "live": live, "labels": labels, "sidebarReloads": reloads, "readBack": readBack, "drawnSizes": way.filter { drawn[$0] != nil }, "ms": ms.map { ($0 * 10).rounded() / 10 },
                                               "medianMs": ms.isEmpty ? -1 : ms[ms.count / 2], "longestMs": ms.last ?? -1, "lastMs": last, "placeKept": kept,
                                               "before": before.map { [Double($0.row), $0.y] }, "after": after.map { [Double($0.row), $0.y] }])
                    done()
                }
            }, forMode: .common)
            post(.leftMouseDown, from)

        case "glassSlider":
            // Settings > Look > Glass strength moved as a hand does, with mouse events: pressed on its knob, dragged to "to", let
            // go. Each step on the way must be on the sidebar's layer, as drawn, within 100 ms, before the mouse is let go, with
            // the step's name beside the slider, and nothing in the row may move. "close": then Settings closes, and it stays.
            guard let slider = SettingsWindowController.shared.qaInput("glassStrength") as? NSSlider, let win = slider.window else { record(step, ok: false); return done() }
            slider.scrollToVisible(slider.bounds)
            let to = step["to"] as? Int ?? 1, from = slider.integerValue, dark = wc.sidebarPanel.effectiveAppearance.isDark
            func post(_ type: NSEvent.EventType, _ n: Double) {
                // The knob's centre stops half a knob from each end.
                let x = 10 + (slider.bounds.width - 20) * CGFloat(n - 1) / 4
                if let e = NSEvent.mouseEvent(with: type, location: slider.convert(NSPoint(x: x, y: slider.bounds.midY), to: nil), modifierFlags: [],
                                              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                                              context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { win.sendEvent(e) }
            }
            let place = slider.convert(slider.bounds, to: nil), width = win.contentView?.fittingSize.width ?? 0
            var set: [Int: Double] = [:], drawn: [Int: Double] = [:], names: [Int: String] = [:], moved = false, letGo = false, live = true
            let watch = Timer(timeInterval: 0.004, repeats: true) { _ in
                let n = Theme.settings.glassStrength, now = PanelSlides.now * 1000
                if set[n] == nil {
                    set[n] = now
                    if letGo { live = false }
                }
                if drawn[n] == nil, abs((self.wc.sidebarPanel.qaDrawn["shown"] ?? -1) - SidebarGlass.veil(n, dark: dark)) < 0.004 {
                    drawn[n] = now - (set[n] ?? now)
                    names[n] = SettingsWindowController.shared.qaStepName("glassStrength")
                }
                win.layoutIfNeeded()
                if slider.convert(slider.bounds, to: nil) != place || (win.contentView?.fittingSize.width ?? 0) != width { moved = true }
            }
            RunLoop.main.add(watch, forMode: .common)
            for i in 1...20 {
                let t = Timer(timeInterval: 0.1 + Double(i) * 0.04, repeats: false) { _ in post(.leftMouseDragged, Double(from) + Double(to - from) * Double(i) / 20) }
                RunLoop.main.add(t, forMode: .common)
            }
            let up = Timer(timeInterval: 1.2, repeats: false) { _ in
                letGo = true
                post(.leftMouseUp, Double(to))
            }
            RunLoop.main.add(up, forMode: .common)
            post(.leftMouseDown, Double(from))
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                watch.invalidate()
                let steps = Array(min(from, to)...max(from, to))
                var ok = Theme.settings.glassStrength == to && live && !moved
                ok = ok && steps.allSatisfy { (drawn[$0] ?? 1000) <= 100 && names[$0] == SidebarGlass.name($0) }
                let info: [String: Any] = ["from": from, "drawnMs": steps.map { drawn[$0] ?? -1 }, "names": steps.map { names[$0] ?? "" }, "beforeLetGo": live, "moved": moved]
                guard step["close"] as? Bool == true else {
                    self.record(step, ok: ok, info)
                    return done()
                }
                win.performClose(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    let left = self.wc.sidebarPanel.qaDrawn
                    ok = ok && !win.isVisible && abs((left["shown"] ?? -1) - SidebarGlass.veil(to, dark: dark)) < 0.004 && left["cover"] == 0
                    self.record(step, ok: ok, info.merging(["afterClose": left]) { a, _ in a })
                    done()
                }
            }

        case "strip":
            // The folded sidebar's strip: a click on its button ("press"), or its right-click menu ("pick", "has").
            var ok = !wc.sidebarStrip.isHidden
            if step["press"] as? Bool == true { wc.sidebarStrip.button.performClick(nil) }
            let menu = wc.sidebarStrip.makeMenu()
            if let has = step["has"] as? [String] { ok = ok && menu.items.map(\.title) == has && menu.items.allSatisfy { $0.image != nil } }
            if let title = step["pick"] as? String { ok = pick(menu, title) && ok }
            record(step, ok: ok)
            done()

        case "a11y":
            // The accessibility check (AccessibilityAudit) over every Filee window on screen, in the theme that shows.
            // "names": controls that must be there by name; "atLeast": counts ({"file rows": 5}); "wait" ms first.
            DispatchQueue.main.asyncAfter(deadline: .now() + (step["wait"] as? Double ?? 300) / 1000) {
                let windows = NSApp.windows.filter { $0.isVisible && ($0 is FileeWindow || $0 is FileePanel || $0 === self.wc.palette?.qaPanel) }
                let audit = AccessibilityAudit(windows: windows, items: self.wc.panes.flatMap(\.folderModel.visible))
                var problems = audit.problems
                for n in step["names"] as? [String] ?? [] where !audit.names.contains(n) { problems.append("no control named “\(n)”") }
                for (k, n) in step["atLeast"] as? [String: Int] ?? [:] where audit.counts[k, default: 0] < n {
                    problems.append("only \(audit.counts[k, default: 0]) \(k), not \(n)")
                }
                self.record(step, ok: problems.isEmpty, ["problems": problems, "counts": audit.counts, "windows": windows.count,
                                                         "lowestContrast": String(format: "%.2f", audit.lowest.ratio) + " " + audit.lowest.text])
                done()
            }

        case "namesWhole":
            // Every name on screen shows whole: its label has the room its text needs (a badge after it took letters).
            var cut: [String] = [], seen = 0
            func names(_ v: NSView) {
                guard !v.isHidden, v.visibleRect.height > 1 else { return }
                if let c = v as? NameCellView, let need = c.name.cell?.cellSize.width {
                    seen += 1
                    c.layoutSubtreeIfNeeded()
                    if c.name.frame.width + 0.5 < need { cut.append("\(c.name.stringValue): \(c.name.frame.width) of \(need)") }
                }
                v.subviews.forEach(names)
            }
            wc.panes.forEach { names($0.fileView.root) }
            record(step, ok: cut.isEmpty && seen > 0, ["cut": cut, "names": seen])
            done()

        case "keyFocus":
            // The keyboard on a top bar button ("focus": its id), as ⌃F5 puts it there; then "keys" pressed 1 by 1.
            // "inFiles": where the keyboard ends up.
            var ok = true
            if let id = step["focus"] as? String {
                guard let (seg, i) = wc.topBar.qaSegments(id) else { record(step, ok: false); done(); return }
                ok = wc.window?.makeFirstResponder(seg) == true
                seg.setAccessibilityFocused(true)
                record(["op": "keyFocus", "label": "segment \(i)"], ok: ok)
            }
            let keys = step["keys"] as? [String] ?? []
            func press(_ n: Int) {
                guard n < keys.count else {
                    let files = wc.window?.firstResponder === wc.activePane.fileView.focusTarget
                    if let want = step["inFiles"] as? Bool { ok = ok && files == want }
                    record(step, ok: ok, ["firstResponder": "\(type(of: wc.window?.firstResponder as Any))"])
                    done()
                    return
                }
                sendKey(keys[n])
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { press(n + 1) }
            }
            press(0)

        case "axPress":
            // VoiceOver's press on a drawn button ("in": path or drives, "name": its label) in a pane.
            let p = pane(step)
            let host: NSView = step["in"] as? String == "drives" ? p.driveBar : p.crumbs
            let hit = (host.accessibilityChildren() as? [DrawnControls.Element] ?? []).first { $0.accessibilityLabel() == step["name"] as? String }
            let there = hit.map { e in
                let f = e.accessibilityFrame(), w = wc.window?.frame ?? .zero
                return f.width > 4 && f.height > 4 && w.contains(f)
            } ?? false
            let ok = there && hit?.accessibilityPerformPress() == true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self.record(step, ok: ok, ["frameInWindow": there])
                done()
            }

        case "design":
            // The design rules (SPEC 3): every label in Filee's windows is at one of the shared text sizes, or at a size that
            // follows a setting (the file list, the sidebar); motion takes its kind's time, and none under Reduce motion.
            let list = Theme.listSize, side = SidebarMetrics.font
            let allowed = Theme.TextSize.allCases.map(\.rawValue) + [list, max(9, list - 1), max(10, list - 1), side, (side * 0.78).rounded()]
            var odd: [String] = [], seen = 0
            func walk(_ v: NSView) {
                if v.isHidden { return }
                if let l = v as? NSTextField, !l.stringValue.isEmpty, let size = l.font?.pointSize {
                    seen += 1
                    if !allowed.contains(where: { abs($0 - size) < 0.01 }) { odd.append("\(l.stringValue.prefix(30)): \(size)") }
                }
                v.subviews.forEach(walk)
            }
            for w in NSApp.windows where w is FileeWindow || w is FileePanel { w.contentView.map(walk) }
            let times = Theme.Motion.allCases.map { Theme.duration($0) }
            let want: [TimeInterval] = Theme.motion ? [0, 0.1, 0.15, 0.18, 0.22] : [0, 0, 0, 0, 0]
            var ok = odd.isEmpty && seen > 0 && times == want
            if let m = step["motion"] as? Bool { ok = ok && Theme.motion == m }
            record(step, ok: ok, ["labels": seen, "odd": odd, "times": times])
            done()

        case "cloudStatus":
            // QA's stand-in for macOS's cloud keys (fixtures can't be real cloud files): "folder" counts as a cloud
            // folder, "states" sets each name's state there (cloudOnly, synced, downloading, uploading, conflict, error,
            // shared, local). The panes draw again, as after a reload. "calls" in expect lists what the commands asked.
            let stub = (CloudStatusCache.shared.source as? StubCloudSource) ?? StubCloudSource()
            let folder = (step["folder"] as? String ?? pane(step).path).expandingHome
            stub.folders.insert(folder)
            stub.folders.insert(canonicalFolder(folder))
            for (name, state) in step["states"] as? [String: String] ?? [:] {
                let status = Self.cloudState(state)
                stub.set((folder as NSString).appendingPathComponent(name), status)
                stub.set((canonicalFolder(folder) as NSString).appendingPathComponent(name), status)
            }
            if CloudStatusCache.shared.source !== stub { CloudStatusCache.shared.source = stub }
            CloudStatusCache.shared.forgetAll()
            for p in wc.panes { p.styleChanged() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.record(step, ["reads": CloudStatusCache.shared.readCount])
                done()
            }

        case "rowFill":
            // A copy halfway through 1 item, for its row's fill: "names" in the pane's folder and "fraction"; no fraction clears.
            let p = pane(step)
            let fraction = (step["fraction"] as? NSNumber)?.doubleValue
            var values: [String: Double?] = [:]
            for n in step["names"] as? [String] ?? [] { values[(p.targetFolder as NSString).appendingPathComponent(n)] = .some(fraction) }
            RowProgress.set(values)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                self.record(step)
                done()
            }

        case "lift":
            // A drag of "names" begins (true) or ends: the rows lift away, as the drag session's own calls do.
            let p = pane(step)
            guard let list = p.fileView as? ListView else {
                record(step, ok: false)
                return done()
            }
            if step["end"] as? Bool == true {
                list.setLifted(false)
                list.qaLift([])
            } else {
                list.qaLift((step["names"] as? [String] ?? []).map { (p.targetFolder as NSString).appendingPathComponent($0) })
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                self.record(step)
                done()
            }

        case "springCue":
            // The spring-loading ring on a folder ("name"), "emphasized" just before it opens. No name hides it.
            let p = pane(step)
            guard let list = p.fileView as? ListView else {
                record(step, ok: false)
                return done()
            }
            let row = (step["name"] as? String).flatMap { n in (0..<list.outline.numberOfRows).first { (list.outline.item(atRow: $0) as? ListNode)?.item.name == n } }
            list.outline.qaSpringCue(row: row, emphasized: step["emphasized"] as? Bool == true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                self.record(step)
                done()
            }

        case "pointer":
            // The pointer over a row, as its table's tracking area reports it (QA drops real mouse input): "name" in the
            // pane's view, or "sidebar" a row there. "scroll": the list then moves up by that many rows under the still
            // pointer. "from": the tint's look straight away ("fading" or "still"), before the fade ends. No name: it leaves.
            var ok = true
            var look = ""
            let rows = pointedRows(step)
            if let want = step["name"] as? String ?? step["sidebar"] as? String {
                if let hit = rows.first(where: { $0.name == want }) {
                    let r = hit.table.rect(ofRow: hit.index)
                    hit.hover.move(to: hit.table.convert(NSPoint(x: min(r.midX, hit.table.visibleRect.midX), y: r.midY), to: nil))
                    if let rv = hit.table.rowView(atRow: hit.index, makeIfNecessary: false) as? any PointedRow {
                        look = !rv.hoverTint.isShown ? "none" : rv.hoverTint.qaFading ? "fading" : "still"
                    }
                    if let n = step["scroll"] as? Int, let clip = hit.table.enclosingScrollView?.contentView {
                        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + CGFloat(n) * hit.table.rowHeight))
                    }
                } else { ok = false }
            } else {
                rows.forEach { $0.hover.move(to: nil) }
                wc.sidebar.outline.hover.move(to: nil)
            }
            if let want = step["from"] as? String { ok = ok && look == want }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                self.record(step, ok: ok, ["look": look])
                done()
            }

        case "hoverType":
            // The pointer over a type-filter button ("type", a FileTypeFilter raw value); none: off the bar.
            let p = pane(step)
            p.typeBar.qaHover((step["type"] as? String).flatMap(FileTypeFilter.init(rawValue:)))
            record(step)
            done()

        case "closeUp":
            // A close-up at 3x, in light and dark: <name>-light.png and <name>-dark.png. "target": commandBar, sidebar
            // or titleBar. The window's theme switches quietly, as for "shots": the bars' layer colours follow it
            // (a view's own appearance alone left them in the Mac's theme).
            let name = step["name"] as? String ?? "closeup-\(index)"
            let view: NSView? = {
                switch step["target"] as? String {
                // The title bar's own view, which holds the toolbar (the top bar).
                case "topBar": return wc.window?.standardWindowButton(.closeButton)?.superview
                case "sidebar": return wc.sidebar.scroll
                case "title": return wc.topBar.title
                default: return nil
                }
            }()
            guard let view else { record(step, ok: false, ["error": "no such view"]); done(); return }
            let before = AppDelegate.shared.state.theme
            var wrote = 0
            func shoot(_ suffix: String) {
                view.layoutSubtreeIfNeeded()
                let r = view.bounds
                guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(r.width * 3), pixelsHigh: Int(r.height * 3),
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                      let flat = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(r.width * 3), pixelsHigh: Int(r.height * 3),
                                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                      let context = NSGraphicsContext(bitmapImageRep: flat) else { return }
                rep.size = r.size
                view.cacheDisplay(in: r, to: rep)
                // Views that leave the background to the window draw clear: a window colour under the close-up.
                let pixels = NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                view.effectiveAppearance.performAsCurrentDrawingAppearance {
                    NSColor.windowBackgroundColor.setFill()
                    pixels.fill()
                }
                // Over the fill, not a copy: draw(in:) copies clear pixels too (the top bar's glass leaves them clear).
                rep.draw(in: pixels, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
                NSGraphicsContext.restoreGraphicsState()
                if let png = flat.representation(using: .png, properties: [:]) {
                    try? png.write(to: out.appendingPathComponent("\(name)-\(suffix).png"))
                    wrote += 1
                }
            }
            themed("light", view) { light in
                shoot("light")
                self.themed("dark", view) { dark in
                    shoot("dark")
                    AppDelegate.shared.setTheme(before, announce: false)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        self.record(step, ok: wrote == 2 && light && dark, self.themes(light, dark))
                        done()
                    }
                }
            }

        case "pickLocationColour":
            // The same well, clicked first: its grid of colours opens, and picking 1 must not open the colour panel too.
            SettingsWindowController.shared.qaPickLocationColour(key: step["key"] as? String ?? "", hex: step["hex"] as? String ?? "") { ok, seen in
                self.record(step, ok: ok, seen)
                done()
            }

        case "locationColour":
            // A colour well in Settings' Location colours: the colour the panel would give it.
            let ok = SettingsWindowController.shared.qaSetLocationColour(key: step["key"] as? String ?? "", hex: step["hex"] as? String ?? "")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                self.record(step, ok: ok)
                done()
            }

        case "workspace":
            // Workspaces (SPEC 3.7) without the name sheet: "save" (a name, or "" for the suggested 1), "open", "delete",
            // "rename" with "to", "settingsAdd" (Settings' Saved workspaces' +), "settingsOpen" (a row, then Open Selected).
            // Gone folders: "removeFolder" deletes a fixture folder, "restoreFolder" makes it again.
            var ok = true
            let name = step["name"] as? String ?? ""
            switch step["action"] as? String ?? "" {
            case "save": ok = wc.saveWorkspace(named: name.isEmpty ? wc.suggestedWorkspaceName : name)
            case "open": ok = wc.openWorkspace(named: name)
            case "delete":
                ok = WorkspaceList.index(of: name, in: AppDelegate.shared.state.workspaces) != nil
                wc.deleteWorkspace(named: name)
            case "rename": wc.askRenameWorkspace(name, qaName: step["to"] as? String ?? "")
            case "settingsAdd":
                ok = SettingsWindowController.shared.qaShow(pane: "window/workspaces") != nil
                SettingsWindowController.shared.qaAddWorkspace()
            case "settingsOpen":
                ok = SettingsWindowController.shared.qaShow(pane: "window/workspaces") != nil
                    && SettingsWindowController.shared.qaOpenWorkspaceRow(step["index"] as? Int ?? 0)
            case "removeFolder":
                ok = (try? FileManager.default.removeItem(atPath: (step["path"] as? String ?? "").expandingHome)) != nil
            case "restoreFolder":
                ok = (try? FileManager.default.createDirectory(atPath: (step["path"] as? String ?? "").expandingHome,
                                                               withIntermediateDirectories: true)) != nil
            default: ok = false
            }
            for p in wc.panes { p.folderModel.load(sync: true) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                self.record(step, ok: ok, ["workspaces": AppDelegate.shared.state.workspaces.map(\.name),
                                           "current": AppDelegate.shared.state.currentWorkspace ?? "", "status": self.wc.toast.text])
                done()
            }
        case "sortSettings":
            // Settings > Browsing's Sort folders by (roadmap item 39): "key" (index in Sort By's order), "order" (0, 1).
            let ok = SettingsWindowController.shared.qaPickSortBy(key: step["key"] as? Int, order: step["order"] as? Int)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.record(step, ok: ok, ["sortBy": Theme.settings.sortBy]); done() }

        case "headerClick":
            // A mouse click on a list column header ("column": "modified", "shift": true/false).
            let p = pane(step)
            guard let (table, header) = headings(p), let colId = step["column"] as? String,
                  let colIndex = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == colId }), let w = table.window else {
                record(step, ok: false, ["error": "no such column"]); done(); return
            }
            table.scrollColumnToVisible(colIndex)
            w.contentView?.layoutSubtreeIfNeeded()
            header.layoutSubtreeIfNeeded()
            let rect = header.headerRect(ofColumn: colIndex)
            let at = header.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            let shift = step["shift"] as? Bool == true
            let flags: NSEvent.ModifierFlags = shift ? [.shift] : []
            func mouse(_ type: NSEvent.EventType) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: at, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            if shift {
                if let down = mouse(.leftMouseDown) { header.mouseDown(with: down) }
                if let up = mouse(.leftMouseUp) { header.mouseUp(with: up) }
            } else {
                if let up = mouse(.leftMouseUp) { NSApp.postEvent(up, atStart: false) }
                if let down = mouse(.leftMouseDown) {
                    // Straight to the header: the window of an inactive app drops the click.
                    header.mouseDown(with: down)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                self.record(step, ok: true, ["sort": p.folderModel.sort.text, "marks": (p.fileView as? ListView)?.qaSortMarks ?? [:],
                                               "arrow": table.sortDescriptors.map { "\($0.key ?? "") \($0.ascending ? "up" : "down")" }])
                done()
            }

        case "columnDrag":
            // A column's edge in the list or the Size Browser, dragged "by" points with mouse events. The column follows it, and
            // the others stay as wide as they were. "window": the press goes through the window, as a person's does.
            let p = pane(step)
            guard let (table, header) = headings(p), let w = table.window, let by = step["by"] as? Double,
                  let i = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == step["column"] as? String }) else {
                record(step, ok: false, ["error": "no such column"]); done(); return
            }
            w.contentView?.layoutSubtreeIfNeeded()
            let before = table.tableColumns.map(\.width)
            let r = header.headerRect(ofColumn: i)
            let from = header.convert(NSPoint(x: r.maxX - 1, y: r.midY), to: nil)
            func edge(_ type: NSEvent.EventType, _ part: Double) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: NSPoint(x: from.x + CGFloat(by * part), y: from.y), modifierFlags: [],
                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                   eventNumber: 0, clickCount: 1, pressure: 1)
            }
            guard let down = edge(.leftMouseDown, 0) else { record(step, ok: false, ["error": "no event"]); done(); return }
            for k in 1...10 { if let e = edge(.leftMouseDragged, Double(k) / 10) { NSApp.postEvent(e, atStart: false) } }
            if let up = edge(.leftMouseUp, 1) { NSApp.postEvent(up, atStart: false) }
            let check = {
                let after = table.tableColumns.map(\.width)
                self.draggedWidths[p.index] = after
                let ok = abs(after[i] - before[i] - CGFloat(by)) <= 3 && before.indices.allSatisfy { $0 == i || before[$0] == after[$0] }
                self.record(step, ok: ok, ["before": before.map { Double($0) }, "after": after.map { Double($0) }])
                done()
            }
            if step["window"] as? Bool == true {
                // The window of an inactive app drops the press unless the view under it takes the first one.
                let yes: @convention(block) (AnyObject, NSEvent?) -> Bool = { _, _ in true }
                class_replaceMethod(type(of: header), #selector(NSView.acceptsFirstMouse(for:)), imp_implementationWithBlock(yes), "c@:@")
                w.sendEvent(down)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: check)
            } else {
                // Straight to the header. It returns once the button is up.
                header.mouseDown(with: down)
                check()
            }

        case "edgeAtDivider":
            // The left pane's last column, made to end at the line between the panes: a press on its edge reaches the heading,
            // and the line keeps its other half there and its whole width below.
            guard let (table, header) = headings(wc.panes[0]), let name = table.tableColumns.first, let handle = wc.spine.handle else {
                record(step, ok: false, ["error": "no headings"]); done(); return
            }
            let was = name.width
            name.width += header.visibleRect.maxX - header.headerRect(ofColumn: table.numberOfColumns - 1).maxX
            wc.window?.contentView?.layoutSubtreeIfNeeded()
            // Always-shown scroll bars (GitHub's Macs) stand between the last column and the line in a long folder.
            let edge = header.visibleRect.maxX, pane = wc.panes[0].container
            let line = header.convert(NSPoint(x: pane.bounds.maxX, y: 0), from: pane).x
            let below = table.convert(NSPoint(x: pane.bounds.maxX, y: 0), from: pane).x
            func hit(_ x: CGFloat, _ view: NSView, _ y: CGFloat) -> NSView? {
                wc.root.hitTest(wc.root.convert(view.convert(NSPoint(x: x, y: y), to: wc.root), to: wc.root.superview))
            }
            let rows = table.visibleRect
            let found: [String: Bool] = [
                "edge at the line": abs(header.headerRect(ofColumn: table.numberOfColumns - 1).maxX - edge) <= 1,
                "the edge": [-2.5, -1.5, -0.5].allSatisfy { hit(edge + $0, header, header.bounds.midY) === header },
                "the line beside it": [0.5, 2.5].allSatisfy { hit(line + $0, header, header.bounds.midY) === handle },
                "the line below": [-2.5, 2.5].allSatisfy { hit(below + $0, table, rows.minY + header.bounds.height * 2 + 4) === handle }
            ]
            name.width = was
            record(step, ok: found.values.allSatisfy { $0 }, found.merging(["scrollBar": line - edge > 1]) { a, _ in a })
            done()

        case "columnsKept":
            // The columns are as wide as the last "columnDrag" in this pane left them ("kept" false: they fit again).
            let p = pane(step)
            wc.window?.contentView?.layoutSubtreeIfNeeded()
            let now = headings(p)?.table.tableColumns.map(\.width) ?? [], then = draggedWidths[p.index] ?? []
            record(step, ok: !now.isEmpty && (now == then) == (step["kept"] as? Bool ?? true),
                   ["now": now.map { Double($0) }, "dragged": then.map { Double($0) }])
            done()

        case "groupHeader":
            // A Group By header, by title: "click" (a mouse click on it, ⌥ with "option"), "rightClick" (its menu as
            // the right mouse button opens it: "has", "pick").
            let p = pane(step)
            guard let list = p.fileView as? ListView, let title = step["title"] as? String, let row = list.qaHeaderRow(title),
                  let w = list.outline.window else {
                record(step, ok: false, ["error": "no such header", "groups": (p.fileView as? ListView)?.qaGroups ?? []]); done(); return
            }
            let o = list.outline
            let r = o.rect(ofRow: row)
            let at = o.convert(NSPoint(x: r.minX + 40, y: r.midY), to: nil)
            let before = o.selectedRowIndexes
            var ok = true
            var info: [String: Any] = [:]
            if step["rightClick"] as? Bool == true {
                let ev = NSEvent.mouseEvent(with: .rightMouseDown, location: at, modifierFlags: [], timestamp: 0,
                                            windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                let menu = ev.flatMap { o.menu(for: $0) }
                let shown = menu.map(visibleTitles) ?? []
                ok = menu != nil && (step["has"] as? [String] ?? []).allSatisfy(shown.contains)
                    && o.selectedRowIndexes == before
                if let m = menu { ok = ok && pick(m, step["pick"] as? String) }
                info["items"] = shown
            } else {
                let flags: NSEvent.ModifierFlags = step["option"] as? Bool == true ? [.option] : []
                let ev = NSEvent.mouseEvent(with: .leftMouseDown, location: at, modifierFlags: flags, timestamp: 0,
                                            windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                if let ev { o.mouseDown(with: ev) } else { ok = false }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                info["groups"] = list.qaGroups
                info["selected"] = self.names(p.selectedItems)
                self.record(step, ok: ok, info)
                done()
            }

        case "addLocationFolder":
            // The Add Folder… button after the open panel's choice.
            SettingsWindowController.shared.addLocationColour(path: (step["path"] as? String ?? "").expandingHome)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                self.record(step, ok: Theme.settings.locationColours[canonicalFolder((step["path"] as? String ?? "").expandingHome).abbreviatingHome] != nil)
                done()
            }

        case "shortcutsOpen":
            KeyboardShortcutsWindowController.shared.show()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self.record(step, ok: KeyboardShortcutsWindowController.shared.qaIsVisible)
                done()
            }

        case "shortcutsClose":
            KeyboardShortcutsWindowController.shared.close()
            record(step, ok: !KeyboardShortcutsWindowController.shared.qaIsVisible)
            done()

        case "shortcutsList":
            let ks = KeyboardShortcutsWindowController.shared
            if let text = step["text"] as? String { ks.qaSearch(text) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                var ok = true
                if let vis = step["visible"] as? Bool { ok = ok && ks.qaIsVisible == vis }
                let count = ks.qaRowCount
                if let n = step["count"] as? Int { ok = ok && count == n }
                if let n = step["countAtLeast"] as? Int { ok = ok && count >= n }
                let first = ks.qaFirstRowTitle ?? ""
                if let f = step["first"] as? String { ok = ok && first == f }
                var keys: [String] = []
                if let id = step["id"] as? String {
                    keys = ks.qaKeys(id: id, args: step["args"] as? String)
                    if let want = step["keys"] as? [String] { ok = ok && keys == want }
                }
                if let s = step["statusContains"] as? String { ok = ok && ks.qaStatus.contains(s) }
                if let u = step["canUndo"] as? Bool { ok = ok && ks.qaCanUndo == u }
                var menuKeyGot = ""
                if let path = step["menuPath"] as? [String], let wantKey = step["menuKey"] as? String {
                    var parent = NSApp.mainMenu
                    var found: NSMenuItem?
                    for (i, title) in path.enumerated() {
                        guard let m = parent else { found = nil; break }
                        m.update()
                        let last = i == path.count - 1
                        found = m.items.first { last ? $0.title.hasPrefix(title) : $0.title == title }
                        if !last { parent = found?.submenu }
                    }
                    menuKeyGot = found.map(self.shortcut) ?? ""
                    ok = ok && menuKeyGot == wantKey
                }
                if let name = step["screenshot"] as? String {
                    self.screenshot(name, of: ks.qaWindow?.contentView, background: .windowBackgroundColor)
                }
                self.record(step, ok: ok, ["visible": ks.qaIsVisible, "count": count, "first": first,
                                           "keys": keys, "status": ks.qaStatus, "canUndo": ks.qaCanUndo,
                                           "menuKey": menuKeyGot])
                done()
            }

        case "shortcutsRecord":
            let ks = KeyboardShortcutsWindowController.shared
            var started = true
            var route = ""
            if let id = step["id"] as? String {
                started = step["click"] as? Bool == true
                    ? ks.qaClickKey(id: id, args: step["args"] as? String, index: step["index"] as? Int ?? 0)
                    : ks.qaStartRecording(id: id, args: step["args"] as? String, index: step["index"] as? Int)
            }
            if let spec = step["keys"] as? String, let win = ks.qaWindow, let ev = keyEvent(spec, window: win) {
                if let row = step["row"] as? String { started = started && ks.qaSelect(id: row) }
                route = ks.qaSendKey(ev)
                // True when neither the key map nor the menus saw the key.
                if let want = step["handled"] as? Bool { started = started && (route == "window") == want }
            }
            // The menus' own answer while this window has the keyboard: each of these items must be off.
            var menuOn: [String] = []
            for path in step["menuBlocked"] as? [[String]] ?? [] {
                var items = NSApp.mainMenu?.items ?? []
                for title in path.dropLast() { items = items.first { $0.title == title }?.submenu?.items ?? [] }
                let item = items.first { $0.title.hasPrefix(path.last ?? "") }
                let isOn = KeyboardShortcutsWindowController.qaWithKeyboard { item.map { AppDelegate.shared.validateMenuItem($0) } }
                if isOn != false { menuOn.append(item?.title ?? "no item \(path)") }
            }
            started = started && menuOn.isEmpty
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                var ok = started
                if let rec = step["recording"] as? Bool { ok = ok && ks.isRecording == rec }
                if let s = step["statusContains"] as? String { ok = ok && ks.qaStatus.contains(s) }
                if let c = step["clash"] as? Bool { ok = ok && (ks.qaClashMessage != nil) == c }
                if let cs = step["clashContains"] as? String { ok = ok && (ks.qaClashMessage ?? "").contains(cs) }
                var keys: [String] = []
                if let id = step["id"] as? String {
                    keys = ks.qaKeys(id: id, args: step["args"] as? String)
                }
                if let name = step["screenshot"] as? String {
                    self.screenshot(name, of: ks.qaWindow?.contentView, background: .windowBackgroundColor)
                }
                self.record(step, ok: ok, ["recording": ks.isRecording, "status": ks.qaStatus, "route": route, "menuOn": menuOn,
                                           "clash": ks.qaClashMessage ?? "", "keys": keys])
                done()
            }

        case "shortcutsClash":
            let ks = KeyboardShortcutsWindowController.shared
            var ok = ks.qaAnswerClash(useHere: step["useHere"] as? Bool ?? false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                if let want = step["clashContains"] as? String { ok = ok && (ks.qaClashMessage ?? "").contains(want) }
                if let want = step["clash"] as? Bool { ok = ok && (ks.qaClashMessage != nil) == want }
                self.record(step, ok: ok, ["status": ks.qaStatus, "canUndo": ks.qaCanUndo, "clash": ks.qaClashMessage ?? ""])
                done()
            }

        case "shortcutsRemove":
            let ks = KeyboardShortcutsWindowController.shared
            let ok = ks.qaRemove(id: step["id"] as? String ?? "", args: step["args"] as? String, index: step["index"] as? Int ?? 0)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self.record(step, ok: ok, ["status": ks.qaStatus, "canUndo": ks.qaCanUndo])
                done()
            }

        case "shortcutsReset":
            let ks = KeyboardShortcutsWindowController.shared
            let ok = ks.qaReset(id: step["id"] as? String ?? "", args: step["args"] as? String)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self.record(step, ok: ok, ["status": ks.qaStatus, "canUndo": ks.qaCanUndo])
                done()
            }

        case "shortcutsUndo":
            let ks = KeyboardShortcutsWindowController.shared
            // "locked": the config folder can't be written meanwhile, so the undo must fail and stay available.
            let folder = AppDelegate.shared.config.keybindingsURL.resolvingSymlinksInPath().deletingLastPathComponent().path
            let locked = step["locked"] as? Bool ?? false
            if locked { chmod(folder, 0o500) }
            let undone = ks.qaUndo()
            if locked { chmod(folder, 0o700) }
            let ok = undone != locked && ks.qaCanUndo == locked
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self.record(step, ok: ok, ["status": ks.qaStatus, "canUndo": ks.qaCanUndo])
                done()
            }

        case "shortcutsRestore":
            let ks = KeyboardShortcutsWindowController.shared
            let ok = ks.qaRestoreDefaults(confirm: step["confirm"] as? Bool ?? true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self.record(step, ok: ok, ["status": ks.qaStatus, "canUndo": ks.qaCanUndo])
                done()
            }

        case "shortcutsFile":
            let url = AppDelegate.shared.config.keybindingsURL.resolvingSymlinksInPath()
            if let write = step["write"] as? String {
                AppDelegate.shared.config.write(write, to: url)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                    var ok = true
                    if let want = step["contains"] as? [String] { ok = ok && want.allSatisfy { text.contains($0) } }
                    if let avoid = step["lacks"] as? [String] { ok = ok && !avoid.contains { text.contains($0) } }
                    self.record(step, ok: ok, ["text": text])
                    done()
                }
            } else {
                let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                var ok = true
                if let want = step["contains"] as? [String] { ok = ok && want.allSatisfy { text.contains($0) } }
                if let avoid = step["lacks"] as? [String] { ok = ok && !avoid.contains { text.contains($0) } }
                record(step, ok: ok, ["text": text])
                done()
            }

        case "arrivals":
            // QA checks for item 31 (new arrivals glow once and per-row Undo).
            let p = pane(step)
            let action = step["action"] as? String ?? "check"
            var ok = true
            var info: [String: Any] = [:]
            switch action {
            case "resetCounts":
                ArrivalGlow.qaResetCounts()
            case "activate":
                wc.activate(pane: step["pane"] as? Int ?? 0)
            case "writeFile":
                let path = (step["path"] as? String ?? "").expandingHome
                let text = step["text"] as? String ?? "arrived"
                do {
                    try text.write(toFile: path, atomically: true, encoding: .utf8)
                    info["path"] = path
                } catch {
                    ok = false
                    info["error"] = error.localizedDescription
                }
            case "renameFile":
                let from = (step["from"] as? String ?? "").expandingHome
                let to = (step["to"] as? String ?? "").expandingHome
                do {
                    try FileManager.default.moveItem(atPath: from, toPath: to)
                    info["to"] = to
                } catch {
                    ok = false
                    info["error"] = error.localizedDescription
                }
            case "reload":
                p.folderModel.load(sync: true)
            case "rowUndo":
                var clicked: RowUndoButton?
                func find(_ table: NSTableView, _ nameAt: (Int) -> String?) {
                    let want = step["name"] as? String
                    table.enumerateAvailableRowViews { rv, row in
                        guard clicked == nil, let r = rv as? FileRowView,
                              want == nil || nameAt(row) == want,
                              let cell = r.subviews.first(where: { $0 is NameCellView }) as? NameCellView,
                              let b = cell.undoButton, !b.isHidden else { return }
                        clicked = b
                    }
                }
                if let list = p.fileView as? ListView {
                    find(list.outline) { (list.outline.item(atRow: $0) as? ListNode)?.item.name }
                } else if let cols = p.fileView as? ColumnsView {
                    for (t, c) in zip(cols.qaTables, cols.qaColumns) {
                        find(t) { (c["names"] as? [String])?[$0] }
                    }
                }
                if let b = clicked {
                    b.performClick(nil)
                } else {
                    ok = false
                }
                info["clicked"] = clicked != nil
            case "contextUndo":
                let menu = wc.contextMenu(for: p.selectedItems, in: p)
                let firstTitle = menu.items.first?.title ?? ""
                let sepAfter = menu.items.count > 1 && menu.items[1].isSeparatorItem
                let hasIcon = menu.items.first?.image != nil
                info["firstTitle"] = firstTitle
                info["separatorAfterFirst"] = sepAfter
                info["hasIcon"] = hasIcon
                if let want = step["firstTitle"] as? String { ok = ok && firstTitle == want }
                if let want = step["separatorAfterFirst"] as? Bool { ok = ok && sepAfter == want }
                if let want = step["hasIcon"] as? Bool { ok = ok && hasIcon == want }
                if step["pick"] as? Bool == true {
                    if let first = menu.items.first, first.isEnabled {
                        menu.performActionForItem(at: 0)
                    } else {
                        ok = false
                    }
                }
            default:
                ok = false
            }
            if action == "reload" || action == "rowUndo" || action == "contextUndo" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    p.folderModel.load(sync: true)
                    self.record(step, ok: ok, info)
                    done()
                }
            } else {
                record(step, ok: ok, info)
                done()
            }

        case "actionOpen":
            let ok = SettingsWindowController.shared.qaOpenActionSheet(named: step["name"] as? String, viaShortcuts: step["via"] as? String == "shortcuts")
            if let sz = step["size"] as? [Double], sz.count == 2, let sheet = ActionSheet.current?.qaWindow {
                sheet.setContentSize(NSSize(width: sz[0], height: sz[1]))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self.record(step, ok: ok)
                done()
            }

        case "actionSet":
            guard let sheet = ActionSheet.current else {
                record(step, ok: false, ["error": "no action sheet open"])
                done()
                return
            }
            let ok = sheet.qaSetField(step["field"] as? String ?? "", value: step["value"] ?? "")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self.record(step, ok: ok, [
                    "saveEnabled": sheet.qaSaveEnabled,
                    "preview": sheet.qaPreview,
                    "findings": sheet.qaFindings.map { ($0.level == .error ? "error: " : "warning: ") + $0.text },
                ])
                done()
            }

        case "actionFix":
            guard let sheet = ActionSheet.current else {
                record(step, ok: false, ["error": "no action sheet open"])
                done()
                return
            }
            let ok = sheet.qaPressFix(titleContains: step["title"] as? String ?? "")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                let d = sheet.qaDraft
                self.record(step, ok: ok, [
                    "command": d.commandText,
                    "shell": d.shell,
                    "findings": sheet.qaFindings.map { ($0.level == .error ? "error: " : "warning: ") + $0.text },
                ])
                done()
            }

        case "actionKey":
            guard let win = SettingsWindowController.shared.window else {
                record(step, ok: false, ["error": "no settings window"])
                done()
                return
            }
            var ok = true
            var route = ""
            if step["start"] as? Bool == true { ActionSheet.current?.qaStartRecording() }
            if let spec = step["keys"] as? String,
               let ev = keyEvent(spec, window: ActionSheet.current?.qaWindow ?? win) {
                route = SettingsWindowController.shared.qaSendKey(ev)
                if let want = step["handled"] as? Bool { ok = ok && (route == "window") == want }
            }
            var menuOn: [String] = []
            for path in step["menuBlocked"] as? [[String]] ?? [] {
                var items = NSApp.mainMenu?.items ?? []
                for title in path.dropLast() { items = items.first { $0.title == title }?.submenu?.items ?? [] }
                let item = items.first { $0.title.hasPrefix(path.last ?? "") }
                let isOn = SettingsWindowController.qaWithKeyboard { item.map { AppDelegate.shared.validateMenuItem($0) } }
                if isOn != false { menuOn.append(item?.title ?? "no item \(path)") }
            }
            ok = ok && menuOn.isEmpty
            if let wantKey = step["key"] as? String {
                ok = ok && (ActionSheet.current?.qaKey ?? "") == wantKey
            }
            if let rec = step["recording"] as? Bool {
                ok = ok && (ActionSheet.current?.isRecording ?? false) == rec
            }
            if step["close"] as? Bool == true { win.performClose(nil) }  // the red button
            if let open = step["settingsOpen"] as? Bool { ok = ok && win.isVisible == open }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self.record(step, ok: ok, [
                    "route": route,
                    "menuOn": menuOn,
                    "key": ActionSheet.current?.qaKey ?? "",
                    "recording": ActionSheet.current?.isRecording ?? false,
                    "findings": ActionSheet.current?.qaFindings.map { ($0.level == .error ? "error: " : "warning: ") + $0.text } ?? [],
                ])
                done()
            }

        case "actionSave":
            guard let sheet = ActionSheet.current else {
                record(step, ok: false, ["error": "no action sheet open"])
                done()
                return
            }
            sheet.qaSave()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                let stillOpen = ActionSheet.current != nil
                let saveErr = sheet.qaSaveError
                var ok = stillOpen == (step["expectOpen"] as? Bool ?? false)
                if let want = step["errorContains"] as? String { ok = ok && saveErr.contains(want) }
                self.record(step, ok: ok, [
                    "open": stillOpen,
                    "saveError": saveErr,
                    "status": SettingsWindowController.shared.qaActionStatus,
                ])
                done()
            }

        case "actionCancel":
            if step["saveFirst"] as? Bool == true { ActionSheet.current?.qaSave() }
            ActionSheet.current?.qaCancel()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                self.record(step, ok: ActionSheet.current == nil)
                done()
            }

        case "actionRemove":
            let ok = SettingsWindowController.shared.qaRemoveAction(named: step["name"] as? String ?? "")
            let status = SettingsWindowController.shared.qaActionStatus
            var pass = ok == (step["expectOk"] as? Bool ?? true)
            if let want = step["statusContains"] as? String { pass = pass && status.contains(want) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self.record(step, ok: pass, ["status": status, "canUndo": SettingsWindowController.shared.qaActionCanUndo])
                done()
            }

        case "actionUndo":
            let ok = SettingsWindowController.shared.qaUndoAction()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self.record(step, ok: ok, [
                    "status": SettingsWindowController.shared.qaActionStatus,
                    "canUndo": SettingsWindowController.shared.qaActionCanUndo,
                ])
                done()
            }

        case "actionRead":
            let url = AppDelegate.shared.config.actionsURL.resolvingSymlinksInPath()
            if let write = step["write"] as? String {
                AppDelegate.shared.config.write(write, to: url)
                _ = AppDelegate.shared.reloadActions()
            }
            if let sz = step["size"] as? [Double], sz.count == 2, let sheet = ActionSheet.current?.qaWindow {
                sheet.setContentSize(NSSize(width: sz[0], height: sz[1]))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                let ctl = SettingsWindowController.shared
                let sheet = ActionSheet.current
                let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                let rows = ctl.qaActionRows
                let findings = sheet?.qaFindings ?? []
                let errors = findings.filter { $0.level == .error }.map(\.text)
                let warnings = findings.filter { $0.level == .warning }.map(\.text)
                let fixes = findings.compactMap { $0.fix?.title }
                var ok = true
                if let n = step["count"] as? Int { ok = ok && rows.count == n }
                if let names = step["names"] as? [String] { ok = ok && rows.map { $0.first ?? "" } == names }
                if let s = step["statusContains"] as? String { ok = ok && ctl.qaActionStatus.contains(s) }
                if let b = step["addEnabled"] as? Bool { ok = ok && ctl.qaActionAddEnabled == b }
                if let b = step["editEnabled"] as? Bool { ok = ok && ctl.qaActionEditEnabled == b }
                if let b = step["canUndo"] as? Bool { ok = ok && ctl.qaActionCanUndo == b }
                if let b = step["open"] as? Bool { ok = ok && (sheet != nil) == b }
                if let b = step["saveEnabled"] as? Bool { ok = ok && (sheet?.qaSaveEnabled ?? false) == b }
                if let s = step["saveErrorContains"] as? String { ok = ok && (sheet?.qaSaveError ?? "").contains(s) }
                if let s = step["previewContains"] as? String { ok = ok && (sheet?.qaPreview ?? "").contains(s) }
                if let s = step["findingError"] as? String { ok = ok && errors.contains { $0.contains(s) } }
                if let s = step["findingWarning"] as? String { ok = ok && warnings.contains { $0.contains(s) } }
                if let s = step["findingFix"] as? String { ok = ok && fixes.contains { $0.contains(s) } }
                if let want = step["textContains"] as? [String] { ok = ok && want.allSatisfy { text.contains($0) } }
                if let avoid = step["textLacks"] as? [String] { ok = ok && !avoid.contains { text.contains($0) } }
                if let eq = step["textEquals"] as? String { ok = ok && text == eq }
                if let name = step["screenshot"] as? String {
                    let targetView = (step["target"] as? String == "sheet") ? sheet?.qaContentView : ctl.window?.contentView
                    self.screenshot(name, of: targetView, background: .windowBackgroundColor)
                }
                self.record(step, ok: ok, [
                    "rows": rows,
                    "status": ctl.qaActionStatus,
                    "addEnabled": ctl.qaActionAddEnabled,
                    "editEnabled": ctl.qaActionEditEnabled,
                    "canUndo": ctl.qaActionCanUndo,
                    "open": sheet != nil,
                    "saveEnabled": sheet?.qaSaveEnabled ?? false,
                    "errors": errors,
                    "warnings": warnings,
                    "fixes": fixes,
                    "preview": sheet?.qaPreview ?? "",
                    "text": text,
                ])
                done()
            }

        default:
            record(step, ok: false, ["error": "unknown op"])
            done()
        }
    }

    /// Until the pane's search has finished (15 s at most), then the results in the report.
    private func waitSearch(_ step: [String: Any], _ p: PaneController, done: @escaping () -> Void) {
        let start = Date()
        let timeout = (step["timeout"] as? Double) ?? 15
        func poll() {
            let s = p.folderModel.diskSearch
            if s?.finished == true || s == nil || Date().timeIntervalSince(start) > timeout {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    let ok = s?.finished ?? !p.folderModel.isSearch
                    self.record(step, ok: ok || step["mayTimeOut"] as? Bool == true,
                                ["results": p.folderModel.visible.prefix(50).map(\.name), "count": p.folderModel.visible.count,
                                 "engine": s?.engine.rawValue ?? "", "ms": s?.milliseconds ?? -1, "path": p.path])
                    done()
                }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: poll)
            }
        }
        poll()
    }

    /// The list's row and cells for a name in the pane's folder.
    static func cloudState(_ s: String) -> CloudStatus {
        switch s {
        case "cloudOnly": return CloudStatus(isCloudOnly: true, isUploaded: true)
        case "downloading": return CloudStatus(isCloudOnly: true, isDownloading: true, isUploaded: true)
        case "uploading": return CloudStatus(isCurrent: true, isUploading: true)
        case "conflict": return CloudStatus(isCurrent: true, isUploaded: true, hasConflict: true)
        case "error": return CloudStatus(isCurrent: true, hasError: true)
        case "shared": return CloudStatus(isCurrent: true, isUploaded: true, isShared: true)
        case "synced": return CloudStatus(isCurrent: true, isUploaded: true)
        default: return .local
        }
    }

    /// Cloud status (SPEC 3): the badge each row of the list draws (name -> badge, "" for none), the tooltip of
    /// each, what Download Now and Remove Download asked macOS for, and how many statuses were read.
    private func checkCloud(_ step: [String: Any], _ p: PaneController) -> Bool {
        var ok = true
        if let want = step["cloudBadges"] as? [String: String] {
            for (name, badge) in want {
                guard let r = listRow(p, name) else { ok = false; continue }
                let col = r.list.outline.column(withIdentifier: NSUserInterfaceItemIdentifier(ListColumn.name.rawValue))
                guard col >= 0, let cell = r.list.outline.view(atColumn: col, row: r.index, makeIfNecessary: true) as? NameCellView else {
                    ok = false
                    continue
                }
                cell.layoutSubtreeIfNeeded()
                let shown = cell.cloud.isHidden ? "" : (cell.cloud.badge?.rawValue ?? "")
                ok = ok && shown == badge
                // A badge sits after the name, inside the cell, with its tooltip.
                if !badge.isEmpty {
                    ok = ok && cell.cloud.toolTip == cell.cloud.badge?.title && cell.cloud.frame.maxX <= cell.bounds.width + 0.5
                        && cell.cloud.frame.minX >= cell.name.frame.maxX
                }
            }
        }
        if let want = step["cloudCalls"] as? [String] {
            ok = ok && ((CloudStatusCache.shared.source as? StubCloudSource)?.calls ?? []) == want
        }
        if let most = step["cloudReadsAtMost"] as? Int { ok = ok && CloudStatusCache.shared.readCount <= most }
        if let least = step["cloudReadsAtLeast"] as? Int { ok = ok && CloudStatusCache.shared.readCount >= least }
        if let want = step["canRun"] as? [String: Bool] {
            for (id, v) in want { ok = ok && wc.canRun(id) == v }
        }
        if let want = step["thumbCloud"] as? [String: String], let t = p.fileView as? ThumbnailsView {
            let shown = t.qaCloudBadges
            for (name, badge) in want { ok = ok && (shown[name] ?? "missing") == badge }
        }
        return ok
    }

    /// Every list row's badge (name -> badge), for the report.
    /// The grey rows or tiles in a pane.
    static func placeholders(_ p: PaneController) -> Int {
        (p.fileView as? ListView)?.qaPlaceholders ?? (p.fileView as? ColumnsView)?.qaPlaceholders ?? (p.fileView as? ThumbnailsView)?.qaPlaceholders ?? 0
    }

    private func cloudBadgesShown(_ p: PaneController) -> [String: String] {
        guard let list = p.fileView as? ListView else { return [:] }
        let col = list.outline.column(withIdentifier: NSUserInterfaceItemIdentifier(ListColumn.name.rawValue))
        guard col >= 0 else { return [:] }
        var out: [String: String] = [:]
        for r in 0..<min(list.outline.numberOfRows, 60) {
            guard let node = list.outline.item(atRow: r) as? ListNode,
                  let cell = list.outline.view(atColumn: col, row: r, makeIfNecessary: false) as? NameCellView,
                  !cell.cloud.isHidden, let b = cell.cloud.badge else { continue }
            out[node.item.name] = b.rawValue
        }
        return out
    }

    private func listRow(_ p: PaneController, _ name: String) -> (row: FileRowView, index: Int, list: ListView)? {
        guard let list = p.fileView as? ListView else { return nil }
        guard let i = (0..<list.outline.numberOfRows).first(where: { (list.outline.item(atRow: $0) as? ListNode)?.item.name == name }),
              let rv = list.outline.rowView(atRow: i, makeIfNecessary: true) as? FileRowView else { return nil }
        return (rv, i, list)
    }

    /// The pane polish options (SPEC 3, pane polish): the active edge, sizes, type-filter buttons, calm motion.
    /// Navigation (SPEC 3 and 6, Keep list PR 5): the sidebar's sections and rows, the drive bar, the path's ▾ menus.
    private func checkNavigation(_ step: [String: Any], _ p: PaneController) -> Bool {
        var ok = true
        let sb = wc.sidebar!
        if let want = step["sidebarSections"] as? [String] { ok = ok && sb.qaSections == want }
        if let want = step["sidebarRows"] as? [String: [String]] {
            for (section, rows) in want { ok = ok && sb.qaRows(section) == rows }
        }
        if let want = step["sidebarRowsStart"] as? [String: [String]] {
            for (section, rows) in want { ok = ok && Array(sb.qaRows(section).prefix(rows.count)) == rows }
        }
        if let want = step["sidebarRowsEnd"] as? [String: [String]] {
            for (section, rows) in want { ok = ok && Array(sb.qaRows(section).suffix(rows.count)) == rows }
        }
        if let want = step["sidebarRowsLack"] as? [String: [String]] {
            for (section, rows) in want { ok = ok && !sb.qaRows(section).contains(where: rows.contains) }
        }
        if let c = step["cloudCell"] as? [String: Any], let name = c["name"] as? String {
            // A cloud row: its grey account on the right, its icon (the accent cloud, or the provider's own) and tooltip.
            let section = c["section"] as? String ?? "Locations"
            guard let cell = sb.qaCell(name, in: section) else { return false }
            if let d = c["detail"] as? String { ok = ok && (cell.detail?.stringValue ?? "") == d }
            if let accent = c["accent"] as? Bool {
                ok = ok && (cell.icon.contentTintColor == Theme.accent) == accent && (cell.icon.image?.isTemplate ?? false) == accent
            }
            if let tip = c["tooltipStarts"] as? String { ok = ok && (cell.toolTip ?? "").hasPrefix(tip) }
            // "icon": the icons.json name the row draws (Locations' provider marks).
            if let icon = c["icon"] as? String { ok = ok && cell.icon.image != nil && cell.icon.image === Icons.symbol(icon) }
        }
        if let want = step["drives"] as? [String] { ok = ok && p.driveBar.qaNames == want }
        if let want = step["drivesShown"] as? [String] { ok = ok && p.driveBar.qaShown == want }
        if let want = step["drivesOverflow"] as? [String] { ok = ok && p.driveBar.qaOverflow == want }
        if let want = step["drivesEjectable"] as? [String] { ok = ok && p.driveBar.qaEjectable == want }
        if let want = step["driveCurrent"] as? String { ok = ok && p.driveBar.qaCurrentName == want }
        if let want = step["driveBar"] as? Bool {
            p.container.layoutSubtreeIfNeeded()
            // Shown: 26 px above the tabs, the tabs below it. Hidden: the tabs right under the pane's top bar.
            ok = ok && p.driveBar.isHidden == !want
                && (want ? p.driveBar.frame.height == DriveBar.height && p.tabStrip.frame.minY >= p.driveBar.frame.maxY : p.tabStrip.frame.minY < DriveBar.height)
        }
        if let want = step["searchScopeTitle"] as? String { ok = ok && p.folderModel.diskSearch?.scopeTitle == want }
        if let want = step["trailingArrow"] as? Bool { ok = ok && p.crumbs.qaTrailingArrow == want }
        if let want = step["volumeMemory"] as? [String: String] {
            let m = AppDelegate.shared.state.volumeFolders
            for (k, v) in want { ok = ok && m[k.expandingHome] == canonicalFolder(v.expandingHome) }
        }
        if let want = step["recentFirst"] as? [String] {
            ok = ok && Array(AppDelegate.shared.state.recent.map(\.expandingHome).prefix(want.count)) == want.map { canonicalFolder($0.expandingHome) }
        }
        return ok
    }

    /// Group By (roadmap item 15): the headers as drawn, the folder's Group By, and that a header is never a file target.
    private func checkGroups(_ step: [String: Any], _ p: PaneController) -> Bool {
        let list = p.fileView as? ListView
        var ok = true
        if let g = step["groups"] as? [String] { ok = ok && list?.qaGroups == g }
        if let g = step["groupBy"] as? String { ok = ok && p.folderModel.groupBy.rawValue == g }
        if let g = step["grouped"] as? Bool { ok = ok && (list?.isGrouped ?? false) == g }
        if step["noHeaderSelected"] as? Bool == true, let o = list?.outline {
            ok = ok && !o.selectedRowIndexes.contains { o.item(atRow: $0) is GroupHeader }
        }
        if let t = step["dropOnHeaderGoesHere"] as? String {
            // A drop on the header goes to the folder the pane shows, never to a file or a group.
            ok = ok && list?.qaHeaderRow(t).map { list!.qaDropFolder(onRow: $0) == p.targetFolder } == true
        }
        if let g = step["savedGroup"] as? String {
            ok = ok && AppDelegate.shared.folderView(for: p.path)?.group == g
        }
        return ok
    }

    private typealias PointerRow = (name: String, index: Int, table: NSTableView, hover: RowHover)

    /// Every row the pointer can be on: the pane's list, columns or sizes, or the sidebar's with a "sidebar" key.
    private func pointedRows(_ step: [String: Any]) -> [PointerRow] {
        func rows(_ t: NSTableView, _ h: RowHover, _ name: (Int) -> String?) -> [PointerRow] {
            (0..<t.numberOfRows).compactMap { i in name(i).map { ($0, i, t, h) } }
        }
        if step["sidebar"] != nil || step["pointedSidebar"] != nil {
            let o = wc.sidebar.outline
            return rows(o, o.hover) { (o.item(atRow: $0) as? SidebarController.Row)?.name ?? (o.item(atRow: $0) as? SidebarController.Section)?.title }
        }
        let p = pane(step)
        if let v = p.fileView as? ListView {
            return rows(v.outline, v.outline.hover) { (v.outline.item(atRow: $0) as? ListNode)?.item.name }
        }
        if let v = p.fileView as? SizeView { return rows(v.table, v.table.hover) { v.rowNames[$0] } }
        if let v = p.fileView as? ColumnsView {
            return zip(v.qaTables, v.qaColumns).flatMap { t, c in rows(t, t.hover) { (c["names"] as? [String])?[$0] } }
        }
        return []
    }

    /// Until the path field's suggestions for what is typed are in (at most 5 s).
    private func waitSuggestions(_ p: PaneController, _ then: @escaping (Bool) -> Void) {
        let limit = Date().addingTimeInterval(5)
        func poll() {
            if p.suggestions.qaSettled || Date() > limit { return then(p.suggestions.qaSettled) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { poll() }
        }
        poll()
    }

    /// The Git tag each row or tile on screen draws (name -> letter, "" for none).
    private func gitMarksShown(_ p: PaneController) -> [String: String] {
        func shown(_ g: GitTagView?) -> String { g.map { $0.isHidden ? "" : ($0.mark?.letter ?? "") } ?? "" }
        var out: [String: String] = [:]
        if let v = p.fileView as? ListView {
            v.outline.enumerateAvailableRowViews { rv, r in
                guard let n = v.outline.item(atRow: r) as? ListNode, let cell = rv.view(atColumn: 0) as? NameCellView else { return }
                out[n.item.name] = shown(cell.git)
            }
        } else if let v = p.fileView as? ColumnsView {
            for t in v.qaTables {
                t.enumerateAvailableRowViews { rv, _ in
                    if let cell = rv.view(atColumn: 0) as? NameCellView { out[cell.name.stringValue] = shown(cell.git) }
                }
            }
        } else if let v = p.fileView as? ThumbnailsView {
            for case let cell as ThumbItem in v.grid.visibleItems() {
                if let ip = v.grid.indexPath(for: cell), let it = v.item(at: ip.item) { out[it.name.singleLine] = shown(cell.git) }
            }
        }
        return out
    }

    private func gitObserved(_ p: PaneController) -> [String: Any] {
        ["gitBranch": p.gitBranch.isHidden ? "" : p.gitBranch.title, "gitCompact": p.gitBranch.compact, "gitMarks": gitMarksShown(p),
         "gitRuns": GitCenter.shared.runs, "gitIdle": GitCenter.shared.qaIdle, "gitTip": p.gitBranch.toolTip ?? ""]
    }

    /// The path field's suggestions (SPEC 4.4), Git in the path row and on the rows (SPEC 3.9), and the row's fit.
    private func checkPathBar(_ step: [String: Any], _ p: PaneController) -> Bool {
        var ok = true
        if let on = step["suggestionsShown"] as? Bool { ok = ok && p.suggestions.isShown == on && (!on || (p.suggestions.qaPlaced && p.suggestions.qaNamesWhole)) }
        if let want = step["suggestions"] as? [String] { ok = ok && p.suggestions.items.map(\.name) == want }
        if let n = step["suggestionsRecent"] as? Int { ok = ok && p.suggestions.items.prefix { $0.isRecent }.count == n }
        if let want = step["suggestionChosen"] as? String { ok = ok && (p.suggestions.chosen?.name ?? "") == want }
        if let want = step["pathText"] as? String { ok = ok && p.pathField.isEditable && p.pathField.stringValue.expandingHome == want.expandingHome }
        if let want = step["gitBranch"] as? String {
            ok = ok && (p.gitBranch.isHidden ? "" : p.gitBranch.title) == want
            // In the row's free room: after the path, before the count.
            if !want.isEmpty {
                let f = p.gitBranch.frame
                ok = ok && f.minX >= p.crumbs.frame.maxX && f.maxX <= p.container.bounds.width
                    && (p.countLabel.isHidden || f.maxX <= p.countLabel.frame.maxX - ceil(p.countLabel.attributedStringValue.size().width))
            }
        }
        if let want = step["gitCompact"] as? Bool { ok = ok && p.gitBranch.compact == want }
        if let want = step["gitTip"] as? String { ok = ok && p.gitBranch.toolTip?.contains(want) == true }
        if let gone = step["gitTipWithout"] as? String { ok = ok && p.gitBranch.toolTip.map { !$0.isEmpty && !$0.contains(gone) } == true }
        if let want = step["gitMarks"] as? [String: String] {
            let have = gitMarksShown(p)
            ok = ok && want.allSatisfy { have[$0.key] == $0.value }
        }
        if step["taggedNamesWhole"] as? Bool == true {
            // A tag after a name never cuts it while the column has room.
            let tables = (p.fileView as? ListView).map { [$0.outline as NSTableView] } ?? (p.fileView as? ColumnsView)?.qaTables ?? []
            ok = ok && !tables.isEmpty
            for t in tables {
                t.enumerateAvailableRowViews { rv, _ in
                    if let cell = rv.view(atColumn: 0) as? NameCellView { ok = ok && !cell.gitCutsName }
                }
            }
        }
        if let want = step["countShown"] as? Bool { ok = ok && p.countLabel.isHidden != want }
        return ok
    }

    /// Clear rows (SPEC 3.3 and 3, Rows and buttons): the column widths, the tint under the pointer, 1 look for on.
    private func checkRows(_ step: [String: Any], _ p: PaneController) -> Bool {
        var ok = true
        // The names whose row shows the tint now: 1 row, or none ("").
        for key in ["pointed", "pointedSidebar"] {
            guard let want = step[key] as? String else { continue }
            let lit = pointedRows(step).filter {
                ($0.table.rowView(atRow: $0.index, makeIfNecessary: false) as? any PointedRow)?.hoverTint.isShown == true
            }
            ok = ok && lit.map(\.name) == (want.isEmpty ? [] : [want])
        }
        func cell(_ name: String, _ column: String) -> TextCellView? {
            guard let r = listRow(p, name), let col = r.list.outline.tableColumns.firstIndex(where: { $0.identifier.rawValue == column }) else { return nil }
            let c = r.list.outline.view(atColumn: col, row: r.index, makeIfNecessary: true) as? TextCellView
            c?.layoutSubtreeIfNeeded()
            return c
        }
        if let want = step["kinds"] as? [String: String] { for (n, k) in want { ok = ok && cell(n, "kind")?.text.stringValue == k } }
        if let want = step["kindTips"] as? [String: String] {
            for (n, k) in want { ok = ok && (cell(n, "kind")?.toolTip ?? "").localizedCaseInsensitiveContains(k) }
        }
        if step["sizesWhole"] as? Bool == true, let list = p.fileView as? ListView {
            // The cell's own size: intrinsicContentSize is about 4 pt less than what the text needs to be drawn whole.
            func whole(_ f: NSTextField) -> Bool { f.frame.width >= (f.cell?.cellSize.width ?? 0) }
            // The rows on screen first, as they are: no layout asked for, so one that was missed shows.
            let col = list.outline.column(withIdentifier: NSUserInterfaceItemIdentifier("size"))
            list.outline.enumerateAvailableRowViews { rv, _ in
                guard col >= 0, let c = rv.view(atColumn: col) as? TextCellView, !c.text.stringValue.isEmpty else { return }
                ok = ok && whole(c.text) && (c.unit.isHidden || whole(c.unit))
            }
            // Every size and unit has the room its label asks for.
            for r in 0..<list.outline.numberOfRows {
                guard let n = (list.outline.item(atRow: r) as? ListNode)?.item.name else { continue }
                guard let c = cell(n, "size") else { ok = false; continue }
                ok = ok && !c.text.stringValue.isEmpty && whole(c.text) && (c.unit.isHidden || whole(c.unit))
            }
        }
        if let want = step["kindSqueezed"] as? Bool, let list = p.fileView as? ListView {
            // Squeezed: Kind is at its narrowest and the name has the rest. Not: every kind and name shows whole.
            func width(_ id: String) -> CGFloat { list.outline.tableColumns.first { $0.identifier.rawValue == id }?.width ?? 0 }
            let small = Theme.listFont(size: max(9, Theme.listSize - 1))
            let least = ListView.leastKind(small)
            let widest = p.folderModel.visible.map { textWidth(Format.shortKind($0), font: small) }.max() ?? 0
            ok = ok && (want ? abs(width("kind") - least) <= 1 && width("name") >= 160 : width("kind") >= widest + 8)
        }
        func same(_ a: CGColor?, _ b: NSColor) -> Bool {
            var x: NSColor?, y: NSColor?
            p.container.effectiveAppearance.performAsCurrentDrawingAppearance {
                x = a.flatMap { NSColor(cgColor: $0) }?.usingColorSpace(.sRGB)
                y = b.usingColorSpace(.sRGB)
            }
            guard let x, let y else { return false }
            return abs(x.redComponent - y.redComponent) + abs(x.greenComponent - y.greenComponent) + abs(x.blueComponent - y.blueComponent)
                + abs(x.alphaComponent - y.alphaComponent) < 0.02
        }
        // On is a light tint; the accent itself is the selected row's (roadmap item 34).
        let on = p.container.tint?.soft ?? Theme.accentOn
        if let t = (step["typeOn"] as? String).flatMap(FileTypeFilter.init(rawValue:)) {
            // The type button that is on has the light accent, grey in the other pane (`typeGrey`); the others have none.
            let fill = step["typeGrey"] as? Bool == true ? Theme.selectionInactive : on
            for f in FileTypeFilter.allCases { ok = ok && same(p.typeBar.qaFill(f), f == t ? fill : .clear) }
        }
        if let v = step["driveOn"] as? Bool {
            ok = ok && same(p.driveBar.currentFill.cgColor(in: p.container), v ? on : Theme.selectionInactive)
                && same(p.crumbs.currentFill.cgColor(in: p.container), v ? on : Theme.selectionInactive)
        }
        if let v = step["accentOnlyOnRow"] as? Double {
            // The selected row's accent stands out: at least v times as far from the background as anything else that is lit.
            p.container.effectiveAppearance.performAsCurrentDrawingAppearance {
                let row = NSColor.contrast(p.container.tint?.fill ?? Theme.accentFill, Theme.bg)
                for lit in [on, Theme.accentOn, Theme.activeBar] {
                    let c = NSColor.contrast(lit, Theme.bg)
                    ok = ok && c > 1.05 && row >= v * c
                }
                // What is lit still differs from what is grey, and its text reads.
                ok = ok && !same(Theme.accentOn.cgColor, Theme.selectionInactive) && NSColor.contrast(Theme.fg, Theme.accentOn) >= 4.5
            }
        }
        if let ids = step["barAccent"] as? [String] {
            // Buttons that are on, in the light accent, their icon in 1 colour.
            for id in ids {
                guard let (seg, i) = wc.topBar.qaSegments(id) else { ok = false; continue }
                ok = ok && seg.isOn(i) && same(seg.onFill.cgColor(in: p.container), Theme.accentOn) && seg.image(forSegment: i)?.isTemplate == true
            }
        }
        return ok
    }

    private func checkPanePolish(_ step: [String: Any], _ p: PaneController) -> Bool {
        var ok = true
        func same(_ a: NSColor, _ b: NSColor) -> Bool {
            var x: NSColor?, y: NSColor?
            p.container.effectiveAppearance.performAsCurrentDrawingAppearance {
                x = a.usingColorSpace(.sRGB)
                y = b.usingColorSpace(.sRGB)
            }
            return x != nil && x == y
        }
        if let v = step["activeEdge"] as? Bool {
            // Shown: 3 px wide, on the pane's left, from top to bottom, over the rest.
            p.container.layoutSubtreeIfNeeded()
            let e = p.activeEdge
            ok = ok && e.isHidden == !v
            if v { ok = ok && e.frame.minX == 0 && e.frame.width == 3 && e.frame.height == p.container.bounds.height }
        }
        if let v = step["edgeAccent"] as? Bool {
            // The accent while the window has the keys, grey when not.
            ok = ok && same(p.activeEdge.color, v ? (p.container.tint?.mark ?? Theme.activeBar) : Theme.line2)
        }
        if let v = step["selectionEmphasized"] as? Bool {
            if let list = p.fileView as? ListView { ok = ok && list.outline.activePane == v } else { ok = false }
        }
        if let want = step["sizeCells"] as? [String: String] {
            // Each row's number and unit, apart; then every number ends, and every unit starts, at the same x.
            var numberEnds = Set<CGFloat>(), unitStarts = Set<CGFloat>()
            for (name, text) in want {
                guard let r = listRow(p, name),
                      let col = r.list.outline.tableColumns.firstIndex(where: { $0.identifier.rawValue == "size" }),
                      let cell = r.list.outline.view(atColumn: col, row: r.index, makeIfNecessary: true) as? TextCellView else { ok = false; continue }
                cell.layoutSubtreeIfNeeded()
                let parts = text.split(separator: " ").map(String.init)
                ok = ok && cell.text.stringValue == parts.first && (parts.count > 1 ? (!cell.unit.isHidden && cell.unit.stringValue == parts[1]) : cell.unit.isHidden)
                if parts.count > 1 {
                    numberEnds.insert(cell.text.frame.maxX)
                    unitStarts.insert(cell.unit.frame.minX)
                    // Tabular digits, the unit greyer than the number.
                    let f = cell.text.font ?? Theme.listFont()
                    ok = ok && textWidth("1111", font: f) == textWidth("8888", font: f)
                }
            }
            ok = ok && numberEnds.count <= 1 && unitStarts.count <= 1
        }
        if let v = step["cellText"] as? [String: [String: String]] {
            // {"inner.txt": {"folder": "A/sub"}}: the list's cells as shown, by column id. A size is its number and unit.
            for (name, cells) in v {
                for (column, text) in cells {
                    guard let r = listRow(p, name),
                          let col = r.list.outline.tableColumns.firstIndex(where: { $0.identifier.rawValue == column }),
                          let cell = r.list.outline.view(atColumn: col, row: r.index, makeIfNecessary: true) as? TextCellView else { ok = false; continue }
                    ok = ok && cell.text.stringValue + (cell.unit.isHidden ? "" : " " + cell.unit.stringValue) == text
                }
            }
        }
        if let v = step["whereTip"] as? [String: String] {
            for (name, text) in v {
                guard let r = listRow(p, name),
                      let col = r.list.outline.tableColumns.firstIndex(where: { $0.identifier.rawValue == "folder" }) else { ok = false; continue }
                ok = ok && r.list.outline.view(atColumn: col, row: r.index, makeIfNecessary: true)?.toolTip == text.abbreviatingHome
            }
        }
        if let v = step["sizeText"] as? [String: String] {
            // The option off: 1 label, the old short form.
            for (name, text) in v {
                guard let r = listRow(p, name),
                      let col = r.list.outline.tableColumns.firstIndex(where: { $0.identifier.rawValue == "size" }),
                      let cell = r.list.outline.view(atColumn: col, row: r.index, makeIfNecessary: true) as? TextCellView else { ok = false; continue }
                ok = ok && cell.text.stringValue == text && cell.unit.isHidden
            }
        }
        if let h = step["typeButtonSize"] as? Double {
            p.container.layoutSubtreeIfNeeded()
            ok = ok && Double(p.typeBar.qaButtonSize) == h && p.typeBar.qaButtonsWhole
        }
        if let w = step["typeWords"] as? [String] { ok = ok && p.typeBar.qaWords == w }
        if let t = step["typeHover"] as? String {
            ok = ok && p.typeBar.qaHovered == FileTypeFilter.allCases.firstIndex { $0.rawValue == t }
        }
        if let m = step["motion"] as? Bool { ok = ok && Theme.motion == m }
        if let want = step["rowFill"] as? [String: Double] {
            // The fill's share of the row (-1: no fill shows).
            for (name, f) in want {
                guard let rv = listRow(p, name)?.row else { ok = false; continue }
                rv.layoutSubtreeIfNeeded()
                if f < 0 { ok = ok && rv.qaFillWidth == nil } else {
                    let w = rv.qaFillWidth ?? -100
                    ok = ok && abs(w - (rv.bounds.width - 8) * CGFloat(f)) <= 2
                }
            }
        }
        if let want = step["lifted"] as? [String: Double] {
            // Each row's alpha: 0.5 while lifted, 1 when not or without motion.
            for (name, a) in want {
                guard let rv = listRow(p, name)?.row else { ok = false; continue }
                ok = ok && abs(rv.alphaValue - CGFloat(a)) < 0.05
            }
        }
        if let n = step["springPulses"] as? Int {
            ok = ok && (p.fileView as? ListView)?.outline.qaSpringPulses == n
        }
        return ok
    }

    /// icons.json names without their SVGs (the weights each can draw in) or without an SF Symbol.
    static func missingIcons() -> [String] {
        Icons.symbolTable.compactMap { name, e -> String? in
            var files = ["\(e.icon)-regular", "\(e.icon)-bold"]
            if e.weight == "fill" { files.append("\(e.icon)-fill") }
            if e.duotone == true || e.feature == true { files += ["\(e.icon)-duotone", "\(e.icon)-duofill"] }
            var gone = files.filter { Icons.svg($0) == nil }
            if NSImage(systemSymbolName: e.system ?? name, accessibilityDescription: nil) == nil { gone.append("SF Symbol") }
            return gone.isEmpty ? nil : name + ": " + gone.joined(separator: ", ")
        }.sorted()
    }

    /// The pane's table with headings: the list or the Size Browser.
    private func headings(_ p: PaneController) -> (table: NSTableView, header: NSTableHeaderView)? {
        let table: NSTableView? = (p.fileView as? ListView)?.outline ?? (p.fileView as? SizeView)?.table
        return table.flatMap { t in t.headerView.map { (t, $0) } }
    }
    /// The columns of each pane as the last "columnDrag" left them.
    private var draggedWidths: [Int: [CGFloat]] = [:]

    private func observed(_ step: [String: Any]) -> [String: Any] {
        if step["iconsResolve"] != nil { return ["iconsMissing": Self.missingIcons(), "icons": Icons.symbolTable.count] }
        if step["memoryBelowMB"] != nil {
            let mb = { (b: UInt64) in (Double(b) / 1_048_576).rounded() }
            return ["memory_mb": mb(AppDelegate.memoryHeld()), "footprint_mb": mb(AppDelegate.memoryFootprint()),
                    "malloc_freed_kept_mb": mb(AppDelegate.mallocFreedKept()), "malloc_in_use_mb": mb(AppDelegate.mallocInUse())]
        }
        if step.keys.contains(where: { $0.hasPrefix("compare") }) { return ["compare": CompareQA.observed(wc)] }
        let p = pane(step)
        var widths: [String: Double] = [:]
        if let list = p.fileView as? ListView {
            for c in list.outline.tableColumns { widths[c.identifier.rawValue] = Double(c.width) }
            widths["_room"] = Double(list.scroll.contentSize.width)
            widths["_longest"] = Double(p.folderModel.visible.map { textWidth($0.name, font: Theme.listFont(bold: $0.isFolder)) }.max() ?? 0)
        }
        return ["widths": widths, "path": p.path, "selected": names(p.selectedItems), "visible": p.folderModel.visible.count,
                "query": p.folderModel.query, "view": p.tab.view.rawValue, "activePane": wc.activePaneIndex,
                "dual": wc.dualPane, "paneSplit": wc.paneSplit, "tabs": p.tabs.count, "activeTab": p.activeTab, "hiddenTabs": p.tabStrip.hiddenTabs.count, "count": p.countLabel.stringValue, "status": wc.toast.text,
                "statusBar": wc.statusBar.left.stringValue, "message": p.messageLabel.isHidden ? "" : p.messageLabel.stringValue,
                "favourites": wc.sidebar.favouritesOutline, "info": InfoPanel.shared.shownText,
                "sizeRows": Array(((p.fileView as? SizeView)?.rowNames ?? []).prefix(5)), "sizeStatus": (p.fileView as? SizeView)?.statusText ?? "", "sizeViewsAlive": SizeView.alive,
                "tint": p.container.tint?.base.hex ?? "", "tintSource": p.container.tint?.source ?? "",
                "settingsLocations": SettingsWindowController.qaLocationTitles,
                "pathBar": wc.pathBarVisible, "transfersHeight": Double(wc.transfers.frame.height),
                "undoSteps": OperationCenter.shared.undoStack.undo.count,
                "previewText": wc.qaPreviewText, "previewAligned": wc.qaPreviewAligned,
                "previewContrast": (wc.qaPreviewContrast * 10).rounded() / 10,
                "sidebarSections": wc.sidebar.qaSections,
                "cloudReads": CloudStatusCache.shared.readCount,
                "cloudCalls": (CloudStatusCache.shared.source as? StubCloudSource)?.calls ?? [],
                "cloudBadges": cloudBadgesShown(p),
                "placeholders": Self.placeholders(p), "loading": "\(p.folderModel.loading)", "previewOff": wc.qaPreviewOff,
                "previewPath": wc.qaPreviewPath ?? "", "thumbnailAsks": (p.fileView as? ThumbnailsView)?.qaThumbnailAsks ?? 0,
                "sidebarRows": Dictionary(uniqueKeysWithValues: wc.sidebar.qaSections.map { ($0, wc.sidebar.qaRows($0)) }),
                "drives": p.driveBar.qaNames, "drivesShown": p.driveBar.qaShown, "driveCurrent": p.driveBar.qaCurrentName ?? "",
                "driveBar": !p.driveBar.isHidden, "crumbs": p.crumbs.titles,
                "groups": (p.fileView as? ListView)?.qaGroups ?? [], "groupBy": p.folderModel.groupBy.rawValue,
                "thenSort": p.folderModel.sort.then?.text ?? "none",
                "sortMarks": (p.fileView as? ListView)?.qaSortMarks ?? [:],
                "rows": (p.fileView as? ListView)?.outline.numberOfRows ?? -1,
                "memoryMB": (Double(AppDelegate.memoryFootprint()) / 1_048_576 * 10).rounded() / 10,
                "memoryHeldMB": (Double(AppDelegate.memoryHeld()) / 1_048_576 * 10).rounded() / 10]
    }

    private func check(_ step: [String: Any]) -> Bool {
        let p = pane(step)
        var ok = true
        if let e = step["exists"] as? String { ok = ok && FileManager.default.fileExists(atPath: e.expandingHome) }
        if let e = step["exists"] as? [String] { ok = ok && e.allSatisfy { FileManager.default.fileExists(atPath: $0.expandingHome) } }
        ok = ok && checkPanePolish(step, p)
        ok = ok && checkRows(step, p)
        ok = ok && checkNavigation(step, p)
        ok = ok && checkPathBar(step, p)
        ok = ok && checkCloud(step, p)
        if let t = step["fileText"] as? [String: String] {
            ok = ok && t.allSatisfy { (try? String(contentsOfFile: $0.key.expandingHome, encoding: .utf8)) == $0.value }
        }
        ok = ok && checkGroups(step, p)
        ok = ok && CompareQA.check(step, window: wc)
        if let e = step["missing"] as? String { ok = ok && !FileManager.default.fileExists(atPath: e.expandingHome) }
        if let e = step["missing"] as? [String] { ok = ok && e.allSatisfy { !FileManager.default.fileExists(atPath: $0.expandingHome) } }
        // "fileText": {path: text}: each file holds exactly that text (which copy won a clash).
        if let t = step["fileText"] as? [String: String] {
            ok = ok && t.allSatisfy { (try? String(contentsOfFile: $0.key.expandingHome, encoding: .utf8)) == $0.value }
        }
        if let s = step["selected"] as? [String] { ok = ok && names(p.selectedItems) == s }
        // "filesFocused": the keyboard is with the active pane's files.
        if let v = step["filesFocused"] as? Bool { ok = ok && (wc.window?.firstResponder === wc.activePane.fileView.focusTarget) == v }
        // "emphasis": the pane's list draws its selection as the one with the keys.
        if let v = step["emphasis"] as? Bool { ok = ok && (p.fileView as? ListView)?.outline.activePane == v }
        if let n = step["selectedCount"] as? Int { ok = ok && p.selectedItems.count == n }
        if step["selectedLast"] as? Bool == true { ok = ok && names(p.selectedItems) == [p.folderModel.visible.last?.name ?? "?"] }
        if let v = step["visible"] as? Int { ok = ok && p.folderModel.visible.count == v }
        if let s = step["sidebar"] as? Bool { ok = ok && wc.sidebarVisible == s && wc.sidebarPanel.isHidden == !s }
        // "sidebarShape": open, strip (a narrow window) or hidden, as drawn; "sidebarSaved": the person's choice, in state.json.
        if let v = step["sidebarShape"] as? String {
            ok = ok && wc.sidebarFold.shape.rawValue == v && wc.sidebarPanel.isHidden == (v != "open") && wc.sidebarStrip.isHidden == (v != "strip")
                && wc.isOn("toggleSidebar") == (v == "open")
        }
        if let v = step["sidebarSaved"] as? Bool {
            AppDelegate.shared.saveState()
            ok = ok && AppDelegate.shared.state.sidebarVisible == v
        }
        if let v = step["paneAtLeast"] as? Double { ok = ok && wc.panes.allSatisfy { $0.container.isHidden || $0.container.frame.width >= v } }
        if let z = step["zoom"] as? Int {
            p.container.layoutSubtreeIfNeeded()
            ok = ok && Theme.zoomSteps == z && p.tabStrip.frame.height == Theme.tabHeight
                && p.tabStrip.titleFontSize == Theme.listSize && (p.typeBar.isHidden || p.typeBar.qaButtonsWhole)
                && p.crumbs.fontSize == Theme.listSize
        }
        if let c = step["corners"] as? String, let w = wc.window {
            // settings.json says c. Where the override is in place (a tested macOS), square answers with the 3 px mask
            // and rounded with none. Elsewhere the window has no override at all, whatever the setting.
            ok = ok && Theme.settings.windowCorners == c && cornersAsExpected(w, square: c == "square")
        }
        if let r = step["radius"] as? Double { ok = ok && Theme.radius(.small) == CGFloat(r) && Theme.radius(.large) == CGFloat(r * 2.5) }
        if let s = step["sidebarSelected"] as? String { ok = ok && wc.sidebar.selectedRow?.path == canonicalFolder(s.expandingHome) }
        if let t = step["types"] as? String { ok = ok && p.folderModel.types.rawValue == t && p.typeBar.selected.rawValue == t }
        if let r = step["renaming"] as? Bool { ok = ok && ((p.fileView as? ListView)?.isRenaming ?? false) == r }
        if let e = step["pathEditing"] as? Bool { ok = ok && p.pathField.isEditable == e && p.crumbs.isHidden == e }
        if let v = step["palette"] as? Bool { ok = ok && (wc.palette?.isVisible ?? false) == v }
        if let c = step["crumbs"] as? [String] { ok = ok && p.crumbs.titles == c }
        if let c = step["crumbsEnd"] as? [String] { ok = ok && Array(p.crumbs.titles.suffix(c.count)) == c }
        if let c = step["clipboard"] as? String { ok = ok && Clipboard.board.string(forType: .string) == c.expandingHome }
        if let n = step["rows"] as? Int { ok = ok && ((p.fileView as? ListView)?.outline.numberOfRows ?? -1) == n }
        if let path = step["path"] as? String { ok = ok && p.path == canonicalFolder(path.expandingHome) }
        if let v = step["view"] as? String { ok = ok && p.tab.view.rawValue == v }
        if let r = step["sizeRows"] as? [String] { ok = ok && Array(((p.fileView as? SizeView)?.rowNames ?? []).prefix(r.count)) == r }
        if let r = step["sizeRowsEnd"] as? [String] { ok = ok && Array(((p.fileView as? SizeView)?.rowNames ?? []).suffix(r.count)) == r }
        if let w = step["sizeWalking"] as? Bool { ok = ok && (p.fileView as? SizeView)?.isWalking == w }
        if let n = step["sizeViewsAlive"] as? Int { ok = ok && SizeView.alive == n }
        if let n = step["sizeSkipped"] as? Int { ok = ok && (p.fileView as? SizeView)?.skippedCount == n }
        if let n = step["sizeRefreshesAtLeast"] as? Int { ok = ok && ((p.fileView as? SizeView)?.refreshCount ?? -1) >= n }
        if let t = step["sizeStatusContains"] as? [String] { ok = ok && t.allSatisfy { ((p.fileView as? SizeView)?.statusText ?? "").contains($0) } }
        if let t = step["sizeStatusLacks"] as? String { ok = ok && !((p.fileView as? SizeView)?.statusText ?? "").contains(t) }
        if let a = step["activePane"] as? Int { ok = ok && wc.activePaneIndex == a }
        // Location colours: the pane's colour (hex of the place colour), where it came from, and what shows it.
        if let t = step["tint"] as? String {
            p.container.layoutSubtreeIfNeeded()
            ok = ok && p.container.tint?.base.hex == t.lowercased() && !p.headWash.isHidden && p.crumbs.paneTint == p.container.tint
        }
        if let t = step["tintSource"] as? String { ok = ok && p.container.tint?.source == t }
        if let n = step["tintMatchesSidebar"] as? String {
            ok = ok && p.container.tint != nil && wc.sidebar.qaVolumeColourHex(n) == p.container.tint?.base.hex
        }
        // Settings' colour wells while the window is up: they follow a pick made elsewhere (a disk's right-click menu).
        if let wells = step["wellColours"] as? [String: String] {
            for (key, hex) in wells {
                ok = ok && SettingsWindowController.created && SettingsWindowController.shared.qaWellHex(key) == hex.lowercased()
            }
        }
        // The disk's colour: its icon in the path and in the drive bar are 1 shade ("diskInk"), and the line over the pane
        // is that shade too, unless a coloured folder has its own ("thread").
        if step["diskInk"] != nil || step["thread"] != nil {
            p.container.layoutSubtreeIfNeeded()
            let dark = p.container.effectiveAppearance.isDark
            var line: String?
            p.container.effectiveAppearance.performAsCurrentDrawingAppearance { line = p.accentBar.color.rgb?.hex }
            let ink = p.crumbs.qaDiskInk
            ok = ok && ink != nil && ink == p.driveBar.qaCurrentInk
            if let hex = step["diskInk"] as? String { ok = ok && ink == RGB(hex: hex).map { PaneTint.shade($0, dark: dark).hex } }
            if let same = step["thread"] as? Bool { ok = ok && (line == ink) == same }
        }
        if step["noTint"] as? Bool == true { ok = ok && p.container.tint == nil && p.headWash.isHidden && p.crumbs.qaDiskInk == nil }
        if let c = step["fillContrast"] as? Double, let fill = p.container.tint?.fill.rgb {
            ok = ok && fill.contrast(with: .white) >= c
        }
        if let v = step["sidebarVolumeColour"] as? [String: String] {
            for (name, hex) in v { ok = ok && wc.sidebar.qaVolumeColourHex(name) == hex.lowercased() }
        }
        if let rows = step["settingsLocations"] as? [String] {
            ok = ok && rows.allSatisfy { SettingsWindowController.qaLocationTitles.contains($0) }
        }
        if let d = step["dual"] as? Bool { ok = ok && wc.dualPane == d }
        if let r = step["paneSplit"] as? NSNumber {
            // The ratio, and the left pane's width from it: both panes and the divider fill the room.
            let left = CGFloat(PaneSplit.leftWidth(total: Double(wc.panesW), ratio: wc.paneSplit))
            let f0 = wc.panes[0].container.frame, f1 = wc.panes[1].container.frame
            ok = ok && abs(wc.paneSplit - r.doubleValue) < 0.005 && f0.width == left && f1.minX == f0.maxX + 1
                && abs(f1.maxX - (wc.panesX + wc.panesW)) < 0.5 && f0.width >= min(CGFloat(PaneSplit.minPaneWidth), wc.panesW / 2)
        }
        if let w = step["paneLeft"] as? NSNumber { ok = ok && wc.dualPane && wc.panes[0].container.frame.width == CGFloat(w.doubleValue) }
        if let t = step["tabs"] as? Int { ok = ok && p.tabs.count == t }
        if let o = step["overflow"] as? Bool { p.container.layoutSubtreeIfNeeded(); ok = ok && p.tabStrip.overflowShown == o && p.tabStrip.hiddenTabs.isEmpty == !o }
        if let v = step["activeTabInView"] as? Bool { ok = ok && p.tabStrip.activeTabInView == v }
        if let h = step["tabBarHidden"] as? Bool { ok = ok && p.tabStrip.isHidden == h }
        if let a = step["activeTab"] as? Int { ok = ok && p.activeTab == a }
        if let q = step["query"] as? String { ok = ok && p.folderModel.query == q }
        if let c = step["contains"] as? [String: String] {
            for (file, text) in c {
                let s = (try? String(contentsOfFile: file.expandingHome, encoding: .utf8)) ?? ""
                ok = ok && s.contains(text)
            }
        }
        if step["nameFits"] as? Bool == true, let list = p.fileView as? ListView {
            // The name column is at least as wide as the longest visible name (decision 9).
            // Up to the space the other columns leave: either the longest name fits, or the name column
            // takes all the room and the last column got no slack.
            let cols = list.outline.tableColumns
            let name = cols.first { $0.identifier.rawValue == "name" }?.width ?? 0
            // The table adds the spacing after every column, the last one too.
            let gaps = CGFloat(cols.count) * list.outline.intercellSpacing.width
            let total = cols.reduce(CGFloat(0)) { $0 + $1.width } + gaps
            let room = list.scroll.contentSize.width
            let longest = p.folderModel.visible.map { textWidth($0.name, font: Theme.listFont(bold: $0.isFolder)) }.max() ?? 0
            let fits = name >= longest + 20
            let tight = abs(total - room) <= 2 && (cols.last?.width ?? 0) < 260
            ok = ok && (fits || tight)
        }
        if let s = step["messageStarts"] as? String { ok = ok && !p.messageLabel.isHidden && p.messageLabel.stringValue.hasPrefix(s) }
        if step["messageFits"] as? Bool == true { ok = ok && p.qaMessageFits }
        if step["pathNameWhole"] as? Bool == true { ok = ok && p.crumbs.qaCurrentWhole }
        if let s = step["statusContains"] as? String { ok = ok && wc.toast.text.contains(s) }
        if let s = step["statusLacks"] as? String { ok = ok && !wc.toast.text.contains(s) }
        if let s = step["statusBar"] as? String { ok = ok && wc.statusBar.left.stringValue.contains(s) }
        if let s = step["countLacks"] as? String { ok = ok && !p.countLabel.stringValue.contains(s) }
        if let s = step["messageContains"] as? String { ok = ok && !p.messageLabel.isHidden && p.messageLabel.stringValue.contains(s) }
        if let s = step["infoContains"] as? [String] { ok = ok && s.allSatisfy { InfoPanel.shared.shownText.contains($0) } }
        if let s = step["infoLacks"] as? [String] { ok = ok && !s.contains { InfoPanel.shared.shownText.contains($0) } }
        if let m = step["infoMode"] as? String { ok = ok && InfoPanel.shared.qaMode.map { String($0, radix: 8) } == m }
        if let pair = step["modeOnDisk"] as? [String], pair.count == 2 {
            // [path, octal]: the mode of the file itself, read back from the disk.
            ok = ok && FileOps.mode(pair[0].expandingHome).map { String($0.bits, radix: 8) } == pair[1]
        }
        if step["openWithMenu"] as? Bool == true {
            // The context menu's Open With submenu: the default app first, each app once and with its icon, then Other….
            let menu = wc.contextMenu(for: p.selectedItems, in: p)
            if let sub = menu.items.first(where: { $0.title == "Open With" })?.submenu as? OpenWithMenu, let first = p.selectedItems.first {
                sub.menuNeedsUpdate(sub)
                let apps = sub.items.compactMap { $0.representedObject as? URL }
                let ids = apps.map { Bundle(url: $0)?.bundleIdentifier ?? $0.path }
                ok = ok && !apps.isEmpty && apps.first == NSWorkspace.shared.urlForApplication(toOpen: first.url)
                    && sub.items.first?.title.hasSuffix("(default)") == true && Set(ids).count == ids.count
                    && sub.items.filter { $0.representedObject is URL }.allSatisfy { $0.image != nil } && sub.items.last?.title == "Other…"
            } else {
                ok = false
            }
        }
        if let want = step["menuContains"] as? [String] {
            let titles = menuTitles(wc.contextMenu(for: pane(step).selectedItems, in: pane(step)))
            ok = ok && want.allSatisfy({ titles.contains($0) })
        }
        if let avoid = step["menuExcludes"] as? [String] {
            let titles = menuTitles(wc.contextMenu(for: pane(step).selectedItems, in: pane(step)))
            ok = ok && !avoid.contains(where: { titles.contains($0) })
        }
        if let want = step["searchHas"] as? [String] { ok = ok && want.allSatisfy { w in p.folderModel.visible.contains { $0.name == w } } }
        if let avoid = step["searchLacks"] as? [String] { ok = ok && !avoid.contains { w in p.folderModel.visible.contains { $0.name == w } } }
        if let want = step["settingsAre"] as? [String: Any] {
            let st = Theme.settings
            for (k, v) in want {
                switch k {
                case "searchScope": ok = ok && st.searchScope == v as? String
                case "searchEngine": ok = ok && st.searchEngine == v as? String
                case "searchLimit": ok = ok && st.searchLimit == (v as? NSNumber)?.intValue
                case "selectPatternMode": ok = ok && st.selectPatternMode == v as? String
                case "groupBy": ok = ok && st.groupBy == v as? String
                case "compareDifferencesOnly": ok = ok && st.compareDifferencesOnly == v as? Bool
                case "sortBy": ok = ok && st.sortBy == v as? String
                case "menuIcons": ok = ok && st.menuIcons == v as? Bool
                default: ok = false
                }
            }
        }
        if let b = step["isSearch"] as? Bool { ok = ok && p.folderModel.isSearch == b }
        if let e = step["searchEngine"] as? String { ok = ok && p.folderModel.diskSearch?.engine.rawValue == e }
        if let t = step["searchText"] as? String { ok = ok && p.folderModel.search?.text == t }
        if let e = step["searchEditing"] as? Bool { ok = ok && p.editingSearch == e && p.pathField.isEditable == e }
        if let v = step["searchSwitchShown"] as? Bool {
            // Shown: beside the box, inside the pane, not over the field.
            let f = p.searchSwitch.frame
            ok = ok && p.searchSwitch.isHidden == !v
                && (!v || (f.width > 60 && f.maxX <= p.container.bounds.width && f.minX >= p.pathField.frame.maxX))
        }
        if let v = step["searchSwitchSegment"] as? Int { ok = ok && p.searchSwitch.selectedSegment == v }
        if let f = step["fieldContains"] as? String { ok = ok && !p.pathField.isHidden && p.pathField.stringValue.contains(f) }
        if let c = step["listColumns"] as? [String], let list = p.fileView as? ListView {
            ok = ok && list.outline.tableColumns.map(\.identifier.rawValue) == c
        }
        if let s = step["countContains"] as? [String] { ok = ok && s.allSatisfy { p.countLabel.stringValue.contains($0) } }
        if let s = step["stack"] as? Int { ok = ok && AppDelegate.shared.state.dropStack.count == s }
        if let v = step["pathBar"] as? Bool {
            ok = ok && wc.pathBarVisible == v && p.crumbs.isHidden == !v && p.countLabel.isHidden == !v
        }
        if let v = step["transfersShown"] as? Bool { ok = ok && (wc.transfers.targetHeight > 30) == v && (wc.transfers.isSliding || (!wc.transfers.isHidden && wc.transfers.frame.height > 30) == v) }
        if let t = step["transfersEmptyText"] as? String { ok = ok && wc.transfers.qaEmptyText == t }
        if let n = step["transferRows"] as? Int { ok = ok && wc.transfers.rows.count == n && (n == 0 || wc.transfers.targetHeight > 50) }
        if step["ejectButtons"] as? Bool == true {
            // Every volume under /Volumes has an eject button, the startup disk has none.
            let outline = wc.sidebar.outline
            var volumes = 0
            for r in 0..<outline.numberOfRows {
                guard let row = outline.item(atRow: r) as? SidebarController.Row, row.kind == .volume else { continue }
                volumes += 1
                let cell = outline.view(atColumn: 0, row: r, makeIfNecessary: true)
                // The button must sit inside the visible sidebar, not past its right edge.
                outline.layoutSubtreeIfNeeded()
                let has = cell?.subviews.contains { b in
                    guard b.accessibilityIdentifier() == "eject:" + row.path else { return false }
                    let r = b.convert(b.bounds, to: outline)
                    return r.minX > 0 && r.maxX <= outline.visibleRect.maxX + 1 && r.width > 10
                } ?? false
                ok = ok && has == row.path.hasPrefix("/Volumes/")
            }
            ok = ok && volumes > 0
        }
        if step["plainFavourites"] as? Bool == true {
            // Every favourite has the plain folder (or the house), whatever icon its folder has of its own.
            let outline = wc.sidebar.outline
            let plain = ["folder", "house"].compactMap { Icons.symbol($0) }
            var seen = 0
            for r in 0..<outline.numberOfRows {
                guard let row = outline.item(atRow: r) as? SidebarController.Row, row.kind == .favourite || row.kind == .branch,
                      let cell = outline.view(atColumn: 0, row: r, makeIfNecessary: true) as? SidebarCell else { continue }
                seen += 1
                ok = ok && plain.contains { $0 === cell.icon.image }
            }
            ok = ok && seen > 0
        }
        if let f = step["volumeLogo"] as? String {
            // volumeIcons gives a volume (Philips) its logo; another volume keeps its symbol.
            let style = Icons.volumeStyle(path: "/Volumes/" + f, name: f, isLocal: true, isInternal: false, color: Theme.muted)
            let plain = Icons.volumeStyle(path: "/Volumes/QA", name: "QA", isLocal: true, isInternal: false, color: Theme.muted)
            ok = ok && style.logo != nil && plain.logo == nil
            if let row = wc.sidebar.volumeRows.first(where: { $0.name == f }) { ok = ok && row.volumeStyle?.logo != nil }
        }
        if let f = step["sidebarFocus"] as? String {
            // "": the keyboard is back in a pane. A path: the sidebar has the keyboard with that row selected.
            let inSidebar = wc.window?.firstResponder is SidebarOutline
            ok = ok && (f.isEmpty ? !inSidebar : inSidebar && wc.sidebar.selectedRow?.path == canonicalFolder(f.expandingHome))
        }
        if let f = step["favouritesContain"] as? String { ok = ok && wc.sidebar.favouritesOutline.contains(f) }
        if let f = step["favouritesLack"] as? String { ok = ok && !wc.sidebar.favouritesOutline.contains(f) }
        if step["titleBar"] as? Bool == true {
            // The top bar: the chevrons, the folder's name and its path, in the window's toolbar; the panes and the
            // sidebar start below it.
            let t = wc.topBar.title
            let top = wc.titleBarHeight
            let path = wc.activePane.folderModel.displayPath
            ok = ok && wc.window?.toolbar === wc.topBar.toolbar && wc.topBar.toolbar.isVisible && top >= 44
                && t.window != nil && t.logo.image != nil && t.path.stringValue == path
                && t.name.stringValue == (wc.activePane.path == "/" ? "Macintosh HD" : (path as NSString).lastPathComponent)
            ok = ok && wc.panes.allSatisfy { $0.container.isHidden || $0.container.frame.minY >= top }
                && wc.sidebarPanel.frame.minY >= top
            ok = ok && wc.window?.titleVisibility == .hidden
        }
        if step["volumeIcons"] as? Bool == true {
            // Every volume has a symbol and a colour; 2 mounted volumes never share a colour.
            let rows = wc.sidebar.volumeRows.filter { $0.path.hasPrefix("/Volumes/") }
            let styles = rows.compactMap(\.volumeStyle)
            ok = ok && styles.count == rows.count && styles.allSatisfy { Icons.symbol($0.symbol) != nil }
            if rows.count <= Icons.volumePalette.count { ok = ok && Set(styles.map { $0.color.description }).count == rows.count }
        }
        if let f = step["sidebarFont"] as? Double {
            // Every row of the sidebar is sized from sidebarFontSize.
            let outline = wc.sidebar.outline
            ok = ok && Theme.settings.sidebarFontSize == f && outline.numberOfRows > 0
            for r in 0..<outline.numberOfRows where outline.item(atRow: r) is SidebarController.Row {
                let cell = outline.view(atColumn: 0, row: r, makeIfNecessary: true) as? SidebarCell
                ok = ok && outline.rect(ofRow: r).height == SidebarMetrics.rowHeight && cell?.name.font?.pointSize == CGFloat(f)
            }
        }
        if let f = step["filterShows"] as? String {
            // The typed filter is on screen, at the top of the list, in full.
            let bar = p.filterBar, list = p.contentHost
            ok = ok && (f.isEmpty ? bar.isHidden : (!bar.isHidden && p.filterLabel.stringValue == f
                && bar.frame.maxY <= list.frame.minY + 0.5 && bar.frame.height >= 30))
        }
        if let t = step["theme"] as? String {
            // The stored theme, the app's appearance and the pane's layer colour all agree.
            let app = AppDelegate.shared!
            ok = ok && app.state.theme == t
            if t != "system" { ok = ok && app.isDark == (t == "dark") }
            var expected: CGColor?
            p.container.effectiveAppearance.performAsCurrentDrawingAppearance { expected = Theme.bg.cgColor }
            ok = ok && p.container.layer?.backgroundColor == expected
            if t != "system", p.isActivePane {
                // The bar over the active pane: the system accent colour, in light and in dark.
                var bar: NSColor?, accent: NSColor?
                p.container.effectiveAppearance.performAsCurrentDrawingAppearance {
                    bar = p.accentBar.color.usingColorSpace(.sRGB)
                    accent = Theme.activeBar.usingColorSpace(.sRGB)
                }
                ok = ok && bar != nil && bar == accent
                // The window (and the top bar in it) follows the theme.
                let dark = wc.window?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ok = ok && dark == (t == "dark")
            }
        }
        if let want = step["barEnabled"] as? [String: Bool] {
            for (id, v) in want {
                if wc.topBar.qaEnabled(id) != v { ok = false }
            }
        }
        if let want = step["barOn"] as? [String: Bool] {
            for (id, v) in want { ok = ok && (id == "toggleFilter" ? p.filterOn : wc.topBar.qaOn(id)) == v }
        }
        if let want = step["barTitle"] as? [String: String] {
            for (id, v) in want { ok = ok && wc.topBar.qaWord(id) == v }
        }
        if let k = step["sort"] as? String { ok = ok && p.folderModel.sortKey.rawValue == k }
        // Roadmap item 39: where the folder's sort comes from (own, rule, default) and what state.json keeps.
        if let src = step["sortSource"] as? String { ok = ok && p.sortSource.rawValue == src }
        if let saved = step["savedSort"] as? String {
            let f = AppDelegate.shared.folderView(for: p.path)
            ok = ok && (saved == "none" ? f?.sort == nil : f?.sort.map { FileSortOrder($0, ascending: f?.ascending ?? true, then: f?.then.flatMap(FileSortOrder.Then.init(parsing:))).text } == saved)
        }
        if let ts = step["thenSort"] as? String { ok = ok && (p.folderModel.sort.then?.text ?? "none") == ts }
        if let want = step["sortMarks"] as? [String: String] { ok = ok && ((p.fileView as? ListView)?.qaSortMarks ?? [:]) == want }
        if let want = step["sortSpoken"] as? [String: String] { ok = ok && ((p.fileView as? ListView)?.qaSortSpoken ?? [:]) == want }
        // The list's rows as shown, from the top: inside groups and folders opened in place too.
        if let want = step["rowNames"] as? [String] { ok = ok && (p.fileView as? ListView)?.qaRowNames == want }
        // The visible names in order, from the top (a prefix).
        if let want = step["visibleNames"] as? [String] {
            ok = ok && Array(p.folderModel.visible.prefix(want.count).map(\.name)) == want
        }
        // Columns view: each column's first names, in order (a prefix of the column's items).
        if let want = step["columnNames"] as? [[String]] {
            let cols = (p.fileView as? ColumnsView)?.qaColumns ?? []
            ok = ok && cols.count >= want.count && zip(want, cols).allSatisfy { w, c in
                Array(((c["names"] as? [String]) ?? []).prefix(w.count)) == w
            }
        }
        // Columns view: the selected names of each column.
        if let want = step["columnsSelected"] as? [[String]] { ok = ok && (p.fileView as? ColumnsView)?.qaSelected == want }
        // The interface font's PostScript names, regular and bold.
        if let want = step["uiFonts"] as? [String] {
            ok = ok && [Theme.ui(points: 13).fontName, Theme.ui(points: 13, weight: .bold).fontName] == want
        }
        // The same of the drive bar and of the message on screen.
        if let want = step["barFonts"] as? [String] { ok = ok && p.driveBar.qaFonts == want }
        if let want = step["toastFont"] as? String { ok = ok && !wc.toast.isHidden && wc.toast.title.font?.fontName == want }
        if let want = step["paletteIcons"] as? [String: String] { ok = ok && want.allSatisfy { PaletteController.qaSymbol($0) == $1 } }
        if let on = step["windowSheet"] as? Bool { ok = ok && (wc.window?.attachedSheet != nil) == on }
        if let a = step["ascending"] as? Bool { ok = ok && p.folderModel.ascending == a }
        if let first = step["firstVisible"] as? String { ok = ok && p.folderModel.visible.first?.name == first }
        if let t = step["toastAction"] as? String { ok = ok && wc.toast.qaActionTitle == t }
        if let m = step["toastContrast"] as? Double { ok = ok && wc.toast.qaContrast >= m }
        if let m = step["previewContrast"] as? Double { ok = ok && wc.qaPreviewContrast >= m }
        // Slow folders and network drives (items 21, 22).
        if let v = step["hasPlaceholders"] as? Bool { ok = ok && (Self.placeholders(p) > 0) == v }
        if let v = step["loading"] as? String { ok = ok && "\(p.folderModel.loading)" == v }
        if let v = step["previewOff"] as? Bool { ok = ok && wc.qaPreviewOff == v }
        if let v = step["previewShows"] as? String { ok = ok && ((wc.qaPreviewPath ?? "") as NSString).lastPathComponent == v }
        if let v = step["asksThumbnails"] as? Bool { ok = ok && (((p.fileView as? ThumbnailsView)?.qaThumbnailAsks ?? 0) > 0) == v }
        if let t = step["messageAction"] as? String { ok = ok && p.qaMessageAction == t }
        if let t = step["messageActions"] as? [String] { ok = ok && p.qaMessageActions == t }
        if let on = step["messageIcon"] as? Bool { ok = ok && p.qaMessageIcon == on }
        if let inside = step["messageButtonsInside"] as? Bool { ok = ok && p.qaMessageButtonsInside == inside }
        if let on = step["dividerGrip"] as? Bool { ok = ok && (wc.qaDividerGrip != nil) == on }
        if step["dividerGripPlaced"] as? Bool == true { ok = ok && wc.qaDividerGripPlaced }
        if let hot = step["dividerGripHot"] as? Bool { ok = ok && wc.qaDividerGripHot == hot }
        if let c = step["cutChip"] as? String {
            ok = ok && (c.isEmpty ? wc.statusBar.cutLabel.isHidden : (!wc.statusBar.cutLabel.isHidden && wc.statusBar.cutLabel.stringValue.contains(c)))
        }
        if let names = step["faded"] as? [String], let list = p.fileView as? ListView {
            // Cut items are drawn at 45% until the paste: the row's cell, not just the state.
            for n in names {
                let r = (0..<list.outline.numberOfRows).first { (list.outline.item(atRow: $0) as? ListNode)?.item.name == n } ?? -1
                let cell = r >= 0 ? list.outline.view(atColumn: 0, row: r, makeIfNecessary: true) : nil
                ok = ok && (cell?.alphaValue ?? 1) < 0.9
            }
        }
        if let names = step["notFaded"] as? [String], let list = p.fileView as? ListView {
            for n in names {
                let r = (0..<list.outline.numberOfRows).first { (list.outline.item(atRow: $0) as? ListNode)?.item.name == n } ?? -1
                let cell = r >= 0 ? list.outline.view(atColumn: 0, row: r, makeIfNecessary: true) : nil
                ok = ok && (cell?.alphaValue ?? 0) > 0.99
            }
        }
        if let v = step["preview"] as? Bool { ok = ok && wc.previewVisible == v }
        if let v = step["toolbarLabels"] as? Bool {
            // settings.json and every capsule in the bar: words beside the icons, or none.
            ok = ok && Theme.settings.toolbarLabels == v && !wc.topBar.segments.isEmpty
                && wc.topBar.segments.values.allSatisfy { seg in
                    seg.showsLabels == v && (0..<seg.segmentCount).allSatisfy { i in
                        let id = seg.group.items[i].id
                        return v ? !seg.label(forSegment: i).isEmpty : seg.label(forSegment: i).isEmpty || seg.highlightedItems.contains(id)
                    }
                }
        }
        if let want = step["topBarOrder"] as? [String] { ok = ok && wc.topBar.qaLayout.items == want }
        if let f = step["filterField"] as? String { ok = ok && wc.topBar.searchItem?.searchField.stringValue == f }
        if let want = step["barTips"] as? [String: String] {
            // A button's tooltip contains the words (where Paste and Copy to Other go).
            for (id, v) in want {
                guard let hit = wc.topBar.qaSegments(id) else { ok = false; continue }
                ok = ok && hit.0.toolTip(forSegment: hit.1).contains(v)
            }
        }
        if let v = step["toolbar"] as? Bool { ok = ok && wc.toolbarVisible == v && wc.window?.toolbar?.isVisible == v }
        if let n = step["sidebarWidth"] as? NSNumber { ok = ok && wc.sidebarWidth == CGFloat(n.doubleValue) }
        if let c = step["columns"] as? [String] { ok = ok && Theme.settings.columns == c }
        if let f = step["favourites"] as? [String] { ok = ok && Theme.settings.favourites.map(\.name) == f }
        if let j = step["jumps"] as? [String: String] { ok = ok && Theme.settings.jumps == j }
        if let n = step["recent"] as? Int { ok = ok && AppDelegate.shared.state.recent.count == n }
        if let v = step["previewTechnical"] as? Bool { ok = ok && wc.qaPreviewTechnical == v }
        if let v = step["previewAligned"] as? Bool { ok = ok && wc.qaPreviewAligned == v }
        if let lacks = step["previewLacks"] as? [String] { ok = ok && lacks.allSatisfy { !wc.qaPreviewText.contains($0) } }
        if let want = step["previewContains"] as? [String] { ok = ok && want.allSatisfy { wc.qaPreviewText.contains($0) } }
        if let v = step["editing"] as? Bool { ok = ok && ((wc.window?.firstResponder as? NSTextView)?.isFieldEditor == true) == v }
        if let want = step["tabOrder"] as? [String] { ok = ok && p.tabs.map { ($0.path as NSString).lastPathComponent } == want }
        if let want = step["stackNames"] as? [String] { ok = ok && wc.sidebar.stackPaths.map { ($0 as NSString).lastPathComponent } == want }
        if let n = step["backCount"] as? Int { ok = ok && p.tab.back.count == n }
        if let n = step["forwardCount"] as? Int { ok = ok && p.tab.forward.count == n }
        // The memory Filee holds, not freed memory malloc keeps (AppDelegate.memoryHeld): QA's own screenshots left
        // 40-80 MB of it and failed the menus suite at 162-165 MB with 44 MB live (21st December 2026).
        if let m = step["memoryBelowMB"] as? Double { ok = ok && Double(AppDelegate.memoryHeld()) / 1_048_576 < m }
        if step["iconsResolve"] as? Bool == true {
            // Every name in icons.json has its SVGs in the app and an SF Symbol for the SF Symbols set; the title bar
            // shows the chevrons. The report lists what's missing ("iconsMissing").
            ok = ok && Icons.symbolTable.count >= 60 && Self.missingIcons().isEmpty && Icons.titleBarSymbol != nil
                && wc.topBar.title.logo.image === Icons.titleBarSymbol
        }
        if let set = step["iconSet"] as? String { ok = ok && Theme.settings.iconSet == set && Icons.usesPhosphor == (set == "phosphor") }
        if let on = step["featureDuotone"] as? Bool {
            // A feature icon is drawn in 2 colours (not a template) only while duotone is on with Phosphor.
            ok = ok && Icons.feature("arrow.right.doc.on.clipboard")?.isTemplate == !on && Icons.feature("filee.sizeBrowser")?.isTemplate == !on
        }
        if let want = step["iconWeights"] as? [String: String] {
            // Point size -> the weight drawn at it ({"16": "bold", "24": "regular"}).
            ok = ok && want.allSatisfy { k, w in Double(k).map { Icons.weight(for: CGFloat($0)) == w } ?? false }
        }
        // Per-folder access (SPEC 3.6): why the pane's folder isn't listed, the folders
        // kept in state.json, the link Open Privacy Settings opened.
        if let r = step["refusal"] as? String { ok = ok && (p.folderModel.refusal?.rawValue ?? "") == r }
        if let want = step["grants"] as? [String] {
            ok = ok && FolderGrants.shared.paths == want.map { canonicalFolder($0.expandingHome) }
                && Set(AppDelegate.shared.state.folderGrants.keys) == Set(FolderGrants.shared.paths)
        }
        if let u = step["privacyURL"] as? String { ok = ok && FolderGrants.qaOpenedURL == u }
        if let want = step["settingsAccessRows"] as? [String] {
            ok = ok && SettingsWindowController.shared.qaAccessRows == want.map { canonicalFolder($0.expandingHome) }
        }
        ok = ok && checkWorkspaces(step, p)
        ok = ok && checkArrivals(step, p)
        return ok
    }

    /// Workspaces (SPEC 3.7): the list, the current 1, a pane's tabs (folders and views), Settings' rows.
    private func checkWorkspaces(_ step: [String: Any], _ p: PaneController) -> Bool {
        var ok = true
        let app = AppDelegate.shared!
        if let want = step["workspaces"] as? [String] { ok = ok && app.state.workspaces.map(\.name) == want }
        if let want = step["currentWorkspace"] as? String { ok = ok && (app.state.currentWorkspace ?? "") == want }
        if let want = step["tabPaths"] as? [String] { ok = ok && p.tabs.map(\.path) == want.map { canonicalFolder($0.expandingHome) } }
        if let want = step["tabViews"] as? [String] { ok = ok && p.tabs.map(\.view.rawValue) == want }
        if let want = step["settingsWorkspaceRows"] as? [String] { ok = ok && SettingsWindowController.shared.qaWorkspaceRows == want }
        if let want = step["savedTabs"] as? [String: [String]] {
            // A workspace's saved tabs, left pane first: "name": ["path|view|sort", …].
            for (name, tabs) in want {
                guard let i = WorkspaceList.index(of: name, in: app.state.workspaces) else { ok = false; continue }
                let got = app.state.workspaces[i].panes.flatMap(\.tabs).map { "\($0.path.expandingHome)|\($0.view?.rawValue ?? "")|\($0.sort?.rawValue ?? "")" }
                ok = ok && got == tabs.map { t in
                    let parts = t.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                    return ([parts[0].expandingHome] + parts.dropFirst()).joined(separator: "|")
                }
            }
        }
        return ok
    }

    private func checkArrivals(_ step: [String: Any], _ p: PaneController) -> Bool {
        var ok = true
        var active: [(name: String, still: Bool)] = []
        var ringInside: [String] = []
        var undoRow = ""
        var undoClear = false
        var labels: [String: String] = [:]
        func collectRows(_ table: NSTableView, _ nameAt: (Int) -> String?) {
            table.enumerateAvailableRowViews { rv, row in
                guard let r = rv as? FileRowView, let name = nameAt(row) else { return }
                if r.glow.qaActive { active.append((name, r.glow.qaStill)) }
                if r.glow.qaRingInside(r.bounds.insetBy(dx: Theme.Space.xs, dy: 1)) { ringInside.append(name) }
                if let cell = r.subviews.first(where: { $0 is NameCellView }) as? NameCellView,
                   let b = cell.undoButton, !b.isHidden {
                    undoRow = name
                    undoClear = r.glow.qaRingClear(of: b.convert(b.bounds, to: r))
                }
                if let w = r.accessibilityLabel() { labels[name] = w }
            }
        }
        if let list = p.fileView as? ListView {
            collectRows(list.outline) { (list.outline.item(atRow: $0) as? ListNode)?.item.name }
        } else if let cols = p.fileView as? ColumnsView {
            for (t, c) in zip(cols.qaTables, cols.qaColumns) {
                collectRows(t) { (c["names"] as? [String])?[$0] }
            }
        } else if let sizes = p.fileView as? SizeView {
            collectRows(sizes.table) { sizes.rowNames[$0] }
        } else if let thumbs = p.fileView as? ThumbnailsView {
            for case let item as ThumbItem in thumbs.grid.visibleItems() {
                let name = (item.path as NSString).lastPathComponent
                if item.glow.qaActive { active.append((name, item.glow.qaStill)) }
                if item.glow.qaRingInside(item.view.bounds) { ringInside.append(name) }
                if let w = item.view.accessibilityLabel() { labels[name] = w }
            }
        }
        if let want = step["glowing"] as? [String] {
            ok = ok && Set(active.map(\.name)) == Set(want)
        }
        if let want = step["glowingToo"] as? [String] {
            ok = ok && Set(want).isSubset(of: active.map(\.name))
        }
        if let want = step["glowRingInside"] as? [String] {
            ok = ok && Set(ringInside) == Set(want)
        }
        if let want = step["undoClearOfRing"] as? Bool {
            ok = ok && undoClear == want
        }
        if let want = step["glowStill"] as? Bool {
            ok = ok && !active.isEmpty && active.allSatisfy { $0.still == want }
        }
        if let want = step["glowStarts"] as? [String: Int] {
            for (name, count) in want {
                ok = ok && (ArrivalGlow.qaGlowStarts[name] ?? 0) == count
            }
        }
        if let most = step["glowStartsAtMost"] as? Int {
            let total = ArrivalGlow.qaGlowStarts.values.reduce(0, +)
            ok = ok && total > 0 && total <= most
        }
        if let want = step["undoOnRow"] as? String {
            ok = ok && undoRow == want
        }
        if let want = step["rowVoiceOver"] as? [String: String] {
            for (name, sub) in want {
                ok = ok && (labels[name]?.contains(sub) == true)
            }
        }
        return ok
    }

    /// The mean colour of `spot` (from the window's top left, in points) in a picture of a window of that size.
    private static func colour(_ png: URL, _ spot: NSRect, of size: NSSize) -> [Double]? {
        guard let data = try? Data(contentsOf: png), let rep = NSBitmapImageRep(data: data) else { return nil }
        let k = CGFloat(rep.pixelsWide) / size.width
        var sum = [0.0, 0, 0], n = 0.0
        for x in stride(from: spot.minX, to: spot.maxX, by: 4) {
            for y in stride(from: spot.minY, to: spot.maxY, by: 4) {
                guard let c = rep.colorAt(x: Int(x * k), y: Int(y * k)) else { return nil }
                sum[0] += Double(c.redComponent); sum[1] += Double(c.greenComponent); sum[2] += Double(c.blueComponent)
                n += 1
            }
        }
        return sum.map { ($0 / n * 2550).rounded() / 10 }
    }

    private var themeStuck: String?
    private var themeLoading = false

    /// What a picture step reports of both themes, with the view that never took one ("stuck"), and whether Quick Look
    /// was still loading in a picture ("loading").
    private func themes(_ light: Bool, _ dark: Bool) -> [String: Any] {
        defer { themeStuck = nil; themeLoading = false }
        var r: [String: Any] = ["themes": [light, dark]]
        if let themeStuck { r["stuck"] = themeStuck }
        if themeLoading { r["loading"] = true }
        return r
    }

    /// Switches the theme quietly, then waits until `view` and what is in it really have it (at least 0.35 s, at most 3 s):
    /// the title bar can take it later than the content, and its light picture was drawn dark. False: it never did.
    /// Quick Look's own loading view keeps the look it was made with (VibrantLight), so it can't count: the picture waits
    /// up to 6 s for the preview instead, which GitHub's Macs can take more than 3 s to load.
    private func themed(_ theme: String, _ view: NSView?, then: @escaping (Bool) -> Void) {
        AppDelegate.shared.setTheme(theme, announce: false)
        let start = Date()
        var loading = false
        /// The first view without the theme.
        func stuck(_ v: NSView) -> NSView? {
            if v.isHidden { return nil }
            if "\(type(of: v))" == "QLLoadingView" { loading = true; return nil }
            if v.effectiveAppearance.isDark != (theme == "dark") { return v }
            for s in v.subviews { if let found = stuck(s) { return found } }
            return nil
        }
        func look() {
            loading = false
            let waited = Date().timeIntervalSince(start), late = view.flatMap(stuck), ok = late == nil
            guard ok && waited >= 0.35 && (!loading || waited > 6) || !ok && waited > 3 else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: look)
                return
            }
            if loading { themeLoading = true }
            if let late {
                // With the views it lies in, from the inside out.
                themeStuck = "\(theme): " + sequence(first: late, next: \.superview).map {
                    "\(type(of: $0))" + ($0.appearance.map { " (its own: \($0.name.rawValue))" } ?? "")
                }.joined(separator: " < ")
            }
            view?.displayIfNeeded()
            then(ok)
        }
        look()
    }

    // MARK: Keys

    private func sendKey(_ spec: String) {
        guard let window = wc.window, let ev = keyEvent(spec, window: window) else { return }
        if Keymap.shared.handle(ev) { return }
        window.sendEvent(ev)
    }

    private func keyEvent(_ spec: String, window: NSWindow) -> NSEvent? {
        guard let chord = KeyChord(spec) ?? (spec.count == 1 ? KeyChord(key: spec.lowercased(), shift: spec != spec.lowercased()) : nil) else { return nil }
        let codes: [String: UInt16] = [
            "enter": 36, "tab": 48, "space": 49, "backspace": 51, "escape": 53, "left": 123, "right": 124, "down": 125, "up": 126,
            "f1": 122, "f5": 96, "f6": 97, "home": 115, "end": 119,
        ]
        var flags: NSEvent.ModifierFlags = []
        if chord.cmd { flags.insert(.command) }
        if chord.shift { flags.insert(.shift) }
        if chord.alt { flags.insert(.option) }
        if chord.ctrl { flags.insert(.control) }
        var chars = chord.key
        if let code = codes[chord.key] {
            switch code {
            case 36: chars = "\r"
            case 48: chars = "\t"
            case 49: chars = " "
            case 51: chars = "\u{7f}"
            case 53: chars = "\u{1b}"
            case 123: chars = String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!))
            case 124: chars = String(Character(UnicodeScalar(NSRightArrowFunctionKey)!))
            case 125: chars = String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
            case 126: chars = String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
            case 96: chars = String(Character(UnicodeScalar(NSF5FunctionKey)!))
            case 97: chars = String(Character(UnicodeScalar(NSF6FunctionKey)!))
            default: break
            }
            if (123...126).contains(code) { flags.insert(.numericPad); flags.insert(.function) }
        }
        let typed = chord.shift && chars.count == 1 ? chars.uppercased() : chars
        let keyCode = codes[chord.key] ?? Self.keyCode(for: chord.key)
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                windowNumber: window.windowNumber, context: nil, characters: typed,
                                charactersIgnoringModifiers: chars, isARepeat: false, keyCode: keyCode)
    }

    private static func keyCode(for key: String) -> UInt16 {
        let map: [String: UInt16] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
            "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29,
            "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43,
            "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
        ]
        return map[key] ?? 0
    }

    /// The Names / Contents switch, clicked: its segment set and its action sent, as a click does.
    private func clickSearchSwitch(_ p: PaneController, contents: Bool) {
        p.searchSwitch.selectedSegment = contents ? 1 : 0
        if let action = p.searchSwitch.action { NSApp.sendAction(action, to: p.searchSwitch.target, from: p.searchSwitch) }
    }

    /// "target": "info" draws the Get Info panel, "settings" the Settings window, "rename" the Batch Rename sheet,
    /// else the browser window.
    private func shotTarget(_ step: [String: Any]) -> NSView? {
        switch step["target"] as? String {
        case "info": return InfoPanel.shared.qaContentView
        case "rename": return RenameSheet.qaContentView
        case "settings": return SettingsWindowController.shared.window?.contentView
        case "sheet": return wc.window?.attachedSheet?.contentView
        case "palette": return wc.palette?.qaPanel.contentView
        default: return nil
        }
    }

    /// The Settings window leaves its background to the window: cacheDisplay draws it clear, so it gets a fill.
    private func shotBackground(_ step: [String: Any]) -> NSColor? {
        ["settings", "rename", "sheet"].contains(step["target"] as? String ?? "") ? .windowBackgroundColor : nil
    }

    /// `background`: a colour painted under the view first, for views that leave the window to draw their
    /// background (the Settings panes): cacheDisplay leaves those pixels clear, and dark text vanished on them.
    private func screenshot(_ name: String, of target: NSView? = nil, background: NSColor? = nil, frame: Bool = false) {
        // The 2x window bitmap and its PNG are QA's own: free them when the shot is written, not at the end of a
        // run-loop turn that may never come before the next memory check (the menus suite read 162-165 MB against 125).
        autoreleasepool { screenshotNow(name, of: target, background: background, frame: frame) }
    }

    private func screenshotNow(_ name: String, of target: NSView?, background: NSColor?, frame: Bool) {
        // frame: the whole window, the theme frame, so the top bar (the toolbar, in the title bar) is in the picture
        // ("shots"). It draws slower than the content view: a plain "screenshot" step keeps the content view, so a
        // message pill (5 s) is still up for the steps after it.
        guard let view = target ?? (frame ? wc.window?.contentView?.superview : nil) ?? wc.window?.contentView else { return }
        guard var rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        if let background, let flat = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide,
                pixelsHigh: rep.pixelsHigh, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
           let context = NSGraphicsContext(bitmapImageRep: flat) {
            let pixels = NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                background.setFill()
                pixels.fill()
            }
            // draw(in:) copies, clear pixels included: composite over the fill instead.
            rep.draw(in: pixels, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
            rep = flat
        }
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: out.appendingPathComponent("\(name).png"))
        }
    }
}

/// White, black or stripes of strong colours: what shows through the glass sidebar in QA.
private final class QABackdrop: NSView {
    private let what: String
    init(_ what: String) {
        self.what = what
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        (what == "black" ? NSColor.black : .white).setFill()
        bounds.fill()
        if what == "picture" {
            // Like a desktop picture: a bright sky over dark hills, with a sun and a lake.
            NSGradient(colors: [.systemOrange, .systemPink, .systemIndigo])?.draw(in: bounds, angle: 60)
            NSColor.systemYellow.setFill()
            NSBezierPath(ovalIn: NSRect(x: 60, y: bounds.height * 0.6, width: 160, height: 160)).fill()
            NSColor.systemTeal.setFill()
            NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height * 0.2).fill()
            NSColor(hex: "#10301c").setFill()
            NSBezierPath(ovalIn: NSRect(x: -200, y: bounds.height * 0.1, width: bounds.width * 0.7, height: bounds.height * 0.35)).fill()
            return
        }
        guard what == "stripes" else { return }
        for (i, c) in [NSColor.systemRed, .systemBlue, .black, .systemYellow, .systemGreen].enumerated() {
            c.setFill()
            NSRect(x: 0, y: CGFloat(i) * bounds.height / 5, width: bounds.width, height: bounds.height / 10).fill()
        }
    }
}

private extension NSColor {
    /// The colour as `view` draws it: a dynamic colour's CGColor is fixed by the appearance it's asked in.
    func cgColor(in view: NSView) -> CGColor {
        var c = cgColor
        view.effectiveAppearance.performAsCurrentDrawingAppearance { c = cgColor }
        return c
    }
}
