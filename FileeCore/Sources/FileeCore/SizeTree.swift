import Foundation

/// The Size Browser's data (SPEC 3.5): 1 walk of a folder tree that keeps the totals of every folder in it,
/// so going into a sub-folder needs no new walk. Files are not kept, only their sums per folder: memory grows
/// with the number of folders (about 100 bytes each, plus names over 15 bytes), not files. The files of the folder on screen come from its listing.
///
/// Built on 1 background queue; a finished tree is read-only and safe to share.
public final class SizeTree: @unchecked Sendable {
    public struct Node: Sendable {
        public enum State: UInt8, Sendable {
            /// Read, or not reached yet while a walk runs.
            case sized
            /// Couldn't be opened (permissions, gone during the walk).
            case unreadable
            /// Left out on purpose: a privacy-guarded folder (`PrivacyFolders`). Its size is unknown, not 0.
            case skipped
        }

        public let name: String
        /// Index of the parent folder, -1 for the root.
        public let parent: Int32
        /// First sub-folder and next sibling, -1 for none. Lets `children` run without a dictionary.
        var firstChild: Int32 = -1
        var nextSibling: Int32 = -1
        public internal(set) var state = State.sized
        /// The files directly in this folder, and the number of its direct sub-folders.
        var own = DirectoryLister.Usage()
        /// This folder and everything under it (`folders` doesn't count the folder itself).
        public internal(set) var total = DirectoryLister.Usage()
    }

    public let root: String
    public private(set) var nodes: [Node]
    /// False when the walk was cancelled: the totals are what was found so far.
    public private(set) var complete = false
    /// Folders that couldn't be opened (permissions, gone during the walk).
    public private(set) var unreadable = 0
    /// Folders left out because macOS guards them (`PrivacyFolders`).
    public private(set) var skipped = 0

    private init(root: String) {
        self.root = DirectoryLister.normalised(root)
        let name = self.root == "/" ? "/" : (self.root as NSString).lastPathComponent
        nodes = [Node(name: name, parent: -1)]
    }

    /// Walks `root` with `DirectoryLister.FolderReader` (getattrlistbulk). Doesn't follow symlinks; counts package
    /// contents (an app's size is the size of its files). `skip` leaves a folder under the root out of the walk
    /// (state `.skipped`); the root itself is always read. `cancelled` is checked per folder. `progress` gets a
    /// snapshot with the totals so far, at most every `interval` seconds, on the walking queue.
    public static func build(_ root: String, interval: TimeInterval = 0.25, skip: (String) -> Bool = { _ in false },
                             cancelled: () -> Bool = { false }, progress: ((SizeTree) -> Void)? = nil) -> SizeTree {
        let tree = SizeTree(root: root)
        let done = tree.walk(from: 0, path: tree.root, reader: DirectoryLister.FolderReader(), skip: skip, cancelled: cancelled,
                             interval: interval, progress: progress)
        tree.complete = done
        tree.sumTotals()
        return tree
    }

    /// Reads the folder of `node` and every folder under it into the tree, depth first. False when cancelled.
    private func walk(from node: Int32, path: String, reader: DirectoryLister.FolderReader, skip: (String) -> Bool,
                      cancelled: () -> Bool, interval: TimeInterval = 0.25, progress: ((SizeTree) -> Void)? = nil) -> Bool {
        var reported = ProcessInfo.processInfo.systemUptime
        var stack: [(path: String, node: Int32)] = [(path, node)]
        while let top = stack.popLast() {
            let (dir, n) = top
            if cancelled() { return false }
            guard let content = reader.read(dir) else {
                nodes[Int(n)].state = .unreadable
                continue
            }
            nodes[Int(n)].own = content.own
            for name in content.subfolders {
                let child = addFolder(name, parent: n)
                let p = DirectoryLister.join(dir, name)
                if skip(p) { nodes[Int(child)].state = .skipped } else { stack.append((p, child)) }
            }
            if let progress, ProcessInfo.processInfo.systemUptime - reported > interval {
                reported = ProcessInfo.processInfo.systemUptime
                progress(snapshot())
            }
        }
        return true
    }

    private func addFolder(_ name: String, parent: Int32) -> Int32 {
        let index = Int32(nodes.count)
        var n = Node(name: name, parent: parent)
        n.nextSibling = nodes[Int(parent)].firstChild
        nodes.append(n)
        nodes[Int(parent)].firstChild = index
        return index
    }

    /// A new tree with the `changed` folders read again (FSEvents, SPEC 3.5). A changed folder's own files are read
    /// again; its sub-folders that are still there keep their sums (unless they changed too), new ones are walked,
    /// gone ones drop out, and every parent's total follows. A changed path the tree doesn't hold (a folder made or
    /// removed) refreshes its nearest folder in the tree; paths outside the root are ignored. Skipped folders stay
    /// skipped. nil when cancelled. This tree doesn't change.
    public func refreshed(_ changed: [String], skip: (String) -> Bool = { _ in false }, cancelled: () -> Bool = { false }) -> SizeTree? {
        var dirty = Set<Int32>()
        let prefix = root == "/" ? "/" : root + "/"
        for p in changed {
            var q = DirectoryLister.normalised(p)
            guard q == root || q.hasPrefix(prefix) else { continue }
            while true {
                if let n = node(at: q) { dirty.insert(Int32(n)); break }
                q = (q as NSString).deletingLastPathComponent
            }
        }
        let out = SizeTree(root: root)
        out.complete = complete
        guard !dirty.isEmpty else {
            out.nodes = nodes
            out.sumTotals()
            return out
        }
        let reader = DirectoryLister.FolderReader()
        // (node in this tree, node in the new tree, path).
        var stack: [(old: Int32, new: Int32, path: String)] = [(0, 0, root)]
        while let top = stack.popLast() {
            let (old, new, dir) = top
            if cancelled() { return nil }
            let was = nodes[Int(old)]
            var oldKids: [String: Int32] = [:]
            var c = was.firstChild
            while c >= 0 {
                oldKids[nodes[Int(c)].name] = c
                c = nodes[Int(c)].nextSibling
            }
            guard dirty.contains(old), was.state != .skipped else {
                out.nodes[Int(new)].own = was.own
                out.nodes[Int(new)].state = was.state
                for (name, k) in oldKids { stack.append((k, out.addFolder(name, parent: new), DirectoryLister.join(dir, name))) }
                continue
            }
            guard let content = reader.read(dir) else {
                out.nodes[Int(new)].state = .unreadable
                continue
            }
            out.nodes[Int(new)].own = content.own
            for name in content.subfolders {
                let child = out.addFolder(name, parent: new)
                let p = DirectoryLister.join(dir, name)
                if let k = oldKids[name] {
                    stack.append((k, child, p))
                } else if skip(p) {
                    out.nodes[Int(child)].state = .skipped
                } else if !out.walk(from: child, path: p, reader: reader, skip: skip, cancelled: cancelled) {
                    return nil
                }
            }
        }
        out.sumTotals()
        return out
    }

    /// A child always comes after its parent in `nodes`, so 1 pass from the end adds every folder into its parent.
    /// Counts the unreadable and skipped folders on the way.
    private func sumTotals() {
        unreadable = 0
        skipped = 0
        for i in nodes.indices {
            nodes[i].total = nodes[i].own
            switch nodes[i].state {
            case .unreadable: unreadable += 1
            case .skipped: skipped += 1
            case .sized: break
            }
        }
        for i in nodes.indices.reversed() where nodes[i].parent >= 0 {
            let t = nodes[i].total
            let p = Int(nodes[i].parent)
            nodes[p].total.bytes += t.bytes
            nodes[p].total.allocated += t.allocated
            nodes[p].total.files += t.files
            nodes[p].total.folders += t.folders
        }
    }

    /// A copy with the totals so far, for the view while the walk goes on.
    private func snapshot() -> SizeTree {
        let copy = SizeTree(root: root)
        copy.nodes = nodes
        copy.sumTotals()
        return copy
    }

    // MARK: Reading

    /// The node of a folder inside the tree (or the root itself), nil when the walk didn't reach it.
    public func node(at path: String) -> Int? {
        let p = DirectoryLister.normalised(path)
        if p == root { return 0 }
        let prefix = root == "/" ? "/" : root + "/"
        guard p.hasPrefix(prefix) else { return nil }
        var current: Int32 = 0
        for part in p.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: true) {
            var c = nodes[Int(current)].firstChild
            while c >= 0, nodes[Int(c)].name != part { c = nodes[Int(c)].nextSibling }
            guard c >= 0 else { return nil }
            current = c
        }
        return Int(current)
    }

    /// The sub-folders of a node, largest first (ties by name).
    public func children(of index: Int) -> [Int] {
        var out: [Int] = []
        var c = nodes[index].firstChild
        while c >= 0 {
            out.append(Int(c))
            c = nodes[Int(c)].nextSibling
        }
        return out.sorted {
            let a = nodes[$0].total.bytes, b = nodes[$1].total.bytes
            return a != b ? a > b : nodes[$0].name < nodes[$1].name
        }
    }

    public func path(of index: Int) -> String {
        var parts: [String] = []
        var i = index
        while i > 0 {
            parts.append(nodes[i].name)
            i = Int(nodes[i].parent)
        }
        let tail = parts.reversed().joined(separator: "/")
        if tail.isEmpty { return root }
        return root == "/" ? "/" + tail : root + "/" + tail
    }

    /// The totals of a folder by path, nil when it's outside the tree or wasn't reached.
    public func usage(at path: String) -> DirectoryLister.Usage? {
        node(at: path).map { nodes[$0].total }
    }

    /// The part of its parent's size a folder takes, 0...1 (the root: 1).
    public func share(of index: Int) -> Double {
        let p = nodes[index].parent
        guard p >= 0 else { return 1 }
        let whole = nodes[Int(p)].total.bytes
        return whole > 0 ? Double(nodes[index].total.bytes) / Double(whole) : 0
    }
}
