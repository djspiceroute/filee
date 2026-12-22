import XCTest
@testable import FileeCore

/// Navigation (SPEC 3 and 6, Keep list PR 5): Locations' cloud names, the drive bar's memory, Recent folders, tags.
final class NavigationTests: XCTestCase {
    var root: String!
    let fm = FileManager.default

    override func setUpWithError() throws {
        root = (NSTemporaryDirectory() as NSString).appendingPathComponent("filee-nav-\(UUID().uuidString)")
        try fm.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? fm.removeItem(atPath: root) }

    func testCloudFolderNames() {
        func p(_ n: String) -> String { let r = CloudLocation.parse(folderName: n); return r.account.isEmpty ? r.provider : r.provider + " | " + r.account }
        XCTAssertEqual(p("GoogleDrive-me@gmail.com"), "Google Drive | me@gmail.com")
        XCTAssertEqual(p("OneDrive-Personal"), "OneDrive | Personal")
        XCTAssertEqual(p("OneDrive-SharedLibraries-Acme"), "OneDrive | SharedLibraries Acme")
        XCTAssertEqual(p("Dropbox"), "Dropbox")
        XCTAssertEqual(p("Box-Box"), "Box")
        XCTAssertEqual(p("SynologyDrive-nas"), "Synology Drive | nas")
        XCTAssertEqual(p("SomeNewCloud"), "Some New Cloud")
        XCTAssertEqual(CloudLocation.Entry(path: "/x", provider: "Google Drive", account: "me@gmail.com").title, "Google Drive (me@gmail.com)")
        XCTAssertEqual(CloudLocation.Entry(path: "/x", provider: "Dropbox", account: "").title, "Dropbox")
    }

    /// A dated copy of iCloud Drive that macOS left in CloudStorage: "iCloud", never "i Cloud", told apart from the real
    /// one, its date as macOS wrote it (a narrow space before PM), and still listed, since it can hold files.
    func testOldICloudDriveCopy() throws {
        let name = "iCloudDrive-iCloudDrive (8-2-26 5:34\u{202F}PM)"
        let old = CloudLocation.parse(folderName: name)
        XCTAssertEqual(old.provider, "Old iCloud")
        XCTAssertEqual(old.account, "8-2-26 5:34\u{202F}PM")
        XCTAssertEqual(CloudLocation.symbol(provider: old.provider), "icloud")
        XCTAssertEqual(CloudLocation.parse(folderName: "iCloudDrive").provider, "iCloud Drive")
        XCTAssertEqual(CloudLocation.parse(folderName: "iCloudDrive-iCloudDrive").account, "")

        let copy = ((root as NSString).appendingPathComponent("Library/CloudStorage") as NSString).appendingPathComponent(name)
        try fm.createDirectory(atPath: copy, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: CloudLocation.iCloudDrive(home: root), withIntermediateDirectories: true)
        let list = CloudLocation.list(home: root)
        XCTAssertEqual(list.map(\.provider), ["iCloud Drive", "Old iCloud"])
        XCTAssertEqual(list.map(\.path), [CloudLocation.iCloudDrive(home: root), copy])
    }

    func testCloudList() throws {
        let storage = (root as NSString).appendingPathComponent("Library/CloudStorage")
        for n in ["OneDrive-Personal", "GoogleDrive-b@x.com", "GoogleDrive-a@x.com", ".hidden"] {
            try fm.createDirectory(atPath: (storage as NSString).appendingPathComponent(n), withIntermediateDirectories: true)
        }
        // A stray file there isn't a location.
        fm.createFile(atPath: (storage as NSString).appendingPathComponent("notes.txt"), contents: Data())
        try fm.createDirectory(atPath: (root as NSString).appendingPathComponent("Dropbox"), withIntermediateDirectories: true)
        try fm.createDirectory(atPath: CloudLocation.iCloudDrive(home: root), withIntermediateDirectories: true)
        let list = CloudLocation.list(home: root)
        XCTAssertEqual(list.map(\.title), ["Dropbox", "Google Drive (a@x.com)", "Google Drive (b@x.com)", "iCloud Drive", "OneDrive (Personal)"])
        XCTAssertEqual(list.first?.path, (root as NSString).appendingPathComponent("Dropbox"))
        // A Dropbox in CloudStorage hides the legacy ~/Dropbox: 1 row per provider account.
        try fm.createDirectory(atPath: (storage as NSString).appendingPathComponent("Dropbox"), withIntermediateDirectories: true)
        let again = CloudLocation.list(home: root)
        XCTAssertEqual(again.filter { $0.provider == "Dropbox" }.map(\.path), [(storage as NSString).appendingPathComponent("Dropbox")])
        // Nothing there: no locations, no error.
        XCTAssertEqual(CloudLocation.list(home: (root as NSString).appendingPathComponent("nobody")), [])
    }

    func testVolumeRoots() {
        let roots = ["/", "/Volumes/Backup", "/Volumes/Backup 2", "/Volumes/Backup/Nested"]
        XCTAssertEqual(VolumeMemory.root(of: "/Users/me/Projects", roots: roots), "/")
        XCTAssertEqual(VolumeMemory.root(of: "/Volumes/Backup", roots: roots), "/Volumes/Backup")
        XCTAssertEqual(VolumeMemory.root(of: "/Volumes/Backup/Photos", roots: roots), "/Volumes/Backup")
        // Whole names count: "Backup 2" isn't inside "Backup".
        XCTAssertEqual(VolumeMemory.root(of: "/Volumes/Backup 2/x", roots: roots), "/Volumes/Backup 2")
        XCTAssertEqual(VolumeMemory.root(of: "/Volumes/Backup/Nested/y", roots: roots), "/Volumes/Backup/Nested")
        XCTAssertEqual(VolumeMemory.root(of: "/Volumes/Gone/z", roots: roots), "/")
    }

    func testDriveTargets() {
        let roots = ["/", "/Volumes/Backup"]
        let home = "/Users/me"
        let memory = ["/Volumes/Backup": "/Volumes/Backup/Photos/2026", "/": "/Users/me/Projects"]
        let all: (String) -> Bool = { _ in true }
        func target(_ root: String, from current: String, _ m: [String: String] = memory, exists: @escaping (String) -> Bool = all) -> String {
            VolumeMemory.target(root: root, current: current, roots: roots, memory: m, home: home, exists: exists)
        }
        // Another drive: its last folder.
        XCTAssertEqual(target("/Volumes/Backup", from: "/Users/me/Projects"), "/Volumes/Backup/Photos/2026")
        XCTAssertEqual(target("/", from: "/Volumes/Backup/Photos"), "/Users/me/Projects")
        // Never been there, or the folder went: the top (home for the startup disk).
        XCTAssertEqual(target("/Volumes/Backup", from: "/Users/me", [:]), "/Volumes/Backup")
        XCTAssertEqual(target("/", from: "/Volumes/Backup", [:]), home)
        XCTAssertEqual(target("/Volumes/Backup", from: "/Users/me", exists: { $0 != "/Volumes/Backup/Photos/2026" }), "/Volumes/Backup")
        // Already on that drive: its top, then (startup disk) the disk itself.
        XCTAssertEqual(target("/Volumes/Backup", from: "/Volumes/Backup/Photos"), "/Volumes/Backup")
        XCTAssertEqual(target("/", from: "/Users/me/Projects"), home)
        XCTAssertEqual(target("/", from: home), "/")
        // A remembered folder that is now on another volume (a mount point reused) doesn't count.
        XCTAssertEqual(target("/", from: "/Volumes/Backup", ["/": "/Volumes/Backup/x"]), home)
    }

    func testVolumeMemory() {
        let roots = ["/", "/Volumes/Backup"]
        var m = VolumeMemory.remember("/Volumes/Backup/Photos", roots: roots, in: [:])
        m = VolumeMemory.remember("/Users/me/Projects", roots: roots, in: m)
        XCTAssertEqual(m, ["/Volumes/Backup": "/Volumes/Backup/Photos", "/": "/Users/me/Projects"])
        // Past the limit, volumes that aren't mounted go first.
        var many: [String: String] = [:]
        for i in 0..<5 { many["/Volumes/Old\(i)"] = "/Volumes/Old\(i)/a" }
        let kept = VolumeMemory.remember("/Volumes/Backup/b", roots: roots, in: many, limit: 3)
        XCTAssertEqual(kept.count, 3)
        XCTAssertEqual(kept["/Volumes/Backup"], "/Volumes/Backup/b")
    }

    func testRecentFolders() {
        var list: [String] = []
        for p in ["~/A", "~/B", "~/A", "/tmp"] { list = RecentFolders.add(p, to: list) }
        XCTAssertEqual(list, ["/tmp", "~/A", "~/B"])
        var long: [String] = []
        for i in 0..<40 { long = RecentFolders.add("~/F\(i)", to: long) }
        XCTAssertEqual(long.count, 30)
        XCTAssertEqual(long.first, "~/F39")
        XCTAssertEqual(RecentFolders.shown(long, count: 3, exists: { $0 != "~/F38" }), ["~/F39", "~/F37", "~/F36"])
    }

    func testTags() {
        XCTAssertEqual(FinderTags.sidebarOrder, [6, 7, 5, 2, 4, 3, 1])
        XCTAssertEqual(FinderTags.searchText("Red"), "tag:Red")
        XCTAssertEqual(FinderTags.searchText("Work Stuff"), "tag:\"Work Stuff\"")
        let q = SearchQuery.parse(FinderTags.searchText("Work Stuff"))
        XCTAssertEqual(q.tags, ["Work Stuff"])
        XCTAssertTrue(q.names.isEmpty)
        XCTAssertFalse(q.isEmpty)
        XCTAssertTrue(q.needsSpotlight)
        XCTAssertEqual(q.spotlightPredicate.predicateFormat, NSPredicate(format: "kMDItemUserTags ==[c] %@", "Work Stuff").predicateFormat)
        let two = SearchQuery.parse("tag:Red,Blue tag:Red invoice")
        XCTAssertEqual(two.tags, ["Red", "Blue"])
        XCTAssertEqual(two.names.map(\.text), ["invoice"])
        XCTAssertEqual(SearchQuery.parse("tag:").problems, ["tag:"])
    }

    func testNavigationSettings() throws {
        let decode = { (json: String) in try JSONDecoder().decode(Settings.self, from: Data(json.utf8)) }
        let d = try decode("{}")
        XCTAssertEqual([d.driveBar, d.pathFolderMenus, d.sidebarLocations, d.locationProviderIcons, d.sidebarRecent, d.sidebarTags],
                       [true, true, true, false, true, true])
        let s = try decode(#"{"driveBar": false, "pathFolderMenus": false, "sidebarLocations": false, "locationProviderIcons": true, "sidebarRecent": false, "sidebarTags": false}"#)
        XCTAssertEqual([s.driveBar, s.pathFolderMenus, s.sidebarLocations, s.locationProviderIcons, s.sidebarRecent, s.sidebarTags],
                       [false, false, false, true, false, false])
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s)), s)
        var state = AppState()
        state.volumeFolders = ["/Volumes/Backup": "/Volumes/Backup/Photos"]
        XCTAssertEqual(try JSONDecoder().decode(AppState.self, from: JSONEncoder().encode(state)).volumeFolders, state.volumeFolders)
        XCTAssertEqual(try JSONDecoder().decode(AppState.self, from: Data("{}".utf8)).volumeFolders, [:])
    }
}
