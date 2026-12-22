import Darwin
import XCTest
@testable import FileeCore

final class DuplicateFinderTests: XCTestCase {
    var root: String!
    let fm = FileManager.default

    override func setUpWithError() throws {
        root = NSTemporaryDirectory() + "filee-duplicates-" + UUID().uuidString
        try fm.createDirectory(atPath: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try fm.removeItem(atPath: root) }
    func path(_ name: String) -> String { root + "/" + name }
    @discardableResult func write(_ name: String, _ data: Data = Data("same".utf8)) throws -> String {
        let p = path(name)
        try fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: p))
        return p
    }
    func find(_ hidden: Bool = false) -> DuplicateFinder.Result { DuplicateFinder.find(root, showHidden: hidden) }
    func pair() throws -> DuplicateSet {
        try write("a"); try write("b")
        return try XCTUnwrap(find().sets.first)
    }

    func testSameSizeDifferentContentsAndEmptyFiles() throws {
        try write("a"); try write("b", Data("diff".utf8))
        try write("empty1", Data()); try write("empty2", Data())
        XCTAssertTrue(find().sets.isEmpty)
    }
    func testSameEndsDifferentMiddleNeedsFullHash() throws {
        let data = Data(repeating: 42, count: 300_000)
        try write("a", data); try write("b", data)
        var other = data; other[150_000] = 43
        try write("c", other)
        let result = find()
        XCTAssertEqual(result.sets.count, 1)
        XCTAssertEqual(result.sets.first?.files.map(\.path), [path("a"), path("b")])
        XCTAssertTrue(result.sets[0].files.allSatisfy(\.isUnchanged))
    }
    func testHardLinksCountOnceAndSymlinksNeverFollowed() throws {
        try write("a"); try write("b")
        try fm.linkItem(atPath: path("a"), toPath: path("hard"))
        try fm.createSymbolicLink(atPath: path("sym"), withDestinationPath: path("a"))
        try fm.createSymbolicLink(atPath: path("loop"), withDestinationPath: root)
        let set = try XCTUnwrap(find().sets.first)
        XCTAssertEqual(set.files.map(\.path), [path("a"), path("b")])
    }
    func testRootThatIsALinkSearchesItsFolder() throws {
        try write("real/a"); try write("real/b")
        try fm.createSymbolicLink(atPath: path("link"), withDestinationPath: path("real"))
        let result = DuplicateFinder.find(path("link"), showHidden: false)
        XCTAssertEqual(result.sets.first?.files.count, 2)
        XCTAssertEqual(result.unreadable, 0)
    }
    func testStartupDiskLeavesOutTheSystemFolder() {
        XCTAssertTrue(DuplicateFinder.isSystemFolder("/System", from: "/"))
        XCTAssertFalse(DuplicateFinder.isSystemFolder("/Users", from: "/"))
        XCTAssertFalse(DuplicateFinder.isSystemFolder("/Volumes/Disk/System", from: "/Volumes/Disk"))
    }
    func testHiddenAndPackages() throws {
        try write("a"); try write(".hidden"); try write(".folder/copy")
        try write("Test.app/copy"); try write("Photos.photoslibrary/copy")
        XCTAssertTrue(find().sets.isEmpty)
        XCTAssertEqual(find(true).sets.first?.files.count, 3)
    }
    func testSkipClosureDoesNotSkipRoot() throws {
        try write("a"); try write("b"); try write("private/copy")
        var called: [String] = []
        let result = DuplicateFinder.find(root, showHidden: false, skip: { called.append($0); return true })
        XCTAssertEqual(called, [path("private")])
        XCTAssertEqual(result.skipped, 1)
        XCTAssertEqual(result.sets.first?.files.count, 2)
    }
    func testUnreadableFolder() throws {
        try write("locked/copy")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: path("locked"))
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path("locked")) }
        if getuid() == 0 { throw XCTSkip("Root can read mode-000 folders") }
        XCTAssertEqual(find().unreadable, 1)
    }
    func testCancellationDuringWalk() throws {
        for i in 0..<20 { try write("file\(i)") }
        var polls = 0
        let result = DuplicateFinder.find(root, showHidden: false, cancelled: { polls += 1; return polls >= 8 })
        XCTAssertTrue(result.stopped)
        XCTAssertTrue(result.sets.isEmpty)
        XCTAssertLessThan(polls, 20)
    }
    func testCancellationInsideFullHashKeepsNoPartialSet() throws {
        let data = Data(repeating: 12, count: Checksum.chunkSize * 3)
        try write("a", data); try write("b", data)
        let token = CancelToken()
        var chunks = 0
        let result = DuplicateFinder.find(root, showHidden: false, cancelled: { token.isCancelled }, afterChunk: {
            chunks = $0
            token.cancel()
        })
        XCTAssertEqual(chunks, 1)
        XCTAssertTrue(result.stopped)
        XCTAssertTrue(result.sets.isEmpty)
    }
    func testChangingDuringHashDropsFile() throws {
        let data = Data(repeating: 12, count: Checksum.chunkSize * 2)
        try write("a", data); try write("b", data)
        var changed = false
        let result = DuplicateFinder.find(root, showHidden: false, afterChunk: { _ in
            if !changed {
                changed = true
                let h = FileHandle(forWritingAtPath: self.path("a"))!
                h.write(Data([99])); h.closeFile()
            }
        })
        XCTAssertTrue(result.sets.isEmpty)
    }
    func testDefaultKeeperOldestThenShorterThenPath() throws {
        var st = stat()
        st.st_size = 4
        st.st_birthtimespec = timespec(tv_sec: 10, tv_nsec: 0)
        let later = DuplicateFile("/a", st)
        st.st_birthtimespec.tv_sec = 1
        let long = DuplicateFile("/long", st), b = DuplicateFile("/b", st), a = DuplicateFile("/a", st)
        XCTAssertEqual(DuplicateSet([later, long]).kept, "/long")
        XCTAssertEqual(DuplicateSet([long, b]).kept, "/b")
        XCTAssertEqual(DuplicateSet([b, a]).kept, "/a")
        st.st_birthtimespec = timespec(tv_sec: 0, tv_nsec: 0)
        XCTAssertEqual(DuplicateSet([DuplicateFile("/0", st), later]).kept, "/a", "no creation date isn't the oldest")
    }
    func testSelectionNeverIncludesKeeperAndRemovesSmallSets() throws {
        var set = try pair()
        XCTAssertFalse(set.ticked)
        XCTAssertTrue(set.copies.isEmpty)
        set.keep(path("b")); set.keep("missing")
        XCTAssertEqual(set.kept, path("b"))
        var selection = DuplicateSelection([set])
        XCTAssertEqual(selection.totals.files, 0)
        selection.tickAll(true)
        XCTAssertEqual(selection.totals.files, 1)
        XCTAssertEqual(selection.totals.bytes, 4)
        XCTAssertEqual(selection.sets[0].safeCopies().map(\.path), [path("a")])
        selection.keep(0, path("a"))
        XCTAssertEqual(selection.sets[0].safeCopies().map(\.path), [path("b")])
        selection.tick(0, false)
        XCTAssertEqual(selection.totals.files, 0)
        selection.removeTrashed([path("b")])
        XCTAssertTrue(selection.sets.isEmpty)
    }
    /// Undo of a big batch: 1 name taken again doesn't leave the rest in the Trash, and it says so.
    func testUndoPutsBackTheRestWhenOneFails() throws {
        try write("a", Data("new".utf8)); try write("trash/a"); try write("trash/b")
        let record = UndoRecord.trashed([.init(path("a"), path("trash/a")), .init(path("b"), path("trash/b"))])
        XCTAssertThrowsError(try record.revert()) { XCTAssertTrue($0.localizedDescription.contains("1 of 2"), $0.localizedDescription) }
        XCTAssertTrue(fm.fileExists(atPath: path("b")))
        XCTAssertEqual(try String(contentsOfFile: path("a"), encoding: .utf8), "new")
        XCTAssertTrue(fm.fileExists(atPath: path("trash/a")))
    }
    func testKeeperChangedPreventsAllTrashing() throws {
        var set = try pair(); set.ticked = true
        try Data("edit".utf8).write(to: URL(fileURLWithPath: set.kept))
        XCTAssertTrue(set.safeCopies().isEmpty)
    }
    func testKeeperReplacedPreventsAllTrashing() throws {
        var set = try pair(); set.ticked = true
        try Data("same".utf8).write(to: URL(fileURLWithPath: set.kept), options: .atomic)
        XCTAssertTrue(set.safeCopies().isEmpty)
    }
    func testKeeperDeletedPreventsAllTrashing() throws {
        var set = try pair(); set.ticked = true
        try fm.removeItem(atPath: set.kept)
        XCTAssertTrue(set.safeCopies().isEmpty)
    }
    func testCopyChangedIsLeftAlone() throws {
        var set = try pair(); set.ticked = true
        let copy = try XCTUnwrap(set.copies.first)
        try Data("edit".utf8).write(to: URL(fileURLWithPath: copy.path))
        XCTAssertTrue(set.safeCopies().isEmpty)
        XCTAssertTrue(set.files.first { $0.path == set.kept }!.isUnchanged)
    }
}
