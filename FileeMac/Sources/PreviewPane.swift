import AppKit
import FileeCore
import ImageIO
import Quartz
import UniformTypeIdentifiers

/// The side preview (View > Show or Hide Preview, the command bar's right-most button): a live Quick Look of the
/// selected file on the right of the panes, and its details under it. Hidden by default: Quick Look's renderers cost
/// memory only while it shows. The details (dimensions, permissions) are read off the main thread, and only the
/// last selection's answer is shown.
final class PreviewPane: FlippedView {
    static let width: CGFloat = 320

    private var preview: QLPreviewView?
    private let placeholder = label("Select a file to preview it", size: .body, color: Theme.muted)
    /// A file on a network drive (item 21): its type's icon, why there's no preview, and a button for this 1 file.
    private let typeIcon = NSImageView()
    private let showButton = NSButton(title: "Show Preview", target: nil, action: nil)
    private var offItem: FileItem?
    /// The files whose preview was asked for, until the preview hides.
    private var asked = Set<String>()
    private let details = PreviewDetailsView()
    private let detailsScroll = NSScrollView()
    private let line = ColorView(Theme.line)
    private var shownPath: String?
    private var ask = 0
    private var debounce: DispatchWorkItem?
    /// A command asked for a row before its file was read: done once it is.
    private var pendingEdit: String?
    /// The file the pane was last asked to show.
    private var wanted: String?

    override init(frame: NSRect) {
        super.init(frame: frame)
        // Until `setShown`: its first slide in is like every other.
        isHidden = true
        wantsLayer = true
        paint()
        placeholder.alignment = .center
        detailsScroll.drawsBackground = false
        detailsScroll.hasVerticalScroller = true
        detailsScroll.autohidesScrollers = true
        detailsScroll.documentView = details
        details.onFold = { [weak self] in self?.folded() }
        details.onResize = { [weak self] in
            self?.needsLayout = true
            self?.layoutSubtreeIfNeeded()
        }
        showButton.bezelStyle = .rounded
        showButton.font = Theme.ui(.control)
        showButton.toolTip = "Reads this file from the network drive. Settings > Browsing turns previews on for every file there."
        showButton.target = self
        showButton.action = #selector(showAsked)
        typeIcon.imageScaling = .scaleProportionallyUpOrDown
        typeIcon.isHidden = true
        typeIcon.skippedByVoiceOver()
        showButton.isHidden = true
        for v in [placeholder, typeIcon, showButton, detailsScroll, line] as [NSView] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// QA: the details as shown, a "Label: value" line each, technical ones only while they're open.
    var qaText: String { details.qaText }
    /// QA: whether the technical details are open, and whether every value starts at 1 edge, right of every label, whole.
    var qaTechnical: Bool { details.technicalShown }
    func qaClickFold() { details.qaClickFold() }
    var qaAligned: Bool {
        layoutSubtreeIfNeeded()
        return details.qaAligned
    }
    /// QA: the file the Quick Look view is showing, nil when none.
    var qaPreviewPath: String? { preview?.isHidden == false ? (preview?.previewItem as? NSURL)?.path : nil }

    var qaDetails: PreviewDetailsView { details }
    /// QA: a file chosen and let go before its details are read. They arrive later: nothing may show them.
    func qaSelectThenNothing(_ item: FileItem) {
        render([item])
        render([])
    }
    var qaOff: Bool { offItem != nil && !showButton.isHidden && !placeholder.isHidden && bounds.contains(showButton.frame) }
    func qaClickShow() { showButton.performClick(nil) }

    /// QA: the contrast ratio between the details' text and the pane, as shown.
    var qaContrast: Double {
        var ratio = 0.0
        effectiveAppearance.performAsCurrentDrawingAppearance {
            ratio = NSColor.contrast(details.valueColor, layer?.backgroundColor.flatMap { NSColor(cgColor: $0) })
        }
        return ratio
    }

    /// The layer's colour is a fixed CGColor: resolved in the pane's own appearance (Filee's theme), never in the one
    /// AppKit happens to draw in. The pane is made when it first shows, so it paints again once it's in the window.
    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = Theme.surface.cgColor }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        paint()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    func appearanceChanged() {
        paint()
        line.color = Theme.line
    }

    /// Hidden: the Quick Look view goes, with its memory.
    func setShown(_ shown: Bool) {
        // Sliding in: "Select a file…" only once it's known that none is (`show` says so a moment later).
        if shown && isHidden { placeholder.isHidden = true }
        isHidden = !shown
        if !shown {
            ask += 1
            details.finishComment()
            pendingEdit = nil
            debounce?.cancel()
            debounce = nil
            preview?.close()
            preview?.removeFromSuperview()
            preview = nil
            shownPath = nil
            shownItems = []
            asked = []
        }
    }

    /// The selection changed: the first selected item, after a short pause (arrow keys held down don't render every file).
    func show(_ items: [FileItem]) {
        guard !isHidden else { return }
        debounce?.cancel()
        if items.first?.path != wanted { pendingEdit = nil }
        wanted = items.first?.path
        let work = DispatchWorkItem { [weak self] in self?.render(items) }
        debounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func render(_ items: [FileItem]) {
        guard !isHidden else { return }
        // What is still being read for the last file is out of date from here on, whatever shows next.
        ask += 1
        guard let item = items.first else {
            noPreview("Select a file to preview it", for: nil)
            details.show(nil)
            shownItems = []
            needsLayout = true
            return
        }
        if let message = ArchiveUI.linkMessage(item.path) {
            noPreview(message, for: item)
            showButton.isHidden = true
            details.show(PreviewDetails(name: item.name.singleLine), selected: items.count)
            shownItems = items
            needsLayout = true
            return
        } else if !asked.contains(item.path), NetworkFolders.previewsOff(for: item) {
            noPreview("Previews are off on network drives", for: item)
        } else {
            showPreview(of: item)
        }
        let content = offItem == nil
        let count = items.count
        // Another file: its name at once, the rows come from the disk. The same one again (a change to it, a theme switch,
        // Show Preview) keeps its rows until they're read.
        if details.path != item.path || details.selected != count {
            details.show(PreviewDetails(name: item.name.singleLine), selected: count)
        }
        let n = ask
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let read = PreviewDetails.read(item, content: content)
            DispatchQueue.main.async {
                guard let self, n == self.ask else { return }
                self.details.show(read, selected: count)
                self.needsLayout = true
                if let id = self.pendingEdit {
                    self.pendingEdit = nil
                    self.layoutSubtreeIfNeeded()
                    self.details.edit(id)
                }
            }
        }
        shownItems = items
    }

    /// The last selection drawn, for the button.
    private var shownItems: [FileItem] = []

    @objc private func showAsked() {
        guard let item = offItem else { return }
        asked.insert(item.path)
        render(shownItems)
    }

    /// Words instead of a preview. `item`: a file whose preview is off, with its icon and the button.
    private func noPreview(_ text: String, for item: FileItem?) {
        shownPath = nil
        offItem = item
        preview?.previewItem = nil
        preview?.isHidden = true
        placeholder.stringValue = text
        placeholder.isHidden = false
        typeIcon.image = item.map { Icons.icon(for: $0) }
        typeIcon.isHidden = item == nil
        showButton.isHidden = item == nil
        needsLayout = true
    }

    private func showPreview(of item: FileItem) {
        offItem = nil
        placeholder.isHidden = true
        typeIcon.isHidden = true
        showButton.isHidden = true
        if preview == nil, let p = QLPreviewView(frame: .zero, style: .compact) {
            p.autostarts = true
            p.shouldCloseWithWindow = true
            addSubview(p)
            preview = p
            needsLayout = true
        }
        preview?.isHidden = false
        if item.path != shownPath {
            shownPath = item.path
            preview?.previewItem = item.url as NSURL
        }
    }

    /// The Change Tags…, Edit Comment…, Change Default App… and Change Permissions… commands: the row's own click.
    func edit(_ id: String) {
        if let path = wanted, ArchiveCache.shared.isInside(path) { return }
        if details.path == wanted { details.edit(id) } else { pendingEdit = id }
    }

    /// Opens or folds the technical details, as a click on their row does.
    func toggleTechnical() { details.toggle() }

    /// The user opened or folded the technical details: the area takes their height, and scrolls to them where it can't.
    private func folded() {
        needsLayout = true
        layoutSubtreeIfNeeded()
        if details.technicalShown { details.scrollToVisible(NSRect(x: 0, y: details.frame.height - 1, width: 1, height: 1)) }
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height, edge = Theme.Space.m, gap = Theme.Space.s
        line.frame = NSRect(x: 0, y: 0, width: 1, height: h)
        let content = details.height(width: w - 1)
        let detailH = min(h * 0.45, max(120, content))
        preview?.frame = NSRect(x: 1, y: 0, width: w - 1, height: max(0, h - detailH - gap))
        // With a button under it the words stay put while the details' height changes from file to file.
        let middle = offItem == nil ? (h - detailH) / 2 : h * 0.55 / 2
        placeholder.frame = NSRect(x: edge, y: max(0, middle - 10), width: w - 2 * edge, height: 20)
        let side = 2 * Theme.Space.xl
        typeIcon.frame = NSRect(x: ((w - side) / 2).rounded(), y: placeholder.frame.minY - gap - side, width: side, height: side)
        let button = showButton.intrinsicContentSize
        showButton.frame = NSRect(x: ((w - button.width) / 2).rounded(), y: placeholder.frame.maxY + gap, width: button.width, height: button.height)
        detailsScroll.frame = NSRect(x: 1, y: h - detailH, width: w - 1, height: detailH)
        // A scroller that takes room (a mouse, "always show") leaves the rows a little less.
        let inner = detailsScroll.contentSize.width
        details.frame = NSRect(x: 0, y: 0, width: inner, height: max(details.height(width: inner), detailsScroll.contentSize.height))
    }
}

/// What the preview says about a file: the rows most people read, then the technical ones, folded away.
struct PreviewDetails {
    var name: String
    var rows: [(label: String, value: String)] = []
    var technical: [(label: String, value: String)] = []
    /// The file itself, once read: what the changeable rows act on.
    var item: FileItem?
    /// Its type, when the app that opens it can be changed (`DefaultApps.type`).
    var type: UTType?
    var tags: [(name: String, label: Int)] = []
    var comment = ""
    /// We own it (or are root), so its permissions can change.
    var ownedByUs = false

    init(name: String) { self.name = name }

    /// Off the main thread. The words and rounding are the list's and Get Info's (`Format`). No content is read but an
    /// image's header, and not even that with `content` false (a network drive, item 21).
    static func read(_ item: FileItem, content: Bool = true) -> PreviewDetails {
        var d = PreviewDetails(name: item.name.singleLine)
        let url = item.url
        let v = try? url.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey])
        d.rows.append(("Kind", Format.kind(item)))
        if !item.isFolder, let size = v?.fileSize { d.rows.append(("Size", Format.size(Int64(size)))) }
        if content, let type = v?.contentType, type.conforms(to: .image), let src = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
            d.rows.append(("Dimensions", "\(w) × \(h) px"))
        }
        let created = v?.creationDate?.timeIntervalSince1970, modified = v?.contentModificationDate?.timeIntervalSince1970
        if let created { d.rows.append(("Created", Format.date(created))) }
        if let modified { d.rows.append(("Modified", Format.date(modified))) }
        d.rows.append(("Where", ArchiveCache.shared.displayPath(item.parent).abbreviatingHome.singleLine))
        d.item = item
        d.type = DefaultApps.type(of: item)
        if !item.isFolder, item.ext != "app" {
            let app = DefaultApps.app(for: url, type: d.type?.identifier)
            d.rows.append(("Opens with", app.map(OpenWithMenu.name) ?? "No app"))
        }
        d.tags = FileTags.labelled(item.path)
        d.rows.append(("Tags", d.tags.map(\.name.singleLine).joined(separator: ", ")))
        d.comment = FinderComment.read(item.path)
        d.rows.append(("Comment", d.comment))

        if let type = v?.contentType { d.technical.append(("Type ID", type.identifier)) }
        let attrs = try? FileManager.default.attributesOfItem(atPath: item.path)
        if let bits = attrs?[.posixPermissions] as? Int {
            let mode = FileMode(bits)
            d.technical.append(("Permissions", "\(mode.symbolic(folder: item.isFolder)) (\(mode.octal))"))
        }
        let owner = (attrs?[.ownerAccountID] as? NSNumber)?.intValue
        d.ownedByUs = getuid() == 0 || owner == nil || owner == Int(getuid())
        if let created { d.technical.append(("Created at", Format.exactDate(created))) }
        if let modified { d.technical.append(("Modified at", Format.exactDate(modified))) }
        // No thousands separators: it's an identifier, as `ls -i` prints it.
        if let inode = attrs?[.systemFileNumber] as? UInt64 { d.technical.append(("Inode", String(inode))) }
        return d
    }
}

/// The details under the preview: the file's name, then a label and a value a row, the values at 1 edge. Technical
/// details fold under their own row; whether they're open is kept in state.json (`previewTechnical`).
/// With 1 file selected, 4 rows change it (item 18): Opens with, Tags and Permissions open a menu (▾), Comment is a text
/// field. With several, they only say what the first file has.
final class PreviewDetailsView: FlippedView, NSTextFieldDelegate {
    var onFold: (() -> Void)?
    /// The rows need another height: a comment being typed took a line more.
    var onResize: (() -> Void)?
    /// The file shown, and how many are selected with it.
    private(set) var path: String?
    private(set) var selected = 0
    private var shown: PreviewDetails?
    /// The comment being typed belongs to this file, whatever is selected by the time it's saved.
    private var commentPath: String?
    private var commentCancelled = false
    let valueColor = Theme.fg2
    private(set) var technicalShown = AppDelegate.shared.state.previewTechnical

    private let name = PreviewDetailsView.text(.control, weight: .semibold, color: Theme.fg)
    private let fold = NSButton(title: "Technical details", target: nil, action: nil)
    private var rows: [Row] = []
    private var technical: [Row] = []

    private struct Row {
        let label: NSTextField
        let value: NSTextField
        let kind: Kind
        enum Kind { case plain, menu, comment }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        fold.isBordered = false
        fold.bezelStyle = .regularSquare
        fold.setButtonType(.momentaryChange)
        fold.font = Theme.ui(.body)
        fold.contentTintColor = Theme.muted
        fold.imagePosition = .imageLeading
        fold.imageHugsTitle = true
        fold.alignment = .left
        fold.target = self
        fold.action = #selector(toggle)
        fold.isHidden = true
        for v in [name, fold] as [NSView] { addSubview(v) }
        foldChanged()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Selectable, so a value can be copied; it wraps rather than hide its end.
    private static func text(_ size: Theme.TextSize, weight: NSFont.Weight = .regular, color: NSColor) -> NSTextField {
        let t = NSTextField(wrappingLabelWithString: "")
        t.font = Theme.ui(size, weight: weight)
        t.textColor = color
        t.isSelectable = true
        return t
    }

    func show(_ d: PreviewDetails?, selected: Int = 1) {
        // Another file: a comment being typed is saved to the one it was typed for, before its field goes.
        if path != d?.item?.path { finishComment() }
        shown = d
        path = d?.item?.path
        self.selected = selected
        name.stringValue = d.map { selected > 1 ? "\(selected.formatted()) selected · first:\n\($0.name)" : $0.name } ?? ""
        fill(&rows, d?.rows ?? [])
        fill(&technical, d?.technical ?? [])
        fold.isHidden = technical.isEmpty
        foldChanged()
        needsLayout = true
    }

    /// 1 real item, and changes allowed. A link's tags, comment and permissions are its target's: not changed here.
    private var editable: Bool {
        guard selected == 1, let item = shown?.item, item.kind != .symlink else { return false }
        return !OperationCenter.shared.readOnly && !ArchiveCache.shared.isInsideResolved(item.path)
    }

    private func kind(_ label: String) -> Row.Kind {
        guard editable else { return .plain }
        switch label {
        case "Tags": return .menu
        case "Comment": return .comment
        case "Opens with": return shown?.type != nil ? .menu : .plain
        case "Permissions": return shown?.ownedByUs == true ? .menu : .plain
        default: return .plain
        }
    }

    /// The rows are kept from file to file: arrow keys held down don't make new views. Only a row whose kind changes is
    /// made again. Empty rows show only where they can be filled in.
    private func fill(_ rows: inout [Row], _ values: [(label: String, value: String)]) {
        let values = values.filter { !$0.value.isEmpty || kind($0.label) != .plain }
        while rows.count > values.count { remove(rows.removeLast()) }
        for (i, v) in values.enumerated() {
            let kind = kind(v.label)
            if i < rows.count, rows[i].kind != kind {
                remove(rows[i])
                rows[i] = makeRow(kind)
            } else if i == rows.count {
                rows.append(makeRow(kind))
            }
            let r = rows[i]
            r.label.stringValue = v.label
            r.value.setAccessibilityLabel(v.label)
            r.value.toolTip = nil
            switch kind {
            case .plain: r.value.stringValue = v.value
            case .menu: fillMenu(r.value, v)
            case .comment:
                // Read again while it's typed in (another change to the file): the typing stays.
                if r.value.currentEditor() == nil { r.value.stringValue = v.value }
            }
        }
    }

    private func remove(_ r: Row) {
        r.label.removeFromSuperview()
        r.value.removeFromSuperview()
    }

    private func makeRow(_ kind: Row.Kind) -> Row {
        let value: NSTextField
        switch kind {
        case .plain: value = Self.text(.body, color: valueColor)
        case .menu:
            value = DetailMenuField(wrappingLabelWithString: "")
            value.font = Theme.ui(.body)
            value.isSelectable = false
        case .comment:
            value = Self.text(.body, color: valueColor)
            value.isEditable = true
            // Muted: in the values' own colour it read as a comment someone wrote.
            value.placeholderAttributedString = NSAttributedString(string: "Add a comment", attributes: [
                .font: Theme.ui(.body), .foregroundColor: Theme.muted])
            value.toolTip = "Click to change it. ↩ saves, ⌥↩ starts a new line, Esc cancels"
            value.delegate = self
        }
        let r = Row(label: label("", size: .body, color: Theme.muted), value: value, kind: kind)
        addSubview(r.label)
        addSubview(r.value)
        return r
    }

    /// A ▾ value: its words, the tags' dots before their names, in the accent colour that says it can be clicked.
    private func fillMenu(_ value: NSTextField, _ v: (label: String, value: String)) {
        guard let field = value as? DetailMenuField, let item = shown?.item else { return }
        if ArchiveCache.shared.isInside(item.path) {
            field.makeMenu = nil
            field.stringValue = v.value
            field.toolTip = "Read-only archive"
            return
        }
        let font = Theme.ui(.body)
        let words: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Theme.accentText]
        let text = NSMutableAttributedString()
        let browser = window?.windowController as? BrowserWindowController
        switch v.label {
        case "Tags":
            for (i, t) in (shown?.tags ?? []).enumerated() {
                if i > 0 { text.append(NSAttributedString(string: "  ", attributes: words)) }
                let dot = NSTextAttachment()
                dot.image = DetailMenus.dot(t.label, size: font.pointSize)
                dot.bounds = NSRect(x: 0, y: font.descender / 2, width: font.pointSize, height: font.pointSize)
                text.append(NSAttributedString(attachment: dot))
                text.append(NSAttributedString(string: "\u{00a0}" + t.name.singleLine, attributes: words))
            }
            if text.length == 0 { text.append(NSAttributedString(string: "Add tags", attributes: words)) }
            field.toolTip = "Add or remove Finder tags"
            field.makeMenu = { [weak browser] in DetailMenus.tags(item.path, in: browser) }
        case "Opens with":
            text.append(NSAttributedString(string: v.value, attributes: words))
            field.toolTip = "Choose the app that opens every .\(item.ext) file"
            let type = shown?.type
            field.makeMenu = { [weak browser] in type.map { DetailMenus.apps(item, type: $0, in: browser) } }
        default:
            text.append(NSAttributedString(string: v.value, attributes: words))
            field.toolTip = "Change who can read, change or run it"
            field.makeMenu = { DetailMenus.permissions(item) }
        }
        text.append(NSAttributedString(string: "\u{00a0}▾", attributes: words))
        field.attributedStringValue = text
        field.setAccessibilityValue(v.value)
    }

    private func field(_ label: String) -> NSTextField? { (rows + technical).first { $0.label.stringValue == label }?.value }

    /// A command opens a row as a click would.
    func edit(_ id: String) {
        if let path = shown?.item?.path, ArchiveCache.shared.isInside(path) { return }
        switch id {
        case "editComment":
            guard let f = field("Comment"), f.isEditable else { return NSSound.beep() }
            f.scrollToVisible(f.bounds)
            window?.makeFirstResponder(f)
        case "editPermissions":
            if !technicalShown { toggle() }
            open("Permissions")
        case "editTags": open("Tags")
        default: open("Opens with")
        }
    }

    private func open(_ label: String) {
        guard let f = field(label) as? DetailMenuField else { return NSSound.beep() }
        layoutSubtreeIfNeeded()
        f.scrollToVisible(f.bounds)
        f.openMenu()
    }

    // MARK: The comment

    /// Saves what is being typed and leaves the field.
    func finishComment() {
        if field("Comment")?.currentEditor() != nil { window?.makeFirstResponder(nil) }
    }

    func controlTextDidBeginEditing(_ obj: Notification) { commentPath = path }

    func controlTextDidChange(_ obj: Notification) {
        // Reading it hands the typed text to the field, which measures its own.
        _ = (obj.object as? NSTextField)?.stringValue
        needsLayout = true
        onResize?()
    }

    /// ↩, a click elsewhere or another file selected saves it; Esc puts the old words back.
    func controlTextDidEndEditing(_ obj: Notification) {
        guard let f = obj.object as? NSTextField, let target = commentPath else { return }
        commentPath = nil
        let text = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if commentCancelled {
            commentCancelled = false
            f.stringValue = shown?.comment ?? ""
        } else if target != path || text != shown?.comment {
            OperationCenter.shared.setComment(target, text)
        }
        onResize?()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): break
        case #selector(NSResponder.cancelOperation(_:)): commentCancelled = commentPath != nil
        default: return false
        }
        // The keys go back to the files.
        if let browser = window?.windowController as? BrowserWindowController { browser.activePane.focusContent() } else { window?.makeFirstResponder(nil) }
        return true
    }

    @objc func toggle() {
        technicalShown.toggle()
        AppDelegate.shared.setPreviewTechnical(technicalShown)
        foldChanged()
        onFold?()
    }

    private func foldChanged() {
        fold.image = Icons.symbol(technicalShown ? "chevron.down" : "chevron.right", size: 12)
        fold.toolTip = technicalShown ? "Hide the technical details" : "Show the type ID, permissions, exact dates and inode"
        fold.setAccessibilityRole(.disclosureTriangle)
        fold.setAccessibilityLabel("Technical details")
        fold.setAccessibilityDisclosed(technicalShown)
        for r in technical {
            r.label.isHidden = !technicalShown
            r.value.isHidden = !technicalShown
        }
    }

    // MARK: Layout

    func height(width: CGFloat) -> CGFloat { place(width: width, apply: false) }

    override func layout() {
        super.layout()
        _ = place(width: bounds.width, apply: true)
    }

    /// 1 pass for both: the height the rows need at this width, and (`apply`) their frames.
    private func place(width: CGFloat, apply: Bool) -> CGFloat {
        guard !name.stringValue.isEmpty else { return 0 }
        let edge = Theme.Space.m, gap = Theme.Space.xs
        // Every label sets the column, folded or not: opening the technical rows moves nothing above them.
        // A label exactly as wide as its intrinsic size can still shorten its text ("Per…ssions"): a few points spare.
        let labelW = ((rows + technical).map { ceil($0.label.intrinsicContentSize.width) }.max() ?? 0) + Theme.Space.xs
        let valueX = edge + labelW + Theme.Space.s
        let valueW = max(40, width - valueX - edge)
        var y = Theme.Space.s
        func put(_ v: NSView, x: CGFloat, w: CGFloat, h: CGFloat) {
            if apply { v.frame = NSRect(x: x, y: y, width: w, height: h) }
        }
        let nameH = Self.height(name, width: width - 2 * edge)
        put(name, x: edge, w: width - 2 * edge, h: nameH)
        y += nameH + Theme.Space.s
        func putRows(_ rows: [Row]) {
            for r in rows {
                let h = Self.height(r.value, width: valueW)
                put(r.label, x: edge, w: labelW, h: ceil(r.label.intrinsicContentSize.height))
                put(r.value, x: valueX, w: valueW, h: h)
                y += h + gap
            }
        }
        putRows(rows)
        if !fold.isHidden {
            y += gap
            let size = fold.intrinsicContentSize
            put(fold, x: edge, w: min(width - 2 * edge, ceil(size.width) + gap), h: max(20, ceil(size.height)))
            y += max(20, ceil(size.height)) + gap
            if technicalShown { putRows(technical) }
        }
        return ceil(y + gap)
    }

    /// Measured a few points narrower than drawn: a label can break a line a little before the measure says so, and then
    /// its last line is cut off.
    private static func height(_ field: NSTextField, width: CGFloat) -> CGFloat {
        ceil(field.sizeThatFits(NSSize(width: max(20, width - 6), height: 10_000)).height)
    }

    // MARK: QA

    /// The ▾ row's menu, as a click makes it.
    func qaMenu(_ label: String) -> NSMenu? { (field(label) as? DetailMenuField)?.makeMenu?() }
    /// Types a comment as a person would: a click in the field, the words, then ↩, Esc, or a click elsewhere.
    func qaComment(_ text: String, end: String) -> Bool {
        guard let f = field("Comment"), f.isEditable, let window, window.makeFirstResponder(f), let editor = f.currentEditor() as? NSTextView else { return false }
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        switch end {
        case "return": return control(f, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        case "escape": return control(f, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        default: return true
        }
    }

    func qaClickFold() { fold.performClick(nil) }

    var qaText: String {
        guard !name.stringValue.isEmpty else { return "" }
        let shown = rows + (technicalShown ? technical : [])
        return ([name.stringValue] + shown.map { "\($0.label.stringValue): \($0.value.stringValue)" }).joined(separator: "\n")
    }

    var qaAligned: Bool {
        let shown = rows + (technicalShown ? technical : [])
        let labelEnd = shown.map(\.label.frame.maxX).max() ?? 0
        var bottom = name.frame.maxY
        for r in shown {
            // 1 edge for the values, labels whole and left of it, rows one under the other, no value cut off.
            guard r.value.frame.minX == shown[0].value.frame.minX, labelEnd < r.value.frame.minX,
                  // AppKit's own answer to "is this text shortened?": an expansion frame only when it is.
                  r.label.cell?.expansionFrame(withFrame: r.label.bounds, in: r.label).isEmpty == true, r.value.frame.minY >= bottom,
                  r.value.frame.height >= r.value.sizeThatFits(NSSize(width: r.value.frame.width, height: 10_000)).height,
                  r.value.frame.maxX <= bounds.width else { return false }
            bottom = r.value.frame.maxY
        }
        return !shown.isEmpty && bottom <= bounds.height
    }
}
