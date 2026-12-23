import Foundation
import Darwin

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
        let name = ((zip as NSString).lastPathComponent as NSString).deletingPathExtension
        let target = (folder as NSString).appendingPathComponent(FileOps.uniqueName(name, in: folder))
        try unpack(zip, into: target, limits: limits)
        var temporary: String?
        do {
            // A zip that holds 1 folder of the same name: lift its content up 1 level.
            let items = try FileManager.default.contentsOfDirectory(atPath: target).filter { $0 != ".DS_Store" }
            if items.count == 1, items[0] == name {
                let inner = (target as NSString).appendingPathComponent(items[0])
                var info = stat()
                if lstat(inner, &info) == 0, info.st_mode & S_IFMT == S_IFDIR {
                    let tmp = (folder as NSString).appendingPathComponent(FileOps.uniqueName(name + ".filee-tmp", in: folder))
                    temporary = tmp
                    // macOS refuses to move a folder without write permission to another place.
                    let was = try ArchiveFiles.unlock(inner)
                    try FileManager.default.moveItem(atPath: inner, toPath: tmp)
                    try ArchiveFiles.remove(target)
                    try FileManager.default.moveItem(atPath: tmp, toPath: target)
                    try ArchiveFiles.restore(target, was)
                }
            }
            return target
        } catch {
            try? ArchiveFiles.remove(target)
            if let tmp = temporary { try? ArchiveFiles.remove(tmp) }
            throw error
        }
    }

    /// Browsing keeps the zip's structure; extraction alone lifts a matching folder.
    public static func unpack(_ zip: String, into target: String, limits: Limits = .standard,
                              cancel: ArchiveCancellation = ArchiveCancellation(), browsing: Bool = false) throws {
        try cancel.check()
        let entries = try ZipCheck.entries(zip)
        try ZipCheck.checkPaths(entries)
        if entries.contains(where: \.isEncrypted) { throw ZipProblem.encrypted }
        let declared = ZipCheck.declaredSize(entries)
        let folder = (target as NSString).deletingLastPathComponent
        let freeAtStart = freeSpace(folder)
        if let free = freeAtStart, declared > free { throw ZipProblem.tooLarge(needed: declared, free: free) }
        let allowed = limits.allowed(declared)
        // The mark is on the zip itself, not on a link to it.
        let quarantine = try ArchiveFiles.quarantine(URL(fileURLWithPath: zip).resolvingSymlinksInPath().path)
        // The cache is the person's alone; an extracted folder gets the permissions of any new folder.
        let attributes: [FileAttributeKey: Any]? = browsing ? [.posixPermissions: 0o700] : nil
        let watch: () -> Bool = {
            guard let start = freeAtStart, let now = freeSpace(folder), now < start else { return true }
            return start - now <= allowed
        }
        try cancel.check()
        try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: false, attributes: attributes)
        do {
            do {
                try run(["-x", "-k", zip, target], watch: watch, cancel: cancel)
            } catch let error as ZipProblem {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try ArchiveFiles.remove(target)
                try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: false, attributes: attributes)
                try unzip(zip, into: target, watch: watch, cancel: cancel)
            }
            try cancel.check()
            let actual = try ArchiveFiles.prepare(target, quarantine: quarantine, browsing: browsing, cancel: cancel)
            if actual > allowed { throw ZipProblem.expandedPastDeclared(declared) }
            // The new folder is ours, whatever the zip says about its top: a read-only one couldn't be tidied.
            _ = try ArchiveFiles.unlock(target)
            try ArchiveFiles.remove((target as NSString).appendingPathComponent("__MACOSX"))
            try cancel.check()
        } catch ZipProblem.expandedPastDeclared {
            try? ArchiveFiles.remove(target)
            throw ZipProblem.expandedPastDeclared(declared)
        } catch {
            try? ArchiveFiles.remove(target)
            throw error
        }
    }

    /// unzip reads wildcards in the archive's name, even from `Process` (`report[1].zip` opens `report1.zip`):
    /// it gets a link with a plain name instead.
    static func unzip(_ zip: String, into target: String, watch: @escaping () -> Bool = { true },
                      cancel: ArchiveCancellation = ArchiveCancellation()) throws {
        let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("filee-unzip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let link = (dir as NSString).appendingPathComponent("archive.zip")
        let absolute = zip.hasPrefix("/") ? zip : (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent(zip)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: absolute)
        try run(["-q", "-o", link, "-d", target], tool: "/usr/bin/unzip", watch: watch, cancel: cancel)
    }

    static func freeSpace(_ folder: String) -> UInt64? {
        guard let v = try? URL(fileURLWithPath: folder).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        else { return nil }
        if let important = v.volumeAvailableCapacityForImportantUsage, important > 0 { return UInt64(important) }
        return v.volumeAvailableCapacity.map { UInt64(max($0, 0)) }
    }

    /// Runs `tool`; `watch` is asked 20 times a second and stops it by returning false.
    static func run(_ args: [String], tool: String = "/usr/bin/ditto", watch: () -> Bool = { true },
                    cancel: ArchiveCancellation = ArchiveCancellation()) throws {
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
        try cancel.check()
        try p.run()
        var stopped = false
        while p.isRunning {
            if cancel.isCancelled { p.terminate(); p.waitUntilExit(); throw CancellationError() }
            if !watch() { p.terminate(); stopped = true; p.waitUntilExit(); break }
            usleep(50_000)
        }
        p.waitUntilExit()
        try cancel.check()
        if stopped { throw ZipProblem.expandedPastDeclared(0) }
        if p.terminationStatus != 0 {
            let msg = (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
            throw OperationError.failed((tool as NSString).lastPathComponent, String(msg.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)))
        }
    }
}
