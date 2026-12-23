import XCTest
@testable import FileeCore

final class DifferenceMapTests: XCTestCase {
    private func map(_ marks: [PaneCompare.Mark?]) -> DifferenceMap {
        DifferenceMap(rowCount: marks.count, items: marks.enumerated().map {
            .init(name: "item \($0.offset)", row: $0.offset, mark: $0.element)
        })
    }

    func testEmptyAndOneRow() {
        XCTAssertTrue(map([]).ticks(height: 100).isEmpty)
        XCTAssertNil(map([]).nextRow(after: nil))
        XCTAssertNil(map([]).previousRow(before: nil))
        XCTAssertTrue(map([nil, .same, .notCompared]).ticks(height: 100).isEmpty)
        let one = map([.onlyHere])
        XCTAssertEqual(one.ticks(height: 100).first?.centre, 50)
        XCTAssertEqual(one.nextRow(after: nil), 0)
        XCTAssertEqual(one.nextRow(after: 0), 0)
        XCTAssertEqual(one.previousRow(before: 0), 0)
    }

    func testPositionsAndSpacing() {
        let m = map([.older, nil, .newer, .differs])
        XCTAssertEqual(m.ticks(height: 80).map(\.centre), [10, 50, 70])
        XCTAssertEqual(m.ticks(height: 80).map(\.count), [1, 1, 1])
        // Exactly one point between the 3-point ticks is enough.
        XCTAssertEqual(map([.older, .newer]).ticks(height: 8).count, 2)
        XCTAssertEqual(map([.older, .newer]).ticks(height: 7).count, 1)
    }

    func testMergedStrengthAndWordsInputs() {
        let m = map([.older, .onlyHere, .newer, .differs])
        let tick = m.ticks(height: 3).first
        XCTAssertEqual(tick?.mark, .differs)
        XCTAssertEqual(tick?.count, 4)
        XCTAssertEqual(tick?.first, "item 0")
        XCTAssertEqual(tick?.last, "item 3")
        XCTAssertEqual(map([.onlyHere, .older]).ticks(height: 3).first?.mark, .onlyHere)
        XCTAssertEqual(map([.newer, .onlyHere]).ticks(height: 3).first?.mark, .newer)
    }

    func testTinyAndInvalidHeights() {
        let m = map([.onlyHere, .differs])
        for height in [0.1, 1, 2, 3, 4, 10] as [Double] {
            let half = min(3, height) / 2
            for tick in m.ticks(height: height) {
                XCTAssertGreaterThanOrEqual(tick.centre - half, 0)
                XCTAssertLessThanOrEqual(tick.centre + half, height)
            }
        }
        for height in [0, -1, Double.infinity, Double.nan] { XCTAssertTrue(m.ticks(height: height).isEmpty) }
    }

    func testAllRowsAndFiftyThousand() {
        let m = map(Array(repeating: .differs, count: 50_000))
        XCTAssertEqual(m.differences.count, 50_000)
        for height in [1.0, 100, 600, 50_000] {
            let ticks = m.ticks(height: height)
            XCTAssertEqual(ticks.reduce(0) { $0 + $1.count }, 50_000)
            for i in 1..<ticks.count { XCTAssertGreaterThanOrEqual(ticks[i].centre - ticks[i - 1].centre, 4) }
            XCTAssertEqual(ticks.first?.first, "item 0")
            XCTAssertEqual(ticks.last?.last, "item 49999")
        }
    }

    func testNavigationAndHeaderRows() {
        let m = map([nil, .older, .same, nil, .differs, .notCompared])
        XCTAssertEqual(m.nextRow(after: nil), 1)
        XCTAssertEqual(m.previousRow(before: nil), 4)
        XCTAssertEqual(m.nextRow(after: 1), 4)
        XCTAssertEqual(m.nextRow(after: 5), 1)
        XCTAssertEqual(m.previousRow(before: 1), 4)
        XCTAssertEqual(m.previousRow(before: 3), 1)
        let folded = DifferenceMap(rowCount: 10, items: [
            .init(name: "a", row: 2, mark: .older), .init(name: "b", row: 2, mark: .differs),
            .init(name: "c", row: 8, mark: .onlyHere)])
        XCTAssertEqual(folded.ticks(height: 100).first?.count, 2)
        XCTAssertEqual(folded.nextRow(after: 2), 8)
        XCTAssertEqual(folded.difference(after: 8, forward: false)?.name, "a")
        let oneHeader = DifferenceMap(rowCount: 1, items: [
            .init(name: "same", row: 0, mark: .same), .init(name: "a", row: 0, mark: .older),
            .init(name: "b", row: 0, mark: .differs)])
        XCTAssertEqual(oneHeader.difference(after: nil, forward: false)?.name, "a")
    }

    func testNeighboursUseActualVisibleTwins() {
        let names = ["before", "alone", "Report.PDF", "tail"]
        let leftFiles = names.map { FileItem(name: $0, parent: "/l", kind: .file) }
        let rightFiles = ["BEFORE", "report.pdf"].map { FileItem(name: $0, parent: "/r", kind: .file) }
        let result = PaneCompare.compare(leftFiles, rightFiles)
        let left = DifferenceMap(rowCount: 4, items: names.enumerated().map {
            .init(name: $0.element, row: $0.offset, mark: result.left[$0.element])
        })
        let right = DifferenceMap(rowCount: 12, items: [
            .init(name: "report.pdf", row: 3, mark: .same), .init(name: "BEFORE", row: 10, mark: .same)])
        XCTAssertEqual(left.neighbour(of: "alone", in: right, result: result, side: 0), "BEFORE")
        XCTAssertEqual(left.neighbour(of: "tail", in: right, result: result, side: 0), "report.pdf")
        let filtered = DifferenceMap(rowCount: 1, items: [.init(name: "report.pdf", row: 0, mark: .same)])
        XCTAssertEqual(left.neighbour(of: "alone", in: filtered, result: result, side: 0), "report.pdf")
        XCTAssertNil(left.neighbour(of: "alone", in: map([]), result: result, side: 0))
        XCTAssertNil(left.neighbour(of: "absent", in: right, result: result, side: 0))
    }

    func testTwinsKeepSpellingAndExactCasePairs() {
        func f(_ name: String) -> FileItem { FileItem(name: name, parent: "/x", kind: .file) }
        let nfc = "Caf\u{e9}", nfd = "Cafe\u{301}"
        let result = PaneCompare.compare([f("A"), f("a"), f(nfc), f("Report.PDF"), f("alone")],
                                         [f("a"), f(nfd), f("report.pdf")])
        XCTAssertNil(result.twin(of: "A", side: 0))
        XCTAssertNil(result.twin(of: "absent", side: 0))
        XCTAssertEqual(result.twin(of: "a", side: 0), "a")
        XCTAssertEqual(result.twin(of: "Report.PDF", side: 0), "report.pdf")
        XCTAssertEqual(result.twin(of: "report.pdf", side: 1), "Report.PDF")
        XCTAssertEqual(result.twin(of: nfc, side: 0).map { Array($0.utf8) }, Array(nfd.utf8))
        XCTAssertEqual(result.twin(of: nfd, side: 1).map { Array($0.utf8) }, Array(nfc.utf8))
    }
}
