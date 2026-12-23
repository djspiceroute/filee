import AppKit
import FileeCore

extension Theme {
    /// The tint under the pointer: neutral, so it never reads as a selection (the accent, or grey in the other pane).
    static let rowHover = NSColor.pair("#1d1d1f12", "#f2f2f71a")
    /// The same on the sidebar's glass. From the standard strength up: opaque, a step away from the glass whatever is behind
    /// the window. More see-through than that, the glass over a white or black window has that very colour, so there it's a
    /// tint: always a step away from what shows through. The row's small text is `fg2` then (`SidebarCell.lifted`).
    static func rowHoverOnGlass(_ notch: Int) -> NSColor { notch < SidebarGlass.standard ? glassHoverTint : glassHover }
    private static let glassHover = NSColor.pair("#d4d4d7", "#414143")
    private static let glassHoverTint = NSColor.pair("#1d1d1f1f", "#f2f2f717")
    /// The sidebar's grey selection there, for the same reason: stronger than the tint under the pointer.
    static func selectionOnGlass(_ notch: Int) -> NSColor { notch < SidebarGlass.standard ? glassSelectionTint : selectionInactive }
    private static let glassSelectionTint = NSColor.pair("#1d1d1f29", "#f2f2f71f")
}

/// A row that can show the pointer is on it.
protocol PointedRow: NSTableRowView {
    var hoverTint: HoverTint { get }
    /// The pointer came or went, or the undo steps changed: a file row shows or hides its Undo button.
    func updateRowUndo()
}

extension PointedRow {
    /// Never on a selected row (its fill says more) or on a heading.
    func updateHover(animated: Bool) {
        hoverTint.show(hoverTint.pointed && !isSelected && !isGroupRowStyle, in: self, animated: animated)
        updateRowUndo()
    }

    func updateRowUndo() {}
}

/// The soft tint itself: 1 layer under the row's text, made the first time the pointer comes by. In over
/// `Theme.Motion.hover` (at once under Reduce Motion), out at once.
final class HoverTint {
    /// The pointer is on the row (a selected row then shows no tint).
    var pointed = false
    private var layer: CALayer?

    func show(_ on: Bool, in row: NSTableRowView, animated: Bool) {
        guard on || layer != nil else { return }
        defer { (row as? SidebarRowView)?.liftText() }
        let shown = layer.map { !$0.isHidden } ?? false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard on else {
            layer?.removeAllAnimations()
            layer?.isHidden = true
            return
        }
        if layer == nil {
            row.wantsLayer = true
            let l = CALayer()
            row.layer?.insertSublayer(l, at: 0)
            layer = l
        }
        layer?.isHidden = false
        place(in: row)
        colour(in: row)
        let duration = Theme.duration(.hover)
        guard !shown, animated, duration > 0 else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer?.add(fade, forKey: "hover")
    }

    /// The same box as the selection.
    func place(in row: NSTableRowView) {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = row.bounds.insetBy(dx: Theme.Space.xs, dy: 1)
        layer.cornerRadius = Theme.radius(.small)
        CATransaction.commit()
    }

    /// Layer colours are fixed CGColors: set again when the row's appearance changes.
    func colour(in row: NSTableRowView) {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let onGlass = (row as? SidebarRowView)?.onGlass == true
        row.effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = (onGlass ? Theme.rowHoverOnGlass(Theme.settings.glassStrength) : Theme.rowHover).cgColor
        }
        CATransaction.commit()
    }

    var isShown: Bool { layer.map { !$0.isHidden } ?? false }

    /// QA: the tint came with a fade.
    var qaFading: Bool { layer?.animation(forKey: "hover") != nil }
}

/// Finds the row under the pointer for 1 table: 1 tracking area for the whole table, not 1 per row. The row is found
/// again when the list scrolls or reloads under a still pointer. A table overrides `updateTrackingAreas` (`track`) and
/// `didAdd` (`rowsChanged`), and its rows are `PointedRow`s.
final class RowHover: NSResponder {
    private weak var table: NSTableView?
    private weak var clip: NSClipView?
    private weak var row: (any PointedRow)?
    /// Where the pointer is, in the window; nil: not over the table.
    private var pointer: NSPoint?
    private var checking = false
    private var checkingGlow = false

    func track(_ table: NSTableView) {
        if self.table == nil {
            self.table = table
            table.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                                 owner: self))
            NotificationCenter.default.addObserver(self, selector: #selector(resignedKey(_:)), name: NSWindow.didResignKeyNotification, object: nil)
            if !(table is SidebarOutline) {
                NotificationCenter.default.addObserver(self, selector: #selector(arrivalsChanged(_:)), name: ArrivalGlow.changed, object: nil)
                NotificationCenter.default.addObserver(self, selector: #selector(undoChanged), name: ArrivalGlow.undoChanged, object: nil)
            }
        }
        guard let c = table.enclosingScrollView?.contentView, c !== clip else { return }
        if let clip { NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip) }
        clip = c
        c.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: c)
    }

    override func mouseEntered(with event: NSEvent) { move(to: event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { move(to: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { move(to: nil) }

    @objc private func scrolled() {
        find(animated: false)
        checkArrivals()
    }

    @objc private func arrivalsChanged(_ n: Notification) {
        if let target = n.object as? NSWindow, target !== table?.window { return }
        checkArrivals()
        row?.updateRowUndo()
    }

    @objc private func undoChanged() {
        row?.updateRowUndo()
    }

    @objc private func resignedKey(_ n: Notification) {
        if let w = n.object as? NSWindow, w === table?.window { move(to: nil) }
    }

    /// The pointer moved, or left (nil). QA calls it too: it drops real mouse input.
    func move(to point: NSPoint?) {
        pointer = point
        find(animated: true)
    }

    /// Rows came in (a reload, a filter): the one under a still pointer takes the tint once they're all there.
    func rowsChanged() {
        if ArrivalGlow.waiting, !(table is SidebarOutline), !checkingGlow {
            checkingGlow = true
            DispatchQueue.main.async { [weak self] in
                self?.checkingGlow = false
                self?.checkArrivals()
            }
        }
        guard pointer != nil, !checking else { return }
        checking = true
        DispatchQueue.main.async { [weak self] in
            self?.checking = false
            self?.find(animated: false)
        }
    }

    private func checkArrivals() {
        guard ArrivalGlow.waiting, let table, !(table is SidebarOutline) else { return }
        table.enumerateAvailableRowViews { rv, _ in (rv as? FileRowView)?.updateGlow() }
    }

    private func find(animated: Bool) {
        let now = rowUnderPointer()
        // The same view can come back as another row, its tint gone.
        guard now !== row || now?.hoverTint.pointed == false else { return }
        if let old = row {
            old.hoverTint.pointed = false
            old.updateHover(animated: false)
        }
        row = now
        now?.hoverTint.pointed = true
        now?.updateHover(animated: animated)
    }

    private func rowUnderPointer() -> (any PointedRow)? {
        guard let table, let pointer else { return nil }
        let p = table.convert(pointer, from: nil)
        guard table.visibleRect.contains(p) else { return nil }
        // The path field's suggestions lie over the rows.
        if PathSuggestions.covers(pointer, table) { return nil }
        // The column titles lie over the rows that scrolled up.
        if let header = table.headerView, header.window != nil, header.visibleRect.contains(header.convert(pointer, from: nil)) { return nil }
        let r = table.row(at: p)
        guard r >= 0, let found = table.rowView(atRow: r, makeIfNecessary: false) as? any PointedRow else { return nil }
        // So does a floating group header.
        var covered = false
        table.enumerateAvailableRowViews { rv, _ in
            if rv.isFloating, rv !== found, rv.convert(rv.bounds, to: table).contains(p) { covered = true }
        }
        return covered ? nil : found
    }
}
