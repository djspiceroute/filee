import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
// QuartzFilter only: Preview's own Reduce File Size filter, for Shrink PDF. Nothing of the interface.
import Quartz
import UniformTypeIdentifiers

// The work of Quick Actions (SPEC 5.10). Every action writes into a hidden file in the same folder, checks what it
// wrote, and only then gives it its real name, unique there. The original is never opened for writing.

/// 1 file's outcome: the new file, or why it was left alone (nothing to gain, or not possible).
public enum QuickOutcome: Equatable, Sendable {
    case made(String)
    case skipped(String)
}

public enum QuickWork {
    // MARK: PDFs

    /// Shrink PDF: macOS's Reduce File Size filter (the one Preview's Export uses: images scaled down and saved as
    /// JPEG; text and pages stay). Skipped when it doesn't come out at least 5% smaller.
    public static func shrinkPDF(_ path: String) throws -> QuickOutcome {
        let name = (path as NSString).lastPathComponent
        guard let doc = PDFDocument(url: URL(fileURLWithPath: path)) else { throw failed("Shrink PDF", name, "not a readable PDF") }
        if doc.isLocked { return .skipped("\(name) has a password") }
        let folder = (path as NSString).deletingLastPathComponent
        let partial = QuickActionNames.partial(in: folder, ext: "pdf")
        defer { removePartial(partial) }
        guard let filter = QuartzFilter(url: URL(fileURLWithPath: "/System/Library/Filters/Reduce File Size.qfilter")) else {
            throw failed("Shrink PDF", name, "macOS's Reduce File Size filter is missing")
        }
        let options: [PDFDocumentWriteOption: Any] = [PDFDocumentWriteOption(rawValue: "QuartzFilter"): filter]
        guard doc.write(to: URL(fileURLWithPath: partial), withOptions: options),
              let check = PDFDocument(url: URL(fileURLWithPath: partial)), check.pageCount == doc.pageCount else {
            throw failed("Shrink PDF", name, "couldn't write the smaller PDF")
        }
        guard size(partial) < size(path) * 95 / 100 else { return .skipped("\(name) is already as small as it gets") }
        let dest = QuickActionNames.output(for: path, tag: "smaller", ext: "pdf")
        try FileManager.default.moveItem(atPath: partial, toPath: dest)
        return .made(dest)
    }

    /// Combine into One PDF: every page of each PDF, in the order given, as "Combined.pdf" next to the first.
    public static func combinePDFs(_ paths: [String]) throws -> String {
        guard let first = paths.first else { throw failed("Combine PDFs", "", "nothing selected") }
        let out = PDFDocument()
        for p in paths {
            let name = (p as NSString).lastPathComponent
            guard let doc = PDFDocument(url: URL(fileURLWithPath: p)) else { throw failed("Combine PDFs", name, "not a readable PDF") }
            if doc.isLocked { throw failed("Combine PDFs", name, "has a password") }
            for i in 0..<doc.pageCount {
                guard let page = doc.page(at: i)?.copy() as? PDFPage else { throw failed("Combine PDFs", name, "page \(i + 1) can't be read") }
                out.insert(page, at: out.pageCount)
            }
        }
        let folder = (first as NSString).deletingLastPathComponent
        let partial = QuickActionNames.partial(in: folder, ext: "pdf")
        defer { removePartial(partial) }
        let pages = out.pageCount
        guard out.write(to: URL(fileURLWithPath: partial)), PDFDocument(url: URL(fileURLWithPath: partial))?.pageCount == pages else {
            throw failed("Combine PDFs", "", "couldn't write the combined PDF")
        }
        let dest = (folder as NSString).appendingPathComponent(FileOps.uniqueName("Combined.pdf", in: folder))
        try FileManager.default.moveItem(atPath: partial, toPath: dest)
        return dest
    }

    // MARK: Images

    /// Resize Images: the longest side down to `longestSide` pixels, in the same format where macOS can write it
    /// (else JPEG), with the photo's metadata and the right way up. Images already that small are skipped.
    public static func resizeImage(_ path: String, longestSide: Int) throws -> QuickOutcome {
        let name = (path as NSString).lastPathComponent
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let type = CGImageSourceGetType(source) as String?,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else {
            throw failed("Resize", name, "not a readable image")
        }
        guard max(w, h) > longestSide else { return .skipped("\(name) is already \(longestSide) px or smaller") }
        // An animated GIF or a multipage TIFF: resizing would keep only the first frame or page.
        let frames = CGImageSourceGetCount(source)
        guard frames == 1 else { return .skipped("\(name) has \(frames) frames or pages: left as it is") }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longestSide,
        ] as CFDictionary) else { throw failed("Resize", name, "can't be scaled") }
        let writable = QuickFileKind.writableImages.contains(type)
        let outType = writable ? type : UTType.jpeg.identifier
        let ext = writable ? (name as NSString).pathExtension : "jpg"
        let folder = (path as NSString).deletingLastPathComponent
        let partial = QuickActionNames.partial(in: folder, ext: ext.isEmpty ? "img" : ext)
        defer { removePartial(partial) }
        guard let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: partial) as CFURL, outType as CFString, 1, nil) else {
            throw failed("Resize", name, "can't write the format")
        }
        // The pixels are already the right way up: the copied metadata says so, or the photo would turn again.
        var meta = props
        meta[kCGImagePropertyOrientation] = 1
        if var tiff = meta[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            meta[kCGImagePropertyTIFFDictionary] = tiff
        }
        meta[kCGImageDestinationLossyCompressionQuality] = 0.9
        CGImageDestinationAddImage(dest, image, meta as CFDictionary)
        guard CGImageDestinationFinalize(dest), let got = pixelSize(partial), max(got.width, got.height) <= longestSide, min(got.width, got.height) > 0 else {
            throw failed("Resize", name, "couldn't write the resized image")
        }
        let out = QuickActionNames.output(for: path, tag: "\(longestSide) px", ext: ext)
        try FileManager.default.moveItem(atPath: partial, toPath: out)
        return .made(out)
    }

    /// Remove Photo Location: the same image without its GPS data (EXIF and XMP), the pixels untouched where the
    /// format allows (JPEG, PNG, TIFF); others are saved again at full quality. Photos without a location are skipped.
    public static func removeLocation(_ path: String) throws -> QuickOutcome {
        let name = (path as NSString).lastPathComponent
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let type = CGImageSourceGetType(source), CGImageSourceGetCount(source) > 0 else {
            throw failed("Remove Location", name, "not a readable image")
        }
        guard hasLocation(path) else { return .skipped("\(name) has no location") }
        let folder = (path as NSString).deletingLastPathComponent
        let ext = (name as NSString).pathExtension
        let partial = QuickActionNames.partial(in: folder, ext: ext.isEmpty ? "img" : ext)
        defer { removePartial(partial) }
        let count = CGImageSourceGetCount(source)
        func write(lossless: Bool) -> Bool {
            try? FileManager.default.removeItem(atPath: partial)
            guard let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: partial) as CFURL, type, count, nil) else { return false }
            if lossless {
                let opts = [kCGImageMetadataShouldExcludeGPS: true] as CFDictionary
                return CGImageDestinationCopyImageSource(dest, source, opts, nil)
            }
            for i in 0..<count {
                CGImageDestinationAddImageFromSource(dest, source, i, [
                    kCGImagePropertyGPSDictionary: kCFNull as Any,
                    kCGImageMetadataShouldExcludeGPS: true,
                    kCGImageDestinationLossyCompressionQuality: 1.0,
                ] as CFDictionary)
            }
            return CGImageDestinationFinalize(dest)
        }
        guard (write(lossless: true) && pixelSize(partial) != nil && !hasLocation(partial))
                || (write(lossless: false) && pixelSize(partial) != nil && !hasLocation(partial)) else {
            throw failed("Remove Location", name, "couldn't remove the location")
        }
        let out = QuickActionNames.output(for: path, tag: "no location", ext: ext)
        try FileManager.default.moveItem(atPath: partial, toPath: out)
        return .made(out)
    }

    /// Whether an image carries a location: a GPS dictionary, or GPS tags in its XMP.
    public static func hasLocation(_ path: String) -> Bool {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return false }
        for i in 0..<CGImageSourceGetCount(source) {
            if let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any],
               let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any],
               gps[kCGImagePropertyGPSLatitude] != nil || gps[kCGImagePropertyGPSLongitude] != nil {
                return true
            }
            if let meta = CGImageSourceCopyMetadataAtIndex(source, i, nil),
               let tags = CGImageMetadataCopyTags(meta) as? [CGImageMetadataTag],
               tags.contains(where: { (CGImageMetadataTagCopyName($0) as String? ?? "").hasPrefix("GPS") }) {
                return true
            }
        }
        return false
    }

    public static func pixelSize(_ path: String) -> (width: Int, height: Int)? {
        guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
        return (w, h)
    }

    // MARK: Video

    /// A video's size, length and bit rates, for the menu's estimates.
    public static func videoInfo(_ path: String) throws -> VideoInfo {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        let name = (path as NSString).lastPathComponent
        let read = try blocking { () -> (CGSize, Float, Float, Double) in
            let video = try await asset.loadTracks(withMediaType: .video)
            let audio = try await asset.loadTracks(withMediaType: .audio)
            let duration = try await asset.load(.duration)
            guard let v = video.first else { throw failed("Make Video Smaller", name, "has no picture") }
            let (size, rate) = try await v.load(.naturalSize, .estimatedDataRate)
            var audioRate: Float = 0
            for a in audio { audioRate += try await a.load(.estimatedDataRate) }
            return (size, rate, audioRate, duration.seconds)
        }
        return VideoInfo(width: Int(abs(read.0.width)), height: Int(abs(read.0.height)), duration: read.3.isFinite ? read.3 : 0,
                         videoBitRate: Double(read.1), audioBitRate: Double(read.2), bytes: size(path))
    }

    /// Make Video Smaller: the picture scaled to `target` (by its short side) and encoded as HEVC with Apple's
    /// encoder, the sound kept as it is, into a new .mov. Waits at `pause`, stops at `cancel` (the partial file
    /// removed). `progress` gets 0-1. Videos already at the size or smaller, or that don't come out smaller, are
    /// skipped.
    public static func shrinkVideo(_ path: String, to target: VideoTarget, cancel: CancelToken, pause: PauseGate? = nil,
                                   progress: (Double) -> Void = { _ in }) throws -> QuickOutcome {
        let name = (path as NSString).lastPathComponent
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        let loaded = try blocking { () -> ([AVAssetTrack], [AVAssetTrack], CMTime) in
            (try await asset.loadTracks(withMediaType: .video), try await asset.loadTracks(withMediaType: .audio),
             try await asset.load(.duration))
        }
        guard let videoTrack = loaded.0.first else { throw failed("Make Video Smaller", name, "has no picture") }
        let (natural, transform, sourceRate) = try blocking { try await videoTrack.load(.naturalSize, .preferredTransform, .estimatedDataRate) }
        guard let dims = target.encodeSize(width: Int(abs(natural.width)), height: Int(abs(natural.height))) else {
            return .skipped("\(name) is already \(target.title) or smaller")
        }
        let duration = max(loaded.2.seconds, 0.001)
        let folder = (path as NSString).deletingLastPathComponent
        let partial = QuickActionNames.partial(in: folder, ext: "mov")
        defer { removePartial(partial) }

        let reader = try AVAssetReader(asset: asset)
        let videoOut = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        videoOut.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOut) else { throw failed("Make Video Smaller", name, "the picture can't be read") }
        reader.add(videoOut)
        let writer = try AVAssetWriter(outputURL: URL(fileURLWithPath: partial), fileType: .mov)
        writer.shouldOptimizeForNetworkUse = true
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: dims.width,
            AVVideoHeightKey: dims.height,
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Int(target.bitRate(sourceVideoBitRate: Double(sourceRate)))],
        ]
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw failed("Make Video Smaller", name, "this Mac can't encode HEVC")
        }
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        videoIn.expectsMediaDataInRealTime = false
        videoIn.transform = transform
        guard writer.canAdd(videoIn) else { throw failed("Make Video Smaller", name, "can't write the picture") }
        writer.add(videoIn)

        // Every sound track as it is (AAC stays AAC): passed through, not encoded again. A track that can't be kept
        // stops the video rather than leave it out.
        var audio: [(out: AVAssetReaderTrackOutput, input: AVAssetWriterInput)] = []
        for a in loaded.1 {
            let out = AVAssetReaderTrackOutput(track: a, outputSettings: nil)
            let hints = try blocking { try await a.load(.formatDescriptions) }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: hints.first)
            input.expectsMediaDataInRealTime = false
            guard reader.canAdd(out), writer.canAdd(input) else {
                throw failed("Make Video Smaller", name, "sound track \(audio.count + 1) can't be kept")
            }
            reader.add(out)
            writer.add(input)
            audio.append((out, input))
        }
        guard reader.startReading() else { throw failed("Make Video Smaller", name, reader.error?.localizedDescription ?? "can't be read") }
        guard writer.startWriting() else { throw failed("Make Video Smaller", name, writer.error?.localizedDescription ?? "can't be written") }
        writer.startSession(atSourceTime: .zero)

        var videoDone = false
        var audioDone = Array(repeating: false, count: audio.count)
        var broken = false
        while !(videoDone && !audioDone.contains(false)) {
            pause?.wait(cancel: cancel)
            if cancel.isCancelled || broken || reader.status == .failed || writer.status == .failed { break }
            var moved = false
            if !videoDone && videoIn.isReadyForMoreMediaData {
                if let sample = videoOut.copyNextSampleBuffer() {
                    broken = !videoIn.append(sample)
                    progress(min(1, CMSampleBufferGetPresentationTimeStamp(sample).seconds / duration))
                } else {
                    videoIn.markAsFinished()
                    videoDone = true
                }
                moved = true
            }
            for (i, (out, input)) in audio.enumerated() where !audioDone[i] && input.isReadyForMoreMediaData {
                if let sample = out.copyNextSampleBuffer() {
                    broken = broken || !input.append(sample)
                } else {
                    input.markAsFinished()
                    audioDone[i] = true
                }
                moved = true
            }
            if !moved { usleep(2_000) }
        }
        if cancel.isCancelled {
            reader.cancelReading()
            writer.cancelWriting()
            throw OperationError.cancelled
        }
        if broken || reader.status == .failed || writer.status == .failed {
            let why = (writer.error ?? reader.error)?.localizedDescription ?? "the encoder stopped"
            reader.cancelReading()
            writer.cancelWriting()
            throw failed("Make Video Smaller", name, why)
        }
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else {
            throw failed("Make Video Smaller", name, writer.error?.localizedDescription ?? "couldn't finish the file")
        }
        progress(1)
        guard size(partial) < size(path) else { return .skipped("\(name) didn't come out smaller at \(target.title)") }
        let dest = QuickActionNames.output(for: path, tag: target.title, ext: "mov")
        try FileManager.default.moveItem(atPath: partial, toPath: dest)
        return .made(dest)
    }

    // MARK: Helpers

    static func failed(_ what: String, _ name: String, _ why: String) -> OperationError {
        .failed(what, name.isEmpty ? why : "\(name): \(why)")
    }

    /// The hidden file, and anything AVFoundation left beside it (".sb-…" files after a cancel).
    static func removePartial(_ partial: String) {
        let fm = FileManager.default
        let folder = (partial as NSString).deletingLastPathComponent
        let name = (partial as NSString).lastPathComponent
        try? fm.removeItem(atPath: partial)
        for n in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] where n.hasPrefix(name) {
            try? fm.removeItem(atPath: (folder as NSString).appendingPathComponent(n))
        }
    }

    static func size(_ path: String) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private final class Box<T>: @unchecked Sendable { var result: Result<T, Error>? }

    /// Runs AVFoundation's async loads from a worker thread and waits for them. Never call it on the main thread.
    static func blocking<T>(_ work: @escaping () async throws -> T) throws -> T {
        let box = Box<T>()
        let done = DispatchSemaphore(value: 0)
        let run = UncheckedSendable(work)
        Task.detached {
            do { box.result = .success(try await run.value()) } catch { box.result = .failure(error) }
            done.signal()
        }
        done.wait()
        return try box.result!.get()
    }

    private struct UncheckedSendable<V>: @unchecked Sendable {
        let value: V
        init(_ v: V) { value = v }
    }
}

/// Test and QA files for Quick Actions: photos with a location, PDFs with large images, a short H.264 video.
public enum QuickFixtures {
    /// A JPEG (or another ImageIO type by `type`) of noise, with a GPS location when `gps` is true.
    public static func photo(_ path: String, width: Int, height: Int, gps: Bool, type: UTType = .jpeg, orientation: Int = 1) throws {
        guard let image = noiseImage(width: width, height: height),
              let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, type.identifier as CFString, 1, nil) else {
            throw OperationError.failed("Fixture", path)
        }
        var props: [CFString: Any] = [kCGImagePropertyOrientation: orientation, kCGImageDestinationLossyCompressionQuality: 0.95]
        if gps {
            props[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 47.37, kCGImagePropertyGPSLatitudeRef: "N",
                                                   kCGImagePropertyGPSLongitude: 8.54, kCGImagePropertyGPSLongitudeRef: "E"]
        }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw OperationError.failed("Fixture", path) }
    }

    /// A PDF with `pages` pages, each a full-page image of noise at 300 dpi (a scan): big, and shrinks well.
    public static func pdf(_ path: String, pages: Int) throws {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(URL(fileURLWithPath: path) as CFURL, mediaBox: &box, nil),
              let image = noiseImage(width: 1275, height: 1650) else { throw OperationError.failed("Fixture", path) }
        for _ in 0..<pages {
            ctx.beginPDFPage(nil)
            ctx.draw(image, in: box)
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    /// A 1-page PDF of shapes only (no images): nothing for Shrink PDF to gain.
    public static func plainPDF(_ path: String) throws {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(URL(fileURLWithPath: path) as CFURL, mediaBox: &box, nil) else { throw OperationError.failed("Fixture", path) }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 0.2, green: 0.3, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 72, y: 600, width: 468, height: 120))
        ctx.endPDFPage()
        ctx.closePDF()
    }

    /// An H.264 .mov (or .mp4) of moving noise at a high bit rate, with `soundTracks` AAC tracks of a tone.
    public static func video(_ path: String, width: Int, height: Int, seconds: Double, fps: Int = 24, soundTracks: Int = 0) throws {
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: path.hasSuffix(".mp4") ? .mp4 : .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 20_000_000],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        let rate = 44_100
        var sounds: [AVAssetWriterInput] = []
        for _ in 0..<soundTracks {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000,
            ])
            a.expectsMediaDataInRealTime = false
            writer.add(a)
            sounds.append(a)
        }
        guard writer.startWriting() else { throw writer.error ?? OperationError.failed("Fixture", path) }
        writer.startSession(atSourceTime: .zero)
        for (n, a) in sounds.enumerated() {
            let total = Int(seconds * Double(rate))
            var asbd = AudioStreamBasicDescription(mSampleRate: Double(rate), mFormatID: kAudioFormatLinearPCM,
                                                   mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                                                   mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1,
                                                   mBitsPerChannel: 16, mReserved: 0)
            var format: CMAudioFormatDescription?
            CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                                           extensions: nil, formatDescriptionOut: &format)
            var start = 0
            while start < total, let format {
                let count = min(4096, total - start)
                var pcm = [Int16](repeating: 0, count: count)
                for i in 0..<count { pcm[i] = Int16(8000 * sin(Double(start + i) * 2 * .pi * Double(440 * (n + 1)) / Double(rate))) }
                var block: CMBlockBuffer?
                CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: count * 2, blockAllocator: nil,
                                                   customBlockSource: nil, offsetToData: 0, dataLength: count * 2, flags: 0, blockBufferOut: &block)
                guard let block else { break }
                pcm.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: count * 2) }
                var sample: CMSampleBuffer?
                CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: count,
                                                                     presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: CMTimeScale(rate)),
                                                                     packetDescriptions: nil, sampleBufferOut: &sample)
                while !a.isReadyForMoreMediaData { usleep(1_000) }
                if let sample { a.append(sample) }
                start += count
            }
            a.markAsFinished()
        }
        var seed: UInt32 = 12345
        let frames = Int(seconds * Double(fps))
        for f in 0..<frames {
            while !input.isReadyForMoreMediaData { usleep(1_000) }
            guard let pool = adaptor.pixelBufferPool else { break }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let pb = buffer else { break }
            CVPixelBufferLockBaseAddress(pb, [])
            if let base = CVPixelBufferGetBaseAddress(pb) {
                let bytes = CVPixelBufferGetBytesPerRow(pb) * height
                let words = base.bindMemory(to: UInt32.self, capacity: bytes / 4)
                for i in 0..<(bytes / 4) {
                    seed = seed &* 1_664_525 &+ 1_013_904_223
                    words[i] = seed | 0xFF00_0000
                }
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: CMTimeScale(fps)))
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw writer.error ?? OperationError.failed("Fixture", path) }
    }

    static func noiseImage(width: Int, height: Int) -> CGImage? {
        var seed: UInt32 = 2026
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            bytes[i] = UInt8(truncatingIfNeeded: seed >> 8)
            bytes[i + 1] = UInt8(truncatingIfNeeded: seed >> 16)
            bytes[i + 2] = UInt8(truncatingIfNeeded: seed >> 24)
            bytes[i + 3] = 255
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
