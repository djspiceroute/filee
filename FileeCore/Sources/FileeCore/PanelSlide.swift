import Foundation

/// How open a side panel is (SPEC 3, Sliding panels), from 0 (shut) to 1 (open), while it slides. A 2nd click half way
/// turns it round from where it is: slides never queue. Pure: the clock is the caller's.
public struct PanelSlide: Equatable {
    /// Where it's going.
    public private(set) var target: Double
    private var from: Double
    private var start: TimeInterval = 0
    private var duration: TimeInterval = 0

    public init(_ value: Double) {
        target = value
        from = value
    }

    /// Slides to `target` from wherever it is at `now`. The whole way takes `full` seconds, a part of it its share.
    /// `full` 0 (Reduce Motion) is there at once.
    public mutating func go(to target: Double, now: TimeInterval, full: TimeInterval) {
        guard target != self.target else { return }
        from = value(at: now)
        self.target = target
        start = now
        duration = max(0, full) * min(1, abs(target - from))
    }

    /// At `target` at once, whatever ran.
    public mutating func jump(to target: Double) { self = PanelSlide(target) }

    /// Fast first, then slower (ease out). Never past the target.
    public func value(at now: TimeInterval) -> Double {
        guard isRunning(at: now) else { return target }
        let left = 1 - min(1, max(0, (now - start) / duration))
        return from + (target - from) * (1 - left * left * left)
    }

    public func isRunning(at now: TimeInterval) -> Bool { duration > 0 && now < start + duration }
}

/// Whether the sidebar shows whole, as a thin strip with its button, or not at all (SPEC 3, Narrow window). Below `narrow`
/// points it folds to the strip so the panes keep their room, and comes back when the window grows. The person's own
/// choice (`visible`) is only what they chose: folding never changes it, so state.json and workspaces keep it.
public struct SidebarFold: Equatable {
    public enum Shape: String { case hidden, strip, open }

    /// The window width under which the sidebar folds.
    public static let narrow = 900.0
    /// The strip's width.
    public static let strip = 36.0

    /// The person wants a sidebar.
    public private(set) var visible: Bool
    /// Opened by hand while the window is narrow. Forgotten once the window is wide again.
    public private(set) var openedNarrow = false
    private var isNarrow = false

    public init(visible: Bool) { self.visible = visible }

    public var shape: Shape { !visible ? .hidden : isNarrow && !openedNarrow ? .strip : .open }

    public mutating func windowWidth(_ width: Double) {
        isNarrow = width < Self.narrow
        if !isNarrow { openedNarrow = false }
    }

    /// ⌘B and the buttons. Wide: shown or hidden. Narrow: open or folded; a hidden one opens.
    public mutating func toggle() {
        guard isNarrow else { return visible.toggle() }
        if shape == .open {
            openedNarrow = false
        } else {
            open()
        }
    }

    /// Whole, in any window.
    public mutating func open() {
        visible = true
        openedNarrow = isNarrow
    }

    /// The person's choice, set (Settings, a workspace, Hide Sidebar).
    public mutating func set(visible: Bool) {
        self.visible = visible
        openedNarrow = false
    }
}
