import XCTest
@testable import FileeCore

/// Roadmap items 18, 19 and 20: what the preview changes about a file, New's templates and names, Hide and Show.
final class FileDetailsTests: XCTestCase {
    private var dir = ""

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "filee-details-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        FinderComment.writesAttributeOnly = false
        FinderComment.setLater = nil
        DefaultApp.set = nil
        try? FileManager.default.removeItem(atPath: dir)
    }

    private func file(_ name: String, _ text: String = "x") throws -> String {
        let p = dir + "/" + name
        try text.write(toFile: p, atomically: true, encoding: .utf8)
        return p
    }

    private func item(_ name: String, kind: FileItem.Kind = .file, hidden: Bool = false) -> FileItem {
        FileItem(name: name, parent: dir, kind: kind, isHidden: hidden)
    }

    // MARK: Tags

    func testTagsRoundTripWithUndo() throws {
        let p = try file("a.txt")
        XCTAssertEqual(FileTags.names(p), [])
        try FileTags.set(p, ["Client work", "Prüfung"])
        XCTAssertEqual(FileTags.names(p), ["Client work", "Prüfung"])
        let redo = try UndoRecord.tags(p, from: [], to: ["Client work", "Prüfung"]).revert()
        XCTAssertEqual(FileTags.names(p), [])
        XCTAssertEqual(redo, .tags(p, from: ["Client work", "Prüfung"], to: []))
        _ = try redo.revert()
        XCTAssertEqual(FileTags.names(p), ["Client work", "Prüfung"])
    }

    func testToggledTagsIgnoreCase() {
        XCTAssertEqual(FileTags.toggled([], "Red"), ["Red"])
        XCTAssertEqual(FileTags.toggled(["Red", "Work"], "red"), ["Work"])
        XCTAssertEqual(FileTags.toggled(["Red"], "  "), ["Red"])
    }

    func testTagColoursAreRead() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: ["Red\n6", "Plain", "Odd\nx"], format: .binary, options: 0)
        let tags = FileTags.parseLabelled(data)
        XCTAssertEqual(tags.map(\.name), ["Red", "Plain", "Odd"])
        XCTAssertEqual(tags.map(\.label), [6, 0, 0])
    }

    func testTagsOnAMissingFileFailWithItsName() {
        XCTAssertThrowsError(try FileTags.set(dir + "/gone.txt", ["Red"])) {
            XCTAssertTrue($0.localizedDescription.hasPrefix("gone.txt: "))
        }
    }

    // MARK: The comment

    func testCommentRoundTripWithUndo() throws {
        FinderComment.writesAttributeOnly = true
        let p = try file("a.txt"), words = "“Quoted” \"text\" \\ and\na second line"
        XCTAssertEqual(FinderComment.read(p), "")
        try FinderComment.set(p, words)
        XCTAssertEqual(FinderComment.read(p), words)
        let redo = try UndoRecord.comment(p, from: "", to: words).revert()
        XCTAssertEqual(FinderComment.read(p), "")
        XCTAssertEqual(redo, .comment(p, from: words, to: ""))
    }

    func testCommentUndoGoesThroughFileeWhenItIsThere() throws {
        var asked: [String] = []
        FinderComment.setLater = { asked = [$0, $1] }
        _ = try UndoRecord.comment("/x/a.txt", from: "old", to: "new").revert()
        XCTAssertEqual(asked, ["/x/a.txt", "old"])
    }

    /// The words and the path only ever travel as arguments.
    func testCommentScriptHoldsNoWords() {
        XCTAssertTrue(FinderComment.script.contains { $0.contains("item 1 of argv") && $0.contains("item 2 of argv") })
    }

    func testFinderProblemsInWords() {
        XCTAssertEqual(FinderComment.problem("a.txt", "0:52: execution error: Not authorized to send Apple events to Finder. (-1743)"), .finderNotAllowed)
        XCTAssertEqual(FinderComment.problem("a.txt", "0:52: execution error: Finder got an error: AppleEvent timed out. (-1712)"),
                       .failed("a.txt", "Finder didn't answer, so the comment wasn't saved"))
        XCTAssertEqual(FinderComment.problem("a.txt", ""), .failed("a.txt", "Finder couldn't save the comment"))
        XCTAssertEqual(FinderComment.problem("a.txt", "1:2: execution error: Disk is full. (-34)\n"), .failed("a.txt", "Disk is full. (-34)"))
    }

    func testDefaultAppUndoPutsTheOldAppBack() throws {
        var asked: [String] = []
        DefaultApp.set = { asked = [$0, $1] }
        let redo = try UndoRecord.defaultApp("public.plain-text", from: "/Applications/A.app", to: "/Applications/B.app").revert()
        XCTAssertEqual(asked, ["public.plain-text", "/Applications/A.app"])
        XCTAssertEqual(redo, .defaultApp("public.plain-text", from: "/Applications/B.app", to: "/Applications/A.app"))
    }

    // MARK: Hide and Show

    private func flagged(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_flags & UInt32(UF_HIDDEN) != 0
    }

    func testHideAndShowWithUndo() throws {
        let a = try file("a.txt"), b = try file("b.txt")
        XCTAssertTrue(try FileOps.setHidden(a, true))
        XCTAssertFalse(try FileOps.setHidden(a, true), "already hidden: nothing to undo")
        XCTAssertTrue(flagged(a))
        try FileOps.setHidden(b, true)
        let redo = try UndoRecord.hidden([a, b], true).revert()
        XCTAssertFalse(flagged(a) || flagged(b))
        XCTAssertEqual(redo, .hidden([a, b], false))
        XCTAssertThrowsError(try FileOps.setHidden(dir + "/gone", true))
    }

    /// A link is hidden itself; what it points to stays as it was.
    func testHidingALinkLeavesItsTarget() throws {
        let a = try file("a.txt"), link = dir + "/link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: a)
        try FileOps.setHidden(link, true)
        XCTAssertTrue(flagged(link))
        XCTAssertFalse(flagged(a))
    }

    func testHideChoiceWords() {
        XCTAssertEqual(FileOps.hideChoice([item("a.txt")])?.title, "Hide File")
        XCTAssertEqual(FileOps.hideChoice([item("a.txt", hidden: true)])?.title, "Show File")
        XCTAssertEqual(FileOps.hideChoice([item("d", kind: .directory)])?.title, "Hide Folder")
        let mixed = FileOps.hideChoice([item("a.txt", hidden: true), item("b.txt"), item(".c", hidden: true)])
        XCTAssertEqual(mixed?.title, "Hide 2 Items")
        XCTAssertEqual(mixed?.hide, true)
        XCTAssertNil(FileOps.hideChoice([item(".c", hidden: true)]))
        XCTAssertNil(FileOps.hideChoice([]))
    }

    // MARK: New

    func testTemplatesByName() throws {
        for n in ["Letter.md", "Letter.txt", "Invoice.csv", ".DS_Store", "a10.txt", "a9.txt"] { _ = try file(n) }
        for d in ["v1.2 kit", "Deck.key"] { try FileManager.default.createDirectory(atPath: dir + "/" + d, withIntermediateDirectories: true) }
        try FileManager.default.createSymbolicLink(atPath: dir + "/dead.txt", withDestinationPath: dir + "/nowhere")
        let t = NewItems.templates(in: dir)
        XCTAssertEqual(t.map(\.title), ["a9", "a10", "Deck", "Invoice", "Letter.md", "Letter.txt", "v1.2 kit"])
        XCTAssertEqual(t.filter(\.isFolder).map(\.title), ["v1.2 kit"])
        XCTAssertEqual(NewItems.templates(in: dir + "/none"), [])
    }

    func testNewFromTemplateIsACopyDatedNow() throws {
        let t = try file("Invoice.csv", "item,price"), out = dir + "/out"
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000), .immutable: true], ofItemAtPath: t)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: t) }
        let a = try FileOps.newFromTemplate(t, in: out), b = try FileOps.newFromTemplate(t, in: out)
        XCTAssertEqual([a, b].map { ($0 as NSString).lastPathComponent }, ["Invoice.csv", "Invoice 2.csv"])
        XCTAssertEqual(try String(contentsOfFile: a, encoding: .utf8), "item,price")
        let attrs = try FileManager.default.attributesOfItem(atPath: a)
        XCTAssertLessThan(abs((attrs[.modificationDate] as? Date)?.timeIntervalSinceNow ?? 999), 60)
        XCTAssertEqual(attrs[.immutable] as? Bool ?? false, false)
    }

    func testTypedNames() {
        XCTAssertNil(NewItems.nameProblem("notes.md"))
        XCTAssertNil(NewItems.nameProblem(".gitignore"))
        for bad in ["", ".", "..", "a/b.txt", String(repeating: "é", count: 128)] { XCTAssertNotNil(NewItems.nameProblem(bad), bad) }
    }

    func testABlankRtfIsAValidDocument() throws {
        let p = try FileOps.newFile(in: dir, name: "memo.rtf")
        XCTAssertEqual(try String(contentsOfFile: p, encoding: .utf8), "{\\rtf1}")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: FileOps.newFile(in: dir, name: "a.py"))).count, 0)
    }
}
