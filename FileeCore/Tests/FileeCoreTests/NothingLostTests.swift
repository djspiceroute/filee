import XCTest
@testable import FileeCore

/// Files, settings and Undo steps that could be lost without a word: each test failed before its fix.
final class NothingLostTests: XCTestCase {
    var root: String!
    let fm = FileManager.default

    override func setUpWithError() throws {
        root = (NSTemporaryDirectory() as NSString).appendingPathComponent("filee-kept-\(UUID().uuidString)")
        try fm.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        DiskImage.detachAll()
        try? fm.removeItem(atPath: root)
    }

    func path(_ rel: String) -> String { (root as NSString).appendingPathComponent(rel) }

    func write(_ p: String, _ text: String) throws {
        try fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: p, atomically: true, encoding: .utf8)
    }

    func read(_ p: String) -> String? { try? String(contentsOfFile: p, encoding: .utf8) }
    func names(_ p: String) -> [String] { ((try? fm.contentsOfDirectory(atPath: p)) ?? []).sorted() }

    // MARK: settings.json

    func testSettingsWithAMistakeAreNeverWrittenOver() throws {
        let store = ConfigStore(home: URL(fileURLWithPath: path("home")))
        let broken = "// mine\n{\n  \"jumps\": {\"p\": \"~/Projects\"},\n  \"fontSize\": 15 oops\n}\n"
        try write(store.settingsURL.path, broken)
        XCTAssertNotNil(store.loadSettings().1)
        XCTAssertNotNil(store.saveSettings(Settings()), "it says why nothing was saved")
        XCTAssertEqual(read(store.settingsURL.path), broken)

        // Fixed: saved again, with the comment at the top.
        try write(store.settingsURL.path, broken.replacingOccurrences(of: " oops", with: ""))
        var (settings, err) = store.loadSettings()
        XCTAssertNil(err)
        settings.gitStatus = false
        XCTAssertNil(store.saveSettings(settings))
        XCTAssertTrue(try XCTUnwrap(read(store.settingsURL.path)).hasPrefix("// mine\n"))
        XCTAssertEqual(store.loadSettings().0, settings)
        XCTAssertEqual(settings.jumps, ["p": "~/Projects"])
    }

    func testSettingsThatCannotBeReadAreNeverWrittenOver() throws {
        let store = ConfigStore(home: URL(fileURLWithPath: path("home")))
        try write(store.settingsURL.path, "{}")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: store.settingsURL.path)
        XCTAssertNotNil(store.loadSettings().1)
        XCTAssertNotNil(store.saveSettings(Settings()))
        try fm.removeItem(at: store.settingsURL)
        XCTAssertNil(store.loadSettings().1, "no file: the defaults, and nothing wrong")
        XCTAssertNil(store.saveSettings(Settings()))
    }

    // MARK: Undo

    func testAFailedUndoStaysTheNextStep() throws {
        try write(path("b/1.txt"), "1")
        try write(path("b/2.txt"), "2")
        try write(path("a/1.txt"), "in the way")
        let s = UndoStack()
        s.push(.created([path("older.txt")]))
        try write(path("older.txt"), "older")
        s.push(.moved([.init(path("a/1.txt"), path("b/1.txt")), .init(path("a/2.txt"), path("b/2.txt"))]))

        XCTAssertThrowsError(try s.runUndo()) { XCTAssertTrue($0.localizedDescription.contains("1 of 2"), $0.localizedDescription) }
        XCTAssertEqual(read(path("a/2.txt")), "2", "the other one went back")
        XCTAssertEqual(read(path("a/1.txt")), "in the way")
        XCTAssertThrowsError(try s.runUndo(), "still in the way: the older step isn't touched")
        XCTAssertEqual(read(path("older.txt")), "older")

        try fm.removeItem(atPath: path("a/1.txt"))
        XCTAssertNotNil(try s.runUndo())
        XCTAssertEqual(read(path("a/1.txt")), "1")
        XCTAssertEqual(s.undo.count, 1)

        // Redo brings the whole step back, in 2 parts, and Undo takes it away again.
        XCTAssertNotNil(try s.runRedo())
        XCTAssertNotNil(try s.runRedo())
        XCTAssertNil(try s.runRedo())
        XCTAssertEqual(names(path("b")), ["1.txt", "2.txt"])
        XCTAssertEqual(names(path("a")), [])
    }

    func testAFailedRedoStaysTheNextStep() throws {
        try write(path("a/1.txt"), "1")
        try fm.createDirectory(atPath: path("b"), withIntermediateDirectories: true)
        let s = UndoStack()
        try fm.moveItem(atPath: path("a/1.txt"), toPath: path("b/1.txt"))
        s.push(.moved([.init(path("a/1.txt"), path("b/1.txt"))]))
        XCTAssertNotNil(try s.runUndo())
        try write(path("b/1.txt"), "in the way")
        XCTAssertThrowsError(try s.runRedo())
        XCTAssertEqual(s.redo.count, 1)
        try fm.removeItem(atPath: path("b/1.txt"))
        XCTAssertNotNil(try s.runRedo())
        XCTAssertEqual(read(path("b/1.txt")), "1")
    }

    /// Nothing can bring these back: they don't block the older steps for good.
    func testAnUndoThatNeverCanWorkGivesWay() throws {
        try write(path("older.txt"), "older")
        let s = UndoStack()
        s.push(.created([path("older.txt")]))
        s.push(.moved([.init(path("a.txt"), path("gone.txt"))]))
        XCTAssertThrowsError(try s.runUndo())
        XCTAssertEqual(s.undo, [.created([path("older.txt")])])
    }

    /// The folder goes to the Trash only once every item is out of it.
    func testUndoOfAFilledFolderKeepsTheFolderWhileAnItemIsStuck() throws {
        try write(path("a.txt"), "a")
        try write(path("b.txt"), "b")
        let made = try FileOps.newFolder(in: root, name: "New", moving: [path("a.txt"), path("b.txt")])
        try write(path("a.txt"), "in the way")
        let s = UndoStack()
        s.push(.group([.created([made.path]), .moved(made.moved)]))
        XCTAssertThrowsError(try s.runUndo())
        XCTAssertEqual(names(made.path), ["a.txt"])
        XCTAssertEqual(read(path("b.txt")), "b")
        try fm.removeItem(atPath: path("a.txt"))
        XCTAssertNotNil(try s.runUndo())
        XCTAssertEqual(read(path("a.txt")), "a")
        XCTAssertFalse(fm.fileExists(atPath: made.path))
        XCTAssertTrue(s.undo.isEmpty)
    }

    /// A batch rename that passes names on (1 to 2, 2 to 3) or swaps them goes back too.
    func testUndoOfARenameThatPassesNamesOn() throws {
        for (from, to) in [(["1", "2", "3"], ["2", "3", "4"]), (["2", "3", "4"], ["1", "2", "3"]), (["1", "2"], ["2", "1"])] {
            let folder = path("r-\(from.joined())-\(to.joined())")
            for n in from { try write(folder + "/" + n, "was \(n)") }
            let plan = RenamePlan(entries: zip(from, to).map { .init(path: folder + "/" + $0, oldName: $0, newName: $1) })
            let s = UndoStack()
            s.push(.moved(try Renamer.apply(plan)))
            for (f, t) in zip(from, to) { XCTAssertEqual(read(folder + "/" + t), "was \(f)") }
            XCTAssertNotNil(try s.runUndo())
            XCTAssertEqual(names(folder), from, "no hidden name left")
            for f in from { XCTAssertEqual(read(folder + "/" + f), "was \(f)") }
            XCTAssertNotNil(try s.runRedo())
            for (f, t) in zip(from, to) { XCTAssertEqual(read(folder + "/" + t), "was \(f)") }
        }
    }

    /// Bug 53: names swapped with other capital letters, on a disk that ignores them and on one that doesn't.
    func testUndoOfASwapWithOtherCapitals() throws {
        for (from, to) in [(["a", "b"], ["B", "A"]), (["a", "b", "c"], ["B", "C", "d"]), (["a", "b"], ["A", "B"])] {
            let folder = path("c-\(from.joined())-\(to.joined())")
            for n in from { try write(folder + "/" + n, "was \(n)") }
            let plan = RenamePlan(entries: zip(from, to).map { .init(path: folder + "/" + $0, oldName: $0, newName: $1) })
            let s = UndoStack()
            s.push(.moved(try Renamer.apply(plan)))
            XCTAssertEqual(names(folder), to.sorted())
            XCTAssertNoThrow(try s.runUndo())
            XCTAssertEqual(names(folder), from, "no hidden name left")
            for f in from { XCTAssertEqual(read(folder + "/" + f), "was \(f)") }
            XCTAssertNoThrow(try s.runRedo())
            for (f, t) in zip(from, to) { XCTAssertEqual(read(folder + "/" + t), "was \(f)") }
        }
    }

    /// Bug 50: Finder and macOS answer after Undo is done. When they refuse, the step is back, below any newer one.
    func testAnUndoThatFailsLaterIsBack() throws {
        try write(path("a.txt"), "a")
        let later = FinderComment.setLater
        defer { FinderComment.setLater = later }
        FinderComment.setLater = { _, _ in }
        let old = UndoRecord.created([path("a.txt")]), step = UndoRecord.comment(path("a.txt"), from: "", to: "note")
        func undone(_ r: UndoRecord) -> Bool { r == step }
        let s = UndoStack()
        s.push(old)
        s.push(step)
        XCTAssertNotNil(try s.runUndo())
        s.settled(failed: true, undone)
        XCTAssertEqual(s.undo, [old, step])
        XCTAssertEqual(s.redo, [])

        XCTAssertNotNil(try s.runUndo())
        let newer = UndoRecord.created([path("new")])
        s.push(newer)
        s.settled(failed: true, undone)
        XCTAssertEqual(s.undo, [old, step, newer])
        _ = s.popUndo()

        // Done: it stays undone, and a second answer changes nothing.
        XCTAssertNotNil(try s.runUndo())
        s.settled(failed: false, undone)
        s.settled(failed: true, undone)
        XCTAssertEqual(s.undo, [old])

        // Redone before the Undo failed: only the Redo's outcome counts, so the step is there once.
        XCTAssertNotNil(try s.runRedo())
        XCTAssertNotNil(try s.runUndo())
        XCTAssertNotNil(try s.runRedo())
        let again = try XCTUnwrap(s.undo.last)
        XCTAssertEqual(s.undo, [old, step])
        s.settled(failed: false) { $0 != step }
        s.settled(failed: true) { $0 == again }
        XCTAssertEqual(s.undo, [old, step], "not twice")
        s.settled(failed: false) { $0 != step }
        XCTAssertNotNil(try s.runUndo())
        s.settled(failed: false, undone)
        XCTAssertEqual(s.undo, [old])

        // The same for Redo.
        let back = try XCTUnwrap(s.redo.last)
        XCTAssertNotNil(try s.runRedo())
        XCTAssertEqual(s.undo, [old, step])
        s.settled(failed: true) { $0 == back }
        XCTAssertEqual(s.undo, [old])
        XCTAssertEqual(s.redo, [back])

        // Its file is gone: nothing to try again.
        XCTAssertNotNil(try s.runRedo())
        XCTAssertNotNil(try s.runUndo())
        s.settled(failed: true, gone: true, undone)
        XCTAssertEqual(s.undo, [old])
        XCTAssertEqual(s.redo, [])
    }

    /// 1 old name is taken: the names of the others in the chain aren't mixed up, and a later Undo and Redo do it all.
    func testAStuckRenameThatPassesNamesOnKeepsEveryName() throws {
        try write(path("a"), "was a")
        try write(path("b"), "was b")
        let plan = RenamePlan(entries: [.init(path: path("a"), oldName: "a", newName: "b"), .init(path: path("b"), oldName: "b", newName: "c")])
        let s = UndoStack()
        s.push(.moved(try Renamer.apply(plan)))
        try write(path("a"), "in the way")
        XCTAssertThrowsError(try s.runUndo())
        XCTAssertEqual(names(root), ["a", "b", "c"], "no numbered or hidden name")
        XCTAssertEqual(read(path("b")), "was a")
        XCTAssertEqual(read(path("c")), "was b")
        try fm.removeItem(atPath: path("a"))
        XCTAssertNotNil(try s.runUndo())
        XCTAssertEqual([read(path("a")), read(path("b"))], ["was a", "was b"])
        XCTAssertEqual(names(root), ["a", "b"])
        while try s.runRedo() != nil {}
        XCTAssertEqual([read(path("b")), read(path("c"))], ["was a", "was b"])
        XCTAssertEqual(names(root), ["b", "c"])
    }

    func testUndoOfAChangeOfCase() throws {
        try write(path("abc.txt"), "x")
        let to = try FileOps.rename(path("abc.txt"), to: "ABC.txt")
        let s = UndoStack()
        s.push(.moved([.init(path("abc.txt"), to)]))
        XCTAssertNotNil(try s.runUndo())
        XCTAssertEqual(names(root), ["abc.txt"])
    }

    // MARK: New Folder with Selection

    func testAFolderAndAFileInsideItGoTogether() throws {
        try write(path("open/in.txt"), "in")
        try write(path("z.txt"), "z")
        let made = try FileOps.newFolder(in: root, name: "New", moving: [path("open"), path("open/in.txt"), path("z.txt")])
        XCTAssertEqual(made.errors, [])
        XCTAssertEqual(names(made.path), ["open", "z.txt"])
        XCTAssertEqual(read(made.path + "/open/in.txt"), "in")
        XCTAssertEqual(made.moved.count, 2)
    }

    func testAnItemThatCannotMoveLeavesTheOthersUndoable() throws {
        try write(path("a.txt"), "a")
        let made = try FileOps.newFolder(in: root, name: "New", moving: [path("a.txt"), path("missing.txt")])
        XCTAssertEqual(made.moved, [.init(path("a.txt"), made.path + "/a.txt")])
        XCTAssertEqual(made.errors.count, 1)
        // None can: no empty folder left behind.
        XCTAssertThrowsError(try FileOps.newFolder(in: root, name: "None", moving: [path("missing.txt")]))
        XCTAssertFalse(fm.fileExists(atPath: path("None")))
    }

    func testTheSameNameFrom2FoldersGetsANumber() throws {
        try write(path("x/a.txt"), "x")
        try write(path("y/a.txt"), "y")
        let made = try FileOps.newFolder(in: root, name: "New", moving: [path("x/a.txt"), path("y/a.txt")])
        XCTAssertEqual(names(made.path), ["a 2.txt", "a.txt"])
    }

    // MARK: Replace on another disk

    /// The original is the last thing to go: while the old item is on its way to the Trash, it's still there.
    func testMoveAndReplaceOnAnotherDiskKeepsTheOriginalUntilTheEnd() throws {
        let disk = try DiskImage.attach(format: "APFS", in: root)
        try write(path("src/a.txt"), "new")
        try write(disk + "/a.txt", "old")
        let t = Transfer(mode: .move, sources: [path("src/a.txt")], into: disk)
        t.resolveClash = { _ in (.replace, false) }
        var originalWasThere = false
        t.trash = { [self] _ in
            originalWasThere = fm.fileExists(atPath: path("src/a.txt"))
            // Nor could it be copied back.
            chmod(path("src"), 0o555)
            throw OperationError.failed("a.txt", "the Trash is full")
        }
        XCTAssertNil(t.run())
        chmod(path("src"), 0o755)
        XCTAssertTrue(originalWasThere)
        XCTAssertEqual(read(path("src/a.txt")), "new")
        XCTAssertEqual(read(disk + "/a.txt"), "old")
        XCTAssertEqual(names(disk).filter { $0.hasPrefix(".filee") }, [], "no hidden copy left")
        XCTAssertEqual(t.unfinished, [path("src/a.txt")], "Retry offers it again")

        let ok = Transfer(mode: .move, sources: [path("src/a.txt")], into: disk)
        ok.resolveClash = { _ in (.replace, false) }
        ok.trash = { [self] p in
            try fm.moveItem(atPath: p, toPath: path("old.txt"))
            return path("old.txt")
        }
        let record = try XCTUnwrap(ok.run())
        XCTAssertEqual(ok.errors, [])
        XCTAssertEqual(read(disk + "/a.txt"), "new")
        XCTAssertFalse(fm.fileExists(atPath: path("src/a.txt")))
        _ = try record.revert()
        XCTAssertEqual(read(disk + "/a.txt"), "old")
        XCTAssertEqual(read(path("src/a.txt")), "new")
    }

    // MARK: Rename

    func testRenameNeverReplacesABrokenLink() throws {
        try write(path("a.txt"), "a")
        try fm.createSymbolicLink(atPath: path("link"), withDestinationPath: "/nowhere/at/all")
        XCTAssertThrowsError(try FileOps.rename(path("a.txt"), to: "link"))
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: path("link")), "/nowhere/at/all")
        XCTAssertEqual(read(path("a.txt")), "a")
        let plan = Renamer.check([.init(path: path("a.txt"), oldName: "a.txt", newName: "link")])
        XCTAssertEqual(plan.entries[0].problem, "Exists already")
        XCTAssertEqual(FileOps.uniqueName("link", in: root), "link 2")
    }

    func testRenameNeverReplacesTheOtherCaseOnACaseSensitiveDisk() throws {
        let disk = try DiskImage.attach(format: "Case-sensitive APFS", in: root)
        try write(disk + "/foo.txt", "lower")
        try write(disk + "/FOO.txt", "upper")
        XCTAssertThrowsError(try FileOps.rename(disk + "/foo.txt", to: "FOO.txt"))
        XCTAssertEqual(read(disk + "/foo.txt"), "lower")
        XCTAssertEqual(read(disk + "/FOO.txt"), "upper")
        let plan = Renamer.check([.init(path: disk + "/foo.txt", oldName: "foo.txt", newName: "FOO.txt")])
        XCTAssertEqual(plan.entries[0].problem, "Exists already")
        // A free name in another case still works.
        XCTAssertEqual(try FileOps.rename(disk + "/foo.txt", to: "Foo.txt"), disk + "/Foo.txt")
    }

    // MARK: Replace on a volume without a Trash, Stop inside a merge

    /// A transfer into a folder that acts like a network share's: no Trash there.
    func intoShare(_ mode: Transfer.Mode, _ sources: [String]) -> Transfer {
        let t = Transfer(mode: mode, sources: sources, into: path("share"))
        t.hasTrash = { _ in false }
        t.trash = { throw OperationError.noTrash(($0 as NSString).lastPathComponent) }
        return t
    }

    func testReplaceWithoutATrashSaysSoAndReplaces() throws {
        for mode in [Transfer.Mode.copy, .move] {
            try write(path("in/a.txt"), "new")
            try write(path("in/F/x.txt"), "new")
            try write(path("share/a.txt"), "old")
            try write(path("share/F/x.txt"), "old")
            try write(path("share/F/old only.txt"), "old")
            let t = intoShare(mode, [path("in/a.txt"), path("in/F")])
            var told: [Bool] = []
            t.resolveClash = { c in told.append(c.deletesTarget); return (.replace, false) }
            _ = t.run()
            XCTAssertEqual(told, [true, true])
            XCTAssertEqual(t.errors, [])
            XCTAssertEqual(read(path("share/a.txt")), "new")
            XCTAssertEqual(names(path("share/F")), ["x.txt"])
            XCTAssertEqual(names(path("share")), ["F", "a.txt"], "nothing hidden left behind")
            XCTAssertEqual(names(path("in")), mode == .copy ? ["F", "a.txt"] : [])
        }
    }

    func testReplaceStillFailsWhenNobodySaidThereIsNoTrash() throws {
        try write(path("in/a.txt"), "new")
        try write(path("share/a.txt"), "old")
        let t = intoShare(.move, [path("in/a.txt")])
        t.hasTrash = { _ in true }
        t.resolveClash = { c in XCTAssertFalse(c.deletesTarget); return (.replace, true) }
        _ = t.run()
        XCTAssertEqual(t.errors.count, 1)
        XCTAssertEqual(read(path("share/a.txt")), "old")
        XCTAssertEqual(read(path("in/a.txt")), "new")
        XCTAssertEqual(names(path("share")), ["a.txt"])
    }

    /// The sheet was wrong about the disk: the old item goes to its Trash all the same, and Undo brings it back.
    func testReplaceUsesATrashThatIsThereAfterAll() throws {
        try write(path("in/a.txt"), "new")
        try write(path("share/a.txt"), "old")
        let t = intoShare(.copy, [path("in/a.txt")])
        t.trash = { [self] p in
            try fm.moveItem(atPath: p, toPath: path("old.txt"))
            return path("old.txt")
        }
        t.resolveClash = { c in XCTAssertTrue(c.deletesTarget); return (.replace, false) }
        _ = t.run()
        XCTAssertEqual(read(path("share/a.txt")), "new")
        XCTAssertEqual(read(path("old.txt")), "old", "never deleted while there is a Trash")
    }

    func testATickCoversReplacesThatDeleteOnlyWhenItsSheetSaidSo() throws {
        for f in ["a.txt", "b.txt"] {
            try write(path("in/" + f), "new")
            try write(path("share/" + f), "old")
        }
        let t = intoShare(.copy, [path("in/a.txt"), path("in/b.txt")])
        var asked = 0
        t.resolveClash = { _ in asked += 1; return (.replace, true) }
        _ = t.run()
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(read(path("share/b.txt")), "new")
    }

    func testReplaceForGoodPutsTheOldFolderBackWhenTheNewOneCannotTakeItsPlace() throws {
        try write(path("share/F/x.txt"), "old")
        XCTAssertThrowsError(try FileOps.replaceForGood(path("share/F"), with: path("share/gone")))
        XCTAssertEqual(read(path("share/F/x.txt")), "old")
        XCTAssertEqual(names(path("share")), ["F"])
    }

    func testDisksHaveATrash() throws {
        XCTAssertTrue(FileOps.hasTrash(root))
        let disk = try DiskImage.attach(format: "APFS", in: root)
        XCTAssertTrue(FileOps.hasTrash(disk), "a disk whose Trash isn't made yet")
        XCTAssertEqual(names(disk).filter { $0.hasPrefix(".filee") }, [])
    }

    func testALinksTargetStartsFromItsOwnFolder() throws {
        try write(path("Targets/a.txt"), "a")
        try fm.createDirectory(atPath: path("Links/In"), withIntermediateDirectories: true)
        func link(_ at: String, _ to: String) throws -> String? {
            try fm.createSymbolicLink(atPath: path(at), withDestinationPath: to)
            return FileOps.linkTarget(path(at))
        }
        XCTAssertEqual(try link("Links/beside", "b.txt"), path("Links/b.txt"))
        XCTAssertEqual(try link("Links/full", "/usr/bin"), "/usr/bin")
        XCTAssertEqual(try XCTUnwrap(link("Links/up", "../Targets/a.txt")).suffix(14), "/Targets/a.txt")
        // Reached through a link to its folder: ".." goes up from the real one.
        try write(path("Elsewhere/x"), "x")
        try fm.createSymbolicLink(atPath: path("Elsewhere/Short"), withDestinationPath: path("Links"))
        XCTAssertEqual(read(try XCTUnwrap(FileOps.linkTarget(path("Elsewhere/Short/up")))), "a")
        XCTAssertNil(FileOps.linkTarget(path("Targets/a.txt")))
    }

    func testStopInsideAMergeLeavesTheFolderForRetry() throws {
        for f in ["1.txt", "2.txt"] {
            try write(path("src/A/" + f), "copied")
            try write(path("dst/A/" + f), "there")
        }
        try write(path("src/B.txt"), "b")
        let t = Transfer(mode: .copy, sources: [path("src/A"), path("src/B.txt")], into: path("dst"))
        // Stop at the last clash: nothing is left in the folder that could show that it isn't done.
        var files = 0
        t.resolveClash = { c in
            if c.bothFolders { return (.merge, false) }
            files += 1
            return (files == 2 ? .stop : .skip, false)
        }
        _ = t.run()
        XCTAssertEqual(files, 2)
        XCTAssertEqual(t.unfinished, [path("src/A"), path("src/B.txt")], "the folder isn't done")
        XCTAssertEqual(t.results, [])
    }

    // MARK: Moves to another disk (bugs 34, 37)

    func testAFileAddedWhileAFolderMovesIsNeverLost() throws {
        let disk = try DiskImage.attach(format: "APFS", in: root)
        try write(path("src/F/big.bin"), String(repeating: "x", count: 24 << 20))
        for replace in [false, true] {
            try? fm.removeItem(atPath: path("src/F/late.txt"))
            let t = Transfer(mode: .move, sources: [path("src/F")], into: disk)
            t.resolveClash = { _ in (.replace, false) }
            t.trash = { [self] p in
                try fm.moveItem(atPath: p, toPath: path("old"))
                return path("old")
            }
            var added = false
            // An app saves into the folder while its big file is copied.
            t.onProgress = { [self] p in
                guard !added, p.bytesDone > 0 else { return }
                added = true
                try? write(path("src/F/late.txt"), "late")
            }
            _ = t.run()
            XCTAssertTrue(added, "replace \(replace)")
            XCTAssertEqual([path("src/F/late.txt"), disk + "/F/late.txt"].compactMap(read).first, "late", "replace \(replace)")
            XCTAssertNotNil(read(disk + "/F/big.bin"))
            XCTAssertEqual(names(path("src/F")), ["big.bin", "late.txt"], "the whole original stays")
            XCTAssertEqual(t.errors.count, 1)
            XCTAssertTrue(t.errors.first?.contains("late.txt") ?? false, "\(t.errors)")
        }
    }

    func testOnlyAnUnchangedOriginalIsRemoved() throws {
        try write(path("F/a.txt"), "a")
        try write(path("F/sub/b.txt"), "b")
        try fm.createSymbolicLink(atPath: path("F/link"), withDestinationPath: "/usr/bin")
        let before = try SourceSnapshot(path("F"))
        try FileOps.copyItem(path("F"), to: path("Copy"))

        try write(path("F/sub/b.txt"), "changed")
        var went = false
        XCTAssertThrowsError(try before.remove(copy: path("Copy")) { went = true }) { e in
            guard case OperationError.sourceKept = e else { return XCTFail("\(e)") }
        }
        XCTAssertFalse(went)
        XCTAssertEqual(names(path("F")), ["a.txt", "link", "sub"])

        let again = try SourceSnapshot(path("F"))
        try FileOps.copyItem(path("F"), to: path("Again"))
        // Finder's view settings change by themselves.
        try write(path("F/.DS_Store"), "x")
        try again.remove(copy: path("Again")) { went = true }
        XCTAssertTrue(went)
        XCTAssertFalse(fm.fileExists(atPath: path("F")))
        XCTAssertTrue(fm.fileExists(atPath: "/usr/bin/true"), "a link goes, not what it leads to")
    }

    /// Bug 45: a save the date and size don't show. An app puts the old date back, or the disk keeps dates to 2 seconds.
    func testASaveTheDateDoesNotShowIsNeverLost() throws {
        for format in ["APFS", "MS-DOS FAT32", "ExFAT"] {
            let disk = try DiskImage.attach(format: format, in: root)
            // From the test's folder to a disk, and from the disk to the test's folder.
            for (from, to) in [(path("src " + format), disk), (disk + "/src", path("to " + format))] {
                try fm.createDirectory(atPath: to, withIntermediateDirectories: true)
                try write(from + "/F/a.txt", "old")
                try write(from + "/F/same.txt", "same")
                var st = stat()
                XCTAssertEqual(lstat(from + "/F/a.txt", &st), 0)
                XCTAssertThrowsError(try FileOps.moveItem(from + "/F", to: to + "/F", verify: { original, _ in
                    // Saved once it's copied, before the original goes: same size, same date.
                    let h = try XCTUnwrap(FileHandle(forWritingAtPath: original + "/a.txt"))
                    try h.write(contentsOf: Data("new".utf8))
                    try h.close()
                    var times = [st.st_atimespec, st.st_mtimespec]
                    XCTAssertEqual(utimensat(AT_FDCWD, original + "/a.txt", &times, 0), 0)
                    var now = stat()
                    XCTAssertEqual(lstat(original + "/a.txt", &now), 0)
                    XCTAssertEqual(now.st_mtimespec.tv_nsec, st.st_mtimespec.tv_nsec, "the date is the old one")
                }), "\(format) from \(from)") { e in
                    guard case OperationError.sourceKept = e else { return XCTFail("\(e)") }
                }
                XCTAssertEqual(read(from + "/F/a.txt"), "new", "\(format) from \(from)")
                XCTAssertEqual(read(from + "/F/same.txt"), "same", "the whole original stays")
                XCTAssertEqual(read(to + "/F/a.txt"), "old")
                // Not changed since: files saved a moment ago still go.
                try fm.removeItem(atPath: to + "/F")
                XCTAssertNoThrow(try FileOps.moveItem(from + "/F", to: to + "/F"), "\(format) from \(from)")
                XCTAssertFalse(fm.fileExists(atPath: from + "/F"))
                XCTAssertEqual(read(to + "/F/a.txt"), "new")
            }
        }
    }

    /// Cancel while the original is compared with its copy: the original stays whole and the copy goes.
    func testACancelBeforeTheOriginalGoesKeepsIt() throws {
        let disk = try DiskImage.attach(format: "APFS", in: root)
        try write(path("F/a.txt"), "a")
        // A date still to come: always in doubt, so its bytes are read.
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: path("F/a.txt"))
        let cancel = CancelToken()
        XCTAssertThrowsError(try FileOps.moveItem(path("F"), to: disk + "/F", cancel: cancel, verify: { _, _ in cancel.cancel() },
                                                  willRemoveSource: { XCTFail("nothing may go") })) { e in
            guard case OperationError.cancelled = e else { return XCTFail("\(e)") }
        }
        XCTAssertEqual(read(path("F/a.txt")), "a")
        XCTAssertFalse(fm.fileExists(atPath: disk + "/F"))
    }

    /// Bug 46: Undo of New Folder with Selection never throws away the only whole copy of an item from another disk.
    func testUndoOfAFilledFolderKeepsAnOnlyCopy() throws {
        let disk = try DiskImage.attach(format: "APFS", in: root)
        try write(path("locked/F/a.txt"), "a")
        try write(path("locked/c.txt"), "c")
        try write(path("open/b.txt"), "b")
        // Its items go, the folder itself can't.
        chmod(path("locked"), 0o555)
        defer { chmod(path("locked"), 0o755) }
        let made = try FileOps.newFolder(in: disk, name: "New", moving: [path("locked/F"), path("open/b.txt")])
        XCTAssertEqual(made.errors.count, 1)
        XCTAssertEqual(names(path("locked/F")), [], "part of the original is gone")
        let s = UndoStack()
        s.push(try XCTUnwrap(made.undo))
        XCTAssertNotNil(try s.runUndo())
        XCTAssertEqual(read(made.path + "/F/a.txt"), "a", "the only copy stays")
        XCTAssertEqual(read(path("open/b.txt")), "b")

        // Alone in the selection: a folder with a warning, not a failure that leaves one behind.
        try write(path("locked/F/a.txt"), "again")
        let alone = try FileOps.newFolder(in: disk, name: "Alone", moving: [path("locked/F")])
        XCTAssertNil(alone.undo)
        XCTAssertEqual(read(alone.path + "/F/a.txt"), "again")

        // The original is whole: the folder may go, copy and all.
        let whole = try FileOps.newFolder(in: disk, name: "Whole", moving: [path("locked/c.txt")])
        XCTAssertEqual(whole.undo, .group([.created([whole.path])]))
        XCTAssertEqual(read(path("locked/c.txt")), "c")
    }

    func testCancelStopsTheLookAtTheOriginal() throws {
        try write(path("F/a.txt"), "a")
        let cancel = CancelToken()
        XCTAssertNoThrow(try SourceSnapshot(path("F"), cancel: cancel))
        cancel.cancel()
        XCTAssertThrowsError(try SourceSnapshot(path("F"), cancel: cancel)) { e in
            guard case OperationError.cancelled = e else { return XCTFail("\(e)") }
        }
    }

    func testAnOriginalThatChangesWhileItGoesKeepsTheRest() throws {
        for f in ["a.txt", "b.txt", "c.txt"] { try write(path("F/" + f), "x") }
        let before = try SourceSnapshot(path("F"))
        try FileOps.copyItem(path("F"), to: path("Copy"))
        XCTAssertThrowsError(try before.remove(copy: path("Copy")) { [self] in try? write(path("F/new.txt"), "new") }) { e in
            guard case OperationError.sourcePartlyKept = e else { return XCTFail("\(e)") }
        }
        XCTAssertEqual(read(path("F/new.txt")), "new")
    }

    func testACopiedItemWhoseOriginalStaysIsNotRetried() throws {
        let disk = try DiskImage.attach(format: "APFS", in: root)
        try write(path("src/a.txt"), "a")
        chmod(path("src"), 0o555)
        defer { chmod(path("src"), 0o755) }
        let t = Transfer(mode: .move, sources: [path("src/a.txt")], into: disk)
        let record = try XCTUnwrap(t.run(), "Undo takes the copy away")
        XCTAssertEqual(t.results, [disk + "/a.txt"])
        XCTAssertEqual(t.unfinished, [], "Retry would make “a 2.txt”")
        XCTAssertEqual(t.errors.count, 1)
        _ = try record.revert()
        XCTAssertEqual(read(path("src/a.txt")), "a")
    }

    // MARK: Words the shell must not read, paths with a line break (bugs 38, 30)

    func testATerminalActionsNameIsOnlyText() throws {
        let script = path("run.command")
        let mark = path("made")
        let name = "Photos $(touch '\(mark)') `touch '\(mark)'` \"x\" \\n it's"
        try write(script, TerminalScript.text(name: name, calls: [["/bin/echo", "a b", "$HOME"]]))
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = [script]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        XCTAssertFalse(fm.fileExists(atPath: mark), "the name ran as a command")
        XCTAssertEqual(text.components(separatedBy: "\n").prefix(2), ["▶ " + name, "a b $HOME"])
    }

    func testASearchComesBackFromTheHistoryWhateverItsFolderIsCalled() throws {
        for base in ["/Users/x/Plain", "/a\nb/100% c", "/ends in return\r", "/50%0A off", "/é\r\n:1"] {
            for walk in [false, true] {
                let s = SearchSpec(text: "kind:pdf\nnew", base: base, walk: walk)
                XCTAssertEqual(SearchSpec(historyKey: s.historyKey), s)
            }
        }
        XCTAssertEqual(SearchSpec(historyKey: "filee-search:1:/a%20b\ntext"), SearchSpec(text: "text", base: "/a%20b", walk: true), "one of an older Filee")
        XCTAssertNil(SearchSpec(historyKey: "/a"))
    }

    // MARK: A transfer's speed (bug 29)

    func testWaitsAndPausesAreNotWork() {
        var c = WorkClock()
        XCTAssertEqual(c.elapsed(100), 0, "waiting for its turn")
        c.start(100)
        c.start(103)
        XCTAssertEqual(c.elapsed(105), 5)
        c.stop(105)
        c.stop(150)
        XCTAssertEqual(c.elapsed(200), 5, "paused")
        c.start(200)
        XCTAssertEqual(c.elapsed(202), 7)
    }
}
