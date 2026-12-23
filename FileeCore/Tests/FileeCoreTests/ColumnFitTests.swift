import XCTest
@testable import FileeCore

final class ColumnFitTests: XCTestCase {
    private func fit(name: Double, kind: Double?, available: Double) -> [Double?] {
        let w = ColumnFit.widths(name: name, kind: kind, minKind: 54, others: 200, available: available)
        return [w.name, w.kind]
    }

    func testRoomForAll() { XCTAssertEqual(fit(name: 300, kind: 90, available: 700), [300, 90]) }

    func testKindGivesWayFirst() {
        XCTAssertEqual(fit(name: 300, kind: 90, available: 570), [300, 70])
        XCTAssertEqual(fit(name: 300, kind: 90, available: 554), [300, 54])
    }

    func testThenTheName() { XCTAssertEqual(fit(name: 300, kind: 90, available: 500), [246, 54]) }

    func testNameHasAFloor() { XCTAssertEqual(fit(name: 300, kind: 90, available: 300), [160, 54]) }

    func testANarrowKindIsNeverWidened() { XCTAssertEqual(fit(name: 900, kind: 40, available: 600), [360, 40]) }

    func testNoKindColumn() { XCTAssertEqual(fit(name: 900, kind: nil, available: 600), [400, nil]) }

    // MARK: Larger text

    /// Kind 80, the date 200, the size 120, 8 after each column; the name wants 900.
    private func hidden(_ text: Double, available: Double, name: Double = 900, kept: Double = 0) -> Int {
        ColumnFit.hidden(name: name, giving: [80, 200, 120], kept: kept, gap: 8, available: available, text: text)
    }

    func testNameFloorGrowsWithTheText() {
        XCTAssertEqual(ColumnFit.minName(text: 9), 160)
        XCTAssertEqual(ColumnFit.minName(text: 14), 160)
        XCTAssertEqual(ColumnFit.minName(text: 28), 320)
    }

    func testNothingHidesUpToTheStandardSize() {
        XCTAssertEqual(hidden(14, available: 100), 0)
        XCTAssertEqual(hidden(9, available: 100), 0)
    }

    func testKindThenTheDateThenTheSizeHide() {
        // All: 424 and the name's 320 + 8.
        XCTAssertEqual(hidden(28, available: 752), 0)
        XCTAssertEqual(hidden(28, available: 751), 1)
        XCTAssertEqual(hidden(28, available: 664), 1)
        XCTAssertEqual(hidden(28, available: 663), 2)
        XCTAssertEqual(hidden(28, available: 456), 2)
        XCTAssertEqual(hidden(28, available: 455), 3)
        XCTAssertEqual(hidden(28, available: 100), 3)
    }

    func testShortNamesNeedNoMoreThanTheirWidth() { XCTAssertEqual(hidden(28, available: 632, name: 200), 0) }

    func testWhatNeverHidesCounts() { XCTAssertEqual(hidden(28, available: 752, kept: 10), 1) }

    // MARK: Short kinds

    private func kind(_ name: String, _ kind: FileItem.Kind = .file, package: Bool = false) -> String {
        Format.shortKind(FileItem(name: name, parent: "/tmp", kind: kind, isPackage: package))
    }

    func testShortKinds() {
        XCTAssertEqual(kind("a.xlsx"), "Excel")
        XCTAssertEqual(kind("a.DOCX"), "Word")
        XCTAssertEqual(kind("a.mp4"), "Movie")
        XCTAssertEqual(kind("a.mp3"), "Audio")
        XCTAssertEqual(kind("a.png"), "Image")
        XCTAssertEqual(kind("a.swift"), "Code")
        // A video to macOS.
        XCTAssertEqual(kind("a.ts"), "Code")
        XCTAssertEqual(kind("a.pdf"), "PDF")
        XCTAssertEqual(kind("folder", .directory), "Folder")
        XCTAssertEqual(kind("Thing.app", .directory, package: true), "App")
    }

    func testNoKindIsLong() {
        for ext in ["photoslibrary", "xcodeproj", "sketch", "psd", "heic", "epub", "ics", "vcf", "sqlite", "zzzunknownzzz", "ttf", "plist", "eml", "torrent"] {
            for package in [false, true] {
                let k = kind("a." + ext, package ? .directory : .file, package: package)
                XCTAssertLessThanOrEqual(k.count, Format.shortKindLimit, "\(ext): \(k)")
                XCTAssertFalse(k.isEmpty)
            }
        }
    }
}
