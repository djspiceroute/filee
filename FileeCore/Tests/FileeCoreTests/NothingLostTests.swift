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
        let broken = "// mine\n{\n  \"jumps\": {\"p\": \"~/Projects\"},\n  \"fontSize\": 15,,\n}\n"
        try write(store.settingsURL.path, broken)
        XCTAssertNotNil(store.loadSettings().1)
        XCTAssertNotNil(store.saveSettings(Settings()), "it says why nothing was saved")
        XCTAssertEqual(read(store.settingsURL.path), broken)

        // Fixed: saved again, with the comment at the top.
        try write(store.settingsURL.path, broken.replacingOccurrences(of: ",,", with: ""))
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
        t.resolveConflict = { _ in (.replace, false) }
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
        ok.resolveConflict = { _ in (.replace, false) }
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
}
