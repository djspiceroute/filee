import XCTest
@testable import FileeCore

final class ArrivalsTests: XCTestCase {
    private func item(_ name: String, parent: String = "/dir", kind: FileItem.Kind = .file, isHidden: Bool = false,
                      size: Int64 = 100, created: Double = 1000, added: Double = 2000) -> FileItem {
        FileItem(name: name, parent: parent, kind: kind, isHidden: isHidden, size: size, created: created, added: added)
    }

    func testLandStartOnceAndExpire() {
        var a = Arrivals()
        XCTAssertTrue(a.isEmpty)
        XCTAssertFalse(a.waiting)

        a.land(["/dir/a.txt"], step: 7, at: 10)
        XCTAssertFalse(a.isEmpty)
        XCTAssertTrue(a.waiting)
        XCTAssertNil(a.started("/dir/a.txt", at: 10))
        XCTAssertEqual(a.step(of: "/dir/a.txt", at: 10), 7)
        XCTAssertTrue(a.isRecent("/dir/a.txt", at: 10))

        XCTAssertEqual(a.start("/dir/a.txt", at: 15), 15)
        XCTAssertFalse(a.waiting)
        // Calling again during the 2 s keeps the original start time.
        XCTAssertEqual(a.start("/dir/a.txt", at: 16), 15)
        XCTAssertEqual(a.started("/dir/a.txt", at: 16.9), 15)
        // After 2 s it never restarts.
        XCTAssertNil(a.started("/dir/a.txt", at: 17))
        XCTAssertNil(a.start("/dir/a.txt", at: 17))
        // Undo step and recent note stay for the full 60 s wait window.
        XCTAssertEqual(a.step(of: "/dir/a.txt", at: 69.9), 7)
        XCTAssertTrue(a.isRecent("/dir/a.txt", at: 69.9))
        XCTAssertNil(a.step(of: "/dir/a.txt", at: 70))
        XCTAssertFalse(a.isRecent("/dir/a.txt", at: 70))
    }

    func testUnseenExpiresAfterWaitAndPurge() {
        var a = Arrivals()
        a.land(["/dir/a.txt", "/dir/b.txt"], step: 1, at: 10)
        XCTAssertNil(a.start("/dir/a.txt", at: 70))
        XCTAssertEqual(a.nextExpiry, 70)
        a.purge(at: 69.9)
        XCTAssertFalse(a.isEmpty)
        XCTAssertTrue(a.waiting)
        a.purge(at: 70)
        XCTAssertTrue(a.isEmpty)
        XCTAssertFalse(a.waiting)
        XCTAssertNil(a.nextExpiry)
    }

    func testLandReplacesOlderEntryAndNoticeLeavesExisting() {
        var a = Arrivals()
        a.land(["/dir/a.txt"], step: 1, at: 10)
        XCTAssertEqual(a.start("/dir/a.txt", at: 11), 11)
        // Notice leaves an existing non-expired entry (even already started or finished) alone.
        a.notice(["/dir/a.txt"], at: 20)
        XCTAssertNil(a.start("/dir/a.txt", at: 20))
        XCTAssertEqual(a.step(of: "/dir/a.txt", at: 20), 1)
        // Land always replaces with a fresh entry.
        a.land(["/dir/a.txt"], step: 2, at: 25)
        XCTAssertTrue(a.waiting)
        XCTAssertEqual(a.step(of: "/dir/a.txt", at: 25), 2)
        XCTAssertEqual(a.start("/dir/a.txt", at: 26), 26)
        // Notice after expiry creates a fresh entry.
        a.notice(["/dir/a.txt"], at: 85)
        XCTAssertTrue(a.waiting)
        XCTAssertNil(a.step(of: "/dir/a.txt", at: 85))
        XCTAssertEqual(a.start("/dir/a.txt", at: 86), 86)
    }

    func testIgnoreBlocksNoticeAndDoesNotCountAsWaiting() {
        var a = Arrivals()
        a.ignore("/dir/untitled", at: 10)
        XCTAssertFalse(a.waiting)
        XCTAssertFalse(a.isRecent("/dir/untitled", at: 10))
        XCTAssertNil(a.start("/dir/untitled", at: 10))
        a.notice(["/dir/untitled"], at: 12)
        XCTAssertNil(a.start("/dir/untitled", at: 12))
        // Land explicitly overrides ignore.
        a.land(["/dir/untitled"], step: 9, at: 15)
        XCTAssertTrue(a.waiting)
        XCTAssertEqual(a.start("/dir/untitled", at: 16), 16)
    }

    func testFoundFastPathAndRecentAdded() {
        let old = [item("a.txt", added: 100)]
        // Old item with old added and no partial -> empty.
        XCTAssertEqual(Arrivals.found(old: old, new: old + [item("b.txt", added: 1900)], now: 2000, sinceLast: 5), [])
        // Recent added within 60 s.
        XCTAssertEqual(Arrivals.found(old: old, new: old + [item("b.txt", added: 1945)], now: 2000, sinceLast: 100), ["/dir/b.txt"])
        // Slight future clock skew allowed (<= 10 s), large future rejected.
        XCTAssertEqual(Arrivals.found(old: old, new: old + [item("skew.txt", added: 2008)], now: 2000, sinceLast: 100), ["/dir/skew.txt"])
        XCTAssertEqual(Arrivals.found(old: old, new: old + [item("far.txt", added: 2020)], now: 2000, sinceLast: 100), [])
        // Already present name is never new even with recent added.
        XCTAssertEqual(Arrivals.found(old: old, new: [item("a.txt", added: 1999)], now: 2000, sinceLast: 5), [])
        // Hidden before, shown now: it was there already.
        XCTAssertEqual(Arrivals.found(old: [item("was.txt", isHidden: true, added: 1990)], new: [item("was.txt", added: 1990)],
                                      now: 2000, sinceLast: 5), [])
        // A hidden temporary file renamed to its real name (rsync) has arrived.
        XCTAssertEqual(Arrivals.found(old: [item(".big.zip.x1", isHidden: true, added: 1990)], new: [item("big.zip", added: 1990)],
                                      now: 2000, sinceLast: 5), ["/dir/big.zip"])
        // Hidden items never count.
        XCTAssertEqual(Arrivals.found(old: old, new: old + [item(".secret", isHidden: true, added: 1999)], now: 2000, sinceLast: 5), [])
    }

    func testFoundWhenAddedIsZero() {
        let old = [item("a.txt", added: 0)]
        let new = old + [item("b.txt", added: 0)]
        XCTAssertEqual(Arrivals.found(old: old, new: new, now: 2000, sinceLast: 59), ["/dir/b.txt"])
        XCTAssertEqual(Arrivals.found(old: old, new: new, now: 2000, sinceLast: 60), [])
    }

    func testFoundIgnoresRename() {
        let old = [item("before.txt", size: 42, created: 1000, added: 100)]
        let renamed = [item("after.txt", size: 42, created: 1000, added: 1999)]
        XCTAssertEqual(Arrivals.found(old: old, new: renamed, now: 2000, sinceLast: 5), [])

        // Different size is not the same renamed file.
        let differentSize = [item("after.txt", size: 43, created: 1000, added: 1999)]
        XCTAssertEqual(Arrivals.found(old: old, new: differentSize, now: 2000, sinceLast: 5), ["/dir/after.txt"])
        // Different kind is not the same renamed file.
        let differentKind = [item("after.txt", kind: .directory, size: 42, created: 1000, added: 1999)]
        XCTAssertEqual(Arrivals.found(old: old, new: differentKind, now: 2000, sinceLast: 5), ["/dir/after.txt"])
    }

    func testFoundPartialDownloads() {
        let extensions = ["crdownload", "download", "part", "partial", "opdownload", "aria2", "!ut", "CRDOWNLOAD", "Part"]
        for ext in extensions {
            XCTAssertEqual(Arrivals.found(old: [], new: [item("file.\(ext)", added: 1999)], now: 2000, sinceLast: 5), [], ext)
        }
        // Leading dot name without another dot is hidden anyway, and not treated as a partial suffix.
        XCTAssertFalse(Arrivals.isPartial(".part"))
        XCTAssertTrue(Arrivals.isPartial("x.part"))

        // Partial disappears and final file keeps its created date: wins over rename rule and ignores old `added`.
        let old = [item("x.crdownload", size: 500, created: 1000, added: 1000)]
        let new = [item("x.zip", size: 500, created: 1000, added: 1000)]
        XCTAssertEqual(Arrivals.found(old: old, new: new, now: 2000, sinceLast: 120), ["/dir/x.zip"])

        // Existing name whose size was 0 before counts as completed download.
        let oldZero = [item("x.part", size: 100, created: 1000, added: 1000),
                       item("x.zip", size: 0, created: 1000, added: 1000)]
        let newZero = [item("x.zip", size: 500, created: 1000, added: 1000)]
        XCTAssertEqual(Arrivals.found(old: oldZero, new: newZero, now: 2000, sinceLast: 120), ["/dir/x.zip"])

        // Existing name whose created date changed to the partial's created date counts as completed download.
        let oldCreated = [item("x.opdownload", size: 100, created: 1500, added: 1000),
                          item("x.zip", size: 500, created: 1000, added: 1000)]
        let newCreated = [item("x.zip", size: 500, created: 1500, added: 1000)]
        XCTAssertEqual(Arrivals.found(old: oldCreated, new: newCreated, now: 2000, sinceLast: 120), ["/dir/x.zip"])

        // Unrelated existing item sharing the created date with non-zero size does not trigger.
        let oldUnrelated = [item("x.aria2", size: 100, created: 1000, added: 1000),
                            item("keep.txt", size: 50, created: 1000, added: 1000)]
        let newUnrelated = [item("keep.txt", size: 50, created: 1000, added: 1000)]
        XCTAssertEqual(Arrivals.found(old: oldUnrelated, new: newUnrelated, now: 2000, sinceLast: 120), [])

        // Safari's .download folder: the file moved out has a recent `added`, so the first rule finds it.
        let safariOld = [item("bundle.download", kind: .directory, size: -1, created: 1000, added: 1000)]
        let safariNew = [item("movie.mp4", kind: .file, size: 900, created: 1200, added: 1995)]
        XCTAssertEqual(Arrivals.found(old: safariOld, new: safariNew, now: 2000, sinceLast: 120), ["/dir/movie.mp4"])
    }

    func testTransferNames() {
        let names = TransferNames(sources: ["/src/Report.txt", "/src/Photos 2024", "/src/shot 3.png"])
        XCTAssertTrue(names.covers("Report.txt"))
        // Keep Both, and a folder merged into one that differs in case only.
        XCTAssertTrue(names.covers("Report 2.txt"))
        XCTAssertTrue(names.covers("photos 2024"))
        XCTAssertTrue(names.covers("shot 4.png"))
        // What another app puts there.
        XCTAssertFalse(names.covers("Report.pdf"))
        XCTAssertFalse(names.covers("Report final.txt"))
        XCTAssertFalse(names.covers("other.txt"))
        XCTAssertTrue(TransferNames(sources: [], anyName: true).covers("other.txt"))
    }

    func testUndoRecordArrivals() {
        XCTAssertEqual(UndoRecord.created(["/a", "/b"]).arrivals, ["/a", "/b"])
        XCTAssertEqual(UndoRecord.moved([.init("/src/a", "/dst/a")]).arrivals, ["/dst/a"])
        XCTAssertEqual(UndoRecord.trashed([.init("/a", "/trash/a")]).arrivals, [])
        let group = UndoRecord.group([
            .trashed([.init("/dst/old", "/trash/old")]),
            .created(["/dst/copied"]),
            .moved([.init("/src/m", "/dst/m")]),
        ])
        XCTAssertEqual(group.arrivals, ["/dst/copied", "/dst/m"])
        XCTAssertEqual(UndoRecord.mode("/a", from: 0o644, to: 0o755).arrivals, [])
    }
}
