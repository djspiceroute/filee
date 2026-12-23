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
    private var lastLoadedAt: TimeInterval = 0
    /// The first listing while it isn't done (item 22): `.waiting` shows an empty view for a moment, `.slow` (after
    /// `SlowFolder.delay`) the items that have arrived and grey rows for the rest. A folder listed again keeps its rows.
    enum Loading { case no, waiting, slow }
    private(set) var loading: Loading = .no
    private var listing: Listing?
    /// Something changed in the folder during its first listing: it's listed again once that's done.
    private var loadAgain = false
    /// QA: folders that list slowly, `batch` items every `delay` seconds. Fixtures can't be on a slow drive.
    static var qaSlow: [String: (batch: Int, delay: TimeInterval)] = [:]
    private(set) var loadMilliseconds = 0
    /// Index in `visible` of the best filter match.
    private(set) var bestMatch: Int?

    var sort: FileSortOrder = .name
    var sortKey: SortKey { sort.key }
    var ascending: Bool { sort.ascending }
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
    /// Group by Tags: each item's first Finder tag, read once per listing (1 getxattr a file). After a listing the tags
    /// known so far stay in use until the new ones are read, so the groups never go away for a moment.
    private var tagCache: [String: String?] = [:]
    private var tagsStale = true
    private var tagReading: CancelToken?
    func firstTag(_ item: FileItem) -> String? { tagCache[item.path] ?? nil }

    /// Whether every shown item's tag is known, so the list can group by it. A few tags are read at once; a big folder's,
    /// or a network drive's, in the background: `onChange` follows when they are there. Until then the list has no groups.
    func tagsReady() -> Bool {
        guard loading == .no else { return false }
        let atOnce = !NetworkFolders.contains(path)
        if atOnce, tagsStale, items.count <= FileTags.fewItems {
            tagCache = [:]
            tagsStale = false
        }
        let missing = visible.filter { tagCache[$0.path] == nil }
        if atOnce, missing.count <= FileTags.fewItems {
            for it in missing { tagCache[it.path] = .some(FileTags.names(it.path).first) }
        }
        if tagsStale || (!missing.isEmpty && !(atOnce && missing.count <= FileTags.fewItems)), tagReading == nil { readTags() }
        // A few new files among known ones: the groups stay, with those under No Tags until their tags are read.
        return missing.count <= FileTags.fewItems && (atOnce || missing.isEmpty || !tagCache.isEmpty)
    }

    private func readTags() {
        let cancel = CancelToken()
        tagReading = cancel
        // A listing that ends meanwhile sets it again: the tags are then read once more.
        tagsStale = false
        let paths = items.map(\.path)
        Self.queue.async { [weak self] in
            let tags = FileTags.firstNames(paths, cancel: cancel)
            DispatchQueue.main.async {
                guard let self, let tags, !cancel.isCancelled else { return }
                self.tagReading = nil
                let new = Dictionary(zip(paths, tags), uniquingKeysWith: { a, _ in a })
                guard new != self.tagCache || self.tagsStale else { return }
                self.tagCache = new
                if self.groupBy == .tags { self.onChange?(false) }
            }
        }
    }
    /// Folder sizes calculated on request (⌃⌘S), by path.
    var folderSizes: [String: Int64] = [:]
    /// The sizes being worked out now. They stop with the folder: `deinit` cancels them.
    var sizing: CancelToken?
    /// QA: seconds before each folder's size, so a step can leave or stop in between.
    static var qaPauseBeforeSize: TimeInterval = 0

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
        listing?.cancel()
        sizing?.cancel()
        tagReading?.cancel()
    }

    var isSearch: Bool { search != nil }
    /// What Back and Forward keep: the folder, or the search.
    var historyKey: String { search?.historyKey ?? path }
    var displayPath: String { ArchiveCache.shared.displayPath(path).abbreviatingHome }
    var name: String {
        if let s = search { return "Search: " + s.text }
        return path == "/" ? "Macintosh HD" : (path as NSString).lastPathComponent
    }

    func startWatching() {
        // Spotlight's query is live: no FSEvents stream for a search.
        guard watchID == nil, search == nil, !ArchiveCache.shared.isInside(path) else { return }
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

    /// 1 run of the listing, off the main thread: the items as they arrive, then the outcome.
    private final class Listing: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [FileItem] = []
        private var stopped = false
        /// Written before the main thread is told, and read only there.
        var result: [FileItem] = []
        var foundArrivals: [String] = []
        var error: String?
        var refusal: FolderAccess.Refusal?
        var milliseconds = 0

        func cancel() {
            lock.lock()
            defer { lock.unlock() }
            stopped = true
            items = []
        }

        /// False once cancelled: the listing stops.
        func add(_ batch: [FileItem]) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if !stopped { items += batch }
            return !stopped
        }

        var arrived: [FileItem] {
            lock.lock()
            defer { lock.unlock() }
            return items
        }

        func run(_ path: String, denied: Bool, slow: (batch: Int, delay: TimeInterval)?,
                 diffAgainst: (old: [FileItem], sinceLast: TimeInterval)? = nil) {
            let start = ProcessInfo.processInfo.systemUptime
            do {
                if denied { throw POSIXError(.EPERM) }
                if let slow {
                    let all = try DirectoryLister.list(path)
                    for i in stride(from: 0, to: all.count, by: max(1, slow.batch)) {
                        Thread.sleep(forTimeInterval: slow.delay)
                        guard add(Array(all[i..<min(all.count, i + max(1, slow.batch))])) else { throw POSIXError(.ECANCELED) }
                    }
                    result = all
                } else {
                    result = try DirectoryLister.list(path, onBatch: add)
                }
                if let diffAgainst {
                    foundArrivals = Arrivals.found(old: diffAgainst.old, new: result,
                                                   now: Date().timeIntervalSince1970, sinceLast: diffAgainst.sinceLast)
                }
            } catch let e as POSIXError {
                // EPERM: macOS privacy (TCC) blocks Filee: the pane offers Grant Access…, never Full Disk Access.
                // EACCES: the folder's own permissions block this user.
                refusal = FolderAccess.refusal(errno: e.code.rawValue)
                switch refusal ?? .other {
                case .privacy: error = "Filee can't see this folder yet"
                case .permissions: error = "You don't have permission to open this folder. Its permissions block your user: Get Info shows them."
                case .missing: error = "This folder no longer exists."
                default: error = e.localizedDescription
                }
            } catch let e {
                refusal = .other
                error = e.localizedDescription
            }
            milliseconds = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
        }
    }

    /// Lists the folder in the background. `sync` lists on the calling thread (a rename or a new item to select, QA).
    /// `hold` (opening a folder) waits a moment for the first listing, so an ordinary folder shows at once and whole; a
    /// slower one goes on in the background and shows what it has (item 22).
    /// A search starts once; `refresh()` runs it again.
    func load(sync: Bool = false, hold: Bool = false) {
        if search != nil {
            // Back on the tab: the finished results are shown again (a walk delivers only once).
            if diskSearch == nil { runSearch() } else { onChange?(true) }
            return
        }
        if loading != .no, !sync {
            // Still on its first listing, which goes on: started over at each change on disk, a slow folder would never show.
            if hold { onChange?(true) } else { loadAgain = true }
            return
        }
        generation += 1
        let gen = generation
        let p = path
        let folder = canonicalFolder(p)
        let denied = Self.qaDenied.contains(folder)
        let slow = Self.qaSlow[folder]
        let diffAgainst: (old: [FileItem], sinceLast: TimeInterval)? = loaded && error == nil && search == nil && !ArchiveCache.shared.isInside(p)
            ? (items, lastLoadedAt > 0 ? ProcessInfo.processInfo.systemUptime - lastLoadedAt : Arrivals.wait)
            : nil
        listing?.cancel()
        let run = Listing()
        listing = run
        if sync {
            run.run(p, denied: denied, slow: nil, diffAgainst: diffAgainst)
            finish(run, gen)
            return
        }
        let work = DispatchWorkItem { [weak self] in
            run.run(p, denied: denied, slow: slow, diffAgainst: diffAgainst)
            DispatchQueue.main.async { self?.finish(run, gen) }
        }
        let start = ProcessInfo.processInfo.systemUptime
        Self.queue.async(execute: work)
        guard !loaded else { return }
        if hold, work.wait(timeout: .now() + SlowFolder.hold(network: NetworkFolders.contains(p))) == .success {
            finish(run, gen)
            return
        }
        loading = .waiting
        let left = SlowFolder.delay - (ProcessInfo.processInfo.systemUptime - start)
        guard left > 0 else { return showArrived(run, gen, update: 0) }
        // The last folder's rows go now: a click on one would act on a folder already left.
        onChange?(true)
        DispatchQueue.main.asyncAfter(deadline: .now() + left) { [weak self] in self?.showArrived(run, gen, update: 0) }
    }

    /// The listing is done. Called twice when opening the folder waited for it: the 2nd does nothing.
    private func finish(_ run: Listing, _ gen: Int) {
        guard gen == generation, run === listing else { return }
        listing = nil
        items = run.result
        tagsStale = true
        error = run.error
        refusal = run.refusal
        loaded = true
        loading = .no
        loadMilliseconds = run.milliseconds
        if run.error == nil {
            lastLoadedAt = ProcessInfo.processInfo.systemUptime
            ArrivalGlow.noticeFound(run.foundArrivals, in: path)
        }
        if !folderSizes.isEmpty {
            let present = Set(items.map(\.path))
            folderSizes = folderSizes.filter { present.contains($0.key) }
        }
        resort(notify: false)
        onChange?(true)
        if loadAgain {
            loadAgain = false
            load()
        }
    }

    /// The items that have arrived so far, then again after a pause, until the listing is done.
    private func showArrived(_ run: Listing, _ gen: Int, update n: Int) {
        guard gen == generation, run === listing else { return }
        let arrived = run.arrived
        if loading != .slow || arrived.count != items.count {
            loading = .slow
            items = arrived
            tagsStale = true
            resort(notify: false)
            onChange?(true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + SlowFolder.pause(afterUpdate: n)) { [weak self] in
            self?.showArrived(run, gen, update: n + 1)
        }
    }

    /// The tab went to another folder: a listing still running stops at its next batch.
    func stopLoading() {
        listing?.cancel()
        listing = nil
        tagReading?.cancel()
        tagReading = nil
        tagsStale = true
        generation += 1
        loading = .no
        loadAgain = false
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
            self.tagsStale = true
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
        let r = Self.sortItemsWithKeys(shown, order: sort, sizes: folderSizes)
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
    static func sortItems(_ items: [FileItem], order: FileSortOrder, sizes: [String: Int64]) -> [FileItem] {
        sortItemsWithKeys(items, order: order, sizes: sizes).items
    }

    /// The sorted items and their name keys (reused by the filter).
    static func sortItemsWithKeys(_ items: [FileItem], order: FileSortOrder, sizes: [String: Int64]) -> (items: [FileItem], keys: [[UInt8]]) {
        let keys = items.map { NaturalOrder.key($0.name) }
        // By the words the Kind column shows, so equal ones stay together.
        let needKind = order.key == .kind || order.then?.key == .kind
        let kinds: [String] = needKind ? items.map { Format.shortKind($0) } : []
        let firstKey = order.key, firstAsc = order.ascending
        let thenKey = order.then?.key, thenAsc = order.then?.ascending ?? true
        func compare(_ key: SortKey, _ x: Int, _ y: Int) -> Int {
            let a = items[x], b = items[y]
            switch key {
            case .name: return NaturalOrder.compare(keys[x], keys[y])
            case .size:
                let sa = a.isFolder ? (sizes[a.path] ?? -1) : a.size, sb = b.isFolder ? (sizes[b.path] ?? -1) : b.size
                return sa == sb ? 0 : (sa < sb ? -1 : 1)
            case .modified: return a.modified == b.modified ? 0 : (a.modified < b.modified ? -1 : 1)
            case .created: return a.created == b.created ? 0 : (a.created < b.created ? -1 : 1)
            case .added: return a.addedOrCreated == b.addedOrCreated ? 0 : (a.addedOrCreated < b.addedOrCreated ? -1 : 1)
            case .kind: return kinds[x] == kinds[y] ? 0 : (kinds[x] < kinds[y] ? -1 : 1)
            case .ext: return a.ext == b.ext ? 0 : (a.ext < b.ext ? -1 : 1)
            case .items: return a.entryCount == b.entryCount ? 0 : (a.entryCount < b.entryCount ? -1 : 1)
            }
        }
        var idx = Array(items.indices)
        idx.sort { x, y in
            let a = items[x], b = items[y]
            if a.isFolder != b.isFolder { return a.isFolder }
            let r = compare(firstKey, x, y)
            if r != 0 { return firstAsc ? r < 0 : r > 0 }
            if let thenKey {
                let r2 = compare(thenKey, x, y)
                if r2 != 0 { return thenAsc ? r2 < 0 : r2 > 0 }
            }
            return NaturalOrder.compare(keys[x], keys[y]) < 0
        }
        return (idx.map { items[$0] }, idx.map { keys[$0] })
    }
}

/// 1 tab: a folder, its history and its view.
final class TabModel {
    private(set) var folder: FolderModel
    var back: [String] = []
    var forward: [String] = []
    var archiveOpening: ArchiveCancellation?

    deinit { archiveOpening?.cancel() }
    var view: ViewMode
    /// The file-type filter: it stays with the tab from folder to folder.
    var types: FileTypeFilter = .all
    /// Paths selected when the tab was left, restored on return.
    var savedSelection: [String] = []
    /// What was selected in each folder of the history, so Back and Forward return to the same place.
    var placeSelection: [String: [String]] = [:]
    /// A workspace's saved sort for its folder (SPEC 3.7): wins over the folder's memory until the tab sorts or moves on.
    var sortOverride: (path: String, order: FileSortOrder)?
    /// The tab was shown at least once: its folder has its sort. Before that it has the default one.
    var attached = false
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
        folder.stopLoading()
        folder = model
        return folder
    }
}
