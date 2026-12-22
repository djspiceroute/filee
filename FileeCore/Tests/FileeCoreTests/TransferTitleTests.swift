import XCTest
@testable import FileeCore

final class TransferTitleTests: XCTestCase {
    func testNamesTheFolder() {
        XCTAssertEqual(TransferTitle.menu(move: false, folder: "/Users/me/Lisbon Offsite"), "Copy to Lisbon Offsite")
        XCTAssertEqual(TransferTitle.menu(move: true, folder: "/Users/me/Lisbon Offsite"), "Move to Lisbon Offsite")
        XCTAssertEqual(TransferTitle.menu(move: false, folder: "/"), "Copy to Macintosh HD")
        XCTAssertEqual(TransferTitle.menu(move: false, folder: nil), "Copy to Folder…", "1 pane: the palette asks")
    }

    func testLongAndOddNames() {
        let long = String(repeating: "a", count: 60) + " 2027"
        let title = TransferTitle.shortName("/x/" + long)
        XCTAssertEqual(title.count, TransferTitle.nameLimit)
        XCTAssertTrue(title.hasPrefix("aaa") && title.contains("…") && title.hasSuffix(" 2027"), title)
        XCTAssertFalse(TransferTitle.menu(move: false, folder: "/x/a\nb").contains("\n"))
        let exact = String(repeating: "b", count: TransferTitle.nameLimit)
        XCTAssertEqual(TransferTitle.shortName("/x/" + exact), exact)
    }
}
