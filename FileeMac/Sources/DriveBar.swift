import AppKit
import FileeCore

/// The drives above a pane's tabs (SPEC 3, drive bar; settings.json `driveBar`, Settings > Window): every mounted
/// volume as a button with its sidebar icon and colour. A click goes to the last folder the drive showed (a second
/// click, to its top), a drop copies or moves onto it (Finder's rules: copy across volumes), the ⏏ on a removable
/// drive ejects it, a right-click has the rest. 1 view that draws its own chips, like the path bar: no subviews.
final class DriveBar: NSView {
    struct Drive: Equatable {
        let path: String
        let name: String
        let symbol: String
        let colour: NSColor
        let logo: NSImage?
        let ejectable: Bool
        var rect = NSRect.zero
        var ejectRect = NSRect.zero

        static func == (a: Drive, b: Drive) -> Bool {
            a.path == b.path && a.name == b.name && a.symbol == b.symbol && a.colour == b.colour && a.logo === b.logo && a.ejectable == b.ejectable
        }
    }

    var onGo: ((String) -> Void)?
    var onEject: ((String) -> Void)?
    var onDrop: ((_ urls: [URL], _ folder: String, _ copy: Bool) -> Bool)?
    var menuForDrive: ((String) -> NSMenu?)?

    private(set) var drives: [Drive] = []
    /// The drives that fit; the rest are behind "»".
    private var shown: [Drive] = []
    private var overflowRect = NSRect.zero
    /// The mount point the pane is on.
    private(set) var current: String?
    private var hover: Int?
    private var hoverEject: Int?
    private var dropIndex: Int?
    private var dragged: [URL] = []
    private var arrangedWidth: CGFloat = -1

    private var font = Theme.ui(.body)
    private var currentFont = Theme.ui(.body, weight: .semibold)
    static let height: CGFloat = 26

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layerContentsPlacement = .topLeft
        clipsToBounds = true
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Drives")
    }

    // What shows starts at the left edge, whatever the width: only `arrange()` or a new height draws it again.
    override func setFrameSize(_ size: NSSize) {
        if size.height != frame.height { needsDisplay = true }
        super.setFrameSize(size)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(drives new: [Drive], current: String?) {
        if new != drives {
            drives = new
            arrangedWidth = -1
            hover = nil
            hoverEject = nil
            needsLayout = true
        }
        if current != self.current {
            self.current = current
            arrangedWidth = -1
            needsLayout = true
        }
        needsDisplay = true
    }

    /// The interface font changed: the chips fit their names again.
    func styleChanged() {
        font = Theme.ui(.body)
        currentFont = Theme.ui(.body, weight: .semibold)
        arrangedWidth = -1
        needsLayout = true
        needsDisplay = true
    }

    /// QA: the fonts it draws with.
    var qaFonts: [String] { [font.fontName, currentFont.fontName] }

    // MARK: Layout and drawing

    override func layout() {
        super.layout()
        guard bounds.width != arrangedWidth else { return }
        arrange()
    }

    private let pad = Theme.Space.s
    private let iconSide: CGFloat = 14
    private let ejectSide: CGFloat = 16
    private let gap = Theme.Space.xs

    private func chipWidth(_ d: Drive) -> CGFloat {
        let text = min(150, textWidth(d.name.singleLine, font: d.path == current ? currentFont : font))
        return pad + iconSide + gap + text + (d.ejectable ? gap + ejectSide : 0) + pad
    }

    /// Left to right; what doesn't fit goes behind "»" at the right end, the current drive kept in view.
    private func arrange() {
        let before = shown.map(\.rect), names = shown, more = overflowRect, forced = arrangedWidth < 0
        arrangedWidth = bounds.width
        let overflowW: CGFloat = 26
        let edge = Theme.Space.s
        var x = edge
        var out: [Drive] = []
        var rest: [Drive] = []
        let widths = drives.map(chipWidth)
        let total = widths.reduce(0, +) + gap * CGFloat(max(0, drives.count - 1)) + 2 * edge
        let room = total > bounds.width ? bounds.width - overflowW - Theme.Space.s : bounds.width
        for (i, d) in drives.enumerated() {
            if rest.isEmpty, x + widths[i] <= room {
                var c = d
                c.rect = NSRect(x: x, y: 3, width: widths[i], height: bounds.height - 6)
                c.ejectRect = d.ejectable ? NSRect(x: c.rect.maxX - pad - ejectSide, y: c.rect.midY - ejectSide / 2, width: ejectSide, height: ejectSide) : .zero
                out.append(c)
                x += widths[i] + gap
            } else {
                rest.append(d)
            }
        }
        // The pane's drive stays in view: it takes the last place.
        if let cur = current, let hidden = rest.firstIndex(where: { $0.path == cur }), !out.isEmpty {
            let gone = out.removeLast()
            rest.remove(at: hidden)
            rest.insert(gone, at: 0)
            var c = drives.first { $0.path == cur }!
            let w = chipWidth(c)
            let start = out.last.map { $0.rect.maxX + gap } ?? edge
            c.rect = NSRect(x: start, y: 3, width: min(w, room - start), height: bounds.height - 6)
            c.ejectRect = c.ejectable ? NSRect(x: c.rect.maxX - pad - ejectSide, y: c.rect.midY - ejectSide / 2, width: ejectSide, height: ejectSide) : .zero
            out.append(c)
        }
        shown = out
        overflow = rest
        overflowRect = rest.isEmpty ? .zero : NSRect(x: bounds.width - overflowW - gap, y: 3, width: overflowW, height: bounds.height - 6)
        // Another width that shows the same drives at the same place draws nothing again.
        guard forced || shown != names || shown.map(\.rect) != before || overflowRect != more else { return }
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    private var overflow: [Drive] = []

    /// The pane is the active one of the key window: its drive takes the light accent, as its current folder does.
    var active = true { didSet { if active != oldValue { needsDisplay = true } } }
    var currentFill: NSColor { active ? (paneTint?.soft ?? Theme.accentOn) : Theme.selectionInactive }

    /// A drive's icon: its sidebar colour; with Location colours, the very shade of the line over a pane on it.
    private func ink(_ d: Drive) -> NSColor {
        guard Theme.locationTheme, let c = d.colour.rgb else { return d.colour }
        return NSColor(PaneTint.shade(c, dark: effectiveAppearance.isDark))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let r = Theme.radius(.small)
        for (i, d) in shown.enumerated() {
            let isCurrent = d.path == current
            if i == dropIndex {
                Theme.accentSoft.setFill()
                Theme.accent.setStroke()
                let p = NSBezierPath(roundedRect: d.rect.insetBy(dx: 0.5, dy: 0.5), xRadius: r, yRadius: r)
                p.fill()
                p.stroke()
            } else if isCurrent {
                currentFill.setFill()
                NSBezierPath(roundedRect: d.rect, xRadius: r, yRadius: r).fill()
            } else if i == hover {
                Theme.surface2.setFill()
                NSBezierPath(roundedRect: d.rect, xRadius: r, yRadius: r).fill()
            }
            var x = d.rect.minX + pad
            let iconRect = NSRect(x: x, y: (d.rect.midY - iconSide / 2).rounded(), width: iconSide, height: iconSide)
            if let logo = d.logo {
                logo.draw(in: iconRect)
            } else if let img = Icons.symbol(d.symbol, size: iconSide, style: .tinted(ink(d))) {
                img.draw(in: iconRect)
            }
            x += iconSide + gap
            let f = isCurrent ? currentFont : font
            let lineH = ceil(f.ascender - f.descender)
            let right = d.ejectable ? d.ejectRect.minX - gap : d.rect.maxX - pad
            let text = NSAttributedString(string: d.name.singleLine, attributes: [.font: f, .foregroundColor: isCurrent || i == hover ? Theme.fg : Theme.fg2, .paragraphStyle: para])
            text.draw(with: NSRect(x: x, y: (d.rect.midY - lineH / 2).rounded(), width: max(0, right - x), height: lineH),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            if d.ejectable {
                if i == hoverEject {
                    Theme.line2.setFill()
                    NSBezierPath(roundedRect: d.ejectRect, xRadius: r, yRadius: r).fill()
                }
                if let img = Icons.symbol("eject.fill", size: 10, style: .tinted(i == hoverEject || isCurrent ? Theme.fg : Theme.muted)) {
                    img.draw(in: NSRect(x: d.ejectRect.midX - 5, y: d.ejectRect.midY - 5, width: 10, height: 10))
                }
            }
        }
        if !overflow.isEmpty {
            let t = NSAttributedString(string: "»", attributes: [.font: Theme.ui(.message, weight: .semibold), .foregroundColor: Theme.muted])
            let s = t.size()
            t.draw(at: NSPoint(x: overflowRect.midX - s.width / 2, y: overflowRect.midY - s.height / 2))
        }
    }

    // MARK: Mouse

    private func index(at p: NSPoint) -> Int? { shown.firstIndex { $0.rect.contains(p) } }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let i = index(at: p)
        let e = i.flatMap { shown[$0].ejectable && shown[$0].ejectRect.contains(p) ? $0 : nil }
        guard i != hover || e != hoverEject else { return }
        hover = i
        hoverEject = e
        if let e {
            toolTip = "Eject \(shown[e].name)"
        } else if let i {
            let d = shown[i]
            toolTip = d.path == current
                ? "\(d.name)\nClick to go to the top of the drive. Drop files here to copy or move them onto it."
                : "\(d.name)\nClick to go back to the last folder you had open on it. Drop files here to copy them onto it (⌘ moves)."
        } else {
            toolTip = overflowRect.contains(p) ? "More drives" : nil
        }
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hover = nil
        hoverEject = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        click(at: convert(event.locationInWindow, from: nil))
    }

    private func click(at p: NSPoint) {
        if overflowRect.contains(p), !overflow.isEmpty {
            let menu = NSMenu()
            for d in overflow {
                let it = ClosureMenuItem(title: d.name.singleLine) { [weak self] in self?.onGo?(d.path) }
                it.image = d.logo ?? Icons.symbol(d.symbol)
                it.toolTip = d.path
                menu.addItem(it)
            }
            menu.popUp(positioning: nil, at: NSPoint(x: overflowRect.minX, y: overflowRect.maxY + 2), in: self)
            return
        }
        guard let i = index(at: p) else { return }
        let d = shown[i]
        if d.ejectable, d.ejectRect.contains(p) { onEject?(d.path) } else { onGo?(d.path) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let i = index(at: convert(event.locationInWindow, from: nil)) else { return nil }
        return menuForDrive?(shown[i].path)
    }

    override func resetCursorRects() {
        for d in shown { addCursorRect(d.rect, cursor: .pointingHand) }
        if !overflow.isEmpty { addCursorRect(overflowRect, cursor: .pointingHand) }
    }

    // MARK: Drop

    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation {
        dragged = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return draggingUpdated(info)
    }

    override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
        var op: NSDragOperation = []
        let i = index(at: convert(info.draggingLocation, from: nil))
        if let i, PathCrumbs.canDrop(dragged, into: shown[i].path) { op = dragOperation(info, into: shown[i].path, urls: dragged) }
        let target = op.isEmpty ? nil : i
        if target != dropIndex {
            dropIndex = target
            needsDisplay = true
        }
        return op
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropIndex = nil
        needsDisplay = true
    }

    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        defer {
            dropIndex = nil
            dragged = []
            needsDisplay = true
        }
        guard let i = dropIndex else { return false }
        let folder = shown[i].path
        return onDrop?(dragged, folder, dragOperation(info, into: folder, urls: dragged) == .copy) ?? false
    }

    // MARK: VoiceOver and Full Keyboard Access

    private lazy var drawn = DrawnControls(self)

    /// The chips are drawn, not views: each one, its ⏏ and "»" as a button to read and press.
    override func accessibilityChildren() -> [Any]? {
        layoutSubtreeIfNeeded()
        var out: [DrawnControls.Item] = []
        for d in shown {
            let here = d.path == current
            out.append(.init(id: d.path, label: d.name.singleLine, help: here ? "Go to the top of the drive" : "Go to the last folder open on it",
                             selected: here, rect: d.rect) { [weak self] in self?.onGo?(d.path) })
            if d.ejectable {
                out.append(.init(id: "eject:" + d.path, label: "Eject \(d.name.singleLine)", rect: d.ejectRect) { [weak self] in self?.onEject?(d.path) })
            }
        }
        if !overflow.isEmpty {
            out.append(.init(id: "more", label: "More drives", role: .menuButton, rect: overflowRect) { [weak self] in
                self.map { $0.click(at: NSPoint(x: $0.overflowRect.midX, y: $0.overflowRect.midY)) }
            })
        }
        return drawn.elements(out)
    }

    // MARK: QA

    var qaNames: [String] { drives.map(\.name) }
    var qaShown: [String] { layoutSubtreeIfNeeded(); return shown.map(\.name) }
    var qaOverflow: [String] { layoutSubtreeIfNeeded(); return overflow.map(\.name) }
    var qaEjectable: [String] { drives.filter(\.ejectable).map(\.name) }
    var qaCurrentInk: String? { drives.first { $0.path == current }.flatMap { ink($0).rgb?.hex } }
    var qaCurrentName: String? { drives.first { $0.path == current }?.name }

    /// A click on the drive with this name (on its ⏏ with `eject`).
    func qaClick(_ name: String, eject: Bool = false) -> Bool {
        layoutSubtreeIfNeeded()
        guard let d = shown.first(where: { $0.name == name }) else { return false }
        if eject {
            guard d.ejectable else { return false }
            click(at: NSPoint(x: d.ejectRect.midX, y: d.ejectRect.midY))
        } else {
            click(at: NSPoint(x: d.rect.minX + pad + 2, y: d.rect.midY))
        }
        return true
    }

    /// What a drop of these files on the drive with this name does, without a drag session.
    func qaDrop(_ paths: [String], on name: String, copy: Bool) -> Bool {
        let urls = paths.map { URL(fileURLWithPath: $0) }
        guard let d = drives.first(where: { $0.name == name }), PathCrumbs.canDrop(urls, into: d.path) else { return false }
        return onDrop?(urls, d.path, copy) ?? false
    }

    func qaMenu(_ name: String) -> NSMenu? {
        guard let d = drives.first(where: { $0.name == name }) else { return nil }
        return menuForDrive?(d.path)
    }
}
