import AppKit
import FileeCore
import UniformTypeIdentifiers

/// What the preview's details can change (roadmap item 18, SPEC 5.5): the default app, Finder tags, the comment and the
/// permissions of the selected file, each with Undo. The rows live in PreviewPane; the writes here and in FileeCore's
/// FileDetails.

/// A value that opens a menu when clicked ("Preview ▾"): a label like the values around it, so the rows stay lined up.
final class DetailMenuField: NSTextField {
    /// Made on each click: it shows the file as it is now.
    var makeMenu: (() -> NSMenu?)?

    override func mouseDown(with event: NSEvent) { openMenu() }

    /// Under the value. Under QA nothing opens over the person's screen: steps read and pick `makeMenu`'s items.
    func openMenu() {
        guard !QAHarness.isRunning, let menu = makeMenu?() else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.height + Theme.Space.xs : -Theme.Space.xs), in: self)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // The field itself, not its cell: VoiceOver reads a label's cell as plain text, with nothing to press.
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityChildren() -> [Any]? { [] }
    override func accessibilityRole() -> NSAccessibility.Role? { .popUpButton }
    override func accessibilityValue() -> String? { stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    override func accessibilityPerformPress() -> Bool {
        openMenu()
        return true
    }
}

/// The app that opens a type of file. Under QA the choices are kept in memory: a test run never changes this Mac's.
enum DefaultApps {
    private static var qaChoice: [String: URL] = [:]
    private static let isQA = ProcessInfo.processInfo.environment["FILEE_QA"] != nil

    static func app(for file: URL, type: String?) -> URL? {
        if isQA, let type, let app = qaChoice[type] { return app }
        return NSWorkspace.shared.urlForApplication(toOpen: file)
    }

    /// The content type whose app can be changed: a file with an extension of its own. "Every file without an
    /// extension" (public.data) is not a type anyone means to change.
    static func type(of item: FileItem) -> UTType? {
        guard !item.isFolder, item.kind != .symlink, !item.ext.isEmpty, item.ext != "app",
              let type = (try? item.url.resourceValues(forKeys: [.contentTypeKey]))?.contentType,
              ![UTType.data, .item, .content, .folder].contains(type) else { return nil }
        return type
    }

    static func set(_ type: String, _ app: URL, done: @escaping (Error?) -> Void) {
        if isQA {
            // An app that's gone is refused, a moment later, as macOS does.
            guard FileManager.default.fileExists(atPath: app.path) else {
                return DispatchQueue.main.async { done(CocoaError(.fileNoSuchFile)) }
            }
            qaChoice[type] = app
            done(nil)
            return
        }
        guard let ut = UTType(type) else { return done(CocoaError(.featureUnsupported)) }
        NSWorkspace.shared.setDefaultApplication(at: app, toOpen: ut) { error in
            DispatchQueue.main.async { done(error) }
        }
    }

    /// Undo and Redo put an app back through this (`UndoRecord.defaultApp`).
    static func install() {
        FinderComment.writesAttributeOnly = isQA
        FinderComment.setLater = { OperationCenter.shared.restoreComment($0, $1) }
        DefaultApp.set = { type, app in
            set(type, URL(fileURLWithPath: app)) { error in
                OperationCenter.shared.undoStack.settled(failed: error != nil) {
                    if case .defaultApp(type, from: app, to: _) = $0 { return true } else { return false }
                }
                if let error { OperationCenter.shared.window?.showMessage("❌ \(error.localizedDescription)", error: true) }
                OperationCenter.shared.detailsChanged()
            }
        }
    }
}

extension OperationCenter {
    /// The details of a file changed: every window's preview, and Get Info's permissions, show them again.
    func detailsChanged() {
        for w in AppDelegate.shared.windows { w.refreshPreview() }
    }

    func setTags(_ path: String, _ names: [String]) {
        let old = FileTags.names(path)
        guard old != names, !refuseIfReadOnly([path]) else { return }
        do {
            try FileTags.set(path, names)
            let step = undoStack.push(.tags(path, from: old, to: names))
            let name = (path as NSString).lastPathComponent.singleLine
            window?.showMessage(names.isEmpty ? "Removed the tags of “\(name)”" : "Tagged “\(name)”",
                                detail: names.isEmpty ? nil : names.joined(separator: ", "), undo: step)
            touched([(path as NSString).deletingLastPathComponent])
        } catch {
            window?.showMessage("❌ \(error.localizedDescription)", error: true)
        }
        detailsChanged()
    }

    /// Finder saves it (FinderComment), which can take a moment: off the main thread, 1 at a time.
    func setComment(_ path: String, _ text: String) {
        guard !refuseIfReadOnly([path]) else { return detailsChanged() }
        Self.commentQueue.async { [weak self] in
            let old = FinderComment.read(path)
            guard old != text else { return }
            let result = Result { try FinderComment.set(path, text) }
            Self.commentsSaved.add {
                guard let self else { return }
                switch result {
                case .success:
                    let step = self.undoStack.push(.comment(path, from: old, to: text))
                    let name = (path as NSString).lastPathComponent.singleLine
                    self.window?.showMessage((text.isEmpty ? "Removed the comment of “" : "Saved the comment of “") + name + "”", undo: step)
                case .failure(let e):
                    self.window?.showMessage("❌ \(e.localizedDescription)", error: true)
                }
                self.detailsChanged()
            }
            DispatchQueue.main.async { Self.commentsSaved.run() }
        }
    }

    /// Undo and Redo of a comment. When Finder refuses it, the step is back, to try again.
    func restoreComment(_ path: String, _ text: String) {
        Self.commentQueue.async { [weak self] in
            let result = Result { try FinderComment.set(path, text) }
            Self.commentsSaved.add {
                guard let self else { return }
                var failed = false
                if case .failure(let e) = result {
                    failed = true
                    self.window?.showMessage("❌ \(e.localizedDescription)", error: true)
                }
                self.undoStack.settled(failed: failed, gone: failed && FileOps.isGone(path)) {
                    if case .comment(path, from: text, to: _) = $0 { return true } else { return false }
                }
                self.detailsChanged()
            }
            DispatchQueue.main.async { Self.commentsSaved.run() }
        }
    }

    /// Undo and Redo go step by step: a comment Finder is still writing is finished before the next step can rename or
    /// move its file, and its own Undo is on the stack. Nothing to wait for (the usual case) costs nothing.
    func waitForComment() {
        Self.commentQueue.sync {}
        Self.commentsSaved.run()
    }

    /// What's left to do on the main thread for each comment written, in order: its Undo and its message. Run by whoever
    /// comes first, the main queue's next turn or an Undo that waited for the write.
    private final class Saved: @unchecked Sendable {
        private let lock = NSLock()
        private var steps: [() -> Void] = []

        func add(_ step: @escaping () -> Void) {
            lock.lock()
            defer { lock.unlock() }
            steps.append(step)
        }

        func run() {
            lock.lock()
            let now = steps
            steps = []
            lock.unlock()
            now.forEach { $0() }
        }
    }

    private static let commentsSaved = Saved()

    private static let commentQueue = DispatchQueue(label: "filee.comments", qos: .userInitiated)

    /// Every file of this type opens with `app` from now on, as Finder's Change All does.
    func setDefaultApp(_ type: UTType, ext: String, of file: URL, to app: URL) {
        let old = DefaultApps.app(for: file, type: type.identifier)
        guard old != app, !refuseIfReadOnly([file.path]) else { return }
        DefaultApps.set(type.identifier, app) { [weak self] error in
            guard let self else { return }
            if let error {
                self.window?.showMessage("❌ \(error.localizedDescription)", error: true)
            } else {
                // A type no app opened before has nothing to go back to.
                let step = old.map { self.undoStack.push(.defaultApp(type.identifier, from: $0.path, to: app.path)) }
                self.window?.showMessage("All .\(ext) files open with \(OpenWithMenu.name(app))", undo: step)
            }
            self.detailsChanged()
        }
    }

    /// Hide File and Show File (item 20): the invisible flag of each item, with Undo. True when something changed.
    @discardableResult
    func setHidden(_ paths: [String], _ hidden: Bool, note: String?) -> Bool {
        guard !paths.isEmpty, !refuseIfReadOnly(paths) else { return false }
        var changed: [String] = []
        var errors: [String] = []
        for p in paths {
            do {
                if try FileOps.setHidden(p, hidden) { changed.append(p) }
            } catch {
                errors.append(error.localizedDescription)
            }
        }
        let step = changed.isEmpty ? nil : undoStack.push(.hidden(changed, hidden))
        if !errors.isEmpty {
            window?.showMessage("❌ " + errors.prefix(2).joined(separator: " · "), error: true)
        } else if !changed.isEmpty {
            let what = changed.count == 1 ? "“\((changed[0] as NSString).lastPathComponent.singleLine)”" : Format.items(changed.count)
            window?.showMessage((hidden ? "Hid " : "Showing ") + what, detail: note, undo: step)
        }
        touched(paths.map { ($0 as NSString).deletingLastPathComponent })
        return !changed.isEmpty
    }
}

/// The menus behind the preview's ▾ values.
enum DetailMenus {
    /// The dot of a Finder tag: `label` is macOS's colour number (0: none, a ring).
    static func dot(_ label: Int, size: CGFloat) -> NSImage {
        let colours = NSWorkspace.shared.fileLabelColors
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let d = (rect.width * 0.7).rounded()
            let circle = NSBezierPath(ovalIn: NSRect(x: rect.midX - d / 2, y: rect.midY - d / 2, width: d, height: d))
            if label > 0, label < colours.count {
                colours[label].setFill()
                circle.fill()
            } else {
                NSColor.secondaryLabelColor.setStroke()
                circle.stroke()
            }
            return true
        }
    }

    /// Finder's 7 tags, then the file's own others, each checked while it's on the file; a new tag by name.
    static func tags(_ path: String, in window: BrowserWindowController?) -> NSMenu {
        let menu = NSMenu()
        guard !ArchiveCache.shared.isInsideResolved(path) else { return menu }
        let ops = OperationCenter.shared
        let now = FileTags.labelled(path)
        let has = { (n: String) in now.contains { $0.name.compare(n, options: .caseInsensitive) == .orderedSame } }
        func add(_ name: String, _ label: Int) {
            let it = ClosureMenuItem(title: name.singleLine) { ops.setTags(path, FileTags.toggled(FileTags.names(path), name)) }
            it.image = dot(label, size: 14)
            it.state = has(name) ? .on : .off
            menu.addItem(it)
        }
        let finder = NSWorkspace.shared.fileLabels
        let shown = FinderTags.sidebarOrder.filter { $0 < finder.count }
        for i in shown { add(finder[i], i) }
        let own = now.filter { t in !shown.contains { finder[$0].compare(t.name, options: .caseInsensitive) == .orderedSame } }
        if !own.isEmpty { menu.addItem(.separator()) }
        for t in own { add(t.name, t.label) }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "New Tag…") { [weak window] in window?.askNewTag(path) })
        if !now.isEmpty { menu.addItem(ClosureMenuItem(title: "Remove All Tags") { ops.setTags(path, []) }) }
        return menu
    }

    /// The apps that open the file, the one that opens its type checked. Picking one is for every file of the type.
    static func apps(_ item: FileItem, type: UTType, in window: BrowserWindowController?) -> NSMenu {
        let menu = NSMenu()
        guard !ArchiveCache.shared.isInsideResolved(item.path) else { return menu }
        menu.autoenablesItems = false
        let head = NSMenuItem(title: "Open all .\(item.ext) files with", action: nil, keyEquivalent: "")
        head.isEnabled = false
        menu.addItem(head)
        let current = DefaultApps.app(for: item.url, type: type.identifier)
        for app in OpenWithMenu.apps(for: item.url).apps {
            let it = ClosureMenuItem(title: OpenWithMenu.name(app)) {
                OperationCenter.shared.setDefaultApp(type, ext: item.ext, of: item.url, to: app)
            }
            it.image = Icons.small(NSWorkspace.shared.icon(forFile: app.path), px: 32)
            it.state = app == current ? .on : .off
            menu.addItem(it)
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Other…") { [weak window] in window?.askDefaultApp(item, type: type) })
        return menu
    }

    /// Owner, Group and Everyone, each with Get Info's access levels, and whether a file runs as a program.
    static func permissions(_ item: FileItem) -> NSMenu? {
        guard !ArchiveCache.shared.isInsideResolved(item.path), let mode = FileOps.mode(item.path) else { return nil }
        let folder = item.kind == .directory
        // Read again on each pick: another app may have changed it while the menu was open.
        func change(_ new: @escaping (FileMode) -> FileMode) {
            guard let now = FileOps.mode(item.path) else { return }
            _ = OperationCenter.shared.setMode(item.path, new(now))
        }
        let menu = NSMenu()
        for (who, title) in [(FileMode.Who.owner, "Owner"), (.group, "Group"), (.everyone, "Everyone")] {
            let sub = NSMenu()
            for a in PermissionAccess.allCases where a != .writeOnly || folder || mode.access(who) == .writeOnly {
                let it = ClosureMenuItem(title: a.title) { change { $0.setting(a, for: who, folder: folder) } }
                it.state = mode.access(who) == a ? .on : .off
                sub.addItem(it)
            }
            let it = NSMenuItem(title: "\(title): \(mode.access(who).title)", action: nil, keyEquivalent: "")
            it.submenu = sub
            menu.addItem(it)
        }
        if item.kind == .file {
            menu.addItem(.separator())
            let run = ClosureMenuItem(title: "Runs as a Program") { change { $0.settingExecutable(!$0.isExecutable) } }
            run.state = mode.isExecutable ? .on : .off
            menu.addItem(run)
        }
        return menu
    }
}

/// File > New: what New ▾ in the top bar lists. Filled each time it opens, so a template added a moment ago is there.
final class NewMenu: NSObject, NSMenuDelegate {
    static let shared = NewMenu()

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        Self.fill(menu) { AppDelegate.shared.commandItem($0, $1, args: $2) }
    }

    static func fill(_ menu: NSMenu, item: (_ title: String, _ id: String, _ args: String?) -> NSMenuItem) {
        for (title, id) in [("Folder", "newFolder"), ("Text File", "newFile"), ("Word Document", "newWordDoc"),
                            ("Excel Spreadsheet", "newExcelDoc"), ("PowerPoint Presentation", "newPowerPointDoc")] {
            menu.addItem(item(title, id, nil))
        }
        let templates = NewItems.templates(in: AppDelegate.shared.config.templatesURL.path)
        if !templates.isEmpty { menu.addItem(.separator()) }
        for t in templates {
            let it = item(t.title.singleLine, "newFromTemplate", t.path)
            it.toolTip = "A copy of “\((t.path as NSString).lastPathComponent.singleLine)” from your templates folder"
            menu.addItem(it)
        }
        menu.addItem(.separator())
        menu.addItem(item("Other…", "newOther", nil))
        menu.addItem(item("Open Templates Folder", "templatesFolder", nil))
    }
}

extension BrowserWindowController {
    /// Where New makes its file: beside the selected item (in a tree list, that can be inside an expanded folder).
    var newItemFolder: String { activePane.selectedItems.first?.parent ?? activePane.targetFolder }

    /// New > Other…: a name with any extension. A Word, Excel or PowerPoint name gets that kind's blank document.
    func createNamedFile(_ typed: String, in folder: String, pane: PaneController) {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if let why = NewItems.nameProblem(name) { return showMessage("❌ " + why, error: true) }
        let ext = (name as NSString).pathExtension
        let ops = OperationCenter.shared
        let made: String?
        if let blank = Self.blank(ext.lowercased()) {
            made = ops.newFromTemplate(blank, baseName: (name as NSString).deletingPathExtension, ext: ext, in: folder)
        } else {
            made = ops.newFile(in: folder, name: name)
        }
        guard let made else { return }
        let file = (made as NSString).lastPathComponent
        if file.hasPrefix("."), !showHidden {
            showMessage("Created “\(file.singleLine)”", detail: Keymap.shared.tip("Its name starts with a dot, so it shows with invisible files (⇧⌘I)", "toggleHidden"))
        }
        pane.folderModel.load(sync: true)
        pane.fileView.select(paths: [made], scroll: true)
        pane.focusContent()
    }

    /// The bundled blank document for an extension, if there is one.
    static func blank(_ ext: String) -> URL? {
        ext.isEmpty ? nil : Bundle.main.url(forResource: "Blank", withExtension: ext, subdirectory: "Templates")
    }

    func askNewFile() {
        let folder = newItemFolder, pane = activePane
        ask(title: "New File", text: "Type a name with any extension: notes.md, data.csv, script.py.",
            initial: "untitled.txt", button: "Create", label: "File name") { [weak self] in
            self?.createNamedFile($0, in: folder, pane: pane)
        }
    }

    func askNewTag(_ path: String) {
        ask(title: "New Tag", text: "A tag for “\((path as NSString).lastPathComponent.singleLine)”.",
            initial: "", button: "Add Tag", label: "Tag name") { name in
            let now = FileTags.names(path)
            let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
            // Typing a tag the file has already keeps it.
            guard !n.isEmpty, !now.contains(where: { $0.compare(n, options: .caseInsensitive) == .orderedSame }) else { return }
            OperationCenter.shared.setTags(path, now + [n])
        }
    }

    func askDefaultApp(_ item: FileItem, type: UTType) {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = "Choose"
        panel.message = "Open all .\(item.ext) files with:"
        guard let window else { return }
        panel.beginSheetModal(for: window) { r in
            guard r == .OK, let app = panel.url else { return }
            OperationCenter.shared.setDefaultApp(type, ext: item.ext, of: item.url, to: app)
        }
    }

    /// 1 line of text asked on a sheet.
    private func ask(title: String, text: String, initial: String, button: String, label: String, then: @escaping (String) -> Void) {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = initial
        field.setAccessibilityLabel(label)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] r in
            self?.qaAsk = nil
            guard r == .alertFirstButtonReturn else { return }
            then(field.stringValue)
        }
        field.selectText(nil)
        qaAsk = (alert, field)
    }

    /// Hide File or Show File on the selection, whichever its items need.
    func toggleHiddenFlag(_ hide: Bool) -> Bool {
        let pane = activePane
        let items = pane.selectedItems.filter { !$0.name.hasPrefix(".") }
        guard !items.isEmpty else { return false }
        let next = hide && !showHidden ? nextSelection(after: items, in: pane) : nil
        let note = hide && !showHidden ? Keymap.shared.tip("Show or Hide Invisible Files (⇧⌘I) brings it into view", "toggleHidden") : nil
        guard OperationCenter.shared.setHidden(items.map(\.path), hide, note: note) else { return true }
        if let next { pane.fileView.select(paths: [next], scroll: true) }
        return true
    }
}
