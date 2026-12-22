import XCTest
@testable import FileeCore

final class WorkspacesTests: XCTestCase {
    private func ws(_ name: String, _ paths: [String] = ["~/a"]) -> Workspace {
        Workspace(name: name, panes: [PaneState(tabs: paths.map { TabState(path: $0) })])
    }

    func testCleanNames() {
        XCTAssertEqual(WorkspaceList.clean("  Clients  "), "Clients")
        XCTAssertEqual(WorkspaceList.clean("Two\nlines"), "Two lines")
        XCTAssertEqual(WorkspaceList.clean("a   b\t c"), "a b c")
        XCTAssertNil(WorkspaceList.clean("   \n "))
        XCTAssertEqual(WorkspaceList.clean(String(repeating: "x", count: 100))?.count, WorkspaceList.maxNameLength)
    }

    func testUniqueAndSuggestedNames() {
        let list = [ws("Clients"), ws("Clients 2")]
        XCTAssertEqual(WorkspaceList.unique("Photos", in: list), "Photos")
        XCTAssertEqual(WorkspaceList.unique("clients", in: list), "clients 3")
        XCTAssertEqual(WorkspaceList.suggestedName(activeFolder: "/Users/me/Clients", in: list), "Clients 3")
        XCTAssertEqual(WorkspaceList.suggestedName(activeFolder: "/", in: []), "Macintosh HD")
        XCTAssertEqual(WorkspaceList.index(of: "CLIÉNTS", in: list), 0)
        let long = String(repeating: "n", count: WorkspaceList.maxNameLength)
        let next = WorkspaceList.unique(long, in: [ws(long)])
        XCTAssertEqual(next.count, WorkspaceList.maxNameLength, "the number fits inside the length limit")
        XCTAssertTrue(next.hasSuffix(" 2"))
        XCTAssertEqual(WorkspaceList.clean(next), next, "saving it doesn't cut the number off")
        XCTAssertNil(WorkspaceList.index(of: next, in: [ws(long)]))
    }

    func testSavingReplacesInPlaceOrAppends() {
        var list = [ws("A"), ws("B")]
        list = WorkspaceList.saving(ws("a", ["~/new"]), in: list)!
        XCTAssertEqual(list.map(\.name), ["a", "B"])
        XCTAssertEqual(list[0].folders, ["~/new"])
        list = WorkspaceList.saving(ws("C"), in: list)!
        XCTAssertEqual(list.map(\.name), ["a", "B", "C"])
        let full = (0..<WorkspaceList.maxCount).map { ws("W\($0)") }
        XCTAssertNil(WorkspaceList.saving(ws("one more"), in: full))
        XCTAssertNotNil(WorkspaceList.saving(ws("w3"), in: full), "saving over a name works even when full")
    }

    func testRenameAndRemove() {
        let list = [ws("A"), ws("B")]
        XCTAssertEqual(WorkspaceList.renaming("A", to: " Alpha ", in: list)?.map(\.name), ["Alpha", "B"])
        XCTAssertNil(WorkspaceList.renaming("A", to: "b", in: list), "another workspace has the name")
        XCTAssertEqual(WorkspaceList.renaming("A", to: "a", in: list)?.map(\.name), ["a", "B"], "a change of case is fine")
        XCTAssertNil(WorkspaceList.renaming("A", to: "  ", in: list))
        XCTAssertNil(WorkspaceList.renaming("Z", to: "Q", in: list))
        XCTAssertEqual(WorkspaceList.removing("b", from: list).map(\.name), ["A"])
        XCTAssertEqual(WorkspaceList.removing("Z", from: list).map(\.name), ["A", "B"])
    }

    func testReorderedRows() {
        let list = [ws("A", ["~/a"]), ws("B", ["~/b"]), ws("C", ["~/c"])]
        let moved = WorkspaceList.reordered(list, rows: [("C", "C"), ("A", "A")])
        XCTAssertEqual(moved.map(\.name), ["C", "A"], "↑ ↓ and − keep the workspaces, in the rows' order")
        XCTAssertEqual(moved[0].folders, ["~/c"])
        let renamed = WorkspaceList.reordered(list, rows: [("A", "Alpha"), ("B", ""), ("C", "alpha")])
        XCTAssertEqual(renamed.map(\.name), ["A", "B", "C"], "an empty or repeated name keeps the old one")
        XCTAssertEqual(WorkspaceList.reordered(list, rows: [("A", "Work")]).map(\.name), ["Work"])
    }

    func testSettingsTableEdits() {
        let list = [ws("A"), ws("B"), ws("C")]
        let names = ["A", "B", "C"]
        XCTAssertEqual(WorkspaceList.edited(list, before: names, after: ["A", "Bee", "C"]).map(\.name), ["A", "Bee", "C"], "a cell renamed")
        XCTAssertEqual(WorkspaceList.edited(list, before: names, after: ["B", "A", "C"]).map(\.name), ["B", "A", "C"], "↑")
        XCTAssertEqual(WorkspaceList.edited(list, before: names, after: ["A", "C"]).map(\.name), ["A", "C"], "−")
        XCTAssertEqual(WorkspaceList.edited(list, before: names, after: ["A", "", "C"]).map(\.name), ["A", "B", "C"], "emptied: the old name")
        XCTAssertEqual(WorkspaceList.edited(list, before: names, after: ["A", "c", "C"]).map(\.name), ["A", "B", "C"], "a taken name: the old one")
        let edited = WorkspaceList.edited(list, before: names, after: ["A", "Bee", "C"])
        XCTAssertEqual(edited[1].folders, list[1].folders, "a rename keeps the workspace's tabs")
    }

    func testSummaryAndFolders() {
        let w = Workspace(name: "X", panes: [PaneState(tabs: [TabState(path: "~/a"), TabState(path: "~/b")]),
                                              PaneState(tabs: [TabState(path: "~/a")])])
        XCTAssertEqual(w.summary, "3 tabs · 2 panes")
        XCTAssertEqual(w.folders, ["~/a", "~/b"])
        var single = w
        single.dualPane = false
        XCTAssertEqual(single.summary, "2 tabs · 1 pane")
    }

    func testStateRoundTripKeepsViewsAndWidths() throws {
        var s = AppState()
        s.workspaces = [Workspace(name: "Photos", panes: [PaneState(tabs: [TabState(path: "~/Pictures", view: .thumbnails, sort: .modified, ascending: false)])],
                                  activePane: 1, dualPane: false, paneSplit: 0.3, sidebarVisible: false, sidebarWidth: 300,
                                  previewVisible: true, saved: 1_000)]
        s.currentWorkspace = "Photos"
        let back = try JSONDecoder().decode(AppState.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.workspaces, s.workspaces)
        XCTAssertEqual(back.currentWorkspace, "Photos")
        let tab = back.workspaces[0].panes[0].tabs[0]
        XCTAssertEqual(tab.view, .thumbnails)
        XCTAssertEqual(tab.sort, .modified)
        XCTAssertEqual(tab.ascending, false)
    }

    func testPlainTabsStayPathOnly() throws {
        let json = String(decoding: try JSONEncoder().encode(TabState(path: "~/x")), as: UTF8.self)
        XCTAssertEqual(json, #"{"path":"~\/x"}"#, "the window's own tabs write only the path, as before")
    }

    func testLenientDecoding() throws {
        let json = """
        {"panes": [], "workspaces": [
          {"name": "Good", "panes": [{"tabs": [{"path": "~/a", "view": "hologram", "sort": "colour"}], "activeTab": 0}], "paneSplit": 7},
          {"panes": []},
          {"name": "Bare"}
        ], "currentWorkspace": 3}
        """
        let s = try JSONDecoder().decode(AppState.self, from: Data(json.utf8))
        XCTAssertEqual(s.workspaces.map(\.name), ["Good", "Bare"], "a workspace without a name is dropped, not the file")
        XCTAssertNil(s.workspaces[0].panes[0].tabs[0].view, "an unknown view is dropped, not the tab")
        XCTAssertNil(s.workspaces[0].panes[0].tabs[0].sort)
        XCTAssertEqual(s.workspaces[0].paneSplit, PaneSplit.range.upperBound)
        XCTAssertTrue(s.workspaces[1].dualPane)
        XCTAssertNil(s.currentWorkspace)
        XCTAssertEqual(AppState().workspaces, [])
    }

    func testMissingFolderExplanations() {
        let there: Set<String> = ["/", "/Users", "/Users/me", "/Users/me/Work", "/Volumes", "/Volumes/Here"]
        let gone = MissingFolder.explain("/Users/me/Work/Clients/2027", home: "/Users/me") { there.contains($0) }
        XCTAssertNil(gone.disk)
        XCTAssertEqual(gone.nearest, "/Users/me/Work")
        XCTAssertEqual(gone.title, "Folder moved or unavailable")
        XCTAssertEqual(gone.path, "~/Work/Clients/2027")
        XCTAssertTrue(gone.hint.contains("Try Again"))
        XCTAssertEqual(gone.text.components(separatedBy: "\n"), [gone.title, gone.path, gone.hint], "the path has a line of its own")
        // A line break in a folder's name never adds a line to the message.
        let odd = MissingFolder.explain("/Users/me/Work/a\nb", home: "/Users/me") { there.contains($0) }
        XCTAssertEqual(odd.text.components(separatedBy: "\n").count, 3)

        let disk = MissingFolder.explain("/Volumes/Archive 2/Shoots", home: "/Users/me") { there.contains($0) }
        XCTAssertEqual(disk.disk, "Archive 2")
        XCTAssertEqual(disk.nearest, "/Users/me")
        XCTAssertEqual(disk.title, "Disk not connected")
        XCTAssertEqual(disk.path, "/Volumes/Archive 2/Shoots")
        XCTAssertTrue(disk.hint.hasPrefix("Connect “Archive 2”, then click Try Again."), disk.hint)

        let onDisk = MissingFolder.explain("/Volumes/Here/gone", home: "/Users/me") { there.contains($0) }
        XCTAssertNil(onDisk.disk, "the disk is there: only the folder is gone")
        XCTAssertEqual(onDisk.nearest, "/Volumes/Here")
    }

    func testSettingsKey() {
        XCTAssertTrue(Settings().sidebarWorkspaces)
        XCTAssertTrue(Settings.fileText.contains("sidebarWorkspaces"))
        let off = try? JSONDecoder().decode(Settings.self, from: Data(#"{"sidebarWorkspaces": false}"#.utf8))
        XCTAssertEqual(off?.sidebarWorkspaces, false)
    }
}
