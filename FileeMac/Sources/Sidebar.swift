import AppKit
import FileeCore

/// Sidebar sizes, from `sidebarFontSize` in settings.json.
enum SidebarMetrics {
    static var font: CGFloat { CGFloat(Theme.settings.sidebarFontSize) }
    static var rowHeight: CGFloat { (font * 2).rounded() }
    static var headerHeight: CGFloat { (font * 2.3).rounded() }
    static var icon: CGFloat { (font * 1.3).rounded() }
    /// Larger than the sidebar comes: details give way to names.
    static var isLarger: Bool { font > 14 }
    static var detailSize: CGFloat { (font * 0.78).rounded() }
    static var chevron: CGFloat { (font * 0.85).rounded() }
    static var eject: CGFloat { (font * 0.95).rounded() }
    static let indent: CGFloat = 16
    /// What the .inset style adds above every section but the first, compared with .sourceList (20 pt against 13).
    static let insetGap: CGFloat = 7
}

/// Filee draws its own chevrons and indents: every row gets the full width.
/// Keys: ↑↓ move, ←→ fold and unfold (NSOutlineView), ↩ opens, Esc or Tab goes back to the pane.
final class SidebarOutline: NSOutlineView {
    var onOpen: (() -> Void)?
    var onLeave: (() -> Void)?
    /// The row under the pointer.
    let hover = RowHover()

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        hover.track(self)
    }

    /// AppKit may not ask for the tracking areas of a window that never came to the front.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { hover.track(self) }
    }

    override func didAdd(_ rowView: NSTableRowView, forRow row: Int) {
        super.didAdd(rowView, forRow: row)
        hover.rowsChanged()
    }

    override func frameOfOutlineCell(atRow row: Int) -> NSRect { .zero }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case 36, 76: onOpen?()
        case 53, 48: onLeave?()
        default: super.keyDown(with: event)
        }
    }

    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        let cell = super.frameOfCell(atColumn: column, row: row)
        let full = rect(ofRow: row)
        return NSRect(x: full.minX, y: cell.minY, width: full.width, height: cell.height)
    }
}

/// Favourites (a tree from the root), Locations (cloud folders, disks, the Trash) or Volumes, recent folders, tags and
/// the drop stack (SPEC 6). Settings > Sidebar turns Locations, Recent and Tags on and off.
final class SidebarController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    final class Section {
        var title: String
        var rows: [Row] = []
        init(_ title: String) { self.title = title }
    }

    final class Row {
        /// A branch is a folder that holds 2 or more favourites without being one.
        /// A workspace row: its name in `path` (SPEC 3.7).
        enum Kind { case favourite, branch, volume, cloud, trash, recent, tag, stack, workspace }
        let kind: Kind
        let name: String
        /// A tag row: the tag's name.
        let path: String
        let detail: String
        var children: [Row] = []
        var level = 0
        var volumeStyle: VolumeStyle?
        /// A cloud row's full name ("Google Drive (me@gmail.com)"), for its tooltip.
        var fullName = ""
        /// A tag row's colour.
        var tagColour: NSColor?
        init(_ kind: Kind, _ name: String, _ path: String, detail: String = "") {
            self.kind = kind
            self.name = name
            self.path = path
            self.detail = detail
        }
    }

    struct VolumeInfo: Equatable {
        var name: String
        var free: String
        var isLocal: Bool
        var isInternal: Bool
    }

    let scroll = NSScrollView()
    let outline = SidebarOutline()
    unowned let window: BrowserWindowController
    private let favouritesSection = Section("Favourites")
    /// Saved pane setups (SPEC 3.7, settings.json `sidebarWorkspaces`).
    private let workspacesSection = Section("Workspaces")
    /// "Locations" (cloud folders, disks, the Trash) or "Volumes" (disks only), by settings.json `sidebarLocations`.
    private let volumesSection = Section("Locations")
    private let recentSection = Section("Recent")
    private let tagsSection = Section("Tags")
    private let stackSection = Section("Drop Stack")
    /// The sections shown, in order: Recent and Tags can be off.
    private var sections: [Section] = []
    private var volumeObservers: [NSObjectProtocol] = []
    /// True while reload() restores the folded state: the expand and collapse events aren't the user's.
    private var restoring = false

    init(window: BrowserWindowController) {
        self.window = window
        super.init()
        let col = NSTableColumn(identifier: .init("main"))
        col.resizingMask = .autoresizingMask
        outline.addTableColumn(col)
        outline.outlineTableColumn = col
        outline.headerView = nil
        outline.dataSource = self
        outline.setAccessibilityLabel("Sidebar")
        outline.delegate = self
        // Not .sourceList: macOS halves the opacity of its text and icons in a window behind another app's, down to 2:1.
        outline.style = .inset
        outline.draggingDestinationFeedbackStyle = .sourceList
        outline.backgroundColor = Theme.surface
        outline.floatsGroupRows = false
        outline.rowSizeStyle = .custom
        outline.indentationPerLevel = 0
        outline.target = self
        outline.action = #selector(clicked)
        outline.registerForDraggedTypes([.fileURL])
        outline.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: false)
        outline.menu = NSMenu()
        outline.menu?.delegate = self
        outline.onOpen = { [weak self] in
            guard let self, let row = self.outline.item(atRow: self.outline.selectedRow) as? Row else { return }
            self.open(row)
        }
        outline.onLeave = { [weak self] in self?.window.activePane.focusContent() }
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.surface
        scroll.borderType = .noBorder
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            volumeObservers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.cloudsLoaded = nil
                self?.reload()
            })
        }
        reload()
    }

    private var volumeDetails: [String: VolumeInfo] = [:]
    /// The volumes in the sidebar with their colours (mount point, name, colour): the panes' Location colours.
    private(set) var volumeColours: [(root: String, name: String, colour: NSColor)] = []
    /// README screenshots (screenshots.py): these volumes instead of the mounted ones, so no real volume shows.
    var demoVolumes: [(path: String, info: VolumeInfo)]? { didSet { reload() } }
    /// With demoVolumes: these cloud folders instead of this Mac's (none unless given), so no real account shows.
    var demoClouds: [CloudLocation.Entry]? { didSet { reload() } }
    private var detailsLoading = false
    /// The cloud folders, read again at most every 5 seconds (reload runs at every navigation) and at each mount.
    private var clouds: [CloudLocation.Entry] = []
    private var cloudsLoaded: Date?
    private var providerIcons: [String: NSImage] = [:]
    private static var tagDots: [Int: NSImage] = [:]

    private func loadVolumeDetails(_ urls: [URL]) {
        guard !detailsLoading else { return }
        detailsLoading = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var out: [String: VolumeInfo] = [:]
            let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
                                             .volumeIsBrowsableKey, .volumeIsLocalKey, .volumeIsInternalKey]
            for url in urls {
                let v = try? url.resourceValues(forKeys: keys)
                if v?.volumeIsBrowsable == false { continue }
                // A volume that reports nothing shows nothing rather than "0 B". The sidebar is narrow: "free" goes in the tooltip.
                let free = v.flatMap(URL.freeSpace) ?? 0
                out[url.path] = VolumeInfo(name: v?.volumeName ?? url.lastPathComponent, free: free > 0 ? Format.size(free, base1000: Theme.settings.sizeUnitBase1000) : "",
                                           isLocal: v?.volumeIsLocal ?? true, isInternal: v?.volumeIsInternal ?? false)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.detailsLoading = false
                let changed = out != self.volumeDetails
                self.volumeDetails = out
                if changed { self.reload() }
            }
        }
    }

    deinit { volumeObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) } }

    /// The disks (mount point, name, style), for the drive bar above each pane: the same list and colours as the sidebar.
    private(set) var disks: [Row] = []

    func reload() {
        qaReloads += 1
        let app = AppDelegate.shared!
        let s = Theme.settings
        let kept = selectedRow.map { (kind: $0.kind, path: $0.path) }
        let favourites = s.favourites.map { (name: $0.name, path: $0.path.expandingHome) }
        favouritesSection.rows = FavouriteTree.build(favourites, home: NSHomeDirectory()).map { row(for: $0, level: 0) }
        // Volume names and free space are slow on network shares (100+ ms): the list shows at once,
        // the details arrive from a background queue.
        let urls = demoVolumes == nil ? FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? [] : []
        if let demo = demoVolumes {
            for v in demo { volumeDetails[v.path] = v.info }
        }
        let paths = demoVolumes?.map { $0.path } ?? urls.map(\.path)
        let volumes = paths.map { path -> Row in
            let known = volumeDetails[path]
            return Row(.volume, known?.name ?? (path == "/" ? "Macintosh HD" : (path as NSString).lastPathComponent), path, detail: known?.free ?? "")
        }
        let colours = Icons.volumeColours(volumes.filter { $0.path != "/" }.map(\.name))
        volumeColours = volumes.map { (root: $0.path, name: $0.name, colour: colours[$0.name] ?? Theme.folderIcon) }
        for v in volumes {
            let info = volumeDetails[v.path]
            // Location colours: each volume shows the colour its panes take (settings.json can change it).
            let colour = Theme.paneTint(for: v.path, volumes: volumeColours).map { NSColor($0.base) } ?? colours[v.name] ?? Theme.folderIcon
            v.volumeStyle = Icons.volumeStyle(path: v.path, name: v.name, isLocal: info?.isLocal, isInternal: info?.isInternal,
                                              color: colour)
            if v.path == "/", Theme.locationTheme { v.volumeStyle?.color = colour }
        }
        disks = volumes
        if s.sidebarLocations {
            // Locations (SPEC 6): the cloud folders, then the disks, then the Trash. No AirDrop row.
            volumesSection.title = "Locations"
            volumesSection.rows = cloudRows() + volumes + [Row(.trash, "Trash", (NSHomeDirectory() as NSString).appendingPathComponent(".Trash"))]
        } else {
            volumesSection.title = "Volumes"
            volumesSection.rows = volumes
        }
        if demoVolumes == nil { loadVolumeDetails(urls) }
        let recent = RecentFolders.shown(app.state.recent.map(\.expandingHome)) { p in
            // A share that went away can hang a stat: those stay listed (a click says "Not found").
            p.hasPrefix("/Volumes/") || FileManager.default.fileExists(atPath: p)
        }
        recentSection.rows = recent.map { Row(.recent, $0 == "/" ? "Macintosh HD" : ($0 as NSString).lastPathComponent, $0) }
        tagsSection.rows = s.sidebarTags ? tagRows() : []
        stackSection.rows = app.state.dropStack.map { Row(.stack, ($0 as NSString).lastPathComponent, $0) }
        workspacesSection.rows = app.state.workspaces.map { ws in
            let r = Row(.workspace, ws.name, ws.name)
            r.fullName = ws.summary + "\n" + ws.folders.joined(separator: "\n")
            return r
        }
        var shown: [Section] = [favouritesSection]
        if s.sidebarWorkspaces { shown.append(workspacesSection) }
        shown.append(volumesSection)
        if s.sidebarRecent { shown.append(recentSection) }
        if s.sidebarTags { shown.append(tagsSection) }
        shown.append(stackSection)
        sections = shown
        // A favourite on a volume shows the volume's icon.
        let styles = Dictionary(volumes.map { ($0.path, $0.volumeStyle) }, uniquingKeysWith: { a, _ in a })
        func styleFavourites(_ rows: [Row]) {
            for r in rows {
                if let s = styles[r.path] { r.volumeStyle = s }
                styleFavourites(r.children)
            }
        }
        styleFavourites(favouritesSection.rows)
        restoring = true
        outline.reloadData()
        for s in sections { outline.expandItem(s) }
        expandFavourites(favouritesSection.rows, collapsed: Set(app.state.collapsedFavourites))
        restoring = false
        // A volume mounted, renamed or recoloured: the panes on it take its colour, the drive bars list it.
        for p in window.panes {
            p.tintChanged()
            p.drivesChanged()
        }
        // A settings change or a new volume keeps the selected row.
        if let kept {
            for i in 0..<outline.numberOfRows {
                guard let r = outline.item(atRow: i) as? Row, r.kind == kept.kind, r.path == kept.path else { continue }
                outline.selectRowIndexes([i], byExtendingSelection: false)
                break
            }
        }
    }

    /// Locations' cloud folders: each provider's line mark in the accent colour (CloudLocation.symbol), or the icon macOS gives the folder with
    /// "Provider icons in Locations" on. The account goes in grey on the right; the full name is the tooltip.
    private func cloudRows() -> [Row] {
        if let demo = demoClouds ?? (demoVolumes == nil ? nil : []) {
            clouds = demo
        } else if cloudsLoaded.map({ Date().timeIntervalSince($0) > 5 }) ?? true {
            clouds = CloudLocation.list()
            cloudsLoaded = Date()
        }
        return clouds.map { c in
            let r = Row(.cloud, c.provider, c.path, detail: c.account)
            r.fullName = c.title
            return r
        }
    }

    /// The icon macOS shows for a cloud folder (the provider's), as a 64 px bitmap: the raw icon costs megabytes.
    private func providerIcon(_ path: String) -> NSImage {
        if let hit = providerIcons[path] { return hit }
        let icon = Icons.small(NSWorkspace.shared.icon(forFile: path))
        providerIcons[path] = icon
        return icon
    }

    /// Finder's 7 tag colours, in Finder's order, with the names this Mac gives them (a renamed tag keeps its new name).
    private func tagRows() -> [Row] {
        let names = NSWorkspace.shared.fileLabels
        let colours = NSWorkspace.shared.fileLabelColors
        return FinderTags.sidebarOrder.compactMap { i in
            guard i < names.count, i < colours.count else { return nil }
            let r = Row(.tag, names[i], names[i])
            r.tagColour = colours[i]
            r.level = i
            return r
        }
    }

    /// A round dot in a tag's colour, drawn when shown (no bitmap kept).
    private static func tagDot(_ index: Int, colour: NSColor, size: CGFloat) -> NSImage {
        let key = index * 1000 + Int(size)
        if let hit = tagDots[key] { return hit }
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let d = (rect.width * 0.62).rounded()
            let r = NSRect(x: rect.midX - d / 2, y: rect.midY - d / 2, width: d, height: d)
            colour.setFill()
            NSBezierPath(ovalIn: r).fill()
            NSColor.black.withAlphaComponent(0.15).setStroke()
            let ring = NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5))
            ring.lineWidth = 1
            ring.stroke()
            return true
        }
        tagDots[key] = img
        return img
    }

    private func row(for node: FavouriteNode, level: Int) -> Row {
        let r = Row(node.isFavourite ? .favourite : .branch, node.name, node.path)
        r.level = level
        r.children = node.children.map { row(for: $0, level: level + 1) }
        return r
    }

    private func expandFavourites(_ rows: [Row], collapsed: Set<String>) {
        for r in rows where !r.children.isEmpty && !collapsed.contains(r.path) {
            outline.expandItem(r)
            expandFavourites(r.children, collapsed: collapsed)
        }
    }

    /// Selects the row of the active folder in a section (0: Favourites, 1: Locations or Volumes), or its first row
    /// (in Locations, the first disk), and gives the sidebar the keyboard.
    func focus(section index: Int, current: String) {
        var rows: [Row] = []
        func walk(_ list: [Row]) {
            for r in list {
                rows.append(r)
                if outline.isItemExpanded(r) { walk(r.children) }
            }
        }
        walk(index == 0 ? favouritesSection.rows : volumesSection.rows)
        let first = index == 0 ? rows.first : (rows.first { $0.kind == .volume } ?? rows.first)
        guard let target = rows.first(where: { $0.path == current && $0.kind != .tag }) ?? first else { return NSSound.beep() }
        let i = outline.row(forItem: target)
        guard i >= 0 else { return }
        outline.selectRowIndexes([i], byExtendingSelection: false)
        outline.scrollRowToVisible(i)
        outline.window?.makeFirstResponder(outline)
    }

    /// A volume row's icon colour by volume name, as hex (QA: the sidebar and the pane agree).
    func qaVolumeColourHex(_ name: String) -> String? {
        disks.first { $0.name == name }?.volumeStyle?.color.rgb?.hex
    }

    /// The selected row, for QA.
    var selectedRow: Row? { outline.item(atRow: outline.selectedRow) as? Row }

    /// Unfolds the tree down to a favourite and scrolls to it.
    func reveal(_ path: String) {
        if AppDelegate.shared.unfoldFavourites(above: path) { reload() }
        func find(_ rows: [Row]) -> Row? {
            for r in rows {
                if r.path == path, r.kind == .favourite { return r }
                if let hit = find(r.children) { return hit }
            }
            return nil
        }
        guard let r = find(favouritesSection.rows) else { return }
        let i = outline.row(forItem: r)
        if i >= 0 { outline.scrollRowToVisible(i) }
    }

    // MARK: Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if let s = item as? Section { return s.rows.count }
        if let r = item as? Row { return r.children.count }
        return sections.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let s = item as? Section { return s.rows[index] }
        if let r = item as? Row { return r.children[index] }
        return sections[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        item is Section || !((item as? Row)?.children.isEmpty ?? true)
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item is Section }
    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { item is Row }
    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        outlineView.reusedRow(NSUserInterfaceItemIdentifier("sidebarRow")) { SidebarRowView() }
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard let section = item as? Section else { return SidebarMetrics.rowHeight }
        // The titles are laid out from the row's bottom, so a lower row moves only the gap above them.
        return SidebarMetrics.headerHeight - (section === sections.first ? 0 : SidebarMetrics.insetGap)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        let f = SidebarMetrics.font
        if let s = item as? Section {
            let stack = s === stackSection
            let count = stack && !s.rows.isEmpty ? "  ·  \(s.rows.count)" : ""
            let empty = s.rows.isEmpty ? (stack ? "  ·  Drop files here" : (s === workspacesSection ? "  ·  + saves this layout" : "")) : ""
            let title = s.title.uppercased() + count
            let l = label(title + empty, points: (f * 0.78).rounded(), weight: .bold, color: Theme.muted)
            let v = NSTableCellView()
            v.addSubview(l)
            l.frame = NSRect(x: Theme.Space.m, y: 5, width: 400, height: (f * 1.1).rounded())
            if stack, let img = Icons.feature("tray.and.arrow.down", size: (f * 0.9).rounded(), line: Theme.muted) {
                // The drop stack is Filee's own: its symbol before the title (duotone with the accent while that's on).
                let side = (f * 0.9).rounded()
                let icon = NSImageView(image: img)
                icon.skippedByVoiceOver()
                icon.contentTintColor = Theme.muted
                icon.frame = NSRect(x: Theme.Space.m, y: l.frame.midY - side / 2, width: side, height: side)
                v.addSubview(icon)
                l.frame.origin.x = Theme.Space.m + side + Theme.Space.xs
            }
            // Buttons on the right of the title: what the section can do with the mouse.
            var buttons: [ClosureButton] = []
            let hs = (f * 0.9).rounded()
            if s === favouritesSection {
                buttons.append(ClosureButton(symbol: "plus", size: hs, tip: "Add the active pane's folder to Favourites (⇧⌘F)") { [weak self] in
                    guard let self else { return }
                    self.window.toggleFavourite(self.window.activePane.path)
                })
                KeyTips.set(buttons[buttons.count - 1], "Add the active pane's folder to Favourites (⇧⌘F)", "toggleFavourite")
            } else if s === workspacesSection {
                buttons.append(ClosureButton(symbol: "plus", size: hs, tip: "Save the window's tabs and layout as a workspace…") { [weak self] in
                    _ = self?.window.perform("saveWorkspace")
                })
            } else if s === recentSection, !s.rows.isEmpty {
                buttons.append(ClosureButton(symbol: "xmark", size: hs, tip: "Clear the recent folders") { AppDelegate.shared.clearRecent() })
            } else if stack, !s.rows.isEmpty {
                buttons.append(ClosureButton(symbol: "doc.on.doc", size: hs, tip: "Copy the stack into the active pane's folder") { [weak self] in _ = self?.window.perform("stackCopyHere") })
                buttons.append(ClosureButton(symbol: "arrow.down.doc", size: hs, tip: "Move the stack into the active pane's folder") { [weak self] in _ = self?.window.perform("stackMoveHere") })
                buttons.append(ClosureButton(symbol: "xmark", size: hs, tip: "Clear the stack (the files stay where they are)") { [weak self] in _ = self?.window.perform("stackClear") })
            }
            let bs = (f * 1.3).rounded()
            var x = outline.bounds.width - Theme.Space.s
            for b in buttons.reversed() {
                b.contentTintColor = Theme.muted
                x -= bs
                b.frame = NSRect(x: x, y: ((SidebarMetrics.headerHeight - bs) / 2).rounded(), width: bs, height: bs)
                b.autoresizingMask = [.minXMargin]
                v.addSubview(b)
                x -= Theme.Space.xs
            }
            if !buttons.isEmpty { l.frame.size.width = max(40, x - l.frame.minX) }
            // Larger text: the hint goes before the title is cut.
            if SidebarMetrics.isLarger, !empty.isEmpty, l.wholeWidth > min(l.frame.width, outline.bounds.width - l.frame.minX - Theme.Space.s) {
                l.stringValue = title
            }
            return v
        }
        guard let row = item as? Row else { return nil }
        let v = SidebarCell()
        v.level = row.kind == .tag ? 0 : row.level
        if let style = row.volumeStyle {
            v.icon.image = style.logo ?? Icons.symbol(style.symbol)
            v.icon.contentTintColor = style.logo == nil ? style.color : nil
        } else {
            switch row.kind {
            case .stack: v.icon.image = Icons.small(NSWorkspace.shared.icon(forFile: row.path))
            case .recent: v.icon.image = Icons.symbol("clock")
            case .favourite: v.icon.image = Icons.symbol(row.path == NSHomeDirectory() ? "house" : "folder")
            case .branch, .volume: v.icon.image = Icons.symbol("folder")
            case .cloud: v.icon.image = Icons.symbol(CloudLocation.symbol(provider: row.name))
            case .trash: v.icon.image = Icons.symbol("trash")
            case .tag: v.icon.image = Self.tagDot(row.level, colour: row.tagColour ?? Theme.muted, size: SidebarMetrics.icon)
            case .workspace: v.icon.image = Icons.symbol("rectangle.split.2x1")
            }
            v.icon.contentTintColor = Theme.folderIcon
            // The workspace opened or saved last: in the accent colour.
            if row.kind == .workspace, AppDelegate.shared.state.currentWorkspace.map({ WorkspaceList.same($0, row.name) }) == true {
                v.icon.contentTintColor = Theme.accent
            }
            // A folder with its own icon (Dropbox) shows it.
            if row.kind == .favourite || row.kind == .branch, let own = Icons.customFolderIcon(row.path) {
                v.icon.image = own
                v.icon.contentTintColor = nil
            }
            if row.kind == .cloud {
                // Each provider's own mark in Phosphor's line style, in the accent colour (CLAUDE.md, Locations); or the
                // icon macOS gives the folder, with "Provider icons in Locations" on.
                if Theme.settings.locationProviderIcons {
                    v.icon.image = providerIcon(row.path)
                    v.icon.contentTintColor = nil
                } else {
                    v.icon.contentTintColor = Theme.accent
                }
            }
            if row.kind == .tag { v.icon.contentTintColor = nil }
        }
        v.name.stringValue = row.name.singleLine
        if row.kind == .stack {
            // Where it is; a file that was moved or deleted since stays listed, greyed, until the stack is cleared.
            let exists = FileManager.default.fileExists(atPath: row.path)
            let display = ArchiveCache.shared.displayPath(row.path).abbreviatingHome
            v.toolTip = exists ? display : "\(display)\nNo longer there: moved or deleted."
            if !exists {
                v.name.textColor = Theme.muted
                v.icon.alphaValue = 0.4
            }
        }
        if row.kind == .branch {
            v.name.textColor = Theme.muted
            // A logo (Dropbox) stays in full colour.
            if v.icon.contentTintColor != nil { v.icon.alphaValue = 0.6 }
        }
        if row.kind == .favourite || row.kind == .branch {
            // Favourites keep a chevron column, so icons line up whether a row has children or not.
            v.chevronColumn = true
            if !row.children.isEmpty {
                v.chevronSize = SidebarMetrics.chevron
                let b = ClosureButton(symbol: "chevron.right", size: v.chevronSize, tip: "Show or hide the favourites inside") { [weak self] in self?.toggle(row) }
                b.setAccessibilityIdentifier("chevron:" + row.path)
                v.chevron = b
                v.setExpanded(outline.isItemExpanded(row))
            }
        }
        if !row.detail.isEmpty {
            let d = label(row.detail, points: SidebarMetrics.detailSize, color: Theme.muted)
            d.alignment = .right
            // A cloud's account (an email) can be long: it gives up room before the provider's name does.
            d.lineBreakMode = .byTruncatingMiddle
            v.detail = d
        }
        // Mounted drives, disk images and shares get an eject button; the startup disk doesn't.
        if Self.isEjectable(row) {
            let b = ClosureButton(symbol: "eject.fill", size: SidebarMetrics.eject, tip: "Eject \(row.name) (⌘E)") { [weak self] in self?.window.eject(row.path) }
            b.setAccessibilityIdentifier("eject:" + row.path)
            KeyTips.set(b, "Eject \(row.name) (⌘E)", "eject")
            v.eject = b
        }
        switch row.kind {
        case .cloud: v.toolTip = row.fullName + "\n" + row.path.abbreviatingHome
        case .tag: v.toolTip = "Files tagged \(row.name), found with Spotlight"
        case .workspace: v.toolTip = "Open the workspace “\(row.name.singleLine)”: " + row.fullName
        case .trash: v.toolTip = "The Trash. Drop files here to move them to the Trash."
        case .stack: break
        default: v.toolTip = row.path.abbreviatingHome + (row.detail.isEmpty ? "" : " · \(row.detail) free")
        }
        return v
    }

    private let place = ListPlace()
    /// QA: how often the rows were read again.
    private(set) var qaReloads = 0

    /// The text size alone: the rows on screen change where they are. No disk, no volumes, no file lists.
    func sizeChanged() {
        place.keep(in: outline) {
            // At once: AppKit slides rows to their new heights, behind the slider.
            Theme.animate(.folder) { outline.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<outline.numberOfRows)) }
            var titles = IndexSet()
            outline.enumerateAvailableRowViews { rv, i in
                guard rv.numberOfColumns > 0, let cell = rv.view(atColumn: 0) as? SidebarCell, let row = self.outline.item(atRow: i) as? Row else {
                    titles.insert(i)
                    return
                }
                if row.kind == .tag { cell.icon.image = Self.tagDot(row.level, colour: row.tagColour ?? Theme.muted, size: SidebarMetrics.icon) }
                cell.resize(expanded: self.outline.isItemExpanded(row))
            }
            // A section's title is made whole for its size.
            outline.reloadData(forRowIndexes: titles, columnIndexes: [0])
        }
    }

    private func toggle(_ row: Row) {
        if outline.isItemExpanded(row) { outline.collapseItem(row) } else { outline.expandItem(row) }
    }

    /// Folds or unfolds the favourite at `path`. False when it has nothing inside.
    @discardableResult
    func toggle(path: String) -> Bool {
        func find(_ rows: [Row]) -> Row? {
            for r in rows {
                if r.path == path { return r }
                if let hit = find(r.children) { return hit }
            }
            return nil
        }
        guard let r = find(favouritesSection.rows), !r.children.isEmpty else { return false }
        toggle(r)
        return true
    }

    func outlineViewItemDidExpand(_ notification: Notification) { folded(notification, collapsed: false) }
    func outlineViewItemDidCollapse(_ notification: Notification) { folded(notification, collapsed: true) }

    private func folded(_ notification: Notification, collapsed: Bool) {
        guard let row = notification.userInfo?["NSObject"] as? Row else { return }
        let i = outline.row(forItem: row)
        (outline.view(atColumn: 0, row: i, makeIfNecessary: false) as? SidebarCell)?.setExpanded(!collapsed)
        guard !restoring else { return }
        AppDelegate.shared.setFavouriteFolded(row.path, collapsed)
    }

    static func isEjectable(_ row: Row) -> Bool {
        row.kind == .volume && row.path.hasPrefix("/Volumes/")
    }

    @objc private func clicked() {
        guard let row = outline.item(atRow: outline.clickedRow) as? Row else { return }
        open(row)
    }

    func open(_ row: Row) {
        if row.kind == .workspace {
            window.openWorkspace(named: row.name)
            return
        }
        if row.kind == .tag {
            showTagged(row.name, in: window.activePane)
            return
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: row.path, isDirectory: &isDir) else {
            window.showMessage("Not found: \(row.path.abbreviatingHome)", error: true)
            return
        }
        if isDir.boolValue, !DirectoryLister.packageExtensions.contains((row.path as NSString).pathExtension.lowercased()) {
            window.activePane.navigate(to: row.path)
        } else {
            window.activePane.navigate(to: (row.path as NSString).deletingLastPathComponent, select: [row.path])
        }
        window.activePane.focusContent()
    }

    /// The files with a Finder tag, in a pane: a Spotlight search of the whole Mac ("tag:Red").
    func showTagged(_ tag: String, in pane: PaneController) {
        window.activate(pane: pane.index)
        pane.search(SearchSpec(text: FinderTags.searchText(tag), base: pane.path))
        pane.focusContent()
    }

    /// A folder row takes a drop unless the folder is missing, or is one of the files, inside one, or already holds them.
    static func rowTakes(_ folder: String, urls: [URL]) -> Bool {
        var isDir: ObjCBool = false
        guard !urls.isEmpty, FileManager.default.fileExists(atPath: folder, isDirectory: &isDir), isDir.boolValue else { return false }
        return !urls.contains { folder == $0.path || folder.hasPrefix($0.path + "/") || $0.deletingLastPathComponent().path == folder }
    }

    // MARK: QA

    private func allRows() -> [Row] {
        func walk(_ rows: [Row]) -> [Row] { rows.flatMap { [$0] + walk($0.children) } }
        return sections.flatMap { walk($0.rows) }
    }

    /// What a drop of these files on the folder row with this path does, without a drag session.
    func qaDrop(_ paths: [String], onRow path: String, copy: Bool) -> Bool {
        let urls = paths.map { URL(fileURLWithPath: $0) }
        guard let row = allRows().first(where: { $0.path == path && $0.kind != .stack && $0.kind != .tag && $0.kind != .workspace }) else { return false }
        if row.kind == .trash { return OperationCenter.shared.trash(urls.map(\.path)) }
        guard Self.rowTakes(row.path, urls: urls) else { return false }
        return window.drop(urls: urls, into: row.path, copy: copy)
    }

    /// A click on the section header button whose tooltip starts with this text (Favourites +, the Drop Stack's buttons).
    func qaHeaderButton(_ tip: String) -> Bool {
        outline.layoutSubtreeIfNeeded()
        for r in 0..<outline.numberOfRows {
            guard outline.item(atRow: r) is Section, let v = outline.view(atColumn: 0, row: r, makeIfNecessary: true) else { continue }
            if let b = v.subviews.compactMap({ $0 as? ClosureButton }).first(where: { $0.toolTip?.hasPrefix(tip) == true }) {
                b.performClick(nil)
                return true
            }
        }
        return false
    }

    /// The Drop Stack's rows, as paths.
    var stackPaths: [String] { stackSection.rows.map(\.path) }

    /// The tree as text ("Home(Dropbox(Family Work))"), with folded rows marked "-", for QA.
    var favouritesOutline: String {
        func text(_ r: Row) -> String {
            let mark = (r.kind == .branch ? "+" : "") + (!r.children.isEmpty && !outline.isItemExpanded(r) ? "-" : "")
            return r.children.isEmpty ? mark + r.name : mark + r.name + "(" + r.children.map(text).joined(separator: " ") + ")"
        }
        return favouritesSection.rows.map(text).joined(separator: " ")
    }

    /// The disks (the Volumes section, or the disks in Locations).
    var volumeRows: [Row] { disks }

    /// QA: the sections shown, by title, and each one's rows, by name ("Locations": ["Dropbox", "Backup", "Trash"]).
    var qaSections: [String] { sections.map(\.title) }
    func qaRows(_ title: String) -> [String] { sections.first { $0.title == title }?.rows.map(\.name) ?? [] }
    /// QA: a row by its name in a section, as a click opens it.
    func qaOpen(_ name: String, in title: String) -> Bool {
        guard let r = sections.first(where: { $0.title == title })?.rows.first(where: { $0.name == name }) else { return false }
        open(r)
        return true
    }
    /// QA: the cell a row draws (its icon, the grey detail, the tooltip).
    func qaCell(_ name: String, in title: String) -> SidebarCell? {
        guard let r = sections.first(where: { $0.title == title })?.rows.first(where: { $0.name == name }) else { return nil }
        return outlineView(outline, viewFor: nil, item: r) as? SidebarCell
    }
    /// QA: a row's right-click menu, by name in a section, inside its groups too (the top level first).
    func qaMenu(_ name: String, in title: String) -> NSMenu? {
        func find(_ rows: [Row]) -> Row? {
            rows.first { $0.name == name } ?? rows.lazy.compactMap { find($0.children) }.first
        }
        guard let r = sections.first(where: { $0.title == title }).flatMap({ find($0.rows) }) else { return nil }
        let menu = NSMenu()
        fill(menu, for: r)
        return MenuImages.decorate(menu)
    }

    /// QA: a section title's right-click menu.
    func qaHeaderMenu(_ title: String) -> NSMenu? {
        guard let s = sections.first(where: { $0.title == title }) else { return nil }
        let menu = NSMenu()
        fill(menu, for: s)
        return MenuImages.decorate(menu)
    }

    private func section(of item: Any?) -> Section? {
        var it = item
        while let current = it {
            if let s = current as? Section { return s }
            it = outline.parent(forItem: current)
        }
        return nil
    }

    // MARK: Drag: folders onto Favourites add them; anything onto the Drop Stack adds it.

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let row = item as? Row, row.kind != .tag, row.kind != .workspace else { return nil }
        return URL(fileURLWithPath: row.path) as NSURL
    }

    /// Dropping files on a folder row (a favourite, a branch, a location, a recent folder) copies or moves them
    /// into it, as on a folder in the file list: copy across volumes, move on the same volume, ⌥ copies, ⌘ moves.
    /// On the Trash, they go to the Trash. Between favourites or on the Favourites title, a folder is pinned; on the
    /// Drop Stack, files are stacked. Tags take nothing (setting tags isn't built).
    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        if info.draggingSource as AnyObject? === outlineView { return [] }
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        if let row = item as? Row, index == NSOutlineViewDropOnItemIndex, row.kind != .stack, let op = dropIntoRow(row, urls: urls, info: info) {
            return op
        }
        guard let section = section(of: item), section === favouritesSection || section === stackSection else { return [] }
        outlineView.setDropItem(section, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return .link
    }

    /// The operation for a drop into a folder row, or nil when the row can't take it (itself, or a folder inside the drag).
    private func dropIntoRow(_ row: Row, urls: [URL], info: NSDraggingInfo) -> NSDragOperation? {
        if row.kind == .tag || row.kind == .workspace { return nil }
        if row.kind == .trash {
            let mask = info.draggingSourceOperationMask
            return !urls.isEmpty && (mask.contains(.move) || mask.contains(.generic) || mask.contains(.delete)) ? .move : nil
        }
        guard Self.rowTakes(row.path, urls: urls) else { return nil }
        let op = dragOperation(info, into: row.path, urls: urls)
        return op.isEmpty ? nil : op
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        if let row = item as? Row, index == NSOutlineViewDropOnItemIndex, row.kind != .stack, let op = dropIntoRow(row, urls: urls, info: info) {
            if row.kind == .trash { return OperationCenter.shared.trash(urls.map(\.path)) }
            return window.drop(urls: urls, into: row.path, copy: op == .copy)
        }
        guard let section = item as? Section else { return false }
        if section === favouritesSection {
            AppDelegate.shared.addFavourites(urls.map(\.path).filter { p in
                var d: ObjCBool = false
                return FileManager.default.fileExists(atPath: p, isDirectory: &d) && d.boolValue
            })
        } else {
            AppDelegate.shared.addToStack(urls.map(\.path))
        }
        return true
    }
}

extension SidebarController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let item = outline.item(atRow: outline.clickedRow)
        if let section = item as? Section { fill(menu, for: section) } else if let row = item as? Row { fill(menu, for: row) }
        MenuImages.decorate(menu)
    }

    /// A section title's right-click menu: the setting that shows or hides that section, opened in Settings (item 76).
    func fill(_ menu: NSMenu, for section: Section) {
        guard let setting = Self.setting(for: section.title) else { return }
        menu.addItem(ClosureMenuItem(title: "\(section.title) Settings…") { SettingsWindowController.shared.show(setting: setting) })
        if section === workspacesSection {
            menu.addItem(ClosureMenuItem(title: "Manage Workspaces…") { [weak self] in _ = self?.window.perform("manageWorkspaces") })
        }
    }

    /// The setting (SettingsCatalog's id) behind a section. The Drop Stack has none: it always shows.
    static func setting(for title: String) -> String? {
        ["Favourites": "favourites", "Workspaces": "sidebarWorkspaces", "Locations": "sidebarLocations", "Volumes": "sidebarLocations",
         "Recent": "sidebarRecent", "Tags": "sidebarTags"][title]
    }

    /// A row's right-click menu: what the row can do, with the mouse.
    func fill(_ menu: NSMenu, for row: Row) {
        func add(_ title: String, _ handler: @escaping () -> Void) {
            let it = ClosureMenuItem(title: title, handler: handler)
            menu.addItem(it)
        }
        if row.kind == .workspace {
            add("Open Workspace") { [weak self] in self?.open(row) }
            add("Update with This Window") { [weak self] in _ = self?.window.saveWorkspace(named: row.name) }
            add("Rename…") { [weak self] in self?.window.askRenameWorkspace(row.name) }
            menu.addItem(.separator())
            add("Delete Workspace") { [weak self] in self?.window.deleteWorkspace(named: row.name) }
            add("Manage Workspaces…") { [weak self] in _ = self?.window.perform("manageWorkspaces") }
            return
        }
        if row.kind == .tag {
            add("Show Files Tagged “\(row.name)”") { [weak self] in self?.open(row) }
            add("Show Them in the Other Pane") { [weak self] in
                guard let self else { return }
                self.showTagged(row.name, in: self.window.showOtherPane())
            }
            menu.addItem(.separator())
            add("Tags Settings…") { SettingsWindowController.shared.show(setting: "sidebarTags") }
            return
        }
        add("Open") { [weak self] in self?.open(row) }
        add("Open in Other Pane") { [weak self] in
            guard let self else { return }
            self.window.showOtherPane().navigate(to: row.path)
        }
        add("Reveal in Finder") { [weak self] in self?.window.revealInFinder([row.path]) }
        switch row.kind {
        case .favourite:
            add("Remove from Favourites") { AppDelegate.shared.removeFavourite(row.path) }
        case .branch, .cloud:
            add("Add to Favourites") { AppDelegate.shared.addFavourites([row.path]) }
        case .volume:
            add("Add to Favourites") { AppDelegate.shared.addFavourites([row.path]) }
            menu.addItem(DiskColourMenu.item(disk: row.name, root: row.path))
            if Self.isEjectable(row) { add("Eject") { [weak self] in self?.window.eject(row.path) } }
        case .trash:
            add("Empty Trash…") { [weak self] in _ = self?.window.perform("emptyTrash") }
        case .stack:
            add("Remove from Drop Stack") { AppDelegate.shared.removeFromStack([row.path]) }
        case .recent:
            add("Add to Favourites") { AppDelegate.shared.addFavourites([row.path]) }
            add("Remove from Recent") { AppDelegate.shared.removeRecent(row.path) }
        case .tag, .workspace:
            break
        }
    }
}

/// A sidebar row: chevron, icon, name, then free space and an eject button at the right edge.
/// Laid out from its own bounds: the cell starts at width 0 and grows to the column.
/// The sidebar's selection, drawn like the file list's: the accent colour while the sidebar has the keyboard, grey when not.
/// Its corners follow settings.json "cornerRadius" (the system's source list selection is always rounded).
final class SidebarRowView: NSTableRowView, PointedRow {
    let hoverTint = HoverTint()

    override func prepareForReuse() {
        super.prepareForReuse()
        hoverTint.pointed = false
        updateHover(animated: false)
    }

    override var isSelected: Bool {
        didSet {
            updateHover(animated: false)
            liftText()
        }
    }

    override var isEmphasized: Bool { didSet { liftText() } }

    var onGlass: Bool { enclosingScrollView?.drawsBackground == false }

    /// Under the pointer, or in the grey selection, the glass is lighter (dark) or darker (light): the small text goes with it.
    func liftText() {
        let on = onGlass && (hoverTint.isShown || (isSelected && !isEmphasized))
        for case let cell as SidebarCell in subviews { cell.lifted = on }
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if subview is SidebarCell { liftText() }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        liftText()
    }

    /// The glass came, went or changed its strength.
    func glassChanged() {
        hoverTint.colour(in: self)
        liftText()
        if isSelected { needsDisplay = true }
    }

    override func layout() {
        super.layout()
        hoverTint.place(in: self)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        hoverTint.colour(in: self)
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        (isEmphasized ? Theme.accentFill : onGlass ? Theme.selectionOnGlass(Theme.settings.glassStrength) : Theme.selectionInactive).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: Theme.Space.xs, dy: 1), xRadius: Theme.radius(.small), yRadius: Theme.radius(.small)).fill()
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        isSelected && isEmphasized ? .emphasized : .normal
    }
}

final class SidebarCell: NSTableCellView {
    let icon = NSImageView()
    let name = label("", points: SidebarMetrics.font, color: Theme.fg)
    var level = 0
    /// Favourites reserve room for a chevron on every row.
    var chevronColumn = false
    var chevron: NSButton? { didSet { if let chevron { addSubview(chevron) } } }
    var chevronSize: CGFloat = 12
    var detail: NSTextField? { didSet { if let detail { addSubview(detail) } } }
    var eject: NSButton? { didSet { if let eject { addSubview(eject) } } }

    init() {
        super.init(frame: .zero)
        name.lineBreakMode = .byTruncatingTail
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.skippedByVoiceOver()
        addSubview(icon)
        addSubview(name)
        textField = name
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The colours set by the sidebar, kept while the row is selected or its text lifted.
    private var normal: (name: NSColor?, detail: NSColor?, tint: NSColor?)?

    /// Selected-text colour (white) on the accent selection.
    override var backgroundStyle: NSView.BackgroundStyle { didSet { recolour() } }

    /// On a tint over the glass: grey text 1 shade stronger, for 4.5:1.
    var lifted = false { didSet { if lifted != oldValue { recolour() } } }

    private func recolour() {
        if backgroundStyle == .emphasized || lifted {
            if normal == nil { normal = (name.textColor, detail?.textColor, icon.contentTintColor) }
        }
        guard let n = normal else { return }
        if backgroundStyle == .emphasized {
            name.textColor = Theme.accentFillText
            detail?.textColor = Theme.accentFillText
            if n.tint != nil { icon.contentTintColor = Theme.accentFillText }
            return
        }
        name.textColor = lifted && n.name == Theme.muted ? Theme.fg2 : n.name
        detail?.textColor = lifted && n.detail == Theme.muted ? Theme.fg2 : n.detail
        icon.contentTintColor = n.tint
        if !lifted { normal = nil }
    }

    /// The sidebar's text size changed.
    func resize(expanded: Bool) {
        name.font = Theme.ui(points: SidebarMetrics.font)
        detail?.font = Theme.ui(points: SidebarMetrics.detailSize)
        chevronSize = SidebarMetrics.chevron
        setExpanded(expanded)
        eject?.image = Icons.symbol("eject.fill", size: SidebarMetrics.eject)
        needsLayout = true
    }

    func setExpanded(_ expanded: Bool) {
        chevron?.image = Icons.symbol(expanded ? "chevron.down" : "chevron.right", size: chevronSize)
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        let s = SidebarMetrics.icon
        var right = w - Theme.Space.s
        if let eject {
            eject.frame = NSRect(x: right - 20, y: ((h - 20) / 2).rounded(), width: 20, height: 20)
            right -= 20 + Theme.Space.xs
        }
        var x = Theme.Space.m + CGFloat(level) * SidebarMetrics.indent
        let nameX = x + (chevronColumn ? 16 : 0) + s + Theme.Space.s
        // Larger text: a detail with too little room beside the whole name goes (the tooltip has it).
        detail?.isHidden = SidebarMetrics.isLarger && detail.map {
            nameX + name.wholeWidth + Theme.Space.s + min(textWidth($0.stringValue, font: $0.font!) + 4, (w * 0.45).rounded()) > right
        } == true
        if let detail, !detail.isHidden {
            // At most 45% of the row: a long account name (Locations) leaves the name its room.
            let dw = min(textWidth(detail.stringValue, font: detail.font!) + 4, (w * 0.45).rounded())
            let dh = ceil(detail.font!.boundingRectForFont.height)
            detail.frame = NSRect(x: right - dw, y: ((h - dh) / 2).rounded(), width: dw, height: dh)
            right -= dw + Theme.Space.s
        }
        if chevronColumn {
            chevron?.frame = NSRect(x: x - 2, y: ((h - 16) / 2).rounded(), width: 16, height: 16)
            x += 16
        }
        icon.frame = NSRect(x: x, y: ((h - s) / 2).rounded(), width: s, height: s)
        x += s + Theme.Space.s
        let nh = ceil(name.font!.ascender - name.font!.descender) + 2
        name.frame = NSRect(x: x, y: ((h - nh) / 2).rounded(), width: max(20, right - x), height: nh)
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, key: String = "", handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: key)
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func run() { handler() }
}

extension URL {
    /// Network shares report 0 for the "important usage" capacity: they fall back to the plain free space.
    static func freeSpace(_ v: URLResourceValues) -> Int64? {
        if let important = v.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return v.volumeAvailableCapacity.map(Int64.init)
    }

    /// Free space on this URL's volume. Slow on network shares: call it off the main thread.
    var volumeFreeSpace: Int64? {
        (try? resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])).flatMap(URL.freeSpace)
    }
}
