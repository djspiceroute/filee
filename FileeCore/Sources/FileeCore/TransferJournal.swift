import Darwin
import Foundation

/// The durable record of running copies and moves (SPEC 5.6): if Filee or the Mac stops mid-way, the next launch
/// knows what was done, what was half-done and where the half-done part is, and offers to clean up or resume.
///
/// Each transfer writes 2 files in `run/journal/` of the config folder:
/// - `<id>.plan.json`, once at the start: mode, sources, destination, the destination's volume (by UUID).
/// - `<id>.state`, a fixed-size record rewritten in place (`pwrite`, no rename) before each item and on each
///   phase change: the item being worked on, its phase, where it lands, bytes done. In place keeps it cheap
///   (about 5 µs a write) on 50,000 small files; an app crash can't tear it (the kernel holds the page).
/// Both go when the transfer ends, whether it finished, failed or was cancelled (a cancel cleans up its own
/// partial item). What stays in the folder after a launch is a transfer that was interrupted.
public struct JournalPlan: Codable, Equatable, Sendable {
    public var id: String
    /// "copy" or "move".
    public var mode: String
    public var sources: [String]
    public var destinationFolder: String
    /// The destination volume's UUID (nil where the volume reports none): recovery and resume never act on
    /// another disk mounted at the same path.
    public var destinationVolume: String?
    public var destinationVolumeName: String
    /// The process that ran it: an entry whose process still runs isn't interrupted.
    public var pid: Int32
    public var started: Date

    public init(id: String = UUID().uuidString, mode: String, sources: [String], destinationFolder: String,
                destinationVolume: String?, destinationVolumeName: String, pid: Int32 = getpid(), started: Date = Date()) {
        self.id = id
        self.mode = mode
        self.sources = sources
        self.destinationFolder = destinationFolder
        self.destinationVolume = destinationVolume
        self.destinationVolumeName = destinationVolumeName
        self.pid = pid
        self.started = started
    }
}

public struct JournalState: Codable, Equatable, Sendable {
    /// What is happening to `plan.sources[cursor]`.
    public enum Phase: String, Codable, Sendable {
        /// Not started (or the previous item finished): nothing half-done on disk.
        case pending
        /// Being copied (a copy, a move to another volume, or a Replace's staging copy) or renamed to `landing`.
        /// A crash here leaves a partial item at `landing`; the source is untouched.
        case copying
        /// A move to another volume: the copy at `target` is complete, the original is being removed.
        /// A crash here leaves the complete copy and part of the original: nothing to remove, nothing to redo.
        case removingSource
        /// A Replace: the new item is complete at `landing`, the old one is going to the Trash and the new one
        /// takes its name. A crash here leaves the complete new item at `landing`.
        case replacing
    }

    /// The index in `plan.sources` of the item being worked on; the ones before it are done (or skipped).
    public var cursor: Int
    public var phase: Phase
    public var target: String
    public var landing: String
    public var bytesDone: Int64
    public var bytesTotal: Int64
    /// Indexes before `cursor` that failed: Resume tries them again. At most `JournalWriter.failedLimit`.
    public var failed: [Int]
    /// Set for an item inside a folder being merged (SPEC 5.8): that item's own source. The merged folder at
    /// `cursor` isn't done until its merge ends, so Resume starts it again (it asks about what's already there).
    public var itemSource: String?
    /// Whether this item goes to another disk (a copy, then the original goes) rather than by a rename. Nil in a record of
    /// an older Filee.
    public var crossVolume: Bool?

    public init(cursor: Int = 0, phase: Phase = .pending, target: String = "", landing: String = "", bytesDone: Int64 = 0,
                bytesTotal: Int64 = 0, failed: [Int] = []) {
        self.cursor = cursor
        self.phase = phase
        self.target = target
        self.landing = landing
        self.bytesDone = bytesDone
        self.bytesTotal = bytesTotal
        self.failed = failed
    }
}

/// Writes 1 transfer's journal. Called on the transfer's thread only.
public final class JournalWriter: @unchecked Sendable {
    public static let recordSize = 16384
    public static let failedLimit = 200

    public let plan: JournalPlan
    public private(set) var state = JournalState()
    let planURL: URL
    let stateURL: URL
    private var fd: Int32 = -1
    private var lastProgressWrite: TimeInterval = 0

    init(plan: JournalPlan, folder: URL) {
        self.plan = plan
        planURL = folder.appendingPathComponent("\(plan.id).plan.json")
        stateURL = folder.appendingPathComponent("\(plan.id).state")
    }

    /// Writes the plan and the first state. A journal that can't be written doesn't stop the transfer.
    func open() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        guard let data = try? enc.encode(plan) else { return }
        try? FileManager.default.createDirectory(at: planURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        // The state first: a plan without a state is read as "nothing started".
        fd = Darwin.open(stateURL.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        write()
        try? data.write(to: planURL, options: .atomic)
    }

    /// `itemSource`: an item inside a folder being merged (SPEC 5.8), whose own source recovery looks at.
    public func begin(item index: Int, target: String, landing: String, itemSource: String? = nil, crossVolume: Bool? = nil) {
        state.cursor = index
        state.crossVolume = crossVolume
        state.phase = .copying
        state.itemSource = itemSource
        state.target = target
        state.landing = landing
        write()
    }

    /// A phase change. Before the 2 that destroy something (the original of a move goes, or a Replace's old item
    /// goes to the Trash) the record is flushed to the disk itself (F_FULLFSYNC), so even after a power loss the
    /// journal never says "copying" about an item whose original is already partly gone.
    public func phase(_ p: JournalState.Phase) {
        state.phase = p
        write()
        if p == .removingSource || p == .replacing, fd >= 0, fcntl(fd, F_FULLFSYNC) != 0 { fsync(fd) }
    }

    /// The item at `index` was skipped (a name clash answered Skip, or a move onto itself): done, as far as Resume goes.
    public func skip(item index: Int) {
        state.cursor = index + 1
        state.phase = .pending
        state.target = ""
        state.landing = ""
        state.itemSource = nil
        write()
    }

    /// The item at the cursor is done (or skipped); `failed` when it failed (Resume tries it again).
    public func finishItem(failed: Bool = false) {
        if failed, state.failed.count < Self.failedLimit { state.failed.append(state.cursor) }
        state.cursor += 1
        state.phase = .pending
        state.target = ""
        state.landing = ""
        state.itemSource = nil
        write()
    }

    /// Bytes, at most once a second (only the recovery question's "62%" needs them).
    public func progress(done: Int64, total: Int64) {
        state.bytesDone = done
        state.bytesTotal = total
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastProgressWrite >= 1 else { return }
        lastProgressWrite = now
        write()
    }

    /// The transfer ended: the journal goes.
    public func close() {
        if fd >= 0 { Darwin.close(fd) }
        fd = -1
        try? FileManager.default.removeItem(at: planURL)
        try? FileManager.default.removeItem(at: stateURL)
    }

    private func write() {
        guard fd >= 0, var data = try? JSONEncoder().encode(state) else { return }
        if data.count >= Self.recordSize {
            // Very long paths: keep the cursor and phase, which say what's done; the paths are re-derived.
            var short = state
            short.failed = []
            short.target = ""
            short.landing = ""
            data = (try? JSONEncoder().encode(short)) ?? Data()
        }
        data.append(contentsOf: [UInt8](repeating: 0x20, count: max(0, Self.recordSize - data.count)))
        _ = data.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, 0) }
    }
}

/// The journal folder: makes writers, and finds what an earlier launch left behind.
public final class TransferJournal: @unchecked Sendable {
    public let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    public func writer(_ plan: JournalPlan) -> JournalWriter {
        let w = JournalWriter(plan: plan, folder: folder)
        w.open()
        return w
    }

    /// Transfers that stopped without finishing: their plan is here and their process is gone.
    /// `isRunning` is replaced by tests.
    public func interrupted(isRunning: (Int32) -> Bool = TransferJournal.processRuns) -> [InterruptedTransfer] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        var out: [InterruptedTransfer] = []
        for name in files where name.hasSuffix(".plan.json") {
            let url = folder.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url), let plan = try? dec.decode(JournalPlan.self, from: data) else {
                // An unreadable plan (a crash while it was written): nothing started, nothing to recover.
                try? FileManager.default.removeItem(at: url)
                continue
            }
            if plan.pid == getpid() || isRunning(plan.pid) { continue }
            let stateURL = folder.appendingPathComponent("\(plan.id).state")
            let state = ((try? Data(contentsOf: stateURL)).flatMap(Self.decodeState)) ?? JournalState()
            out.append(InterruptedTransfer(plan: plan, state: state, journal: self))
        }
        return out.sorted { $0.plan.started < $1.plan.started }
    }

    static func decodeState(_ data: Data) -> JournalState? {
        // The record is JSON padded with spaces; JSON itself may hold spaces inside strings, so decode the
        // whole record with the padding trimmed from the end only.
        var bytes = [UInt8](data)
        while let last = bytes.last, last == 0x20 || last == 0 { bytes.removeLast() }
        return try? JSONDecoder().decode(JournalState.self, from: Data(bytes))
    }

    /// Removes 1 interrupted transfer's files (it was resumed, cleaned up or dismissed for good).
    public func forget(_ id: String) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(id).plan.json"))
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(id).state"))
    }

    public static func processRuns(_ pid: Int32) -> Bool {
        pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
    }

    /// The UUID of the volume holding `path` (nil when it reports none, as some network shares do).
    public static func volumeID(_ path: String) -> String? {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString
    }

    public static func volumeName(_ path: String) -> String {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeNameKey]))?.volumeName
            ?? (path as NSString).lastPathComponent
    }
}

/// 1 transfer an earlier launch didn't finish, and what recovering it means.
public struct InterruptedTransfer: @unchecked Sendable {
    public let plan: JournalPlan
    public let state: JournalState
    let journal: TransferJournal

    public var isMove: Bool { plan.mode == "move" }

    /// The item that was being worked on, when there was 1.
    public var currentSource: String? {
        guard state.cursor < plan.sources.count, state.phase != .pending else { return nil }
        if let s = state.itemSource, !s.isEmpty { return s }
        return plan.sources[state.cursor]
    }

    /// The item stopped inside a folder being merged: the folder's merge isn't finished.
    public var insideMerge: Bool { !(state.itemSource ?? "").isEmpty }

    private static func exists(_ path: String) -> Bool {
        var st = stat()
        return !path.isEmpty && lstat(path, &st) == 0
    }

    /// Why nothing on the destination may be touched now: its disk is gone, or another one is at its path.
    /// `volumeID` is replaced by tests.
    public func destinationProblem(volumeID: (String) -> String? = TransferJournal.volumeID) -> String? {
        guard Self.exists(plan.destinationFolder) else {
            return "“\((plan.destinationFolder as NSString).lastPathComponent)” isn't there: connect \(plan.destinationVolumeName) first"
        }
        if let want = plan.destinationVolume, volumeID(plan.destinationFolder) != want {
            return "Another disk is mounted where \(plan.destinationVolumeName) was: Filee won't touch it"
        }
        return nil
    }

    /// A same-volume move that went through before the record said so: the original is gone and the item at the landing is
    /// the whole thing. An original that isn't there on a move to another disk says nothing: its disk may be disconnected,
    /// and the landing holds what was copied so far.
    private var renamed: Bool {
        guard state.phase == .copying, isMove, let s = currentSource, !Self.exists(s) else { return false }
        if let cross = state.crossVolume { return !cross }
        // An older record doesn't say: a rename leaves the original's folder where it was.
        return Self.exists((s as NSString).deletingLastPathComponent)
            && FileOps.sameVolume((s as NSString).deletingLastPathComponent, plan.destinationFolder)
    }

    /// A record of an older Filee that can't tell whether the item at the landing is whole: the original and its folder
    /// are both gone (the folder was renamed or deleted since), so this was either a rename that went through or a copy that
    /// stopped. It may be the only one left, so Filee never removes it nor puts it in another item's place.
    /// A folder on a disk that isn't connected isn't such a case: that move was a copy.
    public var unclear: Bool {
        guard state.phase == .copying, isMove, state.crossVolume == nil, let s = currentSource, !Self.exists(s),
              Self.exists(state.landing) else { return false }
        return !Self.exists((s as NSString).deletingLastPathComponent) && Self.missingDisk(s) == nil
    }

    /// The disk in /Volumes that `path` is on, when it isn't connected.
    private static func missingDisk(_ path: String) -> String? {
        let parts = (path as NSString).pathComponents
        guard parts.count > 3, parts[1] == "Volumes", !exists("/Volumes/\(parts[2])") else { return nil }
        return parts[2]
    }

    /// Why Resume can't go on now: the disk of an original that isn't moved or copied yet isn't connected. Nothing is
    /// touched until it's back.
    public var sourceProblem: String? {
        for s in toDo where !Self.exists(s) {
            if let disk = Self.missingDisk(s) {
                return "The original of “\((s as NSString).lastPathComponent)” isn't there: connect \(disk) first"
            }
        }
        return nil
    }

    /// The half-done item on disk, to remove: a copy (or a move's copy, or a Replace's staging copy) that stopped
    /// part way. Never a complete item: a same-volume move is a rename, so its "copy" is the whole item.
    public var partial: String? {
        guard state.phase == .copying, Self.exists(state.landing), let source = currentSource else { return nil }
        // A rename on the same volume either happened or didn't: the item at the landing is the whole thing.
        if renamed || unclear { return nil }
        if state.landing == source { return nil }
        return state.landing
    }

    /// A Replace whose new item is complete (at `landing`) but hasn't taken the old item's name yet. Also a
    /// same-volume move's Replace whose rename to the hidden landing went through before `.replacing` was written:
    /// the original is gone, so the item at the landing is the whole thing.
    public var unfinishedReplace: (landing: String, target: String)? {
        guard Self.exists(state.landing), !state.target.isEmpty, state.landing != state.target else { return nil }
        if state.phase == .replacing { return (state.landing, state.target) }
        if renamed { return (state.landing, state.target) }
        return nil
    }

    /// A move to another disk that stopped while its new item took the old one's place: the original goes last, so it
    /// is still there, whole. Filee never removes it on its own after a crash (it may have changed since): it says so.
    public var originalKept: String? {
        guard isMove, !insideMerge, state.phase == .replacing, let s = currentSource, Self.exists(s) else { return nil }
        return s
    }

    /// The sources Resume copies or moves again: those that failed, the one stopped part way, and the ones not
    /// started, that still exist. Not the ones done, nor 1 whose move finished its copy.
    public var remaining: [String] { toDo.filter(Self.exists) }

    private var toDo: [String] {
        var from = state.cursor
        // Inside a merge the merged folder at the cursor goes again, whatever happened to the item in it.
        if !insideMerge {
            if state.phase == .removingSource || state.phase == .replacing { from += 1 }
            if renamed, Self.exists(state.landing) { from += 1 }
        }
        var out = state.failed.filter { $0 < plan.sources.count }.map { plan.sources[$0] }
        if from < plan.sources.count { out += plan.sources[from...] }
        return out
    }

    public var done: Int { min(state.cursor, plan.sources.count) - state.failed.count }

    /// "Filee quit while copying"
    public var title: String { "Filee quit while \(isMove ? "moving" : "copying")" }

    /// "“04 Build” to DJ_SSD stopped at 62% (1.20 GB of 1.90 GB). The copied part is kept aside."
    public func summary(base1000: Bool = false) -> String {
        let name = currentSource ?? (state.cursor < plan.sources.count ? plan.sources[state.cursor] : plan.sources.last ?? "")
        var what = "“\((name as NSString).lastPathComponent)”"
        if plan.sources.count > 1 { what += " (\(min(state.cursor + 1, plan.sources.count).formatted()) of \(plan.sources.count.formatted()))" }
        var text = "\(what) to \(plan.destinationVolumeName) stopped"
        if state.bytesTotal > 0 {
            let pct = Int((Double(state.bytesDone) / Double(state.bytesTotal) * 100).rounded(.down))
            text += " at \(min(99, pct))% (\(Format.size(state.bytesDone, base1000: base1000)) of \(Format.size(state.bytesTotal, base1000: base1000)))"
        }
        text += "."
        if partial != nil { text += " The copied part is kept aside." }
        if unfinishedReplace != nil { text += " The new copy is complete; the old item is still in place." }
        if unclear { text += " Its original is gone and Filee can't tell whether the moved item is complete, so it's kept." }
        if let s = originalKept { text += " The original is still in “\(((s as NSString).deletingLastPathComponent as NSString).lastPathComponent)”." }
        if let problem = sourceProblem { text += " " + problem + "." }
        if state.phase == .removingSource { text += " It was copied; part of the original may be left where it was." }
        return text
    }

    /// A move's Replace stopped with the moved item at its hidden landing: it holds the only copy (or the
    /// complete copy) of the original, so cleaning up puts it back rather than throw it away.
    public var movedItemAside: Bool { isMove && unfinishedReplace != nil }

    /// Remove Partial Copy: the half-done item goes to the Trash (a copy's Replace: its complete new copy too, the
    /// old item staying). Nothing is resumed. A move's item set aside for a Replace goes back where it came from
    /// (Put Back), or, when part of the original is still there, next to the target under a visible name.
    /// `trash` is replaced by tests.
    public func cleanUp(trash: (String) throws -> String = FileOps.trash) throws {
        if let p = partial { try Self.takeAway(p, trash: trash) }
        try showUnclear()
        if let r = unfinishedReplace {
            if movedItemAside, let source = currentSource {
                let back = Self.exists(source)
                    ? ((r.target as NSString).deletingLastPathComponent as NSString).appendingPathComponent(
                        FileOps.uniqueName((source as NSString).lastPathComponent, in: (r.target as NSString).deletingLastPathComponent))
                    : source
                try FileManager.default.moveItem(atPath: r.landing, toPath: back)
            } else {
                try Self.takeAway(r.landing, trash: trash)
            }
        }
        journal.forget(plan.id)
    }

    /// Before Resume: the half-done item goes to the Trash and an unfinished Replace finishes (the old item to the
    /// Trash, the new one renamed), as the person chose then. Returns the sources to transfer again.
    public func prepareResume(trash: (String) throws -> String = FileOps.trash,
                              hasTrash: (String) -> Bool = FileOps.hasTrash) throws -> [String] {
        if let p = partial { try Self.takeAway(p, trash: trash) }
        try showUnclear()
        if let r = unfinishedReplace {
            var inPlace = false
            if Self.exists(r.target) {
                do {
                    _ = try trash(r.target)
                } catch OperationError.noTrash where !hasTrash((r.target as NSString).deletingLastPathComponent) {
                    // The sheet said that Replace deletes there: finished the same way.
                    try FileOps.replaceForGood(r.target, with: r.landing)
                    inPlace = true
                }
            }
            if !inPlace { try FileManager.default.moveItem(atPath: r.landing, toPath: r.target) }
        }
        let again = remaining
        journal.forget(plan.id)
        return again
    }

    /// An `unclear` item at a Replace's hidden landing gets a visible name next to the old item, which stays.
    private func showUnclear() throws {
        guard unclear, !state.target.isEmpty, state.landing != state.target else { return }
        let folder = (state.target as NSString).deletingLastPathComponent
        let name = FileOps.uniqueName((state.target as NSString).lastPathComponent, in: folder)
        try FileManager.default.moveItem(atPath: state.landing, toPath: (folder as NSString).appendingPathComponent(name))
    }

    /// Filee's own half-made or extra copy goes to the Trash, or away where the volume has none.
    private static func takeAway(_ path: String, trash: (String) throws -> String) throws {
        do {
            _ = try trash(path)
        } catch OperationError.noTrash {
            try FileManager.default.removeItem(atPath: path)
        }
    }

    /// Later, for good: the record goes, nothing on disk changes.
    public func forget() { journal.forget(plan.id) }
}

/// What the quit and eject questions say about the transfers still running (SPEC 5.6).
public enum SafeQuit {
    public struct Running: Sendable {
        public var copying: Bool
        public var items: Int
        public var currentName: String
        public var destination: String
        public var fraction: Double
        public init(copying: Bool, items: Int, currentName: String, destination: String, fraction: Double) {
            self.copying = copying
            self.items = items
            self.currentName = currentName
            self.destination = destination
            self.fraction = fraction
        }
    }

    /// "Filee is still copying 2 items"
    public static func title(_ running: [Running]) -> String {
        let items = running.reduce(0) { $0 + $1.items }
        let verb = running.allSatisfy(\.copying) ? "copying" : running.allSatisfy { !$0.copying } ? "moving" : "copying and moving"
        return "Filee is still \(verb) \(Count.of(items, "item", "items"))"
    }

    /// "“04 Build” to DJ_SSD is 62% done. Quitting now would leave a half-copied folder."
    public static func detail(_ running: [Running], doing: String) -> String {
        guard let first = running.first else { return "" }
        var text = "“\(first.currentName)” to \(first.destination) is \(Int((first.fraction * 100).rounded(.down)))% done."
        if running.count > 1 { text += " \(Count.of(running.count - 1, "other transfer is", "other transfers are")) running." }
        return text + " \(doing) now would leave a half-copied item. Filee can wait, or cancel cleanly."
    }

    /// Whether `path` is on the volume mounted at `root` ("/Volumes/DJ_SSD").
    public static func path(_ path: String, isOn root: String) -> Bool {
        let r = root.hasSuffix("/") ? String(root.dropLast()) : root
        return !r.isEmpty && (path == r || path.hasPrefix(r + "/"))
    }
}
