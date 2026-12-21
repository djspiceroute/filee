import AVFoundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import FileeCore

/// Quick Actions (SPEC 5.10): which action shows for which files, the new files' names, the video sizes and
/// estimates, and each action's work on real files: always a new file, the original untouched.
final class QuickActionsTests: XCTestCase {
    var dir: String!

    override func setUpWithError() throws {
        dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("filee-quick-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: dir)
    }

    func path(_ name: String) -> String { (dir as NSString).appendingPathComponent(name) }
    func kind(_ name: String, folder: Bool = false) -> QuickFileKind { QuickFileKind.of(name: name, isFolder: folder) }
    func bytes(_ p: String) -> Int64 { ((try? FileManager.default.attributesOfItem(atPath: p))?[.size] as? NSNumber)?.int64Value ?? 0 }
    func digest(_ p: String) throws -> String { try Checksum.file(p, algorithm: .sha256) }

    // MARK: Which actions show

    func testKindsByType() {
        XCTAssertEqual(kind("Report.PDF"), .pdf)
        XCTAssertEqual(kind("a.jpg"), .image(writable: true, jpeg: true))
        XCTAssertEqual(kind("a.jpeg"), .image(writable: true, jpeg: true))
        XCTAssertEqual(kind("a.png"), .image(writable: true, jpeg: false))
        XCTAssertEqual(kind("a.heic"), .image(writable: true, jpeg: false))
        XCTAssertEqual(kind("clip.mov"), .video)
        XCTAssertEqual(kind("clip.MP4"), .video)
        XCTAssertEqual(kind("clip.m4v"), .video)
        XCTAssertEqual(kind("notes.txt"), .other)
        XCTAssertEqual(kind("song.mp3"), .other, "sound alone isn't a video")
        XCTAssertEqual(kind("logo.svg"), .other, "ImageIO can't read SVG")
        XCTAssertEqual(kind("noext"), .other)
        XCTAssertEqual(kind("Photos.pdf", folder: true), .other, "a folder named like a PDF is a folder")
    }

    func testActionsPerType() {
        XCTAssertEqual(QuickAction.available(for: [.pdf]), [.shrinkPDF])
        XCTAssertEqual(QuickAction.available(for: [.pdf, .pdf]), [.shrinkPDF, .combinePDFs])
        XCTAssertEqual(QuickAction.available(for: [kind("a.png")]), [.convertToJPEG, .resizeImages, .removeLocation, .createPDF])
        XCTAssertEqual(QuickAction.available(for: [kind("a.jpg")]), [.resizeImages, .removeLocation, .createPDF],
                       "a JPEG isn't offered Convert to JPEG")
        XCTAssertEqual(QuickAction.available(for: [kind("a.jpg"), kind("b.png")]),
                       [.convertToJPEG, .resizeImages, .removeLocation, .createPDF])
        XCTAssertEqual(QuickAction.available(for: [.video, .video]), [.makeVideoSmaller])
    }

    func testMixedSelectionsShowOnlyWhatWorksForAll() {
        XCTAssertEqual(QuickAction.available(for: []), [])
        XCTAssertEqual(QuickAction.available(for: [.pdf, kind("a.png")]), [], "no action works on a PDF and a photo")
        XCTAssertEqual(QuickAction.available(for: [.video, .pdf]), [])
        XCTAssertEqual(QuickAction.available(for: [kind("a.png"), .other]), [])
        XCTAssertEqual(QuickAction.available(for: [kind("a.png"), kind("x", folder: true)]), [])
        XCTAssertEqual(QuickAction.available(for: [.other]), [])
        // A type ImageIO reads but can't write keeps everything but Remove Photo Location.
        XCTAssertEqual(QuickAction.available(for: [.image(writable: false, jpeg: false), kind("a.png")]),
                       [.convertToJPEG, .resizeImages, .createPDF])
    }

    // MARK: Names and sizes

    func testOutputNamesAreNewAndUnique() throws {
        let src = path("clip.mov")
        FileManager.default.createFile(atPath: src, contents: Data())
        XCTAssertEqual(QuickActionNames.output(for: src, tag: "720p"), path("clip (720p).mov"))
        FileManager.default.createFile(atPath: path("clip (720p).mov"), contents: Data())
        XCTAssertEqual(QuickActionNames.output(for: src, tag: "720p"), path("clip (720p) 2.mov"))
        XCTAssertEqual(QuickActionNames.output(for: path("scan.tiff"), tag: "1600 px", ext: "jpg"), path("scan (1600 px).jpg"))
        XCTAssertTrue((QuickActionNames.partial(in: dir, ext: "mov") as NSString).lastPathComponent.hasPrefix(".filee-quick-"))
    }

    func testVideoTargetsSkipWhatIsAlreadySmall() {
        XCTAssertNil(VideoTarget.p720.encodeSize(width: 1280, height: 720))
        XCTAssertNil(VideoTarget.p1080.encodeSize(width: 1280, height: 720))
        XCTAssertTrue(VideoTarget.p720.encodeSize(width: 1920, height: 1080)! == (1280, 720))
        XCTAssertTrue(VideoTarget.p480.encodeSize(width: 1920, height: 1080)! == (854, 480))
        XCTAssertTrue(VideoTarget.p720.encodeSize(width: 1080, height: 1920)! == (720, 1280), "a phone video stays upright")
        XCTAssertTrue(VideoTarget.p720.encodeSize(width: 3840, height: 2160)! == (1280, 720))
    }

    func testVideoEstimates() {
        // 60 s at 3 Mbit/s plus 128 kbit/s of sound: about 23.5 MB.
        let b = VideoTarget.p720.estimatedBytes(duration: 60, sourceVideoBitRate: 20_000_000, audioBitRate: 128_000)
        XCTAssertEqual(Double(b), 60 * 3_128_000 / 8 * 1.01, accuracy: 1)
        // A source of 2 Mbit/s isn't encoded at more than 1.6.
        XCTAssertEqual(VideoTarget.p1080.bitRate(sourceVideoBitRate: 2_000_000), 1_600_000)
        let big = VideoInfo(width: 1920, height: 1080, duration: 60, videoBitRate: 20_000_000, audioBitRate: 128_000, bytes: 150_000_000)
        let small = VideoInfo(width: 640, height: 360, duration: 10, videoBitRate: 1_000_000, audioBitRate: 0, bytes: 1_000_000)
        XCTAssertTrue(VideoInfo.menuTitle(.p720, videos: [big]).hasPrefix("720p · about "))
        XCTAssertEqual(VideoInfo.menuTitle(.p720, videos: [small]), "720p · already 720p or smaller")
        XCTAssertTrue(VideoInfo.menuTitle(.p720, videos: [big, small]).hasSuffix("(1 skipped)"))
        XCTAssertEqual(VideoInfo.menuTitle(.p480, videos: [big, nil]), "480p · estimating…")
    }

    func testResultMessage() {
        var r = QuickResult()
        r.created = ["/a (smaller).pdf"]
        r.skipped = ["b.pdf is already as small as it gets"]
        XCTAssertEqual(r.message(done: "Shrank").text, "✅ Shrank 1 item. b.pdf is already as small as it gets")
        XCTAssertFalse(r.message(done: "Shrank").error)
        XCTAssertEqual(QuickResult().message(done: "x").text, "Nothing to do")
    }

    // MARK: The work, on real files

    func testShrinkPDFMakesASmallerCopyAndLeavesTheOriginal() throws {
        let src = path("scan.pdf")
        try QuickFixtures.pdf(src, pages: 2)
        let before = try digest(src)
        guard case .made(let out) = try QuickWork.shrinkPDF(src) else { return XCTFail("not made") }
        XCTAssertEqual((out as NSString).lastPathComponent, "scan (smaller).pdf")
        XCTAssertLessThan(bytes(out), bytes(src) * 95 / 100)
        XCTAssertEqual(PDFDocument(url: URL(fileURLWithPath: out))?.pageCount, 2)
        XCTAssertEqual(try digest(src), before, "the original is untouched")
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: dir).contains { $0.hasPrefix(".filee-quick-") })
        // A PDF without images has nothing to gain: skipped, nothing written.
        try QuickFixtures.plainPDF(path("plain.pdf"))
        XCTAssertEqual(try QuickWork.shrinkPDF(path("plain.pdf")), .skipped("plain.pdf is already as small as it gets"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir).sorted(), ["plain.pdf", "scan (smaller).pdf", "scan.pdf"])
    }

    func testCombinePDFsKeepsEveryPageInOrder() throws {
        try QuickFixtures.pdf(path("a.pdf"), pages: 2)
        try QuickFixtures.pdf(path("b.pdf"), pages: 3)
        let out = try QuickWork.combinePDFs([path("a.pdf"), path("b.pdf")])
        XCTAssertEqual(out, path("Combined.pdf"))
        XCTAssertEqual(PDFDocument(url: URL(fileURLWithPath: out))?.pageCount, 5)
        XCTAssertEqual(try QuickWork.combinePDFs([path("a.pdf"), path("b.pdf")]), path("Combined 2.pdf"), "never over the first")
        XCTAssertThrowsError(try QuickWork.combinePDFs([path("a.pdf"), path("missing.pdf")]))
    }

    func testResizeKeepsFormatMetadataAndSkipsSmallImages() throws {
        let src = path("photo.jpg")
        try QuickFixtures.photo(src, width: 2000, height: 1000, gps: true)
        let before = try digest(src)
        guard case .made(let out) = try QuickWork.resizeImage(src, longestSide: 640) else { return XCTFail("not made") }
        XCTAssertEqual((out as NSString).lastPathComponent, "photo (640 px).jpg")
        XCTAssertTrue(QuickWork.pixelSize(out)! == (640, 320))
        XCTAssertTrue(QuickWork.hasLocation(out), "Resize keeps the metadata (Remove Photo Location is its own action)")
        XCTAssertEqual(try digest(src), before)
        XCTAssertEqual(try QuickWork.resizeImage(out, longestSide: 1024), .skipped("photo (640 px).jpg is already 1024 px or smaller"))
    }

    func testResizeTurnsARotatedPhotoUpright() throws {
        // Stored 400 x 200, tagged "turn 90°" (orientation 6): it shows 200 x 400.
        let src = path("turned.jpg")
        try QuickFixtures.photo(src, width: 400, height: 200, gps: false, orientation: 6)
        guard case .made(let out) = try QuickWork.resizeImage(src, longestSide: 100) else { return XCTFail("not made") }
        XCTAssertTrue(QuickWork.pixelSize(out)! == (50, 100), "\(String(describing: QuickWork.pixelSize(out)))")
        let props = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(URL(fileURLWithPath: out) as CFURL, nil)!, 0, nil) as? [CFString: Any]
        XCTAssertEqual(props?[kCGImagePropertyOrientation] as? Int ?? 1, 1)
    }

    func testRemoveLocationKeepsTheRest() throws {
        for (name, type) in [("geo.jpg", UTType.jpeg), ("geo.png", .png), ("geo.heic", .heic)] {
            let src = path(name)
            try QuickFixtures.photo(src, width: 300, height: 200, gps: true, type: type)
            XCTAssertTrue(QuickWork.hasLocation(src), name)
            let before = try digest(src)
            guard case .made(let out) = try QuickWork.removeLocation(src) else { return XCTFail("not made: \(name)") }
            XCTAssertEqual((out as NSString).lastPathComponent, (name as NSString).deletingPathExtension + " (no location)." + (name as NSString).pathExtension)
            XCTAssertFalse(QuickWork.hasLocation(out), name)
            XCTAssertTrue(QuickWork.pixelSize(out)! == (300, 200), name)
            XCTAssertTrue(QuickWork.hasLocation(src), "the original keeps its location: \(name)")
            XCTAssertEqual(try digest(src), before, name)
            XCTAssertEqual(try QuickWork.removeLocation(out), .skipped("\((out as NSString).lastPathComponent) has no location"))
        }
    }

    func testMakeVideoSmallerEncodesHEVCAtTheSize() throws {
        let src = path("clip.mov")
        try QuickFixtures.video(src, width: 1280, height: 720, seconds: 1.5)
        let info = try QuickWork.videoInfo(src)
        XCTAssertEqual(info.width, 1280)
        XCTAssertEqual(info.height, 720)
        XCTAssertEqual(info.duration, 1.5, accuracy: 0.1)
        XCTAssertEqual(try QuickWork.shrinkVideo(src, to: .p720, cancel: CancelToken()), .skipped("clip.mov is already 720p or smaller"))
        let before = try digest(src)
        var seen: [Double] = []
        guard case .made(let out) = try QuickWork.shrinkVideo(src, to: .p480, cancel: CancelToken(), progress: { seen.append($0) }) else {
            return XCTFail("not made")
        }
        XCTAssertEqual((out as NSString).lastPathComponent, "clip (480p).mov")
        XCTAssertLessThan(bytes(out), bytes(src))
        XCTAssertEqual(seen.last, 1)
        let made = try QuickWork.videoInfo(out)
        XCTAssertEqual(made.width, 854)
        XCTAssertEqual(made.height, 480)
        XCTAssertEqual(made.duration, 1.5, accuracy: 0.1)
        let asset = AVURLAsset(url: URL(fileURLWithPath: out))
        let codec = try QuickWork.blocking { () -> FourCharCode in
            let t = try await asset.loadTracks(withMediaType: .video).first!
            let f = try await t.load(.formatDescriptions).first!
            return CMFormatDescriptionGetMediaSubType(f)
        }
        XCTAssertEqual(codec, kCMVideoCodecType_HEVC)
        XCTAssertEqual(try digest(src), before, "the original is untouched")
    }

    func testMakeVideoSmallerKeepsEverySoundTrack() throws {
        let src = path("talk.mov")
        try QuickFixtures.video(src, width: 1280, height: 720, seconds: 1, soundTracks: 2)
        guard case .made(let out) = try QuickWork.shrinkVideo(src, to: .p480, cancel: CancelToken()) else { return XCTFail("not made") }
        let asset = AVURLAsset(url: URL(fileURLWithPath: out))
        let tracks = try QuickWork.blocking { try await asset.loadTracks(withMediaType: .audio) }
        XCTAssertEqual(tracks.count, 2, "both sound tracks kept")
    }

    func testResizeSkipsAnimatedImages() throws {
        let src = path("anim.gif")
        guard let image = QuickFixtures.noiseImage(width: 400, height: 300),
              let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: src) as CFURL, UTType.gif.identifier as CFString, 3, nil) else {
            return XCTFail("no gif")
        }
        for _ in 0..<3 { CGImageDestinationAddImage(dest, image, nil) }
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        XCTAssertEqual(try QuickWork.resizeImage(src, longestSide: 100), .skipped("anim.gif has 3 frames or pages: left as it is"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir), ["anim.gif"])
    }

    func testMakeVideoSmallerCancelLeavesNothing() throws {
        let src = path("clip.mov")
        try QuickFixtures.video(src, width: 1280, height: 720, seconds: 1)
        let cancel = CancelToken()
        XCTAssertThrowsError(try QuickWork.shrinkVideo(src, to: .p480, cancel: cancel, progress: { _ in cancel.cancel() }))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir), ["clip.mov"], "no partial file, no new file")
    }

    func testMakeVideoSmallerWaitsWhilePaused() throws {
        let src = path("clip.mov")
        try QuickFixtures.video(src, width: 1280, height: 720, seconds: 1)
        let gate = PauseGate()
        let cancel = CancelToken()
        var paused = false
        let start = Date()
        let outcome = try QuickWork.shrinkVideo(src, to: .p480, cancel: cancel, pause: gate) { f in
            if !paused, f > 0 {
                paused = true
                gate.pause()
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.6) { gate.resume() }
            }
        }
        XCTAssertGreaterThan(Date().timeIntervalSince(start), 0.6, "it waited at the gate")
        guard case .made = outcome else { return XCTFail("not made after Resume") }
    }

    func testTransferRunsWorkInPlaceOfACopy() {
        let t = Transfer(mode: .copy, sources: ["/x/a.mov", "/x/b.mov"], into: "/x")
        t.workTitle = "Make Video Smaller"
        t.work = { t in
            t.made("/x/a (720p).mov")
            t.skipped("b.mov is already 720p or smaller")
        }
        XCTAssertEqual(t.run(), .created(["/x/a (720p).mov"]))
        XCTAssertEqual(t.skippedNotes, ["b.mov is already 720p or smaller"])
        let failed = Transfer(mode: .copy, sources: ["/x/a.mov"], into: "/x")
        failed.work = { $0.failed("a.mov: no picture", source: "/x/a.mov") }
        XCTAssertNil(failed.run())
        XCTAssertEqual(failed.unfinished, ["/x/a.mov"])
    }

    func testHistoryOfAQuickActionNeverOffersACopyRetry() {
        let e = TransferHistoryEntry(mode: "Make Video Smaller", sources: ["/x/a.mov"], destination: "/x", destinationName: "x",
                                     outcome: .failed, started: Date(), ended: Date(), bytes: 0, itemsDone: 0,
                                     errors: ["a.mov: no picture"], unfinished: ["/x/a.mov"])
        XCTAssertFalse(e.canRetry)
        XCTAssertEqual(e.title, "Make Video Smaller of “a.mov” failed: 0 of 1 done")
    }
}
