import XCTest
@testable import FileeCore

/// Items 35, 75: the list the Settings window, its search and the menus read. A key without a place fails here.
final class SettingsCatalogTests: XCTestCase {
    private var items: [SettingsCatalog.Item] { SettingsCatalog.places.map(\.item) }

    private func keys<T: Encodable>(_ value: T) throws -> Set<String> {
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any]
        return Set(try XCTUnwrap(object).keys)
    }

    func testTheEightSections() {
        XCTAssertEqual(SettingsCatalog.sections.map(\.title),
                       ["General", "Window", "Sidebar", "Look", "Browsing", "Copies and moves", "Files and menus", "Tools and keys"])
        for s in SettingsCatalog.sections {
            XCTAssertFalse(s.groups.isEmpty, s.id)
            for g in s.groups { XCTAssertFalse(g.items.isEmpty || g.title.isEmpty, s.id) }
        }
    }

    /// Done when: each setting is in exactly 1 place, and a key of settings.json that has none fails this test.
    func testEveryKeyHasOnePlace() throws {
        XCTAssertEqual(items.count, Set(items.map(\.id)).count, "a setting is listed twice")
        let listed = Set(items.map(\.id))
        let file = try keys(Settings())
        let fileOnly = Set(SettingsCatalog.fileOnly.keys)
        XCTAssertEqual(file.subtracting(listed).subtracting(fileOnly), [], "add these to SettingsCatalog.sections (or fileOnly, with why)")
        XCTAssertEqual(fileOnly.subtracting(file), [], "fileOnly names keys settings.json doesn't have")
        XCTAssertEqual(fileOnly.intersection(listed), [])
        XCTAssertEqual(SettingsCatalog.retired.intersection(file.union(listed)), [], "a retired key is back")
    }

    func testEverySettingSaysWhatItDoesInOneSentence() {
        for i in items {
            let shown = SettingsCatalog.text(i.caption) { _ in "⌘X" }
            XCTAssertTrue(shown.hasSuffix("."), "\(i.id): \(shown)")
            XCTAssertFalse(shown.dropLast().contains(". "), "\(i.id) has 2 sentences: \(shown)")
            XCTAssertFalse(shown.contains("[") || shown.contains("]"), "\(i.id): \(shown)")
            XCTAssertLessThanOrEqual(shown.count, 125, "\(i.id) is long: \(shown)")
            XCTAssertFalse(i.title.isEmpty || i.title.hasSuffix("."), i.id)
        }
    }

    func testSentencesNameTheKeysAsTheyAreNow() {
        let caption = SettingsCatalog.place("dualPane")!.item.caption
        XCTAssertEqual(SettingsCatalog.commands(in: caption), ["dualPane", "singlePane"])
        XCTAssertEqual(SettingsCatalog.text(caption) { ["dualPane": "⌘2", "singlePane": "⌃1"][$0] }, "2 folders side by side (⌘2), or 1 (⌃1).")
        XCTAssertEqual(SettingsCatalog.text(caption) { _ in nil }, "2 folders side by side, or 1.")
        XCTAssertEqual(SettingsCatalog.text("No key.") { _ in "⌘X" }, "No key.")
        XCTAssertEqual(SettingsCatalog.text("Odd [bracket.") { _ in "⌘X" }, "Odd [bracket.")
        // A key typed into a sentence would stay the same after a change in Keyboard Shortcuts. ⌘J is the start of a jump.
        for i in items where i.id != "jumps" {
            XCTAssertNil(i.caption.rangeOfCharacter(from: CharacterSet(charactersIn: "⌘⌥⌃⇧")), i.id)
        }
    }

    func testSearchFindsTheSettingItself() {
        for i in items {
            XCTAssertTrue(SettingsCatalog.search(i.title).contains { $0.item.id == i.id }, i.title)
            XCTAssertEqual(SettingsCatalog.search(i.id).contains { $0.item.id == i.id }, true, i.id)
        }
        let copies = SettingsCatalog.search("check copies")
        XCTAssertEqual(copies.first?.item.id, "verifyCopies")
        XCTAssertEqual(copies.first?.path, "Copies and moves › Safety")
        XCTAssertEqual(SettingsCatalog.search("DÁRK mode").map(\.item.id).contains("theme"), true)
        // Every word counts, in any order; a name comes before a sentence that only mentions the word.
        XCTAssertEqual(SettingsCatalog.search("copies check").first?.item.id, "verifyCopies")
        XCTAssertEqual(SettingsCatalog.search("git").first?.item.id, "gitStatus")
        XCTAssertEqual(SettingsCatalog.search("no such setting").count, 0)
        XCTAssertEqual(SettingsCatalog.search("   ").count, 0)
        // A menu's choices count when the window hands them over.
        XCTAssertEqual(SettingsCatalog.search("crimson").count, 0)
        XCTAssertEqual(SettingsCatalog.search("crimson") { $0 == "theme" ? "Crimson" : "" }.map(\.item.id), ["theme"])
    }

    func testPaths() {
        XCTAssertEqual(SettingsCatalog.path("sidebarTags"), "Sidebar › Sections")
        XCTAssertEqual(SettingsCatalog.path("menuBarTransfers"), "Copies and moves › Progress")
        XCTAssertNil(SettingsCatalog.path("dividerGrip"))
    }

    /// An older settings.json with every retired key, whatever it holds, loads, keeps the rest and loses them at the next save.
    func testRetiredKeysAreIgnored() throws {
        var old: [String: Any] = ["vimKeys": false, "menuIcons": false]
        for (n, key) in SettingsCatalog.retired.sorted().enumerated() { old[key] = [false, "md5", 2.5, ["odd"]][n % 4] as Any }
        let read = try JSONDecoder().decode(Settings.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertFalse(read.vimKeys)
        XCTAssertFalse(read.menuIcons)
        XCTAssertEqual(try keys(read).intersection(SettingsCatalog.retired), [])
        for key in SettingsCatalog.retired { XCTAssertFalse(Settings.fileText.contains(key + ":") || Settings.fileText.contains("\"\(key)\""), key) }
    }

    func testEverySectionsIconShips() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("FileeMac/Resources/Icons/icons.json"))
        let text = String(decoding: data, as: UTF8.self)
        for s in SettingsCatalog.sections { XCTAssertTrue(text.contains("\"\(s.icon)\""), "\(s.icon) isn't in icons.json") }
    }
}
