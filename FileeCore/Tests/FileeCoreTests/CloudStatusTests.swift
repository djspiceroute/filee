import XCTest
@testable import FileeCore

/// Cloud status (SPEC 3, Cloud status; roadmap R7): the badge each state shows, which items Download Now and
/// Remove Download act on, the cloud folders, and the listing's SF_DATALESS flag.
final class CloudStatusTests: XCTestCase {
    func status(_ dl: URLUbiquitousItemDownloadingStatus? = .current, downloading: Bool = false, uploading: Bool = false,
                uploaded: Bool = true, conflict: Bool = false, dlError: Bool = false, ulError: Bool = false,
                shared: Bool = false, ubiquitous: Bool = true, dataless: Bool = false) -> CloudStatus {
        CloudStatus.from(isUbiquitous: ubiquitous, downloadingStatus: dl, isDownloading: downloading, isUploading: uploading,
                         isUploaded: uploaded, hasConflicts: conflict, downloadError: dlError, uploadError: ulError,
                         isShared: shared, isDataless: dataless)
    }

    func testBadgeForEachState() {
        XCTAssertNil(status().badge, "downloaded and uploaded: quiet")
        XCTAssertEqual(status(.notDownloaded).badge, .cloudOnly)
        XCTAssertEqual(status(nil, dataless: true).badge, .cloudOnly, "no download status: SF_DATALESS decides")
        XCTAssertNil(status(nil).badge)
        XCTAssertEqual(status(downloading: true).badge, .downloading)
        XCTAssertEqual(status(uploading: true, uploaded: false).badge, .uploading)
        XCTAssertEqual(status(conflict: true).badge, .conflict)
        XCTAssertEqual(status(dlError: true).badge, .error)
        XCTAssertEqual(status(ulError: true).badge, .error)
        XCTAssertEqual(status(shared: true).badge, .shared)
        XCTAssertNil(status(.notDownloaded, ubiquitous: false).badge, "not a cloud item: no badge")
        XCTAssertEqual(status(ubiquitous: false), .local)
    }

    func testMostUrgentBadgeWins() {
        XCTAssertEqual(status(.notDownloaded, downloading: true, conflict: true, dlError: true, shared: true).badge, .error)
        XCTAssertEqual(status(.notDownloaded, downloading: true, conflict: true, shared: true).badge, .conflict)
        XCTAssertEqual(status(.notDownloaded, downloading: true, uploading: true, shared: true).badge, .downloading)
        XCTAssertEqual(status(.notDownloaded, uploading: true, shared: true).badge, .uploading)
        XCTAssertEqual(status(.notDownloaded, shared: true).badge, .cloudOnly)
    }

    func testEveryBadgeHasASymbolAndTitle() {
        for b in CloudStatus.Badge.allCases {
            XCTAssertFalse(b.symbol.isEmpty)
            XCTAssertFalse(b.title.isEmpty)
        }
        XCTAssertEqual(Set(CloudStatus.Badge.allCases.map(\.symbol)).count, CloudStatus.Badge.allCases.count)
    }

    func testDownloadAndRemoveDownloadRules() {
        XCTAssertTrue(status(.notDownloaded).canDownload)
        XCTAssertTrue(status(.downloaded).canDownload, "an older copy than the cloud's: Download Now fetches the new one")
        XCTAssertFalse(status(.current).canDownload)
        XCTAssertFalse(status(.notDownloaded, downloading: true).canDownload, "already downloading")
        XCTAssertFalse(status(.notDownloaded, ubiquitous: false).canDownload)

        XCTAssertTrue(status(.current).canRemoveDownload)
        XCTAssertFalse(status(.notDownloaded).canRemoveDownload, "nothing to remove")
        // Never lose a change: anything not yet in the cloud keeps its local copy.
        XCTAssertFalse(status(uploading: true).canRemoveDownload)
        XCTAssertFalse(status(uploaded: false).canRemoveDownload)
        XCTAssertFalse(status(conflict: true).canRemoveDownload)
        XCTAssertFalse(status(ulError: true).canRemoveDownload)
        XCTAssertFalse(status(ubiquitous: false).canRemoveDownload, "a local file is never evicted")
    }

    func testPlanSkipsWhatItCantDo() {
        let items: [(path: String, status: CloudStatus)] = [
            ("/c/a", status(.notDownloaded)), ("/c/b", status(.current)), ("/c/c", status(uploading: true, uploaded: false)),
            ("/l/d", .local),
        ]
        XCTAssertEqual(CloudFolders.plan(items, removeDownload: false), .init(paths: ["/c/a"], skipped: 2))
        XCTAssertEqual(CloudFolders.plan(items, removeDownload: true), .init(paths: ["/c/b"], skipped: 2),
                       "the uploading file keeps its copy; the local one isn't counted")
    }

    func testTransient() {
        XCTAssertTrue(status(downloading: true).isTransient)
        XCTAssertTrue(status(uploading: true).isTransient)
        XCTAssertFalse(status(.notDownloaded).isTransient)
    }

    func testCloudFolders() throws {
        let home = (NSTemporaryDirectory() as NSString).appendingPathComponent("filee-cloud-\(UUID().uuidString)")
        let fm = FileManager.default
        defer { try? fm.removeItem(atPath: home) }
        let storage = (home as NSString).appendingPathComponent("Library/CloudStorage/Dropbox")
        try fm.createDirectory(atPath: storage, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: (home as NSString).appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs"),
                               withIntermediateDirectories: true)
        // ~/Dropbox is a symlink into CloudStorage (Dropbox on File Provider).
        let link = (home as NSString).appendingPathComponent("Dropbox")
        try fm.createSymbolicLink(atPath: link, withDestinationPath: storage)
        try fm.createDirectory(atPath: (home as NSString).appendingPathComponent("Projects"), withIntermediateDirectories: true)

        let roots = CloudFolders.roots(home: home)
        XCTAssertTrue(CloudFolders.contains(canonicalPath(storage), roots: roots))
        XCTAssertTrue(CloudFolders.contains(canonicalPath(link), roots: roots), "~/Dropbox through its symlink")
        XCTAssertTrue(CloudFolders.contains(canonicalPath((home as NSString).appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")), roots: roots))
        XCTAssertFalse(CloudFolders.contains(canonicalPath((home as NSString).appendingPathComponent("Projects")), roots: roots))
        XCTAssertFalse(CloudFolders.contains(canonicalPath(home) + "/Library/CloudStorageOld", roots: roots), "a prefix isn't a folder")
    }

    func testLocalFilesAreLocal() throws {
        // A plain temporary file: not ubiquitous, no badge, the listing says not dataless.
        let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("filee-cloud-local-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let f = (dir as NSString).appendingPathComponent("a.txt")
        FileManager.default.createFile(atPath: f, contents: Data("x".utf8))
        let items = try DirectoryLister.list(dir)
        XCTAssertEqual(items.map(\.isDataless), [false])
        XCTAssertNil(CloudStatus.fromListing(items[0]))
        XCTAssertEqual(CloudStatus.read(URL(fileURLWithPath: f)), .local)
    }

    func testListingStatusFromDatalessFlag() {
        let item = FileItem(name: "a.pdf", parent: "/c", kind: .file, isDataless: true)
        XCTAssertEqual(CloudStatus.fromListing(item)?.badge, .cloudOnly)
        XCTAssertEqual(DirectoryLister.sfDataless, 0x4000_0000)
    }

    func testSettingsDefaultsAndDecode() throws {
        let d = Settings()
        XCTAssertTrue(d.cloudBadges)
        XCTAssertTrue(d.cloudDownloads)
        let s = try JSONDecoder().decode(Settings.self, from: Data(#"{"cloudBadges": false, "cloudDownloads": false}"#.utf8))
        XCTAssertFalse(s.cloudBadges)
        XCTAssertFalse(s.cloudDownloads)
        XCTAssertTrue(Settings.fileText.contains("cloudBadges"))
    }

    func testTopBarOffersTheCloudGroup() {
        let g = TopBarLayout.group("cloud")
        XCTAssertEqual(g?.items.map(\.id), ["cloudDownload", "cloudRemoveDownload"])
        XCTAssertTrue(TopBarLayout.allowed.contains("cloud"), "offered in Customize Toolbar")
        XCTAssertFalse(TopBarLayout.defaultOrder.contains("cloud"), "the default bar stays as designed")
    }
}
