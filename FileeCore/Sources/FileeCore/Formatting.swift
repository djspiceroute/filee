import Foundation
import UniformTypeIdentifiers

/// How every size reads (settings.json `sizeUnitBase1000` and `sizeThreeDigits`): 1 choice for the lists, Get Info, the
/// preview, the status bar and every message, so a file's size is the same number wherever it shows.
public struct SizeStyle: Equatable, Sendable {
    /// Base-1000 units ("1 GB" = 1000 MB) instead of base 2.
    public var base1000: Bool
    /// Always 3 significant digits ("8.40 MB", "84.0 KB"), else the short form ("8.4 MB").
    public var threeDigits: Bool

    public init(base1000: Bool = false, threeDigits: Bool = true) {
        self.base1000 = base1000
        self.threeDigits = threeDigits
    }
}

public enum Format {
    nonisolated(unsafe) private static var currentSizeStyle = SizeStyle()
    private static let sizeStyleLock = NSLock()

    /// The style in use. The app sets it from its settings; sizes are worded on background queues too.
    public static var sizeStyle: SizeStyle {
        get { sizeStyleLock.withLock { currentSizeStyle } }
        set { sizeStyleLock.withLock { currentSizeStyle = newValue } }
    }

    /// "512 B", "1.20 KB", "34.5 MB", "1.07 GB", in the style in use. `base1000` and `threeDigits` override it.
    public static func size(_ bytes: Int64, base1000: Bool? = nil, threeDigits: Bool? = nil) -> String {
        let style = sizeStyle
        let base1000 = base1000 ?? style.base1000
        if threeDigits ?? style.threeDigits {
            let p = sizeParts(bytes, base1000: base1000)
            return p.unit.isEmpty ? p.number : p.number + " " + p.unit
        }
        let base: Double = base1000 ? 1000 : 1024
        if bytes < 0 { return "--" }
        if Double(bytes) < base { return "\(bytes) B" }
        let units = ["KB", "MB", "GB", "TB", "PB"]
        var value = Double(bytes) / base
        var i = 0
        while value >= base, i < units.count - 1 {
            value /= base
            i += 1
        }
        let digits = value >= 100 ? 0 : (value >= 10 ? 1 : (i >= 2 ? 2 : 1))
        return String(format: "%.\(digits)f %@", value, units[i])
    }

    /// The file list's size column (settings.json `sizeThreeDigits`): always 3 significant digits, so every number has the
    /// same width and the column is a clean edge ("8.40", "84.0", "625"), with the unit apart ("MB"), for its own grey column.
    /// Below 1,000 bytes: the byte count and "B". A value that would round to 1,000 moves up a unit ("0.98 KB", not "1000 B").
    public static func sizeParts(_ bytes: Int64, base1000: Bool? = nil) -> (number: String, unit: String) {
        let base1000 = base1000 ?? sizeStyle.base1000
        if bytes < 0 { return ("--", "") }
        if bytes < 1000 { return ("\(bytes)", "B") }
        let base: Double = base1000 ? 1000 : 1024
        let units = ["KB", "MB", "GB", "TB", "PB", "EB"]
        var value = Double(bytes) / base
        var i = 0
        // 999.5 and up would print as "1000": the next unit instead (0.98 of it in base 2).
        while value >= 999.5, i < units.count - 1 {
            value /= base
            i += 1
        }
        let digits = value >= 99.95 ? 0 : (value >= 9.995 ? 1 : 2)
        return (String(format: "%.\(digits)f", value), units[i])
    }

    private static let timeFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let fullFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    /// "today 14:05", "yesterday 09:12", "3 days ago", else "2026-10-08 14:05". 24-hour clock.
    public static func date(_ seconds: Double, now: Date = Date()) -> String {
        guard seconds > 0 else { return "--" }
        let d = Date(timeIntervalSince1970: seconds)
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let day = cal.startOfDay(for: d)
        let days = cal.dateComponents([.day], from: day, to: today).day ?? 99
        switch days {
        case 0: return "today \(timeFormat.string(from: d))"
        case 1: return "yesterday \(timeFormat.string(from: d))"
        case 2...6: return "\(Count.of(days, "day", "days")) ago"
        default: return fullFormat.string(from: d)
        }
    }

    /// `date`'s words where there's room for more (Get Info): "3 days ago" leaves the time out, so the exact date follows
    /// it, "3 days ago (2026-10-08 14:05)".
    public static func dateAndTime(_ seconds: Double, now: Date = Date()) -> String {
        let short = date(seconds, now: now)
        return short.hasSuffix(" ago") ? "\(short) (\(fullDate(seconds)))" : short
    }

    private static let exactFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    /// "2026-10-08 14:05:31": the date as the disk has it, for technical details.
    public static func exactDate(_ seconds: Double) -> String {
        seconds > 0 ? exactFormat.string(from: Date(timeIntervalSince1970: seconds)) : "--"
    }

    public static func fullDate(_ seconds: Double) -> String {
        seconds > 0 ? fullFormat.string(from: Date(timeIntervalSince1970: seconds)) : "--"
    }

    nonisolated(unsafe) private static var kindCache: [String: String] = [:]
    private static let kindLock = NSLock()

    /// "Folder", "PDF document", "Markdown". Cached per extension.
    public static func kind(_ item: FileItem) -> String {
        if item.isFolder { return item.kind == .symlink ? "Folder (link)" : "Folder" }
        if item.kind == .symlink { return "Symlink" }
        let ext = item.ext
        if ext.isEmpty { return item.isPackage ? "Package" : "Document" }
        kindLock.lock()
        defer { kindLock.unlock() }
        let cacheKey = item.isPackage ? "pkg." + ext : ext
        if let k = kindCache[cacheKey] { return k }
        // A package's type conforms to .package, not .data: without it, "photoslibrary" read "PHOTOSLIBRARY file".
        let type = item.isPackage ? UTType(filenameExtension: ext, conformingTo: .package) : UTType(filenameExtension: ext)
        let k = type?.localizedDescription?.capitalizedFirst ?? ext.uppercased() + " file"
        kindCache[cacheKey] = k
        return k
    }

    nonisolated(unsafe) private static var shortKindCache: [String: String] = [:]

    /// The list's Kind column: 1 or 2 short words ("Excel", "Movie", "Word"), so the names get the room. The tooltip,
    /// Get Info and the preview keep the full `kind`. Cached per extension.
    public static func shortKind(_ item: FileItem) -> String {
        if item.isFolder { return "Folder" }
        if item.kind == .symlink { return "Link" }
        let ext = item.ext
        if ext.isEmpty { return kind(item) }
        if let k = shortKindByExt[ext] { return k }
        let cacheKey = item.isPackage ? "pkg." + ext : ext
        kindLock.lock()
        let hit = shortKindCache[cacheKey]
        kindLock.unlock()
        if let hit { return hit }
        let k = shortKind(ext: ext, isPackage: item.isPackage, full: kind(item))
        kindLock.lock()
        shortKindCache[cacheKey] = k
        kindLock.unlock()
        return k
    }

    /// The longest macOS description the Kind column shows as it is.
    static let shortKindLimit = 12

    private static func shortKind(ext: String, isPackage: Bool, full: String) -> String {
        if !isPackage, let t = UTType(filenameExtension: ext) {
            let families: [(UTType, String)] = [
                (.image, "Image"), (.audio, "Audio"), (.audiovisualContent, "Movie"), (.diskImage, "Disk image"),
                (.archive, "Archive"), (.font, "Font"), (.sourceCode, "Code"),
            ]
            if let family = families.first(where: { t.conforms(to: $0.0) }) { return family.1 }
        }
        if full.count <= shortKindLimit { return full }
        if isPackage { return "Package" }
        return ext.count <= 5 ? ext.uppercased() + " file" : "Document"
    }

    /// The words for the common extensions, where macOS's own are long ("Office Open XML spreadsheet") or wrong
    /// (".ts" is a video to macOS).
    private static let shortKindByExt: [String: String] = {
        var m: [String: String] = [:]
        func add(_ k: String, _ exts: [String]) { for e in exts { m[e] = k } }
        add("App", ["app"])
        add("Word", ["doc", "docx", "docm", "dot", "dotx"])
        add("Excel", ["xls", "xlsx", "xlsm", "xlsb", "xltx"])
        add("PowerPoint", ["ppt", "pptx", "pptm", "pps", "ppsx", "potx"])
        add("Pages", ["pages"])
        add("Numbers", ["numbers"])
        add("Keynote", ["key"])
        add("CSV", ["csv"])
        add("PDF", ["pdf"])
        add("Text", ["txt", "text", "log"])
        add("Rich text", ["rtf", "rtfd"])
        add("Markdown", ["md", "markdown", "mdown"])
        add("Web page", ["html", "htm", "webarchive"])
        add("JSON", ["json", "jsonc"])
        add("Archive", ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "zst"])
        add("Disk image", ["dmg", "iso"])
        add("Installer", ["pkg", "mpkg"])
        add("Code", ["ts", "tsx", "jsx", "mts", "cts"])
        return m
    }()

    /// "1 item", "12 items".
    public static func items(_ count: Int) -> String { Count.of(count, "item", "items") }
}

/// A count and its noun: "1 file", "0 files", "1,284 files". Every number shown with a noun goes through it,
/// so no label reads "1 files" and no count lacks its thousands separator.
public enum Count {
    public static func of(_ n: Int, _ one: String, _ many: String) -> String {
        "\(n.formatted()) \(n == 1 ? one : many)"
    }
}

public extension String {
    /// A name on 1 line: a line break in a file name shows as "⏎" (a name can hold one; a 1-line label would
    /// draw it as a 2nd line over the next row).
    var singleLine: String {
        guard contains(where: \.isNewline) else { return self }
        return String(map { $0.isNewline ? "⏎" : $0 })
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// Finder-like name order without ICU collation: case and accents ignored, digit runs compared as numbers
/// ("file 2" before "file 10"). Keys are built once per item, so 10,000 names sort in a few ms.
public enum NaturalOrder {
    public static func key(_ s: String) -> [UInt8] {
        Array(s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).utf8)
    }

    /// -1, 0 or 1.
    public static func compare(_ a: [UInt8], _ b: [UInt8]) -> Int {
        var i = 0, j = 0
        while i < a.count, j < b.count {
            let ca = a[i], cb = b[j]
            if isDigit(ca), isDigit(cb) {
                // Skip leading zeros, then the longer run is the larger number.
                var si = i, sj = j
                while si < a.count, a[si] == 48 { si += 1 }
                while sj < b.count, b[sj] == 48 { sj += 1 }
                var ei = si, ej = sj
                while ei < a.count, isDigit(a[ei]) { ei += 1 }
                while ej < b.count, isDigit(b[ej]) { ej += 1 }
                let la = ei - si, lb = ej - sj
                if la != lb { return la < lb ? -1 : 1 }
                var k = 0
                while k < la {
                    if a[si + k] != b[sj + k] { return a[si + k] < b[sj + k] ? -1 : 1 }
                    k += 1
                }
                i = ei
                j = ej
                continue
            }
            if ca != cb { return ca < cb ? -1 : 1 }
            i += 1
            j += 1
        }
        if a.count - i == b.count - j { return 0 }
        return a.count - i < b.count - j ? -1 : 1
    }

    @inline(__always) private static func isDigit(_ b: UInt8) -> Bool { b >= 48 && b <= 57 }
}
