import Foundation

/// How the list shares its width between Name and Kind when a pane is narrow (SPEC 3.3): the name gets its room first,
/// Kind gives way, and every other column keeps the width it needs, so a size is never cut.
public enum ColumnFit {
    /// The narrowest the name gets: below it the list scrolls sideways.
    public static let minName = 160.0

    /// - Parameters:
    ///   - name, kind: the widths their contents ask for. `kind` is nil when the column is off.
    ///   - minKind: the narrowest Kind gets.
    ///   - others: what the other columns take, together.
    ///   - available: the room for all of them, gaps taken off.
    public static func widths(name: Double, kind: Double?, minKind: Double, others: Double,
                              available: Double) -> (name: Double, kind: Double?) {
        let room = available - others
        let fitted = kind.map { max(min($0, minKind), min($0, room - name)) }
        return (max(minName, min(name, room - (fitted ?? 0))), fitted)
    }
}
