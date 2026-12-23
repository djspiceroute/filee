import AppKit
import FileeCore

/// Copy and move progress above the status bar: 1 row per transfer, with a bar, speed, time left, a cancel
/// button and the queue's button (Pause, Resume, Move Up, Retry; SPEC 5.7). A finished row stays 2 s at 100%
/// (5 s when it offers Undo), then goes. With 2 or more rows, or opened from Window > Transfers, a header switches Queue and History.
final class TransferPanel: FlippedView {
    static let rowHeight: CGFloat = 56

    /// How a row's transfer ended.
    enum End { case done, failed, cancelled }

    final class Row: FlippedView {
        /// What the row is for, held while it shows: rows are found by its address, which must not go to a new transfer.
        var key: AnyObject?
        let title = label("", size: .control, weight: .bold, color: Theme.fg)
        let detail = label("", size: .body, color: Theme.muted)
        let bar = ProgressBar(Theme.accent)
        let cancel: NSButton
        /// A failed row's warning, beside the reason.
        let warning = NSImageView()
        /// How the transfer ended, nil while it runs or waits.
        private(set) var end: End?
        var finished: Bool { end != nil }
        /// Waiting or paused: progress updates don't overwrite the row's words.
        var held = false
        /// The queue's button for this row (Pause, Resume, Move Up, Retry), hidden when nil.
        private(set) var action: TitleButton?
        /// The undo step a finished row's Undo reverts, nil when its button is something else.
        var undoStep: Int?
        /// Its Undo went before the row did.
        var onUndoGone: (() -> Void)?
        /// The right-click menu: the same commands as the button, and more.
        var menuProvider: (() -> NSMenu?)?

        func setAction(_ title: String?, _ run: (() -> Void)?) {
            action?.removeFromSuperview()
            action = nil
            if let title, let run {
                let b = TitleButton(title: title, handler: run)
                b.controlSize = .small
                b.font = Theme.system(.caption)
                b.bezelStyle = .rounded
                b.sizeToFit()
                addSubview(b)
                action = b
            }
            needsLayout = true
        }

        override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() ?? super.menu(for: event) }

        /// The row's final look. Done: a full green bar. Failed: an empty track, a warning and the reason under it.
        /// Cancelled: an empty track. Only a finished transfer keeps a filled bar, so nothing else reads as done.
        func finish(_ end: End, text: String, reason: String, tip: String) {
            self.end = end
            held = false
            title.stringValue = text
            title.toolTip = text
            detail.stringValue = reason
            detail.toolTip = tip.isEmpty ? nil : tip
            // Done: the last stretch glides to the end, then the full bar holds. Anything else stops at once.
            bar.color = Theme.success
            bar.isFilled = end == .done
            bar.report(end == .done ? 1 : 0, gliding: end == .done)
            warning.isHidden = end != .failed
            if end == .failed {
                detail.alignment = .left
                detail.lineBreakMode = .byTruncatingTail
                detail.textColor = Theme.dangerText
                detail.isSelectable = true
            }
            needsLayout = true
        }

        /// A failed row stays until its ✕ is clicked: the same button, which cancels while the transfer runs.
        var onDismiss: (() -> Void)?

        init(onCancel: @escaping () -> Void) {
            var dismiss: (() -> Void)?
            var isFinished = { false }
            cancel = ClosureButton(symbol: "xmark.circle.fill", tip: "Cancel") { if isFinished() { dismiss?() } else { onCancel() } }
            super.init(frame: .zero)
            dismiss = { [weak self] in self?.onDismiss?() }
            isFinished = { [weak self] in self?.finished ?? false }
            title.lineBreakMode = .byTruncatingMiddle
            detail.alignment = .right
            warning.image = Icons.symbol("exclamationmark.triangle", size: 14)
            warning.contentTintColor = Theme.danger
            warning.setAccessibilityLabel("Failed")
            warning.isHidden = true
            for v in [title, detail, bar, warning, cancel] as [NSView] { addSubview(v) }
        }

        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            let w = bounds.width, edge = Theme.Space.m, gap = Theme.Space.s
            let failed = end == .failed
            // The ✕ at the right edge; everything else ends a gap before it.
            let closeX = w - edge - 18, right = closeX - gap
            if !failed {
                let detailW = min(w * 0.45, textWidth(detail.stringValue, font: detail.font!) + 8)
                title.frame = NSRect(x: edge, y: 8, width: right - detailW - gap - edge, height: 17)
                detail.frame = NSRect(x: right - detailW, y: 9, width: detailW, height: 16)
            }
            var barW = right - edge
            if let a = action {
                let size = a.fittingSize
                a.frame = NSRect(x: right - size.width, y: (36 - size.height / 2).rounded(), width: size.width, height: size.height)
                barW -= size.width + gap
            }
            if failed {
                // 3 lines: what failed and where it was going, the empty track, why.
                title.frame = NSRect(x: edge, y: 6, width: max(20, barW), height: 17)
                bar.frame = NSRect(x: edge, y: 26, width: max(20, barW), height: 6)
                warning.frame = NSRect(x: edge, y: 36, width: 14, height: 14)
                let textX = edge + 14 + Theme.Space.xs
                detail.frame = NSRect(x: textX, y: 35, width: max(20, barW + edge - textX), height: 16)
                cancel.frame = NSRect(x: closeX, y: 27, width: 18, height: 18)
                return
            }
            bar.frame = NSRect(x: edge, y: 32, width: max(20, barW), height: 8)
            cancel.frame = NSRect(x: closeX, y: 27, width: 18, height: 18)
        }
    }

    /// A transfer an earlier launch didn't finish (SPEC 5.6): what happened, and buttons for what to do.
    /// Its ✕ is Later: the row goes, the record stays for the next launch.
    final class RecoveryRow: FlippedView {
        let title = label("", size: .control, weight: .bold, color: Theme.fg)
        let detail = label("", size: .body, color: Theme.muted)
        private(set) var buttons: [NSButton] = []
        let later: NSButton

        init(title t: String, detail d: String, actions: [(title: String, primary: Bool, run: () -> Void)], onLater: @escaping () -> Void) {
            later = ClosureButton(symbol: "xmark.circle.fill", tip: "Later: ask again at the next launch", handler: onLater)
            super.init(frame: .zero)
            title.stringValue = t
            detail.stringValue = d
            detail.toolTip = d
            title.lineBreakMode = .byTruncatingTail
            detail.lineBreakMode = .byTruncatingTail
            for a in actions {
                let b = TitleButton(title: a.title, handler: a.run)
                b.controlSize = .small
                b.font = Theme.system(.caption)
                b.bezelStyle = .rounded
                if a.primary { b.bezelColor = Theme.accent }
                b.sizeToFit()
                buttons.append(b)
                addSubview(b)
            }
            for v in [title, detail, later] as [NSView] { addSubview(v) }
        }

        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            let w = bounds.width
            var x = w - Theme.Space.m - 18
            later.frame = NSRect(x: x, y: (bounds.height - 18) / 2, width: 18, height: 18)
            x -= Theme.Space.s
            for b in buttons.reversed() {
                let bw = b.fittingSize.width
                x -= bw
                b.frame = NSRect(x: x, y: ((bounds.height - b.fittingSize.height) / 2).rounded(), width: bw, height: b.fittingSize.height)
                x -= Theme.Space.s
            }
            let textW = max(40, x - Theme.Space.m)
            title.frame = NSRect(x: Theme.Space.m, y: 8, width: textW, height: 17)
            detail.frame = NSRect(x: Theme.Space.m, y: 29, width: textW, height: 16)
        }
    }

    /// 1 finished transfer in History: what happened, when, why it failed, and Retry.
    final class HistoryRow: FlippedView {
        static let height: CGFloat = 44
        let title = label("", size: .control, weight: .bold, color: Theme.fg)
        let detail = label("", size: .body, color: Theme.muted)
        let id: String
        private(set) var retry: TitleButton?
        var menuProvider: (() -> NSMenu?)?

        init(_ e: TransferHistoryEntry, onRetry: (() -> Void)?) {
            id = e.id
            super.init(frame: .zero)
            title.stringValue = (e.outcome == .done ? "✅ " : "❌ ") + e.title
            title.toolTip = e.title
            detail.stringValue = e.detail(base1000: Theme.settings.sizeUnitBase1000)
            detail.toolTip = e.errors.joined(separator: "\n")
            for l in [title, detail] {
                l.lineBreakMode = .byTruncatingTail
                addSubview(l)
            }
            if let onRetry {
                let b = TitleButton(title: "Retry", handler: onRetry)
                b.controlSize = .small
                b.font = Theme.system(.caption)
                b.bezelStyle = .rounded
                b.bezelColor = Theme.accent
                b.sizeToFit()
                b.toolTip = e.unfinishedCount == 1 ? "Copy the item that wasn't done again" : "Copy the \(e.unfinishedCount.formatted()) items that weren't done again"
                addSubview(b)
                retry = b
            }
        }

        required init?(coder: NSCoder) { fatalError() }

        override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() ?? super.menu(for: event) }

        override func layout() {
            super.layout()
            let edge = Theme.Space.m
            var right = bounds.width - edge
            if let b = retry {
                let size = b.fittingSize
                right -= size.width
                b.frame = NSRect(x: right, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
                right -= Theme.Space.s
            }
            title.frame = NSRect(x: edge, y: 6, width: max(40, right - edge), height: 17)
            detail.frame = NSRect(x: edge, y: 24, width: max(40, right - edge), height: 16)
        }
    }

    private(set) var rows: [ObjectIdentifier: Row] = [:]
    private var order: [ObjectIdentifier] = []
    private(set) var recoveries: [String: RecoveryRow] = [:]
    private var recoveryOrder: [String] = []
    var onHeightChange: (() -> Void)?
    /// The ✕ of the empty panel: Window > Transfers closes it.
    var onClose: (() -> Void)?

    /// Window > Transfers (⌥⌘L): the panel stays open, with 1 line, while nothing runs.
    var pinned = false {
        didSet {
            guard pinned != oldValue else { return }
            if !pinned && order.count < 2 { showingHistory = false }
            headerChanged()
            heightChanged()
        }
    }

    static let emptyHeight: CGFloat = 36
    static let headerHeight: CGFloat = 30
    /// History shows this many rows, then scrolls.
    static let historyRowsShown = 5

    // MARK: Header: Queue · N | History · M (SPEC 5.7)

    /// History instead of the queue's rows (the header's switch, Window > Transfer History).
    private(set) var showingHistory = false
    /// What History lists, newest first (OperationCenter's history).
    var historyEntries: () -> [TransferHistoryEntry] = { [] }
    /// How many jobs run and how many are paused, for Pause All and Resume All.
    var queueCounts: () -> (active: Int, paused: Int) = { (0, 0) }
    var onPauseAll: (() -> Void)?
    var onResumeAll: (() -> Void)?
    var onClearHistory: (() -> Void)?
    var onRetry: ((TransferHistoryEntry) -> Void)?
    var historyMenu: ((TransferHistoryEntry) -> NSMenu?)?
    /// History was picked while the panel wasn't pinned: pin it, so it doesn't close under the pointer.
    var onWantPinned: (() -> Void)?

    private lazy var tabs: NSSegmentedControl = {
        let c = NSSegmentedControl(labels: ["Queue", "History"], trackingMode: .selectOne, target: self, action: #selector(tabPicked(_:)))
        c.controlSize = .small
        c.font = Theme.system(.caption)
        c.selectedSegment = 0
        c.selectedSegmentBezelColor = Theme.accentOn
        c.setToolTip("The copies and moves running or waiting, 1 per disk at a time", forSegment: 0)
        c.setToolTip("The last 100 copies and moves, with what failed and why", forSegment: 1)
        return c
    }()
    private lazy var pauseAllButton = smallButton("Pause All") { [weak self] in self?.onPauseAll?() }
    private lazy var resumeAllButton = smallButton("Resume All") { [weak self] in self?.onResumeAll?() }
    private lazy var clearHistoryButton = smallButton("Clear History") { [weak self] in self?.onClearHistory?() }
    private lazy var headerClose: ClosureButton = {
        let b = ClosureButton(symbol: "xmark.circle.fill", tip: "Close Transfers") { [weak self] in self?.onClose?() }
        KeyTips.set(b, "Close Transfers (⌥⌘L)", "toggleTransfers")
        return b
    }()
    /// The gear: Settings > Copies and moves, on the queue's switch (item 76).
    private lazy var settingsButton = ClosureButton(symbol: "gearshape", tip: "Settings for copies and moves…") {
        SettingsWindowController.shared.show(setting: "transferQueue")
    }
    private lazy var historyScroll: NSScrollView = {
        let s = NSScrollView()
        s.hasVerticalScroller = true
        s.drawsBackground = false
        s.autohidesScrollers = true
        s.documentView = FlippedView()
        return s
    }()
    private(set) var historyRows: [HistoryRow] = []
    private lazy var historyEmpty = label("No copies or moves yet", size: .body, color: Theme.muted)

    private func smallButton(_ title: String, _ run: @escaping () -> Void) -> TitleButton {
        let b = TitleButton(title: title, handler: run)
        b.controlSize = .small
        b.font = Theme.system(.caption)
        b.bezelStyle = .rounded
        b.sizeToFit()
        return b
    }

    /// The header's controls and History's list are made when the header first shows, not at every start.
    private var headerBuilt = false

    private func buildHeader() {
        guard !headerBuilt else { return }
        headerBuilt = true
        // Behind the rows, right above the top line.
        let views: [NSView] = [tabs, pauseAllButton, resumeAllButton, clearHistoryButton, settingsButton, headerClose, historyScroll, historyEmpty]
        for v in views.reversed() {
            v.isHidden = true
            addSubview(v, positioned: .above, relativeTo: topLine)
        }
    }

    var headerShown: Bool { pinned || order.count >= 2 || showingHistory }

    @objc private func tabPicked(_ sender: NSSegmentedControl) { show(history: sender.selectedSegment == 1) }

    /// Queue or History. History pins the panel first.
    func show(history: Bool) {
        if history && !pinned { onWantPinned?() }
        showingHistory = history
        if history { historyChanged() }
        headerChanged()
        heightChanged()
    }

    /// The history changed (a transfer ended, Clear History, a setting): rows made again.
    func historyChanged() {
        guard showingHistory else {
            headerChanged()
            return
        }
        historyRows.forEach { $0.removeFromSuperview() }
        let entries = historyEntries()
        historyRows = entries.map { e in
            let row = HistoryRow(e, onRetry: e.canRetry ? { [weak self] in self?.onRetry?(e) } : nil)
            row.menuProvider = { [weak self] in self?.historyMenu?(e) }
            return row
        }
        let doc = historyScroll.documentView!
        for r in historyRows { doc.addSubview(r) }
        headerChanged()
        heightChanged()
    }

    /// The header's words and buttons as things stand.
    func headerChanged() {
        if closing { return }
        let shown = headerShown
        if shown { buildHeader() }
        guard headerBuilt else {
            for r in rows.values { r.isHidden = false }
            return emptyChanged()
        }
        let counts = queueCounts()
        tabs.setLabel("Queue · \(counts.active.formatted())", forSegment: 0)
        tabs.setLabel("History · \(historyEntries().count.formatted())", forSegment: 1)
        tabs.selectedSegment = showingHistory ? 1 : 0
        tabs.sizeToFit()
        tabs.isHidden = !shown
        pauseAllButton.isHidden = !shown || showingHistory || counts.active - counts.paused == 0
        resumeAllButton.isHidden = !shown || showingHistory || counts.paused == 0
        clearHistoryButton.isHidden = !shown || !showingHistory || historyEntries().isEmpty
        headerClose.isHidden = !shown || !pinned
        settingsButton.isHidden = !shown
        historyScroll.isHidden = !showingHistory
        historyEmpty.isHidden = !showingHistory || !historyEntries().isEmpty
        for r in rows.values { r.isHidden = showingHistory }
        emptyChanged()
    }

    private var historyHeight: CGFloat {
        let n = historyRows.count
        return n == 0 ? Self.emptyHeight : CGFloat(min(n, Self.historyRowsShown)) * HistoryRow.height
    }

    /// The height on screen now: on its way while the panel slides.
    var height: CGFloat { slideTimer == nil ? targetHeight : slideHeight.rounded() }

    /// The height its rows ask for.
    var targetHeight: CGFloat {
        let header = headerShown ? Self.headerHeight : 0
        let recovery = CGFloat(recoveryOrder.count) * Self.rowHeight
        if showingHistory { return 1 + header + recovery + historyHeight }
        let n = order.count + recoveryOrder.count
        if n == 0 { return pinned ? header + Self.emptyHeight + 1 : 0 }
        return header + CGFloat(n) * Self.rowHeight + 1
    }

    /// Shows the recovery row with this id (replacing one already there).
    func showRecovery(id: String, title: String, detail: String,
                      actions: [(title: String, primary: Bool, run: () -> Void)], onLater: @escaping () -> Void) {
        recoveries[id]?.removeFromSuperview()
        let row = RecoveryRow(title: title, detail: detail, actions: actions, onLater: onLater)
        recoveries[id] = row
        if !recoveryOrder.contains(id) { recoveryOrder.append(id) }
        addSubview(row)
        emptyChanged()
        heightChanged()
    }

    // MARK: Opening and closing (roadmap item 25)

    /// The panel slides out of the status bar and back into it (`Theme.Motion.panel`), from where it is: a change half
    /// way turns it round. A timer, not a display link: a covered window gets no frames, and the slide has to end.
    private var slideTimer: Timer?
    private var slideHeight: CGFloat = 0
    private var slideTo: CGFloat = 0
    /// The slide's first step: a new row's first layout can take longer than a frame, and the slide would skip its start.
    private var slideStart: TimeInterval?
    /// What still shows while the panel closes: the finished row goes down with it.
    private var leaving: [NSView] = []

    /// Nothing left to show, and the panel is still on screen: it keeps its last look until it's gone.
    private var closing: Bool { targetHeight == 0 && slideHeight > 0 && onHeightChange != nil && Theme.duration(.panel) > 0 }

    /// A row that is over: gone at once, or with the panel when it was the last one.
    private func retire(_ row: NSView) {
        if closing { leaving.append(row) } else { row.removeFromSuperview() }
    }

    private func heightChanged() {
        let to = targetHeight, time = Theme.duration(.panel)
        if to > 0 { dropLeaving() }
        if slideTimer != nil, to == slideTo { return needsLayout = true }
        slideTimer?.invalidate()
        slideTimer = nil
        guard time > 0, onHeightChange != nil, to != slideHeight else { return endSlide(at: to) }
        let from = slideHeight
        slideStart = nil
        slideTo = to
        let timer = Timer(timeInterval: 1 / 120, repeats: true) { [weak self] t in
            guard let self else { return t.invalidate() }
            let now = ProcessInfo.processInfo.systemUptime
            let start = self.slideStart ?? now
            self.slideStart = start
            let k = min(1, (now - start) / time)
            if k >= 1 { return self.endSlide(at: to) }
            // Eases out, as every other panel does.
            self.slideHeight = from + (to - from) * CGFloat(1 - pow(1 - k, 3))
            self.onHeightChange?()
        }
        slideTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        needsLayout = true
        onHeightChange?()
    }

    private func endSlide(at to: CGFloat) {
        slideTimer?.invalidate()
        slideTimer = nil
        slideHeight = to
        dropLeaving()
        headerChanged()
        needsLayout = true
        onHeightChange?()
    }

    private func dropLeaving() {
        leaving.forEach { $0.removeFromSuperview() }
        leaving = []
    }

    /// QA: the panel is on its way.
    var isSliding: Bool { slideTimer != nil }

    func removeRecovery(id: String) {
        let row = recoveries[id]
        recoveries[id] = nil
        recoveryOrder.removeAll { $0 == id }
        if let row { retire(row) }
        emptyChanged()
        heightChanged()
    }

    /// QA: the recovery rows as shown, top first.
    var qaRecoveries: [(id: String, title: String, detail: String, buttons: [String])] {
        recoveryOrder.compactMap { id in
            recoveries[id].map { (id, $0.title.stringValue, $0.detail.stringValue, $0.buttons.map(\.title)) }
        }
    }

    /// QA: a click on a recovery row's button ("Later" for its ✕).
    func qaPress(recovery id: String, _ button: String) -> Bool {
        guard let row = recoveries[id] else { return false }
        if button == "Later" {
            row.later.performClick(nil)
            return true
        }
        guard let b = row.buttons.first(where: { $0.title == button }) else { return false }
        b.performClick(nil)
        return true
    }

    /// QA: what the empty panel says ("" when it doesn't show).
    var qaEmptyText: String { emptyLabel.isHidden || closing ? "" : emptyLabel.stringValue }

    private let topLine = ColorView(Theme.line)
    private let emptyLabel = label("No copies or moves running", size: .body, color: Theme.muted)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // Half open, its rows end at the status bar.
        clipsToBounds = true
        for v in [topLine, emptyLabel] as [NSView] { addSubview(v) }
        headerChanged()
        appearanceChanged()
    }

    private func emptyChanged() {
        if closing { return }
        let shown = pinned && !showingHistory && order.isEmpty && recoveryOrder.isEmpty
        emptyLabel.isHidden = !shown
        needsLayout = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func appearanceChanged() {
        layer?.backgroundColor = Theme.surface2.cgColor
        for r in rows.values { r.bar.recolour() }
    }

    override func layout() {
        super.layout()
        if closing { return }
        let w = bounds.width, edge = Theme.Space.m, closeX = w - edge - 18
        topLine.frame = NSRect(x: 0, y: 0, width: w, height: 1)
        var y: CGFloat = 1
        if headerShown {
            let mid = y + Self.headerHeight / 2
            tabs.frame.origin = NSPoint(x: edge, y: (mid - tabs.frame.height / 2).rounded())
            var right = w - edge
            if pinned {
                headerClose.frame = NSRect(x: closeX, y: (mid - 9).rounded(), width: 18, height: 18)
                right = closeX - Theme.Space.s
            }
            settingsButton.frame = NSRect(x: right - 18, y: (mid - 9).rounded(), width: 18, height: 18)
            right -= 18 + Theme.Space.s
            for b in [pauseAllButton, resumeAllButton, clearHistoryButton] where !b.isHidden {
                let size = b.fittingSize
                right -= size.width
                b.frame = NSRect(x: right, y: (mid - size.height / 2).rounded(), width: size.width, height: size.height)
                right -= Theme.Space.s
            }
            y += Self.headerHeight
        }
        emptyLabel.frame = NSRect(x: edge, y: y + ((Self.emptyHeight - 16) / 2).rounded(), width: max(0, closeX - Theme.Space.s - edge), height: 16)
        for (i, id) in recoveryOrder.enumerated() {
            recoveries[id]?.frame = NSRect(x: 0, y: y + CGFloat(i) * Self.rowHeight, width: w, height: Self.rowHeight)
        }
        y += CGFloat(recoveryOrder.count) * Self.rowHeight
        if showingHistory {
            historyScroll.frame = NSRect(x: 0, y: y, width: w, height: historyHeight)
            historyEmpty.frame = NSRect(x: edge, y: y + ((Self.emptyHeight - 16) / 2).rounded(), width: max(0, closeX - Theme.Space.s - edge), height: 16)
            let rowW = historyScroll.contentSize.width
            historyScroll.documentView?.frame = NSRect(x: 0, y: 0, width: rowW, height: CGFloat(historyRows.count) * HistoryRow.height)
            for (i, r) in historyRows.enumerated() {
                r.frame = NSRect(x: 0, y: CGFloat(i) * HistoryRow.height, width: rowW, height: HistoryRow.height)
            }
            return
        }
        for (i, id) in order.enumerated() {
            rows[id]?.frame = NSRect(x: 0, y: y + CGFloat(i) * Self.rowHeight, width: w, height: Self.rowHeight)
        }
    }

    // MARK: Queue rows (SPEC 5.7)

    /// A row for a job that hasn't started (or is paused): its words, an empty or held bar, no speed.
    func hold(_ key: AnyObject, title: String, detail: String, fraction: Double? = nil, onCancel: @escaping () -> Void) {
        let row = ensureRow(key, onCancel: onCancel)
        row.held = true
        row.title.stringValue = title
        row.detail.stringValue = detail
        // Waiting or paused: the bar stands still at once, at what was copied.
        row.bar.report(fraction ?? row.bar.fraction, gliding: false)
        row.bar.color = Theme.muted
        row.needsLayout = true
    }

    /// The job runs (again): progress fills the row.
    func release(_ key: AnyObject) {
        guard let row = rows[ObjectIdentifier(key)] else { return }
        row.held = false
        row.bar.color = Theme.accent
    }

    func setAction(_ key: AnyObject, _ title: String?, _ run: (() -> Void)?) { rows[ObjectIdentifier(key)]?.setAction(title, run) }

    func setMenu(_ key: AnyObject, _ provider: @escaping () -> NSMenu?) { rows[ObjectIdentifier(key)]?.menuProvider = provider }

    /// The rows in the queue's order (after Move Up, Move to Top…). Keys without a row are left out.
    func reorder(_ keys: [AnyObject]) {
        let ids = keys.map { ObjectIdentifier($0) }.filter { rows[$0] != nil }
        let rest = order.filter { !ids.contains($0) }
        order = ids + rest
        needsLayout = true
    }

    /// QA: the rows as shown, top first: title, detail, the queue's button.
    var qaRows: [(title: String, detail: String, action: String?)] {
        order.compactMap { id in rows[id].map { ($0.title.stringValue, $0.detail.stringValue, $0.action?.title) } }
    }

    /// QA: each row's look as drawn: "failed" (empty track, warning, the reason under it), "empty" (no fill, no
    /// warning), "filled" (a bar with something in it).
    var qaLooks: [String] {
        layoutSubtreeIfNeeded()
        return order.compactMap { rows[$0] }.map { r in
            r.layoutSubtreeIfNeeded()
            if r.bar.isFilled { return "filled" }
            guard !r.warning.isHidden else { return "empty" }
            return r.detail.frame.minY >= r.bar.frame.maxY && !r.detail.stringValue.isEmpty ? "failed" : "broken"
        }
    }

    /// QA: a click on the queue's button of the row at `index`.
    func qaPressAction(row index: Int) -> String? {
        guard index < order.count, let b = rows[order[index]]?.action else { return nil }
        let title = b.title
        b.performClick(nil)
        return title
    }

    /// QA: the right-click menu of the row at `index`, as it is when it opens.
    func qaMenu(row index: Int) -> NSMenu? { index < order.count ? rows[order[index]]?.menuProvider?() : nil }

    /// QA: a click on a History row's Retry, a header button, or the header's switch.
    func qaPressHistoryRetry(_ index: Int) -> Bool {
        guard index < historyRows.count, let b = historyRows[index].retry else { return false }
        b.performClick(nil)
        return true
    }

    var qaHistoryRows: [(title: String, detail: String, retry: Bool)] {
        historyRows.map { ($0.title.stringValue, $0.detail.stringValue, $0.retry != nil) }
    }

    /// QA reads and clicks the header as it would be: made now if it never showed.
    private func qaBuildHeader() {
        guard !headerBuilt else { return }
        buildHeader()
        headerChanged()
    }

    var qaHeader: [String: Any] {
        qaBuildHeader()
        return ["shown": headerShown && !tabs.isHidden, "tabs": (0..<tabs.segmentCount).map { tabs.label(forSegment: $0) ?? "" },
         "history": showingHistory, "pauseAll": !pauseAllButton.isHidden, "resumeAll": !resumeAllButton.isHidden,
         "clearHistory": !clearHistoryButton.isHidden]
    }

    func qaPressHeader(_ title: String) -> Bool {
        qaBuildHeader()
        switch title {
        case "Queue": show(history: false)
        case "History": show(history: true)
        case "Pause All" where !pauseAllButton.isHidden: pauseAllButton.performClick(nil)
        case "Resume All" where !resumeAllButton.isHidden: resumeAllButton.performClick(nil)
        case "Settings" where !settingsButton.isHidden: settingsButton.performClick(nil)
        case "Clear History" where !clearHistoryButton.isHidden: clearHistoryButton.performClick(nil)
        default: return false
        }
        return true
    }

    private func ensureRow(_ key: AnyObject, onCancel: @escaping () -> Void) -> Row {
        let id = ObjectIdentifier(key)
        if let r = rows[id] { return r }
        let row = Row(onCancel: onCancel)
        row.key = key
        rows[id] = row
        order.append(id)
        row.isHidden = showingHistory
        addSubview(row)
        headerChanged()
        heightChanged()
        return row
    }

    /// Shows or updates the row of 1 transfer. `place`: where it's going, named on the row. `onCancel` is used when
    /// the row is created. `elapsed`: the seconds it has worked, for the speed and the time left (none for 0).
    func update(_ key: AnyObject, _ p: OperationProgress, place: String? = nil, elapsed: TimeInterval = 0, onCancel: @escaping () -> Void) {
        let row = ensureRow(key, onCancel: onCancel)
        guard !row.finished, !row.held else { return }
        row.bar.report(p.fraction)
        var title = "\(p.title) \(min(p.itemsDone + 1, p.itemsTotal).formatted()) of \(p.itemsTotal.formatted())"
        if let place { title += " \(p.title == "Verifying" ? "in" : "to") \(place.singleLine)" }
        if !p.currentName.isEmpty { title += " · \(p.currentName)" }
        row.title.stringValue = title
        row.detail.stringValue = Self.detail(p, elapsed: elapsed)
        row.needsLayout = true
    }

    /// QA: the text the last finished row showed ("✅ Copied 3 items to …, verified"), a failure's reason on a 2nd line.
    private(set) var qaLastFinishedText: String?

    /// Shows how the transfer ended (`Row.finish`) and removes the row after 2 s (5 s when cancelled, or while it offers Undo).
    /// `reason`: why it failed, with `tip` the whole of it. `sticky`: the row stays until its ✕ is clicked.
    /// `retry`: a failed row offers Retry (the items not done), on the row and in its right-click menu.
    /// `undo`: a finished copy or move offers its own Undo (its step in UndoStack) for 5 s, while that step is the next one.
    func finish(_ key: AnyObject, _ end: End, text: String, reason: String = "", tip: String = "", sticky: Bool = false,
                retry: (() -> Void)? = nil, undo: (step: Int, run: () -> Void)? = nil) {
        let id = ObjectIdentifier(key)
        qaLastFinishedText = reason.isEmpty ? text : text + "\n" + reason
        guard let row = rows[id] else { return }
        row.setAction(retry == nil ? nil : "Retry", retry)
        if let retry {
            row.menuProvider = { TransferPanel.menu([("Retry", retry)]) }
        } else {
            row.menuProvider = nil
        }
        row.finish(end, text: text, reason: reason, tip: tip)
        let remove = { [weak self, weak row] in
            guard let self, let row, self.rows[id] === row else { return }
            row.onDismiss = nil
            self.rows[id] = nil
            self.order.removeAll { $0 == id }
            self.retire(row)
            self.headerChanged()
            self.heightChanged()
        }
        if let undo, OperationCenter.shared.undoStack.isNext(undo.step) {
            // The row goes first: "Copied 3 items" is no longer true once they're undone. Asked again at the click: a
            // right-click menu already open keeps its Undo after another copy ends, and would undo that one.
            let run = {
                guard OperationCenter.shared.undoStack.isNext(undo.step) else { return }
                remove()
                undo.run()
            }
            row.undoStep = undo.step
            row.setAction("Undo", run)
            row.menuProvider = { TransferPanel.menu([("Undo", run)]) }
        }
        if sticky {
            row.title.isSelectable = true
            row.cancel.toolTip = "Dismiss"
            row.onDismiss = remove
            return
        }
        row.cancel.isHidden = true
        // How long the row stays: an Undo adds 3 s, for as long as it's there (undoStepsChanged takes it away early).
        let over = DispatchTime.now() + (end == .done ? 2 : 5)
        if row.undoStep != nil {
            row.onUndoGone = { if DispatchTime.now() >= over { remove() } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { remove() }
        }
        DispatchQueue.main.asyncAfter(deadline: over) { [weak row] in
            if row?.undoStep == nil { remove() }
        }
    }

    /// The undo steps changed: a row's Undo goes when its step is no longer the next one, and the row with it once its
    /// own 2 s are over.
    func undoStepsChanged() {
        for row in rows.values {
            guard let step = row.undoStep, !OperationCenter.shared.undoStack.isNext(step) else { continue }
            row.undoStep = nil
            row.setAction(nil, nil)
            row.menuProvider = nil
            row.onUndoGone?()
        }
    }

    /// A right-click menu of closures (nil entries are separators).
    static func menu(_ items: [(String, () -> Void)?]) -> NSMenu {
        let m = NSMenu()
        for item in items {
            guard let (title, run) = item else {
                m.addItem(.separator())
                continue
            }
            m.addItem(ClosureMenuItem(title: title, handler: run))
        }
        return m
    }

    /// "1.2 GB of 4.0 GB · 85 MB/s · 31 s left"
    static func detail(_ p: OperationProgress, elapsed: TimeInterval) -> String {
        guard p.bytesTotal > 0 else { return "\(Int((p.fraction * 100).rounded()))%" }
        var parts = ["\(Format.size(p.bytesDone, base1000: Theme.settings.sizeUnitBase1000)) of \(Format.size(p.bytesTotal, base1000: Theme.settings.sizeUnitBase1000))"]
        if elapsed > 0.5, p.bytesDone > 0 {
            let speed = Double(p.bytesDone) / elapsed
            parts.append("\(Format.size(Int64(speed), base1000: Theme.settings.sizeUnitBase1000))/s")
            let left = Double(p.bytesTotal - p.bytesDone) / speed
            parts.append(left < 60 ? "\(max(1, Int(left.rounded()))) s left" : "\(Int((left / 60).rounded())) min left")
        }
        return parts.joined(separator: " · ")
    }
}

/// A push button with a title that runs a closure (the recovery rows' Resume and Remove Partial Copy).
final class TitleButton: NSButton {
    private var handler: () -> Void = {}

    convenience init(title: String, handler: @escaping () -> Void) {
        self.init(title: title, target: nil, action: nil)
        self.handler = handler
        target = self
        action = #selector(run)
    }

    @objc private func run() { handler() }
}

/// An icon button (Icons.symbol) that runs a closure.
final class ClosureButton: NSButton {
    private var handler: () -> Void = {}

    convenience init(symbol: String, size: CGFloat = 16, tip: String, handler: @escaping () -> Void) {
        self.init(image: Icons.symbol(symbol, size: size) ?? NSImage(), target: nil, action: nil)
        self.handler = handler
        target = self
        action = #selector(run)
        isBordered = false
        bezelStyle = .regularSquare
        contentTintColor = Theme.muted
        toolTip = tip
        setAccessibilityLabel(tip.withoutKey)
        imageScaling = .scaleProportionallyDown
    }

    @objc private func run() { handler() }
}
