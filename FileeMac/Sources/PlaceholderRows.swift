import AppKit
import FileeCore

/// The soft grey bars where files of a slow folder will be (item 22). They are never files: no selection, no drop target of
/// their own, no name for VoiceOver (the pane's count says "Loading…").
enum Placeholder {
    /// Bar widths as a part of the room, so the rows look like names and not like a grid.
    private static let widths: [CGFloat] = [0.62, 0.44, 0.74, 0.52, 0.36, 0.66, 0.48]

    static func width(_ index: Int, in room: CGFloat) -> CGFloat { max(0, room) * widths[index % widths.count] }

    static var barHeight: CGFloat { (Theme.listSize * 0.6).rounded() }

    static func bar(_ r: NSRect) {
        guard r.width > 0, r.height > 0 else { return }
        Theme.line.setFill()
        let radius = min(Theme.radius(.small), r.height / 2)
        NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
    }
}

/// 1 grey row of the list, by its place among them.
final class PlaceholderRow {
    let index: Int
    init(_ index: Int) { self.index = index }
}

/// A grey row takes no selection colour.
final class PlaceholderRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {}
    override var isEmphasized: Bool { get { false } set {} }
}

/// A grey bar in 1 cell: the name's with a square where the icon will be, the others' on their column's side.
final class PlaceholderCell: NSView {
    var index = 0
    var isName = true
    var alignRight = false

    static func make(in table: NSTableView, index: Int, name: Bool, alignRight: Bool = false) -> PlaceholderCell {
        let id = NSUserInterfaceItemIdentifier("placeholder")
        let c = (table.makeView(withIdentifier: id, owner: nil) as? PlaceholderCell) ?? PlaceholderCell()
        c.identifier = id
        c.index = index
        c.isName = name
        c.alignRight = alignRight
        c.clipsToBounds = true
        c.setAccessibilityElement(false)
        c.needsDisplay = true
        return c
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let h = Placeholder.barHeight, y = ((bounds.height - h) / 2).rounded()
        if isName {
            let icon = min(18, (Theme.listSize * 1.3).rounded())
            Placeholder.bar(NSRect(x: NameCellView.iconX, y: ((bounds.height - icon) / 2).rounded(), width: icon, height: icon))
            let x = NameCellView.iconX + icon + NameCellView.iconGap + Theme.Space.xs
            Placeholder.bar(NSRect(x: x, y: y, width: Placeholder.width(index, in: bounds.width - x - Theme.Space.s), height: h))
        } else {
            let edge = Theme.Space.xs, w = Placeholder.width(index + 1, in: bounds.width - 2 * edge)
            Placeholder.bar(NSRect(x: alignRight ? bounds.width - edge - w : edge, y: y, width: w, height: h))
        }
    }
}

/// A grey tile in the thumbnails.
final class PlaceholderTile: NSCollectionViewItem {
    private final class Tile: FlippedView {
        override func draw(_ dirtyRect: NSRect) {
            let pad = Theme.Space.s, label: CGFloat = 34, h = Placeholder.barHeight
            Placeholder.bar(NSRect(x: pad, y: pad, width: bounds.width - 2 * pad, height: bounds.height - label - 2 * pad))
            let w = bounds.width * 0.6
            Placeholder.bar(NSRect(x: ((bounds.width - w) / 2).rounded(), y: bounds.height - label, width: w, height: h))
        }
    }

    override func loadView() {
        view = Tile()
        view.clipsToBounds = true
        view.setAccessibilityElement(false)
    }
}
