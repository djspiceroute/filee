import AppKit
import FileeCore

/// QA's accessibility check (qa.py's a11y suite, SPEC 3.11): walks what VoiceOver reads in Filee's windows on screen, in the
/// app itself, so it never takes the focus or needs macOS's Accessibility permission (Apple's `performAccessibilityAudit`
/// drives the app through XCUITest, in front). It checks:
/// - every control and picture has a name, and never an icon's code name ("arrow.up.circle");
/// - a view that takes clicks is an element, or its buttons are;
/// - each row says its name, kind, size and date;
/// - a button takes the keyboard, with a focus ring;
/// - text reads at 4.5:1 on what is behind it (WCAG AA), measured on the drawn window;
/// - marks differ in shape, not only in colour.
/// It can't hear VoiceOver itself: it reads the same tree VoiceOver does.
struct AccessibilityAudit {
    private(set) var problems: [String] = []
    private(set) var counts: [String: Int] = [:]
    /// The lowest contrast seen, and where.
    private(set) var lowest = (ratio: 21.0, text: "")
    /// The names of the controls, for a step that looks for one ("Eject Backup").
    private(set) var names: Set<String> = []

    static let leastContrast = 4.5

    init(windows: [NSWindow], items: [FileItem]) {
        for w in windows {
            w.contentView?.layoutSubtreeIfNeeded()
            tree(w)
            guard let root = w.contentView?.superview ?? w.contentView else { continue }
            let byPath = Dictionary(items.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            views(root, byPath: byPath)
            // Behind a sheet the window is dimmed and off: its text is measured without one.
            if w.attachedSheet == nil, let shot = Drawn(root, base: w.backgroundColor) { contrast(root, shot) }
        }
        shapes()
        palette()
    }

    private mutating func fail(_ s: String) { if !problems.contains(s) { problems.append(s) } }
    private mutating func count(_ k: String) { counts[k, default: 0] += 1 }

    // MARK: What VoiceOver reads

    /// Asked by name: the elements are views, cells and AppKit's private ones, with no Swift type in common.
    private static func ask(_ o: NSObject, _ name: String) -> Any? {
        let s = NSSelectorFromString(name)
        return o.responds(to: s) ? o.perform(s)?.takeUnretainedValue() : nil
    }

    /// What is inside an element. A table's rows and their cells are AppKit's own, which answer only the older call.
    private static func children(_ o: NSObject) -> [NSObject] {
        if let c = ask(o, "accessibilityChildren") as? [NSObject], !c.isEmpty { return c }
        let old = NSSelectorFromString("accessibilityAttributeValue:")
        guard o.responds(to: old) else { return [] }
        return o.perform(old, with: NSAccessibility.Attribute.children.rawValue)?.takeUnretainedValue() as? [NSObject] ?? []
    }

    private static func role(_ o: NSObject) -> String { ask(o, "accessibilityRole") as? String ?? "" }
    private static func text(_ o: NSObject, _ name: String) -> String {
        (ask(o, name) as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let needName: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXSlider", "AXTextField", "AXTextArea", "AXComboBox",
        "AXImage", "AXDisclosureTriangle", "AXLink", "AXColorWell", "AXSplitter", "AXTable", "AXOutline", "AXList", "AXTabGroup",
        "AXRadioGroup", "AXToolbar", "AXIncrementor", "AXSegmentedControl", "AXGrid", "AXBrowser",
    ]

    /// Parts macOS makes and reads itself, with no way for an app to name them: the toolbar, a grid's section, Quick Look's text.
    private static func isSystemPart(_ o: NSObject) -> Bool {
        let c = NSStringFromClass(type(of: o))
        return c == "NSToolbarView" || c.hasPrefix("NSCollectionView") && c.hasSuffix("SectionAccessibility") || c.hasPrefix("QL")
    }

    /// A list's rows are AppKit's own elements, which answer nothing when asked their role this way: known by their class.
    private static func isRow(_ o: NSObject) -> Bool {
        role(o) == "AXRow" || ["NSTableRow", "NSOutlineRow"].contains(NSStringFromClass(type(of: o)))
    }

    private mutating func tree(_ window: NSWindow) {
        var seen = Set<ObjectIdentifier>()
        func walk(_ o: NSObject, _ path: String, _ depth: Int) {
            guard depth < 40, !seen.contains(ObjectIdentifier(o)) else { return }
            guard seen.count < 6000 else { return fail("too much to read: the rest of \(window.title) wasn't checked") }
            seen.insert(ObjectIdentifier(o))
            let role = Self.role(o), subrole = Self.text(o, "accessibilitySubrole")
            let titled = (Self.ask(o, "accessibilityTitleUIElement") as? NSObject).map { Self.text($0, "accessibilityValue") } ?? ""
            // A control's name is set on the view, and VoiceOver reads it for the view's cell (checked with System Events).
            let onView = (o as? NSCell)?.controlView.map { Self.text($0, "accessibilityLabel") } ?? ""
            let name = [onView, Self.text(o, "accessibilityLabel"), Self.text(o, "accessibilityTitle"), titled].first { !$0.isEmpty } ?? ""
            let here = path + " > " + (role.isEmpty ? "?" : role) + (name.isEmpty ? "" : " “\(name.prefix(30))”")
            // The window's own buttons and the scroll bars' parts are AppKit's, named by their subrole.
            let own = subrole.isEmpty || ["AXSwitch", "AXToggle", "AXSearchField", "AXSecureTextField", "AXTabButton", "AXOutlineRow", "AXTableRow",
                                          "AXSortButton", "AXSegment", "AXCollectionList", "AXSectionList", "AXContentList"].contains(subrole)
            if role == "AXScrollBar" { return }
            if own, Self.needName.contains(role), !Self.isSystemPart(o) {
                count("controls")
                if name.isEmpty { fail("no name: \(here) (\(type(of: o)))") }
                names.insert(name)
            }
            if Icons.symbolTable[name] != nil, name.contains(".") { fail("an icon's code name: \(here)") }
            if role == "AXRow" { count("rows") }
            // The first rows of a long list stand for the rest: 10,000 of them would leave no room for the other views.
            var listed = 0
            for c in Self.children(o) {
                if Self.isRow(c) {
                    listed += 1
                    if listed > 100 { continue }
                }
                walk(c, here, depth + 1)
            }
        }
        walk(window, window.title.isEmpty ? "\(type(of: window))" : "“\(window.title)”", 0)
    }

    // MARK: Clicks, keys and rows

    /// The class, of Filee's own, that takes the view's clicks itself.
    private static func takesClicks(_ v: NSView) -> Bool {
        var c: AnyClass? = type(of: v)
        while let k = c, Bundle(for: k) == Bundle.main {
            var n: UInt32 = 0
            if let list = class_copyMethodList(k, &n) {
                defer { free(list) }
                for i in 0..<Int(n) where method_getName(list[i]) == #selector(NSView.mouseDown(with:)) { return true }
            }
            c = class_getSuperclass(k)
        }
        return false
    }

    /// The part of a view that shows. A view that doesn't clip has a `visibleRect` larger than itself.
    private static func shown(_ v: NSView) -> NSRect { v.visibleRect.intersection(v.bounds) }

    /// macOS's own button: the window's 3, a search field's ×, the search button the toolbar folds the field into.
    private static func isSystemButton(_ b: NSControl) -> Bool {
        if NSStringFromClass(type(of: b)).hasPrefix("_NS") { return true }
        guard type(of: b) == NSButton.self else { return false }
        var up = b.superview
        while let u = up {
            // The field itself takes the keyboard, not the magnifier in it.
            if u is NSSearchField || NSStringFromClass(type(of: u)).hasPrefix("NSToolbar") { return true }
            up = u.superview
        }
        return false
    }

    /// On, with something to press: a capsule whose buttons are all greyed takes no keyboard.
    private static func canPress(_ b: NSControl) -> Bool {
        if let s = b as? TopBarSegments { return (0..<s.segmentCount).contains { s.isEnabled(forSegment: $0) } }
        guard b.isEnabled, b.action != nil else { return false }
        guard let s = b as? NSSegmentedControl else { return b is NSButton || b is NSSlider || b is NSSwitch }
        return (0..<s.segmentCount).contains { s.isEnabled(forSegment: $0) }
    }

    private mutating func views(_ v: NSView, byPath: [String: FileItem]) {
        guard !v.isHidden, Self.shown(v).width > 1, Self.shown(v).height > 1 else { return }
        if Self.takesClicks(v) {
            count("clickable views")
            let named = !Self.text(v, "accessibilityLabel").isEmpty || !Self.text(v, "accessibilityTitle").isEmpty
            let element = v.isAccessibilityElement() || v is NSControl
            if !element || !named { fail("takes clicks, but VoiceOver doesn't get it: \(type(of: v))") }
        }
        if let b = v as? NSControl, Self.canPress(b), !Self.isSystemButton(b) {
            count("buttons")
            if !b.acceptsFirstResponder { fail("the keyboard can't reach it: \(type(of: b)) “\(Self.text(b, "accessibilityLabel"))”") }
            if b.focusRingType == .none { fail("no focus ring: \(type(of: b)) “\(Self.text(b, "accessibilityLabel"))”") }
        }
        if let row = v as? SuggestionRowView {
            // A folder offered while a path is typed: its name and where it is, no size or date.
            count("suggestions")
            if (row.accessibilityLabel() ?? "").isEmpty { fail("a suggested folder says nothing") }
        } else if let row = v as? FileRowView {
            count("file rows")
            rowSays(row.accessibilityLabel(), name: row.subviews.lazy.compactMap { ($0 as? NameCellView)?.name.stringValue }.first ?? "",
                    item: row.path.flatMap { byPath[$0] })
        }
        if let tile = v as? ThumbTile {
            count("tiles")
            rowSays(tile.accessibilityLabel(), name: "", item: nil)
        }
        for s in v.subviews { views(s, byPath: byPath) }
    }

    private mutating func rowSays(_ words: String?, name: String, item: FileItem?) {
        guard let words, !words.isEmpty else { return fail("a row says nothing: “\(name)”") }
        if !words.hasPrefix(name) { fail("a row doesn't start with its name: “\(words)”") }
        guard words.contains(", modified ") else { return fail("a row without its date: “\(words)”") }
        guard let item else { return }
        if !words.contains(", " + Format.kind(item)) { fail("a row without its kind: “\(words)”") }
        if item.kind == .file, !item.isFolder, !words.contains(", " + Format.size(item.size)) { fail("a row without its size: “\(words)”") }
    }

    // MARK: Contrast

    /// The window as it's drawn, in sRGB: what is behind a text. (`NSBitmapImageRep.colorAt` gives the screen's own numbers as if
    /// they were in the old calibrated space: a red row read 4.05:1 instead of 4.9:1.)
    private struct Drawn {
        let root: NSView
        private let context: CGContext
        private let scale: CGFloat
        /// The window's own colour, under anything drawn with some clear left.
        let base: RGB

        init?(_ root: NSView, base: NSColor) {
            guard let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { return nil }
            root.cacheDisplay(in: root.bounds, to: rep)
            guard let image = rep.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            var b: RGB?
            root.effectiveAppearance.performAsCurrentDrawingAppearance { b = base.rgb }
            let under = b ?? RGB.white
            let all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            context.setFillColor(red: under.r, green: under.g, blue: under.b, alpha: 1)
            context.fill(all)
            context.draw(image, in: all)
            self.root = root
            self.context = context
            self.base = under
            scale = CGFloat(image.width) / max(1, root.bounds.width)
        }

        /// The colour most of the area has: the text covers less than half of it.
        func background(of rect: NSRect) -> RGB? {
            let r = rect.intersection(root.bounds)
            guard r.width >= 2, r.height >= 2, let data = context.data else { return nil }
            let px = data.assumingMemoryBound(to: UInt8.self), row = context.bytesPerRow
            var seen: [Int: (n: Int, r: Int, g: Int, b: Int)] = [:]
            let nx = min(48, Int(r.width * scale)), ny = min(12, Int(r.height * scale))
            for i in 0..<nx {
                for j in 0..<ny {
                    let x = r.minX + (CGFloat(i) + 0.5) * r.width / CGFloat(nx), y = r.minY + (CGFloat(j) + 0.5) * r.height / CGFloat(ny)
                    // The first row of a bitmap is its top.
                    let down = root.isFlipped ? y : root.bounds.height - y
                    let ix = min(context.width - 1, max(0, Int(x * scale))), iy = min(context.height - 1, max(0, Int(down * scale)))
                    let p = px + iy * row + ix * 4
                    let c = (Int(p[0]), Int(p[1]), Int(p[2]))
                    let key = (c.0 >> 2) << 12 | (c.1 >> 2) << 6 | (c.2 >> 2)
                    let s = seen[key] ?? (0, 0, 0, 0)
                    seen[key] = (s.n + 1, s.r + c.0, s.g + c.1, s.b + c.2)
                }
            }
            return seen.values.max { $0.n < $1.n }.map { s in
                let n = Double(s.n) * 255
                return RGB(r: Double(s.r) / n, g: Double(s.g) / n, b: Double(s.b) / n)
            }
        }
    }

    private mutating func contrast(_ v: NSView, _ shot: Drawn) {
        guard !v.isHidden, Self.shown(v).width > 6, Self.shown(v).height > 6 else { return }
        // A message on its way in or out: measured when it's there.
        if v is Toast, v.alphaValue < 1 { return }
        // The top bar's search field: macOS picks its text colour and the glass behind it, and the drawn window leaves glass out
        // (on macOS 26 its white text was measured on nothing). Its name and keyboard are still checked.
        if NSStringFromClass(type(of: v)) == "NSSearchToolbarItemView" { return }
        // The window's own red, yellow and green buttons carry the title "Button", which macOS never draws. In an active window
        // it was measured on their colour (2.18:1). The window's title beside them is still checked.
        if [.closeButton, .miniaturizeButton, .zoomButton].contains(where: { v.window?.standardWindowButton($0) === v }) { return }
        var inks: [(NSColor, String)] = []
        if let f = v as? NSTextField, f.isEnabled, !f.stringValue.isEmpty {
            inks = Self.inks(f.attributedStringValue, plain: f.textColor)
            // A label in a selected row of a system table: AppKit draws its text white by itself.
            if f.cell?.backgroundStyle == .emphasized, f.textColor == .labelColor || f.textColor == .controlTextColor { inks = [(.white, f.stringValue)] }
        } else if let b = v as? NSButton, !b.isBordered, b.isEnabled, b.imagePosition != .imageOnly, !b.title.isEmpty {
            inks = Self.inks(b.attributedTitle, plain: b.contentTintColor)
        } else if let t = v as? NSTextView, !t.isFieldEditor, let s = t.textStorage {
            inks = Self.inks(s, plain: t.textColor, link: t.linkTextAttributes?[.foregroundColor] as? NSColor)
        }
        if !inks.isEmpty, let behind = shot.background(of: v.convert(Self.shown(v), to: shot.root)) {
            var group = 1.0
            var up: NSView? = v
            while let u = up { group *= Double(u.alphaValue); up = u.superview }
            for (ink, words) in inks {
                var c: (RGB, Double)?
                v.effectiveAppearance.performAsCurrentDrawingAppearance {
                    let s = ink.usingColorSpace(.sRGB)
                    if let s, let rgb = s.rgb { c = (rgb, Double(s.alphaComponent)) }
                }
                guard let (rgb, own) = c else { continue }
                let drawn = shot.base.mixed(with: behind.mixed(with: rgb, own), group)
                measured(drawn.contrast(with: behind), "“\(words.prefix(40))” in \(type(of: v.superview ?? v))" + Self.titleBarWords(v))
            }
        }
        for s in v.subviews { contrast(s, shot) }
    }

    /// For text in a window's title bar, which macOS fills itself: what it is and in which window, to tell whose it is.
    private static func titleBarWords(_ v: NSView) -> String {
        guard let bar = v.superview, NSStringFromClass(type(of: bar)) == "NSTitlebarView" else { return "" }
        let act = (v as? NSControl)?.action.map(NSStringFromSelector) ?? "none", id = v.identifier?.rawValue ?? "none"
        return ", \(type(of: v)) at \(NSStringFromRect(v.frame)), action \(act), id \(id), window “\(v.window?.title ?? "")”"
    }

    private mutating func measured(_ ratio: Double, _ what: String) {
        count("texts")
        if ratio < lowest.ratio { lowest = (ratio, what) }
        if ratio < Self.leastContrast { fail(String(format: "%.2f:1 is too faint: ", ratio) + what) }
    }

    private static func inks(_ s: NSAttributedString, plain: NSColor?, link: NSColor? = nil) -> [(NSColor, String)] {
        var out: [(NSColor, String)] = []
        s.enumerateAttributes(in: NSRange(location: 0, length: s.length)) { a, r, _ in
            let words = (s.string as NSString).substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty, a[.attachment] == nil else { return }
            let c = a[.link] != nil ? link ?? a[.foregroundColor] as? NSColor : a[.foregroundColor] as? NSColor
            if let ink = c ?? plain { out.append((ink, words)) }
        }
        return out
    }

    /// The colours of the text the drive bar, the path and the badges draw themselves, on everything they draw it on,
    /// in the active pane and in the other one.
    private mutating func palette() {
        let look = AppDelegate.shared.activeWindow?.window?.effectiveAppearance ?? NSApp.effectiveAppearance
        var found: [(Double, String)] = []
        look.performAsCurrentDrawingAppearance {
            guard let bg = Theme.bg.rgb else { return }
            func on(_ top: NSColor, _ under: RGB) -> RGB {
                guard let c = top.usingColorSpace(.sRGB), let rgb = c.rgb else { return under }
                return under.mixed(with: rgb, Double(c.alphaComponent))
            }
            let hover = on(Theme.rowHover, bg)
            let pairs: [(String, NSColor, RGB)] = [
                ("muted on the list", Theme.muted, bg), ("muted on a bar", Theme.muted, on(Theme.surface, bg)),
                ("muted on a hovered button", Theme.muted, on(Theme.surface2, bg)), ("muted on a hovered row", Theme.muted, hover),
                ("small text on the grey selection", Theme.fg2, on(Theme.selectionInactive, bg)),
                ("a drive on its bar", Theme.fg2, on(Theme.surface, bg)),
                ("links on a bar", Theme.accentText, on(Theme.surface, bg)),
                ("errors on a bar", Theme.dangerText, on(Theme.surface, bg)),
                ("the accent's own text", Theme.accentFillText, on(Theme.accentFill, bg)),
            ]
            // The filter bar and Compare's, whatever the user's accent colour is.
            for (name, accent) in [("blue", NSColor.systemBlue), ("purple", .systemPurple), ("pink", .systemPink), ("red", .systemRed),
                                   ("orange", .systemOrange), ("yellow", .systemYellow), ("green", .systemGreen), ("graphite", .systemGray)] {
                let bar = on(Theme.soft(accent, dark: look.isDark), bg)
                // A lit button, the pane's drive and its current folder: the pane itself can be the other one (its type filter).
                let lit = on(Theme.tint(accent.usingColorSpace(.sRGB) ?? accent, Theme.onShare, over: Theme.bg), bg), k = Double(Theme.otherPane)
                found.append((on(Theme.fg, lit).contrast(with: lit), "text on a \(name) button that is on"))
                found.append((bg.mixed(with: on(Theme.fg, lit), k).contrast(with: bg.mixed(with: lit, k)), "the same in the other pane, \(name)"))
                for (what, ink) in [("small text", Theme.fg2), ("text", Theme.fg)] {
                    found.append((on(ink, bar).contrast(with: bar), "\(what) on a \(name) bar"))
                }
            }
            // The glass sidebar, at every strength: macOS's glass at its lightest and darkest in this look (over a white and a
            // black window, measured on screen, 23rd December 2026), under the veil.
            for base in look.isDark ? [93, 20] : [165, 244] as [CGFloat] {
                guard let glass = NSColor(srgbRed: base / 255, green: base / 255, blue: base / 255, alpha: 1).rgb else { continue }
                for n in SidebarGlass.notches {
                    let at = on(Theme.sidebarVeil(n), glass), name = "the glass sidebar at strength \(n), glass \(Int(base))"
                    found.append((on(Theme.muted, at).contrast(with: at), "small text on " + name))
                    for (what, tint) in [("a hovered row", Theme.rowHoverOnGlass(n)), ("the grey selection", Theme.selectionOnGlass(n))] {
                        let row = on(tint, at)
                        found.append((on(Theme.fg2, row).contrast(with: row), "small text on \(what), \(name)"))
                        if row.contrast(with: at) < 1.08 { fail("\(what) can't be told from its neighbours: \(name)") }
                    }
                }
            }
            for (what, ink, behind) in pairs {
                let c = on(ink, behind)
                found.append((c.contrast(with: behind), what))
                // The other pane is only text on these; links and errors are never in it.
                guard !what.contains("bar") || what.hasPrefix("muted") || what.hasPrefix("a drive"), !what.contains("own text") else { continue }
                let k = Double(Theme.otherPane)
                found.append((bg.mixed(with: c, k).contrast(with: bg.mixed(with: behind, k)), what + ", in the other pane"))
            }
        }
        for (r, w) in found { measured(r, w) }
    }

    // MARK: Not by colour alone

    private mutating func shapes() {
        let compare = PaneCompare.Mark.allCases.compactMap(CompareMarks.symbol)
        if Set(compare).count != compare.count { fail("2 compare marks have the same symbol") }
        let cloud = CloudStatus.Badge.allCases.map(\.symbol)
        if Set(cloud).count != cloud.count { fail("2 cloud badges have the same symbol") }
    }
}
