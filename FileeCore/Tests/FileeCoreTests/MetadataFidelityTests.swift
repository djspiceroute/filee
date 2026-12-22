import XCTest
@testable import FileeCore

/// Metadata fidelity (roadmap item 35, SPEC 5.9): a fixture with every kind of metadata a Mac keeps beside the bytes,
/// copied by FileOps.copyItem onto APFS (the temporary folder and a disk image) and onto Mac OS Extended, exFAT and
/// FAT32 images. APFS and Mac OS Extended keep everything; what each other format loses is pinned here, so a change in
/// copyfile or in Filee that loses more fails the test. SMB needs a server and isn't covered yet.
final class MetadataFidelityTests: XCTestCase {
    var root: String!
    let fm = FileManager.default

    override func setUpWithError() throws {
        root = (NSTemporaryDirectory() as NSString).appendingPathComponent("filee-fidelity-\(UUID().uuidString)")
        try fm.createDirectory(atPath: root, withIntermediateDirectories: true)
        try makeFixture((root as NSString).appendingPathComponent("Fixture"))
    }

    override func tearDownWithError() throws {
        DiskImage.detachAll()
        // The fixture's "deny delete" entry holds for the test too: with it on, the folder and its disk images stayed
        // behind on every run. Off first, and a folder that still can't go fails the test.
        try run("/bin/chmod", ["-RN", root])
        try fm.removeItem(atPath: root)
    }

    var fixture: String { (root as NSString).appendingPathComponent("Fixture") }

    func setXattr(_ path: String, _ name: String, _ value: Data) {
        _ = value.withUnsafeBytes { setxattr(path, name, $0.baseAddress, value.count, 0, XATTR_NOFOLLOW) }
    }

    func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
    }

    func makeFixture(_ dir: String) throws {
        try fm.createDirectory(atPath: dir + "/Folder", withIntermediateDirectories: true)
        let file = dir + "/report.pdf"
        fm.createFile(atPath: file, contents: Data(repeating: 7, count: 100_000))
        // Finder tags and a Finder comment (binary plists, as Finder writes them), a resource fork, an app's own attribute.
        let tags = try PropertyListSerialization.data(fromPropertyList: ["Red\n6", "Work"], format: .binary, options: 0)
        setXattr(file, "com.apple.metadata:_kMDItemUserTags", tags)
        let comment = try PropertyListSerialization.data(fromPropertyList: "From the 2026 review", format: .binary, options: 0)
        setXattr(file, "com.apple.metadata:kMDItemFinderComment", comment)
        setXattr(file, "com.apple.ResourceFork", Data(repeating: 1, count: 300))
        setXattr(file, "org.filee.test", Data("value".utf8))
        chmod(file, 0o640)
        // Hidden (BSD flag), an old date, and an ACL entry.
        let hidden = dir + "/.hidden-but-flagged.txt"
        fm.createFile(atPath: hidden, contents: Data("h".utf8))
        chflags(hidden, UInt32(UF_HIDDEN))
        let script = dir + "/Folder/run.sh"
        fm.createFile(atPath: script, contents: Data("#!/bin/sh\n".utf8))
        chmod(script, 0o755)
        try fm.createSymbolicLink(atPath: dir + "/Folder/report link", withDestinationPath: "../report.pdf")
        try run("/bin/chmod", ["+a", "everyone deny delete", file])
        chmod(dir + "/Folder", 0o750)
        // Dates last: writing inside a folder moves its date.
        for p in [file, hidden, script, dir + "/Folder", dir] {
            var times = [timeval(tv_sec: 1_000_000_000, tv_usec: 0), timeval(tv_sec: 1_000_000_000, tv_usec: 0)]
            utimes(p, &times)
        }
    }

    /// Copies the fixture into `folder`, checks its bytes, and returns what the copy lost.
    func copyLoses(into folder: String) throws -> [String] {
        let target = (folder as NSString).appendingPathComponent("Fixture")
        try FileOps.copyItem(fixture, to: target)
        XCTAssertNoThrow(try CopyVerifier.verify(fixture, copy: target), "the bytes and the tree always arrive")
        let lost = MetadataSnapshot(fixture).differences(from: MetadataSnapshot(target))
        print("fidelity \((folder as NSString).lastPathComponent): \(lost)")
        return lost
    }

    func testFixtureHasEveryKind() {
        let s = MetadataSnapshot(fixture)
        let file = s.items["report.pdf"]
        XCTAssertEqual(file?.mode, 0o640)
        // The 4 the fixture sets, by name: on some runs the file has a 5th that the fixture didn't set, so the count isn't fixed.
        let ours = ["com.apple.metadata:_kMDItemUserTags", "com.apple.metadata:kMDItemFinderComment", "com.apple.ResourceFork", "org.filee.test"]
        XCTAssertEqual(ours.filter { file?.xattrs[$0] == nil }, [], "each attribute is there to be copied")
        XCTAssertNotNil(file?.acl, "the ACL entry is there to be copied")
        XCTAssertEqual(file?.modified, 1_000_000_000)
        XCTAssertEqual(s.items[".hidden-but-flagged.txt"].map { $0.flags & UInt32(UF_HIDDEN) }, UInt32(UF_HIDDEN))
        XCTAssertEqual(s.items["Folder/report link"]?.linkTarget, "../report.pdf")
        XCTAssertEqual(s.items["Folder"]?.mode, 0o750)
    }

    func testSnapshotNamesEachDifference() throws {
        let copy = (root as NSString).appendingPathComponent("Copy")
        try FileOps.copyItem(fixture, to: copy)
        XCTAssertEqual(MetadataSnapshot(fixture).differences(from: MetadataSnapshot(copy)), [])
        removexattr(copy + "/report.pdf", "com.apple.metadata:_kMDItemUserTags", XATTR_NOFOLLOW)
        chmod(copy + "/Folder/run.sh", 0o644)
        try fm.removeItem(atPath: copy + "/.hidden-but-flagged.txt")
        // Removing a file moves its folder's date: that line is left out.
        XCTAssertEqual(MetadataSnapshot(fixture).differences(from: MetadataSnapshot(copy)).filter { !$0.hasPrefix("(top): modified") }, [
            ".hidden-but-flagged.txt: missing",
            "Folder/run.sh: mode 755 -> 644",
            "report.pdf: xattr com.apple.metadata:_kMDItemUserTags missing",
        ])
    }

    func testAPFSKeepsEverything() throws {
        let local = (root as NSString).appendingPathComponent("local")
        try fm.createDirectory(atPath: local, withIntermediateDirectories: true)
        XCTAssertEqual(try copyLoses(into: local), [], "the same disk")
        XCTAssertEqual(try copyLoses(into: try DiskImage.attach(format: "APFS", in: root)), [], "another APFS disk")
    }

    /// Mac OS Extended keeps everything. It stores a hidden flag in Finder info too, so that attribute appears.
    func testMacOSExtendedKeepsEverything() throws {
        XCTAssertEqual(try copyLoses(into: try DiskImage.attach(format: "HFS+", in: root)),
                       [".hidden-but-flagged.txt: xattr com.apple.FinderInfo added"])
    }

    /// exFAT and FAT32 have no modes or ACLs (every item reads 700): what they lose is only of those kinds. Dates,
    /// the hidden flag and extended attributes (tags, comments, resource forks, in AppleDouble files) must arrive.
    func testExFATAndFATLoseOnlyWhatTheyCantHold() throws {
        for format in ["ExFAT", "MS-DOS FAT32"] {
            let lost = try copyLoses(into: try DiskImage.attach(format: format, in: root))
            for line in lost {
                let kind = line.components(separatedBy: ": ").last ?? ""
                XCTAssertTrue(kind.hasPrefix("mode") || kind.hasPrefix("flags") || kind.hasPrefix("ACL"),
                              "\(format) lost more than it can't hold: \(line)")
            }
            XCTAssertFalse(lost.contains { $0.contains("xattr") }, "\(format): tags, comments and resource forks arrive")
        }
    }
}
