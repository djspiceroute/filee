import Foundation

/// The line between the 2 panes (SPEC 3, The Spine): when it offers Copy and Move, and which copies flow along it.
public enum Spine {
    /// The buttons are there while files are selected and the other pane shows another folder.
    /// `from` nil: the selection has no single folder (search results).
    public static func offers(on: Bool, dual: Bool, selected: Bool, from: String?, to: String) -> Bool {
        on && dual && selected && from != to
    }

    /// A copy or move goes from one pane to the other: all it takes is in one pane's folder (or deeper, in its open rows),
    /// and it lands in the other's. `sources`: the folders the items are in.
    public static func isAcross(sources: [String], into target: String, left: String, right: String) -> Bool {
        guard let to = pane(of: target, left, right), !sources.isEmpty else { return false }
        return sources.allSatisfy { pane(of: $0, left, right) == 1 - to }
    }

    /// The pane that shows `folder`: 0, 1, or nil. With 1 pane's folder inside the other's, the nearer one.
    static func pane(of folder: String, _ left: String, _ right: String) -> Int? {
        guard left != right else { return nil }
        let l = contains(left, folder), r = contains(right, folder)
        if l, r { return left.count > right.count ? 0 : 1 }
        return l ? 0 : r ? 1 : nil
    }

    private static func contains(_ root: String, _ path: String) -> Bool {
        path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
    }
}
