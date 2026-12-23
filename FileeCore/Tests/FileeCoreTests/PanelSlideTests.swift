@testable import FileeCore
import XCTest

final class PanelSlideTests: XCTestCase {
    func testSlidesFastThenSlowAndStops() {
        var s = PanelSlide(0)
        s.go(to: 1, now: 10, full: 0.18)
        XCTAssertEqual(s.value(at: 10), 0)
        XCTAssertEqual(s.value(at: 10.09), 0.875, accuracy: 0.001)
        XCTAssertEqual(s.value(at: 10.18), 1)
        XCTAssertEqual(s.value(at: 99), 1)
        XCTAssertTrue(s.isRunning(at: 10.1))
        XCTAssertFalse(s.isRunning(at: 10.2))
        let steps = stride(from: 10, through: 10.2, by: 0.01).map { s.value(at: $0) }
        XCTAssertEqual(steps, steps.sorted())
    }

    /// A 2nd click half way: from where it is, back, in the share of the time that way takes.
    func testTurnsRoundHalfWay() {
        var s = PanelSlide(0)
        s.go(to: 1, now: 0, full: 0.2)
        let half = s.value(at: 0.04)
        s.go(to: 0, now: 0.04, full: 0.2)
        XCTAssertEqual(s.value(at: 0.04), half, accuracy: 1e-9)
        XCTAssertLessThan(s.value(at: 0.06), half)
        XCTAssertFalse(s.isRunning(at: 0.04 + 0.2 * half + 0.001))
        XCTAssertEqual(s.value(at: 0.24), 0)
    }

    func testSameTargetDoesNotStartAgain() {
        var s = PanelSlide(0)
        s.go(to: 1, now: 0, full: 0.2)
        let before = s
        s.go(to: 1, now: 0.1, full: 0.2)
        XCTAssertEqual(s, before)
    }

    func testNoMotionIsThereAtOnce() {
        var s = PanelSlide(1)
        s.go(to: 0, now: 5, full: 0)
        XCTAssertEqual(s.value(at: 5), 0)
        XCTAssertFalse(s.isRunning(at: 5))
        s.go(to: 1, now: 6, full: 0.2)
        s.jump(to: 1)
        XCTAssertEqual(s.value(at: 6), 1)
    }
}

final class SidebarFoldTests: XCTestCase {
    private func fold(_ visible: Bool, _ width: Double) -> SidebarFold {
        var f = SidebarFold(visible: visible)
        f.windowWidth(width)
        return f
    }

    func testFoldsBelow900AndComesBack() {
        var f = fold(true, 900)
        XCTAssertEqual(f.shape, .open)
        f.windowWidth(899)
        XCTAssertEqual(f.shape, .strip)
        XCTAssertTrue(f.visible, "folding isn't the person's choice")
        f.windowWidth(1200)
        XCTAssertEqual(f.shape, .open)
    }

    func testAHiddenSidebarStaysHidden() {
        var f = fold(false, 700)
        XCTAssertEqual(f.shape, .hidden)
        f.windowWidth(1200)
        XCTAssertEqual(f.shape, .hidden)
    }

    func testToggleInANarrowWindowOpensAndFolds() {
        var f = fold(true, 700)
        f.toggle()
        XCTAssertEqual(f.shape, .open)
        f.windowWidth(720)
        XCTAssertEqual(f.shape, .open, "a resize that stays narrow keeps it open")
        f.toggle()
        XCTAssertEqual(f.shape, .strip)
        XCTAssertTrue(f.visible)
        f.toggle()
        f.windowWidth(1000)
        f.windowWidth(700)
        XCTAssertEqual(f.shape, .strip, "opened by hand is forgotten once the window was wide")
    }

    func testToggleShowsAHiddenOneInANarrowWindow() {
        var f = fold(false, 700)
        f.toggle()
        XCTAssertEqual(f.shape, .open)
        XCTAssertTrue(f.visible)
    }

    func testToggleInAWideWindowIsTheChoice() {
        var f = fold(true, 1200)
        f.toggle()
        XCTAssertEqual(f.shape, .hidden)
        XCTAssertFalse(f.visible)
    }

    func testSetIsTheChoiceInAnyWindow() {
        var f = fold(true, 700)
        f.open()
        f.set(visible: false)
        XCTAssertEqual(f.shape, .hidden)
        f.set(visible: true)
        XCTAssertEqual(f.shape, .strip)
    }
}
