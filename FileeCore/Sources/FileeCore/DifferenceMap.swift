import Foundation

/// Positions are kept separately from height: resizing never walks the folder again.
public struct DifferenceMap: Sendable {
    public struct Item: Equatable, Sendable {
        public let name: String
        public let row: Int
        public let mark: PaneCompare.Mark?
        public init(name: String, row: Int, mark: PaneCompare.Mark?) {
            self.name = name
            self.row = row
            self.mark = mark
        }
    }

    public struct Tick: Equatable, Sendable {
        public let centre: Double
        public let mark: PaneCompare.Mark
        public let count: Int
        public let first: String
        public let last: String
    }

    public static let tickHeight: Double = 3
    public static let gap: Double = 1
    public let rowCount: Int
    public let items: [Item]
    public let differences: [Item]

    /// `items` is in screen order. Folded items share their header's row; empty rows count too.
    public init(rowCount: Int, items: [Item]) {
        self.rowCount = max(0, rowCount)
        self.items = items
        differences = items.filter { $0.mark?.isDifference == true }
    }

    /// Single-item jumps can scan the cached names; refreshes need no second index of a large folder.
    public func row(of name: String) -> Int? { items.first { $0.name == name }?.row }

    /// Merge into the first drawn position, so a dense run still makes a map down the whole line.
    public func ticks(height: Double) -> [Tick] {
        guard rowCount > 0, height.isFinite, height > 0 else { return [] }
        let half = min(Self.tickHeight, height) / 2
        var out: [Tick] = []
        out.reserveCapacity(min(differences.count, Int(min(height, 100_000))))
        for item in differences {
            guard let mark = item.mark else { continue }
            let y = min(height - half, max(half, (Double(item.row) + 0.5) / Double(rowCount) * height))
            if let previous = out.last, y - previous.centre < Self.tickHeight + Self.gap {
                let stronger = Self.strength(mark) > Self.strength(previous.mark) ? mark : previous.mark
                out[out.count - 1] = Tick(centre: previous.centre, mark: stronger, count: previous.count + 1,
                                          first: previous.first, last: item.name)
            } else {
                out.append(Tick(centre: y, mark: mark, count: 1, first: item.name, last: item.name))
            }
        }
        return out
    }

    private static func strength(_ mark: PaneCompare.Mark) -> Int {
        switch mark {
        case .differs: return 4
        case .newer: return 3
        case .onlyHere: return 2
        case .older: return 1
        case .same, .notCompared: return 0
        }
    }

    /// Only visible twins anchor a jump. A preceding anchor wins even if the following one is nearer.
    public func neighbourRows(in other: DifferenceMap, result: PaneCompare.Result, side: Int) -> [String: Int] {
        guard differences.contains(where: { $0.mark == .onlyHere }) else { return [:] }
        let otherRows = Dictionary(other.items.map { ($0.name, $0.row) }, uniquingKeysWith: { a, _ in a })
        var out: [String: Int] = [:]
        var before: Int?
        var waiting: [String] = []
        for item in items {
            if item.mark == .onlyHere {
                if let before { out[item.name] = before } else { waiting.append(item.name) }
            } else if let twin = result.twin(of: item.name, side: side), let row = otherRows[twin] {
                before = row
                // Before the first usable twin, the following anchor is the only choice.
                for name in waiting { out[name] = row }
                waiting.removeAll(keepingCapacity: true)
            }
        }
        return out
    }

    /// A neighbour row may be a folded header with several items. Its first item can reveal it.
    public func firstItem(at row: Int) -> String? {
        var low = 0, high = items.count
        while low < high {
            let mid = (low + high) / 2
            if items[mid].row < row { low = mid + 1 } else { high = mid }
        }
        return low < items.count && items[low].row == row ? items[low].name : nil
    }

    public func nextRow(after row: Int?) -> Int? { difference(after: row, forward: true)?.row }
    public func previousRow(before row: Int?) -> Int? { difference(after: row, forward: false)?.row }

    public func difference(after row: Int?, forward: Bool) -> Item? {
        guard !differences.isEmpty else { return nil }
        guard let row else { return forward ? differences.first : firstDifference(at: differences[differences.count - 1].row) }
        var low = 0, high = differences.count
        while low < high {
            let mid = (low + high) / 2
            if forward ? differences[mid].row <= row : differences[mid].row < row { low = mid + 1 } else { high = mid }
        }
        let index = forward ? (low == differences.count ? 0 : low) : (low == 0 ? differences.count - 1 : low - 1)
        return firstDifference(at: differences[index].row)
    }

    private func firstDifference(at row: Int) -> Item {
        var low = 0, high = differences.count
        while low < high {
            let mid = (low + high) / 2
            if differences[mid].row < row { low = mid + 1 } else { high = mid }
        }
        return differences[low]
    }
}
