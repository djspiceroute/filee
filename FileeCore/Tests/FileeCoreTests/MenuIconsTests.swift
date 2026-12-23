import XCTest
@testable import FileeCore

/// Roadmap R15: the right-click menus' icons.
final class MenuIconsTests: XCTestCase {
    func testKeyDropsEllipsisAndQuotedNames() {
        XCTAssertEqual(MenuIcons.key("Search in This Folder…"), "Search in This Folder")
        XCTAssertEqual(MenuIcons.key("Eject “Backup”"), "Eject")
        XCTAssertEqual(MenuIcons.key("Show Files Tagged “Red”"), "Show Files Tagged")
        XCTAssertEqual(MenuIcons.key("Copy Path with ~"), "Copy Path with ~")
    }

    func testCommandsFirstThenTitles() {
        XCTAssertEqual(MenuIcons.symbol(command: "cut", title: "Cut"), "scissors")
        XCTAssertEqual(MenuIcons.symbol(command: nil, title: "Open"), "arrow.up.right.square")
        XCTAssertEqual(MenuIcons.symbol(command: nil, title: "Undo This Copy"), "arrow.uturn.backward")
        XCTAssertEqual(MenuIcons.symbol(command: nil, title: "Undo This Move"), "arrow.uturn.backward")
        XCTAssertEqual(MenuIcons.symbol(command: nil, title: "Open “Backup”"), "arrow.up.right.square")
        XCTAssertEqual(MenuIcons.symbol(command: nil, title: "Open Ghostty Here"), "terminal")
        XCTAssertEqual(MenuIcons.symbol(command: nil, title: "Tags Settings…"), "gearshape")
        XCTAssertEqual(MenuIcons.symbol(command: "terminalHere", title: "Open Terminal Here"), "terminal")
        XCTAssertEqual(MenuIcons.symbol(command: "action:Mark done", title: "Mark done"), "bolt")
        XCTAssertEqual(MenuIcons.symbol(command: "convertToJPEG", title: "Convert to JPEG (3 files)"), "photo")
    }

    func testItemsThatChangeTheirWords() {
        XCTAssertEqual(MenuIcons.symbol(command: "toggleHidden", title: "Show Invisible Files"), "eye")
        XCTAssertEqual(MenuIcons.symbol(command: "toggleHidden", title: "Hide Invisible Files"), "eye.slash")
        XCTAssertEqual(MenuIcons.symbol(command: "toggleFavouritePath", title: "Add to Favourites"), "star")
        XCTAssertEqual(MenuIcons.symbol(command: "toggleFavouritePath", title: "Remove Folder from Favourites"), "star.fill")
    }

    func testChoiceListsHaveNoIcon() {
        for c in ["sort", "thenSort", "groupBy", "typeFilter"] {
            XCTAssertNil(MenuIcons.symbol(command: c, title: "Name"))
            XCTAssertTrue(MenuIcons.isChoice(command: c))
        }
        XCTAssertEqual(MenuIcons.symbol(command: nil, title: "Then Sort By"), "arrow.up.arrow.down")
        XCTAssertFalse(MenuIcons.isChoice(command: "cut"))
        XCTAssertFalse(MenuIcons.isChoice(command: nil))
        XCTAssertNil(MenuIcons.symbol(command: nil, title: "Something New"))
    }

    func testSettingDefaultsOnAndDecodes() throws {
        let decode = { (json: String) in try JSONDecoder().decode(Settings.self, from: Data(json.utf8)) }
        XCTAssertTrue(try decode("{}").menuIcons)
        XCTAssertFalse(try decode(#"{"menuIcons": false}"#).menuIcons)
        let written = String(decoding: try JSONEncoder().encode(Settings()), as: UTF8.self)
        XCTAssertTrue(written.contains("\"menuIcons\":true"))
    }

    /// Every icon the menus ask for is in icons.json, so it ships as Phosphor and has an SF Symbols fallback.
    func testEverySymbolIsInIconsJSON() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("FileeMac/Resources/Icons/icons.json"))
        let table = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let missing = MenuIcons.allSymbols.filter { table[$0] == nil }.sorted()
        XCTAssertEqual(missing, [], "add these to icons.json and run icons.py")
    }
}

/// Locations: Google Drive, Dropbox, OneDrive and Proton Drive each have their own line mark; the rest the plain cloud.
final class CloudProviderIconTests: XCTestCase {
    func testEachProviderHasItsMark() throws {
        func icon(_ folder: String) -> String { CloudLocation.symbol(provider: CloudLocation.parse(folderName: folder).provider) }
        XCTAssertEqual(icon("GoogleDrive-me@gmail.com"), "cloud.googleDrive")
        XCTAssertEqual(icon("OneDrive-Personal"), "cloud.oneDrive")
        XCTAssertEqual(icon("ProtonDrive-me@proton.me"), "cloud.protonDrive")
        XCTAssertEqual(icon("Dropbox"), "cloud.dropbox")
        XCTAssertEqual(CloudLocation.symbol(provider: "iCloud Drive"), "icloud")
        XCTAssertEqual(icon("Box-Box"), "icloud")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("FileeMac/Resources/Icons/icons.json"))
        let table = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        for s in ["cloud.googleDrive", "cloud.oneDrive", "cloud.protonDrive", "cloud.dropbox", "icloud"] { XCTAssertNotNil(table[s], s) }
    }
}
