import AppKit
import FileeCore

/// Compare Panes (roadmap item 8, SPEC 3.8): the marks every file view draws, by path. A window's session sets them;
/// the views read them when they make a row, and redraw the rows on screen when `changed` names their paths.
enum CompareMarks {
    struct Entry: Equatable {
        let mark: PaneCompare.Mark
        /// The tooltip and VoiceOver label: what differs, in words.
        let detail: String
    }

    /// Posted with userInfo["paths"]: Set<String>, the paths whose mark changed (the same key as the cloud badges').
    static let changed = Notification.Name("filee.compareMarksChanged")
    /// Each window's marks, so 2 windows comparing at once don't wipe each other's.
    private static var byOwner: [ObjectIdentifier: [String: Entry]] = [:]

    /// The mark of `path` in 1 window's compare: another window comparing the same folder elsewhere doesn't count.
    static func entry(for path: String, owner: AnyObject?) -> Entry? {
        guard let owner else { return nil }
        return byOwner[ObjectIdentifier(owner)]?[path]
    }

    /// The window of the pane a file view shows: the owner of the marks it draws.
    static func owner(of delegate: FileViewDelegate?) -> AnyObject? { (delegate as? PaneController)?.window }

    static func set(_ marks: [String: Entry], owner: AnyObject) {
        let id = ObjectIdentifier(owner)
        let old = byOwner[id] ?? [:]
        guard old != marks else { return }
        var paths = Set<String>()
        for (p, e) in marks where old[p] != e { paths.insert(p) }
        for p in old.keys where marks[p] == nil { paths.insert(p) }
        byOwner[id] = marks.isEmpty ? nil : marks
        NotificationCenter.default.post(name: changed, object: nil, userInfo: ["paths": paths])
    }

    /// The path's row draws a mark after its name (matching items don't).
    static func hasBadge(_ path: String, owner: AnyObject?) -> Bool {
        entry(for: path, owner: owner).map { symbol($0.mark) != nil } ?? false
    }

    static func symbol(_ m: PaneCompare.Mark) -> String? {
        switch m {
        case .same: return nil
        case .notCompared: return "info.circle"
        case .onlyHere: return "plus.circle"
        case .newer: return "arrow.up.circle"
        case .older: return "arrow.down.circle"
        case .differs: return "notequal.circle"
        }
    }

    /// Each mark has its own symbol: the colour only helps. Filee's text-strength colours, 3:1 or more in Light and Dark
    /// (the system's green and orange are 2.2:1 on white).
    static func tint(_ m: PaneCompare.Mark) -> NSColor {
        switch m {
        case .same, .notCompared, .older: return Theme.muted
        case .onlyHere: return Theme.success
        case .newer: return Theme.warning
        case .differs: return Theme.danger
        }
    }
}

/// The compare mark after a name (list, columns) or in a thumbnail's top left corner.
final class CompareBadgeView: NSImageView {
    private(set) var entry: CompareMarks.Entry?

    override init(frame: NSRect) {
        super.init(frame: frame)
        imageScaling = .scaleProportionallyUpOrDown
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ e: CompareMarks.Entry?, size: CGFloat, selected: Bool = false) {
        entry = e
        guard let e, let symbol = CompareMarks.symbol(e.mark) else {
            isHidden = true
            image = nil
            toolTip = nil
            setAccessibilityLabel(nil)
            return
        }
        isHidden = false
        image = Icons.symbol(symbol, size: size)
        contentTintColor = selected ? Theme.accentFillText : CompareMarks.tint(e.mark)
        toolTip = e.detail
        setAccessibilityLabel(e.mark.title + ": " + e.detail)
    }

    func setSelected(_ selected: Bool) {
        guard let e = entry else { return }
        contentTintColor = selected ? Theme.accentFillText : CompareMarks.tint(e.mark)
    }
}

/// The strip under each pane's path while Compare Panes is on: the pane's counts, Select Differences,
/// Differences Only and End Compare. Every command it holds is also in View > Compare Panes and the right-click menu.
final class CompareBar: NSView {
    let background = ColorView(Theme.accentSoft)
    let stripe = ColorView(Theme.accent)
    let icon = NSImageView()
    /// What differs, beside the buttons.
    let text = label("", size: .body, color: Theme.fg)
    /// What doesn't: matching details, and the folders whose contents aren't compared. Under it, the bar's whole width.
    let matches = label("", size: .caption, color: Theme.fg2)
    // Made when the bar first shows: macOS draws each button through a view tree of its own, in every pane, at every start.
    lazy var selectButton = NSButton(title: "Select Differences", target: nil, action: nil)
    lazy var onlyButton = NSButton(checkboxWithTitle: "Differences Only", target: nil, action: nil)
    lazy var endButton = iconButton("xmark.circle.fill", tip: "End Compare", target: nil, action: #selector(CompareBar.clickEnd))
    var onSelect: (() -> Void)?
    var onOnly: ((Bool) -> Void)?
    var onEnd: (() -> Void)?
    private static let rowHeight: CGFloat = 30
    /// 1 row, or 2 with matches to count.
    var height: CGFloat { matches.stringValue.isEmpty ? Self.rowHeight : Self.rowHeight + 18 }
    /// Both lines as 1, for VoiceOver and QA.
    var summary: String { [text.stringValue, matches.stringValue].filter { !$0.isEmpty }.joined(separator: " · ") }

    init() {
        super.init(frame: .zero)
        icon.image = Icons.symbol("arrow.left.arrow.right")
        icon.contentTintColor = Theme.accent
        icon.skippedByVoiceOver()
        text.lineBreakMode = .byTruncatingTail
        matches.lineBreakMode = .byTruncatingTail
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Compare Panes")
    }

    required init?(coder: NSCoder) { fatalError() }

    private var built = false

    override var isHidden: Bool {
        didSet { if !isHidden { build() } }
    }

    private func build() {
        guard !built else { return }
        built = true
        selectButton.bezelStyle = .rounded
        selectButton.controlSize = .small
        selectButton.font = Theme.ui(.caption)
        selectButton.target = self
        selectButton.action = #selector(clickSelect)
        selectButton.toolTip = "Select what is only here, newer, older or different in this pane"
        onlyButton.controlSize = .small
        onlyButton.font = Theme.ui(.caption)
        onlyButton.target = self
        onlyButton.action = #selector(clickOnly)
        onlyButton.toolTip = "Hide files with matching details, and folders both panes have"
        endButton.target = self
        for v in [background, stripe, icon, text, matches, selectButton, onlyButton, endButton] as [NSView] { addSubview(v) }
        needsLayout = true
    }

    /// `counts` nil: the panes can't be compared now, `note` says why.
    func show(counts: PaneCompare.Counts?, note: String?, differencesOnly: Bool) {
        text.stringValue = counts?.differenceSummary ?? note ?? ""
        text.textColor = counts == nil ? Theme.muted : Theme.fg
        matches.stringValue = counts?.matchSummary ?? ""
        // A narrow pane cuts the lines: the tooltip has them whole.
        toolTip = counts?.summary
        setAccessibilityLabel("Compare Panes: " + summary)
        selectButton.isEnabled = (counts?.differences ?? 0) > 0
        onlyButton.isEnabled = counts != nil
        onlyButton.state = differencesOnly ? .on : .off
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard built else { return }
        let b = bounds
        background.frame = b
        stripe.frame = NSRect(x: 0, y: 0, width: 3, height: b.height)
        let row = Self.rowHeight, gap = Theme.Space.s
        let textX = Theme.Space.m + 16 + Theme.Space.xs
        icon.frame = NSRect(x: Theme.Space.m, y: (row - 16) / 2, width: 16, height: 16)
        endButton.frame = NSRect(x: b.width - gap - 18, y: (row - 18) / 2, width: 18, height: 18)
        // Narrow pane: the checkbox goes first, then Select Differences; the counts always keep their room.
        var right = endButton.frame.minX - gap
        let onlyW = ceil(onlyButton.fittingSize.width), selW = ceil(selectButton.fittingSize.width) + 4
        let textMin: CGFloat = 120
        onlyButton.isHidden = right - onlyW - selW - 2 * gap < textX + textMin
        selectButton.isHidden = right - selW - gap < textX + textMin
        if !onlyButton.isHidden {
            onlyButton.frame = NSRect(x: right - onlyW, y: (row - onlyButton.fittingSize.height) / 2, width: onlyW, height: onlyButton.fittingSize.height)
            right = onlyButton.frame.minX - gap
        }
        if !selectButton.isHidden {
            let h = selectButton.fittingSize.height
            selectButton.frame = NSRect(x: right - selW, y: (row - h) / 2, width: selW, height: h)
            right = selectButton.frame.minX - gap
        }
        let th = ceil(text.intrinsicContentSize.height)
        text.frame = NSRect(x: textX, y: (row - th) / 2, width: max(0, right - textX), height: th)
        matches.isHidden = matches.stringValue.isEmpty
        let mh = ceil(matches.intrinsicContentSize.height)
        matches.frame = NSRect(x: textX, y: row - 3, width: max(0, b.width - textX - gap), height: mh)
    }

    @objc private func clickSelect() { onSelect?() }
    @objc private func clickOnly() { onOnly?(onlyButton.state == .on) }
    @objc fileprivate func clickEnd() { onEnd?() }
}

/// 1 window's Compare Panes: on until it's ended, it follows both panes (another folder, a change on disk, a setting)
/// and compares again each time. Metadata only: names, kinds, sizes and dates from the listings already loaded.
final class CompareSession {
    unowned let window: BrowserWindowController
    var differencesOnly: Bool
    private(set) var result = PaneCompare.Result()
    /// Why the panes can't be compared now (nil when they are).
    private(set) var note: String?

    init(window: BrowserWindowController) {
        self.window = window
        differencesOnly = Theme.settings.compareDifferencesOnly
    }

    /// The items a pane compares: the whole listing, whatever the filter or the type buttons show; invisible files
    /// only while they're shown.
    static func items(of m: FolderModel) -> [FileItem] {
        m.showHidden ? m.items : m.items.filter { !$0.isHidden }
    }

    private(set) var maps = [DifferenceMap(rowCount: 0, items: []), DifferenceMap(rowCount: 0, items: [])]
    private(set) var ticks: DifferenceTicksView?
    private var rowsDirty = true
    private var scheduled = false
    /// QA: how often the rows were walked, and what the last walk cost.
    private(set) var mapBuilds = 0
    private(set) var mapMilliseconds = 0.0

    /// Several model and outline changes in one turn need just one snapshot.
    /// `rows`: which rows show, or their order. Without it only the map's height is looked at.
    func invalidate(rows: Bool = false) {
        rowsDirty = rowsDirty || rows
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window.compare === self else { return }
            self.flushMap()
        }
    }

    func flushMap() {
        scheduled = false
        guard window.compare === self else { return }
        guard window.dualPane, note == nil else {
            removeTicks()
            return
        }
        if rowsDirty {
            let started = Profile.now
            maps = window.panes.enumerated().map { side, pane in
                pane.fileView.comparisonRows(in: pane.folderModel, marks: result.marks(side))
            }
            rowsDirty = false
            mapBuilds += 1
            mapMilliseconds = (Profile.now - started) * 1000
            if maps.allSatisfy({ $0.differences.isEmpty }) {
                removeTicks()
            } else {
                if ticks == nil {
                    ticks = DifferenceTicksView(session: self)
                    window.spine.map = ticks
                }
                window.panes[0].scrollBarRoom = DifferenceTicksView.scrollBarRoom
                ticks?.frame = window.spine.bounds
                ticks?.reproject(force: true)
            }
        } else {
            ticks?.reproject()
        }
    }

    private func removeTicks() {
        window.spine.map = nil
        ticks = nil
        window.panes.first?.scrollBarRoom = 0
    }

    /// A tick's click, and Next and Previous Difference: the item selected in its pane, its twin in the other. One that is
    /// only here keeps the other pane's selection, and scrolls it to where the item would be.
    func jump(side: Int, name: String) {
        guard note == nil, window.dualPane, maps.indices.contains(side), maps[side].row(of: name) != nil else { return }
        let pane = window.panes[side], other = window.panes[1 - side]
        let herePath = (pane.path as NSString).appendingPathComponent(name)
        window.activate(pane: side)
        guard pane.fileView.reveal(path: herePath, select: true) else { return }
        if let twin = result.twin(of: name, side: side) {
            if maps[1 - side].row(of: twin) != nil {
                other.fileView.reveal(path: (other.path as NSString).appendingPathComponent(twin), select: true)
            }
        } else if let anchor = maps[side].neighbour(of: name, in: maps[1 - side], result: result, side: side) {
            other.fileView.reveal(path: (other.path as NSString).appendingPathComponent(anchor), select: false)
        }
        pane.focusContent()
    }

    func step(forward: Bool) {
        flushMap()
        let pane = window.activePane, map = maps[pane.index]
        let row = pane.fileView.selectedComparisonRow(in: map)
        if let item = map.difference(after: row, forward: forward) { jump(side: pane.index, name: item.name) }
    }

    private var refreshing = false

    func refresh() {
        guard !refreshing, window.panes.count == 2 else { return }
        refreshing = true
        defer { refreshing = false }
        // Another tab's folder keeps nothing hidden: Differences Only follows the folders the panes show.
        for p in window.panes { for t in p.tabs where t.folder !== p.folderModel { t.folder.compareHide = [] } }
        let a = window.panes[0].folderModel, b = window.panes[1].folderModel
        if a.isSearch || b.isSearch {
            note = "Compare Panes compares 2 folders, not search results"
        } else if a.error != nil || b.error != nil {
            note = "A folder that can't be read can't be compared"
        } else if a.path == b.path {
            note = "Both panes show the same folder"
        } else if !a.loaded || !b.loaded {
            note = "Reading the folders…"
        } else {
            note = nil
        }
        var marks: [String: CompareMarks.Entry] = [:]
        if note == nil {
            let left = Self.items(of: a), right = Self.items(of: b)
            let o = Theme.settings.compareOptions
            result = PaneCompare.compare(left, right, options: o)
            for (side, items, others) in [(0, left, right), (1, right, left)] {
                let otherByName = Dictionary(others.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
                let ms = result.marks(side)
                for it in items {
                    guard let m = ms[it.name] else { continue }
                    let other = result.twin(of: it.name, side: side).flatMap { otherByName[$0] }
                    marks[it.path] = CompareMarks.Entry(mark: m, detail: PaneCompare.detail(m, item: it, other: other, options: o))
                }
            }
        } else {
            result = PaneCompare.Result()
        }
        CompareMarks.set(marks, owner: window)
        for (i, p) in window.panes.enumerated() {
            let ms = result.marks(i)
            let hide = differencesOnly && note == nil ? Set(ms.filter { !$0.value.isDifference }.map(\.key)) : []
            p.folderModel.compareHide = hide
            p.compareBar.show(counts: note == nil ? result.counts(i) : nil, note: note, differencesOnly: differencesOnly)
            p.layout()
        }
        invalidate(rows: true)
    }

    /// The paths a pane's Select Differences picks: what is only there, newer, older or different, as the pane shows it.
    func differences(in pane: PaneController) -> [String] {
        let ms = result.marks(pane.index)
        return pane.folderModel.visible.filter { ms[$0.name]?.isDifference == true }.map(\.path)
    }

    func end() {
        removeTicks()
        CompareMarks.set([:], owner: window)
        for p in window.panes {
            for t in p.tabs { t.folder.compareHide = [] }
            p.compareBar.isHidden = true
            p.layout()
        }
    }
}

extension BrowserWindowController {
    /// View > Compare Panes, the top bar's Compare button, the right-click menu: on, or off again.
    func toggleCompare() {
        if compare != nil { endCompare(); return }
        if !dualPane { setDual(true) }
        let s = CompareSession(window: self)
        compare = s
        for p in panes { p.compareBar.isHidden = false }
        s.refresh()
        if let note = s.note {
            showMessage("Compare Panes: \(note)")
        } else {
            let folders = s.result.leftCounts.notCompared > 0
            showMessage(s.result.message(from: activePane.index), detail: folders ? "Folder contents aren't compared" : nil)
        }
        refreshCommandBar()
    }

    func endCompare() {
        guard let s = compare else { return }
        compare = nil
        s.end()
        refreshCommandBar()
    }

    /// Select Differences in 1 pane (the active one from the menus, its own from the compare bar).
    func compareSelectDifferences(in pane: PaneController) {
        guard let s = compare else { NSSound.beep(); return }
        let paths = s.differences(in: pane)
        guard !paths.isEmpty else { NSSound.beep(); return }
        pane.selectByPattern(paths, adding: false)
    }

    func setCompareDifferencesOnly(_ on: Bool) {
        guard let s = compare else { return }
        s.differencesOnly = on
        s.refresh()
        refreshCommandBar()
    }
}

/// QA (qa.py's compare suite): the compare bar's buttons clicked as a mouse does, and what the window shows checked.
enum CompareQA {
    static func markName(_ m: PaneCompare.Mark?) -> String {
        guard let m else { return "none" }
        switch m {
        case .same: return "same"
        case .notCompared: return "notCompared"
        case .onlyHere: return "onlyHere"
        case .newer: return "newer"
        case .older: return "older"
        case .differs: return "differs"
        }
    }

    /// "compareBar" op: "click": select, only or end, on a pane's bar.
    static func click(_ what: String, pane p: PaneController) -> Bool {
        let bar = p.compareBar
        guard !bar.isHidden else { return false }
        switch what {
        case "select": guard bar.selectButton.isEnabled, !bar.selectButton.isHidden else { return false }; bar.selectButton.performClick(nil)
        case "only": guard bar.onlyButton.isEnabled, !bar.onlyButton.isHidden else { return false }; bar.onlyButton.performClick(nil)
        case "end": bar.endButton.performClick(nil)
        default: return false
        }
        return true
    }

    /// The badge a list or columns row draws for a name, read from the cell on screen.
    static func drawnBadge(_ name: String, pane p: PaneController) -> String? {
        guard let item = p.folderModel.visible.first(where: { $0.name == name }) else { return nil }
        if let list = p.fileView as? ListView {
            for r in 0..<list.outline.numberOfRows {
                guard let node = list.outline.item(atRow: r) as? ListNode, node.item.path == item.path else { continue }
                list.outline.scrollRowToVisible(r)
                guard let cell = list.outline.view(atColumn: 0, row: r, makeIfNecessary: true) as? NameCellView else { return nil }
                cell.layoutSubtreeIfNeeded()
                if cell.compare.isHidden { return cell.alphaValue < 0.9 ? "faded" : "none" }
                // Drawn after the name, inside the cell.
                guard cell.compare.frame.minX >= cell.name.frame.maxX, cell.compare.frame.maxX <= cell.bounds.maxX + 0.5 else { return "misplaced" }
                return markName(cell.compare.entry?.mark)
            }
            return nil
        }
        return markName(CompareMarks.entry(for: item.path, owner: p.window)?.mark)
    }

    static func check(_ step: [String: Any], window wc: BrowserWindowController) -> Bool {
        var ok = true
        if let on = step["compareOn"] as? Bool {
            ok = ok && (wc.compare != nil) == on && wc.panes.allSatisfy { $0.compareBar.isHidden == !on }
            if on {
                // Under the path row, over the files: nothing covers it, it covers nothing.
                ok = ok && wc.panes.allSatisfy { p in
                    p.compareBar.frame.height == p.compareBar.height && p.compareBar.frame.maxY <= p.contentHost.frame.minY + 0.5
                        && p.compareBar.frame.minY >= p.crumbs.frame.maxY - 0.5
                }
            }
        }
        let perPane: Set<String> = ["compareMarks", "compareDrawn", "compareSummary", "compareVisible", "compareSelected"]
        for (key, value) in step where perPane.contains(key) {
            guard let byPane = value as? [String: Any] else { ok = false; continue }
            for (ps, want) in byPane {
                guard let i = Int(ps), wc.panes.indices.contains(i) else { ok = false; continue }
                let p = wc.panes[i]
                switch key {
                case "compareMarks":
                    for (name, mark) in want as? [String: String] ?? [:] {
                        let path = (p.path as NSString).appendingPathComponent(name)
                        ok = ok && markName(CompareMarks.entry(for: path, owner: wc)?.mark) == mark
                    }
                case "compareDrawn":
                    for (name, mark) in want as? [String: String] ?? [:] { ok = ok && drawnBadge(name, pane: p) == mark }
                case "compareSummary": ok = ok && p.compareBar.summary == want as? String
                case "compareVisible": ok = ok && Set(p.folderModel.visible.map(\.name)) == Set(want as? [String] ?? [])
                case "compareSelected": ok = ok && Set(p.selectedItems.map(\.name)) == Set(want as? [String] ?? [])
                default: break
                }
            }
        }
        if step["compareTextFits"] as? Bool == true {
            // Neither line is cut off, and the second sits under the first, inside the bar.
            ok = ok && wc.panes.allSatisfy { p in
                let bar = p.compareBar
                return [bar.text, bar.matches].allSatisfy { $0.intrinsicContentSize.width <= $0.frame.width + 0.5 }
                    && bar.matches.frame.minY >= bar.text.frame.maxY - 1 && bar.matches.frame.maxY <= bar.bounds.maxY + 0.5
            }
        }
        if let n = step["compareNote"] as? String { ok = ok && wc.compare?.note?.contains(n) == true }
        if let b = step["compareSelectEnabled"] as? [String: Bool] {
            for (ps, want) in b { if let i = Int(ps), wc.panes.indices.contains(i) { ok = ok && wc.panes[i].compareBar.selectButton.isEnabled == want } }
        }
        return ok
    }

    static func observed(_ wc: BrowserWindowController) -> [String: Any] {
        var out: [String: Any] = ["on": wc.compare != nil, "note": wc.compare?.note ?? ""]
        for (i, p) in wc.panes.enumerated() {
            var marks: [String: String] = [:]
            for it in p.folderModel.items { marks[it.name] = markName(CompareMarks.entry(for: it.path, owner: wc)?.mark) }
            out["\(i)"] = ["summary": p.compareBar.summary, "marks": marks, "visible": p.folderModel.visible.map(\.name),
                           "bar": NSStringFromRect(p.compareBar.frame), "hidden": p.compareBar.isHidden]
        }
        return out
    }
}
