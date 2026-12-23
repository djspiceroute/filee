import AppKit
import FileeCore

/// The folder path above a pane's files, from the home folder (or the volume) down, in the file list's font and size.
/// The current folder is highlighted like a selected row, the separators are red. A click on a folder goes there,
/// a drop on it copies or moves into it (Finder's rules), a click on the current folder or the free space opens the path
/// for typing. 1 view that draws its own text: no subviews, no disk access, a new layout only when the path or the
/// width changes.
final class PathCrumbs: NSView {
    struct Crumb: Equatable {
        let title: String
        /// Nil for "…": the folders that don't fit.
        let path: String?
        var symbol: String? = nil
        var rect = NSRect.zero
    }

    var onGo: ((String) -> Void)?
    var onEdit: (() -> Void)?
    var onDrop: ((_ urls: [URL], _ folder: String, _ copy: Bool) -> Bool)?
    /// Right-click on a folder: its menu (new tab, other pane, copy path, favourites).
    var menuForFolder: ((String) -> NSMenu?)?

    private(set) var path = ""
    private var all: [Crumb] = []
    private(set) var shown: [Crumb] = []
    /// The folders behind "…".
    private var folded: [Crumb] = []
    private var active = true
    private var arrangedWidth: CGFloat = -1
    private var hover: Int?
    /// The "›" after crumb i under the mouse: a click lists the folders inside crumb i (Windows Explorer). It turns
    /// into "▾" under the mouse and while its menu is open. After the current folder too (DJ, 15th December 2026).
    private var hoverSeparator: Int?
    private var openSeparator: Int?
    /// The "›" after the current folder fits in the free space after it. It takes no room from the folders: they fold
    /// as they did without it, and it shows only when the path leaves room for it.
    private var trailFits = false
    private var dropIndex: Int?
    private var dragged: [URL] = []

    private var font = Theme.listFont()
    private var currentFont = Theme.listFont(bold: true)
    private var pad: CGFloat { (font.pointSize * 0.5).rounded() }
    private var separatorWidth: CGFloat { (font.pointSize * 1.15).rounded() }
    private var iconWidth: CGFloat { (font.pointSize * 1.15).rounded() }
    private var icons: [String: NSImage] = [:]

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layerContentsPlacement = .topLeft
        // Views don't clip since macOS 14: a current folder wider than the room drew over the pane's count.
        clipsToBounds = true
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Path")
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

    func show(path: String, active: Bool) {
        if path != self.path {
            self.path = path
            all = Self.crumbs(for: path)
            arrangedWidth = -1
            hover = nil
            needsLayout = true
        }
        self.active = active
        needsDisplay = true
    }

    /// Root first: the home folder, a volume under /Volumes, or the startup disk.
    static func crumbs(for realPath: String) -> [Crumb] {
        let path = ArchiveCache.shared.displayPath(realPath)
        let home = NSHomeDirectory()
        var out: [Crumb]
        var base: String
        if path == home || path.hasPrefix(home + "/") {
            out = [Crumb(title: (home as NSString).lastPathComponent, path: home, symbol: "house")]
            base = home
        } else if path.hasPrefix("/Volumes/"), let name = path.dropFirst(9).split(separator: "/").first {
            base = "/Volumes/" + name
            out = [Crumb(title: String(name), path: base, symbol: "externaldrive")]
        } else {
            out = [Crumb(title: "Macintosh HD", path: "/", symbol: "internaldrive")]
            base = "/"
        }
        for name in path.dropFirst(base.count).split(separator: "/") {
            base = (base as NSString).appendingPathComponent(String(name))
            out.append(Crumb(title: String(name).singleLine, path: base))
        }
        return out.map { Crumb(title: $0.title, path: $0.path.map { ArchiveCache.shared.realPath(forDisplay: $0, from: realPath) }, symbol: $0.symbol) }
    }

    /// Zoom (⌘+ ⌘- ⌘0) or a new font in settings.json.
    func styleChanged() {
        font = Theme.listFont()
        currentFont = Theme.listFont(bold: true)
        icons = [:]
        arrangedWidth = -1
        needsLayout = true
        needsDisplay = true
    }

    // MARK: Layout and drawing

    override func layout() {
        super.layout()
        guard bounds.width != arrangedWidth else { return }
        arrange()
    }

    /// The current folder's label is never narrower than this.
    private static let leastCurrent: CGFloat = 30

    private func width(_ c: Crumb, current: Bool) -> CGFloat {
        let w = textWidth(c.title, font: current ? currentFont : font) + 2 * pad + (c.symbol == nil ? 0 : iconWidth + Theme.Space.xs)
        // The least width counts when the path folds, else a 1-letter folder ("A") ran past the row's end and was cut.
        return current ? max(Self.leastCurrent, w) : w
    }

    /// The room the path needs at its shortest: the root's icon, "…" and the current folder's whole name.
    var leastWidth: CGFloat {
        guard let root = all.first, let last = all.last else { return 0 }
        guard all.count > 1 else { return width(last, current: true) }
        let short = Crumb(title: root.symbol == nil ? root.title : "", path: root.path, symbol: root.symbol)
        let ellipsis = all.count > 2 ? width(Crumb(title: "…", path: nil), current: false) + separatorWidth : 0
        return ceil(width(short, current: false) + separatorWidth + ellipsis + width(last, current: true))
    }

    /// QA: the current folder's name is whole, not cut to "…".
    var qaCurrentWhole: Bool {
        layoutSubtreeIfNeeded()
        guard let last = shown.last else { return false }
        return last.rect.width >= width(last, current: true) - 0.5 && last.rect.maxX <= bounds.width + 0.5
    }

    /// Folds the folders after the root into "…", from the top down, until the rest fits.
    private func arrange() {
        let t = Profile.now
        let before = shown, trail = trailFits, forced = arrangedWidth < 0
        arrangedWidth = bounds.width
        let widths = all.enumerated().map { width($0.element, current: $0.offset == all.count - 1) }
        let ellipsis = Crumb(title: "…", path: nil)
        let ellipsisW = width(ellipsis, current: false)
        func total(_ fold: Int) -> CGFloat {
            let kept = widths.enumerated().filter { $0.offset == 0 || $0.offset > fold }.map(\.element)
            return kept.reduce(0, +) + (fold > 0 ? ellipsisW : 0) + separatorWidth * CGFloat(kept.count - (fold > 0 ? 0 : 1))
        }
        var fold = 0
        while fold < all.count - 2, total(fold) > bounds.width { fold += 1 }
        folded = fold > 0 ? Array(all[1...fold]) : []
        shown = fold > 0 ? [all[0], ellipsis] + all[(fold + 1)...] : all
        // Still too wide (a large zoom, a narrow pane): the root keeps its icon and drops its name; its tooltip has the path.
        if total(fold) > bounds.width, shown.count > 1, shown[0].symbol != nil {
            shown[0] = Crumb(title: "", path: shown[0].path, symbol: shown[0].symbol)
        }
        func need() -> CGFloat {
            shown.indices.reduce(separatorWidth * CGFloat(shown.count - 1)) { $0 + width(shown[$1], current: $1 == shown.count - 1) }
        }
        // Still: the root goes behind "…" too, then "…" goes. The current folder's name is the last to be cut.
        if need() > bounds.width, shown.count > 1, let last = all.last {
            folded = Array(all.dropLast())
            shown = [ellipsis, last]
            if need() > bounds.width { shown = [last] }
        }
        var x: CGFloat = 0
        for i in shown.indices {
            let current = i == shown.count - 1
            let w = current ? max(Self.leastCurrent, min(width(shown[i], current: true), bounds.width - x)) : width(shown[i], current: false)
            shown[i].rect = NSRect(x: x, y: 0, width: w, height: bounds.height)
            x += w + separatorWidth
        }
        trailFits = shown.last?.path != nil && x <= bounds.width + 0.5
        // Another width that shows the same path at the same place draws nothing again.
        if forced || shown != before || trailFits != trail {
            window?.invalidateCursorRects(for: self)
            needsDisplay = true
        }
        Profile.mark("path crumbs", t)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        icons = [:]
        needsDisplay = true
    }

    private func icon(_ name: String) -> NSImage? {
        if let i = icons[name] { return i }
        let i = Icons.symbol(name, size: (font.pointSize * 1.05).rounded(), style: .tinted(Theme.muted))
        icons[name] = i
        return i
    }

    /// Location colours: the colour of the disk the path is on, for the icon the path starts with. Nil: the plain grey.
    var diskColour: RGB? { didSet { if diskColour != oldValue { needsDisplay = true } } }

    /// The path's first icon (the home folder, a volume, the startup disk), as its drive in the drive bar.
    private var diskInk: NSColor? { diskColour.map { NSColor(PaneTint.shade($0, dark: effectiveAppearance.isDark)) } }
    var qaDiskInk: String? { diskInk?.rgb?.hex }

    private func rootIcon(_ name: String) -> NSImage? {
        guard let diskInk else { return icon(name) }
        return Icons.symbol(name, size: (font.pointSize * 1.05).rounded(), style: .tinted(diskInk))
    }

    var currentFill: NSColor { active ? (paneTint?.soft ?? Theme.accentOn) : Theme.selectionInactive }

    override func draw(_ dirtyRect: NSRect) {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let lineH = ceil(font.ascender - font.descender)
        for (i, c) in shown.enumerated() {
            let current = i == shown.count - 1
            let box = c.rect.insetBy(dx: 0, dy: 1)
            if current, i != dropIndex {
                // The current folder: the light accent in the active pane, grey in the other.
                currentFill.setFill()
                NSBezierPath(roundedRect: box, xRadius: Theme.radius(.small), yRadius: Theme.radius(.small)).fill()
            } else if i == dropIndex {
                Theme.accentSoft.setFill()
                Theme.accent.setStroke()
                let p = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: Theme.radius(.small), yRadius: Theme.radius(.small))
                p.fill()
                p.stroke()
            } else if i == hover, !current {
                Theme.surface2.setFill()
                NSBezierPath(roundedRect: box, xRadius: Theme.radius(.small), yRadius: Theme.radius(.small)).fill()
            }
            var x = c.rect.minX + pad
            if let s = c.symbol, let img = rootIcon(s) {
                let size = img.size
                img.draw(in: NSRect(x: x + (iconWidth - size.width) / 2, y: ((bounds.height - size.height) / 2).rounded(),
                                    width: size.width, height: size.height))
                x += iconWidth + Theme.Space.xs
            }
            let color = current && i != dropIndex ? Theme.fg : (i == hover || i == dropIndex ? Theme.fg : Theme.muted)
            let text = NSAttributedString(string: c.title, attributes: [.font: current ? currentFont : font, .foregroundColor: color, .paragraphStyle: para])
            text.draw(with: NSRect(x: x, y: ((bounds.height - lineH) / 2).rounded(), width: max(0, c.rect.maxX - pad - x), height: lineH),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            if !current || (trailFits && c.path != nil) {
                let lit = i == hoverSeparator || i == openSeparator
                if lit {
                    Theme.surface2.setFill()
                    NSBezierPath(roundedRect: separatorRect(i).insetBy(dx: 1, dy: 1), xRadius: Theme.radius(.small), yRadius: Theme.radius(.small)).fill()
                }
                // "▾" under the mouse or open: the arrow is a menu.
                let sep = NSAttributedString(string: lit ? "▾" : "›", attributes: [.font: currentFont, .foregroundColor: lit ? Theme.fg : Theme.muted])
                let sw = sep.size().width
                let sh = ceil(currentFont.ascender - currentFont.descender)
                sep.draw(at: NSPoint(x: c.rect.maxX + (separatorWidth - sw) / 2, y: ((bounds.height - sh) / 2).rounded()))
            }
        }
    }

    // MARK: Mouse

    private func index(at point: NSPoint) -> Int? {
        shown.firstIndex { $0.rect.contains(point) }
    }

    private func separatorRect(_ i: Int) -> NSRect {
        NSRect(x: shown[i].rect.maxX, y: 0, width: separatorWidth, height: bounds.height)
    }

    /// The "›" under the point, after a folder with a path (not after "…"); after the current folder too.
    private func separator(at point: NSPoint) -> Int? {
        shown.indices.first {
            separatorRect($0).contains(point) && shown[$0].path != nil && ($0 < shown.count - 1 || trailFits)
        }
    }

    /// The folders inside a crumb's folder, A to Z, without invisible ones; the one on the path is checked.
    private func showChildren(of i: Int) {
        guard let menu = childrenMenu(of: i) else { return }
        let r = separatorRect(i)
        openSeparator = i
        needsDisplay = true
        menu.popUp(positioning: nil, at: NSPoint(x: r.minX, y: r.maxY + 2), in: self)
        openSeparator = nil
        needsDisplay = true
    }

    private func childrenMenu(of i: Int) -> NSMenu? {
        guard let folder = shown[i].path else { return nil }
        let next = i + 1 < shown.count ? shown[i + 1].path : nil
        let url = URL(fileURLWithPath: folder)
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        let children = ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? [])
            .filter { u in
                let v = try? u.resourceValues(forKeys: Set(keys))
                return v?.isDirectory == true && v?.isPackage != true
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let menu = NSMenu()
        if children.isEmpty {
            let none = NSMenuItem(title: "No folders inside", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for u in children.prefix(300) {
            let item = NSMenuItem(title: u.lastPathComponent.singleLine, action: #selector(goFolded(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = u.path
            item.image = Icons.symbol("folder")
            if u.path == next { item.state = .on }
            menu.addItem(item)
        }
        return menu
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let sep = separator(at: point)
        if sep != hoverSeparator {
            hoverSeparator = sep
            toolTip = sep == nil ? nil : "Folders inside “\(shown[sep!].title)”"
            needsDisplay = true
        }
        let i = index(at: point)
        guard i != hover else { return }
        hover = i
        if let i, let p = shown[i].path {
            let display = ArchiveCache.shared.displayPath(p)
            toolTip = i == shown.count - 1 ? "\(display)\nClick to type or paste a path to go to." : "\(display)\nClick to go there. Drop files here to move or copy them (⌥ copies)."
        } else {
            toolTip = i == nil ? "Click to type or paste a path to go to." : folded.compactMap(\.path).last.map { ArchiveCache.shared.displayPath($0) }
        }
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hover = nil
        hoverSeparator = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        click(at: convert(event.locationInWindow, from: nil))
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        guard let i = index(at: point), let p = shown[i].path else { return nil }
        return menuForFolder?(p)
    }

    private func click(at point: NSPoint) {
        if let s = separator(at: point) {
            showChildren(of: s)
            return
        }
        guard let i = index(at: point), i < shown.count - 1 else {
            onEdit?()
            return
        }
        guard let p = shown[i].path else {
            showFolded(below: shown[i].rect)
            return
        }
        onGo?(p)
    }

    private func showFolded(below rect: NSRect) {
        let menu = NSMenu()
        for c in folded {
            let item = NSMenuItem(title: c.title, action: #selector(goFolded(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = c.path
            item.image = Icons.symbol("folder")
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.maxY + 2), in: self)
    }

    @objc private func goFolded(_ item: NSMenuItem) {
        if let p = item.representedObject as? String { onGo?(p) }
    }

    override func resetCursorRects() {
        guard let last = shown.last else { return }
        for (i, c) in shown.dropLast().enumerated() {
            addCursorRect(c.rect, cursor: .pointingHand)
            if c.path != nil { addCursorRect(separatorRect(i), cursor: .pointingHand) }
        }
        if trailFits {
            let arrow = separatorRect(shown.count - 1)
            addCursorRect(NSRect(x: last.rect.minX, y: 0, width: last.rect.width, height: bounds.height), cursor: .iBeam)
            addCursorRect(arrow, cursor: .pointingHand)
            addCursorRect(NSRect(x: arrow.maxX, y: 0, width: max(0, bounds.width - arrow.maxX), height: bounds.height), cursor: .iBeam)
        } else {
            addCursorRect(NSRect(x: last.rect.minX, y: 0, width: max(0, bounds.width - last.rect.minX), height: bounds.height), cursor: .iBeam)
        }
    }

    // MARK: Drop

    /// False for a drop that would do nothing or harm: onto an item itself, into the folder that holds it, into its own subfolder.
    static func canDrop(_ urls: [URL], into folder: String) -> Bool {
        !urls.isEmpty && !urls.contains { u in
            let p = u.path
            return p == folder || (p as NSString).deletingLastPathComponent == folder || folder.hasPrefix(p + "/")
        }
    }

    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation {
        dragged = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return draggingUpdated(info)
    }

    override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
        var op: NSDragOperation = []
        let i = index(at: convert(info.draggingLocation, from: nil))
        if let i, let folder = shown[i].path, Self.canDrop(dragged, into: folder) { op = dragOperation(info, into: folder, urls: dragged) }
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
        guard let i = dropIndex, let folder = shown[i].path else { return false }
        return onDrop?(dragged, folder, dragOperation(info, into: folder, urls: dragged) == .copy) ?? false
    }

    // MARK: VoiceOver and Full Keyboard Access

    private lazy var drawn = DrawnControls(self)

    /// The path is drawn, not views: each folder, and the "›" menu after it, as a button to read and press.
    override func accessibilityChildren() -> [Any]? {
        layoutSubtreeIfNeeded()
        var out: [DrawnControls.Item] = []
        for (i, c) in shown.enumerated() {
            let current = i == shown.count - 1
            // The root drops its name when the path is long; its folder still has one.
            let name = c.path == nil ? "Folders that don't fit" : c.title.isEmpty ? all.first?.title ?? "" : c.title
            let press = { [weak self] in _ = self?.click(at: NSPoint(x: c.rect.midX, y: c.rect.midY)) }
            out.append(.init(id: c.path ?? "…", label: name, help: current ? "Type or paste a path to go to" : c.path.map { "Go to " + ArchiveCache.shared.displayPath($0) },
                             role: c.path == nil ? .menuButton : .button, selected: current, rect: c.rect, press: press))
            if c.path != nil, !current || trailFits {
                out.append(.init(id: "in:" + (c.path ?? ""), label: "Folders inside \(name)", role: .menuButton, rect: separatorRect(i)) { [weak self] in
                    self?.showChildren(of: i)
                })
            }
        }
        return drawn.elements(out)
    }

    // MARK: QA

    var titles: [String] { shown.map(\.title) }
    var fontSize: CGFloat { font.pointSize }

    /// A click on the crumb with this title, or on the free space after the last one ("").
    func qaClick(_ title: String) -> Bool {
        layoutSubtreeIfNeeded()
        if title.isEmpty {
            click(at: NSPoint(x: bounds.maxX - 2, y: bounds.midY))
            return true
        }
        guard let c = shown.first(where: { $0.title == title }) else { return false }
        click(at: NSPoint(x: c.rect.midX, y: c.rect.midY))
        return true
    }

    /// The menu a click on the ">" after the crumb with this title opens: the folders inside it (the current folder's
    /// too).
    func qaChildrenMenu(after title: String) -> NSMenu? {
        layoutSubtreeIfNeeded()
        guard let i = shown.indices.first(where: { shown[$0].title == title }) else { return nil }
        let r = separatorRect(i)
        guard separator(at: NSPoint(x: r.midX, y: r.midY)) == i else { return nil }
        return childrenMenu(of: i)
    }

    /// QA: whether a "›" follows the current folder (it has room).
    var qaTrailingArrow: Bool {
        layoutSubtreeIfNeeded()
        guard let last = shown.indices.last else { return false }
        let r = separatorRect(last)
        return separator(at: NSPoint(x: r.midX, y: r.midY)) == last && r.maxX <= bounds.width + 0.5
    }

    /// What a drop of these files on the crumb with this title does, without a drag session.
    func qaDrop(_ paths: [String], on title: String, copy: Bool) -> Bool {
        layoutSubtreeIfNeeded()
        let urls = paths.map { URL(fileURLWithPath: $0) }
        guard let folder = shown.first(where: { $0.title == title })?.path, Self.canDrop(urls, into: folder) else { return false }
        return onDrop?(urls, folder, copy) ?? false
    }
}
