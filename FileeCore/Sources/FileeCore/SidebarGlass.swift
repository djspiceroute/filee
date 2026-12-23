import Foundation

/// How see-through the glass sidebar is (Settings > Look > Glass strength): 1 position, 5 notches, for both themes.
/// Each is the share of the sidebar's own colour between the glass and the text.
public enum SidebarGlass {
    /// 1: the most see-through. 5: nearly solid.
    public static let notches = 1...5
    public static let standard = 3

    /// The see-through end stops where a white window behind still leaves the dark sidebar dark, and where the row under
    /// the pointer still stands out in light over black; the small text reads at 4.5:1 at every notch.
    private static let dark = [0.66, 0.70, 0.75, 0.85, 0.92]
    private static let light = [0.70, 0.78, 0.85, 0.90, 0.95]

    /// The nearest notch: settings.json can be edited by hand.
    public static func notch(_ value: Double) -> Int {
        guard value.isFinite else { return standard }
        return Int(min(Double(notches.upperBound), max(Double(notches.lowerBound), value.rounded())))
    }

    /// The veil's opacity, 0 to 1, at a notch (out of range: the nearest one).
    public static func veil(_ notch: Int, dark isDark: Bool) -> Double {
        (isDark ? dark : light)[min(notches.upperBound, max(notches.lowerBound, notch)) - 1]
    }

    /// A notch in words, for VoiceOver.
    public static func name(_ notch: Int) -> String {
        ["Most see-through", "More see-through", "Standard", "More solid", "Nearly solid"][min(notches.upperBound, max(notches.lowerBound, notch)) - 1]
    }
}
