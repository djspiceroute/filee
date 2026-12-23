import Foundation

/// An sRGB colour, 0 to 1 a channel: the maths behind the Location colours theme, kept out of AppKit so it is tested.
public struct RGB: Equatable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double

    public init(r: Double, g: Double, b: Double) {
        self.r = min(1, max(0, r))
        self.g = min(1, max(0, g))
        self.b = min(1, max(0, b))
    }

    /// "#rrggbb" or "rrggbb". Nil for anything else.
    public init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(r: Double((v >> 16) & 0xff) / 255, g: Double((v >> 8) & 0xff) / 255, b: Double(v & 0xff) / 255)
    }

    public var hex: String {
        String(format: "#%02x%02x%02x", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }

    /// WCAG relative luminance.
    public var luminance: Double {
        func lin(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    /// WCAG contrast ratio, 1 to 21.
    public func contrast(with other: RGB) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// `t` of the way to `other` (0 = self, 1 = other).
    public func mixed(with other: RGB, _ t: Double) -> RGB {
        RGB(r: r + (other.r - r) * t, g: g + (other.g - g) * t, b: b + (other.b - b) * t)
    }

    public static let white = RGB(r: 1, g: 1, b: 1)
    public static let black = RGB(r: 0, g: 0, b: 0)

    /// The colour, darkened just enough for white text on it to read (contrast 4.5 or more): selected rows and the
    /// current folder in the path. Orange and yellow get darker, a deep blue stays as it is.
    public var fillForWhiteText: RGB {
        var c = self
        var step = 0
        while c.contrast(with: .white) < 4.5 && step < 40 {
            step += 1
            c = mixed(with: .black, Double(step) * 0.025)
        }
        return c
    }

    /// The colour as text on `background`: pushed toward black or white, whichever reads there, until its contrast is
    /// 4.5 or more (WCAG AA). A colour that already reads stays as it is.
    public func readable(on background: RGB) -> RGB {
        let to: RGB = background.contrast(with: .white) > background.contrast(with: .black) ? .white : .black
        var c = self
        var step = 0
        while c.contrast(with: background) < 4.5 && step < 40 {
            step += 1
            c = mixed(with: to, Double(step) * 0.025)
        }
        return c
    }
}

/// The Location colours theme (settings.json `colourTheme: "location"`): each pane takes the colour of the place it
/// shows. `locationColours` maps a folder path ("~/Clients/Acme") or a volume name ("Backup") to a colour: a hex
/// ("#2f8a3a") or a Finder tag colour name ("green"). A folder colours everything inside it; the deepest one wins.
/// Without one, a volume keeps its sidebar colour and the startup disk is blue.
public enum LocationColours {
    /// The Finder tag colours, as names a person types in settings.json.
    public static let named: [String: String] = [
        "red": "#e5484d", "orange": "#e08a1e", "yellow": "#d4a72c", "green": "#2f8a3a", "blue": "#2f6fdb",
        "purple": "#8e44ad", "pink": "#d63384", "teal": "#16a085", "grey": "#8e8e93", "gray": "#8e8e93",
    ]
    /// The colours a disk's right-click menu offers, in the order of Finder's tags.
    public static let choices = ["red", "orange", "yellow", "green", "blue", "purple", "pink", "teal", "grey"]
    /// The startup disk's colour when settings.json gives none: the blue of the mock-up.
    public static let startupDefault = RGB(hex: "#2f6fdb")!

    /// A colour from a settings value: a hex or a tag name. Nil when it is neither.
    public static func colour(_ value: String) -> RGB? {
        let v = value.trimmingCharacters(in: .whitespaces).lowercased()
        if let hex = named[v] { return RGB(hex: hex) }
        return RGB(hex: v)
    }

    /// Is `key` the disk's own folder, written as a path ("/Volumes/Backup", "/")? Such an entry beats the disk's name.
    private static func isRoot(_ key: String, of root: String) -> Bool {
        func bare(_ p: String) -> String { p.count > 1 && p.hasSuffix("/") ? String(p.dropLast()) : p }
        return key.hasPrefix("/") && bare(key) == bare(root)
    }

    /// The `locationColours` after picking `choice` for a disk in its right-click menu; nil: back to its automatic colour.
    /// Its folders keep their own colours.
    public static func choosing(_ choice: String?, disk name: String, root: String, in overrides: [String: String]) -> [String: String] {
        var out = overrides.filter { !isRoot($0.key, of: root) }
        out[name] = choice
        return out
    }

    /// The colour set for a disk itself, by its path or its name, nil while it is automatic.
    public static func chosen(disk name: String, root: String, in overrides: [String: String]) -> RGB? {
        for (key, value) in overrides where isRoot(key, of: root) {
            if let c = colour(value) { return c }
        }
        return overrides[name].flatMap(colour)
    }

    public enum Match: Equatable, Sendable {
        /// A colour from settings.json; `key` is the entry that matched.
        case custom(RGB, key: String)
        /// A mounted volume with no colour of its own: it keeps the sidebar's colour for that name.
        case volume(name: String)
        /// The startup disk.
        case startup
    }

    /// Is `path` the folder `root` or inside it? Compares whole components: /Volumes/Back is not in /Volumes/B.
    static func isInside(_ path: String, _ root: String) -> Bool {
        if root == "/" { return path.hasPrefix("/") }
        let r = root.hasSuffix("/") ? String(root.dropLast()) : root
        return path == r || path.hasPrefix(r + "/")
    }

    /// The place `path` belongs to. `volumes`: the mounted volumes but the startup one, by mount point and name.
    /// `home` expands a leading ~ in the keys. Keys that are not folder paths are volume names; `startupName` is the
    /// startup disk's ("Macintosh HD").
    public static func match(path: String, overrides: [String: String], volumes: [(root: String, name: String)],
                             home: String, startupName: String = "Macintosh HD") -> Match {
        var best: (length: Int, match: Match)?
        func offer(_ length: Int, _ m: Match) {
            if best == nil || length > best!.length { best = (length, m) }
        }
        for (key, value) in overrides {
            guard key.hasPrefix("/") || key.hasPrefix("~"), let c = colour(value) else { continue }
            let folder = key == "~" ? home : key.hasPrefix("~/") ? home + key.dropFirst() : key
            // A folder colour beats its volume's when it is deeper or the volume itself ("/Volumes/Backup").
            if isInside(path, folder) { offer(folder == "/" ? 0 : folder.count + 1, .custom(c, key: key)) }
        }
        for v in volumes where v.root != "/" && isInside(path, v.root) {
            if let value = overrides[v.name], let c = colour(value) {
                offer(v.root.count, .custom(c, key: v.name))
            } else {
                offer(v.root.count, .volume(name: v.name))
            }
        }
        if let best { return best.match }
        if let value = overrides[startupName], let c = colour(value) { return .custom(c, key: startupName) }
        return .startup
    }
}
