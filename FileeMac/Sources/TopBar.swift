import AppKit
import FileeCore

/// The top bar (SPEC 3, Top bar): the window's own NSToolbar, 1 row of capsules beside the traffic lights.
/// Back and Forward, the Filee chevrons with the folder's name and its path under it, then the views, Sort, the file
/// commands, Filee's own commands, the panes and the filter field (TopBarLayout). Each group is 1 segmented control,
/// which macOS 26 draws as 1 glass capsule; AppKit puts the groups that don't fit in its » overflow menu.
///
/// Mouse-first: every button runs the command of the same id (BrowserWindowController.perform), greys out when it
/// can't run (`canRun`), shows its on state (`isOn`), and has a tooltip that names its key. Icons only by default;
/// Settings > Window > Words beside toolbar icons (settings.json `toolbarLabels`), or a right-click on any button, puts the
/// words beside them. Customize Toolbar (right-click) drags groups in and out, the old command bar's buttons included.
final class TopBar: NSObject, NSToolbarDelegate, NSSearchFieldDelegate {
    let toolbar = NSToolbar(identifier: "filee.topbar")
    let title = TopBarTitle()

    /// Runs a command; `menuFor` builds a menu button's menu (Sort, Type, Drop Stack) when it opens.
    var onCommand: ((String, String?) -> Void)?
    var menuFor: ((String) -> NSMenu?)?
    /// The filter field's text, as typed (each keystroke). "" clears the filter.
    var onFilter: ((String) -> Void)?
    /// Back to the files after Return or Esc in the filter field.
    var onFilterDone: (() -> Void)?

    /// The capsules in the bar now, by group id (an item made for the Customize palette isn't kept).
    private(set) var segments: [String: TopBarSegments] = [:]
    private(set) var searchItem: NSSearchToolbarItem?
    private var labels = Theme.settings.toolbarLabels

    override init() {
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        // Labels sit inside the capsules (TopBarLayout's words), not under them: our own Icon Only / Icon and Text.
        toolbar.allowsDisplayModeCustomization = false
        toolbar.allowsUserCustomization = true
        // The order the user drags them into, kept by AppKit (user defaults) under the toolbar's identifier. Not in QA
        // and screenshots: they share Filee's user defaults, so they'd read and write Nic's own arrangement.
        toolbar.autosavesConfiguration = ProcessInfo.processInfo.environment["FILEE_QA"] == nil
    }

    // MARK: NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        TopBarLayout.defaultOrder.map(Self.identifier)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        TopBarLayout.allowed.map(Self.identifier) + [.space]
    }

    static func identifier(_ id: String) -> NSToolbarItem.Identifier {
        id == TopBarLayout.flexible ? .flexibleSpace : NSToolbarItem.Identifier("filee." + id)
    }

    static func groupID(_ identifier: NSToolbarItem.Identifier) -> String? {
        let raw = identifier.rawValue
        return raw.hasPrefix("filee.") ? String(raw.dropFirst(6)) : nil
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let id = Self.groupID(identifier) else { return nil }
        switch id {
        case TopBarLayout.title:
            let item = NSToolbarItem(itemIdentifier: identifier)
            // Not a button: no glass under it (WWDC25 "Build an AppKit app with the new design").
            item.isBordered = false
            item.label = "Folder"
            item.paletteLabel = "Folder Name and Path"
            item.view = flag ? title : TopBarTitle()
            item.visibilityPriority = .high
            return item
        case TopBarLayout.filter:
            let item = NSSearchToolbarItem(itemIdentifier: identifier)
            item.label = "Filter"
            item.paletteLabel = "Filter"
            item.toolTip = "Filter this folder: type here (or just type in the files)"
            item.preferredWidthForSearchField = 180
            item.searchField.placeholderString = "Filter"
            item.searchField.sendsSearchStringImmediately = true
            item.searchField.delegate = self
            item.searchField.target = self
            item.searchField.action = #selector(filterChanged(_:))
            item.searchField.setAccessibilityLabel("Filter this folder")
            if flag { searchItem = item }
            return item
        default:
            guard let group = TopBarLayout.group(id) else { return nil }
            let seg = TopBarSegments(group: group, labels: labels)
            seg.target = self
            seg.action = #selector(segmentClicked(_:))
            seg.menu = contextMenu()
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = group.label
            item.paletteLabel = group.label
            item.view = seg
            item.menuFormRepresentation = overflowItem(group)
            // Narrow windows: the extras go into » first, then the file commands; Back/Forward and the views last.
            item.visibilityPriority = ["nav", "views"].contains(id) ? .high : TopBarLayout.defaultOrder.contains(id) ? .standard : .low
            if flag { segments[id] = seg }
            return item
        }
    }

    func toolbarWillAddItem(_ notification: Notification) {
        // The palette's copy of a group is a new item: keep the one that goes into the bar.
        guard let item = notification.userInfo?["item"] as? NSToolbarItem, let id = Self.groupID(item.itemIdentifier) else { return }
        if let seg = item.view as? TopBarSegments { segments[id] = seg }
        if let search = item as? NSSearchToolbarItem { searchItem = search }
        DispatchQueue.main.async { [weak self] in self?.onCommand?("refreshTopBar", nil) }
    }

    func toolbarDidRemoveItem(_ notification: Notification) {
        guard let item = notification.userInfo?["item"] as? NSToolbarItem, let id = Self.groupID(item.itemIdentifier) else { return }
        if segments[id] === item.view { segments[id] = nil }
        if item === searchItem { searchItem = nil }
    }

    // MARK: Clicks

    @objc private func segmentClicked(_ seg: TopBarSegments) {
        let i = seg.selectedSegment
        guard i >= 0, i < seg.group.items.count else { return }
        run(seg.group.items[i].id, in: seg, segment: i)
    }

    /// A click on a button, or QA's stand-in for one.
    private func run(_ id: String, in seg: TopBarSegments, segment: Int) {
        if id.hasSuffix("Menu") {
            guard let menu = menuFor?(id) else { return }
            // Under the button: the capsule's own segment (a 1-button menu group is the whole capsule).
            let x = seg.segmentCount == 1 ? 0 : seg.bounds.width * CGFloat(segment) / CGFloat(seg.segmentCount)
            menu.popUp(positioning: nil, at: NSPoint(x: x, y: seg.isFlipped ? seg.bounds.maxY + 4 : -4), in: seg)
            onCommand?("refreshTopBar", nil)
            return
        }
        onCommand?(id, nil)
        // The click turned the button over by itself: a click on the view that already shows must leave it lit.
        onCommand?("refreshTopBar", nil)
    }

    /// The » menu's entries, by button id: greyed and checked with the capsules (`update`).
    private var overflowEntries: [String: [NSMenuItem]] = [:]

    private func overflowItem(_ group: TopBarLayout.Group) -> NSMenuItem {
        let menu = NSMenu(title: group.label)
        menu.autoenablesItems = false
        for item in group.items {
            let m = ClosureMenuItem(title: item.label) { [weak self] in
                guard let self else { return }
                if item.id.hasSuffix("Menu") {
                    // From the » menu: the menu itself, at the pointer.
                    self.menuFor?(item.id)?.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
                } else {
                    self.onCommand?(item.id, nil)
                }
            }
            m.image = image(for: item)
            m.toolTip = Keymap.shared.tip(item.tip, item.id)
            menu.addItem(m)
            overflowEntries[item.id, default: []].append(m)
        }
        let top = NSMenuItem(title: group.label, action: nil, keyEquivalent: "")
        top.submenu = menu
        return top
    }

    /// The right-click menu on every capsule: the label modes and Customize Toolbar.
    private func contextMenu() -> NSMenu {
        let menu = NSMenu()
        let iconOnly = ClosureMenuItem(title: "Icon Only") { AppDelegate.shared.updateSettings { $0.toolbarLabels = false } }
        let iconText = ClosureMenuItem(title: "Icon and Text") { AppDelegate.shared.updateSettings { $0.toolbarLabels = true } }
        iconOnly.identifier = .init("iconOnly")
        iconText.identifier = .init("iconAndText")
        menu.addItem(iconOnly)
        menu.addItem(iconText)
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Customize Toolbar…") { [weak self] in self?.toolbar.runCustomizationPalette(nil) })
        menu.delegate = ContextMenuState.shared
        return menu
    }

    func image(for item: TopBarLayout.Item) -> NSImage? {
        TopBarSegments.image(for: item)
    }

    // MARK: Filter field

    /// What the field last sent: a pane query that differs came from elsewhere (typing in the files, Esc, a new folder).
    private var sentFilter = ""

    @objc private func filterChanged(_ field: NSSearchField) {
        sentFilter = field.stringValue
        onFilter?(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            (control as? NSSearchField)?.stringValue = ""
            onFilter?("")
            onFilterDone?()
            return true
        case #selector(NSResponder.insertNewline(_:)):
            onFilterDone?()
            return true
        default: return false
        }
    }

    /// The field follows the pane's filter (typed in the files, cleared with Esc, another tab), unless it's being typed in.
    /// While the field is being typed in, only a change from elsewhere replaces its text (navigating clears the query).
    func showFilter(_ text: String) {
        guard let field = searchItem?.searchField, field.stringValue != text else { return }
        guard field.currentEditor() == nil || text != sentFilter else { return }
        field.stringValue = text
        sentFilter = text
    }

    // MARK: State

    /// Enabled and on/off states, from the window. Called after every command, selection and navigation.
    func update(canRun: (String) -> Bool, isOn: (String) -> Bool) {
        if labels != Theme.settings.toolbarLabels {
            labels = Theme.settings.toolbarLabels
            for seg in segments.values { seg.showLabels(labels) }
        }
        for seg in segments.values {
            for (i, item) in seg.group.items.enumerated() {
                // A menu button opens its menu any time (Sort, Type); the drop stack's menu greys its own items.
                let enabled = item.id.hasSuffix("Menu") || canRun(item.id)
                if seg.isEnabled(forSegment: i) != enabled { seg.setEnabled(enabled, forSegment: i) }
                let on = item.toggle && isOn(item.id) || seg.highlightedItems.contains(item.id)
                if seg.trackingMode != .momentary { seg.setOn(on, segment: i) }
            }
        }
        // The » menu: the same greying and check marks, for groups that don't fit.
        for (id, entries) in overflowEntries {
            let item = TopBarLayout.group(holding: id)?.items.first { $0.id == id }
            let enabled = id.hasSuffix("Menu") || canRun(id)
            let on = (item?.toggle == true && isOn(id)) ? NSControl.StateValue.on : .off
            for m in entries {
                m.isEnabled = enabled
                m.state = on
            }
        }
    }

    /// A menu button's word, tinted while it narrows the listing (the Type filter).
    func setMenuTitle(_ id: String, _ text: String, highlighted: Bool) {
        guard let seg = segments.values.first(where: { $0.index(of: id) != nil }) else { return }
        if highlighted { seg.highlightedItems.insert(id) } else { seg.highlightedItems.remove(id) }
        seg.setWord(text, for: id)
        if let i = seg.index(of: id), seg.trackingMode != .momentary { seg.setOn(highlighted, segment: i) }
    }

    /// Tooltips that name where the files go: the paste target, the other pane's folder.
    func setTip(_ id: String, _ tip: String) {
        for seg in segments.values {
            if let i = seg.index(of: id), seg.toolTip(forSegment: i) != tip { seg.setToolTip(tip, forSegment: i) }
        }
    }

    /// Another key in the key map: the tooltips that name one follow (the window sets its own through `setTip`).
    func keysChanged() {
        for seg in segments.values {
            for item in seg.group.items {
                let tip = Keymap.shared.tip(item.tip, item.id)
                setTip(item.id, tip)
                for m in overflowEntries[item.id] ?? [] { m.toolTip = tip }
            }
        }
    }

    // MARK: QA

    /// The capsule that holds a button, when its group is in the bar (shown or in the » overflow menu).
    func qaSegments(_ id: String) -> (TopBarSegments, Int)? {
        for seg in segments.values { if let i = seg.index(of: id) { return (seg, i) } }
        return nil
    }

    /// In the bar itself, not in the » overflow menu.
    func qaShown(_ id: String) -> Bool {
        guard let gid = TopBarLayout.group(holding: id)?.id, let seg = segments[gid] else { return false }
        let visible = toolbar.visibleItems?.contains { Self.groupID($0.itemIdentifier) == gid } ?? false
        return visible && !seg.isHiddenOrHasHiddenAncestor && seg.window != nil
    }

    /// The groups in the bar, left to right, and those of them AppKit has put in the » overflow menu.
    var qaLayout: (items: [String], overflow: [String]) {
        let ids = toolbar.items.compactMap { Self.groupID($0.itemIdentifier) ?? ($0.itemIdentifier == .flexibleSpace ? TopBarLayout.flexible : nil) }
        let visible = Set((toolbar.visibleItems ?? []).compactMap { Self.groupID($0.itemIdentifier) })
        return (ids, ids.filter { $0 != TopBarLayout.flexible && !visible.contains($0) })
    }

    func qaEnabled(_ id: String) -> Bool {
        if id == "toggleFilter" { return searchItem != nil }
        guard let hit = qaSegments(id) else { return false }
        return hit.0.isEnabled && hit.0.isEnabled(forSegment: hit.1)
    }

    func qaOn(_ id: String) -> Bool {
        guard let hit = qaSegments(id) else { return false }
        return hit.0.isSelected(forSegment: hit.1)
    }

    func qaWord(_ id: String) -> String? {
        segments.values.first { $0.index(of: id) != nil }?.word(for: id)
    }

    /// A click on the button as the segmented control sends it, or, when its group is in the » overflow menu, on its
    /// item there. Nil when it's not in the bar or greyed; else how it was reached ("bar" or "overflow").
    func qaClick(_ id: String) -> String? {
        guard let hit = qaSegments(id), hit.0.isEnabled(forSegment: hit.1) else { return nil }
        let (seg, i) = hit
        if qaShown(id) {
            // The button isn't turned over first, as a real click does: done from code, it left icons undrawn in the shots.
            seg.selectedSegment = i
            run(seg.group.items[i].id, in: seg, segment: i)
            return "bar"
        }
        guard let gid = TopBarLayout.group(holding: id)?.id,
              let item = toolbar.items.first(where: { Self.groupID($0.itemIdentifier) == gid }),
              let entry = item.menuFormRepresentation?.submenu?.items[i], let action = entry.action else { return nil }
        NSApp.sendAction(action, to: entry.target, from: entry)
        return "overflow"
    }

    /// QA: groups put in the bar as Customize Toolbar does (before the filter field), or taken out.
    func qaInsert(_ ids: [String]) {
        for id in ids where !toolbar.items.contains(where: { Self.groupID($0.itemIdentifier) == id }) {
            let at = toolbar.items.firstIndex { Self.groupID($0.itemIdentifier) == TopBarLayout.filter } ?? toolbar.items.count
            toolbar.insertItem(withItemIdentifier: Self.identifier(id), at: at)
        }
    }

    func qaRemove(_ ids: [String]) {
        for id in ids {
            if let i = toolbar.items.firstIndex(where: { Self.groupID($0.itemIdentifier) == id }) { toolbar.removeItem(at: i) }
        }
    }
}

/// The check mark beside Icon Only or Icon and Text, set when the right-click menu opens.
private final class ContextMenuState: NSObject, NSMenuDelegate {
    static let shared = ContextMenuState()
    func menuNeedsUpdate(_ menu: NSMenu) {
        let labels = Theme.settings.toolbarLabels
        menu.item(withIdentifier: "iconOnly")?.state = labels ? .off : .on
        menu.item(withIdentifier: "iconAndText")?.state = labels ? .on : .off
    }
}

private extension NSMenu {
    func item(withIdentifier id: String) -> NSMenuItem? { items.first { $0.identifier?.rawValue == id } }
}

/// 1 capsule of the top bar: a group's buttons as segments. Works on the first click, also when Filee isn't active.
final class TopBarSegments: QuietSegments {
    let group: TopBarLayout.Group
    /// Menu buttons shown on while they narrow the listing (Type).
    var highlightedItems: Set<String> = []
    /// A menu button's word now ("Images" while the Type filter shows images).
    private var words: [String: String] = [:]

    /// Filee's own features (Copy to Other, Size Browser, the drop stack) are duotone with the accent while that's on.
    static let features: Set<String> = ["copyToOther", "viewSizes", "stackMenu"]

    /// The button's word goes with its icon: a segment has no other name for VoiceOver.
    static func image(for item: TopBarLayout.Item) -> NSImage? {
        Icons.symbol(item.symbol, size: 16, style: features.contains(item.id) ? .feature(line: Theme.fg2) : .template, says: item.label)
    }

    init(group: TopBarLayout.Group, labels: Bool) {
        self.group = group
        super.init(frame: .zero)
        segmentCount = group.items.count
        switch group.style {
        // Not AppKit's .selectOne: it marks the view in grey, and on is the accent everywhere. `update` keeps 1 lit.
        case .selectOne: trackingMode = .selectAny
        // A menu button stays lit while its menu narrows the listing; toggles show their on state.
        case .menu: trackingMode = .selectAny
        case .momentary: trackingMode = group.items.contains(where: \.toggle) ? .selectAny : .momentary
        }
        segmentStyle = .automatic
        controlSize = .large
        // On: a light tint of the accent. The accent itself is the selected row's.
        selectedSegmentBezelColor = Theme.accentOn
        for (i, item) in group.items.enumerated() {
            setImage(Self.image(for: item), forSegment: i)
            setImageScaling(.scaleProportionallyDown, forSegment: i)
            setToolTip(Keymap.shared.tip(item.tip, item.id), forSegment: i)
            if item.id.hasSuffix("Menu") { setShowsMenuIndicator(true, forSegment: i) }
        }
        setAccessibilityLabel(group.label)
        showLabels(labels)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var plainIcons = Set<Int>()

    /// Lights a button. A feature's 2-colour icon would lose its accent on the accent: it's plain while on.
    func setOn(_ on: Bool, segment i: Int) {
        if isSelected(forSegment: i) != on { setSelected(on, forSegment: i) }
        let item = group.items[i]
        // Kept apart from the selection: a click lights the button before this runs.
        guard Self.features.contains(item.id), plainIcons.contains(i) != on else { return }
        if on { plainIcons.insert(i) } else { plainIcons.remove(i) }
        setImage(on ? Icons.symbol(item.symbol, size: 16, style: .template, says: item.label) : Self.image(for: item), forSegment: i)
    }

    func index(of id: String) -> Int? { group.items.firstIndex { $0.id == id } }

    func word(for id: String) -> String? {
        guard let i = index(of: id) else { return nil }
        return words[id] ?? group.items[i].label
    }

    func setWord(_ text: String, for id: String) {
        guard words[id] != text else { return }
        words[id] = text
        showLabels(showsLabels)
    }

    private(set) var showsLabels = false

    /// Icon and Text: the word beside each icon. Icon Only: none (the tooltip names it).
    func showLabels(_ on: Bool) {
        showsLabels = on
        for (i, item) in group.items.enumerated() {
            // A menu button with a word of its own (Type: "Images") always says it: the filter is on.
            let w = words[item.id].flatMap { $0 == item.label ? nil : $0 }
            setLabel(on ? (w ?? item.label) : (w ?? ""), forSegment: i)
            if width(forSegment: i) != 0 { setWidth(0, forSegment: i) }
        }
        invalidateIntrinsicContentSize()
        sizeToFit()
    }
}

/// The folder in the top bar: the Filee chevrons, the folder's name, and its path in grey under it. Not a button
/// (no glass); a drag on it moves the window. The copy button copies the full path.
final class TopBarTitle: NSView {
    let logo = NSImageView()
    let name = label("", size: .control, weight: .bold, color: Theme.fg)
    let path = label("", size: .caption, color: Theme.muted)
    let copyButton = TopBarTitleButton(symbol: "doc.on.doc", tip: "Copy the full path")
    static let width: CGFloat = 240

    override init(frame: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 36))
        // The app icon's chevrons as a template symbol in the text colour (SPEC 3). Never
        // NSApp.applicationIconImage: it decodes 1024 px images and costs 35-65 MB.
        logo.image = Icons.titleBarSymbol
        logo.contentTintColor = .labelColor
        logo.skippedByVoiceOver()
        logo.imageScaling = .scaleProportionallyUpOrDown
        name.textColor = .labelColor
        path.textColor = Theme.muted
        for l in [name, path] {
            l.lineBreakMode = .byTruncatingMiddle
            l.cell?.truncatesLastVisibleLine = true
        }
        name.font = Theme.ui(.control, weight: .bold)
        path.font = Theme.ui(.caption)
        copyButton.contentTintColor = Theme.muted
        for v in [logo, name, path, copyButton] as [NSView] { addSubview(v) }
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        heightAnchor.constraint(equalToConstant: 36).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Only the copy button takes clicks: the rest lets the title bar move and zoom the window.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        return copyButton.frame.contains(p) ? copyButton : nil
    }

    override var mouseDownCanMoveWindow: Bool { true }

    func show(name n: String, path p: String) {
        guard name.stringValue != n || path.stringValue != p else { return }
        name.stringValue = n
        path.stringValue = p
        toolTip = p
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        logo.frame = NSRect(x: 0, y: ((h - 22) / 2).rounded(), width: 22, height: 22)
        let x = logo.frame.maxX + Theme.Space.s
        copyButton.frame = NSRect(x: bounds.width - 20, y: ((h - 18) / 2).rounded(), width: 18, height: 18)
        let tw = copyButton.frame.minX - Theme.Space.xs - x
        // Flipped: false. Name on top, path under it.
        name.frame = NSRect(x: x, y: h / 2, width: tw, height: 17)
        path.frame = NSRect(x: x, y: h / 2 - 15, width: tw, height: 14)
    }
}

/// The copy button beside the folder: works on the first click, also when Filee isn't the active app.
final class TopBarTitleButton: NSButton {
    var onClick: (() -> Void)?

    convenience init(symbol: String, tip: String) {
        self.init(image: Icons.symbol(symbol, size: 14) ?? NSImage(), target: nil, action: nil)
        target = self
        action = #selector(run)
        isBordered = false
        bezelStyle = .regularSquare
        imageScaling = .scaleProportionallyDown
        toolTip = tip
        setAccessibilityLabel(tip)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc private func run() { onClick?() }
}
