import Darwin
import Foundation

/// The original of a move to another disk, as it was before it was copied: what may be removed once the copy is whole.
/// An app can save a file into the folder while Filee copies it, after its names were read. That file is in no copy, so
/// removing the folder would lose it (bug 34). Nothing goes when anything was added or changed meanwhile, and each item is
/// looked at once more right before it goes.
///
/// 1 number for each item (its path, kind, size and modification date hashed together), so a folder of 500,000 files
/// takes a few MB.
struct SourceSnapshot {
    let root: String
    private let items: Set<Int>

    /// Throws `cancelled` as soon as `cancel` is flipped: a large folder on a slow share takes a while to walk.
    init(_ root: String, cancel: CancelToken? = nil) throws {
        self.root = root
        var items: Set<Int> = []
        let whole = Self.walk(root) { path, st in
            if cancel?.isCancelled == true { return false }
            items.insert(Self.key(path, st))
            return true
        }
        if !whole { throw OperationError.cancelled }
        self.items = items
    }

    /// Removes the original. `willRemove` runs once it's known to be unchanged, before the first item goes.
    /// Throws `sourceKept` while the original is whole, `sourcePartlyKept` once a part of it is gone.
    func remove(willRemove: (() -> Void)? = nil) throws {
        let name = (root as NSString).lastPathComponent
        var changed: String?
        Self.walk(root) { path, st in
            if !known(path, st) { changed = path }
            return changed == nil
        }
        if let changed { throw OperationError.sourceKept(name, Self.why(changed, in: root)) }
        willRemove?()
        var removed = 0
        var problem: String?
        var st = stat()
        guard lstat(root, &st) == 0 else { return }
        removeTree(root, st, &removed, &problem)
        guard let problem else { return }
        throw removed == 0 ? OperationError.sourceKept(name, problem) : OperationError.sourcePartlyKept(name, problem)
    }

    /// Whether the item is as it was copied. Finder's view settings change on their own, and "._" files hold what the file
    /// beside them has in its attributes (on exFAT, FAT and SMB): neither is a reason to keep a folder.
    private func known(_ path: String, _ st: stat) -> Bool {
        let name = (path as NSString).lastPathComponent
        return items.contains(Self.key(path, st)) || name == ".DS_Store" || (name.hasPrefix("._") && path != root)
    }

    /// Stops at the first item that can't go or that changed: `problem` says why.
    private func removeTree(_ path: String, _ st: stat, _ removed: inout Int, _ problem: inout String?) {
        guard known(path, st) else {
            problem = Self.why(path, in: root)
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
                removeTree(p, s, &removed, &problem)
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
