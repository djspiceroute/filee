import XCTest
@testable import FileeCore

/// Hand-built malicious zips: each must be refused before ditto or unzip writes anything, and nothing
/// may land outside the folder the zip is extracted into.
final class ZipSafetyTests: XCTestCase {
    var root: String!
    let fm = FileManager.default

    override func setUpWithError() throws {
        root = (NSTemporaryDirectory() as NSString).appendingPathComponent("filee-zip-tests-\(UUID().uuidString)")
        try fm.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(atPath: root)
    }

    func path(_ rel: String) -> String { (root as NSString).appendingPathComponent(rel) }

    /// Writes `items` as a zip at `rel` (in `root`) and returns its path.
    @discardableResult
    func zip(_ rel: String, _ items: [TestZip.Item], prefix: Data = Data()) throws -> String {
        let p = path(rel)
        try fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try (prefix + TestZip.build(items)).write(to: URL(fileURLWithPath: p))
        return p
    }

    /// Asserts that extracting `zip` fails with `expected` and leaves no folder next to it.
    func assertRefused(_ zip: String, _ expected: (ZipProblem) -> Bool, file: StaticString = #filePath, line: UInt = #line) {
        let folder = (zip as NSString).deletingLastPathComponent
        let before = Set((try? fm.contentsOfDirectory(atPath: folder)) ?? [])
        XCTAssertThrowsError(try Archive.extract(zip), file: file, line: line) { error in
            guard let p = error as? ZipProblem else { return XCTFail("not a ZipProblem: \(error)", file: file, line: line) }
            XCTAssertTrue(expected(p), "unexpected problem: \(p)", file: file, line: line)
        }
        let after = Set((try? fm.contentsOfDirectory(atPath: folder)) ?? [])
        XCTAssertEqual(after, before, "extraction left something behind", file: file, line: line)
    }

    // MARK: The writer itself

    func testHandBuiltZipExtracts() throws {
        let z = try zip("ok/plain.zip", [.file("a.txt", "alpha"), .file("sub/b.txt", "beta", deflate: true)])
        let entries = try ZipCheck.entries(z)
        XCTAssertEqual(entries.map(\.name), ["a.txt", "sub/b.txt"])
        let out = try Archive.extract(z)
        XCTAssertEqual(try String(contentsOfFile: (out as NSString).appendingPathComponent("sub/b.txt"), encoding: .utf8), "beta")
    }

    func testDittoZipPassesTheChecks() throws {
        let doc = path("real/doc")
        try fm.createDirectory(atPath: doc + "/inner", withIntermediateDirectories: true)
        try Data("x".utf8).write(to: URL(fileURLWithPath: doc + "/inner/x.txt"))
        try fm.createSymbolicLink(atPath: doc + "/latest", withDestinationPath: "inner/x.txt")
        let z = try Archive.compress([doc])
        let entries = try ZipCheck.entries(z)
        XCTAssertTrue(entries.contains { $0.isSymlink }, "ditto stores the link as a link")
        XCTAssertNoThrow(try ZipCheck.checkPaths(entries))
        try fm.removeItem(atPath: doc)
        let out = try Archive.extract(z)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: out + "/latest"), "inner/x.txt", "a link inside the folder is kept as a link")
    }

    func testBytesBeforeTheArchiveAreAllowed() throws {
        // A self-extractor's stub: every stored offset is short by the stub's length.
        let z = try zip("sfx/stub.zip", [.file("a.txt", "alpha")], prefix: Data(repeating: 0x90, count: 137))
        let entries = try ZipCheck.entries(z)
        XCTAssertEqual(entries.first?.localHeaderOffset, 137)
    }

    func testNotAZip() throws {
        let p = path("junk/fake.zip")
        try fm.createDirectory(atPath: path("junk"), withIntermediateDirectories: true)
        try Data("PK not really".utf8).write(to: URL(fileURLWithPath: p))
        assertRefused(p) { if case .unreadable = $0 { return true }; return false }
    }

    // MARK: Path traversal

    func testTraversalIsRefused() throws {
        let names: [[UInt8]] = [
            Array("../evil.txt".utf8),
            Array("a/../../evil.txt".utf8),
            Array("..\\evil.txt".utf8),
            Array("a\\..\\..\\evil.txt".utf8),
            Array("/tmp/filee-absolute-\(UUID().uuidString).txt".utf8),
            Array("\\evil.txt".utf8),
            Array("ok".utf8) + [0] + Array("/../evil.txt".utf8),
        ]
        for (i, name) in names.enumerated() {
            let z = try zip("trav\(i)/inner/t.zip", [.file("fine.txt", "ok"), .init(name: name, data: Data("pwned".utf8))])
            assertRefused(z) { if case .unsafePath = $0 { return true }; return false }
            XCTAssertFalse(fm.fileExists(atPath: path("trav\(i)/evil.txt")))
            XCTAssertFalse(fm.fileExists(atPath: path("trav\(i)/inner/evil.txt")))
        }
    }

    func testDotsInNamesAreNotTraversal() throws {
        let z = try zip("dots/d.zip", [.file("..hidden", "1"), .file("a/...", "2"), .file("./b/c..d.txt", "3")])
        XCTAssertNoThrow(try ZipCheck.checkPaths(try ZipCheck.entries(z)))
    }

    // MARK: Symbolic links

    func testWritingThroughALinkIsRefused() throws {
        let outside = path("outside")
        try fm.createDirectory(atPath: outside, withIntermediateDirectories: true)
        let cases: [[TestZip.Item]] = [
            [.link("link", outside), .file("link/pwned.txt", "pwned")],
            // Files first, link last: order must not matter.
            [.file("link/pwned.txt", "pwned"), .link("link", outside)],
            // APFS ignores case: "LINK/x" is written through "link".
            [.link("link", outside), .file("LINK/pwned.txt", "pwned")],
            // A relative link that climbs out, then a file under it.
            [.link("a/up", "../../../outside"), .file("a/up/pwned.txt", "pwned")],
            // A file with the link's own name: it would overwrite the link's target.
            [.link("target", outside + "/pwned.txt"), .file("target", "pwned")],
            // Leading "./" and doubled slashes name the same path.
            [.link("./link", outside), .file("link//pwned.txt", "pwned")],
        ]
        for (i, items) in cases.enumerated() {
            let z = try zip("links\(i)/l.zip", items)
            assertRefused(z) { if case .throughLink = $0 { return true }; return false }
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: outside), [], "nothing was written outside")
    }

    // MARK: Zip bombs

    func testOverlappingEntriesAreRefused() throws {
        // 2 directory entries share 1 entry's compressed data, as in non-recursive zip bombs.
        let z = try zip("overlap/o.zip", [.file("a.txt", String(repeating: "a", count: 1000), deflate: true),
                                          .init(name: Array("b.txt".utf8), data: Data(), shareWith: 0)])
        assertRefused(z) { $0 == .overlapping }
    }

    func testMoreThanTheFreeSpaceIsRefused() throws {
        // Declares 1 PB (a Zip64 size): refused before a folder is made.
        let z = try zip("big/b.zip", [.init(name: Array("huge.bin".utf8), data: Data("x".utf8), declaredSize: 1 << 50)])
        XCTAssertEqual(try ZipCheck.entries(z).first?.uncompressedSize, 1 << 50)
        assertRefused(z) { if case .tooLarge = $0 { return true }; return false }
    }

    func testAZipThatLiesAboutItsSizeLeavesNothing() throws {
        // 64 MB of zeros that declare 1 byte: whichever tool extracts it, nothing is kept.
        let z = try zip("liar/bomb.zip", [.init(name: Array("zeros.bin".utf8), data: Data(count: 64 << 20),
                                                deflate: true, declaredSize: 1)])
        XCTAssertThrowsError(try Archive.extract(z, limits: .init(slack: 1 << 20)))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: path("liar")), ["bomb.zip"])
    }

    func testDeclaredSizeSaturates() {
        let e = { (n: UInt64) in ZipEntry(name: "x", rawName: [0x78], flags: 0, method: 0, compressedSize: 0, uncompressedSize: n,
                                          localHeaderOffset: 0, externalAttributes: 0, madeByHost: 3) }
        XCTAssertEqual(ZipCheck.declaredSize([e(.max), e(10)]), .max)
        XCTAssertEqual(Archive.Limits(slack: 5).allowed(.max), .max)
    }

    // MARK: Passwords

    /// Bug 39: offsets near the largest number went past it, and Filee quit.
    func testOffsetsBeyondEveryFileAreRefused() throws {
        func end(entries: UInt16, size: UInt32, offset: UInt32) -> Data {
            var d = Data()
            d.u32(0x0605_4b50)
            for v in [0, 0, entries, entries] as [UInt16] { d.u16(v) }
            d.u32(size)
            d.u32(offset)
            d.u16(0)
            return d
        }
        for bad in [.max, .max - 5, .max - 29, .max - 55, 1 << 63] as [UInt64] {
            // An entry whose 64-bit offset is `bad`.
            var zip = Data(count: 40)
            zip.u32(0x0201_4b50)
            for v in [20, 20, 0, 0, 0, 0] as [UInt16] { zip.u16(v) }
            for v in [0, 0, 0] as [UInt32] { zip.u32(v) }
            for v in [1, 12, 0, 0, 0] as [UInt16] { zip.u16(v) }
            zip.u32(0)
            zip.u32(0xFFFF_FFFF)
            zip.append(contentsOf: Array("a".utf8))
            zip.u16(1)
            zip.u16(8)
            zip.u64(bad)
            zip.append(end(entries: 1, size: 59, offset: 40))
            XCTAssertThrowsError(try ZipCheck.entries(in: zip), "entry at \(bad)") { XCTAssertTrue($0 is ZipProblem) }

            // A Zip64 locator that points to `bad`.
            var locator = Data(count: 80)
            locator.u32(0x0706_4b50)
            locator.u32(0)
            locator.u64(bad)
            locator.u32(1)
            locator.append(end(entries: 1, size: 0xFFFF_FFFF, offset: 0xFFFF_FFFF))
            XCTAssertThrowsError(try ZipCheck.entries(in: locator), "locator to \(bad)") { XCTAssertTrue($0 is ZipProblem) }
        }
    }

    func testEncryptedZipIsHandedBack() throws {
        let z = try zip("enc/secret.zip", [.init(name: Array("a.txt".utf8), data: Data("scrambled".utf8), flags: 0x0801)])
        assertRefused(z) { $0 == .encrypted }
    }

    // MARK: unzip's wildcards

    func testUnzipReadsTheNamedZipNotAWildcardMatch() throws {
        // "report[1].zip" is a pattern to unzip that matches "report1.zip".
        try zip("wild/report[1].zip", [.file("a.txt", "bracket")])
        try zip("wild/report1.zip", [.file("a.txt", "plain")])
        let out = path("wild/out")
        try fm.createDirectory(atPath: out, withIntermediateDirectories: true)
        try Archive.unzip(path("wild/report[1].zip"), into: out)
        XCTAssertEqual(try String(contentsOfFile: out + "/a.txt", encoding: .utf8), "bracket")
    }
}

/// Builds zips byte by byte, so tests can write what no zip tool would.
enum TestZip {
    struct Item {
        var name: [UInt8]
        var data: Data
        var mode: UInt32 = 0o100644
        /// Bit 11: the name is UTF-8. Bit 0: encrypted.
        var flags: UInt16 = 0x0800
        var deflate = false
        /// The size the directory states, when it isn't the real one. Above 4 GB it goes in a Zip64 field.
        var declaredSize: UInt64? = nil
        /// A directory entry that points at another item's data instead of its own.
        var shareWith: Int? = nil

        static func file(_ name: String, _ text: String, deflate: Bool = false) -> Item {
            Item(name: Array(name.utf8), data: Data(text.utf8), deflate: deflate)
        }
        static func link(_ name: String, _ target: String) -> Item {
            Item(name: Array(name.utf8), data: Data(target.utf8), mode: 0o120755)
        }
    }

    static func build(_ items: [Item]) -> Data {
        var out = Data()
        var central = Data()
        var records: [(offset: UInt32, crc: UInt32, csize: UInt32, usize: UInt32, method: UInt16)] = []
        for item in items {
            if let other = item.shareWith {
                records.append(records[other])
                continue
            }
            let payload = item.deflate ? (try! (item.data as NSData).compressed(using: .zlib)) as Data : item.data
            let crc = crc32(item.data)
            let method: UInt16 = item.deflate ? 8 : 0
            let usize = UInt32(clamping: min(item.declaredSize ?? UInt64(item.data.count), 0xFFFF_FFFE))
            let offset = UInt32(out.count)
            out.u32(0x0403_4b50); out.u16(20); out.u16(item.flags); out.u16(method); out.u16(0); out.u16(0x21)
            out.u32(crc); out.u32(UInt32(payload.count)); out.u32(usize)
            out.u16(UInt16(item.name.count)); out.u16(0)
            out.append(contentsOf: item.name); out.append(payload)
            records.append((offset, crc, UInt32(payload.count), usize, method))
        }
        let dirStart = out.count
        for (item, r) in zip(items, records) {
            let zip64 = (item.declaredSize ?? 0) > 0xFFFF_FFFE
            central.u32(0x0201_4b50); central.u16(0x031E); central.u16(zip64 ? 45 : 20); central.u16(item.flags)
            central.u16(r.method); central.u16(0); central.u16(0x21); central.u32(r.crc); central.u32(r.csize)
            central.u32(zip64 ? 0xFFFF_FFFF : r.usize)
            central.u16(UInt16(item.name.count)); central.u16(zip64 ? 12 : 0); central.u16(0)
            central.u16(0); central.u16(0); central.u32(item.mode << 16); central.u32(r.offset)
            central.append(contentsOf: item.name)
            if zip64 { central.u16(0x0001); central.u16(8); central.u64(item.declaredSize!) }
        }
        out.append(central)
        out.u32(0x0605_4b50); out.u16(0); out.u16(0)
        out.u16(UInt16(items.count)); out.u16(UInt16(items.count))
        out.u32(UInt32(central.count)); out.u32(UInt32(dirStart)); out.u16(0)
        return out
    }

    static func crc32(_ data: Data) -> UInt32 {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
            table[i] = c
        }
        var crc: UInt32 = 0xFFFF_FFFF
        for b in data { crc = table[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }
}

private extension Data {
    mutating func u16(_ v: UInt16) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
    mutating func u32(_ v: UInt32) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
    mutating func u64(_ v: UInt64) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
}
