import AppKit
import FileeCore

/// Copies and moves in the menu bar (SPEC 5.7, item 66): while any runs, waits or is paused, an icon whose ring fills
/// with the whole queue's progress, there even with Filee hidden or its window closed. Its menu lists each transfer
/// with Pause or Resume, Cancel and Show in Filee. It comes after 1 second and goes with the last transfer.
/// Settings > Copies and moves: `menuBarTransfers` (on). What it says and when it shows: FileeCore's MenuBarProgress.
final class MenuBarTransfers: NSObject, NSMenuDelegate {
    static let shared = MenuBarTransfers()

    private(set) var item: NSStatusItem?
    private(set) var progress = MenuBarProgress()
    let menu = NSMenu()
    private var timer: Timer?
    private var isOpen = false
    /// The menu's line for each transfer, updated in place while the menu is open.
    private var lines: [Int: NSMenuItem] = [:]
    /// The transfers and states the menu was built for: only a change here builds it again under the pointer.
    private var builtFor: [String] = []
    private var drawn = ""

    /// QA works behind DJ's own menu bar: no icon there unless a step asks for it.
    private let qa = ProcessInfo.processInfo.environment["FILEE_QA"] != nil
    var qaAllowed = false { didSet { refresh() } }

    private var ops: OperationCenter { .shared }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    override init() {
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
    }

    // MARK: The icon

    /// A transfer was done: it counts as full until the queue is empty.
    func finishedOne() { progress.finish() }

    /// The icon and the open menu as the queue stands. Called on every change of the queue, then twice a second.
    func refresh() {
        progress.update(ops.jobs.map { .init(id: $0.id, state: $0.state, fraction: $0.transfer.lastProgress?.fraction ?? 0) }, now: now)
        let wanted = Theme.settings.menuBarTransfers && !progress.jobs.isEmpty && (!qa || qaAllowed)
        if wanted, timer == nil {
            // Common modes: the ring and the lines keep moving while a menu is open.
            let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.refresh() }
            t.tolerance = 0.1
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else if !wanted {
            timer?.invalidate()
            timer = nil
        }
        guard wanted, progress.visible(now: now) else {
            hide()
            return
        }
        show()
        if isOpen { updateMenu() }
    }

    private func show() {
        if item == nil {
            let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            // Where the person ⌘-dragged it. Not under QA, which shares their defaults.
            if !qa { i.autosaveName = "FileeTransfers" }
            i.menu = menu
            item = i
            drawn = ""
        }
        let words = progress.words
        guard words != drawn, let button = item?.button else { return }
        drawn = words
        button.image = Self.ring(progress.fraction, paused: progress.paused)
        button.toolTip = words
        button.setAccessibilityLabel(words)
    }

    private func hide() {
        guard let i = item else { return }
        if isOpen { menu.cancelTracking() }
        NSStatusBar.system.removeStatusItem(i)
        item = nil
    }

    /// A ring filled clockwise from the top, with Filee's chevrons (or a pause sign) inside: a template image, so macOS
    /// draws it dark, light or highlighted as the menu bar needs.
    static func ring(_ fraction: Double, paused: Bool, size: CGFloat = 18, mark: Bool = true) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let width = size / 9
            let r = rect.insetBy(dx: width / 2 + 0.5, dy: width / 2 + 0.5)
            let track = NSBezierPath(ovalIn: r)
            track.lineWidth = width
            NSColor.black.withAlphaComponent(0.3).setStroke()
            track.stroke()
            if fraction > 0 {
                let arc = NSBezierPath()
                arc.appendArc(withCenter: NSPoint(x: r.midX, y: r.midY), radius: r.width / 2, startAngle: 90,
                              endAngle: 90 - 360 * CGFloat(min(1, fraction)), clockwise: true)
                arc.lineWidth = width
                arc.lineCapStyle = .round
                NSColor.black.setStroke()
                arc.stroke()
            }
            if mark {
                let side = size * (paused ? 0.44 : 0.52)
                let inside = NSRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
                (paused ? Icons.symbol("pause.fill", size: side) : Icons.titleBarSymbol)?.draw(in: inside)
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    // MARK: The menu

    func menuNeedsUpdate(_ menu: NSMenu) { build() }
    func menuWillOpen(_ menu: NSMenu) { isOpen = true }
    func menuDidClose(_ menu: NSMenu) { isOpen = false }

    private func key() -> [String] { ops.jobs.map { "\($0.id) \($0.state.rawValue)" } }

    /// 1 transfer: its line, then its commands right under it. Several: a line each with its commands in a submenu, then
    /// Pause All and Resume All.
    private func build() {
        menu.removeAllItems()
        lines = [:]
        builtFor = key()
        let jobs = ops.jobs
        for job in jobs {
            // With a submenu the line opens it; alone, a click on it is Show in Filee.
            let line = ClosureMenuItem(title: MenuBarProgress.short(job.what)) { [weak self, weak job] in job.map { self?.showInFilee($0) } }
            line.toolTip = job.what
            lines[job.id] = line
            menu.addItem(line)
            if jobs.count == 1 {
                commands(for: job).forEach(menu.addItem)
            } else {
                let sub = NSMenu()
                sub.autoenablesItems = false
                commands(for: job).forEach(sub.addItem)
                line.submenu = sub
            }
        }
        if jobs.count > 1 {
            menu.addItem(.separator())
            if jobs.contains(where: { $0.state != .paused }) {
                menu.addItem(ClosureMenuItem(title: "Pause All") { [weak self] in self?.ops.pauseAll() })
            }
            if jobs.contains(where: { $0.state == .paused }) {
                menu.addItem(ClosureMenuItem(title: "Resume All") { [weak self] in self?.ops.resumeAll() })
            }
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Menu Bar Icon Settings…") { SettingsWindowController.shared.show(setting: "menuBarTransfers") })
        updateLines()
        MenuImages.decorate(menu)
    }

    private func commands(for job: TransferJob) -> [NSMenuItem] {
        let id = job.id
        let toggle = job.state == .paused
            ? ClosureMenuItem(title: "Resume") { [weak self] in self?.ops.resumeJob(id) }
            : ClosureMenuItem(title: "Pause") { [weak self] in self?.ops.pauseJob(id) }
        return [toggle,
                ClosureMenuItem(title: "Cancel") { [weak self] in self?.ops.cancelJob(id) },
                ClosureMenuItem(title: "Show in Filee") { [weak self, weak job] in job.map { self?.showInFilee($0) } }]
    }

    private func updateMenu() { if key() == builtFor { updateLines() } else { build() } }

    private func updateLines() {
        for job in ops.jobs {
            guard let line = lines[job.id] else { continue }
            line.subtitle = Self.detail(job)
            line.image = Self.ring(job.transfer.lastProgress?.fraction ?? 0, paused: job.state == .paused, size: MenuImages.iconSize, mark: false)
        }
    }

    /// "45% · 1.20 GB of 2.60 GB · 110 MB/s · 13 s left", "Paused at 45%", "Waiting for its turn".
    private static func detail(_ job: TransferJob) -> String {
        let p = job.transfer.lastProgress
        let percent = MenuBarProgress.percent(p?.fraction ?? 0)
        switch job.state {
        case .paused: return job.started ? "Paused at \(percent)" : "Paused before it started"
        case .waiting: return "Waiting for its turn"
        case .running:
            guard let p, p.bytesTotal > 0 else { return percent }
            return percent + " · " + TransferPanel.detail(p, elapsed: job.startedAt.map { Date().timeIntervalSince($0) } ?? 0)
        }
    }

    /// Show in Filee: Filee comes to the front on the window with the transfer's row. That window may be closed: the
    /// row then moves to the active one, or to a new one.
    func showInFilee(_ job: TransferJob) {
        let app = AppDelegate.shared!
        if !qa { NSApp.activate(ignoringOtherApps: true) }
        if app.windows.isEmpty { app.newWindow() }
        guard let w = app.windows.first(where: { $0.transfers === job.panel }) ?? app.activeWindow else { return }
        ops.showRow(of: job, in: w.transfers)
        w.transfers.show(history: false)
        if w.window?.isMiniaturized == true { w.window?.deminiaturize(nil) }
        if !qa { w.window?.makeKeyAndOrderFront(nil) }
    }
}
