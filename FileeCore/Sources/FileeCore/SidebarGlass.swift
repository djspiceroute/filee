import Foundation

/// How see-through the glass sidebar is (Settings > Look > Glass strength): 1 position, 5 notches, for both themes.
/// Each is the share of the sidebar's own colour between the glass and the text.
public enum SidebarGlass {
    /// 1: the most see-through. 5: nearly solid.
    public static let notches = 1...5
    public static let standard = 3

    /// Each notch is a step the eye can see: 5 of 255 or more in dark over white, 4 or more in light over black (measured on
    /// screen, 23rd December 2026; 2 to 5 before, and the slider seemed to do nothing). Light over white and dark over black
    /// hardly change at any notch: the glass has the veil's colour there. The see-through end stops where the small text
    /// still reads at 4.5:1.
    private static let dark = [0.50, 0.62, 0.75, 0.87, 0.97]
    private static let light = [0.55, 0.70, 0.85, 0.92, 0.98]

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
