import AppKit
import FileeCore

/// Git for the folders the panes show (SPEC 3.9, settings.json `gitStatus`): the branch in the path row and a small tag
/// on changed files. Read only: FileeCore's GitRunner runs `git status` and nothing else, in the background. The branch
/// comes from a file, so it shows first. On a network share or in a cloud folder it's the branch alone: a status there
/// is slow, and could download files. The status runs again after a change in the repository, never more often than
/// 5 times its own length apart.
final class GitCenter {
    static let shared = GitCenter()
    /// A branch or some tags changed: the panes and their rows ask again.
    static let changed = Notification.Name("FileeGitChanged")

    final class Entry {
        let repo: GitRepository
        fileprivate(set) var head: GitHead?
        /// Nil until the first status is in, and where only the branch is read.
        fileprivate(set) var status: GitStatus?
        /// Git runs here: a local disk, not in the cloud.
        fileprivate let local: Bool
        fileprivate let canonicalGit: String
        /// Where its branches live, elsewhere for a linked worktree.
        fileprivate let canonicalCommon: String
        fileprivate var watches: [UUID] = []
        fileprivate var running = false
        fileprivate var again = false
        fileprivate var earliest: TimeInterval = 0

        fileprivate init(repo: GitRepository, head: GitHead?, local: Bool, canonicalGit: String, canonicalCommon: String) {
            self.repo = repo
            self.head = head
            self.local = local
            self.canonicalGit = canonicalGit
            self.canonicalCommon = canonicalCommon
        }
    }

    private var entries: [String: Entry] = [:]
    /// Each pane's folder, and the repository it's in.
    private var panes: [ObjectIdentifier: (folder: String, root: String?)] = [:]
    private let queue = DispatchQueue(label: "filee.git", qos: .utility)
    private lazy var cloudRoots = CloudFolders.roots()
    /// Status runs finished since launch, and lookups under way (QA).
    private(set) var runs = 0
    private var lookups = 0

    /// The pane shows `folder` (nil: a search, or the setting is off). Does nothing for the same folder, unless `again`
    /// (the folder was read again: a repository may have come or gone).
    func show(_ folder: String?, for pane: AnyObject, again: Bool = false) {
        let id = ObjectIdentifier(pane)
        guard let folder else { return forget(id) }
        let old = panes[id]
        guard old?.folder != folder || again else { return }
        // Still inside the repository: its branch stays while the lookup runs, so it doesn't blink.
        let kept = old?.root.flatMap { folder == $0 || folder.hasPrefix($0 + "/") ? $0 : nil }
        panes[id] = (folder, kept)
        if kept != old?.root { settle() }
        let roots = cloudRoots
        lookups += 1
        // Not on the status queue: a long status elsewhere would hold back this folder's branch.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let repo = GitRepository.find(from: folder)
            let head = repo?.readHead()
            let local = repo.map { r in
                (try? URL(fileURLWithPath: r.root).resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal != false
                    && !CloudFolders.contains(canonicalPath(r.root), roots: roots)
            } ?? false
            let git = repo.map { canonicalPath($0.gitDirectory) } ?? ""
            let common = repo.map { canonicalPath($0.commonDirectory) } ?? ""
            DispatchQueue.main.async {
                guard let self else { return }
                self.lookups -= 1
                guard self.panes[id]?.folder == folder else { return }
                guard let repo else {
                    if self.panes[id]?.root != nil {
                        self.panes[id]?.root = nil
                        self.settle()
                    }
                    return
                }
                let known = self.entries[repo.root] != nil
                if known, self.panes[id]?.root == repo.root { return }
                self.panes[id]?.root = repo.root
                if !known { self.start(Entry(repo: repo, head: head, local: local, canonicalGit: git, canonicalCommon: common)) }
                self.settle()
            }
        }
    }

    private func forget(_ id: ObjectIdentifier) {
        guard panes.removeValue(forKey: id)?.root != nil else { return }
        settle()
    }

    /// The pane is gone.
    func forget(_ pane: AnyObject) { forget(ObjectIdentifier(pane)) }

    /// Lets go of repositories no pane shows, then tells the panes.
    private func settle() {
        let used = Set(panes.values.compactMap(\.root))
        for (root, e) in entries where !used.contains(root) {
            e.watches.forEach { FolderWatch.shared.unsubscribe($0) }
            entries[root] = nil
        }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    private func start(_ e: Entry) {
        entries[e.repo.root] = e
        if e.local {
            e.watches.append(FolderWatch.shared.subscribeTree(e.repo.root) { [weak self, weak e] folders, all in
                guard let self, let e else { return }
                if all || folders.contains(where: { GitRepository.concernsStatus($0, git: e.canonicalGit) }) { self.refresh(e) }
            })
            // A Git folder kept elsewhere (a linked worktree, a submodule): its branches change there.
            if !e.canonicalCommon.hasPrefix(canonicalPath(e.repo.root) + "/") {
                e.watches.append(FolderWatch.shared.subscribeTree(e.canonicalCommon) { [weak self, weak e] folders, all in
                    guard let self, let e else { return }
                    if all || folders.contains(where: { GitRepository.concernsStatus($0, git: e.canonicalCommon) }) { self.refresh(e) }
                })
            }
        }
        // The network, a cloud folder, or a .git kept elsewhere (a linked worktree): HEAD's own folder.
        if !e.local || e.repo.gitDirectory != DirectoryLister.join(e.repo.root, ".git") {
            e.watches.append(FolderWatch.shared.subscribe(e.repo.gitDirectory) { [weak self, weak e] in
                if let self, let e { self.refresh(e) }
            })
        }
        refresh(e)
    }

    private func refresh(_ e: Entry) {
        guard entries[e.repo.root] === e else { return }
        guard !e.running else {
            e.again = true
            return
        }
        e.running = true
        let wait = max(0, e.earliest - ProcessInfo.processInfo.systemUptime)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.entries[e.repo.root] === e else { return }
            e.again = false
            self.queue.async {
                let head = e.repo.readHead()
                let t = ProcessInfo.processInfo.systemUptime
                let status = e.local ? GitRunner.status(of: e.repo) : nil
                let took = ProcessInfo.processInfo.systemUptime - t
                DispatchQueue.main.async {
                    e.running = false
                    e.earliest = ProcessInfo.processInfo.systemUptime + max(0.5, 5 * took)
                    self.runs += 1
                    guard self.entries[e.repo.root] === e else { return }
                    if head != e.head || status != e.status {
                        e.head = head
                        e.status = status
                        NotificationCenter.default.post(name: Self.changed, object: nil)
                    }
                    if e.again { self.refresh(e) }
                }
            }
        }
    }

    /// The repository the pane's folder is in.
    func entry(for pane: AnyObject) -> Entry? {
        panes[ObjectIdentifier(pane)]?.root.flatMap { entries[$0] }
    }

    /// The tag of a row, nil for none. The innermost repository a pane shows answers.
    func mark(for item: FileItem) -> GitMark? {
        guard !entries.isEmpty else { return nil }
        let path = item.path
        var best: Entry?
        for (root, e) in entries where path.hasPrefix(root + "/") {
            if root.count > best?.repo.root.count ?? 0 { best = e }
        }
        guard let best, let status = best.status else { return nil }
        return status.mark(String(path.dropFirst(best.repo.root.count + 1)), isFolder: item.isFolder || item.isPackage)
    }

    /// QA: nothing is running or about to.
    var qaIdle: Bool { lookups == 0 && entries.values.allSatisfy { !$0.running } }
}

extension GitChange {
    /// System colours: they follow Light and Dark by themselves. The letter says the same without colour.
    var tint: NSColor {
        switch self {
        case .untracked, .added: return .systemGreen
        case .renamed: return .systemBlue
        case .modified: return .systemOrange
        case .deleted, .conflict: return .systemRed
        }
    }
}

/// The tag after a changed file's name: its letter on a tint; a dot for a folder that holds changes.
final class GitTagView: NSView {
    private(set) var mark: GitMark?
    private var selected = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ m: GitMark?, selected: Bool) {
        mark = m
        self.selected = selected
        isHidden = m == nil
        toolTip = m?.title
        setAccessibilityLabel(m?.title)
        needsDisplay = true
    }

    func setSelected(_ s: Bool) {
        guard s != selected else { return }
        selected = s
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let mark else { return }
        let tint = selected ? Theme.accentFillText : mark.change.tint
        if mark.inside {
            let d = (bounds.width * 0.45).rounded()
            tint.setFill()
            NSBezierPath(ovalIn: NSRect(x: bounds.midX - d / 2, y: bounds.midY - d / 2, width: d, height: d)).fill()
            return
        }
        // On its own ground first: a thumbnail can be white in Dark, and white under a selected tile's white letter.
        let box = NSBezierPath(roundedRect: bounds, xRadius: Theme.radius(.small) * 0.75, yRadius: Theme.radius(.small) * 0.75)
        (selected ? Theme.accentFill : Theme.bg).setFill()
        box.fill()
        tint.withAlphaComponent(selected ? 0.3 : 0.28).setFill()
        box.fill()
        let text = NSAttributedString(string: mark.letter, attributes: [
            .font: NSFont.systemFont(ofSize: (bounds.height * 0.75).rounded(), weight: .bold),
            .foregroundColor: selected ? Theme.accentFillText : Theme.fg,
        ])
        let s = text.size()
        text.draw(at: NSPoint(x: bounds.midX - s.width / 2, y: bounds.midY - s.height / 2))
    }
}

/// The branch in the path row, before the item count: an icon and the name, in a thin outline. A click opens its menu:
/// what changed, Copy Branch Name, and the repository's top folder. The icon alone where the pane is narrow.
final class GitBranchView: NSView {
    /// Goes to the repository's top folder.
    var onTop: ((String) -> Void)?

    private(set) var title = ""
    private var detached = false
    private var root = ""
    private var status: GitStatus?
    private var pointed = false
    /// The icon alone: the pane is narrow.
    var compact = false { didSet { if compact != oldValue { needsDisplay = true } } }

    private var font: NSFont { Theme.listFont(size: max(9, Theme.listSize - 2)) }
    private var iconSide: CGFloat { (Theme.listSize * 0.95).rounded() }
    private var pad: CGFloat { Theme.Space.xs + 2 }

    init() {
        super.init(frame: .zero)
        clipsToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Nil hides it.
    func show(_ e: GitCenter.Entry?) {
        title = e?.head?.name.singleLine ?? ""
        detached = e?.head?.detached ?? false
        root = e?.repo.root ?? ""
        status = e?.status
        let what = title.isEmpty ? nil : (detached ? "Git commit \(title), no branch" : "Git branch \(title)")
        toolTip = what.map { w in ([w, status?.summary, status?.remoteSummary].compactMap { $0 }).joined(separator: "\n") }
        setAccessibilityLabel(what)
        setAccessibilityValue(status?.summary)
        needsDisplay = true
    }

    var hasBranch: Bool { !title.isEmpty }

    /// The widths the path row chooses from: with the name (a long one is cut), and the icon alone.
    var fullWidth: CGFloat { hasBranch ? min(ceil(textWidth(title, font: font)), (Theme.listSize * 12).rounded()) + compactWidth + Theme.Space.xs : 0 }
    var compactWidth: CGFloat { hasBranch ? iconSide + 2 * pad : 0 }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Theme.radius(.small), yRadius: Theme.radius(.small))
        if pointed {
            Theme.surface2.setFill()
            box.fill()
        }
        Theme.line2.setStroke()
        box.stroke()
        let ink = pointed ? Theme.fg : Theme.fg2
        if let img = Icons.symbol("arrow.triangle.branch", size: iconSide, style: .tinted(ink)) {
            img.draw(in: NSRect(x: pad, y: ((bounds.height - iconSide) / 2).rounded(), width: iconSide, height: iconSide))
        }
        guard !compact else { return }
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingMiddle
        let text = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: para])
        let h = ceil(font.ascender - font.descender), x = pad + iconSide + Theme.Space.xs
        text.draw(with: NSRect(x: x, y: ((bounds.height - h) / 2).rounded(), width: max(0, bounds.width - x - pad + 1), height: h),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    // MARK: Mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { point(true) }
    override func mouseExited(with event: NSEvent) { point(false) }

    private func point(_ on: Bool) {
        pointed = on
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) { openMenu() }
    override func menu(for event: NSEvent) -> NSMenu? { branchMenu() }

    override func accessibilityPerformPress() -> Bool {
        openMenu()
        return true
    }

    private func openMenu() {
        branchMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: -2), in: self)
    }

    func branchMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for line in [detached ? "Commit \(title), no branch" : title, status?.summary, status?.remoteSummary].compactMap({ $0 }) {
            let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let name = title, top = root
        let copy = ClosureMenuItem(title: detached ? "Copy Commit" : "Copy Branch Name") {
            Clipboard.board.clearContents()
            Clipboard.board.setString(name, forType: .string)
        }
        copy.image = Icons.symbol("doc.on.doc", size: MenuImages.iconSize)
        menu.addItem(copy)
        let go = ClosureMenuItem(title: "Go to “\((top as NSString).lastPathComponent.singleLine)”") { [weak self] in self?.onTop?(top) }
        go.image = Icons.symbol("folder", size: MenuImages.iconSize)
        menu.addItem(go)
        menu.addItem(.separator())
        let settings = ClosureMenuItem(title: "Git Settings…") { SettingsWindowController.shared.show(setting: "gitStatus") }
        settings.image = Icons.symbol("gearshape", size: MenuImages.iconSize)
        menu.addItem(settings)
        return menu
    }
}
