import Foundation

/// Which transfers check their copy against the original before they count it as done (settings.json `verifyCopies`,
/// SPEC 5.9). Opt-in: verifying reads every byte twice more, once from each side.
public enum VerifyMode: String, CaseIterable, Codable, Sendable {
    /// No check: the copy is trusted as copyfile wrote it.
    case off
    /// Only where a check protects the original: a move to another disk (before the original is deleted) and a
    /// Replace (before the old item goes to the Trash).
    case moves
    /// Every copy as well.
    case all

    public var title: String {
        switch self {
        case .off: return "Off"
        case .moves: return "Moves and replaces"
        case .all: return "Every copy and move"
        }
    }

    /// Whether this transfer's item is checked. `crossVolumeMove`: a move that copies (a rename is never checked:
    /// no byte moves). `replacing`: the item replaces another.
    public func verifies(copy: Bool, crossVolumeMove: Bool, replacing: Bool) -> Bool {
        switch self {
        case .off: return false
        case .moves: return crossVolumeMove || replacing
        case .all: return copy || crossVolumeMove || replacing
        }
    }
}

/// Why a copy isn't the same as its original. `path` is relative to the copied item ("" is the item itself).
public enum VerifyError: Error, LocalizedError, Equatable {
    case cancelled
    /// A file's bytes differ.
    case contentDiffers(String)
    /// An item the original has is missing from the copy, or the copy has one the original doesn't.
    case missing(String)
    case extra(String)
    /// A file in one is a folder or a link in the other.
    case kindDiffers(String)
    case linkDiffers(String)
    /// The original changed while it was checked (it's being written to): no verdict.
    case changed(String)
    case unreadable(String, String)

    public var errorDescription: String? {
        func at(_ p: String) -> String { p.isEmpty ? "" : " (\(p))" }
        switch self {
        case .cancelled: return "Cancelled"
        case .contentDiffers(let p): return "The copy's bytes differ from the original\(at(p))"
        case .missing(let p): return "The copy is missing \(p.isEmpty ? "an item" : "“\(p)”")"
        case .extra(let p): return "The copy has “\(p)”, which the original doesn't"
        case .kindDiffers(let p): return "The copy has a different kind of item\(at(p))"
        case .linkDiffers(let p): return "A link in the copy points elsewhere\(at(p))"
        case .changed(let p): return "The original changed while it was checked\(at(p))"
        case .unreadable(let p, let why): return "Can't read\(at(p)): \(why)"
        }
    }
}

/// Checks a copy against its original (SPEC 5.9): the same tree of names, the same kind of item at each name, the same
/// link targets, and each file's bytes the same by checksum (FileeCore's streaming Checksum, so memory stays flat and
/// a file that changes mid-read gives no verdict rather than a wrong one). Metadata (dates, modes, extended attributes)
/// is not part of the verdict: some disks can't hold it (exFAT, SMB), and MetadataSnapshot reports it instead.
public enum CopyVerifier {
    /// Tests: runs after an original file is hashed, before its copy is (to save the original in between).
    nonisolated(unsafe) static var afterOriginalHashed: ((String) -> Void)?

    /// Throws the first difference. `progress` gets the bytes of the original checked so far.
    public static func verify(_ original: String, copy: String, algorithm: ChecksumAlgorithm = .sha256,
                              cancelled: @escaping () -> Bool = { false }, progress: ((Int64) -> Void)? = nil) throws {
        var checked: Int64 = 0
        try compare(original, copy, relative: "", algorithm: algorithm, cancelled: cancelled, checked: &checked, progress: progress)
    }

    private static func kind(_ path: String) -> mode_t? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return st.st_mode & S_IFMT
    }

    private static func compare(_ a: String, _ b: String, relative: String, algorithm: ChecksumAlgorithm,
                                cancelled: @escaping () -> Bool, checked: inout Int64, progress: ((Int64) -> Void)?) throws {
        if cancelled() { throw VerifyError.cancelled }
        guard let ka = kind(a) else { throw VerifyError.changed(relative) }
        guard let kb = kind(b) else { throw VerifyError.missing(relative) }
        guard ka == kb else { throw VerifyError.kindDiffers(relative) }
        switch ka {
        case S_IFREG:
            let base = checked
            var st = stat()
            guard lstat(a, &st) == 0 else { throw VerifyError.changed(relative) }
            let before = Checksum.Stamp(st)
            let da: String
            do {
                da = try Checksum.file(a, algorithm: algorithm, cancelled: cancelled, progress: { done, _ in progress?(base + done) })
            } catch let e as ChecksumError {
                throw map(e, relative)
            }
            afterOriginalHashed?(a)
            let db: String
            do {
                db = try Checksum.file(b, algorithm: algorithm, cancelled: cancelled)
            } catch ChecksumError.changed {
                // Something wrote to the copy while it was read: it can't be trusted either way.
                throw VerifyError.contentDiffers(relative)
            } catch let e as ChecksumError {
                throw map(e, relative)
            }
            guard da == db else { throw VerifyError.contentDiffers(relative) }
            // The original may have been saved while the copy was hashed: its digest would then be stale, and a move
            // would delete the newer original. The same file, unchanged since before its own read, or no verdict.
            guard lstat(a, &st) == 0, Checksum.Stamp(st) == before else { throw VerifyError.changed(relative) }
            checked = base + Int64(st.st_size)
            progress?(checked)
        case S_IFLNK:
            let fm = FileManager.default
            guard let ta = try? fm.destinationOfSymbolicLink(atPath: a) else { throw VerifyError.changed(relative) }
            guard let tb = try? fm.destinationOfSymbolicLink(atPath: b), ta == tb else { throw VerifyError.linkDiffers(relative) }
        case S_IFDIR:
            let na = try names(a, relative), nb = try names(b, relative)
            let sa = Set(na)
            // exFAT, FAT and SMB keep a file's extended attributes in a "._name" file beside it (AppleDouble):
            // one the original doesn't have belongs to an item it has, not to the copy's contents.
            let sb = Set(nb.filter { n in
                !(n.hasPrefix("._") && !sa.contains(n) && sa.contains(String(n.dropFirst(2))))
            })
            func join(_ n: String) -> String { relative.isEmpty ? n : relative + "/" + n }
            // Sorted, so the first difference reported is the same from run to run.
            if let m = sa.subtracting(sb).sorted().first { throw VerifyError.missing(join(m)) }
            if let x = sb.subtracting(sa).sorted().first { throw VerifyError.extra(join(x)) }
            for n in na.sorted() {
                try compare((a as NSString).appendingPathComponent(n), (b as NSString).appendingPathComponent(n),
                            relative: join(n), algorithm: algorithm, cancelled: cancelled, checked: &checked, progress: progress)
            }
        default:
            // Pipes, sockets, devices: the same kind is all a copy can match.
            break
        }
    }

    /// Every name in a folder, from readdir: FileManager's listing leaves out "._" names, which a copy can add.
    static func names(_ folder: String, _ relative: String = "") throws -> [String] {
        guard let dir = opendir(folder) else { throw VerifyError.unreadable(relative, String(cString: strerror(errno))) }
        defer { closedir(dir) }
        var out: [String] = []
        while let e = readdir(dir) {
            let name = withUnsafeBytes(of: e.pointee.d_name) { raw in
                String(decoding: raw.prefix(Int(e.pointee.d_namlen)), as: UTF8.self)
            }
            if name != ".", name != ".." { out.append(name) }
        }
        return out
    }

    private static func map(_ e: ChecksumError, _ relative: String) -> VerifyError {
        switch e {
        case .cancelled: return .cancelled
        case .changed: return .changed(relative)
        case .notAFile: return .kindDiffers(relative)
        case .unreadable(let why): return .unreadable(relative, why)
        }
    }
}

/// What a file system keeps about each item beside its bytes, for the metadata fidelity suite (roadmap item 35): a
/// copy should keep all of it on APFS, and the tests say what each other kind of disk loses.
public struct MetadataSnapshot: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public var kind: String
        /// Permission bits (07777).
        public var mode: Int
        /// BSD flags: hidden, locked (uchg).
        public var flags: UInt32
        /// Modification date, to the second (FAT and SMB round finer dates).
        public var modified: Int
        /// Extended attribute names and a checksum of each value (Finder tags, comments, quarantine, resource forks).
        public var xattrs: [String: String]
        /// The access control list as text, nil when there is none.
        public var acl: String?
        public var linkTarget: String?
    }

    /// Relative path -> item; "" is the top item.
    public var items: [String: Item]

    public init(_ path: String) {
        var items: [String: Item] = [:]
        Self.walk(path, relative: "", into: &items)
        self.items = items
    }

    /// Each difference as 1 line: "photo.jpg: xattr com.apple.metadata:_kMDItemUserTags missing". Empty when they match.
    public func differences(from copy: MetadataSnapshot) -> [String] {
        var out: [String] = []
        for key in Set(items.keys).union(copy.items.keys).sorted() {
            let name = key.isEmpty ? "(top)" : key
            guard let a = items[key] else { out.append("\(name): only in the copy"); continue }
            guard let b = copy.items[key] else { out.append("\(name): missing"); continue }
            if a.kind != b.kind { out.append("\(name): kind \(a.kind) -> \(b.kind)") }
            if a.mode != b.mode { out.append("\(name): mode \(String(a.mode, radix: 8)) -> \(String(b.mode, radix: 8))") }
            if a.flags != b.flags { out.append("\(name): flags \(a.flags) -> \(b.flags)") }
            // A link's own date isn't kept by every copy: compare the dates of what isn't a link.
            if a.kind != "link", a.modified != b.modified { out.append("\(name): modified \(a.modified) -> \(b.modified)") }
            for x in Set(a.xattrs.keys).union(b.xattrs.keys).sorted() where a.xattrs[x] != b.xattrs[x] {
                out.append("\(name): xattr \(x) \(b.xattrs[x] == nil ? "missing" : a.xattrs[x] == nil ? "added" : "differs")")
            }
            if a.acl != b.acl { out.append("\(name): ACL \(a.acl == nil ? "added" : b.acl == nil ? "missing" : "differs")") }
            if a.linkTarget != b.linkTarget { out.append("\(name): link target differs") }
        }
        return out
    }

    private static func walk(_ path: String, relative: String, into items: inout [String: Item]) {
        var st = stat()
        guard lstat(path, &st) == 0 else { return }
        let type = st.st_mode & S_IFMT
        let kind = type == S_IFDIR ? "folder" : type == S_IFLNK ? "link" : type == S_IFREG ? "file" : "other"
        items[relative] = Item(kind: kind, mode: Int(st.st_mode & 0o7777), flags: st.st_flags,
                               modified: st.st_mtimespec.tv_sec, xattrs: xattrs(path), acl: acl(path),
                               linkTarget: type == S_IFLNK ? try? FileManager.default.destinationOfSymbolicLink(atPath: path) : nil)
        guard type == S_IFDIR else { return }
        let names = (try? CopyVerifier.names(path)) ?? []
        let set = Set(names)
        // AppleDouble companions ("._name", exFAT and FAT) hold an item's attributes: listxattr already reads them.
        for n in names where !(n.hasPrefix("._") && set.contains(String(n.dropFirst(2)))) {
            walk((path as NSString).appendingPathComponent(n), relative: relative.isEmpty ? n : relative + "/" + n, into: &items)
        }
    }

    private static func xattrs(_ path: String) -> [String: String] {
        let size = listxattr(path, nil, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return [:] }
        var names = [CChar](repeating: 0, count: size)
        guard listxattr(path, &names, size, XATTR_NOFOLLOW) == size else { return [:] }
        var out: [String: String] = [:]
        for raw in names.split(separator: 0) {
            let name = String(decoding: raw.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let n = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard n >= 0 else { continue }
            var value = Data(count: n)
            let got = value.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, n, 0, XATTR_NOFOLLOW) }
            out[name] = got == n ? Checksum.data(value, algorithm: .sha256) : "unreadable"
        }
        return out
    }

    private static func acl(_ path: String) -> String? {
        guard let acl = acl_get_link_np(path, ACL_TYPE_EXTENDED) else { return nil }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        guard let text = acl_to_text(acl, nil) else { return nil }
        defer { acl_free(UnsafeMutableRawPointer(text)) }
        // Each entry names its user or group by UUID and name; the UUID is the same on the copy (same Mac).
        return String(cString: text)
    }
}
