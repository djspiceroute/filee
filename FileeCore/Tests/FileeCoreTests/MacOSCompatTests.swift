import XCTest
@testable import FileeCore

final class MacOSCompatTests: XCTestCase {
    typealias V = MacOSCompat.Version

    func testVersionParsing() {
        XCTAssertEqual(V("27.3"), V(27, 3))
        XCTAssertEqual(V("26.1.2"), V(26, 1, 2))
        XCTAssertEqual(V("27"), V(27, 0))
        XCTAssertNil(V("27.x"))
        XCTAssertNil(V(""))
        XCTAssertNil(V("1.2.3.4"))
        XCTAssertNil(V("27..1"))
        XCTAssertTrue(V(27, 3) < V(27, 3, 1))
        XCTAssertTrue(V(26, 9) < V(27, 0))
        XCTAssertEqual(V(27, 3).description, "27.3")
        XCTAssertEqual(V(27, 3, 1).description, "27.3.1")
    }

    func testSquareCornersOnlyWhereTested() {
        // macOS 26 introduced the corner-mask question; 27.3.x is the last release the corners suite passed on.
        XCTAssertFalse(MacOSCompat.squareCornersAllowed(on: V(15, 5)))
        XCTAssertTrue(MacOSCompat.squareCornersAllowed(on: V(26, 0)))
        XCTAssertTrue(MacOSCompat.squareCornersAllowed(on: V(26, 4)))
        XCTAssertTrue(MacOSCompat.squareCornersAllowed(on: V(27, 3)))
        XCTAssertTrue(MacOSCompat.squareCornersAllowed(on: V(27, 3, 2)))
        XCTAssertFalse(MacOSCompat.squareCornersAllowed(on: V(27, 4)))
        XCTAssertFalse(MacOSCompat.squareCornersAllowed(on: V(28, 0)))
        XCTAssertNil(MacOSCompat.squareCornersNote(on: V(27, 3)))
        XCTAssertEqual(MacOSCompat.squareCornersNote(on: V(27, 4)),
                       "Square corners aren't tested on macOS 27.4 yet. Windows keep the system's rounded corners.")
        XCTAssertEqual(MacOSCompat.squareCornersNote(on: V(15, 5)),
                       "Square corners need macOS 26 or later. Windows keep their rounded corners.")
    }

    func testFakeVersionOnlyUnderQA() {
        XCTAssertEqual(MacOSCompat.current(environment: ["FILEE_QA": "/tmp/s.json", "FILEE_QA_MACOS": "27.4"]), V(27, 4))
        let real = V(ProcessInfo.processInfo.operatingSystemVersion)
        XCTAssertEqual(MacOSCompat.current(environment: ["FILEE_QA_MACOS": "27.4"]), real)
        XCTAssertEqual(MacOSCompat.current(environment: ["FILEE_QA": "/tmp/s.json", "FILEE_QA_MACOS": "junk"]), real)
    }

    func testMenuImagesAndQuickLook() {
        XCTAssertFalse(MacOSCompat.menuImagesVisible(in: .menuBar))
        XCTAssertTrue(MacOSCompat.menuImagesVisible(in: .contextMenu))
        XCTAssertFalse(MacOSCompat.quickLookRendersMarkdown(on: V(27, 2)))
        XCTAssertTrue(MacOSCompat.quickLookRendersMarkdown(on: V(27, 3)))
        XCTAssertTrue(MacOSCompat.quickLookRendersMarkdown(on: V(28, 0)))
    }
}
