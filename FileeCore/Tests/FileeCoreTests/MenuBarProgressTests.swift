import XCTest
@testable import FileeCore

final class MenuBarProgressTests: XCTestCase {
    private func job(_ id: Int, _ f: Double, _ s: QueueState = .running) -> MenuBarProgress.Job { .init(id: id, state: s, fraction: f) }

    func testAShortCopyNeverShowsIt() {
        var p = MenuBarProgress()
        XCTAssertFalse(p.visible(now: 100))
        p.update([job(1, 0)], now: 100)
        XCTAssertFalse(p.visible(now: 100.9))
        XCTAssertTrue(p.visible(now: 101))
        // Another one joining doesn't hide it again.
        p.update([job(1, 0.5), job(2, 0, .waiting)], now: 101)
        XCTAssertTrue(p.visible(now: 101.1))
        p.update([], now: 102)
        XCTAssertFalse(p.visible(now: 110))
        // The next batch waits its own second.
        p.update([job(3, 0)], now: 110)
        XCTAssertFalse(p.visible(now: 110.5))
    }

    func testTheRingDoesNotJumpBackWhenOneEnds() {
        var p = MenuBarProgress()
        XCTAssertEqual(p.fraction, 0)
        p.update([job(1, 1), job(2, 0, .waiting)], now: 0)
        XCTAssertEqual(p.fraction, 0.5)
        p.finish()
        p.update([job(2, 0)], now: 1)
        XCTAssertEqual(p.fraction, 0.5)
        p.update([job(2, 0.5)], now: 2)
        XCTAssertEqual(p.fraction, 0.75)
        // An empty queue starts again from 0.
        p.finish()
        p.update([], now: 3)
        p.update([job(3, 0)], now: 4)
        XCTAssertEqual(p.fraction, 0)
    }

    func testWords() {
        var p = MenuBarProgress()
        p.update([job(1, 0.459)], now: 0)
        XCTAssertEqual(p.words, "Filee: 1 transfer, 45% done")
        p.update([job(1, 0.5, .paused), job(2, 0.5, .paused)], now: 0)
        XCTAssertTrue(p.paused)
        XCTAssertEqual(p.words, "Filee: 2 transfers paused at 50%")
        p.update([job(1, 0.5, .paused), job(2, 0.5)], now: 0)
        XCTAssertFalse(p.paused)
        XCTAssertEqual(MenuBarProgress.percent(1), "99%")
        XCTAssertEqual(MenuBarProgress.percent(-1), "0%")
    }

    func testLongNamesLoseTheirMiddle() {
        XCTAssertEqual(MenuBarProgress.short("Copy “a.txt” to B"), "Copy “a.txt” to B")
        let s = MenuBarProgress.short("Copy “" + String(repeating: "x", count: 250) + "” to Backup")
        XCTAssertEqual(s.count, 56)
        XCTAssertTrue(s.hasPrefix("Copy “x"))
        XCTAssertTrue(s.hasSuffix("” to Backup"))
    }
}
