import Darwin
import Foundation

/// The original of a move to another disk, as it was before it was copied: what may be removed once the copy is whole.
/// An app can save a file into the folder while Filee copies it, after its names were read. That file is in no copy, so
/// removing the folder would lose it (bug 34). Nothing goes when anything was added or changed meanwhile, and each item is
/// looked at once more right before it goes.
///
/// The date and size can't always tell (bug 45): FAT keeps dates to 2 seconds, exFAT to 10 ms, and some apps put the old
/// date back after a save. An item in doubt goes only when its copy holds the same bytes.
///
/// 1 or 2 numbers for each item (its path, kind, size and dates hashed together), so a folder of 500,000 files takes
/// about 10 MB while it moves.
struct SourceSnapshot {
    let root: String
    private let items: Set<Int>
    private let cancel: CancelToken?

    /// Throws `cancelled` as soon as `cancel` is flipped: a large folder on a slow share takes a while to walk.
    init(_ root: String, cancel: CancelToken? = nil) throws {
        self.root = root
        self.cancel = cancel
        var items: Set<Int> = []
        let now = Self.now()
        let whole = Self.walk(root) { path, st in
            if cancel?.isCancelled == true { return false }
            items.insert(Self.key(path, st))
            if !Self.isFolder(st), !Self.canChangeUnseen(st, at: now) { items.insert(Self.sureKey(path, st)) }
            return true
        }
        if !whole { throw OperationError.cancelled }
        self.items = items
    }

    /// Removes the original. `willRemove` runs once it's known to be unchanged, before the first item goes.
    /// Throws `sourceKept` while the original is whole, `sourcePartlyKept` once a part of it is gone.
    /// Throws `cancelled` before anything went: comparing a large file on a slow disk takes a while.
    /// `copy`: where the whole copy is now, for the items whose date and size can't tell.
    func remove(copy: String, willRemove: (() -> Void)? = nil) throws {
        let name = (root as NSString).lastPathComponent
        var changed: String?
        var sure: Set<Int> = []
        Self.walk(root) { path, st in
            if !mayGo(path, st, copy, &sure) { changed = path }
            return changed == nil && cancel?.isCancelled != true
        }
        if cancel?.isCancelled == true { throw OperationError.cancelled }
        if let changed { throw OperationError.sourceKept(name, Self.why(changed, in: root)) }
        willRemove?()
        var removed = 0
        var problem: String?
        var st = stat()
        guard lstat(root, &st) == 0 else { return }
        removeTree(root, st, copy, &sure, &removed, &problem)
        guard let problem else { return }
        throw removed == 0 ? OperationError.sourceKept(name, problem) : OperationError.sourcePartlyKept(name, problem)
    }

    /// Whether the item is as it was copied. Finder's view settings change on their own, and "._" files hold what the file
    /// beside them has in its attributes (on exFAT, FAT and SMB): neither is a reason to keep a folder.
    /// `sure` keeps the items whose bytes were compared, so a large file isn't read again right before it goes.
    private func mayGo(_ path: String, _ st: stat, _ copy: String, _ sure: inout Set<Int>) -> Bool {
        let name = (path as NSString).lastPathComponent
        if name == ".DS_Store" || (name.hasPrefix("._") && path != root) { return true }
        guard items.contains(Self.key(path, st)) else { return false }
        if Self.isFolder(st) { return true }
        let key = Self.sureKey(path, st)
        if items.contains(key) || sure.contains(key) { return true }
        let now = Self.now()
        guard Self.sameContents(path, st, copy + path.dropFirst(root.count), cancel) else { return false }
        if !Self.canChangeUnseen(st, at: now) { sure.insert(key) }
        return true
    }

    /// Whether a save right after `now` could leave the item's dates as they are: it was changed so shortly before that
    /// the disk may give both the same date.
    private static func canChangeUnseen(_ st: stat, at now: Double) -> Bool {
        // A date without fractions of 10 ms comes from a disk that keeps coarse ones (FAT, HFS+, exFAT), or by chance.
        let coarse = st.st_mtimespec.tv_nsec % 10_000_000 == 0
        return seconds(st.st_mtimespec) >= now - (coarse ? 3 : 0.05)
    }

    private static func now() -> Double {
        var t = timespec()
        clock_gettime(CLOCK_REALTIME, &t)
        return seconds(t)
    }

    private static func seconds(_ t: timespec) -> Double { Double(t.tv_sec) + Double(t.tv_nsec) / 1e9 }

    private static func isFolder(_ st: stat) -> Bool { st.st_mode & S_IFMT == S_IFDIR }

    /// Whether the copy holds the same bytes as the original does now (a link: leads to the same place).
    private static func sameContents(_ original: String, _ st: stat, _ copy: String, _ cancel: CancelToken?) -> Bool {
        var other = stat()
        guard lstat(copy, &other) == 0, other.st_mode & S_IFMT == st.st_mode & S_IFMT else { return false }
        switch st.st_mode & S_IFMT {
        case S_IFLNK:
            let fm = FileManager.default
            guard let a = try? fm.destinationOfSymbolicLink(atPath: original) else { return false }
            return a == (try? fm.destinationOfSymbolicLink(atPath: copy))
        case S_IFREG:
            guard other.st_size == st.st_size else { return false }
            let a = open(original, O_RDONLY | O_NOFOLLOW)
            guard a >= 0 else { return false }
            defer { close(a) }
            let b = open(copy, O_RDONLY | O_NOFOLLOW)
            guard b >= 0 else { return false }
            defer { close(b) }
            let size = 1 << 20
            let one = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
            let two = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
            defer {
                one.deallocate()
                two.deallocate()
            }
            while true {
                if cancel?.isCancelled == true { return false }
                let n = fill(a, one, size)
                guard n >= 0, fill(b, two, size) == n else { return false }
                if n == 0 { break }
                if memcmp(one, two, n) != 0 { return false }
            }
            // Saved while it was read: no verdict, so it stays.
            var after = stat()
            return fstat(a, &after) == 0 && sureKey(original, after) == sureKey(original, st)
        default:
            // Pipes, sockets, devices hold nothing of their own.
            return true
        }
    }

    /// Reads until `size` bytes or the end of the file: a share can give less at a time. -1: it can't be read.
    private static func fill(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ size: Int) -> Int {
        var got = 0
        while got < size {
            let n = read(fd, buffer + got, size - got)
            if n < 0 {
                if errno == EINTR { continue }
                return -1
            }
            if n == 0 { break }
            got += n
        }
        return got
    }

    /// Stops at the first item that can't go or that changed: `problem` says why.
    private func removeTree(_ path: String, _ st: stat, _ copy: String, _ sure: inout Set<Int>, _ removed: inout Int,
                            _ problem: inout String?) {
        guard mayGo(path, st, copy, &sure) else {
            problem = cancel?.isCancelled == true ? "the move was cancelled" : Self.why(path, in: root)
            return
        }
        if st.st_mode & S_IFMT == S_IFDIR {
            guard let names = Self.names(path) else {
                problem = Self.reason(path, errno)
                return
            }
            // A "._" file goes last: the system takes it away with the file it belongs to.
            for n in names.filter({ !$0.hasPrefix("._") }) + names.filter({ $0.hasPrefix("._") }) {
                let p = path + "/" + n
                var s = stat()
                if lstat(p, &s) != 0 { continue }
                removeTree(p, s, copy, &sure, &removed, &problem)
                if problem != nil { return }
            }
            // Refused (ENOTEMPTY) when something was added a moment ago: it stays.
            if rmdir(path) != 0, errno != ENOENT {
                problem = errno == ENOTEMPTY ? Self.why(path, in: root) : Self.reason(path, errno)
                return
            }
        } else if unlink(path) != 0, errno != ENOENT {
            problem = Self.reason(path, errno)
            return
        }
        removed += 1
    }

    private static func why(_ path: String, in root: String) -> String {
        path == root ? "it changed while it was copied"
            : "“\((path as NSString).lastPathComponent)” was added or changed while it was copied"
    }

    private static func reason(_ path: String, _ code: Int32) -> String {
        "“\((path as NSString).lastPathComponent)”: \(String(cString: strerror(code)))"
    }

    private static func key(_ path: String, _ st: stat) -> Int {
        var h = Hasher()
        h.combine(path)
        h.combine(st.st_mode & S_IFMT)
        // A folder's own date and size change as its items go.
        if st.st_mode & S_IFMT != S_IFDIR {
            h.combine(st.st_size)
            h.combine(st.st_mtimespec.tv_sec)
            h.combine(st.st_mtimespec.tv_nsec)
        }
        return h.finalize()
    }

    /// The same with the date of its last change of any kind, which no app can set back.
    private static func sureKey(_ path: String, _ st: stat) -> Int {
        var h = Hasher()
        h.combine(key(path, st))
        h.combine(st.st_ctimespec.tv_sec)
        h.combine(st.st_ctimespec.tv_nsec)
        return h.finalize()
    }

    /// Every item under `path`, itself first, links not followed, until `visit` says false.
    @discardableResult
    private static func walk(_ path: String, _ visit: (String, stat) -> Bool) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return true }
        guard visit(path, st) else { return false }
        guard st.st_mode & S_IFMT == S_IFDIR else { return true }
        for n in names(path) ?? [] where !walk(path + "/" + n, visit) { return false }
        return true
    }

    private static func names(_ folder: String) -> [String]? {
        try? CopyVerifier.names(folder)
    }
}
