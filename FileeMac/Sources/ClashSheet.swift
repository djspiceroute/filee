import AppKit
import FileeCore
import QuickLookThumbnailing

/// The name-clash sheet (SPEC 5.8, roadmap item 10): the item being copied and the one already there side by side,
/// each with its preview, kind, date and size, and which is newer. Skip, Keep Both, Keep Newer (2 folders: Merge),
/// Replace, Stop, and "Do this for the other N clashes". A window sheet, not an app-modal alert: the transfer waits
/// on its own thread, the window and its other panes keep working, and QA can read and press it.
final class ClashSheet: NSObject {
    /// The sheets on screen, oldest first (several transfers can clash at once; AppKit queues their sheets).
    private(set) static var open: [ClashSheet] = []

    let clash: Clash
    let mode: Transfer.Mode
    let panel: NSWindow
    private let applyBox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private var buttons: [(ConflictChoice, NSButton)] = []
    private var labels: [String: NSTextField] = [:]
    private var thumbs: [NSImageView] = []
    private var answer: ((ConflictChoice, Bool) -> Void)?
    private weak var defaultButton: NSButton?

    static let minSize = NSSize(width: 600, height: 336)
    /// Without the "Do this for the other N clashes" box (nothing else to answer) the buttons move up into its row.
    static let compactSize = NSSize(width: 600, height: 290)
    static func showsApplyBox(_ clash: Clash) -> Bool { clash.insideMerge || clash.remaining > 0 }
    /// What happens to folders (`Clash.folderNote`), on the sheet itself: 2 lines at the narrowest width.
    static let noteHeight: CGFloat = 44
    static func size(_ clash: Clash) -> NSSize {
        var s = showsApplyBox(clash) ? minSize : compactSize
        // The tick's row already leaves some room above the buttons.
        if clash.folderNote != nil { s.height += showsApplyBox(clash) ? 36 : 48 }
        return s
    }
    private var size: NSSize { Self.size(clash) }
    /// Each height remembers its own size: a taller sheet's size would leave the short one an empty strip.
    private var sizeKey: String {
        (Self.showsApplyBox(clash) ? "clashSheet" : "clashSheetCompact") + (clash.folderNote == nil ? "" : "Note")
    }

    /// Shows the sheet on `window` (or as a panel of its own without one) and calls `done` once, on main.
    @discardableResult
    static func ask(_ clash: Clash, mode: Transfer.Mode, in window: NSWindow?, done: @escaping (ConflictChoice, Bool) -> Void) -> ClashSheet {
        let s = ClashSheet(clash: clash, mode: mode, done: done)
        open.append(s)
        if let window {
            window.beginSheet(s.panel) { _ in }
        } else {
            s.panel.center()
            s.panel.makeKeyAndOrderFront(nil)
        }
        return s
    }

    private init(clash: Clash, mode: Transfer.Mode, done: @escaping (ConflictChoice, Bool) -> Void) {
        self.clash = clash
        self.mode = mode
        answer = done
        panel = FileePanel(contentRect: NSRect(origin: .zero, size: Self.size(clash)), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        super.init()
        panel.title = "Name clash"
        panel.contentMinSize = size
        build()
        if let saved = AppDelegate.shared.panelSize(sizeKey, min: size, window: panel) { panel.setContentSize(saved) }
        loadThumbnails()
    }

    // MARK: Words

    private var verb: String { mode == .copy ? "copying" : "moving" }

    static func title(_ clash: Clash) -> String {
        let folder = ((clash.target.path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        return "“\(clash.name.singleLine)” is already in \(folder.singleLine)"
    }

    static func replaceNote(_ clash: Clash) -> String {
        clash.deletesTarget ? "No Trash here: Replace deletes the \(clash.bothFolders ? "whole folder" : "one") there for good."
            : "Replace moves the \(clash.bothFolders ? "whole folder" : "one") already there to the Trash."
    }

    /// "NEWER · copying", "OLDER · there", or the side alone when the times are the same.
    func badge(source: Bool) -> String {
        let side = source ? verb : "there"
        switch clash.sourceIsNewer {
        case .some(let newer): return "\(newer == source ? "NEWER" : "OLDER") · \(side)"
        case .none: return clash.source.modified != nil && clash.target.modified != nil ? "SAME TIME · \(side)" : side
        }
    }

    static func details(_ side: Clash.Side) -> (kind: String, date: String, size: String) {
        let url = URL(fileURLWithPath: side.path)
        let kind = (try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey]))?.localizedTypeDescription
            ?? (side.isFolder ? "Folder" : "Item")
        let date = side.modified.map { Format.date($0.timeIntervalSince1970) } ?? "--"
        let size: String
        if let n = side.itemCount, side.isFolder {
            size = Count.of(n, "item", "items")
        } else if let b = side.size {
            size = Format.size(b)
        } else {
            size = "--"
        }
        return (kind, date, size)
    }

    var applyTitle: String {
        if clash.insideMerge { return clash.bothFolders ? "Do this for the other folders inside" : "Do this for the other clashes inside" }
        let n = clash.remaining
        return "Do this for the other \(Count.of(n, "clash", "clashes"))"
    }

    /// The answers on the sheet, left to right after Stop. 2 folders: Merge in place of Keep Newer.
    var choices: [(ConflictChoice, String)] {
        [(.skip, "Skip"), (.keepBoth, "Keep Both"), clash.bothFolders ? (.merge, "Merge") : (.keepNewer, "Keep Newer"), (.replace, "Replace")]
    }

    func tooltip(_ c: ConflictChoice) -> String {
        switch c {
        case .skip: return "Leave the one already there and don't \(mode == .copy ? "copy" : "move") this one"
        case .keepBoth: return "\(mode == .copy ? "Copy" : "Move") this one under a new name: “\(FileOps.uniqueName(clash.name, in: (clash.target.path as NSString).deletingLastPathComponent))”"
        case .keepNewer:
            switch clash.sourceIsNewer {
            case .some(true): return "This one is newer: it replaces the one there (which \(clash.deletesTarget ? "is deleted for good: there is no Trash here" : "goes to the Trash"))"
            case .some(false): return "The one there is newer: it stays, this one is skipped"
            case .none: return "Same time: the one there stays, this one is skipped"
            }
        case .merge: return "Put this folder's items into the one there. Each clash inside is asked about"
        case .replace: return clash.deletesTarget ? "The one there is deleted for good, once this one is complete: there is no Trash here"
            : "The one there goes to the Trash, once this one is complete"
        case .stop: return "Stop the \(mode == .copy ? "copy" : "move") here. What's done stays done"
        }
    }

    // MARK: Layout

    private func build() {
        let scroll = NSScrollView(frame: NSRect(origin: .zero, size: Self.minSize))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.autoresizingMask = [.width, .height]
        let v = FlippedView(frame: NSRect(origin: .zero, size: Self.minSize))
        v.autoresizingMask = [.width]
        scroll.documentView = v
        panel.contentView = scroll
        let w = Self.minSize.width, edge = Theme.Space.l, inner = w - 2 * edge

        let title = label(Self.title(clash), size: .title, weight: .bold, color: Theme.fg)
        title.frame = NSRect(x: edge, y: edge, width: inner, height: 20)
        title.autoresizingMask = [.width]
        title.setAccessibilityRole(.staticText)
        labels["title"] = title
        let from = ((clash.source.path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        let sub = label("\(mode == .copy ? "Copying" : "Moving") from \(from.singleLine). \(Self.replaceNote(clash))",
                        size: .body, color: Theme.muted)
        sub.frame = NSRect(x: edge, y: 40, width: inner, height: 16)
        sub.autoresizingMask = [.width]
        sub.toolTip = sub.stringValue
        labels["subtitle"] = sub
        v.addSubview(title)
        v.addSubview(sub)

        let gap = Theme.Space.m, pad = Theme.Space.m
        let cardW = (inner - gap) / 2, beside = pad + 64 + pad
        for (i, side) in [clash.source, clash.target].enumerated() {
            let isSource = i == 0
            let card = ClashCard(frame: NSRect(x: edge + CGFloat(i) * (cardW + gap), y: 68, width: cardW, height: 150))
            card.newer = isSource ? clash.sourceIsNewer == true : clash.sourceIsNewer == false
            card.autoresizingMask = i == 0 ? [.width, .maxXMargin] : [.width, .minXMargin]
            let key = isSource ? "source" : "target"
            let thumb = NSImageView(frame: NSRect(x: pad, y: pad, width: 64, height: 64))
            thumb.imageScaling = .scaleProportionallyUpOrDown
            thumb.image = Icons.small(NSWorkspace.shared.icon(forFile: side.path))
            thumb.setAccessibilityLabel("Preview of the one \(isSource ? verb : "there")")
            thumbs.append(thumb)
            let badgeLabel = label(badge(source: isSource), size: .caption, weight: .semibold, color: card.newer ? Theme.accentText : Theme.muted)
            badgeLabel.frame = NSRect(x: beside, y: pad, width: cardW - beside - pad, height: 14)
            badgeLabel.autoresizingMask = [.width]
            let name = label(clash.name.singleLine, size: .control, weight: .semibold, color: Theme.fg)
            name.frame = NSRect(x: beside, y: 30, width: cardW - beside - pad, height: 18)
            name.autoresizingMask = [.width]
            let d = Self.details(side)
            let kind = label(d.kind, size: .body, color: Theme.fg2)
            kind.frame = NSRect(x: beside, y: 52, width: cardW - beside - pad, height: 16)
            kind.autoresizingMask = [.width]
            let date = label("Modified \(d.date)", size: .body, color: Theme.fg2)
            date.frame = NSRect(x: pad, y: 92, width: cardW - 2 * pad, height: 16)
            date.autoresizingMask = [.width]
            let size = label(d.size, size: .body, color: Theme.fg2)
            size.frame = NSRect(x: pad, y: 112, width: cardW - 2 * pad, height: 16)
            size.autoresizingMask = [.width]
            let path = label((side.path as NSString).abbreviatingWithTildeInPath.singleLine, size: .caption, color: Theme.muted)
            path.frame = NSRect(x: pad, y: 130, width: cardW - 2 * pad, height: 14)
            path.autoresizingMask = [.width]
            for s in [thumb, badgeLabel, name, kind, date, size, path] as [NSView] { card.addSubview(s) }
            labels["\(key)Badge"] = badgeLabel
            labels["\(key)Date"] = date
            labels["\(key)Size"] = size
            labels["\(key)Kind"] = kind
            card.setAccessibilityElement(true)
            card.setAccessibilityRole(.group)
            card.setAccessibilityLabel("\(isSource ? "Being \(mode == .copy ? "copied" : "moved")" : "Already there"): \(badgeLabel.stringValue), modified \(d.date), \(d.size)")
            v.addSubview(card)
        }

        applyBox.title = applyTitle
        applyBox.frame = NSRect(x: edge, y: 236, width: inner, height: 20)
        applyBox.autoresizingMask = [.width]
        // Only when there is something else it would answer.
        applyBox.isHidden = !Self.showsApplyBox(clash)
        v.addSubview(applyBox)
        if let text = clash.folderNote {
            let note = ClashNote(text, frame: NSRect(x: edge, y: applyBox.isHidden ? 230 : 264, width: inner, height: Self.noteHeight))
            note.autoresizingMask = [.width]
            labels["note"] = note.text
            v.addSubview(note)
        }
        // Every height leaves the same 52 pt from the buttons' top to the sheet's bottom edge.
        let buttonY = size.height - 52

        let stop = NSButton(title: "Stop", target: self, action: #selector(press(_:)))
        stop.keyEquivalent = "\u{1b}"
        stop.frame = NSRect(x: edge, y: buttonY, width: 84, height: 30)
        stop.toolTip = tooltip(.stop)
        stop.autoresizingMask = [.maxXMargin]
        buttons.append((.stop, stop))
        v.addSubview(stop)
        var x = w - edge
        for (c, t) in choices.reversed() {
            let b = NSButton(title: t, target: self, action: #selector(press(_:)))
            b.bezelStyle = .rounded
            b.sizeToFit()
            let bw = max(84, b.frame.width + 8)
            x -= bw
            b.frame = NSRect(x: x, y: buttonY, width: bw, height: 30)
            x -= Theme.Space.s
            b.toolTip = tooltip(c)
            b.autoresizingMask = [.minXMargin]
            // ↩ is Keep Both: nothing is lost whatever was chosen without reading.
            if c == .keepBoth {
                b.keyEquivalent = "\r"
                defaultButton = b
            }
            if c == .replace { b.hasDestructiveAction = true }
            buttons.insert((c, b), at: 0)
            v.addSubview(b)
        }
        v.frame.size.height = size.height
        if let b = defaultButton?.cell as? NSButtonCell { panel.defaultButtonCell = b }
    }

    /// Previews: Quick Look thumbnails in the background, the icon until then (and for folders, and on network drives: item 21).
    private func loadThumbnails() {
        for (i, side) in [clash.source, clash.target].enumerated() where !side.isFolder && !NetworkFolders.previewsOff(in: (side.path as NSString).deletingLastPathComponent) {
            let req = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: side.path), size: CGSize(width: 64, height: 64),
                                                   scale: panel.backingScaleFactor > 0 ? panel.backingScaleFactor : 2,
                                                   representationTypes: .thumbnail)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self] rep, _ in
                guard let cg = rep?.cgImage else { return }
                DispatchQueue.main.async {
                    guard let self, i < self.thumbs.count else { return }
                    self.thumbs[i].image = NSImage(cgImage: cg, size: NSSize(width: 64, height: 64))
                }
            }
        }
    }

    // MARK: Answers

    @objc private func press(_ sender: NSButton) {
        guard let c = buttons.first(where: { $0.1 === sender })?.0 else { return }
        finish(c)
    }

    /// Ends the sheet with `choice`. `all` defaults to the tick (never for Stop).
    func finish(_ choice: ConflictChoice, all: Bool? = nil) {
        guard let done = answer else { return }
        answer = nil
        let tick = !applyBox.isHidden && (all ?? (applyBox.state == .on))
        AppDelegate.shared.rememberPanelSize(sizeKey, panel.contentRect(forFrameRect: panel.frame).size)
        if let parent = panel.sheetParent { parent.endSheet(panel) } else { panel.orderOut(nil) }
        Self.open.removeAll { $0 === self }
        done(choice, choice == .stop ? false : tick)
    }

    // MARK: QA

    /// What QA reads: the words, the buttons (title, enabled, default), the tick.
    var qaState: [String: Any] {
        var out: [String: Any] = [:]
        for (k, l) in labels { out[k] = l.stringValue }
        out["buttons"] = buttons.map { $0.1.title }
        // The button ↩ presses: the window's default button cell.
        out["defaultButton"] = panel.defaultButtonCell?.title ?? ""
        out["apply"] = applyBox.isHidden ? "" : applyBox.title
        out["applyOn"] = applyBox.state == .on
        out["bothFolders"] = clash.bothFolders
        // Without the box, the sheet is the short height: no empty strip above or below the buttons.
        out["compact"] = applyBox.isHidden && abs(panel.contentRect(forFrameRect: panel.frame).height - size.height) < 1
        // The note's words all fit in its box at this width.
        if let note = labels["note"], let cell = note.cell {
            let need = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: note.bounds.width, height: 1000)).height
            out["noteFits"] = need <= note.bounds.height + 0.5
        }
        out["attached"] = panel.sheetParent != nil
        out["tooltips"] = Dictionary(buttons.map { ($0.1.title, $0.1.toolTip ?? "") }, uniquingKeysWith: { a, _ in a })
        return out
    }

    /// QA: presses the button titled `title`, with the tick set to `all`.
    func qaPress(_ title: String, all: Bool) -> Bool {
        guard let c = buttons.first(where: { $0.1.title == title })?.0 else { return false }
        applyBox.state = all ? .on : .off
        finish(c)
        return true
    }
}

/// What happens to folders: an icon and up to 2 lines on a light tint.
private final class ClashNote: FlippedView {
    let text: NSTextField

    init(_ words: String, frame: NSRect) {
        text = NSTextField(wrappingLabelWithString: words)
        super.init(frame: frame)
        wantsLayer = true
        text.isSelectable = false
        text.font = Theme.ui(.caption)
        text.textColor = Theme.fg
        text.maximumNumberOfLines = 0
        text.frame = NSRect(x: Theme.Space.m + 15 + Theme.Space.xs, y: 6, width: frame.width - 2 * Theme.Space.m - 15 - Theme.Space.xs, height: frame.height - 10)
        text.autoresizingMask = [.width]
        let icon = NSImageView(frame: NSRect(x: Theme.Space.m, y: 7, width: 15, height: 15))
        icon.image = Icons.symbol("exclamationmark.triangle", size: 15)
        icon.contentTintColor = Theme.warning
        icon.skippedByVoiceOver()
        addSubview(icon)
        addSubview(text)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Theme.warning.withAlphaComponent(0.12).cgColor
        }
        layer?.cornerRadius = Theme.radius(.medium)
    }
}

/// 1 side of the clash: a rounded card, outlined in the accent when it is the newer one.
private final class ClashCard: FlippedView {
    var newer = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    // Layer colours are fixed CGColors: resolved here, in the view's own appearance, and again on every change.
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Theme.surface.cgColor
            layer?.borderColor = (newer ? Theme.accent : Theme.line).cgColor
        }
        layer?.borderWidth = newer ? 1.5 : 1
        layer?.cornerRadius = Theme.radius(.medium)
    }
}
