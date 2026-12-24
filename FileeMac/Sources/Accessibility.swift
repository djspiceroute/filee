import AppKit
import FileeCore

/// VoiceOver and Full Keyboard Access (SPEC 3.11): the words of a row, and the buttons of the views that draw their own.
enum RowWords {
    /// `owner`: the window whose compare marks the view draws. `more`: what else the view shows (the Size Browser's share).
    static func of(_ item: FileItem, size: Int64, owner: AnyObject?, search: Bool = false, more: [String] = []) -> String {
        var notes = more
        if let e = CompareMarks.entry(for: item.path, owner: owner) { notes.append(e.mark.title + ": " + e.detail) }
        if let b = CloudStatusCache.shared.badge(for: item) { notes.append(b.title) }
        if let g = GitCenter.shared.mark(for: item) { notes.append(g.title) }
        if Theme.settings.newTodayMarker, item.isNew(since: startOfDay()) { notes.append("new today") }
        if ArrivalGlow.isRecent(item.path) { notes.append("just arrived") }
        if CutState.contains(item.path) { notes.append("cut") }
        return RowText.words(item, size: size, folder: search ? item.parent.abbreviatingHome : nil, notes: notes)
    }
}

extension NSView {
    /// A picture that only decorates what the words beside it say. For a control VoiceOver reads the cell, not the view:
    /// `setAccessibilityElement(false)` on an image view alone still left "image" in what it reads.
    func skippedByVoiceOver() {
        setAccessibilityElement(false)
        (self as? NSControl)?.cell?.setAccessibilityElement(false)
    }
}

/// The accessibility elements of a view that draws its own buttons (the drive bar, the path): each has a name, a place
/// and a press. An element is kept while its button is there, so VoiceOver doesn't lose its place at a redraw.
final class DrawnControls {
    struct Item {
        let id: String
        let label: String
        var help: String? = nil
        var role: NSAccessibility.Role = .button
        var selected = false
        var enabled = true
        /// On or off, for a button that stays lit.
        var value: Bool? = nil
        let rect: NSRect
        let press: () -> Void
    }

    final class Element: NSAccessibilityElement {
        var press: (() -> Void)?
        override func accessibilityPerformPress() -> Bool {
            guard let press else { return false }
            press()
            return true
        }
    }

    private weak var view: NSView?
    private var made: [String: Element] = [:]

    init(_ view: NSView) { self.view = view }

    /// Whether an accessibility client has read the elements, and may hold on to them.
    var inUse: Bool { !made.isEmpty }

    func elements(_ items: [Item]) -> [Element] {
        guard let view else { return [] }
        var now: [String: Element] = [:]
        let out = items.map { item -> Element in
            let e = made[item.id] ?? Element()
            e.setAccessibilityParent(view)
            e.setAccessibilityRole(item.role)
            e.setAccessibilityLabel(item.label)
            e.setAccessibilityHelp(item.help)
            e.setAccessibilitySelected(item.selected)
            e.setAccessibilityEnabled(item.enabled)
            if let v = item.value { e.setAccessibilityValue(v ? 1 : 0) }
            // From the view's own corner, as AppKit wants it: not flipped.
            let r = item.rect
            e.setAccessibilityFrameInParentSpace(view.isFlipped ? NSRect(x: r.minX, y: view.bounds.height - r.maxY, width: r.width, height: r.height) : r)
            e.press = item.press
            now[item.id] = e
            return e
        }
        made = now
        return out
    }
}

/// A thumbnail's tile: 1 element, read as a row is, opened by a press.
final class ThumbTile: FlippedView {
    var words: (() -> String)?
    var open: (() -> Void)?
    var onAppearance: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearance?()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .cell }
    override func accessibilityLabel() -> String? { words?() }
    override func accessibilityPerformPress() -> Bool {
        guard let open else { return false }
        open()
        return true
    }
}

/// A row of buttons that a click doesn't move the keyboard to (it stays in the files), but the keyboard itself can reach
/// with Tab from another button. It then shows the focus ring; ← and → move, Space presses.
class QuietSegments: NSSegmentedControl {
    override var acceptsFirstResponder: Bool { NSApp.currentEvent?.type != .leftMouseDown && super.acceptsFirstResponder }
}
