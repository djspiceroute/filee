import AppKit
import FileeCore

/// What a search tab shows: the text as typed, the folder it started from (relative `in:` paths, Up, drops on the
/// empty area) and whether it walks the folders instead of asking Spotlight.
struct SearchSpec: Equatable {
    var text: String
    var base: String
    var walk = false

    /// Back and Forward keep folder paths as strings: a search goes in as "filee-search:<walk>:<base>\n<text>".
    static let prefix = "filee-search:"

    var historyKey: String { Self.prefix + (walk ? "1" : "0") + ":" + base + "\n" + text }

    init(text: String, base: String, walk: Bool = false) {
        self.text = text
        self.base = base
        self.walk = walk
    }

    init?(historyKey key: String) {
        guard key.hasPrefix(Self.prefix), let nl = key.firstIndex(of: "\n") else { return nil }
        let head = key[key.index(key.startIndex, offsetBy: Self.prefix.count)..<nl]
        guard head.count >= 2 else { return nil }
        walk = head.first == "1"
        base = String(head.dropFirst(2))
        text = String(key[key.index(after: nl)...])
    }
}

/// 1 disk search (SPEC 7.3, phase 2a): Spotlight's live NSMetadataQuery, or a walk of the folders where Spotlight
/// doesn't look (temporary folders, network shares, or by choice). Results arrive on main through `onResults`.
/// The query text and the results are never logged (SPEC 7.2, requirement 5).
final class DiskSearch {
    enum Engine: String { case spotlight, walk }

    /// More than this many results: the first ones show, and the count says so (Settings > Browsing > Search).
    let limit = Theme.settings.searchLimit

    let spec: SearchSpec
    let query: SearchQuery
    let engine: Engine
    /// Empty: the whole Mac (the startup disk and local disks, SPEC 7.1).
    let scopes: [String]
    private(set) var items: [FileItem] = []
    /// Spotlight's own count, before `limit` and the `path:`/`re:` filter.
    private(set) var found = 0
    private(set) var truncated = false
    private(set) var finished = false
    private(set) var milliseconds = 0
    var onResults: (() -> Void)?

    private var mdQuery: NSMetadataQuery?
    private var observers: [NSObjectProtocol] = []
    private let opQueue = OperationQueue()
    private let cancelLock = NSLock()
    private var cancelledFlag = false
    private let started = ProcessInfo.processInfo.systemUptime

    init(spec: SearchSpec, showHidden: Bool) {
        self.spec = spec
        self.showHidden = showHidden
        let query = SearchQuery.parse(spec.text, base: spec.base)
        self.query = query
        // No in: folder: Settings > Browsing > Search says where (every local disk, home, or the folder it starts from).
        var scopes = query.scopes
        // A tag without in: (the sidebar's Tags) lists every file with it, as Finder does: the whole Mac.
        if scopes.isEmpty, query.tags.isEmpty {
            switch Theme.settings.searchScope {
            case "home": scopes = [NSHomeDirectory()]
            case "folder": scopes = [spec.base]
            default: break
            }
        }
        self.scopes = scopes
        let setting: Engine = Theme.settings.searchEngine == "walk" ? .walk : .spotlight
        let forced = ProcessInfo.processInfo.environment["FILEE_SEARCH_ENGINE"].flatMap(Engine.init(rawValue:))
        // Text inside files needs Spotlight; a walk of every disk would take minutes.
        let walkable = !scopes.isEmpty && !query.needsSpotlight
        if let forced {
            engine = forced == .walk && walkable ? .walk : .spotlight
        } else if (spec.walk || setting == .walk), walkable {
            engine = .walk
        } else if walkable, scopes.allSatisfy({ SearchQuery.spotlightSkips($0) || !Self.isLocal($0) }) {
            engine = .walk
        } else {
            engine = .spotlight
        }
        opQueue.maxConcurrentOperationCount = 1
        opQueue.qualityOfService = .userInitiated
    }

    private let showHidden: Bool

    deinit { stop() }

    /// A network share: Spotlight indexes none by default.
    static func isLocal(_ path: String) -> Bool {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal ?? true
    }

    private var isCancelled: Bool {
        cancelLock.lock()
        defer { cancelLock.unlock() }
        return cancelledFlag
    }

    func start() {
        guard !query.isEmpty else {
            finished = true
            onResults?()
            return
        }
        switch engine {
        case .walk: startWalk()
        case .spotlight: startSpotlight()
        }
    }

    func stop() {
        cancelLock.lock()
        cancelledFlag = true
        cancelLock.unlock()
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        if let q = mdQuery {
            mdQuery = nil
            opQueue.addOperation { q.stop() }
        }
    }

    // MARK: Walk

    private func startWalk() {
        let q = query, scopes = scopes, hidden = showHidden, limit = limit
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = SearchWalker.walk(q, scopes: scopes, showHidden: hidden, limit: limit) { self?.isCancelled ?? true }
            DispatchQueue.main.async {
                guard let self, !self.isCancelled else { return }
                self.deliver(r.items, found: r.items.count, truncated: r.truncated, finished: true)
            }
        }
    }

    // MARK: Spotlight

    private static let attributes = [NSMetadataItemPathKey, NSMetadataItemFSNameKey, NSMetadataItemFSSizeKey,
                                     NSMetadataItemFSCreationDateKey, NSMetadataItemFSContentChangeDateKey,
                                     "kMDItemDateAdded", NSMetadataItemContentTypeTreeKey]

    private func startSpotlight() {
        let q = NSMetadataQuery()
        q.predicate = query.spotlightPredicate
        q.searchScopes = scopes.isEmpty ? [NSMetadataQueryLocalComputerScope] : scopes.map { URL(fileURLWithPath: $0, isDirectory: true) }
        // Live: files made, renamed or deleted while the results show come and go, at most twice a second.
        q.notificationBatchingInterval = 0.5
        q.operationQueue = opQueue
        mdQuery = q
        let center = NotificationCenter.default
        for (name, done) in [(Notification.Name.NSMetadataQueryGatheringProgress, false),
                             (.NSMetadataQueryDidFinishGathering, true), (.NSMetadataQueryDidUpdate, true)] {
            observers.append(center.addObserver(forName: name, object: q, queue: opQueue) { [weak self] _ in
                self?.read(q, finished: done)
            })
        }
        opQueue.addOperation { q.start() }
    }

    /// On the query's queue: its results, built into items and sent to main.
    private func read(_ q: NSMetadataQuery, finished: Bool) {
        guard !isCancelled else { return }
        q.disableUpdates()
        let count = q.resultCount
        let matcher = LocalMatcher(query)
        var out: [FileItem] = []
        out.reserveCapacity(min(count, limit))
        var i = 0
        while i < count, out.count < limit {
            if let r = q.result(at: i) as? NSMetadataItem, let it = Self.item(r), (showHidden || !it.isHidden), matcher.postFilter(it) {
                out.append(it)
            }
            i += 1
        }
        q.enableUpdates()
        let truncated = i < count
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isCancelled else { return }
            self.deliver(out, found: count, truncated: truncated, finished: finished || self.finished)
        }
    }

    /// A result as a listing entry, from Spotlight's attributes only: no disk access per result.
    static func item(_ r: NSMetadataItem) -> FileItem? {
        let v = r.values(forAttributes: attributes) ?? [:]
        guard let path = v[NSMetadataItemPathKey] as? String, path != "/" else { return nil }
        let name = v[NSMetadataItemFSNameKey] as? String ?? (path as NSString).lastPathComponent
        let tree = v[NSMetadataItemContentTypeTreeKey] as? [String] ?? []
        let isDir = tree.contains("public.directory") || tree.contains("public.folder")
        let isPackage = isDir && tree.contains("com.apple.package")
        func date(_ key: String) -> Double { (v[key] as? Date)?.timeIntervalSince1970 ?? 0 }
        let size = (v[NSMetadataItemFSSizeKey] as? NSNumber)?.int64Value ?? 0
        return FileItem(name: name, parent: (path as NSString).deletingLastPathComponent, kind: isDir ? .directory : .file,
                        isHidden: name.hasPrefix("."), isPackage: isPackage, size: isDir && !isPackage ? -1 : size,
                        created: date(NSMetadataItemFSCreationDateKey), modified: date(NSMetadataItemFSContentChangeDateKey),
                        added: date("kMDItemDateAdded"))
    }

    private func deliver(_ items: [FileItem], found: Int, truncated: Bool, finished: Bool) {
        self.items = items
        self.found = found
        self.truncated = truncated
        if finished, !self.finished {
            self.finished = true
            milliseconds = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        }
        onResults?()
    }

    /// "Whole Mac", or the folders searched.
    var scopeTitle: String {
        scopes.isEmpty ? "Whole Mac" : scopes.map { $0 == "/" ? "Macintosh HD" : ($0.abbreviatingHome as NSString).lastPathComponent }.joined(separator: ", ")
    }
}
