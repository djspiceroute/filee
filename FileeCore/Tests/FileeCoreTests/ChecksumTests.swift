import XCTest
@testable import FileeCore

/// The streaming checksum service and Get Info's permission edits (roadmap R3).
final class ChecksumTests: XCTestCase {
    var root: String!
    let fm = FileManager.default

    override func setUpWithError() throws {
        root = (NSTemporaryDirectory() as NSString).appendingPathComponent("filee-checksum-\(UUID().uuidString)")
        try fm.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(atPath: root)
    }

    func path(_ rel: String) -> String { (root as NSString).appendingPathComponent(rel) }

    func write(_ rel: String, _ data: Data) -> String {
        let p = path(rel)
        fm.createFile(atPath: p, contents: data)
        return p
    }

    /// Bytes that differ from chunk to chunk, so a skipped or repeated chunk changes the digest.
    func bytes(_ n: Int) -> Data {
        var d = Data(count: n)
        d.withUnsafeMutableBytes { raw in
            var x: UInt32 = 2_463_534_242
            for i in 0..<n {
                x ^= x << 13
                x ^= x >> 17
                x ^= x << 5
                raw[i] = UInt8(truncatingIfNeeded: x)
            }
        }
        return d
    }

    // MARK: Digests

    func testKnownDigests() throws {
        let p = write("abc.txt", Data("abc".utf8))
        XCTAssertEqual(try Checksum.file(p, algorithm: .sha256), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(try Checksum.file(p, algorithm: .sha1), "a9993e364706816aba3e25717850c26c9cd0d89d")
        XCTAssertEqual(try Checksum.file(p, algorithm: .md5), "900150983cd24fb0d6963f7d28e17f72")
        let empty = write("empty", Data())
        XCTAssertEqual(try Checksum.file(empty, algorithm: .sha256), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(try Checksum.file(empty, algorithm: .md5), "d41d8cd98f00b204e9800998ecf8427e")
    }

    func testStreamingMatchesWholeFileAcrossChunks() throws {
        // 3.5 chunks: a partial last chunk, and chunk boundaries inside the data.
        let data = bytes(Checksum.chunkSize * 3 + Checksum.chunkSize / 2)
        let p = write("big.bin", data)
        var reports: [(Int64, Int64)] = []
        for a in ChecksumAlgorithm.allCases {
            let streamed = try Checksum.file(p, algorithm: a, progress: { reports.append(($0, $1)) })
            XCTAssertEqual(streamed, Checksum.data(data, algorithm: a), a.title)
            XCTAssertEqual(streamed.count, a.hexLength)
        }
        // The last report is the whole file.
        XCTAssertEqual(reports.last?.0, Int64(data.count))
        XCTAssertEqual(reports.last?.1, Int64(data.count))
    }

    func testCancelStopsBetweenChunks() throws {
        let p = write("big.bin", bytes(Checksum.chunkSize * 3))
        let token = CancelToken()
        var chunks = 0
        XCTAssertThrowsError(try Checksum.file(p, algorithm: .sha256, cancelled: { token.isCancelled }, afterChunk: {
            chunks = $0
            token.cancel()
        })) { XCTAssertEqual($0 as? ChecksumError, .cancelled) }
        XCTAssertEqual(chunks, 1, "stops right after the chunk in which it was cancelled")
    }

    func testFileGrowingMidReadGivesNoDigest() throws {
        let p = write("growing.log", bytes(Checksum.chunkSize * 2))
        XCTAssertThrowsError(try Checksum.file(p, algorithm: .sha256, afterChunk: { n in
            guard n == 1, let h = FileHandle(forWritingAtPath: p) else { return }
            h.seekToEndOfFile()
            h.write(Data("more".utf8))
            h.closeFile()
        })) { XCTAssertEqual($0 as? ChecksumError, .changed) }
    }

    func testFileRewrittenInPlaceMidReadGivesNoDigest() throws {
        // Same size, new bytes: the modification date gives it away.
        let p = write("doc.bin", bytes(Checksum.chunkSize * 2))
        let old = Date(timeIntervalSince1970: 1_000_000_000)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: p)
        XCTAssertThrowsError(try Checksum.file(p, algorithm: .sha1, afterChunk: { n in
            guard n == 1, let h = FileHandle(forWritingAtPath: p) else { return }
            h.write(Data(repeating: 0, count: 16))
            h.closeFile()
        })) { XCTAssertEqual($0 as? ChecksumError, .changed) }
    }

    func testFileReplacedBySaveMidReadGivesNoDigest() throws {
        // An editor's save: a new file renamed over the old one. The open file is unchanged, the path is not.
        let p = write("doc.txt", bytes(Checksum.chunkSize * 2))
        let other = write("doc.txt.tmp", bytes(Checksum.chunkSize * 2 + 7))
        XCTAssertThrowsError(try Checksum.file(p, algorithm: .md5, afterChunk: { n in
            guard n == 1 else { return }
            _ = rename(other, p)
        })) { XCTAssertEqual($0 as? ChecksumError, .changed) }
    }

    func testOnlyRegularFiles() throws {
        try fm.createDirectory(atPath: path("folder"), withIntermediateDirectories: true)
        XCTAssertThrowsError(try Checksum.file(path("folder"), algorithm: .sha256)) { XCTAssertEqual($0 as? ChecksumError, .notAFile) }
        let target = write("target.txt", Data("abc".utf8))
        try fm.createSymbolicLink(atPath: path("link"), withDestinationPath: target)
        XCTAssertThrowsError(try Checksum.file(path("link"), algorithm: .sha256)) { XCTAssertEqual($0 as? ChecksumError, .notAFile) }
        XCTAssertThrowsError(try Checksum.file(path("missing"), algorithm: .sha256)) {
            guard case .unreadable(_)? = $0 as? ChecksumError else { return XCTFail("\($0)") }
        }
    }

    // MARK: The clipboard

    func testDigestInPastedText() {
        let d = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        XCTAssertEqual(Checksum.digest(inText: d), d)
        XCTAssertEqual(Checksum.digest(inText: "  \(d.uppercased())\n"), d)
        XCTAssertEqual(Checksum.digest(inText: "SHA256 (Brand guide.pdf) = \(d)"), d, "BSD shasum -a 256 --tag")
        XCTAssertEqual(Checksum.digest(inText: "\(d)  Brand guide.pdf"), d, "GNU sha256sum")
        XCTAssertEqual(Checksum.digest(inText: "\(d) *file.bin"), d, "binary mode marker")
        XCTAssertEqual(Checksum.digest(inText: "MD5 (a) = 900150983cd24fb0d6963f7d28e17f72"), "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertNil(Checksum.digest(inText: ""))
        XCTAssertNil(Checksum.digest(inText: "/Users/dj/Projects/report.pdf"))
        XCTAssertNil(Checksum.digest(inText: String(d.dropLast())), "63 digits is no algorithm's length")
        XCTAssertNil(Checksum.digest(inText: "zz" + d.dropFirst(2)), "not hex")
    }

    func testMatchAgainstClipboard() {
        let d = "a9993e364706816aba3e25717850c26c9cd0d89d"
        XCTAssertEqual(Checksum.matches(d, clipboard: d.uppercased()), true)
        XCTAssertEqual(Checksum.matches(d, clipboard: "SHA1 (x) = " + d), true)
        XCTAssertEqual(Checksum.matches(d, clipboard: "a9993e364706816aba3e25717850c26c9cd0d89e"), false)
        XCTAssertNil(Checksum.matches(d, clipboard: "hello"))
        XCTAssertNil(Checksum.matches(d, clipboard: "900150983cd24fb0d6963f7d28e17f72"), "an MD5 on the clipboard says nothing about a SHA-1")
    }

    // MARK: File mode

    func testAccessLevels() {
        let m = FileMode(0o754)
        XCTAssertEqual(m.access(.owner), .readWrite)
        XCTAssertEqual(m.access(.group), .readOnly)
        XCTAssertEqual(m.access(.everyone), .readOnly)
        XCTAssertEqual(FileMode(0o620).access(.group), .writeOnly)
        XCTAssertEqual(FileMode(0o600).access(.everyone), .none)
        XCTAssertTrue(m.canExecute(.owner))
        XCTAssertFalse(m.canExecute(.everyone))
    }

    func testSettingAccessOnFilesKeepsExecute() {
        XCTAssertEqual(FileMode(0o644).setting(.none, for: .everyone, folder: false).bits, 0o640)
        XCTAssertEqual(FileMode(0o644).setting(.readWrite, for: .group, folder: false).bits, 0o664)
        // x stays as it was: a script stays runnable, a document doesn't become 1.
        XCTAssertEqual(FileMode(0o755).setting(.readOnly, for: .owner, folder: false).bits, 0o555)
        XCTAssertEqual(FileMode(0o755).setting(.none, for: .everyone, folder: false).bits, 0o750, "No access means no x either")
        XCTAssertEqual(FileMode(0o755).setting(.writeOnly, for: .group, folder: false).bits, 0o725)
        XCTAssertEqual(FileMode(0o644).setting(.writeOnly, for: .owner, folder: false).bits, 0o244)
        // Special bits stay.
        XCTAssertEqual(FileMode(0o4755).setting(.readOnly, for: .group, folder: false).bits, 0o4755)
    }

    func testSettingAccessOnFoldersMovesSearchWithRead() {
        XCTAssertEqual(FileMode(0o755).setting(.none, for: .everyone, folder: true).bits, 0o750)
        XCTAssertEqual(FileMode(0o700).setting(.readOnly, for: .group, folder: true).bits, 0o750)
        XCTAssertEqual(FileMode(0o755).setting(.readWrite, for: .group, folder: true).bits, 0o775)
        // A drop box: write and search, no read.
        XCTAssertEqual(FileMode(0o700).setting(.writeOnly, for: .everyone, folder: true).bits, 0o703)
        XCTAssertEqual(FileMode(0o1777).setting(.readOnly, for: .everyone, folder: true).bits, 0o1775)
    }

    func testExecutable() {
        XCTAssertFalse(FileMode(0o644).isExecutable)
        XCTAssertEqual(FileMode(0o644).settingExecutable(true).bits, 0o755)
        XCTAssertEqual(FileMode(0o600).settingExecutable(true).bits, 0o700)
        XCTAssertEqual(FileMode(0o000).settingExecutable(true).bits, 0o100)
        XCTAssertEqual(FileMode(0o755).settingExecutable(false).bits, 0o644)
        XCTAssertEqual(FileMode(0o4755).settingExecutable(false).bits, 0o4644)
    }

    func testSymbolicAndOctal() {
        XCTAssertEqual(FileMode(0o755).symbolic(folder: true), "drwxr-xr-x")
        XCTAssertEqual(FileMode(0o640).symbolic(folder: false), "-rw-r-----")
        XCTAssertEqual(FileMode(0o4755).symbolic(folder: false), "-rwsr-xr-x")
        XCTAssertEqual(FileMode(0o2644).symbolic(folder: false), "-rw-r-Sr--")
        XCTAssertEqual(FileMode(0o1777).symbolic(folder: true), "drwxrwxrwt")
        XCTAssertEqual(FileMode(0o1776).symbolic(folder: true), "drwxrwxrwT")
        XCTAssertEqual(FileMode(0o755).octal, "755")
        XCTAssertEqual(FileMode(0o4755).octal, "4755")
        XCTAssertEqual(FileMode(0o100644).bits, 0o644, "the file type bits are dropped")
    }

    func testSetModeOnDiskWithUndo() throws {
        let p = write("script.sh", Data("echo hi\n".utf8))
        XCTAssertEqual(chmod(p, 0o644), 0)
        let old = try FileOps.setMode(p, FileMode(0o755))
        XCTAssertEqual(old.bits, 0o644)
        XCTAssertEqual(FileOps.mode(p)?.bits, 0o755)
        XCTAssertTrue(fm.isExecutableFile(atPath: p))
        // Undo puts it back, and its redo record sets it again.
        let record = UndoRecord.mode(p, from: 0o644, to: 0o755)
        XCTAssertEqual(record.title, "Change Permissions")
        XCTAssertEqual(record.resultPaths, [p])
        let redo = try record.revert()
        XCTAssertEqual(FileOps.mode(p)?.bits, 0o644)
        XCTAssertEqual(redo, .mode(p, from: 0o755, to: 0o644))
        _ = try redo.revert()
        XCTAssertEqual(FileOps.mode(p)?.bits, 0o755)
        // Setting the same mode changes nothing.
        XCTAssertEqual(try FileOps.setMode(p, FileMode(0o755)).bits, 0o755)
    }

    func testSetModeIsNeverRecursiveAndRefusesLinks() throws {
        try fm.createDirectory(atPath: path("folder/inner"), withIntermediateDirectories: true)
        let inside = write("folder/inner/file.txt", Data("x".utf8))
        XCTAssertEqual(chmod(inside, 0o644), 0)
        try FileOps.setMode(path("folder"), FileMode(0o700))
        XCTAssertEqual(FileOps.mode(path("folder"))?.bits, 0o700)
        XCTAssertEqual(FileOps.mode(inside)?.bits, 0o644, "what's inside keeps its mode")
        XCTAssertEqual(chmod(path("folder"), 0o755), 0)

        try fm.createSymbolicLink(atPath: path("link"), withDestinationPath: inside)
        XCTAssertThrowsError(try FileOps.setMode(path("link"), FileMode(0o777)))
        XCTAssertEqual(FileOps.mode(inside)?.bits, 0o644, "the link's target is untouched")
        XCTAssertThrowsError(try FileOps.setMode(path("missing"), FileMode(0o644)))
    }

    // MARK: Settings

    func testInfoSettings() throws {
        let d = Settings()
        XCTAssertTrue(d.infoChecksums)
        XCTAssertEqual(d.infoChecksumAlgorithm, "sha256")
        XCTAssertTrue(d.infoEditPermissions)
        let set = try JSONDecoder().decode(Settings.self, from: Data(#"{"infoChecksums": false, "infoChecksumAlgorithm": "md5", "infoEditPermissions": false}"#.utf8))
        XCTAssertFalse(set.infoChecksums)
        XCTAssertEqual(set.infoChecksumAlgorithm, "md5")
        XCTAssertFalse(set.infoEditPermissions)
        let bad = try JSONDecoder().decode(Settings.self, from: Data(#"{"infoChecksumAlgorithm": "crc32"}"#.utf8))
        XCTAssertEqual(bad.infoChecksumAlgorithm, "sha256", "an unknown algorithm falls back to SHA-256")
    }
}
