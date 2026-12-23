import AppKit
import CoreText
import FileeCore

extension NSColor {
    /// "#rrggbb" or "#rrggbbaa".
    convenience init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        let r, g, b, a: CGFloat
        if s.count == 8 {
            r = CGFloat((v >> 24) & 0xff) / 255
            g = CGFloat((v >> 16) & 0xff) / 255
            b = CGFloat((v >> 8) & 0xff) / 255
            a = CGFloat(v & 0xff) / 255
        } else {
            r = CGFloat((v >> 16) & 0xff) / 255
            g = CGFloat((v >> 8) & 0xff) / 255
            b = CGFloat(v & 0xff) / 255
            a = 1
        }
        self.init(srgbRed: r, green: g, blue: b, alpha: a)
    }

    /// The contrast ratio (WCAG, 1 to 21) of 2 colours, resolved in the current drawing appearance. QA. 0: not RGB.
    static func contrast(_ a: NSColor?, _ b: NSColor?) -> Double {
        func luminance(_ c: NSColor?) -> Double? {
            guard let c = c?.usingColorSpace(.sRGB) else { return nil }
            func lin(_ v: CGFloat) -> Double { let v = Double(v); return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * lin(c.redComponent) + 0.7152 * lin(c.greenComponent) + 0.0722 * lin(c.blueComponent)
        }
        guard let x = luminance(a), let y = luminance(b) else { return 0 }
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// A colour that follows the window's light or dark appearance.
    static func pair(_ light: String, _ dark: String) -> NSColor {
        let l = NSColor(hex: light), d = NSColor(hex: dark)
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? d : l
        }
    }
}

/// Neutral Mac surfaces, light and dark; the one colour is the user's macOS accent (System Settings > Appearance),
/// so Filee follows it, Graphite included. Accent colours are dynamic: resolve them inside
/// `performAsCurrentDrawingAppearance`, and again on `NSColor.systemColorsDidChangeNotification` (BrowserWindow).
enum Theme {
    static let bg = NSColor.pair("#ffffff", "#1e1e1e")
    static let surface = NSColor.pair("#f5f5f7", "#252527")
    /// Over the sidebar's glass (SidebarPanel), under its text: the sidebar's own colour, never a tint, as strong as
    /// Settings > Look > Glass strength says (`SidebarGlass`).
    static func sidebarVeil(_ notch: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            var c = surface
            appearance.performAsCurrentDrawingAppearance { c = surface.usingColorSpace(.sRGB) ?? c }
            return c.withAlphaComponent(SidebarGlass.veil(notch, dark: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua))
        }
    }
    static let surface2 = NSColor.pair("#ececef", "#2c2c2e")
    static let line = NSColor.pair("#e5e5ea", "#38383a")
    static let line2 = NSColor.pair("#d1d1d6", "#48484a")
    static let fg = NSColor.pair("#1d1d1f", "#f2f2f7")
    static let fg2 = NSColor.pair("#3c3c43", "#d1d1d6")
    /// Secondary text. Reads at 4.5:1 or more on every surface, a hovered row and the dimmed pane too (WCAG AA; qa.py's
    /// a11y suite measures it). On the grey selection: `fg2`.
    static let muted = NSColor.pair("#58585d", "#aeaeb2")
    /// The pane that isn't active steps back this far. Lower, and its small text can't be read.
    static let otherPane: CGFloat = 0.88
    /// A name that steps back (cut, or the same in both compared panes): still 4.5:1 in the other pane.
    static let fade: CGFloat = 0.7
    /// The user's accent colour.
    static let accent = NSColor.controlAccentColor
    /// Filled selections (rows, current folder): the system's selected-content colour, which follows the accent.
    /// Darker where its white text wouldn't read (a yellow or orange accent).
    static let accentFill = NSColor(name: nil) { appearance in
        var c = NSColor.selectedContentBackgroundColor
        appearance.performAsCurrentDrawingAppearance { c = NSColor.selectedContentBackgroundColor.usingColorSpace(.sRGB) ?? c }
        return c.rgb.map { NSColor($0.fillForWhiteText) } ?? c
    }
    /// Text and icons on `accentFill`.
    static let accentFillText = NSColor.white
    /// The bar over the active pane, and its edge: half the accent, so the selected row stands out (roadmap item 34).
    /// Less in dark, where macOS darkens the selected row: at half, a blue or purple bar was nearly as strong as the row.
    static let activeBar = lighter(0.5, dark: 0.35)
    /// What is on, and where the active pane is: a lit button, the pane's drive, the current folder. A light tint of the
    /// accent; the accent itself is the selected row's. Text on it: `fg`. Opaque, because AppKit picks a lit button's
    /// black or white by the colour alone: over a see-through accent it drew white on pale.
    static let accentOn = lighter(onShare, dark: onShare)
    static let onShare: CGFloat = 0.3
    private static func lighter(_ light: CGFloat, dark: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            var c = NSColor.controlAccentColor, under = NSColor.white
            appearance.performAsCurrentDrawingAppearance {
                c = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? c
                under = bg.usingColorSpace(.sRGB) ?? under
            }
            let share = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return tint(c, share, over: under)
        }
    }
    /// `accent` thinned to a share of itself, over `under`: opaque.
    static func tint(_ accent: NSColor, _ share: CGFloat, over under: NSColor) -> NSColor {
        guard let a = accent.rgb, let b = under.rgb else { return accent }
        return NSColor(b.mixed(with: a, Double(share)))
    }
    /// Accent-coloured text on the window background (links, active labels).
    static let accentText = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        var c = NSColor.controlAccentColor
        appearance.performAsCurrentDrawingAppearance { c = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? c }
        // Pushed toward the text colour until it reads at small sizes on the surfaces (4.5:1), whatever the accent is.
        guard let rgb = c.rgb, let on = (dark ? NSColor(hex: "#2c2c2e") : NSColor(hex: "#ececef")).rgb else { return c }
        return NSColor(rgb.readable(on: on))
    }
    /// The lightest tint of the accent: filter bar, drop targets.
    static let accentSoft = NSColor(name: nil) { appearance in
        var c = NSColor.controlAccentColor
        appearance.performAsCurrentDrawingAppearance { c = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? c }
        return soft(c, dark: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
    }
    /// `accentSoft` for any accent. Small text on it: `fg2` (`muted` fell under 4.5:1 on a yellow or orange one).
    static func soft(_ accent: NSColor, dark: Bool) -> NSColor { accent.withAlphaComponent(dark ? 0.28 : 0.14) }
    /// Errors: failed transfers, rename problems, error messages. Never the accent, which the user picks.
    static let danger = NSColor.pair("#d70015", "#ff453a")
    static let dangerText = NSColor.pair("#c4001a", "#ff6961")
    static let success = NSColor.pair("#248a3d", "#30d158")
    static let warning = NSColor.pair("#c93400", "#ff9f0a")
    /// Selection in the inactive pane.
    static let selectionInactive = NSColor.pair("#dcdce0", "#3a3a3c")
    static let folderIcon = NSColor.pair("#6e6e73", "#a1a1a6")

    static var settings = Settings() {
        didSet { Format.sizeStyle = SizeStyle(base1000: settings.sizeUnitBase1000, threeDigits: settings.sizeThreeDigits) }
    }

    /// ⌘+ and ⌘-: each step scales the file lists by 10%.
    static var zoomSteps = 0
    static let zoomRange = -4...8
    static var zoom: CGFloat { pow(1.1, CGFloat(zoomSteps)) }

    static var listSize: CGFloat { (CGFloat(settings.fontSize) * zoom).rounded() }
    static var rowHeight: CGFloat { (listSize * 1.7).rounded() }
    /// A file's icon beside its name.
    static var listIcon: CGFloat { (listSize * 1.3).rounded() }
    /// The columns' headings: macOS's own size, larger when the list's text is larger than it comes.
    static var headingFont: NSFont { .systemFont(ofSize: max(TextSize.caption.rawValue, (listSize * 0.79).rounded())) }
    /// The pane's tab strip: the tab names use the file list's font and size.
    static var tabHeight: CGFloat { max(30, (listSize * 2.1).rounded()) }

    /// The file list font: SF Pro unless settings.json names another one.
    static func listFont(bold: Bool = false, italic: Bool = false, size: CGFloat? = nil) -> NSFont {
        let s = size ?? listSize
        var font: NSFont
        let name = settings.fontName
        if name.isEmpty || name.lowercased() == "system" || name == "SF Pro" {
            font = NSFont.systemFont(ofSize: s, weight: bold ? .semibold : .regular)
        } else {
            font = NSFont(name: name, size: s) ?? NSFont.systemFont(ofSize: s)
            if bold { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
        }
        if italic {
            let d = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.italic))
            font = NSFont(descriptor: d, size: s) ?? font
        }
        return font
    }

    /// The interface font at a size worked out from another one. Fixed sizes: `ui(_: TextSize)` (Design.swift).
    static func ui(points size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let bold = weight == .bold || weight == .semibold || weight == .heavy || weight == .black
        let key = settings.uiFontName + (bold ? "-Bold" : "-Regular")
        if uiFontNames[key] == nil { uiFontNames[key] = resolveFont(settings.uiFontName, bold: bold) ?? "" }
        return uiFontNames[key].flatMap { $0.isEmpty ? nil : NSFont(name: $0, size: size) } ?? NSFont.systemFont(ofSize: size, weight: weight)
    }

    /// PostScript names already found for `uiFontName`: every label asks. "" is a font this Mac doesn't have.
    private static var uiFontNames: [String: String] = [:]

    /// A family ("Lato") or one font of it as the font panel gives it ("Avenir-Medium"), regular or bold.
    private static func resolveFont(_ name: String, bold: Bool) -> String? {
        if let f = NSFont(name: name + (bold ? "-Bold" : "-Regular"), size: 13) { return f.fontName }
        guard let f = NSFont(name: name, size: 13) else { return nil }
        return bold ? NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask).fontName : f.fontName
    }

    /// Numbers that line up: the font with tabular (fixed-width) digits, for the Size column.
    static func tabular(_ font: NSFont) -> NSFont {
        let d = font.fontDescriptor.addingAttributes([.featureSettings: [[
            NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
            NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
        ]]])
        return NSFont(descriptor: d, size: font.pointSize) ?? font
    }

    /// Calm motion (settings.json `calmMotion`): off when the switch is off or macOS asks for reduced motion.
    /// QA's `reduceMotion` op stands in for the system setting.
    static var motion: Bool {
        settings.calmMotion && !(qaReduceMotion ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
    static var qaReduceMotion: Bool?
}

extension NSColor {
    convenience init(_ c: RGB, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat(c.r), green: CGFloat(c.g), blue: CGFloat(c.b), alpha: alpha)
    }

    var rgb: RGB? {
        guard let c = usingColorSpace(.sRGB) else { return nil }
        return RGB(r: Double(c.redComponent), g: Double(c.greenComponent), b: Double(c.blueComponent))
    }
}

/// A pane's colours in the Location colours theme (settings.json `colourTheme: "location"`, SPEC 3, Location colours): the bar over it,
/// its tab row and path, its selection and current folder, all from the colour of the place it shows.
/// Nil in the accent theme: every view then keeps its Theme colour.
struct PaneTint: Equatable {
    let base: RGB
    /// Where the colour came from: a settings.json key, a volume name or "startup" (QA reads it).
    let source: String

    /// The thin line over the pane, and the disk's icon in its drive bar and path: 1 shade for the 3 of them.
    var mark: NSColor {
        let b = base
        return NSColor(name: nil) { a in NSColor(Self.shade(b, dark: a.isDark)) }
    }
    /// The colour itself, a little lighter in dark mode.
    static func shade(_ c: RGB, dark: Bool) -> RGB { dark ? c.mixed(with: .white, 0.15) : c }
    /// Selected rows and the current folder: dark enough for white text (4.5:1), in both modes.
    var fill: NSColor { NSColor(base.fillForWhiteText) }
    var fillText: NSColor { .white }
    /// The selection while the pane is not active; in the active one, its drive, its current folder and the type filter
    /// that is on: a tint that keeps the normal text colour.
    var soft: NSColor {
        let b = base
        return NSColor(name: nil) { a in NSColor(b, alpha: a.isDark ? 0.34 : 0.2) }
    }
    /// The tab row and the path row: the faintest wash of the colour.
    var head: NSColor {
        let b = base
        return NSColor(name: nil) { a in NSColor(b, alpha: a.isDark ? 0.16 : 0.08) }
    }
    /// Accent-like text (the inactive pane's current folder): the colour pushed toward the text colour.
    var text: NSColor {
        let b = base
        return NSColor(name: nil) { a in NSColor(a.isDark ? b.mixed(with: .white, 0.45) : b.mixed(with: .black, 0.35)) }
    }
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}

extension Theme {
    static var locationTheme: Bool { settings.colourTheme == "location" }

    /// The pane colours for a folder, or nil in the accent theme. `volumes`: the sidebar's (mount point, name, colour).
    static func paneTint(for path: String, volumes: [(root: String, name: String, colour: NSColor)]) -> PaneTint? {
        locationTheme ? paneTintIgnoringTheme(for: path, volumes: volumes) : nil
    }

    /// The colours a folder takes in the Location theme, whichever theme is on (the Settings pane shows them).
    static func paneTintIgnoringTheme(for path: String, volumes: [(root: String, name: String, colour: NSColor)]) -> PaneTint {
        let startupName = volumes.first { $0.root == "/" }?.name ?? "Macintosh HD"
        let m = LocationColours.match(path: path, overrides: settings.locationColours,
                                      volumes: volumes.map { ($0.root, $0.name) }, home: NSHomeDirectory(), startupName: startupName)
        switch m {
        case .custom(let c, let key): return PaneTint(base: c, source: key)
        case .volume(let name):
            let c = volumes.first { $0.name == name }?.colour.rgb ?? LocationColours.startupDefault
            return PaneTint(base: c, source: name)
        case .startup: return PaneTint(base: LocationColours.startupDefault, source: "startup")
        }
    }
}

/// The pane's container: views inside it (rows, the path) read its colours from here.
final class PaneContainerView: FlippedView {
    var tint: PaneTint?
}

extension NSView {
    /// The Location colours of the pane this view sits in, or nil (accent theme, or not in a pane).
    var paneTint: PaneTint? {
        var v: NSView? = self
        while let cur = v {
            if let pane = cur as? PaneContainerView { return pane.tint }
            v = cur.superview
        }
        return nil
    }
}

/// A plain view with a fill colour that follows the appearance.
final class ColorView: NSView {
    var color: NSColor { didSet { needsDisplay = true } }

    init(_ color: NSColor) {
        self.color = color
        super.init(frame: .zero)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isOpaque: Bool { false }
    // Since macOS 14 views don't clip by default: fill the bounds only, never the whole dirty rect.
    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        bounds.intersection(dirtyRect).fill()
    }
}

/// A plain colour over a large area: the layer's own colour, no bitmap. A `ColorView` as large as the window keeps 16 MB or
/// more of pixels (the memory budget, 22nd December 2026). AppKit calls `updateLayer` again when the theme changes.
final class LayerColorView: NSView {
    var color: NSColor { didSet { needsDisplay = true } }

    init(_ color: NSColor) {
        self.color = color
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = color.cgColor }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// A flipped plain view, for manual layout from the top.
class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// A label at a size that follows a setting (the sidebar's font). Fixed sizes: `label(_:size:)` (Design.swift).
func label(_ text: String, points size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = Theme.fg2) -> NSTextField {
    let l = NSTextField(labelWithString: text)
    l.font = Theme.ui(points: size, weight: weight)
    l.textColor = color
    l.lineBreakMode = .byTruncatingMiddle
    l.cell?.truncatesLastVisibleLine = true
    return l
}

/// A flat icon button using an SF Symbol.
func iconButton(_ symbol: String, tip: String, target: AnyObject?, action: Selector) -> NSButton {
    let b = NSButton(image: Icons.symbol(symbol) ?? NSImage(), target: target, action: action)
    b.isBordered = false
    b.bezelStyle = .regularSquare
    b.contentTintColor = Theme.muted
    b.toolTip = tip
    b.setAccessibilityLabel(tip.withoutKey)
    b.imageScaling = .scaleProportionallyDown
    b.setButtonType(.momentaryChange)
    return b
}

/// File icons, cached by type: 1 image per extension, per-file icons only for apps and volumes.
enum Icons {
    private static var cache: [String: NSImage] = [:]

    /// The item's icon. The list and columns get a 64 px bitmap (`small`): raw icons decode their large images, and a
    /// folder with apps, libraries and many file kinds cost 60 MB. `large` (thumbnails, up to 384 px) keeps the raw icon.
    static func icon(for item: FileItem, large: Bool = false) -> NSImage {
        let prefix = large ? "L:" : ""
        let key: String
        if item.isFolder {
            key = item.kind == .symlink ? "/link" : "/"
        } else if item.isPackage {
            // Apps carry their own icon.
            if let img = cache[prefix + "pkg:" + item.path] { return img }
            let raw = NSWorkspace.shared.icon(forFile: item.path)
            raw.size = NSSize(width: 32, height: 32)
            let img = large ? raw : small(raw)
            if cache.count < 4000 { cache[prefix + "pkg:" + item.path] = img }
            return img
        } else {
            key = item.ext
        }
        if let img = cache[prefix + key] { return img }
        let img: NSImage
        if item.isFolder {
            img = NSWorkspace.shared.icon(for: .folder)
        } else if let t = UTType(filenameExtension: key), !key.isEmpty {
            img = NSWorkspace.shared.icon(for: t)
        } else {
            img = NSWorkspace.shared.icon(for: .data)
        }
        img.size = NSSize(width: 32, height: 32)
        let out = large ? img : small(img)
        cache[prefix + key] = out
        return out
    }

    private static var customIcons: [String: NSImage?] = [:]

    /// Where a folder's own icon comes from.
    private enum OwnIcon { case none, file(String), finder }

    /// A lookup under way on another thread. `wait` before `result`.
    private final class IconLookup {
        private var result = OwnIcon.none
        private let done = DispatchGroup()
        init(_ path: String) {
            DispatchQueue.global(qos: .userInteractive).async(group: done) { self.result = Icons.ownIcon(of: path) }
        }
        func wait() -> OwnIcon {
            done.wait()
            return result
        }
    }

    private static var iconLookups: [String: IconLookup] = [:]

    /// Starts looking for these folders' own icons while the window is made. A cloud folder can take 10 ms to answer, and
    /// the sidebar asked them 1 after another on the main thread.
    static func lookUpFolderIcons(_ paths: [String]) {
        for p in paths where customIcons[p] == nil && iconLookups[p] == nil { iconLookups[p] = IconLookup(p) }
    }

    /// File system calls only: runs on any thread. Skipped under /Volumes: network shares can be slow.
    private static func ownIcon(of path: String) -> OwnIcon {
        guard !path.hasPrefix("/Volumes/") else { return .none }
        for name in folderIconFiles {
            let file = (path as NSString).appendingPathComponent(name)
            if access(file, R_OK) == 0 { return .file(file) }
        }
        var info = [UInt8](repeating: 0, count: 32)
        return getxattr(path, "com.apple.FinderInfo", &info, 32, 0, 0) == 32 && info[8] & 0x04 != 0 ? .finder : .none
    }

    /// The folder's own icon, else nil: an image in the folder named `.filee-icon.svg` or `.filee-icon.png` (it syncs with the
    /// folder), the Dropbox logo for a folder named Dropbox, else the folder's Finder icon (kHasCustomIcon in the Finder flags).
    /// Cached as a small bitmap. Skipped under /Volumes: network shares can be slow.
    static func customFolderIcon(_ path: String) -> NSImage? {
        if let hit = customIcons[path] { return hit }
        var icon: NSImage?
        if !path.hasPrefix("/Volumes/") {
            let found = iconLookups.removeValue(forKey: path)?.wait() ?? ownIcon(of: path)
            if case .file(let file) = found, let own = NSImage(contentsOfFile: file) {
                icon = small(own)
            } else if (path as NSString).lastPathComponent == "Dropbox",
               let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.getdropbox.dropbox") {
                // The folder's own icon is a folder with a small Dropbox mark, unreadable at sidebar size.
                icon = small(NSWorkspace.shared.icon(forFile: app.path))
            } else if case .finder = found {
                icon = small(NSWorkspace.shared.icon(forFile: path))
            }
        }
        customIcons[path] = icon
        return icon
    }

    /// A 64 px bitmap of an icon: drawing an app or folder icon as is keeps its large representations in memory.
    static func small(_ image: NSImage, px: Int = 64) -> NSImage {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return image }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: NSSize(width: px / 2, height: px / 2))
        out.addRepresentation(rep)
        return out
    }

    /// A folder's own icon file: the 1st that exists wins.
    static let folderIconFiles = [".filee-icon.svg", ".filee-icon.png"]

    /// The logo for a volume: the image file `volumeIcons` names for it, by its exact name, else by a key its name contains
    /// ("Philips" matches "PHILIPS DVT"). Nil when there is none.
    static func volumeLogo(_ name: String) -> NSImage? {
        let icons = Theme.settings.volumeIcons
        let file = icons[name] ?? icons.first(where: { name.lowercased().contains($0.key.lowercased()) && $0.value.contains("/") })?.value
        guard let file, file.contains("/") else { return nil }
        return NSImage(contentsOfFile: file.expandingHome).map { small($0) }
    }

    /// Volume colours: readable on the light and the dark sidebar.
    static let volumePalette = ["#e74c3c", "#2f80ed", "#2f8a3a", "#d98a00", "#8e44ad", "#16a085", "#d63384", "#5c6bc0", "#c0632b", "#607d8b"]
        .map { NSColor(hex: $0) }

    /// 1 colour per volume name. A name keeps its colour from launch to launch; 2 mounted volumes never share one
    /// while the palette has room.
    static func volumeColours(_ names: [String]) -> [String: NSColor] {
        var taken = Set<Int>()
        var out: [String: NSColor] = [:]
        for name in names.sorted() where out[name] == nil {
            // djb2: String.hashValue changes at every launch.
            var slot = Int(name.unicodeScalars.reduce(UInt32(5381)) { ($0 &<< 5) &+ $0 &+ $1.value } % UInt32(volumePalette.count))
            for _ in 0..<volumePalette.count where taken.contains(slot) { slot = (slot + 1) % volumePalette.count }
            taken.insert(slot)
            out[name] = volumePalette[slot]
        }
        return out
    }

    /// The icon for a volume: a logo (an image file in `volumeIcons`), else a symbol:
    /// `volumeIcons` in settings.json first, then a word in the name ("NicVid": film), then the kind of disk
    /// (network share, external, internal).
    static func volumeStyle(path: String, name: String, isLocal: Bool?, isInternal: Bool?, color: NSColor) -> VolumeStyle {
        if path != "/", let logo = volumeLogo(name) { return VolumeStyle(symbol: "externaldrive", color: color, logo: logo) }
        return VolumeStyle(symbol: volumeSymbol(path: path, name: name, isLocal: isLocal, isInternal: isInternal),
                           color: path == "/" ? Theme.folderIcon : color)
    }

    private static func volumeSymbol(path: String, name: String, isLocal: Bool?, isInternal: Bool?) -> String {
        if path == "/" { return "internaldrive" }
        if let s = Theme.settings.volumeIcons[name], symbol(s) != nil { return s }
        let n = name.lowercased()
        let words: [([String], String)] = [
            (["scan"], "doc.viewfinder"),
            (["vid", "movie", "film"], "film"),
            (["mus", "audio", "sound", "podcast"], "music.note"),
            (["photo", "pic", "image", "camera"], "photo"),
            (["backup", "time machine"], "clock.arrow.circlepath"),
            (["doc"], "doc.text"),
            (["download"], "arrow.down.circle"),
            (["personal", "home"], "person.crop.circle"),
        ]
        for (keys, s) in words where keys.contains(where: { n.contains($0) }) { return s }
        if isLocal == false { return "server.rack" }
        if isInternal == true { return "internaldrive" }
        return "externaldrive"
    }
}

/// A volume's sidebar icon: a tinted symbol, or a logo drawn in its own colours.
struct VolumeStyle {
    var symbol: String
    var color: NSColor
    var logo: NSImage? = nil
}

import UniformTypeIdentifiers
