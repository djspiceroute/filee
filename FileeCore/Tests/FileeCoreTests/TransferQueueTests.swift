import XCTest
@testable import FileeCore

/// The transfer queue (SPEC 5.7): which jobs run (1 per disk), what a waiting job waits for, reorder,
/// pause and resume in a real transfer, what Retry gets, and the bounded history.
final class TransferQueueTests: XCTestCase {
    var root: String!
    let fm = FileManager.default

    override func setUpWithError() throws {
        root = (NSTemporaryDirectory() as NSString).appendingPathComponent("filee-queue-\(UUID().uuidString)")
        for d in ["src", "dst"] { try fm.createDirectory(atPath: path(d), withIntermediateDirectories: true) }
    }

    override func tearDownWithError() throws { try? fm.removeItem(atPath: root) }

    func path(_ rel: String) -> String { (root as NSString).appendingPathComponent(rel) }

    func touch(_ rel: String, _ text: String = "x") { fm.createFile(atPath: path(rel), contents: Data(text.utf8)) }

    // MARK: Lanes

    func slot(_ id: Int, _ disks: [String], _ state: QueueState = .waiting, lane: Bool = true) -> QueueSlot {
        QueueSlot(id: id, disks: Set(disks), state: state, needsLane: lane)
    }

    func testOneJobPerDisk() {
        let slots = [slot(1, ["Mac", "SSD"]), slot(2, ["Mac", "SSD"]), slot(3, ["NAS"])]
        XCTAssertEqual(TransferLanes.startable(slots), [1, 3], "the 2nd job on the same disks waits; another disk runs")
        XCTAssertEqual(TransferLanes.startable(slots, oneAtATime: false), [1, 2, 3], "the queue off: all at once")
    }

    func testRunningJobHoldsItsDisks() {
        let slots = [slot(1, ["Mac", "SSD"], .running), slot(2, ["SSD", "NAS"]), slot(3, ["NAS"])]
        XCTAssertEqual(TransferLanes.startable(slots), [], "2 waits for 1 (SSD); 3 waits behind 2 (NAS): no jumping ahead")
        XCTAssertEqual(TransferLanes.blocker(of: 2, in: slots), 1)
        XCTAssertEqual(TransferLanes.blocker(of: 3, in: slots), 2)
    }

    func testPausedJobGivesUpItsDisks() {
        let slots = [slot(1, ["Mac", "SSD"], .paused), slot(2, ["SSD"])]
        XCTAssertEqual(TransferLanes.startable(slots), [2])
        XCTAssertNil(TransferLanes.blocker(of: 2, in: slots))
    }

    func testRenamesNeverWait() {
        let slots = [slot(1, ["Mac"], .running), slot(2, ["Mac"], lane: false), slot(3, ["Mac"])]
        XCTAssertEqual(TransferLanes.startable(slots), [2], "a move within 1 disk starts at once")
        XCTAssertNil(TransferLanes.blocker(of: 2, in: slots))
    }

    func testResumedJobWaitsForItsDisk() {
        // 1 was paused, 2 started in its place, then 1 was resumed: it waits until 2 is done.
        let slots = [slot(1, ["SSD"], .waiting), slot(2, ["SSD"], .running)]
        XCTAssertEqual(TransferLanes.startable(slots), [])
        XCTAssertEqual(TransferLanes.blocker(of: 1, in: slots), 2)
    }

    func testMove() {
        XCTAssertEqual(TransferLanes.move(3, to: 0, in: [1, 2, 3]), [3, 1, 2])
        XCTAssertEqual(TransferLanes.move(1, to: 9, in: [1, 2, 3]), [2, 3, 1], "clamped")
        XCTAssertEqual(TransferLanes.move(2, to: 0, in: [1, 2, 3]), [2, 1, 3])
        XCTAssertEqual(TransferLanes.move(7, to: 0, in: [1, 2]), [1, 2], "unknown id")
    }

    // MARK: Pause, resume, retry

    func testPauseHoldsTheTransferUntilResume() {
        touch("src/a.txt")
        touch("src/b.txt")
        let t = Transfer(mode: .copy, sources: [path("src/a.txt"), path("src/b.txt")], into: path("dst"))
        t.pause.pause()
        let done = expectation(description: "done")
        DispatchQueue.global().async {
            _ = t.run()
            done.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertFalse(fm.fileExists(atPath: path("dst/a.txt")), "paused: nothing copied yet")
        t.pause.resume()
        wait(for: [done], timeout: 5)
        XCTAssertTrue(fm.fileExists(atPath: path("dst/b.txt")))
        XCTAssertEqual(t.unfinished, [])
    }

    func testCancelWhilePausedStopsAtOnce() {
        touch("src/a.txt")
        let t = Transfer(mode: .copy, sources: [path("src/a.txt")], into: path("dst"))
        t.pause.pause()
        let done = expectation(description: "done")
        DispatchQueue.global().async {
            _ = t.run()
            done.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.1)
        t.cancel.cancel()
        wait(for: [done], timeout: 2)
        XCTAssertFalse(fm.fileExists(atPath: path("dst/a.txt")))
        XCTAssertEqual(t.unfinished, [path("src/a.txt")], "Retry would copy it")
    }

    func testUnfinishedHoldsTheFailedItemsOnly() {
        touch("src/a.txt")
        touch("src/b.txt")
        touch("dst/b.txt", "old")
        let t = Transfer(mode: .copy, sources: [path("src/a.txt"), path("src/gone.txt"), path("src/b.txt")], into: path("dst"))
        t.resolveConflict = { _ in (.skip, false) }
        _ = t.run()
        XCTAssertEqual(t.unfinished, [path("src/gone.txt")], "done and skipped items aren't retried")
        XCTAssertEqual(t.errors.count, 1)
    }

    // MARK: History

    func entry(_ n: Int, outcome: TransferHistoryEntry.Outcome = .done, unfinished: [String] = []) -> TransferHistoryEntry {
        TransferHistoryEntry(id: "\(n)", mode: "copy", sources: ["/a/\(n).txt", "/a/x"], destination: "/Volumes/DJ_SSD",
                             destinationName: "DJ_SSD", outcome: outcome, started: Date(timeIntervalSince1970: 0),
                             ended: Date(timeIntervalSince1970: 40), bytes: 0, itemsDone: 1, errors: ["e1"], unfinished: unfinished)
    }

    func testHistoryKeepsTheLast100NewestFirst() {
        var h = TransferHistory()
        for n in 0..<130 { h.add(entry(n)) }
        XCTAssertEqual(h.entries.count, 100)
        XCTAssertEqual(h.entries.first?.id, "129")
        XCTAssertEqual(h.entries.last?.id, "30")
        h.remove(id: "129")
        XCTAssertEqual(h.entries.first?.id, "128")
    }

    func testHistorySavesAndLoads() throws {
        var h = TransferHistory()
        h.add(entry(1, outcome: .failed, unfinished: ["/a/x"]))
        let url = URL(fileURLWithPath: path("run/transfer-history.json"))
        try h.save(to: url)
        XCTAssertEqual(TransferHistory.load(from: url), h)
        let mode = try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        try Data("not json".utf8).write(to: url)
        XCTAssertEqual(TransferHistory.load(from: url).entries.count, 0, "damaged: an empty history, no crash")
        XCTAssertEqual(TransferHistory.load(from: URL(fileURLWithPath: path("none.json"))).entries.count, 0)
    }

    func testEntryWordsAndRetry() {
        let ok = entry(1)
        XCTAssertEqual(ok.title, "Copied 2 items to DJ_SSD")
        XCTAssertFalse(ok.canRetry)
        let failed = entry(2, outcome: .failed, unfinished: ["/a/x"])
        XCTAssertEqual(failed.title, "Copy of 2 items to DJ_SSD failed: 1 of 2 done")
        XCTAssertTrue(failed.canRetry)
        XCTAssertTrue(failed.detail().hasSuffix("40 s · e1"), failed.detail())
        XCTAssertTrue(failed.detail().hasPrefix(Format.date(failed.ended.timeIntervalSince1970) + " · "), failed.detail())
        let one = TransferHistoryEntry(mode: "move", sources: ["/a/Raw"], destination: "/b", destinationName: "Backup",
                                       outcome: .cancelled, started: Date(), ended: Date(), bytes: 0, itemsDone: 0,
                                       errors: [], unfinished: ["/a/Raw"])
        XCTAssertEqual(one.title, "Move of “Raw” to Backup cancelled: 0 of 1 done")
    }

    func testEntryBoundsErrorsAndUnfinished() {
        let many = (0..<3000).map { "/a/\($0)" }
        let e = TransferHistoryEntry(mode: "copy", sources: many, destination: "/b", destinationName: "b", outcome: .failed,
                                     started: Date(), ended: Date(), bytes: 0, itemsDone: 0,
                                     errors: (0..<9).map { "e\($0)" }, unfinished: many)
        XCTAssertEqual(e.errors.count, TransferHistoryEntry.errorLimit)
        XCTAssertEqual(e.unfinished.count, TransferHistoryEntry.unfinishedLimit)
        XCTAssertEqual(e.unfinishedCount, 3000)
    }
}
