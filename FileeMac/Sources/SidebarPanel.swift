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
    /// A covered window gets no display link frames: this ends the slide all the same.
    private var timer: Timer?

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
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    @objc private func frame(_ link: CADisplayLink) { tick() }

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

/// The sidebar's own view: it slides whole, and cuts off what is past its edge.
final class SidebarPanel: FlippedView {
    private let content: NSScrollView

    init(_ scroll: NSScrollView) {
        content = scroll
        super.init(frame: .zero)
        clipsToBounds = true
        addSubview(content)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        content.frame = bounds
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
