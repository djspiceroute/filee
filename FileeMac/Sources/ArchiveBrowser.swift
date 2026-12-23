import AppKit
import FileeCore

/// Cache paths belong to listings; people use paths through the zip.
enum ArchiveUI {
    private static var previewCopies: [String: URL] = [:]

    /// The Quick Look panel has an Open button: a file gets the locked copy an editor would, a folder isn't shown (Finder
    /// would open the temporary one, and changes there go at quit).
    static func panelURL(_ item: FileItem) -> URL? {
        guard ArchiveCache.shared.isInside(item.path) else { return item.url }
        guard !ArchiveCache.shared.leavesArchive(item.path) else { return nil }
        if let cached = previewCopies[item.path] { return cached }
        guard !item.isFolder, !item.isPackage, let copy = try? ArchiveCache.shared.copyForOpening(item.path) else { return nil }
        let url = URL(fileURLWithPath: copy)
        previewCopies[item.path] = url
        return url
    }

    /// The file in the list that a panel's copy stands for.
    static func browsedPath(_ copy: String) -> String { previewCopies.first { $0.value.path == copy }?.key ?? copy }

    static func savedFolder(_ path: String) -> String {
        guard let zip = ArchiveCache.shared.sourceZip(path) else { return path }
        return (zip as NSString).deletingLastPathComponent
    }

    /// The folder on disk for a typed path. None when it's a link out of its zip: nothing beyond it is suggested.
    static func typedFolder(_ shown: String) -> String? {
        let path = ArchiveCache.shared.realPath(forDisplay: shown)
        return ArchiveCache.shared.leavesArchive(path) ? nil : path
    }

    static func linkMessage(_ path: String) -> String? {
        let cache = ArchiveCache.shared
        guard cache.leavesArchive(path), let mount = cache.mount(for: path) else { return nil }
        return "“\((path as NSString).lastPathComponent)” is a link to somewhere outside \((mount.zip as NSString).lastPathComponent)"
    }

    /// Apps get a locked copy: saving into the browsing cache would lose work at quit.
    static func externalURLs(_ paths: [String], window: BrowserWindowController) -> [URL]? {
        do {
            return try paths.map { path in
                if let message = linkMessage(path) { throw OperationError.failed("open", message) }
                guard ArchiveCache.shared.isInside(path) else { return URL(fileURLWithPath: path) }
                let values = try URL(fileURLWithPath: path).resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                if values.isPackage == true || values.isDirectory == true {
                    throw OperationError.failed("open", "Extract it first to open it")
                }
                return URL(fileURLWithPath: try ArchiveCache.shared.copyForOpening(path))
            }
        } catch {
            window.showMessage(error.localizedDescription, error: true)
            return nil
        }
    }
}

/// Shares the space above the files with Compare Panes.
final class ArchiveBar: NSView {
    let background = ColorView(Theme.accentSoft)
    let text = label("", size: .body, color: Theme.fg)
    /// Made when the bar first shows, like the Compare bar's buttons.
    lazy var extractButton = NSButton(title: "Extract All", target: nil, action: nil)
    var onExtract: (() -> Void)?
    var height: CGFloat { Theme.ui(.body).pointSize + Theme.Space.l + Theme.Space.s }

    init() {
        super.init(frame: .zero)
        text.lineBreakMode = .byTruncatingMiddle
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Read-only archive")
    }

    required init?(coder: NSCoder) { fatalError() }

    private var built = false

    override var isHidden: Bool {
        didSet { if !isHidden { build() } }
    }

    private func build() {
        guard !built else { return }
        built = true
        extractButton.bezelStyle = .rounded
        extractButton.font = Theme.ui(.body)
        extractButton.target = self
        extractButton.action = #selector(extract)
        extractButton.setAccessibilityLabel("Extract All")
        for view in [background, text, extractButton] as [NSView] { addSubview(view) }
        needsLayout = true
    }

    func show(_ path: String) {
        let mount = ArchiveCache.shared.mount(for: path)
        isHidden = mount == nil
        text.stringValue = mount.map { ($0.zip as NSString).lastPathComponent + " · Read-only" } ?? ""
        text.toolTip = text.stringValue
        setAccessibilityLabel(text.stringValue)
        needsLayout = true
    }

    @objc private func extract() { onExtract?() }

    override func layout() {
        super.layout()
        guard built else { return }
        background.frame = bounds
        extractButton.sizeToFit()
        let gap = Theme.Space.s
        let buttonWidth = extractButton.frame.width + Theme.Space.m
        let buttonHeight = min(bounds.height - gap, extractButton.frame.height)
        extractButton.frame = NSRect(x: bounds.width - gap - buttonWidth, y: (bounds.height - buttonHeight) / 2,
                                     width: buttonWidth, height: buttonHeight)
        // A label draws from the top of its frame: its own height, centred, lines it up with the button.
        let textHeight = min(bounds.height, text.intrinsicContentSize.height)
        text.frame = NSRect(x: Theme.Space.m, y: ((bounds.height - textHeight) / 2).rounded(),
                            width: max(0, extractButton.frame.minX - Theme.Space.m - gap), height: textHeight)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        text.textColor = Theme.fg
        background.layer?.backgroundColor = Theme.accentSoft.cgColor
    }
}
