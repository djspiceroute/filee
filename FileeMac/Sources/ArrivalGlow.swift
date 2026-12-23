import AppKit
import FileeCore

/// Main-thread coordinator for new-arrival glows and per-row Undo affordances (SPEC 3, 5.6–5.7).
enum ArrivalGlow {
    struct StepInfo {
        let isMove: Bool
        let count: Int
        let landedAt: TimeInterval
    }

    static let changed = Notification.Name("FileeArrivalGlowChanged")
    static let undoChanged = Notification.Name("FileeArrivalUndoChanged")

    private static var store = Arrivals()
    private static var stepInfo: [Int: StepInfo] = [:]
    private static var purgeWork: DispatchWorkItem?
    private static var occlusionObserver: NSObjectProtocol?

    /// QA's window is behind the others and still counts as seen. Read once: the environment is copied at each call.
    private static let underQA = ProcessInfo.processInfo.environment["FILEE_QA"] != nil

    /// Whether the person can see this view at all: not in a window behind others, nor in the pane that Single Pane hides.
    static func isSeen(_ view: NSView) -> Bool {
        guard let window = view.window, !view.isHiddenOrHasHiddenAncestor else { return false }
        return underQA || window.occlusionState.contains(.visible)
    }

    /// QA: how many times each item name's glow started. Stays empty outside QA.
    private(set) static var qaGlowStarts: [String: Int] = [:]

    static var isEmpty: Bool { store.isEmpty }
    static var waiting: Bool { store.waiting }

    static func qaResetCounts() { qaGlowStarts.removeAll() }

    /// Filee's own copy or move finished. Always refreshes the path entry and records its undo step.
    static func land(_ paths: [String], step: Int?, isMove: Bool) {
        let canonical = canonicalUnique(paths)
        guard !canonical.isEmpty else { return }
        let now = CACurrentMediaTime()
        store.land(canonical, step: step, at: now)
        if let step {
            stepInfo[step] = StepInfo(isMove: isMove, count: canonical.count, landedAt: now)
        }
        ensureOcclusionObserver()
        schedulePurge(at: now)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// Items found by a folder listing. Leaves any non-expired entry alone.
    static func notice(_ paths: [String]) {
        let canonical = canonicalUnique(paths)
        guard !canonical.isEmpty else { return }
        let now = CACurrentMediaTime()
        store.notice(canonical, at: now)
        guard store.waiting else { return }
        ensureOcclusionObserver()
        schedulePurge(at: now)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// Items that a new listing of `folder` has and the last one didn't. What a running copy or move is making there waits
    /// for `land`, when it's whole and has its Undo; anything else that came in meanwhile glows now.
    static func noticeFound(_ paths: [String], in folder: String) {
        guard !paths.isEmpty else { return }
        let writers = OperationCenter.shared.writers(into: folder)
        guard !writers.isEmpty else { return notice(paths) }
        // Off the main thread: a copy can have 100,000 sources.
        DispatchQueue.global(qos: .userInitiated).async {
            let others = paths.filter { path in
                !writers.contains { $0.names.covers($0.inside ?? (path as NSString).lastPathComponent) }
            }
            guard !others.isEmpty else { return }
            DispatchQueue.main.async { notice(others) }
        }
    }

    /// Marks an item made by New Folder, New File or templates so a following listing does not glow it.
    static func ignore(_ path: String) {
        guard !path.isEmpty else { return }
        let now = CACurrentMediaTime()
        store.ignore(canonicalUnique([path])[0], at: now)
        schedulePurge(at: now)
    }

    // A row's path is looked up as it is: panes already show canonical folders, and asking the disk for every row could
    // hold up scrolling on a network drive.

    /// Starts the glow for `path` if eligible and not started yet, or returns its existing start time while active.
    static func start(_ path: String) -> TimeInterval? {
        let now = CACurrentMediaTime()
        let wasStarted = underQA && store.started(path, at: now) != nil
        guard let startedAt = store.start(path, at: now) else { return nil }
        if underQA, !wasStarted {
            let name = (path as NSString).lastPathComponent
            qaGlowStarts[name, default: 0] += 1
        }
        return startedAt
    }

    /// Returns the start time of an already-started active glow without starting a new one.
    static func started(_ path: String) -> TimeInterval? {
        store.started(path, at: CACurrentMediaTime())
    }

    /// The undo step for `path`, only while that step is still the next thing Undo would revert.
    static func undoStep(for path: String) -> Int? {
        guard !store.isEmpty, let step = store.step(of: path, at: CACurrentMediaTime()),
              OperationCenter.shared.undoStack.isNext(step) else { return nil }
        return step
    }

    static func undoInfo(for step: Int) -> StepInfo? {
        guard OperationCenter.shared.undoStack.isNext(step) else { return nil }
        return stepInfo[step]
    }

    /// Shared undo step when every item in `items` belongs to the same active arrival step.
    static func sharedUndoStep(for items: [FileItem]) -> (step: Int, isMove: Bool)? {
        guard let first = items.first, let step = undoStep(for: first.path),
              let info = stepInfo[step] else { return nil }
        for item in items.dropFirst() {
            if undoStep(for: item.path) != step { return nil }
        }
        return (step, info.isMove)
    }

    /// VoiceOver note: true for 60 s after arrival.
    static func isRecent(_ path: String) -> Bool {
        guard !store.isEmpty else { return false }
        return store.isRecent(path, at: CACurrentMediaTime())
    }

    /// Label and tooltip for the row Undo button.
    static func undoTitle(for info: StepInfo) -> String {
        let base = info.isMove ? "Undo this move" : "Undo this copy"
        return info.count > 1 ? "\(base) of \(Format.items(info.count))" : base
    }

    static func performUndo(step: Int, from view: NSView) {
        guard OperationCenter.shared.undoStack.isNext(step) else { return }
        let wc = (view.window?.windowController as? BrowserWindowController) ?? AppDelegate.shared.activeWindow
        _ = wc?.perform("undo")
    }

    /// A pane that was hidden shows again: what arrived in it meanwhile glows now.
    static func revealed(in window: NSWindow?) {
        guard waiting, let window else { return }
        NotificationCenter.default.post(name: changed, object: window)
    }

    static func undoStepsChanged() {
        NotificationCenter.default.post(name: undoChanged, object: nil)
    }

    private static func canonicalUnique(_ paths: [String]) -> [String] {
        var cache: [String: String] = [:]
        var seen = Set<String>()
        var out: [String] = []
        out.reserveCapacity(paths.count)
        for path in paths where !path.isEmpty {
            let ns = path as NSString
            let rawParent = ns.deletingLastPathComponent
            let parent = cache[rawParent] ?? {
                let c = canonicalFolder(rawParent)
                cache[rawParent] = c
                return c
            }()
            let full = parent == "/" ? "/" + ns.lastPathComponent : parent + "/" + ns.lastPathComponent
            if seen.insert(full).inserted { out.append(full) }
        }
        return out
    }

    /// 1 timer for all entries. They all live equally long, so a timer already set is never too late.
    private static func schedulePurge(at now: TimeInterval) {
        guard purgeWork == nil, let expiry = store.nextExpiry else { return }
        let work = DispatchWorkItem {
            purgeWork = nil
            let t = CACurrentMediaTime()
            store.purge(at: t)
            stepInfo = stepInfo.filter { t - $0.value.landedAt < Arrivals.wait }
            schedulePurge(at: t)
            NotificationCenter.default.post(name: undoChanged, object: nil)
        }
        purgeWork = work
        // A little late, so the oldest entry has expired for sure and 1 pass takes its neighbours too.
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, expiry - now) + 0.5, execute: work)
    }

    /// One global window-occlusion observer so hidden windows never start glows and start them once revealed.
    private static func ensureOcclusionObserver() {
        guard occlusionObserver == nil else { return }
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main
        ) { note in
            guard waiting, let window = note.object as? NSWindow, window.occlusionState.contains(.visible),
                  window.windowController is BrowserWindowController else { return }
            NotificationCenter.default.post(name: changed, object: window)
        }
    }
}

/// The last listing of a folder opened in place (List) or shown in a deeper column (Columns), to find what arrived in it.
/// The pane's own folder has the same in FolderModel.
struct NestedListing {
    private var items: [FileItem]?
    private var listedAt: TimeInterval = 0

    /// `new` is the folder listed again, before any filter. The first listing finds nothing: everything was there.
    mutating func update(_ new: [FileItem], folder: String) {
        guard !ArchiveCache.shared.isInsideResolved(folder) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let old = items
        items = new
        defer { listedAt = now }
        guard let old else { return }
        ArrivalGlow.noticeFound(Arrivals.found(old: old, new: new, now: Date().timeIntervalSince1970, sinceLast: now - listedAt),
                                in: folder)
    }
}

/// The 2 s soft glow layer placed above a row's or tile's selection fill and below its cell content.
/// Its own opacity stays 0, so once the keyframe animation finishes no timer or cleanup is needed.
final class GlowTint {
    private var layer: CALayer?
    private var shownPath: String?
    private var shownStart: TimeInterval = 0
    private var still = false
    /// On a selected row in the active pane the ring is white, so it's drawn inside the row's fill: on the fill's edge
    /// it was lost against a light window.
    private var inside = false
    private static let insideBy: CGFloat = 1

    var hasLayer: Bool { layer != nil }

    func show(path: String, start: TimeInterval, in view: NSView, inset: (dx: CGFloat, dy: CGFloat),
              corner: Theme.Corner, selected: Bool, activePane: Bool) {
        let now = CACurrentMediaTime()
        guard now - start < Arrivals.glow else {
            hide()
            return
        }
        // Already running: layout, selection and theme changes place and colour it themselves.
        if shownPath == path, shownStart == start, layer?.animation(forKey: "glow") != nil { return }
        if layer == nil {
            view.wantsLayer = true
            guard let host = view.layer else { return }
            let l = CALayer()
            l.opacity = 0
            l.borderWidth = 1.5
            let sublayers = host.sublayers ?? []
            let idx = view.subviews.compactMap(\.layer).compactMap { sublayers.firstIndex(of: $0) }.min() ?? sublayers.count
            host.insertSublayer(l, at: UInt32(idx))
            layer = l
        }
        guard let layer else { return }
        shownPath = path
        shownStart = start
        place(in: view, inset: inset, corner: corner)
        colour(in: view, selected: selected, activePane: activePane)

        let anim = CAKeyframeAnimation(keyPath: "opacity")
        anim.duration = Arrivals.glow
        if Theme.motion {
            still = false
            anim.values = [0, 1, 1, 0]
            anim.keyTimes = [0, 0.075, 0.6, 1]
            anim.calculationMode = .linear
            anim.timingFunctions = [
                CAMediaTimingFunction(name: .easeOut),
                CAMediaTimingFunction(name: .linear),
                CAMediaTimingFunction(name: .easeIn),
            ]
        } else {
            still = true
            // Discrete takes 1 more time than values: full from the start to the end.
            anim.values = [1]
            anim.keyTimes = [0, 1]
            anim.calculationMode = .discrete
        }
        anim.beginTime = layer.convertTime(start, from: nil)
        anim.fillMode = .backwards
        anim.isRemovedOnCompletion = true
        layer.removeAnimation(forKey: "glow")
        layer.add(anim, forKey: "glow")
    }

    func hide() {
        guard layer != nil || shownPath != nil else { return }
        shownPath = nil
        shownStart = 0
        still = false
        layer?.removeAnimation(forKey: "glow")
    }

    func place(in view: NSView, inset: (dx: CGFloat, dy: CGFloat), corner: Theme.Corner) {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let more = inside ? Self.insideBy : 0
        layer.frame = view.bounds.insetBy(dx: inset.dx + more, dy: inset.dy + more)
        layer.cornerRadius = max(0, Theme.radius(corner) - more)
        CATransaction.commit()
    }

    func colour(in view: NSView, selected: Bool, activePane: Bool) {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if inside != (selected && activePane) {
            inside.toggle()
            let by = inside ? Self.insideBy : -Self.insideBy
            layer.frame = layer.frame.insetBy(dx: by, dy: by)
            layer.cornerRadius = max(0, layer.cornerRadius - by)
        }
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            if selected {
                layer.backgroundColor = NSColor.clear.cgColor
                layer.borderColor = (activePane ? Theme.accentFillText : Theme.accent).cgColor
            } else {
                layer.backgroundColor = Theme.accent.withAlphaComponent(0.16).cgColor
                layer.borderColor = Theme.accent.withAlphaComponent(0.6).cgColor
            }
        }
        CATransaction.commit()
    }

    /// QA: true while this layer's glow is running.
    var qaActive: Bool {
        guard let path = shownPath else { return false }
        return CACurrentMediaTime() - shownStart < Arrivals.glow && ArrivalGlow.started(path) == shownStart
    }

    /// QA: true when the active glow uses the still (discrete) Reduce Motion animation.
    var qaStill: Bool { qaActive && still }

    /// QA: true when the active glow's ring lies wholly inside `fill`, the selected row's or tile's colour.
    func qaRingInside(_ fill: NSRect) -> Bool {
        guard qaActive, let layer else { return false }
        return fill.insetBy(dx: 1, dy: 1).contains(layer.frame)
    }

    /// QA: true when the glow's ring passes above and below `rect` without touching it. The layer keeps its place after
    /// the glow ends, so a slow Mac that asks after the 2 s gets the same answer.
    func qaRingClear(of rect: NSRect) -> Bool {
        guard let layer else { return false }
        let hole = layer.frame.insetBy(dx: 0, dy: layer.borderWidth)
        return rect.minY >= hole.minY && rect.maxY <= hole.maxY
    }
}

/// Compact opaque pill button shown on a hovered arrived row while its copy/move is still the next undo step.
final class RowUndoButton: NSButton {
    var onPress: (() -> Void)?

    init() {
        super.init(frame: .zero)
        title = "Undo"
        isBordered = false
        bezelStyle = .regularSquare
        focusRingType = .default
        wantsLayer = true
        layer?.cornerRadius = Theme.radius(.small)
        layer?.borderWidth = 1
        target = self
        action = #selector(pressed)
        applyStyle(emphasized: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var preferredWidth: CGFloat {
        ceil(attributedTitle.size().width) + 2 * Theme.Space.s
    }

    func applyStyle(emphasized: Bool) {
        let font = Theme.system(.caption, weight: .medium)
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let fill = emphasized ? Theme.accentFill : Theme.surface2
            let border = emphasized ? Theme.accentFillText.withAlphaComponent(0.7) : Theme.line2
            let ink = emphasized ? Theme.accentFillText : Theme.fg
            layer?.backgroundColor = fill.cgColor
            layer?.borderColor = border.cgColor
            attributedTitle = NSAttributedString(string: "Undo", attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: para])
        }
    }

    @objc private func pressed() { onPress?() }
}
