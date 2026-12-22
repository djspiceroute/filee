import AppKit
import FileeCore

/// The folders under the path field while a path is typed (SPEC 4.4; rules in FileeCore's PathSuggest): recent folders
/// first, then the folders in the typed path. A click goes there; ↓ ↑ choose, ↩ goes to the chosen one, ⇥ fills it in,
/// Esc closes the list. The field keeps the keyboard all along, and nothing is chosen until you choose: ↩ alone does what
/// it always did. Folders are read off the main thread, each once per edit.
final class PathSuggestions: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    /// A click, or ↩ on a chosen row.
    var onPick: ((String) -> Void)?

    private let view = PathSuggestionsView()
    private var table: NSTableView { view.table }
    private(set) var items: [PathSuggestion] = []
    private weak var field: NSView?
    /// The pane's folder when the edit began.
    private var current = ""
    private var editing = false
    /// The folders read during this edit: typing on in a big folder doesn't read it again for each key.
    private var listings: [String: [String]] = [:]
    /// The folders being read now, each once however much is typed meanwhile: a slow one would be read again for each key.
    private var reading = Set<String>()
    /// The newest question asked: a slower answer to an older one is dropped.
    private var ask = 0
    /// The question answered last (QA waits for it).
    private var answered = 0

    /// More than this scroll.
    private static let maxRows = 10
    static var rowHeight: CGFloat { (Theme.listSize * 1.8).rounded() }

    override init() {
        super.init()
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
    }

    var isShown: Bool { !view.isHidden && view.superview != nil }

    /// The row ↓ or ↑ chose, nil for none.
    var chosen: PathSuggestion? {
        isShown && items.indices.contains(table.selectedRow) ? items[table.selectedRow] : nil
    }

    /// An edit of the path starts in `field`. The list waits for the first letter.
    func begin(field: NSView, current: String) {
        end()
        self.field = field
        self.current = current
        editing = true
    }

    /// The edit ended: the list goes, and a late answer finds nobody waiting.
    func end() {
        editing = false
        listings = [:]
        close()
    }

    func close() {
        ask += 1
        answered = ask
        waiting = nil
        items = []
        view.isHidden = true
        view.removeFromSuperview()
    }

    /// The text changed: asks for its folders.
    func update(_ text: String) {
        guard editing else { return }
        // A row chosen for the text before this one no longer counts: ↩ and ⇥ go by what is typed, however slow the folder.
        table.deselectAll(nil)
        ask += 1
        let asked = ask
        let q = PathSuggest.query(text, current: current)
        let current = current
        let recents = PathSuggest.recents(q, recent: AppDelegate.shared.state.recent.map(\.expandingHome), current: current)
        let key = q.folder + (q.wantsHidden ? "|." : "")
        // Answers with the folder's names, or once they're read.
        waiting = (key, { [weak self] names in self?.rank(q, recents: recents, names: names, asked: asked) })
        if let names = listings[key] {
            answer(key, names)
        } else if reading.insert(key).inserted {
            let hidden = q.wantsHidden
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let names = ((try? DirectoryLister.list(ArchiveCache.shared.realPath(forDisplay: q.folder))) ?? []).filter { $0.isFolder && (hidden || !$0.isHidden) }.map(\.name)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.reading.remove(key)
                    guard self.editing else { return }
                    self.listings[key] = names
                    self.answer(key, names)
                }
            }
        }
    }

    /// The newest question, until the folder it needs has been read.
    private var waiting: (key: String, answer: ([String]) -> Void)?

    private func answer(_ key: String, _ names: [String]) {
        guard let w = waiting, w.key == key else { return }
        waiting = nil
        w.answer(names)
    }

    private func rank(_ q: PathSuggest.Query, recents: [String], names: [String], asked: Int) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // Recent folders that are still there, no more than the list shows.
            let there = Array(recents.lazy.filter { p in
                var dir: ObjCBool = false
                return FileManager.default.fileExists(atPath: p, isDirectory: &dir) && dir.boolValue
            }.prefix(5))
            let list = PathSuggest.rank(q, recents: there, names: names)
            DispatchQueue.main.async {
                guard let self, self.editing, asked == self.ask else { return }
                self.answered = asked
                self.show(list)
            }
        }
    }

    private func show(_ list: [PathSuggestion]) {
        guard !list.isEmpty, let host = field?.window?.contentView else { return close() }
        items = list
        if view.superview !== host { host.addSubview(view, positioned: .above, relativeTo: nil) }
        view.isHidden = false
        table.rowHeight = Self.rowHeight
        table.reloadData()
        table.deselectAll(nil)
        place()
        table.scrollRowToVisible(0)
    }

    /// Under the field, as wide as it and wide enough to read, inside the window.
    func place() {
        guard isShown, let field, let host = view.superview else { return }
        let f = field.convert(field.bounds, to: host)
        let edge = Theme.Space.xs
        let width = min(max(f.width + 2 * edge, Theme.listSize * 26), host.bounds.width - 2 * edge)
        let x = max(edge, min(f.minX - edge, host.bounds.width - edge - width))
        let top = f.maxY + Theme.Space.xs
        let room = max(1, Int((host.bounds.height - top - Theme.Space.s - 2 * edge) / Self.rowHeight))
        let rows = CGFloat(min(items.count, Self.maxRows, room))
        view.frame = NSRect(x: x.rounded(), y: top.rounded(), width: width.rounded(), height: rows * Self.rowHeight + 2 * edge)
        view.layoutSubtreeIfNeeded()
    }

    /// ↓ (1) or ↑ (-1). ↑ from the first row goes back to the field, with nothing chosen.
    func move(_ d: Int) {
        guard isShown, !items.isEmpty else { return }
        let r = min(items.count - 1, table.selectedRow + d)
        if r < 0 {
            table.deselectAll(nil)
        } else {
            table.selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false)
            table.scrollRowToVisible(r)
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: items[r].name, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    @objc private func clicked() {
        let r = table.clickedRow
        if items.indices.contains(r) { onPick?(items[r].path) }
    }

    /// The point (in the window) is on an open list that lies over `table`: its rows don't answer the pointer.
    static func covers(_ point: NSPoint, _ table: NSTableView) -> Bool {
        guard let v = table.window?.contentView?.subviews.first(where: { $0 is PathSuggestionsView }), !table.isDescendant(of: v) else { return false }
        return v.bounds.contains(v.convert(point, from: nil))
    }

    // MARK: Rows

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rv = SuggestionRowView()
        if items.indices.contains(row) {
            let s = items[row], folder = (ArchiveCache.shared.displayPath(s.path) as NSString).deletingLastPathComponent.abbreviatingHome.singleLine
            rv.words = { s.name.singleLine + (s.isRecent ? ", recent folder" : ", folder") + ", in " + folder }
        }
        return rv
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let cell = tableView.makeView(withIdentifier: PathSuggestionCell.id, owner: nil) as? PathSuggestionCell ?? PathSuggestionCell()
        cell.show(items[row])
        return cell
    }

    // MARK: QA

    var qaSettled: Bool { answered == ask }

    /// The list is whole inside the window, right under the field, and its rows show.
    var qaPlaced: Bool {
        guard isShown, let field, let host = view.superview else { return false }
        let f = field.convert(field.bounds, to: host)
        return host.bounds.contains(view.frame) && view.frame.minY >= f.maxY && view.frame.minY - f.maxY < Theme.listSize
            && table.rows(in: table.visibleRect).length >= min(items.count, 1)
    }

    /// No name on screen is cut while its row has room for it.
    var qaNamesWhole: Bool {
        var ok = true
        table.enumerateAvailableRowViews { rv, _ in
            if let c = rv.view(atColumn: 0) as? PathSuggestionCell { ok = ok && c.nameWhole }
        }
        return ok
    }

    /// The middle of a row, in the window.
    func qaPoint(of name: String) -> NSPoint? {
        guard isShown, let r = items.firstIndex(where: { $0.name == name }) else { return nil }
        table.scrollRowToVisible(r)
        let f = table.rect(ofRow: r)
        return table.convert(NSPoint(x: f.midX, y: f.midY), to: nil)
    }
}

/// 1 suggested folder: a file row's look, its own words for VoiceOver.
final class SuggestionRowView: FileRowView {}

/// The list's box: floats over the panes with a border and a soft shadow.
final class PathSuggestionsView: FlippedView {
    fileprivate let table: NSTableView = PathSuggestionsTable()
    private let scroll = NSScrollView()

    init() {
        super.init(frame: .zero)
        isHidden = true
        wantsLayer = true
        let s = NSShadow()
        s.shadowColor = NSColor.black.withAlphaComponent(0.25)
        s.shadowBlurRadius = Theme.Space.s
        s.shadowOffset = NSSize(width: 0, height: -2)
        shadow = s
        let col = NSTableColumn(identifier: .init("folder"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.setAccessibilityLabel("Folder suggestions")
        // It takes clicks on its border, so it is something to VoiceOver too.
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Folder suggestions")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        addSubview(scroll)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        scroll.frame = bounds.insetBy(dx: 1, dy: Theme.Space.xs)
        table.sizeLastColumnToFit()
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Theme.radius(.medium), yRadius: Theme.radius(.medium))
        Theme.surface.setFill()
        box.fill()
        Theme.line2.setStroke()
        box.stroke()
    }

    // A click on the border must not reach the rows underneath.
    override func mouseDown(with event: NSEvent) {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

/// Never takes the keyboard: the path field keeps it, so a click doesn't end the edit before it counts.
private final class PathSuggestionsTable: NSTableView {
    private let hover = RowHover()

    override var acceptsFirstResponder: Bool { false }
    override var needsPanelToBecomeKey: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        hover.track(self)
    }

    override func didAdd(_ rowView: NSTableRowView, forRow row: Int) {
        super.didAdd(rowView, forRow: row)
        hover.rowsChanged()
    }
}

/// A folder (a clock for a recent one), its name, then the folder it's in.
private final class PathSuggestionCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("pathSuggestion")
    private let icon = NSImageView()
    private let name = label("", points: Theme.listSize, color: Theme.fg)
    private let place = label("", points: Theme.listSize, color: Theme.muted)

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.id
        name.lineBreakMode = .byTruncatingMiddle
        place.lineBreakMode = .byTruncatingHead
        icon.imageScaling = .scaleProportionallyUpOrDown
        for v in [icon, name, place] { addSubview(v) }
        textField = name
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ s: PathSuggestion) {
        icon.image = Icons.symbol(s.isRecent ? "clock" : "folder")
        icon.setAccessibilityLabel(s.isRecent ? "Recent folder" : "Folder")
        name.stringValue = s.name.singleLine
        name.font = Theme.listFont()
        place.stringValue = (ArchiveCache.shared.displayPath(s.path) as NSString).deletingLastPathComponent.abbreviatingHome.singleLine
        place.font = Theme.listFont(size: max(9, Theme.listSize - 2))
        toolTip = ArchiveCache.shared.displayPath(s.path).abbreviatingHome
        colour()
        needsLayout = true
    }

    override var backgroundStyle: NSView.BackgroundStyle { didSet { colour() } }

    /// QA: the name shows uncut, or takes the whole row.
    fileprivate var nameWhole: Bool {
        layoutSubtreeIfNeeded()
        return place.isHidden || name.frame.width >= ceil(name.cell?.cellSize.width ?? 0)
    }

    private func colour() {
        let on = backgroundStyle == .emphasized
        name.textColor = on ? Theme.accentFillText : Theme.fg
        place.textColor = on ? Theme.accentFillText : Theme.muted
        icon.contentTintColor = on ? Theme.accentFillText : Theme.muted
    }

    override func layout() {
        super.layout()
        let h = bounds.height, side = min(18, (Theme.listSize * 1.2).rounded()), edge = Theme.Space.m
        icon.frame = NSRect(x: edge, y: ((h - side) / 2).rounded(), width: side, height: side)
        let x = icon.frame.maxX + Theme.Space.s
        let room = max(0, bounds.width - x - edge)
        // The name first; its folder takes what is left, and goes when that's too little to read.
        let nameW = min(room, name.wholeWidth)
        let nh = name.intrinsicContentSize.height, ph = place.intrinsicContentSize.height
        name.frame = NSRect(x: x, y: ((h - nh) / 2).rounded(), width: nameW, height: nh)
        let left = room - nameW - Theme.Space.s
        place.isHidden = left < 4 * Theme.listSize
        place.frame = NSRect(x: name.frame.maxX + Theme.Space.s, y: ((h - ph) / 2).rounded(), width: max(0, left), height: ph)
    }
}
