import AppKit
import FileeCore

/// What every view (list, columns, thumbnails) offers its pane.
protocol FileView: AnyObject {
    /// The view to place in the pane.
    var root: NSView { get }
    /// The view that takes keyboard focus.
    var focusTarget: NSView { get }
    /// Re-reads the pane's folder model. `reloaded`: the content came from disk (keep selection by path).
    func modelChanged(reloaded: Bool)
    var selectedItems: [FileItem] { get }
    /// Whether anything is selected, without building `selectedItems` (50,000 items after Select All).
    var hasSelection: Bool { get }
    func select(paths: [String], scroll: Bool)
    /// Selects the row at `index` of the visible list (the filter's best match).
    func selectVisible(_ index: Int)
    /// Selects the last row on screen (⌘↓), inside open folders too.
    func selectLast()
    /// The folder new items, pastes and drops go to. Columns: the deepest folder in focus.
    var targetFolder: String { get }
    /// Inline rename of the single selected item. False when the view has no inline editor.
    func beginInlineRename() -> Bool
    /// Fonts or zoom changed.
    func styleChanged()
    /// The pane became active or inactive: selection colour.
    func activeChanged(_ active: Bool)
    /// Frame of an item on screen, for Quick Look's zoom.
    func screenFrame(of path: String) -> NSRect?
    func expandSelected(_ expand: Bool) -> Bool
    /// Expand: every closed folder in view opens, 1 level per call. Collapse: every folder closes.
    /// False when the view has no tree or nothing changed.
    func expandAll(_ expand: Bool) -> Bool
}

extension FileView {
    var hasSelection: Bool { !selectedItems.isEmpty }
}

/// Events from a view to its pane.
protocol FileViewDelegate: AnyObject {
    func fileView(open item: FileItem)
    func fileViewSelectionChanged()
    /// A printable key without ⌘/⌃: starts or extends the filter. Returns true when used.
    func fileView(typed text: String) -> Bool
    func fileViewEscape() -> Bool
    func fileViewBackspace() -> Bool
    func fileViewMenu(for items: [FileItem]) -> NSMenu?
    func fileView(drop urls: [URL], into folder: String, copy: Bool) -> Bool
    func fileView(rename item: FileItem, to name: String)
    func fileViewBecameFocused()
    /// ← in the Size Browser: the enclosing folder, as ⌘↑.
    func fileViewGoUp()
    var isActivePane: Bool { get }
    var folderModel: FolderModel { get }
    /// Folder model for a sub-folder (tree list children, column view columns).
    func listing(of folder: String) -> [FileItem]
}

/// Draws the selection in the accent colour when the pane is active, grey when not (Location colours: the pane's colour).
final class FileRowView: NSTableRowView {
    var activePane = true

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        // Location colours: the pane's place colour, solid when active, a tint when not.
        let tint = paneTint
        let color = activePane ? (tint?.fill ?? Theme.accentFill) : (tint?.soft ?? Theme.selectionInactive)
        color.setFill()
        let r = bounds.insetBy(dx: 4, dy: 1)
        NSBezierPath(roundedRect: r, xRadius: Theme.radius(), yRadius: Theme.radius()).fill()
    }

    override var isEmphasized: Bool {
        get { activePane }
        set {}
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        isSelected && activePane ? .emphasized : .normal
    }
}

/// The name cell: new-today dot, icon, name. Text colour follows the row's selection.
final class NameCellView: NSTableCellView {
    let dot = ColorView(Theme.accent)
    let icon = NSImageView()
    let name = NSTextField(labelWithString: "")
    var indent: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        icon.imageScaling = .scaleProportionallyUpOrDown
        name.lineBreakMode = .byTruncatingMiddle
        name.cell?.usesSingleLineMode = true
        // A truncated name shows in full when the pointer rests on it.
        name.allowsExpansionToolTips = true
        addSubview(dot)
        addSubview(icon)
        addSubview(name)
        imageView = icon
        textField = name
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let h = bounds.height
        let iconSize = min(18, (Theme.listSize * 1.3).rounded())
        dot.frame = NSRect(x: 2, y: (h - 6) / 2, width: 6, height: 6)
        icon.frame = NSRect(x: 11, y: (h - iconSize) / 2, width: iconSize, height: iconSize)
        let x = icon.frame.maxX + 6
        let fh = name.intrinsicContentSize.height
        name.frame = NSRect(x: x, y: (h - fh) / 2, width: max(0, bounds.width - x - 2), height: fh)
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { name.textColor = backgroundStyle == .emphasized ? Theme.accentFillText : Theme.fg }
    }
}

/// A plain text cell for size, dates and kind.
final class TextCellView: NSTableCellView {
    let text = NSTextField(labelWithString: "")
    var alignRight = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        text.lineBreakMode = .byTruncatingTail
        text.cell?.usesSingleLineMode = true
        addSubview(text)
        textField = text
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let fh = text.intrinsicContentSize.height
        text.frame = NSRect(x: 4, y: (bounds.height - fh) / 2, width: max(0, bounds.width - 8), height: fh)
        text.alignment = alignRight ? .right : .left
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { text.textColor = backgroundStyle == .emphasized ? Theme.accentFillText.withAlphaComponent(0.85) : Theme.muted }
    }
}

/// Column ids and how each one renders an item.
enum ListColumn: String, CaseIterable {
    case name, size, modified, kind, added, created, ext, items
    /// Search results only: the folder that holds each one.
    case folder

    var title: String {
        switch self {
        case .name: return "Name"
        case .size: return "Size"
        case .modified: return "Modified"
        case .kind: return "Kind"
        case .added: return "Date Added"
        case .created: return "Created"
        case .ext: return "Extension"
        case .items: return "Items"
        case .folder: return "Where"
        }
    }

    var sortKey: SortKey { SortKey(rawValue: rawValue) ?? .name }
    var alignRight: Bool { self == .size || self == .items }

    func text(_ item: FileItem, size: Int64) -> String {
        switch self {
        case .name: return item.name
        case .size: return item.isFolder || item.kind == .directory ? (size >= 0 ? Format.size(size, base1000: Theme.settings.sizeUnitBase1000) : "--") : Format.size(item.size, base1000: Theme.settings.sizeUnitBase1000)
        case .modified: return Format.date(item.modified)
        case .kind: return Format.kind(item)
        case .added: return Format.date(item.addedOrCreated)
        case .created: return Format.date(item.created)
        case .ext: return item.ext
        case .items: return item.entryCount >= 0 ? item.entryCount.formatted() : ""
        case .folder: return item.parent.abbreviatingHome.singleLine
        }
    }
}

/// Text width with the list font, cached per string length bucket is not worth it: NSString sizing is ~1 µs.
func textWidth(_ s: String, font: NSFont) -> CGFloat {
    ceil((s as NSString).size(withAttributes: [.font: font]).width)
}

/// The spring-loading cue: a red ring on the folder a drag hovers, filled for a moment just before it opens.
/// AppKit tells the view when to show it (`springLoadingHighlightChanged`); the view gives the folder's rect.
final class SpringCue {
    private let ring = CueRing()

    init() {
        ring.wantsLayer = true
        ring.layer?.borderWidth = 2
        ring.isHidden = true
    }

    func show(in view: NSView, rect: NSRect?, highlight: NSSpringLoadingHighlight) {
        guard let rect, highlight != .none else { return hide() }
        if ring.superview !== view { view.addSubview(ring) }
        ring.frame = rect.insetBy(dx: 2, dy: 0)
        ring.layer?.cornerRadius = Theme.radius(6)
        ring.layer?.borderColor = Theme.accent.cgColor
        ring.layer?.backgroundColor = (highlight == .emphasized ? Theme.accent.withAlphaComponent(0.25) : .clear).cgColor
        ring.isHidden = false
    }

    func hide() {
        ring.isHidden = true
        ring.removeFromSuperview()
    }
}

/// Never takes the mouse or a drag: they go to the list under it.
final class CueRing: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Thumbnails: no insertion bar between tiles. The grid is sorted, so a drop between 2 tiles goes to the folder anyway.
final class NoGapIndicator: NSView, NSCollectionViewElement {}

/// Inline rename for views whose rows reload under them (columns, thumbnails): a text field laid over the name,
/// owned by the view, not by a cell, so a reload can't take it away mid-edit. ↩ renames, Esc or a click elsewhere
/// keeps the old name (as Finder). The name's stem is selected, not the extension.
final class FloatingRename: NSObject, NSTextFieldDelegate {
    private let field = NSTextField()
    private var item: FileItem?
    private weak var host: NSView?
    private var cancelled = false
    var onCommit: ((FileItem, String) -> Void)?

    var isEditing: Bool { item != nil }

    override init() {
        super.init()
        field.isBordered = true
        field.bezelStyle = .squareBezel
        field.focusRingType = .exterior
        field.cell?.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.delegate = self
    }

    func begin(_ it: FileItem, in view: NSView, rect: NSRect, font: NSFont, alignment: NSTextAlignment = .left) {
        end(commit: false)
        item = it
        host = view
        cancelled = false
        field.font = font
        field.alignment = alignment
        field.stringValue = it.name
        field.frame = rect
        view.addSubview(field)
        view.window?.makeFirstResponder(field)
        if let editor = field.currentEditor() {
            let stem = it.isFolder ? it.name : it.stem
            editor.selectedRange = NSRange(location: 0, length: (stem as NSString).length)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            cancelled = true
            end(commit: false)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        // ↩ (or Tab) ends with a rename; leaving the field any other way keeps the name.
        let movement = (obj.userInfo?["NSTextMovement"] as? Int).flatMap(NSTextMovement.init(rawValue:))
        end(commit: !cancelled && (movement == .return || movement == .tab))
    }

    private func end(commit: Bool) {
        guard let it = item else { return }
        item = nil
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = self.host
        field.removeFromSuperview()
        if commit, !name.isEmpty, name != it.name { onCommit?(it, name) }
        if let host { host.window?.makeFirstResponder(host) }
    }
}
