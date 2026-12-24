import AppKit
import FileeCore

/// Slides the sidebar and the preview (SPEC 3, Sliding panels): calls `onFrame` for each frame until both are where they
/// go. `BrowserWindow.layoutAll` reads `sidebar` and `preview` and places everything by hand, as a drag of the divider does.
final class PanelSlides: NSObject {
    private(set) var sidebarSlide = PanelSlide(0)
    private(set) var previewSlide = PanelSlide(0)
    var onFrame: (() -> Void)?
    private weak var view: NSView?
    private var link: CADisplayLink?
    /// A covered window gets no display link frames: this ends the slide all the same. It stays out of the way of a link
    /// that draws, whose frames it would lay out a second time.
    private var timer: Timer?
    private static let timerStep: TimeInterval = 0.05
    private var lastFrame: TimeInterval = 0

    /// QA: frames that came from the display link, not the timer. None on a Mac without a display (GitHub's).
    private(set) var qaLinkFrames = 0

    /// QA scripts read the layout right after a command, so there panels move at once, unless a step asks for the slide.
    static var qaSlides = false

    init(view: NSView) { self.view = view }

    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    var sidebar: CGFloat { CGFloat(sidebarSlide.value(at: Self.now)) }
    var preview: CGFloat { CGFloat(previewSlide.value(at: Self.now)) }
    var sidebarMoving: Bool { sidebarSlide.isRunning(at: Self.now) }
    var previewMoving: Bool { previewSlide.isRunning(at: Self.now) }

    /// Where each panel goes. `animated` false: at once, but a slide already on its way there goes on (a window resize or
    /// a new row in the transfer panel lays out again in the middle of one).
    func go(sidebar: Bool, preview: Bool, animated: Bool) {
        let slides = animated && view?.window?.isVisible == true && (!QAHarness.isRunning || Self.qaSlides)
        let full = slides ? Theme.duration(.panel) : 0
        sidebarSlide.go(to: sidebar ? 1 : 0, now: Self.now, full: full)
        previewSlide.go(to: preview ? 1 : 0, now: Self.now, full: full)
        if sidebarMoving || previewMoving { start() }
    }

    private func start() {
        guard timer == nil else { return }
        let l = view?.displayLink(target: self, selector: #selector(frame(_:)))
        l?.add(to: .main, forMode: .common)
        link = l
        lastFrame = Self.now
        let t = Timer(timeInterval: Self.timerStep, repeats: true) { [weak self] _ in
            guard let self, Self.now - self.lastFrame > Self.timerStep * 0.9 else { return }
            self.tick()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    @objc private func frame(_ link: CADisplayLink) {
        qaLinkFrames += 1
        lastFrame = Self.now
        tick()
    }

    private func tick() {
        guard timer != nil else { return }
        if !sidebarMoving && !previewMoving {
            link?.invalidate()
            link = nil
            timer?.invalidate()
            timer = nil
        }
        // The last call lays out at rest: what slid away is hidden then.
        onFrame?()
    }
}

/// The sidebar's background: macOS's glass, so the desktop shows softly through (SPEC 3, Glass sidebar). Only the sidebar:
/// the top bar and the files stay solid. Solid here too when the person asked macOS for less transparency or more contrast.
final class SidebarPanel: FlippedView {
    private let content: NSScrollView
    private weak var outline: NSOutlineView?
    private var glass: NSGlassEffectView?
    /// Between the glass and the text: enough of the sidebar's own neutral colour for 4.5:1 on any desktop picture.
    private let veil = LayerColorView(.clear)
    /// Over the veil while another app is in front: the sidebar is solid then, exactly as without glass. It fades, so the
    /// glass itself never comes and goes.
    private let cover = LayerColorView(Theme.surface)
    private let holder = FlippedView()
    /// Glass brightens or darkens along its own edges: they lie this far outside the panel, which cuts them off.
    private static let rim: CGFloat = 40
    /// The glass came or went: the window is clear behind it, or opaque.
    var onChange: (() -> Void)?

    /// QA: stands in for System Settings > Accessibility > Display > Reduce transparency.
    static var qaReduceTransparency: Bool?
    /// QA's own pictures (cacheDisplay) can't draw glass: its scripts keep the solid sidebar unless a step asks for glass.
    static var qaGlass = false
    /// QA never brings Filee to the front, so there it counts as the front app unless a step says otherwise.
    static var qaAppActive: Bool?
    private static var appActive: Bool { qaAppActive ?? (isQA || NSApp.isActive) }

    /// Not `QAHarness.isRunning`: the window, and its sidebar, are made before the script starts.
    private static let isQA = ProcessInfo.processInfo.environment["FILEE_QA"] != nil

    static var wantsGlass: Bool {
        if isQA && !qaGlass { return false }
        return Theme.settings.glassSidebar && macSolid == nil
    }

    /// The macOS switch that keeps the sidebar solid, by its name; nil: none. QA: only what a step says, never this Mac's.
    static var macSolid: String? {
        if isQA { return qaReduceTransparency == true ? "Reduce transparency" : nil }
        let w = NSWorkspace.shared
        // Increase contrast turns Reduce transparency on with it: name the one the user picked.
        if w.accessibilityDisplayShouldIncreaseContrast { return "Increase contrast" }
        return w.accessibilityDisplayShouldReduceTransparency ? "Reduce transparency" : nil
    }

    var isGlass: Bool { glass != nil }

    /// Full screen: there's no desktop behind the window, only black.
    var solid = false { didSet { refresh() } }

    init(_ scroll: NSScrollView, outline: NSOutlineView) {
        content = scroll
        self.outline = outline
        super.init(frame: .zero)
        clipsToBounds = true
        addSubview(content)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refresh),
                                                          name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(appActiveChanged), name: name, object: nil)
        }
        refresh()
    }

    /// Filee came to the front, or another app did. Its own Settings and sheets change nothing.
    @objc func appActiveChanged() {
        guard isGlass else { return }
        Theme.animate(.feedback) { cover.animator().alphaValue = Self.appActive ? 0 : 1 }
    }

    /// QA: how strong the veil is in the theme that shows, 0 to 1.
    var qaVeil: Double {
        var a = 0.0
        effectiveAppearance.performAsCurrentDrawingAppearance { a = Double(veil.color.usingColorSpace(.sRGB)?.alphaComponent ?? 0) }
        return a
    }

    /// QA: the veil as set, as its layer has it and as the screen is drawn from, 0 to 1, and how far the solid cover is over it.
    var qaDrawn: [String: Double] {
        ["set": qaVeil, "layer": Double(veil.layer?.backgroundColor?.alpha ?? -1),
         "shown": Double(veil.layer?.presentation()?.backgroundColor?.alpha ?? -1), "cover": Double(cover.layer?.presentation()?.opacity ?? -1)]
    }

    /// QA: solid because another app is in front.
    var qaCovered: Bool { isGlass && cover.alphaValue == 1 }

    required init?(coder: NSCoder) { fatalError() }

    @objc func refresh() {
        let want = Self.wantsGlass && !solid
        if want { veil.color = Theme.sidebarVeil(Theme.settings.glassStrength) }
        guard want != isGlass else {
            if want { rowsFollow() }
            return
        }
        if want {
            let g = NSGlassEffectView(frame: bounds)
            g.style = .regular
            // Edge to edge, like the rest of the window: no floating card.
            g.cornerRadius = 0
            holder.frame = bounds
            cover.alphaValue = Self.appActive ? 0 : 1
            holder.addSubview(veil)
            holder.addSubview(cover)
            holder.addSubview(content)
            g.contentView = holder
            addSubview(g)
            glass = g
        } else {
            addSubview(content)
            glass?.contentView = nil
            glass?.removeFromSuperview()
            glass = nil
        }
        // Anything opaque in the sidebar would hide the glass.
        content.drawsBackground = !isGlass
        outline?.backgroundColor = isGlass ? .clear : Theme.surface
        rowsFollow()
        needsLayout = true
        onChange?()
    }

    /// The rows' tints depend on the glass and its strength.
    private func rowsFollow() {
        outline?.enumerateAvailableRowViews { row, _ in (row as? SidebarRowView)?.glassChanged() }
    }

    override func layout() {
        super.layout()
        guard let glass else {
            content.frame = bounds
            return
        }
        glass.frame = bounds.insetBy(dx: -Self.rim, dy: -Self.rim)
        holder.frame = glass.bounds
        veil.frame = holder.bounds
        cover.frame = holder.bounds
        content.frame = bounds.offsetBy(dx: Self.rim, dy: Self.rim)
    }
}

/// What a narrow window shows instead of the sidebar (SPEC 3, Narrow window): a thin strip with the sidebar's button.
/// A click anywhere on it opens the sidebar; so does holding dragged files over it, to drop them on a favourite.
final class SidebarStrip: FlippedView, NSSpringLoadingDestination {
    var onOpen: (() -> Void)?
    var onHide: (() -> Void)?
    private let fill = ColorView(Theme.surface)
    private(set) lazy var button = ClosureButton(symbol: "sidebar.left", tip: "Show Sidebar (⌘B)") { [weak self] in self?.onOpen?() }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        addSubview(fill)
        addSubview(button)
        KeyTips.set(button, "Show Sidebar (⌘B)", "toggleSidebar")
        registerForDraggedTypes([.fileURL])
        toolTip = "The window is narrow: the sidebar is folded. Click to open it."
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        fill.frame = bounds
        let side = Theme.Space.xl
        button.frame = NSRect(x: ((bounds.width - side) / 2).rounded(), y: Theme.Space.s, width: side, height: side)
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onOpen?() }
    }

    func makeMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(ClosureMenuItem(title: "Show Sidebar") { [weak self] in self?.onOpen?() })
        m.addItem(ClosureMenuItem(title: "Hide Sidebar") { [weak self] in self?.onHide?() })
        return MenuImages.decorate(m)
    }

    override func menu(for event: NSEvent) -> NSMenu? { makeMenu() }

    // The strip itself takes no files: it opens, and the sidebar's rows take them.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { [] }
    func springLoadingEntered(_ draggingInfo: NSDraggingInfo) -> NSSpringLoadingOptions { .enabled }
    func springLoadingUpdated(_ draggingInfo: NSDraggingInfo) -> NSSpringLoadingOptions { .enabled }
    func springLoadingActivated(_ activated: Bool, draggingInfo: NSDraggingInfo) { if activated { onOpen?() } }
    func springLoadingHighlightChanged(_ draggingInfo: NSDraggingInfo) {
        fill.color = draggingInfo.springLoadingHighlight == .none ? Theme.surface : Theme.accentSoft
    }
}
