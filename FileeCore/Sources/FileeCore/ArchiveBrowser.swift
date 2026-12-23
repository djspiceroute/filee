import Foundation
import Darwin

/// A tab can stop an unpack without reporting cancellation as a damaged zip.
public final class ArchiveCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    public init() {}
    public var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }
    public func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }
    func check() throws {
        if isCancelled { throw CancellationError() }
    }
}

public struct ArchiveMount: Equatable, Sendable {
    public let root: String
    public let zip: String
    public let displayRoot: String
    public let sourceZip: String
}

/// The cache owns temporary writes. Its path index never asks the filesystem during drawing.
public final class ArchiveCache: @unchecked Sendable {
    public static let shared = ArchiveCache()
    public let sessionPath: String
    private let baseFolder: String
    private let condition = NSCondition()
    private var mounts: [ArchiveMount] = []
    private var openCopies: [ArchiveMount] = []
    private var activeCopies = 0
    private var copies: [Identity: ArchiveMount] = [:]
    private var pending: [Identity: ArchiveCancellation] = [:]
    private var closing = false
    private var sessionLock: Int32 = -1
    private var startupError: Error?

    private struct Identity: Hashable {
        let path: String
        let size: Int64
        let seconds: Int64
        let nanoseconds: Int64
        let inode: UInt64
        let device: Int32
    }

    private convenience init() {
        self.init(uncheckedBase: (NSTemporaryDirectory() as NSString).appendingPathComponent("filee-archives"))
    }

    private init(uncheckedBase: String) {
        let base = URL(fileURLWithPath: uncheckedBase)
        baseFolder = base.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(base.lastPathComponent).path
        sessionPath = (baseFolder as NSString).appendingPathComponent(UUID().uuidString)
        do { try startSession() } catch { startupError = error }
    }

    public convenience init(baseFolder: String) throws {
        self.init(uncheckedBase: baseFolder)
        if let error = startupError { throw error }
    }

    deinit { cleanUp() }

    private func startSession() throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: baseFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(baseFolder, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == getuid() else { throw fileError(baseFolder) }
        guard chmod(baseFolder, 0o700) == 0 else { throw fileError(baseFolder) }
        let gate = try lockBase()
        defer { _ = flock(gate, LOCK_UN); close(gate) }
        try fm.createDirectory(atPath: sessionPath, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        sessionLock = Darwin.open(sessionPath + "/lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard sessionLock >= 0, flock(sessionLock, LOCK_EX | LOCK_NB) == 0 else {
            if sessionLock >= 0 { close(sessionLock); sessionLock = -1 }
            try? ArchiveFiles.remove(sessionPath)
            throw fileError(sessionPath)
        }
    }

    private func lockBase() throws -> Int32 {
        let fd = Darwin.open(baseFolder + "/lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw fileError(baseFolder) }
        guard flock(fd, LOCK_EX) == 0 else { close(fd); throw fileError(baseFolder) }
        return fd
    }

    /// A changed zip gets its own snapshot, even while an older tab still uses the first one.
    public func open(_ zip: String, cancel: ArchiveCancellation = ArchiveCancellation(),
                     limits: Archive.Limits = .standard) throws -> ArchiveMount {
        if let error = startupError { throw error }
        try cancel.check()
        if leavesArchive(zip) {
            let name = (zip as NSString).lastPathComponent
            let archive = ((mount(for: zip)?.zip ?? "the archive") as NSString).lastPathComponent
            throw OperationError.failed("open", "“\(name)” is a link to somewhere outside \(archive)")
        }
        // The zip keeps the path it was opened by: Up must not jump from ~/Dropbox to the folder that link points to.
        let asked = (zip as NSString).standardizingPath
        let canonical = URL(fileURLWithPath: asked).resolvingSymlinksInPath().path
        var info = stat()
        guard lstat(canonical, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw ZipProblem.unreadable("not a file") }
        let identity = Identity(path: asked, size: info.st_size, seconds: Int64(info.st_mtimespec.tv_sec),
                                nanoseconds: Int64(info.st_mtimespec.tv_nsec), inode: UInt64(info.st_ino), device: info.st_dev)
        condition.lock()
        while pending[identity] != nil, !closing, !cancel.isCancelled {
            _ = condition.wait(until: Date(timeIntervalSinceNow: 0.05))
        }
        if closing || cancel.isCancelled { condition.unlock(); throw CancellationError() }
        if let found = copies[identity] { condition.unlock(); return found }
        pending[identity] = cancel
        condition.unlock()

        let stage = (sessionPath as NSString).appendingPathComponent(UUID().uuidString)
        let root = (stage as NSString).appendingPathComponent((asked as NSString).lastPathComponent)
        do {
            try FileManager.default.createDirectory(atPath: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try Archive.unpack(canonical, into: root, limits: limits, cancel: cancel, browsing: true)
            try cancel.check()
            let mount = ArchiveMount(root: root, zip: asked, displayRoot: displayPath(asked), sourceZip: sourceZip(asked) ?? asked)
            condition.lock()
            if closing || cancel.isCancelled {
                condition.unlock()
                throw CancellationError()
            }
            copies[identity] = mount
            mounts.append(mount)
            pending.removeValue(forKey: identity)
            condition.broadcast()
            condition.unlock()
            return mount
        } catch {
            try? ArchiveFiles.remove(stage)
            condition.lock()
            pending.removeValue(forKey: identity)
            condition.broadcast()
            condition.unlock()
            throw error
        }
    }

    public func mount(for path: String) -> ArchiveMount? {
        let key = Self.pathKey(path)
        guard Self.contains(Self.pathKey(sessionPath), key) else { return nil }
        condition.lock(); defer { condition.unlock() }
        var found: ArchiveMount?
        for mount in mounts where Self.contains(Self.pathKey(mount.root), key) {
            if mount.root.count > (found?.root.count ?? 0) { found = mount }
        }
        for copy in openCopies where Self.contains(Self.pathKey(copy.root), key) {
            if copy.root.count > (found?.root.count ?? 0) { found = copy }
        }
        return found
    }

    public func isInside(_ path: String) -> Bool { mount(for: path) != nil }

    /// Mutation guards resolve links; row lookups use the pure `isInside` instead.
    public func isInsideResolved(_ path: String) -> Bool {
        if isInside(path) { return true }
        condition.lock()
        let empty = mounts.isEmpty
        condition.unlock()
        if empty { return false }
        return isInside(URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
    }

    public func displayPath(_ path: String) -> String {
        guard let found = mount(for: path) else { return path }
        return found.displayRoot + String(Self.pathKey(path).dropFirst(Self.pathKey(found.root).count))
    }

    public func displayText(_ text: String) -> String {
        condition.lock()
        let known = (mounts + openCopies).sorted { $0.root.count > $1.root.count }
        condition.unlock()
        guard !known.isEmpty else { return text }
        var result = text
        for found in known {
            result = result.replacingOccurrences(of: found.root, with: found.displayRoot)
            let alias = Self.pathKey(found.root)
            if alias != found.root { result = result.replacingOccurrences(of: alias, with: found.displayRoot) }
            else if alias.hasPrefix("/var/") { result = result.replacingOccurrences(of: "/private" + alias, with: found.displayRoot) }
        }
        let session = Self.pathKey(sessionPath)
        return result.replacingOccurrences(of: "/private" + session, with: "archive cache")
            .replacingOccurrences(of: session, with: "archive cache")
    }

    public func realPath(forDisplay path: String) -> String {
        condition.lock(); defer { condition.unlock() }
        let key = Self.pathKey(path)
        guard let found = mounts.enumerated().filter({ Self.contains(Self.pathKey($0.element.displayRoot), key) }).max(by: {
            (Self.pathKey($0.element.displayRoot).count, $0.offset) < (Self.pathKey($1.element.displayRoot).count, $1.offset)
        })?.element else { return path }
        return found.root + String(key.dropFirst(Self.pathKey(found.displayRoot).count))
    }

    /// The folder a crumb of `path` stands for. It stays in the copy `path` shows, even when the zip changed since and
    /// a newer copy of it is open too.
    public func realPath(forDisplay shown: String, from path: String) -> String {
        var current = path
        while let found = mount(for: current) {
            if Self.contains(found.displayRoot, shown) { return found.root + String(shown.dropFirst(found.displayRoot.count)) }
            current = found.zip
        }
        return shown
    }

    public func sourceZip(_ path: String) -> String? { mount(for: path)?.sourceZip }

    public func parentOfTop(_ path: String) -> String? {
        guard let found = mount(for: path), Self.pathKey(path) == Self.pathKey(found.root) else { return nil }
        return (found.zip as NSString).deletingLastPathComponent
    }

    public func leavesArchive(_ path: String) -> Bool {
        guard let found = mount(for: path) else { return false }
        guard let resolved = ArchiveFiles.followed(path) else { return true }
        return !Self.contains(Self.pathKey(found.root), Self.pathKey(resolved))
    }

    /// Saved navigation returns to the real folder, never a session's temporary pathname.
    public func persistentPath(_ path: String) -> String {
        guard let zip = sourceZip(path) else { return path }
        return (zip as NSString).deletingLastPathComponent
    }

    /// External editors get their own locked copy, so a save cannot silently alter a browsed snapshot.
    public func copyForOpening(_ path: String) throws -> String {
        guard let found = mount(for: path) else { return path }
        condition.lock()
        if closing { condition.unlock(); throw CancellationError() }
        activeCopies += 1
        condition.unlock()
        defer {
            condition.lock()
            activeCopies -= 1
            condition.broadcast()
            condition.unlock()
        }
        if leavesArchive(path) { throw OperationError.failed("open", "“\((path as NSString).lastPathComponent)” is a link to somewhere outside \((found.zip as NSString).lastPathComponent)") }
        let source = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        var info = stat()
        guard lstat(source, &info) == 0 else { throw fileError(source) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw OperationError.failed("open", "Extract it first to open it") }
        let stage = sessionPath + "/" + UUID().uuidString + "-open"
        let target = (stage as NSString).appendingPathComponent((path as NSString).lastPathComponent)
        do {
            try FileManager.default.createDirectory(atPath: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try FileOps.copyItem(source, to: target)
            _ = try ArchiveFiles.prepare(target, quarantine: ArchiveFiles.quarantine(source), browsing: true, cancel: ArchiveCancellation())
            guard chmod(target, (info.st_mode & 0o777) & ~0o222) == 0 else { throw fileError(target) }
            let copy = ArchiveMount(root: target, zip: found.zip, displayRoot: displayPath(path), sourceZip: found.sourceZip)
            condition.lock()
            openCopies.append(copy)
            condition.unlock()
            return target
        } catch { try? ArchiveFiles.remove(stage); throw error }
    }

    /// The base lock closes the gap between creating a session and holding its own lock.
    public func removeOldSessions() {
        guard startupError == nil, let gate = try? lockBase() else { return }
        defer { _ = flock(gate, LOCK_UN); close(gate) }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: baseFolder)) ?? [] {
            guard UUID(uuidString: name) != nil else { continue }
            let path = (baseFolder as NSString).appendingPathComponent(name)
            guard path != sessionPath else { continue }
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else { continue }
            guard lchflags(path, 0) == 0, chmod(path, 0o700) == 0 else { continue }
            let fd = Darwin.open(path + "/lock", O_RDWR | O_NOFOLLOW | O_CLOEXEC)
            if fd >= 0 {
                if flock(fd, LOCK_EX | LOCK_NB) == 0 { try? ArchiveFiles.remove(path) }
                close(fd)
            } else if errno == ENOENT { try? ArchiveFiles.remove(path) }
        }
    }

    public func cleanUp() {
        condition.lock()
        closing = true
        pending.values.forEach { $0.cancel() }
        while !pending.isEmpty || activeCopies > 0 { condition.wait() }
        mounts.removeAll()
        openCopies.removeAll()
        copies.removeAll()
        let fd = sessionLock
        sessionLock = -1
        condition.unlock()
        if fd >= 0 {
            if let gate = try? lockBase() {
                defer { _ = flock(gate, LOCK_UN); close(gate) }
                try? ArchiveFiles.remove(sessionPath)
            }
            close(fd)
        }
    }

    private static func contains(_ root: String, _ path: String) -> Bool { path == root || path.hasPrefix(root + "/") }
    private static func pathKey(_ path: String) -> String {
        // NSTemporaryDirectory and FSEvents use these two spellings for the same system folder.
        path.hasPrefix("/private/var/") ? String(path.dropFirst(8)) : path
    }
}

/// Unknown commands are refused until explicitly reviewed for read-only browsing.
public enum ArchiveRules {
    public static let allowed: Set<String> = [
        "open", "openArchive", "openWith", "up", "selectLast", "back", "forward", "switchPane", "editPath", "showInFolder", "palette", "go",
        "focusFavourites", "focusVolumes", "syncPanes", "parentInOtherPane", "openInNewTab", "openInOtherPane", "swapPanes",
        "singlePane", "dualPane", "toggleDualPane", "equalPanes", "viewThumbnails", "viewColumns", "viewList", "viewSizes",
        "toggleSidebar", "toggleToolbar", "toggleToolbarLabels", "customizeToolbar", "togglePreview", "togglePreviewTechnical", "togglePathBar",
        "toggleTransfers", "transferHistory", "manageWorkspaces", "openWorkspace", "pauseAllTransfers", "resumeAllTransfers",
        "sort", "thenSort", "sortReset", "sortUseAsDefault", "groupBy", "collapseGroups", "expandGroups", "typeFilter", "toggleTheme", "systemTheme",
        "newTab", "closeTab", "nextTab", "previousTab", "toggleHidden", "reload", "focusFilter", "toggleFilter", "zoomIn", "zoomOut", "zoomReset",
        "quickLook", "info", "folderSizes", "expand", "collapse", "expandAll", "collapseAll", "copy", "copyToOther", "moveToOther",
        "share", "connectServer", "extract", "copyPath", "copyTildePath", "copyName", "copyMarkdownLink", "selectAll", "selectPattern", "invertSelection",
        "comparePanes", "compareSelectDifferences", "nextDifference", "previousDifference", "compareDifferencesOnly", "stackAdd", "stackClear", "cancelCut", "cancelOperation",
        // These act on other things than the archive, or check their own paths (Undo, a favourite).
        "undo", "redo", "saveWorkspace", "updateWorkspace", "templatesFolder", "emptyTrash",
        "openSettings", "editSettingsFile", "keyboardShortcuts", "openKeybindings", "customActions", "openActions", "showMemory", "newWindow"
    ]

    public static func allows(_ command: String) -> Bool { allowed.contains(command) }
    public static func refusal(_ path: String) -> String {
        let cache = ArchiveCache.shared
        let zip = cache.mount(for: path)?.zip
            ?? cache.mount(for: URL(fileURLWithPath: path).resolvingSymlinksInPath().path)?.zip
            ?? path
        return "\((zip as NSString).lastPathComponent) is read-only here. Extract All to change it."
    }
}

private func fileError(_ path: String) -> NSError {
    NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: path])
}

/// Walk with lstat: neither cleanup nor quarantine may write through an archive's links.
enum ArchiveFiles {
    static func quarantine(_ path: String) throws -> Data? {
        let size = getxattr(path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW)
        if size < 0 {
            if errno == ENOATTR { return nil }
            throw fileError(path)
        }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(path, "com.apple.quarantine", $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
        guard read == size else { throw fileError(path) }
        return data
    }

    static func prepare(_ path: String, quarantine: Data?, browsing: Bool, cancel: ArchiveCancellation) throws -> UInt64 {
        try cancel.check()
        var info = stat()
        guard lstat(path, &info) == 0 else { throw fileError(path) }
        let kind = info.st_mode & S_IFMT
        let link = kind == S_IFLNK
        let original = info.st_mode & 0o7777
        // Only what needs changing: a share or an exFAT disk can refuse both calls, and extracting there must still work.
        let writable = original | (kind == S_IFDIR ? 0o700 : 0o600)
        let locks = info.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND)
        if locks != 0 {
            guard lchflags(path, info.st_flags & ~locks) == 0 else { throw fileError(path) }
        }
        if !link, writable != original {
            guard chmod(path, writable) == 0 else { throw fileError(path) }
        }
        if let value = quarantine {
            let result = value.withUnsafeBytes { setxattr(path, "com.apple.quarantine", $0.baseAddress, value.count, 0, XATTR_NOFOLLOW) }
            guard result == 0 else { throw fileError(path) }
        }
        var size: UInt64 = kind == S_IFREG ? UInt64(max(0, info.st_size)) : 0
        if kind == S_IFDIR {
            for name in try FileManager.default.contentsOfDirectory(atPath: path) {
                let child = try prepare((path as NSString).appendingPathComponent(name), quarantine: quarantine, browsing: browsing, cancel: cancel)
                let (sum, overflow) = size.addingReportingOverflow(child)
                size = overflow ? .max : sum
            }
        }
        if !link, !browsing, writable != original {
            guard chmod(path, original) == 0 else { throw fileError(path) }
        }
        if !browsing, locks != 0 {
            guard lchflags(path, info.st_flags) == 0 else { throw fileError(path) }
        }
        return size
    }

    /// Where a path ends once its links are followed, also when that place doesn't exist: Foundation leaves such a link
    /// as it is, which made it look as if it stayed in the archive. Nil for links that go round in circles.
    static func followed(_ path: String) -> String? {
        var left = Array(path.split(separator: "/").map(String.init).reversed())
        var at: [String] = []
        var links = 0
        while let part = left.popLast() {
            if part == "." { continue }
            if part == ".." { _ = at.popLast(); continue }
            let here = "/" + (at + [part]).joined(separator: "/")
            var info = stat()
            guard lstat(here, &info) == 0, info.st_mode & S_IFMT == S_IFLNK else { at.append(part); continue }
            links += 1
            guard links <= 40, let target = try? FileManager.default.destinationOfSymbolicLink(atPath: here) else { return nil }
            if target.hasPrefix("/") { at = [] }
            left += target.split(separator: "/").map(String.init).reversed()
        }
        return "/" + at.joined(separator: "/")
    }

    /// Unlocks a folder for its owner, so it can be moved or emptied. Returns what it was, for `restore`.
    static func unlock(_ path: String) throws -> (mode: mode_t, locks: UInt32) {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw fileError(path) }
        let mode = info.st_mode & 0o7777, locks = info.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND)
        if locks != 0, lchflags(path, info.st_flags & ~locks) != 0 { throw fileError(path) }
        if mode & 0o700 != 0o700, chmod(path, mode | 0o700) != 0 { throw fileError(path) }
        return (mode, locks)
    }

    static func restore(_ path: String, _ was: (mode: mode_t, locks: UInt32)) throws {
        if was.mode & 0o700 != 0o700, chmod(path, was.mode) != 0 { throw fileError(path) }
        guard was.locks != 0 else { return }
        var info = stat()
        guard lstat(path, &info) == 0, lchflags(path, info.st_flags | was.locks) == 0 else { throw fileError(path) }
    }

    static func remove(_ path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            if errno == ENOENT { return }
            throw fileError(path)
        }
        let kind = info.st_mode & S_IFMT
        _ = lchflags(path, 0)
        if kind == S_IFDIR {
            guard chmod(path, 0o700) == 0 else { throw fileError(path) }
            for name in try FileManager.default.contentsOfDirectory(atPath: path) {
                try remove((path as NSString).appendingPathComponent(name))
            }
            guard rmdir(path) == 0 else { throw fileError(path) }
        } else {
            guard unlink(path) == 0 else { throw fileError(path) }
        }
    }
}
