import Foundation

/// Zip only (decision 26), through /usr/bin/ditto: the same format Finder writes.
public enum Archive {
    /// Zips `paths` (all in the same folder) next to them. 1 item: "<name>.zip"; several: "Archive.zip".
    /// Returns the zip's path.
    public static func compress(_ paths: [String]) throws -> String {
        guard let first = paths.first else { throw OperationError.failed("zip", "nothing selected") }
        let folder = (first as NSString).deletingLastPathComponent
        let base = paths.count == 1 ? (first as NSString).lastPathComponent + ".zip" : "Archive.zip"
        let zip = (folder as NSString).appendingPathComponent(FileOps.uniqueName(base, in: folder))
        if paths.count == 1 {
            try run(["-c", "-k", "--sequesterRsrc", "--keepParent", first, zip])
            return zip
        }
        // Several items: ditto zips 1 source, so they go into a temporary "Archive" folder first, as clones
        // where the volume allows (no extra space on APFS).
        let stage = (NSTemporaryDirectory() as NSString).appendingPathComponent("filee-zip-\(UUID().uuidString)")
        let inner = (stage as NSString).appendingPathComponent("Archive")
        try FileManager.default.createDirectory(atPath: inner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: stage) }
        for p in paths {
            try FileOps.copyItem(p, to: (inner as NSString).appendingPathComponent((p as NSString).lastPathComponent))
        }
        try run(["-c", "-k", "--sequesterRsrc", inner, zip])
        return zip
    }

    /// How much more than the declared size an extraction may write before Filee stops it: the declared
    /// sizes don't count folders and resource forks.
    public struct Limits {
        public var slack: UInt64
        public static let standard = Limits(slack: 256 << 20)
        public init(slack: UInt64) { self.slack = slack }
        func allowed(_ declared: UInt64) -> UInt64 {
            let (sum, overflow) = declared.addingReportingOverflow(max(slack, declared / 10))
            return overflow ? .max : sum
        }
    }

    /// Extracts a zip into a new folder named after it, next to it. Returns the folder's path.
    /// `ZipCheck` reads the zip first: a zip with a password, unsafe paths, links that other entries go
    /// through, overlapping entries or more content than the free space is refused before anything is written.
    public static func extract(_ zip: String, limits: Limits = .standard) throws -> String {
        let folder = (zip as NSString).deletingLastPathComponent
        let entries = try ZipCheck.entries(zip)
        try ZipCheck.checkPaths(entries)
        if entries.contains(where: \.isEncrypted) { throw ZipProblem.encrypted }
        let declared = ZipCheck.declaredSize(entries)
        let freeAtStart = freeSpace(folder)
        if let free = freeAtStart, declared > free { throw ZipProblem.tooLarge(needed: declared, free: free) }
        let allowed = limits.allowed(declared)

        let name = ((zip as NSString).lastPathComponent as NSString).deletingPathExtension
        let target = (folder as NSString).appendingPathComponent(FileOps.uniqueName(name, in: folder))
        try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: false)
        // Stops the tool when the volume loses more space than the zip may take: a zip that lies about its sizes.
        let watch: () -> Bool = {
            guard let start = freeAtStart, let now = freeSpace(folder), now < start else { return true }
            return start - now <= allowed
        }
        do {
            do {
                try run(["-x", "-k", zip, target], watch: watch)
            } catch ZipProblem.expandedPastDeclared(let n) {
                throw ZipProblem.expandedPastDeclared(n)
            } catch {
                // ditto refuses some zips that unzip reads: try it before giving up.
                try? FileManager.default.removeItem(atPath: target)
                try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: false)
                try unzip(zip, into: target, watch: watch)
            }
            // The same check, exact, once the tool is done.
            if contentSize(target) > allowed { throw ZipProblem.expandedPastDeclared(declared) }
        } catch ZipProblem.expandedPastDeclared {
            try? FileManager.default.removeItem(atPath: target)
            throw ZipProblem.expandedPastDeclared(declared)
        } catch {
            try? FileManager.default.removeItem(atPath: target)
            throw error
        }
        // A zip that holds 1 folder of the same name: lift its content up 1 level.
        if let items = try? FileManager.default.contentsOfDirectory(atPath: target).filter({ $0 != "__MACOSX" && $0 != ".DS_Store" }),
           items.count == 1 {
            let inner = (target as NSString).appendingPathComponent(items[0])
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: inner, isDirectory: &isDir), isDir.boolValue, items[0] == name {
                let tmp = (folder as NSString).appendingPathComponent(FileOps.uniqueName(name + ".filee-tmp", in: folder))
                try FileManager.default.moveItem(atPath: inner, toPath: tmp)
                try FileManager.default.removeItem(atPath: target)
                try FileManager.default.moveItem(atPath: tmp, toPath: target)
            }
        }
        try? FileManager.default.removeItem(atPath: (target as NSString).appendingPathComponent("__MACOSX"))
        return target
    }

    /// unzip reads wildcards in the archive's name, even from `Process` (`report[1].zip` opens `report1.zip`):
    /// it gets a link with a plain name instead.
    static func unzip(_ zip: String, into target: String, watch: @escaping () -> Bool = { true }) throws {
        let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("filee-unzip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let link = (dir as NSString).appendingPathComponent("archive.zip")
        let absolute = zip.hasPrefix("/") ? zip : (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent(zip)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: absolute)
        try run(["-q", "-o", link, "-d", target], tool: "/usr/bin/unzip", watch: watch)
    }

    static func freeSpace(_ folder: String) -> UInt64? {
        guard let v = try? URL(fileURLWithPath: folder).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        else { return nil }
        if let important = v.volumeAvailableCapacityForImportantUsage, important > 0 { return UInt64(important) }
        return v.volumeAvailableCapacity.map { UInt64(max($0, 0)) }
    }

    /// The logical size of every file under `folder`, links not followed.
    static func contentSize(_ folder: String) -> UInt64 {
        guard let walker = FileManager.default.enumerator(at: URL(fileURLWithPath: folder),
                                                          includingPropertiesForKeys: [.fileSizeKey, .isSymbolicLinkKey]) else { return 0 }
        var total: UInt64 = 0
        for case let url as URL in walker {
            guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey]), v.isSymbolicLink != true else { continue }
            total &+= UInt64(max(v.fileSize ?? 0, 0))
        }
        return total
    }

    /// Runs `tool`; `watch` is asked 20 times a second and stops it by returning false.
    static func run(_ args: [String], tool: String = "/usr/bin/ditto", watch: () -> Bool = { true }) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        // A file, not a pipe: a tool that writes a lot to stderr would fill a pipe and block.
        let errURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("filee-\(UUID().uuidString).err")
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: errURL) }
        let err = try FileHandle(forWritingTo: errURL)
        defer { try? err.close() }
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        var stopped = false
        while p.isRunning {
            if !watch() { p.terminate(); stopped = true; p.waitUntilExit(); break }
            usleep(50_000)
        }
        p.waitUntilExit()
        if stopped { throw ZipProblem.expandedPastDeclared(0) }
        if p.terminationStatus != 0 {
            let msg = (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
            throw OperationError.failed((tool as NSString).lastPathComponent, String(msg.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)))
        }
    }
}
