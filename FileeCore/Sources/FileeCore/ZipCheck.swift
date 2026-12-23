import Foundation

/// 1 entry of a zip's central directory.
public struct ZipEntry: Equatable {
    public let name: String
    /// The name's bytes as stored: the safety checks read these, not the decoded name.
    public let rawName: [UInt8]
    public let flags: UInt16
    public let method: UInt16
    public let compressedSize: UInt64
    public let uncompressedSize: UInt64
    /// Where the entry's local header starts in the file (any bytes before the archive included).
    public let localHeaderOffset: UInt64
    public let externalAttributes: UInt32
    /// The high byte of "version made by": 3 is Unix, the only host that stores a file mode.
    public let madeByHost: UInt8

    public var isEncrypted: Bool { flags & 1 != 0 }
    public var isSymlink: Bool { madeByHost == 3 && (externalAttributes >> 16) & 0o170000 == 0o120000 }
}

/// Why Filee won't extract a zip (SPEC 5.3). Every check runs before `ditto` or `unzip` writes anything.
public enum ZipProblem: Error, LocalizedError, Equatable {
    case unreadable(String)
    /// Needs a password: the app hands the zip to Archive Utility, which asks for it.
    case encrypted
    /// An entry that would land outside the new folder: `..`, an absolute path, a NUL byte.
    case unsafePath(String)
    /// An entry under a symbolic link from the same zip, or one that replaces the link: it would be written
    /// wherever the link points.
    case throughLink(String)
    /// 2 entries share their compressed data: the trick behind non-recursive zip bombs.
    case overlapping
    case tooManyEntries(Int)
    /// The declared content doesn't fit in the volume's free space.
    case tooLarge(needed: UInt64, free: UInt64)
    /// Extraction wrote more than the zip declared: it lied about its sizes. Nothing is kept.
    case expandedPastDeclared(UInt64)

    public var errorDescription: String? {
        let size = { (n: UInt64) in Format.size(Int64(clamping: n)) }
        switch self {
        case .unreadable(let why): return "Not a readable zip: \(why)"
        case .encrypted: return "This zip needs a password"
        case .unsafePath(let name): return "Refused: “\(name)” would be extracted outside the folder"
        case .throughLink(let name): return "Refused: “\(name)” would be written through a link in the zip"
        case .overlapping: return "Refused: entries share their data (a zip bomb)"
        case .tooManyEntries(let n): return "Refused: \(n) entries, more than Filee extracts"
        case .tooLarge(let needed, let free): return "Needs \(size(needed)), only \(size(free)) free"
        case .expandedPastDeclared(let declared): return "Refused: it expanded past the \(size(declared)) it declares (a zip bomb)"
        }
    }
}

/// Reads a zip's central directory and refuses what would harm the Mac: path traversal, writes through
/// symbolic links, overlapping entries, content larger than the free space. No tool runs while it reads.
public enum ZipCheck {
    public static let maxEntries = 1_000_000
    /// A central directory larger than this isn't read (1 million entries take about 80 MB).
    static let maxDirectoryBytes: UInt64 = 256 << 20

    /// The zip's entries, in central-directory order.
    public static func entries(_ zip: String) throws -> [ZipEntry] {
        let data: Data
        do { data = try Data(contentsOf: URL(fileURLWithPath: zip), options: .alwaysMapped) }
        catch { throw ZipProblem.unreadable(error.localizedDescription) }
        return try entries(in: data)
    }

    static func entries(in data: Data) throws -> [ZipEntry] {
        let r = Reader(data)
        let size = UInt64(data.count)
        guard size >= 22 else { throw ZipProblem.unreadable("too short") }

        // End of central directory: the last 22 bytes, or earlier when the zip has a comment (≤ 65,535 bytes).
        var eocd: UInt64? = nil
        var pos = size - 22
        let lowest = size >= 22 + 65_535 ? size - 22 - 65_535 : 0
        while true {
            if r.u32(pos) == 0x0605_4b50, pos + 22 + UInt64(r.u16(pos + 20)) <= size { eocd = pos; break }
            if pos == lowest { break }
            pos -= 1
        }
        guard let end = eocd else { throw ZipProblem.unreadable("no central directory") }
        guard r.u16(end + 4) == 0, r.u16(end + 6) == 0 else { throw ZipProblem.unreadable("split across several files") }
        var count = UInt64(r.u16(end + 10))
        var dirSize = UInt64(r.u32(end + 12))
        var dirOffset = UInt64(r.u32(end + 16))
        var dirEnd = end

        // Zip64: the locator sits right before the end record and points to the 64-bit end record.
        if end >= 20, r.u32(end - 20) == 0x0706_4b50 {
            let at = r.u64(end - 12)
            // Bytes before the archive shift every offset: find the record from the locator's position too.
            let candidates = [at, end - 20 >= 56 ? end - 20 - 56 : at]
            if let rec = candidates.first(where: { size >= 56 && $0 <= size - 56 && r.u32($0) == 0x0606_4b50 }) {
                guard r.u32(rec + 16) == 0, r.u32(rec + 20) == 0 else { throw ZipProblem.unreadable("split across several files") }
                count = r.u64(rec + 32)
                dirSize = r.u64(rec + 40)
                dirOffset = r.u64(rec + 48)
                dirEnd = rec
            }
        }
        guard dirSize <= maxDirectoryBytes, dirSize <= dirEnd else { throw ZipProblem.unreadable("damaged central directory") }
        if count > UInt64(maxEntries) { throw ZipProblem.tooManyEntries(Int(clamping: count)) }
        // As unzip does: the directory ends where the end record starts, so bytes before the archive
        // (a self-extractor's stub) show as the difference with the stored offset.
        let dirStart = dirEnd - dirSize
        guard dirStart >= dirOffset else { throw ZipProblem.unreadable("damaged central directory") }
        let prefix = dirStart - dirOffset

        var out: [ZipEntry] = []
        var p = dirStart
        while p + 46 <= dirEnd, r.u32(p) == 0x0201_4b50 {
            if out.count >= maxEntries { throw ZipProblem.tooManyEntries(out.count + 1) }
            let madeBy = r.u16(p + 4), flags = r.u16(p + 8), method = r.u16(p + 10)
            var csize = UInt64(r.u32(p + 20)), usize = UInt64(r.u32(p + 24))
            let nameLen = UInt64(r.u16(p + 28)), extraLen = UInt64(r.u16(p + 30)), commentLen = UInt64(r.u16(p + 32))
            let external = r.u32(p + 38)
            var offset = UInt64(r.u32(p + 42))
            guard p + 46 + nameLen + extraLen + commentLen <= dirEnd else { throw ZipProblem.unreadable("damaged central directory") }
            let raw = r.bytes(p + 46, Int(nameLen))
            // Zip64 extra field: the 64-bit values, in this order, for each 32-bit field set to 0xFFFFFFFF.
            var e = p + 46 + nameLen
            let extraEnd = e + extraLen
            while e + 4 <= extraEnd {
                let id = r.u16(e), len = UInt64(r.u16(e + 2))
                if id == 0x0001 {
                    var v = e + 4
                    let stop = min(e + 4 + len, extraEnd)
                    if usize == 0xFFFF_FFFF, v + 8 <= stop { usize = r.u64(v); v += 8 }
                    if csize == 0xFFFF_FFFF, v + 8 <= stop { csize = r.u64(v); v += 8 }
                    if offset == 0xFFFF_FFFF, v + 8 <= stop { offset = r.u64(v); v += 8 }
                }
                e += 4 + len
            }
            let name = flags & 0x0800 != 0
                ? String(decoding: raw, as: UTF8.self)
                : (String(bytes: raw, encoding: .utf8) ?? String(bytes: raw, encoding: .isoLatin1) ?? "?")
            out.append(ZipEntry(name: name, rawName: raw, flags: flags, method: method, compressedSize: csize,
                                uncompressedSize: usize, localHeaderOffset: offset &+ prefix,
                                externalAttributes: external, madeByHost: UInt8(madeBy >> 8)))
            p += 46 + nameLen + extraLen + commentLen
        }
        try checkData(out, r, dirStart: dirStart)
        return out
    }

    /// Every entry's local header must be where the directory says, and no 2 entries may share bytes.
    static func checkData(_ entries: [ZipEntry], _ r: Reader, dirStart: UInt64) throws {
        let sorted = entries.sorted { $0.localHeaderOffset < $1.localHeaderOffset }
        var lastEnd: UInt64 = 0
        for (i, e) in sorted.enumerated() {
            let at = e.localHeaderOffset
            // Compared without adding to `at`: a damaged zip can say any 64-bit number.
            guard dirStart >= 30, at <= dirStart - 30, r.u32(at) == 0x0403_4b50 else { throw ZipProblem.unreadable("damaged entry “\(e.name)”") }
            if i > 0, at < lastEnd { throw ZipProblem.overlapping }
            let (end, overflow) = (at + 30 + UInt64(r.u16(at + 26)) + UInt64(r.u16(at + 28))).addingReportingOverflow(e.compressedSize)
            guard !overflow, end <= dirStart else { throw ZipProblem.unreadable("damaged entry “\(e.name)”") }
            lastEnd = end
        }
    }

    /// Refuses entries that would escape the new folder or write through a link. Order doesn't matter:
    /// a link that comes after the files under it is refused too.
    public static func checkPaths(_ entries: [ZipEntry]) throws {
        var links = Set<String>()
        var keys: [String: Int] = [:]
        var parts: [[String]] = []
        for e in entries {
            let raw = e.rawName
            if raw.contains(0) || raw.first == 0x2F || raw.first == 0x5C { throw ZipProblem.unsafePath(e.name) }
            // unzip and some writers treat a backslash as a separator: so does the check.
            let comps = raw.split(omittingEmptySubsequences: true, whereSeparator: { $0 == 0x2F || $0 == 0x5C })
                .map { String(decoding: $0, as: UTF8.self) }
                .filter { $0 != "." }
            if comps.contains("..") { throw ZipProblem.unsafePath(e.name) }
            let key = Self.key(comps)
            keys[key, default: 0] += 1
            if e.isSymlink { links.insert(key) }
            parts.append(comps)
        }
        if links.isEmpty { return }
        for (i, comps) in parts.enumerated() {
            let key = Self.key(comps)
            if links.contains(key), keys[key, default: 0] > 1 { throw ZipProblem.throughLink(entries[i].name) }
            for n in stride(from: comps.count - 1, to: 0, by: -1) where links.contains(Self.key(Array(comps[..<n]))) {
                throw ZipProblem.throughLink(entries[i].name)
            }
        }
    }

    /// APFS and HFS+ ignore case and Unicode normalization by default: so do the link checks.
    static func key(_ comps: [String]) -> String {
        comps.joined(separator: "/").precomposedStringWithCanonicalMapping.lowercased()
    }

    /// The declared size of everything in the zip.
    public static func declaredSize(_ entries: [ZipEntry]) -> UInt64 {
        entries.reduce(UInt64(0)) { total, e in
            let (sum, overflow) = total.addingReportingOverflow(e.uncompressedSize)
            return overflow ? .max : sum
        }
    }

    struct Reader {
        let data: Data
        init(_ data: Data) { self.data = data }
        func byte(_ at: UInt64) -> UInt64 {
            at < UInt64(data.count) ? UInt64(data[data.startIndex + Int(at)]) : 0
        }
        func u16(_ at: UInt64) -> UInt16 { UInt16(byte(at) | byte(at + 1) << 8) }
        func u32(_ at: UInt64) -> UInt32 { UInt32(UInt64(u16(at)) | UInt64(u16(at + 2)) << 16) }
        func u64(_ at: UInt64) -> UInt64 { UInt64(u32(at)) | UInt64(u32(at + 4)) << 32 }
        func bytes(_ at: UInt64, _ n: Int) -> [UInt8] {
            guard n > 0, at < UInt64(data.count) else { return [] }
            let start = data.startIndex + Int(at)
            return [UInt8](data[start..<min(start + n, data.endIndex)])
        }
    }
}
