import XCTest
@testable import FileeCore

final class SidebarGlassTests: XCTestCase {
    func testNotchesGoFromSeeThroughToSolid() {
        for dark in [true, false] {
            let veils = SidebarGlass.notches.map { SidebarGlass.veil($0, dark: dark) }
            XCTAssertEqual(veils, veils.sorted())
            XCTAssertEqual(Set(veils).count, 5)
            XCTAssertTrue(veils.allSatisfy { $0 >= 0.5 && $0 < 1 })
            // A smaller step can't be seen, even over the backdrop that shows it most.
            for (a, b) in zip(veils, veils.dropFirst()) { XCTAssertGreaterThanOrEqual(b - a, 0.06 - 1e-9) }
        }
    }

    func testTheMiddleIsTheStandard() {
        XCTAssertEqual(Settings().glassStrength, SidebarGlass.standard)
        XCTAssertEqual(SidebarGlass.standard, 3)
        XCTAssertEqual(SidebarGlass.veil(3, dark: true), 0.75)
        XCTAssertEqual(SidebarGlass.veil(3, dark: false), 0.85)
    }

    func testOutOfRangeTakesTheNearest() {
        XCTAssertEqual(SidebarGlass.veil(0, dark: true), SidebarGlass.veil(1, dark: true))
        XCTAssertEqual(SidebarGlass.veil(9, dark: false), SidebarGlass.veil(5, dark: false))
        XCTAssertEqual(SidebarGlass.notch(-4), 1)
        XCTAssertEqual(SidebarGlass.notch(1e40), 5)
        XCTAssertEqual(SidebarGlass.notch(2.6), 3)
        XCTAssertEqual(SidebarGlass.notch(.nan), 3)
    }

    func testEveryNotchHasItsOwnName() {
        XCTAssertEqual(Set(SidebarGlass.notches.map(SidebarGlass.name)).count, 5)
    }

    func testSettingsFiles() throws {
        func read(_ json: String) throws -> Settings { try JSONDecoder().decode(Settings.self, from: Data(json.utf8)) }
        // A file from before the glass: on, in the middle, and the rest of it still counts.
        let old = try read(#"{"showHidden": true}"#)
        XCTAssertTrue(old.glassSidebar && old.showHidden)
        XCTAssertEqual(old.glassStrength, 3)
        let own = try read(#"{"glassSidebar": false, "glassStrength": 5}"#)
        XCTAssertFalse(own.glassSidebar)
        XCTAssertEqual(own.glassStrength, 5)
        XCTAssertEqual(try read(#"{"glassStrength": 40}"#).glassStrength, 5)
        XCTAssertEqual(try read(#"{"glassStrength": 1.6}"#).glassStrength, 2)
        // A misspelled value doesn't cost the file's other settings.
        let odd = try read(#"{"glassStrength": "strong", "showHidden": true}"#)
        XCTAssertTrue(odd.showHidden)
        XCTAssertEqual(odd.glassStrength, 3)
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(own)), own)
    }

    func testFoundInSettings() {
        for word in ["glass", "transparency", "sidebar"] {
            let found = SettingsCatalog.search(word) { _ in "" }.map(\.item.id)
            XCTAssertTrue(found.contains("glassSidebar") && found.contains("glassStrength"), word)
        }
    }
}
