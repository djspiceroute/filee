import XCTest
@testable import FileeCore

/// Per-folder access (SPEC 3.6, roadmap R1a): what a refusal is, which folder Grant Access… asks for, which grant covers
/// a path, the Files & Folders link, and state.json's `folderGrants`.
final class FolderAccessTests: XCTestCase {
    let home = "/Users/someone"

    func testRefusalKinds() {
        XCTAssertEqual(FolderAccess.refusal(errno: EPERM), .privacy)
        XCTAssertEqual(FolderAccess.refusal(errno: EACCES), .permissions)
        XCTAssertEqual(FolderAccess.refusal(errno: ENOENT), .missing)
        XCTAssertEqual(FolderAccess.refusal(errno: ENOTDIR), .missing)
        XCTAssertEqual(FolderAccess.refusal(errno: EIO), .other)
    }

    func testGrantTargetIsTheProtectedFolder() {
        XCTAssertEqual(FolderAccess.grantTarget(for: home + "/Desktop", home: home), home + "/Desktop")
        XCTAssertEqual(FolderAccess.grantTarget(for: home + "/Desktop/a/b/", home: home), home + "/Desktop")
        XCTAssertEqual(FolderAccess.grantTarget(for: home + "/Documents/Clients", home: home), home + "/Documents")
        XCTAssertEqual(FolderAccess.grantTarget(for: home + "/Library/Mobile Documents/com~apple~CloudDocs/x", home: home),
                       home + "/Library/Mobile Documents")
        XCTAssertEqual(FolderAccess.grantTarget(for: home + "/Library/Containers/com.other.app/Data/Library", home: home),
                       home + "/Library/Containers/com.other.app")
        XCTAssertEqual(FolderAccess.grantTarget(for: "/Volumes/Backup/2026/Dec", home: home), "/Volumes/Backup")
        // Not a guarded place: the folder itself. A name that only starts like one isn't under it.
        XCTAssertEqual(FolderAccess.grantTarget(for: home + "/Desktopper/x", home: home), home + "/Desktopper/x")
        XCTAssertEqual(FolderAccess.grantTarget(for: "/private/var/db/x", home: home), "/private/var/db/x")
    }

    func testCoveringGrant() {
        let granted = [home + "/Desktop", home + "/Desktop/Deep", "/Volumes/Backup/"]
        XCTAssertEqual(FolderAccess.covering(home + "/Desktop", in: granted), home + "/Desktop")
        XCTAssertEqual(FolderAccess.covering(home + "/Desktop/Deep/x", in: granted), home + "/Desktop/Deep")
        XCTAssertEqual(FolderAccess.covering("/Volumes/Backup/a", in: granted), "/Volumes/Backup")
        XCTAssertNil(FolderAccess.covering(home + "/Desktopper", in: granted))
        XCTAssertNil(FolderAccess.covering(home + "/Documents", in: granted))
        XCTAssertNil(FolderAccess.covering(home, in: [String]()))
    }

    func testPrivacyLinkIsFilesAndFoldersNotFullDiskAccess() {
        // macOS 27.3 removed Privacy_AllFiles: never link to it.
        XCTAssertFalse(FolderAccess.privacySettingsURL.contains("Privacy_AllFiles"))
        XCTAssertTrue(FolderAccess.privacySettingsURL.hasSuffix("?Privacy_FilesAndFolders"))
        XCTAssertNotNil(URL(string: FolderAccess.privacySettingsURL))
    }

    func testStateKeepsGrants() throws {
        var state = AppState()
        XCTAssertTrue(state.folderGrants.isEmpty)
        state.folderGrants[home + "/Desktop"] = Data([1, 2, 3])
        let back = try JSONDecoder().decode(AppState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(back.folderGrants[home + "/Desktop"], Data([1, 2, 3]))
        // An old state.json without the key, or with a broken value, still loads.
        XCTAssertTrue(try JSONDecoder().decode(AppState.self, from: Data("{}".utf8)).folderGrants.isEmpty)
        let broken = try JSONDecoder().decode(AppState.self, from: Data(#"{"folderGrants": {"/x": 5}, "dualPane": false}"#.utf8))
        XCTAssertTrue(broken.folderGrants.isEmpty)
        XCTAssertFalse(broken.dualPane)
    }
}
