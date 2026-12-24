import XCTest
@testable import FileeCore

final class SizeOrderTests: XCTestCase {
    //                  0          1        2         3 (not sized yet)  4
    let names = ["file 10.txt", "Big", "file 2.txt", "Waiting", "Empty"]
    let bytes: [Int64] = [300, 9_000, 300, -1, 0]
    let files = [-1, 12, -1, -1, 0]

    private func order(_ key: SizeOrder.Key, _ ascending: Bool) -> [Int] {
        SizeOrder(key, ascending: ascending).indices(bytes: bytes, files: files, names: names)
    }

    func testLargestFirstIsTheStart() {
        XCTAssertEqual(SizeOrder(), SizeOrder(.size, ascending: false))
        XCTAssertEqual(SizeOrder().indices(bytes: bytes, files: files, names: names), [1, 0, 2, 4, 3])
    }

    func testSmallestFirstKeepsFoldersNotSizedYetLast() {
        XCTAssertEqual(order(.size, true), [4, 0, 2, 1, 3])
    }

    func testFilesKeepsRowsWithoutANumberLastBothWays() {
        XCTAssertEqual(order(.files, false), [1, 4, 0, 2, 3])
        XCTAssertEqual(order(.files, true), [4, 1, 0, 2, 3])
    }

    func testNamesCountAsTheListDoes() {
        XCTAssertEqual(order(.name, true), [1, 4, 2, 0, 3])
        XCTAssertEqual(order(.name, false), [3, 0, 2, 4, 1])
    }

    func testEmptyFolder() {
        for key in [SizeOrder.Key.name, .size, .files] {
            XCTAssertEqual(SizeOrder(key).indices(bytes: [], files: [], names: []), [])
        }
    }
}
