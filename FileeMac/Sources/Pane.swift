import AppKit
import FileeCore

/// The path field: shows the folder; a click, ⌘L or ⌃G makes it editable, Tab completes, Enter goes.
final class PathField: NSTextField {
    var onCancel: (() -> Void)?
    var onClick: (() -> Void)?

    override var isEditable: Bool {
        didSet { window?.invalidateCursorRects(for: self) }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        // The first click opens the path for editing with all of it selected, ready for a paste.
        if !isEditable {
            onClick?()
            return
        }
        super.mouseDown(with: event)
    }

    override func resetCursorRects() {
        if isEditable { super.resetCursorRects() } else { addCursorRect(bounds, cursor: .iBeam) }
    }
}

/// The strip of tabs above a pane. More tabs than room: the strip scrolls (wheel or trackpad), keeps the active tab
/// in view, and a chevron at its trailing edge lists the tabs that don't fit.
final class TabStrip: FlippedView {
    var titles: [String] = [] { didSet { isHidden = Theme.settings.hideSingleTabBar && titles.count <= 1; revealActive = true; rebuild() } }
    var active = 0 { didSet { revealActive = true; rebuild() } }
    var activePane = true { didSet { rebuild() } }
    var onSelect: ((Int) -> Void)?
    /// Files held over a tab for a moment.
    var onSpring: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?
    var onNew: (() -> Void)?
    /// Whether a tab shows search results: they aren't a folder, so nothing can be dropped on its name.
    var isSearch: ((Int) -> Bool)?
    /// Each tab's folder: its tooltip, and what a right-click or a drop acts on.
    var paths: [String] = []
    var onMenu: ((Int) -> NSMenu?)?
    var onDrop: ((_ tab: Int, _ urls: [URL], _ copy: Bool) -> Bool)?
    /// A tab dragged sideways to a new place.
    var onMove: ((_ from: Int, _ to: Int) -> Void)?
    private var buttons: [TabButton] = []
    private let plus = iconButton("plus", tip: "New Tab (⌘T)", target: nil, action: #selector(newTab))
    private let overflow = iconButton("chevron.down", tip: "Hidden tabs", target: nil, action: #selector(showOverflow))
    /// The tabs sit in a clip view, so a scrolled tab never draws under the + or the chevron.
    private let clip = FlippedView()
    private var scrollX: CGFloat = 0
    /// Set when the active tab or the titles change: the next layout scrolls the active tab into view.
    /// A scroll by hand clears it, so the strip stays where Nic put it.
    private var revealActive = true
    private var lastWidth: CGFloat = 0
    /// The tabs not fully in view, in strip order. The chevron's menu lists them.
    private(set) var hiddenTabs: [Int] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        // More tabs than room: they stop at the strip's edge instead of drawing under the type filter.
        clipsToBounds = true
        clip.clipsToBounds = true
        addSubview(clip)
        plus.target = self
        KeyTips.set(plus, "New Tab (⌘T)", "newTab")
        addSubview(plus)
        overflow.target = self
        // Respond on press, as a pop-up button does: the menu opens on mouse down.
        overflow.sendAction(on: .leftMouseDown)
        overflow.setAccessibilityLabel("Hidden tabs")
        overflow.isHidden = true
        addSubview(overflow)
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("Tabs")
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func newTab() { onNew?() }

    /// The tab names' font size, for QA.
    var titleFontSize: CGFloat? {
        (buttons.first?.attributedTitle.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize
    }

    /// For QA: the chevron shows, and the active tab is fully inside the visible part of the strip.
    var overflowShown: Bool { !overflow.isHidden }
    var activeTabInView: Bool {
        guard buttons.indices.contains(active) else { return false }
        let f = buttons[active].frame
        return f.minX >= -0.5 && f.maxX <= clip.bounds.width + 0.5
    }

    /// For QA: each tab's gap between its name and its ×, with the × showing on every tab.
    func qaCloseGaps() -> [CGFloat?] {
        layoutSubtreeIfNeeded()
        buttons.forEach { $0.qaHover(true) }
        defer { buttons.forEach { $0.qaHover(false) } }
        return buttons.map { $0.qaCloseGap() }
    }
    /// For QA: a picture shows the × on every tab, as under the mouse.
    func qaHoverAll(_ on: Bool) { buttons.forEach { $0.qaHover(on) } }

    @objc private func clicked(_ b: NSButton) {
        if NSEvent.modifierFlags.contains(.option) || NSApp.currentEvent?.buttonNumber == 2 { onClose?(b.tag) } else { onSelect?(b.tag) }
    }

    func close(_ i: Int) { onClose?(i) }
    func select(_ i: Int) { onSelect?(i) }
    func spring(_ i: Int) { onSpring?(i) }
    func menu(forTab i: Int) -> NSMenu? { onMenu?(i) }
    func drop(on i: Int, urls: [URL], copy: Bool) -> Bool { onDrop?(i, urls, copy) ?? false }
    /// The folder a drop on the tab goes into, nil for search results.
    func folder(of i: Int) -> String? { paths.indices.contains(i) && isSearch?(i) != true ? paths[i] : nil }

    /// A tab let go after a sideways drag: the slot under its centre is its new place.
    func finishDrag(_ b: TabButton) {
        let mid = b.frame.midX
        var to = buttons.filter { $0 !== b }.filter { $0.frame.midX < mid }.count
        to = min(max(0, to), buttons.count - 1)
        if to != b.tag { onMove?(b.tag, to) } else { needsLayout = true }
    }

    /// The chevron's menu: 1 item per hidden tab, in strip order.
    func overflowMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for i in hiddenTabs where titles.indices.contains(i) {
            let item = NSMenuItem(title: titles[i].singleLine, action: #selector(choseHidden(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            menu.addItem(item)
        }
        return menu
    }

    @objc private func showOverflow() {
        let menu = overflowMenu()
        guard !menu.items.isEmpty else { return }
        // Opened from a run-loop block, not from inside the button's own tracking (swift.md: menus open late otherwise).
        RunLoop.main.perform { [weak self] in
            guard let self else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: self.overflow.frame.minX, y: self.overflow.frame.maxY + 2), in: self)
        }
    }

    /// A tab chosen in the chevron's menu: selected, and scrolled into view by the next layout.
    @objc func choseHidden(_ item: NSMenuItem) {
        revealActive = true
        onSelect?(item.tag)
        needsLayout = true
    }

    override func scrollWheel(with event: NSEvent) {
        guard !overflow.isHidden else { return super.scrollWheel(with: event) }
        // A trackpad swipe sideways or a mouse wheel: both move the strip, 1:1 with the gesture.
        let dx = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        let step = event.hasPreciseScrollingDeltas ? dx : dx * 10
        revealActive = false
        scrollX -= step
        needsLayout = true
    }

    private func rebuild() {
        // Layer colours resolve with the current appearance: outside a draw that is the Mac's, not Filee's pinned theme
        // (light Filee on a dark Mac drew the active tab as a dark pill with black text).
        effectiveAppearance.performAsCurrentDrawingAppearance { rebuildButtons() }
    }

    /// A theme switch reaches this view after the window's: the tab colours resolve again here, with the new appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        rebuild()
    }

    private func rebuildButtons() {
        buttons.forEach { $0.removeFromSuperview() }
        let closable = titles.count > 1
        buttons = titles.map(\.singleLine).enumerated().map { i, t in
            let b = TabButton(tabTitle: t, target: self, action: #selector(clicked(_:)))
            b.tag = i
            b.strip = self
            b.closable = closable
            b.isActiveTab = i == active
            b.isBordered = false
            b.wantsLayer = true
            b.layer?.cornerRadius = Theme.radius(.small)
            let isActive = i == active
            // Location colours: the active tab is a plain tab on the tinted row, as a sheet in front of its colour.
            b.layer?.backgroundColor = (isActive ? (paneTint == nil ? Theme.surface2 : Theme.bg) : NSColor.clear).cgColor
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail
            b.attributedTitle = NSAttributedString(string: t, attributes: [
                .font: Theme.listFont(bold: isActive),
                .foregroundColor: isActive ? Theme.fg : Theme.muted,
                .paragraphStyle: para,
            ])
            let where_ = paths.indices.contains(i) ? ArchiveCache.shared.displayPath(paths[i]).abbreviatingHome : t
            b.setAccessibilityRole(.radioButton)
            b.setAccessibilityLabel(t)
            b.setAccessibilityValue(isActive ? 1 : 0)
            b.setAccessibilityHelp(where_)
            b.toolTip = "\(where_)\nClick: show. Drag: move the tab. Right-click: more. Drop files: move or copy them here."
            clip.addSubview(b)
            return b
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        // A margin around each tab and its name: 8 px from the pane's edge, 4 px above and below, and what `TabButton` keeps
        // around its name (a whole name leaves the × its room, shown or not, so a tab never changes width under the mouse).
        let h = bounds.height
        let p = (h * 0.7).rounded(), edge = Theme.Space.s, gap = Theme.Space.xs
        // Tabs shrink to share the room before any hides behind the chevron: the room is what's left after the 8 px
        // margins, the + (p + 4) and the 4 px gaps, so tabs at maxW always fit. A flat 48 px reserve left out the gaps,
        // so 4 shrunk tabs overflowed by a few px once the larger type filter (PR 22) narrowed the strip (worst suite).
        let n = CGFloat(max(1, buttons.count))
        let reserve = edge + edge + p + gap + gap * (n - 1)
        // At the least, 2 letters' width of the name shows, at any zoom.
        let minW = TabButton.tightMargins + 2 * Theme.listSize
        let maxW = max(minW, min(Theme.listSize * 15, ((bounds.width - reserve) / n).rounded(.down)))
        let widths = buttons.map { min(maxW, $0.fullWidth) }
        let total = widths.reduce(0, +) + gap * CGFloat(max(0, widths.count - 1))
        if bounds.width != lastWidth { revealActive = true; lastWidth = bounds.width }
        // Without overflow the + follows the last tab; with it, the + and the chevron hold the trailing edge.
        let fits = edge + total + edge + p + gap <= bounds.width
        overflow.isHidden = fits
        let room = fits ? bounds.width - edge : max(0, bounds.width - edge - (p + gap) * 2 - gap)
        clip.frame = NSRect(x: edge, y: 0, width: room, height: h)
        let maxScroll = max(0, total - room)
        if fits { scrollX = 0 }
        var starts: [CGFloat] = []
        var x: CGFloat = 0
        for w in widths { starts.append(x); x += w + gap }
        if !fits, revealActive, widths.indices.contains(active) {
            let a = starts[active], b = a + widths[active]
            if a < scrollX { scrollX = a } else if b > scrollX + room { scrollX = b - room }
        }
        scrollX = min(max(0, scrollX), maxScroll)
        revealActive = false
        hiddenTabs = []
        for (i, b) in buttons.enumerated() {
            let left = starts[i] - scrollX
            b.frame = NSRect(x: left, y: gap, width: widths[i], height: h - 2 * gap)
            if left < -0.5 || left + widths[i] > room + 0.5 { hiddenTabs.append(i) }
        }
        let py = ((h - p) / 2).rounded()
        if fits {
            plus.frame = NSRect(x: min(edge + x + gap, bounds.width - p - gap), y: py, width: p, height: p)
        } else {
            overflow.frame = NSRect(x: bounds.width - p - gap, y: py, width: p, height: p)
            plus.frame = NSRect(x: bounds.width - (p + gap) * 2, y: py, width: p, height: p)
            overflow.toolTip = Count.of(hiddenTabs.count, "hidden tab", "hidden tabs")
        }
    }
}

/// 1 tab in the strip: a click shows it, a sideways drag moves it, the × (on the active tab and on hover) closes it,
/// a right-click opens its menu, and files dropped on it go into its folder (hovering a moment shows the tab).
final class TabButton: NSButton {
    weak var strip: TabStrip?
    var closable = false { didSet { updateClose() } }
    var isActiveTab = false { didSet { updateClose() } }
    private var hovering = false { didSet { updateClose() } }
    private var showsClose: Bool { closable && (isActiveTab || hovering) }
    /// Made the first time the × shows (a strip rebuilds every tab's button on each change).
    private var closeButton: NSButton?
    private var springTimer: Timer?
    private static let closeSize: CGFloat = 14

    override class var cellClass: AnyClass? {
        get { TabCell.self }
        set {}
    }

    /// The width that shows the whole name.
    var fullWidth: CGFloat { attributedTitle.size().width.rounded(.up) + margins }
    /// What the tab keeps on both sides of its name.
    private var margins: CGFloat { Theme.Space.l + (closable ? Theme.Space.s + Self.closeSize + Theme.Space.xs : Theme.Space.l) }
    /// The same in a tab too narrow for its whole name, with the × showing.
    static let tightMargins = Theme.Space.s + Theme.Space.xs + closeSize + Theme.Space.xs

    /// Where the name is drawn: cut with "…" before the ×, never under it. A tab too narrow for its whole name has smaller
    /// margins, and gives the ×'s room to the name while the × is hidden (else 4 tabs in 2 panes show 1 or 2 letters each).
    fileprivate func nameRect(in b: NSRect) -> NSRect {
        let h = min(b.height, attributedTitle.size().height.rounded(.up))
        let tight = b.width < fullWidth
        let left = tight ? Theme.Space.s : Theme.Space.l
        let both = !tight ? margins : showsClose ? Self.tightMargins : 2 * Theme.Space.s
        return NSRect(x: b.minX + left, y: b.minY + ((b.height - h) / 2).rounded(), width: max(0, b.width - both), height: h)
    }

    private var closeRect: NSRect {
        NSRect(x: bounds.width - Theme.Space.xs - Self.closeSize, y: ((bounds.height - Self.closeSize) / 2).rounded(),
               width: Self.closeSize, height: Self.closeSize)
    }

    convenience init(tabTitle title: String, target: AnyObject?, action: Selector) {
        self.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        registerForDraggedTypes([.fileURL])
        updateClose()
    }

    private func updateClose() {
        let show = showsClose
        needsDisplay = true
        if show, closeButton == nil {
            let b = NSButton()
            b.image = Icons.symbol("xmark", size: 10)
            b.isBordered = false
            b.bezelStyle = .regularSquare
            b.contentTintColor = Theme.muted
            KeyTips.set(b, "Close Tab (⌘W)", "closeTab")
            b.setAccessibilityLabel("Close the tab “\(title)”")
            b.target = self
            b.action = #selector(closeClicked)
            addSubview(b)
            closeButton = b
            needsLayout = true
        }
        closeButton?.isHidden = !show
    }

    @objc private func closeClicked() { strip?.close(tag) }

    override func layout() {
        super.layout()
        closeButton?.frame = closeRect
    }

    /// For QA: the points between the last pixel the name draws and the ×, read from the drawn tab, not from the layout
    /// above. Nil when the name draws nothing, or the × isn't inside the tab.
    func qaCloseGap() -> CGFloat? {
        layoutSubtreeIfNeeded()
        guard closable, bounds.contains(closeRect), closeButton.map({ $0.frame == closeRect }) ?? true else { return nil }
        let hidden = closeButton?.isHidden ?? true
        closeButton?.isHidden = true
        defer { closeButton?.isHidden = hidden }
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        // The tab's own colour, from the middle of its height just inside the left edge: the name starts further in.
        let scale = CGFloat(rep.pixelsWide) / bounds.width
        guard let base = rep.colorAt(x: Int(4 * scale), y: rep.pixelsHigh / 2)?.usingColorSpace(.deviceRGB) else { return nil }
        // Not the rows at the top and bottom, where the rounded corners are.
        let inset = Int(5 * scale)
        for x in stride(from: rep.pixelsWide - 1, through: 0, by: -1) {
            for y in inset..<max(inset, rep.pixelsHigh - inset) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let d = abs(c.redComponent - base.redComponent) + abs(c.greenComponent - base.greenComponent)
                    + abs(c.blueComponent - base.blueComponent) + abs(c.alphaComponent - base.alphaComponent)
                if d > 0.15 { return closeRect.minX - CGFloat(x + 1) / scale }
            }
        }
        return nil
    }

    /// For QA: the × shows, as under the mouse.
    func qaHover(_ on: Bool) { hovering = on }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func menu(for event: NSEvent) -> NSMenu? { strip?.menu(forTab: tag) }

    /// A click, or a sideways drag that moves the tab (it follows the mouse, the strip finds its new slot on release).
    override func mouseDown(with event: NSEvent) {
        guard let window, event.clickCount == 1, closable else { return super.mouseDown(with: event) }
        let start = event.locationInWindow
        let x0 = frame.minX
        var dragging = false
        while let e = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if e.type == .leftMouseUp { break }
            let dx = e.locationInWindow.x - start.x
            if !dragging, abs(dx) > 6 {
                dragging = true
                superview?.addSubview(self, positioned: .above, relativeTo: nil)
            }
            if dragging { setFrameOrigin(NSPoint(x: x0 + dx, y: frame.minY)) }
        }
        if dragging { strip?.finishDrag(self) } else { sendAction(action, to: target) }
    }

    // MARK: Drop

    private func operation(_ info: NSDraggingInfo) -> NSDragOperation {
        guard let folder = strip?.folder(of: tag) else { return [] }
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard PathCrumbs.canDrop(urls, into: folder) else { return [] }
        return dragOperation(info, into: folder, urls: urls)
    }

    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation {
        let op = operation(info)
        // Search results take no drop on the tab's name, but show, for the folders among them.
        guard !op.isEmpty || strip?.isSearch?(tag) == true else { return [] }
        if !op.isEmpty {
            layer?.borderWidth = 2
            layer?.borderColor = Theme.accent.cgColor
        }
        // Hovering shows the tab, so the drop can go into a folder inside it.
        springTimer?.invalidate()
        springTimer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: false) { [weak self] _ in
            guard let self, !self.isActiveTab else { return }
            self.strip?.spring(self.tag)
        }
        return op
    }

    override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation { operation(info) }

    override func draggingExited(_ sender: NSDraggingInfo?) { endDrag() }

    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        defer { endDrag() }
        guard let folder = strip?.folder(of: tag) else { return false }
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard PathCrumbs.canDrop(urls, into: folder), !ArchiveCache.shared.isInside(folder) else { return false }
        return strip?.drop(on: tag, urls: urls, copy: dragOperation(info, into: folder, urls: urls) == .copy) ?? false
    }

    private func endDrag() {
        springTimer?.invalidate()
        springTimer = nil
        layer?.borderWidth = 0
    }
}

/// Draws a tab's name in its own part of the tab. A plain button cell centres it over the whole width, under the ×.
private final class TabCell: NSButtonCell {
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        guard let tab = controlView as? TabButton else { return super.drawInterior(withFrame: cellFrame, in: controlView) }
        attributedTitle.draw(in: tab.nameRect(in: tab.bounds))
    }
}

/// 1 pane: tabs, path, the file view, the filter line. Each pane has its own tabs, history and view.
final class PaneController: NSObject, FileViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
    let container = PaneContainerView()
    let accentBar = ColorView(Theme.activeBar)
    /// The active pane's 3 px accent edge on its left (settings.json `activePaneEdge`, 2 panes only). Grey while the
    /// window isn't key, so only the pane that takes the keys is marked.
    let activeEdge = ColorView(Theme.activeBar)
    /// Location colours: a wash of the place's colour behind the tabs and the path. Hidden in the accent theme.
    let headWash = ColorView(.clear)
    let tabStrip = TabStrip()
    /// The drives above the tabs (settings.json `driveBar`).
    let driveBar = DriveBar()
    let typeBar = TypeFilterBar()
    let pathField = PathField()
    /// The path as clickable folders; the path field replaces it while a path is typed.
    let crumbs = PathCrumbs()
    /// Back, Forward, Enclosing Folder: a mouse-reachable copy of the Go menu commands. Hidden below `navMinWidth`.
    private let backButton = PaneController.navButton(symbol: "chevron.left", tip: "Back")
    private let forwardButton = PaneController.navButton(symbol: "chevron.right", tip: "Forward")
    private let upButton = PaneController.navButton(symbol: "chevron.up", tip: "Enclosing Folder")
    /// Under the tabs, right of the path: what the folder holds and the free space on its volume, in the file list's size.
    let countLabel = label("", size: .caption, color: Theme.fg2)
    /// Folders and files in the listing, counted when it changes (not at each selection change).
    private var contents = (folders: 0, files: 0)
    private var freeText = ""
    private var freeAsk = 0
    /// The line with and without the free space: a narrow pane shows the short one, or none (PathRowFit).
    private var countForms: (full: NSAttributedString, short: NSAttributedString) = (NSAttributedString(), NSAttributedString())
    /// The Git branch before the count (SPEC 3.9, settings.json `gitStatus`).
    let gitBranch = GitBranchView()
    /// The folders offered while a path is typed (SPEC 4.4).
    lazy var suggestions: PathSuggestions = {
        let s = PathSuggestions()
        s.onPick = { [weak self] in self?.goToSuggestion($0) }
        return s
    }()
    /// Set by the README screenshots (QA demoVolumes): the free space every pane shows.
    static var demoFreeSpace: String?
    // Type-to-filter shows what you type at the top of the pane: the query, a blinking caret, the count.
    let filterBar = ColorView(Theme.accentSoft)
    /// Compare Panes (SPEC 3.8): this pane's counts and buttons, under the path while it's on.
    let compareBar = CompareBar()
    let archiveBar = ArchiveBar()
    private let filterStripe = ColorView(Theme.accent)
    private let filterIcon = NSImageView()
    let filterLabel = label("", size: .title, weight: .bold, color: Theme.fg)
    private let filterCaret = ColorView(Theme.accent)
    private let filterHint = label("", size: .body, color: Theme.fg2)
    /// ✕ in the filter bar: clears the filter with the mouse, as Esc does.
    private let filterClear = iconButton("xmark.circle.fill", tip: "Clear the filter (Esc)", target: nil, action: #selector(PaneController.clickClearFilter))
    /// Opened with the mouse (the filter button, View > Filter This Folder): the bar shows, empty, waiting for a letter.
    private var filterArmed = false
    private var caretTimer: Timer?
    let messageLabel = label("", size: .control, color: Theme.muted)
    /// Above the message, only in an empty folder (settings.json `emptyFolderHelp`): where files can be dropped.
    private let messageIcon = NSImageView()
    /// Under the message: what to do about it (Clear Filter, Show All Files, New Folder and Paste, Open Privacy Settings),
    /// up to 2 side by side, centred, the first the main one.
    /// Made with the first message that has a button.
    private var messageButtons: [NSButton] = []
    private static let messageButtonCount = 2
    private var messageActions: [(String, () -> Void)] = []
    /// The empty-folder message with its Paste button shows: a clipboard change sets the buttons again.
    private var emptyHelpShown = false
    let contentHost = FlippedView()

    unowned let window: BrowserWindowController
    let index: Int
    private(set) var tabs: [TabModel] = []
    private(set) var activeTab = 0
    private(set) var fileView: FileView!
    private var views: [ViewMode: FileView] = [:]

    var isActivePane: Bool { window.activePaneIndex == index }
    var tab: TabModel { tabs[activeTab] }
    var folderModel: FolderModel { tab.folder }
    var path: String { tab.path }

    init(window: BrowserWindowController, index: Int, state: PaneState?) {
        self.window = window
        self.index = index
        super.init()
        // A folder that's gone, or on a disk that isn't connected yet, keeps its tab: the pane says why (SPEC 3.7).
        let startTabs = state?.tabs ?? []
        let paths = startTabs.isEmpty ? [index == 0 ? Theme.settings.newTabPath.expandingHome : NSHomeDirectory()] : startTabs.map { $0.path.expandingHome }
        for p in paths { tabs.append(TabModel(path: canonicalFolder(p), view: AppDelegate.shared.view(for: p))) }
        activeTab = min(max(0, state?.activeTab ?? 0), tabs.count - 1)
        buildUI()
        showTab(activeTab)
        drivesChanged()
    }

    private func buildUI() {
        container.wantsLayer = true
        container.layer?.backgroundColor = Theme.bg.cgColor
        pathField.isBordered = false
        pathField.setAccessibilityLabel("Folder path")
        pathField.drawsBackground = false
        pathField.isEditable = false
        pathField.isSelectable = false
        pathField.focusRingType = .none
        pathField.lineBreakMode = .byTruncatingHead
        pathField.cell?.usesSingleLineMode = true
        pathField.delegate = self
        pathField.onClick = { [weak self] in
            guard let self else { return }
            if self.folderModel.isSearch { self.editSearch() } else { self.editPath() }
        }
        pathField.isHidden = true
        gitBranch.isHidden = true
        gitBranch.onTop = { [weak self] top in
            guard let self else { return }
            self.window.activate(pane: self.index)
            self.navigate(to: top)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(gitChanged), name: GitCenter.changed, object: nil)
        crumbs.onEdit = { [weak self] in self?.editPath() }
        crumbs.onGo = { [weak self] p in self?.goFromCrumb(p) }
        crumbs.menuForFolder = { [weak self] p in
            guard let self else { return nil }
            self.window.activate(pane: self.index)
            return self.window.folderMenu(p, in: self)
        }
        crumbs.onDrop = { [weak self] urls, folder, copy in
            guard let self else { return false }
            self.window.activate(pane: self.index)
            return self.window.drop(urls: urls, into: folder, copy: copy)
        }
        backButton.target = self
        backButton.action = #selector(clickBack)
        // Right-click (or a long press) on Back or Forward: the history, to jump several folders at once.
        for (b, back) in [(backButton, true), (forwardButton, false)] {
            let m = NSMenu()
            m.identifier = NSUserInterfaceItemIdentifier(back ? "back" : "forward")
            m.delegate = self
            b.menu = m
            KeyTips.set(b, (back ? "Back (⌘[)" : "Forward (⌘])") + "\nRight-click: the history", back ? "back" : "forward")
        }
        forwardButton.target = self
        forwardButton.action = #selector(clickForward)
        upButton.target = self
        upButton.action = #selector(clickUp)
        // A click on a tab: that pane is the active one and has the keys, so Delete never acts on the other pane's files.
        tabStrip.onSelect = { [weak self] i in
            guard let self else { return }
            self.window.activate(pane: self.index)
            self.showTab(i)
            self.focusContent()
        }
        // Files held over a tab show it. The drag isn't over: nothing takes the keys.
        tabStrip.onSpring = { [weak self] i in self?.showTab(i) }
        tabStrip.isSearch = { [weak self] i in self.map { $0.tabs.indices.contains(i) && $0.tabs[i].folder.isSearch } ?? false }
        tabStrip.onClose = { [weak self] i in self?.closeTab(i) }
        tabStrip.onNew = { [weak self] in
            guard let self else { return }
            self.window.activate(pane: self.index)
            self.newTab()
            self.focusContent()
        }
        tabStrip.onMenu = { [weak self] i in self?.tabMenu(i) }
        tabStrip.onMove = { [weak self] from, to in self?.moveTab(from, to: to) }
        tabStrip.onDrop = { [weak self] i, urls, copy in
            guard let self, self.tabs.indices.contains(i), !self.tabs[i].folder.isSearch else { return false }
            self.window.activate(pane: self.index)
            return self.window.drop(urls: urls, into: self.tabs[i].path, copy: copy)
        }
        typeBar.onSelect = { [weak self] f in self?.setTypeFilter(f) }
        driveBar.onGo = { [weak self] root in self?.goToDrive(root) }
        driveBar.onEject = { [weak self] root in self?.window.eject(root) }
        driveBar.onDrop = { [weak self] urls, folder, copy in
            guard let self else { return false }
            self.window.activate(pane: self.index)
            return self.window.drop(urls: urls, into: folder, copy: copy)
        }
        driveBar.menuForDrive = { [weak self] root in self?.driveMenu(root) }
        filterLabel.lineBreakMode = .byTruncatingHead
        filterHint.alignment = .right
        filterHint.lineBreakMode = .byTruncatingHead
        filterIcon.image = Icons.symbol("line.3.horizontal.decrease")
        filterIcon.contentTintColor = Theme.accent
        filterClear.target = self
        for v in [filterStripe, filterIcon, filterLabel, filterCaret, filterHint, filterClear] as [NSView] { filterBar.addSubview(v) }
        filterBar.isHidden = true
        compareBar.onSelect = { [weak self] in
            guard let self else { return }
            self.window.compareSelectDifferences(in: self)
        }
        compareBar.onOnly = { [weak self] on in self?.window.setCompareDifferencesOnly(on) }
        compareBar.onEnd = { [weak self] in self?.window.endCompare() }
        archiveBar.onExtract = { [weak self] in self?.extractArchive() }
        messageLabel.alignment = .center
        messageLabel.maximumNumberOfLines = 10
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.isHidden = true
        messageIcon.imageScaling = .scaleProportionallyUpOrDown
        messageIcon.contentTintColor = Theme.muted
        messageIcon.isHidden = true
        headWash.isHidden = true
        for v in [headWash, accentBar, driveBar, tabStrip, typeBar, backButton, forwardButton, upButton, crumbs, pathField, gitBranch, countLabel, contentHost, compareBar, archiveBar, filterBar, messageIcon, messageLabel, activeEdge] as [NSView] { container.addSubview(v) }
        activeEdge.isHidden = true
        for icon in [filterIcon, messageIcon] { icon.skippedByVoiceOver() }
        let click = NSClickGestureRecognizer(target: self, action: #selector(headerClicked))
        tabStrip.addGestureRecognizer(click)
        click.delaysPrimaryMouseButtonEvents = false
    }

    @objc private func headerClicked() { window.activate(pane: index); focusContent() }

    private static func navButton(symbol: String, tip: String) -> NSButton {
        let b = NSButton(image: Icons.symbol(symbol) ?? NSImage(), target: nil, action: nil)
        b.isBordered = false
        b.bezelStyle = .regularSquare
        b.contentTintColor = Theme.muted
        b.imageScaling = .scaleProportionallyDown
        b.toolTip = tip
        b.setAccessibilityLabel(tip.withoutKey)
        return b
    }

    @objc private func clickBack() { window.activate(pane: index); goBack(); focusContent() }
    @objc private func clickForward() { window.activate(pane: index); goForward(); focusContent() }
    @objc private func clickUp() { window.activate(pane: index); goUp(); focusContent() }

    /// The command bar's Filter button: opens the filter bar for typing, or clears a filter that's on.
    func toggleFilter() {
        if !folderModel.query.isEmpty || filterArmed {
            clearFilter()
        } else {
            armFilter()
        }
        focusContent()
    }

    var filterOn: Bool { !folderModel.query.isEmpty || filterArmed }

    /// The top bar's filter field, as typed: the same filter as typing in the files. "" clears it.
    func setFilterText(_ text: String) {
        guard text != folderModel.query else { return }
        if text.isEmpty { clearFilter() } else { folderModel.query = text }
    }

    /// The Back or Forward history menu: nearest folder first.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let id = menu.identifier?.rawValue, id == "back" || id == "forward" else { return }
        menu.removeAllItems()
        let back = id == "back"
        let list = Array((back ? tab.back : tab.forward).reversed().prefix(20))
        for (n, p) in list.enumerated() {
            let it = ClosureMenuItem(title: p == "/" ? "Macintosh HD" : (p as NSString).lastPathComponent.singleLine) { [weak self] in
                guard let self else { return }
                self.window.activate(pane: self.index)
                self.goHistory(back: back, steps: n + 1)
                self.focusContent()
            }
            it.toolTip = ArchiveCache.shared.displayPath(p).abbreviatingHome
            it.image = Icons.symbol("folder")
            menu.addItem(it)
        }
        if list.isEmpty {
            let none = NSMenuItem(title: back ? "Nothing to go back to" : "Nothing to go forward to", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
    }

    /// QA: the first button under the message ("" when none shows), every button's title, a click on one (`index`),
    /// whether the empty folder's icon shows, and the history menus.
    var qaMessageAction: String { qaMessageActions.first ?? "" }
    var qaMessageActions: [String] { messageButtons.filter { !$0.isHidden }.map(\.title) }
    /// The message drawn whole in its label, the buttons below it. It compares pixels: the text drawn at the label's own size
    /// and with room to spare must put down the same ink. Measuring again would only repeat the layout's own mistake.
    var qaMessageFits: Bool {
        guard !messageLabel.isHidden, messageLabel.frame.width > 0 else { return false }
        let size = messageLabel.frame.size
        guard let shown = messageInk(size, maxLines: messageLabel.maximumNumberOfLines),
              let whole = messageInk(NSSize(width: size.width, height: size.height + 400), maxLines: 0) else { return false }
        // The same text at every width a pane can give it, not only this one: 1 width can pass by luck.
        let everyWidth = stride(from: CGFloat(120), through: 420, by: 3).allSatisfy { w in
            let h = Self.messageHeight(messageLabel.attributedStringValue, width: w, maxLines: messageLabel.maximumNumberOfLines)
            return messageInk(NSSize(width: w, height: h), maxLines: messageLabel.maximumNumberOfLines)
                == messageInk(NSSize(width: w, height: h + 400), maxLines: 0)
        }
        return shown > 0 && shown == whole && everyWidth
            && messageButtons.filter { !$0.isHidden }.allSatisfy { $0.frame.minY >= messageLabel.frame.maxY - 0.5 }
    }
    /// The pixels the message's text covers, drawn off screen in a label of this size.
    private func messageInk(_ size: NSSize, maxLines: Int) -> Int? {
        let copy = label("", size: .control, color: Theme.muted)
        copy.alignment = messageLabel.alignment
        copy.maximumNumberOfLines = maxLines
        copy.lineBreakMode = messageLabel.lineBreakMode
        copy.attributedStringValue = messageLabel.attributedStringValue
        copy.frame = NSRect(origin: .zero, size: size)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width.rounded(.up)), pixelsHigh: Int(size.height.rounded(.up)),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        copy.cacheDisplay(in: copy.bounds, to: rep)
        guard let data = rep.bitmapData else { return nil }
        var ink = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide where data[y * rep.bytesPerRow + x * 4 + 3] > 64 { ink += 1 }
        }
        return ink
    }
    var qaMessageIcon: Bool { !messageIcon.isHidden }
    /// QA: every shown message button lies inside the pane (a narrow pane stacks them).
    var qaMessageButtonsInside: Bool {
        messageButtons.filter { !$0.isHidden }.allSatisfy { container.bounds.contains($0.frame) }
    }
    func qaRunMessageAction(index: Int = 0) -> Bool {
        guard index < messageButtons.count, !messageButtons[index].isHidden else { return false }
        let button = messageButtons[index]
        // A real click must reach it: a hit test at its centre lands on the button, not on a view above it.
        let centre = NSPoint(x: button.frame.midX, y: button.frame.midY)
        guard let hit = container.hitTest(container.superview?.convert(centre, from: container) ?? centre),
              hit === button || hit.isDescendant(of: button) else { return false }
        clickMessageAction(button)
        return true
    }

    func qaHistoryMenu(back: Bool) -> NSMenu? {
        guard let menu = (back ? backButton : forwardButton).menu else { return nil }
        menuNeedsUpdate(menu)
        return menu
    }

    @objc private func clickMessageAction(_ sender: NSButton) {
        guard sender.tag < messageActions.count else { return }
        window.activate(pane: index)
        messageActions[sender.tag].1()
        focusContent()
    }

    private func makeMessageButtons() {
        messageButtons = (0..<Self.messageButtonCount).map { i in
            let b = NSButton(title: "", target: self, action: #selector(clickMessageAction(_:)))
            b.bezelStyle = .rounded
            b.tag = i
            b.imagePosition = .imageLeading
            b.isHidden = true
            // Above contentHost: under it, the file view took their clicks.
            container.addSubview(b, positioned: .below, relativeTo: activeEdge)
            return b
        }
    }

    /// Sets the buttons under the message (2 at most) and their icons, then lays them out.
    private func setMessageActions(_ actions: [(String, () -> Void)], images: [String?] = []) {
        messageActions = Array(actions.prefix(Self.messageButtonCount))
        if messageButtons.isEmpty {
            guard !messageActions.isEmpty else { return }
            makeMessageButtons()
        }
        for (i, b) in messageButtons.enumerated() {
            b.isHidden = i >= messageActions.count
            b.title = i < messageActions.count ? messageActions[i].0 : ""
            b.image = i < images.count ? images[i].flatMap { Icons.symbol($0) } : nil
            b.setAccessibilityLabel(b.title)
        }
        if !messageActions.isEmpty { layout() }
    }

    /// The empty folder's buttons: New Folder, then Paste while the clipboard holds files (Move … Here after a cut).
    private func emptyFolderActions() -> ([(String, () -> Void)], [String?]) {
        var actions: [(String, () -> Void)] = [("New Folder", { [weak self] in _ = self?.window.perform("newFolder") })]
        var images: [String?] = ["folder.badge.plus"]
        let n = Self.clipboardFileCount
        if n > 0 {
            let what = n == 1 ? "1 Item" : "\(n.formatted()) Items"
            actions.append((CutState.validCount > 0 ? "Move \(what) Here" : "Paste \(what)", { [weak self] in self?.window.paste(nil) }))
            images.append("doc.on.clipboard")
        }
        return (actions, images)
    }

    /// The clipboard changed (Copy, Cut, Filee back in front): Paste in an empty folder shows, hides or counts again.
    func clipboardChanged() {
        guard emptyHelpShown else { return }
        let (actions, images) = emptyFolderActions()
        setMessageActions(actions, images: images)
    }

    /// File URLs on the clipboard, read again only when it changes (its change count).
    private static var clipboardCache: (change: Int, count: Int) = (-1, 0)
    static var clipboardFileCount: Int {
        let pb = Clipboard.board
        if pb.changeCount != clipboardCache.change {
            let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            clipboardCache = (pb.changeCount, urls?.count ?? 0)
        }
        return clipboardCache.count
    }

    /// The height a message needs at this width. Laid out with TextKit: the label's own `cellSize` came out too short for
    /// these messages, and the last line ended in "…". A label can break a line a few points earlier than TextKit does, so
    /// it measures 12 pt narrower: at worst 1 spare line, never a cut-off one.
    private static func messageHeight(_ text: NSAttributedString, width: CGFloat, maxLines: Int) -> CGFloat {
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        let box = NSTextContainer(size: NSSize(width: max(40, width - 12), height: 10_000))
        box.lineFragmentPadding = 2   // a label's own inset on each side
        box.maximumNumberOfLines = maxLines
        layout.addTextContainer(box)
        storage.addLayoutManager(layout)
        return withExtendedLifetime(storage) {
            layout.ensureLayout(for: box)
            return ceil(layout.usedRect(for: box).height) + 6   // room for a label's slightly taller lines
        }
    }

    /// The pane macOS privacy refused (SPEC 3.6): "Filee can't see this folder yet", then a greyer, calm line.
    private static func refusedText(name: String) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.paragraphSpacing = Theme.Space.xs
        let a = NSMutableAttributedString(string: "Filee can't see this folder yet\n",
                                          attributes: [.font: Theme.ui(.control, weight: .medium), .foregroundColor: Theme.fg2, .paragraphStyle: para])
        a.append(NSAttributedString(string: "macOS keeps “\(name.singleLine)” private until you allow it. Nothing is broken.",
                                    attributes: [.font: Theme.ui(.body), .foregroundColor: Theme.muted, .paragraphStyle: para]))
        return a
    }

    /// A folder that isn't there (SPEC 3.7): what happened, the path on its own line (cut in the middle, the tooltip has
    /// it whole), then what to do.
    private static func missingText(_ why: MissingFolder) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.paragraphSpacing = Theme.Space.xs
        let pathPara = NSMutableParagraphStyle()
        pathPara.setParagraphStyle(para)
        pathPara.lineBreakMode = .byTruncatingMiddle
        let a = NSMutableAttributedString(string: why.title + "\n",
                                          attributes: [.font: Theme.ui(.control, weight: .medium), .foregroundColor: Theme.fg2, .paragraphStyle: para])
        a.append(NSAttributedString(string: why.path + "\n",
                                    attributes: [.font: Theme.ui(.body), .foregroundColor: Theme.fg2, .paragraphStyle: pathPara]))
        a.append(NSAttributedString(string: why.hint,
                                    attributes: [.font: Theme.ui(.body), .foregroundColor: Theme.muted, .paragraphStyle: para]))
        return a
    }

    /// Grant Access…: an open panel on the protected folder (FolderGrants); once it's granted, every refused pane lists again.
    private func grantAccess() {
        let path = folderModel.path
        FolderGrants.shared.ask(for: path, window: container.window) { [weak self] granted in
            // Cancel or Esc: nothing chosen, the pane stays as it was.
            guard let self, let granted else { return }
            AppDelegate.shared.windows.forEach { $0.folderAccessChanged() }
            if !granted { self.window.toast.show("That folder doesn't cover “\((path as NSString).lastPathComponent.singleLine)”",
                                                 detail: "Choose the folder Grant Access… opens on.", error: true) }
        }
    }

    /// "This folder is empty", then a greyer "Drop files here, or" over the buttons.
    private static var emptyHelpText: NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.paragraphSpacing = Theme.Space.xs
        let a = NSMutableAttributedString(string: "This folder is empty\n",
                                          attributes: [.font: Theme.ui(.control, weight: .medium), .foregroundColor: Theme.fg2, .paragraphStyle: para])
        a.append(NSAttributedString(string: "Drop files here, or", attributes: [.font: Theme.ui(.body), .foregroundColor: Theme.muted, .paragraphStyle: para]))
        return a
    }

    @objc private func clickClearFilter() {
        window.activate(pane: index)
        clearFilter()
        focusContent()
    }

    /// Shows the filter bar, empty, with the caret: the next letter typed filters.
    func armFilter() {
        filterArmed = true
        updateFilterBar()
    }

    /// The path row shows when View > Show or Hide Path Bar says so, and always while the path or a search is
    /// edited (⌘L, ⌥⌘S) or search results show their query there.
    private var pathRowShown: Bool { window.pathBarVisible || pathField.isEditable || folderModel.isSearch }
    private var pathRowWasShown = true

    /// After the path row's reasons change (an edit starts or ends, a search opens): lay out again, or keep it hidden.
    private func syncPathRow() {
        if pathRowShown != pathRowWasShown { layout() } else if !pathRowShown { crumbs.isHidden = true; pathField.isHidden = true }
    }

    func layout() {
        let b = container.bounds
        let rowShown = pathRowShown
        let rowReturns = rowShown && !pathRowWasShown
        pathRowWasShown = rowShown
        // The path row grows with the file list's font (⌘+), as the tabs do.
        let tabH = Theme.tabHeight, pathH = rowShown ? max(26, (Theme.listSize * 1.85).rounded()) : 0, accentH: CGFloat = 3
        accentBar.frame = NSRect(x: 0, y: 0, width: b.width, height: accentH)
        // The drives, above the tabs (settings.json `driveBar`).
        driveBar.isHidden = !Theme.settings.driveBar
        let driveH: CGFloat = driveBar.isHidden ? 0 : DriveBar.height
        driveBar.frame = NSRect(x: 0, y: accentH, width: b.width, height: driveH)
        let tabTop = accentH + driveH
        // The type filter sits right of the tabs; a narrow pane keeps the room for its tabs.
        // It also steps aside when it would leave the tabs too little room: at the largest zoom it covered every tab but 1.
        typeBar.isHidden = b.width < 420 || b.width - typeBar.width - Theme.Space.s < max(200, Theme.listSize * 12)
        // The type buttons have a word under their icon: their row is taller than the tabs, which sit in its middle.
        let tabRowFull = typeBar.isHidden ? tabH : max(tabH, typeBar.rowHeight)
        let typeW = typeBar.isHidden ? 0 : typeBar.width + Theme.Space.s
        typeBar.frame = NSRect(x: b.width - typeW, y: tabTop, width: typeBar.width, height: tabRowFull)
        // A gap after the tabs: the + isn't one of the type buttons.
        tabStrip.frame = NSRect(x: 0, y: tabTop + ((tabRowFull - tabH) / 2).rounded(), width: b.width - typeW - (typeBar.isHidden ? 0 : Theme.Space.s), height: tabH)
        // The row tabStrip and typeBar share only fully collapses when both are hidden — typeBar can be
        // showing its type-filter buttons even with a single (hidden) tab, and still needs the row.
        let tabRowH: CGFloat = (tabStrip.isHidden && typeBar.isHidden) ? 0 : tabRowFull
        // Editing a search: the Names / Contents switch takes the count's place.
        let switchShown = rowShown && editingSearch
        if switchShown || searchSwitchMade { searchSwitch.isHidden = !switchShown }
        // Measured only while it shows: this runs at every frame of a sliding panel.
        let switchSize = switchShown ? searchSwitch.fittingSize : .zero
        let countH = ceil(Theme.listSize * 1.3)
        let fieldH = (Theme.listSize * 1.35).rounded()
        // Below navMinWidth, Back/Forward/Up step aside and the crumbs/path field take the full row, as before.
        let navMinWidth: CGFloat = 260
        // The path ends 4 pt before the count's box, which ends 4 pt before the pane's edge.
        let edge = Theme.Space.xs, pathEnd = 2 * edge
        let navH = pathH - 4, navW: CGFloat = 20, navGap: CGFloat = 2
        let navShown = rowShown && b.width >= navMinWidth
        for btn in [backButton, forwardButton, upButton] { btn.isHidden = !navShown }
        let navTotal = navShown ? navW * 3 + navGap * 2 + Theme.Space.s : 0
        if navShown {
            let navY = tabTop + tabRowH + 2
            backButton.frame = NSRect(x: edge, y: navY, width: navW, height: navH)
            forwardButton.frame = NSRect(x: edge + navW + navGap, y: navY, width: navW, height: navH)
            upButton.frame = NSRect(x: edge + (navW + navGap) * 2, y: navY, width: navW, height: navH)
        }
        let pathX = edge + navTotal
        // The current folder's name stays whole: the free space, the branch's name and the count give way to it, in that order.
        let rowRoom = b.width - pathX - pathEnd
        var countW: CGFloat, branchW: CGFloat = 0
        if switchShown {
            countW = ceil(switchSize.width) + Theme.Space.m
        } else if folderModel.isSearch {
            countLabel.attributedStringValue = countForms.full
            countW = min((b.width * 0.5).rounded(), ceil(countForms.full.size().width) + Theme.Space.m)
        } else {
            func wide(_ t: NSAttributedString) -> CGFloat { t.length == 0 ? 0 : ceil(t.size().width) + Theme.Space.m }
            let counts = [wide(countForms.full), wide(countForms.short), 0]
            let editing = pathField.isEditable
            let branches = [gitBranch.fullWidth, gitBranch.compactWidth, 0].map { $0 > 0 && !editing ? $0 + Theme.Space.s : 0 }
            let fit = PathRowFit.pick(room: rowRoom, least: editing ? Theme.listSize * 14 : crumbs.leastWidth,
                                      counts: counts.map { Double($0) }, branches: branches.map { Double($0) })
            countW = counts[fit.count]
            branchW = branches[fit.branch]
            gitBranch.compact = fit.branch == 1
            countLabel.attributedStringValue = fit.count == 0 ? countForms.full : countForms.short
        }
        countLabel.toolTip = countForms.full.string
        gitBranch.isHidden = !rowShown || branchW == 0
        gitBranch.frame = NSRect(x: b.width - pathEnd - countW - branchW + edge, y: tabTop + tabRowH + edge, width: max(0, branchW - Theme.Space.s), height: max(0, pathH - 2 * edge))
        pathField.frame = NSRect(x: pathX + edge, y: tabTop + tabRowH + ((pathH - fieldH) / 2).rounded(), width: rowRoom - countW - edge, height: fieldH)
        crumbs.frame = NSRect(x: pathX, y: tabTop + tabRowH + 2, width: rowRoom - countW - branchW, height: pathH - 4)
        countLabel.frame = NSRect(x: b.width - countW - edge, y: tabTop + tabRowH + ((pathH - countH) / 2).rounded(), width: countW, height: countH)
        countLabel.alignment = .right
        countLabel.isHidden = !rowShown || switchShown || countW == 0
        if switchShown {
            searchSwitch.frame = NSRect(x: b.width - countW, y: tabTop + tabRowH + ((pathH - switchSize.height) / 2).rounded(),
                                        width: ceil(switchSize.width), height: switchSize.height)
        }
        if !rowShown {
            crumbs.isHidden = true
            pathField.isHidden = true
        }
        let top = tabTop + tabRowH + pathH
        headWash.frame = NSRect(x: 0, y: 0, width: b.width, height: top)
        let archiveH: CGFloat = archiveBar.isHidden ? 0 : archiveBar.height
        // A hidden bar keeps its old place: moving it would lay it out for nothing.
        if !archiveBar.isHidden { archiveBar.frame = NSRect(x: 0, y: top, width: b.width, height: archiveH) }
        let compareH: CGFloat = (compareBar.isHidden ? 0 : compareBar.height) + archiveH
        if !compareBar.isHidden { compareBar.frame = NSRect(x: 0, y: top + archiveH, width: b.width, height: compareH - archiveH) }
        let filterH: CGFloat = (filterBar.isHidden ? 0 : 34) + compareH
        filterBar.frame = NSRect(x: 0, y: top + compareH, width: b.width, height: filterH - compareH)
        contentHost.frame = NSRect(x: 0, y: top + filterH, width: b.width, height: max(0, b.height - top - filterH))
        window.compare?.invalidate()
        layoutFilterBar()
        fileView?.root.frame = contentHost.bounds
        let iconShown = !messageIcon.isHidden
        messageIcon.frame = NSRect(x: ((b.width - 32) / 2).rounded(), y: top + filterH + 36, width: 32, height: 32)
        let messageW = max(0, b.width - 2 * Theme.Space.xl)
        // As tall as its text in this width: a narrow pane wraps it, and the buttons go below it, never over it.
        var messageH: CGFloat = iconShown ? 42 : 60
        if !messageLabel.isHidden, messageW > 0 {
            messageH = max(messageH, Self.messageHeight(messageLabel.attributedStringValue, width: messageW,
                                                        maxLines: messageLabel.maximumNumberOfLines))
        }
        messageLabel.frame = NSRect(x: Theme.Space.xl, y: top + filterH + (iconShown ? 76 : 60), width: messageW, height: messageH)
        let buttonsY = max(top + filterH + 124, messageLabel.frame.maxY + Theme.Space.xs)
        // The buttons side by side, centred as a group, 8 px apart. In a pane too narrow for that (240 pt at the least)
        // they stack, centred, each as wide as the pane allows: never past its edges, where clicks would miss them.
        let shown = messageButtons.filter { !$0.isHidden }
        let widths = shown.map { max(120, textWidth($0.title, font: $0.font ?? Theme.ui(.control)) + 36 + ($0.image == nil ? 0 : 22)) }
        let room = max(0, b.width - 2 * Theme.Space.s)
        let row = widths.reduce(0, +) + CGFloat(max(0, shown.count - 1)) * Theme.Space.s
        if row <= room {
            var bx = ((b.width - row) / 2).rounded()
            for (button, w) in zip(shown, widths) {
                button.frame = NSRect(x: bx, y: buttonsY, width: w, height: 28)
                bx += w + Theme.Space.s
            }
        } else {
            for (i, (button, w)) in zip(shown, widths).enumerated() {
                let bw = min(w, room)
                button.frame = NSRect(x: ((b.width - bw) / 2).rounded(), y: buttonsY + CGFloat(i) * (28 + Theme.Space.s), width: bw, height: 28)
            }
        }
        if editingPath { suggestions.place() }
        // Over everything else, from the bar at the top to the bottom: nothing moves when it shows.
        activeEdge.frame = NSRect(x: 0, y: 0, width: 3, height: b.height)
        // Shown again (View > Show Path Bar): the crumbs or the search title come back as they were.
        if rowReturns { updatePathLabel() }
    }

    // MARK: Active state

    /// Theme switch: layer colours are fixed CGColors, set them again.
    func appearanceChanged() {
        container.layer?.backgroundColor = Theme.bg.cgColor
        tabStrip.active = tabStrip.active
        typeBar.refresh()
        crumbs.needsDisplay = true
        gitBranch.needsDisplay = true
        driveBar.needsDisplay = true
        activeChanged()
    }

    /// The pane's Location colours from its folder (settings.json `colourTheme`, SPEC 3, Location colours). Runs on every folder change,
    /// settings change and volume change; does nothing when the colour stays the same.
    func tintChanged() {
        let volumes = window.sidebar?.volumeColours ?? []
        // A zip shows the disk it is on, not the one that holds its browsing copy.
        let place = ArchiveCache.shared.displayPath(path)
        let tint = Theme.paneTint(for: place, volumes: volumes)
        // A coloured folder tints the pane; the disk's icon in the path keeps the disk's colour, as in the drive bar.
        crumbs.diskColour = tint == nil ? nil
            : Theme.paneTint(for: VolumeMemory.root(of: place, roots: volumes.map(\.root)), volumes: volumes)?.base
        guard tint != container.tint || headWash.isHidden != (tint == nil) else { return }
        container.tint = tint
        headWash.isHidden = tint == nil
        if let tint { headWash.color = tint.head }
        tabStrip.active = tabStrip.active
        crumbs.needsDisplay = true
        driveBar.needsDisplay = true
        typeBar.refresh()
        activeChanged()
    }

    func activeChanged() {
        let active = isActivePane
        // Location colours: the bar keeps its colour on the inactive pane too, so both sides say where they are.
        accentBar.color = container.tint.map { $0.mark } ?? (active ? Theme.activeBar : Theme.line)
        container.alphaValue = active || !window.dualPane ? 1 : Theme.otherPane
        tabStrip.activePane = active
        // The edge and the accent selection follow the keys: the active pane of the key window only (Codex: the
        // emphasis came from the active pane alone, so a window in the background still looked focused).
        let key = window.isKey
        activeEdge.isHidden = !(Theme.settings.activePaneEdge && active && window.dualPane)
        activeEdge.color = key ? (container.tint?.mark ?? Theme.activeBar) : Theme.line2
        driveBar.active = active && key
        typeBar.active = active && key
        updatePathLabel()
        fileView?.activeChanged(active && key)
    }

    private func updatePathLabel() {
        defer { syncPathRow() }
        archiveBar.show(path)
        tintChanged()
        updateDriveBar()
        updateGit()
        backButton.isEnabled = !tab.back.isEmpty
        forwardButton.isEnabled = !tab.forward.isEmpty
        upButton.isEnabled = path != "/" || folderModel.isSearch
        upButton.toolTip = folderModel.isSearch ? "Back to “\((path as NSString).lastPathComponent)”" : "Enclosing Folder"
        guard !pathField.isEditable else { return }
        if let spec = folderModel.search {
            // Search results: the query where the path was. A click edits it.
            crumbs.isHidden = true
            pathField.isHidden = false
            pathField.attributedStringValue = searchTitle(spec)
            pathField.toolTip = "Click to change the search"
        } else {
            crumbs.isHidden = false
            pathField.isHidden = true
            pathField.toolTip = nil
            crumbs.show(path: path, active: isActivePane && window.isKey)
        }
    }

    // MARK: Git

    /// The repository this pane's folder is in, looked up in the background. `again`: the folder was read again, a
    /// repository may have come or gone.
    private func updateGit(again: Bool = false) {
        let onScreen = window.dualPane || isActivePane
        GitCenter.shared.show(Theme.settings.gitStatus && onScreen && !folderModel.isSearch && !ArchiveCache.shared.isInside(path) ? path : nil, for: self, again: again)
    }

    @objc private func gitChanged() {
        gitBranch.show(GitCenter.shared.entry(for: self))
        layout()
    }

    deinit { GitCenter.shared.forget(self) }

    // MARK: Drive bar

    /// The drives the sidebar lists (its order, icons and colours), after a mount, an eject or a settings change.
    func drivesChanged() {
        guard Theme.settings.driveBar, let disks = window.sidebar?.disks else {
            if !driveBar.isHidden { layout() }
            return
        }
        let list = disks.map { r in
            DriveBar.Drive(path: r.path, name: r.name, symbol: r.volumeStyle?.symbol ?? "externaldrive",
                           colour: r.volumeStyle?.color ?? Theme.folderIcon, logo: r.volumeStyle?.logo,
                           ejectable: SidebarController.isEjectable(r))
        }
        driveBar.show(drives: list, current: driveRoot)
        if driveBar.isHidden { layout() }
    }

    /// The mount point this pane's folder is on (a search: the folder it started from).
    private var driveRoot: String {
        VolumeMemory.root(of: ArchiveCache.shared.displayPath(folderModel.search?.base ?? path), roots: driveBar.drives.map(\.path))
    }

    private func updateDriveBar() {
        guard !driveBar.isHidden else { return }
        driveBar.show(drives: driveBar.drives, current: driveRoot)
    }

    /// A click on a drive: back to the last folder this Mac showed on it, or its top when the pane is already there.
    func goToDrive(_ root: String) {
        window.activate(pane: index)
        let roots = driveBar.drives.map(\.path)
        let current = folderModel.search?.base ?? path
        let target = VolumeMemory.target(root: root, current: current, roots: roots, memory: AppDelegate.shared.state.volumeFolders,
                                         home: NSHomeDirectory()) { p in
            var d: ObjCBool = false
            return FileManager.default.fileExists(atPath: p, isDirectory: &d) && d.boolValue
        }
        navigate(to: target)
        focusContent()
    }

    /// A drive's right-click menu: its last folder, its top, the other pane, Finder, Eject.
    private func driveMenu(_ root: String) -> NSMenu {
        window.activate(pane: index)
        let menu = NSMenu()
        let name = driveBar.drives.first { $0.path == root }?.name ?? root
        func add(_ title: String, _ run: @escaping () -> Void) { menu.addItem(ClosureMenuItem(title: title, handler: run)) }
        add("Open “\(name.singleLine)”") { [weak self] in self?.goToDrive(root) }
        add("Open the Top of the Drive") { [weak self] in
            self?.navigate(to: root == "/" ? "/" : root)
            self?.focusContent()
        }
        add("Open in Other Pane") { [weak self] in
            guard let self else { return }
            self.window.showOtherPane().navigate(to: root)
        }
        add("Reveal in Finder") { [weak self] in self?.window.revealInFinder([root]) }
        menu.addItem(DiskColourMenu.item(disk: name, root: root))
        if root.hasPrefix("/Volumes/") {
            menu.addItem(.separator())
            add("Eject “\(name.singleLine)”") { [weak self] in self?.window.eject(root) }
        }
        menu.addItem(.separator())
        add("Drive Bar Settings…") { SettingsWindowController.shared.show(setting: "driveBar") }
        return MenuImages.decorate(menu)
    }

    /// "🔍 invoice ext:pdf  in Projects · Including subfolders": the symbol, the query, then where.
    private func searchTitle(_ spec: SearchSpec) -> NSAttributedString {
        let font = Theme.listFont()
        let out = NSMutableAttributedString()
        // Tinted: a template image in a text is drawn black, in Dark too.
        if let img = Icons.symbol("magnifyingglass", size: 16, style: .tinted(Theme.fg)) {
            let a = NSTextAttachment()
            a.image = img
            let h = font.capHeight + 2
            a.bounds = NSRect(x: 0, y: -1, width: h * img.size.width / max(1, img.size.height), height: h)
            out.append(NSAttributedString(attachment: a))
            out.append(NSAttributedString(string: " "))
        }
        out.append(NSAttributedString(string: spec.text.singleLine, attributes: [.font: Theme.listFont(bold: true), .foregroundColor: Theme.fg]))
        let whereText = folderModel.diskSearch.map { "  in " + $0.scopeTitle + ($0.scopes.isEmpty ? "" : " · Including subfolders") } ?? ""
        out.append(NSAttributedString(string: whereText, attributes: [.font: font, .foregroundColor: Theme.muted]))
        return out
    }

    private func countContents() {
        let folders = folderModel.visible.reduce(0) { $0 + ($1.isFolder ? 1 : 0) }
        contents = (folders, folderModel.visible.count - folders)
    }

    private func updateCount() {
        let m = folderModel
        // The selection is in the status bar: this line leaves the path its room.
        var parts: [String] = []
        let unavailable = m.unavailable
        if m.types != .all, !unavailable { parts.append(m.types.title) }
        if unavailable {
            // A folder that is gone or refused has no count: "0 items" would say it's empty.
            parts.append("Unavailable")
        } else if m.loading != .no {
            parts.append(m.visible.isEmpty ? "Loading…" : "Loading… \(m.visible.count.formatted()) so far")
        } else if let s = m.diskSearch {
            if !m.query.isEmpty {
                parts.append("\(m.visible.count.formatted()) of \(m.unfilteredCount.formatted())")
            } else if !s.finished, s.items.isEmpty {
                parts.append("Searching…")
            } else if s.truncated {
                parts.append(s.engine == .spotlight ? "first \(m.visible.count.formatted()) of \(s.found.formatted())" : "first \(m.visible.count.formatted())")
            } else {
                parts.append(Count.of(m.visible.count, "result", "results"))
            }
        } else if !m.query.isEmpty {
            parts.append("\(m.visible.count.formatted()) of \(m.unfilteredCount.formatted())")
        } else if contents.folders + contents.files == 0 {
            parts.append("0 items")
        } else {
            if contents.folders > 0 { parts.append(Count.of(contents.folders, "folder", "folders")) }
            if contents.files > 0 { parts.append(Count.of(contents.files, "file", "files")) }
        }
        let font = Theme.listFont()
        let text = NSMutableAttributedString(string: parts.joined(separator: " · "), attributes: [.font: font, .foregroundColor: Theme.fg2])
        countForms.short = NSAttributedString(attributedString: text)
        if !freeText.isEmpty, !unavailable {
            text.append(NSAttributedString(string: "  ·  ", attributes: [.font: font, .foregroundColor: Theme.muted]))
            text.append(NSAttributedString(string: freeText, attributes: [.font: font, .foregroundColor: Theme.fg2]))
        }
        countForms.full = text
        layout()
    }

    /// Free space on the folder's volume: slow on network shares (10 to 150 ms), so off the main thread.
    private func updateFreeSpace() {
        freeAsk += 1
        // Results come from many folders, and maybe many disks: no 1 free space to show.
        if folderModel.isSearch {
            freeText = ""
            return
        }
        let ask = freeAsk, url = URL(fileURLWithPath: ArchiveCache.shared.sourceZip(path) ?? path)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let free = url.volumeFreeSpace
            DispatchQueue.main.async {
                guard let self, ask == self.freeAsk else { return }
                let text = Self.demoFreeSpace.map { "\($0) free" } ?? free.map { "\(Format.size($0)) free" } ?? ""
                guard text != self.freeText else { return }
                self.freeText = text
                self.updateCount()
            }
        }
    }

    /// Shows only 1 family of files in this tab (folders stay), or everything again.
    func setTypeFilter(_ f: FileTypeFilter) {
        window.activate(pane: index)
        tab.types = f
        typeBar.selected = f
        folderModel.types = f
        window.refreshCommandBar()
        window.showMessage(f == .all ? "Showing all files" : "Showing only \(f.title) files")
    }

    // MARK: Tabs

    /// Keeps the shown tab's selection for its return. While its folder still lists, that's the one it waits to select.
    private func saveSelection() {
        guard fileView != nil, tabs.indices.contains(activeTab) else { return }
        tab.savedSelection = pendingSelection.isEmpty ? fileView.selectedItems.map(\.path) : pendingSelection
    }

    private func refreshTabStrip() {
        tabStrip.paths = tabs.map(\.path)
        tabStrip.titles = tabs.map { $0.folder.name }
        tabStrip.active = activeTab
    }

    func showTab(_ i: Int) {
        guard i >= 0, i < tabs.count else { return }
        saveSelection()
        if tabs.indices.contains(activeTab), i != activeTab || fileView == nil { folderModel.stopWatching() }
        activeTab = i
        refreshTabStrip()
        typeBar.selected = tab.types
        attach(folderModel)
        setView(tab.view, focus: false)
        loadCurrent(select: tab.savedSelection)
        if !folderModel.isSearch { AppDelegate.shared.rememberDrive(tab.path) }
    }

    /// `select`: paths to select once the new tab's folder is listed (mirrors `navigate(to:select:)`).
    func newTab(path: String? = nil, select: [String] = []) {
        let p = canonicalFolder(path ?? Theme.settings.newTabPath.expandingHome)
        if let message = ArchiveUI.linkMessage(p) { window.showMessage(message, error: true); return }
        let newTabModel = TabModel(path: p, view: AppDelegate.shared.view(for: p))
        newTabModel.savedSelection = select
        tabs.insert(newTabModel, at: activeTab + 1)
        showTab(activeTab + 1)
        window.stateChanged()
    }

    func closeTab(_ i: Int? = nil) {
        let idx = i ?? activeTab
        guard tabs.count > 1 else {
            NSSound.beep()
            return
        }
        tabs[idx].archiveOpening?.cancel()
        tabs[idx].folder.stopWatching()
        let shown = tab
        tabs.remove(at: idx)
        if let i = tabs.firstIndex(where: { $0 === shown }) {
            // Another tab went: the shown one stays as it is, its selection and scroll too.
            activeTab = i
            refreshTabStrip()
            layout()
        } else {
            activeTab = -1
            showTab(min(idx, tabs.count - 1))
        }
        window.stateChanged()
    }

    /// A tab dragged to a new place in the strip. The shown tab stays shown.
    func moveTab(_ from: Int, to: Int) {
        guard tabs.indices.contains(from), tabs.indices.contains(to), from != to else { return }
        let shown = tabs[activeTab]
        let t = tabs.remove(at: from)
        tabs.insert(t, at: to)
        activeTab = tabs.firstIndex { $0 === shown } ?? 0
        refreshTabStrip()
        window.stateChanged()
    }

    func closeOtherTabs(_ keep: Int) {
        guard tabs.indices.contains(keep), tabs.count > 1 else { return }
        let kept = tabs[keep], stays = keep == activeTab
        for t in tabs where t !== kept { t.archiveOpening?.cancel(); t.folder.stopWatching() }
        tabs = [kept]
        if stays {
            activeTab = 0
            refreshTabStrip()
            layout()
        } else {
            activeTab = -1
            showTab(0)
        }
        window.stateChanged()
    }

    /// The right-click menu of a tab.
    func tabMenu(_ i: Int) -> NSMenu? {
        guard tabs.indices.contains(i) else { return nil }
        let folder = tabs[i].path
        let menu = window.folderMenu(folder, in: self)
        menu.autoenablesItems = false
        menu.insertItem(.separator(), at: 0)
        let close = ClosureMenuItem(title: "Close Tab") { [weak self] in self?.closeTab(i) }
        close.isEnabled = tabs.count > 1
        let others = ClosureMenuItem(title: "Close Other Tabs") { [weak self] in self?.closeOtherTabs(i) }
        others.isEnabled = tabs.count > 1
        let dup = ClosureMenuItem(title: "Duplicate Tab") { [weak self] in
            guard let self else { return }
            self.showTab(i)
            self.newTab(path: folder)
        }
        // The folder menu's own Open is redundant on a tab: it starts with the tab commands instead.
        if let open = menu.items.first(where: { $0.title == "Open" }) { menu.removeItem(open) }
        for it in [dup, others, close] { menu.insertItem(it, at: 0) }
        return MenuImages.decorate(menu)
    }

    func cycleTab(_ step: Int) {
        guard tabs.count > 1 else { return }
        showTab((activeTab + step + tabs.count) % tabs.count)
    }

    var state: PaneState {
        PaneState(tabs: tabs.map { TabState(path: ArchiveUI.savedFolder($0.path).abbreviatingHome) }, activeTab: activeTab)
    }

    /// The tabs as a workspace keeps them (SPEC 3.7): each with its view and sort. A search tab keeps its folder.
    var workspaceState: PaneState {
        PaneState(tabs: tabs.map { t in
            // A tab not shown since a workspace opened hasn't put its saved sort on its folder yet: keep that one.
            // Nor has a tab not shown since Filee started: its folder's own sort is the one it would show.
            let order = t.sortOverride.flatMap { $0.path == t.path ? $0.order : nil }
                ?? (t.attached ? t.folder.sort : AppDelegate.shared.sort(for: t.path).order)
            return TabState(path: ArchiveUI.savedFolder(t.path).abbreviatingHome, view: t.view, sort: order.key,
                            ascending: order.ascending, then: order.then?.text)
        }, activeTab: activeTab)
    }

    /// Opens a workspace's tabs in this pane, in place of its own. A folder that is gone or refused keeps its tab:
    /// the pane says why when it shows (SPEC 3.7), nothing is dropped.
    func replaceTabs(with saved: PaneState) {
        guard !saved.tabs.isEmpty else { return }
        if fileView != nil { leavePlace() }
        for t in tabs {
            t.archiveOpening?.cancel()
            t.folder.stopWatching()
            t.folder.diskSearchStop()
        }
        tabs = saved.tabs.map { t in
            let p = canonicalFolder(t.path.expandingHome)
            let model = TabModel(path: p, view: t.view ?? AppDelegate.shared.view(for: p))
            if let key = t.sort {
                let then = t.then.flatMap { FileSortOrder.Then(parsing: $0) }
                model.sortOverride = (path: p, order: FileSortOrder(key, ascending: t.ascending ?? true, then: then))
            }
            // The saved view stays: image folders don't switch to thumbnails on their own (autoThumbnails).
            if t.view != nil { model.viewPinnedPath = p }
            return model
        }
        activeTab = -1
        showTab(min(max(0, saved.activeTab), tabs.count - 1))
        window.stateChanged()
    }

    // MARK: Navigation

    private func attach(_ model: FolderModel) {
        // Roadmap item 39: the folder's own sort, else its settings.json rule, else the default for all folders.
        let sort = AppDelegate.shared.sort(for: model.isSearch ? nil : model.path).order
        model.sort = sort
        tab.attached = true
        // A workspace's tab shows its folder sorted as it was saved, until the tab sorts it again or goes elsewhere.
        if let o = tab.sortOverride, !model.isSearch {
            if o.path == model.path {
                model.sort = o.order
            } else {
                tab.sortOverride = nil
            }
        }
        model.groupBy = AppDelegate.shared.group(for: model.isSearch ? nil : model.path)
        model.showHidden = window.showHidden
        model.types = tab.types
        model.onChange = { [weak self, weak model] reloaded in
            guard let self, let model, model === self.folderModel else { return }
            self.modelChanged(reloaded: reloaded)
        }
    }

    private func loadCurrent(select: [String] = []) {
        let model = folderModel
        pendingSelection = select
        // The first listing holds the window for a moment only: a slow folder goes on in the background (item 22).
        model.load(hold: true)
        model.startWatching()
        updatePathLabel()
        tabStrip.paths = tabs.map(\.path)
        tabStrip.titles = tabs.map { $0.folder.name }
        countContents()
        updateCount()
        updateFreeSpace()
    }

    private var pendingSelection: [String] = []
    /// The last change came while a slow folder was still listing.
    private var wasArriving = false

    private func modelChanged(reloaded: Bool) {
        let m = folderModel
        var t = Profile.now
        fileView.modelChanged(reloaded: reloaded)
        t = Profile.mark("view.modelChanged", t)
        // A slow folder still listing (item 22): what to select may not have arrived yet.
        let arriving = m.loading != .no
        if !pendingSelection.isEmpty, !arriving {
            fileView.select(paths: pendingSelection, scroll: true)
            pendingSelection = []
        }
        // Rows were on screen before the listing ended, and the user has scrolled them: no jump back to the first.
        let scrolled = wasArriving && !arriving && ((fileView.root as? NSScrollView)?.contentView.bounds.minY ?? 0) > 1
        wasArriving = arriving
        if !fileView.hasSelection, reloaded, !arriving, !scrolled, !m.visible.isEmpty, m.query.isEmpty {
            fileView.selectVisible(0)
        }
        if reloaded, !arriving { autoThumbnails(m) }
        var action: (String, () -> Void)?
        var actions: [(String, () -> Void)]?
        var images: [String?] = []
        var emptyHelp = false
        messageLabel.toolTip = nil
        if let s = m.diskSearch {
            if let err = m.error {
                messageLabel.stringValue = err
                action = ("Edit Search", { [weak self] in self?.editSearch() })
            } else if m.visible.isEmpty, !m.query.isEmpty {
                messageLabel.stringValue = "No match for “\(m.query)” in these results"
                action = ("Clear Filter", { [weak self] in self?.clearFilter() })
            } else if m.visible.isEmpty, !s.finished {
                messageLabel.stringValue = "Searching \(s.scopeTitle)…"
            } else if m.visible.isEmpty, !s.query.text.isEmpty {
                // Contents (text:): only what Spotlight indexed can be found, so say where it doesn't look.
                messageLabel.stringValue = "Nothing found inside files for “\(s.spec.text.singleLine)” in \(s.scopeTitle). "
                    + "Contents come from Spotlight's index: network shares, temporary folders and files it can't read aren't in it."
                let names = SearchQuery.namesText(s.spec.text)
                action = ("Search Names Instead", { [weak self] in
                    self?.search(SearchSpec(text: names, base: s.spec.base))
                })
            } else if m.visible.isEmpty {
                messageLabel.stringValue = "Nothing found for “\(s.spec.text.singleLine)” in \(s.scopeTitle)"
                if s.engine == .spotlight, !s.scopes.isEmpty, !s.query.needsSpotlight {
                    // Spotlight leaves out some folders (Privacy in System Settings, other disks): walk them instead.
                    action = ("Search Without Spotlight", { [weak self] in
                        guard let self else { return }
                        self.search(SearchSpec(text: s.spec.text, base: s.spec.base, walk: true))
                    })
                } else {
                    action = ("Edit Search", { [weak self] in self?.editSearch() })
                }
            }
            messageLabel.isHidden = !(m.visible.isEmpty || m.error != nil)
        } else if arriving {
            // Not "Empty folder": the grey rows and the count say it's loading.
            messageLabel.isHidden = true
        } else if let err = m.error {
            messageLabel.stringValue = err
            messageLabel.isHidden = false
            if m.refusal == .privacy {
                // macOS privacy refused the folder (SPEC 3.6): a calm note, Grant Access… for this folder alone, and the
                // Files & Folders settings. Never Full Disk Access.
                messageLabel.attributedStringValue = Self.refusedText(name: (FolderAccess.grantTarget(for: m.path) as NSString).lastPathComponent)
                actions = [("Grant Access…", { [weak self] in self?.grantAccess() }),
                           ("Open Privacy Settings", { FolderGrants.openPrivacySettings() })]
                images = ["lock.open", nil]
            } else if m.refusal == .missing {
                // Gone, or on a disk that isn't connected (a workspace's tab, SPEC 3.7): the tab stays, with why and a way on.
                let why = MissingFolder.explain(ArchiveCache.shared.displayPath(m.path)) { p in
                    var isDir: ObjCBool = false
                    return FileManager.default.fileExists(atPath: p, isDirectory: &isDir) && isDir.boolValue
                }
                messageLabel.attributedStringValue = Self.missingText(why)
                messageLabel.toolTip = ArchiveCache.shared.displayPath(m.path)
                var list: [(String, () -> Void)] = [("Try Again", { [weak self] in self?.reload() })]
                if why.disk != nil, tabs.count > 1 {
                    list.append(("Close Tab", { [weak self] in self?.closeTab() }))
                } else {
                    let name = why.nearest == NSHomeDirectory() ? "Home" : (why.nearest == "/" ? "Macintosh HD" : (why.nearest as NSString).lastPathComponent.singleLine)
                    list.append(("Open “\(name)”", { [weak self] in self?.navigate(to: why.nearest) }))
                }
                actions = list
                images = [nil, nil]
            }
        } else if m.visible.isEmpty {
            if !m.query.isEmpty {
                messageLabel.stringValue = "No match for “\(m.query)”"
                action = ("Clear Filter", { [weak self] in self?.clearFilter() })
            } else if !m.compareHide.isEmpty {
                // Compare Panes' Differences Only hid every item: matching details, or folders of the same name.
                messageLabel.stringValue = "No differences here. Folder contents aren't compared."
                action = ("Show All", { [weak self] in self?.window.setCompareDifferencesOnly(false) })
            } else if m.types != .all, !m.items.isEmpty {
                messageLabel.stringValue = "No \(m.types.title) files here"
                action = ("Show All Files", { [weak self] in self?.setTypeFilter(.all) })
            } else {
                // An icon, "Drop files here, or", New Folder and Paste (items 32, SPEC 3.1).
                messageLabel.attributedStringValue = Self.emptyHelpText
                let help = emptyFolderActions()
                actions = help.0
                images = help.1
                emptyHelp = true
            }
            messageLabel.isHidden = false
        } else {
            messageLabel.isHidden = true
        }
        emptyHelpShown = emptyHelp
        messageIcon.image = emptyHelp ? Icons.symbol("tray.and.arrow.down", size: 32) : nil
        messageIcon.isHidden = !emptyHelp
        setMessageActions(actions ?? action.map { [$0] } ?? [], images: images)
        // An empty folder, an unreadable one or a filter with no match changes no selection, so AppKit sends no
        // notice: the status bar kept the last folder's selection ("34 selected").
        if !fileView.hasSelection { window.selectionChanged(in: self) }
        updateFilterBar()
        countContents()
        updateCount()
        if reloaded {
            updateFreeSpace()
            // Not at each update of a slow folder: the drive has enough to do. The end of its listing asks once.
            if !arriving { updateGit(again: true) }
        }
        window.paneContentChanged(self)
        Profile.mark("pane rest", t)
    }

    private var autoChecked = Set<String>()

    /// Image folders open as thumbnails on the first visit when no view was saved (SPEC 3.1), except where thumbnails are off.
    private func autoThumbnails(_ m: FolderModel) {
        guard !m.isSearch, !NetworkFolders.previewsOff(in: m.path), tab.viewPinnedPath != m.path, autoChecked.insert(m.path).inserted, tab.view == .list, AppDelegate.shared.folderView(for: m.path)?.view == nil,
              m.visible.count >= 4 else { return }
        let images: Set<String> = ["jpg", "jpeg", "png", "heic", "gif", "webp", "tif", "tiff", "bmp", "svg", "avif"]
        let count = m.visible.filter { images.contains($0.ext) }.count
        if count * 2 > m.visible.count { setView(.thumbnails, focus: container.window?.firstResponder === fileView.focusTarget) }
    }

    /// Goes to a folder in this tab. `select`: paths to select once listed (the folder we came from, on ⌘↑).
    func navigate(to rawPath: String, select: [String] = [], record: Bool = true) {
        // Back and Forward to a search: it runs again.
        if let spec = SearchSpec(historyKey: rawPath) {
            search(spec, record: record)
            return
        }
        cancelArchiveOpening()
        let cache = ArchiveCache.shared
        var p = canonicalFolder(rawPath.expandingHome)
        if let message = ArchiveUI.linkMessage(p) { window.showMessage(message, error: true); return }
        if let (zip, inside) = Self.archive(in: p) {
            openArchive(zip, inside: inside, record: record)
            return
        }
        // A path into a zip that was moved or deleted since it was opened: its copy is still there.
        if !FileManager.default.fileExists(atPath: p) { p = canonicalFolder(cache.realPath(forDisplay: p)) }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue else {
            window.showMessage("Not a folder: \(cache.displayPath(rawPath))", error: true)
            return
        }
        if p == path, select.isEmpty, !folderModel.isSearch {
            reload()
            return
        }
        leavePlace()
        let model = tab.go(to: p, record: record)
        // The Size Browser stays on from folder to folder, as Path Finder's does: ⌘3, ⌘4 or ⌘5 leaves it.
        tab.view = tab.view == .sizes ? .sizes : AppDelegate.shared.view(for: p)
        attach(model)
        setView(tab.view, focus: false)
        loadCurrent(select: select)
        AppDelegate.shared.addRecent(p)
        AppDelegate.shared.scheduleMemoryRelief()
        window.stateChanged()
    }

    /// A path that goes through a zip file, as the path row writes it: the zip, and the folder inside it.
    private static func archive(in path: String) -> (zip: String, inside: String)? {
        var candidate = path
        var inside: [String] = []
        while candidate != "/", !candidate.isEmpty {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDir) {
                guard !isDir.boolValue, (candidate as NSString).pathExtension.lowercased() == "zip" else { return nil }
                return (candidate, inside.reversed().joined(separator: "/"))
            }
            inside.append((candidate as NSString).lastPathComponent)
            candidate = (candidate as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// Before the tab shows something else: the selection is kept for Back and Forward, the filter goes.
    private func leavePlace() {
        if fileView != nil {
            let sel = fileView.selectedItems.map(\.path)
            tab.placeSelection[folderModel.historyKey] = sel.isEmpty ? nil : sel
            if tab.placeSelection.count > 200 { tab.placeSelection.removeAll() }
        }
        folderModel.query = ""
        if filterArmed {
            filterArmed = false
            updateFilterBar()
        }
    }

    // MARK: Disk search (SPEC 7.3)

    /// Shows the results of a disk search in this tab, as a folder of their own: every file command works on them.
    func search(_ spec: SearchSpec, record: Bool = true) {
        cancelArchiveOpening()
        guard !ArchiveCache.shared.isInside(spec.base) else { window.showMessage(ArchiveRules.refusal(spec.base), error: true); return }
        let text = spec.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            editSearch()
            return
        }
        let clean = SearchSpec(text: text, base: spec.base, walk: spec.walk)
        if folderModel.search == clean {
            reload()
            return
        }
        leavePlace()
        let model = tab.go(toSearch: clean, record: record)
        // Columns and the Size Browser show 1 folder: results show as a list (or thumbnails).
        if tab.view != .thumbnails { tab.view = .list }
        attach(model)
        setView(tab.view, focus: false)
        loadCurrent(select: tab.placeSelection[model.historyKey] ?? [])
        if let problems = model.diskSearch?.query.problems, !problems.isEmpty {
            window.showMessage("Not understood: " + problems.joined(separator: ", "), error: true)
        } else if let ds = model.diskSearch, !ds.query.text.isEmpty,
                  let spot = SearchQuery.contentsBlindSpot(scopes: ds.scopes, isLocal: DiskSearch.isLocal) {
            window.showMessage("Spotlight doesn't index \(spot.abbreviatingHome): words inside its files can't be found",
                               detail: "Temporary folders and network shares aren't in Spotlight's index. Search names instead.")
        }
        window.stateChanged()
    }

    /// The path field as a search box: ⌥⌘S, the command bar's Search, a folder's Search in This Folder….
    /// `prefill` replaces the text (with the caret after it); else the current search, all selected.
    func editSearch(prefill: String? = nil) {
        window.activate(pane: index)
        // Already editing (Search clicked twice, Search in This Folder… over an open box): that edit ends first,
        // else the field kept no editor and the new text went nowhere.
        if pathField.currentEditor() != nil { container.window?.makeFirstResponder(nil) }
        editingSearch = true
        pathField.isEditable = true
        pathField.isSelectable = true
        pathField.isHidden = false
        crumbs.isHidden = true
        syncPathRow()
        pathField.font = Theme.listFont()
        pathField.textColor = Theme.fg
        var text = prefill ?? folderModel.search?.text ?? ""
        // Names / Contents: a search typed as text: words opens on Contents, with the words shown plain.
        let contents = SearchQuery.field(of: text) == .contents
        if contents { text = SearchQuery.namesText(text) }
        searchSwitch.selectedSegment = contents ? 1 : 0
        searchPlaceholder()
        layout()
        pathField.stringValue = text
        container.window?.makeFirstResponder(pathField)
        let length = (pathField.stringValue as NSString).length
        pathField.currentEditor()?.selectedRange = prefill == nil ? NSRange(location: 0, length: length) : NSRange(location: length, length: 0)
    }

    private(set) var editingSearch = false

    /// The search box's Names / Contents switch (roadmap item 5). Contents
    /// sends plain words as text: (inside the files, Spotlight's index). It never takes the keys: the box stays edited.
    /// Made with the first search.
    private(set) lazy var searchSwitch: NSSegmentedControl = {
        let c = QuietSegments(labels: ["Names", "Contents"], trackingMode: .selectOne, target: nil, action: nil)
        c.selectedSegment = 0
        c.selectedSegmentBezelColor = Theme.accentOn
        c.controlSize = .small
        c.segmentStyle = .rounded
        c.setToolTip("Match the words against file names", forSegment: 0)
        c.setToolTip("Look for the words inside files (Spotlight's index): the same as typing text:word", forSegment: 1)
        c.setAccessibilityLabel("Search in names or contents")
        c.isHidden = true
        c.target = self
        c.action = #selector(searchSwitchChanged)
        container.addSubview(c, positioned: .above, relativeTo: countLabel)
        searchSwitchMade = true
        return c
    }()
    private var searchSwitchMade = false

    var searchingContents: Bool { searchSwitchMade && searchSwitch.selectedSegment == 1 }

    private func searchPlaceholder() {
        // On the cell: the control's own setter may end an edit in progress (the switch is clicked while typing).
        (pathField.cell as? NSTextFieldCell)?.placeholderString = searchingContents
            ? "Words inside files (Spotlight's index), plus filters: ext:pdf, in:~/Folder, modified:<7d"
            : "Search the Mac: name, ext:pdf, in:~/Folder, size:>10mb, modified:<7d, text:word"
    }

    @objc private func searchSwitchChanged() {
        // A click on the switch keeps the box open, whatever in here makes the field editor resign (QA, 21st December
        // 2026: the box closed on the click, and Return then searched names).
        switchClickedAt = Date()
        keepSearchOpen = true
        defer { keepSearchOpen = false }
        searchPlaceholder()
        pathField.needsDisplay = true
        if searchingContents {
            window.showMessage("Contents: words inside files, from Spotlight's index",
                               detail: "Same as typing text:word. Folders Spotlight doesn't index (network shares, temporary folders) find nothing.")
        }
        refocusSearch()
    }

    private var keepSearchOpen = false
    private var switchClickedAt = Date.distantPast

    /// The box edited again, the caret after the text, if the switch's click took the keys.
    private func refocusSearch() {
        guard editingSearch, pathField.isEditable, pathField.currentEditor() == nil else { return }
        container.window?.makeFirstResponder(pathField)
        let length = (pathField.stringValue as NSString).length
        pathField.currentEditor()?.selectedRange = NSRange(location: length, length: 0)
    }

    /// A click on a folder in the path: go there and select the folder we came from, as ⌘↑ does.
    private func goFromCrumb(_ folder: String) {
        window.activate(pane: index)
        let base = folder == "/" ? "" : folder
        // Compared as shown, selected as listed: inside a zip the 2 differ.
        let shown = ArchiveCache.shared.displayPath(path), above = ArchiveCache.shared.displayPath(base)
        let child = shown.hasPrefix(above + "/") ? shown.dropFirst(above.count + 1).split(separator: "/").first.map { base + "/" + $0 } : nil
        navigate(to: folder, select: child.map { [$0] } ?? [])
        focusContent()
    }

    func goUp() {
        let current = path
        // From results, Up goes back to the folder the search started from.
        if folderModel.isSearch { return navigate(to: current) }
        guard current != "/" else { return }
        if let parent = ArchiveCache.shared.parentOfTop(current), let mount = ArchiveCache.shared.mount(for: current) {
            navigate(to: parent, select: [mount.zip])
            return
        }
        navigate(to: (current as NSString).deletingLastPathComponent, select: [current])
    }

    func goBack() {
        guard let p = tab.back.popLast() else {
            NSSound.beep()
            return
        }
        tab.forward.append(folderModel.historyKey)
        let from = ArchiveCache.shared.mount(for: path).flatMap { ArchiveCache.shared.parentOfTop(path) == p ? $0.zip : nil } ?? path
        let saved = tab.placeSelection[p] ?? []
        navigate(to: p, select: saved.isEmpty ? [from].filter { ($0 as NSString).deletingLastPathComponent == p } : saved, record: false)
    }

    /// Several steps at once, from the history menu: `steps` folders back (or forward). The folders skipped
    /// go on the other stack, as they would 1 step at a time.
    func goHistory(back: Bool, steps: Int) {
        var current = folderModel.historyKey
        for _ in 0..<steps {
            if back {
                guard let p = tab.back.popLast() else { break }
                tab.forward.append(current)
                current = p
            } else {
                guard let p = tab.forward.popLast() else { break }
                tab.back.append(current)
                current = p
            }
        }
        guard current != folderModel.historyKey else { return }
        navigate(to: current, select: tab.placeSelection[current] ?? [], record: false)
    }

    func goForward() {
        guard let p = tab.forward.popLast() else {
            NSSound.beep()
            return
        }
        tab.back.append(folderModel.historyKey)
        navigate(to: p, select: tab.placeSelection[p] ?? [], record: false)
    }

    func reload() {
        folderModel.refresh()
    }

    /// Enter, ⌘O, double-click.
    func open(_ item: FileItem) {
        if let message = ArchiveUI.linkMessage(item.path) { window.showMessage(message, error: true); return }
        if item.isFolder { navigate(to: item.path); return }
        let url = item.url
        if !ArchiveCache.shared.isInside(item.path),
           let v = try? url.resourceValues(forKeys: [.isAliasFileKey]), v.isAliasFile == true,
           let target = try? URL(resolvingAliasFileAt: url), (try? target.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            navigate(to: target.path)
            return
        }
        if item.ext == "zip", Theme.settings.openZipsInFilee { openArchive(item.path); return }
        guard let files = ArchiveUI.externalURLs([item.path], window: window),
              ProcessInfo.processInfo.environment["FILEE_QA"] == nil else { return }
        for file in files { NSWorkspace.shared.open(file) }
    }

    func openSelection() {
        let items = selectedItems
        if items.count == 1 { open(items[0]); return }
        let files = items.filter { !$0.isFolder }
        let asFolder = { (it: FileItem) in it.ext == "zip" && Theme.settings.openZipsInFilee }
        for item in files where !asFolder(item) { open(item) }
        openArchivesInTabs(files.filter(asFolder).map(\.path))
    }

    /// Several zips: each in a tab of its own.
    func openArchivesInTabs(_ zips: [String]) {
        for zip in zips {
            newTab(path: path)
            openArchive(zip)
        }
    }

    func cancelArchiveOpening() {
        guard let request = tab.archiveOpening else { return }
        request.cancel()
        tab.archiveOpening = nil
        window.toast.dismiss(for: request)
    }

    /// Whether `request` still has its tab. When it doesn't, its message goes too.
    private func isWaiting(_ owner: TabModel?, for request: ArchiveCancellation) -> Bool {
        if let owner, owner.archiveOpening === request, !request.isCancelled, tabs.contains(where: { $0 === owner }) { return true }
        window.toast.dismiss(for: request)
        return false
    }

    /// Requests belong to tab objects: a closed or redirected tab never accepts late work.
    func openArchive(_ zip: String, inside: String = "", record: Bool = true) {
        cancelArchiveOpening()
        if let message = ArchiveUI.linkMessage(zip) { window.showMessage(message, error: true); return }
        let owner = tab
        let request = ArchiveCancellation()
        owner.archiveOpening = request
        let name = (zip as NSString).lastPathComponent
        window.toast.show("Opening \(name)…", action: "Cancel", while: request) { [weak self, weak owner] in
            request.cancel()
            owner?.archiveOpening = nil
            self?.window.showMessage("Opening cancelled")
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak owner] in
            do {
                let entries = try ZipCheck.entries(zip)
                try ZipCheck.checkPaths(entries)
                if entries.contains(where: \.isEncrypted) { throw ZipProblem.encrypted }
                let declared = ZipCheck.declaredSize(entries)
                DispatchQueue.main.async {
                    guard let self, self.isWaiting(owner, for: request), let owner else { return }
                    if declared > 1 << 30 {
                        let alert = NSAlert()
                        alert.messageText = "Opening “\(name)” needs \(Format.size(Int64(clamping: declared))) until you quit Filee"
                        alert.addButton(withTitle: "Open")
                        alert.addButton(withTitle: "Extract All")
                        alert.addButton(withTitle: "Cancel")
                        let answer = alert.runModal()
                        guard answer == .alertFirstButtonReturn else {
                            request.cancel()
                            owner.archiveOpening = nil
                            if answer == .alertSecondButtonReturn {
                                OperationCenter.shared.extract([ArchiveCache.shared.sourceZip(zip) ?? zip]) { [weak self] out in self?.window.selectInPanes(out) }
                            } else { self.window.showMessage("Opening cancelled") }
                            return
                        }
                    }
                    self.unpackArchive(zip, inside: inside, owner: owner, request: request, record: record)
                }
            } catch {
                DispatchQueue.main.async { self?.archiveFailed(error, zip: zip, owner: owner, request: request) }
            }
        }
    }

    private func unpackArchive(_ zip: String, inside: String, owner: TabModel, request: ArchiveCancellation, record: Bool) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak owner] in
            do {
                let mount = try ArchiveCache.shared.open(zip, cancel: request)
                DispatchQueue.main.async {
                    guard let self, self.isWaiting(owner, for: request), let owner else { return }
                    owner.archiveOpening = nil
                    var destination = inside.isEmpty ? mount.root : (mount.root as NSString).appendingPathComponent(inside)
                    var select: [String] = []
                    var isDir: ObjCBool = false
                    // A typed path to a file inside the zip: its folder, with the file selected.
                    if FileManager.default.fileExists(atPath: destination, isDirectory: &isDir), !isDir.boolValue,
                       (destination as NSString).pathExtension.lowercased() != "zip" {
                        select = [destination]
                        destination = (destination as NSString).deletingLastPathComponent
                    }
                    if self.tab === owner {
                        self.window.showMessage("Opened \((zip as NSString).lastPathComponent) · Read-only")
                        self.navigate(to: destination, select: select, record: record)
                    } else {
                        // The tab in front may show another "Opening…" with its Cancel: only this one's goes.
                        self.window.toast.dismiss(for: request)
                        let safe = ArchiveUI.linkMessage(destination) == nil
                            && FileManager.default.fileExists(atPath: destination, isDirectory: &isDir) && isDir.boolValue
                        _ = owner.go(to: safe ? destination : mount.root, record: record)
                        self.tabStrip.paths = self.tabs.map(\.path)
                        self.tabStrip.titles = self.tabs.map { $0.folder.name }
                        self.window.stateChanged()
                    }
                }
            } catch {
                DispatchQueue.main.async { self?.archiveFailed(error, zip: zip, owner: owner, request: request) }
            }
        }
    }

    private func archiveFailed(_ error: Error, zip: String, owner: TabModel?, request: ArchiveCancellation) {
        guard isWaiting(owner, for: request) else { return }
        owner?.archiveOpening = nil
        if let problem = error as? ZipProblem, problem == .encrypted {
            // Archive Utility extracts next to the zip: inside an archive that's the temporary copy, gone at quit.
            guard !ArchiveCache.shared.isInside(zip) else {
                return window.showMessage("🔒 \((zip as NSString).lastPathComponent) has a password. Extract All first to open it.", error: true)
            }
            if let files = ArchiveUI.externalURLs([zip], window: window) { OperationCenter.openInArchiveUtility(files.map(\.path)) }
            window.showMessage("🔒 \((zip as NSString).lastPathComponent) has a password: opened in Archive Utility")
        } else { window.showMessage(error.localizedDescription, error: true) }
    }

    func extractArchive() {
        guard let zip = ArchiveCache.shared.sourceZip(path) else { return }
        OperationCenter.shared.extract([zip]) { [weak self] out in self?.window.selectInPanes(out) }
    }

    // MARK: Views

    /// How far the scroll bars move in from the right edge (`FileView.leaveScrollBarRoom`), whichever view shows.
    var scrollBarRoom: CGFloat = 0 {
        didSet { if scrollBarRoom != oldValue { fileView?.leaveScrollBarRoom(scrollBarRoom) } }
    }

    func setView(_ mode: ViewMode, focus: Bool = true) {
        let had = fileView != nil && tab.view == mode && views[mode] === fileView
        tab.view = mode
        if !had {
            let selection = fileView?.selectedItems.map(\.path) ?? []
            fileView?.root.removeFromSuperview()
            // Only the view on screen is kept: a hidden view's layers cost memory for nothing.
            views = views.filter { $0.key == mode }
            let v: FileView
            if let existing = views[mode] {
                v = existing
            } else {
                switch mode {
                case .list: v = ListView(delegate: self)
                case .columns: v = ColumnsView(delegate: self)
                case .thumbnails: v = ThumbnailsView(delegate: self)
                case .sizes: v = SizeView(delegate: self)
                }
                views[mode] = v
            }
            fileView = v
            v.leaveScrollBarRoom(scrollBarRoom)
            contentHost.addSubview(v.root)
            v.root.frame = contentHost.bounds
            v.root.autoresizingMask = [.width, .height]
            // As `activeChanged`: grey while another window has the keys.
            v.activeChanged(isActivePane && window.isKey)
            if folderModel.loaded || folderModel.loading != .no {
                v.modelChanged(reloaded: true)
                v.select(paths: selection, scroll: true)
            }
        }
        if focus { focusContent() }
        window.compare?.invalidate(rows: true)
        layout()
    }

    /// Sort from the command bar, the menus, a list header or the palette, in every view.
    func setSort(_ order: FileSortOrder) {
        let m = folderModel
        m.sort = order
        tab.sortOverride = nil
        if !m.isSearch { AppDelegate.shared.rememberSort(for: m.path, order) }
        m.resort()
        if !m.isSearch { sortOthers(showing: m.path) }
    }

    /// The other panes showing this folder, in every window, follow its sort too: a folder has 1.
    private func sortOthers(showing path: String) {
        for w in AppDelegate.shared.windows {
            for p in w.panes where p !== self && !p.folderModel.isSearch && p.folderModel.path == path { p.applySavedSort() }
            w.refreshCommandBar()
        }
    }

    /// Where this folder's sort comes from: its own, a `folderSorts` rule or the default (Sort By's grey line).
    var sortSource: FolderSortSource {
        folderModel.isSearch ? .default : AppDelegate.shared.sort(for: folderModel.path).source
    }

    /// The sort this folder should show now, after settings.json changed or the folder forgot its own.
    /// A search keeps the sort given to it: it isn't kept anywhere, so a settings change must not replace it.
    /// So does a workspace's tab, until it is sorted again or goes elsewhere (SPEC 3.7).
    func applySavedSort() {
        let m = folderModel
        guard !m.isSearch, tab.sortOverride?.path != m.path else { return }
        let sort = AppDelegate.shared.sort(for: m.path).order
        guard sort != m.sort else { return }
        m.sort = sort
        m.resort()
    }

    /// Sort By > Reset to Default Sort: forget this folder's own sort.
    func resetSort() {
        guard !folderModel.isSearch else { return }
        let path = folderModel.path
        AppDelegate.shared.forgetSort(for: path)
        // Every pane showing this folder, in every window, follows its rule or the default again.
        tab.sortOverride = nil
        applySavedSort()
        sortOthers(showing: path)
    }

    /// View > Group By (roadmap item 15): this folder's groups, remembered like its sort. A search's aren't kept.
    func setGroup(_ group: GroupBy) {
        let m = folderModel
        if !m.isSearch { AppDelegate.shared.rememberGroup(for: m.path, group) }
        m.groupBy = group
        window.refreshCommandBar()
    }

    func changeView(_ mode: ViewMode) {
        if folderModel.isSearch {
            guard mode == .list || mode == .thumbnails else {
                window.showMessage("Search results show as a list or as thumbnails")
                return
            }
            setView(mode)
            return
        }
        setView(mode)
        AppDelegate.shared.rememberView(for: path, mode)
        if mode == .thumbnails, NetworkFolders.previewsOff(in: path) {
            window.showMessage("Thumbnails are off on network drives", setting: "networkPreviews")
        }
        window.stateChanged()
    }

    func focusContent() {
        container.window?.makeFirstResponder(fileView.focusTarget)
    }

    func styleChanged() {
        // The views reload their rows: the selection comes back after (zoom, settings.json).
        let selected = fileView.selectedItems.map(\.path)
        for v in views.values { v.styleChanged() }
        fileView.modelChanged(reloaded: false)
        window.compare?.invalidate(rows: true)
        if !fileView.hasSelection && !selected.isEmpty { fileView.select(paths: selected, scroll: false) }
        updatePathLabel()
        crumbs.styleChanged()
        gitBranch.needsDisplay = true
        driveBar.styleChanged()
        drivesChanged()
        // The tab names, the path and the type filter follow the file list's size.
        tabStrip.active = tabStrip.active
        typeBar.styleChanged()
        updateCount()
        updateFreeSpace()
        // hideSingleTabBar: a setting change alone (no tab-count change) doesn't run tabStrip's own
        // `titles` didSet, so re-evaluate it here and re-layout the row it shares with typeBar.
        tabStrip.isHidden = Theme.settings.hideSingleTabBar && tabStrip.titles.count <= 1
        // activePaneEdge, on or off.
        activeChanged()
        window.refreshSpine()
        // A cut: the empty folder's message and buttons again.
        if folderModel.visible.isEmpty, folderModel.error == nil, !folderModel.isSearch { modelChanged(reloaded: false) }
        layout()
    }

    /// The list's text size alone: nothing is loaded, sorted or looked up again (a slider asks for it at every step).
    func sizeChanged() {
        crumbs.styleChanged()
        if pathField.isEditable {
            pathField.font = Theme.listFont()
        } else if let spec = folderModel.search {
            pathField.attributedStringValue = searchTitle(spec)
        }
        gitBranch.needsDisplay = true
        // The tab names, the path and the type filter follow the file list's size.
        tabStrip.active = tabStrip.active
        typeBar.styleChanged()
        updateCount()
        fileView.sizeChanged(layout)
    }

    /// Whether a column of the list or the Size Browser ends within 3 pt of this point of the window, in its headings.
    func hasColumnEdge(at point: NSPoint) -> Bool {
        guard let table = fileView?.scroll.documentView as? NSTableView, let header = table.headerView else { return false }
        let at = header.convert(point, from: nil)
        guard header.visibleRect.contains(at) else { return false }
        return table.tableColumns.indices.contains {
            !table.tableColumns[$0].isHidden && abs(header.headerRect(ofColumn: $0).maxX - at.x) <= 3
        }
    }
    var selectedItems: [FileItem] { fileView.selectedItems }
    var hasSelection: Bool { fileView.hasSelection }
    var targetFolder: String { fileView.targetFolder }

    /// Select by Pattern: these paths, alone or added to what is selected. The first one scrolls into view.
    func selectByPattern(_ paths: [String], adding: Bool) {
        window.activate(pane: index)
        var all = paths
        if adding, hasSelection {
            let have = Set(paths)
            all = selectedItems.map(\.path).filter { !have.contains($0) } + paths
        }
        fileView.select(paths: all, scroll: true)
        focusContent()
        window.showMessage("Selected \(Format.items(all.count))")
    }

    /// Edit > Invert Selection: every name the list shows that isn't selected, and none that is. In Columns, those of the column
    /// with the keyboard.
    func invertSelection() {
        let selected = Set(selectedItems.map(\.path))
        let shown = (fileView as? ColumnsView)?.focusedItems ?? folderModel.visible
        fileView.select(paths: shown.map(\.path).filter { !selected.contains($0) }, scroll: false)
        focusContent()
    }

    // MARK: Filter (decision 17)

    func fileView(typed text: String) -> Bool {
        if text == " " && folderModel.query.isEmpty { return false }
        // Vim keys (settings.json "vimKeys"): h j k l move while no filter is typed.
        if Theme.settings.vimKeys, folderModel.query.isEmpty, let code = ["h": 123, "j": 125, "k": 126, "l": 124][text],
           let ev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: 0,
                                     windowNumber: container.window?.windowNumber ?? 0, context: nil,
                                     characters: String(Character(UnicodeScalar([123: NSLeftArrowFunctionKey, 124: NSRightArrowFunctionKey, 125: NSDownArrowFunctionKey, 126: NSUpArrowFunctionKey][code]!)!)),
                                     charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code)) {
            fileView.focusTarget.keyDown(with: ev)
            return true
        }
        folderModel.query += text
        return true
    }

    func fileViewEscape() -> Bool {
        if filterArmed, folderModel.query.isEmpty {
            filterArmed = false
            updateFilterBar()
            return true
        }
        guard !folderModel.query.isEmpty else { return false }
        clearFilter()
        return true
    }

    func fileViewBackspace() -> Bool {
        guard !folderModel.query.isEmpty else { return false }
        folderModel.query.removeLast()
        return true
    }

    func clearFilter() {
        let selection = selectedItems.map(\.path)
        filterArmed = false
        if folderModel.query.isEmpty { updateFilterBar() }
        folderModel.query = ""
        fileView.select(paths: selection, scroll: true)
    }

    private func updateFilterBar() {
        let q = folderModel.query
        let hidden = q.isEmpty && !filterArmed
        let waiting = q.isEmpty && filterArmed
        // Spaces would be invisible: show them as a middle dot.
        filterLabel.stringValue = waiting ? "Type to filter this folder" : q.replacingOccurrences(of: " ", with: "·")
        filterLabel.textColor = waiting ? Theme.fg2 : Theme.fg
        filterHint.stringValue = hidden ? "" : waiting ? "Esc closes" : "\(folderModel.visible.count.formatted()) of \(folderModel.unfilteredCount.formatted())   ·   Esc clears   ·   ⌫ deletes"
        window.refreshCommandBar()
        if filterBar.isHidden != hidden {
            filterBar.isHidden = hidden
            layout()
        } else {
            layoutFilterBar()
        }
        hidden ? stopCaret() : startCaret()
    }

    private func layoutFilterBar() {
        guard !filterBar.isHidden else { return }
        let w = filterBar.bounds.width, h = filterBar.bounds.height
        let edge = Theme.Space.m, gap = Theme.Space.s, textX = edge + 18 + gap
        filterStripe.frame = NSRect(x: 0, y: 0, width: 3, height: h)
        filterIcon.frame = NSRect(x: edge, y: (h - 18) / 2, width: 18, height: 18)
        filterClear.frame = NSRect(x: w - edge - 16, y: (h - 16) / 2, width: 16, height: 16)
        let hintW = min(w * 0.45, textWidth(filterHint.stringValue, font: filterHint.font!) + 8)
        filterHint.frame = NSRect(x: filterClear.frame.minX - gap - hintW, y: (h - 16) / 2, width: hintW, height: 16)
        let maxQ = max(20, filterHint.frame.minX - textX - Theme.Space.l)
        let qW = min(maxQ, textWidth(filterLabel.stringValue, font: filterLabel.font!) + 6)
        filterLabel.frame = NSRect(x: textX, y: (h - 20) / 2, width: qW, height: 20)
        filterCaret.frame = NSRect(x: textX + qW, y: (h - 18) / 2, width: 2, height: 18)
    }

    private func startCaret() {
        filterCaret.isHidden = false
        guard caretTimer == nil else { return }
        let t = Timer(timeInterval: 0.55, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.filterCaret.isHidden.toggle()
        }
        RunLoop.main.add(t, forMode: .common)
        caretTimer = t
    }

    private func stopCaret() {
        caretTimer?.invalidate()
        caretTimer = nil
    }

    // MARK: Path field (decision 13)

    func editPath() {
        window.activate(pane: index)
        pathField.isEditable = true
        pathField.isSelectable = true
        pathField.isHidden = false
        crumbs.isHidden = true
        syncPathRow()
        layout()
        pathField.font = Theme.listFont()
        pathField.textColor = Theme.fg
        pathField.stringValue = ArchiveCache.shared.displayPath(path).abbreviatingHome + (path == "/" ? "" : "/")
        container.window?.makeFirstResponder(pathField)
        suggestions.begin(field: pathField, current: path)
        pathField.currentEditor()?.selectedRange = NSRange(location: 0, length: (pathField.stringValue as NSString).length)
    }

    /// A path is being typed (not a search).
    private var editingPath: Bool { pathField.isEditable && !editingSearch }

    /// Each letter typed or pasted: the folders that match (SPEC 4.4).
    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSTextField) === pathField, editingPath else { return }
        suggestions.update(pathField.stringValue)
    }

    /// A click on a suggested folder, or ↩ on the chosen one.
    private func goToSuggestion(_ folder: String) {
        endPathEdit()
        navigate(to: folder)
    }

    private func endPathEdit() {
        if editingPath { suggestions.end() }
        editingSearch = false
        if searchSwitchMade { searchSwitch.isHidden = true }
        defer { layout() }
        pathField.placeholderString = nil
        pathField.isEditable = false
        pathField.isSelectable = false
        pathField.isHidden = true
        crumbs.isHidden = false
        updatePathLabel()
        focusContent()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === pathField else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if editingSearch {
                let typed = pathField.stringValue
                let text = searchingContents ? SearchQuery.contentsText(typed) : typed
                endPathEdit()
                search(SearchSpec(text: text, base: path))
                return true
            }
            if let folder = suggestions.chosen {
                goToSuggestion(folder.path)
                return true
            }
            let text = Self.pastedPath(pathField.stringValue)
            endPathEdit()
            let full = ArchiveCache.shared.realPath(forDisplay: text.expandingHome)
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: full, isDirectory: &isDir)
            if exists, !isDir.boolValue, (full as NSString).pathExtension.lowercased() != "zip" {
                // A file path: go to its folder and select it.
                navigate(to: (full as NSString).deletingLastPathComponent, select: [full])
            } else if !exists, !text.isEmpty, !text.hasPrefix("/"), !text.hasPrefix("~") {
                // Not a path: words to search for, from this folder ("invoice ext:pdf").
                search(SearchSpec(text: text, base: path))
            } else {
                // As typed: a zip that changed since it was opened shows its new content.
                navigate(to: text.expandingHome)
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            // Esc closes the suggestions first, then ends the edit.
            if editingPath, suggestions.isShown { suggestions.close() } else { endPathEdit() }
            return true
        case #selector(NSResponder.moveDown(_:)) where editingPath:
            if suggestions.isShown { suggestions.move(1) } else { suggestions.update(pathField.stringValue) }
            return true
        case #selector(NSResponder.moveUp(_:)) where editingPath && suggestions.isShown:
            suggestions.move(-1)
            return true
        case #selector(NSResponder.insertTab(_:)):
            guard editingPath else { return true }
            if let folder = suggestions.chosen {
                // The chosen folder goes into the field, ready for the next one.
                let text = ArchiveCache.shared.displayPath(folder.path).abbreviatingHome + (folder.path == "/" ? "" : "/")
                textView.string = text
                textView.selectedRange = NSRange(location: (text as NSString).length, length: 0)
            } else {
                completePath(textView)
            }
            suggestions.update(textView.string)
            return true
        default:
            return false
        }
    }

    /// A path pasted from elsewhere: quotes, a file:// URL, shell escapes or a trailing newline still go there.
    static func pastedPath(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count >= 2, let q = t.first, q == t.last, q == "\"" || q == "'" { t = String(t.dropFirst().dropLast()) }
        if t.hasPrefix("file://"), let url = URL(string: t) { return url.path }
        return t.replacingOccurrences(of: "\\ ", with: " ")
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard (obj.object as? NSTextField) === pathField, pathField.isEditable else { return }
        if editingSearch, keepSearchOpen || Date().timeIntervalSince(switchClickedAt) < 0.5 {
            if ProcessInfo.processInfo.environment["FILEE_QA"] != nil {
                NSLog("QA search box: end of edit after the switch, first responder %@", String(describing: container.window?.firstResponder))
            }
            DispatchQueue.main.async { [weak self] in self?.refocusSearch() }
            return
        }
        endPathEdit()
    }

    /// Tab completion: the longest common start of the folders that match what is typed.
    private func completePath(_ editor: NSTextView) {
        let text = editor.string
        let full = text.expandingHome
        let folder = full.hasSuffix("/") ? full : (full as NSString).deletingLastPathComponent
        let prefix = full.hasSuffix("/") ? "" : (full as NSString).lastPathComponent
        guard let items = ArchiveUI.typedFolder(folder).flatMap({ try? DirectoryLister.list($0) }) else {
            NSSound.beep()
            return
        }
        let matches = items.filter { $0.isFolder && !$0.isHidden || ($0.isFolder && prefix.hasPrefix(".")) }
            .map(\.name).filter { $0.lowercased().hasPrefix(prefix.lowercased()) }.sorted()
        guard let first = matches.first else {
            NSSound.beep()
            return
        }
        var common = first
        for m in matches.dropFirst() {
            while !m.lowercased().hasPrefix(common.lowercased()) { common.removeLast() }
        }
        var completed = (folder as NSString).appendingPathComponent(matches.count == 1 ? first : common)
        if matches.count == 1 { completed += "/" }
        let display = completed.abbreviatingHome + (completed.hasSuffix("/") && !completed.abbreviatingHome.hasSuffix("/") ? "/" : "")
        editor.string = display
        editor.selectedRange = NSRange(location: (display as NSString).length, length: 0)
        if matches.count > 1 { window.showMessage(matches.prefix(12).joined(separator: "   ")) }
    }

    // MARK: FileViewDelegate

    func fileView(open item: FileItem) { open(item) }

    func fileViewRowsChanged() { window.compare?.invalidate(rows: true) }

    func fileViewSelectionChanged() {
        window.selectionChanged(in: self)
    }

    func fileViewMenu(for items: [FileItem]) -> NSMenu? {
        window.activate(pane: index)
        return window.contextMenu(for: items, in: self)
    }

    func fileView(drop urls: [URL], into folder: String, copy: Bool) -> Bool {
        window.activate(pane: index)
        return window.drop(urls: urls, into: folder, copy: copy)
    }

    func fileView(rename item: FileItem, to name: String) {
        window.rename(item, to: name, in: self)
    }

    func fileView(sort order: FileSortOrder) {
        setSort(order)
    }

    func fileViewGoUp() { goUp() }

    func fileViewBecameFocused() {
        if !isActivePane { window.activate(pane: index) }
    }

    func listing(of folder: String, by load: SubfolderLoad, later: @escaping (SubfolderLoad.Result) -> Void) -> SubfolderLoad.Result? {
        if let message = ArchiveUI.linkMessage(folder) {
            window.showMessage(message, error: true)
            return .init()
        }
        return load.list(folder, later: later)
    }
}

/// A folder path with symlinks in its parents kept (unlike realpath), without a trailing "/".
func canonicalFolder(_ path: String) -> String {
    var p = (path as NSString).standardizingPath
    while p.count > 1, p.hasSuffix("/") { p.removeLast() }
    return p.isEmpty ? "/" : p
}
