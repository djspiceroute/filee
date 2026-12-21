import Foundation
import ImageIO
import UniformTypeIdentifiers

// Quick Actions (SPEC 5.10, roadmap R17): Shrink PDF, Combine into One PDF, Convert to JPEG, Resize Images,
// Remove Photo Location, Create PDF from Selection and Make Video Smaller. Each writes a new file next to the
// original and never changes or replaces it. The rules for which action shows for which files live here, where
// they're tested; the work itself is in QuickActionWork.swift.

/// What a file is, for Quick Actions: told by its type (UTI, from the name's extension), and for images and videos
/// by whether macOS can read (and for images write) that type.
public enum QuickFileKind: Equatable, Sendable {
    case pdf
    /// `writable`: ImageIO can write the type back (Remove Photo Location keeps the format). `jpeg`: already a JPEG.
    case image(writable: Bool, jpeg: Bool)
    case video
    /// A folder, or a file no Quick Action works on.
    case other

    public static func of(name: String, isFolder: Bool) -> QuickFileKind {
        guard !isFolder else { return .other }
        let ext = (name as NSString).pathExtension.lowercased()
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return .other }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .image), Self.readableImages.contains(type.identifier) {
            return .image(writable: Self.writableImages.contains(type.identifier), jpeg: type.conforms(to: .jpeg))
        }
        if type.conforms(to: .movie), Self.readableVideos.contains(type.identifier) { return .video }
        return .other
    }

    /// The image types ImageIO reads and writes on this Mac (SVG, for one, is an image it can't read).
    static let readableImages = Set(CGImageSourceCopyTypeIdentifiers() as? [String] ?? [])
    static let writableImages = Set(CGImageDestinationCopyTypeIdentifiers() as? [String] ?? [])
    /// The movie types AVFoundation opens (mp4, mov, m4v; not mkv or avi).
    static let readableVideos: Set<String> = [UTType.quickTimeMovie, .mpeg4Movie, .appleProtectedMPEG4Video, .movie]
        .map(\.identifier).reduce(into: Set<String>()) { $0.insert($1) }.union(["com.apple.m4v-video", "public.3gpp"])
}

public enum QuickAction: String, CaseIterable, Sendable {
    case shrinkPDF, combinePDFs, convertToJPEG, resizeImages, removeLocation, createPDF, makeVideoSmaller

    /// The command id (BrowserWindow.perform) and the right-click title.
    public var command: String { rawValue == "createPDF" || rawValue == "convertToJPEG" ? rawValue : "quick." + rawValue }

    public var title: String {
        switch self {
        case .shrinkPDF: return "Shrink PDF"
        case .combinePDFs: return "Combine into One PDF"
        case .convertToJPEG: return "Convert to JPEG"
        case .resizeImages: return "Resize Images"
        case .removeLocation: return "Remove Photo Location"
        case .createPDF: return "Create PDF from Selection"
        case .makeVideoSmaller: return "Make Video Smaller"
        }
    }

    /// The actions for a selection: only those that work for every selected item, in menu order. Folders, other
    /// files, or 2 kinds together (a PDF and a photo) show none: no action works on both.
    public static func available(for kinds: [QuickFileKind]) -> [QuickAction] {
        guard let first = kinds.first, first != .other, !kinds.contains(.other) else { return [] }
        let images = kinds.compactMap { k -> (writable: Bool, jpeg: Bool)? in
            if case let .image(w, j) = k { return (w, j) }
            return nil
        }
        if kinds.allSatisfy({ $0 == .pdf }) { return kinds.count >= 2 ? [.shrinkPDF, .combinePDFs] : [.shrinkPDF] }
        if kinds.allSatisfy({ $0 == .video }) { return [.makeVideoSmaller] }
        guard images.count == kinds.count else { return [] }
        var out: [QuickAction] = []
        // Already all JPEG: nothing to convert.
        if images.contains(where: { !$0.jpeg }) { out.append(.convertToJPEG) }
        out.append(.resizeImages)
        // Only where the format can be written back: the location goes, nothing else changes.
        if images.allSatisfy(\.writable) { out.append(.removeLocation) }
        out.append(.createPDF)
        return out
    }
}

/// The name of a Quick Action's new file: "<name> (<what>).<ext>" next to the original, made unique there.
public enum QuickActionNames {
    public static func output(for source: String, tag: String, ext: String? = nil, in folder: String? = nil) -> String {
        let dir = folder ?? (source as NSString).deletingLastPathComponent
        let name = (source as NSString).lastPathComponent
        let stem = (name as NSString).deletingPathExtension
        let e = ext ?? (name as NSString).pathExtension
        let base = e.isEmpty ? "\(stem) (\(tag))" : "\(stem) (\(tag)).\(e)"
        return (dir as NSString).appendingPathComponent(FileOps.uniqueName(base, in: dir))
    }

    /// A hidden file in the same folder to write into, so a stop part way never leaves a broken file under a real
    /// name, and the move into place is a rename on the same disk.
    public static func partial(in folder: String, ext: String) -> String {
        (folder as NSString).appendingPathComponent(".filee-quick-\(UUID().uuidString).\(ext)")
    }
}

/// Resize Images' sizes: the longest side in pixels.
public enum ImageSize: Int, CaseIterable, Sendable {
    case large = 2560, medium = 1600, small = 1024, tiny = 640

    public var title: String {
        switch self {
        case .large: return "Large (2560 px)"
        case .medium: return "Medium (1600 px)"
        case .small: return "Small (1024 px)"
        case .tiny: return "Tiny (640 px)"
        }
    }
}

/// Make Video Smaller's sizes, by the picture's short side (720p: 1280 x 720, or 720 x 1280 for a phone video),
/// with the HEVC bit rate each is encoded at.
public enum VideoTarget: Int, CaseIterable, Sendable {
    case p1080 = 1080, p720 = 720, p480 = 480

    public var title: String { "\(rawValue)p" }
    public var videoBitRate: Double {
        switch self {
        case .p1080: return 6_000_000
        case .p720: return 3_000_000
        case .p480: return 1_200_000
        }
    }

    /// The size to encode at for a picture of `width` x `height` (as stored, before rotation), nil when its short
    /// side is already this size or smaller (nothing to gain). Even numbers, as encoders need.
    public func encodeSize(width: Int, height: Int) -> (width: Int, height: Int)? {
        let short = min(width, height)
        guard short > rawValue, width > 0, height > 0 else { return nil }
        let scale = Double(rawValue) / Double(short)
        func even(_ v: Double) -> Int { max(2, Int((v / 2).rounded()) * 2) }
        return (even(Double(width) * scale), even(Double(height) * scale))
    }

    /// The bit rate used: this size's, but never more than 80% of the source's own video (a low bit rate source
    /// stays low).
    public func bitRate(sourceVideoBitRate: Double) -> Double {
        sourceVideoBitRate > 0 ? min(videoBitRate, sourceVideoBitRate * 0.8) : videoBitRate
    }

    /// About how big the new file is: video and audio bit rates over the duration, plus 1% for the container.
    public func estimatedBytes(duration: Double, sourceVideoBitRate: Double, audioBitRate: Double) -> Int64 {
        let bits = (bitRate(sourceVideoBitRate: sourceVideoBitRate) + max(0, audioBitRate)) * max(0, duration)
        return Int64(bits / 8 * 1.01)
    }
}

/// What a video is, for Make Video Smaller's menu: read once in the background, kept by path and date changed.
public struct VideoInfo: Equatable, Sendable {
    /// The picture as stored (before the rotation a phone video carries).
    public var width: Int
    public var height: Int
    public var duration: Double
    public var videoBitRate: Double
    public var audioBitRate: Double
    public var bytes: Int64

    public init(width: Int, height: Int, duration: Double, videoBitRate: Double, audioBitRate: Double, bytes: Int64) {
        self.width = width
        self.height = height
        self.duration = duration
        self.videoBitRate = videoBitRate
        self.audioBitRate = audioBitRate
        self.bytes = bytes
    }

    /// The menu's line for `target` over several videos: "720p · about 48 MB", or why it's skipped.
    public static func menuTitle(_ target: VideoTarget, videos: [VideoInfo?]) -> String {
        let known = videos.compactMap { $0 }
        guard known.count == videos.count else { return "\(target.title) · estimating…" }
        let todo = known.filter { target.encodeSize(width: $0.width, height: $0.height) != nil }
        guard !todo.isEmpty else {
            return "\(target.title) · already \(target.title) or smaller"
        }
        let bytes = todo.reduce(Int64(0)) {
            $0 + target.estimatedBytes(duration: $1.duration, sourceVideoBitRate: $1.videoBitRate, audioBitRate: $1.audioBitRate)
        }
        var title = "\(target.title) · about \(Format.size(bytes))"
        if todo.count < known.count { title += " (\(known.count - todo.count) skipped)" }
        return title
    }
}

/// How 1 Quick Action went over a selection: the new files, the ones left alone and why, the ones that failed.
public struct QuickResult: Sendable {
    public var created: [String] = []
    public var skipped: [String] = []
    public var errors: [String] = []
    public init() {}

    /// The message: "✅ Made 2 files", with what was skipped or failed.
    public func message(done verb: String) -> (text: String, error: Bool) {
        var parts: [String] = []
        if !created.isEmpty { parts.append("✅ \(verb) \(Format.items(created.count))") }
        if !skipped.isEmpty { parts.append(skipped.prefix(2).joined(separator: " · ") + (skipped.count > 2 ? " · \(skipped.count - 2) more skipped" : "")) }
        if !errors.isEmpty { parts.append("❌ " + errors.prefix(2).joined(separator: " · ")) }
        if parts.isEmpty { parts.append("Nothing to do") }
        return (parts.joined(separator: ". "), !errors.isEmpty)
    }
}
