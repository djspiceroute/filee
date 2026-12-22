import Darwin
import Foundation

/// Lists a folder with getattrlistbulk(2): 100s of entries per system call, no stat per file.
/// Falls back to FileManager on file systems that don't support it.
public enum DirectoryLister {
    // sys/attr.h. Defined here because the large values don't import cleanly into Swift.
    private static let cmnReturnedAttrs: UInt32 = 0x8000_0000
    private static let cmnName: UInt32 = 0x0000_0001
    private static let cmnObjType: UInt32 = 0x0000_0008
    private static let cmnCrTime: UInt32 = 0x0000_0200
    private static let cmnModTime: UInt32 = 0x0000_0400
    private static let cmnFlags: UInt32 = 0x0004_0000
    private static let cmnAddedTime: UInt32 = 0x1000_0000
    private static let cmnError: UInt32 = 0x2000_0000
    private static let dirEntryCount: UInt32 = 0x0000_0002
    private static let fileTotalSize: UInt32 = 0x0000_0002
    private static let packInvalAttrs: UInt64 = 0x0000_0008

    private static let vReg: UInt32 = 1
    private static let vDir: UInt32 = 2
    private static let vLnk: UInt32 = 5
    private static let ufHidden: UInt32 = 0x0000_8000
    /// sys/stat.h SF_DATALESS: a File Provider or iCloud item whose contents are only in the cloud.
    static let sfDataless: UInt32 = 0x4000_0000

    /// Extensions of folders that macOS shows as 1 file. The listing checks only these, so it never asks
    /// Launch Services about every folder.
    public static let packageExtensions: Set<String> = [
        "app", "bundle", "framework", "plugin", "kext", "photoslibrary", "musiclibrary", "tvlibrary",
        "imovielibrary", "fcpbundle", "logicx", "band", "rtfd", "pages", "numbers", "key", "xcodeproj",
        "xcworkspace", "playground", "scptd", "wdgt", "prefpane", "qlgenerator", "mdimporter", "saver",
        "appex", "xpc", "nib", "storyboardc", "sparsebundle", "pkg", "mpkg",
        "aplibrary", "theater", "dsym", "xcarchive", "lrlibrary", "lrdata", "workflow", "action",
    ]

    /// `onBatch` gets the items as the file system hands them over (each once, on the calling thread), so a slow folder can
    /// show what has arrived. It returns false to stop: the listing then throws ECANCELED.
    public static func list(_ path: String, onBatch: (([FileItem]) -> Bool)? = nil) throws -> [FileItem] {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        do {
            return try bulk(fd: fd, parent: normalised(path), onBatch: onBatch)
        } catch let e as POSIXError where e.code == .ENOTSUP || e.code == .EINVAL {
            return try fallback(path, onBatch: onBatch)
        }
    }

    public static func normalised(_ path: String) -> String {
        var p = path
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }

    /// An absolute path without its ".", ".." and double slashes. Unlike NSString's standardizingPath it keeps "/private",
    /// so the answer is spelled as the folder it came from.
    public static func resolvingDots(_ path: String) -> String {
        var parts: [Substring] = []
        for p in path.split(separator: "/") where p != "." {
            if p == ".." { _ = parts.popLast() } else { parts.append(p) }
        }
        return "/" + parts.joined(separator: "/")
    }

    private static func bulk(fd: Int32, parent: String, onBatch: (([FileItem]) -> Bool)?) throws -> [FileItem] {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = cmnReturnedAttrs | cmnName | cmnError | cmnObjType | cmnCrTime | cmnModTime | cmnFlags | cmnAddedTime
        request.dirattr = dirEntryCount
        request.fileattr = fileTotalSize

        let bufferSize = 256 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
        defer { buffer.deallocate() }

        var items: [FileItem] = []
        while true {
            let count = getattrlistbulk(fd, &request, buffer, bufferSize, packInvalAttrs)
            if count < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            if count == 0 { break }
            let first = items.count
            var entry = buffer
            for _ in 0..<count {
                let length = Int(entry.loadUnaligned(as: UInt32.self))
                if let item = parse(entry + 4, parent: parent) { items.append(item) }
                entry += length
            }
            // Symlinks: 1 stat each to know if the target is a folder. Folders with a package extension: 1 check each.
            for i in first..<items.count {
                if items[i].kind == .symlink {
                    var st = stat()
                    if stat(items[i].path, &st) == 0 { items[i].targetIsDirectory = (st.st_mode & S_IFMT) == S_IFDIR }
                } else if items[i].kind == .directory, !items[i].ext.isEmpty {
                    items[i].isPackage = isPackage(items[i])
                }
            }
            if let onBatch, !onBatch(Array(items[first...])) { throw POSIXError(.ECANCELED) }
        }
        return items
    }

    private static func parse(_ start: UnsafeMutableRawPointer, parent: String) -> FileItem? {
        var p = start
        let returned = p.loadUnaligned(as: attribute_set_t.self)
        p += MemoryLayout<attribute_set_t>.size

        // Order: returned attributes, error, then the other common attributes by bit value,
        // then directory or file attributes. FSOPT_PACK_INVAL_ATTRS packs every requested common attribute.
        let error = p.loadUnaligned(as: UInt32.self)
        p += 4
        let nameRef = p.loadUnaligned(as: attrreference_t.self)
        let namePtr = (p + Int(nameRef.attr_dataoffset)).assumingMemoryBound(to: CChar.self)
        p += MemoryLayout<attrreference_t>.size
        guard returned.commonattr & cmnName != 0 else { return nil }
        let name = String(cString: namePtr)
        let objType = p.loadUnaligned(as: UInt32.self)
        p += 4
        let crtime = p.loadUnaligned(as: timespec.self)
        p += MemoryLayout<timespec>.size
        let modtime = p.loadUnaligned(as: timespec.self)
        p += MemoryLayout<timespec>.size
        let flags = p.loadUnaligned(as: UInt32.self)
        p += 4
        let addedtime = p.loadUnaligned(as: timespec.self)
        p += MemoryLayout<timespec>.size
        // Directory attributes are packed only for folders, file attributes only for the rest.
        var entryCount: UInt32 = 0
        var totalSize: Int64 = 0
        if objType == vDir {
            entryCount = p.loadUnaligned(as: UInt32.self)
        } else {
            totalSize = p.loadUnaligned(as: Int64.self)
        }

        if error != 0 {
            return FileItem(name: name, parent: parent, kind: .other, isHidden: name.hasPrefix("."))
        }
        let kind: FileItem.Kind
        switch objType {
        case vReg: kind = .file
        case vDir: kind = .directory
        case vLnk: kind = .symlink
        default: kind = .other
        }
        func seconds(_ t: timespec) -> Double { Double(t.tv_sec) + Double(t.tv_nsec) / 1e9 }
        let hasAdded = returned.commonattr & cmnAddedTime != 0
        return FileItem(
            name: name, parent: parent, kind: kind,
            isHidden: name.hasPrefix(".") || (returned.commonattr & cmnFlags != 0 && flags & ufHidden != 0),
            size: kind == .directory ? -1 : (returned.fileattr & fileTotalSize != 0 ? totalSize : 0),
            entryCount: kind == .directory && returned.dirattr & dirEntryCount != 0 ? Int(entryCount) : -1,
            created: returned.commonattr & cmnCrTime != 0 ? seconds(crtime) : 0,
            modified: returned.commonattr & cmnModTime != 0 ? seconds(modtime) : 0,
            added: hasAdded ? seconds(addedtime) : 0,
            isDataless: returned.commonattr & cmnFlags != 0 && flags & sfDataless != 0
        )
    }

    static func isPackage(_ item: FileItem) -> Bool {
        if packageExtensions.contains(item.ext) { return true }
        // Rare extensions: ask Launch Services once per folder with an extension.
        return (try? item.url.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
    }

    /// FileManager listing, for file systems without getattrlistbulk.
    static func fallback(_ path: String, onBatch: (([FileItem]) -> Bool)? = nil) throws -> [FileItem] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey, .isPackageKey, .totalFileSizeKey,
                                      .creationDateKey, .contentModificationDateKey, .addedToDirectoryDateKey]
        // An enumerator reads as it goes, so a slow folder shows what has arrived and can be left. It doesn't follow a link.
        var failed: Error?
        guard let urls = FileManager.default.enumerator(
            at: URL(fileURLWithPath: path).resolvingSymlinksInPath(), includingPropertiesForKeys: keys,
            options: .skipsSubdirectoryDescendants, errorHandler: { failed = $1; return false }
        ) else { throw POSIXError(.EIO) }
        let parent = normalised(path)
        var items: [FileItem] = []
        var sent = 0
        func send() throws {
            guard let onBatch, sent < items.count else { return }
            guard onBatch(Array(items[sent...])) else { throw POSIXError(.ECANCELED) }
            sent = items.count
        }
        for case let url as URL in urls {
            let v = try? url.resourceValues(forKeys: Set(keys))
            let isDir = v?.isDirectory ?? false
            let isLink = v?.isSymbolicLink ?? false
            var item = FileItem(
                name: url.lastPathComponent, parent: parent,
                kind: isLink ? .symlink : (isDir ? .directory : .file),
                isHidden: v?.isHidden ?? url.lastPathComponent.hasPrefix("."),
                isPackage: v?.isPackage ?? false,
                size: isDir ? -1 : Int64(v?.totalFileSize ?? 0),
                created: v?.creationDate?.timeIntervalSince1970 ?? 0,
                modified: v?.contentModificationDate?.timeIntervalSince1970 ?? 0,
                added: v?.addedToDirectoryDate?.timeIntervalSince1970 ?? 0
            )
            if isLink {
                var isDirTarget: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirTarget) { item.targetIsDirectory = isDirTarget.boolValue }
            }
            items.append(item)
            if items.count - sent >= 100 { try send() }
        }
        if let failed { throw failed }
        try send()
        return items
    }

    /// Total logical size of a folder, walking it with getattrlistbulk. `cancelled` is checked per folder.
    /// Doesn't follow symlinks or cross into packages' symlinks; does count package contents.
    public static func totalSize(_ path: String, cancelled: () -> Bool = { false }) -> (bytes: Int64, files: Int) {
        let u = usage(path, cancelled: cancelled)
        return (u.bytes, u.files)
    }

    public struct Usage: Equatable, Sendable {
        /// Logical size: the bytes in the files.
        public var bytes: Int64 = 0
        /// Size on disk: the blocks the files take.
        public var allocated: Int64 = 0
        public var files = 0
        /// Folders inside, not counting the folder itself.
        public var folders = 0
        public init() {}
    }

    static let fileAllocSize: UInt32 = 0x0000_0004

    /// 1 folder's own content for a size walk: the usage of its files (`folders` counts its direct sub-folders)
    /// and the names of those sub-folders. Symlinks count as files and are never followed.
    public struct FolderContent: Sendable {
        public var own = Usage()
        public var subfolders: [String] = []
    }

    /// Reads folders 1 at a time for size walks (`usage`, `SizeTree`): getattrlistbulk asks only for name, type and
    /// the 2 sizes, so it reads faster than `list`; FileManager where the file system lacks it.
    /// Holds a 256 KB buffer: make 1 per walk, on the walking thread.
    public final class FolderReader {
        private let bufferSize = 256 * 1024
        private let buffer: UnsafeMutableRawPointer
        private var request = attrlist()

        public init() {
            buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
            request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
            request.commonattr = cmnReturnedAttrs | cmnName | cmnError | cmnObjType
            request.fileattr = fileTotalSize | fileAllocSize
        }

        deinit { buffer.deallocate() }

        /// nil when the folder can't be opened (permissions, gone).
        public func read(_ dir: String) -> FolderContent? {
            let fd = open(dir, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            var content = FolderContent()
            while true {
                let count = getattrlistbulk(fd, &request, buffer, bufferSize, packInvalAttrs)
                if count < 0 { return fallback(dir) }
                if count == 0 { break }
                var entry = buffer
                for _ in 0..<count {
                    let length = Int(entry.loadUnaligned(as: UInt32.self))
                    var p = entry + 4
                    let returned = p.loadUnaligned(as: attribute_set_t.self)
                    p += MemoryLayout<attribute_set_t>.size
                    let error = p.loadUnaligned(as: UInt32.self)
                    p += 4
                    let nameRef = p.loadUnaligned(as: attrreference_t.self)
                    let namePtr = (p + Int(nameRef.attr_dataoffset)).assumingMemoryBound(to: CChar.self)
                    p += MemoryLayout<attrreference_t>.size
                    let objType = p.loadUnaligned(as: UInt32.self)
                    p += 4
                    entry += length
                    guard error == 0, returned.commonattr & cmnName != 0 else { continue }
                    if objType == vDir {
                        content.own.folders += 1
                        content.subfolders.append(String(cString: namePtr))
                        continue
                    }
                    content.own.files += 1
                    if returned.fileattr & fileTotalSize != 0 { content.own.bytes += max(0, p.loadUnaligned(as: Int64.self)) }
                    p += 8
                    if returned.fileattr & fileAllocSize != 0 { content.own.allocated += max(0, p.loadUnaligned(as: Int64.self)) }
                }
            }
            return content
        }

        /// FileManager for 1 folder, for file systems without getattrlistbulk.
        private func fallback(_ dir: String) -> FolderContent? {
            let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .totalFileSizeKey, .totalFileAllocatedSizeKey]
            guard let urls = try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: keys) else { return nil }
            var content = FolderContent()
            for url in urls {
                let v = try? url.resourceValues(forKeys: Set(keys))
                if v?.isDirectory == true, v?.isSymbolicLink != true {
                    content.own.folders += 1
                    content.subfolders.append(url.lastPathComponent)
                    continue
                }
                content.own.files += 1
                content.own.bytes += Int64(v?.totalFileSize ?? 0)
                content.own.allocated += Int64(v?.totalFileAllocatedSize ?? 0)
            }
            return content
        }
    }

    /// `parent + "/" + name`, with "/" as a parent.
    public static func join(_ parent: String, _ name: String) -> String {
        parent == "/" ? "/" + name : parent + "/" + name
    }

    /// Logical size, size on disk, files and folders of a folder tree (`FolderReader`, depth first).
    /// Doesn't follow symlinks. `cancelled` is checked per folder; `progress` gets the totals so far, at most 4 times a second.
    public static func usage(_ path: String, cancelled: () -> Bool = { false }, progress: ((Usage) -> Void)? = nil) -> Usage {
        var u = Usage()
        var reported = ProcessInfo.processInfo.systemUptime
        var stack = [normalised(path)]
        let reader = FolderReader()
        while let dir = stack.popLast() {
            if cancelled() { break }
            guard let c = reader.read(dir) else { continue }
            u.bytes += c.own.bytes
            u.allocated += c.own.allocated
            u.files += c.own.files
            u.folders += c.own.folders
            for name in c.subfolders { stack.append(join(dir, name)) }
            if let progress, ProcessInfo.processInfo.systemUptime - reported > 0.25 {
                reported = ProcessInfo.processInfo.systemUptime
                progress(u)
            }
        }
        return u
    }
}
