import Foundation

/// The details the preview pane edits (roadmap item 18, SPEC 5.5): Finder tags and the Finder comment; and the file's
/// invisible flag (item 20). Each write returns or knows what was there, for Undo.
public enum FileDetailsError: Error, LocalizedError, Equatable {
    case failed(String, String)
    case finderNotAllowed

    public var errorDescription: String? {
        switch self {
        case .failed(let name, let why): return "\(name): \(why)"
        case .finderNotAllowed:
            return "Comments are saved by Finder: allow Filee to control it in System Settings > Privacy & Security > Automation"
        }
    }
}

extension FileTags {
    /// Sets the item's tags, in this order. macOS writes them, so Finder gives each name its colour.
    public static func set(_ path: String, _ names: [String]) throws {
        #if os(macOS)
        do {
            try (URL(fileURLWithPath: path) as NSURL).setResourceValue(names, forKey: .tagNamesKey)
        } catch {
            throw FileDetailsError.failed((path as NSString).lastPathComponent, error.localizedDescription)
        }
        #endif
    }

    /// `tags` with `name` added at the end, or taken out when it's there (any case, as Finder compares them).
    public static func toggled(_ tags: [String], _ name: String) -> [String] {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return tags }
        let left = tags.filter { $0.compare(n, options: .caseInsensitive) != .orderedSame }
        return left.count < tags.count ? left : tags + [n]
    }
}

/// Finder's comment of an item. Finder keeps its own copy in .DS_Store and shows that one, so a comment is set by asking
/// Finder; it also writes the extended attribute that is read here (and by Spotlight).
public enum FinderComment {
    static let attribute = "com.apple.metadata:kMDItemFinderComment"

    /// QA: writes the attribute itself, so a test run never controls Finder.
    public static var writesAttributeOnly = false

    /// Undo and Redo put a comment back through this when Filee sets it: Finder's answer is waited for off the main thread,
    /// then goes to `UndoStack.settled`.
    public static var setLater: ((String, String) -> Void)?

    public static func read(_ path: String) -> String {
        #if os(macOS)
        let len = getxattr(path, attribute, nil, 0, 0, XATTR_NOFOLLOW)
        guard len > 0 else { return "" }
        var data = Data(count: len)
        let got = data.withUnsafeMutableBytes { getxattr(path, attribute, $0.baseAddress, len, 0, XATTR_NOFOLLOW) }
        guard got > 0 else { return "" }
        return (try? PropertyListSerialization.propertyList(from: data.prefix(got), format: nil) as? String) ?? ""
        #else
        return ""
        #endif
    }

    /// The path and the words are arguments, never part of the script: no quote in either can change it.
    static let script = [
        "on run argv", "with timeout of 10 seconds",
        "tell application \"Finder\" to set comment of ((POSIX file (item 1 of argv)) as alias) to (item 2 of argv)",
        "end timeout", "end run",
    ]

    /// Asks Finder to set the comment and waits for it (under 1 s; the first time, macOS asks the person first).
    public static func set(_ path: String, _ text: String) throws {
        #if os(macOS)
        let name = (path as NSString).lastPathComponent
        if writesAttributeOnly {
            guard let data = try? PropertyListSerialization.data(fromPropertyList: text, format: .binary, options: 0) else { return }
            let r = data.withUnsafeBytes { setxattr(path, attribute, $0.baseAddress, data.count, 0, XATTR_NOFOLLOW) }
            if r != 0 { throw FileDetailsError.failed(name, String(cString: strerror(errno))) }
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = script.flatMap { ["-e", $0] } + [path, text]
        let err = Pipe()
        p.standardOutput = FileHandle.nullDevice
        p.standardError = err
        do { try p.run() } catch { throw FileDetailsError.failed(name, error.localizedDescription) }
        let said = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        guard p.terminationStatus != 0 else { return }
        throw problem(name, said)
        #endif
    }

    /// osascript's "0:52: execution error: Finder got an error: … (-1743)" in words.
    static func problem(_ name: String, _ said: String) -> FileDetailsError {
        if said.contains("(-1743)") { return .finderNotAllowed }
        if said.contains("(-1712)") { return .failed(name, "Finder didn't answer, so the comment wasn't saved") }
        if said.contains("(-600)") { return .failed(name, "Finder isn't running, and it saves the comments") }
        let why = said.components(separatedBy: "execution error: ").last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return .failed(name, why.isEmpty ? "Finder couldn't save the comment" : why)
    }
}

extension FileOps {
    /// Sets or clears the item's own invisible flag (not its contents', not a link's target). A name that starts with a
    /// dot is invisible whatever the flag says. True when the flag changed.
    @discardableResult
    public static func setHidden(_ path: String, _ hidden: Bool) throws -> Bool {
        let name = (path as NSString).lastPathComponent
        var st = stat()
        guard lstat(path, &st) == 0 else { throw FileDetailsError.failed(name, String(cString: strerror(errno))) }
        let flag = UInt32(UF_HIDDEN)
        let new = hidden ? st.st_flags | flag : st.st_flags & ~flag
        if new == st.st_flags { return false }
        guard lchflags(path, new) == 0 else { throw FileDetailsError.failed(name, String(cString: strerror(errno))) }
        return true
    }

    /// The Hide / Show item's words for a selection, and which way it goes. Items hidden by a dot in their name don't
    /// count: only a rename shows them. Nil when nothing in the selection can change.
    public static func hideChoice(_ items: [FileItem]) -> (hide: Bool, title: String)? {
        let can = items.filter { !$0.name.hasPrefix(".") }
        guard let first = can.first else { return nil }
        // A mixed selection hides the rest: 1 click makes them all alike.
        let hide = can.contains { !$0.isHidden }
        let what = can.count > 1 ? "\(can.count.formatted()) Items" : first.kind == .directory && !first.isPackage ? "Folder" : "File"
        return (hide, (hide ? "Hide " : "Show ") + what)
    }
}

/// Which app opens a type of file: changed by the app (NSWorkspace), kept here so Undo can put the old one back.
public enum DefaultApp {
    /// Set by Filee at launch: (content type id, app path).
    public static var set: ((String, String) -> Void)?
}
