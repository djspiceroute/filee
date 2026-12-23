import XCTest
@testable import FileeCore

final class SpineTests: XCTestCase {
    func testOffers() {
        XCTAssertTrue(Spine.offers(on: true, dual: true, selected: true, from: "/a", to: "/b"))
        XCTAssertTrue(Spine.offers(on: true, dual: true, selected: true, from: nil, to: "/b"), "search results")
        XCTAssertFalse(Spine.offers(on: false, dual: true, selected: true, from: "/a", to: "/b"))
        XCTAssertFalse(Spine.offers(on: true, dual: false, selected: true, from: "/a", to: "/b"))
        XCTAssertFalse(Spine.offers(on: true, dual: true, selected: false, from: "/a", to: "/b"))
        XCTAssertFalse(Spine.offers(on: true, dual: true, selected: true, from: "/a", to: "/a"), "the same folder twice")
    }

    func testAcrossBothWays() {
        XCTAssertTrue(Spine.isAcross(sources: ["/a"], into: "/b", left: "/a", right: "/b"))
        XCTAssertTrue(Spine.isAcross(sources: ["/b"], into: "/a", left: "/a", right: "/b"))
        XCTAssertTrue(Spine.isAcross(sources: ["/a", "/a/open/row"], into: "/b/deeper", left: "/a", right: "/b"))
        XCTAssertTrue(Spine.isAcross(sources: ["/"], into: "/Volumes/SSD", left: "/", right: "/Volumes/SSD"))
    }

    func testElsewhere() {
        XCTAssertFalse(Spine.isAcross(sources: ["/a"], into: "/c", left: "/a", right: "/b"))
        XCTAssertFalse(Spine.isAcross(sources: ["/a", "/c"], into: "/b", left: "/a", right: "/b"), "part from elsewhere")
        XCTAssertFalse(Spine.isAcross(sources: ["/a"], into: "/a/sub", left: "/a", right: "/b"), "within 1 pane")
        XCTAssertFalse(Spine.isAcross(sources: ["/a"], into: "/a", left: "/a", right: "/a"))
        XCTAssertFalse(Spine.isAcross(sources: [], into: "/b", left: "/a", right: "/b"))
        XCTAssertFalse(Spine.isAcross(sources: ["/ab"], into: "/b", left: "/a", right: "/b"), "a name that only starts the same")
    }

    func testOneFolderInsideTheOther() {
        XCTAssertTrue(Spine.isAcross(sources: ["/a"], into: "/a/sub", left: "/a", right: "/a/sub"))
        XCTAssertTrue(Spine.isAcross(sources: ["/a/sub"], into: "/a", left: "/a", right: "/a/sub"))
        XCTAssertFalse(Spine.isAcross(sources: ["/a/sub"], into: "/a/sub/deep", left: "/a", right: "/a/sub"))
    }
}
