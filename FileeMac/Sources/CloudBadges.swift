import AppKit
import FileeCore

/// Where cloud statuses come from: macOS, or QA's stand-in (QA fixtures can't be real cloud files, and QA must
/// never download or evict anything).
protocol CloudStatusSource: AnyObject {
    /// The folder may hold cloud items (main queue, cheap): only those folders' rows are read.
    func isCloudFolder(_ folder: String) -> Bool
    /// 1 item's status, read off the main queue (about 1.7 ms on a File Provider folder).
    func status(of path: String, isDataless: Bool) -> CloudStatus?
    /// Starts the download (macOS runs it; the badge shows it). Never blocks for the file's contents.
    func download(_ path: String) throws
    /// Frees the local copy. macOS keeps the file in the cloud: this never deletes it.
    func removeDownload(_ path: String) throws
}

/// macOS: iCloud Drive and every File Provider domain, through the public ubiquitous keys (R7 spike).
final class SystemCloudSource: CloudStatusSource {
    private let roots = CloudFolders.roots()
    private var folders: [String: Bool] = [:]

    func isCloudFolder(_ folder: String) -> Bool {
        if let hit = folders[folder] { return hit }
        let v = CloudFolders.contains(canonicalPath(folder), roots: roots)
        if folders.count > 2_000 { folders.removeAll() }
        folders[folder] = v
        return v
    }

    func status(of path: String, isDataless: Bool) -> CloudStatus? {
        CloudStatus.read(URL(fileURLWithPath: path), isDataless: isDataless)
    }

    func download(_ path: String) throws {
        try FileManager.default.startDownloadingUbiquitousItem(at: URL(fileURLWithPath: path))
    }

    func removeDownload(_ path: String) throws {
        try FileManager.default.evictUbiquitousItem(at: URL(fileURLWithPath: path))
    }
}

/// QA's stand-in: statuses by path, set by the `cloudStatus` op; Download and Remove Download only record the call
/// and change the stand-in's status, as macOS would once it's done.
final class StubCloudSource: CloudStatusSource {
    var statuses: [String: CloudStatus] = [:]
    var folders: Set<String> = []
    private(set) var calls: [String] = []
    private let lock = NSLock()

    func isCloudFolder(_ folder: String) -> Bool { folders.contains(folder) }

    func status(of path: String, isDataless: Bool) -> CloudStatus? {
        lock.lock()
        defer { lock.unlock() }
        return statuses[path] ?? .local
    }

    func set(_ path: String, _ status: CloudStatus) {
        lock.lock()
        statuses[path] = status
        lock.unlock()
    }

    func download(_ path: String) throws {
        lock.lock()
        calls.append("download " + (path as NSString).lastPathComponent)
        lock.unlock()
        set(path, CloudStatus(isCurrent: true, isUploaded: true))
    }

    func removeDownload(_ path: String) throws {
        lock.lock()
        calls.append("removeDownload " + (path as NSString).lastPathComponent)
        lock.unlock()
        set(path, CloudStatus(isCloudOnly: true, isUploaded: true))
    }
}

/// The cloud statuses of the rows on screen (SPEC 3, Cloud status). The listing's SF_DATALESS flag gives the
/// cloud-only badge at once, for free; the full status (downloading, uploading, conflict, error, shared) is read in
/// the background only for rows a view draws in a cloud folder, never for a whole folder: 2,000 files would take
/// 3-4 s. Views redraw the rows `changed` names. A download or upload in progress is read again every 1.5 s.
final class CloudStatusCache {
    static let shared = CloudStatusCache()
    /// userInfo["paths"]: Set<String>, the rows to redraw.
    static let changed = Notification.Name("FileeCloudStatusChanged")

    var source: CloudStatusSource = SystemCloudSource() {
        didSet { forgetAll() }
    }

    private struct Entry {
        let status: CloudStatus
        var read: TimeInterval
        let isDataless: Bool
        /// When a view last drew its row: a download or upload is read again only while its row is on screen.
        var drawn: TimeInterval
    }

    private var entries: [String: Entry] = [:]
    private var pending: [String: Bool] = [:]
    private var inFlight: Set<String> = []
    private var flushScheduled = false
    private var refreshTimer: Timer?
    private let queue = DispatchQueue(label: "filee.cloud-status", qos: .utility)
    /// A status this old is read again the next time its row draws (folder reloads, scrolling back).
    private let maxAge: TimeInterval = 20
    /// Reads at most this many items a batch: a fast scroll doesn't queue thousands.
    private let batchLimit = 120
    /// Reads finished since launch (QA checks that only on-screen rows are read).
    private(set) var readCount = 0

    /// The badge for a row's item, nil for none. Reads nothing on the main queue: an unknown status asks for a
    /// background read and shows what the listing knows (cloud-only from SF_DATALESS) meanwhile.
    func badge(for item: FileItem) -> CloudStatus.Badge? {
        guard Theme.settings.cloudBadges else { return nil }
        return status(for: item)?.badge
    }

    /// The best status known now (nil: not a cloud item, or not read yet and the listing says nothing).
    func status(for item: FileItem) -> CloudStatus? {
        guard !ArchiveCache.shared.isInside(item.path) else { return nil }
        let path = item.path
        let now = Date.timeIntervalSinceReferenceDate
        if var e = entries[path] {
            if now - e.read > maxAge { request(path, isDataless: item.isDataless) }
            e.drawn = now
            entries[path] = e
            // A transfer shown again after its polling stopped (scrolled away and back): polling starts again.
            if e.status.isTransient, refreshTimer == nil { scheduleRefresh() }
            return e.status
        }
        guard source.isCloudFolder(item.parent) else { return CloudStatus.fromListing(item) }
        request(path, isDataless: item.isDataless)
        return CloudStatus.fromListing(item)
    }

    /// Reads these items now, off the main queue, and calls back on the main queue (the commands' route: the
    /// selection is read fresh before Download Now or Remove Download acts on it).
    func readNow(_ items: [FileItem], done: @escaping ([(path: String, status: CloudStatus)]) -> Void) {
        let src = source
        let work = items.map { ($0.path, $0.isDataless, source.isCloudFolder($0.parent)) }
        queue.async { [weak self] in
            let read = work.map { (path, dataless, cloud) -> (path: String, status: CloudStatus?) in
                (path, cloud ? src.status(of: path, isDataless: dataless) : CloudStatus.local)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                let dataless = Dictionary(work.map { ($0.0, $0.1) }, uniquingKeysWith: { a, _ in a })
                let ok = read.compactMap { r in r.status.map { (path: r.path, status: $0) } }
                self.store(ok, dataless: dataless)
                // A read that failed keeps what was known: the cached status, else the listing's cloud-only.
                done(read.map { r in (path: r.path, status: r.status ?? self.known(r.path, dataless: dataless[r.path] ?? false)) })
            }
        }
    }

    /// The best status known without a read: the cached one, else the listing's cloud-only, else unknown cloud.
    private func known(_ path: String, dataless: Bool) -> CloudStatus {
        entries[path]?.status ?? (dataless ? CloudStatus(isCloudOnly: true, isUploaded: true) : CloudStatus(isCloud: true))
    }

    /// Reads them again now (after a command changed them): their rows redraw when the new status differs. The old
    /// status shows meanwhile, so a badge never blinks off.
    func forget(_ paths: [String]) {
        for p in paths { request(p, isDataless: entries[p]?.isDataless ?? false) }
    }

    /// Any status cached: a folder outside the clouds has none, and its reloads skip `expire`.
    var hasEntries: Bool { !entries.isEmpty }

    /// Read again the next time they draw, without a redraw now (the folder is about to reload anyway).
    func expire(_ paths: [String]) {
        guard !entries.isEmpty else { return }
        for p in paths where entries[p] != nil { entries[p]?.read = 0 }
    }

    /// Rows in this folder can carry a badge: the name column leaves room for one.
    func showsBadges(in folder: String) -> Bool { Theme.settings.cloudBadges && source.isCloudFolder(folder) }

    func forgetAll() {
        let paths = Set(entries.keys)
        entries.removeAll()
        pending.removeAll()
        post(paths)
    }

    private func request(_ path: String, isDataless: Bool) {
        guard !inFlight.contains(path), pending[path] == nil else { return }
        pending[path] = isDataless
        guard !flushScheduled else { return }
        flushScheduled = true
        // After the views finish drawing this turn: 1 batch for every row they asked about.
        DispatchQueue.main.async { [weak self] in self?.flush() }
    }

    private func flush() {
        flushScheduled = false
        guard !pending.isEmpty else { return }
        let batch = Array(pending.prefix(batchLimit))
        for (p, _) in batch {
            pending[p] = nil
            inFlight.insert(p)
        }
        if !pending.isEmpty {
            flushScheduled = true
            DispatchQueue.main.async { [weak self] in self?.flush() }
        }
        let src = source
        queue.async { [weak self] in
            // A read that fails stores nothing: the row keeps its cached or listing status.
            let out = batch.compactMap { b in src.status(of: b.key, isDataless: b.value).map { (path: b.key, status: $0) } }
            DispatchQueue.main.async {
                guard let self else { return }
                for (p, _) in batch { self.inFlight.remove(p) }
                guard src === self.source else { return }
                self.readCount += out.count
                self.store(out, dataless: Dictionary(batch.map { ($0.key, $0.value) }, uniquingKeysWith: { a, _ in a }))
            }
        }
    }

    private func store(_ results: [(path: String, status: CloudStatus)], dataless: [String: Bool]) {
        let now = Date.timeIntervalSinceReferenceDate
        var changedPaths = Set<String>()
        if entries.count > 5_000 { entries.removeAll() }
        for r in results {
            let old = entries[r.path]
            // A transfer still running redraws too: a row on screen marks itself drawn, so it's read again.
            if old?.status != r.status || r.status.isTransient { changedPaths.insert(r.path) }
            entries[r.path] = Entry(status: r.status, read: now, isDataless: dataless[r.path] ?? false, drawn: old?.drawn ?? now)
        }
        post(changedPaths)
        scheduleRefresh()
    }

    /// While a download or upload shows on screen, its row is read again every 1.5 s. A row no view drew in the
    /// last 4 s (scrolled away, another folder) stops being read.
    private func scheduleRefresh() {
        let now = Date.timeIntervalSinceReferenceDate
        let transient = entries.contains { $0.value.status.isTransient && now - $0.value.drawn < 4 }
        if !transient {
            refreshTimer?.invalidate()
            refreshTimer = nil
            return
        }
        guard refreshTimer == nil else { return }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.refreshTimer = nil
            let now = Date.timeIntervalSinceReferenceDate
            let moving = self.entries.filter { $0.value.status.isTransient && now - $0.value.drawn < 4 }.map(\.key)
            self.forget(moving)
        }
    }

    private func post(_ paths: Set<String>) {
        guard !paths.isEmpty else { return }
        NotificationCenter.default.post(name: Self.changed, object: nil, userInfo: ["paths": paths])
    }
}

extension CloudStatus.Badge {
    /// Errors red, conflicts orange, transfers in the accent colour, the quiet states grey.
    var tint: NSColor {
        switch self {
        case .error: return .systemRed
        case .conflict: return .systemOrange
        case .downloading, .uploading: return Theme.accent
        case .cloudOnly, .shared: return Theme.muted
        }
    }
}

/// The badge after a row's name: an icon, its tooltip and VoiceOver label.
final class CloudBadgeView: NSImageView {
    private(set) var badge: CloudStatus.Badge?

    override init(frame: NSRect) {
        super.init(frame: frame)
        imageScaling = .scaleProportionallyUpOrDown
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ b: CloudStatus.Badge?, size: CGFloat, selected: Bool = false) {
        badge = b
        isHidden = b == nil
        guard let b else {
            image = nil
            toolTip = nil
            setAccessibilityLabel(nil)
            return
        }
        image = Icons.symbol(b.symbol, size: size)
        contentTintColor = selected ? Theme.accentFillText : b.tint
        toolTip = b.title
        setAccessibilityLabel(b.title)
    }

    /// The text colour of a selected row, else the badge's own.
    func setSelected(_ selected: Bool) {
        guard let b = badge else { return }
        contentTintColor = selected ? Theme.accentFillText : b.tint
    }
}
