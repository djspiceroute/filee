import CryptoKit
import Foundation

/// The hash functions Get Info offers (settings.json `infoChecksumAlgorithm`).
public enum ChecksumAlgorithm: String, CaseIterable, Codable, Sendable {
    case sha256, sha1, md5

    public var title: String {
        switch self {
        case .sha256: return "SHA-256"
        case .sha1: return "SHA-1"
        case .md5: return "MD5"
        }
    }

    /// Hex digits in a digest: 64, 40 or 32.
    public var hexLength: Int {
        switch self {
        case .sha256: return 64
        case .sha1: return 40
        case .md5: return 32
        }
    }

    /// The algorithm whose digest has this many hex digits.
    public static func forHexLength(_ n: Int) -> ChecksumAlgorithm? { allCases.first { $0.hexLength == n } }
}

public enum ChecksumError: Error, LocalizedError, Equatable {
    case cancelled
    /// Folders, links, devices: only regular files have a checksum.
    case notAFile
    case unreadable(String)
    /// The file's size, date or identity moved while it was read: the digest would describe no version of it.
    case changed

    public var errorDescription: String? {
        switch self {
        case .cancelled: return "Cancelled"
        case .notAFile: return "Only files have a checksum"
        case .unreadable(let why): return "Can't read the file: \(why)"
        case .changed: return "The file changed while it was read. Try again once it stops changing"
        }
    }
}

/// A streaming checksum service (SPEC 3, Get Info; reused by copy verification and duplicates later).
/// Reads in 1 MB chunks, so memory stays flat whatever the file's size; cancellable between chunks;
/// refuses a result when the file changed while it was read. Synchronous: callers run it off the main thread.
public enum Checksum {
    /// What identifies 1 version of a file: if any of these moves, the bytes may have too.
    public struct Stamp: Equatable {
        public var device: UInt64
        public var inode: UInt64
        public var size: Int64
        public var modified: timespec
        public var changed: timespec

        init(_ s: stat) {
            device = UInt64(bitPattern: Int64(s.st_dev))
            inode = UInt64(s.st_ino)
            size = Int64(s.st_size)
            modified = s.st_mtimespec
            changed = s.st_ctimespec
        }

        public static func == (a: Stamp, b: Stamp) -> Bool {
            a.device == b.device && a.inode == b.inode && a.size == b.size
                && a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec
                && a.changed.tv_sec == b.changed.tv_sec && a.changed.tv_nsec == b.changed.tv_nsec
        }
    }

    public static let chunkSize = 1 << 20

    /// The file's digest as lowercase hex. `progress` gets (bytes read, file size), at most every 0.1 s and once at the end.
    /// `afterChunk` runs after each chunk is hashed: tests use it to change the file mid-read.
    public static func file(_ path: String, algorithm: ChecksumAlgorithm, cancelled: () -> Bool = { false },
                            progress: ((Int64, Int64) -> Void)? = nil, afterChunk: ((Int) -> Void)? = nil) throws -> String {
        switch algorithm {
        case .sha256: return try stream(path, SHA256(), cancelled, progress, afterChunk)
        case .sha1: return try stream(path, Insecure.SHA1(), cancelled, progress, afterChunk)
        case .md5: return try stream(path, Insecure.MD5(), cancelled, progress, afterChunk)
        }
    }

    /// The digest of bytes in memory, as lowercase hex.
    public static func data(_ data: Data, algorithm: ChecksumAlgorithm) -> String {
        switch algorithm {
        case .sha256: return hex(SHA256.hash(data: data))
        case .sha1: return hex(Insecure.SHA1.hash(data: data))
        case .md5: return hex(Insecure.MD5.hash(data: data))
        }
    }

    private static func hex<D: Digest>(_ d: D) -> String { d.map { String(format: "%02x", $0) }.joined() }

    private static func stream<H: HashFunction>(_ path: String, _ start: H, _ cancelled: () -> Bool,
                                                 _ progress: ((Int64, Int64) -> Void)?, _ afterChunk: ((Int) -> Void)?) throws -> String {
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            if errno == ELOOP { throw ChecksumError.notAFile }
            throw ChecksumError.unreadable(String(cString: strerror(errno)))
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw ChecksumError.unreadable(String(cString: strerror(errno))) }
        guard st.st_mode & S_IFMT == S_IFREG else { throw ChecksumError.notAFile }
        let before = Stamp(st)
        // Read ahead in big runs, and keep the pages out of the cache: a checksum reads each byte once.
        _ = fcntl(fd, F_NOCACHE, 1)
        var hasher = start
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunkSize, alignment: 16)
        defer { buffer.deallocate() }
        var done: Int64 = 0
        var chunk = 0
        var lastReport = DispatchTime.now().uptimeNanoseconds
        while true {
            if cancelled() { throw ChecksumError.cancelled }
            let n = read(fd, buffer, chunkSize)
            if n < 0 {
                if errno == EINTR { continue }
                throw ChecksumError.unreadable(String(cString: strerror(errno)))
            }
            if n == 0 { break }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: n))
            done += Int64(n)
            chunk += 1
            afterChunk?(chunk)
            if let progress {
                let now = DispatchTime.now().uptimeNanoseconds
                if now - lastReport >= 100_000_000 {
                    lastReport = now
                    progress(done, before.size)
                }
            }
        }
        // The same file, unchanged: the open file and the path both, so a save that replaced it (rename over) counts too.
        var after = stat(), atPath = stat()
        guard fstat(fd, &after) == 0, Stamp(after) == before, done == before.size else { throw ChecksumError.changed }
        guard lstat(path, &atPath) == 0, Stamp(atPath) == before else { throw ChecksumError.changed }
        progress?(done, before.size)
        return hex(hasher.finalize())
    }

    /// The digest in pasted text: "9F2C…", "SHA256 (file) = 9f2c…" (BSD) or "9f2c…  file" (GNU). Nil if there is none.
    /// Lowercase hex, of a length 1 of the algorithms gives.
    public static func digest(inText text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 4096 else { return nil }
        var candidates: [Substring] = []
        if let eq = trimmed.range(of: " = ", options: .backwards) { candidates.append(trimmed[eq.upperBound...]) }
        candidates.append(contentsOf: trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "*" }))
        for c in candidates {
            let s = c.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ChecksumAlgorithm.forHexLength(s.count) != nil, s.allSatisfy(\.isHexDigit) { return s }
        }
        return nil
    }

    /// Whether pasted text holds this digest: nil when it holds no digest at all, or 1 of another algorithm's length.
    public static func matches(_ digest: String, clipboard: String) -> Bool? {
        guard let other = Self.digest(inText: clipboard), other.count == digest.count else { return nil }
        return other == digest.lowercased()
    }
}
