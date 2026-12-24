import AppKit
import FileeCore

/// 1 capsule of the top bar: a group's buttons side by side, drawn here. macOS's toolbar puts the glass behind it, as behind
/// every item. Not an NSSegmentedControl: macOS 26 and later draw each of those through SwiftUI, and the bar's took 35 ms of the
/// start and 5 MB (24th December 2026). Works on the first click, also when Filee isn't active.
final class TopBarSegments: NSControl {
    let group: TopBarLayout.Group
    /// Menu buttons shown on while they narrow the listing (Type).
    var highlightedItems: Set<String> = []
    /// A click, the keyboard's Space or VoiceOver's press on a button.
    var onPress: ((Int) -> Void)?

    /// A menu button's word now ("Images" while the Type filter shows images).
    private var words: [String: String] = [:]
    private var labels: [String]
    private var tips: [String]
    private var usable: [Bool]
    private var on: [Bool]
    private var hovered: Int?
    private var pressed: Int?
    /// The button the keyboard is on.
    private var focused = 0
    private(set) var rects: [NSRect] = []
    private(set) var showsLabels = false
    private lazy var controls = DrawnControls(self)
    private lazy var wide = widthAnchor.constraint(equalToConstant: Self.height)

    // macOS's own sizes for a large segmented control in a toolbar, measured on 27.3 (24th December 2026).
    static let height: CGFloat = 36
    private static let side: CGFloat = 35
    /// With a menu's arrow, beside other buttons and alone in its capsule.
    private static let menuSide: CGFloat = 46
    private static let loneMenuSide: CGFloat = 42
    private static let iconSide: CGFloat = 16
    private static let arrowSide: CGFloat = 12
    private static let arrowGap: CGFloat = 2
    /// Around what is lit, pressed or under the pointer.
    private static let inset = NSSize(width: 2.5, height: 4)
    private static let lineHeight: CGFloat = 20
    private static let font = Theme.system(.control)

    /// Filee's own features (Copy to Other, Size Browser, the drop stack) are duotone with the accent while that's on.
    static let features: Set<String> = ["copyToOther", "viewSizes", "stackMenu"]

    static func image(for item: TopBarLayout.Item) -> NSImage? {
        Icons.symbol(item.symbol, size: iconSide, style: features.contains(item.id) ? .feature(line: Theme.fg2) : .template)
    }

    init(group: TopBarLayout.Group, labels on: Bool) {
        self.group = group
        let n = group.items.count
        labels = Array(repeating: "", count: n)
        tips = group.items.map { Keymap.shared.tip($0.tip, $0.id) }
        usable = Array(repeating: true, count: n)
        self.on = Array(repeating: false, count: n)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(group.label)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(redraw), name: NSColor.systemColorsDidChangeNotification, object: nil)
        showLabels(on)
        NSLayoutConstraint.activate([wide, heightAnchor.constraint(equalToConstant: Self.height)])
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func redraw() { needsDisplay = true }

    // MARK: State

    var segmentCount: Int { group.items.count }
    func index(of id: String) -> Int? { group.items.firstIndex { $0.id == id } }

    func isEnabled(forSegment i: Int) -> Bool { usable[i] }
    func setEnabled(_ value: Bool, forSegment i: Int) {
        guard usable[i] != value else { return }
        usable[i] = value
        setNeedsDisplay(rects[i])
        voiceChanged()
    }

    func isOn(_ i: Int) -> Bool { on[i] }
    func setOn(_ value: Bool, segment i: Int) {
        guard on[i] != value else { return }
        on[i] = value
        // The lines beside it come and go with its fill.
        needsDisplay = true
        voiceChanged(value: i)
    }

    func toolTip(forSegment i: Int) -> String { tips[i] }
    func setToolTip(_ tip: String, forSegment i: Int) {
        guard tips[i] != tip else { return }
        tips[i] = tip
        voiceChanged()
    }

    /// The word drawn beside the icon, "" for none.
    func label(forSegment i: Int) -> String { labels[i] }

    /// A feature's 2-colour icon would lose its accent on the accent: it's plain while on.
    func image(forSegment i: Int) -> NSImage? {
        let item = group.items[i]
        return on[i] ? Icons.symbol(item.symbol, size: Self.iconSide) : Self.image(for: item)
    }

    /// On: a light tint of the accent. The accent itself is the selected row's.
    var onFill: NSColor { Theme.accentOn }

    func word(for id: String) -> String? {
        guard let i = index(of: id) else { return nil }
        return words[id] ?? group.items[i].label
    }

    func setWord(_ text: String, for id: String) {
        guard words[id] != text else { return }
        words[id] = text
        showLabels(showsLabels)
    }

    /// Icon and Text: the word beside each icon. Icon Only: none (the tooltip names it).
    func showLabels(_ value: Bool) {
        showsLabels = value
        labels = group.items.map { item in
            // A menu button with a word of its own (Type: "Images") always says it: the filter is on.
            let w = words[item.id].flatMap { $0 == item.label ? nil : $0 }
            return value ? (w ?? item.label) : (w ?? "")
        }
        var x: CGFloat = 0
        rects = group.items.indices.map { i in
            let w = width(i)
            defer { x += w }
            return NSRect(x: x, y: 0, width: w, height: Self.height)
        }
        if wide.constant != x { wide.constant = x }
        removeAllToolTips()
        for r in rects { addToolTip(r, owner: self, userData: nil) }
        needsDisplay = true
        voiceChanged()
    }

    // MARK: Layout and drawing

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: rects.last?.maxX ?? Self.side, height: Self.height) }

    private func isMenu(_ i: Int) -> Bool { group.items[i].id.hasSuffix("Menu") }

    /// The icon, its word and a menu's arrow, side by side.
    private func contentWidth(_ i: Int) -> CGFloat {
        let word = labels[i].isEmpty ? 0 : Theme.Space.xs + textWidth(labels[i], font: Self.font)
        return Self.iconSide + word + (isMenu(i) ? Self.arrowGap + Self.arrowSide : 0)
    }

    /// The line before a button is part of it.
    private func width(_ i: Int) -> CGFloat {
        let line: CGFloat = i > 0 ? 1 : 0
        if labels[i].isEmpty, isMenu(i) { return line + (isAlone ? Self.loneMenuSide : Self.menuSide) }
        return line + ceil(contentWidth(i) + Self.side - Self.iconSide)
    }

    private var isAlone: Bool { group.items.count == 1 }

    /// A lit or pressed button's capsule, clear of the line before it.
    private func box(_ i: Int) -> NSRect {
        var r = rects[i]
        if i > 0 { r.origin.x += 1; r.size.width -= 1 }
        return r.insetBy(dx: Self.inset.width, dy: Self.inset.height)
    }

    /// The window in front, or QA's picture of it (QA never brings Filee to the front).
    static var drawsAsMain = false
    private var isInFront: Bool { Self.drawsAsMain || window.map { !$0.canBecomeMain || $0.isMainWindow } ?? true }

    /// How strong a button's icon, word and arrow are, as macOS draws its own (measured on 27.3).
    private func strength(_ i: Int, front: Bool, dark: Bool) -> CGFloat {
        if front { return usable[i] ? 1 : 0.3 }
        if !usable[i] { return dark ? 0.19 : 0.3 }
        if on[i] { return dark ? 0.29 : 0.4 }
        return dark ? 0.26 : 0.35
    }

    override func draw(_ dirtyRect: NSRect) {
        let ink = Theme.fg
        // A window in the background steps back, as macOS's own toolbar buttons do: paler, and grey where the accent was.
        let front = isInFront, dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        for (i, r) in rects.enumerated() {
            let fill: NSColor? = on[i] ? (front ? onFill : ink.withAlphaComponent(0.09)) : usable[i] && (pressed == i || hovered == i) ? Theme.rowHover : nil
            if let fill {
                let box = self.box(i)
                fill.setFill()
                NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2).fill()
            }
            if i > 0, !on[i], !on[i - 1] {
                ink.withAlphaComponent(0.25).setFill()
                NSRect(x: r.minX, y: (bounds.height - Self.lineHeight) / 2, width: 1, height: Self.lineHeight).fill()
            }
            let alpha = strength(i, front: front, dark: dark) * (pressed == i && usable[i] ? 0.6 : 1)
            var x = r.minX + (i > 0 ? 1 : 0) + ((r.width - (i > 0 ? 1 : 0) - contentWidth(i)) / 2).rounded()
            let icon = NSRect(x: x, y: (bounds.height - Self.iconSide) / 2, width: Self.iconSide, height: Self.iconSide)
            // In the background a feature's 2 colours are grey too, a little stronger than the other icons.
            let feature = Self.features.contains(group.items[i].id) && !on[i] && usable[i]
            let img = front ? image(forSegment: i) : Icons.symbol(group.items[i].symbol, size: Self.iconSide)
            if let img { Self.draw(img, ink, in: icon, alpha: !front && feature ? 0.5 : alpha) }
            x = icon.maxX
            if !labels[i].isEmpty {
                let text = NSAttributedString(string: labels[i], attributes: [.font: Self.font, .foregroundColor: ink.withAlphaComponent(alpha)])
                let size = text.size()
                x += Theme.Space.xs
                text.draw(at: NSPoint(x: x, y: ((bounds.height - size.height) / 2).rounded()))
                x += textWidth(labels[i], font: Self.font)
            }
            if isMenu(i), let arrow = Icons.symbol("chevron.down", size: Self.arrowSide) {
                Self.draw(arrow, ink, in: NSRect(x: x + Self.arrowGap, y: (bounds.height - Self.arrowSide) / 2, width: Self.arrowSide, height: Self.arrowSide), alpha: alpha)
            }
        }
    }

    /// A template image in `ink`, any other in its own colours.
    private static func draw(_ image: NSImage, _ ink: NSColor, in rect: NSRect, alpha: CGFloat) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.beginTransparencyLayer(in: rect, auxiliaryInfo: nil)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        if image.isTemplate {
            ink.set()
            rect.fill(using: .sourceIn)
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let nc = NotificationCenter.default
        for name in [NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification] {
            nc.removeObserver(self, name: name, object: nil)
            if let window { nc.addObserver(self, selector: #selector(redraw), name: name, object: window) }
        }
    }

    // MARK: The mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private func segment(at event: NSEvent) -> Int? {
        let p = convert(event.locationInWindow, from: nil)
        return rects.firstIndex { $0.contains(p) }
    }

    private func point(at i: Int?) {
        guard hovered != i else { return }
        for old in [hovered, i].compactMap({ $0 }) { setNeedsDisplay(rects[old]) }
        hovered = i
    }

    private func hold(_ i: Int?) {
        guard pressed != i else { return }
        for old in [pressed, i].compactMap({ $0 }) { setNeedsDisplay(rects[old]) }
        pressed = i
    }

    override func mouseEntered(with event: NSEvent) { point(at: segment(at: event)) }
    override func mouseMoved(with event: NSEvent) { point(at: segment(at: event)) }
    override func mouseExited(with event: NSEvent) { point(at: nil) }

    override func mouseDown(with event: NSEvent) {
        guard let i = segment(at: event), usable[i] else { return }
        hold(i)
        if isMenu(i) {
            // A menu opens at the press, as macOS's own do: press, drag to an item, let go.
            onPress?(i)
            hold(nil)
            return
        }
        var clicked = false
        window?.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .infinity, mode: .eventTracking) { [weak self] e, stop in
            guard let self, let e else { stop.pointee = true; return }
            let inside = self.segment(at: e) == i
            guard e.type == .leftMouseUp else { return self.hold(inside ? i : nil) }
            stop.pointee = true
            self.hold(nil)
            clicked = inside
        }
        // After the loop: a command can open a sheet.
        if clicked { press(i) }
    }

    private func press(_ i: Int) {
        guard usable[i] else { return }
        onPress?(i)
    }

    // MARK: The keyboard

    /// A click leaves the keyboard in the files. ⌃F5 brings it to the toolbar, Tab goes from capsule to capsule, ← and → move
    /// inside one, Space presses.
    override var acceptsFirstResponder: Bool { NSApp.currentEvent?.type != .leftMouseDown && usable.contains(true) }
    override var canBecomeKeyView: Bool { NSApp.isFullKeyboardAccessEnabled && super.canBecomeKeyView }

    override func becomeFirstResponder() -> Bool {
        if !usable[focused] { focused = usable.firstIndex(of: true) ?? 0 }
        noteFocusRingMaskChanged()
        return super.becomeFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        switch event.charactersIgnoringModifiers?.unicodeScalars.first.map({ Int($0.value) }) {
        case NSLeftArrowFunctionKey: moveFocus(-1)
        case NSRightArrowFunctionKey: moveFocus(1)
        case 32: press(focused)
        default: super.keyDown(with: event)
        }
    }

    private func moveFocus(_ step: Int) {
        var i = focused + step
        while usable.indices.contains(i), !usable[i] { i += step }
        guard usable.indices.contains(i) else { return }
        focused = i
        noteFocusRingMaskChanged()
        NSAccessibility.post(element: self, notification: .focusedUIElementChanged)
    }

    override var focusRingMaskBounds: NSRect { box(focused) }
    override func drawFocusRingMask() {
        let r = focusRingMaskBounds
        NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
    }

    // MARK: VoiceOver

    private var elements: [DrawnControls.Element] {
        controls.elements(group.items.enumerated().map { i, item in
            let role: NSAccessibility.Role = isMenu(i) ? .menuButton : !item.toggle ? .button : group.style == .selectOne ? .radioButton : .checkBox
            return .init(id: item.id, label: word(for: item.id) ?? item.label, help: tips[i], role: role, enabled: usable[i],
                         value: item.toggle ? on[i] : nil, rect: rects[i]) { [weak self] in self?.press(i) }
        })
    }

    /// VoiceOver can keep a button's element without asking for the children again: it gets the new state now. Costs nothing
    /// until something has read the elements.
    private func voiceChanged(value i: Int? = nil) {
        guard controls.inUse else { return }
        let now = elements
        if let i { NSAccessibility.post(element: now[i], notification: .valueChanged) }
    }

    override func accessibilityChildren() -> [Any]? { elements }

    override var accessibilityFocusedUIElement: Any? { window?.firstResponder === self ? elements[focused] : nil }

    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        elements.first { $0.accessibilityFrame().contains(point) } ?? self
    }
}

extension TopBarSegments: NSViewToolTipOwner {
    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        rects.firstIndex { $0.contains(point) }.map { tips[$0] } ?? ""
    }
}
