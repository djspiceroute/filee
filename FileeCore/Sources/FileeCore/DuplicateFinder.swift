// Ported from Strata Files (MIT), © 2026 Cristian Pufu. See LICENSES/Strata-MIT.txt.
import CryptoKit
import Darwin
import Foundation

/// A compared version, rather than a live listing: safety checks must refer to these exact bytes.
public struct DuplicateFile {
    public let path: String
    public let created: Double
    public let modified: Double
    public let stamp: Checksum.Stamp

    init(_ path: String, _ st: stat) {
        self.path = path
        created = Double(st.st_birthtimespec.tv_sec) + Double(st.st_birthtimespec.tv_nsec) / 1e9
        modified = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
        stamp = Checksum.Stamp(st)
    }

    public var isUnchanged: Bool {
        guard let st = DuplicateFinder.regular(path) else { return false }
        return Checksum.Stamp(st) == stamp
    }
}

/// Keeping and ticking are separate: no selection can include the last copy.
public struct DuplicateSet {
    public private(set) var files: [DuplicateFile]
    public private(set) var kept: String
    public var ticked = false
    public var size: Int64 { files.first?.stamp.size ?? 0 }
    public var copies: [DuplicateFile] { ticked ? files.filter { $0.path != kept } : [] }
    public var saving: Int64 {
        let (n, overflow) = size.multipliedReportingOverflow(by: Int64(max(0, files.count - 1)))
        return overflow ? .max : n
    }

    public init(_ files: [DuplicateFile]) {
        self.files = files.sorted { $0.path < $1.path }
        kept = Self.keeper(files)?.path ?? ""
    }

    private static func keeper(_ files: [DuplicateFile]) -> DuplicateFile? {
        files.min {
            // 0: a disk that keeps no creation date. Unknown isn't old.
            let a = $0.created > 0 ? $0.created : .infinity, b = $1.created > 0 ? $1.created : .infinity
            if a != b { return a < b }
            if $0.path.count != $1.path.count { return $0.path.count < $1.path.count }
            return $0.path < $1.path
        }
    }

    public mutating func keep(_ path: String) {
        if files.contains(where: { $0.path == path }) { kept = path }
    }

    /// Rechecking the keeper is essential: an old result must never remove the only unchanged copy.
    public func safeCopies() -> [DuplicateFile] {
        guard ticked, let keeper = files.first(where: { $0.path == kept }), keeper.isUnchanged else { return [] }
        return copies.filter(\.isUnchanged)
    }

    fileprivate mutating func remove(_ paths: Set<String>) {
        files.removeAll { paths.contains($0.path) }
        if !files.contains(where: { $0.path == kept }) { kept = Self.keeper(files)?.path ?? "" }
    }
}

public struct DuplicateSelection {
    public private(set) var sets: [DuplicateSet]
    public init(_ sets: [DuplicateSet] = []) { self.sets = sets.filter { $0.files.count >= 2 } }
    public mutating func tick(_ index: Int, _ value: Bool) {
        guard sets.indices.contains(index) else { return }
        sets[index].ticked = value
    }
    public mutating func tickAll(_ value: Bool) { for i in sets.indices { sets[i].ticked = value } }
    public mutating func keep(_ index: Int, _ path: String) {
        guard sets.indices.contains(index) else { return }
        sets[index].keep(path)
    }
    public var totals: (files: Int, bytes: Int64) {
        var count = 0, bytes: Int64 = 0
        for set in sets where set.ticked {
            count += set.files.count - 1
            let (sum, overflow) = bytes.addingReportingOverflow(set.saving)
            bytes = overflow ? .max : sum
        }
        return (count, bytes)
    }
    public mutating func removeTrashed(_ paths: Set<String>) {
        for i in sets.indices { sets[i].remove(paths) }
        sets.removeAll { $0.files.count < 2 }
    }
}

/// Walks with small path records, then narrows by size, ends and full SHA-256. Run off the main thread.
public enum DuplicateFinder {
    public struct Progress {
        public var files = 0
        public var compared = 0
        public var possible = 0
        public var comparing = false
    }
    public struct Result {
        public var sets: [DuplicateSet] = []
        public var cloudOnly = 0
        public var unreadable = 0
        public var skipped = 0
        public var stopped = false
    }

    static func regular(_ path: String) -> stat? {
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
              st.st_flags & DirectoryLister.sfDataless == 0 else { return nil }
        return st
    }

    /// macOS's own folder, when the search starts at the startup disk's top. Its files can't go to the Trash, and
    /// /System/Volumes/Data shows every user file a second time, under paths `PrivacyFolders` doesn't know.
    static func isSystemFolder(_ path: String, from root: String) -> Bool { root == "/" && path == "/System" }

    /// `afterChunk` lets tests cancel or change a file inside the full read, like Checksum.file.
    public static func find(_ root: String, showHidden: Bool, skip: (String) -> Bool = { _ in false },
                            cancelled: () -> Bool = { false }, progress: (Progress) -> Void = { _ in },
                            afterChunk: ((Int) -> Void)? = nil) -> Result {
        // A file its cloud app evicts during the search must fail to open here, not download.
        let policy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer { if policy >= 0 { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, policy) } }
        var result = Result(), state = Progress()
        var reported = ProcessInfo.processInfo.systemUptime
        func report(_ force: Bool = false) {
            let now = ProcessInfo.processInfo.systemUptime
            if force || now - reported >= 0.25 { reported = now; progress(state) }
        }
        // A link to a folder (~/Dropbox) searches the folder it points to; links below the root are never followed.
        var rootStat = stat()
        var start = DirectoryLister.normalised(root)
        if lstat(start, &rootStat) == 0, rootStat.st_mode & S_IFMT == S_IFLNK { start = canonicalPath(start) }
        guard lstat(start, &rootStat) == 0, rootStat.st_mode & S_IFMT == S_IFDIR else {
            result.unreadable = 1
            return result
        }
        var stack = [start]
        // 1 path per folder, and only a name per file: a disk has far more files than folders.
        var folders: [String] = []
        var bySize: [Int64: [(folder: Int32, name: String)]] = [:]
        walk: while let folder = stack.popLast() {
            if cancelled() { break }
            var st = stat()
            guard lstat(folder, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { result.unreadable += 1; continue }
            guard st.st_dev == rootStat.st_dev else { continue }
            if st.st_flags & DirectoryLister.sfDataless != 0 { result.cloudOnly += 1; continue }
            // The pool: a walk runs for minutes on 1 queue turn, and package checks make autoreleased URLs.
            guard let items = autoreleasepool(invoking: { try? DirectoryLister.list(folder) }) else { result.unreadable += 1; continue }
            let folderIndex = Int32(folders.count)
            folders.append(folder)
            for item in items {
                if cancelled() { break walk }
                if item.isHidden && !showHidden { continue }
                if item.isDataless { result.cloudOnly += 1; continue }
                if item.kind == .directory {
                    guard !item.isPackage, !isSystemFolder(item.path, from: start) else { continue }
                    if skip(item.path) { result.skipped += 1 } else { stack.append(item.path) }
                } else if item.kind == .file {
                    state.files += 1
                    // Logical size and volume, including on file systems where the listing reports allocated size.
                    if let st = regular(item.path), st.st_dev == rootStat.st_dev, st.st_size > 0 {
                        bySize[Int64(st.st_size), default: []].append((folderIndex, item.name))
                    }
                }
                report()
            }
        }
        if cancelled() { result.stopped = true; return result }
        bySize = bySize.filter { $0.value.count > 1 }
        state.comparing = true
        state.possible = bySize.count
        report(true)
        // Largest first: a search stopped early has found the copies that matter most.
        compare: for size in bySize.keys.sorted(by: >) {
            if cancelled() { break }
            let paths = bySize[size]!.map { DirectoryLister.join(folders[Int($0.folder)], $0.name) }
            var inodes: Set<UInt64> = []
            var quick: [Data: [DuplicateFile]] = [:]
            for path in paths.sorted() {
                if cancelled() { break compare }
                guard let st = regular(path), st.st_dev == rootStat.st_dev, st.st_size == size,
                      inodes.insert(UInt64(st.st_ino)).inserted else { continue }
                let file = DuplicateFile(path, st)
                if let digest = quickHash(file), file.isUnchanged { quick[digest, default: []].append(file) }
                report()
            }
            var completed: [DuplicateSet] = []
            for files in quick.values where files.count > 1 {
                var full: [String: [DuplicateFile]] = [:]
                for file in files {
                    if cancelled() { break compare }
                    if size <= 128 * 1024 {
                        if file.isUnchanged { full["whole", default: []].append(file) }
                    } else if file.isUnchanged,
                              let digest = try? Checksum.file(file.path, algorithm: .sha256, cancelled: cancelled, afterChunk: afterChunk),
                              file.isUnchanged {
                        full[digest, default: []].append(file)
                    }
                    report()
                }
                for same in full.values where same.count > 1 { completed.append(DuplicateSet(same)) }
            }
            if cancelled() { break }
            // Commit only fully compared candidates; Stop never exposes a partly hashed set.
            result.sets.append(contentsOf: completed)
            state.compared += 1
            report()
        }
        result.stopped = cancelled()
        result.sets.sort {
            if $0.saving != $1.saving { return $0.saving > $1.saving }
            return $0.kept < $1.kept
        }
        report(true)
        return result
    }

    /// Fills `data`: a network disk may answer a read in parts.
    private static func readFully(_ fd: Int32, _ data: inout Data, at offset: off_t) -> Bool {
        data.withUnsafeMutableBytes { buffer in
            var done = 0
            while done < buffer.count {
                let n = pread(fd, buffer.baseAddress! + done, buffer.count - done, offset + off_t(done))
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return false }
                done += n
            }
            return true
        }
    }

    private static func quickHash(_ file: DuplicateFile) -> Data? {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
              st.st_flags & DirectoryLister.sfDataless == 0, Checksum.Stamp(st) == file.stamp else { return nil }
        // The ends of many files are read once: they'd push useful pages out of the cache.
        _ = fcntl(fd, F_NOCACHE, 1)
        let size = file.stamp.size, chunk = 64 * 1024
        let count = size <= 128 * 1024 ? Int(size) : chunk
        var data = Data(count: count)
        guard readFully(fd, &data, at: 0) else { return nil }
        if size > 128 * 1024 {
            var tail = Data(count: chunk)
            guard readFully(fd, &tail, at: off_t(size - Int64(chunk))) else { return nil }
            data.append(tail)
        }
        guard fstat(fd, &st) == 0, Checksum.Stamp(st) == file.stamp else { return nil }
        return Data(SHA256.hash(data: data))
    }
}
