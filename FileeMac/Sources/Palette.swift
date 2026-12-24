import AppKit
import FileeCore

/// ⇧⌘P: 1 box for commands, actions, favourites, recent folders and the current folder's items (SPEC 4.3).
final class PaletteController: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    enum Mode {
        case commands
        /// Pick a folder for a copy or move (F5/F6 with 1 pane shown).
        case folderTarget(Transfer.Mode, [String])
    }

    struct Entry {
        enum Kind { case command, action, folder, item }
        let kind: Kind
        let title: String
        let detail: String
        let id: String
        let args: String?
        let path: String?
    }

    unowned let window: BrowserWindowController
    private let panel: PalettePanel
    private let field = NSTextField()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private var entries: [Entry] = []
    private var shown: [Entry] = []
    private var mode: Mode = .commands
    private let background = ColorView(Theme.surface)
    private let line = ColorView(Theme.line)

    private static let width: CGFloat = 640
    /// The field and the line under it.
    private static let fieldHeight: CGFloat = 48
    private static let rowHeight: CGFloat = 30
    /// More results than this scroll.
    private static let maxRows = 12

    init(window: BrowserWindowController) {
        self.window = window
        panel = PalettePanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: Self.fieldHeight), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        super.init()
        panel.delegate = self
        panel.onClose = { [weak self] in self?.close() }
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = true
        panel.backgroundColor = Theme.surface
        let content = FlippedView()
        panel.contentView = content
        content.addSubview(background)
        field.placeholderString = "Type a command, folder or file…"
        field.font = Theme.ui(.title)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        let col = NSTableColumn(identifier: .init("main"))
        table.addTableColumn(col)
        table.headerView = nil
        table.dataSource = self
        table.setAccessibilityLabel("Results")
        field.setAccessibilityLabel("Command or folder")
        table.delegate = self
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        col.resizingMask = .autoresizingMask
        table.backgroundColor = Theme.surface
        table.style = .plain
        table.target = self
        table.doubleAction = #selector(runSelected)
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        content.addSubview(field)
        content.addSubview(line)
        content.addSubview(scroll)
        // As high as its text, centred above the line: a taller field draws its text at the top.
        let fieldH = ceil(field.intrinsicContentSize.height)
        field.frame = NSRect(x: Theme.Space.l, y: ((Self.fieldHeight - fieldH) / 2).rounded(), width: Self.width - 2 * Theme.Space.l, height: fieldH)
        line.frame = NSRect(x: 0, y: Self.fieldHeight, width: Self.width, height: 1)
        fit(top: 0)
        // The column takes the scroll view's width: the shortcuts sit flush right, inside the panel.
        table.sizeLastColumnToFit()
    }

    /// The panel is as tall as its results, up to `maxRows`, and only the field when nothing matches. Its top edge stays put
    /// while typing changes the count, so the field never moves.
    private func fit(top: CGFloat) {
        let list = CGFloat(min(shown.count, Self.maxRows)) * Self.rowHeight
        let y = Self.fieldHeight + 1
        let height = shown.isEmpty ? Self.fieldHeight : y + list + Theme.Space.s
        panel.setFrame(NSRect(x: panel.frame.minX, y: top - height, width: Self.width, height: height), display: true)
        background.frame = NSRect(x: 0, y: 0, width: Self.width, height: height)
        line.isHidden = shown.isEmpty
        scroll.isHidden = shown.isEmpty
        scroll.frame = NSRect(x: 0, y: y, width: Self.width, height: list)
    }

    var isVisible: Bool { panel.isVisible }
    /// For QA: the icon of a command's result.
    static func qaSymbol(_ id: String) -> String { commandSymbol(for: id) }
    var contentView: NSView? { panel.contentView }

    /// For QA: every shown row's shortcut sits inside the panel's visible width.
    var shortcutsFit: Bool {
        table.layoutSubtreeIfNeeded()
        let visible = scroll.contentView.documentVisibleRect
        let rows = table.rows(in: visible)
        guard rows.length > 0 else { return false }
        for r in rows.location..<(rows.location + rows.length) {
            guard let cell = table.view(atColumn: 0, row: r, makeIfNecessary: false),
                  let d = cell.subviews.compactMap({ $0 as? NSTextField }).last, !d.stringValue.isEmpty else { continue }
            let f = d.convert(d.bounds, to: scroll.contentView)
            if f.maxX > visible.maxX || textWidth(d.stringValue, font: d.font!) > f.width { return false }
        }
        return true
    }

    func show(mode: Mode) {
        self.mode = mode
        field.stringValue = ""
        switch mode {
        case .commands:
            field.placeholderString = "Type a command, folder or file…"
        case .folderTarget(let m, let paths):
            field.placeholderString = "\(m == .copy ? "Copy" : "Move") \(Format.items(paths.count)) to… (type a folder)"
        }
        entries = buildEntries()
        guard let w = window.window else { return }
        let f = w.frame
        panel.setFrameTopLeftPoint(NSPoint(x: f.midX - Self.width / 2, y: f.maxY - 140))
        filter()
        w.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
    }

    /// `refocus`: give the keyboard back to the browser window. Not when another window or app took it.
    func close(refocus: Bool = true) {
        guard panel.isVisible || panel.parent != nil else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        if refocus { window.window?.makeKeyAndOrderFront(nil) }
    }

    /// A click in the browser window, another window or another app closes the palette: it never stays behind
    /// without the keyboard, where Esc can't reach it.
    func windowDidResignKey(_ notification: Notification) {
        close(refocus: false)
    }

    private func buildEntries() -> [Entry] {
        var out: [Entry] = []
        if case .commands = mode {
            var seen = Set<String>()
            for c in CommandCatalog.all where c.id != "palette" && !CommandCatalog.isTurnedOff(c.id) {
                let key = c.id + (c.args ?? "")
                guard seen.insert(key).inserted else { continue }
                let b = Keymap.shared.binding(for: c.id, args: c.args)
                // Copy's ⌘C is the Edit menu's own key, not in the key map.
                let shortcut = b?.symbols ?? (c.id == "copy" ? "⌘C" : "")
                out.append(Entry(kind: .command, title: c.shownTitle, detail: shortcut, id: c.id, args: c.args, path: nil))
            }
            for ws in AppDelegate.shared.state.workspaces {
                out.append(Entry(kind: .command, title: "Open Workspace “\(ws.name.singleLine)”", detail: ws.summary,
                                 id: "openWorkspace", args: ws.name, path: nil))
            }
            for a in ActionRunner.shared.actions(for: window.activePane.selectedItems) {
                out.append(Entry(kind: .action, title: a.name, detail: "action", id: "action:" + a.name, args: a.name, path: nil))
            }
        }
        var folders: [(String, String)] = Theme.settings.favourites.map { ($0.name, $0.path.expandingHome) }
        for (letter, p) in Theme.settings.jumps { folders.append(("Jump \(letter.uppercased())", p.expandingHome)) }
        for p in AppDelegate.shared.state.recent { folders.append(((p as NSString).lastPathComponent, p.expandingHome)) }
        var seenPaths = Set<String>()
        for (name, p) in folders where seenPaths.insert(p).inserted {
            out.append(Entry(kind: .folder, title: name, detail: p.abbreviatingHome, id: "go", args: p, path: p))
        }
        for it in window.activePane.folderModel.visible.prefix(5000) {
            if case .folderTarget = mode, !it.isFolder { continue }
            out.append(Entry(kind: .item, title: it.name, detail: it.isFolder ? "folder here" : "", id: it.isFolder ? "go" : "reveal", args: it.path, path: it.path))
        }
        return out
    }

    private func filter() {
        let q = field.stringValue
        if q.hasPrefix("/") || q.hasPrefix("~") {
            // A typed path: offer it directly.
            let full = q.expandingHome
            shown = [Entry(kind: .folder, title: q, detail: "go to this path", id: "go", args: full, path: full)]
        } else {
            let idx = Fuzzy.filter(entries, query: q) { $0.title }
            shown = idx.prefix(200).map { entries[$0] }
        }
        table.reloadData()
        fit(top: panel.frame.maxY)
        if !shown.isEmpty {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            table.scrollRowToVisible(0)
        }
    }

    func controlTextDidChange(_ obj: Notification) { filter() }

    /// For QA: the panel's window, and a typed query without key presses.
    var qaPanel: NSWindow { panel }
    /// For QA: the results' titles, the panel's top edge, and whether its height fits them: every result in view without a
    /// scroll and no empty row under the last one, or a full list that scrolls.
    var qaTitles: [String] { shown.map(\.title) }
    var qaDetails: [String] { shown.map(\.detail) }
    var qaTop: CGFloat { panel.frame.maxY }
    var qaHeight: CGFloat { panel.frame.height }
    var qaFits: Bool {
        panel.contentView?.layoutSubtreeIfNeeded()
        guard let content = panel.contentView, content.bounds.height == panel.frame.height else { return false }
        guard !shown.isEmpty else { return scroll.isHidden && content.bounds.height < field.frame.maxY + Self.rowHeight }
        let last = table.convert(table.rect(ofRow: min(shown.count, Self.maxRows) - 1), to: content)
        let under = content.bounds.height - last.maxY
        return !scroll.isHidden && under >= 0 && under < Self.rowHeight / 2 && scroll.frame.minY >= field.frame.maxY
            && table.rows(in: table.visibleRect).length == min(shown.count, Self.maxRows)
    }
    /// For QA: the keyboard in the list, as after a click on a row.
    func qaFocusList() { panel.makeFirstResponder(table) }
    func qaType(_ text: String) {
        field.stringValue = text
        filter()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            move(1)
            return true
        case #selector(NSResponder.moveUp(_:)):
            move(-1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            runSelected()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            close()
            return true
        default:
            return false
        }
    }

    private func move(_ d: Int) {
        guard !shown.isEmpty else { return }
        let r = max(0, min(shown.count - 1, table.selectedRow + d))
        table.selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false)
        table.scrollRowToVisible(r)
    }

    @objc private func runSelected() {
        let r = table.selectedRow
        guard r >= 0, r < shown.count else { return }
        let e = shown[r]
        close()
        if case .folderTarget(let m, let paths) = mode {
            guard let target = e.path else { return }
            OperationCenter.shared.transfer(m, paths, into: target) { [weak window] res in window?.selectInPanes(res) }
            return
        }
        switch e.id {
        case "reveal":
            if let p = e.path { window.activePane.fileView.select(paths: [p], scroll: true) }
        default:
            window.perform(e.id, args: e.args)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    /// One icon per command category, not per command — about 40 commands, not 40 icons.
    /// A few high-frequency or destructive ones (naming, copying, trash) get their own on top of that.
    private static let namingCommands: Set<String> = ["rename", "batchRename", "prefixToday", "slugifyNames"]
    private static let copyCommands: Set<String> = ["copy", "moveToOther", "copyPath", "copyTildePath", "copyName", "copyMarkdownLink", "duplicate"]
    private static let trashCommands: Set<String> = ["trash", "emptyTrash", "deleteNow"]
    private static let stackCommands: Set<String> = ["stackAdd", "stackCopyHere", "stackMoveHere", "stackClear"]
    private static let appCommands: Set<String> = ["cancelOperation", "openSettings", "editSettingsFile", "keyboardShortcuts", "openKeybindings", "customActions", "openActions", "showMemory", "newWindow"]
    private static let navigationCommands: Set<String> = [
        "open", "openWith", "up", "selectLast", "back", "forward", "switchPane", "editPath", "go",
        "toggleFavourite", "focusFavourites", "focusVolumes", "syncPanes", "parentInOtherPane",
        "openInNewTab", "openInOtherPane", "swapPanes", "sendToDialog",
    ]

    private static func commandSymbol(for id: String) -> String {
        if namingCommands.contains(id) { return "pencil" }
        if copyCommands.contains(id) { return "doc.on.doc" }
        if trashCommands.contains(id) { return "trash" }
        if stackCommands.contains(id) { return "tray.and.arrow.down" }
        if id == "viewSizes" { return "filee.sizeBrowser" }
        if id == "copyToOther" { return "arrow.right.doc.on.clipboard" }
        if appCommands.contains(id) { return "gearshape" }
        if navigationCommands.contains(id) { return "arrow.right" }
        return "square.grid.2x2" // View/window and everything else not called out above.
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PaletteRow() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let e = shown[row]
        let cell = tableView.makeView(withIdentifier: PaletteCell.id, owner: nil) as? PaletteCell ?? PaletteCell()
        let symbol: String
        switch e.kind {
        case .command: symbol = Self.commandSymbol(for: e.id)
        case .action: symbol = "bolt"
        case .folder: symbol = "folder"
        case .item: symbol = e.detail.isEmpty ? "doc" : "folder"
        }
        cell.show(symbol: symbol, tint: e.kind == .action ? Theme.accent : Theme.muted)
        cell.title.stringValue = e.title
        cell.show(detail: e.detail, asKey: e.kind == .command)
        return cell
    }
}

/// The palette's window. Esc closes it wherever the keyboard is (the field or the list), and so do ⌘W, ⌘., and ⇧⌘P (the key that opened it)
/// The panel has no close button, so NSPanel's own Esc would only beep.
private final class PalettePanel: FileePanel {
    var onClose: (() -> Void)?

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) { onClose?() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let c = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if (flags == .command && ["w", "."].contains(c)) || (flags == [.command, .shift] && c == "p") {
            onClose?()
            return true
        }
        // Plain Esc, caught here rather than left to cancelOperation(_:) bubbling from whatever has focus:
        // NSTableView doesn't forward an unhandled Esc up the responder chain, so with the list focused
        // (after a click on a row) cancelOperation(_:) never reached the panel.
        if flags.isEmpty, event.keyCode == 53 {
            onClose?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// A palette row: icon, title, and the shortcut (as a key cap) or the path flush right. Laid out from its own width,
/// so the shortcut never runs past the panel's edge.
/// The chosen result on the accent, as a selected file is: the keyboard stays in the field, so the system's own selection
/// was dark text on the accent, or grey.
private final class PaletteRow: NSTableRowView {
    override var isEmphasized: Bool {
        get { true }
        set {}
    }

    override func drawSelection(in dirtyRect: NSRect) {
        Theme.accentFill.setFill()
        bounds.fill()
    }
}

private final class PaletteCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("paletteRow")
    let icon = NSImageView()
    let title = label("", size: .control, color: Theme.fg)
    let detail = label("", size: .body, color: Theme.muted)
    /// The key cap behind a shortcut.
    private let cap = NSView()
    private var isKey = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.id
        title.lineBreakMode = .byTruncatingTail
        detail.alignment = .right
        cap.wantsLayer = true
        cap.layer?.cornerRadius = Theme.radius(.small)
        icon.skippedByVoiceOver()
        for v in [icon, title, cap, detail] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(detail text: String, asKey: Bool) {
        isKey = asKey && !text.isEmpty
        detail.stringValue = text
        detail.font = isKey ? Theme.ui(.body, weight: .medium) : Theme.ui(.body)
        detail.alignment = isKey ? .center : .right
        cap.isHidden = !isKey
        cap.layer?.cornerRadius = Theme.radius(.small)
        paint()
        needsLayout = true
    }

    private var symbol = "", tint = Theme.muted

    func show(symbol: String, tint: NSColor) {
        self.symbol = symbol
        self.tint = tint
        paint()
    }

    override var backgroundStyle: NSView.BackgroundStyle { didSet { if backgroundStyle != oldValue { paint() } } }

    /// White on the chosen row, the key cap a shade darker than it.
    private func paint() {
        let on = backgroundStyle == .emphasized
        title.textColor = on ? Theme.accentFillText : Theme.fg
        detail.textColor = on ? Theme.accentFillText : Theme.muted
        icon.image = Icons.feature(symbol, line: on ? Theme.accentFillText : Theme.muted) ?? Icons.symbol(symbol)
        icon.contentTintColor = on ? Theme.accentFillText : tint
        effectiveAppearance.performAsCurrentDrawingAppearance {
            cap.layer?.backgroundColor = (on ? NSColor.black.withAlphaComponent(0.2) : Theme.surface2).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    override func layout() {
        super.layout()
        let h = bounds.height, pad = Theme.Space.l
        icon.frame = NSRect(x: pad, y: ((h - 16) / 2).rounded(), width: 16, height: 16)
        var dw: CGFloat = 0
        if !detail.stringValue.isEmpty {
            dw = min(textWidth(detail.stringValue, font: detail.font!) + (isKey ? 2 * Theme.Space.s : Theme.Space.s), (bounds.width * 0.45).rounded())
        }
        let dh = detail.intrinsicContentSize.height
        detail.frame = NSRect(x: bounds.width - pad - dw, y: ((h - dh) / 2).rounded(), width: dw, height: dh)
        cap.frame = NSRect(x: detail.frame.minX, y: ((h - 20) / 2).rounded(), width: dw, height: 20)
        let x = icon.frame.maxX + Theme.Space.s
        let th = title.intrinsicContentSize.height
        title.frame = NSRect(x: x, y: ((h - th) / 2).rounded(), width: max(0, detail.frame.minX - Theme.Space.m - x), height: th)
    }
}
