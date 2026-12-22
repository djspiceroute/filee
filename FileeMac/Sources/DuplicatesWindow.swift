import AppKit
import FileeCore
import Quartz

/// 1 reusable, non-modal window: a newer search owns all subsequent updates.
final class DuplicatesWindow: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    private(set) static var current: DuplicatesWindow?
    private weak var browser: BrowserWindowController?
    private var token: CancelToken?
    private var previewURL: NSURL?
    private var generation = 0
    private(set) var selection = DuplicateSelection()
    private(set) var applying = false
    private var rows: [(set: Int, file: Int?)] = []
    private var colourObserver: NSObjectProtocol?
    private let folder = label("", size: .title, weight: .semibold, color: Theme.fg)
    private let status = label("", size: .body)
    private let totals = label("", size: .body)
    private let caveat = label("Copies on the same disk may share space, so the Trash may free less.", size: .caption)
    private let progress = NSProgressIndicator()
    private let stop = NSButton(title: "Stop", target: nil, action: nil)
    private let all = NSButton(title: "Select All Sets", target: nil, action: nil)
    private let none = NSButton(title: "Select None", target: nil, action: nil)
    private let applyButton = NSButton(title: "Move 0 Copies to Trash", target: nil, action: nil)
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private static let minSize = NSSize(width: 640, height: 400)
    /// Room for a few sets the first time; after that, the size it was left at.
    private static let firstSize = NSSize(width: 760, height: 600)

    static func show(_ path: String, in browser: BrowserWindowController) {
        let controller = current ?? DuplicatesWindow()
        current = controller
        controller.browser = browser
        // Copies on their way to the Trash finish first: a new search would drop the list they came from.
        if controller.applying { NSSound.beep() } else { controller.start(DirectoryLister.normalised(path)) }
        // QA never takes the keyboard.
        if QAHarness.isRunning { controller.window?.orderFront(nil) } else { controller.showWindow(nil) }
    }

    private init() {
        let panel = FileePanel(contentRect: NSRect(origin: .zero, size: Self.firstSize),
                               styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: true)
        panel.title = "Find Duplicates"
        panel.isReleasedWhenClosed = false
        // A panel hides when another app comes to the front: this one runs long searches.
        panel.hidesOnDeactivate = false
        panel.contentView = DuplicatesRootView(frame: NSRect(origin: .zero, size: Self.firstSize))
        super.init(window: panel)
        panel.delegate = self
        panel.contentMinSize = Self.minSize
        if let size = AppDelegate.shared.panelSize("duplicates", min: Self.minSize, window: panel) { panel.setContentSize(size) }
        build()
        panel.center()
        styleChanged()
        colourObserver = NotificationCenter.default.addObserver(forName: NSColor.systemColorsDidChangeNotification,
                                                                object: nil, queue: .main) { [weak self] _ in self?.styleChanged() }
    }

    deinit { if let colourObserver { NotificationCenter.default.removeObserver(colourObserver) } }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func build() {
        guard let content = window?.contentView else { return }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Theme.Space.s
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Theme.Space.l),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Theme.Space.l),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: Theme.Space.l),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -Theme.Space.l),
        ])
        folder.lineBreakMode = .byTruncatingMiddle
        status.lineBreakMode = .byTruncatingTail
        progress.style = .bar
        progress.setAccessibilityLabel("Duplicate search progress")
        progress.minValue = 0
        progress.maxValue = 1
        stop.target = self
        stop.action = #selector(stopSearch)
        stop.keyEquivalent = "\u{1b}"
        all.target = self
        all.action = #selector(selectAllSets)
        none.target = self
        none.action = #selector(selectNone)
        applyButton.target = self
        applyButton.action = #selector(apply)
        applyButton.hasDestructiveAction = true
        for button in [stop, all, none, applyButton] {
            button.bezelStyle = .rounded
            button.setAccessibilityLabel(button.title)
        }
        let controls = NSStackView(views: [all, none, NSView(), stop])
        controls.spacing = Theme.Space.s
        let column = NSTableColumn(identifier: .init("copy"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(showFile(_:))
        table.setAccessibilityLabel("Duplicate sets and copies")
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        table.menu = menu
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.setAccessibilityLabel("Duplicate results")
        let bottom = NSStackView(views: [totals, NSView(), applyButton])
        bottom.spacing = Theme.Space.s
        caveat.maximumNumberOfLines = 2
        caveat.lineBreakMode = .byWordWrapping
        for view in [folder, status, progress, controls, scroll, bottom, caveat] {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.Space.xl * 4).isActive = true
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        totals.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    private func start(_ path: String) {
        token?.cancel()
        generation += 1
        let gen = generation, flag = CancelToken()
        token = flag
        selection = DuplicateSelection()
        rebuild()
        folder.stringValue = URL(fileURLWithPath: path).lastPathComponent.singleLine
        if folder.stringValue.isEmpty { folder.stringValue = path.singleLine }
        folder.toolTip = path
        status.stringValue = "Looking through files…"
        progress.isHidden = false
        progress.isIndeterminate = true
        progress.startAnimation(nil)
        let hidden = browser?.showHidden ?? false
        // An open zip's temporary copy goes at quit: kept as "the" copy, it would take the file with it.
        let archives = (ArchiveCache.shared.sessionPath as NSString).deletingLastPathComponent
        let skip = PrivacyFolders.skipper(privacy: true, ownContainers: [Bundle.main.bundleIdentifier ?? ""], extra: [archives], root: path)
        updateControls()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = DuplicateFinder.find(path, showHidden: hidden, skip: skip, cancelled: { flag.isCancelled }, progress: { state in
                DispatchQueue.main.async {
                    guard let self, self.generation == gen else { return }
                    self.status.stringValue = state.comparing
                        ? "Comparing \(state.compared.formatted()) of \(state.possible.formatted()) possible sets…"
                        : "Looking through \(state.files.formatted()) files…"
                    if state.comparing {
                        self.progress.stopAnimation(nil)
                        self.progress.isIndeterminate = false
                        self.progress.doubleValue = Double(state.compared) / Double(max(1, state.possible))
                    }
                }
            })
            DispatchQueue.main.async {
                guard let self, self.generation == gen else { return }
                self.token = nil
                self.selection = DuplicateSelection(result.sets)
                var text = result.stopped ? "Stopped · \(Count.of(result.sets.count, "set", "sets")) fully compared" :
                    (result.sets.isEmpty ? "No duplicates found" : Count.of(result.sets.count, "duplicate set", "duplicate sets"))
                if result.cloudOnly > 0 { text += " · \(Count.of(result.cloudOnly, "cloud-only item", "cloud-only items")) left out" }
                if result.unreadable > 0 { text += " · \(Count.of(result.unreadable, "unreadable folder", "unreadable folders")) left out" }
                if result.skipped > 0 { text += " · \(Count.of(result.skipped, "private folder", "private folders")) left out (search one on its own to include it)" }
                self.status.stringValue = text
                self.status.toolTip = text
                self.progress.stopAnimation(nil)
                self.progress.isHidden = true
                self.rebuild()
            }
        }
    }

    func styleChanged() {
        table.backgroundColor = Theme.bg
        scroll.backgroundColor = Theme.bg
        for text in [status, totals] { text.font = Theme.ui(.body); text.textColor = Theme.fg2 }
        folder.font = Theme.ui(.title, weight: .semibold)
        caveat.font = Theme.ui(.caption)
        for button in [stop, all, none, applyButton] { button.font = Theme.ui(.control) }
        updateControls()
        table.reloadData()
    }

    var isRunning: Bool { token != nil }
    var statusText: String { status.stringValue }
    var buttonTitle: String { applyButton.title }

    /// While this window has the keyboard, the menus are held to commands that never touch the files selected behind it,
    /// whatever their keys are by now (Keyboard Shortcuts can put Move to Trash on any key).
    private static let menuCommands = AppDelegate.commandsWhileEditing.subtracting(["switchPane"]).union(["zoomIn", "zoomOut", "zoomReset"])
    private static var qaHasKeyboard = false
    static func blocks(_ command: String) -> Bool {
        guard let window = current?.window, window.isVisible, QAHarness.isRunning ? qaHasKeyboard : NSApp.keyWindow === window else { return false }
        return !menuCommands.contains(command)
    }
    /// Runs `body` as if this window had the keyboard: QA never takes it.
    static func qaWithKeyboard<T>(_ body: () -> T) -> T {
        qaHasKeyboard = true
        defer { qaHasKeyboard = false }
        return body()
    }

    @objc func stopSearch() {
        if let token { token.cancel(); updateControls() } else if !applying { close() }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { !applying }
    @objc private func selectAllSets() { selection.tickAll(true); refreshSelection() }
    @objc private func selectNone() { selection.tickAll(false); refreshSelection() }

    private func updateControls() {
        let n = selection.totals
        totals.stringValue = "\(Count.of(n.files, "file", "files")) ticked · \(Format.size(n.bytes, base1000: Theme.settings.sizeUnitBase1000))"
        totals.toolTip = totals.stringValue
        applyButton.title = "Move \(Count.of(n.files, "Copy", "Copies")) to Trash"
        applyButton.setAccessibilityLabel(applyButton.title)
        applyButton.isEnabled = n.files > 0 && !isRunning && !applying
        all.isEnabled = !selection.sets.isEmpty && !isRunning && !applying
        none.isEnabled = all.isEnabled
        stop.title = isRunning ? "Stop" : "Close"
        stop.setAccessibilityLabel(stop.title)
        stop.isEnabled = token.map { !$0.isCancelled } ?? !applying
    }

    private func refreshSelection() { updateControls(); table.reloadData() }
    private func rebuild() {
        rows = []
        for (i, set) in selection.sets.enumerated() {
            rows.append((i, nil))
            for j in set.files.indices { rows.append((i, j)) }
        }
        refreshSelection()
    }

    @objc func apply() {
        // The window the search came from may be closed by now.
        guard applyButton.isEnabled, let browser = browser ?? AppDelegate.shared.activeWindow else { return }
        applying = true
        let gen = generation
        updateControls()
        OperationCenter.shared.trashDuplicates(selection.sets, in: browser) { [weak self] paths in
            guard let self else { return }
            self.applying = false
            guard self.generation == gen else { return self.updateControls() }
            self.selection.removeTrashed(paths)
            self.rebuild()
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let window { AppDelegate.shared.rememberPanelSize("duplicates", window.contentRect(forFrameRect: window.frame).size) }
        if let panel = QLPreviewPanel.sharedPreviewPanelExists() ? QLPreviewPanel.shared() : nil, panel.dataSource === self {
            panel.orderOut(nil)
            panel.dataSource = nil
            panel.delegate = nil
        }
        previewURL = nil
        token?.cancel()
        token = nil
        generation += 1
        selection = DuplicateSelection()
        rows = []
        table.reloadData()
        if let colourObserver { NotificationCenter.default.removeObserver(colourObserver) }
        colourObserver = nil
        Self.current = nil
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    /// A set's line has no path under it.
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        rows[row].file == nil ? Theme.rowHeight + Theme.Space.m : Theme.rowHeight * 2 + Theme.Space.s
    }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { rows[row].file != nil }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = rows[row], set = selection.sets[entry.set]
        let cell = (tableView.makeView(withIdentifier: .init("duplicate"), owner: self) as? DuplicateCell) ?? DuplicateCell()
        cell.identifier = .init("duplicate")
        cell.toggle.tag = row
        cell.toggle.target = self
        cell.toggle.action = #selector(toggleRow(_:))
        cell.toggle.isEnabled = !applying
        if let index = entry.file {
            let file = set.files[index], url = URL(fileURLWithPath: file.path)
            cell.toggle.setButtonType(.radio)
            cell.toggle.title = "Keep"
            cell.toggle.state = set.kept == file.path ? .on : .off
            cell.toggle.setAccessibilityLabel("Keep \(file.path)")
            cell.name.stringValue = url.lastPathComponent.singleLine
            cell.detail.stringValue = url.deletingLastPathComponent().path.abbreviatingHome.singleLine
            cell.detail.toolTip = file.path
            cell.date.stringValue = Format.date(file.modified)
            cell.icon.image = Icons.icon(for: FileItem(name: url.lastPathComponent, parent: url.deletingLastPathComponent().path, kind: .file))
            cell.showsFile = true
            cell.name.font = Theme.listFont()
        } else {
            cell.toggle.setButtonType(.switch)
            cell.toggle.title = ""
            cell.toggle.state = set.ticked ? .on : .off
            cell.toggle.setAccessibilityLabel("Select set \(entry.set + 1) for Trash, keeping \(set.kept)")
            cell.name.stringValue = "\(set.files.count) copies · \(Format.size(set.size, base1000: Theme.settings.sizeUnitBase1000)) each"
            cell.name.font = Theme.listFont(bold: true)
            cell.detail.stringValue = ""
            cell.detail.toolTip = nil
            cell.date.stringValue = ""
            cell.showsFile = false
        }
        cell.detail.font = Theme.ui(.caption)
        cell.date.font = Theme.ui(.caption)
        cell.toggle.font = Theme.ui(.control)
        return cell
    }

    @objc private func toggleRow(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag), !applying else { return }
        let row = rows[sender.tag]
        if let index = row.file { selection.keep(row.set, selection.sets[row.set].files[index].path) }
        else { selection.tick(row.set, sender.state == .on) }
        refreshSet(row.set)
    }

    /// Only the set that changed is drawn again: a reload of everything would take the keyboard off the clicked button.
    private func refreshSet(_ index: Int) {
        updateControls()
        table.enumerateAvailableRowViews { [self] rowView, row in
            guard rows.indices.contains(row), rows[row].set == index, let cell = rowView.view(atColumn: 0) as? DuplicateCell else { return }
            let set = selection.sets[index]
            if let file = rows[row].file { cell.toggle.state = set.kept == set.files[file].path ? .on : .off }
            else {
                cell.toggle.state = set.ticked ? .on : .off
                cell.toggle.setAccessibilityLabel("Select set \(index + 1) for Trash, keeping \(set.kept)")
            }
        }
    }

    /// The row a menu item was made for: the rows may have moved since the menu opened. Else the row double-clicked.
    private final class MenuTarget: NSObject {
        let file: DuplicateFile
        init(_ file: DuplicateFile) { self.file = file }
    }
    private func target(_ sender: Any?) -> DuplicateFile? {
        ((sender as? NSMenuItem)?.representedObject as? MenuTarget)?.file ?? clickedFile
    }
    private var clicked: (set: Int, file: Int)? {
        let row = table.clickedRow
        guard rows.indices.contains(row), let file = rows[row].file else { return nil }
        return (rows[row].set, file)
    }
    private var clickedFile: DuplicateFile? {
        guard let clicked else { return nil }
        return selection.sets[clicked.set].files[clicked.file]
    }
    @objc private func showFile(_ sender: Any?) {
        guard let file = target(sender), let browser = AppDelegate.shared.activeWindow ?? browser else { return }
        browser.activePane.navigate(to: (file.path as NSString).deletingLastPathComponent, select: [file.path])
        if !QAHarness.isRunning { browser.window?.makeKeyAndOrderFront(nil) }
    }
    @objc private func previewCopy(_ sender: Any?) {
        guard let file = target(sender), let panel = QLPreviewPanel.shared() else { return }
        previewURL = URL(fileURLWithPath: file.path) as NSURL
        // Already open for the browser behind: it asks this window for its item from now on.
        window?.makeKey()
        panel.updateController()
        panel.makeKeyAndOrderFront(nil)
        panel.reloadData()
    }
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = self; panel.delegate = self }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = nil; panel.delegate = nil }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURL == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! { previewURL }
    @objc private func keepCopy(_ sender: Any?) {
        guard !applying, let path = target(sender)?.path,
              let index = selection.sets.firstIndex(where: { $0.files.contains { $0.path == path } }) else { return }
        selection.keep(index, path)
        refreshSet(index)
    }
    @objc private func copyPath(_ sender: Any?) {
        guard let file = target(sender) else { return }
        Clipboard.board.clearContents()
        Clipboard.board.setString(file.path, forType: .string)
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let file = clickedFile else { return }
        for (title, action) in [("Show in Filee", #selector(showFile(_:))), ("Quick Look", #selector(previewCopy(_:))),
                                 ("Keep This Copy", #selector(keepCopy(_:))), ("Copy Path", #selector(copyPath(_:)))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = MenuTarget(file)
            item.isEnabled = !applying || title != "Keep This Copy"
            menu.addItem(item)
        }
    }

    /// QA drives the same value changes and buttons as a click does.
    func qaTick(_ index: Int, _ value: Bool) { selection.tick(index, value); refreshSet(index) }
    func qaKeep(_ index: Int, _ path: String) { selection.keep(index, path); refreshSet(index) }
}

/// Menu keys act on the browser window behind. ⌘⌫ here would trash a file the user isn't looking at, so only keys that
/// don't depend on a selection go through to the menu bar, where `DuplicatesWindow.blocks` checks the command itself.
final class DuplicatesRootView: NSView {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard event.type == .keyDown, !event.modifierFlags.isDisjoint(with: [.command, .control]) else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() ?? "" {
        case "w":
            window?.performClose(nil)
            return true
        case "z", "q", ",", "/", "m", "`", "+", "=", "-", "0": return false
        default:
            NSSound.beep()
            return true
        }
    }
}

/// Only visible rows own views; reuse keeps large result tables cheap to scroll.
private final class DuplicateCell: NSTableCellView {
    let toggle = NSButton()
    let icon = NSImageView()
    let name = label("", size: .control, color: Theme.fg)
    let detail = label("", size: .caption)
    let date = label("", size: .caption)
    /// A file's Keep buttons line up; a set's line is its checkbox and title alone.
    private var toggleWidth: NSLayoutConstraint?
    var showsFile = true {
        didSet {
            icon.isHidden = !showsFile
            detail.isHidden = !showsFile
            toggleWidth?.isActive = showsFile
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        icon.skippedByVoiceOver()
        name.lineBreakMode = .byTruncatingMiddle
        detail.lineBreakMode = .byTruncatingMiddle
        date.setContentCompressionResistancePriority(.required, for: .horizontal)
        let text = NSStackView(views: [name, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = Theme.Space.xs
        let row = NSStackView(views: [toggle, icon, text, NSView(), date])
        row.spacing = Theme.Space.s
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        toggleWidth = toggle.widthAnchor.constraint(equalToConstant: Theme.Space.xl * 3)
        toggleWidth?.isActive = true
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.Space.s),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.Space.s),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: Theme.Space.xl),
            icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
        ])
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
