import AppKit
import FileeCore

/// Copy and move progress above the status bar: 1 row per running transfer, with a bar, speed,
/// time left and a cancel button. A finished row stays 2 s at 100%, then goes.
final class TransferPanel: FlippedView {
    static let rowHeight: CGFloat = 56

    final class Row: FlippedView {
        let title = label("", size: 12.5, weight: .bold, color: Theme.fg)
        let detail = label("", size: 11.5, color: Theme.muted)
        let track = ColorView(Theme.line)
        let fill = ColorView(Theme.accent)
        let cancel: NSButton
        var fraction: Double = 0 { didSet { needsLayout = true } }
        let started = ProcessInfo.processInfo.systemUptime
        var finished = false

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
            for bar in [track, fill] {
                bar.wantsLayer = true
                bar.layer?.cornerRadius = Theme.radius()
                bar.layer?.masksToBounds = true
            }
            for v in [title, detail, track, fill, cancel] as [NSView] { addSubview(v) }
        }

        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            let w = bounds.width
            let detailW = min(w * 0.45, textWidth(detail.stringValue, font: detail.font!) + 8)
            title.frame = NSRect(x: 14, y: 9, width: w - detailW - 60, height: 17)
            detail.frame = NSRect(x: w - detailW - 40, y: 10, width: detailW, height: 15)
            track.frame = NSRect(x: 14, y: 32, width: w - 54, height: 8)
            fill.frame = NSRect(x: 14, y: 32, width: max(8, (w - 54) * CGFloat(fraction)), height: 8)
            cancel.frame = NSRect(x: w - 32, y: 27, width: 18, height: 18)
        }
    }

    /// A transfer an earlier launch didn't finish (SPEC 5.6): what happened, and buttons for what to do.
    /// Its ✕ is Later: the row goes, the record stays for the next launch.
    final class RecoveryRow: FlippedView {
        let title = label("", size: 12.5, weight: .bold, color: Theme.fg)
        let detail = label("", size: 11.5, color: Theme.muted)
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
                b.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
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
            var x = w - 32
            later.frame = NSRect(x: x, y: (bounds.height - 18) / 2, width: 18, height: 18)
            x -= 8
            for b in buttons.reversed() {
                let bw = b.fittingSize.width
                x -= bw
                b.frame = NSRect(x: x, y: ((bounds.height - b.fittingSize.height) / 2).rounded(), width: bw, height: b.fittingSize.height)
                x -= 6
            }
            let textW = max(40, x - 14 - 8)
            title.frame = NSRect(x: 14, y: 9, width: textW, height: 17)
            detail.frame = NSRect(x: 14, y: 30, width: textW, height: 15)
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
            emptyChanged()
            onHeightChange?()
        }
    }

    static let emptyHeight: CGFloat = 36

    var height: CGFloat {
        let n = order.count + recoveryOrder.count
        if n == 0 { return pinned ? Self.emptyHeight + 1 : 0 }
        return CGFloat(n) * Self.rowHeight + 1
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
        onHeightChange?()
    }

    func removeRecovery(id: String) {
        recoveries[id]?.removeFromSuperview()
        recoveries[id] = nil
        recoveryOrder.removeAll { $0 == id }
        emptyChanged()
        onHeightChange?()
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
    var qaEmptyText: String { emptyLabel.isHidden ? "" : emptyLabel.stringValue }

    private let topLine = ColorView(Theme.line)
    private let emptyLabel = label("No copies or moves running", size: 12, color: Theme.muted)
    private lazy var closeButton = ClosureButton(symbol: "xmark.circle.fill", tip: "Close Transfers (⌥⌘L)") { [weak self] in
        self?.onClose?()
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(topLine)
        addSubview(emptyLabel)
        addSubview(closeButton)
        emptyChanged()
        appearanceChanged()
    }

    private func emptyChanged() {
        let shown = pinned && order.isEmpty && recoveryOrder.isEmpty
        emptyLabel.isHidden = !shown
        closeButton.isHidden = !shown
        needsLayout = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func appearanceChanged() {
        layer?.backgroundColor = Theme.surface2.cgColor
    }

    override func layout() {
        super.layout()
        topLine.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 1)
        emptyLabel.frame = NSRect(x: 14, y: 1 + ((Self.emptyHeight - 16) / 2).rounded(), width: max(0, bounds.width - 60), height: 16)
        closeButton.frame = NSRect(x: bounds.width - 32, y: 1 + ((Self.emptyHeight - 18) / 2).rounded(), width: 18, height: 18)
        for (i, id) in recoveryOrder.enumerated() {
            recoveries[id]?.frame = NSRect(x: 0, y: 1 + CGFloat(i) * Self.rowHeight, width: bounds.width, height: Self.rowHeight)
        }
        let first = recoveryOrder.count
        for (i, id) in order.enumerated() {
            rows[id]?.frame = NSRect(x: 0, y: 1 + CGFloat(first + i) * Self.rowHeight, width: bounds.width, height: Self.rowHeight)
        }
    }

    /// Shows or updates the row of 1 transfer. `onCancel` is used when the row is created.
    func update(_ key: AnyObject, _ p: OperationProgress, onCancel: @escaping () -> Void) {
        let id = ObjectIdentifier(key)
        let row: Row
        if let r = rows[id] {
            row = r
        } else {
            row = Row(onCancel: onCancel)
            rows[id] = row
            order.append(id)
            addSubview(row)
            emptyChanged()
            onHeightChange?()
        }
        guard !row.finished else { return }
        row.fraction = p.fraction
        var title = "\(p.title) \(min(p.itemsDone + 1, p.itemsTotal).formatted()) of \(p.itemsTotal.formatted())"
        if !p.currentName.isEmpty { title += " · \(p.currentName)" }
        row.title.stringValue = title
        row.detail.stringValue = Self.detail(p, elapsed: ProcessInfo.processInfo.systemUptime - row.started)
        row.needsLayout = true
    }

    /// Fills the bar, shows the result, removes the row after 2 s (5 s for an error).
    /// `sticky`: a failure stays, with its full text selectable, until its ✕ is clicked.
    /// QA: the text the last finished row showed ("✅ Copied 3 items to …, verified").
    private(set) var qaLastFinishedText: String?

    func finish(_ key: AnyObject, text: String, error: Bool, sticky: Bool = false) {
        let id = ObjectIdentifier(key)
        qaLastFinishedText = text
        guard let row = rows[id] else { return }
        row.finished = true
        row.fraction = error ? row.fraction : 1
        row.fill.color = error ? Theme.danger : Theme.success
        row.title.stringValue = text
        row.title.textColor = error ? Theme.dangerText : Theme.fg
        row.detail.stringValue = ""
        let remove = { [weak self, weak row] in
            guard let self, let row, self.rows[id] === row else { return }
            row.onDismiss = nil
            row.removeFromSuperview()
            self.rows[id] = nil
            self.order.removeAll { $0 == id }
            self.emptyChanged()
            self.onHeightChange?()
        }
        if sticky {
            row.title.isSelectable = true
            row.title.toolTip = text
            row.cancel.toolTip = "Dismiss"
            row.onDismiss = remove
            return
        }
        row.cancel.isHidden = true
        DispatchQueue.main.asyncAfter(deadline: .now() + (error ? 5 : 2)) { remove() }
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
        imageScaling = .scaleProportionallyDown
    }

    @objc private func run() { handler() }
}
