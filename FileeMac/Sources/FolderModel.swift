import AppKit
import FileeCore

/// 1 folder's listing: loads off the main thread, sorts, hides, filters, follows changes on disk.
final class FolderModel {
    private(set) var path: String
    private(set) var items: [FileItem] = []
    /// Sorted, hidden files removed (unless shown), filter applied. What the views draw.
    private(set) var visible: [FileItem] = []
    private(set) var error: String?
    /// Why the folder couldn't be listed (nil when it was): `.privacy` shows Grant Access… (SPEC 3.6).
    private(set) var refusal: FolderAccess.Refusal?
    /// QA: folders listed as macOS privacy refuses them (EPERM), since QA can't answer a real prompt.
    static var qaDenied = Set<String>()
    private(set) var loaded = false
    private(set) var loadMilliseconds = 0
    /// Index in `visible` of the best filter match.
    private(set) var bestMatch: Int?

    var sortKey: SortKey = .name
    var ascending = true
    var showHidden = false
    /// The tab's file-type filter. Folders always pass.
    var types: FileTypeFilter = .all {
        didSet {
            guard types != oldValue else { return }
            resort(notify: false)
            onChange?(true)
        }
    }
    var query = "" { didSet { if query != oldValue { refilter() } } }
    /// The folder can't be shown (gone, refused, unreadable): it has no item count, not 0. A search has its own words.
    var unavailable: Bool { !isSearch && error != nil }
    /// Compare Panes' Differences Only (SPEC 3.8): the names with no difference in the other pane, hidden.
    var compareHide: Set<String> = [] {
        didSet {
            guard compareHide != oldValue else { return }
            resort(notify: false)
            onChange?(false)
        }
    }
    /// The list view's groups (roadmap item 15). Only the list draws them; the other views ignore it.
    var groupBy: GroupBy = .none {
        didSet { if groupBy != oldValue { onChange?(false) } }
    }
    /// Group by Tags: each item's first Finder tag, read once per listing (1 getxattr a file).
    private var tagCache: [String: String?] = [:]
    func firstTag(_ item: FileItem) -> String? {
        if let t = tagCache[item.path] { return t }
        let t = FileTags.names(item.path).first
        tagCache[item.path] = t
        return t
    }
    /// Folder sizes calculated on request (⌃⌘S), by path.
    var folderSizes: [String: Int64] = [:]

    /// Called on main after every change of `visible`. `reloaded` is true when the content came from disk.
    var onChange: ((_ reloaded: Bool) -> Void)?

    private var watchID: UUID?
    private var generation = 0
    private var reloadWork: DispatchWorkItem?
    static let queue = DispatchQueue(label: "filee.list", qos: .userInitiated, attributes: .concurrent)

    /// A disk search's results instead of a folder (SPEC 7.3). `path` is then the folder the search started from.
    let search: SearchSpec?
    private(set) var diskSearch: DiskSearch?

    init(path: String, search: SearchSpec? = nil) {
        self.path = path
        self.search = search
    }

    deinit {
        FolderWatch.shared.unsubscribe(watchID)
        diskSearch?.stop()
    }

    var isSearch: Bool { search != nil }
    /// What Back and Forward keep: the folder, or the search.
    var historyKey: String { search?.historyKey ?? path }
    var displayPath: String { path.abbreviatingHome }
    var name: String {
        if let s = search { return "Search: " + s.text }
        return path == "/" ? "Macintosh HD" : (path as NSString).lastPathComponent
    }

    func startWatching() {
        // Spotlight's query is live: no FSEvents stream for a search.
        guard watchID == nil, search == nil else { return }
        watchID = FolderWatch.shared.subscribe(path) { [weak self] in self?.scheduleReload() }
    }

    func stopWatching() {
        FolderWatch.shared.unsubscribe(watchID)
        watchID = nil
    }

    /// Bursts of disk events (a copy of 1,000 files) reload once.
    func scheduleReload() {
        reloadWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.load() }
        reloadWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// Lists the folder in the background. `sync` lists on the calling thread (first paint, QA).
    /// A search starts once; `refresh()` runs it again.
    func load(sync: Bool = false) {
        if search != nil {
            // Back on the tab: the finished results are shown again (a walk delivers only once).
            if diskSearch == nil { runSearch() } else { onChange?(true) }
            return
        }
        generation += 1
        let gen = generation
        let p = path
        let denied = !Self.qaDenied.isEmpty && Self.qaDenied.contains(canonicalFolder(p))
        let work = { [weak self] in
            let start = ProcessInfo.processInfo.systemUptime
            var result: [FileItem] = []
            var err: String?
            var refusal: FolderAccess.Refusal?
            do {
                if denied { throw POSIXError(.EPERM) }
                result = try DirectoryLister.list(p)
            } catch let e as POSIXError {
                // EPERM: macOS privacy (TCC) blocks Filee: the pane offers Grant Access…, never Full Disk Access.
                // EACCES: the folder's own permissions block this user.
                refusal = FolderAccess.refusal(errno: e.code.rawValue)
                switch refusal ?? .other {
                case .privacy: err = "Filee can't see this folder yet"
                case .permissions: err = "You don't have permission to open this folder. Its permissions block your user: Get Info (⌘I) shows them."
                case .missing: err = "This folder no longer exists."
                default: err = e.localizedDescription
                }
            } catch {
                refusal = .other
                err = error.localizedDescription
            }
            let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            let apply = {
                guard let self, gen == self.generation else { return }
                self.items = result
                self.tagCache = [:]
                self.error = err
                self.refusal = refusal
                self.loaded = true
                self.loadMilliseconds = ms
                self.folderSizes = self.folderSizes.filter { k, _ in result.contains { $0.path == k } }
                self.resort(notify: false)
                self.onChange?(true)
            }
            if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
        }
        if sync { work() } else { Self.queue.async(execute: work) }
    }

    /// ⇧⌘R and the midnight reload: the folder listed again, or the search run again.
    /// Leaving the tab's results: Spotlight stops (a search left in history runs again on return).
    func diskSearchStop() {
        diskSearch?.stop()
        diskSearch = nil
    }

    func refresh() {
        if search != nil { runSearch() } else { load() }
    }

    /// After a rename, move, copy or trash in `folders`: a folder walk runs again when it covers them
    /// (Spotlight's live query updates on its own).
    func searchTouched(_ folders: Set<String>) {
        guard let s = diskSearch, s.engine == .walk else { return }
        let hit = items.contains { folders.contains(($0.path as NSString).deletingLastPathComponent) }
            || folders.contains { f in s.scopes.contains { f == $0 || f.hasPrefix($0 == "/" ? "/" : $0 + "/") } }
        if hit { runSearch() }
    }

    private func runSearch() {
        guard let spec = search else { return }
        diskSearch?.stop()
        let s = DiskSearch(spec: spec, showHidden: showHidden)
        diskSearch = s
        s.onResults = { [weak self, weak s] in
            guard let self, let s, s === self.diskSearch else { return }
            self.items = s.items
            self.tagCache = [:]
            self.error = s.query.isEmpty ? "Type a name or a filter to search." : nil
            self.loaded = s.finished || !s.items.isEmpty
            self.loadMilliseconds = s.milliseconds
            self.resort(notify: false)
            self.onChange?(true)
        }
        s.start()
    }

    func resort(notify: Bool = true) {
        let t = Profile.now
        let hide = compareHide
        let shown = showHidden && types == .all && hide.isEmpty ? items
            : items.filter { (showHidden || !$0.isHidden) && types.matches($0) && (hide.isEmpty || !hide.contains($0.name)) }
        let r = Self.sortItemsWithKeys(shown, key: sortKey, ascending: ascending, sizes: folderSizes)
        let list = r.items
        sorted = list
        sortedKeys = r.keys
        sortedNames = list.map(\.name)
        Profile.mark("sort \(list.count)", t)
        refilter(notify: notify)
    }

    private var sorted: [FileItem] = []
    private var sortedKeys: [[UInt8]] = []
    private var sortedNames: [String] = []

    private func refilter(notify: Bool = true) {
        let t = Profile.now
        let m = Fuzzy.matches(keys: sortedKeys, names: sortedNames, query: query)
        Profile.mark("fuzzy \(sortedKeys.count)", t)
        visible = m.indices.count == sorted.count ? sorted : m.indices.map { sorted[$0] }
        if let b = m.best, let i = m.indices.firstIndex(of: b) { bestMatch = i } else { bestMatch = nil }
        if notify { onChange?(false) }
    }

    /// Total count before the filter.
    var unfilteredCount: Int { sorted.count }

    func size(of item: FileItem) -> Int64 {
        item.isFolder || item.kind == .directory ? (folderSizes[item.path] ?? -1) : item.size
    }

    /// Sorts with folders first. Name keys are built once (NaturalOrder), never per comparison.
    static func sortItems(_ items: [FileItem], key: SortKey, ascending: Bool, sizes: [String: Int64]) -> [FileItem] {
        sortItemsWithKeys(items, key: key, ascending: ascending, sizes: sizes).items
    }

    /// The sorted items and their name keys (reused by the filter).
    static func sortItemsWithKeys(_ items: [FileItem], key: SortKey, ascending: Bool, sizes: [String: Int64]) -> (items: [FileItem], keys: [[UInt8]]) {
        let keys = items.map { NaturalOrder.key($0.name) }
        // By the words the Kind column shows, so equal ones stay together.
        let kinds: [String] = key == .kind ? items.map { Format.shortKind($0) } : []
        var idx = Array(items.indices)
        idx.sort { x, y in
            let a = items[x], b = items[y]
            if a.isFolder != b.isFolder { return a.isFolder }
            var r = 0
            switch key {
            case .name: r = NaturalOrder.compare(keys[x], keys[y])
            case .size:
                let sa = a.isFolder ? (sizes[a.path] ?? -1) : a.size, sb = b.isFolder ? (sizes[b.path] ?? -1) : b.size
                r = sa == sb ? 0 : (sa < sb ? -1 : 1)
            case .modified: r = a.modified == b.modified ? 0 : (a.modified < b.modified ? -1 : 1)
            case .created: r = a.created == b.created ? 0 : (a.created < b.created ? -1 : 1)
            case .added: r = a.addedOrCreated == b.addedOrCreated ? 0 : (a.addedOrCreated < b.addedOrCreated ? -1 : 1)
            case .kind: r = kinds[x] == kinds[y] ? 0 : (kinds[x] < kinds[y] ? -1 : 1)
            case .ext: r = a.ext == b.ext ? 0 : (a.ext < b.ext ? -1 : 1)
            case .items: r = a.entryCount == b.entryCount ? 0 : (a.entryCount < b.entryCount ? -1 : 1)
            }
            if r == 0 { return NaturalOrder.compare(keys[x], keys[y]) < 0 }
            return ascending ? r < 0 : r > 0
        }
        return (idx.map { items[$0] }, idx.map { keys[$0] })
    }
}

/// 1 tab: a folder, its history and its view.
final class TabModel {
    private(set) var folder: FolderModel
    var back: [String] = []
    var forward: [String] = []
    var view: ViewMode
    /// The file-type filter: it stays with the tab from folder to folder.
    var types: FileTypeFilter = .all
    /// Paths selected when the tab was left, restored on return.
    var savedSelection: [String] = []
    /// What was selected in each folder of the history, so Back and Forward return to the same place.
    var placeSelection: [String: [String]] = [:]
    /// A workspace's saved sort for its folder (SPEC 3.7): wins over the folder's memory until the tab sorts or moves on.
    var sortOverride: (path: String, key: SortKey, ascending: Bool)?
    /// The folder whose view a workspace set: the automatic thumbnails view leaves it alone.
    var viewPinnedPath: String?

    init(path: String, view: ViewMode) {
        folder = FolderModel(path: path)
        self.view = view
    }

    var path: String { folder.path }

    /// Replaces the folder. `record` pushes the old one on the back stack.
    func go(to path: String, record: Bool = true) -> FolderModel {
        replace(with: FolderModel(path: path), record: record)
    }

    /// Search results in this tab (SPEC 7.3): Back returns to the folder or search before.
    func go(toSearch spec: SearchSpec, record: Bool = true) -> FolderModel {
        replace(with: FolderModel(path: spec.base, search: spec), record: record)
    }

    private func replace(with model: FolderModel, record: Bool) -> FolderModel {
        if record, model.historyKey != folder.historyKey {
            back.append(folder.historyKey)
            if back.count > 100 { back.removeFirst() }
            forward.removeAll()
        }
        folder.stopWatching()
        folder.diskSearchStop()
        folder = model
        return folder
    }
}
