import AppKit
import FileeCore

/// The Size Browser's headings. Its own mouseDown, like the list's SortHeaderView: without one, macOS 27 adds the sideways scroll
/// to the width again and again once an edge is dragged past the pane's (40 pt became 560).
final class SizeHeaderView: NSTableHeaderView {
    override func mouseDown(with event: NSEvent) { super.mouseDown(with: event) }
}

/// The Size Browser's table: keys go to the pane first, → enters a folder, ← goes up.
final class SizeTableView: NSTableView {
    weak var fileDelegate: FileViewDelegate?
    weak var owner: SizeView?
    var activePane = true
    /// The row under the pointer.
    let hover = RowHover()

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        hover.track(self)
    }

    /// AppKit may not ask for the tracking areas of a window that never came to the front.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { hover.track(self) }
    }

    override func didAdd(_ rowView: NSTableRowView, forRow row: Int) {
        super.didAdd(rowView, forRow: row)
        hover.rowsChanged()
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.isDisjoint(with: [.command, .control, .option, .shift]) {
            switch Int(event.keyCode) {
            case 53: if fileDelegate?.fileViewEscape() == true || owner?.cancelWalk() == true { return }
            case 51: if fileDelegate?.fileViewBackspace() == true { return }
            case 124: if owner?.enterSelected() == true { return }
            case 123: fileDelegate?.fileViewGoUp(); return
            case 125, 126, 115, 119, 116, 121: break
            default:
                if let chars = event.characters, let c = chars.unicodeScalars.first,
                   !CharacterSet.controlCharacters.contains(c), c.value < 0xF700,
                   fileDelegate?.fileView(typed: chars) == true { return }
            }
        } else if flags.isDisjoint(with: [.command, .control]), let chars = event.characters, let c = chars.unicodeScalars.first,
                  !CharacterSet.controlCharacters.contains(c), c.value < 0xF700, fileDelegate?.fileView(typed: chars) == true {
            // ⇧ and ⌥ letters filter too, as in the list.
            return
        }
        super.keyDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { fileDelegate?.fileViewBecameFocused() }
        return ok
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let r = row(at: convert(event.locationInWindow, from: nil))
        if r >= 0, !selectedRowIndexes.contains(r) { selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false) }
        return fileDelegate?.fileViewMenu(for: r >= 0 ? owner?.selectedItems ?? [] : [])
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }
}

/// The share of the folder an item takes: a red bar on a grey track.
final class SizeBarCellView: NSTableCellView {
    var fraction: Double = 0 { didSet { needsDisplay = true } }
    var known = true { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let h = max(4, (bounds.height * 0.36).rounded())
        let track = NSRect(x: 4, y: (bounds.height - h) / 2, width: max(0, bounds.width - 8), height: h)
        let r = min(h / 2, Theme.radius(.small))
        let emphasized = backgroundStyle == .emphasized
        (emphasized ? NSColor.white.withAlphaComponent(0.25) : Theme.line).setFill()
        NSBezierPath(roundedRect: track, xRadius: r, yRadius: r).fill()
        guard known, fraction > 0 else { return }
        var fill = track
        fill.size.width = max(h, track.width * CGFloat(min(1, fraction)))
        (emphasized ? NSColor.white : Theme.accent).setFill()
        NSBezierPath(roundedRect: fill, xRadius: r, yRadius: r).fill()
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { needsDisplay = true }
    }
}

/// Size Browser (SPEC 3.5, ⌘6): the folder's items, largest first until a heading is clicked, with their share of the folder.
/// 1 background walk (SizeTree) sizes every folder under the folder it started from: entering a sub-folder
/// or coming back up to that folder needs no new walk. The tree goes when this view goes (another view, pane closed).
/// FSEvents keeps it current: after 1 s of quiet the changed folders are read again and their parents follow.
/// Privacy-guarded folders under the walk's root (`PrivacyFolders`) are skipped; entering one walks it.
final class SizeView: NSObject, FileView, NSTableViewDataSource, NSTableViewDelegate {
    private enum Column: String, CaseIterable {
        case name, bar, size, percent, items
        var title: String {
            switch self {
            case .name: return "Name"
            case .bar: return "Share"
            case .size: return "Size"
            case .percent: return "%"
            case .items: return "Files"
            }
        }
        /// What a click on the heading sorts by: the share and the percent are the size.
        var sortKey: SizeOrder.Key {
            switch self {
            case .name: return .name
            case .bar, .size, .percent: return .size
            case .items: return .files
            }
        }
    }

    private struct Row {
        let item: FileItem
        /// Bytes, -1 while the walk hasn't reached the folder.
        let bytes: Int64
        /// Files inside a folder, -1 for a file or not reached yet.
        let files: Int
    }

    let container = FlippedView()
    let status = label("", size: .body, color: Theme.muted)
    let scroll = NSScrollView()
    let table = SizeTableView()
    private let place = ListPlace()
    weak var delegate: FileViewDelegate?
    private var rows: [Row] = []
    private var dayStart = startOfDay()

    private var tree: SizeTree?
    /// The folder the running walk started from, nil when none runs.
    private var walkingRoot: String?
    private var walkToken: CancelToken?
    private var generation = 0
    private var folder = ""
    private var frameObserver: NSObjectProtocol?

    /// FSEvents over the tree's root: changed folders wait here for 1 s of quiet, or for the walk to end.
    private var watchID: UUID?
    private var watchedRoot = ""
    private var canonicalRoot = ""
    private var pendingChanges = Set<String>()
    private var pendingAll = false
    private var quiet: DispatchWorkItem?
    /// Seconds without a change on disk before the changed folders are read again.
    private static let quietTime: TimeInterval = 1
    private var refreshToken: CancelToken?
    /// The skip settings the tree was walked with: a change in Settings walks again.
    private var skipKey = SizeView.currentSkipKey
    /// For QA: how long the last walk took, and how many FSEvents refreshes were applied.
    private(set) var lastWalkMs = 0.0
    private(set) var refreshCount = 0
    /// For QA: Size Browsers alive. Leaving the view must drop it, and its tree with it (SPEC 3.5).
    private(set) static var alive = 0
    /// Selecting the same rows again after a reload: not a new selection for the pane.
    private var reselecting = false
    /// Largest first, until a heading is clicked. It lasts from folder to folder, and goes with the view.
    private var order = SizeOrder()
    /// The rows of `model.visible` by name, while they are sorted that way: a walk's updates don't change the names.
    private var byName: [Int]?

    init(delegate: FileViewDelegate) {
        self.delegate = delegate
        super.init()
        Self.alive += 1
        table.fileDelegate = delegate
        table.owner = self
        table.dataSource = self
        table.setAccessibilityLabel("Files by size")
        table.delegate = self
        let headings = SizeHeaderView()
        headings.setAccessibilityElement(true)
        headings.setAccessibilityLabel("Column headings")
        table.headerView = headings
        table.allowsMultipleSelection = true
        table.allowsTypeSelect = false
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = Theme.bg
        table.gridStyleMask = []
        table.intercellSpacing = NSSize(width: 8, height: 0)
        // `fit()` shares out the width: AppKit's own way gave Name all that was left, so its edge couldn't be dragged.
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.style = .plain
        table.selectionHighlightStyle = .regular
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: false)
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        for c in Column.allCases {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(c.rawValue))
            col.title = c.title
            col.minWidth = 40
            col.resizingMask = .userResizingMask
            // The first click: names from A, everything else from the largest.
            col.sortDescriptorPrototype = NSSortDescriptor(key: c.rawValue, ascending: c == .name)
            col.headerToolTip = "Click to sort"
            if c != .name && c != .bar { col.headerCell.alignment = .right }
            table.addTableColumn(col)
        }
        table.sortDescriptors = [NSSortDescriptor(key: Column.size.rawValue, ascending: order.ascending)]
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.bg
        scroll.borderType = .noBorder
        status.lineBreakMode = .byTruncatingTail
        container.addSubview(status)
        container.addSubview(scroll)
        container.postsFrameChangedNotifications = true
        frameObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: container, queue: .main) { [weak self] _ in
            self?.layout()
        }
        styleChanged()
    }

    deinit {
        Self.alive -= 1
        walkToken?.cancel()
        refreshToken?.cancel()
        quiet?.cancel()
        FolderWatch.shared.unsubscribe(watchID)
        if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
    }

    var root: NSView { container }
    var focusTarget: NSView { table }
    private var model: FolderModel? { delegate?.folderModel }

    private func layout() {
        let b = container.bounds
        let h = ceil(status.intrinsicContentSize.height) + 2 * Theme.Space.xs
        status.frame = NSRect(x: Theme.Space.m, y: Theme.Space.xs, width: max(0, b.width - 2 * Theme.Space.m), height: h - 2 * Theme.Space.xs)
        scroll.frame = NSRect(x: 0, y: h, width: b.width, height: max(0, b.height - h))
        fit()
    }

    // MARK: Columns

    /// What the columns were last fitted to: another folder or another text size fits them again.
    private struct FitKey: Equatable {
        let folder: String
        let font: NSFont
    }
    private var fittedFor: FitKey?
    /// The widths as `fit()` left them. A column that has another one now was dragged.
    private var fitted: [CGFloat] = []

    /// The name takes what the others leave, down to the list's narrowest; the share gives way before that. A column that
    /// was dragged ends this for the folder: all of them stay as they are.
    private func fit() {
        let font = Theme.listFont(), key = FitKey(folder: folder, font: font)
        guard fittedFor != key || fitted == table.tableColumns.map(\.width) else { return }
        var widths: [Column: CGFloat] = [
            .size: textWidth("999.9 MB", font: font) + 16,
            .percent: textWidth("100.0 %", font: font) + 16,
            .items: textWidth("9,999,999", font: font) + 16,
        ]
        let gaps = CGFloat(table.tableColumns.count) * table.intercellSpacing.width
        let room = scroll.contentSize.width - gaps - widths.values.reduce(0, +)
        let least = CGFloat(ColumnFit.minName(text: Double(Theme.listSize)))
        let bar = min(140, max(60, (room - least).rounded(.down)))
        widths[.bar] = bar
        widths[.name] = max(least, (room - bar).rounded(.down))
        for col in table.tableColumns {
            guard let c = Column(rawValue: col.identifier.rawValue), let w = widths[c], col.width != w else { continue }
            col.width = w
        }
        fittedFor = key
        fitted = table.tableColumns.map(\.width)
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let sort = tableView.sortDescriptors.first, let c = sort.key.flatMap(Column.init(rawValue:)) else { return }
        // Share, Size and % are the same order: only the arrow moves.
        let new = SizeOrder(c.sortKey, ascending: sort.ascending)
        table.sizeHeadings()
        guard new != order else { return }
        order = new
        place.forget()
        refreshRows()
    }

    // MARK: Walk

    /// Starts a walk unless the folder is inside the tree, or inside the walk that runs.
    /// A skipped folder is in the tree without sizes: entering it walks it.
    private func ensureWalk(for path: String) {
        if let t = tree, let n = t.node(at: path), t.nodes[n].state == .skipped { return startWalk(path) }
        if let w = walkingRoot, path == w || path.hasPrefix(w == "/" ? "/" : w + "/") {
            // The walk that runs may not have reached the folder yet: if it or a folder above it is skipped, the
            // walk won't size it, so it gets its own.
            let skip = Self.skipper(root: w)
            var p = path
            while p.count > w.count {
                if skip(p) { return startWalk(path) }
                p = (p as NSString).deletingLastPathComponent
            }
            return
        }
        if walkingRoot == nil, let t = tree, t.node(at: path) != nil { return }
        startWalk(path)
    }

    /// What a walk leaves out (Settings > Tools and keys > Size Browser): the privacy folders, Filee's own container
    /// excepted, and the folders Nic listed.
    private static func skipper(root: String) -> (String) -> Bool {
        PrivacyFolders.skipper(privacy: Theme.settings.sizeSkipPrivateFolders, ownContainers: [Bundle.main.bundleIdentifier ?? ""],
                               extra: Theme.settings.sizeSkipFolders, root: root)
    }

    private static var currentSkipKey: String {
        "\(Theme.settings.sizeSkipPrivateFolders)|" + Theme.settings.sizeSkipFolders.joined(separator: "\u{0}")
    }

    private func startWalk(_ path: String) {
        walkToken?.cancel()
        refreshToken?.cancel()
        refreshToken = nil
        generation += 1
        let gen = generation
        let token = CancelToken()
        walkToken = token
        walkingRoot = path
        tree = nil
        skipKey = Self.currentSkipKey
        watch(path)
        let skip = Self.skipper(root: path)
        let started = Profile.now
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = SizeTree.build(path, skip: skip, cancelled: { token.isCancelled }, progress: { snapshot in
                DispatchQueue.main.async { self?.walkUpdated(snapshot, gen: gen, done: false) }
            })
            let ms = (Profile.now - started) * 1000
            DispatchQueue.main.async {
                Profile.mark("size walk \(result.nodes.count) folders", started)
                self?.lastWalkMs = ms
                self?.walkUpdated(result, gen: gen, done: true)
            }
        }
        refreshRows()
    }

    /// A new skip list: walks the tree's root again.
    func rewalk() {
        guard let root = walkingRoot ?? tree?.root else { return }
        startWalk(root)
    }

    // MARK: Changes on disk

    /// Watches the walk's root for its whole life: changes during the walk wait for its end.
    private func watch(_ root: String) {
        pendingChanges.removeAll()
        pendingAll = false
        quiet?.cancel()
        guard root != watchedRoot || watchID == nil else { return }
        FolderWatch.shared.unsubscribe(watchID)
        watchedRoot = root
        canonicalRoot = canonicalPath(root)
        guard !ArchiveCache.shared.isInside(root) else { watchID = nil; return }
        watchID = FolderWatch.shared.subscribeTree(root) { [weak self] changed, all in self?.diskChanged(changed, all: all) }
    }

    /// FSEvents reports canonical paths (/private/var); the tree holds the path the pane shows.
    private func treePath(_ canonical: String) -> String {
        guard canonicalRoot != watchedRoot, canonical.hasPrefix(canonicalRoot) else { return canonical }
        return watchedRoot + canonical.dropFirst(canonicalRoot.count)
    }

    private func diskChanged(_ changed: [String], all: Bool) {
        if all { pendingAll = true }
        for c in changed { pendingChanges.insert(treePath(c)) }
        quiet?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.applyChanges() }
        quiet = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.quietTime, execute: work)
    }

    /// After 1 s of quiet: reads the changed folders again in the background. A walk or a refresh that still runs
    /// keeps them for its end.
    private func applyChanges() {
        guard walkingRoot == nil, refreshToken == nil, let t = tree else { return }
        if pendingAll { return startWalk(t.root) }
        guard !pendingChanges.isEmpty else { return }
        let changed = Array(pendingChanges)
        pendingChanges.removeAll()
        let gen = generation
        let token = CancelToken()
        refreshToken = token
        let skip = Self.skipper(root: t.root)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let fresh = t.refreshed(changed, skip: skip, cancelled: { token.isCancelled })
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                self.refreshToken = nil
                if let fresh {
                    self.tree = fresh
                    self.refreshCount += 1
                    self.refreshRows()
                }
                if !self.pendingChanges.isEmpty || self.pendingAll { self.applyChanges() }
            }
        }
    }

    private func walkUpdated(_ t: SizeTree, gen: Int, done: Bool) {
        guard gen == generation else { return }
        tree = t
        if done {
            walkingRoot = nil
            walkToken = nil
        }
        refreshRows()
        // Changes that came during the walk: a folder read before them needs another look.
        if done, !pendingChanges.isEmpty || pendingAll { applyChanges() }
    }

    /// Esc with no filter: stops a running walk and keeps the totals so far.
    func cancelWalk() -> Bool {
        guard let token = walkToken else { return false }
        token.cancel()
        return true
    }

    // MARK: Rows

    func modelChanged(reloaded: Bool) {
        guard let model else { return }
        if model.path != folder {
            folder = model.path
            dayStart = startOfDay()
        }
        byName = nil
        ensureWalk(for: model.path)
        refreshRows()
    }

    /// Rows from the listing (filter and hidden files applied), sizes from the tree, in `order`.
    private func refreshRows() {
        guard let model else { return }
        let selected = selectedItems.map(\.path)
        var sizes: [String: DirectoryLister.Usage] = [:]
        var total: Int64 = -1
        if let t = tree, let n = t.node(at: model.path) {
            total = t.nodes[n].total.bytes
            // 1 pass over the folder's children: a lookup per row would scan the siblings each time.
            for c in t.children(of: n) where t.nodes[c].state != .skipped { sizes[t.nodes[c].name] = t.nodes[c].total }
        }
        rows = model.visible.map { item in
            if item.kind == .directory {
                let u = sizes[item.name]
                return Row(item: item, bytes: u?.bytes ?? -1, files: u?.files ?? -1)
            }
            return Row(item: item, bytes: max(0, item.size), files: -1)
        }
        rows = sorted(rows)
        if total < 0 { total = rows.reduce(0) { $0 + max(0, $1.bytes) } }
        folderTotal = total
        table.reloadData()
        if !selected.isEmpty {
            // Every walk update reloads the rows: telling the pane each time would redo the status bar, the preview and
            // live.json for the same selection (50,000 paths after Select All in the worst suite).
            reselecting = true
            select(paths: selected, scroll: false)
            reselecting = false
            if selectedItems.count != selected.count { delegate?.fileViewSelectionChanged() }
        }
        updateStatus()
        // Another folder, or a scroll bar that takes room now.
        fit()
        delegate?.fileViewRowsChanged()
    }

    private func sorted(_ unsorted: [Row]) -> [Row] {
        guard order.key == .name else {
            byName = nil
            return order.indices(bytes: unsorted.map(\.bytes), files: unsorted.map(\.files), names: unsorted.map(\.item.name)).map { unsorted[$0] }
        }
        if byName?.count != unsorted.count { byName = SizeOrder.byName(unsorted.map(\.item.name)) }
        let names = byName ?? []
        return (order.ascending ? names : names.reversed()).map { unsorted[$0] }
    }

    private var folderTotal: Int64 = 0

    /// For QA: the rows in order, and whether a walk runs.
    var rowNames: [String] { rows.map(\.item.name) }
    var isWalking: Bool { walkingRoot != nil }
    /// A walk or an FSEvents refresh runs, or changes wait for one.
    var isBusy: Bool { walkingRoot != nil || refreshToken != nil || !pendingChanges.isEmpty || pendingAll }
    var skippedCount: Int { tree?.skipped ?? 0 }
    var statusText: String { status.stringValue }

    private func updateStatus() {
        let unit = Theme.settings.sizeUnitBase1000
        guard let model else { return }
        var text: String
        if let t = tree, let n = t.node(at: model.path) {
            let u = t.nodes[n].total
            text = "\(Format.size(u.bytes, base1000: unit)) in \(Count.of(u.files, "file", "files")), \(Count.of(u.folders, "folder", "folders"))"
            if t.unreadable > 0 { text += " · \(Count.of(t.unreadable, "folder", "folders")) unreadable" }
            if t.skipped > 0 { text += " · \(Count.of(t.skipped, "folder", "folders")) skipped (open one to size it)" }
        } else {
            text = "Sizing…"
        }
        if walkingRoot != nil { text = "Sizing… " + (tree == nil ? "" : text + " so far") + "  (Esc stops)" }
        else if tree?.complete == false { text += " · stopped, totals so far" }
        status.stringValue = text
    }

    @objc private func doubleClicked() {
        let r = table.clickedRow
        guard r >= 0, r < rows.count else { return }
        delegate?.fileView(open: rows[r].item)
    }

    /// → on 1 selected folder: go into it. The tree already has its sizes.
    func enterSelected() -> Bool {
        let items = selectedItems
        guard items.count == 1, items[0].isFolder else { return false }
        delegate?.fileView(open: items[0])
        return true
    }

    // MARK: Data source

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rv = FileRowView.reused(in: tableView)
        rv.allowGlow = false
        rv.activePane = table.activePane
        if row < rows.count {
            let r = rows[row]
            rv.words = { [weak self] in
                let total = self?.folderTotal ?? 0
                let share = r.bytes >= 0 && total > 0 ? [String(format: "%.1f %% of the folder", Double(r.bytes) * 100 / Double(total))] : []
                return RowWords.of(r.item, size: r.bytes, owner: nil, more: share)
            }
        }
        return rv
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < rows.count, let id = tableColumn?.identifier.rawValue, let c = Column(rawValue: id) else { return nil }
        let r = rows[row]
        let unit = Theme.settings.sizeUnitBase1000
        switch c {
        case .name:
            let cell = (tableView.makeView(withIdentifier: .init("name"), owner: nil) as? NameCellView) ?? {
                let v = NameCellView()
                v.identifier = .init("name")
                return v
            }()
            cell.name.stringValue = r.item.name.singleLine
            cell.name.font = Theme.listFont(bold: r.item.isFolder, italic: r.item.kind == .symlink)
            cell.icon.image = Icons.icon(for: r.item)
            cell.icon.alphaValue = r.item.isHidden ? 0.5 : 1
            cell.dot.isHidden = !(Theme.settings.newTodayMarker && r.item.isNew(since: dayStart))
            return cell
        case .bar:
            let cell = (tableView.makeView(withIdentifier: .init("bar"), owner: nil) as? SizeBarCellView) ?? {
                let v = SizeBarCellView()
                v.identifier = .init("bar")
                return v
            }()
            cell.known = r.bytes >= 0
            cell.fraction = folderTotal > 0 && r.bytes > 0 ? Double(r.bytes) / Double(folderTotal) : 0
            return cell
        case .size, .percent, .items:
            let cell = (tableView.makeView(withIdentifier: .init("text"), owner: nil) as? TextCellView) ?? {
                let v = TextCellView()
                v.identifier = .init("text")
                return v
            }()
            cell.alignRight = true
            cell.text.font = Theme.listFont()
            switch c {
            case .size: cell.text.stringValue = r.bytes >= 0 ? Format.size(r.bytes, base1000: unit) : "--"
            case .percent:
                cell.text.stringValue = r.bytes >= 0 && folderTotal > 0
                    ? String(format: "%.1f %%", Double(r.bytes) * 100 / Double(folderTotal)) : ""
            default: cell.text.stringValue = r.files >= 0 ? r.files.formatted() : ""
            }
            cell.needsLayout = true
            return cell
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !reselecting else { return }
        delegate?.fileViewSelectionChanged()
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard row < rows.count else { return nil }
        let item = rows[row].item
        let archive = ArchiveCache.shared.isInside(item.path)
        tableView.setDraggingSourceOperationMask(archive ? .copy : [.copy, .move, .link], forLocal: false)
        tableView.setDraggingSourceOperationMask(archive ? .copy : [.copy, .move], forLocal: true)
        return item.url as NSURL
    }

    // MARK: FileView

    var selectedItems: [FileItem] { table.selectedRowIndexes.compactMap { $0 < rows.count ? rows[$0].item : nil } }
    var hasSelection: Bool { !table.selectedRowIndexes.isEmpty }

    func comparisonRows(in model: FolderModel, marks: [String: PaneCompare.Mark]) -> DifferenceMap {
        DifferenceMap(rowCount: rows.count, items: rows.enumerated().map {
            .init(name: $0.element.item.name, row: $0.offset, mark: marks[$0.element.item.name])
        })
    }

    func leaveScrollBarRoom(_ width: CGFloat) { scroll.leaveScrollBarRoom(width) }

    @discardableResult func reveal(path: String, select: Bool) -> Bool {
        guard let row = rows.firstIndex(where: { $0.item.path == path }) else { return false }
        if select { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        scroll.revealFileRect(table.rect(ofRow: row))
        return true
    }

    func select(paths: [String], scroll: Bool) {
        let wanted = Set(paths)
        let set = IndexSet(rows.indices.filter { wanted.contains(rows[$0].item.path) })
        table.selectRowIndexes(set, byExtendingSelection: false)
        if scroll, let first = set.first { table.scrollRowToVisible(first) }
    }

    func selectVisible(_ index: Int) {
        guard let model, index >= 0, index < model.visible.count else { return }
        select(paths: [model.visible[index].path], scroll: true)
    }

    func selectLast() {
        guard !rows.isEmpty else { return }
        table.selectRowIndexes(IndexSet(integer: rows.count - 1), byExtendingSelection: false)
        table.scrollRowToVisible(rows.count - 1)
    }

    var targetFolder: String { model?.path ?? folder }

    func beginInlineRename() -> Bool { false }

    func styleChanged() {
        // New skip settings: the tree was walked without them.
        if skipKey != Self.currentSkipKey, walkingRoot != nil || tree != nil { rewalk() }
        table.rowHeight = Theme.rowHeight
        table.sizeHeadings()
        table.backgroundColor = Theme.bg
        scroll.backgroundColor = Theme.bg
        status.font = Theme.listFont(size: max(11, Theme.listSize - 1))
        table.reloadData()
        layout()
    }

    func sizeChanged(_ layout: () -> Void) {
        let selected = selectedItems.map(\.path)
        place.keep(in: table) {
            layout()
            styleChanged()
            if !selected.isEmpty { select(paths: selected, scroll: false) }
        }
    }

    func activeChanged(_ active: Bool) {
        table.activePane = active
        table.enumerateAvailableRowViews { rv, _ in
            (rv as? FileRowView)?.activePane = active
            rv.needsDisplay = true
            for i in 0..<rv.numberOfColumns { (rv.view(atColumn: i) as? NSTableCellView)?.backgroundStyle = rv.interiorBackgroundStyle }
        }
    }

    func screenFrame(of path: String) -> NSRect? {
        guard let r = rows.firstIndex(where: { $0.item.path == path }),
              let cell = table.view(atColumn: 0, row: r, makeIfNecessary: false) as? NameCellView,
              let window = table.window else { return nil }
        return window.convertToScreen(cell.convert(cell.icon.frame, to: nil))
    }

    func expandSelected(_ expand: Bool) -> Bool { false }
    func expandAll(_ expand: Bool) -> Bool { false }
}
