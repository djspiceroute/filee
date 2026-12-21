import XCTest
@testable import FileeCore

/// Roadmap item 39: each folder keeps its own sort; rules and the default fill in for the rest.
final class FolderSortTests: XCTestCase {
    func testParsing() {
        XCTAssertEqual(SortOrder(parsing: "added descending"), SortOrder(.added, ascending: false))
        XCTAssertEqual(SortOrder(parsing: "Name Ascending"), SortOrder(.name, ascending: true))
        XCTAssertEqual(SortOrder(parsing: "size desc"), SortOrder(.size, ascending: false))
        XCTAssertEqual(SortOrder(parsing: "name, desc"), SortOrder(.name, ascending: false))
        // A key alone takes its natural direction.
        XCTAssertEqual(SortOrder(parsing: "modified"), SortOrder(.modified, ascending: false))
        XCTAssertEqual(SortOrder(parsing: "ext"), SortOrder(.ext, ascending: true))
        for bad in ["", "colour", "name sideways", "name ascending now"] { XCTAssertNil(SortOrder(parsing: bad), bad) }
        XCTAssertEqual(SortOrder(.items, ascending: false).text, "items descending")
        XCTAssertEqual(SortOrder(parsing: SortOrder(.created, ascending: true).text), SortOrder(.created, ascending: true))
    }

    func testOwnBeatsRuleBeatsDefault() {
        let rules = ["~/Downloads": "added descending", "/tmp/x/": "size"]
        let fallback = SortOrder(.kind, ascending: true)
        let downloads = ("~/Downloads" as String).expandingHome
        var r = FolderSort.resolve(path: downloads, own: nil, rules: rules, fallback: fallback)
        XCTAssertEqual(r.order, SortOrder(.added, ascending: false))
        XCTAssertEqual(r.source, .rule)
        // A trailing slash and /tmp vs /private/tmp don't matter.
        r = FolderSort.resolve(path: "/private/tmp/x", own: nil, rules: rules, fallback: fallback)
        XCTAssertEqual(r.order, SortOrder(.size, ascending: false))
        XCTAssertEqual(r.source, .rule)
        // A subfolder isn't covered by its parent's rule.
        r = FolderSort.resolve(path: downloads + "/Sub", own: nil, rules: rules, fallback: fallback)
        XCTAssertEqual(r.order, fallback)
        XCTAssertEqual(r.source, .default)
        var own = FolderView()
        own.sort = .name
        own.ascending = false
        r = FolderSort.resolve(path: downloads, own: own, rules: rules, fallback: fallback)
        XCTAssertEqual(r.order, SortOrder(.name, ascending: false))
        XCTAssertEqual(r.source, .own)
        // A saved view without a sort (only a view mode, say) doesn't count as its own sort.
        var viewOnly = FolderView()
        viewOnly.view = .columns
        XCTAssertEqual(FolderSort.resolve(path: downloads, own: viewOnly, rules: rules, fallback: fallback).source, .rule)
        // A bad rule is skipped.
        XCTAssertEqual(FolderSort.resolve(path: "/a", own: nil, rules: ["/a": "nonsense"], fallback: fallback).source, .default)
    }

    func testSettings() throws {
        let d = Settings()
        XCTAssertEqual(d.sortBy, "name ascending")
        XCTAssertEqual(d.defaultSort, .name)
        XCTAssertEqual(d.folderSorts, ["~/Downloads": "added descending"])
        let s = try JSONDecoder().decode(Settings.self, from: Data(#"{"sortBy": "size", "folderSorts": {"/x": "kind"}}"#.utf8))
        XCTAssertEqual(s.sortBy, "size descending")
        XCTAssertEqual(s.folderSorts, ["/x": "kind"])
        XCTAssertEqual(s.sort(for: "/x", own: nil).source, .rule)
        XCTAssertEqual(s.sort(for: "/y", own: nil).order, SortOrder(.size, ascending: false))
        let bad = try JSONDecoder().decode(Settings.self, from: Data(#"{"sortBy": "colour", "folderSorts": 3}"#.utf8))
        XCTAssertEqual(bad.sortBy, "name ascending")
        XCTAssertEqual(bad.folderSorts, FolderSort.defaultRules)
        // Round trip: what Filee writes, it reads back.
        let back = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.sortBy, s.sortBy)
        XCTAssertEqual(back.folderSorts, s.folderSorts)
    }
}
