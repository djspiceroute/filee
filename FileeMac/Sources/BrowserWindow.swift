import AppKit
import FileeCore
import Quartz
import UniformTypeIdentifiers

/// Lays out the window by hand (Notee's lesson: no auto layout at the top level).
final class RootView: FlippedView {
    var onLayout: (() -> Void)?
    var onAppearance: (() -> Void)?
    /// Mouse buttons 4 and 5 (back, forward) and a swipe: history of the pane under the mouse. True: back.
    var onHistory: ((_ back: Bool, _ at: NSPoint) -> Void)?

    override func otherMouseUp(with event: NSEvent) {
        switch event.buttonNumber {
        case 3: onHistory?(true, convert(event.locationInWindow, from: nil))
        case 4: onHistory?(false, convert(event.locationInWindow, from: nil))
        default: super.otherMouseUp(with: event)
        }
    }

    /// A 3-finger swipe (or 2 fingers, with Trackpad > Swipe between pages set that way): right goes back, as Safari.
    override func swipe(with event: NSEvent) {
        guard event.deltaX != 0 else { return super.swipe(with: event) }
        onHistory?(event.deltaX > 0, convert(event.locationInWindow, from: nil))
    }
    override func layout() {
        super.layout()
        onLayout?()
    }

    // Layer colours are fixed CGColors: they don't follow a theme switch by themselves.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance { self.onAppearance?() }
    }
}

/// The status bar: the selection. Each pane shows its free space under its tabs. Messages are in Toast, copy and move progress in TransferPanel.
final class StatusBar: FlippedView {
    let left = label("", size: .body, color: Theme.muted)
    /// Cut files waiting for a paste, and a button that cancels the cut.
    let cutLabel = label("", size: .body, weight: .semibold, color: Theme.accentText)
    let cutCancel = iconButton("xmark.circle.fill", tip: "Cancel the cut", target: nil, action: #selector(BrowserWindowController.cancelCutClicked(_:)))
    let themeButton = iconButton("circle.lefthalf.filled", tip: "Switch light or dark theme (⌃⌘L)", target: nil, action: #selector(BrowserWindowController.toggleThemeClicked(_:)))

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.surface.cgColor
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Status bar")
        left.lineBreakMode = .byTruncatingTail
        left.allowsExpansionToolTips = true
        cutLabel.isHidden = true
        cutCancel.isHidden = true
        for v in [left, cutLabel, cutCancel, themeButton] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError() }

    func appearanceChanged() {
        layer?.backgroundColor = Theme.surface.cgColor
    }

    /// A click on the selection text: Get Info for it.
    var onClickSelection: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if left.frame.contains(p) { onClickSelection?() } else { super.mouseDown(with: event) }
    }

    func setCut(_ text: String?) {
        cutLabel.stringValue = text ?? ""
        cutLabel.isHidden = text == nil
        cutCancel.isHidden = text == nil
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        let edge = Theme.Space.m, gap = Theme.Space.s, themeX = w - edge - 16
        var right = themeX - gap
        if !cutLabel.isHidden {
            cutCancel.frame = NSRect(x: right - 14, y: (h - 14) / 2, width: 14, height: 14)
            let cw = min(w * 0.4, textWidth(cutLabel.stringValue, font: cutLabel.font!) + 6)
            cutLabel.frame = NSRect(x: cutCancel.frame.minX - Theme.Space.xs - cw, y: (h - 16) / 2, width: cw, height: 16)
            right = cutLabel.frame.minX - Theme.Space.m
        }
        left.frame = NSRect(x: edge, y: (h - 16) / 2, width: max(0, right - edge), height: 16)
        themeButton.frame = NSRect(x: themeX, y: (h - 16) / 2, width: 16, height: 16)
    }
}

/// A thin strip over a divider (the sidebar's right edge, the line between the panes): drag it to move the divider.
final class ResizeHandle: NSView {
    var onDrag: ((CGFloat) -> Void)?
    var onEnd: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    /// The pointer came in (true) or left (false): the pane divider's grip lights up.
    var onHover: ((Bool) -> Void)?
    /// Whether a column's edge is under this point of the window: it takes the press, not the strip over it.
    var columnEdge: ((NSPoint) -> Bool)?
    private var tracking: NSTrackingArea?
    /// Buttons that lie over the strip: the pointer is an arrow there, not ↔.
    var keepClear: [NSView] = [] { didSet { if keepClear != oldValue { window?.invalidateCursorRects(for: self) } } }

    /// Additional clear regions, supplied by the Spine's drawn map in this view's coordinates.
    var mapClearRects: (() -> [NSRect])?

    override func resetCursorRects() {
        let clear = keepClear.map { convert($0.bounds, from: $0) } + (mapClearRects?() ?? [])
        var remaining = [bounds]
        for rect in clear {
            remaining = remaining.flatMap { $0.subtracting(rect) }
        }
        for rect in remaining { addCursorRect(rect, cursor: .resizeLeftRight) }
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard hit === self, let superview, let columnEdge, columnEdge(superview.convert(point, to: nil)) else { return hit }
        return nil
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }
    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDoubleClick?() }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let superview else { return }
        onDrag?(superview.convert(event.locationInWindow, from: nil).x)
    }
    override func mouseUp(with event: NSEvent) { onEnd?() }

    /// VoiceOver and Full Keyboard Access: a splitter with a name, moved 20 pt at a time.
    init(says: String) {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel(says)
        setAccessibilityOrientation(.vertical)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func move(by x: CGFloat) -> Bool {
        onDrag?(frame.midX + x)
        onEnd?()
        return true
    }
    override func accessibilityPerformIncrement() -> Bool { move(by: 20) }
    override func accessibilityPerformDecrement() -> Bool { move(by: -20) }
}

/// 3 dots in the middle of the line between the panes (settings.json `dividerGrip`): the line can be dragged. Clicks go
/// through to the ResizeHandle over it (↔ cursor, drag, double-click for 50/50); the dots take the accent under the pointer.
final class DividerGrip: NSView {
    static let size = NSSize(width: 7, height: 25)
    var hot = false { didSet { if hot != oldValue { needsDisplay = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        // Dots only, on the line: no fill behind them, which would cut through the active pane's accent edge.
        (hot ? Theme.accent : Theme.muted).setFill()
        let d: CGFloat = 3, gap: CGFloat = 3
        let total = d * 3 + gap * 2
        var y = ((bounds.height - total) / 2).rounded()
        for _ in 0..<3 {
            NSBezierPath(ovalIn: NSRect(x: ((bounds.width - d) / 2).rounded(), y: y, width: d, height: d)).fill()
            y += d + gap
        }
    }
}

/// 1 Filee window: title bar, sidebar, 2 panes, status bar. Every command arrives here (Keymap, menus, palette).
final class BrowserWindowController: NSWindowController, NSWindowDelegate {
    let root = RootView()
    private(set) var panes: [PaneController] = []
    private(set) var activePaneIndex = 0
    private(set) var dualPane = true
    /// The sidebar the person chose, shown or hidden (saved, and in workspaces). A narrow window folds a shown one to a strip
    /// (`sidebarFold.shape`) without changing it.
    var sidebarVisible: Bool { sidebarFold.visible }
    private(set) var sidebarFold = SidebarFold(visible: true)
    private(set) var showHidden = false
    /// Compare Panes (SPEC 3.8), while it's on.
    var compare: CompareSession?
    var sidebar: SidebarController!
    /// The top bar (TopBar): the window's toolbar of capsules. View > Show or Hide Toolbar, Settings > Window.
    let topBar = TopBar()
    /// The flat toolbar colour under the top bar's glass, and its bottom line (the content runs under the title bar).
    private let topStrip = ColorView(Theme.surface)
    private let topLine = ColorView(Theme.line)
    private(set) var toolbarVisible = true
    private var layoutObserver: NSKeyValueObservation?
    /// The side preview (PreviewPane), right of the panes: made the first time it shows (memory budget).
    private var previewPane: PreviewPane?
    /// After a change to a file's details: the preview reads them again.
    func refreshPreview() {
        if previewVisible { preview.show(activePane.selectedItems) }
    }
    /// QA: the sheet that asks for a name (New > Other…, New Tag…) while it's up, and the preview's changeable rows.
    var qaAsk: (alert: NSAlert, field: NSTextField)?
    var qaDetails: PreviewDetailsView? { previewVisible ? previewPane?.qaDetails : nil }
    /// QA: a file chosen and let go at once, while its details are read.
    func qaPreviewLate(_ item: FileItem) { previewPane?.qaSelectThenNothing(item) }
    /// QA: the preview's metadata ("" while it shows none).
    var qaPreviewText: String { previewVisible ? (previewPane?.qaText ?? "") : "" }
    var qaPreviewTechnical: Bool { previewVisible && previewPane?.qaTechnical == true }
    func qaClickPreviewFold() { previewPane?.qaClickFold() }
    var qaPreviewAligned: Bool { previewVisible && previewPane?.qaAligned == true }
    /// QA: "Previews are off…" shows with its button; a click on that button.
    var qaPreviewOff: Bool { previewVisible && previewPane?.qaOff == true }
    func qaClickShowPreview() { previewPane?.qaClickShow() }
    var qaPreviewPath: String? { previewVisible ? previewPane?.qaPreviewPath : nil }
    /// QA: where the preview starts (the window's right edge while it's hidden).
    var qaPreviewEdge: CGFloat { previewPane.map { $0.isHidden ? root.bounds.width : $0.frame.minX } ?? root.bounds.width }
    /// QA: the preview's text against its background (contrast ratio), 0 while it's hidden.
    var qaPreviewContrast: Double { previewVisible ? (previewPane?.qaContrast ?? 0) : 0 }
    /// QA: makes the preview again while AppKit draws in `appearance`, as on a Mac whose own theme isn't Filee's.
    func qaRemakePreview(drawingIn appearance: NSAppearance) {
        if previewVisible { perform("togglePreview") }
        previewPane?.removeFromSuperview()
        previewPane = nil
        appearance.performAsCurrentDrawingAppearance { _ = perform("togglePreview") }
    }
    private var preview: PreviewPane {
        if let p = previewPane { return p }
        let p = PreviewPane()
        root.addSubview(p, positioned: .below, relativeTo: transfers)
        previewPane = p
        return p
    }
    private(set) var previewVisible = false
    /// Each pane's path row (Back, Forward, Up, the path, the count): View > Show or Hide Path Bar (⌥⌘P).
    private(set) var pathBarVisible = true
    /// The progress panel kept open while nothing runs: Window > Transfers (⌥⌘L).
    var transfersVisible: Bool { transfers.pinned }
    let statusBar = StatusBar()
    let transfers = TransferPanel()
    let toast = Toast()
    private let sidebarDivider = ColorView(Theme.line)
    private(set) lazy var sidebarPanel = SidebarPanel(sidebar.scroll, outline: sidebar.outline)
    /// The sidebar's stand-in in a narrow window.
    let sidebarStrip = SidebarStrip()
    /// Solid behind the panes while the sidebar is glass: the window itself is clear then.
    private let backdrop = LayerColorView(Theme.bg)
    private(set) lazy var slides = PanelSlides(view: root)
    /// The sidebar's width when it isn't open: the strip's, or 0. Kept while it slides open.
    private var sidebarClosedWidth: CGFloat = 0
    private let paneDivider = ColorView(Theme.line)
    private let sidebarHandle = ResizeHandle(says: "Sidebar width")
    private let paneHandle = ResizeHandle(says: "Divider between the panes")
    private let paneGrip = DividerGrip()
    /// Copy and Move on the line, and the copies that fill it.
    let spine = SpineView()
    /// QA: whether the divider's grip shows, and its centre in the root view.
    var qaDividerGrip: NSRect? { paneGrip.isHidden ? nil : paneGrip.frame }
    var qaDividerGripHot: Bool { paneGrip.hot }
    func qaDividerHover(_ on: Bool) { paneHandle.onHover?(on) }
    func qaDividerDoubleClick() { paneHandle.onDoubleClick?() }
    /// QA: the grip sits on the line, half way down the panes, under the drag strip (so the strip takes the clicks).
    var qaDividerGripPlaced: Bool {
        guard let g = qaDividerGrip else { return false }
        let line = paneDivider.frame
        return abs(g.midX - line.midX) < 1 && abs(g.midY - line.midY) < 1 && paneHandle.frame.contains(NSPoint(x: g.midX, y: g.midY))
            && root.hitTest(root.convert(NSPoint(x: g.midX, y: g.midY), to: root.superview)) === paneHandle
    }
    /// The left pane's share of the room in dual pane (PaneSplit). The divider drags; a double-click resets it.
    private(set) var paneSplit = PaneSplit.equal
    /// Where the panes' room starts and how wide it is, from the last layout: the divider drag needs both.
    private(set) var panesX: CGFloat = 0
    private(set) var panesW: CGFloat = 0
    private(set) var sidebarWidth: CGFloat = 260
    static let sidebarWidths: ClosedRange<CGFloat> = 160...480
    /// An image macOS can read, by its type (Quick Actions, SPEC 5.10): TIFF, GIF, WebP and RAW too, not SVG.
    static func isImage(_ item: FileItem) -> Bool {
        if case .image = QuickFileKind.of(name: item.name, isFolder: item.isFolder) { return true }
        return false
    }
    var palette: PaletteController?

    var activePane: PaneController { panes[activePaneIndex] }
    var otherPane: PaneController { panes[activePaneIndex == 0 ? 1 : 0] }

    init(state: AppState) {
        let frame = state.frame.map { NSRectFromString($0) } ?? NSRect(x: 0, y: 0, width: 1500, height: 1000)
        var t0 = Profile.now
        let window = FileeWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.minSize = NSSize(width: 640, height: 360)
        window.title = "Filee"
        // Tab from a button goes to the next one, in the order they are on screen, also after a bar comes or goes.
        window.autorecalculatesKeyViewLoop = true
        // The top bar is the window's own toolbar, over a flat strip (topStrip) under the transparent title bar.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.tabbingMode = .disallowed
        window.backgroundColor = Theme.bg
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        if state.frame == nil { window.center() }
        // The top bar shown or hidden, full screen, labels: the content starts under whatever the title bar holds now.
        layoutObserver = window.observe(\.contentLayoutRect) { [weak self] _, _ in
            DispatchQueue.main.async { if self?.panes.count == 2 { self?.layoutAll() } }
        }
        dualPane = state.dualPane
        sidebarFold = SidebarFold(visible: state.sidebarVisible)
        toolbarVisible = state.toolbarVisible
        window.toolbar = topBar.toolbar
        topBar.toolbar.isVisible = toolbarVisible
        previewVisible = state.previewVisible
        pathBarVisible = state.pathBarVisible
        transfers.pinned = state.transfersVisible
        sidebarWidth = min(Self.sidebarWidths.upperBound, max(Self.sidebarWidths.lowerBound, CGFloat(state.sidebarWidth)))
        paneSplit = PaneSplit.clamp(state.paneSplit)
        showHidden = Theme.settings.showHidden
        activePaneIndex = min(max(0, state.activePane), 1)

        t0 = Profile.mark("launch: NSWindow", t0)
        window.contentView = root
        root.onLayout = { [weak self] in self?.layoutAll() }
        root.onAppearance = { [weak self] in self?.appearanceChanged() }
        root.onHistory = { [weak self] back, point in
            guard let self else { return }
            let pane = self.panes.first { !$0.container.isHidden && $0.container.frame.contains(point) } ?? self.activePane
            self.activate(pane: pane.index)
            if back { pane.goBack() } else { pane.goForward() }
            self.refreshCommandBar()
        }
        // A new accent colour in System Settings: layer colours and drawn selections take it at once.
        NotificationCenter.default.addObserver(self, selector: #selector(systemColorsChanged),
                                               name: NSColor.systemColorsDidChangeNotification, object: nil)
        statusBar.themeButton.target = self
        KeyTips.set(statusBar.themeButton, "Switch light or dark theme (⌃⌘L)", "toggleTheme")
        statusBar.cutCancel.target = self
        KeyTips.set(statusBar.left, "Click for Get Info (⌘I)", "info")
        statusBar.onClickSelection = { [weak self] in _ = self?.perform("info") }
        var t = Profile.now
        sidebar = SidebarController(window: self)
        slides.onFrame = { [weak self] in self?.layoutAll() }
        sidebarStrip.onOpen = { [weak self] in self?.openSidebar() }
        sidebarStrip.onHide = { [weak self] in self?.setSidebar(shown: false) }
        sidebarPanel.onChange = { [weak self] in self?.sidebarGlassChanged() }
        sidebarGlassChanged()
        t = Profile.mark("launch: sidebar", t)
        for i in 0..<2 {
            let p = PaneController(window: self, index: i, state: i < state.panes.count ? state.panes[i] : nil)
            panes.append(p)
            t = Profile.mark("launch: pane \(i)", t)
        }
        transfers.onHeightChange = { [weak self] in self?.layoutAll() }
        transfers.onClose = { [weak self] in _ = self?.perform("toggleTransfers") }
        transfers.onWantPinned = { [weak self] in
            guard let self, !self.transfers.pinned else { return }
            _ = self.perform("toggleTransfers")
        }
        OperationCenter.shared.connect(transfers)
        sidebarHandle.onDrag = { [weak self] x in
            guard let self else { return }
            self.sidebarWidth = min(Self.sidebarWidths.upperBound, max(Self.sidebarWidths.lowerBound, x.rounded()))
            self.layoutAll()
        }
        sidebarHandle.onEnd = { [weak self] in self?.stateChanged() }
        paneHandle.onDrag = { [weak self] x in
            guard let self else { return }
            self.setPaneSplit(PaneSplit.ratio(forDividerAt: Double(x - self.panesX), total: Double(self.panesW)), save: false)
        }
        paneHandle.onEnd = { [weak self] in self?.stateChanged() }
        paneHandle.onDoubleClick = { [weak self] in self?.setPaneSplit(PaneSplit.equal) }
        paneHandle.onHover = { [weak self] on in self?.paneGrip.hot = on }
        // The strip lies over the left pane's last 3 pt, where its last column ends.
        paneHandle.columnEdge = { [weak self] in self?.panes[0].hasColumnEdge(at: $0) ?? false }
        spine.handle = paneHandle
        paneHandle.mapClearRects = { [weak self] in
            guard let self, let map = self.spine.map as? DifferenceTicksView else { return [] }
            return map.hitRects.map { self.paneHandle.convert($0, from: map) }
        }
        spine.onCommand = { [weak self] id in
            self?.perform(id)
            self?.activePane.focusContent()
        }
        topBar.onCommand = { [weak self] id, args in
            guard let self else { return }
            // A group added from Customize Toolbar, or a menu closed: the buttons take the window's state.
            if id == "refreshTopBar" { self.refreshCommandBar(); return }
            self.perform(id, args: args)
            // Back to the files, unless the command opened a field of its own (Rename's name field).
            if !id.hasPrefix("toggle"), (self.window?.firstResponder as? NSTextView)?.isFieldEditor != true {
                self.activePane.focusContent()
            }
        }
        topBar.menuFor = { [weak self] id in self?.commandBarMenu(id) }
        topBar.onFilter = { [weak self] text in self?.activePane.setFilterText(text) }
        topBar.onFilterDone = { [weak self] in self?.activePane.focusContent() }
        topBar.title.copyButton.onClick = { [weak self] in
            guard let self else { return }
            self.copyFolderPath(of: self.activePane)
        }
        for v in [sidebarPanel, topStrip, topLine, backdrop, sidebarStrip, sidebarDivider, panes[0].container, paneDivider, panes[1].container, sidebarHandle,
                  paneHandle, spine, paneGrip, transfers, statusBar, toast] as [NSView] {
            root.addSubview(v)
        }
        layoutAll()
        t = Profile.mark("launch: layout", t)
        for p in panes { p.activeChanged() }
        t = Profile.mark("launch: activeChanged", t)
        updateTitle()
        refreshCommandBar()
        Profile.mark("launch: title", t)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Places everything by hand. `animated`: a panel that opens or shuts slides there (PanelSlides then calls this for
    /// each frame); without it, at once.
    func layoutAll(animated: Bool = false) {
        let b = root.bounds
        let top = titleBarHeight
        topStrip.frame = NSRect(x: 0, y: 0, width: b.width, height: top)
        topLine.frame = NSRect(x: 0, y: top - 1, width: b.width, height: 1)
        let statusH: CGFloat = 24
        let transferH = transfers.height
        let h = b.height - top - statusH - transferH

        // A narrow window folds the sidebar to its strip, a wide one brings it back.
        let before = sidebarFold.shape
        if b.width > 0 { sidebarFold.windowWidth(Double(b.width)) }
        let shape = sidebarFold.shape
        if shape != before { sidebarFolded() }
        switch shape {
        case .strip: sidebarClosedWidth = CGFloat(SidebarFold.strip)
        case .hidden: sidebarClosedWidth = 0
        case .open: break
        }
        // Where the sidebar ends up, then the preview: it takes its width from the panes' right, never below 2 × 220 px of them.
        let sideRest = shape == .open ? sidebarWidth : sidebarClosedWidth
        let previewFull = min(PreviewPane.width, max(0, b.width - sideRest - 1 - 440))
        slides.go(sidebar: shape == .open, preview: previewVisible && previewFull > 0, animated: animated || shape != before)
        let sideOpen = slides.sidebar, sideMoving = slides.sidebarMoving
        let sideW = (sidebarClosedWidth + (sidebarWidth - sidebarClosedWidth) * sideOpen).rounded()
        let sideShown = shape == .open || sideMoving
        sidebarPanel.isHidden = !sideShown
        sidebarStrip.isHidden = shape != .strip
        sidebarDivider.isHidden = sideW == 0
        sidebarHandle.isHidden = shape != .open || sideMoving
        // The whole sidebar moves in from the left edge: its rows never squeeze.
        sidebarPanel.frame = NSRect(x: sideW - sidebarWidth, y: top, width: sidebarWidth, height: h)
        sidebarStrip.frame = NSRect(x: 0, y: top, width: CGFloat(SidebarFold.strip), height: h)
        sidebarDivider.frame = NSRect(x: sideW, y: top, width: sideW == 0 ? 0 : 1, height: h)
        sidebarHandle.frame = NSRect(x: sideW - 3, y: top, width: 7, height: h)
        let x0 = sideW + (sideW == 0 ? 0 : 1)
        backdrop.frame = NSRect(x: sideW, y: top, width: b.width - sideW, height: b.height - top)
        let previewW = (previewFull * slides.preview).rounded()
        if previewVisible || previewPane != nil {
            let wasHidden = preview.isHidden
            preview.setShown(previewFull > 0 && (previewVisible || slides.previewMoving))
            if wasHidden && !preview.isHidden { preview.show(activePane.selectedItems) }
            preview.frame = NSRect(x: b.width - previewW, y: top, width: previewFull, height: h)
        }
        let w = b.width - x0 - previewW
        panesX = x0
        panesW = w
        let hadHidden = panes.contains { $0.container.isHidden }
        if dualPane {
            let left = CGFloat(PaneSplit.leftWidth(total: Double(w), ratio: paneSplit))
            panes[0].container.isHidden = false
            panes[1].container.isHidden = false
            paneDivider.isHidden = false
            paneHandle.isHidden = false
            panes[0].container.frame = NSRect(x: x0, y: top, width: left, height: h)
            paneDivider.frame = NSRect(x: x0 + left, y: top, width: 1, height: h)
            paneHandle.frame = NSRect(x: x0 + left - 3, y: top, width: 7, height: h)
            spine.isHidden = false
            spine.frame = NSRect(x: x0 + left - (SpineView.width - 1) / 2, y: top, width: SpineView.width, height: h)
            let g = DividerGrip.size
            paneGrip.isHidden = h < g.height * 3
            paneGrip.frame = NSRect(x: x0 + left - 3, y: (top + (h - g.height) / 2).rounded(), width: g.width, height: g.height)
            panes[1].container.frame = NSRect(x: x0 + left + 1, y: top, width: w - left - 1, height: h)
        } else {
            paneDivider.isHidden = true
            paneHandle.isHidden = true
            paneGrip.isHidden = true
            spine.isHidden = true
            for (i, p) in panes.enumerated() {
                p.container.isHidden = i != activePaneIndex
                p.container.frame = NSRect(x: x0, y: top, width: w, height: h)
            }
        }
        transfers.isHidden = transferH == 0
        transfers.frame = NSRect(x: 0, y: top + h, width: b.width, height: transferH)
        statusBar.frame = NSRect(x: 0, y: b.height - statusH, width: b.width, height: statusH)
        toast.anchor = (x: b.midX, bottom: top + h - 24, maxWidth: max(200, b.width * 0.7))
        if !toast.isHidden { toast.place() }
        for p in panes { p.layout() }
        if hadHidden { ArrivalGlow.revealed(in: window) }
    }

    /// The title bar's height, the top bar's included: the content runs under it (full-size content view).
    /// In full screen the top bar slides down with the menu bar, over the content: then 0.
    var titleBarHeight: CGFloat {
        guard let window else { return 32 }
        return max(0, (window.frame.height - window.contentLayoutRect.height).rounded())
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        sidebarPanel.solid = true
        layoutAll()
    }
    func windowDidExitFullScreen(_ notification: Notification) {
        sidebarPanel.solid = false
        layoutAll()
    }

    // MARK: Sidebar

    /// Glass shows what's behind the window only through a window that is clear there. Every other part paints itself.
    private func sidebarGlassChanged() {
        window?.isOpaque = !sidebarPanel.isGlass
        window?.backgroundColor = sidebarPanel.isGlass ? .clear : Theme.bg
        backdrop.isHidden = !sidebarPanel.isGlass
        window?.invalidateShadow()
    }

    /// The person's choice (Settings, a workspace, Hide Sidebar), in any width. A narrow window shows its strip.
    func setSidebar(shown: Bool) {
        guard shown != sidebarVisible else { return }
        changeSidebar { $0.set(visible: shown) }
    }

    /// Whole, in a narrow window too: the strip's button, dragged files held over it, the keys that go to the sidebar.
    func openSidebar() { changeSidebar { $0.open() } }

    private func changeSidebar(_ change: (inout SidebarFold) -> Void) {
        let before = sidebarFold.shape
        change(&sidebarFold)
        if sidebarFold.shape != before { sidebarFolded() }
        layoutAll(animated: true)
        stateChanged()
    }

    /// The sidebar opened, folded or went: the button that shows it follows, and the keyboard doesn't stay in a hidden list.
    private func sidebarFolded() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panes.count == 2 else { return }
            if self.sidebarFold.shape != .open, let v = self.window?.firstResponder as? NSView, v.isDescendant(of: self.sidebarPanel) {
                self.activePane.focusContent()
            }
            self.refreshCommandBar()
        }
    }

    // MARK: Active pane

    func activate(pane index: Int) {
        guard index != activePaneIndex else { return }
        activePaneIndex = index
        if !dualPane { layoutAll() }
        for p in panes { p.activeChanged() }
        updateTitle()
        selectionChanged(in: activePane)
        refreshCommandBar()
        stateChanged()
    }

    func switchPane() {
        guard dualPane else {
            NSSound.beep()
            return
        }
        activate(pane: activePaneIndex == 0 ? 1 : 0)
        activePane.focusContent()
    }

    /// A folder was granted (Grant Access…, Settings > General > Folder access): panes that macOS refused list again.
    func folderAccessChanged() {
        for p in panes where p.folderModel.refusal == .privacy { p.folderModel.load() }
    }

    func paneContentChanged(_ pane: PaneController) {
        guard panes.count == 2 else { return }
        compare?.refresh()
        if pane === activePane {
            updateTitle()
            refreshCommandBar()
        } else {
            refreshSpine()
        }
    }

    func updateTitle() {
        window?.title = ArchiveCache.shared.displayPath(activePane.folderModel.displayPath)
        let path = ArchiveCache.shared.displayPath(activePane.folderModel.displayPath).singleLine
        let name = activePane.path == "/" ? "Macintosh HD" : (path as NSString).lastPathComponent
        topBar.title.show(name: activePane.folderModel.isSearch ? path : name, path: path)
        window?.representedURL = URL(fileURLWithPath: ArchiveCache.shared.displayPath(activePane.path))
    }

    func selectionChanged(in pane: PaneController) {
        LiveState.publish()
        guard panes.count == 2, pane === activePane else { return }
        let sel = pane.selectedItems
        if sel.isEmpty {
            statusBar.left.stringValue = pane.folderModel.unavailable ? "Unavailable" : pane.folderModel.loading != .no ? "Loading…" : Format.items(pane.folderModel.unfilteredCount)
        } else {
            let bytes = sel.reduce(Int64(0)) { $0 + max(0, pane.folderModel.size(of: $1)) }
            let folders = sel.filter(\.isFolder).count
            var text = sel.count == 1 ? sel[0].name.singleLine : "\(sel.count.formatted()) selected"
            if bytes > 0 { text += " · \(Format.size(bytes))" }
            if folders > 0, sel.count > 1 { text += " · \(Count.of(folders, "folder", "folders"))" }
            statusBar.left.stringValue = text
        }
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().reloadData()
        }
        if previewVisible { preview.show(sel) }
        refreshCommandBar()
    }

    /// QA: the last message shown, as text.
    private(set) var qaLastMessage: String?

    /// `undo`: the undo step this message reports (UndoStack.push's number). Only then does the pill offer Undo, and
    /// only while that step is the next to undo: a message about anything else never offers another operation's Undo.
    func showMessage(_ text: String, detail: String? = nil, error: Bool = false, undo step: Int? = nil) {
        let text = ArchiveCache.shared.displayText(text)
        let detail = detail.map { ArchiveCache.shared.displayText($0) }
        qaLastMessage = text
        if !error, let step, OperationCenter.shared.undoStack.isNext(step) {
            toast.show(text, detail: detail, action: "Undo", undoStep: step) { [weak self] in self?.perform("undo") }
        } else {
            toast.show(text, detail: detail, error: error)
        }
        refreshCommandBar()
    }

    @objc private func systemColorsChanged() {
        // Resolve layer colours with the window's (pinned) theme, as RootView.viewDidChangeEffectiveAppearance does.
        root.effectiveAppearance.performAsCurrentDrawingAppearance { self.appearanceChanged() }
        func redraw(_ v: NSView) { v.needsDisplay = true; v.subviews.forEach(redraw) }
        if let content = window?.contentView { redraw(content) }
    }

    private func appearanceChanged() {
        previewPane?.appearanceChanged()
        statusBar.appearanceChanged()
        transfers.appearanceChanged()
        toast.applyColours()
        spine.appearanceChanged()
        for p in panes { p.appearanceChanged() }
    }

    func stateChanged() {
        AppDelegate.shared.scheduleSave()
    }

    var paneStates: [PaneState] { panes.map(\.state) }

    // MARK: Commands

    /// Runs a command by id. Returns false when the command doesn't apply (the key then goes on).
    @discardableResult
    func perform(_ id: String, args: String? = nil) -> Bool {
        let pane = activePane
        let ops = OperationCenter.shared
        if let path = archiveRefusal(for: id, args: args) {
            showMessage(ArchiveRules.refusal(path), error: true)
            return true
        }
        // The buttons follow every command: a paste, an undo, a view switch.
        defer { refreshCommandBar() }
        switch id {
        case "open": pane.openSelection()
        case "openArchive":
            let zips = pane.selectedItems.filter { $0.ext == "zip" && !$0.isFolder }
            if zips.count == 1 { pane.openArchive(zips[0].path) } else { pane.openArchivesInTabs(zips.map(\.path)) }
        case "openWith": openWith()
        case "up": pane.goUp()
        case "selectLast":
            pane.fileView.selectLast()
            pane.focusContent()
        case "back": pane.goBack()
        case "forward": pane.goForward()
        case "switchPane": switchPane()
        case "editPath": pane.editPath()
        case "searchDisk": pane.editSearch()
        case "searchHere": pane.editSearch(prefill: Self.searchPrefill(pane.targetFolder))
        case "showInFolder":
            // A search result in its own folder, selected (with the other selected results from that folder).
            guard let first = pane.selectedItems.first else { beepVoid(); return true }
            pane.navigate(to: first.parent, select: pane.selectedItems.filter { $0.parent == first.parent }.map(\.path))
        case "palette":
            // ⇧⌘P again closes it.
            if palette?.isVisible == true { palette?.close() } else { showPalette() }
        case "go":
            guard let a = args else { return false }
            pane.navigate(to: a)
        case "syncPanes": otherPane.navigate(to: pane.path)
        case "parentInOtherPane":
            // The other pane shows the folder 1 level up, with this folder selected. The active pane keeps the keys.
            let current = pane.path
            guard current != "/" else { return beep() }
            if !dualPane { setDual(true) }
            otherPane.navigate(to: ArchiveCache.shared.parentOfTop(current) ?? (current as NSString).deletingLastPathComponent,
                               select: [ArchiveCache.shared.parentOfTop(current).flatMap { _ in ArchiveCache.shared.mount(for: current)?.zip } ?? current])
        case "toggleFavourite":
            // The folder that holds the selection (a tree list can select inside an expanded folder).
            toggleFavourite(pane.selectedItems.first?.parent ?? pane.path)
        case "focusFavourites": focusSidebar(section: 0)
        case "toggleFavouritePath":
            guard let a = args else { return false }
            toggleFavourite(a)
        case "sendToDialog":
            // Foldee moves the open Open or Save dialog to the selected file, else to this folder. Delivered at once,
            // because Foldee is never the active app.
            let sel = pane.selectedItems
            let path = sel.count == 1 && !sel[0].isFolder ? sel[0].path : pane.path
            DistributedNotificationCenter.default().postNotificationName(.init("com.nicolasdeville.foldee.goto"), object: nil,
                                                                         userInfo: ["path": path, "source": "filee"], deliverImmediately: true)
        case "focusVolumes": focusSidebar(section: 1)
        case "swapPanes":
            let a = pane.path, b = otherPane.path
            pane.navigate(to: b)
            otherPane.navigate(to: a)
        case "singlePane": setDual(false)
        case "toggleDualPane": setDual(!dualPane)
        case "dualPane": setDual(true)
        case "equalPanes": setPaneSplit(PaneSplit.equal)
        case "viewThumbnails": pane.changeView(.thumbnails)
        case "viewColumns": pane.changeView(.columns)
        case "viewList": pane.changeView(.list)
        case "viewSizes": pane.changeView(.sizes)
        case "toggleTheme": AppDelegate.shared.toggleTheme()
        case "systemTheme": AppDelegate.shared.setTheme("system")
        case "typeFilter":
            guard let f = FileTypeFilter(rawValue: args ?? "") else { return false }
            pane.setTypeFilter(f)
        case "toggleSidebar":
            changeSidebar { $0.toggle() }
        case "togglePreview":
            previewVisible.toggle()
            layoutAll(animated: true)
            // Turned round while it slid shut, it never hid: the selection may have changed since.
            if previewVisible { preview.show(activePane.selectedItems) }
            stateChanged()
        case "togglePreviewTechnical":
            // With the preview hidden: shows it, with the details open.
            if previewVisible {
                preview.toggleTechnical()
            } else {
                _ = perform("togglePreview")
                if !preview.qaTechnical { preview.toggleTechnical() }
            }
        case "editTags", "editComment", "editDefaultApp", "editPermissions":
            // The preview's rows from the keyboard: shows it if need be, then opens the row's menu or its text.
            guard pane.selectedItems.count == 1 else { return beep() }
            if !previewVisible { _ = perform("togglePreview") }
            preview.edit(id)
        case "toggleToolbarLabels":
            AppDelegate.shared.updateSettings { $0.toolbarLabels.toggle() }
        case "customizeToolbar":
            if !toolbarVisible { _ = perform("toggleToolbar") }
            window?.toolbar?.runCustomizationPalette(nil)
        case "toggleToolbar":
            toolbarVisible.toggle()
            window?.toolbar?.isVisible = toolbarVisible
            layoutAll()
            stateChanged()
        case "togglePathBar":
            pathBarVisible.toggle()
            layoutAll()
            stateChanged()
        case "toggleTransfers":
            // Opens the progress panel any time; with copies running it shows them, else 1 line saying none run.
            transfers.pinned.toggle()
            stateChanged()
        case "transferHistory":
            // Window > Transfer History: the panel open on History (SPEC 5.7).
            transfers.show(history: true)
        case "pauseAllTransfers":
            OperationCenter.shared.pauseAll()
        case "resumeAllTransfers":
            OperationCenter.shared.resumeAll()
        case "sort":
            // args: a SortKey, or "ascending" / "descending".
            guard let a = args else { return false }
            if let key = SortKey(rawValue: a) {
                pane.setSort(pane.folderModel.sort.picking(key))
            } else if a == "ascending" || a == "descending" {
                pane.setSort(pane.folderModel.sort.directed(ascending: a == "ascending"))
            } else {
                return false
            }
        case "thenSort":
            // args: "none", a SortKey, or "ascending" / "descending".
            guard let a = args else { return false }
            guard canRun("thenSort", args: a) else { return beep() }
            if a == "none" {
                pane.setSort(pane.folderModel.sort.thenPicking(nil))
            } else if let key = SortKey(rawValue: a) {
                pane.setSort(pane.folderModel.sort.thenPicking(key))
            } else if a == "ascending" || a == "descending" {
                pane.setSort(pane.folderModel.sort.thenDirected(ascending: a == "ascending"))
            } else {
                return false
            }
        case "sortReset":
            // Roadmap item 39: the folder forgets its own sort and follows its rule or the default again.
            guard canRun(id) else { return beep() }
            pane.resetSort()
            toast.show("Sort reset: " + Self.sortWords(pane.folderModel))
        case "sortUseAsDefault":
            // This folder's sort becomes settings.json's sortBy: every folder without its own follows it.
            guard canRun(id) else { return beep() }
            let order = pane.folderModel.sort
            AppDelegate.shared.updateSettings { $0.sortBy = order.text }
            toast.show("Default sort for all folders: " + Self.sortWords(pane.folderModel))
        case "groupBy":
            // args: none, kind, date, size or tags (roadmap item 15). The list view draws the groups.
            guard let a = args, let g = GroupBy(rawValue: a), pane.tab.view == .list else { return beep() }
            pane.setGroup(g)
        case "collapseGroups", "expandGroups":
            guard let list = pane.fileView as? ListView, list.setAllGroups(collapsed: id == "collapseGroups") else { return beep() }
        case "newTab": pane.newTab()
        case "openInNewTab":
            guard let f = pane.selectedItems.first(where: \.isFolder) else { return beep() }
            pane.newTab(path: f.path)
        case "pasteHere": paste(nil)
        case "pasteIntoFolder":
            guard let folder = pane.selectedItems.first?.path else { return false }
            pasteInto(folder)
        case "cut": cut(nil)
        case "copy":
            guard pane.hasSelection else { return beep() }
            copy(nil)
        case "cutEmpty", "copyEmpty": beepVoid()
        case "cancelCut":
            guard !CutState.paths.isEmpty else { return false }
            CutState.clear()
            cutChanged()
        case "openInOtherPane":
            guard let f = pane.selectedItems.first(where: \.isFolder) else { return beep() }
            otherPane.navigate(to: f.path)
            if !dualPane { setDual(true) }
        case "closeTab": pane.closeTab()
        case "nextTab": pane.cycleTab(1)
        case "previousTab": pane.cycleTab(-1)
        case "toggleHidden":
            setShowHidden(!showHidden)
            showMessage(showHidden ? "Showing invisible files" : "Hiding invisible files")
        case "reload":
            for p in panes { p.reload() }
            sidebar.reload()
        case "toggleFilter": pane.toggleFilter()
        case "focusFilter":
            pane.focusContent()
            pane.armFilter()
        case "zoomIn": AppDelegate.shared.zoom(by: 1)
        case "zoomOut": AppDelegate.shared.zoom(by: -1)
        case "zoomReset": AppDelegate.shared.zoom(by: 0)
        case "quickLook": toggleQuickLook()
        case "info": InfoPanel.shared.show(pane.selectedItems.isEmpty ? [FileItem(name: (pane.path as NSString).lastPathComponent, parent: (pane.path as NSString).deletingLastPathComponent, kind: .directory)] : pane.selectedItems)
        case "findDuplicates":
            let items = pane.selectedItems
            let root = args ?? (items.count == 1 && items[0].isFolder ? items[0].path : (pane.folderModel.isSearch ? nil : pane.path))
            guard let root else { return false }
            DuplicatesWindow.show(root, in: self)
        case "folderSizes": calculateFolderSizes(pane)
        case "copyToOther", "moveToOther":
            let sel = pane.selectedItems.map(\.path)
            guard !sel.isEmpty else { return beep() }
            let mode: Transfer.Mode = id == "copyToOther" ? .copy : .move
            if dualPane {
                let target = otherPane.targetFolder
                ops.transfer(mode, sel, into: target) { [weak self] results in self?.selectInPanes(results) }
            } else {
                showPalette(mode: .folderTarget(mode, sel))
            }
        case "rename":
            let sel = pane.selectedItems
            guard !sel.isEmpty else { return beep() }
            if sel.count == 1 {
                if !pane.fileView.beginInlineRename() { renamePrompt(sel[0], pane: pane) }
            } else {
                RenameSheet.show(for: sel.map(\.path), in: self)
            }
        case "batchRename":
            let sel = pane.selectedItems
            guard !sel.isEmpty else { return beep() }
            RenameSheet.show(for: sel.map(\.path), in: self)
        case "prefixToday", "slugifyNames":
            // No sheet: renames at once, 1 undo step. A conflict opens the sheet to show it.
            let sel = pane.selectedItems
            guard !sel.isEmpty else { return beep() }
            let mode: RenameMode = id == "prefixToday" ? .prefixToday : .slugify
            let plan = Renamer.plan(sel.map(\.path), mode: mode)
            if plan.changedCount == 0 {
                let all = sel.count == 1 ? "the name" : "every name"
                showMessage(mode == .slugify ? "Nothing to change: \(all) is a slug already" : "Already dated: \(all) starts with YYMMDD-")
            } else if !plan.isValid {
                RenameSheet.show(for: sel.map(\.path), in: self, mode: mode)
            } else {
                // The names left as they were stay selected with the renamed ones.
                let kept = plan.entries.filter { $0.oldName == $0.newName }.map(\.path)
                let renamed = ops.apply(plan)
                if !renamed.isEmpty { selectInPanes(renamed + kept) }
            }
        case "newFolder":
            // Next to the selected item: in a tree list, that can be inside an expanded folder.
            if let p = ops.newFolder(in: pane.selectedItems.first?.parent ?? pane.targetFolder) { selectAndRename(p, in: pane) }
        case "newFolderWithSelection":
            // In a tree list a folder and a file inside it can both be selected: the file goes with its folder.
            let sel = FileOps.outermost(pane.selectedItems.map(\.path))
            guard let first = sel.first else { return beep() }
            ops.newFolder(in: (first as NSString).deletingLastPathComponent, moving: sel) { [weak self, weak pane] p, late in self?.showNew(p, late: late, in: pane) }
        case "newFile":
            if let p = ops.newFile(in: pane.targetFolder) { selectAndRename(p, in: pane) }
        case "newWordDoc": newFromTemplate(ext: "docx", baseName: "New Document")
        case "newExcelDoc": newFromTemplate(ext: "xlsx", baseName: "New Spreadsheet")
        case "newPowerPointDoc": newFromTemplate(ext: "pptx", baseName: "New Presentation")
        case "newFromTemplate":
            guard let template = args else { return beep() }
            ops.newFromOwnTemplate(template, in: newItemFolder) { [weak self, weak pane] p, late in self?.showNew(p, late: late, in: pane) }
        case "newOther":
            // args: the name, for a key of your own; else a sheet asks for it.
            if let name = args { createNamedFile(name, in: newItemFolder, pane: pane) } else { askNewFile() }
        case "templatesFolder":
            let folder = AppDelegate.shared.config.templatesURL
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            pane.newTab(path: folder.path)
            showMessage("Your templates", detail: "Every file here shows in New, by its name")
        case "hideItems", "showItems":
            guard canRun(id) else { return beep() }
            return toggleHiddenFlag(id == "hideItems")
        case "duplicate":
            let sel = pane.selectedItems.map(\.path)
            guard !sel.isEmpty else { return beep() }
            ops.transfer(.copy, sel, into: (sel[0] as NSString).deletingLastPathComponent) { [weak self] r in self?.selectInPanes(r) }
        case "trash":
            let sel = pane.selectedItems
            guard !sel.isEmpty else { return beep() }
            let next = nextSelection(after: sel, in: pane)
            if ops.trash(sel.map(\.path)), let next { pane.fileView.select(paths: [next], scroll: true) }
        case "emptyTrash": emptyTrash()
        case "deleteNow":
            guard Theme.settings.deleteImmediately else { return turnedOff("Delete Immediately is off", setting: "deleteImmediately") }
            let sel = pane.selectedItems
            guard !sel.isEmpty else { return beep() }
            let next = nextSelection(after: sel, in: pane)
            ops.deleteImmediately(sel.map(\.path)) { [weak pane] ok in
                if ok, let next { pane?.fileView.select(paths: [next], scroll: true) }
            }
        case "share":
            let sel = pane.selectedItems
            guard !sel.isEmpty else { return beep() }
            showSharePicker(sel, in: pane)
        case "cloudDownload", "cloudRemoveDownload":
            // Read-only mode (FILEE_READONLY=1): nothing on disk changes, a download or an eviction neither.
            if OperationCenter.shared.readOnly {
                showMessage("Read-only mode (FILEE_READONLY=1): nothing was changed", error: true)
                return true
            }
            let sel = pane.selectedItems
            guard !sel.isEmpty else { return beep() }
            runCloudCommand(sel, removeDownload: id == "cloudRemoveDownload")
        case "connectServer":
            ConnectToServer.shared.show(in: self)
        case "undo":
            ops.undo { [weak self] in self?.selectInPanes($0) }
        case "redo":
            ops.redo { [weak self] in self?.selectInPanes($0) }
        case "eject":
            let sel = pane.selectedItems.first?.path ?? pane.path
            eject(sel)
        case "compress":
            let sel = pane.selectedItems.map(\.path)
            guard !sel.isEmpty else { return beep() }
            ops.compress(sel) { [weak self] zip in if let zip { self?.selectInPanes([zip]) } }
        case "extract":
            let zips = ArchiveCache.shared.sourceZip(pane.path).map { [$0] }
                ?? pane.selectedItems.filter { $0.ext == "zip" }.map(\.path)
            guard !zips.isEmpty else { return beep() }
            ops.extract(zips) { [weak self] out in self?.selectInPanes(out) }
        case "convertToJPEG":
            // Already JPEG: nothing to convert (SPEC 5.10).
            let imgs = pane.selectedItems.filter(Self.isImage).filter { !["jpg", "jpeg"].contains($0.ext) }.map(\.path)
            guard !imgs.isEmpty else { return beep() }
            ops.convertToJPEG(imgs) { [weak self] out in self?.selectInPanes(out) }
        case "createPDF":
            let imgsForPDF = pane.selectedItems.filter(Self.isImage).map(\.path)
            guard !imgsForPDF.isEmpty else { return beep() }
            ops.createPDF(from: imgsForPDF) { [weak self] pdf in if let pdf { self?.selectInPanes([pdf]) } }
        case "copyPath": copyText(pane.selectedOrFolder.map { ArchiveCache.shared.displayPath($0.path) }.joined(separator: "\n"), what: "path")
        case "copyTildePath": copyText(pane.selectedOrFolder.map { ArchiveCache.shared.displayPath($0.path).abbreviatingHome }.joined(separator: "\n"), what: "path")
        case "copyName": copyText(pane.selectedOrFolder.map(\.name).joined(separator: "\n"), what: "name")
        case "copyMarkdownLink":
            copyText(pane.selectedOrFolder.map { "[\($0.name)](\(URL(fileURLWithPath: ArchiveCache.shared.displayPath($0.path)).absoluteString))" }.joined(separator: "\n"), what: "link")
        case "revealInFinder":
            let paths = pane.selectedItems.map(\.path)
            revealInFinder(paths.isEmpty ? [pane.path] : paths)
        case "terminalHere": openTerminal(at: pane.selectedItems.first(where: \.isFolder)?.path ?? pane.targetFolder)
        case "makeSymlink":
            let sel = pane.selectedItems.map(\.path)
            guard !sel.isEmpty else { return beep() }
            ops.makeSymlinks(sel, in: pane.targetFolder)
        case "selectAll":
            pane.focusContent()
            NSApp.sendAction(#selector(NSResponder.selectAll(_:)), to: pane.fileView.focusTarget, from: nil)
        case "comparePanes": toggleCompare()
        case "nextDifference", "previousDifference":
            guard canRun(id), let compare else { return beep() }
            compare.step(forward: id == "nextDifference")
        case "compareSelectDifferences":
            guard compare != nil else { return beep() }
            compareSelectDifferences(in: pane)
        case "compareDifferencesOnly":
            guard let c = compare else { return beep() }
            setCompareDifferencesOnly(!c.differencesOnly)
        case "selectPattern":
            guard !pane.folderModel.visible.isEmpty else { return beep() }
            SelectPatternSheet.show(in: self, pane: pane)
        case "invertSelection":
            guard !pane.folderModel.visible.isEmpty else { return beep() }
            pane.invertSelection()
        case "stackAdd":
            let sel = pane.selectedItems.map(\.path)
            guard !sel.isEmpty else { return beep() }
            AppDelegate.shared.addToStack(sel)
            showMessage("Drop Stack: \(Format.items(AppDelegate.shared.state.dropStack.count))")
        case "stackCopyHere", "stackMoveHere":
            let stack = AppDelegate.shared.state.dropStack.filter { FileManager.default.fileExists(atPath: $0) }
            guard !stack.isEmpty else { return beep() }
            let mode: Transfer.Mode = id == "stackCopyHere" ? .copy : .move
            ops.transfer(mode, stack, into: pane.targetFolder) { [weak self] r in
                // Only what left its place: an item skipped, refused or cancelled stays in the stack.
                if mode == .move { AppDelegate.shared.removeFromStack(stack.filter { !FileManager.default.fileExists(atPath: $0) }) }
                self?.selectInPanes(r)
            }
        case "stackClear": AppDelegate.shared.clearStack()
        case "cancelOperation":
            for p in panes { stopSizing(p.folderModel) }
            ops.cancelAll()
        case "openSettings": AppDelegate.shared.showSettingsWindow()
        case "editSettingsFile": AppDelegate.shared.openConfig(AppDelegate.shared.config.settingsURL)
        case "keyboardShortcuts": KeyboardShortcutsWindowController.shared.show()
        case "openKeybindings": AppDelegate.shared.openConfig(AppDelegate.shared.config.keybindingsURL)
        case "customActions": SettingsWindowController.shared.show(setting: "actionsFile")
        case "openActions": AppDelegate.shared.openConfig(AppDelegate.shared.config.actionsURL)
        case "showMemory": showMessage("Memory footprint: \(Format.size(Int64(AppDelegate.memoryFootprint())))")
        case "newWindow": AppDelegate.shared.newWindow()
        // Workspaces (SPEC 3.7): Window > Workspaces, the sidebar's Workspaces, the palette, Settings > Window > Workspaces.
        case "saveWorkspace": askWorkspaceName()
        case "updateWorkspace":
            guard let name = AppDelegate.shared.state.currentWorkspace else { return beep() }
            saveWorkspace(named: name)
        case "openWorkspace":
            guard let a = args else { return false }
            openWorkspace(named: a)
        case "manageWorkspaces": SettingsWindowController.shared.show(setting: "workspaces")
        case "expand": return pane.fileView.expandSelected(true)
        case "collapse": return pane.fileView.expandSelected(false)
        case "expandAll": return pane.fileView.expandAll(true)
        case "collapseAll": return pane.fileView.expandAll(false)
        default:
            if id.hasPrefix("action:"), let name = args ?? Optional(String(id.dropFirst(7))) {
                ActionRunner.shared.run(named: name, in: self)
            } else if id.hasPrefix("quick.") {
                return performQuickAction(id, args: args)
            } else {
                return false
            }
        }
        return true
    }

    @discardableResult
    private func beep() -> Bool {
        NSSound.beep()
        return true
    }

    /// A command whose Settings switch is off: the message says where the switch is and opens it.
    func turnedOff(_ text: String, setting: String) -> Bool {
        showMessage(text, setting: setting)
        return true
    }

    /// A message about a setting: where it is in Settings, and a button that opens it there (item 76).
    func showMessage(_ text: String, setting: String) {
        qaLastMessage = text
        toast.show(text, detail: SettingsCatalog.path(setting).map { "Settings > \($0)" }, action: "Open Settings") {
            SettingsWindowController.shared.show(setting: setting)
        }
        refreshCommandBar()
    }

    /// The share popover (AirDrop, Mail, Messages…) under the first selected item, else in the middle of the pane.
    private func showSharePicker(_ items: [FileItem], in pane: PaneController) {
        guard let content = window?.contentView else { return }
        var rect = pane.fileView.root.convert(pane.fileView.root.bounds, to: content)
        if let screen = pane.fileView.screenFrame(of: items[0].path), let w = window {
            let inWindow = w.convertFromScreen(screen)
            rect = content.convert(inWindow, from: nil)
        } else {
            rect = NSRect(x: rect.midX - 1, y: rect.midY - 1, width: 2, height: 2)
        }
        ShareMenu.show(items.map(\.url), relativeTo: rect, of: content)
    }

    /// Moves the divider between the panes. A drag saves once, at mouse up.
    func setPaneSplit(_ ratio: Double, save: Bool = true) {
        let r = PaneSplit.clamp(ratio)
        guard r != paneSplit else { return }
        paneSplit = r
        layoutAll()
        if save { stateChanged() }
    }

    /// The sidebar's width, as a drag of its edge sets it (Settings > Window).
    func setSidebarWidth(_ width: CGFloat) {
        let w = min(Self.sidebarWidths.upperBound, max(Self.sidebarWidths.lowerBound, width.rounded()))
        guard w != sidebarWidth else { return }
        sidebarWidth = w
        layoutAll()
        stateChanged()
    }

    /// A workspace's layout (SPEC 3.7): panes, divider, sidebar and preview, through the same paths as their commands.
    func applyWorkspaceLayout(_ ws: Workspace) {
        if dualPane != ws.dualPane { setDual(ws.dualPane) }
        setSidebar(shown: ws.sidebarVisible)
        setSidebarWidth(CGFloat(ws.sidebarWidth))
        if previewVisible != ws.previewVisible { _ = perform("togglePreview") }
        paneSplit = PaneSplit.clamp(ws.paneSplit)
        layoutAll()
        stateChanged()
    }

    /// Invisible files, in both panes: ⇧⌘I for this window, settings.json's `showHidden` when it changes.
    func setShowHidden(_ on: Bool) {
        guard on != showHidden else { return }
        showHidden = on
        for p in panes {
            p.folderModel.showHidden = on
            // A search left invisible files out of its results: it runs again.
            if p.folderModel.isSearch { p.folderModel.refresh() } else { p.folderModel.resort() }
        }
        refreshCommandBar()
    }

    /// The pane that isn't active, brought on screen first when only 1 shows.
    func showOtherPane() -> PaneController {
        if !dualPane { setDual(true) }
        return otherPane
    }

    func setDual(_ dual: Bool) {
        // Compare Panes needs both panes on screen.
        if !dual { endCompare() }
        dualPane = dual
        layoutAll()
        for p in panes { p.activeChanged() }
        refreshSpine()
        activePane.focusContent()
        stateChanged()
    }

    /// After an operation: select the results in every pane that shows their folder.
    func selectInPanes(_ paths: [String]) {
        guard let first = paths.first else { return }
        let folder = canonicalFolder((first as NSString).deletingLastPathComponent)
        for p in panes where p.path == folder || p.targetFolder == folder {
            p.folderModel.load(sync: true)
            p.fileView.select(paths: paths, scroll: true)
        }
    }

    func nextSelection(after items: [FileItem], in pane: PaneController) -> String? {
        let visible = pane.folderModel.visible
        let gone = Set(items.map(\.path))
        guard let last = visible.lastIndex(where: { gone.contains($0.path) }) else { return nil }
        if let after = visible[(last + 1)...].first(where: { !gone.contains($0.path) }) { return after.path }
        return visible[..<last].last(where: { !gone.contains($0.path) })?.path
    }

    /// A new item that may have been copied from another disk: named at once, or only selected when it took a while (the
    /// person is typing or browsing somewhere else by then).
    private func showNew(_ path: String, late: Bool, in pane: PaneController?) {
        if late { selectInPanes([path]) } else if let pane { selectAndRename(path, in: pane) }
    }

    private func selectAndRename(_ path: String, in pane: PaneController) {
        pane.folderModel.load(sync: true)
        pane.fileView.select(paths: [path], scroll: true)
        pane.focusContent()
        DispatchQueue.main.async {
            if !pane.fileView.beginInlineRename(), let item = pane.selectedItems.first { self.renamePrompt(item, pane: pane) }
        }
    }

    func rename(_ item: FileItem, to name: String, in pane: PaneController) {
        if let target = OperationCenter.shared.rename(item.path, to: name) {
            pane.folderModel.load(sync: true)
            pane.fileView.select(paths: [target], scroll: true)
        }
    }

    /// Rename for views with no inline editor (columns, thumbnails).
    func renamePrompt(_ item: FileItem, pane: PaneController) {
        let alert = NSAlert()
        alert.messageText = "Rename “\(item.name)”"
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.stringValue = item.name
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        DispatchQueue.main.async {
            field.currentEditor()?.selectedRange = NSRange(location: 0, length: ((item.isFolder ? item.name : item.stem) as NSString).length)
        }
        guard let window else { return }
        alert.beginSheetModal(for: window) { [weak self] r in
            guard r == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty, name != item.name { self?.rename(item, to: name, in: pane) }
        }
    }

    /// The title bar's copy button: the active pane's full path.
    func copyFolderPath(of pane: PaneController) {
        copyText(ArchiveCache.shared.displayPath(pane.path), what: "path")
    }

    private func copyText(_ text: String, what: String) {
        guard !text.isEmpty else { return }
        Clipboard.board.clearContents()
        Clipboard.board.setString(text, forType: .string)
        let lines = text.split(separator: "\n").map(String.init)
        let more = lines.count > 1 ? "  (+\((lines.count - 1).formatted()) more)" : ""
        showMessage("📋 Copied \(lines.count == 1 ? what : Count.of(lines.count, what, what + "s"))", detail: (lines.first ?? "") + more)
    }

    func openTerminal(at folder: String) {
        guard !OperationCenter.shared.refuseIfReadOnly([folder]) else { return }
        let app = Theme.settings.terminalApp
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app == "Ghostty" ? "com.mitchellh.ghostty" : app)
            ?? NSWorkspace.shared.fullPath(forApplication: app).map({ URL(fileURLWithPath: $0) }) else {
            showMessage("❌ \(app) not found", error: true)
            return
        }
        let cfg = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([URL(fileURLWithPath: folder)], withApplicationAt: url, configuration: cfg)
    }

    /// The Open With command (palette, menu bar): the same list as the context menu's submenu, at the first file's row.
    private func openWith() {
        let files = activePane.selectedItems.filter { !$0.isFolder }
        guard let first = files.first, let window, let content = window.contentView else { return }
        let menu = OpenWithMenu(files: files.map(\.url), browser: self)
        menu.menuNeedsUpdate(menu)
        var at = NSPoint(x: 200, y: content.bounds.midY)
        if let frame = activePane.fileView.screenFrame(of: first.path) {
            at = content.convert(window.convertPoint(fromScreen: NSPoint(x: frame.maxX, y: frame.minY)), from: nil)
        }
        // With an item to position, AppKit keeps the menu on screen next to the row.
        menu.popUp(positioning: menu.items.first, at: at, in: content)
    }

    private func newFromTemplate(ext: String, baseName: String) {
        guard let template = Self.blank(ext) else {
            showMessage("❌ Template for .\(ext) not found", error: true)
            return
        }
        let pane = activePane
        if let p = OperationCenter.shared.newFromTemplate(template, baseName: baseName, ext: ext, in: newItemFolder) {
            selectAndRename(p, in: pane)
        }
    }

    /// Other… in Open With: any app, chosen in /Applications.
    func openWithOtherApp(_ files: [URL]) {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = "Open"
        panel.message = "Open \(files.count == 1 ? "“\(files[0].lastPathComponent)”" : Format.items(files.count)) with:"
        guard let window else { return }
        panel.beginSheetModal(for: window) { r in
            guard r == .OK, let app = panel.url else { return }
            guard let files = ArchiveUI.externalURLs(files.map(\.path), window: self) else { return }
            if !QAHarness.isRunning { NSWorkspace.shared.open(files, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) }
        }
    }

    /// ⇧⌘F: adds the folder to Favourites, at its place in the tree, or removes it when it's there.
    func toggleFavourite(_ path: String) {
        guard !OperationCenter.shared.refuseIfReadOnly([path]) else { return }
        let name = path == "/" ? "/" : (path as NSString).lastPathComponent
        if Theme.settings.favourites.contains(where: { $0.path.expandingHome == path }) {
            AppDelegate.shared.removeFavourite(path)
            showMessage("✖︎ Removed “\(name)” from Favourites", detail: path.abbreviatingHome)
        } else {
            AppDelegate.shared.addFavourites([path])
            showMessage("⭐ Added “\(name)” to Favourites", detail: path.abbreviatingHome)
            sidebar.reveal(path)
        }
    }

    /// ⌥⌘S (Favourites) and ⇧⌥⌘S (Volumes): the keyboard moves to the sidebar. ↑↓ move, ←→ fold, ↩ opens, Esc comes back.
    func focusSidebar(section: Int) {
        if sidebarFold.shape != .open { openSidebar() }
        sidebar.focus(section: section, current: activePane.path)
    }

    func eject(_ path: String) {
        let url = URL(fileURLWithPath: path)
        let volume = (try? url.resourceValues(forKeys: [.volumeURLKey]))?.volume ?? url
        guard volume.path != "/" else {
            showMessage("The startup disk can't be ejected", error: true)
            return
        }
        // A copy or move on the volume asks first: wait for it, or cancel it cleanly (SPEC 5.6).
        OperationCenter.shared.whenSafeToEject(volume.path, name: volume.lastPathComponent) { [weak self] in self?.unmount(volume) }
    }

    /// Panes on the volume go home. Only those: "/Volumes/Work2" isn't on "/Volumes/Work".
    func leave(_ volume: String) {
        for p in panes where p.path == volume || p.path.hasPrefix(volume + "/") { p.navigate(to: NSHomeDirectory()) }
    }

    private func unmount(_ volume: URL) {
        // Panes on the volume move home first, so they don't hold it open.
        leave(volume.path)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var err: Error?
            do { try NSWorkspace.shared.unmountAndEjectDevice(at: volume) } catch { err = error }
            DispatchQueue.main.async {
                if let err { self?.showMessage("❌ Eject: \(err.localizedDescription)", error: true) } else { self?.showMessage("⏏ Ejected \(volume.lastPathComponent)") }
                self?.sidebar.reload()
            }
        }
    }

    private func emptyTrash() {
        let alert = NSAlert()
        alert.messageText = "Empty the Trash?"
        alert.informativeText = "The items in the Trash are deleted for good. This can't be undone."
        alert.addButton(withTitle: "Empty Trash")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard let window else { return }
        alert.beginSheetModal(for: window) { [weak self] r in
            guard r == .alertFirstButtonReturn else { return }
            var error: NSDictionary?
            NSAppleScript(source: "tell application \"Finder\" to empty trash")?.executeAndReturnError(&error)
            if let error { self?.showMessage("❌ Empty Trash: \(error[NSAppleScript.errorMessage] ?? "failed")", error: true) } else { self?.showMessage("🗑 Trash emptied") }
        }
    }

    /// Asks Finder itself: NSWorkspace's activateFileViewerSelecting goes to the file viewer set in NSFileViewer,
    /// which can be Filee (SPEC 5.5).
    func revealInFinder(_ paths: [String]) {
        guard !OperationCenter.shared.refuseIfReadOnly(paths) else { return }
        let items = paths.map { "POSIX file \"\($0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\"" }
        LiveState.recordNow(action: "revealInFinder")
        let source = "tell application \"Finder\"\nreveal {\(items.joined(separator: ", "))}\nactivate\nend tell"
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error { showMessage("❌ Reveal in Finder: \(error[NSAppleScript.errorMessage] ?? "failed")", error: true) }
    }

    /// Works out the size of the selected folders, or of all of them. The same command again stops it, and so does
    /// leaving the folder or closing its tab (`FolderModel.sizing`).
    private func calculateFolderSizes(_ pane: PaneController) {
        let model = pane.folderModel
        if stopSizing(model) { return showMessage("Stopped calculating folder sizes") }
        let folders = (pane.selectedItems.filter(\.isFolder).isEmpty ? model.visible : pane.selectedItems).filter { $0.kind == .directory }
        guard !folders.isEmpty else { return beepVoid() }
        showMessage("Calculating \(Format.items(folders.count))…", detail: "Calculate Folder Sizes again stops it")
        let token = CancelToken()
        model.sizing = token
        let pause = FolderModel.qaPauseBeforeSize
        DispatchQueue.global(qos: .utility).async { [weak self, weak model] in
            for f in folders {
                if pause > 0 { Thread.sleep(forTimeInterval: pause) }
                if token.isCancelled { return }
                let size = DirectoryLister.totalSize(f.path) { token.isCancelled }.bytes
                DispatchQueue.main.async {
                    // Half a folder's size is no size.
                    guard let model, !token.isCancelled else { return }
                    model.folderSizes[f.path] = size
                    model.resort()
                }
            }
            DispatchQueue.main.async {
                guard let model, !token.isCancelled else { return }
                model.sizing = nil
                self?.showMessage("✅ Folder sizes calculated")
            }
        }
    }

    /// Stops a folder's sizes, if they're being calculated.
    @discardableResult
    private func stopSizing(_ model: FolderModel) -> Bool {
        guard let token = model.sizing else { return false }
        token.cancel()
        model.sizing = nil
        return true
    }

    private func beepVoid() { NSSound.beep() }

    // MARK: Drops and the pasteboard

    func drop(urls: [URL], into folder: String, copy: Bool) -> Bool {
        let paths = urls.map(\.path).filter { $0 != folder }
        guard !paths.isEmpty, !OperationCenter.shared.refuseIfReadOnly([folder]) else { return false }
        OperationCenter.shared.transfer(copy ? .copy : .move, paths, into: folder) { [weak self] r in self?.selectInPanes(r) }
        return true
    }

    /// After a cut or a paste: the panes draw cut items faded, the status bar shows what waits.
    private func cutChanged() {
        for w in AppDelegate.shared.windows {
            for p in w.panes { p.styleChanged() }
            w.updateClipboardChip()
        }
    }

    /// The clipboard holds something new: an empty folder's Paste button shows or counts again, in every window.
    func clipboardChanged() {
        for w in AppDelegate.shared.windows { for p in w.panes { p.clipboardChanged() } }
    }

    /// "2 items cut · Paste moves them" in the status bar, with a ✕ that cancels the cut.
    func updateClipboardChip() {
        let n = CutState.validCount
        statusBar.setCut(n == 0 ? nil : "✂︎ \(Format.items(n)) cut · Paste moves them")
    }

    @objc func copy(_ sender: Any?) {
        let items = activePane.selectedItems
        guard !items.isEmpty else { return }
        writeToPasteboard(items)
        let hadCut = !CutState.paths.isEmpty
        CutState.clear()
        if hadCut { cutChanged() } else { clipboardChanged() }
        showMessage("Copied \(Format.items(items.count)) · ⌘F pastes")
    }

    @objc func cut(_ sender: Any?) {
        let items = activePane.selectedItems
        guard !items.isEmpty, !OperationCenter.shared.refuseIfReadOnly(items.map(\.path)) else { return }
        writeToPasteboard(items)
        CutState.set(items.map(\.path), changeCount: Clipboard.board.changeCount)
        cutChanged()
        showMessage("Cut \(Format.items(items.count)) · ⌘F moves them here")
    }

    private func writeToPasteboard(_ items: [FileItem]) {
        let pb = Clipboard.board
        pb.clearContents()
        pb.writeObjects(items.map { $0.url as NSURL })
        // Paths as text too, for other apps (terminal, editors).
        pb.addTypes([.string], owner: nil)
        pb.setString(items.map { ArchiveCache.shared.displayPath($0.path) }.joined(separator: "\n"), forType: .string)
    }

    @objc func paste(_ sender: Any?) {
        let pb = Clipboard.board
        let urls = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let target = activePane.targetFolder
        if !urls.isEmpty {
            // Refused before the cut is used up: it can still be pasted elsewhere.
            guard !OperationCenter.shared.refuseIfReadOnly([target]) else { return }
            let move = CutState.matches(urls.map(\.path), changeCount: pb.changeCount)
            OperationCenter.shared.transfer(move ? .move : .copy, urls.map(\.path), into: target) { [weak self] r in self?.selectInPanes(r) }
            if move {
                CutState.clear()
                cutChanged()
            }
            return
        }
        // Text that is a path: go there.
        if let s = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), s.hasPrefix("/") || s.hasPrefix("~") {
            let full = s.expandingHome
            if FileManager.default.fileExists(atPath: full) {
                var isDir: ObjCBool = false
                FileManager.default.fileExists(atPath: full, isDirectory: &isDir)
                if isDir.boolValue { activePane.navigate(to: full) } else { activePane.navigate(to: (full as NSString).deletingLastPathComponent, select: [full]) }
                return
            }
        }
        NSSound.beep()
    }

    /// Paste's minimal variant for "right-clicked this 1 folder specifically": same clipboard reading
    /// and cut/copy move-vs-copy detection as `paste(_:)`, but the destination is the given folder, not
    /// `activePane.targetFolder`. Deliberately doesn't carry over `paste(_:)`'s path-text-navigation
    /// fallback — that's a convenience for "nothing to paste" in the pane's own context, not something
    /// a Paste on a specific folder needs.
    private func pasteInto(_ folder: String) {
        let pb = Clipboard.board
        let urls = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else { return NSSound.beep() }
        guard !OperationCenter.shared.refuseIfReadOnly([folder]) else { return }
        let move = CutState.matches(urls.map(\.path), changeCount: pb.changeCount)
        OperationCenter.shared.transfer(move ? .move : .copy, urls.map(\.path), into: folder) { [weak self] r in self?.selectInPanes(r) }
        if move {
            CutState.clear()
            cutChanged()
        }
    }

    @objc override func selectAll(_ sender: Any?) {
        perform("selectAll")
    }

    @objc func cancelCutClicked(_ sender: Any?) { perform("cancelCut") }
    @objc func toggleThemeClicked(_ sender: Any?) { perform("toggleTheme") }

    @objc func runCommand(_ sender: NSMenuItem) {
        guard let info = sender.representedObject as? [String] else { return }
        perform(info[0], args: info.count > 1 ? info[1] : nil)
    }

    // MARK: Command state

    /// The allowlist applies to the pane and its target folder; OperationCenter checks every path again.
    func archiveRefusal(for id: String, args: String? = nil) -> String? {
        let cache = ArchiveCache.shared
        if ["copyToOther", "moveToOther"].contains(id), dualPane,
           cache.isInside(otherPane.targetFolder) { return otherPane.targetFolder }
        guard !ArchiveRules.allows(id) else { return nil }
        // A sidebar or tab menu names its own folder.
        if id == "toggleFavouritePath", let args { return cache.isInside(args) ? args : nil }
        // The selection is in one of these 2 folders. Asked for every button at each change of the selection, so the paths
        // alone are compared: following links here would wait for a slow drive.
        return [activePane.path, activePane.targetFolder].first { cache.isInside($0) }
    }

    /// Whether a command can run now: the command bar greys out the ones that can't (and the menus, later).
    func canRun(_ id: String) -> Bool {
        guard panes.count == 2, archiveRefusal(for: id) == nil else { return false }
        // Called once per command bar button: building 50,000 selected items for each cost a pass apiece.
        let hasSelection = activePane.hasSelection
        switch id {
        case "openArchive": return hasSelection && activePane.selectedItems.contains { $0.ext == "zip" && !$0.isFolder }
        case "cut", "copy", "rename", "batchRename", "trash", "duplicate", "quickLook", "compress", "stackAdd", "copyToOther", "moveToOther":
            return hasSelection
        case "deleteNow": return hasSelection && Theme.settings.deleteImmediately
        case "share": return hasSelection
        case "connectServer": return true
        case "cloudDownload", "cloudRemoveDownload":
            // Only where cloud items can be: a cloud folder, search results (anywhere), or a cloud folder's items
            // selected in an expanded row or a deeper column of a local folder.
            let p = activePane
            guard hasSelection else { return false }
            let src = CloudStatusCache.shared.source
            if p.folderModel.isSearch || src.isCloudFolder(p.path) { return true }
            return p.tab.view != .thumbnails && p.selectedItems.contains { src.isCloudFolder($0.parent) }
        case "hideItems", "showItems":
            return hasSelection && FileOps.hideChoice(activePane.selectedItems)?.hide == (id == "hideItems")
        case "editTags", "editComment", "editDefaultApp", "editPermissions": return hasSelection
        case "pasteHere": return Self.clipboardHasPaste
        case "pasteIntoFolder": return Clipboard.board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        case "cutEmpty", "copyEmpty": return false
        case "undo": return !OperationCenter.shared.undoStack.undo.isEmpty
        case "redo": return !OperationCenter.shared.undoStack.redo.isEmpty
        case "back": return !activePane.tab.back.isEmpty
        case "forward": return !activePane.tab.forward.isEmpty
        case "up": return activePane.path != "/" || activePane.folderModel.isSearch
        case "showInFolder": return hasSelection && activePane.folderModel.isSearch
        case "stackCopyHere", "stackMoveHere", "stackClear": return !AppDelegate.shared.state.dropStack.isEmpty
        case "pauseAllTransfers": return OperationCenter.shared.jobs.contains { $0.state != .paused }
        case "resumeAllTransfers": return OperationCenter.shared.jobs.contains { $0.state == .paused }
        case "transferHistory": return true
        case "updateWorkspace": return AppDelegate.shared.currentWorkspace != nil
        case "findDuplicates":
            return !activePane.folderModel.isSearch || (activePane.selectedItems.count == 1 && activePane.selectedItems[0].isFolder)
        case "selectPattern", "invertSelection": return !activePane.folderModel.visible.isEmpty
        // On: it can always be ended. Off: 2 folders (a single pane turns dual), not search results.
        case "comparePanes":
            return compare != nil || !panes.contains { $0.folderModel.isSearch }
        case "compareSelectDifferences":
            guard let c = compare, c.note == nil else { return false }
            return c.result.counts(activePaneIndex).differences > 0
        case "nextDifference", "previousDifference":
            guard let c = compare, c.note == nil, dualPane else { return false }
            return !c.maps[activePaneIndex].differences.isEmpty
        case "compareDifferencesOnly": return compare != nil
        case "groupBy": return activePane.tab.view == .list
        case "sortReset": return !activePane.folderModel.isSearch && activePane.sortSource == .own
        case "sortUseAsDefault":
            return Theme.settings.defaultSort != activePane.folderModel.sort
        case "collapseGroups": return (activePane.fileView as? ListView)?.canCollapseAll ?? false
        case "expandGroups": return (activePane.fileView as? ListView)?.hasFoldedGroups ?? false
        default: return true
        }
    }

    func canRun(_ id: String, args: String?) -> Bool {
        guard panes.count == 2 else { return false }
        guard id == "thenSort", let a = args else { return canRun(id) }
        let order = activePane.folderModel.sort
        if a == "none" { return true }
        if a == "ascending" || a == "descending" { return order.then != nil }
        if let key = SortKey(rawValue: a) { return key != order.key }
        return false
    }

    /// Files on the clipboard, or a path as text (Paste then goes there).
    static var clipboardHasPaste: Bool {
        let pb = Clipboard.board
        if pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) { return true }
        guard let s = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return s.hasPrefix("/") || s.hasPrefix("~")
    }

    /// On/off state of a toggle button.
    func isOn(_ id: String) -> Bool {
        switch id {
        case "viewList": return activePane.tab.view == .list
        case "viewColumns": return activePane.tab.view == .columns
        case "viewThumbnails": return activePane.tab.view == .thumbnails
        case "viewSizes": return activePane.tab.view == .sizes
        case "toggleHidden": return showHidden
        case "toggleDualPane": return dualPane
        case "toggleSidebar": return sidebarFold.shape == .open
        case "toggleToolbar": return toolbarVisible
        case "toggleToolbarLabels": return Theme.settings.toolbarLabels
        case "togglePathBar": return pathBarVisible
        case "toggleTransfers": return transfersVisible
        case "togglePreview": return previewVisible
        case "toggleFilter": return activePane.filterOn
        case "comparePanes": return compare != nil
        case "compareDifferencesOnly": return compare?.differencesOnly ?? false
        default: return false
        }
    }

    func refreshCommandBar() {
        refreshSpine()
        guard panes.count == 2, toolbarVisible else { return }
        topBar.update(canRun: canRun, isOn: isOn)
        // Where the files go. In Columns view that's the folder in focus, not always the pane's own folder.
        let name = Self.folderName(activePane.targetFolder)
        topBar.setTip("pasteHere", "Paste into “\(name)” (⌘F)")
        topBar.setTip("copyToOther", transferTip("copyToOther"))
        topBar.setTip("moveToOther", transferTip("moveToOther"))
        let types = activePane.folderModel.types
        topBar.setMenuTitle("typeMenu", types == .all ? "Type" : types.title, highlighted: types != .all)
        topBar.setTip("newMenu", "New folder or file in “\(name)”")
        topBar.showFilter(activePane.folderModel.query)
    }

    private static func folderName(_ path: String) -> String { path == "/" ? "Macintosh HD" : (path as NSString).lastPathComponent.singleLine }

    /// "Copy to “Backup” in the other pane (F5)": the tooltip of Copy and Move to Other, in the top bar and on the Spine.
    func transferTip(_ id: String) -> String {
        let (verb, key) = id == "moveToOther" ? ("Move", "F6") : ("Copy", "F5")
        let place = dualPane ? "“\(Self.folderName(otherPane.targetFolder))” in the other pane" : "a folder…"
        return Keymap.shared.tip("\(verb) to \(place) (\(key))", id)
    }

    /// Dates and sizes start with the newest or largest first, names and kinds A to Z (as Finder does).
    /// "Kind, Ascending, then Date Modified, Descending": a toast's words for a pane's sort.
    static func sortWords(_ m: FolderModel) -> String {
        func part(_ key: SortKey, _ asc: Bool) -> String {
            (sortTitles.first { $0.0 == key }?.1 ?? key.rawValue) + (asc ? ", Ascending" : ", Descending")
        }
        let first = part(m.sort.key, m.sort.ascending)
        guard let then = m.sort.then else { return first }
        return first + ", then " + part(then.key, then.ascending)
    }

    /// Then Sort By's menu: the Sort ▾ button's submenu and the empty area's right-click menu.
    func thenSortMenu() -> NSMenu {
        let menu = NSMenu(title: "Then Sort By")
        menu.autoenablesItems = false
        let order = activePane.folderModel.sort
        func add(_ title: String, _ arg: String, checked: Bool) {
            let it = NSMenuItem(title: title, action: #selector(runCommand(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = ["thenSort", arg]
            it.state = checked ? .on : .off
            it.isEnabled = canRun("thenSort", args: arg)
            menu.addItem(it)
        }
        add("None", "none", checked: order.then == nil)
        menu.addItem(.separator())
        for (key, title) in Self.sortTitles {
            add(title, key.rawValue, checked: order.then?.key == key)
        }
        menu.addItem(.separator())
        for (dir, title) in [("ascending", "Ascending"), ("descending", "Descending")] {
            add(title, dir, checked: order.then?.ascending == (dir == "ascending"))
        }
        return menu
    }

    /// Group By's menu (roadmap item 15): View > Group By, the Sort ▾ button, the right-click menus. Only the list
    /// view draws groups: elsewhere the items are greyed.
    func groupByMenu() -> NSMenu {
        let menu = NSMenu(title: "Group By")
        menu.autoenablesItems = false
        let current = activePane.folderModel.groupBy
        let list = activePane.tab.view == .list
        for g in GroupBy.allCases {
            let it = NSMenuItem(title: g.title, action: #selector(runCommand(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = ["groupBy", g.rawValue]
            it.state = g == current ? .on : .off
            it.isEnabled = list
            menu.addItem(it)
            if g == .none { menu.addItem(.separator()) }
        }
        menu.addItem(.separator())
        for (title, id) in [("Collapse All Groups", "collapseGroups"), ("Expand All Groups", "expandGroups")] {
            let it = NSMenuItem(title: title, action: #selector(runCommand(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = [id]
            it.isEnabled = canRun(id)
            menu.addItem(it)
        }
        return menu
    }

    static let sortTitles: [(SortKey, String)] = [
        (.name, "Name"), (.kind, "Kind"), (.ext, "Extension"), (.size, "Size"), (.modified, "Date Modified"),
        (.added, "Date Added"), (.created, "Date Created"), (.items, "Item Count"),
    ]

    /// The menus of the top bar's menu buttons.
    func commandBarMenu(_ id: String) -> NSMenu? {
        switch id {
        case "newMenu": return newSubmenu(for: activePane)
        case "stackMenu":
            // The drop stack from the top bar: the same commands as the sidebar's Drop Stack and the menus.
            let menu = NSMenu()
            menu.autoenablesItems = false
            for (title, cmd) in [("Add Selection to Drop Stack", "stackAdd"), ("Copy Drop Stack Here", "stackCopyHere"),
                                 ("Move Drop Stack Here", "stackMoveHere"), ("Clear Drop Stack", "stackClear")] {
                let it = NSMenuItem(title: title, action: #selector(runCommand(_:)), keyEquivalent: "")
                it.target = self
                it.representedObject = [cmd]
                it.isEnabled = canRun(cmd)
                if let b = Keymap.shared.binding(for: cmd, args: nil) { AppDelegate.showKey(b, on: it) }
                menu.addItem(it)
                if cmd == "stackAdd" { menu.addItem(.separator()) }
            }
            return menu
        case "typeMenu":
            // The type filter by name: the same families as the icons right of the tabs, reachable at any pane width.
            let menu = NSMenu()
            let current = activePane.folderModel.types
            for f in FileTypeFilter.allCases {
                let it = NSMenuItem(title: f == .all ? "All Files" : f.title, action: #selector(runCommand(_:)), keyEquivalent: "")
                it.target = self
                it.representedObject = ["typeFilter", f.rawValue]
                it.state = f == current ? .on : .off
                menu.addItem(it)
                if f == .all { menu.addItem(.separator()) }
            }
            return menu
        case "sortMenu": return sortMenu(withGroupBy: true)
        default: return nil
        }
    }

    /// Sort By's menu. The Sort ▾ button also holds Group By, which the empty area's right-click menu shows by itself.
    private func sortMenu(withGroupBy: Bool) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let m = activePane.folderModel
        for (key, title) in Self.sortTitles {
            let it = NSMenuItem(title: title, action: #selector(runCommand(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = ["sort", key.rawValue]
            it.state = m.sortKey == key ? .on : .off
            menu.addItem(it)
        }
        menu.addItem(.separator())
        for (dir, title) in [("ascending", "Ascending"), ("descending", "Descending")] {
            let it = NSMenuItem(title: title, action: #selector(runCommand(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = ["sort", dir]
            it.state = m.ascending == (dir == "ascending") ? .on : .off
            menu.addItem(it)
        }
        if withGroupBy {
            menu.addItem(.separator())
            let then = NSMenuItem(title: "Then Sort By", action: nil, keyEquivalent: "")
            then.submenu = thenSortMenu()
            menu.addItem(then)
        }
        // Roadmap item 39: where this folder's sort comes from, and the 2 ways to change that.
        menu.addItem(.separator())
        let source = NSMenuItem(title: FolderSort.describe(activePane.sortSource), action: nil, keyEquivalent: "")
        source.isEnabled = false
        menu.addItem(source)
        for (title, id) in [("Reset to Default Sort", "sortReset"), ("Use as Default for All Folders", "sortUseAsDefault")] {
            let it = NSMenuItem(title: title, action: #selector(runCommand(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = [id]
            it.isEnabled = canRun(id)
            menu.addItem(it)
        }
        if withGroupBy {
            menu.addItem(.separator())
            let group = NSMenuItem(title: "Group By", action: nil, keyEquivalent: "")
            group.submenu = groupByMenu()
            menu.addItem(group)
        }
        return menu
    }

    /// The menu of a folder outside the file list: a path crumb, a tab. Explorer-style: open it anywhere, copy its path.
    /// The search box's text for 1 folder: `in:"~/Projects" `, the caret after it, ready for the words.
    static func searchPrefill(_ folder: String) -> String { "in:\"" + ArchiveCache.shared.displayPath(folder).abbreviatingHome + "\" " }

    func folderMenu(_ folder: String, in pane: PaneController) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ run: @escaping () -> Void) { menu.addItem(ClosureMenuItem(title: title, handler: run)) }
        add("Open") { [weak pane] in pane?.navigate(to: folder) }
        add("Open in New Tab") { [weak pane] in pane?.newTab(path: folder) }
        add("Open in Other Pane") { [weak self] in
            guard let self else { return }
            let other = self.panes[pane.index == 0 ? 1 : 0]
            if !self.dualPane { self.setDual(true) }
            other.navigate(to: folder)
        }
        add("Search in This Folder…") { [weak pane] in pane?.editSearch(prefill: Self.searchPrefill(folder)) }
        menu.addItem(.separator())
        add("Copy Path") { [weak self] in self?.copyText(ArchiveCache.shared.displayPath(folder), what: "path") }
        add("Copy Path with ~") { [weak self] in self?.copyText(ArchiveCache.shared.displayPath(folder).abbreviatingHome, what: "path") }
        let paste = ClosureMenuItem(title: "Paste Into Folder") { [weak self] in self?.pasteInto(folder) }
        paste.isEnabled = canRun("pasteIntoFolder")
        menu.autoenablesItems = false
        menu.addItem(paste)
        menu.addItem(.separator())
        let fav = Theme.settings.favourites.contains { $0.path.expandingHome == folder }
        add(fav ? "Remove from Favourites" : "Add to Favourites") { [weak self] in self?.toggleFavourite(folder) }
        add("Open \(Theme.settings.terminalApp) Here") { [weak self] in self?.openTerminal(at: folder) }
        add("Reveal in Finder") { [weak self] in self?.revealInFinder([folder]) }
        return MenuImages.decorate(menu)
    }

    /// "Copy to Lisbon Offsite", "Move to Lisbon Offsite": the menus' words for F5 and F6, with the folder they go to.
    func otherPaneTitle(_ id: String) -> String {
        TransferTitle.menu(move: id == "moveToOther", folder: dualPane && panes.count == 2 ? otherPane.targetFolder : nil)
    }

    /// The whole path, for 2 folders of the same name. Nil with 1 pane: the palette asks for the folder.
    var otherPaneTip: String? { dualPane && panes.count == 2 ? ArchiveCache.shared.displayPath(otherPane.targetFolder).abbreviatingHome : nil }

    // MARK: Context menu

    func contextMenu(for items: [FileItem], in pane: PaneController) -> NSMenu {
        let menu = NSMenu()
        // Items that can't run show greyed, not beeping when chosen (Explorer).
        menu.autoenablesItems = false
        func add(_ title: String, _ id: String, args: String? = nil, to target: NSMenu = menu) {
            let it = NSMenuItem(title: title, action: #selector(runCommand(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = [id] + (args.map { [$0] } ?? [])
            if let b = Keymap.shared.binding(for: id, args: args) { AppDelegate.showKey(b, on: it) }
            it.isEnabled = canRun(id)
            target.addItem(it)
        }
        func submenu(_ title: String, _ sub: NSMenu) {
            let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            it.submenu = sub
            menu.addItem(it)
        }
        if items.isEmpty {
            if ArchiveCache.shared.isInside(pane.path) { add("Extract All", "extract") }
            let newItem = NSMenuItem(title: "New", action: nil, keyEquivalent: "")
            newItem.submenu = newSubmenu(for: pane)
            menu.addItem(newItem)
            add("Cut", "cutEmpty")
            add("Copy", "copyEmpty")
            add("Paste", "pasteHere")
            add("Undo", "undo")
            menu.addItem(.separator())
            // View and sort, as on Explorer's empty-space menu.
            let view = NSMenu()
            view.autoenablesItems = false
            for (title, id) in [("List", "viewList"), ("Columns", "viewColumns"), ("Thumbnails", "viewThumbnails"), ("Size Browser", "viewSizes")] {
                add(title, id, to: view)
                view.items.last?.state = isOn(id) ? .on : .off
            }
            submenu("View", view)
            // Group By and Then Sort By are their own items just below, so not inside Sort By too.
            submenu("Sort By", sortMenu(withGroupBy: false))
            submenu("Then Sort By", thenSortMenu())
            submenu("Group By", groupByMenu())
            add(showHidden ? "Hide Invisible Files" : "Show Invisible Files", "toggleHidden")
            add("Reload", "reload")
            menu.addItem(.separator())
            add("Select All", "selectAll")
            add("Select by Pattern…", "selectPattern")
            add("Invert Selection", "invertSelection")
            // Compare Panes (SPEC 3.8): on and off, and what it offers while it's on.
            let compare = NSMenu()
            compare.autoenablesItems = false
            add("Compare Panes", "comparePanes", to: compare)
            compare.items.last?.state = isOn("comparePanes") ? .on : .off
            add("Select Differences", "compareSelectDifferences", to: compare)
            add("Next Difference", "nextDifference", to: compare)
            add("Previous Difference", "previousDifference", to: compare)
            add("Differences Only", "compareDifferencesOnly", to: compare)
            compare.items.last?.state = isOn("compareDifferencesOnly") ? .on : .off
            submenu("Compare", compare)
            menu.addItem(.separator())
            add(pane.folderModel.isSearch ? "Change Search…" : "Search the Mac…", "searchDisk")
            if !pane.folderModel.isSearch { add("Search in This Folder…", "searchHere") }
            add("Connect to Server…", "connectServer")
            menu.addItem(.separator())
            if !AppDelegate.shared.state.dropStack.isEmpty {
                add("Copy Drop Stack Here", "stackCopyHere")
                add("Move Drop Stack Here", "stackMoveHere")
                menu.addItem(.separator())
            }
            let inFavourites = Theme.settings.favourites.contains { $0.path.expandingHome == pane.path }
            add(inFavourites ? "Remove Folder from Favourites" : "Add Folder to Favourites", "toggleFavouritePath", args: pane.path)
            add("Open \(Theme.settings.terminalApp) Here", "terminalHere")
            add("Calculate Folder Sizes", "folderSizes")
            add("Find Duplicates…", "findDuplicates", args: pane.folderModel.isSearch ? nil : pane.path)
            menu.items.last?.isEnabled = !pane.folderModel.isSearch
            add("Reveal in Finder", "revealInFinder")
            add("Get Info", "info")
            appendActions(to: menu, items: [])
            return MenuImages.decorate(menu)
        }
        if let arrival = ArrivalGlow.sharedUndoStep(for: items) {
            let title = arrival.isMove ? "Undo This Move" : "Undo This Copy"
            let undoItem = ClosureMenuItem(title: title) { [weak self] in
                guard OperationCenter.shared.undoStack.isNext(arrival.step) else { return }
                _ = self?.perform("undo")
            }
            menu.addItem(undoItem)
            menu.addItem(.separator())
        }
        if items.contains(where: { $0.ext == "zip" && !$0.isFolder }) {
            add("Open as Folder", "openArchive")
        }
        add("Open", "open")
        if pane.folderModel.isSearch { add("Show in Enclosing Folder", "showInFolder") }
        if items.count == 1, items[0].isFolder {
            // A folder opens anywhere: a new tab, the other pane, Favourites.
            add("Open in New Tab", "openInNewTab")
            add("Open in Other Pane", "openInOtherPane")
            let fav = Theme.settings.favourites.contains { $0.path.expandingHome == items[0].path }
            add(fav ? "Remove from Favourites" : "Add to Favourites", "toggleFavouritePath", args: items[0].path)
        }
        let files = items.filter { !$0.isFolder }
        if !files.isEmpty {
            let it = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
            it.submenu = OpenWithMenu(files: files.map(\.url), browser: self)
            menu.addItem(it)
        }
        add("Cut", "cut")
        add("Copy", "copy")
        if items.count == 1, items[0].isFolder {
            // Windows Explorer parity: right-clicking a folder specifically and choosing Paste pastes
            // INTO that folder, not beside it at the pane's current root (that's what "pasteHere" does,
            // and every other context — Edit menu, ⌘F, empty space, multi-selection — keeps using it).
            add("Paste", "pasteIntoFolder")
        } else {
            add("Paste", "pasteHere")
        }
        menu.addItem(.separator())
        // No New here: it makes something beside the selection, not from it. The empty area's menu and the top bar have it.
        add("Quick Look", "quickLook")
        add("Get Info", "info")
        menu.addItem(.separator())
        add(items.count == 1 ? "Rename…" : "Batch Rename…", items.count == 1 ? "rename" : "batchRename")
        let allImages = !files.isEmpty && files.count == items.count && files.allSatisfy(Self.isImage)
        add("Duplicate", "duplicate")
        // The folder they go to, by name: "Copy to Lisbon Offsite" (SPEC 5.1).
        for id in ["copyToOther", "moveToOther"] {
            add(otherPaneTitle(id), id)
            menu.items.last?.toolTip = otherPaneTip
        }
        menu.addItem(ShareMenu.item(for: items.map(\.url)))
        appendCloudItems(to: menu, items: items, add: { add($0, $1) })
        add("Add to Drop Stack", "stackAdd")
        add("New Folder with Selection", "newFolderWithSelection")

        // Hide File or Show File, whichever the selection needs (item 20).
        let choice = FileOps.hideChoice(items)
        add(choice?.title ?? "Show File", choice?.hide == true ? "hideItems" : "showItems")
        if choice == nil { menu.items.last?.toolTip = "A name that starts with a dot is always invisible: rename it to show it" }

        let copyAsMenu = NSMenu()
        add("Copy Path", "copyPath", to: copyAsMenu)
        add("Copy Path with ~", "copyTildePath", to: copyAsMenu)
        add("Copy Name", "copyName", to: copyAsMenu)
        let copyAsItem = NSMenuItem(title: "Copy As", action: nil, keyEquivalent: "")
        copyAsItem.submenu = copyAsMenu
        menu.addItem(copyAsItem)

        let namingMenu = NSMenu()
        add("Add Today's Date (YYMMDD-)", "prefixToday", to: namingMenu)
        add("Slugify Names", "slugifyNames", to: namingMenu)
        let namingItem = NSMenuItem(title: "Naming", action: nil, keyEquivalent: "")
        namingItem.submenu = namingMenu
        menu.addItem(namingItem)
        menu.addItem(.separator())

        // Quick Actions (SPEC 5.10): only the ones that work on every selected item, by file type.
        if let quick = quickActionsItem(for: items) { menu.addItem(quick) }
        let toolsMenu = NSMenu()
        if items.count == 1, items[0].isFolder { add("Find Duplicates…", "findDuplicates", args: items[0].path, to: toolsMenu) }
        if allImages && !Theme.settings.quickActions {
            add("Convert to JPEG" + (files.count > 1 ? " (\(files.count) files)" : ""), "convertToJPEG", to: toolsMenu)
            add("Create PDF from Selection", "createPDF", to: toolsMenu)
        }
        add("Compress to Zip", "compress", to: toolsMenu)
        if items.contains(where: { $0.ext == "zip" }) { add("Extract Here", "extract", to: toolsMenu) }
        add("Make Symbolic Link", "makeSymlink", to: toolsMenu)
        if items.count == 1, items[0].isFolder { add("Open \(Theme.settings.terminalApp) Here", "terminalHere", to: toolsMenu) }
        let toolsItem = NSMenuItem(title: "Tools", action: nil, keyEquivalent: "")
        toolsItem.submenu = toolsMenu
        menu.addItem(toolsItem)

        add("Reveal in Finder", "revealInFinder")
        appendActions(to: menu, items: items)
        menu.addItem(.separator())
        add("Move to Trash", "trash")
        if Theme.settings.deleteImmediately {
            // Apart from Move to Trash, so a slip of the mouse doesn't land on the one that can't be undone.
            menu.addItem(.separator())
            add("Delete Immediately…", "deleteNow")
        }
        return MenuImages.decorate(menu)
    }

    /// Download Now and Remove Download, for items in a cloud folder (SPEC 3, Cloud status): each only when it has
    /// something to do, as far as the statuses on screen tell (an item not read yet offers both).
    private func appendCloudItems(to menu: NSMenu, items: [FileItem], add: (String, String) -> Void) {
        let cache = CloudStatusCache.shared
        let cloud = items.filter { cache.source.isCloudFolder($0.parent) }
        guard !cloud.isEmpty else { return }
        let statuses = cloud.map { cache.status(for: $0) }
        if statuses.contains(where: { $0 == nil || $0!.canDownload }) { add("Download Now", "cloudDownload") }
        if statuses.contains(where: { $0 == nil || $0!.canRemoveDownload }) { add("Remove Download", "cloudRemoveDownload") }
    }

    /// Download Now or Remove Download on the selection: the statuses are read fresh in the background first, then
    /// only the items it can act on are handed to macOS. Remove Download frees the local copy of items whose changes
    /// are all in the cloud; it never deletes a file. The rest are left alone and the message says how many.
    private func runCloudCommand(_ items: [FileItem], removeDownload: Bool) {
        let cache = CloudStatusCache.shared
        cache.readNow(items) { [weak self] results in
            guard let self else { return }
            let plan = CloudFolders.plan(results, removeDownload: removeDownload)
            guard !plan.paths.isEmpty else {
                let cloud = results.contains { $0.status.isCloud }
                self.showMessage(!cloud ? "Not in a cloud folder: nothing to " + (removeDownload ? "remove" : "download")
                                 : removeDownload ? "Nothing to remove: not downloaded, or changes still to upload"
                                 : "Already downloaded")
                return
            }
            let src = cache.source
            DispatchQueue.global(qos: .userInitiated).async {
                var failed: [String] = []
                for p in plan.paths {
                    do { try removeDownload ? src.removeDownload(p) : src.download(p) } catch { failed.append(p) }
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    cache.forget(plan.paths)
                    let done = plan.paths.count - failed.count
                    let what = done == 1 ? "1 item" : "\(done) items"
                    var text = removeDownload ? "Removed the download of \(what): it stays in the cloud" : "Downloading \(what)"
                    if removeDownload, done != 1 { text = "Removed the download of \(what): they stay in the cloud" }
                    var detail: [String] = []
                    if plan.skipped > 0 {
                        detail.append("\(plan.skipped) left as they are" + (removeDownload ? " (not downloaded, or changes to upload)" : " (already downloaded)"))
                    }
                    if !failed.isEmpty { detail.append("\(failed.count) failed: " + failed.prefix(3).map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")) }
                    if done == 0 {
                        self.showMessage(removeDownload ? "Couldn't remove the download" : "Couldn't download", detail: detail.joined(separator: ". "), error: true)
                    } else {
                        self.showMessage(text, detail: detail.isEmpty ? nil : detail.joined(separator: ". "), error: !failed.isEmpty)
                    }
                }
            }
        }
    }

    private func newSubmenu(for pane: PaneController) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        NewMenu.fill(menu) { title, id, args in
            let it = NSMenuItem(title: title, action: #selector(runCommand(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = [id] + (args.map { [$0] } ?? [])
            it.isEnabled = canRun(id)
            return it
        }
        return menu
    }

    private func appendActions(to menu: NSMenu, items: [FileItem]) {
        guard archiveRefusal(for: "action:") == nil else { return }
        let actions = ActionRunner.shared.actions(for: items)
        guard !actions.isEmpty else { return }
        menu.addItem(.separator())
        for a in actions {
            let it = NSMenuItem(title: a.name, action: #selector(runCommand(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = ["action:" + a.name, a.name]
            menu.addItem(it)
        }
        let manage = NSMenuItem(title: "Custom Actions…", action: #selector(runCommand(_:)), keyEquivalent: "")
        manage.target = self
        manage.representedObject = ["customActions"]
        menu.addItem(manage)
    }

    // MARK: Palette

    func showPalette(mode: PaletteController.Mode = .commands) {
        if palette == nil { palette = PaletteController(window: self) }
        palette?.show(mode: mode)
    }

    // MARK: Window delegate

    func windowDidResize(_ notification: Notification) { stateChanged() }
    func windowDidMove(_ notification: Notification) { stateChanged() }
    /// The window takes the keys: the active pane's edge and selection show the accent. QA never activates Filee, so
    /// its windows count as key unless a step says otherwise (`keyWindow`).
    var isKey: Bool { qaKey ?? (ProcessInfo.processInfo.environment["FILEE_QA"] != nil || window?.isKeyWindow == true) }
    var qaKey: Bool? { didSet { for p in panes { p.activeChanged() } } }

    func windowDidResignKey(_ notification: Notification) {
        for p in panes { p.activeChanged() }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        for p in panes { p.activeChanged() }
        AppDelegate.shared.windowBecameKey(self)
        // Another app may have changed the clipboard: Paste's state, and a cut that no longer holds.
        if !CutState.paths.isEmpty, CutState.validCount == 0 {
            CutState.clear()
            cutChanged()
        }
        for p in panes { p.clipboardChanged() }
        refreshCommandBar()
    }

    func windowWillClose(_ notification: Notification) {
        for pane in panes { for tab in pane.tabs { tab.archiveOpening?.cancel() } }
        // Its compare marks go with it: no other window draws them, no stale badge later.
        endCompare()
        AppDelegate.shared.saveState()
        AppDelegate.shared.windowClosed(self)
    }
}

extension PaneController {
    /// The selection, or the folder itself when nothing is selected.
    var selectedOrFolder: [FileItem] {
        let sel = selectedItems
        if !sel.isEmpty { return sel }
        return [FileItem(name: (path as NSString).lastPathComponent, parent: (path as NSString).deletingLastPathComponent, kind: .directory)]
    }
}

/// Files cut (⌘X) and waiting for a paste. App-wide, like the clipboard: every pane draws them faded.
/// A cut holds only while the clipboard still has the same content (its change count).
enum CutState {
    private(set) static var paths: [String] = []
    private static var members: Set<String> = []
    private static var changeCount = -1

    static func set(_ p: [String], changeCount c: Int) {
        paths = p
        members = Set(p)
        changeCount = c
    }

    static func clear() {
        paths = []
        members = []
        changeCount = -1
    }

    static func contains(_ path: String) -> Bool { !members.isEmpty && members.contains(path) }

    /// The cut still holds: nothing else was copied since.
    static var validCount: Int { !paths.isEmpty && Clipboard.board.changeCount == changeCount ? paths.count : 0 }

    static func matches(_ urls: [String], changeCount c: Int) -> Bool {
        !paths.isEmpty && c == changeCount && Set(urls) == members
    }
}

/// The pasteboard Filee writes to. QA uses a private one, so a test run never replaces Nic's clipboard, and 1 per run
/// (the path of its output folder): CI runs suites side by side, and 2 clones on 1 Mac can run the same suite at once.
enum Clipboard {
    static var board: NSPasteboard {
        let env = ProcessInfo.processInfo.environment
        guard env["FILEE_QA"] != nil else { return .general }
        return NSPasteboard(name: .init("com.nicolasdeville.filee.qa." + (env["FILEE_QA_OUT"] ?? "")))
    }
}

/// Open With: the apps that can open the first file, the default app first, then A to Z, each with its icon. 1 entry per
/// app: a 2nd copy of the same app (same bundle id) is left out. The menu fills itself when it opens, so a right-click
/// doesn't pay for the Launch Services lookup and the icons.
final class OpenWithMenu: NSMenu, NSMenuDelegate {
    private let files: [URL]
    private weak var browser: BrowserWindowController?
    private var filled = false

    init(files: [URL], browser: BrowserWindowController) {
        self.files = files
        self.browser = browser
        super.init(title: "Open With")
        delegate = self
        // A submenu shows its arrow only when it has an item.
        addItem(NSMenuItem(title: "…", action: nil, keyEquivalent: ""))
    }

    required init(coder: NSCoder) { fatalError() }

    /// The apps for a file, default first, 1 per bundle id.
    static func apps(for file: URL) -> (apps: [URL], defaultApp: URL?) {
        let ws = NSWorkspace.shared
        let defaultApp = ws.urlForApplication(toOpen: file)
        var seen = Set<String>()
        var apps: [URL] = []
        for app in [defaultApp].compactMap({ $0 }) + ws.urlsForApplications(toOpen: file) {
            let id = Bundle(url: app)?.bundleIdentifier ?? app.path
            if seen.insert(id).inserted { apps.append(app) }
        }
        let rest = apps.dropFirst(defaultApp == nil ? 0 : 1).sorted { name($0).localizedCaseInsensitiveCompare(name($1)) == .orderedAscending }
        return ((defaultApp == nil ? [] : [apps[0]]) + rest, defaultApp)
    }

    static func name(_ app: URL) -> String {
        let n = FileManager.default.displayName(atPath: app.path)
        return n.hasSuffix(".app") ? String(n.dropLast(4)) : n
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard !filled, let first = files.first else { return }
        filled = true
        removeAllItems()
        let (apps, defaultApp) = Self.apps(for: first)
        let files = files
        for app in apps {
            let title = app == defaultApp ? "\(Self.name(app)) (default)" : Self.name(app)
            let item = ClosureMenuItem(title: title) {
                if !files.contains(where: { ArchiveCache.shared.isInsideResolved($0.path) }), NSEvent.modifierFlags.contains(.option), let ext = files.first?.pathExtension, let type = UTType(filenameExtension: ext) {
                    NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type)
                }
                guard let browser = self.browser, let files = ArchiveUI.externalURLs(files.map(\.path), window: browser) else { return }
                if !QAHarness.isRunning { NSWorkspace.shared.open(files, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) }
            }
            item.image = Icons.small(NSWorkspace.shared.icon(forFile: app.path), px: 32)
            item.representedObject = app
            addItem(item)
            if app == defaultApp && apps.count > 1 { addItem(.separator()) }
        }
        if let ext = files.first?.pathExtension, !ext.isEmpty {
            addItem(.separator())
            addItem(NSMenuItem(title: "⌥-click an app to always open .\(ext) with it", action: nil, keyEquivalent: ""))
        }
        if apps.isEmpty { addItem(NSMenuItem(title: "No app found", action: nil, keyEquivalent: "")) }
        addItem(.separator())
        addItem(ClosureMenuItem(title: "Other…") { [weak browser] in browser?.openWithOtherApp(files) })
    }
}
