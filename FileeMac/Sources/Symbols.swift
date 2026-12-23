import AppKit

/// Interface icons (SPEC 3, Icons): Phosphor 2.1.1 (MIT, phosphoricons.com) and Filee's own symbols, as SVGs in
/// Resources/Icons, or SF Symbols (Settings > Look > Icons). The code asks for SF Symbols' names; icons.json
/// maps each one to its Phosphor or Filee icon. Every view gets its icon here, 1 image per name, size and style.
///
/// The images are proxies drawn when shown (`cacheMode = .never`): a change in Settings (icon set, weight, duotone) and
/// a theme or accent switch show at the next redraw, with no view setting its image again. Each SVG is read once.
extension Icons {
    struct SymbolEntry: Decodable {
        let icon: String
        /// "fill" for the icons SF Symbols shows filled (eject.fill, xmark.circle.fill). Else the weight follows the size.
        let weight: String?
        /// Duotone (a soft fill under the line) while "Duotone accents on Filee symbols" is on, in the view's own tint:
        /// folders and drives in the sidebar.
        let duotone: Bool?
        /// One of Filee's own features: with duotone on, its soft fill takes the accent colour.
        let feature: Bool?
        /// Mirrored left to right (sidebar.right from sidebar-simple).
        let flip: Bool?
        /// The SF Symbol for a name SF Symbols doesn't have ("filee.sizeBrowser").
        let system: String?
    }

    enum SymbolStyle {
        /// A template image: the view tints it (contentTintColor, the menu's text colour).
        case template
        /// A Filee feature: the line in `line`, the soft fill in the accent colour while duotone is on. Template while it's off.
        case feature(line: NSColor)
        /// Drawn in 1 colour, for views that draw the image themselves (the path bar, the type badges).
        case tinted(NSColor)

        var key: String {
            switch self {
            case .template: return "t"
            case .feature(let c): return "f" + c.description
            case .tinted(let c): return "c" + c.description
            }
        }
    }

    static let symbolTable: [String: SymbolEntry] = {
        guard let url = Bundle.main.url(forResource: "icons", withExtension: "json", subdirectory: "Icons"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: SymbolEntry].self, from: data)) ?? [:]
    }()

    private static var proxies: [String: (image: NSImage, name: String, style: SymbolStyle)] = [:]
    /// The SVGs read so far. Behind a lock: `warm` reads the top bar's on another thread.
    private static var svgs: [String: NSImage] = [:]
    private static let svgLock = NSLock()
    private static var systemImages: [String: NSImage] = [:]

    /// Phosphor and the Filee symbols (default), or SF Symbols (settings.json `iconSet: "system"`).
    static var usesPhosphor: Bool { Theme.settings.iconSet != "system" }
    static var duotoneOn: Bool { Theme.settings.duotoneSymbols && usesPhosphor }

    /// The icon `name` (an SF Symbols name, or a Filee one in icons.json) for `size` points, as a template image.
    /// Made once and shared by every view that shows it (each copy costs its vector data: memory budget).
    static func symbol(_ name: String, size: CGFloat = 16) -> NSImage? { symbol(name, size: size, style: .template) }

    /// A Filee feature's icon (Copy to Other, the drop stack, Size Browser, Location colours, the Filee mark): duotone
    /// with the accent colour while the setting is on.
    static func feature(_ name: String, size: CGFloat = 16, line: NSColor = Theme.fg2) -> NSImage? {
        symbol(name, size: size, style: .feature(line: line))
    }

    /// `says`: what VoiceOver reads for the picture, for the few places with no label of their own (the top bar's segments).
    /// Anywhere else the image has no words: its view or menu item has the label.
    static func symbol(_ name: String, size: CGFloat, style: SymbolStyle, says: String? = nil) -> NSImage? {
        let key = "\(name)|\(size)|\(style.key)" + (says.map { "|" + $0 } ?? "")
        if let hit = proxies[key] { return hit.image }
        guard symbolTable[name] != nil || systemSymbol(name, size: size) != nil else { return nil }
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            draw(name, size: size, style: style, in: rect)
            return true
        }
        image.cacheMode = .never
        image.isTemplate = isTemplate(name, style)
        image.accessibilityDescription = says
        proxies[key] = (image, name, style)
        return image
    }

    /// The icon turned left to right, as a template image: an arrow that points at the pane on the left.
    static func mirrored(_ name: String, size: CGFloat = 16) -> NSImage? {
        guard symbol(name, size: size) != nil else { return nil }
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let turn = NSAffineTransform()
            turn.translateX(by: rect.width, yBy: 0)
            turn.scaleX(by: -1, yBy: 1)
            turn.concat()
            draw(name, size: size, style: .template, in: rect)
            return true
        }
        image.cacheMode = .never
        image.isTemplate = true
        return image
    }

    /// After a change to iconSet, iconWeight or duotoneSymbols: a feature icon is a template only while duotone is off.
    /// Then every window redraws.
    static func symbolSettingsChanged() {
        for (_, p) in proxies { p.image.isTemplate = isTemplate(p.name, p.style) }
        for w in NSApp.windows { w.contentView.map(redisplay) }
    }

    private static func redisplay(_ v: NSView) {
        v.needsDisplay = true
        v.subviews.forEach(redisplay)
    }

    private static func isTemplate(_ name: String, _ style: SymbolStyle) -> Bool {
        switch style {
        case .template: return true
        case .feature: return !(duotoneOn && symbolTable[name]?.feature == true)
        case .tinted: return false
        }
    }

    /// The weight for a size: settings.json `iconWeight`, "auto" (default) is Bold at 16 points and below, where
    /// Regular's 1 px lines look faint next to Lato, and Regular above.
    static func weight(for size: CGFloat) -> String {
        switch Theme.settings.iconWeight {
        case "regular": return "regular"
        case "bold": return "bold"
        default: return size <= 16 ? "bold" : "regular"
        }
    }

    /// The SVG Resources/Icons/<file>.svg, read once.
    static func svg(_ file: String) -> NSImage? {
        if let hit = svgLock.withLock({ svgs[file] }) { return hit }
        guard let url = Bundle.main.url(forResource: file, withExtension: "svg", subdirectory: "Icons"),
              let img = NSImage(contentsOf: url) else { return nil }
        img.isTemplate = true
        // Read twice at once: the first one stays, for the images already made with it (`painted` goes by its address).
        return svgLock.withLock {
            if let first = svgs[file] { return first }
            svgs[file] = img
            return img
        }
    }

    /// Reads the icons the window needs first on another thread, while the menus and the window are made.
    static func warm(_ names: [String], size: CGFloat) {
        guard usesPhosphor else { return }
        let duotone = duotoneOn
        var files: [String] = []
        for name in names {
            guard let e = symbolTable[name] else { continue }
            files.append("\(e.icon)-\(e.weight ?? weight(for: size))")
            if duotone, e.duotone == true || e.feature == true { files.append("\(e.icon)-duofill") }
        }
        DispatchQueue.global(qos: .userInteractive).async { for f in files { _ = svg(f) } }
    }

    private static func systemSymbol(_ name: String, size: CGFloat) -> NSImage? {
        let sf = symbolTable[name]?.system ?? name
        let key = "\(sf)|\(size)"
        if let hit = systemImages[key] { return hit }
        guard let raw = NSImage(systemSymbolName: sf, accessibilityDescription: nil) else { return nil }
        let img = raw.withSymbolConfiguration(.init(pointSize: (size * 0.8).rounded(), weight: .regular)) ?? raw
        systemImages[key] = img
        return img
    }

    private static func draw(_ name: String, size: CGFloat, style: SymbolStyle, in rect: NSRect) {
        let line: NSColor? = {
            switch style {
            case .template: return nil
            case .feature(let c): return c
            case .tinted(let c): return c
            }
        }()
        guard usesPhosphor, let e = symbolTable[name],
              let art = svg("\(e.icon)-\(e.weight ?? weight(for: size))") ?? svg("\(e.icon)-regular") else {
            // SF Symbols: centred at its own size, smaller if it doesn't fit.
            guard let img = systemSymbol(name, size: size) else { return }
            let s = img.size, k = min(1, rect.width / max(s.width, 1), rect.height / max(s.height, 1))
            let r = NSRect(x: rect.midX - s.width * k / 2, y: rect.midY - s.height * k / 2, width: s.width * k, height: s.height * k)
            if let line { paint(img, line, in: r) } else { img.draw(in: r) }
            return
        }
        NSGraphicsContext.saveGraphicsState()
        if e.flip == true, let ctx = NSGraphicsContext.current?.cgContext {
            ctx.translateBy(x: rect.maxX + rect.minX, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        }
        let soft = duotoneOn && (e.duotone == true || e.feature == true) ? svg("\(e.icon)-duofill") : nil
        switch style {
        case .template:
            // Only alpha counts: the soft layer at 25%, in the view's own tint.
            soft?.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.25)
            art.draw(in: rect)
        case .feature(let c):
            if e.feature == true, let soft { paint(soft, Theme.accent, in: rect, alpha: 0.35) }
            if e.feature == true && duotoneOn { paint(art, c, in: rect) } else { art.draw(in: rect) }
        case .tinted(let c):
            paint(art, c, in: rect)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    /// The bitmaps `paint` made, by icon, colour and size: an icon is painted once, not at every redraw.
    /// Behind a lock: AppKit may draw an image on any thread.
    private static var painted: [String: NSBitmapImageRep] = [:]
    private static let paintLock = NSLock()

    /// `image`'s shape filled with `colour`, through a bitmap at 3x: the fill can't touch what is already drawn.
    /// The colour resolves with the appearance being drawn (dynamic colours, the accent).
    private static func paint(_ image: NSImage, _ colour: NSColor, in rect: NSRect, alpha: CGFloat = 1) {
        let solid = colour.usingColorSpace(.deviceRGB) ?? colour
        let key = "\(ObjectIdentifier(image).hashValue)|\(solid)|\(rect.width)x\(rect.height)"
        if let hit = paintLock.withLock({ painted[key] }) {
            hit.draw(in: rect, from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
            return
        }
        let w = max(1, Int(rect.width * 3)), h = max(1, Int(rect.height * 3))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let full = NSRect(x: 0, y: 0, width: w, height: h)
        image.draw(in: full)
        solid.set()
        full.fill(using: .sourceIn)
        NSGraphicsContext.restoreGraphicsState()
        rep.size = rect.size
        // A theme or accent switch leaves the old colours behind: start again before they add up (9 KB for an icon of 16 pt).
        paintLock.withLock {
            if painted.count >= 200 { painted.removeAll() }
            painted[key] = rep
        }
        rep.draw(in: rect, from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
    }

    /// The title bar's Filee symbol (the app icon's chevrons, faint to solid), a template image.
    static var titleBarSymbol: NSImage? { svg("filee-titlebar") }
}
