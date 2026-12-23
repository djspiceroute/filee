import XCTest
@testable import FileeCore

final class NameCutTests: XCTestCase {
    private func cut(_ name: String, to n: Int, folder: Bool = false) -> String {
        NameCut.middle(name, keepsExtension: !folder) { $0.count <= n }
    }

    func testANameThatFitsStays() {
        XCTAssertEqual(cut("alpha.txt", to: 9), "alpha.txt")
        XCTAssertEqual(cut("", to: 0), "")
    }

    func testTheExtensionStaysWhole() {
        for n in 6...18 {
            let s = cut("260320-roadmap.pptx", to: n)
            XCTAssertTrue(s.hasSuffix(".pptx") && s.contains("…") && s.count == n, s)
        }
        XCTAssertEqual(cut("260320-roadmap.pptx", to: 12), "2603…ap.pptx")
    }

    func testTooNarrowForAnythingElse() { XCTAssertEqual(cut("report.pdf", to: 2), "….pdf") }

    func testNamesWithoutAnExtension() {
        XCTAssertEqual(cut("My Holiday Photos", to: 10), "My Hol…tos")
        // A hidden file's dot and a sentence's aren't extensions.
        XCTAssertEqual(cut(".gitignore-long", to: 7), ".git…ng")
        XCTAssertEqual(cut("1. A long title of a file", to: 7), "1. A…le")
        // A folder's neither.
        XCTAssertEqual(cut("Project.version.2026", to: 7, folder: true), "Proj…26")
    }

    func testLettersOfSeveralPartsStayWhole() {
        XCTAssertEqual(cut("👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦👨‍👩‍👧‍👦.jpg", to: 8), "👨‍👩‍👧‍👦👨‍👩‍👧‍👦…👨‍👩‍👧‍👦.jpg")
    }
}
