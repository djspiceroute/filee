import AppKit
import FileeCore

/// The Spine (SPEC 3, items 27 and 28): what the line between the panes does besides moving. It lies over the line, the
/// panes' whole height, and takes clicks only where it shows something; the rest go through to the ResizeHandle and the rows.
/// From the bottom up:
/// - `bar`: a copy from one pane to the other fills it, top to bottom.
/// - `map`: room for marks along the line (Compare Panes' ticks), as wide and tall as this view.
/// - `capsule`: Copy and Move, above and below the grip's dots, while files are selected.
final class SpineView: NSView {
    /// Odd, so it is centred on the 1 pt line.
    static let width: CGFloat = 29
    private static let button = NSSize(width: 25, height: 24)
    private static let pad: CGFloat = 2
    private static var capsuleHeight: CGFloat { 2 * button.height + DividerGrip.size.height + 4 * pad }
    /// The filling line covers the divider and the right pane's 3 pt accent edge, which has the same colour.
    private static let barWidth: CGFloat = 5

    /// Drags that start on the capsule, beside its buttons, move the divider.
    weak var handle: ResizeHandle?
    var onCommand: ((String) -> Void)?
    /// Marks along the line, under the buttons. Its own `hitTest` says where it takes clicks (nil elsewhere).
    var map: NSView? {
        didSet {
            guard map !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let map { addSubview(map, positioned: .below, relativeTo: capsule) }
            needsLayout = true
            if let handle { window?.invalidateCursorRects(for: handle) }
        }
    }

    private let bar = ProgressBar(Theme.accent, vertical: true)
    private let capsule = SpineCapsule()
    let copyButton = SpineButton("copyToOther", "arrow.right.doc.on.clipboard")
    let moveButton = SpineButton("moveToOther", "arrow.right.square")
    private var offered = false
    /// The transfer the bar shows, and a count that goes up with each report: a fade that was asked for before the
    /// last one is out of date.
    private var flowing: Int?
    private var ending = false
    private var reports = 0

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        bar.isHidden = true
        capsule.isHidden = true
        for b in [copyButton, moveButton] {
            b.target = self
            b.action = #selector(clicked(_:))
            capsule.addSubview(b)
        }
        addSubview(bar)
        addSubview(capsule)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point), hit !== self, !hit.isDescendant(of: bar) else { return nil }
        return hit === capsule ? handle : hit
    }

    override func layout() {
        super.layout()
        let b = bounds, mid = (b.width - 1) / 2
        bar.frame = NSRect(x: mid - 1, y: 0, width: Self.barWidth, height: b.height)
        map?.frame = b
        let h = Self.capsuleHeight, s = Self.button, p = Self.pad
        // The same middle as the grip's (`BrowserWindowController.layoutAll`).
        capsule.frame = NSRect(x: 0, y: ((b.height - DividerGrip.size.height) / 2).rounded() - 2 * p - s.height, width: b.width, height: h)
        copyButton.frame = NSRect(x: p, y: p, width: s.width, height: s.height)
        moveButton.frame = NSRect(x: p, y: h - p - s.height, width: s.width, height: s.height)
        showCapsule()
    }

    /// What the buttons' card covers of the map: no tick is clicked, or names itself, under it.
    var covered: NSRect? { capsule.isHidden ? nil : capsule.frame }

    // MARK: Copy and Move

    struct Offer {
        /// The other pane is on the left.
        let toLeft: Bool
        let copyTip: String, moveTip: String
        let canCopy: Bool, canMove: Bool
    }

    /// Nil: nothing to copy or move.
    func offer(_ o: Offer?) {
        if let o {
            copyButton.show(toLeft: o.toLeft, tip: o.copyTip, enabled: o.canCopy)
            moveButton.show(toLeft: o.toLeft, tip: o.moveTip, enabled: o.canMove)
        }
        guard offered != (o != nil) else { return }
        offered = o != nil
        showCapsule()
    }

    /// In with a short fade, out at once. Not in a window too low for it.
    private func showCapsule() {
        let show = offered && bounds.height >= Self.capsuleHeight * 1.5
        if show, capsule.isHidden {
            capsule.alphaValue = 0
            capsule.isHidden = false
            Theme.animate(.feedback) { capsule.animator().alphaValue = 1 }
        } else if !show {
            capsule.isHidden = true
        }
        handle?.keepClear = show ? [copyButton, moveButton] : []
        (map as? DifferenceTicksView)?.coverChanged()
    }

    @objc private func clicked(_ b: SpineButton) { onCommand?(b.command) }

    // MARK: A copy flows across

    /// Transfer `id` has done `fraction` of its work; `held`: it is paused.
    func flow(_ id: Int, _ fraction: Double, held: Bool) {
        start(id)
        bar.color = held ? Theme.muted : Theme.accent
        bar.report(fraction, gliding: !held)
    }

    private func start(_ id: Int) {
        reports += 1
        ending = false
        guard flowing != id else { return }
        flowing = id
        bar.restart()
        // Through the animator, at once: it ends a fade of the copy before.
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Theme.Motion.folder.rawValue
            bar.animator().alphaValue = 1
        }
        bar.isHidden = false
    }

    /// It ended. Done: the line fills to the bottom, then fades. Failed or cancelled: gone at once.
    func endFlow(_ id: Int, done: Bool) {
        guard done else {
            if flowing == id { stopFlow() }
            return
        }
        flow(id, 1, held: false)
        ending = true
        let mine = reports
        DispatchQueue.main.asyncAfter(deadline: .now() + ProgressBar.longestGlide + 0.1) { [weak self] in
            guard let self, self.reports == mine else { return }
            Theme.animate(.sheet, { self.bar.animator().alphaValue = 0 }, done: { [weak self] in
                guard let self, self.reports == mine else { return }
                self.stopFlow()
            })
        }
    }

    /// No copy goes across now (another folder, 1 pane). One that has just ended still fades.
    func noFlow() {
        if flowing != nil, !ending { stopFlow() }
    }

    private func stopFlow() {
        reports += 1
        flowing = nil
        ending = false
        bar.isHidden = true
    }

    func appearanceChanged() {
        bar.recolour()
        map?.needsDisplay = true
    }

    // MARK: QA

    var qaOffered: Bool { !capsule.isHidden }
    var qaCapsule: NSRect { capsule.frame }
    /// The share of the line that is filled on screen, nil while no copy shows.
    var qaFlow: Double? { bar.isHidden ? nil : bar.shownFraction }
    var qaFlowHeld: Bool { !bar.isHidden && bar.color == Theme.muted }
    var qaBar: NSRect { bar.frame }
}

/// The small card the 2 buttons sit on. The grip's dots show in its middle.
private final class SpineCapsule: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let r = Theme.radius(.medium)
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: r, yRadius: r)
        Theme.bg.setFill()
        path.fill()
        Theme.line2.setStroke()
        path.stroke()
    }
}

/// Copy or Move on the Spine: the command's own icon, turned to point at the other pane.
final class SpineButton: NSButton {
    let command: String
    private let symbol: String
    private(set) var toLeft: Bool?
    private var pointed = false { didSet { if pointed != oldValue { needsDisplay = true } } }

    init(_ command: String, _ symbol: String) {
        self.command = command
        self.symbol = symbol
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        imagePosition = .imageOnly
        contentTintColor = Theme.accentText
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Asked at each change of the selection: only what changed is set.
    func show(toLeft left: Bool, tip: String, enabled: Bool) {
        if toLeft != left {
            toLeft = left
            image = left ? Icons.mirrored(symbol) : Icons.symbol(symbol)
        }
        if toolTip != tip {
            toolTip = tip
            setAccessibilityLabel(tip.withoutKey)
        }
        if isEnabled != enabled { isEnabled = enabled }
    }

    override func mouseEntered(with event: NSEvent) { pointed = true }
    override func mouseExited(with event: NSEvent) { pointed = false }
    override func viewDidHide() {
        super.viewDidHide()
        pointed = false
    }

    override func draw(_ dirtyRect: NSRect) {
        if pointed, isEnabled {
            Theme.rowHover.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: Theme.radius(.small), yRadius: Theme.radius(.small)).fill()
        }
        super.draw(dirtyRect)
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: Theme.radius(.small), yRadius: Theme.radius(.small)).fill()
    }
}

extension BrowserWindowController {
    /// The buttons and the filling line as the panes, the selection and the transfers stand now.
    func refreshSpine() {
        guard panes.count == 2 else { return }
        let from = activePane.folderModel.isSearch ? nil : activePane.targetFolder
        if Spine.offers(on: Theme.settings.dividerButtons, dual: dualPane, selected: activePane.hasSelection,
                        from: from, to: otherPane.targetFolder) {
            spine.offer(.init(toLeft: activePaneIndex == 1, copyTip: transferTip("copyToOther"), moveTip: transferTip("moveToOther"),
                              canCopy: canRun("copyToOther"), canMove: canRun("moveToOther")))
        } else {
            spine.offer(nil)
        }
        refreshFlow()
    }

    /// The first copy or move from one pane to the other, running before paused.
    func refreshFlow() {
        guard panes.count == 2 else { return }
        let across = OperationCenter.shared.jobs.filter { $0.started && $0.state != .waiting && goesAcross($0) }
        guard let job = across.first(where: { $0.state == .running }) ?? across.first else { return spine.noFlow() }
        spine.flow(job.id, job.transfer.lastProgress?.fraction ?? 0, held: job.state == .paused)
    }

    func flowEnded(_ job: TransferJob, done: Bool) {
        guard panes.count == 2, goesAcross(job) else { return }
        spine.endFlow(job.id, done: done)
    }

    private func goesAcross(_ job: TransferJob) -> Bool {
        dualPane && job.transfer.work == nil && !panes.contains { $0.folderModel.isSearch }
            && Spine.isAcross(sources: job.sourceFolders, into: job.transfer.destinationFolder, left: panes[0].path, right: panes[1].path)
    }
}
