import Foundation

/// The size a resizable panel (Settings, Get Info, Batch Rename) was left at, kept in state.json's
/// `panelSizes` as "{width, height}" (the NSStringFromSize form). Restoring clamps it between the
/// panel's minimum and the screen, so a size saved on a big display still opens whole on a laptop.
public enum PanelSize {
    public static func text(width: Double, height: Double) -> String {
        "{\(Int(width.rounded())), \(Int(height.rounded()))}"
    }

    /// The width and height in a saved text, nil when it isn't 2 positive numbers.
    public static func parse(_ text: String?) -> (width: Double, height: Double)? {
        guard let text else { return nil }
        let parts = text.trimmingCharacters(in: CharacterSet(charactersIn: "{} "))
            .split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2, let w = parts[0], let h = parts[1], w > 0, h > 0, w.isFinite, h.isFinite else { return nil }
        return (w, h)
    }

    /// A saved size between `min` and `max` (the screen's room). When the screen is smaller than the minimum, the minimum wins.
    public static func clamp(_ size: (width: Double, height: Double),
                             min: (width: Double, height: Double),
                             max: (width: Double, height: Double)) -> (width: Double, height: Double) {
        (Swift.max(min.width, Swift.min(size.width, max.width)), Swift.max(min.height, Swift.min(size.height, max.height)))
    }
}
