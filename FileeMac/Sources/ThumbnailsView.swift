import AppKit
import FileeCore
import QuickLookThumbnailing

/// Thumbnails, made on demand for visible items only, cached up to 64 MB.
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()
    /// Everyone who waits for a picture being made: 2 panes on 1 folder, or a tile scrolled away and back.
    private var inFlight: [String: [(NSImage) -> Void]] = [:]

    init() {
        cache.totalCostLimit = 40 * 1024 * 1024
    }

    func image(for item: FileItem, size: CGFloat, scale: CGFloat, done: @escaping (NSImage) -> Void) -> NSImage? {
        guard !ArchiveCache.shared.leavesArchive(item.path) else { return nil }
        let key = "\(item.path)|\(Int(size))|\(Int(item.modified))" as NSString
        if let img = cache.object(forKey: key) { return img }
        inFlight[key as String, default: []].append(done)
        guard inFlight[key as String]?.count == 1 else { return nil }
        let req = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: size, height: size), scale: scale, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self] rep, _ in
            DispatchQueue.main.async {
                let waiting = self?.inFlight.removeValue(forKey: key as String) ?? []
                guard let cg = rep?.cgImage else { return }
                let img = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale))
                self?.cache.setObject(img, forKey: key, cost: cg.bytesPerRow * cg.height)
                waiting.forEach { $0(img) }
            }
        }
        return nil
    }

    func clear() { cache.removeAllObjects() }
}

final class ThumbItem: NSCollectionViewItem {
    let thumb = NSImageView()
    let name = NSTextField(labelWithString: "")
    let dot = ColorView(Theme.accent)
    let cloud = CloudBadgeView()
    /// Compare Panes' mark, in the top left corner (the new-today dot moves right of it).
    let compare = CompareBadgeView()
    /// The Git tag of a changed file (SPEC 3.9), in the picture's bottom right corner.
    private(set) var git: GitTagView?
    let glow = GlowTint()
    var canStartGlow = true
    var path = ""
    var activePane = true

    /// The name under the picture: folders bold.
    static func font(for it: FileItem?) -> NSFont { Theme.listFont(bold: it?.isFolder == true, size: max(10, Theme.listSize - 1)) }

    /// 2 lines of it.
    static var nameHeight: CGFloat {
        let f = font(for: nil)
        return max(34, 2 * ceil(f.ascender - f.descender + f.leading) + 2)
    }

    /// The whole name. The label shows it in 2 lines, or with "…" in its middle: AppKit drops what doesn't fit, without a sign.
    private(set) var fullName = ""
    private var isFolder = false
    private var fitted: (name: String, font: NSFont, width: CGFloat)?

    func show(_ it: FileItem) {
        fullName = it.name.singleLine
        isFolder = it.isFolder
        name.font = Self.font(for: it)
        fitName()
    }

    func fitName() {
        guard let font = name.font, name.frame.width > 0 else { return name.stringValue = fullName }
        if let f = fitted, f.name == fullName, f.font == font, f.width == name.frame.width { return }
        fitted = (fullName, font, name.frame.width)
        name.stringValue = NameCut.middle(fullName, keepsExtension: !isFolder) { Self.fits($0, font: font, width: name.frame.width) }
    }

    /// Measured by a label like the one that draws it: anything else breaks the lines elsewhere.
    private static let ruler: NSTextField = {
        let l = NSTextField(labelWithString: "")
        l.alignment = .center
        l.lineBreakMode = .byWordWrapping
        l.maximumNumberOfLines = 0
        l.cell?.wraps = true
        return l
    }()

    private static func fits(_ s: String, font: NSFont, width: CGFloat) -> Bool {
        guard textWidth(s, font: font) > width - 8 else { return true }
        ruler.font = font
        ruler.stringValue = s
        func height(_ w: CGFloat) -> CGFloat { ruler.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: w, height: 10_000)).height ?? 0 }
        // Against 1 line of this very text: other scripts' lines are taller.
        return height(width) <= 2.5 * height(100_000)
    }

    override func loadView() {
        let v = ThumbTile()
        v.wantsLayer = true
        v.layer?.cornerRadius = Theme.radius(.medium)
        v.onAppearance = { [weak self] in
            guard let self else { return }
            self.updateSelection()
        }
        thumb.imageScaling = .scaleProportionallyUpOrDown
        name.alignment = .center
        name.lineBreakMode = .byTruncatingMiddle
        name.maximumNumberOfLines = 2
        name.cell?.wraps = true
        name.font = Self.font(for: nil)
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        v.addSubview(thumb)
        v.addSubview(name)
        v.addSubview(dot)
        v.addSubview(cloud)
        v.addSubview(compare)
        // The tile says it all in 1 go: its picture, name and badges aren't read again.
        for part in [thumb, name, cloud, compare] as [NSView] { part.skippedByVoiceOver() }
        view = v
        imageView = thumb
        textField = name
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        path = ""
        canStartGlow = true
        glow.hide()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let b = view.bounds
        let labelH = Self.nameHeight, pad = Theme.Space.xs
        thumb.frame = NSRect(x: pad, y: pad, width: b.width - 2 * pad, height: b.height - labelH - 2 * pad)
        name.frame = NSRect(x: pad, y: b.height - labelH, width: b.width - 2 * pad, height: labelH - 2)
        fitName()
        compare.frame = NSRect(x: pad, y: pad, width: 16, height: 16)
        dot.frame = NSRect(x: compare.isHidden ? 2 * pad : pad + 16 + pad, y: 2 * pad, width: 8, height: 8)
        cloud.frame = NSRect(x: b.width - pad - 16, y: pad, width: 16, height: 16)
        git?.frame = NSRect(x: b.width - pad - 16, y: thumb.frame.maxY - 16, width: 16, height: 16)
        glow.place(in: view, inset: (0, 0), corner: .medium)
    }

    func updateGlow(onScreen: Bool) {
        guard !ArrivalGlow.isEmpty || glow.hasLayer else { return }
        guard !path.isEmpty else {
            glow.hide()
            return
        }
        if let started = ArrivalGlow.started(path) {
            glow.show(path: path, start: started, in: view, inset: (0, 0), corner: .medium,
                      selected: isSelected, activePane: activePane)
            return
        }
        if canStartGlow, onScreen, let started = ArrivalGlow.start(path) {
            glow.show(path: path, start: started, in: view, inset: (0, 0), corner: .medium,
                      selected: isSelected, activePane: activePane)
            return
        }
        glow.hide()
    }

    /// Cloud status in the tile's top right corner (SPEC 3, Cloud status).
    func showCloud(_ badge: CloudStatus.Badge?) {
        cloud.show(badge, size: 16, selected: isSelected && activePane)
    }

    func showCompare(_ path: String, owner: AnyObject?) {
        let e = CompareMarks.entry(for: path, owner: owner)
        compare.show(e, size: 16, selected: isSelected && activePane)
        if e?.mark == .same { view.alphaValue = min(view.alphaValue, Theme.fade) }
        view.toolTip = e?.mark == .same ? e?.detail : nil
        view.needsLayout = true
    }

    func showGit(_ mark: GitMark?) {
        guard mark != git?.mark else { return }
        if git == nil {
            let g = GitTagView()
            view.addSubview(g)
            g.skippedByVoiceOver()
            git = g
        }
        git?.show(mark, selected: isSelected && activePane)
        view.needsLayout = true
    }

    override var isSelected: Bool { didSet { updateSelection() } }
    /// A folder under a drag: a red ring says the files go into it.
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { updateSelection() } }

    func updateSelection() {
        view.layer?.cornerRadius = Theme.radius(.medium)
        let tint = view.paneTint
        let fill = activePane ? (tint?.fill ?? Theme.accentFill) : (tint?.soft ?? Theme.selectionInactive)
        view.layer?.borderWidth = highlightState == .asDropTarget ? 2 : 0
        // In the tile's own theme: Filee's can differ from the Mac's (bug 56).
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.layer?.backgroundColor = isSelected ? fill.cgColor : NSColor.clear.cgColor
            view.layer?.borderColor = Theme.accent.cgColor
        }
        name.textColor = isSelected && activePane ? Theme.accentFillText : Theme.fg
        cloud.setSelected(isSelected && activePane)
        compare.setSelected(isSelected && activePane)
        git?.setSelected(isSelected && activePane)
        glow.colour(in: view, selected: isSelected, activePane: activePane)
    }
}

final class ThumbCollectionView: NSCollectionView, NSSpringLoadingDestination {
    weak var fileDelegate: FileViewDelegate?
    weak var owner: ThumbnailsView?

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.isDisjoint(with: [.command, .control]) {
            switch Int(event.keyCode) {
            case 53: if fileDelegate?.fileViewEscape() == true { return }
            case 51: if fileDelegate?.fileViewBackspace() == true { return }
            case 123, 124, 125, 126, 115, 119, 116, 121: break
            default:
                if let chars = event.characters, let c = chars.unicodeScalars.first,
                   !CharacterSet.controlCharacters.contains(c), c.value < 0xF700,
                   fileDelegate?.fileView(typed: chars) == true { return }
            }
        }
        super.keyDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { fileDelegate?.fileViewBecameFocused() }
        return ok
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        // A grey tile (item 22) is empty space.
        let tile = indexPathForItem(at: p).flatMap { owner?.item(at: $0.item) == nil ? nil : $0 }
        if let ip = tile, !selectionIndexPaths.contains(ip) {
            selectionIndexPaths = [ip]
            owner?.selectionChanged()
        }
        window?.makeFirstResponder(self)
        return fileDelegate?.fileViewMenu(for: tile == nil ? [] : owner?.selectedItems ?? [])
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if event.clickCount == 2, let ip = indexPathForItem(at: convert(event.locationInWindow, from: nil)), let it = owner?.item(at: ip.item) {
            fileDelegate?.fileView(open: it)
        }
    }

    // MARK: Spring-loaded folders (Settings > Browsing). No delay to set: AppKit follows the
    // system's own Accessibility > Pointer Control spring-loading delay, the one Finder uses too.

    private func springLoadTarget(_ draggingInfo: NSDraggingInfo) -> FileItem? {
        let p = convert(draggingInfo.draggingLocation, from: nil)
        guard let ip = indexPathForItem(at: p), let it = owner?.item(at: ip.item), it.isFolder, !ArchiveCache.shared.isInsideResolved(it.path) else { return nil }
        return it
    }

    /// The whole view is 1 spring-loading destination covering every item, so AppKit's own hover
    /// timer doesn't restart on its own when the drag slides from one folder onto another — this
    /// view has to notice the target changed and tell AppKit to restart it.
    private var lastSpringLoadPath: String?

    func springLoadingEntered(_ draggingInfo: NSDraggingInfo) -> NSSpringLoadingOptions {
        let target = springLoadTarget(draggingInfo)
        lastSpringLoadPath = target?.path
        guard Theme.settings.springLoadedFolders, target != nil else { return .disabled }
        return .enabled
    }

    func springLoadingUpdated(_ draggingInfo: NSDraggingInfo) -> NSSpringLoadingOptions {
        guard Theme.settings.springLoadedFolders else { return .disabled }
        guard let target = springLoadTarget(draggingInfo) else {
            lastSpringLoadPath = nil
            return .disabled
        }
        guard target.path == lastSpringLoadPath else {
            // A different folder than the one AppKit has been timing: disable for this update so
            // it restarts the hover delay from scratch.
            lastSpringLoadPath = target.path
            return .disabled
        }
        return .enabled
    }

    func springLoadingExited(_ draggingInfo: NSDraggingInfo) {
        lastSpringLoadPath = nil
        springCue.hide()
    }

    func springLoadingActivated(_ activated: Bool, draggingInfo: NSDraggingInfo) {
        springCue.hide()
        guard activated, let it = springLoadTarget(draggingInfo) else { return }
        fileDelegate?.fileView(open: it)
    }

    private let springCue = SpringCue()

    func springLoadingHighlightChanged(_ draggingInfo: NSDraggingInfo) {
        let p = convert(draggingInfo.draggingLocation, from: nil)
        let r = springLoadTarget(draggingInfo) != nil ? indexPathForItem(at: p).flatMap { item(at: $0)?.view.frame } : nil
        springCue.show(in: self, rect: r, highlight: draggingInfo.springLoadingHighlight)
    }
}

/// The thumbnail grid (⌘3). ⌘+ and ⌘- change the size, per folder.
final class ThumbnailsView: NSObject, FileView, NSCollectionViewDataSource, NSCollectionViewDelegate {
    let scroll = NSScrollView()
    let grid = ThumbCollectionView()
    let layout = NSCollectionViewFlowLayout()
    weak var delegate: FileViewDelegate?
    private var items: [FileItem] = []
    private var dayStart = startOfDay()
    private var activePane = true
    private let itemID = NSUserInterfaceItemIdentifier("thumb")
    private static let placeholderID = NSUserInterfaceItemIdentifier("placeholder")
    /// The grey tiles after the files that have arrived, while a slow folder lists (item 22).
    private var placeholders = 0
    var qaPlaceholders: Int { placeholders }
    /// QA: tiles that asked for a thumbnail of their file, since the view was made.
    private(set) var qaThumbnailAsks = 0
    private var checkingGlow = false

    init(delegate: FileViewDelegate) {
        self.delegate = delegate
        super.init()
        grid.fileDelegate = delegate
        grid.owner = self
        grid.collectionViewLayout = layout
        grid.dataSource = self
        grid.setAccessibilityLabel("Files")
        grid.delegate = self
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.backgroundColors = [Theme.bg]
        grid.register(ThumbItem.self, forItemWithIdentifier: itemID)
        grid.register(PlaceholderTile.self, forItemWithIdentifier: Self.placeholderID)
        grid.register(NoGapIndicator.self, forSupplementaryViewOfKind: NSCollectionView.elementKindInterItemGapIndicator,
                      withIdentifier: Self.gapID)
        grid.registerForDraggedTypes([.fileURL])
        grid.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: false)
        layout.minimumInteritemSpacing = Theme.Space.s
        layout.minimumLineSpacing = Theme.Space.s
        layout.sectionInset = NSEdgeInsets(top: Theme.Space.s, left: Theme.Space.s, bottom: Theme.Space.s, right: Theme.Space.s)
        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.contentView.postsBoundsChangedNotifications = true
        updateSize()
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(arrivalsChanged(_:)), name: ArrivalGlow.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(cloudChanged(_:)), name: CloudStatusCache.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(cloudChanged(_:)), name: CompareMarks.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(gitChanged), name: GitCenter.changed, object: nil)
    }

    var root: NSView { scroll }
    var focusTarget: NSView { grid }

    private var thumbSize: CGFloat {
        let path = delegate?.folderModel.path ?? ""
        return CGFloat(AppDelegate.shared.folderView(for: path)?.thumbnailSize ?? Theme.settings.thumbnailSize) * Theme.zoom
    }

    private func updateSize() {
        let s = thumbSize
        layout.itemSize = NSSize(width: s + 12, height: s + 10 + ThumbItem.nameHeight)
    }

    /// Runs `change` and puts the first tile on screen, or the selected one, back at its height.
    private func keepingPlace(_ change: () -> Void) {
        let clip = scroll.contentView
        func frame(_ ip: IndexPath) -> NSRect? { layout.layoutAttributesForItem(at: ip)?.frame }
        let onScreen = grid.indexPathsForVisibleItems().filter { frame($0).map { $0.maxY > clip.bounds.minY + 1 && $0.minY < clip.bounds.maxY } ?? false }
        guard let kept = onScreen.filter({ grid.selectionIndexPaths.contains($0) }).min() ?? onScreen.min(), let old = frame(kept) else { return change() }
        let below = old.minY - clip.bounds.minY, selected = grid.selectionIndexPaths
        change()
        // reloadData loses the selection.
        if grid.selectionIndexPaths != selected { grid.selectionIndexPaths = selected }
        grid.layoutSubtreeIfNeeded()
        guard let new = frame(kept) else { return }
        var to = clip.bounds
        to.origin.y = new.minY - below
        clip.scroll(to: clip.constrainBoundsRect(to).origin)
        scroll.reflectScrolledClipView(clip)
    }

    func sizeChanged(_ pane: () -> Void) {
        keepingPlace {
            pane()
            let old = layout.itemSize.width
            updateSize()
            // The pictures stay unless the zoom changed their size too.
            guard layout.itemSize.width == old else { return grid.reloadData() }
            for case let cell as ThumbItem in grid.visibleItems() {
                guard let ip = grid.indexPath(for: cell), ip.item < items.count else { continue }
                cell.name.font = ThumbItem.font(for: items[ip.item])
                cell.view.needsLayout = true
            }
        }
        renamer.follow(renameSpot)
    }

    func item(at i: Int) -> FileItem? { i >= 0 && i < items.count ? items[i] : nil }

    private var shownFolder = ""

    func modelChanged(reloaded: Bool) {
        guard let model = delegate?.folderModel else { return }
        // Thumbnails of the folder we left are dropped: only the folder on screen keeps memory.
        if model.historyKey != shownFolder {
            if !shownFolder.isEmpty { ThumbnailCache.shared.clear() }
            shownFolder = model.historyKey
        }
        if reloaded { dayStart = startOfDay() }
        let keep = selectedItems.map(\.path)
        items = model.visible
        updateSize()
        let across = (scroll.contentSize.width / (layout.itemSize.width + layout.minimumInteritemSpacing)).rounded(.up)
        let down = (scroll.contentSize.height / (layout.itemSize.height + layout.minimumLineSpacing)).rounded(.up)
        placeholders = model.loading == .slow ? SlowFolder.placeholders(rows: items.count, fitting: Int(across * down)) : 0
        grid.reloadData()
        if !model.query.isEmpty, let best = model.bestMatch {
            selectVisible(best)
        } else if !keep.isEmpty {
            select(paths: keep, scroll: false)
        }
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count + placeholders }

    static let gapID = NSUserInterfaceItemIdentifier("noGap")

    func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind, at indexPath: IndexPath) -> NSView {
        collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: Self.gapID, for: indexPath)
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        guard indexPath.item < items.count else { return collectionView.makeItem(withIdentifier: Self.placeholderID, for: indexPath) }
        let cell = collectionView.makeItem(withIdentifier: itemID, for: indexPath) as! ThumbItem
        let it = items[indexPath.item]
        cell.path = it.path
        cell.canStartGlow = delegate?.folderModel.isSearch != true
        cell.show(it)
        cell.dot.isHidden = !(Theme.settings.newTodayMarker && it.isNew(since: dayStart))
        cell.showCloud(CloudStatusCache.shared.badge(for: it))
        cell.view.alphaValue = CutState.contains(it.path) ? Theme.fade : 1
        cell.showCompare(it.path, owner: CompareMarks.owner(of: delegate))
        cell.showGit(GitCenter.shared.mark(for: it))
        cell.activePane = activePane
        cell.updateSelection()
        cell.updateGlow(onScreen: false)
        scheduleGlowCheck()
        (cell.view as? ThumbTile)?.words = { [weak self] in
            RowWords.of(it, size: self?.delegate?.folderModel.size(of: it) ?? -1, owner: CompareMarks.owner(of: self?.delegate))
        }
        (cell.view as? ThumbTile)?.open = { [weak self] in self?.delegate?.fileView(open: it) }
        let size = thumbSize
        // A 0-byte file has nothing to preview: Quick Look drew a blank tile, the type icon says what it is.
        // A cloud-only file: its type icon. A Quick Look thumbnail would download it.
        // A file on a network drive: the same, a large image can hold a slow drive (item 21, Settings > Browsing).
        if it.isFolder || it.kind == .other || (it.kind == .file && it.size == 0) || it.isDataless || NetworkFolders.previewsOff(for: it) {
            cell.thumb.image = Icons.icon(for: it, large: true)
        } else {
            qaThumbnailAsks += 1
            let scale = collectionView.window?.backingScaleFactor ?? 2
            if let img = ThumbnailCache.shared.image(for: it, size: size, scale: scale, done: { [weak cell] img in
                if cell?.path == it.path { cell?.thumb.image = img }
            }) {
                cell.thumb.image = img
            } else {
                cell.thumb.image = Icons.icon(for: it, large: true)
            }
        }
        return cell
    }

    func collectionView(_ collectionView: NSCollectionView, shouldSelectItemsAt indexPaths: Set<IndexPath>) -> Set<IndexPath> {
        indexPaths.filter { $0.item < items.count }
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { selectionChanged() }
    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { selectionChanged() }

    func selectionChanged() { delegate?.fileViewSelectionChanged() }

    var selectedItems: [FileItem] {
        grid.selectionIndexPaths.map(\.item).sorted().compactMap { item(at: $0) }
    }

    func leaveScrollBarRoom(_ width: CGFloat) { scroll.leaveScrollBarRoom(width) }

    @discardableResult func reveal(path: String, select: Bool) -> Bool {
        guard let row = items.firstIndex(where: { $0.path == path }) else { return false }
        let ip = IndexPath(item: row, section: 0)
        if select { grid.selectionIndexPaths = [ip]; selectionChanged() }
        grid.layoutSubtreeIfNeeded()
        guard let rect = grid.collectionViewLayout?.layoutAttributesForItem(at: ip)?.frame else { return false }
        scroll.revealFileRect(rect)
        return true
    }

    func select(paths: [String], scroll doScroll: Bool) {
        let set = Set(paths)
        let ips = Set(items.indices.filter { set.contains(items[$0].path) }.map { IndexPath(item: $0, section: 0) })
        grid.selectionIndexPaths = ips
        if doScroll, let first = ips.min() { grid.scrollToItems(at: [first], scrollPosition: .nearestHorizontalEdge) }
        selectionChanged()
    }

    func selectVisible(_ index: Int) {
        guard index >= 0, index < items.count else { return }
        let ip = IndexPath(item: index, section: 0)
        grid.selectionIndexPaths = [ip]
        grid.scrollToItems(at: [ip], scrollPosition: .nearestHorizontalEdge)
        selectionChanged()
    }

    func selectLast() { selectVisible(items.count - 1) }

    var targetFolder: String { delegate?.folderModel.path ?? NSHomeDirectory() }
    private lazy var renamer: FloatingRename = {
        let r = FloatingRename()
        r.onCommit = { [weak self] it, name in self?.delegate?.fileView(rename: it, to: name) }
        return r
    }()

    /// Over the selected tile's name.
    func beginInlineRename() -> Bool {
        let ips = grid.selectionIndexPaths
        guard ips.count == 1, let ip = ips.first, let it = item(at: ip.item) else { return false }
        guard !ArchiveCache.shared.isInsideResolved(it.path) else { return false }
        grid.scrollToItems(at: [ip], scrollPosition: .nearestHorizontalEdge)
        guard let spot = renameSpot(ip, it) else { return false }
        renamer.begin(it, in: grid, rect: spot.rect, font: spot.font, alignment: .center)
        return true
    }

    /// Where a tile's name is typed, and in which font.
    private func renameSpot(_ ip: IndexPath, _ it: FileItem) -> (rect: NSRect, font: NSFont)? {
        guard let cell = grid.item(at: ip) as? ThumbItem else { return nil }
        cell.view.layoutSubtreeIfNeeded()
        let r = cell.view.convert(cell.name.frame, to: grid)
        let rect = NSRect(x: r.minX - 6, y: r.minY, width: max(r.width + 12, 140), height: max(22, Theme.listSize + 9))
        return (rect, ThumbItem.font(for: it))
    }

    /// The same for the name being typed now. nil when there is none.
    var renameSpot: (rect: NSRect, font: NSFont)? {
        guard let path = renamer.path, let i = items.firstIndex(where: { $0.path == path }) else { return nil }
        return renameSpot(IndexPath(item: i, section: 0), items[i])
    }
    func expandSelected(_ expand: Bool) -> Bool { false }
    func expandAll(_ expand: Bool) -> Bool { false }

    func styleChanged() {
        updateSize()
        grid.reloadData()
        guard renamer.isEditing else { return }
        grid.layoutSubtreeIfNeeded()
        renamer.follow(renameSpot)
    }

    /// QA: whether a selected tile takes the grey of its own theme when AppKit happens to draw in the other one.
    func qaGreyFollowsTheme(_ name: String) -> Bool {
        guard let cell = grid.visibleItems().compactMap({ $0 as? ThumbItem }).first(where: { $0.fullName == name && $0.isSelected }) else { return false }
        let own = cell.view.effectiveAppearance, was = cell.activePane
        defer {
            cell.activePane = was
            cell.updateSelection()
        }
        cell.activePane = false
        NSAppearance(named: own.isDark ? .aqua : .darkAqua)?.performAsCurrentDrawingAppearance { cell.updateSelection() }
        var want: CGColor?
        own.performAsCurrentDrawingAppearance { want = (cell.view.paneTint?.soft ?? Theme.selectionInactive).cgColor }
        return cell.view.layer?.backgroundColor == want
    }

    /// QA: the badge of each tile on screen, by name ("" for none).
    var qaCloudBadges: [String: String] {
        var out: [String: String] = [:]
        for case let cell as ThumbItem in grid.visibleItems() {
            out[cell.fullName] = cell.cloud.isHidden ? "" : (cell.cloud.badge?.rawValue ?? "")
        }
        return out
    }

    /// Cloud statuses read in the background: the tiles on screen with those paths show their badge again.
    @objc private func cloudChanged(_ n: Notification) {
        guard let paths = n.userInfo?["paths"] as? Set<String> else { return }
        for case let cell as ThumbItem in grid.visibleItems() where paths.contains(cell.path) {
            guard let ip = grid.indexPath(for: cell), ip.item < items.count else { continue }
            cell.showCloud(CloudStatusCache.shared.badge(for: items[ip.item]))
            cell.view.alphaValue = CutState.contains(cell.path) ? Theme.fade : 1
            cell.showCompare(cell.path, owner: CompareMarks.owner(of: delegate))
        }
    }

    /// The Git status is in: the tiles on screen show their tags.
    @objc private func gitChanged() {
        for case let cell as ThumbItem in grid.visibleItems() {
            guard let ip = grid.indexPath(for: cell), ip.item < items.count else { continue }
            cell.showGit(GitCenter.shared.mark(for: items[ip.item]))
        }
    }

    private func scheduleGlowCheck() {
        guard ArrivalGlow.waiting, !checkingGlow else { return }
        checkingGlow = true
        DispatchQueue.main.async { [weak self] in
            self?.checkingGlow = false
            self?.checkArrivals()
        }
    }

    @objc private func scrolled() { checkArrivals() }

    @objc private func arrivalsChanged(_ n: Notification) {
        if let target = n.object as? NSWindow, target !== grid.window { return }
        checkArrivals()
    }

    private func checkArrivals() {
        guard ArrivalGlow.waiting, ArrivalGlow.isSeen(grid) else { return }
        let rect = grid.visibleRect
        for case let cell as ThumbItem in grid.visibleItems() {
            cell.updateGlow(onScreen: cell.view.frame.intersects(rect))
        }
    }

    func activeChanged(_ active: Bool) {
        activePane = active
        for case let cell as ThumbItem in grid.visibleItems() {
            cell.activePane = active
            cell.updateSelection()
        }
    }

    /// ⌘+ / ⌘- in this view: thumbnail size for this folder.
    func resize(by step: Int) {
        guard let path = delegate?.folderModel.path else { return }
        let current = AppDelegate.shared.folderView(for: path)?.thumbnailSize ?? Theme.settings.thumbnailSize
        let next = step == 0 ? Theme.settings.thumbnailSize : min(384, max(64, current * (step > 0 ? 1.25 : 0.8)))
        AppDelegate.shared.rememberThumbnailSize(for: path, next)
        keepingPlace { styleChanged() }
    }

    func screenFrame(of path: String) -> NSRect? {
        guard let i = items.firstIndex(where: { $0.path == path }), let cell = grid.item(at: IndexPath(item: i, section: 0)) as? ThumbItem,
              let window = grid.window else { return nil }
        return window.convertToScreen(cell.thumb.convert(cell.thumb.bounds, to: nil))
    }

    // MARK: Drag and drop

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        guard let item = item(at: indexPath.item) else { return nil }
        let archive = ArchiveCache.shared.isInside(item.path)
        collectionView.setDraggingSourceOperationMask(archive ? .copy : [.copy, .move, .link], forLocal: false)
        collectionView.setDraggingSourceOperationMask(archive ? .copy : [.copy, .move], forLocal: true)
        return item.url as NSURL
    }

    func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo, proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>, dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        let urls = draggingInfo.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        let ip = proposedIndexPath.pointee as IndexPath
        var folder = targetFolder
        if dropOperation.pointee == .on, let it = item(at: ip.item), it.isFolder { folder = it.path } else {
            // Search results come from many folders: a drop goes only onto a folder among them, never "here".
            if delegate?.folderModel.isSearch == true { return [] }
            dropOperation.pointee = .before
        }
        if urls.contains(where: { $0.path == folder }) { return [] }
        if folder == targetFolder, urls.allSatisfy({ $0.deletingLastPathComponent().path == folder }) { return [] }
        return dragOperation(draggingInfo, into: folder, urls: urls)
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo, indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        let urls = draggingInfo.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        var folder = targetFolder
        if dropOperation == .on, let it = item(at: indexPath.item), it.isFolder { folder = it.path } else if delegate?.folderModel.isSearch == true { return false }
        return delegate?.fileView(drop: urls, into: folder, copy: dragOperation(draggingInfo, into: folder, urls: urls) == .copy) ?? false
    }
}
