import Foundation

/// How the list shares its width between Name and Kind when a pane is narrow (SPEC 3.3): the name gets its room first,
/// Kind gives way, and every other column keeps the width it needs, so a size is never cut.
public enum ColumnFit {
    /// The narrowest the name gets: below it the list scrolls sideways.
    public static let minName = 160.0
    /// The list's text size as Filee comes: up to it nothing is hidden, a list too wide for its pane scrolls sideways.
    public static let standardText = 14.0

    /// With larger text the name keeps room for as many letters.
    public static func minName(text: Double) -> Double { minName * max(1, text / standardText) }

    /// How many columns hide so that larger text leaves the name its room (`minName(text:)`): whole columns, never a cut one.
    /// - Parameters:
    ///   - giving: the narrowest widths of the columns that can go, the first to go first.
    ///   - kept: what the columns that never go take, together, without the name.
    ///   - gap: the space after every column.
    ///   - available: the room for all of them, gaps included.
    public static func hidden(name: Double, giving: [Double], kept: Double, gap: Double, available: Double, text: Double) -> Int {
        guard text > standardText else { return 0 }
        let room = available - kept - gap - min(name, minName(text: text))
        var rest = giving.reduce(0) { $0 + $1 + gap }, gone = 0
        while gone < giving.count, rest > room {
            rest -= giving[gone] + gap
            gone += 1
        }
        return gone
    }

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
