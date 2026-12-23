@testable import FileeCore
import XCTest

/// Undo and new items as jobs of the queue (bugs 47 and 48), and tags read in the background (bug 54).
final class StepWorkTests: XCTestCase {
    private var root = ""
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = NSTemporaryDirectory() + "filee-step-" + UUID().uuidString
        for d in ["a", "b"] { try fm.createDirectory(atPath: path(d), withIntermediateDirectories: true) }
        for n in ["1", "2", "3"] { try Data(repeating: 7, count: 1000).write(to: URL(fileURLWithPath: path("b/\(n).txt"))) }
    }

    override func tearDown() { try? fm.removeItem(atPath: root) }

    private func path(_ p: String) -> String { root + "/" + p }
    private func exists(_ p: String) -> Bool { fm.fileExists(atPath: path(p)) }
    private var moved: UndoRecord { .moved(["1", "2", "3"].map { .init(path("a/\($0).txt"), path("b/\($0).txt")) }) }

    private func job(_ r: UndoRecord) -> Transfer {
        let t = Transfer(mode: .copy, sources: r.movedNow, into: path("a"))
        t.workTitle = "Undo"
        return t
    }

    func testRevertReportsItsProgress() throws {
        let t = job(moved)
        var last: OperationProgress?
        t.onProgress = { last = $0 }
        let back = try moved.revert(StepWork(t))
        XCTAssertTrue(exists("a/1.txt") && exists("a/2.txt") && exists("a/3.txt"))
        XCTAssertEqual(back.movedNow.count, 3)
        XCTAssertEqual(last?.itemsTotal, 3)
        XCTAssertEqual(last?.itemsDone, 2)
        XCTAssertEqual(last?.bytesTotal, 3000)
        XCTAssertEqual(last?.bytesDone, 2000)
    }

    func testCancelKeepsWhatIsLeftForAnotherUndo() throws {
        let stack = UndoStack()
        stack.push(moved)
        let r = try XCTUnwrap(stack.popUndo())
        let t = job(r)
        // Cancelled once the first item is on its way.
        t.onProgress = { if $0.itemsDone == 1 { t.cancel.cancel() } }
        let result = Result { try r.revert(StepWork(t)) }
        XCTAssertThrowsError(try stack.endUndo(of: r, result, since: stack.lastStep))
        t.onProgress = nil
        XCTAssertEqual(["1", "2", "3"].filter { exists("a/\($0).txt") }.count, 2)
        XCTAssertEqual(stack.redo.count, 1)
        XCTAssertNotNil(try stack.runUndo())
        XCTAssertTrue(exists("a/1.txt") && exists("a/2.txt") && exists("a/3.txt"))
    }

    func testAStepAddedMeanwhileEndsRedo() throws {
        let stack = UndoStack()
        stack.push(moved)
        let r = try XCTUnwrap(stack.popUndo())
        let since = stack.lastStep
        let other = UndoRecord.created([path("a")])
        stack.push(other)
        _ = try stack.endUndo(of: r, Result { try r.revert() }, since: since)
        XCTAssertTrue(stack.redo.isEmpty)
        XCTAssertEqual(stack.undo, [other])
    }

    func testOnly2DisksAreSlow() {
        XCTAssertFalse(moved.crossesDisks)
        XCTAssertFalse(UndoRecord.created([path("b/1.txt")]).crossesDisks)
        XCTAssertFalse(UndoRecord.moved([.init(path("a/x"), path("b/gone"))]).crossesDisks)
        #if os(macOS)
        // /dev is always a disk of its own.
        XCTAssertTrue(UndoRecord.group([.created([]), .moved([.init(path("a/null"), "/dev/null")])]).crossesDisks)
        #endif
    }

    /// An undo can put items back on several disks: the queue and the eject question need every one.
    func testUndoNamesEveryFolderItWritesInto() {
        let r = UndoRecord.group([
            .created(["/Volumes/C/all"]),
            .moved([.init("/Volumes/A/1", "/Volumes/C/all/1"), .init("/Volumes/B/2", "/Volumes/C/all/2"), .init("/Volumes/A/3", "/Volumes/C/all/3")]),
        ])
        XCTAssertEqual(r.homeFolders, ["/Volumes/A", "/Volumes/B"])
        let t = Transfer(mode: .copy, sources: r.movedNow, into: r.homeFolders[0])
        XCTAssertEqual(t.destinations, ["/Volumes/A"])
        t.otherDestinations = Array(r.homeFolders.dropFirst())
        XCTAssertEqual(t.destinations, ["/Volumes/A", "/Volumes/B"])
        XCTAssertEqual(UndoRecord.created(["/x"]).homeFolders, [])
    }

    func testNewFolderCancelledBeforeItsFirstItemLeavesNothing() {
        let items = [path("b/1.txt"), path("b/2.txt")]
        let t = Transfer(mode: .copy, sources: items, into: path("a"))
        t.cancel.cancel()
        XCTAssertThrowsError(try FileOps.newFolder(in: path("a"), name: "New", moving: items, work: StepWork(t)))
        XCTAssertFalse(exists("a/New"))
        XCTAssertTrue(exists("b/1.txt") && exists("b/2.txt"))
    }

    func testTemplateCopiedAsAJob() throws {
        let t = Transfer(mode: .copy, sources: [path("b/1.txt")], into: path("a"))
        let made = try FileOps.newFromTemplate(path("b/1.txt"), in: path("a"), work: StepWork(t))
        XCTAssertEqual(made, path("a/1.txt"))
        XCTAssertTrue(exists("a/1.txt") && exists("b/1.txt"))
    }

    func testFirstNamesKeepsTheOrder() throws {
        var paths: [String] = []
        for i in 0..<600 {
            let p = path("a/t\(i)")
            fm.createFile(atPath: p, contents: nil)
            if i % 7 == 0 { try FileTags.set(p, ["Tag \(i)", "Other"]) }
            paths.append(p)
        }
        let got = try XCTUnwrap(FileTags.firstNames(paths))
        for i in 0..<600 { XCTAssertEqual(got[i], i % 7 == 0 ? "Tag \(i)" : nil) }
        let cancel = CancelToken()
        cancel.cancel()
        XCTAssertNil(FileTags.firstNames(paths, cancel: cancel))
        XCTAssertEqual(FileTags.firstNames([])?.count, 0)
    }
}
