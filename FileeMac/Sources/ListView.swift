import AppKit
import FileeCore

/// 1 row of the tree list. Children load when the row expands.
final class ListNode {
    var item: FileItem
    var children: [ListNode]?
    weak var parent: ListNode?
    var watchID: UUID?
    /// While it's open: finds what arrives in it (item 31).
    var listing = NestedListing()
    let load = SubfolderLoad()
    /// Open, but its slow drive hasn't answered yet: 1 grey row stands for its files.
    var waits: Bool { load.isLoading && children?.isEmpty == true }
    private(set) lazy var greyRow = PlaceholderRow(0)

    init(_ item: FileItem, parent: ListNode?) {
        self.item = item
        self.parent = parent
    }
}

/// A Group By header (roadmap item 15): the rows of 1 group under it, which a click folds away. Never a file: it can't
/// be selected, renamed, dragged, or dropped on (a drop there goes to the folder itself).
final class GroupHeader {
    let id: String
    var title: String
    var nodes: [ListNode] = []

    init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

/// The outline view: key handling goes to the pane first.
final class FileOutlineView: NSOutlineView, NSSpringLoadingDestination {
    weak var fileDelegate: FileViewDelegate?
    var activePane = true
    /// Group By: the row is a group's header, a click folds it, its right-click has the groups' own menu.
    var hasHeaders = false
    var isHeaderRow: ((Int) -> Bool)?
    var onHeaderClick: ((_ row: Int, _ all: Bool) -> Void)?
    var headerMenu: ((Int) -> NSMenu?)?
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

    /// A header is never selected, whoever asks (Select All, Invert Selection, a restored selection).
    override func selectRowIndexes(_ indexes: IndexSet, byExtendingSelection extend: Bool) {
        guard hasHeaders, let isHeader = isHeaderRow, indexes.contains(where: isHeader) else {
            return super.selectRowIndexes(indexes, byExtendingSelection: extend)
        }
        super.selectRowIndexes(indexes.filteredIndexSet { !isHeader($0) }, byExtendingSelection: extend)
    }

    /// AppKit makes the ▸ of a folder itself, without a name. VoiceOver adds what it is and whether it's open.
    override func makeView(withIdentifier identifier: NSUserInterfaceItemIdentifier, owner: Any?) -> NSView? {
        let view = super.makeView(withIdentifier: identifier, owner: owner)
        if identifier == NSOutlineView.disclosureButtonIdentifier { view?.setAccessibilityLabel("Folder contents") }
        return view
    }

    private func handleKey(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.isDisjoint(with: [.command, .control]) {
            switch Int(event.keyCode) {
            case 53: if fileDelegate?.fileViewEscape() == true { return }
            case 51: if fileDelegate?.fileViewBackspace() == true { return }
            case 123, 124, 125, 126, 115, 119, 116, 121: break
            default:
                if let chars = event.characters, let c = chars.unicodeScalars.first,
                   !CharacterSet.controlCharacters.contains(c), c.value < 0xF700,
                   fileDelegate?.fileView(typed: chars) == true { return }
            }
        }
        super.keyDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { fileDelegate?.fileViewBecameFocused() }
        return ok
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        let row = self.row(at: p)
        if row >= 0, hasHeaders, isHeaderRow?(row) == true { return headerMenu?(row) }
        if row >= 0, !selectedRowIndexes.contains(row) {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        let items = selectedRowIndexes.compactMap { (item(atRow: $0) as? ListNode)?.item }
        return fileDelegate?.fileViewMenu(for: row >= 0 ? items : [])
    }

    /// A second, slow click on the name of the only selected row renames it (Finder, Explorer).
    var onSlowClick: (() -> Void)?
    private var renameTimer: Timer?

    override func mouseDown(with event: NSEvent) {
        renameTimer?.invalidate()
        let p = convert(event.locationInWindow, from: nil)
        let r = row(at: p)
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // A header: 1 click folds or opens its group (⌥: every group), and nothing is selected.
        if r >= 0, hasHeaders, isHeaderRow?(r) == true {
            window?.makeFirstResponder(self)
            if event.clickCount == 1 { onHeaderClick?(r, flags.contains(.option)) }
            return
        }
        let wasSole = r >= 0 && selectedRowIndexes == IndexSet(integer: r) && window?.firstResponder === self
            && flags.isDisjoint(with: [.command, .shift, .control, .option]) && event.clickCount == 1
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
        // super returns after the mouse is up. A drag, or a click off the name, doesn't rename.
        guard wasSole, onName(p, row: r), selectedRowIndexes == IndexSet(integer: r),
              let up = window?.mouseLocationOutsideOfEventStream, hypot(up.x - event.locationInWindow.x, up.y - event.locationInWindow.y) < 4 else { return }
        renameTimer = Timer.scheduledTimer(withTimeInterval: NSEvent.doubleClickInterval + 0.05, repeats: false) { [weak self] _ in
            guard let self, self.selectedRowIndexes == IndexSet(integer: r), self.window?.firstResponder === self else { return }
            self.onSlowClick?()
        }
    }

    override func keyDown(with event: NSEvent) {
        renameTimer?.invalidate()
        handleKey(event)
    }

    private func onName(_ p: NSPoint, row r: Int) -> Bool {
        guard column(at: p) == 0, let cell = view(atColumn: 0, row: r, makeIfNecessary: false) as? NameCellView else { return false }
        return cell.convert(cell.name.frame, to: self).insetBy(dx: -2, dy: -2).contains(p)
    }

    // Never start an edit on its own (Return opens, ⌘R renames).
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if responder is NSTextField, event?.type == .leftMouseDown { return false }
        return super.validateProposedFirstResponder(responder, for: event)
    }

    // MARK: Spring-loaded folders (Settings > Browsing). No delay to set: AppKit follows the
    // system's own Accessibility > Pointer Control spring-loading delay, the one Finder uses too.

    private func springLoadTarget(_ draggingInfo: NSDraggingInfo) -> ListNode? {
        let p = convert(draggingInfo.draggingLocation, from: nil)
        let row = self.row(at: p)
        guard row >= 0, let n = item(atRow: row) as? ListNode, n.item.isFolder, !ArchiveCache.shared.isInsideResolved(n.item.path) else { return nil }
        return n
    }

    /// The whole view is 1 spring-loading destination covering every row, so AppKit's own hover
    /// timer doesn't restart on its own when the drag slides from one folder onto another — this
    /// view has to notice the target changed and tell AppKit to restart it.
    private var lastSpringLoadPath: String?
    private let springCue = SpringCue()

    func springLoadingEntered(_ draggingInfo: NSDraggingInfo) -> NSSpringLoadingOptions {
        let target = springLoadTarget(draggingInfo)
        lastSpringLoadPath = target?.item.path
        guard Theme.settings.springLoadedFolders, target != nil else { return .disabled }
        return .enabled
    }

    func springLoadingUpdated(_ draggingInfo: NSDraggingInfo) -> NSSpringLoadingOptions {
        guard Theme.settings.springLoadedFolders else { return .disabled }
        guard let target = springLoadTarget(draggingInfo) else {
            lastSpringLoadPath = nil
            return .disabled
        }
        guard target.item.path == lastSpringLoadPath else {
            // A different folder than the one AppKit has been timing: disable for this update so
            // it restarts the hover delay from scratch, instead of opening on the previous folder's
            // almost-elapsed timer.
            lastSpringLoadPath = target.item.path
            return .disabled
        }
        return .enabled
    }

    func springLoadingExited(_ draggingInfo: NSDraggingInfo) {
        lastSpringLoadPath = nil
        springCue.hide()
    }

    func springLoadingActivated(_ activated: Bool, draggingInfo: NSDraggingInfo) {
        springCue.hide()
        guard activated, let n = springLoadTarget(draggingInfo) else { return }
        fileDelegate?.fileView(open: n.item)
    }

    func springLoadingHighlightChanged(_ draggingInfo: NSDraggingInfo) {
        let n = springLoadTarget(draggingInfo)
        let r = n.map { rect(ofRow: row(forItem: $0)) }
        springCue.show(in: self, rect: r, highlight: draggingInfo.springLoadingHighlight)
    }

    /// QA: the spring-loading ring on a row, as a drag hovering it would show it (QA drops real input). nil hides it.
    func qaSpringCue(row: Int?, emphasized: Bool) {
        guard let row, row >= 0 else { return springCue.hide() }
        springCue.show(in: self, rect: rect(ofRow: row), highlight: emphasized ? .emphasized : .standard)
    }
    var qaSpringPulses: Int { springCue.qaPulses }
}

/// The list's column header: handles Shift-click for the second sort and gives the headings (`SortHeaderCell`) their
/// "1" / "2" beside the arrows while 2 columns sort. (AppKit ignores setIndicatorImage on columns with a sortDescriptorPrototype.)
final class SortHeaderView: NSTableHeaderView {
    struct Mark: Equatable {
        /// 1 or 2.
        let rank: Int
        let ascending: Bool
    }

    /// Column identifier raw value -> its sort mark. Empty when only 1 column sorts (AppKit draws its own arrow alone).
    var marks: [String: Mark] = [:] {
        didSet {
            // Always: the columns may be new ones, with the same marks.
            for col in tableView?.tableColumns ?? [] { (col.headerCell as? SortHeaderCell)?.mark = marks[col.identifier.rawValue] }
            if marks != oldValue { needsDisplay = true }
        }
    }

    /// Shift-click on a sortable column's heading.
    var onShiftClick: ((SortKey) -> Void)?

    /// Remembered on Shift+mouseDown, cleared on mouseUp.
    private var shiftColumn: Int?

    /// Extra room `autosize()` reserves for the number beside the arrow, and for the first heading's bolder title.
    static let markExtraWidth: CGFloat = 6

    override func mouseDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.shift), flags.isDisjoint(with: [.command, .option, .control]), let table = tableView {
            let p = convert(event.locationInWindow, from: nil)
            let colIndex = column(at: p)
            if colIndex >= 0, colIndex < table.tableColumns.count {
                let rect = headerRect(ofColumn: colIndex)
                // Stay out of the 4 px resize zone at either edge of the column.
                if p.x > rect.minX + 4, p.x < rect.maxX - 4 {
                    let col = table.tableColumns[colIndex]
                    if col.sortDescriptorPrototype != nil, let id = ListColumn(rawValue: col.identifier.rawValue), id != .folder {
                        shiftColumn = colIndex
                    } else {
                        shiftColumn = nil
                    }
                    return
                }
            }
        }
        shiftColumn = nil
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        if let start = shiftColumn {
            shiftColumn = nil
            guard let table = tableView else { return }
            let p = convert(event.locationInWindow, from: nil)
            let colIndex = column(at: p)
            if colIndex == start, colIndex >= 0, colIndex < table.tableColumns.count {
                let col = table.tableColumns[colIndex]
                if col.sortDescriptorPrototype != nil, let id = ListColumn(rawValue: col.identifier.rawValue), id != .folder {
                    onShiftClick?(id.sortKey)
                }
            }
            return
        }
        super.mouseUp(with: event)
    }
}

/// A heading that makes room for its sort mark: the title is cut before the "1" or "2", and the arrow stays where
/// AppKit puts it, in left- and right-aligned headings alike. The cell draws the mark, not the header view: a header
/// view with its own `draw(_:)` loses AppKit's header background.
final class SortHeaderCell: NSTableHeaderCell {
    /// Nil draws the heading exactly as AppKit does.
    var mark: SortHeaderView.Mark? {
        didSet {
            // VoiceOver: macOS tells it the first sort's direction only, and nothing of the second sort.
            setAccessibilityLabel(mark.map { m in
                m.rank == 1 ? "\(stringValue), sorted first" : "\(stringValue), sorted second, \(m.ascending ? "ascending" : "descending")"
            })
        }
    }

    /// The number is wider in larger headings.
    static var markGrowth: CGFloat { (Theme.headingFont.pointSize - Theme.TextSize.caption.rawValue).rounded() }

    /// True while AppKit draws the title in less room: its arrow would move with it.
    private var titleOnly = false

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        guard let mark else { return super.drawInterior(withFrame: cellFrame, in: controlView) }
        // AppKit ends the first column's title before its arrow, but only in a heading of 46 pt or more. All other
        // titles run to the edge. Either way the title now ends 30 pt from it, just before the number.
        var title = cellFrame
        title.size.width = max(0, title.width - (mark.rank == 1 && title.width >= 50 ? 4 : 24) - Self.markGrowth)
        titleOnly = true
        super.drawInterior(withFrame: title, in: controlView)
        titleOnly = false
        // Priority 0: AppKit draws no arrow for the others.
        super.drawSortIndicator(withFrame: cellFrame, in: controlView, ascending: mark.ascending, priority: 0)
        let arrow = sortIndicatorRect(forBounds: cellFrame)
        let size = max(9, Theme.headingFont.pointSize - 1)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold),
            .foregroundColor: Theme.muted,
        ]
        let digit = "\(mark.rank)" as NSString
        let ts = digit.size(withAttributes: attrs)
        digit.draw(at: NSPoint(x: (arrow.minX - ts.width - 2).rounded(), y: (arrow.midY - ts.height / 2).rounded()), withAttributes: attrs)
    }

    override func drawSortIndicator(withFrame cellFrame: NSRect, in controlView: NSView, ascending: Bool, priority: Int) {
        if !titleOnly { super.drawSortIndicator(withFrame: cellFrame, in: controlView, ascending: ascending, priority: priority) }
    }
}

/// The tree list (⌘5): columns size themselves to their content on every load.
final class ListView: NSObject, FileView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate {
    let scroll = NSScrollView()
    let outline = FileOutlineView()
    let sortHeader = SortHeaderView()
    weak var delegate: FileViewDelegate?
    /// Every row of the folder (in collapsed groups too), in the model's order.
    private var roots: [ListNode] = []
    /// The outline's top level: `roots`, or with Group By the headers, each followed by its rows unless folded.
    private var top: [AnyObject] = []
    private var headers: [GroupHeader] = []
    /// The grey rows after the files that have arrived, while a slow folder lists (item 22).
    private var placeholders: [PlaceholderRow] = []

    /// A group's header or a grey row: a row that is never a file.
    private static func isNoFile(_ item: Any?) -> Bool { item is GroupHeader || item is PlaceholderRow }

    /// QA: the grey rows shown.
    var qaPlaceholders: Int {
        guard placeholders.isEmpty, outline.hasHeaders else { return placeholders.count }
        return (0..<outline.numberOfRows).filter { outline.item(atRow: $0) is PlaceholderRow }.count
    }
    private var collapsedGroups = Set<String>()
    private var groupedBy: GroupBy = .none
    private var columns: [ListColumn] = []
    private var dayStart = startOfDay()
    private var editingNode: ListNode?
    /// A reload that came during an inline rename: it runs when the rename ends.
    private var deferredReload = false
    private var restoringExpansion = false
    private var expandedPaths = Set<String>()

    init(delegate: FileViewDelegate) {
        self.delegate = delegate
        super.init()
        outline.fileDelegate = delegate
        outline.dataSource = self
        outline.setAccessibilityLabel("Files")
        outline.delegate = self
        outline.headerView = sortHeader
        // VoiceOver: a named group around the headings, which AppKit makes itself. Its class handles clicks, so it must say what it is.
        sortHeader.setAccessibilityElement(true)
        sortHeader.setAccessibilityLabel("Column headings")
        sortHeader.onShiftClick = { [weak self] key in
            guard let self, let model = self.model else { return }
            self.delegate?.fileView(sort: model.sort.shiftClicking(key))
        }
        outline.allowsMultipleSelection = true
        outline.allowsTypeSelect = false
        outline.usesAlternatingRowBackgroundColors = false
        outline.backgroundColor = Theme.bg
        outline.gridStyleMask = []
        outline.intercellSpacing = NSSize(width: 8, height: 0)
        outline.columnAutoresizingStyle = .noColumnAutoresizing
        outline.indentationPerLevel = 14
        outline.autoresizesOutlineColumn = false
        outline.style = .plain
        outline.selectionHighlightStyle = .regular
        outline.target = self
        outline.doubleAction = #selector(doubleClicked)
        outline.onSlowClick = { [weak self] in _ = self?.beginInlineRename() }
        outline.isHeaderRow = { [weak self] r in Self.isNoFile(self?.outline.item(atRow: r)) }
        outline.onHeaderClick = { [weak self] r, all in
            guard let self, let h = self.outline.item(atRow: r) as? GroupHeader else { return }
            if all { self.setAllGroups(collapsed: !self.collapsedGroups.contains(h.id)) } else { self.toggleGroup(h) }
        }
        outline.headerMenu = { [weak self] r in
            guard let self else { return nil }
            // A grey row is empty space.
            guard let h = self.outline.item(atRow: r) as? GroupHeader else { return self.delegate?.fileViewMenu(for: []) }
            return self.headerMenu(for: h)
        }
        outline.registerForDraggedTypes([.fileURL])
        outline.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: false)
        outline.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        outline.draggingDestinationFeedbackStyle = .regular
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.bg
        scroll.borderType = .noBorder
        buildColumns()
        styleChanged()
        NotificationCenter.default.addObserver(self, selector: #selector(rowProgressChanged), name: RowProgress.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(cloudChanged(_:)), name: CloudStatusCache.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(cloudChanged(_:)), name: CompareMarks.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(gitChanged), name: GitCenter.changed, object: nil)
        // Pane resized: the columns fit again.
        scroll.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: scroll, queue: .main) { [weak self] _ in
            guard let self, self.scroll.frame.width != self.lastWidth else { return }
            self.lastWidth = self.scroll.frame.width
            // Every frame of a sliding panel comes here: only the room changed, not what the widths are measured from.
            self.fit()
        }
    }

    private var lastWidth: CGFloat = 0
    private let place = ListPlace()

    var root: NSView { scroll }
    var focusTarget: NSView { outline }
    var model: FolderModel? { delegate?.folderModel }

    func buildColumns() {
        var ids = Theme.settings.columns.compactMap { ListColumn(rawValue: $0) }.filter { $0 != .folder }
        if !ids.contains(.name) { ids.insert(.name, at: 0) }
        // Results come from many folders: Where follows the name.
        if model?.isSearch == true { ids.insert(.folder, at: (ids.firstIndex(of: .name) ?? 0) + 1) }
        if ids == columns, !outline.tableColumns.isEmpty { return }
        // The outline column can't be removed: the new ones go in first, then the old ones out.
        let old = outline.tableColumns
        columns = ids
        for c in ids {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(c.rawValue))
            col.headerCell = SortHeaderCell()
            col.title = c.title
            col.minWidth = 40
            col.maxWidth = 4000
            col.resizingMask = .userResizingMask
            col.sortDescriptorPrototype = c == .folder ? nil : NSSortDescriptor(key: c.rawValue, ascending: FileSortOrder.defaultAscending(c.sortKey))
            if c.alignRight { col.headerCell.alignment = .right }
            outline.addTableColumn(col)
            if c == .name { outline.outlineTableColumn = col }
        }
        for c in old { outline.removeTableColumn(c) }
        sortHeader.menu = headerMenu()
        if let model { syncSortIndicator(model) }
    }

    private func headerMenu() -> NSMenu {
        let m = NSMenu()
        for c in ListColumn.allCases where c != .name && c != .folder {
            let it = NSMenuItem(title: c.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = c.rawValue
            it.state = columns.contains(c) ? .on : .off
            m.addItem(it)
        }
        return m
    }

    @objc private func toggleColumn(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        var cols = Theme.settings.columns
        if cols.contains(id) { cols.removeAll { $0 == id } } else { cols.append(id) }
        Theme.settings.columns = cols
        AppDelegate.shared.saveColumns(cols)
    }

    func styleChanged() {
        outline.rowHeight = Theme.rowHeight
        outline.backgroundColor = Theme.bg
        buildColumns()
        // The widths first: a cell made before its column grew kept its old width, and cut a size.
        autosize()
        outline.reloadData()
    }

    func sizeChanged(_ layout: () -> Void) {
        place.keep(in: outline) {
            layout()
            outline.rowHeight = Theme.rowHeight
            // The widths first, as in styleChanged.
            fit()
            let small = Theme.listFont(size: max(9, Theme.listSize - 1))
            outline.enumerateAvailableRowViews { rv, row in
                let item = self.outline.item(atRow: row)
                for i in 0..<rv.numberOfColumns {
                    // AppKit gives cells their column's new width only at the next change: they were always 1 size behind.
                    if let c = rv.view(atColumn: i) as? NSView, !(c is GroupHeaderView), !self.outline.tableColumns[i].isHidden {
                        let r = self.outline.frameOfCell(atColumn: i, row: row)
                        c.frame = NSRect(x: r.minX, y: c.frame.minY, width: r.width, height: r.height)
                    }
                    switch rv.view(atColumn: i) {
                    case let c as NameCellView: if let n = item as? ListNode { c.resize(for: n.item) }
                    case let c as TextCellView: c.resize(small)
                    case let c as GroupHeaderView: if let h = item as? GroupHeader { self.show(h, in: c) }
                    case let c as PlaceholderCell: c.needsDisplay = true
                    default: break
                    }
                }
            }
        }
    }

    func activeChanged(_ active: Bool) {
        outline.activePane = active
        outline.enumerateAvailableRowViews { rv, _ in
            (rv as? FileRowView)?.activePane = active
            rv.needsDisplay = true
            for i in 0..<rv.numberOfColumns { (rv.view(atColumn: i) as? NSTableCellView)?.backgroundStyle = rv.interiorBackgroundStyle }
        }
    }

    // MARK: Model

    /// Nodes by path, kept across filter keystrokes so a filter never rebuilds 10,000 nodes.
    private var nodeCache: [String: ListNode] = [:]
    private var cachedFolder = ""

    func modelChanged(reloaded: Bool) {
        guard let model else { return }
        buildColumns()
        // A reload removes the row views, and the rename field with them: AppKit ended the edit inside reloadData,
        // the rename reloaded the list again inside that update, and AppKit threw (crash of 13th October 2026).
        // Same folder: the reload waits for the rename. Another folder: the rename is cancelled.
        if editingNode != nil {
            if model.historyKey == cachedFolder {
                deferredReload = true
                return
            }
            cancelInlineRename()
        }
        deferredReload = false
        place.forget()
        let marks = sortHeader.marks
        syncSortIndicator(model)
        var t0 = Profile.now
        // Another folder: the old selection can't be in it (a 50,000-row selection cost 130 ms to carry over).
        let selected = model.historyKey == cachedFolder ? selectedItems.map(\.path) : []
        if model.historyKey != cachedFolder {
            for n in nodeCache.values { unwatch(n) }
            nodeCache = [:]
            expandedPaths = []
            cachedFolder = model.historyKey
            headers = []
            collapsedGroups = []
        }
        if reloaded { dayStart = startOfDay() }
        roots = model.visible.map { item in
            if let old = nodeCache[item.path], old.item.kind == item.kind {
                if reloaded { old.item = item }
                return old
            }
            let n = ListNode(item, parent: nil)
            nodeCache[item.path] = n
            return n
        }
        if reloaded {
            // Expanded rows keep their children, refreshed from disk. Items gone from disk leave the cache.
            // Not while a slow folder still lists: each update would list them again, on this thread.
            for node in roots where node.children != nil && model.loading == .no { node.children = loadChildren(of: node) }
            if model.query.isEmpty {
                let present = Set(model.visible.map(\.path))
                for (path, node) in nodeCache where !present.contains(path) {
                    unwatch(node)
                    expandedPaths.remove(path)
                    nodeCache.removeValue(forKey: path)
                }
            }
        }
        // Invisible files or the type filter changed: the folders opened in place show the same kinds of files as the rest.
        // Also those a filter hides just now.
        let shows = ChildrenShow(hidden: model.showHidden, types: model.types)
        if shows != childrenShow, model.loading == .no {
            for node in nodeCache.values where node.children != nil { node.children = loadChildren(of: node) }
            childrenShow = shows
        }
        // Sorted another way: the files inside folders opened in place follow, also those a filter hides just now.
        if model.sort != childrenSort {
            for node in nodeCache.values where node.children != nil { sortChildren(of: node, model) }
            childrenSort = model.sort
        }
        buildTop(model)
        var t = Profile.mark("nodes", t0)
        // Changed on disk: the cloud statuses on screen are read again as their rows draw.
        if reloaded, CloudStatusCache.shared.hasEntries { CloudStatusCache.shared.expire(roots.map(\.item.path)) }
        outline.reloadData()
        t = Profile.mark("reloadData", t)
        restoringExpansion = true
        restoreExpansion(headers.isEmpty ? roots : top.compactMap { $0 as? ListNode })
        restoringExpansion = false
        // Columns fit when the folder loads or changes on disk; a filter keystroke keeps them. New 1 and 2 marks need room.
        if reloaded || model.query.isEmpty || sortHeader.marks != marks { autosize() } else { contents = nil }
        t = Profile.mark("autosize", t)
        t0 = t
        if !model.query.isEmpty, let best = model.bestMatch {
            selectVisible(best, reveal: true)
        } else if !selected.isEmpty {
            select(paths: selected, scroll: false)
        }
        Profile.mark("select", t0)
        delegate?.fileViewRowsChanged()
    }

    private func restoreExpansion(_ nodes: [ListNode]) {
        for n in nodes where expandedPaths.contains(n.item.path) {
            outline.expandItem(n)
            if let c = n.children { restoreExpansion(c) }
        }
    }

    /// Which files the rows inside open folders show.
    private struct ChildrenShow: Equatable { var hidden: Bool, types: FileTypeFilter }
    private var childrenShow: ChildrenShow?

    /// The sort the rows inside open folders have.
    private var childrenSort: FileSortOrder?

    /// The rows inside a folder in the model's sort, without reading the disk. They stay the same nodes, so they stay open.
    private func sortChildren(of node: ListNode, _ model: FolderModel) {
        guard let children = node.children, !children.isEmpty else { return }
        let byPath = Dictionary(children.map { ($0.item.path, $0) }, uniquingKeysWith: { a, _ in a })
        node.children = FolderModel.sortItems(children.map(\.item), order: model.sort, sizes: model.folderSizes).compactMap { byPath[$0.path] }
        for c in children { sortChildren(of: c, model) }
    }

    private func loadChildren(of node: ListNode) -> [ListNode] {
        guard let delegate else { return [] }
        let listed = delegate.listing(of: node.item.path, by: node.load) { [weak self, weak node] late in
            guard let self, let node, node.children != nil else { return }
            node.children = self.childNodes(late.items, of: node)
            guard self.editingNode == nil else {
                self.deferredReload = true
                return
            }
            self.childrenChanged(of: node)
        }
        // Late: what it showed stays until then.
        guard let listed else { return node.children ?? [] }
        return childNodes(listed.items, of: node)
    }

    /// The rows inside an open folder are new: drawn again, with the selection and the folders open inside them kept.
    private func childrenChanged(of node: ListNode) {
        let selected = selectedItems.map(\.path)
        outline.reloadItem(node, reloadChildren: true)
        if outline.isItemExpanded(node), let children = node.children {
            let was = restoringExpansion
            restoringExpansion = true
            restoreExpansion(children)
            restoringExpansion = was
        }
        autosize()
        delegate?.fileViewRowsChanged()
        select(paths: selected, scroll: false)
    }

    /// A folder's listing as nodes, in the model's sort. A file that was there keeps its node, so its row stays open.
    private func childNodes(_ listed: [FileItem], of node: ListNode) -> [ListNode] {
        guard let model else { return [] }
        var items = listed
        node.listing.update(items, folder: node.item.path)
        if !model.showHidden { items.removeAll { $0.isHidden } }
        if model.types != .all { items.removeAll { !model.types.matches($0) } }
        items = FolderModel.sortItems(items, order: model.sort, sizes: model.folderSizes)
        let old = Dictionary((node.children ?? []).map { ($0.item.path, $0) }, uniquingKeysWith: { a, _ in a })
        return items.map { item in
            if let o = old[item.path] {
                o.item = item
                if o.children != nil { o.children = loadChildren(of: o) }
                return o
            }
            return ListNode(item, parent: node)
        }
    }

    private func unwatch(_ node: ListNode) {
        FolderWatch.shared.unsubscribe(node.watchID)
        node.watchID = nil
        for c in node.children ?? [] { unwatch(c) }
    }

    // MARK: Group By (roadmap item 15)

    /// The top level for the model's Group By: the headers, each with its rows unless folded. Headers keep their
    /// identity (and their fold) while the folder changes on disk or the filter narrows it.
    private func buildTop(_ model: FolderModel) {
        if model.groupBy != groupedBy {
            groupedBy = model.groupBy
            collapsedGroups = []
        }
        let fitting = Int((scroll.contentSize.height / max(1, outline.rowHeight)).rounded(.up))
        placeholders = model.loading == .slow ? (0..<SlowFolder.placeholders(rows: roots.count, fitting: fitting)).map { PlaceholderRow($0) } : []
        guard model.groupBy != .none, !roots.isEmpty, model.groupBy != .tags || model.tagsReady() else {
            headers = []
            top = (roots as [AnyObject]) + (placeholders as [AnyObject])
            outline.hasHeaders = !placeholders.isEmpty
            return
        }
        let t = Profile.now
        let groups = Grouping.groups(model.visible, by: model.groupBy, size: { model.size(of: $0) },
                                     firstTag: { model.firstTag($0) })
        let old = Dictionary(headers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        headers = groups.map { g in
            let h = old[g.id] ?? GroupHeader(id: g.id, title: g.title)
            h.title = g.title
            h.nodes = g.indices.map { roots[$0] }
            return h
        }
        rebuildTop()
        outline.hasHeaders = true
        Profile.mark("groups \(headers.count)", t)
    }

    private func rebuildTop() {
        var t: [AnyObject] = []
        t.reserveCapacity(roots.count + headers.count)
        for h in headers {
            t.append(h)
            if !collapsedGroups.contains(h.id) { t.append(contentsOf: h.nodes) }
        }
        t.append(contentsOf: placeholders)
        top = t
    }

    /// Folds or opens 1 group (a click on its header). Calm motion: the rows slide.
    func toggleGroup(_ h: GroupHeader) {
        guard let at = top.firstIndex(where: { $0 === h }) else { return }
        let range = (at + 1)..<(at + 1 + h.nodes.count)
        let animation: NSTableView.AnimationOptions = Theme.motion ? .effectFade : []
        if collapsedGroups.contains(h.id) {
            collapsedGroups.remove(h.id)
            top.insert(contentsOf: h.nodes as [AnyObject], at: at + 1)
            outline.insertItems(at: IndexSet(integersIn: range), inParent: nil, withAnimation: animation)
            restoringExpansion = true
            restoreExpansion(h.nodes)
            restoringExpansion = false
        } else {
            collapsedGroups.insert(h.id)
            top.removeSubrange(range)
            outline.removeItems(at: IndexSet(integersIn: range), inParent: nil, withAnimation: animation)
        }
        outline.reloadItem(h)
        contents = nil
        delegate?.fileViewRowsChanged()
        delegate?.fileViewSelectionChanged()
    }

    /// Collapse All Groups, Expand All Groups (View > Group By, a header's right-click, ⌥-click on a header).
    @discardableResult
    func setAllGroups(collapsed: Bool) -> Bool {
        guard !headers.isEmpty else { return false }
        let selected = selectedItems.map(\.path)
        collapsedGroups = collapsed ? Set(headers.map(\.id)) : []
        rebuildTop()
        outline.reloadData()
        contents = nil
        restoringExpansion = true
        restoreExpansion(top.compactMap { $0 as? ListNode })
        restoringExpansion = false
        if !selected.isEmpty { select(paths: selected, scroll: false) }
        delegate?.fileViewRowsChanged()
        delegate?.fileViewSelectionChanged()
        return true
    }

    var isGrouped: Bool { !headers.isEmpty }
    /// Collapse All Groups is lit while a group is open; Expand All Groups while one is folded.
    var canCollapseAll: Bool { headers.contains { !collapsedGroups.contains($0.id) } }
    var hasFoldedGroups: Bool { headers.contains { collapsedGroups.contains($0.id) } }

    /// A header's right-click: fold or open it and every group, then the empty area's menu (Group By, Sort By, New…).
    private func headerMenu(for h: GroupHeader) -> NSMenu {
        let base = delegate?.fileViewMenu(for: []) ?? NSMenu()
        let folded = collapsedGroups.contains(h.id)
        let items = [
            ClosureMenuItem(title: (folded ? "Expand “" : "Collapse “") + h.title + "”") { [weak self] in self?.toggleGroup(h) },
            ClosureMenuItem(title: "Collapse All Groups") { [weak self] in self?.setAllGroups(collapsed: true) },
            ClosureMenuItem(title: "Expand All Groups") { [weak self] in self?.setAllGroups(collapsed: false) },
            NSMenuItem.separator(),
        ]
        items[1].isEnabled = canCollapseAll
        items[2].isEnabled = hasFoldedGroups
        for (i, it) in items.enumerated() { base.insertItem(it, at: i) }
        return MenuImages.decorate(base)
    }

    /// QA: the headers as drawn ("Documents · 3"), folded ones marked "▸ ".
    var qaGroups: [String] {
        headers.map { (collapsedGroups.contains($0.id) ? "▸ " : "") + $0.title + " · " + $0.nodes.count.formatted() }
    }
    /// QA: a header's row, by its title.
    func qaHeaderRow(_ title: String) -> Int? {
        guard let h = headers.first(where: { $0.title == title }) else { return nil }
        let r = outline.row(forItem: h)
        return r >= 0 ? r : nil
    }
    /// QA: the header's right-click menu, by title.
    func qaHeaderMenu(_ title: String) -> NSMenu? {
        headers.first { $0.title == title }.map(headerMenu(for:))
    }
    /// QA: a header is never a drop target: the folder the drop would go to on that row.
    func qaDropFolder(onRow r: Int) -> String {
        dropTarget(r >= 0 ? outline.item(atRow: r) : nil)?.item.path ?? targetFolder
    }

    /// The row a drop on `item` goes into: a folder, a file's folder. nil (this folder): a header, the empty area, a top-level file.
    private func dropTarget(_ item: Any?) -> ListNode? {
        guard let n = item as? ListNode else { return nil }
        return n.item.isFolder ? n : n.parent
    }

    // MARK: Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if Self.isNoFile(item) { return 0 }
        guard let node = item as? ListNode else { return top.count }
        if node.children == nil { node.children = loadChildren(of: node) }
        guard node.waits else { return node.children?.count ?? 0 }
        // The grey row is no file: the checks for headers count it too.
        outline.hasHeaders = true
        return 1
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? ListNode else { return top[index] }
        guard let children = node.children, children.indices.contains(index) else { return node.greyRow }
        return children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? ListNode)?.item.isFolder ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item is GroupHeader }

    /// A header is never selected: an arrow key onto one goes on to the next row past it, the way the key went.
    func outlineView(_ outlineView: NSOutlineView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        guard outline.hasHeaders else { return proposed }
        let isHeader = { (r: Int) in Self.isNoFile(outlineView.item(atRow: r)) }
        guard proposed.contains(where: isHeader) else { return proposed }
        let current = outlineView.selectedRowIndexes
        var files = proposed.filteredIndexSet { !isHeader($0) }
        let added = proposed.subtracting(current)
        // ⇧-arrow shrinking a selection back onto a header: the header drops out, nothing is added past it.
        if proposed.count > 1, !current.subtracting(proposed).isEmpty { return files }
        if added.count == 1, let r = added.first, isHeader(r) {
            let step = r < (current.first ?? -1) ? -1 : 1
            var n = r + step
            while n >= 0, n < outlineView.numberOfRows, isHeader(n) { n += step }
            if n >= 0, n < outlineView.numberOfRows {
                if proposed.count == 1 { return IndexSet(integer: n) }
                files.insert(n)
            } else if proposed.count == 1 {
                return current
            }
        }
        return files
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        if item is GroupHeader { return GroupRowView() }
        if item is PlaceholderRow { return PlaceholderRowView() }
        let rv = FileRowView.reused(in: outlineView)
        rv.activePane = outline.activePane
        rv.canStartGlow = model?.isSearch != true
        if let it = (item as? ListNode)?.item {
            rv.path = it.path
            rv.words = { [weak self] in
                RowWords.of(it, size: self?.model?.size(of: it) ?? -1, owner: CompareMarks.owner(of: self?.delegate),
                            search: self?.model?.isSearch == true)
            }
        }
        return rv
    }

    private func show(_ h: GroupHeader, in cell: GroupHeaderView) {
        cell.show(title: h.title, count: h.nodes.count, collapsed: collapsedGroups.contains(h.id))
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        if let h = item as? GroupHeader {
            // 1 view across every column.
            guard tableColumn == nil else { return nil }
            let id = NSUserInterfaceItemIdentifier("groupHeader")
            let cell = (outlineView.makeView(withIdentifier: id, owner: nil) as? GroupHeaderView) ?? {
                let c = GroupHeaderView()
                c.identifier = id
                return c
            }()
            show(h, in: cell)
            return cell
        }
        if let p = item as? PlaceholderRow, let id = tableColumn?.identifier, let col = ListColumn(rawValue: id.rawValue) {
            return PlaceholderCell.make(in: outlineView, index: p.index, name: col == .name, alignRight: col.alignRight)
        }
        guard let node = item as? ListNode, let id = tableColumn?.identifier, let col = ListColumn(rawValue: id.rawValue) else { return nil }
        let it = node.item
        if col == .name {
            let cell = (outlineView.makeView(withIdentifier: id, owner: nil) as? NameCellView) ?? {
                let c = NameCellView()
                c.identifier = id
                return c
            }()
            cell.name.stringValue = it.name.singleLine
            cell.name.font = NameCellView.font(for: it)
            cell.name.textColor = Theme.fg
            cell.name.isEditable = false
            cell.name.delegate = self
            cell.icon.image = Icons.icon(for: it)
            // Cut, waiting for a paste: the name fades, its icon more (Windows Explorer).
            let cut = CutState.contains(it.path)
            cell.icon.alphaValue = it.isHidden || cut ? 0.5 : 1
            cell.alphaValue = cut ? Theme.fade : 1
            cell.dot.isHidden = !(Theme.settings.newTodayMarker && it.isNew(since: dayStart))
            showMarks(of: it, in: cell)
            return cell
        }
        let cell = (outlineView.makeView(withIdentifier: id, owner: nil) as? TextCellView) ?? {
            let c = TextCellView()
            c.identifier = id
            return c
        }()
        cell.alignRight = col.alignRight
        let font = Theme.listFont(size: max(9, Theme.listSize - 1))
        let size = model?.size(of: it) ?? -1
        if let parts = col.sizeParts(it, size: size) {
            cell.showSize(parts, font: font)
        } else {
            cell.showText(col.text(it, size: size, scopes: model?.diskSearch?.scopes ?? []), font: font)
        }
        if col == .folder {
            // The searched folder's name and the last folder both say something: a narrow column drops the middle.
            cell.text.lineBreakMode = .byTruncatingMiddle
            cell.toolTip = it.parent.abbreviatingHome
        }
        // The column says "Excel"; the tooltip has macOS's whole words.
        if col == .kind { cell.toolTip = Format.kind(it) }
        cell.text.textColor = Theme.muted
        return cell
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? ListNode else { return }
        expandedPaths.insert(node.item.path)
        if node.watchID == nil, !ArchiveCache.shared.isInsideResolved(node.item.path) {
            node.watchID = FolderWatch.shared.subscribe(node.item.path) { [weak self, weak node] in
                guard let self, let node, node.children != nil else { return }
                guard self.editingNode == nil else {
                    self.deferredReload = true
                    return
                }
                node.children = self.loadChildren(of: node)
                let selected = Set(self.selectedItems.map(\.path))
                self.outline.reloadItem(node, reloadChildren: true)
                self.contents = nil
                self.delegate?.fileViewRowsChanged()
                self.select(paths: Array(selected), scroll: false)
            }
        }
        if !restoringExpansion {
            autosize()
            delegate?.fileViewRowsChanged()
        }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? ListNode else { return }
        expandedPaths.remove(node.item.path)
        unwatch(node)
        node.children = nil
        node.listing = NestedListing()
        autosize()
        delegate?.fileViewRowsChanged()
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        delegate?.fileViewSelectionChanged()
    }

    /// QA: the sort rank marks on the headings themselves (e.g. {"kind": "1", "modified": "2"}, {} with 1 sort).
    /// "not drawn" when the heading's picture has no number where it belongs.
    var qaSortMarks: [String: String] {
        var out: [String: String] = [:]
        for (i, col) in outline.tableColumns.enumerated() {
            guard let cell = col.headerCell as? SortHeaderCell, let mark = cell.mark else { continue }
            // The same heading with the other number: the pictures differ only if the number is drawn.
            let real = qaMarkPicture(i, cell)
            cell.mark = .init(rank: 3 - mark.rank, ascending: mark.ascending)
            let other = qaMarkPicture(i, cell)
            cell.mark = mark
            out[col.identifier.rawValue] = real != nil && real != other ? "\(mark.rank)" : "not drawn"
        }
        return out
    }

    /// QA: what VoiceOver hears for the headings that sort, while 2 do.
    var qaSortSpoken: [String: String] {
        outline.tableColumns.reduce(into: [:]) { out, col in
            if (col.headerCell as? SortHeaderCell)?.mark != nil { out[col.identifier.rawValue] = col.headerCell.accessibilityLabel() ?? "" }
        }
    }

    /// QA: the heading's picture just before its arrow, where the number is.
    private func qaMarkPicture(_ column: Int, _ cell: SortHeaderCell) -> Data? {
        let rect = sortHeader.headerRect(ofColumn: column)
        let arrow = cell.sortIndicatorRect(forBounds: rect)
        let area = NSRect(x: arrow.minX - 10, y: rect.minY, width: 9, height: rect.height)
        guard area.minX >= rect.minX, let rep = sortHeader.bitmapImageRepForCachingDisplay(in: area) else { return nil }
        sortHeader.cacheDisplay(in: area, to: rep)
        return rep.tiffRepresentation
    }

    /// QA: the files' names as the rows show them, from the top: group by group, with those inside open folders.
    var qaRowNames: [String] {
        (0..<outline.numberOfRows).compactMap { (outline.item(atRow: $0) as? ListNode)?.item.name }
    }

    private static func sortTitle(_ key: SortKey) -> String {
        BrowserWindowController.sortTitles.first { $0.0 == key }?.1 ?? key.rawValue
    }

    /// The header's sort arrow, "1" / "2" marks and tooltips follow the model.
    private var syncingSort = false
    private func syncSortIndicator(_ model: FolderModel) {
        let order = model.sort
        let firstTitle = Self.sortTitle(order.key)
        var newMarks: [String: SortHeaderView.Mark] = [:]
        var hasFirstColumn = false
        for col in outline.tableColumns {
            guard col.sortDescriptorPrototype != nil, let listCol = ListColumn(rawValue: col.identifier.rawValue), listCol != .folder else {
                col.headerToolTip = nil
                continue
            }
            let key = listCol.sortKey
            if key == order.key {
                hasFirstColumn = true
                col.headerToolTip = "Sorted first. Shift-click another heading to sort within it."
                if order.then != nil { newMarks[col.identifier.rawValue] = .init(rank: 1, ascending: order.ascending) }
            } else if let then = order.then, key == then.key {
                col.headerToolTip = "Sorted second, within \(firstTitle). Shift-click to reverse."
                newMarks[col.identifier.rawValue] = .init(rank: 2, ascending: then.ascending)
            } else {
                col.headerToolTip = "Click to sort. Shift-click to sort within \(firstTitle)."
            }
        }
        let want: [NSSortDescriptor] = hasFirstColumn ? [NSSortDescriptor(key: order.key.rawValue, ascending: order.ascending)] : []
        let cur = outline.sortDescriptors
        let sameDescs = cur.count == want.count && zip(cur, want).allSatisfy { $0.key == $1.key && $0.ascending == $1.ascending }
        if !sameDescs {
            syncingSort = true
            outline.sortDescriptors = want
            syncingSort = false
        }
        sortHeader.marks = newMarks
    }

    func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !syncingSort, let sd = outlineView.sortDescriptors.first, let rawKey = sd.key,
              let key = SortKey(rawValue: rawKey), let model else { return }
        delegate?.fileView(sort: model.sort.clicking(key))
        syncSortIndicator(model)
    }

    // MARK: Auto-size (SPEC 3.3)

    /// Every column fits its content. The name column takes the longest name, up to what the others leave.
    /// The narrowest Kind gets: most of its words still show whole ("Archive"), only the longest are cut.
    static func leastKind(_ font: NSFont) -> CGFloat { ceil(textWidth("Archive", font: font) + 14) }

    /// What the widths are measured from, as the last `autosize()` found it: another text size or another width of the pane
    /// measures the same words.
    private struct Contents {
        /// The 150 longest names, each with its depth.
        var names: [(item: FileItem, level: Int)] = []
        /// Every different text of the other columns.
        var texts: [ListColumn: Set<String>] = [:]
        /// The day they are from: "today" and "3 days ago" are others tomorrow.
        let day = startOfDay()
    }
    /// Nil once the rows, their badges or their tags changed without `autosize()`: the next `fit()` looks at every row again.
    private var contents: Contents?

    /// What the columns were last fitted to: another folder, other columns or another text size fits them again.
    private struct FitKey: Equatable {
        let folder: String
        let columns: [ListColumn]
        let font: NSFont
    }
    private var fittedFor: FitKey?
    /// The widths as `fitColumns()` left them.
    private var fitted: [CGFloat] = []

    /// A column has another width than Filee gave it: a person dragged its edge (or double-clicked it). All of them stay
    /// as they are then, whatever is sorted, added or resized, until `FitKey` changes.
    private var dragged: Bool {
        guard let model, let fittedFor, fittedFor == fitKey(model) else { return false }
        return fitted != outline.tableColumns.map(\.width)
    }

    private func fitKey(_ model: FolderModel) -> FitKey {
        FitKey(folder: model.historyKey, columns: columns, font: Theme.listFont())
    }

    /// The text size or the pane's width changed, the rows didn't: the widths from what was found last, if it still holds.
    private func fit() {
        if contents?.day == startOfDay() { fitColumns() } else { autosize() }
    }

    /// QA: how often the whole folder was gone through for the widths.
    private(set) var qaMeasures = 0
    /// QA: the columns' widths, a hidden one 0.
    var qaWidths: [String: Double] {
        Dictionary(uniqueKeysWithValues: outline.tableColumns.map { ($0.identifier.rawValue, $0.isHidden ? 0 : Double($0.width)) })
    }

    func autosize() {
        guard let model else { return }
        qaMeasures += 1
        // Rows with their depth. Big folders: the top level only (children rarely hold the longest name).
        var rows: [(FileItem, Int)] = []
        if outline.numberOfRows <= 3000 {
            for r in 0..<outline.numberOfRows {
                if let n = outline.item(atRow: r) as? ListNode { rows.append((n.item, outline.level(forRow: r))) }
            }
        } else {
            rows = roots.map { ($0.item, 0) }
        }
        // Dates, sizes and kinds have few distinct widths: a sample of 300 rows, plus every kind, is enough.
        let stride = max(1, rows.count / 300)
        let sample = Swift.stride(from: 0, to: rows.count, by: stride).map { rows[$0].0 }
        var found = Contents()
        for c in columns {
            switch c {
            case .name:
                // Measure the longest names only: the 150 longest by character count.
                found.names = rows.map { ($0, $0.0.name.utf16.count + $0.1 * 3) }.sorted { $0.1 > $1.1 }.prefix(150).map(\.0)
            case .kind:
                var exts = Set<String>()
                for (it, _) in rows where exts.insert(it.isFolder ? "/" : it.ext).inserted { found.texts[c, default: []].insert(Format.shortKind(it)) }
            case .size:
                break
            default:
                for it in sample { found.texts[c, default: []].insert(c.text(it, size: model.size(of: it), scopes: model.diskSearch?.scopes ?? [])) }
            }
        }
        contents = found
        wordWidths = [:]
        fitColumns()
    }

    private struct Word: Hashable {
        let text: String
        let font: NSFont
    }
    private var wordWidths: [Word: CGFloat] = [:]

    /// `textWidth`, once for each word and font: a sliding panel asks for the same ones at every frame.
    private func wordWidth(_ s: String, font: NSFont) -> CGFloat {
        let word = Word(text: s, font: font)
        if let w = wordWidths[word] { return w }
        let w = textWidth(s, font: font)
        wordWidths[word] = w
        return w
    }

    /// The columns that hide, whole, when larger text leaves the name too little room, in this order (`ColumnFit.hidden`).
    private static let giveWay: [ListColumn] = [.kind, .ext, .items, .added, .created, .modified, .size]

    /// The widths for the text size there is now.
    private func fitColumns() {
        guard let model, let contents else { return }
        outline.sizeHeadings()
        guard !dragged else { return }
        defer {
            fittedFor = fitKey(model)
            fitted = outline.tableColumns.map(\.width)
        }
        let small = Theme.listFont(size: max(9, Theme.listSize - 1))
        let bold = Theme.listFont(bold: true)
        let regular = Theme.listFont()
        var widths: [ListColumn: CGFloat] = [:]
        let headerFont = Theme.headingFont
        func headingWidth(_ c: ListColumn) -> CGFloat {
            wordWidth(c.title, font: headerFont) + 24
                + (sortHeader.marks[c.rawValue] == nil ? 0 : SortHeaderView.markExtraWidth + SortHeaderCell.markGrowth)
        }
        for c in columns {
            var w = headingWidth(c)
            switch c {
            case .name:
                let iconSpace = NameCellView.iconX + Theme.listIcon + NameCellView.iconGap + 10
                let owner = CompareMarks.owner(of: delegate)
                let cloud = CloudStatusCache.shared.showsBadges(in: model.path) ? 1 : 0
                var measured: [(name: (item: FileItem, level: Int), width: CGFloat)] = []
                for (it, level) in contents.names {
                    // A cloud badge, a compare mark and a Git tag each need their own room after the name.
                    let badges = cloud + (CompareMarks.hasBadge(it.path, owner: owner) ? 1 : 0) + (GitCenter.shared.mark(for: it) == nil ? 0 : 1)
                    let wide = wordWidth(it.name, font: it.isFolder ? bold : regular) + iconSpace + CGFloat(level) * outline.indentationPerLevel + 16
                        + NameCellView.badgeRoom(badges)
                    w = max(w, wide)
                    measured.append(((it, level), wide))
                }
                // The widest stay the widest at another text size: the next one measures only those.
                self.contents?.names = measured.sorted { $0.width > $1.width }.prefix(20).map(\.name)
            case .size:
                // Room for the widest size there is, whatever the folder holds: folder sizes come in later (⌃⌘S).
                w = max(w, TextCellView.sizeColumnWidth(small))
            default:
                let measured = (contents.texts[c] ?? []).map { ($0, wordWidth($0, font: small)) }.sorted { $0.1 > $1.1 }
                if let widest = measured.first { w = max(w, widest.1 + 14) }
                self.contents?.texts[c] = Set(measured.prefix(20).map(\.0))
            }
            // Grey rows: room for names and dates still to come, so the columns don't jump as they arrive.
            if !placeholders.isEmpty { w = max(w, wordWidth(c == .name ? "A file with a name of ordinary length.pdf" : "3 days ago", font: regular)) }
            widths[c] = ceil(w)
        }
        let gap = outline.intercellSpacing.width, room = scroll.contentSize.width, text = Double(Theme.listSize)
        let minKind = max(Self.leastKind(small), sortHeader.marks[ListColumn.kind.rawValue] == nil ? 0 : ceil(headingWidth(.kind)))
        // Larger text: whole columns hide before the names are cut short. Where (search results) drops its middle first.
        let larger = text > ColumnFit.standardText, minName = CGFloat(ColumnFit.minName(text: text))
        let giving = Self.giveWay.filter { columns.contains($0) }
        let least = giving.map { Double(min(widths[$0] ?? 60, $0 == .kind ? minKind : .infinity)) }
        let kept = widths[.folder].map { Double(min($0, larger ? minName : .infinity) + gap) } ?? 0
        let hidden = Set(giving.prefix(ColumnFit.hidden(name: Double(widths[.name] ?? 0), giving: least, kept: kept, gap: Double(gap),
                                                        available: Double(room), text: text)))
        var othersShow = false
        for col in outline.tableColumns {
            let hide = ListColumn(rawValue: col.identifier.rawValue).map { hidden.contains($0) } ?? false
            if col.isHidden != hide {
                col.isHidden = hide
                othersShow = true
            }
        }
        let shown = columns.filter { !hidden.contains($0) }
        // The table adds the spacing after every column, the last one too: with 1 less it was wider than the pane.
        let available = room - CGFloat(shown.count) * gap
        if larger, let whole = widths[.folder] {
            let rest = shown.filter { $0 != .folder }.reduce(CGFloat(0)) { $0 + ($1 == .kind ? min(widths[$1] ?? 60, minKind) : widths[$1] ?? 60) }
            widths[.folder] = min(whole, max(minName, available - rest))
        }
        let others = shown.filter { $0 != .name && $0 != .kind }.reduce(CGFloat(0)) { $0 + (widths[$1] ?? 60) }
        let fit = ColumnFit.widths(name: Double(widths[.name] ?? 0), kind: shown.contains(.kind) ? widths[.kind].map { Double($0) } : nil,
                                   minKind: Double(minKind), others: Double(others), available: Double(available))
        widths[.name] = CGFloat(fit.name)
        widths[.kind] = fit.kind.map { CGFloat($0) }
        let visible = outline.tableColumns.filter { !$0.isHidden }
        var ends: [CGFloat] = []
        for col in visible {
            guard let c = ListColumn(rawValue: col.identifier.rawValue), let w = widths[c] else {
                ends.append(col.width)
                continue
            }
            // Dragged narrower, Size stops where its digits would be cut.
            if c == .size { col.minWidth = min(w, TextCellView.sizeColumnWidth(small)) }
            ends.append(min(max(w, col.minWidth), col.maxWidth))
        }
        // The last column takes any space left, so the header line runs to the edge. Every column is set once, and only to
        // another width: each change lays out every row on screen, at every frame of a sliding panel.
        let total = ends.reduce(0, +)
        if total < available, let last = ends.last { ends[ends.count - 1] = last + available - total }
        for (col, w) in zip(visible, ends) where col.width != w { col.width = w }
        guard othersShow, let last = visible.last else { return }
        // Once more: when columns hide, the table goes on answering the old width for the one that is last now, and its cells and
        // heading take that (bug 63: "158 B" read "1 B").
        let width = last.width
        last.width = width + 1
        last.width = width
    }

    // MARK: Selection

    var selectedItems: [FileItem] {
        outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? ListNode)?.item }
    }

    var hasSelection: Bool { !outline.selectedRowIndexes.isEmpty }

    func comparisonRows(in model: FolderModel, marks: [String: PaneCompare.Mark]) -> DifferenceMap {
        if headers.isEmpty, expandedPaths.isEmpty {
            let items = roots.enumerated().map {
                DifferenceMap.Item(name: $0.element.item.name, row: $0.offset, mark: marks[$0.element.item.name])
            }
            return DifferenceMap(rowCount: top.count, items: items)
        }
        var items: [DifferenceMap.Item] = []
        items.reserveCapacity(roots.count)
        var row = 0
        func append(_ node: ListNode, compared: Bool) {
            if compared { items.append(.init(name: node.item.name, row: row, mark: marks[node.item.name])) }
            row += 1
            if expandedPaths.contains(node.item.path) {
                if node.waits { row += 1 }
                for child in node.children ?? [] { append(child, compared: false) }
            }
        }
        for entry in top {
            if let header = entry as? GroupHeader {
                if collapsedGroups.contains(header.id) {
                    for node in header.nodes { items.append(.init(name: node.item.name, row: row, mark: marks[node.item.name])) }
                }
                row += 1
            } else if let node = entry as? ListNode {
                append(node, compared: true)
            } else { row += 1 }
        }
        return DifferenceMap(rowCount: row, items: items)
    }

    func selectedComparisonRow(in map: DifferenceMap) -> Int? { outline.selectedRowIndexes.first }

    func leaveScrollBarRoom(_ width: CGFloat) { scroll.leaveScrollBarRoom(width) }

    @discardableResult func reveal(path: String, select: Bool) -> Bool {
        guard let node = nodeCache[path], roots.contains(where: { $0 === node }) else { return false }
        if let header = headers.first(where: { h in collapsedGroups.contains(h.id) && h.nodes.contains { $0 === node } }) {
            guard select else {
                scroll.revealFileRect(outline.rect(ofRow: outline.row(forItem: header)))
                return true
            }
            toggleGroup(header)
        }
        let row = outline.row(forItem: node)
        guard row >= 0 else { return false }
        if select { outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        scroll.revealFileRect(outline.rect(ofRow: row))
        return true
    }

    func select(paths: [String], scroll doScroll: Bool) {
        var rows = IndexSet()
        if paths.count <= 64 {
            // A few paths: row(forItem:) for each. It walks the rows, so it's no way to carry 50,000 (77 s in the worst suite).
            var missing: Set<String> = []
            for p in paths {
                if let n = nodeCache[p], case let r = outline.row(forItem: n), r >= 0 { rows.insert(r) } else { missing.insert(p) }
            }
            // Children of expanded folders aren't in the cache: scan the rows only for those. Nothing expanded: no such rows
            // (a scan of 50,000 rows for the last folder's selection cost 100 ms per folder opened).
            if !missing.isEmpty, !expandedPaths.isEmpty {
                for r in 0..<outline.numberOfRows {
                    if let n = outline.item(atRow: r) as? ListNode, missing.contains(n.item.path) { rows.insert(r) }
                }
            }
        } else if expandedPaths.isEmpty {
            // Nothing expanded: row i is top[i] (a root, or a group header). 1 pass over the top level.
            let wanted = Set(paths)
            for (i, n) in top.enumerated() {
                if let n = n as? ListNode, wanted.contains(n.item.path) { rows.insert(i) }
            }
        } else {
            let wanted = Set(paths)
            for r in 0..<outline.numberOfRows {
                if let n = outline.item(atRow: r) as? ListNode, wanted.contains(n.item.path) { rows.insert(r) }
            }
        }
        outline.selectRowIndexes(rows, byExtendingSelection: false)
        if doScroll, let first = rows.first { outline.scrollRowToVisible(first) }
    }

    /// The pane's fallback selection after a reload: a folded group stays folded (no selection then).
    func selectVisible(_ index: Int) { selectVisible(index, reveal: false) }

    private func selectVisible(_ index: Int, reveal: Bool) {
        guard index >= 0, index < roots.count else { return }
        var row = outline.row(forItem: roots[index])
        // In a folded group: only the filter's best match opens it.
        if row < 0, reveal, let h = headers.first(where: { $0.nodes.contains { $0 === roots[index] } }), collapsedGroups.contains(h.id) {
            toggleGroup(h)
            row = outline.row(forItem: roots[index])
        }
        guard row >= 0 else { return }
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        outline.scrollRowToVisible(row)
    }

    func selectLast() {
        var row = outline.numberOfRows - 1
        // The last group folded: its header isn't an item, the last row above it is.
        while row >= 0, Self.isNoFile(outline.item(atRow: row)) { row -= 1 }
        guard row >= 0 else { return }
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        outline.scrollRowToVisible(row)
    }

    var targetFolder: String {
        model?.path ?? NSHomeDirectory()
    }

    func expandSelected(_ expand: Bool) -> Bool {
        let nodes = outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? ListNode }
        guard !nodes.isEmpty else { return false }
        for n in nodes where n.item.isFolder {
            if expand { outline.expandItem(n) } else { outline.collapseItem(n) }
        }
        return true
    }

    func expandAll(_ expand: Bool) -> Bool {
        let nodes = (0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? ListNode }
        let selected = selectedItems.map(\.path)
        if expand {
            // 1 level per call: a whole tree at once can mean 1,000s of folders, each with its own watch.
            let closed = nodes.filter { $0.item.isFolder && !outline.isItemExpanded($0) }
            guard !closed.isEmpty else { return false }
            restoringExpansion = true
            for n in closed { outline.expandItem(n) }
            restoringExpansion = false
            autosize()
        } else {
            let open = roots.filter { outline.isItemExpanded($0) }
            guard !open.isEmpty else { return false }
            for n in open { outline.collapseItem(n) }
            expandedPaths = []
            // A selected row inside a closed folder selects its top folder instead.
            let rootPaths = Set(roots.map(\.item.path))
            let tops = selected.map { path in rootPaths.first { path == $0 || path.hasPrefix($0 + "/") } ?? path }
            select(paths: Array(Set(tops)), scroll: true)
            return true
        }
        select(paths: selected, scroll: false)
        delegate?.fileViewRowsChanged()
        return true
    }

    func screenFrame(of path: String) -> NSRect? {
        for r in 0..<outline.numberOfRows {
            guard let n = outline.item(atRow: r) as? ListNode, n.item.path == path else { continue }
            guard let cell = outline.view(atColumn: 0, row: r, makeIfNecessary: false) as? NameCellView,
                  let window = outline.window else { return nil }
            let rect = cell.convert(cell.icon.frame, to: nil)
            return window.convertToScreen(rect)
        }
        return nil
    }

    @objc private func doubleClicked() {
        let row = outline.clickedRow
        guard row >= 0, let n = outline.item(atRow: row) as? ListNode else { return }
        delegate?.fileView(open: n.item)
    }

    // MARK: Inline rename

    var isRenaming: Bool { editingNode != nil }

    /// The cloud badge, compare mark and Git tag after a name.
    private func showMarks(of it: FileItem, in cell: NameCellView) {
        cell.showCloud(CloudStatusCache.shared.badge(for: it))
        cell.showCompare(it.path, owner: CompareMarks.owner(of: delegate))
        cell.showGit(GitCenter.shared.mark(for: it))
    }

    func beginInlineRename() -> Bool {
        let rows = outline.selectedRowIndexes
        guard rows.count == 1, let row = rows.first, let node = outline.item(atRow: row) as? ListNode,
              let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NameCellView else { return false }
        guard !ArchiveCache.shared.isInsideResolved(node.item.path) else { return false }
        outline.scrollRowToVisible(row)
        editingNode = node
        cell.name.stringValue = node.item.name
        cell.name.isEditable = true
        cell.name.isSelectable = true
        cell.name.textColor = Theme.fg
        // The whole column for the new name: its marks come back when the edit ends.
        cell.showCloud(nil)
        cell.compare.show(nil, size: NameCellView.cloudSize)
        cell.showGit(nil)
        cell.hideUndo()
        cell.layoutSubtreeIfNeeded()
        outline.window?.makeFirstResponder(cell.name)
        if let editor = cell.name.currentEditor() {
            let stem = node.item.isFolder ? node.item.name : node.item.stem
            editor.selectedRange = NSRange(location: 0, length: (stem as NSString).length)
        }
        return true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            let node = editingNode
            if let node { (control as? NSTextField)?.stringValue = node.item.name.singleLine }
            editingNode = nil
            endEditing(control, of: node)
            runDeferredReload()
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        let node = editingNode
        editingNode = nil
        endEditing(field, of: node)
        guard let node else { return }
        let newName = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if newName.isEmpty || newName == node.item.name {
            field.stringValue = node.item.name.singleLine
            runDeferredReload()
            return
        }
        // The rename reloads the list: never inside an AppKit table update that ended this edit.
        DispatchQueue.main.async { [weak self] in self?.delegate?.fileView(rename: node.item, to: newName) }
        runDeferredReload()
    }

    /// After the rename: the reload it held back, unless the rename's own reload already ran.
    private func runDeferredReload() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.deferredReload, self.editingNode == nil else { return }
            self.modelChanged(reloaded: true)
        }
    }

    private func cancelInlineRename() {
        guard let node = editingNode else { return }
        editingNode = nil
        let row = outline.row(forItem: node)
        guard row >= 0, let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? NameCellView else { return }
        cell.name.abortEditing()
        cell.name.stringValue = node.item.name.singleLine
        endEditing(cell.name, of: node)
    }

    private func endEditing(_ control: NSControl, of node: ListNode?) {
        guard let field = control as? NSTextField else { return }
        if let node, let cell = field.superview as? NameCellView {
            showMarks(of: node.item, in: cell)
            cell.needsLayout = true
        }
        field.isEditable = false
        field.isSelectable = false
        outline.window?.makeFirstResponder(outline)
    }

    // MARK: Drag and drop

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let item = (item as? ListNode)?.item else { return nil }
        // Called for each dragged row: a test of the path alone. Out of an archive only as a copy.
        let archive = ArchiveCache.shared.isInside(item.path)
        outlineView.setDraggingSourceOperationMask(archive ? .copy : [.copy, .move, .link], forLocal: false)
        outlineView.setDraggingSourceOperationMask(archive ? .copy : [.copy, .move], forLocal: true)
        return item.url as NSURL
    }

    /// Calm motion: the dragged rows lift away while the drag lasts.
    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItems draggedItems: [Any]) {
        liftedPaths = Set(draggedItems.compactMap { ($0 as? ListNode)?.item.path })
        setLifted(true)
    }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        setLifted(false)
        liftedPaths = []
    }

    private var liftedPaths: Set<String> = []

    /// QA: the rows that are lifted now.
    var qaLiftedCount: Int { liftedPaths.count }

    func setLifted(_ lifted: Bool) {
        outline.enumerateAvailableRowViews { rv, _ in
            guard let r = rv as? FileRowView, let p = r.path, liftedPaths.contains(p) else { return }
            r.setLifted(lifted)
        }
    }

    /// QA: a drag that starts and ends, without the mouse (QA drops real input).
    func qaLift(_ paths: [String]) {
        liftedPaths = Set(paths)
        setLifted(true)
    }

    /// Cloud statuses read in the background: the name cells of those rows on screen draw their badge again.
    @objc private func cloudChanged(_ n: Notification) {
        // Badges take room after the names.
        contents = nil
        guard editingNode == nil, let paths = n.userInfo?["paths"] as? Set<String> else { return }
        // A compare mark takes room after its name: the column grows for it.
        if n.name == CompareMarks.changed { autosize() }
        let col = outline.column(withIdentifier: NSUserInterfaceItemIdentifier(ListColumn.name.rawValue))
        guard col >= 0 else { return }
        var rows = IndexSet()
        // Also the rows AppKit keeps ready just out of view: they scroll in as they are.
        outline.enumerateAvailableRowViews { _, r in
            if let node = self.outline.item(atRow: r) as? ListNode, paths.contains(node.item.path) { rows.insert(r) }
        }
        if !rows.isEmpty { outline.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: col)) }
    }

    /// The Git status is in: the rows on screen show their tags, without a reload.
    @objc private func gitChanged() {
        contents = nil
        let col = outline.column(withIdentifier: NSUserInterfaceItemIdentifier(ListColumn.name.rawValue))
        guard editingNode == nil, col >= 0 else { return }
        var cut = false
        outline.enumerateAvailableRowViews { rv, row in
            guard let node = self.outline.item(atRow: row) as? ListNode, col < rv.numberOfColumns,
                  let cell = rv.view(atColumn: col) as? NameCellView else { return }
            cell.showGit(GitCenter.shared.mark(for: node.item))
            cut = cut || cell.gitCutsName
        }
        // The columns move only when a tag would cut a name.
        if cut { autosize() }
    }

    /// The copy fill moved on: the rows on screen redraw it.
    @objc private func rowProgressChanged() {
        outline.enumerateAvailableRowViews { rv, _ in (rv as? FileRowView)?.updateFill(animated: true) }
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        // Dropping between rows, on a file or on a group header: the folder that holds them.
        let target = dropTarget(item)
        if target == nil {
            outlineView.setDropItem(nil, dropChildIndex: NSOutlineViewDropOnItemIndex)
        } else if index != NSOutlineViewDropOnItemIndex || target !== (item as? ListNode) {
            outlineView.setDropItem(target, dropChildIndex: NSOutlineViewDropOnItemIndex)
        }
        // Search results come from many folders: a drop goes only onto a folder among them, never "here".
        if target == nil, model?.isSearch == true { return [] }
        let folder = target?.item.path ?? targetFolder
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        if urls.contains(where: { $0.path == folder || ($0.deletingLastPathComponent().path == folder && info.draggingSource as AnyObject? === outlineView) }) { return [] }
        return dragOperation(info, into: folder, urls: urls)
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        if item == nil, model?.isSearch == true { return false }
        let folder = (item as? ListNode)?.item.path ?? targetFolder
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        let op = dragOperation(info, into: folder, urls: urls)
        return delegate?.fileView(drop: urls, into: folder, copy: op == .copy) ?? false
    }
}

/// Copy across volumes, move on the same volume. ⌥ forces a copy, ⌘ a move (Finder's rules).
func dragOperation(_ info: NSDraggingInfo, into folder: String, urls: [URL]) -> NSDragOperation {
    guard !urls.isEmpty, !ArchiveCache.shared.isInsideResolved(folder) else { return [] }
    let mask = info.draggingSourceOperationMask
    if urls.contains(where: { ArchiveCache.shared.isInside($0.path) }) { return mask.contains(.copy) ? .copy : [] }
    let flags = NSEvent.modifierFlags
    if flags.contains(.option), mask.contains(.copy) { return .copy }
    if flags.contains(.command), mask.contains(.move) { return .move }
    let same = urls.allSatisfy { FileOps.sameVolume($0.path, folder) }
    if same, mask.contains(.move) || mask.contains(.generic) { return .move }
    return mask.contains(.copy) ? .copy : []
}

/// A Group By header's row: opaque (it floats at the top while its rows scroll), a hairline under it.
final class GroupRowView: NSTableRowView {
    override func drawBackground(in dirtyRect: NSRect) {
        Theme.bg.setFill()
        bounds.intersection(dirtyRect).fill()
        Theme.line.setFill()
        NSRect(x: 0, y: isFlipped ? bounds.maxY - 1 : 0, width: bounds.width, height: 1).intersection(dirtyRect).fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {}
}

/// A Group By header: ▾ or ▸, the group's name in bold, its count in grey. 1 click folds or opens it.
final class GroupHeaderView: NSTableCellView {
    let chevron = NSImageView()
    let title = NSTextField(labelWithString: "")
    let count = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        chevron.imageScaling = .scaleProportionallyDown
        chevron.skippedByVoiceOver()
        title.lineBreakMode = .byTruncatingTail
        count.lineBreakMode = .byClipping
        for v in [chevron, title, count] as [NSView] { addSubview(v) }
        textField = title
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(title t: String, count n: Int, collapsed: Bool) {
        let size = max(9, Theme.listSize - 1)
        chevron.image = Icons.symbol(collapsed ? "chevron.right" : "chevron.down", size: (size * 0.85).rounded())
        chevron.contentTintColor = Theme.muted
        title.stringValue = t
        title.font = Theme.listFont(bold: true, size: size)
        title.textColor = Theme.fg
        count.stringValue = n.formatted()
        count.font = Theme.listFont(size: size)
        count.textColor = Theme.muted
        toolTip = (collapsed ? "Show " : "Hide ") + Count.of(n, "item", "items") + " (⌥-click: every group)"
        setAccessibilityRole(.disclosureTriangle)
        setAccessibilityLabel(t + ", " + Count.of(n, "item", "items") + (collapsed ? ", collapsed" : ", expanded"))
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let c = chevron.image?.size.width ?? 12
        chevron.frame = NSRect(x: Theme.Space.s, y: (h - c) / 2, width: c, height: c)
        title.sizeToFit()
        count.sizeToFit()
        let x = chevron.frame.maxX + Theme.Space.s
        let tw = min(title.frame.width, max(0, bounds.width - x - count.frame.width - 2 * Theme.Space.s))
        title.frame = NSRect(x: x, y: (h - title.frame.height) / 2, width: tw, height: title.frame.height)
        count.frame = NSRect(x: title.frame.maxX + Theme.Space.s, y: (h - count.frame.height) / 2, width: count.frame.width, height: count.frame.height)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let ov = superview?.superview as? FileOutlineView else { return false }
        let r = ov.row(for: self)
        guard r >= 0 else { return false }
        ov.onHeaderClick?(r, false)
        return true
    }
}
