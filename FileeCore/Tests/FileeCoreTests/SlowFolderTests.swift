import XCTest
@testable import FileeCore

/// Items 21 and 22: which folders are on a network drive, and a slow folder's listing handed over as it arrives.
final class SlowFolderTests: XCTestCase {
    private let mounts: [NetworkVolumes.Mount] = [
        .init("/", isNetwork: false), .init("/System/Volumes/Data", isNetwork: false),
        .init("/Volumes/NAS", isNetwork: true), .init("/Volumes/NAS/disk", isNetwork: false), .init("/Volumes/USB", isNetwork: false),
    ]

    private func network(_ path: String, _ links: [String: String] = [:]) -> Bool {
        NetworkVolumes.contains(path, in: mounts) { p in
            XCTAssertFalse(p == "/Volumes/NAS" || p.hasPrefix("/Volumes/NAS/"), "the drive itself is never asked: \(p)")
            return links[p]
        }
    }

    func testNetworkFolders() {
        XCTAssertTrue(network("/Volumes/NAS"))
        XCTAssertTrue(network("/Volumes/NAS/photos/2026"))
        XCTAssertFalse(network("/Volumes/NAS 2/photos"), "another volume whose name starts the same")
        XCTAssertFalse(network("/Volumes/NAS/disk/a"), "a local disk mounted inside the share")
        XCTAssertFalse(network("/Volumes/USB/a"))
        XCTAssertFalse(network("/Users/me"))
    }

    func testALinkToANetworkDrive() {
        XCTAssertTrue(network("/Users/me/NAS", ["/Users/me/NAS": "/Volumes/NAS"]))
        XCTAssertTrue(network("/Users/me/NAS/photos/2026", ["/Users/me/NAS": "/Volumes/NAS"]))
        XCTAssertTrue(network("/Users/me/a/b", ["/Users/me/a": "../NAS", "/Users/NAS": "/Volumes/NAS/photos"]), "a relative link to a link")
        XCTAssertFalse(network("/Users/me/USB", ["/Users/me/USB": "/Volumes/USB"]))
        XCTAssertFalse(network("/Users/me/loop", ["/Users/me/loop": "loop"]), "a link to itself ends")
    }

    func testLinksAreNotFollowedWithoutANetworkDrive() {
        let local = mounts.filter { !$0.isNetwork }
        XCTAssertFalse(NetworkVolumes.contains("/Users/me", in: local) { _ in
            XCTFail("nothing to look for")
            return nil
        })
    }

    func testTheMountTableHasTheStartupDisk() {
        let now = NetworkVolumes.mounts()
        XCTAssertEqual(now.first { $0.path == "/" }?.isNetwork, false)
        XCTAssertFalse(NetworkVolumes.contains(NSTemporaryDirectory(), in: now) { _ in nil })
    }

    private func folder(files: Int) throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("filee-slow-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        for i in 0..<files { FileManager.default.createFile(atPath: dir.path + "/a file with a long name to fill the buffer \(i).txt", contents: nil) }
        return dir.path
    }

    func testBatchesAreTheWholeListing() throws {
        let path = try folder(files: 3_000)
        try FileManager.default.createDirectory(atPath: path + "/Some.app", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: path + "/link", withDestinationPath: path + "/Some.app")
        var batches: [[FileItem]] = []
        let all = try DirectoryLister.list(path) { batches.append($0); return true }
        XCTAssertEqual(all.count, 3_002)
        XCTAssertGreaterThan(batches.count, 1, "3,000 names don't fit 1 system call's buffer")
        XCTAssertEqual(batches.flatMap { $0 }.map(\.name), all.map(\.name))
        // Complete as they arrive: a batch is shown before the listing ends.
        let arrived = batches.flatMap { $0 }
        XCTAssertEqual(arrived.first { $0.name == "Some.app" }?.isPackage, true)
        XCTAssertEqual(arrived.first { $0.name == "link" }?.targetIsDirectory, true)
    }

    func testAListingStops() throws {
        let path = try folder(files: 3_000)
        var batches = 0
        XCTAssertThrowsError(try DirectoryLister.list(path) { _ in batches += 1; return false }) {
            XCTAssertEqual(($0 as? POSIXError)?.code, .ECANCELED)
        }
        XCTAssertEqual(batches, 1)
    }

    /// File systems without getattrlistbulk list through FileManager: the same items, handed over and stopped the same way.
    func testTheFallbackListsTheSameWay() throws {
        let path = try folder(files: 250)
        try FileManager.default.createDirectory(atPath: path + "/Folder/inside", withIntermediateDirectories: true)
        let link = path + "-link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: path)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: link) }
        var batches: [[FileItem]] = []
        let all = try DirectoryLister.fallback(path) { batches.append($0); return true }
        XCTAssertEqual(Set(all.map(\.name)), Set(try DirectoryLister.list(path).map(\.name)))
        XCTAssertEqual(all.count, 251)
        XCTAssertEqual(batches.map(\.count), [100, 100, 51])
        XCTAssertEqual(try DirectoryLister.fallback(link).count, 251, "a link to a folder lists the folder")
        XCTAssertEqual(try DirectoryLister.fallback(link).first?.parent, link)
        batches = []
        XCTAssertThrowsError(try DirectoryLister.fallback(path) { batches.append($0); return false }) {
            XCTAssertEqual(($0 as? POSIXError)?.code, .ECANCELED)
        }
        XCTAssertEqual(batches.count, 1)
    }

    func testTimes() {
        XCTAssertLessThan(SlowFolder.hold(network: true), 0.1)
        XCTAssertLessThanOrEqual(SlowFolder.hold(network: false), SlowFolder.delay)
        XCTAssertEqual(SlowFolder.pause(afterUpdate: 0), 0.25)
        XCTAssertGreaterThan(SlowFolder.pause(afterUpdate: 2), SlowFolder.pause(afterUpdate: 1))
        XCTAssertEqual(SlowFolder.pause(afterUpdate: 100), 2)
    }

    func testPlaceholdersFillTheView() {
        XCTAssertEqual(SlowFolder.placeholders(rows: 0, fitting: 30), 30)
        XCTAssertEqual(SlowFolder.placeholders(rows: 12, fitting: 30), 18)
        XCTAssertEqual(SlowFolder.placeholders(rows: 5_000, fitting: 30), 3)
    }

    func testTheSetting() throws {
        XCTAssertFalse(Settings().networkPreviews)
        XCTAssertFalse(try JSONDecoder().decode(Settings.self, from: Data("{}".utf8)).networkPreviews)
        XCTAssertTrue(try JSONDecoder().decode(Settings.self, from: Data(#"{"networkPreviews": true}"#.utf8)).networkPreviews)
        XCTAssertTrue(Settings.fileText.contains("networkPreviews"))
    }
}
