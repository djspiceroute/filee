import XCTest
@testable import FileeCore

/// The name-clash sheet's answers (SPEC 5.8): Keep Newer, Merge for folders, Apply to all, what the sheet is told.
final class ClashTests: XCTestCase {
    var root: String!
    let fm = FileManager.default

    override func setUpWithError() throws {
        root = (NSTemporaryDirectory() as NSString).appendingPathComponent("filee-clash-\(UUID().uuidString)")
        try fm.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(atPath: root)
    }

    func path(_ rel: String) -> String { (root as NSString).appendingPathComponent(rel) }

    func touch(_ rel: String, _ text: String = "x", age days: Double = 0) {
        let p = path(rel)
        try? fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        fm.createFile(atPath: p, contents: Data(text.utf8))
        if days != 0 { try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86_400)], ofItemAtPath: p) }
    }

    func text(_ rel: String) -> String? { try? String(contentsOfFile: path(rel), encoding: .utf8) }

    func names(_ rel: String) -> [String] { ((try? fm.contentsOfDirectory(atPath: path(rel))) ?? []).sorted() }

    // MARK: What the sheet is told

    func testClashReadsBothSides() throws {
        touch("src/Budget.xlsx", "new, longer", age: 0)
        touch("dst/Budget.xlsx", "old", age: 10)
        touch("src/Folder/a.txt")
        touch("src/Folder/b.txt")
        touch("dst/Folder/c.txt")
        try fm.createDirectory(atPath: path("dst/Thing.app/Contents"), withIntermediateDirectories: true)
        try fm.createDirectory(atPath: path("src/Thing.app/Contents"), withIntermediateDirectories: true)

        let file = Clash.read(source: path("src/Budget.xlsx"), target: path("dst/Budget.xlsx"), remaining: 3)
        XCTAssertEqual(file.name, "Budget.xlsx")
        XCTAssertEqual(file.source.size, 11)
        XCTAssertEqual(file.target.size, 3)
        XCTAssertEqual(file.sourceIsNewer, true)
        XCTAssertEqual(file.keepNewerResult, .replace)
        XCTAssertEqual(file.remaining, 3)
        XCTAssertFalse(file.bothFolders)

        let folder = Clash.read(source: path("src/Folder"), target: path("dst/Folder"))
        XCTAssertTrue(folder.bothFolders)
        XCTAssertEqual(folder.source.itemCount, 2)
        XCTAssertEqual(folder.target.itemCount, 1)
        XCTAssertNil(folder.source.size)

        // A package (an app) is 1 item, never merged.
        let app = Clash.read(source: path("src/Thing.app"), target: path("dst/Thing.app"))
        XCTAssertTrue(app.source.isPackage)
        XCTAssertFalse(app.bothFolders)
    }

    func testSameTimeIsNeitherNewer() {
        let now = Date()
        var c = Clash(source: .init(path: "/a/x", isFolder: false, modified: now, size: 1),
                      target: .init(path: "/b/x", isFolder: false, modified: now.addingTimeInterval(-1), size: 1))
        XCTAssertNil(c.sourceIsNewer, "within 2 s (FAT, SMB) counts as the same time")
        XCTAssertEqual(c.keepNewerResult, .skip)
        c.target.modified = now.addingTimeInterval(5)
        XCTAssertEqual(c.sourceIsNewer, false)
        c.target.modified = nil
        XCTAssertNil(c.sourceIsNewer)
    }

    func testChoicesForFoldersAndItems() {
        XCTAssertEqual(ConflictChoice.keepNewer.forFolders, .merge)
        XCTAssertEqual(ConflictChoice.merge.forItems, .keepNewer)
        XCTAssertEqual(ConflictChoice.replace.forFolders, .replace)
        XCTAssertEqual(ConflictChoice(rawValue: "keepNewer"), .keepNewer)
        XCTAssertEqual(ConflictChoice(rawValue: "merge"), .merge)
    }

    func testRemainingCountsTheTransfersOwnClashes() {
        for n in ["a", "b", "c"] { touch("src/\(n).txt"); touch("dst/\(n).txt") }
        touch("src/new.txt")
        let t = Transfer(mode: .copy, sources: ["a", "new", "b", "c"].map { path("src/\($0).txt") }, into: path("dst"))
        var seen: [Int] = []
        t.resolveClash = { c in seen.append(c.remaining); return (.skip, false) }
        _ = t.run()
        XCTAssertEqual(seen, [2, 1, 0])
    }

    // MARK: What happens to folders, on the sheet

    func testFolderNoteForAFileClash() throws {
        func note(_ remaining: Int, _ folders: Int, inside: Bool = false) -> String? {
            Clash(source: .init(path: "/a/x", isFolder: false, modified: nil, size: 1),
                  target: .init(path: "/b/x", isFolder: false, modified: nil, size: 1),
                  remaining: remaining, remainingFolders: folders, insideMerge: inside).folderNote
        }
        XCTAssertNil(note(0, 0))
        XCTAssertNil(note(4, 0), "no folder among the others: nothing to explain")
        XCTAssertEqual(note(4, 2), "2 of the other clashes are folders. With the box ticked, Keep Newer merges them "
            + "(newer files win inside), and Replace swaps each whole folder.")
        XCTAssertEqual(note(4, 1), "1 of the other clashes is a folder. With the box ticked, Keep Newer merges it "
            + "(newer files win inside), and Replace swaps the whole folder.")
        XCTAssertTrue(try XCTUnwrap(note(1, 1)).hasPrefix("The other clash is a folder."))
        XCTAssertTrue(try XCTUnwrap(note(3, 3)).hasPrefix("The other clashes are folders."))
        XCTAssertTrue(try XCTUnwrap(note(0, 1, inside: true)).hasPrefix("1 of the other clashes is a folder."),
                      "inside a merge the other files aren't counted")
    }

    func testFolderNoteForTwoFolders() throws {
        let side = Clash.Side(path: "/a/F", isFolder: true, modified: nil, size: nil)
        let alone = try XCTUnwrap(Clash(source: side, target: side).folderNote)
        XCTAssertEqual(alone, "Merge adds this folder's items to the one there, which keeps its own, and asks about each clash inside.")
        XCTAssertEqual(Clash(source: side, target: side, remaining: 2, remainingFolders: 2).folderNote, alone)
        XCTAssertEqual(Clash(source: side, target: side, remaining: 2, remainingFolders: 1).folderNote,
                       alone + " With the box ticked, it covers the other folders; files still ask.")
    }

    func testRemainingFoldersCountsOnlyRealFoldersThatClash() throws {
        touch("src/a.txt"); touch("dst/a.txt")
        touch("src/b.txt"); touch("dst/b.txt")
        touch("src/F/x.txt"); touch("dst/F/x.txt")
        touch("src/F/Deep/y.txt"); touch("dst/F/Deep/y.txt")
        touch("src/New/z.txt")
        touch("src/Half/z.txt"); touch("dst/Half")
        for d in ["src", "dst"] { try fm.createDirectory(atPath: path("\(d)/T.app/Contents"), withIntermediateDirectories: true) }
        let t = Transfer(mode: .copy, sources: ["a.txt", "b.txt", "New", "Half", "T.app", "F"].map { path("src/\($0)") }, into: path("dst"))
        var seen: [String: Int] = [:]
        t.resolveClash = { c in
            seen[(c.target.path as NSString).lastPathComponent] = c.remainingFolders
            return (c.bothFolders ? .merge : .skip, false)
        }
        _ = t.run()
        // F is the only pair of real folders at the top; inside F, "Deep" comes before x.txt.
        XCTAssertEqual(seen, ["a.txt": 1, "b.txt": 1, "Half": 1, "T.app": 1, "F": 0, "Deep": 0, "x.txt": 0, "y.txt": 0])
    }

    /// The note's promise: Keep Newer ticked on a file merges the folders, Replace ticked swaps them whole.
    func testTickedAnswersDoToFoldersWhatTheNoteSays() {
        for choice in [ConflictChoice.keepNewer, .replace] {
            let r = choice.rawValue
            touch("\(r)/src/a.txt", "new"); touch("\(r)/dst/a.txt", "old", age: 5)
            touch("\(r)/src/F/both.txt", "new"); touch("\(r)/dst/F/both.txt", "old", age: 5)
            touch("\(r)/dst/F/own.txt", "own")
            let t = Transfer(mode: .copy, sources: [path("\(r)/src/a.txt"), path("\(r)/src/F")], into: path("\(r)/dst"))
            var notes: [String?] = []
            t.resolveClash = { c in notes.append(c.folderNote); return (choice, true) }
            _ = t.run()
            XCTAssertEqual(notes.count, 1)
            XCTAssertEqual(text("\(r)/dst/F/both.txt"), "new")
            XCTAssertEqual(text("\(r)/dst/F/own.txt"), choice == .keepNewer ? "own" : nil)
        }
    }

    // MARK: Keep Newer

    func testKeepNewerReplacesOnlyOlderItems() throws {
        touch("src/newer.txt", "copy", age: 0)
        touch("dst/newer.txt", "there", age: 5)
        touch("src/older.txt", "copy", age: 5)
        touch("dst/older.txt", "there", age: 0)
        let t = Transfer(mode: .copy, sources: [path("src/newer.txt"), path("src/older.txt")], into: path("dst"))
        var asked = 0
        t.resolveClash = { _ in asked += 1; return (.keepNewer, true) }
        _ = t.run()
        XCTAssertEqual(asked, 1, "Apply to all answered the second clash")
        XCTAssertEqual(text("dst/newer.txt"), "copy")
        XCTAssertEqual(text("dst/older.txt"), "there")
        XCTAssertEqual(t.results, [path("dst/newer.txt")])
        XCTAssertEqual(names("dst"), ["newer.txt", "older.txt"], "no staging copy left behind")
    }

    func testOldResolverStillWorks() {
        touch("src/a.txt", "copy", age: 0)
        touch("dst/a.txt", "there", age: 5)
        let t = Transfer(mode: .copy, sources: [path("src/a.txt")], into: path("dst"))
        t.resolveConflict = { _ in (.keepNewer, false) }
        _ = t.run()
        XCTAssertEqual(text("dst/a.txt"), "copy")
    }

    // MARK: Merge

    func testMergeCopiesIntoTheExistingFolder() throws {
        touch("src/Shoot/a.jpg", "a new", age: 0)
        touch("src/Shoot/only-here.jpg", "new")
        touch("src/Shoot/Sub/deep.txt", "deep")
        touch("src/Shoot/.DS_Store", "copy's")
        touch("dst/Shoot/a.jpg", "a old", age: 5)
        touch("dst/Shoot/kept.jpg", "kept")
        touch("dst/Shoot/Sub/other.txt", "other")
        touch("dst/Shoot/.DS_Store", "there's")
        let t = Transfer(mode: .copy, sources: [path("src/Shoot")], into: path("dst"))
        var clashes: [Clash] = []
        t.resolveClash = { c in
            clashes.append(c)
            return (c.bothFolders ? .merge : .keepNewer, false)
        }
        let record = try XCTUnwrap(t.run())
        // Shoot, then Sub inside it, then a.jpg: never .DS_Store.
        XCTAssertEqual(clashes.map(\.name), ["Shoot", "Sub", "a.jpg"])
        XCTAssertEqual(clashes.dropFirst().allSatisfy(\.insideMerge), true)
        // macOS may rewrite or drop the folder's own .DS_Store when the old a.jpg goes to the Trash: only check
        // that the copy's never replaced it.
        XCTAssertEqual(names("dst/Shoot").filter { $0 != ".DS_Store" }, ["Sub", "a.jpg", "kept.jpg", "only-here.jpg"])
        XCTAssertEqual(names("dst/Shoot/Sub"), ["deep.txt", "other.txt"])
        XCTAssertEqual(text("dst/Shoot/a.jpg"), "a new")
        XCTAssertNotEqual(text("dst/Shoot/.DS_Store"), "copy's")
        XCTAssertEqual(t.results, [path("dst/Shoot")])
        XCTAssertTrue(t.errors.isEmpty, "\(t.errors)")
        XCTAssertEqual(names("src/Shoot"), [".DS_Store", "Sub", "a.jpg", "only-here.jpg"], "a copy leaves the source alone")

        // Undo takes away only what the merge added, and brings back the replaced a.jpg.
        _ = try record.revert()
        XCTAssertEqual(names("dst/Shoot").filter { $0 != ".DS_Store" }, ["Sub", "a.jpg", "kept.jpg"])
        XCTAssertEqual(names("dst/Shoot/Sub"), ["other.txt"])
        XCTAssertEqual(text("dst/Shoot/a.jpg"), "a old")
    }

    func testMergeMoveEmptiesAndRemovesTheSourceAndUndoPutsItBack() throws {
        touch("src/Shoot/a.jpg", "new")
        touch("src/Shoot/Sub/deep.txt", "deep")
        touch("dst/Shoot/b.jpg", "there")
        touch("dst/Shoot/Sub/other.txt", "other")
        let t = Transfer(mode: .move, sources: [path("src/Shoot")], into: path("dst"))
        t.resolveClash = { _ in (.merge, true) }
        let record = try XCTUnwrap(t.run())
        XCTAssertFalse(fm.fileExists(atPath: path("src/Shoot")), "the emptied folder goes, like Finder's Merge")
        XCTAssertEqual(names("dst/Shoot"), ["Sub", "a.jpg", "b.jpg"])
        XCTAssertEqual(names("dst/Shoot/Sub"), ["deep.txt", "other.txt"])

        _ = try record.revert()
        XCTAssertEqual(names("src/Shoot"), ["Sub", "a.jpg"])
        XCTAssertEqual(names("src/Shoot/Sub"), ["deep.txt"])
        XCTAssertEqual(names("dst/Shoot"), ["Sub", "b.jpg"])
    }

    func testMergeMoveKeepsASkippedItemsFolder() throws {
        touch("src/Shoot/a.jpg", "copy", age: 5)
        touch("dst/Shoot/a.jpg", "there", age: 0)
        let t = Transfer(mode: .move, sources: [path("src/Shoot")], into: path("dst"))
        t.resolveClash = { _ in (.keepNewer, true) }
        _ = t.run()
        XCTAssertEqual(names("src/Shoot"), ["a.jpg"], "the older copy stays where it was, and so does its folder")
        XCTAssertEqual(text("dst/Shoot/a.jpg"), "there")
    }

    func testMergeOnAFileKeepsTheNewer() {
        touch("src/a.txt", "copy", age: 0)
        touch("dst/a.txt", "there", age: 3)
        let t = Transfer(mode: .copy, sources: [path("src/a.txt")], into: path("dst"))
        t.resolveClash = { _ in (.merge, false) }
        _ = t.run()
        XCTAssertEqual(text("dst/a.txt"), "copy")
    }

    func testFolderApplyToAllMergeStillAsksAboutFiles() {
        touch("src/A/x.txt", "1")
        touch("src/B/x.txt", "1")
        touch("dst/A/x.txt", "2")
        touch("dst/B/x.txt", "2")
        let t = Transfer(mode: .copy, sources: [path("src/A"), path("src/B")], into: path("dst"))
        var asked: [String] = []
        t.resolveClash = { c in
            asked.append(c.name)
            return c.bothFolders ? (.merge, true) : (.skip, false)
        }
        _ = t.run()
        XCTAssertEqual(asked, ["A", "x.txt", "x.txt"], "B merged without asking, its file was still asked")
    }

    func testFileApplyToAllKeepBothCoversFoldersToo() {
        touch("src/A/x.txt")
        touch("src/b.txt")
        touch("dst/A/y.txt")
        touch("dst/b.txt")
        let t = Transfer(mode: .copy, sources: [path("src/b.txt"), path("src/A")], into: path("dst"))
        var asked = 0
        t.resolveClash = { _ in asked += 1; return (.keepBoth, true) }
        _ = t.run()
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(names("dst"), ["A", "A 2", "b 2.txt", "b.txt"])
    }

    func testStopInsideAMergeStops() {
        touch("src/A/1.txt", "c")
        touch("src/A/2.txt", "c")
        touch("dst/A/1.txt", "t")
        touch("dst/A/2.txt", "t")
        let t = Transfer(mode: .copy, sources: [path("src/A")], into: path("dst"))
        var asked = 0
        t.resolveClash = { c in
            if c.bothFolders { return (.merge, false) }
            asked += 1
            return (.stop, false)
        }
        _ = t.run()
        XCTAssertEqual(asked, 1)
        XCTAssertTrue(t.cancel.isCancelled)
        XCTAssertEqual(text("dst/A/2.txt"), "t")
    }

    func testMergeIsJournalledAndLeavesNoRecord() throws {
        touch("src/A/1.txt", "c")
        touch("dst/A/2.txt", "t")
        let journal = TransferJournal(folder: URL(fileURLWithPath: path("journal")))
        let t = Transfer(mode: .copy, sources: [path("src/A")], into: path("dst"))
        t.journal = journal
        t.resolveClash = { _ in (.merge, false) }
        _ = t.run()
        XCTAssertEqual(names("dst/A"), ["1.txt", "2.txt"])
        XCTAssertTrue(journal.interrupted(isRunning: { _ in false }).isEmpty, "a finished merge leaves no record")
    }

    // MARK: Review fixes

    func testATickInsideAMergeEndsWithThatMerge() {
        touch("src/A/x.txt", "a copy")
        touch("src/B/x.txt", "b copy")
        touch("dst/A/x.txt", "a there")
        touch("dst/B/x.txt", "b there")
        touch("dst/B/only-there.txt", "keep me")
        let t = Transfer(mode: .copy, sources: [path("src/A"), path("src/B")], into: path("dst"))
        var asked: [String] = []
        t.resolveClash = { c in
            asked.append(c.name)
            if c.bothFolders { return (.merge, false) }
            return (.replace, true) // "Do this for the other clashes inside" A
        }
        _ = t.run()
        XCTAssertEqual(asked, ["A", "x.txt", "B", "x.txt"], "B is asked again: A's tick stayed inside A")
        XCTAssertEqual(text("dst/B/only-there.txt"), "keep me")
    }

    func testAnUnreadableFolderFailsTheMerge() throws {
        touch("src/A/x.txt", "copy")
        touch("dst/A/y.txt", "there")
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path("src/A"))
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path("src/A")) }
        let t = Transfer(mode: .copy, sources: [path("src/A")], into: path("dst"))
        t.resolveClash = { _ in (.merge, false) }
        _ = t.run()
        XCTAssertFalse(t.errors.isEmpty)
        XCTAssertTrue(t.results.isEmpty, "not reported as copied")
    }

    func testMergeMoveUndoBringsBackEmptiedFoldersWithNothingMoved() throws {
        try fm.createDirectory(atPath: path("src/A/Empty"), withIntermediateDirectories: true)
        try fm.createDirectory(atPath: path("dst/A/Empty"), withIntermediateDirectories: true)
        let t = Transfer(mode: .move, sources: [path("src/A")], into: path("dst"))
        t.resolveClash = { _ in (.merge, true) }
        let record = try XCTUnwrap(t.run(), "an emptied folder is a change Undo can revert")
        XCTAssertFalse(fm.fileExists(atPath: path("src/A")))
        _ = try record.revert()
        XCTAssertTrue(fm.fileExists(atPath: path("src/A/Empty")))
    }

    func testResumeInsideAMergeStartsTheMergedFolderAgain() throws {
        // A crash while replacing an item inside the merged folder (2 of 3): Resume must not skip the folder.
        let plan = JournalPlan(mode: "copy", sources: [path("src/one.txt"), path("src/A"), path("src/later.txt")],
                               destinationFolder: path("dst"), destinationVolume: nil, destinationVolumeName: "Disk")
        touch("src/one.txt")
        touch("src/A/x.txt")
        touch("src/later.txt")
        touch("dst/A/.filee-replace-qa", "new x")
        touch("dst/A/x.txt", "old x")
        var state = JournalState(cursor: 1, phase: .replacing, target: path("dst/A/x.txt"), landing: path("dst/A/.filee-replace-qa"))
        state.itemSource = path("src/A/x.txt")
        let interrupted = InterruptedTransfer(plan: plan, state: state, journal: TransferJournal(folder: URL(fileURLWithPath: path("j"))))
        XCTAssertTrue(interrupted.insideMerge)
        XCTAssertEqual(interrupted.currentSource, path("src/A/x.txt"))
        XCTAssertEqual(interrupted.remaining, [path("src/A"), path("src/later.txt")])
        XCTAssertEqual(interrupted.unfinishedReplace?.target, path("dst/A/x.txt"))
    }

    func testMergeLeavesTheFolderThereItsOwnDSStore() throws {
        // No Replace (nothing goes to the Trash): the .DS_Store already there is untouched, never asked about.
        touch("src/Shoot/.DS_Store", "copy's")
        touch("src/Shoot/new.jpg", "new")
        touch("dst/Shoot/.DS_Store", "there's")
        let t = Transfer(mode: .copy, sources: [path("src/Shoot")], into: path("dst"))
        var asked: [String] = []
        t.resolveClash = { c in asked.append(c.name); return (.merge, false) }
        _ = try XCTUnwrap(t.run())
        XCTAssertEqual(asked, ["Shoot"])
        XCTAssertEqual(text("dst/Shoot/.DS_Store"), "there's")
        XCTAssertEqual(names("dst/Shoot"), [".DS_Store", "new.jpg"])
    }
}
