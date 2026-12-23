import Darwin
import Foundation

/// Progress of a running operation. Sent on the operation's queue; the app hops to main.
public struct OperationProgress: Sendable {
    public var title: String
    public var currentName: String
    public var itemsDone: Int
    public var itemsTotal: Int
    public var bytesDone: Int64
    public var bytesTotal: Int64
    /// The item being copied or moved now, where it lands, and how much of it is done (0-1): a row fills with it.
    public var currentSource = ""
    public var currentTarget = ""
    public var currentFraction: Double = 0

    public init(title: String, currentName: String, itemsDone: Int, itemsTotal: Int, bytesDone: Int64, bytesTotal: Int64) {
        self.title = title
        self.currentName = currentName
        self.itemsDone = itemsDone
        self.itemsTotal = itemsTotal
        self.bytesDone = bytesDone
        self.bytesTotal = bytesTotal
    }

    public var fraction: Double {
        if bytesTotal > 0 { return min(1, Double(bytesDone) / Double(bytesTotal)) }
        return itemsTotal > 0 ? Double(itemsDone) / Double(itemsTotal) : 0
    }
}

/// What to do when the target name exists.
public enum ConflictChoice: String, Codable, Sendable {
    case replace, keepBoth, skip, stop
    /// Replace only when the item being copied is newer than the one already there, else Skip.
    case keepNewer
    /// Folders only: the copied folder's items go into the existing folder, each clash inside asked again.
    case merge

    /// The answer as it applies to 2 folders: Keep Newer merges them (newer items win inside).
    public var forFolders: ConflictChoice { self == .keepNewer ? .merge : self }
    /// The answer as it applies to anything but 2 folders: Merge keeps the newer item.
    public var forItems: ConflictChoice { self == .merge ? .keepNewer : self }
}

/// 1 name clash: the item being copied or moved, and the one already there (SPEC 5.8).
public struct Clash: Sendable, Equatable {
    public struct Side: Sendable, Equatable {
        public var path: String
        /// A real folder: not a package (an app, a bundle) and not a link to a folder.
        public var isFolder: Bool
        public var isPackage: Bool
        public var modified: Date?
        /// Bytes, for a file. Nil for a folder (sizing it could take long).
        public var size: Int64?
        /// Items inside, for a folder.
        public var itemCount: Int?

        public init(path: String, isFolder: Bool, isPackage: Bool = false, modified: Date?, size: Int64?, itemCount: Int? = nil) {
            self.path = path
            self.isFolder = isFolder
            self.isPackage = isPackage
            self.modified = modified
            self.size = size
            self.itemCount = itemCount
        }

        /// Whether `path` is a real folder: not a package and not a link. Cheaper than `read`: nothing is counted.
        static func isRealFolder(_ path: String) -> Bool {
            let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey])
            return v?.isDirectory == true && v?.isSymbolicLink != true && v?.isPackage != true
        }

        /// Reads the item at `path` without following a final symbolic link.
        public static func read(_ path: String) -> Side {
            let url = URL(fileURLWithPath: path)
            let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey,
                                                      .contentModificationDateKey, .fileSizeKey])
            let dir = v?.isDirectory == true && v?.isSymbolicLink != true
            let package = dir && v?.isPackage == true
            let folder = dir && !package
            var count: Int?
            if folder { count = (try? FileManager.default.contentsOfDirectory(atPath: path))?.filter { $0 != ".DS_Store" }.count }
            return Side(path: path, isFolder: folder, isPackage: package, modified: v?.contentModificationDate,
                        size: folder ? nil : v?.fileSize.map(Int64.init), itemCount: count)
        }
    }

    public var source: Side
    public var target: Side
    /// Clashes still to come among the transfer's own items (not counting those inside a merged folder).
    public var remaining: Int
    /// How many of the clashes still to come (inside a merge: beside this one) are 2 folders.
    public var remainingFolders: Int
    /// The clash is inside a folder being merged.
    public var insideMerge: Bool
    /// The item already there is on a volume without a Trash: Replace deletes it for good.
    public var deletesTarget = false

    public init(source: Side, target: Side, remaining: Int = 0, remainingFolders: Int = 0, insideMerge: Bool = false) {
        self.source = source
        self.target = target
        self.remaining = remaining
        self.remainingFolders = remainingFolders
        self.insideMerge = insideMerge
    }

    public static func read(source: String, target: String, remaining: Int = 0, remainingFolders: Int = 0,
                            insideMerge: Bool = false) -> Clash {
        Clash(source: .read(source), target: .read(target), remaining: remaining, remainingFolders: remainingFolders,
              insideMerge: insideMerge)
    }

    public var name: String { (target.path as NSString).lastPathComponent }
    /// Both are real folders: Merge is offered.
    public var bothFolders: Bool { source.isFolder && target.isFolder }

    /// What the answers do to folders, in words on the sheet: Merge for 2 folders, and the folders that a ticked
    /// "Do this for the other clashes" also answers. Nil when no folder is involved.
    public var folderNote: String? {
        if bothFolders {
            var note = "Merge adds this folder's items to the one there, which keeps its own, and asks about each clash inside."
            if !insideMerge, remaining > remainingFolders {
                note += " With the box ticked, it covers the other folders; files still ask."
            }
            return note
        }
        let n = remainingFolders
        guard n > 0 else { return nil }
        let which: String
        if !insideMerge, n >= remaining {
            which = n == 1 ? "The other clash is a folder" : "The other clashes are folders"
        } else {
            which = "\(n.formatted()) of the other clashes \(n == 1 ? "is a folder" : "are folders")"
        }
        return which + ". With the box ticked, Keep Newer merges \(n == 1 ? "it" : "them") (newer files win inside), and Replace swaps "
            + (n == 1 ? "the whole folder." : "each whole folder.")
    }

    /// Dates closer than this count as the same (FAT and SMB keep 2-second times).
    public static let sameTime: TimeInterval = 2

    /// true: the item being copied is newer; false: older; nil: the same time, or a date is missing.
    public var sourceIsNewer: Bool? {
        guard let s = source.modified, let t = target.modified else { return nil }
        let d = s.timeIntervalSince(t)
        if abs(d) < Self.sameTime { return nil }
        return d > 0
    }

    /// What Keep Newer does here: Replace when the copy is newer, else Skip.
    public var keepNewerResult: ConflictChoice { sourceIsNewer == true ? .replace : .skip }

    /// Whether `choice`, as it applies to this clash, takes away the item already there.
    public func replaces(_ choice: ConflictChoice) -> Bool {
        let c = bothFolders ? choice.forFolders : choice.forItems
        return (c == .keepNewer ? keepNewerResult : c) == .replace
    }
}

public enum OperationError: Error, LocalizedError {
    case cancelled
    case intoItself(String)
    case failed(String, String)
    /// The item's volume has no Trash (network shares): the UI offers to delete it.
    case noTrash(String)
    /// A Replace worked, but the old folder couldn't be deleted: it's still there under a hidden name.
    case oldItemKept(String, String)
    /// A move to another volume copied the item but couldn't remove the original.
    case sourceKept(String, String)
    /// The same, but part of the original went before something stopped it: the copy is the whole item, what's left isn't.
    case sourcePartlyKept(String, String)
    /// The copy didn't match its original (SPEC 5.9): the copy was removed, the original and any item it would
    /// have replaced stay as they were.
    case notVerified(String, String)

    /// The item is whole at its new place, only the original wasn't (all) removed.
    var copyIsWhole: Bool {
        switch self {
        case .sourceKept, .sourcePartlyKept: return true
        default: return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .cancelled: return "Cancelled"
        case .intoItself(let name): return "Can't copy \(name) into itself"
        case .failed(let name, let why): return "\(name): \(why)"
        case .noTrash(let name): return "\(name): this volume has no Trash"
        case .oldItemKept(let name, let aside): return "\(name) was replaced, but the old one couldn't be deleted: it's hidden beside it as \(aside)"
        case .sourceKept(let name, let why): return "\(name): copied, but the original couldn't be removed: \(why)"
        case .sourcePartlyKept(let name, let why): return "\(name): copied, but part of the original is still there: \(why)"
        case .notVerified(let name, let why): return "\(name): not verified. \(why), so Filee removed the copy and kept the original"
        }
    }
}

/// A token the UI flips to stop an operation between files (and inside a big copy).
public final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    public init() {}
    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }

    public func cancel() {
        lock.lock()
        flag = true
        lock.unlock()
    }
}

/// File system changes, each returning what undo needs. Every function is synchronous: callers run them
/// off the main thread. Paths are absolute.
public enum FileOps {
    static let fm = FileManager.default

    // MARK: Names

    /// "name 2.ext", "name 3.ext"... the first one free in `folder`. Folders: "name 2".
    public static func uniqueName(_ name: String, in folder: String, taken: Set<String> = []) -> String {
        func exists(_ n: String) -> Bool { taken.contains(n) || itemExists((folder as NSString).appendingPathComponent(n)) }
        if !exists(name) { return name }
        let ns = name as NSString
        var ext = ns.pathExtension
        var stem = ns.deletingPathExtension
        if stem.isEmpty || name.hasPrefix(".") && !name.dropFirst().contains(".") {
            stem = name
            ext = ""
        }
        // "report 2" -> "report 3", not "report 2 2". A number too large to count on from stays part of the name.
        var n = 2
        if let space = stem.lastIndex(of: " "), let k = Int(stem[stem.index(after: space)...]), k >= 2, k < Int.max / 2 {
            stem = String(stem[..<space])
            n = k + 1
        }
        while true {
            let candidate = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            if !exists(candidate) { return candidate }
            n += 1
        }
    }

    /// Something is at `path`: a broken link counts, `FileManager.fileExists` follows it and says no.
    public static func itemExists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    /// Nothing is at `path` for sure: a folder that can't be read now may still hold it.
    public static func isGone(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) != 0 && (errno == ENOENT || errno == ENOTDIR)
    }

    /// Whether both paths are 1 item: "abc" and "ABC" are on most Macs' disks, and 2 items on a case-sensitive one.
    static func sameItem(_ a: String, _ b: String) -> Bool {
        var sa = stat(), sb = stat()
        return lstat(a, &sa) == 0 && lstat(b, &sb) == 0 && sa.st_dev == sb.st_dev && sa.st_ino == sb.st_ino
    }

    /// A path as its disk compares names: "Photo" and "photo" are the same item unless the disk tells them apart.
    static func comparable(_ path: String) -> String {
        let folder = (path as NSString).deletingLastPathComponent
        return pathconf(folder, _PC_CASE_SENSITIVE) == 1 ? path : path.lowercased()
    }

    /// The paths without those inside another one of them: a folder takes its items along.
    public static func outermost(_ paths: [String]) -> [String] {
        let all = Set(paths)
        return paths.filter { p in
            var up = (p as NSString).deletingLastPathComponent
            while up.count > 1 {
                if all.contains(up) { return false }
                up = (up as NSString).deletingLastPathComponent
            }
            return true
        }
    }

    public static func sameVolume(_ a: String, _ b: String) -> Bool {
        var sa = stat(), sb = stat()
        guard lstat(a, &sa) == 0 else { return false }
        // The destination may not exist yet: use its folder.
        var target = b
        while lstat(target, &sb) != 0 {
            let up = (target as NSString).deletingLastPathComponent
            if up == target { return false }
            target = up
        }
        return sa.st_dev == sb.st_dev
    }

    // MARK: Size

    /// Bytes and files under the given paths (folders walked). Used for progress totals.
    public static func measure(_ paths: [String], cancel: CancelToken? = nil) -> (bytes: Int64, files: Int) {
        var bytes: Int64 = 0
        var files = 0
        for p in paths {
            var st = stat()
            guard lstat(p, &st) == 0 else { continue }
            if (st.st_mode & S_IFMT) == S_IFDIR {
                let t = DirectoryLister.totalSize(p) { cancel?.isCancelled ?? false }
                bytes += t.bytes
                files += t.files
            } else {
                bytes += Int64(st.st_size)
                files += 1
            }
        }
        return (bytes, files)
    }

    // MARK: Copy

    /// Copies 1 item (file or folder) to `destination` (full target path). Clones on APFS, else copies
    /// with progress. On failure or cancel, the partial target is removed (never an item that was already there).
    public static func copyItem(_ source: String, to destination: String, cancel: CancelToken? = nil,
                                progress: ((Int64) -> Void)? = nil) throws {
        if destination == source || destination.hasPrefix(source + "/") {
            throw OperationError.intoItself((source as NSString).lastPathComponent)
        }
        let box = CopyContext(cancel: cancel, progress: progress)
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        let ctx = Unmanaged.passUnretained(box).toOpaque()
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), ctx)
        let callback: copyfile_callback_t = { what, stage, state, _, _, ctx in
            guard let ctx else { return COPYFILE_CONTINUE }
            let box = Unmanaged<CopyContext>.fromOpaque(ctx).takeUnretainedValue()
            if box.cancel?.isCancelled == true { return COPYFILE_QUIT }
            if what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS {
                var copied: off_t = 0
                copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
                box.report(file: Int64(copied))
            } else if what == COPYFILE_RECURSE_FILE, stage == COPYFILE_FINISH {
                box.fileDone()
            } else if what == COPYFILE_RECURSE_ERROR || (stage == COPYFILE_ERR && what != COPYFILE_RECURSE_DIR_CLEANUP) {
                return COPYFILE_QUIT
            }
            return COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))

        var isDir: ObjCBool = false
        fm.fileExists(atPath: source, isDirectory: &isDir)
        var flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_NOFOLLOW_SRC | COPYFILE_EXCL)
        if isDir.boolValue { flags |= copyfile_flags_t(COPYFILE_RECURSIVE) }
        // Same volume: try a clone first (instant on APFS). copyfile falls back to a copy when it can't.
        if sameVolume(source, (destination as NSString).deletingLastPathComponent) { flags |= copyfile_flags_t(COPYFILE_CLONE) }

        // Something already at the target is never ours to remove: COPYFILE_EXCL refuses it (EEXIST),
        // and the cleanup below must not delete it.
        var st = stat()
        let existedBefore = lstat(destination, &st) == 0
        let rc = copyfile(source, destination, state, flags)
        let err = errno
        if rc != 0 || box.cancel?.isCancelled == true {
            if !existedBefore && !(rc != 0 && err == EEXIST) { try? fm.removeItem(atPath: destination) }
            if box.cancel?.isCancelled == true { throw OperationError.cancelled }
            throw OperationError.failed((source as NSString).lastPathComponent, String(cString: strerror(err)))
        }
        if isDir.boolValue, !keepFolderDates(source, destination, cancel: cancel) {
            // Cancelled during the dates pass (a big tree, a slow share): the copy is incomplete as far as the user
            // is concerned, so it goes like any cancelled copy, and a move never reaches its source.
            if !existedBefore { try? fm.removeItem(atPath: destination) }
            throw OperationError.cancelled
        }
        box.finish()
    }

    /// copyfile's recursive copy can leave a folder inside the copy with the date of the copy (a link written into
    /// it after its dates were set): the metadata fidelity tests caught it. Each folder gets its original's dates
    /// back, deepest first, so setting one doesn't move its parent's again.
    /// False when `cancel` was flipped part way.
    static func keepFolderDates(_ source: String, _ destination: String, cancel: CancelToken? = nil) -> Bool {
        if cancel?.isCancelled == true { return false }
        var st = stat()
        guard lstat(source, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { return true }
        for name in (try? CopyVerifier.names(source)) ?? [] {
            guard keepFolderDates((source as NSString).appendingPathComponent(name),
                                  (destination as NSString).appendingPathComponent(name), cancel: cancel) else { return false }
        }
        var times = [st.st_atimespec, st.st_mtimespec]
        _ = utimensat(AT_FDCWD, destination, &times, AT_SYMLINK_NOFOLLOW)
        return true
    }

    private final class CopyContext {
        let cancel: CancelToken?
        let progress: ((Int64) -> Void)?
        private var finished: Int64 = 0
        private var current: Int64 = 0
        init(cancel: CancelToken?, progress: ((Int64) -> Void)?) {
            self.cancel = cancel
            self.progress = progress
        }

        func report(file copied: Int64) {
            current = copied
            progress?(finished + current)
        }

        func fileDone() {
            finished += current
            current = 0
        }

        func finish() { progress?(finished + current) }
    }

    // MARK: Move, rename, trash, create

    /// Moves 1 item to `destination` (full target path). Same volume: a rename. Else copy, then delete.
    /// `willRemoveSource` runs once the copy to another volume is complete, before the original is removed
    /// (the transfer journal's boundary: SPEC 5.6). The original is never removed before its copy is whole.
    /// `verify` (SPEC 5.9) runs on a move to another volume once the copy is complete, before `willRemoveSource`:
    /// if it throws, the copy is removed and the original stays where it was.
    /// An original that changed while it was copied (a file added or saved) stays too: `sourceKept`.
    public static func moveItem(_ source: String, to destination: String, cancel: CancelToken? = nil,
                                progress: ((Int64) -> Void)? = nil, verify: ((String, String) throws -> Void)? = nil,
                                willRemoveSource: (() -> Void)? = nil) throws {
        if destination == source { return }
        if destination.hasPrefix(source + "/") { throw OperationError.intoItself((source as NSString).lastPathComponent) }
        if sameVolume(source, (destination as NSString).deletingLastPathComponent) {
            do {
                try fm.moveItem(atPath: source, toPath: destination)
            } catch {
                throw OperationError.failed((source as NSString).lastPathComponent, error.localizedDescription)
            }
            return
        }
        let before = try SourceSnapshot(source, cancel: cancel)
        try copyItem(source, to: destination, cancel: cancel, progress: progress)
        if let verify {
            do {
                try verify(source, destination)
            } catch {
                try? fm.removeItem(atPath: destination)
                throw error
            }
        }
        do {
            try before.remove(copy: destination, willRemove: willRemoveSource)
        } catch OperationError.cancelled {
            // The original is whole: the copy goes, as after any cancel.
            try? fm.removeItem(atPath: destination)
            throw OperationError.cancelled
        }
    }

    /// Renames in place. A change of case only ("abc" -> "ABC") works on case-insensitive volumes.
    public static func rename(_ path: String, to newName: String) throws -> String {
        let folder = (path as NSString).deletingLastPathComponent
        let target = (folder as NSString).appendingPathComponent(newName)
        if target == path { return path }
        // rename(2) replaces what's there without a word: only the item itself, under another case, may be there.
        if itemExists(target), target.lowercased() != path.lowercased() || !sameItem(path, target) {
            throw OperationError.failed(newName, "an item with this name already exists")
        }
        if Darwin.rename(path, target) != 0 {
            throw OperationError.failed((path as NSString).lastPathComponent, String(cString: strerror(errno)))
        }
        return target
    }

    /// Where a symbolic link leads, as a full path: a relative link ("../b.txt") starts from the link's own folder.
    /// Nil when `path` isn't a link. 1 step only: a link to a link gives the 2nd link.
    public static func linkTarget(_ path: String) -> String? {
        guard let raw = try? fm.destinationOfSymbolicLink(atPath: path) else { return nil }
        if raw.hasPrefix("/") { return raw }
        let full = ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(raw)
        guard raw.split(separator: "/").contains("..") else { return (full as NSString).standardizingPath }
        // ".." goes up from the real folder, which isn't the one in the path when a link is on the way.
        let name = (full as NSString).lastPathComponent
        if name != "..", let real = realpath((full as NSString).deletingLastPathComponent, nil) {
            defer { free(real) }
            return (String(cString: real) as NSString).appendingPathComponent(name)
        }
        return (full as NSString).standardizingPath
    }

    /// Whether the volume holding `folder` has a Trash: a network share often has none. Any other trouble finding it counts
    /// as having one, so a Replace fails there rather than delete.
    public static func hasTrash(_ folder: String) -> Bool {
        do {
            _ = try fm.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: URL(fileURLWithPath: folder), create: false)
            return true
        } catch CocoaError.featureUnsupported {
            // macOS says the same of a disk where nothing was ever moved to the Trash. Only trying tells them apart: an empty
            // hidden file of Filee's own goes there and is removed again.
            let probe = (folder as NSString).appendingPathComponent(".filee-trash-\(UUID().uuidString.prefix(8))")
            guard fm.createFile(atPath: probe, contents: nil) else { return true }
            do {
                let inTrash = try trash(probe)
                if !inTrash.isEmpty { try? fm.removeItem(atPath: inTrash) }
                return true
            } catch {
                try? fm.removeItem(atPath: probe)
                if case OperationError.noTrash = error { return false }
                return true
            }
        } catch {
            return true
        }
    }

    /// Puts `staged` in place of `target`, which is deleted for good. A file is replaced in 1 step; a folder is set aside
    /// under a hidden name first and comes back when the new item can't take its place.
    static func replaceForGood(_ target: String, with staged: String) throws {
        func isFolder(_ p: String) -> Bool {
            var sb = stat()
            return lstat(p, &sb) == 0 && sb.st_mode & S_IFMT == S_IFDIR
        }
        let name = (target as NSString).lastPathComponent
        func rename(_ from: String, _ to: String) throws {
            if Darwin.rename(from, to) != 0 { throw OperationError.failed(name, String(cString: strerror(errno))) }
        }
        guard isFolder(target) || isFolder(staged) else { return try rename(staged, target) }
        let aside = ((target as NSString).deletingLastPathComponent as NSString)
            .appendingPathComponent(".filee-old-\(UUID().uuidString.prefix(8))")
        try rename(target, aside)
        do {
            try rename(staged, target)
        } catch {
            _ = Darwin.rename(aside, target)
            throw error
        }
        do {
            try fm.removeItem(atPath: aside)
        } catch {
            throw OperationError.oldItemKept(name, (aside as NSString).lastPathComponent)
        }
    }

    /// Moves to the Trash. Returns the item's path in the Trash, for undo.
    @discardableResult
    public static func trash(_ path: String) throws -> String {
        var result: NSURL?
        do {
            try fm.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &result)
        } catch CocoaError.featureUnsupported {
            throw OperationError.noTrash((path as NSString).lastPathComponent)
        } catch {
            throw OperationError.failed((path as NSString).lastPathComponent, error.localizedDescription)
        }
        return result?.path ?? ""
    }

    /// Why Delete Immediately must refuse `path`, or nil when it may go: never "/", the home folder or a
    /// folder holding it, a volume's root, or a path that isn't absolute. A link is deleted, not what it points to.
    public static func deleteImmediatelyRefusal(_ path: String, home: String = NSHomeDirectory(),
                                                volumeRoots: [String] = []) -> String? {
        let p = (path as NSString).standardizingPath
        let name = (p as NSString).lastPathComponent
        guard p.hasPrefix("/"), p != "/" else { return "Filee never deletes the startup disk" }
        let h = (home as NSString).standardizingPath
        if p == h || h.hasPrefix(p + "/") { return "“\(name)” holds your home folder: Filee never deletes it" }
        if volumeRoots.map({ ($0 as NSString).standardizingPath }).contains(p) || p == "/Volumes" {
            return "“\(name)” is a volume: eject it instead"
        }
        return nil
    }

    /// Deletes for good, without the Trash. Only after the user confirmed it.
    public static func delete(_ path: String) throws {
        do {
            try fm.removeItem(atPath: path)
        } catch {
            throw OperationError.failed((path as NSString).lastPathComponent, error.localizedDescription)
        }
    }

    public static func newFolder(in folder: String, name: String = "untitled folder") throws -> String {
        let n = uniqueName(name, in: folder)
        let path = (folder as NSString).appendingPathComponent(n)
        do {
            try fm.createDirectory(atPath: path, withIntermediateDirectories: false)
        } catch {
            throw OperationError.failed(n, error.localizedDescription)
        }
        return path
    }

    /// A new folder with these items moved into it. 1 item that can't move doesn't hold up the others; when none can,
    /// there's no folder and it throws. An item inside another one goes with it; a name taken twice gets a number.
    /// `undo` takes it all back in 1 step, but never the only whole copy of an item (nil: nothing it could take back).
    /// `work`: progress and Cancel, for items on another disk.
    public static func newFolder(in folder: String, name: String, moving items: [String], work: StepWork? = nil) throws
        -> (path: String, moved: [UndoRecord.Pair], undo: UndoRecord?, errors: [String]) {
        let path = try newFolder(in: folder, name: name)
        var moved: [UndoRecord.Pair] = []
        // From another disk, with the original still there: whole, or only what's left of it (then the copy must stay).
        var copied: [String] = []
        var onlyCopies = false
        var errors: [Error] = []
        for p in outermost(items) {
            let target = (path as NSString).appendingPathComponent(uniqueName((p as NSString).lastPathComponent, in: path))
            do {
                if let work { try work.move(p, to: target) } else { try moveItem(p, to: target) }
                moved.append(.init(p, target))
            } catch {
                errors.append(error)
                if case OperationError.sourceKept = error { copied.append(target) }
                if case OperationError.sourcePartlyKept = error { onlyCopies = true }
                // Cancelled: what is in the folder already stays there, the rest where it was.
                if work?.isCancelled == true { break }
            }
        }
        if moved.isEmpty, copied.isEmpty, !onlyCopies, let first = errors.first {
            // Only if still empty.
            _ = rmdir(path)
            throw first
        }
        // Undone last first: the items go back, then the folder goes to the Trash with the copies whose originals are whole.
        var steps: [UndoRecord] = onlyCopies ? (copied.isEmpty ? [] : [.created(copied)]) : [.created([path])]
        if !moved.isEmpty { steps.append(.moved(moved)) }
        return (path, moved, steps.isEmpty ? nil : .group(steps), errors.map(\.localizedDescription))
    }

    public static func newFile(in folder: String, name: String = "untitled.txt") throws -> String {
        let n = uniqueName(name, in: folder)
        let path = (folder as NSString).appendingPathComponent(n)
        let blank = NewItems.blankContents(ext: (n as NSString).pathExtension)
        guard fm.createFile(atPath: path, contents: blank) else { throw OperationError.failed(n, "couldn't create the file") }
        return path
    }

    public static func copyTemplate(_ templateURL: URL, baseName: String, ext: String, in folder: String) throws -> String {
        try copyTemplate(templateURL.path, name: uniqueName("\(baseName).\(ext)", in: folder), in: folder)
    }
}
