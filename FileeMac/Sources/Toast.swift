import AppKit

/// Messages ("Copied path", "Moved 3 items to the Trash", errors) as a pill at the bottom centre of the window:
/// high contrast, large type, gone after 2.5 s (errors 6 s). Clicks pass through.
final class Toast: FlippedView {
    let title = label("", size: .message, weight: .bold, color: .white)
    let detail = label("", size: .body, color: .white)
    private(set) var isError = false
    /// White text reads on it in Light and Dark (the dark mode's brighter red is 3.3:1).
    private static let errorFill = NSColor(hex: "#d70015")
    /// "Undo" after an operation that can be undone: the only part of the pill that takes a click.
    private let actionButton = NSButton(title: "", target: nil, action: nil)
    private var action: (() -> Void)?
    /// The undo step the pill's Undo reverts (UndoStack), nil when its action is something else.
    private var undoStep: Int?
    private var hideWork: DispatchWorkItem?
    /// Where the pill sits: centred on x, bottom edge at y (flipped coordinates of the root view).
    var anchor: (x: CGFloat, bottom: CGFloat, maxWidth: CGFloat) = (0, 0, 600)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        shadow = NSShadow()
        layer?.shadowOpacity = 0.25
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: -3)
        title.lineBreakMode = .byTruncatingMiddle
        detail.lineBreakMode = .byTruncatingMiddle
        detail.font = Theme.mono(.body)
        addSubview(title)
        addSubview(detail)
        actionButton.isBordered = false
        actionButton.target = self
        actionButton.action = #selector(runAction)
        actionButton.isHidden = true
        addSubview(actionButton)
        isHidden = true
        alphaValue = 0
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, !actionButton.isHidden else { return nil }
        let p = convert(point, from: superview)
        return actionButton.frame.contains(p) ? actionButton : nil
    }

    /// QA: the pill's action ("Undo"), when it shows one, and a click on it.
    var qaActionTitle: String { isHidden || actionButton.isHidden ? "" : actionButton.title }
    func qaRunAction() -> Bool {
        guard !isHidden, !actionButton.isHidden else { return false }
        runAction()
        return true
    }

    /// QA: the contrast ratio (WCAG, 1 to 21) between the message text and the pill, in the pill's current appearance.
    var qaContrast: Double {
        var ratio = 0.0
        effectiveAppearance.performAsCurrentDrawingAppearance {
            ratio = NSColor.contrast(title.textColor, layer?.backgroundColor.flatMap { NSColor(cgColor: $0) })
        }
        return ratio
    }

    /// The work a message with Cancel stands for: it stays until that work ends or another message comes.
    private var runningWork: ObjectIdentifier?

    /// The work ended without a message of its own: its "Opening…" goes, a newer message stays.
    func dismiss(for ended: AnyObject) {
        guard runningWork == ObjectIdentifier(ended) else { return }
        runningWork = nil
        dismiss()
    }

    @objc private func runAction() {
        let a = action
        action = nil
        undoStep = nil
        dismiss()
        a?()
    }

    /// The visible text, for QA.
    var text: String { isHidden ? "" : [title.stringValue, detail.stringValue].filter { !$0.isEmpty }.joined(separator: " ") }

    func show(_ text: String, detail more: String? = nil, error: Bool = false, action actionTitle: String? = nil, undoStep step: Int? = nil,
              while running: AnyObject? = nil, run: (() -> Void)? = nil) {
        isError = error
        runningWork = running.map { ObjectIdentifier($0) }
        action = run
        undoStep = step
        actionButton.isHidden = actionTitle == nil || run == nil
        actionButton.title = actionTitle ?? ""
        title.stringValue = text
        detail.stringValue = more ?? ""
        detail.isHidden = (more ?? "").isEmpty
        applyColours()
        place()
        hideWork?.cancel()
        if isHidden || alphaValue < 1 {
            isHidden = false
            Theme.animate(.feedback) { animator().alphaValue = 1 }
        }
        announce()
        guard running == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.dismiss() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (error ? 6 : actionButton.isHidden ? 2.5 : 5), execute: work)
    }

    /// The pill comes and goes by itself: VoiceOver reads it out, an error at once.
    private func announce() {
        guard let window else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: (isError ? NSAccessibilityPriorityLevel.high : .medium).rawValue,
        ])
    }

    /// The undo steps changed: an Undo whose step is no longer the next one goes (a copy that ended meanwhile, ⌘Z).
    /// The message stays.
    func undoStepsChanged() {
        guard let step = undoStep, !OperationCenter.shared.undoStack.isNext(step) else { return }
        undoStep = nil
        action = nil
        actionButton.isHidden = true
        place()
    }

    func dismiss() {
        Theme.animate(.feedback, { animator().alphaValue = 0 }, done: { [weak self] in
            guard let self, self.alphaValue == 0 else { return }
            self.isHidden = true
        })
    }

    /// A theme change while the pill shows: its own appearance changes after the window's, so it sets its colours again here
    /// (the window's appearanceChanged still saw the old one, and the text became unreadable on the pill).
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// The interface font changed.
    func styleChanged() {
        title.font = Theme.ui(.message, weight: .bold)
        detail.font = Theme.mono(.body)
        applyColours()
        if !isHidden { place() }
    }

    /// Inverted colours: black pill in light mode, white pill in dark mode, red for errors (never the accent).
    func applyColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (isError ? Self.errorFill : Theme.fg).cgColor
        }
        let ink = isError ? NSColor.white : Theme.bg
        title.textColor = ink
        detail.textColor = isError ? ink : ink.withAlphaComponent(0.75)
        actionButton.attributedTitle = NSAttributedString(string: actionButton.title, attributes: [
            .font: Theme.ui(.control, weight: .bold), .foregroundColor: ink,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
        ])
    }

    func place() {
        let pad = Theme.Space.l
        let hasDetail = !detail.isHidden
        let tw = textWidth(title.stringValue, font: title.font!)
        let dw = hasDetail ? textWidth(detail.stringValue, font: detail.font!) : 0
        let aw: CGFloat = actionButton.isHidden ? 0 : textWidth(actionButton.title, font: Theme.ui(.control, weight: .bold)) + 20
        let w = min(anchor.maxWidth, max(tw, dw) + pad * 2 + 4 + aw)
        let h: CGFloat = hasDetail ? 56 : 38
        frame = NSRect(x: (anchor.x - w / 2).rounded(), y: anchor.bottom - h, width: w, height: h)
        layer?.cornerRadius = min(Theme.radius(.large), h / 2)
        title.frame = NSRect(x: pad, y: hasDetail ? 9 : 10, width: w - pad * 2 - aw, height: 19)
        detail.frame = NSRect(x: pad, y: 31, width: w - pad * 2 - aw, height: 16)
        actionButton.frame = NSRect(x: w - pad - aw + 8, y: (h - 22) / 2, width: aw - 8, height: 22)
    }
}
