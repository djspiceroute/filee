import Foundation

/// Where the divider between the 2 panes sits: the left pane's share of the room, kept in state.json as `paneSplit`.
/// A ratio, not a width, so the split follows the window when it resizes. Each pane keeps at least `minPaneWidth`
/// (when the window has room for both), and a drag that ends within `snap` px of the middle snaps to equal halves.
public enum PaneSplit {
    public static let equal = 0.5
    public static let range: ClosedRange<Double> = 0.1...0.9
    public static let minPaneWidth = 240.0
    public static let snap = 8.0
    /// The divider's own width, between the panes.
    public static let divider = 1.0

    /// A stored ratio made safe: NaN, infinities and values out of `range` come back clamped (NaN to equal halves).
    public static func clamp(_ ratio: Double) -> Double {
        guard ratio.isFinite else { return equal }
        return min(range.upperBound, max(range.lowerBound, ratio))
    }

    /// The left pane's width in whole points, for `total` points of room (both panes and the divider).
    public static func leftWidth(total: Double, ratio: Double) -> Double {
        let room = max(0, total - divider)
        let lo = min(minPaneWidth, room / 2)
        let hi = room - lo
        return min(hi, max(lo, (room * clamp(ratio)).rounded(.down)))
    }

    /// The ratio for a drag that puts the divider at `x` points from the left edge of the panes' room.
    public static func ratio(forDividerAt x: Double, total: Double) -> Double {
        let room = max(0, total - divider)
        guard room > 0, x.isFinite else { return equal }
        if abs(x - room / 2) <= snap { return equal }
        let lo = min(minPaneWidth, room / 2)
        let left = min(room - lo, max(lo, x))
        return clamp(left / room)
    }
}
