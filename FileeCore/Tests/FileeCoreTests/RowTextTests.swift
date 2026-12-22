import XCTest
@testable import FileeCore

/// SPEC 3.11: what VoiceOver says for a row, and text colours that read at 4.5:1.
final class RowTextTests: XCTestCase {
    private func file(_ name: String, size: Int64 = 1_430_000, kind: FileItem.Kind = .file) -> FileItem {
        FileItem(name: name, parent: "/tmp/r", kind: kind, size: size, modified: 1_700_000_000)
    }

    func testNameKindSizeDateInThatOrder() {
        let f = file("Contract.pdf")
        XCTAssertEqual(RowText.words(f, size: -1),
                       "Contract.pdf, \(Format.kind(f)), \(Format.size(1_430_000)), modified \(Format.date(1_700_000_000))")
    }

    func testAFolderSaysItsSizeOnlyWhenKnown() {
        let d = file("Work", size: -1, kind: .directory)
        XCTAssertFalse(RowText.words(d, size: -1).contains(Format.size(0)))
        XCTAssertTrue(RowText.words(d, size: 2_000_000).contains(", " + Format.size(2_000_000)))
    }

    func testNotesAndPlaceComeLast() {
        let w = RowText.words(file("a.txt"), size: -1, folder: "~/Work", notes: ["cut", ""])
        XCTAssertTrue(w.hasSuffix(", in ~/Work, cut"), w)
    }

    func testALineBreakInANameIsNotSpokenAsOne() {
        XCTAssertFalse(RowText.words(file("a\nb.txt"), size: -1).contains("\n"))
    }

    func testLabelsWithoutTheirKeyOrColon() {
        XCTAssertEqual("New Tab (⌘T)".withoutKey, "New Tab")
        XCTAssertEqual("Close (Esc)".withoutKey, "Close")
        XCTAssertEqual("Large (100 MB to 1 GB)".withoutKey, "Large (100 MB to 1 GB)")
        XCTAssertEqual("Window corners:".withoutColon, "Window corners")
        XCTAssertEqual("Theme".withoutColon, "Theme")
    }

    func testReadableReaches4Point5OnLightAndDark() throws {
        for accent in ["#007aff", "#a550a7", "#f74f9e", "#ff5257", "#f7821b", "#ffc600", "#62ba46", "#8c8c8c"] {
            for back in ["#ffffff", "#f5f5f7", "#1e1e1e", "#2c2c2e"] {
                let a = try XCTUnwrap(RGB(hex: accent)), b = try XCTUnwrap(RGB(hex: back))
                XCTAssertGreaterThanOrEqual(a.readable(on: b).contrast(with: b), 4.5, "\(accent) on \(back)")
            }
        }
    }
}
