import XCTest
@testable import FileeCore

/// Roadmap item 39: each folder keeps its own sort; rules and the default fill in for the rest.
final class FolderSortTests: XCTestCase {
    func testParsing() {
        XCTAssertEqual(FileSortOrder(parsing: "added descending"), FileSortOrder(.added, ascending: false))
        XCTAssertEqual(FileSortOrder(parsing: "Name Ascending"), FileSortOrder(.name, ascending: true))
        XCTAssertEqual(FileSortOrder(parsing: "size desc"), FileSortOrder(.size, ascending: false))
        XCTAssertEqual(FileSortOrder(parsing: "name, desc"), FileSortOrder(.name, ascending: false))
        // A key alone takes its natural direction.
        XCTAssertEqual(FileSortOrder(parsing: "modified"), FileSortOrder(.modified, ascending: false))
        XCTAssertEqual(FileSortOrder(parsing: "ext"), FileSortOrder(.ext, ascending: true))
        // Two keys, with or without directions.
        let kindMod = FileSortOrder(.kind, ascending: true, then: .init(.modified, ascending: false))
        XCTAssertEqual(FileSortOrder(parsing: "kind ascending, modified descending"), kindMod)
        XCTAssertEqual(FileSortOrder(parsing: "kind, modified"), kindMod)
        XCTAssertEqual(FileSortOrder(parsing: "kind asc, modified desc"), kindMod)
        XCTAssertEqual(FileSortOrder(parsing: "kind, modified descending"), kindMod)
        XCTAssertEqual(FileSortOrder(parsing: "kind ascending, modified"), kindMod)
        XCTAssertEqual(kindMod.text, "kind ascending, modified descending")
        XCTAssertEqual(FileSortOrder(parsing: kindMod.text), kindMod)
        XCTAssertEqual(FileSortOrder(.kind, ascending: true, then: .init(.kind, ascending: false)).then, nil,
                       "same key twice is dropped in init")
        XCTAssertEqual(FileSortOrder.Then(parsing: "modified descending"), .init(.modified, ascending: false))
        XCTAssertEqual(FileSortOrder.Then(parsing: "size"), .init(.size, ascending: false))
        XCTAssertNil(FileSortOrder.Then(parsing: "kind, modified"))
        for bad in ["", "colour", "name sideways", "name ascending now", "name, name", "name asc, name desc",
                    "name, size, modified", "kind, modified sideways", "kind sideways, modified", "name asc desc"] {
            XCTAssertNil(FileSortOrder(parsing: bad), bad)
        }
        XCTAssertEqual(FileSortOrder(.items, ascending: false).text, "items descending")
        XCTAssertEqual(FileSortOrder(parsing: FileSortOrder(.created, ascending: true).text), FileSortOrder(.created, ascending: true))
    }

    func testRules() {
        let base = FileSortOrder(.kind, ascending: true, then: .init(.modified, ascending: false))
        // Sort By > a key.
        XCTAssertEqual(base.picking(.kind), base, "picking the first key keeps both direction and second")
        XCTAssertEqual(base.picking(.size), FileSortOrder(.size, ascending: false), "another key starts over")
        // Plain click on a heading.
        XCTAssertEqual(base.clicking(.kind), FileSortOrder(.kind, ascending: false, then: .init(.modified, ascending: false)))
        XCTAssertEqual(base.clicking(.size), FileSortOrder(.size, ascending: false))
        // Sort By > Ascending / Descending keep the second.
        XCTAssertEqual(base.directed(ascending: false), FileSortOrder(.kind, ascending: false, then: .init(.modified, ascending: false)))
        // Shift-click on headings.
        XCTAssertEqual(FileSortOrder(.kind).shiftClicking(.modified), base)
        XCTAssertEqual(base.shiftClicking(.modified), FileSortOrder(.kind, ascending: true, then: .init(.modified, ascending: true)))
        XCTAssertEqual(base.shiftClicking(.size), FileSortOrder(.kind, ascending: true, then: .init(.size, ascending: false)))
        XCTAssertEqual(base.shiftClicking(.kind), FileSortOrder(.kind, ascending: false, then: .init(.modified, ascending: false)))
        // Then Sort By.
        XCTAssertEqual(base.thenPicking(nil), FileSortOrder(.kind, ascending: true))
        XCTAssertEqual(base.thenPicking(.kind), base, "same key can't be both")
        XCTAssertEqual(base.thenPicking(.modified), base, "picking the current second keeps its direction")
        XCTAssertEqual(base.thenPicking(.size), FileSortOrder(.kind, ascending: true, then: .init(.size, ascending: false)))
        XCTAssertEqual(base.thenPicking(.ext), FileSortOrder(.kind, ascending: true, then: .init(.ext, ascending: true)))
        XCTAssertEqual(base.thenDirected(ascending: true), FileSortOrder(.kind, ascending: true, then: .init(.modified, ascending: true)))
        XCTAssertEqual(FileSortOrder(.kind).thenDirected(ascending: true), FileSortOrder(.kind), "no effect without a second sort")
    }

    func testOwnBeatsRuleBeatsDefault() {
        let rules = ["~/Downloads": "added descending", "/tmp/x/": "size", "/tmp/two": "kind, modified"]
        let fallback = FileSortOrder(.kind, ascending: true)
        let downloads = ("~/Downloads" as String).expandingHome
        var r = FolderSort.resolve(path: downloads, own: nil, rules: rules, fallback: fallback)
        XCTAssertEqual(r.order, FileSortOrder(.added, ascending: false))
        XCTAssertEqual(r.source, .rule)
        // A trailing slash and /tmp vs /private/tmp don't matter.
        r = FolderSort.resolve(path: "/private/tmp/x", own: nil, rules: rules, fallback: fallback)
        XCTAssertEqual(r.order, FileSortOrder(.size, ascending: false))
        XCTAssertEqual(r.source, .rule)
        r = FolderSort.resolve(path: "/tmp/two", own: nil, rules: rules, fallback: fallback)
        XCTAssertEqual(r.order, FileSortOrder(.kind, ascending: true, then: .init(.modified, ascending: false)))
        XCTAssertEqual(r.source, .rule)
        // A subfolder isn't covered by its parent's rule.
        r = FolderSort.resolve(path: downloads + "/Sub", own: nil, rules: rules, fallback: fallback)
        XCTAssertEqual(r.order, fallback)
        XCTAssertEqual(r.source, .default)
        var own = FolderView()
        own.sort = .name
        own.ascending = false
        own.then = "size ascending"
        r = FolderSort.resolve(path: downloads, own: own, rules: rules, fallback: fallback)
        XCTAssertEqual(r.order, FileSortOrder(.name, ascending: false, then: .init(.size, ascending: true)))
        XCTAssertEqual(r.source, .own)
        // An unknown `then` is ignored, keeping the first sort.
        var badThen = FolderView()
        badThen.sort = .name
        badThen.ascending = false
        badThen.then = "colour sideways"
        r = FolderSort.resolve(path: downloads, own: badThen, rules: rules, fallback: fallback)
        XCTAssertEqual(r.order, FileSortOrder(.name, ascending: false))
        XCTAssertEqual(r.source, .own)
        // A `then` with no `sort` counts for nothing.
        var thenOnly = FolderView()
        thenOnly.then = "modified descending"
        XCTAssertEqual(FolderSort.resolve(path: downloads, own: thenOnly, rules: rules, fallback: fallback).source, .rule)
        // A saved view without a sort (only a view mode, say) doesn't count as its own sort.
        var viewOnly = FolderView()
        viewOnly.view = .columns
        XCTAssertEqual(FolderSort.resolve(path: downloads, own: viewOnly, rules: rules, fallback: fallback).source, .rule)
        // A bad rule is skipped.
        XCTAssertEqual(FolderSort.resolve(path: "/a", own: nil, rules: ["/a": "nonsense"], fallback: fallback).source, .default)
    }

    func testPersistenceWithAndWithoutThen() throws {
        // Old JSON without `then`.
        let oldView = try JSONDecoder().decode(FolderView.self, from: Data(#"{"sort":"kind","ascending":true}"#.utf8))
        XCTAssertEqual(oldView.sort, .kind)
        XCTAssertEqual(oldView.ascending, true)
        XCTAssertNil(oldView.then)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(oldView), as: UTF8.self).contains("then"))

        let oldTab = try JSONDecoder().decode(TabState.self, from: Data(#"{"path":"~/a","sort":"kind","ascending":false}"#.utf8))
        XCTAssertEqual(oldTab.sort, .kind)
        XCTAssertEqual(oldTab.ascending, false)
        XCTAssertNil(oldTab.then)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(oldTab), as: UTF8.self).contains("then"))

        let oldWS = try JSONDecoder().decode(Workspace.self, from: Data(#"{"name":"Old","panes":[{"tabs":[{"path":"~/a","view":"list","sort":"kind","ascending":true}],"activeTab":0}]}"#.utf8))
        XCTAssertNil(oldWS.panes[0].tabs[0].then)

        // Unknown `then` is still readable (never breaks decode).
        let oddView = try JSONDecoder().decode(FolderView.self, from: Data(#"{"sort":"kind","then":"nonsense"}"#.utf8))
        XCTAssertEqual(oddView.then, "nonsense")
        XCTAssertEqual(FolderSort.resolve(path: "/x", own: oddView, rules: [:], fallback: .name).order, FileSortOrder(.kind))

        let oddTab = try JSONDecoder().decode(TabState.self, from: Data(#"{"path":"~/a","sort":"kind","then":42}"#.utf8))
        XCTAssertNil(oddTab.then)

        // The whole state.json: an odd entry loses only its odd value, never the rest of the file.
        let state = try JSONDecoder().decode(AppState.self, from: Data(#"{"zoomSteps":3,"folders":{"~/a":{"sort":"kind","ascending":true,"then":42,"group":"kind"},"~/b":{"sort":"sideways","view":"columns","then":"size descending"}}}"#.utf8))
        XCTAssertEqual(state.zoomSteps, 3)
        XCTAssertEqual(state.folders["~/a"]?.sort, .kind)
        XCTAssertEqual(state.folders["~/a"]?.group, "kind")
        XCTAssertNil(state.folders["~/a"]?.then)
        XCTAssertNil(state.folders["~/b"]?.sort)
        XCTAssertEqual(state.folders["~/b"]?.view, .columns)

        // Round trip with `then`.
        var fv = FolderView()
        fv.sort = .kind
        fv.ascending = true
        fv.then = "modified descending"
        let fvBack = try JSONDecoder().decode(FolderView.self, from: JSONEncoder().encode(fv))
        XCTAssertEqual(fvBack, fv)

        let tab = TabState(path: "~/a", view: .list, sort: .kind, ascending: true, then: "modified descending")
        let tabBack = try JSONDecoder().decode(TabState.self, from: JSONEncoder().encode(tab))
        XCTAssertEqual(tabBack, tab)

        let ws = Workspace(name: "Two", panes: [PaneState(tabs: [tab])])
        let wsBack = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(ws))
        XCTAssertEqual(wsBack.panes[0].tabs[0].then, "modified descending")
    }

    func testSettings() throws {
        let d = Settings()
        XCTAssertEqual(d.sortBy, "name ascending")
        XCTAssertEqual(d.defaultSort, .name)
        XCTAssertEqual(d.folderSorts, ["~/Downloads": "added descending"])
        let s = try JSONDecoder().decode(Settings.self, from: Data(#"{"sortBy": "kind, modified", "folderSorts": {"/x": "kind asc, size desc"}}"#.utf8))
        XCTAssertEqual(s.sortBy, "kind ascending, modified descending")
        XCTAssertEqual(s.folderSorts, ["/x": "kind asc, size desc"])
        XCTAssertEqual(s.sort(for: "/x", own: nil).source, .rule)
        XCTAssertEqual(s.sort(for: "/x", own: nil).order, FileSortOrder(.kind, ascending: true, then: .init(.size, ascending: false)))
        XCTAssertEqual(s.sort(for: "/y", own: nil).order, FileSortOrder(.kind, ascending: true, then: .init(.modified, ascending: false)))
        let bad = try JSONDecoder().decode(Settings.self, from: Data(#"{"sortBy": "colour", "folderSorts": 3}"#.utf8))
        XCTAssertEqual(bad.sortBy, "name ascending")
        XCTAssertEqual(bad.folderSorts, FolderSort.defaultRules)
        // Round trip: what Filee writes, it reads back.
        let back = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.sortBy, s.sortBy)
        XCTAssertEqual(back.folderSorts, s.folderSorts)
    }
}
