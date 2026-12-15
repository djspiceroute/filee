import Darwin
import Foundation

/// The Size Browser's data (SPEC 3.5): 1 walk of a folder tree that keeps the totals of every folder in it,
/// so going into a sub-folder needs no new walk. Files are not kept, only their sums per folder: memory grows
/// with the number of folders (about 100 bytes each, plus names over 15 bytes), not files. The files of the folder on screen come from its listing.
///
/// Built on 1 background queue; a finished tree is read-only and safe to share.
public final class SizeTree: @unchecked Sendable {
    public struct Node: Sendable {
        public let name: String
        /// Index of the parent folder, -1 for the root.
        public let parent: Int32
        /// First sub-folder and next sibling, -1 for none. Lets `children` run without a dictionary.
        var firstChild: Int32 = -1
        var nextSibling: Int32 = -1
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

    private init(root: String) {
        self.root = DirectoryLister.normalised(root)
        let name = self.root == "/" ? "/" : (self.root as NSString).lastPathComponent
        nodes = [Node(name: name, parent: -1)]
    }

    // sys/attr.h, as in DirectoryLister.
    private static let cmnReturnedAttrs: UInt32 = 0x8000_0000
    private static let cmnName: UInt32 = 0x0000_0001
    private static let cmnObjType: UInt32 = 0x0000_0008
    private static let cmnError: UInt32 = 0x2000_0000
    private static let fileTotalSize: UInt32 = 0x0000_0002
    private static let fileAllocSize: UInt32 = 0x0000_0004
    private static let packInvalAttrs: UInt64 = 0x0000_0008
    private static let vDir: UInt32 = 2

    /// Walks `root` with getattrlistbulk. Doesn't follow symlinks; counts package contents (an app's size is
    /// the size of its files). `cancelled` is checked per folder. `progress` gets a snapshot with the totals so
    /// far, at most every `interval` seconds, on the walking queue.
    public static func build(_ root: String, interval: TimeInterval = 0.25, cancelled: () -> Bool = { false },
                             progress: ((SizeTree) -> Void)? = nil) -> SizeTree {
        let tree = SizeTree(root: root)
        var reported = ProcessInfo.processInfo.systemUptime
        var stack: [(path: String, node: Int32)] = [(tree.root, 0)]
        let bufferSize = 256 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
        defer { buffer.deallocate() }
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = cmnReturnedAttrs | cmnName | cmnError | cmnObjType
        request.fileattr = fileTotalSize | fileAllocSize

        var wasCancelled = false
        while let top = stack.popLast() {
            let dir = top.path, node = top.node
            if cancelled() { wasCancelled = true; break }
            let fd = open(dir, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard fd >= 0 else { tree.unreadable += 1; continue }
            var supported = true
            while true {
                let count = getattrlistbulk(fd, &request, buffer, bufferSize, packInvalAttrs)
                if count < 0 { supported = false; break }
                if count == 0 { break }
                var entry = buffer
                for _ in 0..<count {
                    let length = Int(entry.loadUnaligned(as: UInt32.self))
                    var p = entry + 4
                    let returned = p.loadUnaligned(as: attribute_set_t.self)
                    p += MemoryLayout<attribute_set_t>.size
                    let error = p.loadUnaligned(as: UInt32.self)
                    p += 4
                    let nameRef = p.loadUnaligned(as: attrreference_t.self)
                    let namePtr = (p + Int(nameRef.attr_dataoffset)).assumingMemoryBound(to: CChar.self)
                    p += MemoryLayout<attrreference_t>.size
                    let objType = p.loadUnaligned(as: UInt32.self)
                    p += 4
                    entry += length
                    guard error == 0, returned.commonattr & cmnName != 0 else { continue }
                    if objType == vDir {
                        let name = String(cString: namePtr)
                        let child = tree.addFolder(name, parent: node)
                        stack.append((dir == "/" ? "/" + name : dir + "/" + name, child))
                        continue
                    }
                    tree.nodes[Int(node)].own.files += 1
                    if returned.fileattr & fileTotalSize != 0 { tree.nodes[Int(node)].own.bytes += max(0, p.loadUnaligned(as: Int64.self)) }
                    p += 8
                    if returned.fileattr & fileAllocSize != 0 { tree.nodes[Int(node)].own.allocated += max(0, p.loadUnaligned(as: Int64.self)) }
                }
            }
            close(fd)
            if !supported { tree.addFallback(dir, node: node, stack: &stack) }
            if let progress, ProcessInfo.processInfo.systemUptime - reported > interval {
                reported = ProcessInfo.processInfo.systemUptime
                progress(tree.snapshot())
            }
        }
        tree.complete = !wasCancelled
        tree.sumTotals()
        return tree
    }

    private func addFolder(_ name: String, parent: Int32) -> Int32 {
        let index = Int32(nodes.count)
        var n = Node(name: name, parent: parent)
        n.nextSibling = nodes[Int(parent)].firstChild
        nodes.append(n)
        nodes[Int(parent)].firstChild = index
        nodes[Int(parent)].own.folders += 1
        return index
    }

    /// FileManager for 1 folder, for file systems without getattrlistbulk.
    private func addFallback(_ dir: String, node: Int32, stack: inout [(path: String, node: Int32)]) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .totalFileSizeKey, .totalFileAllocatedSizeKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: keys) else {
            unreadable += 1
            return
        }
        for url in urls {
            let v = try? url.resourceValues(forKeys: Set(keys))
            if v?.isDirectory == true, v?.isSymbolicLink != true {
                let child = addFolder(url.lastPathComponent, parent: node)
                stack.append((url.path, child))
                continue
            }
            nodes[Int(node)].own.files += 1
            nodes[Int(node)].own.bytes += Int64(v?.totalFileSize ?? 0)
            nodes[Int(node)].own.allocated += Int64(v?.totalFileAllocatedSize ?? 0)
        }
    }

    /// A child always comes after its parent in `nodes`, so 1 pass from the end adds every folder into its parent.
    private func sumTotals() {
        for i in nodes.indices { nodes[i].total = nodes[i].own }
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
        copy.unreadable = unreadable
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
