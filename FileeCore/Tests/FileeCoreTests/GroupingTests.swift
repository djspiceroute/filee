import XCTest
@testable import FileeCore

/// Roadmap item 15: the list view's Group By (kind, date, size, tags), the settings key and the folder memory.
final class GroupingTests: XCTestCase {
    private func file(_ name: String, size: Int64 = 10, modified: Double = 0, folder: Bool = false) -> FileItem {
        FileItem(name: name, parent: "/tmp/g", kind: folder ? .directory : .file, size: folder ? -1 : size, modified: modified)
    }

    private func labels(_ items: [FileItem], _ key: GroupBy, now: Date = Date(), tags: [String: String] = [:]) -> [String] {
        Grouping.groups(items, by: key, now: now, firstTag: { tags[$0.name] }).map(\.label)
    }

    func testNoneMakesNoGroups() {
        XCTAssertTrue(Grouping.groups([file("a.txt")], by: .none).isEmpty)
        XCTAssertTrue(Grouping.groups([], by: .kind).isEmpty)
    }

    func testKindFamiliesInOrderRowsKeepTheirOrder() {
        let items = [file("sub", folder: true), file("Contract.pdf"), file("Hero loop.mp4"), file("DSC_0412.jpg"),
                     file("Brand guide.pdf"), file("Notes.txt"), file("deck.key"), file("data.csv"), file("x.zip"),
                     file("main.swift"), file("song.mp3"), file("mystery.qqq")]
        let groups = Grouping.groups(items, by: .kind)
        XCTAssertEqual(groups.map(\.title), ["Folders", "Documents", "Presentations", "Spreadsheets", "Images", "Movies",
                                             "Music", "Archives", "Code", "Other"])
        // Inside a group, the sort's order (indices ascending).
        XCTAssertEqual(groups[1].indices.map { items[$0].name }, ["Contract.pdf", "Brand guide.pdf", "Notes.txt"])
        XCTAssertEqual(groups[1].label, "Documents · 3")
        // Every item in exactly 1 group.
        XCTAssertEqual(groups.flatMap(\.indices).sorted(), Array(items.indices))
    }

    func testSizeBandsLargestFirstFoldersFirst() {
        let items = [file("tiny", size: 5), file("zero", size: 0), file("dir", folder: true), file("huge", size: 2_000_000_000),
                     file("medium", size: 5_000_000), file("large", size: 300_000_000), file("small", size: 200_000)]
        XCTAssertEqual(labels(items, .size), ["Folders · 1", "Huge (over 1 GB) · 1", "Large (100 MB to 1 GB) · 1",
                                              "Medium (1 to 100 MB) · 1", "Small (100 KB to 1 MB) · 1",
                                              "Tiny (under 100 KB) · 1", "Zero bytes · 1"])
        // A folder with its size calculated (⌃⌘S) goes by its size.
        let sized = Grouping.groups([file("dir", folder: true)], by: .size, size: { _ in 3_000_000 })
        XCTAssertEqual(sized.map(\.title), ["Medium (1 to 100 MB)"])
    }

    func testDateBandsNewestFirst() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        // Monday 21 December 2026, 15:00 UTC.
        let now = Date(timeIntervalSince1970: 1_797_865_200)
        let day = 86_400.0
        let today = cal.startOfDay(for: now).timeIntervalSince1970
        func band(_ t: Double) -> String { Grouping.dateBand(t, now: now, calendar: cal).title }
        XCTAssertEqual(band(today + 60), "Today")
        XCTAssertEqual(band(today - 60), "Yesterday")
        XCTAssertEqual(band(today - 3 * day), "Previous 7 Days")
        XCTAssertEqual(band(today - 20 * day), "Previous 30 Days")
        XCTAssertEqual(band(today - 100 * day), "Earlier This Year")
        XCTAssertEqual(band(today - 400 * day), "2025")
        XCTAssertEqual(band(0), "No Date")
        XCTAssertEqual(band(2_208_988_800), "Later") // 2040: the worst suite's date
        // 1970 (a real date of 1 second) is a year.
        XCTAssertEqual(band(1), "1970")
        let items = [file("old", modified: 1), file("new", modified: today + 10), file("none"), file("y25", modified: today - 400 * day),
                     file("future", modified: 2_208_988_800)]
        let titles = Grouping.groups(items, by: .date, now: now).map(\.title)
        XCTAssertEqual(titles.first, "Later")
        XCTAssertEqual(titles.last, "No Date")
        XCTAssertEqual(titles.count, 5)
        XCTAssertLessThan(titles.firstIndex(of: "Today")!, titles.firstIndex(of: "2025")!)
        XCTAssertLessThan(titles.firstIndex(of: "2025")!, titles.firstIndex(of: "1970")!)
    }

    func testTagsByNameNoTagsLast() {
        let items = [file("a"), file("b"), file("c"), file("d")]
        XCTAssertEqual(labels(items, .tags, tags: ["a": "Red", "b": "Blue", "d": "Red"]), ["Blue · 1", "Red · 2", "No Tags · 1"])
    }

    func testTagAttributeParsing() throws {
        let plist = try PropertyListSerialization.data(fromPropertyList: ["Red\n6", "Project X", "\n0"], format: .binary, options: 0)
        XCTAssertEqual(FileTags.parse(plist), ["Red", "Project X"])
        XCTAssertEqual(FileTags.parse(Data([1, 2, 3])), [])
        XCTAssertEqual(FileTags.names("/no/such/file"), [])
    }

    func testFileTagsReadsFinderTags() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("filee-tags-\(UUID().uuidString).txt")
        try Data("x".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(FileTags.names(url.path), [])
        // As Finder writes them: a binary plist of "Name\nColour" (URLResourceValues' tagNames setter needs macOS 26).
        let plist = try PropertyListSerialization.data(fromPropertyList: ["Green\n2", "Work"], format: .binary, options: 0)
        let set = plist.withUnsafeBytes {
            setxattr(url.path, "com.apple.metadata:_kMDItemUserTags", $0.baseAddress, plist.count, 0, 0)
        }
        XCTAssertEqual(set, 0)
        XCTAssertEqual(FileTags.names(url.path), ["Green", "Work"])
    }

    func testSettingsKeyAndFolderMemory() throws {
        XCTAssertEqual(Settings().groupBy, "none")
        let s = try JSONDecoder().decode(Settings.self, from: Data(#"{"groupBy": "kind"}"#.utf8))
        XCTAssertEqual(s.groupBy, "kind")
        // An unknown value falls back to none instead of failing the file.
        let bad = try JSONDecoder().decode(Settings.self, from: Data(#"{"groupBy": "colour"}"#.utf8))
        XCTAssertEqual(bad.groupBy, "none")
        XCTAssertTrue(Settings.fileText.contains("groupBy"))
        var f = FolderView()
        f.group = "date"
        let back = try JSONDecoder().decode(FolderView.self, from: JSONEncoder().encode(f))
        XCTAssertEqual(back.group, "date")
        // An old state.json (no group) still reads.
        XCTAssertNil(try JSONDecoder().decode(FolderView.self, from: Data(#"{"sort": "name"}"#.utf8)).group)
    }
}
