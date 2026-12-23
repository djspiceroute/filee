import XCTest
import Darwin
@testable import FileeCore

final class ArchiveBrowserTests: XCTestCase {
    private var root: String!
    private var cache: ArchiveCache!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = (NSTemporaryDirectory() as NSString).appendingPathComponent("filee-browser-tests-\(UUID().uuidString)")
        try fm.createDirectory(atPath: root, withIntermediateDirectories: true)
        cache = try ArchiveCache(baseFolder: path("filee-archives"))
    }

    override func tearDownWithError() throws {
        cache?.cleanUp()
        cache = nil
        try fm.removeItem(atPath: root)
    }

    private func path(_ name: String) -> String { (root as NSString).appendingPathComponent(name) }

    @discardableResult
    private func zip(_ name: String, _ items: [TestZip.Item]) throws -> String {
        let p = path(name)
        try fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try TestZip.build(items).write(to: URL(fileURLWithPath: p))
        return p
    }

    private func canonical(_ p: String) -> String { URL(fileURLWithPath: p).resolvingSymlinksInPath().path }

    private func assertEmptySession(file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: cache.sessionPath).filter { $0 != "lock" }, [],
                       "an unfinished open must leave no extracted files", file: file, line: line)
    }

    private func putQuarantine(_ value: Data, on p: String) throws {
        let result = value.withUnsafeBytes { setxattr(p, "com.apple.quarantine", $0.baseAddress, value.count, 0, XATTR_NOFOLLOW) }
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    private func quarantine(_ p: String) throws -> Data {
        let n = getxattr(p, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW)
        guard n >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var value = Data(count: n)
        let got = value.withUnsafeMutableBytes { getxattr(p, "com.apple.quarantine", $0.baseAddress, n, 0, XATTR_NOFOLLOW) }
        guard got == n else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return value
    }

    func testBrowsingKeepsTheTopFolderAndADirectoryNamedZip() throws {
        let z = try zip("photos.zip", [.file("photos/2025/a.txt", "a"), .file("x.zip/real.txt", "folder")])
        let mount = try cache.open(z)
        XCTAssertEqual((mount.root as NSString).lastPathComponent, "photos.zip")
        XCTAssertEqual(try String(contentsOfFile: mount.root + "/photos/2025/a.txt", encoding: .utf8), "a")
        XCTAssertEqual(try String(contentsOfFile: mount.root + "/x.zip/real.txt", encoding: .utf8), "folder")
        XCTAssertEqual(cache.realPath(forDisplay: canonical(z) + "/x.zip/real.txt"), mount.root + "/x.zip/real.txt")
        XCTAssertEqual(cache.displayPath(mount.root + "/x.zip"), canonical(z) + "/x.zip")

        let lift = try zip("single.zip", [.file("single/a.txt", "a")])
        let extracted = try Archive.extract(lift)
        XCTAssertEqual(try String(contentsOfFile: extracted + "/a.txt", encoding: .utf8), "a")
        XCTAssertFalse(fm.fileExists(atPath: extracted + "/single"))
        XCTAssertTrue(fm.fileExists(atPath: try cache.open(lift).root + "/single/a.txt"))
    }

    func testLookupsAreComponentBoundedAndAcceptPrivateVarAlias() throws {
        let z = try zip("photos.zip", [.file("2025/a.txt", "a")])
        let mount = try cache.open(z)
        for p in [mount.root, mount.root + "/2025", mount.root + "/2025/a.txt"] {
            XCTAssertTrue(cache.isInside(p))
            XCTAssertNotNil(cache.mount(for: p))
            let display = canonical(z) + String(p.dropFirst(mount.root.count))
            XCTAssertEqual(cache.displayPath(p), display)
            XCTAssertEqual(cache.realPath(forDisplay: display), p)
            let other = p.hasPrefix("/private/var/") ? String(p.dropFirst("/private".count)) : "/private" + p
            if p.hasPrefix("/var/") || p.hasPrefix("/private/var/") {
                XCTAssertTrue(cache.isInside(other))
                XCTAssertEqual(cache.displayPath(other), display)
            }
        }
        XCTAssertFalse(cache.isInside(mount.root + "-sibling/a.txt"))
        XCTAssertNil(cache.mount(for: mount.root + "-sibling"))
        XCTAssertFalse(cache.isInside(path("plain")))
        XCTAssertEqual(cache.displayPath(path("plain")), path("plain"))
        XCTAssertEqual(cache.realPath(forDisplay: path("plain")), path("plain"))
        XCTAssertEqual(cache.sourceZip(mount.root + "/2025"), canonical(z))
        XCTAssertEqual(cache.parentOfTop(mount.root), (canonical(z) as NSString).deletingLastPathComponent)
        XCTAssertNil(cache.parentOfTop(mount.root + "/2025"))
    }

    func testAZipKeepsThePathOfALinkedFolderAndItsQuarantine() throws {
        let z = try zip("real/photos.zip", [.file("a.txt", "a")])
        let mark = Data("0083;abcdef01;Browser Agent;LINKED".utf8)
        try putQuarantine(mark, on: z)
        try fm.createSymbolicLink(atPath: path("linked"), withDestinationPath: path("real"))
        let mount = try cache.open(path("linked/photos.zip"))
        XCTAssertEqual(cache.parentOfTop(mount.root), path("linked"))
        XCTAssertEqual(cache.displayPath(mount.root + "/a.txt"), path("linked/photos.zip/a.txt"))
        XCTAssertEqual(try quarantine(mount.root + "/a.txt"), mark)

        try fm.createSymbolicLink(atPath: path("photos link.zip"), withDestinationPath: z)
        let extracted = try Archive.extract(path("photos link.zip"))
        XCTAssertEqual(try quarantine(extracted + "/a.txt"), mark, "a link to a download doesn't lose its warning")
    }

    func testCrumbsStayInTheCopyTheyAreShownFor() throws {
        let inner = TestZip.build([.file("b/a.txt", "nested")])
        let z = try zip("outer.zip", [.init(name: Array("sub/inner.zip".utf8), data: inner)])
        let outer = try cache.open(z)
        let nested = try cache.open(outer.root + "/sub/inner.zip")
        try TestZip.build([.file("sub/new.txt", "a newer zip of another size")]).write(to: URL(fileURLWithPath: z))
        _ = try cache.open(z)
        let from = nested.root + "/b"
        XCTAssertEqual(cache.realPath(forDisplay: z + "/sub/inner.zip/b", from: from), from)
        XCTAssertEqual(cache.realPath(forDisplay: z + "/sub/inner.zip", from: from), nested.root)
        XCTAssertEqual(cache.realPath(forDisplay: z + "/sub", from: from), outer.root + "/sub")
        XCTAssertEqual(cache.realPath(forDisplay: z, from: from), outer.root)
        XCTAssertEqual(cache.realPath(forDisplay: root, from: from), root)
    }

    func testExtractKeepsReadOnlyModes() throws {
        let source = path("modes")
        try fm.createDirectory(atPath: source, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: URL(fileURLWithPath: source + "/a.txt"))
        XCTAssertEqual(chmod(source + "/a.txt", 0o444), 0)
        let z = try Archive.compress([source])
        try putQuarantine(Data("0083;abcdef01;Agent;ID".utf8), on: z)
        let extracted = try Archive.extract(z)
        var info = stat()
        XCTAssertEqual(lstat(extracted + "/a.txt", &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o444)
    }

    func testAReadOnlyTopFolderIsLiftedAndKeepsItsMode() throws {
        let source = path("shut")
        try fm.createDirectory(atPath: source, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: URL(fileURLWithPath: source + "/a.txt"))
        XCTAssertEqual(chmod(source, 0o555), 0)
        defer { _ = chmod(source, 0o755) }
        let z = try Archive.compress([source])
        let extracted = try Archive.extract(z)
        var info = stat()
        XCTAssertEqual(lstat(extracted, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o555)
        XCTAssertEqual(try String(contentsOfFile: extracted + "/a.txt", encoding: .utf8), "a")
        XCTAssertEqual(chmod(extracted, 0o755), 0)
    }

    func testTheUnzipFallbackResultGetsTheQuarantineMarkToo() throws {
        let made = path("fallback")
        let z = try zip("fallback.zip", [.file("sub/a.txt", "a")])
        try fm.createDirectory(atPath: made, withIntermediateDirectories: true)
        try Archive.unzip(z, into: made)
        let mark = Data("0083;abcdef01;Agent;FALLBACK".utf8)
        _ = try ArchiveFiles.prepare(made, quarantine: mark, browsing: false, cancel: ArchiveCancellation())
        XCTAssertEqual(try quarantine(made + "/sub"), mark)
        XCTAssertEqual(try quarantine(made + "/sub/a.txt"), mark)
    }

    func testLinksInCirclesAreRefused() throws {
        let z = try zip("circle.zip", [.link("a", "b"), .link("b", "a"), .link("missing", "nowhere")])
        let mount = try cache.open(z)
        XCTAssertTrue(cache.leavesArchive(mount.root + "/a"))
        XCTAssertFalse(cache.leavesArchive(mount.root + "/missing"), "a broken link that stays inside")
    }

    func testNestedZipDisplayPathsAndSource() throws {
        let inner = TestZip.build([.file("a.txt", "nested")])
        let z = try zip("outer.zip", [.init(name: Array("inner.zip".utf8), data: inner)])
        let outer = try cache.open(z)
        let nested = try cache.open(outer.root + "/inner.zip")
        XCTAssertEqual(cache.displayPath(nested.root + "/a.txt"), canonical(z) + "/inner.zip/a.txt")
        XCTAssertEqual(cache.realPath(forDisplay: canonical(z) + "/inner.zip"), nested.root)
        XCTAssertEqual(cache.realPath(forDisplay: canonical(z) + "/inner.zip/a.txt"), nested.root + "/a.txt")
        XCTAssertEqual(cache.sourceZip(nested.root), canonical(z))
        XCTAssertEqual(cache.parentOfTop(nested.root), outer.root)
        XCTAssertEqual(try String(contentsOfFile: nested.root + "/a.txt", encoding: .utf8), "nested")
    }

    func testReuseAndChangedArchiveGetDifferentCopies() throws {
        let z = try zip("reuse.zip", [.file("a.txt", "first")])
        let first = try cache.open(z)
        XCTAssertEqual(try cache.open(z).root, first.root)
        let alias = path("alias.zip")
        try fm.createSymbolicLink(atPath: alias, withDestinationPath: z)
        let linked = try cache.open(alias)
        XCTAssertEqual(linked.zip, alias, "a zip opened through a link keeps the place it was opened from")
        XCTAssertEqual(try cache.open(alias).root, linked.root)
        try TestZip.build([.file("b.txt", "second, a different size")]).write(to: URL(fileURLWithPath: z))
        let changed = try cache.open(z)
        XCTAssertNotEqual(changed.root, first.root)
        XCTAssertTrue(fm.fileExists(atPath: first.root + "/a.txt"), "an existing tab keeps its old copy")
        XCTAssertTrue(fm.fileExists(atPath: changed.root + "/b.txt"))
    }

    func testSimultaneousOpensShareOneUnpack() throws {
        let z = try zip("together.zip", [.file("a.txt", "content")])
        let result = ConcurrentOpens()
        let group = DispatchGroup()
        let current = try XCTUnwrap(cache)
        for _ in 0..<2 {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                do { result.append(.success(try current.open(z).root)) }
                catch { result.append(.failure(error)) }
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 20), .success)
        let paths = try result.values.map { try $0.get() }
        XCTAssertEqual(paths.count, 2)
        XCTAssertEqual(Set(paths).count, 1)
    }

    func testSameSizeChangesUseNanosecondsAndInode() throws {
        let z = try zip("identity.zip", [.file("a.txt", "first")])
        var dates = [timespec(tv_sec: 1_700_000_000, tv_nsec: 100), timespec(tv_sec: 1_700_000_000, tv_nsec: 100)]
        XCTAssertEqual(utimensat(AT_FDCWD, z, &dates, 0), 0)
        let first = try cache.open(z)
        let replacement = TestZip.build([.file("b.txt", "other")])
        try replacement.write(to: URL(fileURLWithPath: z))
        dates[1].tv_nsec = 200
        XCTAssertEqual(utimensat(AT_FDCWD, z, &dates, 0), 0)
        let changedDate = try cache.open(z)
        XCTAssertNotEqual(changedDate.root, first.root, "same-second, same-size writes still change the cache key")

        let next = path("replacement.zip")
        try replacement.write(to: URL(fileURLWithPath: next))
        XCTAssertEqual(utimensat(AT_FDCWD, next, &dates, 0), 0)
        try fm.removeItem(atPath: z)
        try fm.moveItem(atPath: next, toPath: z)
        let changedInode = try cache.open(z)
        XCTAssertNotEqual(changedInode.root, changedDate.root, "a replacement with the same size and date gets a new copy")
    }

    func testMaliciousArchivesLeaveNothingInsideOrOutsideTheCache() throws {
        let outside = path("outside")
        try fm.createDirectory(atPath: outside, withIntermediateDirectories: true)
        let fixtures: [[TestZip.Item]] = [
            [.file("../escape.txt", "bad")],
            [.file("a/../../escape.txt", "bad")],
            [.file("..\\escape.txt", "bad")],
            [.file(outside + "/escape.txt", "bad")],
            [.file("\\escape.txt", "bad")],
            [.init(name: Array("ok".utf8) + [0] + Array("/../escape.txt".utf8), data: Data("bad".utf8))],
            [.link("link", outside), .file("link/escape.txt", "bad")],
            [.file("link/escape.txt", "bad"), .link("link", outside)],
            [.link("link", outside), .file("LINK/escape.txt", "bad")],
            [.link("link", outside + "/escape.txt"), .file("link", "bad")],
            [.file("a.txt", "a"), .init(name: Array("b.txt".utf8), data: Data(), shareWith: 0)],
            [.init(name: Array("huge.bin".utf8), data: Data("x".utf8), declaredSize: 1 << 50)],
            [.init(name: Array("secret".utf8), data: Data("x".utf8), flags: 0x0801)],
        ]
        for (i, entries) in fixtures.enumerated() {
            let z = try zip("malicious/\(i).zip", entries)
            XCTAssertThrowsError(try cache.open(z), "fixture \(i) was allowed")
            try assertEmptySession()
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: outside), [])
            XCTAssertFalse(fm.fileExists(atPath: path("escape.txt")))
            XCTAssertFalse(fm.fileExists(atPath: cache.sessionPath + "/escape.txt"))
        }
        let broken = path("broken.zip")
        try Data("not a zip".utf8).write(to: URL(fileURLWithPath: broken))
        XCTAssertThrowsError(try cache.open(broken))
        try assertEmptySession()
    }

    func testLyingSizeIsRefusedAndRemoved() throws {
        let z = try zip("liar.zip", [.init(name: Array("zeros.bin".utf8), data: Data(count: 64 << 20),
                                           deflate: true, declaredSize: 1)])
        XCTAssertThrowsError(try cache.open(z, limits: .init(slack: 1 << 20)))
        try assertEmptySession()
    }

    func testCancellationLeavesNothingAndIsNotAZipBomb() throws {
        let z = try zip("cancel.zip", [.file("a.txt", "a")])
        let cancel = ArchiveCancellation()
        cancel.cancel()
        XCTAssertThrowsError(try cache.open(z, cancel: cancel)) { error in
            XCTAssertTrue(error is CancellationError)
            XCTAssertFalse(error is ZipProblem)
        }
        try assertEmptySession()
        XCTAssertTrue(fm.fileExists(atPath: try cache.open(z).root + "/a.txt"), "a cancelled open can be retried")
    }

    func testWatchdogCancellationStopsARunningTool() {
        let cancel = ArchiveCancellation()
        XCTAssertThrowsError(try Archive.run(["5"], tool: "/bin/sleep", watch: {
            cancel.cancel()
            return true
        }, cancel: cancel)) { error in
            XCTAssertTrue(error is CancellationError)
            XCTAssertFalse(error is ZipProblem)
        }
    }

    func testLinksOutAreRecognisedWithoutFollowingThem() throws {
        let z = try zip("links.zip", [.file("a.txt", "a"), .link("safe", "a.txt"),
                                       .link("outside", path("outside")), .link("up", "../../outside"),
                                       .link("chain", "outside")])
        let mount = try cache.open(z)
        XCTAssertFalse(cache.leavesArchive(mount.root + "/a.txt"))
        XCTAssertFalse(cache.leavesArchive(mount.root + "/safe"))
        XCTAssertTrue(cache.leavesArchive(mount.root + "/outside"))
        XCTAssertTrue(cache.leavesArchive(mount.root + "/up"))
        XCTAssertTrue(cache.leavesArchive(mount.root + "/chain"))
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: mount.root + "/outside"), path("outside"))
        XCTAssertThrowsError(try cache.copyForOpening(mount.root + "/outside"))
        XCTAssertFalse(fm.fileExists(atPath: path("outside")))
    }

    func testQuarantineOverridesStoredMetadataAndReachesReadOnlyItems() throws {
        let source = path("metadata")
        try fm.createDirectory(atPath: source + "/sub", withIntermediateDirectories: true)
        try Data("locked".utf8).write(to: URL(fileURLWithPath: source + "/sub/locked.txt"))
        let old = Data("0081;12345678;Old Agent;OLD-ID".utf8)
        try putQuarantine(old, on: source + "/sub/locked.txt")
        XCTAssertEqual(chmod(source + "/sub/locked.txt", 0o444), 0)
        let z = try Archive.compress([source])
        XCTAssertTrue(try ZipCheck.entries(z).contains { $0.name.hasPrefix("__MACOSX/") }, "the fixture carries AppleDouble metadata")
        let expected = Data("0083;abcdef01;Browser Agent;NEW-ID".utf8)
        try putQuarantine(expected, on: z)

        let browsed = try cache.open(z)
        let extracted = try Archive.extract(z)
        for top in [browsed.root, extracted] {
            XCTAssertEqual(try quarantine(top), expected)
            let sub = top == browsed.root ? top + "/metadata/sub" : top + "/sub"
            XCTAssertEqual(try quarantine(sub), expected)
            XCTAssertEqual(try quarantine(sub + "/locked.txt"), expected)
            XCTAssertFalse(fm.fileExists(atPath: top + "/__MACOSX"))
        }
        var info = stat()
        XCTAssertEqual(lstat(browsed.root + "/metadata/sub", &info), 0)
        XCTAssertEqual(info.st_mode & 0o700, 0o700)
        XCTAssertEqual(lstat(browsed.root + "/metadata/sub/locked.txt", &info), 0)
        XCTAssertEqual(info.st_mode & 0o600, 0o600)

        let opening = try cache.copyForOpening(browsed.root + "/metadata/sub/locked.txt")
        XCTAssertEqual((opening as NSString).lastPathComponent, "locked.txt")
        XCTAssertEqual(try quarantine(opening), expected)
        XCTAssertEqual(lstat(opening, &info), 0)
        XCTAssertEqual(info.st_mode & 0o222, 0, "the copy opened by another app is locked")
        let copied = path("copied-out.txt")
        try FileOps.copyItem(browsed.root + "/metadata/sub/locked.txt", to: copied)
        XCTAssertEqual(try quarantine(copied), expected)
    }

    func testCleanupClearsLocksAndModesAndDoesNotFollowLinks() throws {
        let z = try zip("cleanup.zip", [.file("sub/a.txt", "a")])
        let mount = try cache.open(z)
        let outside = path("outside.txt")
        try Data("keep".utf8).write(to: URL(fileURLWithPath: outside))
        try fm.createSymbolicLink(atPath: mount.root + "/outside", withDestinationPath: outside)
        XCTAssertEqual(chflags(mount.root + "/sub/a.txt", UInt32(UF_IMMUTABLE)), 0)
        XCTAssertEqual(chmod(mount.root + "/sub", 0), 0)
        let session = cache.sessionPath
        cache.cleanUp()
        XCTAssertFalse(fm.fileExists(atPath: session))
        XCTAssertEqual(try String(contentsOfFile: outside, encoding: .utf8), "keep")
        cache.cleanUp()
    }

    func testOldSessionCleanupKeepsHeldLocks() throws {
        let base = path("filee-archives")
        let held = try ArchiveCache(baseFolder: base)
        defer { held.cleanUp() }
        let z = try zip("held.zip", [.file("a.txt", "a")])
        let opened = try held.open(z)
        let stale = base + "/" + UUID().uuidString
        try fm.createDirectory(atPath: stale + "/locked", withIntermediateDirectories: true)
        XCTAssertTrue(fm.createFile(atPath: stale + "/lock", contents: Data()))
        XCTAssertTrue(fm.createFile(atPath: stale + "/locked/a.txt", contents: Data("a".utf8)))
        XCTAssertEqual(chflags(stale + "/locked/a.txt", UInt32(UF_IMMUTABLE)), 0)
        XCTAssertEqual(chmod(stale + "/locked", 0), 0)
        cache.removeOldSessions()
        XCTAssertFalse(fm.fileExists(atPath: stale))
        XCTAssertTrue(fm.fileExists(atPath: held.sessionPath))
        XCTAssertTrue(fm.fileExists(atPath: opened.root + "/a.txt"))
        XCTAssertTrue(fm.fileExists(atPath: cache.sessionPath))
    }

    func testUnknownCommandsAreRefusedByDefault() {
        for command in ["open", "openArchive", "copy", "copyPath", "extract", "copyToOther", "quickLook", "info", "undo", "redo", "thenSort", "keyboardShortcuts", "customActions"] {
            XCTAssertTrue(ArchiveRules.allows(command), command)
        }
        for command in ["rename", "trash", "newFolder", "paste", "cut", "compress", "terminal", "findDuplicates", "futureWriteCommand", "action:Stamp"] {
            XCTAssertFalse(ArchiveRules.allows(command), command)
        }
    }
}

private final class ConcurrentOpens {
    private let lock = NSLock()
    private var stored: [Result<String, Error>] = []
    func append(_ value: Result<String, Error>) {
        lock.lock()
        stored.append(value)
        lock.unlock()
    }
    var values: [Result<String, Error>] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}
