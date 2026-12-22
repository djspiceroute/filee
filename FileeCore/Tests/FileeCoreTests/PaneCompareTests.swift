import XCTest
@testable import FileeCore

final class PaneCompareTests: XCTestCase {
    private func f(_ name: String, size: Int64 = 10, modified: Double = 1_000_000, kind: FileItem.Kind = .file, package: Bool = false) -> FileItem {
        FileItem(name: name, parent: "/x", kind: kind, isPackage: package, size: size, modified: modified)
    }
    private func dir(_ name: String, modified: Double = 1_000_000) -> FileItem {
        FileItem(name: name, parent: "/x", kind: .directory, size: -1, modified: modified)
    }

    func testPresenceSizeAndDate() {
        let left = [f("same.txt"), f("only-left.txt"), f("newer.txt", modified: 2_000_000), f("bigger.txt", size: 20), dir("Folder")]
        let right = [f("same.txt"), f("only-right.txt"), f("newer.txt"), f("bigger.txt"), dir("Folder", modified: 5)]
        let r = PaneCompare.compare(left, right)
        XCTAssertEqual(r.left["same.txt"], .same)
        XCTAssertEqual(r.left["only-left.txt"], .onlyHere)
        XCTAssertEqual(r.right["only-right.txt"], .onlyHere)
        XCTAssertEqual(r.left["newer.txt"], .newer)
        XCTAssertEqual(r.right["newer.txt"], .older)
        XCTAssertEqual(r.left["bigger.txt"], .differs)
        XCTAssertEqual(r.right["bigger.txt"], .differs)
        // Folders: presence only, whatever their dates.
        XCTAssertEqual(r.left["Folder"], .notCompared)
        XCTAssertNil(r.left["only-right.txt"])
        XCTAssertEqual(r.leftCounts.same, 1)
        XCTAssertEqual(r.leftCounts.notCompared, 1)
        XCTAssertEqual(r.leftCounts.onlyHere, 1)
        XCTAssertEqual(r.leftCounts.newer, 1)
        XCTAssertEqual(r.rightCounts.older, 1)
        XCTAssertEqual(r.leftCounts.differences, 3)
        XCTAssertEqual(r.leftCounts.total, 5)
        XCTAssertFalse(r.identical)
        XCTAssertEqual(r.leftCounts.summary, "1 only here · 1 newer · 1 differs · 1 with matching details · 1 folder, contents not compared")
        XCTAssertEqual(r.rightCounts.summary, "1 only here · 1 older · 1 differs · 1 with matching details · 1 folder, contents not compared")
        XCTAssertEqual(r.leftCounts.differenceSummary, "1 only here · 1 newer · 1 differs")
        XCTAssertEqual(r.message(from: 0), "Different items: 3 here, 3 there")
    }

    func testMessageCountsEachPane() {
        // Never 1 total of both panes: "newer" here and "older" there are the same file.
        let r = PaneCompare.compare([f("a"), f("b"), f("c", size: 1)], [f("c")])
        XCTAssertEqual(r.message(from: 0), "Different items: 3 here, 1 there")
        XCTAssertEqual(r.message(from: 1), "Different items: 1 here, 3 there")
        XCTAssertEqual(PaneCompare.compare([f("a"), dir("D")], [f("a"), dir("D")]).message(from: 0), "No differences: matching details in both panes")
        XCTAssertEqual(PaneCompare.compare([dir("D")], [dir("D")]).message(from: 0), "No differences: the same folder names in both panes")
        XCTAssertEqual(PaneCompare.compare([], []).message(from: 0), "Nothing to compare")
        let folders = PaneCompare.compare([dir("D"), dir("E")], [dir("D"), dir("E")]).leftCounts
        XCTAssertEqual(folders.differenceSummary, "No differences")
        XCTAssertEqual(folders.matchSummary, "2 folders, contents not compared")
        XCTAssertFalse(PaneCompare.Mark.notCompared.isDifference)
    }

    func testToleranceAndOptions() {
        // FAT keeps times to 2 s: 1.5 s apart is the same date.
        let r = PaneCompare.compare([f("a", modified: 100)], [f("a", modified: 101.5)])
        XCTAssertEqual(r.left["a"], .same)
        XCTAssertTrue(r.identical)
        XCTAssertEqual(PaneCompare.compare([f("a", modified: 100)], [f("a", modified: 103)]).left["a"], .older)
        // Dates off: only the size counts. Sizes off: a different size is the same.
        let noDates = PaneCompare.Options(dates: false)
        XCTAssertEqual(PaneCompare.compare([f("a", modified: 100)], [f("a", modified: 900)], options: noDates).left["a"], .same)
        XCTAssertEqual(PaneCompare.compare([f("a", size: 1)], [f("a", size: 2)], options: noDates).left["a"], .differs)
        let noSizes = PaneCompare.Options(sizes: false)
        XCTAssertEqual(PaneCompare.compare([f("a", size: 1)], [f("a", size: 2)], options: noSizes).left["a"], .same)
        // An unknown date (0) never makes a file newer.
        XCTAssertEqual(PaneCompare.compare([f("a", modified: 0)], [f("a", modified: 900)]).left["a"], .same)
    }

    func testNamesCaseAndUnicode() {
        // APFS: case and NFC/NFD don't make a different name.
        let nfd = "Cafe\u{301}.txt", nfc = "Caf\u{E9}.txt"
        var r = PaneCompare.compare([f("Report.PDF"), f(nfd)], [f("report.pdf"), f(nfc)])
        XCTAssertEqual(r.left["Report.PDF"], .same)
        XCTAssertEqual(r.right["report.pdf"], .same)
        XCTAssertEqual(r.left[nfd], .same)
        XCTAssertEqual(r.right[nfc], .same)
        // Case-sensitive: different names.
        r = PaneCompare.compare([f("Report.PDF")], [f("report.pdf")], options: PaneCompare.Options(ignoreCase: false))
        XCTAssertEqual(r.left["Report.PDF"], .onlyHere)
        XCTAssertEqual(r.right["report.pdf"], .onlyHere)
        // A case-sensitive disk with "A" and "a" on the left, "a" on the right: "a" matches "a", "A" is only here.
        r = PaneCompare.compare([f("A", size: 1), f("a", size: 2)], [f("a", size: 2)])
        XCTAssertEqual(r.left["a"], .same)
        XCTAssertEqual(r.left["A"], .onlyHere)
        XCTAssertEqual(r.rightCounts.total, 1)
    }

    func testKindsAndDetail() {
        let r = PaneCompare.compare([dir("Notes")], [f("Notes")])
        XCTAssertEqual(r.left["Notes"], .differs)
        XCTAssertEqual(PaneCompare.detail(.differs, item: dir("Notes"), other: f("Notes")), "A folder here, a file in the other pane")
        // A package is a folder on disk: presence only.
        let app = f("Tool.app", size: -1, modified: 5, kind: .directory, package: true)
        XCTAssertEqual(PaneCompare.compare([app], [f("Tool.app", size: -1, modified: 9_999, kind: .directory, package: true)]).left["Tool.app"], .notCompared)
        XCTAssertEqual(PaneCompare.detail(.notCompared, item: dir("D"), other: dir("D")), "In both panes. Folder contents not compared")
        XCTAssertTrue(PaneCompare.detail(.same, item: f("a"), other: f("a")).hasPrefix("Matching details in both panes: name, size and date."))
        XCTAssertTrue(PaneCompare.detail(.same, item: f("a"), other: f("a"), options: PaneCompare.Options(dates: false)).contains(": name and size."))
        XCTAssertEqual(PaneCompare.detail(.newer, item: f("a", size: 20, modified: 9), other: f("a", size: 10)), "Newer than the other pane's copy, and bigger")
        XCTAssertEqual(PaneCompare.detail(.onlyHere, item: f("a"), other: nil), "Only in this pane")
        XCTAssertEqual(PaneCompare.Counts().summary, "Nothing to compare")
        XCTAssertTrue(PaneCompare.compare([], []).identical)
    }

    func testManyItemsIsFast() {
        let left = (0..<50_000).map { f("file \($0).txt", size: Int64($0)) }
        // Typed in steps: the 1-line closure took the type checker past its limit on CI's Xcode.
        let right = (0..<50_000).map { (i: Int) -> FileItem in
            let size: Int64 = i % 2 == 0 ? Int64(i) : Int64(i + 1)
            return f("FILE \(i).txt", size: size)
        }
        let t = Date()
        let r = PaneCompare.compare(left, right)
        XCTAssertLessThan(Date().timeIntervalSince(t), 2.0)
        XCTAssertEqual(r.leftCounts.same, 25_000)
        XCTAssertEqual(r.leftCounts.differs, 25_000)
    }

    func testSettingsDefaults() throws {
        let d = Settings()
        XCTAssertTrue(d.comparePanes)
        XCTAssertTrue(d.compareSizes)
        XCTAssertTrue(d.compareDates)
        XCTAssertTrue(d.compareIgnoreCase)
        XCTAssertFalse(d.compareDifferencesOnly)
        let s = try JSONDecoder().decode(Settings.self, from: Data(#"{"compareDates": false, "compareDifferencesOnly": true}"#.utf8))
        XCTAssertFalse(s.compareDates)
        XCTAssertTrue(s.compareDifferencesOnly)
        XCTAssertTrue(s.compareSizes)
        XCTAssertEqual(s.compareOptions, PaneCompare.Options(sizes: true, dates: false, ignoreCase: true))
    }
}
