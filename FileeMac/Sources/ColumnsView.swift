import AppKit
import FileeCore

/// 1 column's table: keys go to the columns view first.
final class ColumnTableView: NSTableView, NSSpringLoadingDestination {
    weak var owner: ColumnsView?
    var column = 0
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
        if owner?.handleKey(event, from: self) == true { return }
        super.keyDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { owner?.focusChanged(to: column) }
        return ok
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        var r = row(at: p)
        // A grey row (item 22) is empty space.
        if owner?.isFile(column: column, row: r) != true { r = -1 }
        if r >= 0, !selectedRowIndexes.contains(r) { selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false) }
        window?.makeFirstResponder(self)
        return owner?.menu(column: column, clickedRow: r)
    }

    // MARK: Spring-loaded folders (Settings > Browsing). No delay to set: AppKit follows the
    // system's own Accessibility > Pointer Control spring-loading delay, the one Finder uses too.

    private func springLoadRow(_ draggingInfo: NSDraggingInfo) -> Int? {
        let p = convert(draggingInfo.draggingLocation, from: nil)
        let r = row(at: p)
        guard r >= 0, owner?.springLoadFolder(column: column, row: r) != nil else { return nil }
        return r
    }

    /// The whole table is 1 spring-loading destination covering every row, so AppKit's own hover
    /// timer doesn't restart on its own when the drag slides from one row onto another — this view
    /// has to notice the target changed and tell AppKit to restart it.
    private var lastSpringLoadRow: Int?
    private let springCue = SpringCue()

    func springLoadingEntered(_ draggingInfo: NSDraggingInfo) -> NSSpringLoadingOptions {
        let row = springLoadRow(draggingInfo)
        lastSpringLoadRow = row
        guard Theme.settings.springLoadedFolders, row != nil else { return .disabled }
        return .enabled
    }

    func springLoadingUpdated(_ draggingInfo: NSDraggingInfo) -> NSSpringLoadingOptions {
        guard Theme.settings.springLoadedFolders else { return .disabled }
        guard let row = springLoadRow(draggingInfo) else {
            lastSpringLoadRow = nil
            return .disabled
        }
        guard row == lastSpringLoadRow else {
            // A different row than the one AppKit has been timing: disable for this update so it
            // restarts the hover delay from scratch.
            lastSpringLoadRow = row
            return .disabled
        }
        return .enabled
    }

    func springLoadingExited(_ draggingInfo: NSDraggingInfo) {
        lastSpringLoadRow = nil
        springCue.hide()
    }

    func springLoadingActivated(_ activated: Bool, draggingInfo: NSDraggingInfo) {
        springCue.hide()
        guard activated, let r = springLoadRow(draggingInfo) else { return }
        owner?.springLoadActivate(column: column, row: r)
    }

    func springLoadingHighlightChanged(_ draggingInfo: NSDraggingInfo) {
        let r = springLoadRow(draggingInfo).map { rect(ofRow: $0) }
        springCue.show(in: self, rect: r, highlight: draggingInfo.springLoadingHighlight)
    }
}

/// Miller columns (⌘4). Column 0 shows the pane's folder; a selected folder opens the next column.
/// Every column is as wide as its longest name (SPEC 3.3).
final class ColumnsView: NSObject, FileView, NSTableViewDataSource, NSTableViewDelegate {
    final class Column {
        let folder: String
        var items: [FileItem] { didSet { longest = nil } }
        /// The 120 longest names, for the column's width: found once, whatever the text size.
        var longest: [FileItem]?
        let place = ListPlace()
        let scroll = NSScrollView()
        let table = ColumnTableView()
        var watchID: UUID?
        /// Finds what arrives in a deeper column (item 31); column 0 is the pane's folder.
        var listing = NestedListing()
        let load: SubfolderLoad
        /// Its slow drive hasn't answered yet: grey rows stand for its files.
        var waits: Bool { load.isLoading && items.isEmpty }
        var width: CGFloat = 220
        /// Measured while the folder was still listing.
        var provisional = false
        init(folder: String, items: [FileItem], load: SubfolderLoad) {
            self.folder = folder
            self.load = load
            self.items = items
        }
    }

    /// For the columns opened later (`leaveScrollBarRoom`).
    private var scrollBarRoom: CGFloat = 0
    let scroll = NSScrollView()
    let strip = FlippedView()
    weak var delegate: FileViewDelegate?
    private var columns: [Column] = []
    private var focused = 0
    private var dayStart = startOfDay()
    private var activePane = true
    private var updating = false
    /// The grey rows after the 1st column's files, while a slow folder lists (item 22).
    private var placeholders = 0
    var qaPlaceholders: Int { columns.indices.reduce(0) { $0 + greyRows($1) } }

    private static let greyRowsOfAColumn = 3
    private func greyRows(_ column: Int) -> Int { column == 0 ? placeholders : columns[column].waits ? Self.greyRowsOfAColumn : 0 }

    func isFile(column: Int, row: Int) -> Bool { columns.indices.contains(column) && columns[column].items.indices.contains(row) }

    init(delegate: FileViewDelegate) {
        self.delegate = delegate
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(rowProgressChanged), name: RowProgress.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(cloudChanged(_:)), name: CloudStatusCache.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(cloudChanged(_:)), name: CompareMarks.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(gitChanged), name: GitCenter.changed, object: nil)
        scroll.documentView = strip
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.bg
        scroll.borderType = .noBorder
        scroll.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: scroll, queue: .main) { [weak self] _ in
            self?.layoutColumns()
        }
    }

    var root: NSView { scroll }
    /// The files of the column with the keyboard: what Invert Selection turns round.
    var focusedItems: [FileItem] { columns.indices.contains(focused) ? columns[focused].items : [] }
    var focusTarget: NSView { columns.indices.contains(focused) ? columns[focused].table : scroll }

    // MARK: Model

    func modelChanged(reloaded: Bool) {
        guard let model = delegate?.folderModel else { return }
        if reloaded { dayStart = startOfDay() }
        let keepPath = selectedItems.map(\.path)
        let fitting = Int((scroll.contentSize.height / max(1, Theme.rowHeight)).rounded(.up))
        placeholders = model.loading == .slow ? SlowFolder.placeholders(rows: model.visible.count, fitting: fitting) : 0
        if columns.first?.folder != model.path {
            clear()
            makeColumn(folder: model.path, items: model.visible).provisional = model.loading != .no
            focused = 0
        } else {
            // The reload forgets the selection: with the keyboard in a deeper column nothing else puts it back, and the
            // folder that column shows would lose its highlight here.
            let open = columns.count > 1 ? columns[1].folder : nil
            columns[0].items = model.visible
            columns[0].table.reloadData()
            if focused != 0, let open { reselect(columns[0], [open]) }
            // As wide as the names that have arrived, while a slow folder lists and when it's done.
            if columns[0].provisional || placeholders > 0 { columns[0].width = measure(columns[0]) }
            columns[0].provisional = placeholders > 0
            // Deeper columns: their folders may be gone. Not at each update of a slow folder.
            if model.loading == .no { refreshDeeper() }
        }
        layoutColumns()
        if !model.query.isEmpty, let best = model.bestMatch {
            selectVisible(best)
        } else if !keepPath.isEmpty, focused == 0 {
            select(paths: keepPath, scroll: false)
        }
    }

    private func clear() {
        for c in columns {
            FolderWatch.shared.unsubscribe(c.watchID)
            c.scroll.removeFromSuperview()
        }
        columns = []
    }

    /// Builds a column and appends it (the data source finds it by index, so it must be in `columns` first).
    @discardableResult
    private func makeColumn(folder: String, items: [FileItem], load: SubfolderLoad = SubfolderLoad()) -> Column {
        let c = Column(folder: folder, items: items, load: load)
        let col = NSTableColumn(identifier: .init("name"))
        c.table.addTableColumn(col)
        c.table.headerView = nil
        c.table.owner = self
        c.table.column = columns.count
        c.table.dataSource = self
        c.table.setAccessibilityLabel((c.folder as NSString).lastPathComponent.singleLine)
        c.table.delegate = self
        c.table.rowHeight = Theme.rowHeight
        c.table.intercellSpacing = .zero
        c.table.allowsMultipleSelection = true
        c.table.allowsTypeSelect = false
        c.table.backgroundColor = Theme.bg
        c.table.style = .plain
        c.table.target = self
        c.table.doubleAction = #selector(doubleClicked(_:))
        c.table.registerForDraggedTypes([.fileURL])
        c.table.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: false)
        c.table.activePane = activePane
        c.scroll.documentView = c.table
        c.scroll.hasVerticalScroller = true
        c.scroll.autohidesScrollers = true
        c.scroll.leaveScrollBarRoom(scrollBarRoom)
        c.scroll.borderType = .noBorder
        c.scroll.drawsBackground = true
        c.scroll.backgroundColor = Theme.bg
        strip.addSubview(c.scroll)
        if columns.count > 0, !ArchiveCache.shared.isInsideResolved(folder) {
            // Column 0 follows the pane's model, which watches its folder already.
            c.watchID = FolderWatch.shared.subscribe(folder) { [weak self, weak c] in
                guard let self, let c else { return }
                self.reloadColumn(c)
            }
        }
        c.width = measure(c)
        columns.append(c)
        c.table.reloadData()
        return c
    }

    private func reloadColumn(_ c: Column) {
        if let listed = list(c.folder, by: c.load) { show(listed, in: c) }
    }

    /// Lists a deeper column's folder. Nil: its disk is slow, the column gets the files when they come.
    private func list(_ folder: String, by load: SubfolderLoad) -> SubfolderLoad.Result? {
        guard let delegate else { return .init() }
        return delegate.listing(of: folder, by: load) { [weak self] late in
            guard let self, let c = self.columns.first(where: { $0.load === load }) else { return }
            self.show(late, in: c)
        }
    }

    private func show(_ listed: SubfolderLoad.Result, in c: Column) {
        guard let model = delegate?.folderModel, let i = columns.firstIndex(where: { $0 === c }), i > 0 else { return }
        // A folder that vanished closes its column and those after it.
        if listed.gone {
            truncate(after: i - 1)
            layoutColumns()
            return
        }
        let selected = c.table.selectedRowIndexes.compactMap { $0 < c.items.count ? c.items[$0].path : nil }
        // → went into it before its files came: the 1st one is selected now, as it is in a folder that lists at once.
        let entered = c.items.isEmpty && i == focused && i == columns.count - 1 && c.table.window?.firstResponder === c.table
        c.listing.update(listed.items, folder: c.folder)
        c.items = sorted(listed.items, model: model, folder: c.folder)
        c.table.reloadData()
        reselect(c, selected)
        c.width = measure(c)
        layoutColumns()
        if entered, !c.items.isEmpty { c.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
    }

    private func refreshDeeper() {
        // One that closes takes those after it along.
        for c in columns.dropFirst() where columns.contains(where: { $0 === c }) { reloadColumn(c) }
    }

    /// A column's items in its own folder's sort (roadmap item 39): Downloads newest first even as the 3rd column.
    /// The pane's folder (the 1st column) uses the pane's sort, which Sort By changes.
    private func sorted(_ items: [FileItem], model: FolderModel, folder: String) -> [FileItem] {
        let own = folder == model.path || model.isSearch ? model.sort : AppDelegate.shared.sort(for: folder).order
        return FolderModel.sortItems(items.filter { (model.showHidden || !$0.isHidden) && model.types.matches($0) },
                                     order: own, sizes: model.folderSizes)
    }

    /// QA: each column's folder and its names in order.
    var qaColumns: [[String: Any]] { columns.map { ["folder": $0.folder, "names": $0.items.map(\.name)] } }

    /// QA: the selected names of each column.
    var qaSelected: [[String]] {
        columns.map { c in c.table.selectedRowIndexes.filter { $0 < c.items.count }.map { c.items[$0].name } }
    }

    /// QA: each column's table, for the row under the pointer.
    var qaTables: [ColumnTableView] { columns.map(\.table) }

    private func reselect(_ c: Column, _ paths: [String]) {
        let set = Set(paths)
        let rows = IndexSet(c.items.indices.filter { set.contains(c.items[$0].path) })
        updating = true
        c.table.selectRowIndexes(rows, byExtendingSelection: false)
        updating = false
    }

    private func measure(_ c: Column) -> CGFloat {
        let bold = Theme.listFont(bold: true), regular = Theme.listFont()
        let longest = c.longest ?? c.items.map { ($0, $0.name.count) }.sorted { $0.1 > $1.1 }.prefix(120).map(\.0)
        c.longest = longest
        var w: CGFloat = placeholders > 0 && columns.first.map { $0 === c } ?? true ? 240 : 140
        let owner = CompareMarks.owner(of: delegate), cloud = CloudStatusCache.shared.showsBadges(in: c.folder) ? 1 : 0
        for it in longest {
            let badges = cloud + (CompareMarks.hasBadge(it.path, owner: owner) ? 1 : 0) + (GitCenter.shared.mark(for: it) == nil ? 0 : 1)
            w = max(w, textWidth(it.name, font: it.isFolder ? bold : regular) + NameCellView.badgeRoom(badges))
        }
        // The widest a column gets grows with larger text, as the list's names do.
        return min(520 * max(1, Theme.listSize / 14), ceil(w + NameCellView.iconX + Theme.listIcon + NameCellView.iconGap + 28))
    }

    private var separators: [ColorView] = []

    private func layoutColumns() {
        var x: CGFloat = 0
        let h = scroll.contentSize.height
        while separators.count < columns.count {
            let sep = ColorView(Theme.line)
            strip.addSubview(sep)
            separators.append(sep)
        }
        for (i, sep) in separators.enumerated() { sep.isHidden = i >= columns.count }
        for (i, c) in columns.enumerated() {
            c.table.column = i
            c.scroll.frame = NSRect(x: x, y: 0, width: c.width, height: h)
            c.table.tableColumns.first?.width = c.width - 2
            separators[i].frame = NSRect(x: x + c.width, y: 0, width: 1, height: h)
            x += c.width + 1
        }
        strip.frame = NSRect(x: 0, y: 0, width: max(x, scroll.contentSize.width), height: h)
        strip.needsDisplay = true
        if let last = columns.last {
            strip.scrollToVisible(last.scroll.frame)
        }
    }

    private func truncate(after index: Int) {
        let hadKeys = columns.indices.contains(focused) && columns[focused].table.window?.firstResponder === columns[focused].table
        while columns.count > index + 1 {
            let c = columns.removeLast()
            FolderWatch.shared.unsubscribe(c.watchID)
            c.scroll.removeFromSuperview()
        }
        // The column with the keys closed (its folder was deleted or renamed): the last one left has them now.
        guard focused >= columns.count, let last = columns.last else { return }
        focused = columns.count - 1
        if hadKeys { last.table.window?.makeFirstResponder(last.table) }
        refreshSelectionStyle()
        delegate?.fileViewSelectionChanged()
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int {
        guard let t = tableView as? ColumnTableView, t.column < columns.count else { return 0 }
        return columns[t.column].items.count + greyRows(t.column)
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        if let t = tableView as? ColumnTableView, !isFile(column: t.column, row: row) { return PlaceholderRowView() }
        let rv = FileRowView.reused(in: tableView)
        rv.activePane = activePane && (tableView as? ColumnTableView)?.column == focused
        rv.canStartGlow = delegate?.folderModel.isSearch != true
        if let t = tableView as? ColumnTableView, t.column < columns.count, row < columns[t.column].items.count {
            let it = columns[t.column].items[row]
            rv.path = it.path
            rv.words = { [weak self] in
                RowWords.of(it, size: self?.delegate?.folderModel.size(of: it) ?? -1, owner: CompareMarks.owner(of: self?.delegate))
            }
        }
        return rv
    }

    /// A grey row is never selected.
    func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        guard let t = tableView as? ColumnTableView, t.column < columns.count, greyRows(t.column) > 0 else { return proposed }
        let files = proposed.filteredIndexSet { isFile(column: t.column, row: $0) }
        // An arrow key past the last file stays on it.
        return files.isEmpty && !proposed.isEmpty ? tableView.selectedRowIndexes : files
    }

    /// Calm motion: the dragged rows lift away while the drag lasts.
    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        for i in rowIndexes { (tableView.rowView(atRow: i, makeIfNecessary: false) as? FileRowView)?.setLifted(true) }
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        tableView.enumerateAvailableRowViews { rv, _ in (rv as? FileRowView)?.setLifted(false) }
    }

    /// The Git status is in: the rows on screen show their tags, without a reload.
    @objc private func gitChanged() {
        for c in columns {
            c.table.enumerateAvailableRowViews { rv, row in
                guard c.items.indices.contains(row), rv.numberOfColumns > 0 else { return }
                (rv.view(atColumn: 0) as? NameCellView)?.showGit(GitCenter.shared.mark(for: c.items[row]))
            }
        }
    }

    /// The copy fill moved on: the rows on screen redraw it.
    @objc private func rowProgressChanged() {
        for c in columns { c.table.enumerateAvailableRowViews { rv, _ in (rv as? FileRowView)?.updateFill(animated: true) } }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let t = tableView as? ColumnTableView, t.column < columns.count else { return nil }
        guard isFile(column: t.column, row: row) else {
            return PlaceholderCell.make(in: tableView, index: row - columns[t.column].items.count, name: true)
        }
        let it = columns[t.column].items[row]
        let cell = (tableView.makeView(withIdentifier: .init("cell"), owner: nil) as? NameCellView) ?? {
            let c = NameCellView()
            c.identifier = .init("cell")
            return c
        }()
        cell.name.stringValue = it.name.singleLine
        cell.name.font = NameCellView.font(for: it)
        cell.icon.image = Icons.icon(for: it)
        let cut = CutState.contains(it.path)
        cell.icon.alphaValue = it.isHidden || cut ? 0.5 : 1
        cell.alphaValue = cut ? Theme.fade : 1
        cell.dot.isHidden = !(Theme.settings.newTodayMarker && it.isNew(since: dayStart))
        cell.showCloud(CloudStatusCache.shared.badge(for: it))
        cell.showCompare(it.path, owner: CompareMarks.owner(of: delegate))
        cell.showGit(GitCenter.shared.mark(for: it))
        return cell
    }

    /// Cloud statuses read in the background: the rows on screen with those paths draw their badge again.
    @objc private func cloudChanged(_ n: Notification) {
        guard let paths = n.userInfo?["paths"] as? Set<String> else { return }
        // A compare mark takes room after its name: the columns grow for it.
        if n.name == CompareMarks.changed {
            for c in columns { c.width = measure(c) }
            layoutColumns()
        }
        for c in columns {
            var rows = IndexSet()
            // Also the rows AppKit keeps ready just out of view: they scroll in as they are.
            c.table.enumerateAvailableRowViews { _, r in
                if c.items.indices.contains(r), paths.contains(c.items[r].path) { rows.insert(r) }
            }
            if !rows.isEmpty { c.table.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0)) }
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updating, let t = notification.object as? ColumnTableView, t.column < columns.count else { return }
        let c = columns[t.column]
        let rows = t.selectedRowIndexes
        truncate(after: t.column)
        if rows.count == 1, let r = rows.first, r < c.items.count, c.items[r].isFolder, let model = delegate?.folderModel {
            let folder = c.items[r].path
            let load = SubfolderLoad()
            let listed = list(folder, by: load)
            let column = makeColumn(folder: folder, items: sorted(listed?.items ?? [], model: model, folder: folder), load: load)
            // The first listing finds nothing new: not the empty one that stands in for a late one.
            if let listed { column.listing.update(listed.items, folder: folder) }
        }
        layoutColumns()
        delegate?.fileViewSelectionChanged()
    }

    @objc private func doubleClicked(_ sender: ColumnTableView) {
        let r = sender.clickedRow
        guard sender.column < columns.count, r >= 0, r < columns[sender.column].items.count else { return }
        let it = columns[sender.column].items[r]
        if !it.isFolder { delegate?.fileView(open: it) }
    }

    // MARK: Spring-loaded folders (Settings > Browsing), ColumnTableView calls into its owner since
    // `columns` is private. Selecting a folder row is this view's own "open it" — it's what already
    // reveals the next column (tableViewSelectionDidChange above), there's no separate open action here.

    func springLoadFolder(column: Int, row: Int) -> FileItem? {
        guard column < columns.count, row >= 0, row < columns[column].items.count else { return nil }
        let it = columns[column].items[row]
        return it.isFolder && !ArchiveCache.shared.isInsideResolved(it.path) ? it : nil
    }

    func springLoadActivate(column: Int, row: Int) {
        guard springLoadFolder(column: column, row: row) != nil else { return }
        columns[column].table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }

    // MARK: Keys

    func handleKey(_ event: NSEvent, from table: ColumnTableView) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.isDisjoint(with: [.command, .control]) else { return false }
        switch Int(event.keyCode) {
        case 123: // left
            guard table.column > 0 else { return true }
            let prev = columns[table.column - 1]
            focused = table.column - 1
            truncate(after: table.column)
            layoutColumns()
            table.window?.makeFirstResponder(prev.table)
            delegate?.fileViewSelectionChanged()
            return true
        case 124: // right
            return enterNext(from: table.column)
        case 53: return delegate?.fileViewEscape() ?? false
        case 51: return delegate?.fileViewBackspace() ?? false
        case 125, 126, 115, 119, 116, 121: return false
        default:
            // The filter acts on column 0 only.
            guard table.column == 0, let chars = event.characters, let c = chars.unicodeScalars.first,
                  !CharacterSet.controlCharacters.contains(c), c.value < 0xF700 else { return false }
            return delegate?.fileView(typed: chars) ?? false
        }
    }

    @discardableResult
    private func enterNext(from column: Int) -> Bool {
        guard column + 1 < columns.count else { return true }
        let next = columns[column + 1]
        focused = column + 1
        next.table.window?.makeFirstResponder(next.table)
        if next.table.selectedRow < 0, !next.items.isEmpty {
            next.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        return true
    }

    func focusChanged(to column: Int) {
        focused = column
        refreshSelectionStyle()
        delegate?.fileViewBecameFocused()
        delegate?.fileViewSelectionChanged()
    }

    func menu(column: Int, clickedRow: Int) -> NSMenu? {
        focused = column
        return delegate?.fileViewMenu(for: clickedRow >= 0 ? selectedItems : [])
    }

    // MARK: FileView

    var selectedItems: [FileItem] {
        guard columns.indices.contains(focused) else { return [] }
        let c = columns[focused]
        return c.table.selectedRowIndexes.compactMap { $0 < c.items.count ? c.items[$0] : nil }
    }

    func selectedComparisonRow(in map: DifferenceMap) -> Int? {
        columns.first?.table.selectedRowIndexes.first
    }

    func leaveScrollBarRoom(_ width: CGFloat) {
        scrollBarRoom = width
        for c in columns { c.scroll.leaveScrollBarRoom(width) }
    }

    @discardableResult func reveal(path: String, select: Bool) -> Bool {
        guard let model = delegate?.folderModel, let c = columns.first, c.folder == model.path,
              let row = c.items.firstIndex(where: { $0.path == path }) else { return false }
        if select {
            focused = 0
            reselect(c, [path])
            tableViewSelectionDidChange(Notification(name: NSTableView.selectionDidChangeNotification, object: c.table))
        }
        strip.scrollToVisible(c.scroll.frame)
        c.scroll.revealFileRect(c.table.rect(ofRow: row))
        return true
    }

    func select(paths: [String], scroll doScroll: Bool) {
        guard let first = paths.first else {
            // Nothing: the column with the keys has no selection then (Invert Selection with everything selected).
            guard columns.indices.contains(focused), !columns[focused].table.selectedRowIndexes.isEmpty else { return }
            let c = columns[focused]
            reselect(c, [])
            tableViewSelectionDidChange(Notification(name: NSTableView.selectionDidChangeNotification, object: c.table))
            return
        }
        let folder = (first as NSString).deletingLastPathComponent
        guard let i = columns.firstIndex(where: { $0.folder == folder }) else { return }
        let c = columns[i]
        focused = i
        reselect(c, paths)
        tableViewSelectionDidChange(Notification(name: NSTableView.selectionDidChangeNotification, object: c.table))
        if doScroll, let r = c.table.selectedRowIndexes.first { c.table.scrollRowToVisible(r) }
    }

    func selectVisible(_ index: Int) {
        guard let c = columns.first, index >= 0, index < c.items.count else { return }
        focused = 0
        c.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        c.table.scrollRowToVisible(index)
    }

    func selectLast() {
        guard columns.indices.contains(focused) else { return }
        let c = columns[focused]
        let row = c.items.count - 1
        guard row >= 0 else { return }
        c.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        c.table.scrollRowToVisible(row)
    }

    var targetFolder: String {
        guard columns.indices.contains(focused) else { return delegate?.folderModel.path ?? NSHomeDirectory() }
        return columns[focused].folder
    }

    private lazy var renamer: FloatingRename = {
        let r = FloatingRename()
        r.onCommit = { [weak self] it, name in self?.delegate?.fileView(rename: it, to: name) }
        return r
    }()

    /// Over the selected row's name, in the focused column.
    func beginInlineRename() -> Bool {
        guard columns.indices.contains(focused) else { return false }
        let c = columns[focused]
        let rows = c.table.selectedRowIndexes
        guard rows.count == 1, let row = rows.first, row < c.items.count else { return false }
        guard !ArchiveCache.shared.isInsideResolved(c.items[row].path) else { return false }
        c.table.scrollRowToVisible(row)
        let spot = renameSpot(row, in: c)
        renamer.begin(c.items[row], in: c.table, rect: spot.rect, font: spot.font)
        return true
    }

    /// Where a row's name is typed, and in which font.
    private func renameSpot(_ row: Int, in c: Column) -> (rect: NSRect, font: NSFont) {
        var rect = c.table.rect(ofRow: row)
        if let cell = c.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? NameCellView {
            cell.hideUndo()
            cell.layoutSubtreeIfNeeded()
            rect = cell.convert(cell.name.frame, to: c.table).insetBy(dx: -3, dy: -2)
        }
        rect.size.width = max(rect.width, 160)
        return (rect, Theme.listFont(bold: c.items[row].isFolder))
    }

    /// The same for the name being typed now. nil when there is none.
    var renameSpot: (rect: NSRect, font: NSFont)? {
        guard let path = renamer.path else { return nil }
        for c in columns { if let row = c.items.firstIndex(where: { $0.path == path }) { return renameSpot(row, in: c) } }
        return nil
    }

    func styleChanged() {
        for c in columns {
            c.table.rowHeight = Theme.rowHeight
            c.width = measure(c)
            c.table.reloadData()
        }
        layoutColumns()
        renamer.follow(renameSpot)
    }

    func sizeChanged(_ layout: () -> Void) {
        // The columns stay where they are too: the last one in full view, or the first one on screen at the left.
        let seen = strip.visibleRect, atEnd = columns.last.map { $0.scroll.frame.maxX <= seen.maxX + 1 } ?? true
        let first = columns.first { $0.scroll.frame.maxX > seen.minX + 1 }
        for (i, c) in columns.enumerated() {
            c.place.keep(in: c.table) {
                if i == 0 { layout() }
                c.scroll.frame.size.height = scroll.contentSize.height
                c.table.rowHeight = Theme.rowHeight
                c.table.enumerateAvailableRowViews { rv, row in
                    guard rv.numberOfColumns > 0 else { return }
                    if c.items.indices.contains(row) { (rv.view(atColumn: 0) as? NameCellView)?.resize(for: c.items[row]) }
                    (rv.view(atColumn: 0) as? PlaceholderCell)?.needsDisplay = true
                }
            }
            c.width = measure(c)
        }
        if columns.isEmpty { layout() }
        layoutColumns()
        if !atEnd, let first { strip.scroll(NSPoint(x: first.scroll.frame.minX, y: 0)) }
        renamer.follow(renameSpot)
    }

    func activeChanged(_ active: Bool) {
        activePane = active
        refreshSelectionStyle()
    }

    /// Red selection in the focused column of the active pane, grey in the parent columns.
    private func refreshSelectionStyle() {
        for (i, c) in columns.enumerated() {
            let active = activePane && i == focused
            c.table.activePane = active
            c.table.enumerateAvailableRowViews { rv, _ in
                (rv as? FileRowView)?.activePane = active
                rv.needsDisplay = true
                for i in 0..<rv.numberOfColumns { (rv.view(atColumn: i) as? NSTableCellView)?.backgroundStyle = rv.interiorBackgroundStyle }
            }
        }
    }

    func screenFrame(of path: String) -> NSRect? {
        for c in columns {
            guard let r = c.items.firstIndex(where: { $0.path == path }),
                  let cell = c.table.view(atColumn: 0, row: r, makeIfNecessary: false) as? NameCellView,
                  let window = c.table.window else { continue }
            return window.convertToScreen(cell.convert(cell.icon.frame, to: nil))
        }
        return nil
    }

    func expandSelected(_ expand: Bool) -> Bool { false }
    func expandAll(_ expand: Bool) -> Bool { false }

    // MARK: Drag and drop

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard let t = tableView as? ColumnTableView, t.column < columns.count, row < columns[t.column].items.count else { return nil }
        let item = columns[t.column].items[row]
        let archive = ArchiveCache.shared.isInside(item.path)
        tableView.setDraggingSourceOperationMask(archive ? .copy : [.copy, .move, .link], forLocal: false)
        tableView.setDraggingSourceOperationMask(archive ? .copy : [.copy, .move], forLocal: true)
        return item.url as NSURL
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        guard let t = tableView as? ColumnTableView, t.column < columns.count else { return [] }
        let c = columns[t.column]
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        var folder = c.folder
        if op == .on, row < c.items.count, c.items[row].isFolder {
            folder = c.items[row].path
        } else {
            tableView.setDropRow(-1, dropOperation: .on)
        }
        if urls.contains(where: { $0.path == folder }) { return [] }
        return dragOperation(info, into: folder, urls: urls)
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard let t = tableView as? ColumnTableView, t.column < columns.count else { return false }
        let c = columns[t.column]
        let folder = row >= 0 && row < c.items.count && c.items[row].isFolder ? c.items[row].path : c.folder
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        return delegate?.fileView(drop: urls, into: folder, copy: dragOperation(info, into: folder, urls: urls) == .copy) ?? false
    }
}
