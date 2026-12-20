import AppKit
import FileeCore

/// The command bar under the title bar: the everyday file commands as buttons, and the view and layout
/// controls on the right. Mouse-first: every button runs the same command as its key (BrowserWindowController.perform),
/// greys out when the command can't run (`canRun`), and its tooltip names the key.
/// Narrow windows drop the labels first, then the least used buttons.
final class CommandBar: FlippedView {
    enum Kind { case command, menu, toggle }

    struct Item {
        let id: String
        let symbol: String
        let title: String
        let tip: String
        var args: String? = nil
        var kind: Kind = .command
        /// Hidden first when the window is narrow (higher goes first).
        var drop = 0
    }

    /// Left: file commands, in groups. Right: view and layout.
    static let leftGroups: [[Item]] = [
        [Item(id: "newMenu", symbol: "plus.circle", title: "New", tip: "New folder or file", kind: .menu)],
        [Item(id: "cut", symbol: "scissors", title: "Cut", tip: "Cut (⌘X)"),
         Item(id: "copy", symbol: "doc.on.doc", title: "Copy", tip: "Copy (⌘D)"),
         Item(id: "pasteHere", symbol: "doc.on.clipboard", title: "Paste", tip: "Paste here (⌘F)"),
         Item(id: "rename", symbol: "character.cursor.ibeam", title: "Rename", tip: "Rename (⌘R)"),
         Item(id: "trash", symbol: "trash", title: "Trash", tip: "Move to Trash (⌘⌫)")],
        [Item(id: "copyToOther", symbol: "arrow.right.doc.on.clipboard", title: "Copy to Other", tip: "Copy to the other pane (F5)", drop: 2),
         Item(id: "moveToOther", symbol: "arrow.right.square", title: "Move to Other", tip: "Move to the other pane (F6)", drop: 2)],
        [Item(id: "quickLook", symbol: "eye", title: "Quick Look", tip: "Quick Look (Space)", drop: 1),
         Item(id: "info", symbol: "info.circle", title: "Info", tip: "Get Info (⌘I)", drop: 1)],
        [Item(id: "undo", symbol: "arrow.uturn.backward", title: "Undo", tip: "Undo (⌘Z)", drop: 3),
         Item(id: "redo", symbol: "arrow.uturn.forward", title: "Redo", tip: "Redo (⇧⌘Z)", drop: 3)],
    ]

    static let rightGroups: [[Item]] = [
        [Item(id: "searchDisk", symbol: "text.magnifyingglass", title: "Search", tip: "Search the whole Mac with Spotlight (⌥⌘S)", drop: 1),
         Item(id: "toggleFilter", symbol: "magnifyingglass", title: "Filter", tip: "Filter this folder: click, then type (or just type)", kind: .toggle)],
        [Item(id: "typeMenu", symbol: "line.3.horizontal.decrease", title: "Type", tip: "Show only 1 kind of file (folders stay)", kind: .menu),
         Item(id: "sortMenu", symbol: "arrow.up.arrow.down", title: "Sort", tip: "Sort this folder", kind: .menu)],
        [Item(id: "viewList", symbol: "list.bullet", title: "", tip: "View as List (⌘5)", kind: .toggle),
         Item(id: "viewColumns", symbol: "rectangle.split.3x1", title: "", tip: "View as Columns (⌘4)", kind: .toggle),
         Item(id: "viewThumbnails", symbol: "square.grid.2x2", title: "", tip: "View as Thumbnails (⌘3)", kind: .toggle),
         Item(id: "viewSizes", symbol: "filee.sizeBrowser", title: "", tip: "View as Size Browser: largest first (⌘6)", kind: .toggle)],
        [Item(id: "toggleHidden", symbol: "eye.slash", title: "", tip: "Show or hide invisible files (⇧⌘I)", kind: .toggle, drop: 1),
         Item(id: "toggleDualPane", symbol: "rectangle.split.2x1", title: "", tip: "Single or dual pane (⌘1, ⌘2)", kind: .toggle),
         Item(id: "toggleSidebar", symbol: "sidebar.left", title: "", tip: "Show or hide the sidebar (⌘B)", kind: .toggle),
         Item(id: "togglePreview", symbol: "sidebar.right", title: "", tip: "Show or hide the preview of the selected file", kind: .toggle)],
    ]

    static let height: CGFloat = 34

    /// Runs a command, or asks for the menu of a menu button.
    var onCommand: ((String, String?) -> Void)?
    var menuFor: ((String) -> NSMenu?)?

    private(set) var buttons: [String: NSButton] = [:]
    private var leftViews: [[NSButton]] = []
    private var rightViews: [[NSButton]] = []
    private let line = ColorView(Theme.line)
    private var items: [String: Item] = [:]
    static let features: Set<String> = ["copyToOther", "viewSizes"]

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.surface.cgColor
        leftViews = Self.leftGroups.map { $0.map(make) }
        rightViews = Self.rightGroups.map { $0.map(make) }
        addSubview(line)
    }

    required init?(coder: NSCoder) { fatalError() }

    func appearanceChanged() {
        layer?.backgroundColor = Theme.surface.cgColor
        line.color = Theme.line
    }

    private func make(_ item: Item) -> NSButton {
        // Filee's own features (Copy to Other, Size Browser) are duotone with the accent while that setting is on.
        let image = (Self.features.contains(item.id) ? Icons.feature(item.symbol) : Icons.symbol(item.symbol)) ?? NSImage()
        let b = CommandBarButton(title: item.title, image: image, target: self, action: #selector(clicked(_:)))
        // Borderless, no layer: the bar draws the hover and the on state behind the buttons (a bezel per button cost 5-7 MB).
        b.isBordered = false
        b.bezelStyle = .regularSquare
        b.contentTintColor = Theme.fg2
        b.imagePosition = item.title.isEmpty ? .imageOnly : .imageLeading
        b.imageScaling = .scaleProportionallyDown
        b.font = Theme.ui(12)
        b.toolTip = item.tip
        b.setAccessibilityLabel(item.tip)
        b.identifier = NSUserInterfaceItemIdentifier(item.id)
        b.setAccessibilityLabel(item.title.isEmpty ? item.tip : item.title)
        if item.kind == .toggle { b.setButtonType(.pushOnPushOff) } else { b.setButtonType(.momentaryChange) }
        if item.kind == .menu {
            b.imagePosition = .imageLeading
            b.title = item.title + " ▾"
        }
        buttons[item.id] = b
        items[item.id] = item
        addSubview(b)
        return b
    }

    @objc private func clicked(_ b: NSButton) {
        guard let id = b.identifier?.rawValue, let item = items[id] else { return }
        if item.kind == .menu {
            // A toggle-type state flip doesn't apply; the menu opens under the button.
            guard let menu = menuFor?(id) else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 2), in: b)
            return
        }
        onCommand?(id, item.args)
    }

    /// Enabled and on/off states, from the window. Called after every command, selection and navigation.
    func update(canRun: (String) -> Bool, isOn: (String) -> Bool) {
        for (id, b) in buttons {
            let item = items[id]!
            b.isEnabled = item.kind == .menu || canRun(id)
            if item.kind == .toggle { b.state = isOn(id) ? .on : .off }
        }
        needsDisplay = true
        // An open eye while invisible files show, a crossed one while they're hidden.
        if let hidden = buttons["toggleHidden"] {
            hidden.image = Icons.symbol(hidden.state == .on ? "eye" : "eye.slash")
        }
    }

    /// A menu button's label, red while it narrows the listing (the Type filter).
    func setMenuTitle(_ id: String, _ title: String, highlighted: Bool) {
        guard let b = buttons[id] else { return }
        let t = title + " ▾"
        guard b.title != t || (b.contentTintColor == Theme.accent) != highlighted else { return }
        b.title = t
        b.contentTintColor = highlighted ? Theme.accent : nil
        needsLayout = true
    }

    /// Tooltips that name where the files go: the paste target, the other pane's folder.
    func setTip(_ id: String, _ tip: String) {
        buttons[id]?.toolTip = tip
    }

    // MARK: Hover and on state, drawn by the bar

    private var hovered: NSButton?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let b = buttons.values.first { !$0.isHidden && $0.isEnabled && $0.frame.contains(p) }
        guard b !== hovered else { return }
        hovered = b
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = nil
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        for b in buttons.values where !b.isHidden {
            let on = b.state == .on && items[b.identifier!.rawValue]?.kind == .toggle
            guard on || b === hovered else { continue }
            (on ? Theme.accentSoft : Theme.surface2).setFill()
            NSBezierPath(roundedRect: b.frame, xRadius: Theme.radius(), yRadius: Theme.radius()).fill()
        }
    }

    override func layout() {
        super.layout()
        needsDisplay = true
        let w = bounds.width, h = bounds.height
        line.frame = NSRect(x: 0, y: h - 1, width: w, height: 1)
        let gap: CGFloat = 2, groupGap: CGFloat = 14, pad: CGFloat = 8
        let bh: CGFloat = 26

        // Try with labels, then without, then dropping the least used buttons.
        func width(of groups: [[NSButton]], labels: Bool, maxDrop: Int) -> CGFloat {
            var total: CGFloat = 0
            for g in groups {
                let shown = g.filter { (items[$0.identifier!.rawValue]?.drop ?? 0) <= maxDrop }
                guard !shown.isEmpty else { continue }
                total += shown.reduce(0) { $0 + buttonWidth($1, labels: labels) } + gap * CGFloat(shown.count - 1) + groupGap
            }
            return total
        }
        let rightW = width(of: rightViews, labels: true, maxDrop: 9)
        var labels = true, maxDrop = 9
        let avail = w - pad * 2 - rightW
        if width(of: leftViews, labels: true, maxDrop: 9) > avail {
            labels = false
            while maxDrop > 0, width(of: leftViews, labels: false, maxDrop: maxDrop) > avail { maxDrop -= 1 }
        }
        var x = pad
        // Never under the right-hand group: at the narrowest windows the last buttons hide (their commands stay in
        // the menus and the right-click menu).
        let leftEnd = w - pad - rightW
        for g in leftViews {
            var any = false
            for b in g {
                let item = items[b.identifier!.rawValue]!
                let bw = buttonWidth(b, labels: labels)
                let show = item.drop <= maxDrop && x + bw <= leftEnd
                b.isHidden = !show
                guard show else { continue }
                b.imagePosition = (labels || item.kind == .menu) ? .imageLeading : .imageOnly
                b.frame = NSRect(x: x, y: ((h - bh) / 2).rounded(), width: bw, height: bh)
                x += bw + gap
                any = true
            }
            if any { x += groupGap - gap }
        }
        var rx = w - pad
        for g in rightViews.reversed() {
            for b in g.reversed() {
                let item = items[b.identifier!.rawValue]!
                let show = item.drop == 0 || w > 520
                b.isHidden = !show
                guard show else { continue }
                let bw = buttonWidth(b, labels: true)
                rx -= bw
                b.frame = NSRect(x: rx, y: ((h - bh) / 2).rounded(), width: bw, height: bh)
                rx -= gap
            }
            rx -= groupGap - gap
        }
    }

    private func buttonWidth(_ b: NSButton, labels: Bool) -> CGFloat {
        let item = items[b.identifier!.rawValue]!
        if item.kind == .menu || (labels && !item.title.isEmpty) {
            return ceil(textWidth(b.title, font: b.font ?? Theme.ui(12))) + 34
        }
        return 30
    }
}

/// Works on the first click, also when Filee isn't the active app (as the title bar's buttons do).
final class CommandBarButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
