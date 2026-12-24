import AppKit
import FileeCore

/// What every view (list, columns, thumbnails) offers its pane.
protocol FileView: AnyObject {
    /// The view to place in the pane.
    var root: NSView { get }
    /// The view that takes keyboard focus.
    var focusTarget: NSView { get }
    /// Re-reads the pane's folder model. `reloaded`: the content came from disk (keep selection by path).
    func modelChanged(reloaded: Bool)
    var selectedItems: [FileItem] { get }
    /// Whether anything is selected, without building `selectedItems` (50,000 items after Select All).
    var hasSelection: Bool { get }
    func select(paths: [String], scroll: Bool)
    /// Selects the row at `index` of the visible list (the filter's best match).
    func selectVisible(_ index: Int)
    /// Selects the last row on screen (⌘↓), inside open folders too.
    func selectLast()
    /// Screen rows, including gaps for headers and expanded children.
    func comparisonRows(in model: FolderModel, marks: [String: PaneCompare.Mark]) -> DifferenceMap
    func selectedComparisonRow(in map: DifferenceMap) -> Int?
    /// Keep an on-screen item still; otherwise bring it near the middle, without animation.
    /// `select` false: only scrolls, and opens nothing.
    @discardableResult func reveal(path: String, select: Bool) -> Bool
    /// What scrolls the files, for the area they show in.
    var scroll: NSScrollView { get }
    /// Moves the scroll bars this far in from the right edge: Compare Panes' ticks lie there on the left pane.
    func leaveScrollBarRoom(_ width: CGFloat)
    /// The folder new items, pastes and drops go to. Columns: the deepest folder in focus.
    var targetFolder: String { get }
    /// Inline rename of the single selected item. False when the view has no inline editor.
    func beginInlineRename() -> Bool
    /// Fonts or colours changed.
    func styleChanged()
    /// The text size alone (a slider's step, ⌘+): what is on screen changes where it is, nothing is read or made again.
    /// `layout`: the pane's own, as its tabs and its path grow too. The reader's place is kept over both.
    func sizeChanged(_ layout: () -> Void)
    /// The pane became active or inactive: selection colour.
    func activeChanged(_ active: Bool)
    /// Frame of an item on screen, for Quick Look's zoom.
    func screenFrame(of path: String) -> NSRect?
    func expandSelected(_ expand: Bool) -> Bool
    /// Expand: every closed folder in view opens, 1 level per call. Collapse: every folder closes.
    /// False when the view has no tree or nothing changed.
    func expandAll(_ expand: Bool) -> Bool
}

extension FileView {
    var hasSelection: Bool { !selectedItems.isEmpty }
    func comparisonRows(in model: FolderModel, marks: [String: PaneCompare.Mark]) -> DifferenceMap {
        let items = model.visible.enumerated().map {
            DifferenceMap.Item(name: $0.element.name, row: $0.offset, mark: marks[$0.element.name])
        }
        return DifferenceMap(rowCount: model.visible.count, items: items)
    }
    func selectedComparisonRow(in map: DifferenceMap) -> Int? {
        let names = Set(selectedItems.map(\.name))
        guard !names.isEmpty else { return nil }
        return map.items.first { names.contains($0.name) }?.row
    }
}

/// Events from a view to its pane.
protocol FileViewDelegate: AnyObject {
    func fileView(open item: FileItem)
    func fileViewSelectionChanged()
    func fileViewRowsChanged()
    /// A printable key without ⌘/⌃: starts or extends the filter. Returns true when used.
    func fileView(typed text: String) -> Bool
    func fileViewEscape() -> Bool
    func fileViewBackspace() -> Bool
    func fileViewMenu(for items: [FileItem]) -> NSMenu?
    func fileView(drop urls: [URL], into folder: String, copy: Bool) -> Bool
    func fileView(rename item: FileItem, to name: String)
    func fileView(sort order: FileSortOrder)
    func fileViewBecameFocused()
    /// ← in the Size Browser: the enclosing folder, as ⌘↑.
    func fileViewGoUp()
    var isActivePane: Bool { get }
    var folderModel: FolderModel { get }
    /// The items of a folder shown inside the view (an open row of the list, a deeper column), or nil when its disk takes longer
    /// than the window waits: `later` gets them then.
    func listing(of folder: String, by load: SubfolderLoad, later: @escaping (SubfolderLoad.Result) -> Void) -> SubfolderLoad.Result?
}

/// Each item's copy or move in progress (0-1), by source and target path: its row fills as it copies (calm motion).
/// Fed by the transfers on the main queue; the views redraw their rows on `changed`.
enum RowProgress {
    private(set) static var fractions: [String: Double] = [:]
    static let changed = Notification.Name("FileeRowProgressChanged")

    static func fraction(of path: String) -> Double? { fractions[path] }

    /// nil clears the path.
    static func set(_ values: [String: Double?]) {
        var changedAny = false
        for (path, f) in values where !path.isEmpty && fractions[path] != f {
            fractions[path] = f
            changedAny = true
        }
        if changedAny { NotificationCenter.default.post(name: changed, object: nil) }
    }
}

extension NSTableView {
    /// A row view that scrolled away, or a new one with the identifier that lets AppKit hand it out again.
    func reusedRow<Row: NSTableRowView>(_ id: NSUserInterfaceItemIdentifier, make: () -> Row) -> Row {
        if let row = makeView(withIdentifier: id, owner: nil) as? Row { return row }
        let row = make()
        row.identifier = id
        return row
    }
}

/// Draws the selection in the accent colour when the pane is active, grey when not (Location colours: the pane's colour).
/// With calm motion, the row of an item being copied fills with the copy's progress.
class FileRowView: NSTableRowView, PointedRow {
    let hoverTint = HoverTint()
    let glow = GlowTint()
    /// False in the Size Browser, whose rows never glow.
    var allowGlow = true
    /// False in search results, which never start a glow themselves.
    var canStartGlow = true
    var activePane = true {
        didSet {
            if activePane != oldValue {
                markCells()
                glow.colour(in: self, selected: isSelected, activePane: activePane)
            }
        }
    }
    /// What VoiceOver says for the row, asked for when it reads it.
    var words: (() -> String)?
    /// The row's item: finds its copy progress and arrival glow.
    var path: String? {
        didSet {
            updateFill(animated: false)
            updateGlow()
        }
    }
    private var fill: CALayer?
    private var fillEdge: CALayer?

    private static let reuseID = NSUserInterfaceItemIdentifier("fileRow")

    /// A row for `table`: one that scrolled away, or a new one. AppKit keeps every row without an identifier it ever
    /// took out of a table (3 for each notch of the wheel), so a new row each time never gives its memory back.
    static func reused(in table: NSTableView) -> FileRowView { table.reusedRow(reuseID) { FileRowView() } }

    /// Nothing of the last file stays: its copy fill, its arrival glow, its words, the pointer's tint, a drag's fade.
    override func prepareForReuse() {
        super.prepareForReuse()
        allowGlow = true
        canStartGlow = true
        words = nil
        path = nil
        alphaValue = 1
        hoverTint.pointed = false
        updateHover(animated: false)
        glow.hide()
        updateRowUndo()
    }

    private var isOnScreenForGlow: Bool {
        guard let table = superview as? NSTableView, ArrivalGlow.isSeen(table) else { return false }
        return frame.intersects(table.visibleRect)
    }

    /// Shows the arrival glow when this row's path has one. Fast-returns when there are no arrivals and no layer shows.
    func updateGlow() {
        guard allowGlow else {
            glow.hide()
            return
        }
        guard !ArrivalGlow.isEmpty || glow.hasLayer else { return }
        guard let path else {
            glow.hide()
            return
        }
        if let started = ArrivalGlow.started(path) {
            glow.show(path: path, start: started, in: self, inset: (Theme.Space.xs, 1),
                      corner: .small, selected: isSelected, activePane: activePane)
            return
        }
        if canStartGlow, isOnScreenForGlow, let started = ArrivalGlow.start(path) {
            glow.show(path: path, start: started, in: self, inset: (Theme.Space.xs, 1),
                      corner: .small, selected: isSelected, activePane: activePane)
            return
        }
        glow.hide()
    }

    func updateRowUndo() {
        guard let cell = subviews.first(where: { $0 is NameCellView }) as? NameCellView else { return }
        let step = hoverTint.pointed && allowGlow ? path.flatMap { ArrivalGlow.undoStep(for: $0) } : nil
        cell.showUndo(step: step, selected: isSelected && activePane)
    }

    /// The copy fill: an accent tint from the left as far as the copy has gone, with a 2 px edge. 150 ms to each new
    /// width, none under Reduce Motion or with calm motion off.
    func updateFill(animated: Bool) {
        let f = path.flatMap { RowProgress.fraction(of: $0) }
        guard let f, Theme.motion else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fill?.isHidden = true
            fillEdge?.isHidden = true
            CATransaction.commit()
            return
        }
        wantsLayer = true
        guard let host = layer else { return }
        if fill == nil {
            let a = CALayer(), e = CALayer()
            host.insertSublayer(a, at: 0)
            host.insertSublayer(e, above: a)
            fill = a
            fillEdge = e
            colourFill()
        }
        let r = bounds.insetBy(dx: Theme.Space.xs, dy: 1)
        let w = (r.width * CGFloat(f)).rounded()
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(Theme.Motion.feedback.rawValue)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        let wasHidden = fill?.isHidden ?? true
        if wasHidden { CATransaction.setDisableActions(true) }
        fill?.isHidden = false
        fillEdge?.isHidden = f >= 1
        fill?.cornerRadius = Theme.radius(.small)
        fill?.frame = NSRect(x: r.minX, y: r.minY, width: w, height: r.height)
        fillEdge?.frame = NSRect(x: r.minX + max(0, w - 2), y: r.minY, width: 2, height: r.height)
        CATransaction.commit()
    }

    /// Layer colours are fixed CGColors: resolved in this view's appearance, again on a theme switch.
    private func colourFill() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            fill?.backgroundColor = Theme.accent.withAlphaComponent(0.16).cgColor
            fillEdge?.backgroundColor = Theme.accent.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        colourFill()
        hoverTint.colour(in: self)
        glow.colour(in: self, selected: isSelected, activePane: activePane)
    }

    override func layout() {
        super.layout()
        if fill != nil { updateFill(animated: false) }
        hoverTint.place(in: self)
        glow.place(in: self, inset: (Theme.Space.xs, 1), corner: .small)
    }

    override var isSelected: Bool {
        didSet {
            updateHover(animated: false)
            glow.colour(in: self, selected: isSelected, activePane: activePane)
            markCells()
            needsDisplay = true
        }
    }

    override var isTargetForDropOperation: Bool { didSet { needsDisplay = true } }

    /// A row without a selection or a drop's frame draws nothing: the table's own background is under it. macOS asks every
    /// view to draw again when a panel's slide moves the list, unless it only updates its layer.
    override var wantsUpdateLayer: Bool { !isSelected && !isTargetForDropOperation }

    override func updateLayer() { layer?.contents = nil }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        (subview as? TextCellView)?.onGrey = isSelected && !activePane
    }

    /// The other pane's grey selection takes darker small text.
    private func markCells() {
        for case let c as TextCellView in subviews { c.onGrey = isSelected && !activePane }
    }

    override func accessibilityLabel() -> String? { words?() ?? super.accessibilityLabel() }

    /// The fill's width now (QA), nil when no fill shows.
    var qaFillWidth: CGFloat? { fill.flatMap { $0.isHidden ? nil : $0.frame.width } }

    /// A drag starts: the dragged rows lift away (fade to half) in 150 ms, and come back when it ends.
    func setLifted(_ lifted: Bool) {
        let target: CGFloat = lifted ? 0.5 : 1
        guard Theme.motion else {
            alphaValue = 1
            return
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Theme.Motion.feedback.rawValue
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = target
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        // Location colours: the pane's place colour, solid when active, a tint when not.
        let tint = paneTint
        let color = activePane ? (tint?.fill ?? Theme.accentFill) : (tint?.soft ?? Theme.selectionInactive)
        color.setFill()
        let r = bounds.insetBy(dx: Theme.Space.xs, dy: 1)
        NSBezierPath(roundedRect: r, xRadius: Theme.radius(.small), yRadius: Theme.radius(.small)).fill()
    }

    override var isEmphasized: Bool {
        get { activePane }
        set {}
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        isSelected && activePane ? .emphasized : .normal
    }
}

/// The name cell: new-today dot, icon, name. Text colour follows the row's selection.
final class NameCellView: NSTableCellView {
    let dot = ColorView(Theme.accent)
    let icon = NSImageView()
    let name = NSTextField(labelWithString: "")
    /// Cloud status after the name (SPEC 3, Cloud status): hidden outside cloud folders and when all is synced.
    let cloud = CloudBadgeView()
    /// Compare Panes (SPEC 3.8): only here, newer, older or different, after the name (and the cloud badge).
    let compare = CompareBadgeView()
    /// The Git tag of a changed file (SPEC 3.9), last. Made for the first row that needs one.
    private(set) var git: GitTagView?
    /// Per-row Undo button for a hovered recent arrival. Made for the first row that needs one.
    private(set) var undoButton: RowUndoButton?
    private var undoStep: Int?
    var indent: CGFloat = 0
    /// Where the icon starts (the new-today dot sits before it), and the gap to the name: the columns' widths count them too.
    static let iconX = Theme.Space.m, iconGap = Theme.Space.xs

    override init(frame: NSRect) {
        super.init(frame: frame)
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        icon.imageScaling = .scaleProportionallyUpOrDown
        name.lineBreakMode = .byTruncatingMiddle
        name.cell?.usesSingleLineMode = true
        // A truncated name shows in full when the pointer rests on it.
        name.allowsExpansionToolTips = true
        addSubview(dot)
        addSubview(icon)
        addSubview(name)
        addSubview(cloud)
        addSubview(compare)
        imageView = icon
        textField = name
        // The name says it; VoiceOver would read "image" before every one.
        icon.skippedByVoiceOver()
    }

    /// The size of the cloud badge at the list's zoom.
    static var cloudSize: CGFloat { min(14, max(10, (Theme.listSize * 0.95).rounded())) }

    /// The room `count` badges take after a name: the columns' widths count it too.
    static func badgeRoom(_ count: Int) -> CGFloat { count == 0 ? 0 : CGFloat(count) * (cloudSize + Theme.Space.xs) + 1 }

    func showCloud(_ badge: CloudStatus.Badge?) {
        cloud.show(badge, size: Self.cloudSize, selected: backgroundStyle == .emphasized)
        needsLayout = true
    }

    /// The name's font: folders bold, links italic.
    static func font(for it: FileItem) -> NSFont { Theme.listFont(bold: it.isFolder, italic: it.kind == .symlink) }

    /// A new text size, for the file this cell shows.
    func resize(for it: FileItem) {
        name.font = Self.font(for: it)
        cloud.show(cloud.badge, size: Self.cloudSize, selected: backgroundStyle == .emphasized)
        needsLayout = true
    }

    /// The compare mark of the row's path; a file with matching details in both panes fades a little instead.
    func showCompare(_ path: String, owner: AnyObject?) {
        let e = CompareMarks.entry(for: path, owner: owner)
        compare.show(e, size: Self.cloudSize, selected: backgroundStyle == .emphasized)
        if e?.mark == .same {
            alphaValue = min(alphaValue, Theme.fade)
            toolTip = e?.detail
        } else {
            toolTip = nil
        }
        needsLayout = true
    }

    func showGit(_ mark: GitMark?) {
        guard mark != git?.mark else { return }
        if git == nil {
            let g = GitTagView()
            addSubview(g)
            git = g
        }
        git?.show(mark, selected: backgroundStyle == .emphasized)
        needsLayout = true
    }

    func showUndo(step: Int?, selected: Bool) {
        guard let step, let info = ArrivalGlow.undoInfo(for: step) else {
            hideUndo()
            return
        }
        if undoButton == nil {
            let b = RowUndoButton()
            b.onPress = { [weak self] in
                guard let self, let step = self.undoStep else { return }
                ArrivalGlow.performUndo(step: step, from: self)
            }
            addSubview(b)
            undoButton = b
        }
        undoStep = step
        if let b = undoButton {
            let label = ArrivalGlow.undoTitle(for: info)
            b.toolTip = label
            b.setAccessibilityLabel(label)
            b.applyStyle(emphasized: selected)
            b.isHidden = false
        }
        needsLayout = true
    }

    func hideUndo() {
        guard undoStep != nil || undoButton?.isHidden == false else { return }
        undoStep = nil
        undoButton?.isHidden = true
        needsLayout = true
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        hideUndo()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        undoButton?.applyStyle(emphasized: backgroundStyle == .emphasized)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let h = bounds.height
        let iconSize = Theme.listIcon
        dot.frame = NSRect(x: 2, y: (h - 6) / 2, width: 6, height: 6)
        icon.frame = NSRect(x: Self.iconX, y: (h - iconSize) / 2, width: iconSize, height: iconSize)
        let x = icon.frame.maxX + Self.iconGap
        let fh = name.intrinsicContentSize.height
        var rightEdge = bounds.width - 2
        if let b = undoButton, !b.isHidden {
            let bw = b.preferredWidth
            // Clear of an arrival's ring, which runs just inside the row's edge.
            let bh = min(max(14, h - 8), 16)
            b.frame = NSRect(x: max(x, bounds.width - Theme.Space.xs - bw), y: (h - bh) / 2, width: bw, height: bh)
            rightEdge = b.frame.minX - Theme.Space.xs
        }
        // The badge sits right after the name (a short name) or at the column's end (a long one, truncated before it).
        let s = Self.cloudSize
        let badges = ([cloud, compare, git] as [NSView?]).compactMap { $0 }.filter { !$0.isHidden }
        let b = Self.badgeRoom(badges.count)
        let room = max(0, rightEdge - x - b)
        let nameWidth = b > 0 ? min(room, name.wholeWidth) : room
        name.frame = NSRect(x: x, y: (h - fh) / 2, width: nameWidth, height: fh)
        var bx = name.frame.maxX + Theme.Space.xs
        for v in badges {
            v.frame = NSRect(x: bx, y: (h - s) / 2, width: s, height: s)
            bx += s + Theme.Space.xs
        }
    }

    /// The name is cut to make room for the Git tag after it.
    var gitCutsName: Bool {
        guard git?.isHidden == false else { return false }
        layoutSubtreeIfNeeded()
        return name.frame.width < ceil(name.cell?.cellSize.width ?? 0)
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            name.textColor = backgroundStyle == .emphasized ? Theme.accentFillText : Theme.fg
            cloud.setSelected(backgroundStyle == .emphasized)
            compare.setSelected(backgroundStyle == .emphasized)
            git?.setSelected(backgroundStyle == .emphasized)
            undoButton?.applyStyle(emphasized: backgroundStyle == .emphasized)
        }
    }
}

/// A plain text cell for size, dates and kind. Sizes with `sizeThreeDigits`: the number right-aligned in tabular
/// digits, the unit in its own narrower, greyer column after it, so numbers and units each line up.
final class TextCellView: NSTableCellView {
    let text = NSTextField(labelWithString: "")
    /// The size's unit ("MB"), hidden for every other column.
    let unit = NSTextField(labelWithString: "")
    var alignRight = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        text.lineBreakMode = .byTruncatingTail
        text.cell?.usesSingleLineMode = true
        unit.cell?.usesSingleLineMode = true
        unit.lineBreakMode = .byClipping
        unit.alignment = .left
        unit.isHidden = true
        addSubview(text)
        textField = text
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A size, as number and unit apart. The unit's column is as wide as the widest unit in this font ("MB").
    func showSize(_ parts: (number: String, unit: String), font: NSFont) {
        text.font = Theme.tabular(font)
        text.stringValue = parts.number
        unit.font = font
        unit.stringValue = parts.unit
        // Only once it's needed: macOS draws a hidden label too, in every row at each frame of a sliding panel.
        if unit.superview == nil { addSubview(unit) }
        unit.isHidden = false
        alignRight = true
        needsLayout = true
    }

    /// Any other text: the unit column goes.
    func showText(_ s: String, font: NSFont) {
        text.font = font
        text.stringValue = s
        whole = nil
        unit.isHidden = true
        needsLayout = true
    }

    /// A new text size, for what this cell shows.
    func resize(_ font: NSFont) {
        text.font = unit.isHidden ? font : Theme.tabular(font)
        whole = nil
        unit.font = font
        needsLayout = true
    }

    /// The unit column's width for a font: its widest unit, measured once per font size.
    static func unitWidth(_ font: NSFont) -> CGFloat {
        if let w = unitWidths[font.pointSize] { return w }
        let w = ["B", "KB", "MB", "GB", "TB", "PB"].map { textWidth($0, font: font) }.max().map { $0 + labelInset } ?? 0
        unitWidths[font.pointSize] = w
        return w
    }
    private static var unitWidths: [CGFloat: CGFloat] = [:]

    /// What a label keeps free around its text, left and right together (just over 4 pt), and 2 pt to spare: a frame as
    /// wide as the text cuts its last letter.
    private static let labelInset: CGFloat = 6

    /// The Size column's width: the widest number and unit that `Format` writes, so no size is ever cut. The same with
    /// `sizeThreeDigits` on or off: the column doesn't move when the setting changes.
    static func sizeColumnWidth(_ font: NSFont) -> CGFloat {
        if let w = sizeWidths[font.pointSize] { return w }
        let pad = Theme.Space.xs
        let digits = Theme.tabular(font)
        let number = ["0.00", "00.0", "000"].map { textWidth($0, font: digits) }.max() ?? 0
        let apart = number + labelInset + unitWidth(font) + 3 * pad
        let text = ["0000", "00.0", "0.00"].flatMap { n in ["B", "KB", "MB", "GB", "TB", "PB"].map { n + " " + $0 } }
        let w = ceil(max(apart, (text.map { textWidth($0, font: font) }.max() ?? 0) + labelInset + 2 * pad))
        sizeWidths[font.pointSize] = w
        return w
    }
    private static var sizeWidths: [CGFloat: CGFloat] = [:]

    /// The text's own width, measured once for each text and font.
    private var whole: CGFloat?

    override func layout() {
        super.layout()
        let fh = text.intrinsicContentSize.height
        let y = (bounds.height - fh) / 2, pad = Theme.Space.xs
        if unit.isHidden {
            let room = max(0, bounds.width - 2 * pad)
            // No wider than its text: the last column grows and shrinks with the pane, and a label draws again at every new width.
            let w = alignRight ? room : whole ?? text.wholeWidth
            if !alignRight { whole = w }
            text.frame = NSRect(x: pad, y: y, width: min(room, w), height: fh)
        } else {
            let uw = Self.unitWidth(unit.font ?? Theme.listFont())
            unit.frame = NSRect(x: max(pad, bounds.width - pad - uw), y: y, width: uw, height: fh)
            text.frame = NSRect(x: pad, y: y, width: max(0, unit.frame.minX - 2 * pad), height: fh)
        }
        // Only when it changes: setting it draws the label again.
        let side: NSTextAlignment = alignRight ? .right : .left
        if text.alignment != side { text.alignment = side }
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            let on = backgroundStyle == .emphasized
            // Readable first (WCAG AA): fainter text on the accent, or a fainter unit, fell under 4.5:1.
            let ink = on ? Theme.accentFillText : onGrey ? Theme.fg2 : Theme.muted
            text.textColor = ink
            unit.textColor = ink
        }
    }

    /// On the grey selection of the other pane: the row says so, its background style is the same as an unselected one's.
    var onGrey = false {
        didSet { if onGrey != oldValue { let s = backgroundStyle; backgroundStyle = s } }
    }
}

/// Column ids and how each one renders an item.
enum ListColumn: String, CaseIterable {
    case name, size, modified, kind, added, created, ext, items
    /// Search results only: the folder that holds each one.
    case folder

    var title: String {
        switch self {
        case .name: return "Name"
        case .size: return "Size"
        case .modified: return "Modified"
        case .kind: return "Kind"
        case .added: return "Added"
        case .created: return "Created"
        case .ext: return "Extension"
        case .items: return "Items"
        case .folder: return "Where"
        }
    }

    var sortKey: SortKey { SortKey(rawValue: rawValue) ?? .name }
    var alignRight: Bool { self == .size || self == .items }

    /// The Size column as number and unit apart (`sizeThreeDigits`); nil for other columns or with the option off.
    func sizeParts(_ item: FileItem, size: Int64) -> (number: String, unit: String)? {
        guard self == .size, Theme.settings.sizeThreeDigits else { return nil }
        let bytes = item.isFolder || item.kind == .directory ? size : item.size
        return Format.sizeParts(bytes)
    }

    /// `scopes`: the folders a search looked in, for its Where column.
    func text(_ item: FileItem, size: Int64, scopes: [String] = []) -> String {
        if let p = sizeParts(item, size: size) { return p.unit.isEmpty ? p.number : p.number + " " + p.unit }
        switch self {
        case .name: return item.name
        case .size: return item.isFolder || item.kind == .directory ? (size >= 0 ? Format.size(size) : "--") : Format.size(item.size)
        case .modified: return Format.date(item.modified)
        case .kind: return Format.shortKind(item)
        case .added: return Format.date(item.addedOrCreated)
        case .created: return Format.date(item.created)
        case .ext: return item.ext
        case .items: return item.entryCount >= 0 ? item.entryCount.formatted() : ""
        case .folder: return ResultPath.shown(item.parent, scopes: scopes).singleLine
        }
    }
}

/// Text width with the list font, cached per string length bucket is not worth it: NSString sizing is ~1 µs.
func textWidth(_ s: String, font: NSFont) -> CGFloat {
    ceil((s as NSString).size(withAttributes: [.font: font]).width)
}

extension NSTableView {
    /// A heading's height, as macOS makes it.
    private static let headingHeight = NSTableHeaderView().frame.height

    /// The headings follow the list's text size.
    func sizeHeadings() {
        guard let header = headerView else { return }
        let font = Theme.headingFont, standard = Theme.system(.caption)
        for c in tableColumns {
            let cell = c.headerCell, title = c.title
            // macOS draws a plain title in its own font, whatever the cell's: only a styled one changes size.
            let sorted = sortDescriptors.first?.key.map { $0 == c.sortDescriptorPrototype?.key } == true
            let want = font.pointSize == standard.pointSize ? nil : NSFont.systemFont(ofSize: font.pointSize, weight: sorted ? .semibold : .medium)
            let now = cell.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            guard let want else {
                if let now, now.pointSize != standard.pointSize { cell.stringValue = title }
                continue
            }
            if now == want { continue }
            let line = NSMutableParagraphStyle()
            line.alignment = cell.alignment
            line.lineBreakMode = .byTruncatingTail
            cell.attributedStringValue = NSAttributedString(string: title, attributes: [.font: want, .foregroundColor: NSColor.headerTextColor, .paragraphStyle: line])
        }
        func line(_ f: NSFont) -> CGFloat { ceil(f.ascender - f.descender) }
        let height = Self.headingHeight + line(font) - line(standard)
        guard header.frame.height != height else { return }
        header.setFrameSize(NSSize(width: header.frame.width, height: height))
        enclosingScrollView?.tile()
    }
}

/// Keeps the reader's place while a list's rows change height: the selected row stays where it is on screen, or the
/// first row stays first.
final class ListPlace {
    /// The point of a row that stays put (0 its top, 1 its bottom), and how far under the list's top it is.
    private var kept: (row: Int, part: CGFloat, below: CGFloat, top: CGFloat, selected: Int?)?

    /// Other files, or another order.
    func forget() { kept = nil }

    func keep(in table: NSTableView, _ change: () -> Void) {
        guard let clip = table.enclosingScrollView?.contentView else { return change() }
        func top() -> CGFloat { clip.bounds.minY + clip.contentInsets.top }
        let area = NSRect(x: 0, y: top(), width: 1, height: max(1, clip.bounds.height - clip.contentInsets.top))
        let rows = table.rows(in: area)
        let selected = Range(rows).flatMap { table.selectedRowIndexes.intersection(IndexSet(integersIn: $0)).first }
        // Not scrolled since the last size: the same place again, so there and back ends where it started.
        if kept == nil || abs(top() - (kept?.top ?? 0)) > 0.5 || kept?.selected != table.selectedRowIndexes.first {
            let row = selected ?? rows.location
            guard rows.length > 0, row < table.numberOfRows else { return change() }
            let r = table.rect(ofRow: row)
            kept = selected == nil ? (row, (top() - r.minY) / max(1, r.height), 0, 0, nil) : (row, 0.5, r.midY - top(), 0, nil)
        }
        // AppKit keeps rows ready above and below the ones on screen: they would all draw again at every step.
        table.preparedContentRect = table.visibleRect
        change()
        table.tile()
        guard let place = kept, place.row < table.numberOfRows else { return }
        let r = table.rect(ofRow: place.row), room = clip.bounds.height - clip.contentInsets.top
        // The selected row stays in full view when the pane's head grows or the row does.
        let below = place.part == 0.5 ? max(r.height / 2, min(place.below, room - r.height / 2)) : place.below
        var to = clip.bounds
        to.origin.y = r.minY + place.part * r.height - below - clip.contentInsets.top
        clip.scroll(to: clip.constrainBoundsRect(to).origin)
        table.enclosingScrollView?.reflectScrolledClipView(clip)
        kept?.top = top()
        kept?.selected = table.selectedRowIndexes.first
    }
}

extension NSTextField {
    /// The width a 1-line label needs to show its text uncut. intrinsicContentSize leaves out the cell's own 4 points of
    /// padding, so a label that wide cuts a short name to "A…a".
    var wholeWidth: CGFloat { ceil(cell?.cellSize.width ?? intrinsicContentSize.width) + 1 }
}

/// The spring-loading cue: a red ring on the folder a drag hovers, filled for a moment just before it opens.
/// AppKit tells the view when to show it (`springLoadingHighlightChanged`); the view gives the folder's rect.
final class SpringCue {
    private let ring = CueRing()

    init() {
        ring.wantsLayer = true
        ring.layer?.borderWidth = 2
        ring.isHidden = true
    }

    func show(in view: NSView, rect: NSRect?, highlight: NSSpringLoadingHighlight) {
        guard let rect, highlight != .none else { return hide() }
        let appearing = ring.superview !== view || ring.isHidden
        if ring.superview !== view { view.addSubview(ring) }
        ring.frame = rect.insetBy(dx: 2, dy: 0)
        ring.layer?.cornerRadius = Theme.radius(.medium)
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            ring.layer?.borderColor = Theme.accent.cgColor
            ring.layer?.backgroundColor = (highlight == .emphasized ? Theme.accent.withAlphaComponent(0.25) : .clear).cgColor
        }
        ring.isHidden = false
        guard Theme.motion, let layer = ring.layer else { return }
        // Calm motion: the ring fades in over 150 ms; just before the folder opens it pulses once (no bounce).
        if appearing {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = Theme.Motion.feedback.rawValue
            layer.add(fade, forKey: "fade")
        }
        if highlight == .emphasized {
            let pulse = CABasicAnimation(keyPath: "borderWidth")
            pulse.fromValue = 2
            pulse.toValue = 4
            pulse.duration = Theme.Motion.feedback.rawValue
            pulse.autoreverses = true
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(pulse, forKey: "pulse")
        }
        qaPulses += highlight == .emphasized ? 1 : 0
    }

    /// QA: how many times a ring pulsed.
    private(set) var qaPulses = 0

    func hide() {
        ring.isHidden = true
        ring.removeFromSuperview()
    }
}

/// Never takes the mouse or a drag: they go to the list under it.
final class CueRing: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Thumbnails: no insertion bar between tiles. The grid is sorted, so a drop between 2 tiles goes to the folder anyway.
final class NoGapIndicator: NSView, NSCollectionViewElement {}

/// Inline rename for views whose rows reload under them (columns, thumbnails): a text field laid over the name,
/// owned by the view, not by a cell, so a reload can't take it away mid-edit. ↩ or a click elsewhere renames, Esc
/// keeps the old name. The name's stem is selected, not the extension.
final class FloatingRename: NSObject, NSTextFieldDelegate {
    private let field = NSTextField()
    private var item: FileItem?
    private weak var host: NSView?
    private var cancelled = false
    var onCommit: ((FileItem, String) -> Void)?

    var isEditing: Bool { item != nil }
    /// The file whose name is being typed.
    var path: String? { item?.path }

    /// The text size changed under the field: over the name again, in its new size. The text typed so far stays.
    func follow(_ spot: (rect: NSRect, font: NSFont)?) {
        guard item != nil, let spot else { return }
        field.font = spot.font
        field.frame = spot.rect
    }

    override init() {
        super.init()
        field.isBordered = true
        field.bezelStyle = .squareBezel
        field.focusRingType = .exterior
        field.cell?.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.delegate = self
    }

    func begin(_ it: FileItem, in view: NSView, rect: NSRect, font: NSFont, alignment: NSTextAlignment = .left) {
        end(commit: false)
        item = it
        host = view
        cancelled = false
        field.font = font
        field.alignment = alignment
        field.stringValue = it.name
        field.frame = rect
        view.addSubview(field)
        view.window?.makeFirstResponder(field)
        if let editor = field.currentEditor() {
            let stem = it.isFolder ? it.name : it.stem
            editor.selectedRange = NSRange(location: 0, length: (stem as NSString).length)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            cancelled = true
            end(commit: false)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        // ↩, Tab or a click elsewhere: the typed name is kept, as in the list. Only Esc drops it.
        let movement = (obj.userInfo?["NSTextMovement"] as? Int).flatMap(NSTextMovement.init(rawValue:))
        end(commit: !cancelled, refocus: movement == .return || movement == .tab)
    }

    /// `refocus` false: a click took the keyboard elsewhere, and it stays there.
    private func end(commit: Bool, refocus: Bool = true) {
        guard let it = item else { return }
        item = nil
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = self.host
        field.removeFromSuperview()
        if refocus, let host { host.window?.makeFirstResponder(host) }
        // The rename reloads the view: never inside the click or the table update that ended this edit.
        if commit, !name.isEmpty, name != it.name { DispatchQueue.main.async { [onCommit] in onCommit?(it, name) } }
    }
}

extension NSScrollView {
    func leaveScrollBarRoom(_ width: CGFloat) {
        guard scrollerInsets.right != width else { return }
        scrollerInsets.right = width
    }

    /// The same jump in tables and tiles; scrolling the clip view avoids implicit animation.
    func revealFileRect(_ rect: NSRect) {
        let clip = contentView, inset = clip.contentInsets
        // What the column headings cover isn't in view.
        let top = clip.bounds.minY + inset.top, height = clip.bounds.height - inset.top - inset.bottom
        guard height > 0, rect.minY < top || rect.maxY > top + height else { return }
        // A tile higher than the pane shows its top.
        let y = min(rect.minY, rect.midY - height / 2) - inset.top
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: y), size: clip.bounds.size)).origin)
        reflectScrolledClipView(clip)
    }
}

extension NSRect {
    /// Non-overlapping cursor regions left after a button or a tick takes its part.
    func subtracting(_ other: NSRect) -> [NSRect] {
        let cut = intersection(other)
        guard !cut.isEmpty else { return [self] }
        return [NSRect(x: minX, y: minY, width: width, height: cut.minY - minY),
                NSRect(x: minX, y: cut.maxY, width: width, height: maxY - cut.maxY),
                NSRect(x: minX, y: cut.minY, width: cut.minX - minX, height: cut.height),
                NSRect(x: cut.maxX, y: cut.minY, width: maxX - cut.maxX, height: cut.height)].filter { !$0.isEmpty }
    }
}
