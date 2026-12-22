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
    private let details = NSTextField(wrappingLabelWithString: "")
    private let line = ColorView(Theme.line)
    private var shownPath: String?
    private var ask = 0
    private var debounce: DispatchWorkItem?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        paint()
        placeholder.alignment = .center
        details.font = Theme.ui(.body)
        details.textColor = Theme.fg2
        details.isSelectable = true
        for v in [placeholder, details, line] as [NSView] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// QA: the metadata under the preview, and whether a file preview shows.
    var qaText: String { details.isHidden ? "" : details.stringValue }
    /// QA: the file the Quick Look view is showing, nil when none.
    var qaPreviewPath: String? { preview?.isHidden == false ? (preview?.previewItem as? NSURL)?.path : nil }

    /// QA: the contrast ratio between the details' text and the pane, as shown.
    var qaContrast: Double {
        var ratio = 0.0
        effectiveAppearance.performAsCurrentDrawingAppearance {
            ratio = NSColor.contrast(details.textColor, layer?.backgroundColor.flatMap { NSColor(cgColor: $0) })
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
        isHidden = !shown
        if !shown {
            debounce?.cancel()
            debounce = nil
            preview?.close()
            preview?.removeFromSuperview()
            preview = nil
            shownPath = nil
        }
    }

    /// The selection changed: the first selected item, after a short pause (arrow keys held down don't render every file).
    func show(_ items: [FileItem]) {
        guard !isHidden else { return }
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.render(items) }
        debounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func render(_ items: [FileItem]) {
        guard !isHidden else { return }
        guard let item = items.first else {
            shownPath = nil
            preview?.previewItem = nil
            preview?.isHidden = true
            placeholder.isHidden = false
            details.stringValue = ""
            return
        }
        placeholder.isHidden = true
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
        details.stringValue = items.count > 1 ? "\(items.count.formatted()) selected" : item.name.singleLine
        ask += 1
        let n = ask, count = items.count, base1000 = Theme.settings.sizeUnitBase1000
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let text = Self.describe(item, base1000: base1000)
            DispatchQueue.main.async {
                guard let self, n == self.ask else { return }
                self.details.stringValue = (count > 1 ? "\(count.formatted()) selected · first:\n" : "") + text
                self.needsLayout = true
            }
        }
    }

    /// Name, kind, size, dates, dimensions (images), type identifier, permissions. No content is read but an image's header.
    static func describe(_ item: FileItem, base1000: Bool) -> String {
        let url = item.url
        var rows: [String] = [item.name.singleLine]
        let keys: Set<URLResourceKey> = [.contentTypeKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey, .localizedTypeDescriptionKey]
        let v = try? url.resourceValues(forKeys: keys)
        if let kind = v?.localizedTypeDescription { rows.append("Kind: \(kind)") }
        if !item.isFolder, let size = v?.fileSize { rows.append("Size: \(Format.size(Int64(size), base1000: base1000))") }
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        if let d = v?.creationDate { rows.append("Created: \(df.string(from: d))") }
        if let d = v?.contentModificationDate { rows.append("Modified: \(df.string(from: d))") }
        if let type = v?.contentType {
            if type.conforms(to: .image), let src = CGImageSourceCreateWithURL(url as CFURL, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
               let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
                rows.append("Dimensions: \(w) × \(h)")
            }
            rows.append("Type: \(type.identifier)")
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: item.path), let perms = attrs[.posixPermissions] as? Int {
            rows.append("Permissions: \(Self.permissions(perms, folder: item.isFolder))  (\(String(perms, radix: 8)))")
        }
        rows.append("Where: \(item.parent.abbreviatingHome)")
        return rows.joined(separator: "\n")
    }

    static func permissions(_ p: Int, folder: Bool) -> String {
        let chars = Array("rwxrwxrwx")
        return (folder ? "d" : "-") + (0..<9).map { p & (1 << (8 - $0)) != 0 ? String(chars[$0]) : "-" }.joined()
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height, edge = Theme.Space.m, gap = Theme.Space.s
        let textW = w - 2 * edge
        line.frame = NSRect(x: 0, y: 0, width: 1, height: h)
        let detailH = min(h * 0.45, max(120, details.sizeThatFits(NSSize(width: textW, height: 1000)).height + gap))
        preview?.frame = NSRect(x: 1, y: 0, width: w - 1, height: max(0, h - detailH - gap))
        placeholder.frame = NSRect(x: edge, y: max(0, (h - detailH) / 2 - 10), width: textW, height: 20)
        details.frame = NSRect(x: edge, y: h - detailH, width: textW, height: detailH - Theme.Space.xs)
    }
}
