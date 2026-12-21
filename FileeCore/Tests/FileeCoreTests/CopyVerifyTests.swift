import XCTest
@testable import FileeCore

/// Copy verification (SPEC 5.9): what CopyVerifier calls a difference, when a transfer checks, and what a mismatch
/// leaves (the original always). Moves to another disk run onto a disk image.
final class CopyVerifyTests: XCTestCase {
    var root: String!
    let fm = FileManager.default

    override func setUpWithError() throws {
        root = (NSTemporaryDirectory() as NSString).appendingPathComponent("filee-verify-\(UUID().uuidString)")
        for d in ["src", "dst"] { try fm.createDirectory(atPath: path(d), withIntermediateDirectories: true) }
    }

    override func tearDownWithError() throws {
        DiskImage.detachAll()
        try? fm.removeItem(atPath: root)
    }

    func path(_ rel: String) -> String { (root as NSString).appendingPathComponent(rel) }

    func write(_ rel: String, _ text: String) {
        let p = path(rel)
        try? fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        fm.createFile(atPath: p, contents: Data(text.utf8))
    }

    func read(_ p: String) -> String? { fm.contents(atPath: p).map { String(decoding: $0, as: UTF8.self) } }

    /// A folder with files, a subfolder and a link.
    func tree(_ rel: String) {
        write("\(rel)/a.txt", "alpha")
        write("\(rel)/sub/b.bin", String(repeating: "b", count: 3 << 20))
        try? fm.createSymbolicLink(atPath: path("\(rel)/link"), withDestinationPath: "a.txt")
    }

    // MARK: VerifyMode

    func testModeDecidesWhatIsChecked() {
        XCTAssertFalse(VerifyMode.off.verifies(copy: true, crossVolumeMove: true, replacing: true))
        XCTAssertFalse(VerifyMode.moves.verifies(copy: true, crossVolumeMove: false, replacing: false), "a plain copy isn't checked")
        XCTAssertTrue(VerifyMode.moves.verifies(copy: true, crossVolumeMove: false, replacing: true), "a Replace is")
        XCTAssertTrue(VerifyMode.moves.verifies(copy: false, crossVolumeMove: true, replacing: false), "a move to another disk is")
        XCTAssertFalse(VerifyMode.moves.verifies(copy: false, crossVolumeMove: false, replacing: false), "a rename never")
        XCTAssertFalse(VerifyMode.all.verifies(copy: false, crossVolumeMove: false, replacing: false), "a rename never")
        XCTAssertTrue(VerifyMode.all.verifies(copy: true, crossVolumeMove: false, replacing: false))
    }

    func testConfigDefaultsAndRejectsUnknownValues() throws {
        XCTAssertEqual(Settings().verifyCopies, "off")
        XCTAssertEqual(Settings().verifyAlgorithm, "sha256")
        let s = try JSONDecoder().decode(Settings.self, from: Data(#"{"verifyCopies": "always", "verifyAlgorithm": "crc"}"#.utf8))
        XCTAssertEqual(s.verifyCopies, "off")
        XCTAssertEqual(s.verifyAlgorithm, "sha256")
        let t = try JSONDecoder().decode(Settings.self, from: Data(#"{"verifyCopies": "moves", "verifyAlgorithm": "md5"}"#.utf8))
        XCTAssertEqual(t.verifyCopies, "moves")
        XCTAssertEqual(t.verifyAlgorithm, "md5")
    }

    // MARK: CopyVerifier

    func testSameTreePasses() throws {
        tree("src/T")
        try FileOps.copyItem(path("src/T"), to: path("dst/T"))
        for a in ChecksumAlgorithm.allCases { XCTAssertNoThrow(try CopyVerifier.verify(path("src/T"), copy: path("dst/T"), algorithm: a)) }
        var last: Int64 = 0
        try CopyVerifier.verify(path("src/T"), copy: path("dst/T")) { last = $0 }
        XCTAssertEqual(last, 5 + (3 << 20), "progress reaches every byte of the original's files")
    }

    func testEachDifference() throws {
        func expect(_ e: VerifyError, _ change: () throws -> Void, file: StaticString = #filePath, line: UInt = #line) throws {
            try? fm.removeItem(atPath: path("dst/T"))
            try FileOps.copyItem(path("src/T"), to: path("dst/T"))
            try change()
            XCTAssertThrowsError(try CopyVerifier.verify(path("src/T"), copy: path("dst/T")), file: file, line: line) {
                XCTAssertEqual($0 as? VerifyError, e, file: file, line: line)
            }
        }
        tree("src/T")
        // Same size, 1 byte different.
        try expect(.contentDiffers("sub/b.bin")) {
            let h = try XCTUnwrap(FileHandle(forUpdatingAtPath: path("dst/T/sub/b.bin")))
            try h.seek(toOffset: 2 << 20)
            try h.write(contentsOf: Data("c".utf8))
            try h.close()
        }
        try expect(.missing("a.txt")) { try fm.removeItem(atPath: path("dst/T/a.txt")) }
        try expect(.extra("z.txt")) { write("dst/T/z.txt", "z") }
        try expect(.kindDiffers("a.txt")) {
            try fm.removeItem(atPath: path("dst/T/a.txt"))
            try fm.createDirectory(atPath: path("dst/T/a.txt"), withIntermediateDirectories: false)
        }
        try expect(.linkDiffers("link")) {
            try fm.removeItem(atPath: path("dst/T/link"))
            try fm.createSymbolicLink(atPath: path("dst/T/link"), withDestinationPath: "sub")
        }
        XCTAssertThrowsError(try CopyVerifier.verify(path("src/T"), copy: path("dst/none"))) { XCTAssertEqual($0 as? VerifyError, .missing("")) }
    }

    func testAppleDoubleCompanionsAreNotExtra() throws {
        write("src/T/a.txt", "alpha")
        try FileOps.copyItem(path("src/T"), to: path("dst/T"))
        write("dst/T/._a.txt", "attributes")
        XCTAssertNoThrow(try CopyVerifier.verify(path("src/T"), copy: path("dst/T")))
        write("dst/T/._b.txt", "of nothing")
        XCTAssertThrowsError(try CopyVerifier.verify(path("src/T"), copy: path("dst/T"))) { XCTAssertEqual($0 as? VerifyError, .extra("._b.txt")) }
    }

    func testOriginalSavedWhileTheCopyIsHashedGivesNoVerdict() throws {
        write("src/a.txt", "first")
        try FileOps.copyItem(path("src/a.txt"), to: path("dst/a.txt"))
        CopyVerifier.afterOriginalHashed = { [self] p in
            CopyVerifier.afterOriginalHashed = nil
            Thread.sleep(forTimeInterval: 0.01)
            fm.createFile(atPath: p, contents: Data("second".utf8))
        }
        defer { CopyVerifier.afterOriginalHashed = nil }
        XCTAssertThrowsError(try CopyVerifier.verify(path("src/a.txt"), copy: path("dst/a.txt"))) {
            XCTAssertEqual($0 as? VerifyError, .changed(""), "a stale digest of the original never passes")
        }
    }

    func testFolderDatesPassStopsOnCancel() throws {
        tree("src/T")
        try FileOps.copyItem(path("src/T"), to: path("dst/T"))
        let token = CancelToken()
        XCTAssertTrue(FileOps.keepFolderDates(path("src/T"), path("dst/T"), cancel: token))
        token.cancel()
        XCTAssertFalse(FileOps.keepFolderDates(path("src/T"), path("dst/T"), cancel: token))
    }

    func testCancel() throws {
        tree("src/T")
        try FileOps.copyItem(path("src/T"), to: path("dst/T"))
        XCTAssertThrowsError(try CopyVerifier.verify(path("src/T"), copy: path("dst/T"), cancelled: { true })) {
            XCTAssertEqual($0 as? VerifyError, .cancelled)
        }
    }

    // MARK: Transfers

    /// Flips the first byte of the copy (the first file inside a folder) before it's checked.
    static func corrupt(_ copy: String) {
        var p = copy
        if let rel = (FileManager.default.subpaths(atPath: copy) ?? []).sorted().first(where: { r in
            var d: ObjCBool = false
            return FileManager.default.fileExists(atPath: (copy as NSString).appendingPathComponent(r), isDirectory: &d) && !d.boolValue
        }) { p = (copy as NSString).appendingPathComponent(rel) }
        guard let h = FileHandle(forUpdatingAtPath: p) else { return }
        let first = (try? h.read(upToCount: 1)) ?? Data()
        try? h.seek(toOffset: 0)
        try? h.write(contentsOf: Data([(first.first ?? 0) ^ 0xFF]))
        try? h.close()
    }

    func testCopyVerifiedOnlyWhenAsked() throws {
        tree("src/T")
        write("src/c.txt", "c")
        for (mode, want) in [(VerifyMode.off, 0), (.moves, 0), (.all, 2)] {
            try? fm.removeItem(atPath: path("dst"))
            try fm.createDirectory(atPath: path("dst"), withIntermediateDirectories: true)
            let t = Transfer(mode: .copy, sources: [path("src/T"), path("src/c.txt")], into: path("dst"))
            t.verify = mode
            XCTAssertNotNil(t.run())
            XCTAssertEqual(t.errors, [])
            XCTAssertEqual(t.verified, want, "\(mode)")
        }
    }

    func testCopyThatDoesNotMatchIsRemoved() throws {
        tree("src/T")
        write("src/c.txt", "c")
        let t = Transfer(mode: .copy, sources: [path("src/T"), path("src/c.txt")], into: path("dst"))
        t.verify = .all
        var corrupted = false
        t.willVerify = { copy in
            if !corrupted { corrupted = true; Self.corrupt(copy) }
        }
        var titles: Set<String> = []
        t.onProgress = { titles.insert($0.title) }
        let record = t.run()
        XCTAssertEqual(t.errors.count, 1)
        XCTAssertTrue(t.errors[0].contains("T: not verified"), t.errors[0])
        XCTAssertTrue(t.errors[0].contains("kept the original"), t.errors[0])
        XCTAssertFalse(fm.fileExists(atPath: path("dst/T")), "the bad copy is removed")
        XCTAssertTrue(fm.fileExists(atPath: path("dst/c.txt")), "the next item still copies")
        XCTAssertTrue(fm.fileExists(atPath: path("src/T/a.txt")))
        XCTAssertEqual(t.verified, 1)
        XCTAssertEqual(record, .created([path("dst/c.txt")]), "undo knows only the good copy")
        XCTAssertTrue(titles.contains("Verifying"))
    }

    func testReplaceThatDoesNotMatchKeepsTheOldItem() throws {
        write("src/photo.raw", "new photo")
        write("dst/photo.raw", "old photo")
        let t = Transfer(mode: .copy, sources: [path("src/photo.raw")], into: path("dst"))
        t.verify = .moves
        t.resolveConflict = { _ in (.replace, false) }
        t.willVerify = Self.corrupt
        XCTAssertNil(t.run())
        XCTAssertEqual(read(path("dst/photo.raw")), "old photo", "the old item is never trashed for a bad copy")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: path("dst")), ["photo.raw"], "no staging copy left")
        XCTAssertEqual(t.errors.count, 1)

        let ok = Transfer(mode: .copy, sources: [path("src/photo.raw")], into: path("dst"))
        ok.verify = .moves
        ok.resolveConflict = { _ in (.replace, false) }
        XCTAssertNotNil(ok.run())
        XCTAssertEqual(ok.errors, [])
        XCTAssertEqual(ok.verified, 1)
        XCTAssertEqual(read(path("dst/photo.raw")), "new photo")
    }

    func testMoveToAnotherDiskKeepsTheOriginalWhenTheCopyDiffers() throws {
        let disk = try DiskImage.attach(format: "APFS", in: root)
        tree("src/T")
        write("src/c.txt", "c")
        let t = Transfer(mode: .move, sources: [path("src/T"), path("src/c.txt")], into: disk)
        t.verify = .moves
        var first = true
        t.willVerify = { copy in
            if first { first = false; Self.corrupt(copy) }
        }
        let record = t.run()
        XCTAssertEqual(t.errors.count, 1, "\(t.errors)")
        XCTAssertTrue(fm.fileExists(atPath: path("src/T/sub/b.bin")), "the original stays when its copy differs")
        XCTAssertFalse(fm.fileExists(atPath: disk + "/T"), "and the bad copy goes")
        XCTAssertFalse(fm.fileExists(atPath: path("src/c.txt")), "a good copy lets the original go")
        XCTAssertEqual(read(disk + "/c.txt"), "c")
        XCTAssertEqual(record, .moved([.init(path("src/c.txt"), disk + "/c.txt")]))

        // A rename on the same disk moves no bytes: nothing to check, even with every transfer verified.
        let r = Transfer(mode: .move, sources: [path("src/T")], into: path("dst"))
        r.verify = .all
        r.willVerify = { _ in XCTFail("a rename is never verified") }
        XCTAssertNotNil(r.run())
        XCTAssertEqual(r.verified, 0)
    }
}

/// A small disk image attached under a test's folder: a second volume for moves across disks, and other file systems
/// for the metadata fidelity suite. Never shown in Finder (-nobrowse).
enum DiskImage {
    private static var attached: [String] = []

    @discardableResult
    static func run(_ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard p.terminationStatus == 0 else { throw NSError(domain: "hdiutil", code: Int(p.terminationStatus), userInfo: [NSLocalizedDescriptionKey: text]) }
        return text
    }

    /// Creates and attaches a 64 MB image ("APFS", "HFS+", "ExFAT", "MS-DOS FAT32"). Returns its mount point.
    static func attach(format: String, in folder: String) throws -> String {
        let name = format.filter(\.isLetter).prefix(8)
        let image = (folder as NSString).appendingPathComponent("disk-\(name).dmg")
        let mount = (folder as NSString).appendingPathComponent("mnt-\(name)")
        try FileManager.default.createDirectory(atPath: mount, withIntermediateDirectories: true)
        try run(["create", "-quiet", "-size", "64m", "-fs", format, "-volname", "FILEE" + name.uppercased().prefix(3), "-layout", "NONE", image])
        try run(["attach", "-quiet", "-nobrowse", "-noverify", "-noautoopen", "-mountpoint", mount, image])
        attached.append(mount)
        return mount
    }

    static func detachAll() {
        for m in attached.reversed() { _ = try? run(["detach", "-quiet", "-force", m]) }
        attached.removeAll()
    }
}
