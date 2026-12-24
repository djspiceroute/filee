import Foundation

/// The Size Browser's order (SPEC 3.5): largest first, until a heading is clicked. A row without a value (a folder that
/// isn't sized yet, the number of files in a file) stays last, whichever way the order runs.
public struct SizeOrder: Equatable, Sendable {
    public enum Key: Sendable { case name, size, files }

    public var key: Key
    public var ascending: Bool

    public init(_ key: Key = .size, ascending: Bool = false) {
        self.key = key
        self.ascending = ascending
    }

    /// Where each row goes, by size or by number of files. -1: no value.
    /// Ties go by size, largest first, then by plain name: localized comparisons cost 250 ms on 10,000 names.
    public func indices(bytes: [Int64], files: [Int], names: [String]) -> [Int] {
        if key == .name {
            let sorted = Self.byName(names)
            return ascending ? sorted : sorted.reversed()
        }
        let byFiles = key == .files, up = ascending
        return bytes.indices.sorted { x, y in
            let a = byFiles ? Int64(files[x]) : bytes[x], b = byFiles ? Int64(files[y]) : bytes[y]
            if a != b {
                if a < 0 || b < 0 { return b < 0 }
                return up ? a < b : a > b
            }
            if bytes[x] != bytes[y] { return bytes[x] > bytes[y] }
            return names[x] < names[y]
        }
    }

    /// The rows by name, as the list sorts them ("file 2" before "file 10"). Each name's key is built once.
    public static func byName(_ names: [String]) -> [Int] {
        let keys = names.map { NaturalOrder.key($0) }
        return names.indices.sorted { x, y in
            let r = NaturalOrder.compare(keys[x], keys[y])
            return r == 0 ? names[x] < names[y] : r < 0
        }
    }
}
