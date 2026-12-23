import XCTest
@testable import FileeCore

/// The transfer journal (SPEC 5.6): what a crash leaves, what recovery removes or resumes, the volume checks,
/// and the quit question's words.
final class TransferJournalTests: XCTestCase {
    var root: String!
    var journal: TransferJournal!
    let fm = FileManager.default
    /// Stands in for the Trash: items move here.
    var trashed: [String] = []

    override func setUpWithError() throws {
        root = (NSTemporaryDirectory() as NSString).appendingPathComponent("filee-journal-\(UUID().uuidString)")
        for d in ["src", "dst", "journal", "trash"] {
            try fm.createDirectory(atPath: path(d), withIntermediateDirectories: true)
        }
        journal = TransferJournal(folder: URL(fileURLWithPath: path("journal")))
        trashed = []
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(atPath: root)
    }

    func path(_ rel: String) -> String { (root as NSString).appendingPathComponent(rel) }

    func touch(_ rel: String, _ text: String = "x") {
        let p = path(rel)
        try? fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        fm.createFile(atPath: p, contents: Data(text.utf8))
    }

    func exists(_ rel: String) -> Bool { fm.fileExists(atPath: path(rel)) }

    func trash(_ p: String) throws -> String {
        let to = path("trash/\(trashed.count)-\((p as NSString).lastPathComponent)")
        try fm.moveItem(atPath: p, toPath: to)
        trashed.append(p)
        return to
    }

    /// A transfer an earlier process (pid 999999, not running) left at `phase` on item `cursor`.
    func crashed(mode: String = "copy", sources: [String], cursor: Int, phase: JournalState.Phase,
                 target: String = "", landing: String = "", failed: [Int] = [], volume: String? = "VOL-1",
                 crossVolume: Bool? = nil) -> InterruptedTransfer {
        let plan = JournalPlan(mode: mode, sources: sources.map { $0.hasPrefix("/") ? $0 : path($0) }, destinationFolder: path("dst"), destinationVolume: volume,
                               destinationVolumeName: "DJ_SSD", pid: 999_999)
        let w = journal.writer(plan)
        for i in failed {
            w.begin(item: i, target: "", landing: "")
            w.finishItem(failed: true)
        }
        w.begin(item: cursor, target: target.isEmpty ? "" : path(target), landing: landing.isEmpty ? "" : path(landing),
                crossVolume: crossVolume)
        if phase != .copying { w.phase(phase) }
        w.progress(done: 1_200_000_000, total: 1_900_000_000)
        let found = journal.interrupted { _ in false }
        XCTAssertEqual(found.count, 1)
        return found[0]
    }

    // MARK: Writing

    func testFinishedTransferLeavesNoJournal() throws {
        touch("src/a.txt")
        touch("src/b.txt")
        let t = Transfer(mode: .copy, sources: [path("src/a.txt"), path("src/b.txt")], into: path("dst"))
        t.journal = journal
        XCTAssertNotNil(t.run())
        XCTAssertTrue(exists("dst/a.txt") && exists("dst/b.txt"))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: path("journal")), [])
    }

    func testCancelledTransferLeavesNoJournal() throws {
        touch("src/a.txt")
        let t = Transfer(mode: .copy, sources: [path("src/a.txt")], into: path("dst"))
        t.journal = journal
        t.cancel.cancel()
        _ = t.run()
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: path("journal")), [])
    }

    func testOwnAndRunningProcessesAreNotInterrupted() throws {
        let mine = JournalPlan(mode: "copy", sources: [path("src/a")], destinationFolder: path("dst"),
                               destinationVolume: nil, destinationVolumeName: "x")
        _ = journal.writer(mine)
        XCTAssertTrue(journal.interrupted { _ in false }.isEmpty, "this process's own transfer is running, not interrupted")
        let other = JournalPlan(mode: "copy", sources: [path("src/a")], destinationFolder: path("dst"),
                                destinationVolume: nil, destinationVolumeName: "x", pid: 999_999)
        _ = journal.writer(other)
        XCTAssertTrue(journal.interrupted { _ in true }.isEmpty, "another Filee still running it")
        XCTAssertEqual(journal.interrupted { _ in false }.count, 1)
    }

    func testStateRecordKeepsSpacesInPaths() throws {
        touch("src/my file.txt")
        let r = crashed(sources: ["src/my file.txt"], cursor: 0, phase: .copying, target: "dst/my file.txt", landing: "dst/my file.txt")
        XCTAssertEqual(r.state.landing, path("dst/my file.txt"))
        XCTAssertEqual(r.state.bytesDone, 1_200_000_000)
    }

    func testUnreadablePlanIsDropped() throws {
        try Data("{".utf8).write(to: URL(fileURLWithPath: path("journal/x.plan.json")))
        XCTAssertTrue(journal.interrupted { _ in false }.isEmpty)
        XCTAssertFalse(exists("journal/x.plan.json"))
    }

    // MARK: Recovery

    func testCopyStoppedPartWayRemovesOnlyThePartial() throws {
        touch("src/a.txt")
        touch("src/big/1.bin")
        touch("src/big/2.bin")
        touch("src/c.txt")
        touch("dst/a.txt")                 // done before the crash
        touch("dst/big/1.bin")             // the partial copy
        let r = crashed(sources: ["src/a.txt", "src/big", "src/c.txt"], cursor: 1, phase: .copying, target: "dst/big", landing: "dst/big")
        XCTAssertEqual(r.partial, path("dst/big"))
        XCTAssertEqual(r.remaining, [path("src/big"), path("src/c.txt")])
        XCTAssertEqual(r.done, 1)
        XCTAssertEqual(r.title, "Filee quit while copying")
        XCTAssertTrue(r.summary().hasPrefix("“big” (2 of 3) to DJ_SSD stopped at 63% ("), r.summary())
        XCTAssertTrue(r.summary().contains("The copied part is kept aside."))
        try r.cleanUp(trash: trash)
        XCTAssertEqual(trashed, [path("dst/big")])
        XCTAssertTrue(exists("dst/a.txt"), "the item done before the crash stays")
        XCTAssertTrue(exists("src/big/2.bin"), "the source is never touched")
        XCTAssertTrue(journal.interrupted { _ in false }.isEmpty)
    }

    func testResumeReturnsWhatIsLeftAndRetriesFailures() throws {
        for n in ["a", "b", "c", "d"] { touch("src/\(n).txt") }
        touch("dst/c.txt", "half")
        let r = crashed(sources: ["src/a.txt", "src/b.txt", "src/c.txt", "src/d.txt"], cursor: 2, phase: .copying,
                        target: "dst/c.txt", landing: "dst/c.txt", failed: [1])
        XCTAssertEqual(r.done, 1)
        let again = try r.prepareResume(trash: trash)
        XCTAssertEqual(again, [path("src/b.txt"), path("src/c.txt"), path("src/d.txt")])
        XCTAssertFalse(exists("dst/c.txt"), "the partial goes before the copy starts again")
    }

    func testSameVolumeMoveThatHappenedIsNotPartial() throws {
        touch("dst/a.txt")                  // the rename went through; the source is gone
        touch("src/b.txt")
        let r = crashed(mode: "move", sources: ["src/a.txt", "src/b.txt"], cursor: 0, phase: .copying, target: "dst/a.txt", landing: "dst/a.txt")
        XCTAssertNil(r.partial, "a moved item is whole: never removed")
        XCTAssertEqual(r.remaining, [path("src/b.txt")])
        XCTAssertEqual(r.title, "Filee quit while moving")
    }

    /// Bug 35: the original's disk is away after the crash. That says nothing about the copy, which stopped part way.
    func testACutOffMoveIsPartialWhileItsOriginalsDiskIsAway() throws {
        let gone = "/Volumes/FileeNoSuchDisk/a.txt"
        touch("dst/a.txt", "half")
        let r = crashed(mode: "move", sources: [gone], cursor: 0, phase: .copying, target: "dst/a.txt", landing: "dst/a.txt", crossVolume: true)
        XCTAssertEqual(r.partial, path("dst/a.txt"))
        XCTAssertTrue(r.sourceProblem?.contains("connect FileeNoSuchDisk") ?? false, r.sourceProblem ?? "nil")
        XCTAssertTrue(r.summary().contains("connect FileeNoSuchDisk"), r.summary())
    }

    func testACutOffReplaceIsNeverFinishedWhileItsOriginalsDiskIsAway() throws {
        touch("dst/a.txt", "old")
        touch("dst/.filee-replace-1234", "half")
        let r = crashed(mode: "move", sources: ["/Volumes/FileeNoSuchDisk/a.txt"], cursor: 0, phase: .copying, target: "dst/a.txt",
                        landing: "dst/.filee-replace-1234", crossVolume: true)
        XCTAssertNil(r.unfinishedReplace)
        XCTAssertEqual(r.partial, path("dst/.filee-replace-1234"))
    }

    /// The same, in the record of a Filee that didn't say which kind of move it was.
    func testAnOlderRecordWithItsDiskAwayIsPartialToo() throws {
        touch("dst/a.txt", "half")
        let r = crashed(mode: "move", sources: ["/Volumes/FileeNoSuchDisk/a.txt"], cursor: 0, phase: .copying, target: "dst/a.txt", landing: "dst/a.txt")
        XCTAssertEqual(r.partial, path("dst/a.txt"))
    }

    /// An older record, and the original's folder is gone too: the item may be the only one left.
    func testAnOlderRecordThatCantTellKeepsTheItem() throws {
        for resume in [false, true] {
            touch("dst/a.txt", "whole")
            touch("src/b.txt")
            let r = crashed(mode: "move", sources: ["gone/a.txt", "src/b.txt"], cursor: 0, phase: .copying, target: "dst/a.txt",
                            landing: "dst/a.txt")
            XCTAssertNil(r.partial)
            XCTAssertNil(r.unfinishedReplace)
            XCTAssertNil(r.sourceProblem)
            XCTAssertTrue(r.summary().contains("so it's kept"), r.summary())
            if resume {
                XCTAssertEqual(try r.prepareResume(trash: trash), [path("src/b.txt")])
            } else {
                try r.cleanUp(trash: trash)
            }
            XCTAssertEqual(trashed, [])
            XCTAssertEqual(try String(contentsOfFile: path("dst/a.txt")), "whole")
        }
    }

    func testAnOlderReplaceThatCantTellKeepsBothItems() throws {
        for resume in [false, true] {
            try? fm.removeItem(atPath: path("dst"))
            touch("dst/a.txt", "old")
            touch("dst/.filee-replace-1234", "whole")
            let r = crashed(mode: "move", sources: ["gone/a.txt"], cursor: 0, phase: .copying, target: "dst/a.txt",
                            landing: "dst/.filee-replace-1234")
            if resume { XCTAssertEqual(try r.prepareResume(trash: trash), []) } else { try r.cleanUp(trash: trash) }
            XCTAssertEqual(trashed, [])
            let texts = try fm.contentsOfDirectory(atPath: path("dst")).map { try String(contentsOfFile: path("dst/" + $0)) }
            XCTAssertEqual(texts.sorted(), ["old", "whole"])
            XCTAssertEqual(try String(contentsOfFile: path("dst/a.txt")), "old")
            XCTAssertFalse(exists("dst/.filee-replace-1234"), "the kept item has a name you can see")
        }
    }

    func testMoveRemovingItsOriginalKeepsTheCopy() throws {
        touch("dst/a/1.bin")
        touch("dst/a/2.bin")
        touch("src/a/2.bin")                // part of the original is left
        touch("src/b.txt")
        let r = crashed(mode: "move", sources: ["src/a", "src/b.txt"], cursor: 0, phase: .removingSource, target: "dst/a", landing: "dst/a")
        XCTAssertNil(r.partial)
        XCTAssertEqual(r.remaining, [path("src/b.txt")], "the copied item isn't moved again")
        try r.cleanUp(trash: trash)
        XCTAssertTrue(trashed.isEmpty, "the complete copy stays")
        XCTAssertTrue(r.summary(base1000: true).contains("part of the original may be left"))
    }

    func testReplaceStoppedWhileStagingKeepsTheOldItem() throws {
        touch("src/a.txt", "new")
        touch("dst/a.txt", "old")
        touch("dst/.filee-replace-1234", "ne")
        let r = crashed(sources: ["src/a.txt"], cursor: 0, phase: .copying, target: "dst/a.txt", landing: "dst/.filee-replace-1234")
        XCTAssertEqual(r.partial, path("dst/.filee-replace-1234"))
        try r.cleanUp(trash: trash)
        XCTAssertEqual(try String(contentsOfFile: path("dst/a.txt")), "old")
        XCTAssertEqual(trashed, [path("dst/.filee-replace-1234")])
    }

    func testResumeFinishesAReplaceWhoseCopyIsComplete() throws {
        touch("src/a.txt", "new")
        touch("dst/a.txt", "old")
        touch("dst/.filee-replace-1234", "new")
        let r = crashed(sources: ["src/a.txt"], cursor: 0, phase: .replacing, target: "dst/a.txt", landing: "dst/.filee-replace-1234")
        XCTAssertNil(r.partial)
        XCTAssertNotNil(r.unfinishedReplace)
        let again = try r.prepareResume(trash: trash)
        XCTAssertEqual(again, [], "the replaced item isn't copied again")
        XCTAssertEqual(try String(contentsOfFile: path("dst/a.txt")), "new")
        XCTAssertEqual(trashed, [path("dst/a.txt")], "the old item goes to the Trash, as chosen")
        XCTAssertFalse(exists("dst/.filee-replace-1234"))
    }

    func testRecoveryWorksOnADiskWithoutATrash() throws {
        let none: (String) throws -> String = { throw OperationError.noTrash(($0 as NSString).lastPathComponent) }
        touch("src/a.txt", "new")
        touch("dst/a.txt", "old")
        touch("dst/.filee-replace-1234", "new")
        let r = crashed(sources: ["src/a.txt"], cursor: 0, phase: .replacing, target: "dst/a.txt", landing: "dst/.filee-replace-1234")
        XCTAssertThrowsError(try r.prepareResume(trash: none, hasTrash: { _ in true }), "a Trash that refuses isn't no Trash")
        XCTAssertEqual(try String(contentsOfFile: path("dst/a.txt")), "old")
        XCTAssertEqual(try r.prepareResume(trash: none, hasTrash: { _ in false }), [])
        XCTAssertEqual(try String(contentsOfFile: path("dst/a.txt")), "new", "finished as the sheet said: the old one deleted")
        XCTAssertFalse(exists("dst/.filee-replace-1234"))

        touch("dst/b.txt", "hal")
        touch("src/b.txt", "half")
        let half = crashed(sources: ["src/b.txt"], cursor: 0, phase: .copying, target: "dst/b.txt", landing: "dst/b.txt")
        try half.cleanUp(trash: none)
        XCTAssertFalse(exists("dst/b.txt"), "Remove Partial Copy works there too")
    }

    /// A move to another disk removes its original last: after a crash before that, Filee says it's still there.
    func testResumeOfAMovesReplaceSaysTheOriginalStayed() throws {
        touch("src/a.txt", "new")
        touch("dst/a.txt", "old")
        touch("dst/.filee-replace-1234", "new")
        let r = crashed(mode: "move", sources: ["src/a.txt"], cursor: 0, phase: .replacing, target: "dst/a.txt", landing: "dst/.filee-replace-1234")
        XCTAssertTrue(r.summary(base1000: true).contains("The original is still in “src”"), r.summary(base1000: true))
        XCTAssertEqual(try r.prepareResume(trash: trash), [])
        XCTAssertEqual(r.originalKept, path("src/a.txt"))
        XCTAssertEqual(try String(contentsOfFile: path("src/a.txt")), "new", "never removed after a crash")
        XCTAssertEqual(try String(contentsOfFile: path("dst/a.txt")), "new")
    }

    func testSameVolumeMoveReplaceAfterItsRenameIsFinishedOrPutBack() throws {
        // The rename to the hidden landing went through; the crash came before `.replacing` was written.
        touch("dst/a.txt", "old")
        touch("dst/.filee-replace-5678", "moved")
        let r = crashed(mode: "move", sources: ["src/a.txt"], cursor: 0, phase: .copying, target: "dst/a.txt", landing: "dst/.filee-replace-5678")
        XCTAssertNil(r.partial, "the moved item is whole, never trashed")
        XCTAssertTrue(r.movedItemAside)
        XCTAssertEqual(r.remaining, [])
        try r.cleanUp(trash: trash)
        XCTAssertTrue(trashed.isEmpty)
        XCTAssertEqual(try String(contentsOfFile: path("src/a.txt")), "moved", "Put Back: where it came from")
        XCTAssertEqual(try String(contentsOfFile: path("dst/a.txt")), "old")
    }

    func testSkippedItemsAreNotResumed() throws {
        for n in ["a", "b", "c"] { touch("src/\(n).txt") }
        let plan = JournalPlan(mode: "copy", sources: ["a", "b", "c"].map { path("src/\($0).txt") }, destinationFolder: path("dst"),
                               destinationVolume: nil, destinationVolumeName: "x", pid: 999_999)
        let w = journal.writer(plan)
        w.begin(item: 0, target: path("dst/a.txt"), landing: path("dst/a.txt"))
        w.finishItem()
        w.skip(item: 1)                     // a clash answered Skip; the crash comes at the next question
        let r = journal.interrupted { _ in false }[0]
        XCTAssertEqual(r.remaining, [path("src/c.txt")])
    }

    func testDestinationOnAnotherDiskIsRefused() throws {
        touch("src/a.txt")
        let r = crashed(sources: ["src/a.txt"], cursor: 0, phase: .copying, target: "dst/a.txt", landing: "dst/a.txt")
        XCTAssertNil(r.destinationProblem { _ in "VOL-1" })
        XCTAssertEqual(r.destinationProblem { _ in "VOL-2" }, "Another disk is mounted where DJ_SSD was: Filee won't touch it")
        try fm.removeItem(atPath: path("dst"))
        XCTAssertEqual(r.destinationProblem { _ in "VOL-1" }, "“dst” isn't there: connect DJ_SSD first")
    }

    // MARK: The transfer itself

    func testTransferStopsWhenAnotherDiskTakesTheDestination() throws {
        touch("src/a.txt")
        touch("src/b.txt")
        let t = Transfer(mode: .copy, sources: [path("src/a.txt"), path("src/b.txt")], into: path("dst"))
        var calls = 0
        // The first read (at the start) and the check before item 1 see disk 1; before item 2, disk 2.
        t.volumeID = { _ in
            calls += 1
            return calls <= 2 ? "VOL-1" : "VOL-2"
        }
        _ = t.run()
        XCTAssertTrue(exists("dst/a.txt"))
        XCTAssertFalse(exists("dst/b.txt"), "nothing is copied onto the other disk")
        XCTAssertNotNil(t.stoppedReason)
    }

    // MARK: The quit and eject questions

    func testQuitQuestionWords() {
        let one = SafeQuit.Running(copying: true, items: 2, currentName: "04 Build", destination: "DJ_SSD", fraction: 0.624)
        XCTAssertEqual(SafeQuit.title([one]), "Filee is still copying 2 items")
        XCTAssertEqual(SafeQuit.detail([one], doing: "Quitting"),
                       "“04 Build” to DJ_SSD is 62% done. Quitting now would leave a half-copied item. Filee can wait, or cancel cleanly.")
        let move = SafeQuit.Running(copying: false, items: 1, currentName: "x", destination: "NAS", fraction: 0)
        XCTAssertEqual(SafeQuit.title([move]), "Filee is still moving 1 item")
        XCTAssertEqual(SafeQuit.title([one, move]), "Filee is still copying and moving 3 items")
        XCTAssertTrue(SafeQuit.detail([one, move], doing: "Ejecting").contains("1 other transfer is running."))
    }

    func testPathIsOnVolume() {
        XCTAssertTrue(SafeQuit.path("/Volumes/DJ_SSD/a", isOn: "/Volumes/DJ_SSD"))
        XCTAssertTrue(SafeQuit.path("/Volumes/DJ_SSD", isOn: "/Volumes/DJ_SSD/"))
        XCTAssertFalse(SafeQuit.path("/Volumes/DJ_SSD2/a", isOn: "/Volumes/DJ_SSD"))
    }
}
