import XCTest
@testable import FileeCore

/// Delete Immediately's guard, Connect to Server's address field and recent list, and the 3 Settings switches.
final class FileActionsTests: XCTestCase {
    func url(_ s: String) throws -> URL { try ServerAddress.parse(s).get() }

    func testParseAddsSMBWhenNoScheme() throws {
        XCTAssertEqual(try url("nas.local/Projects").absoluteString, "smb://nas.local/Projects")
        XCTAssertEqual(try url("  smb://nas.local  ").absoluteString, "smb://nas.local")
        XCTAssertEqual(try url("AFP://old-mac.local/Share").scheme, "afp")
    }

    func testParseUNCPath() throws {
        XCTAssertEqual(try url(#"\\fileserver\Team Drive\2026"#).absoluteString, "smb://fileserver/Team%20Drive/2026")
    }

    func testParseEncodesSpacesOnce() throws {
        XCTAssertEqual(try url("smb://nas/My Share").absoluteString, "smb://nas/My%20Share")
        XCTAssertEqual(try url("smb://nas/My%20Share").absoluteString, "smb://nas/My%20Share")
    }

    func testParseKeepsEscapedDelimiters() throws {
        let u = try url("https://host/dav/Team%3FArchive")
        XCTAssertEqual(u.absoluteString, "https://host/dav/Team%3FArchive")
        XCTAssertNil(u.query)
        XCTAssertEqual(ServerAddress.display(u), "https://host/dav/Team%3FArchive")
        XCTAssertEqual(try url(ServerAddress.display(u)), u)
        XCTAssertEqual(try url("smb://nas/100% done").absoluteString, "smb://nas/100%25%20done")
        XCTAssertEqual(try url("smb://nas/Zoë").absoluteString, "smb://nas/Zo%C3%AB")
    }

    func testParseProblems() {
        XCTAssertEqual(ServerAddress.parse("   "), .failure(.empty))
        XCTAssertEqual(ServerAddress.parse("gopher://old.host"), .failure(.unsupported("gopher")))
        XCTAssertEqual(ServerAddress.parse("file:///Users"), .failure(.unsupported("file")))
        XCTAssertEqual(ServerAddress.parse("smb://"), .failure(.noHost))
    }

    func testSFTPIsAcceptedButNotMountable() throws {
        let u = try url("sftp://deploy@web-01")
        XCTAssertFalse(ServerAddress.isMountable(u))
        XCTAssertTrue(ServerAddress.isMountable(try url("ftp://archive.example.org")))
        XCTAssertTrue(ServerAddress.isMountable(try url("nas.local")))
    }

    func testRecentListDropsPasswordsAndDuplicates() throws {
        var recent: [String] = []
        recent = ServerAddress.remember(try url("smb://ann:secret@nas.local/Projects"), in: recent)
        XCTAssertEqual(recent, ["smb://ann@nas.local/Projects"])
        XCTAssertFalse(recent[0].contains("secret"))
        recent = ServerAddress.remember(try url("ftp://archive.example.org"), in: recent)
        recent = ServerAddress.remember(try url("SMB://ann@nas.local/Projects"), in: recent)
        XCTAssertEqual(recent, ["smb://ann@nas.local/Projects", "ftp://archive.example.org"])
        XCTAssertEqual(ServerAddress.display(try url("smb://nas/My Share")), "smb://nas/My Share")
    }

    func testRecentListIsCapped() throws {
        var recent: [String] = []
        for i in 0..<15 { recent = ServerAddress.remember(try url("smb://host-\(i)"), in: recent) }
        XCTAssertEqual(recent.count, ServerAddress.recentLimit)
        XCTAssertEqual(recent.first, "smb://host-14")
    }

    func testDeleteImmediatelyRefusesSystemPlaces() {
        let home = "/Users/ann"
        XCTAssertNotNil(FileOps.deleteImmediatelyRefusal("/", home: home))
        XCTAssertNotNil(FileOps.deleteImmediatelyRefusal("relative/path", home: home))
        XCTAssertNotNil(FileOps.deleteImmediatelyRefusal("/Users/ann", home: home))
        XCTAssertNotNil(FileOps.deleteImmediatelyRefusal("/Users/ann/", home: home))
        XCTAssertNotNil(FileOps.deleteImmediatelyRefusal("/Users", home: home))
        XCTAssertNotNil(FileOps.deleteImmediatelyRefusal("/Volumes/Backup", home: home, volumeRoots: ["/Volumes/Backup"]))
        XCTAssertNotNil(FileOps.deleteImmediatelyRefusal("/Volumes", home: home))
        XCTAssertNil(FileOps.deleteImmediatelyRefusal("/Users/ann/Projects/old.txt", home: home))
        XCTAssertNil(FileOps.deleteImmediatelyRefusal("/Users/annie", home: home))
        XCTAssertNil(FileOps.deleteImmediatelyRefusal("/Volumes/Backup/2025", home: home, volumeRoots: ["/Volumes/Backup"]))
    }

    func testDeleteRemovesALinkNotItsTarget() throws {
        let root = (NSTemporaryDirectory() as NSString).appendingPathComponent("filee-delete-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(atPath: root + "/keep", withIntermediateDirectories: true)
        try "x".write(toFile: root + "/keep/file.txt", atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: root + "/link", withDestinationPath: root + "/keep")
        defer { try? fm.removeItem(atPath: root) }
        try FileOps.delete(root + "/link")
        XCTAssertFalse(fm.fileExists(atPath: root + "/link"))
        XCTAssertTrue(fm.fileExists(atPath: root + "/keep/file.txt"))
    }

    func testSwitchesDefaultOnAndDecode() throws {
        let decode = { (json: String) in try JSONDecoder().decode(Settings.self, from: Data(json.utf8)) }
        let d = try decode("{}")
        XCTAssertTrue(d.deleteImmediately)
        XCTAssertTrue(d.shareMenu)
        XCTAssertTrue(d.connectToServer)
        let off = try decode(#"{"deleteImmediately": false, "shareMenu": false, "connectToServer": false}"#)
        XCTAssertFalse(off.deleteImmediately || off.shareMenu || off.connectToServer)
        let state = try JSONDecoder().decode(AppState.self, from: Data(#"{"recentServers": ["smb://nas"]}"#.utf8))
        XCTAssertEqual(state.recentServers, ["smb://nas"])
        XCTAssertEqual(try JSONDecoder().decode(AppState.self, from: Data("{}".utf8)).recentServers, [])
    }
}
