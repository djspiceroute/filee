import Foundation

/// Read and write access for 1 class of users, as Get Info's Permissions rows offer it (Finder's 4 choices).
public enum PermissionAccess: String, CaseIterable, Sendable {
    case readWrite, readOnly, writeOnly, none

    public var title: String {
        switch self {
        case .readWrite: return "Read & Write"
        case .readOnly: return "Read only"
        case .writeOnly: return "Write only (Drop Box)"
        case .none: return "No access"
        }
    }
}

/// A file's POSIX mode bits (the low 12: setuid, setgid, sticky and rwx for owner, group, everyone), and the edits
/// Get Info makes to them. Mode only: never ownership or ACLs, and never recursive (SPEC 3, Get Info).
public struct FileMode: Equatable, Sendable {
    public enum Who: Int, CaseIterable, Sendable {
        case owner = 6, group = 3, everyone = 0

        public var title: String {
            switch self {
            case .owner: return "Owner"
            case .group: return "Group"
            case .everyone: return "Everyone"
            }
        }
    }

    public var bits: Int

    public init(_ bits: Int) { self.bits = bits & 0o7777 }

    public func access(_ who: Who) -> PermissionAccess {
        let r = bits & (0o4 << who.rawValue) != 0
        let w = bits & (0o2 << who.rawValue) != 0
        switch (r, w) {
        case (true, true): return .readWrite
        case (true, false): return .readOnly
        case (false, true): return .writeOnly
        case (false, false): return .none
        }
    }

    public func canExecute(_ who: Who) -> Bool { bits & (0o1 << who.rawValue) != 0 }

    /// The mode with `who`'s read and write set to `access`. A folder's x (search) follows read, as in Finder:
    /// a folder that can be read but not searched can't be opened. A file keeps its x while it can still be read, so
    /// a script stays runnable and a document doesn't become 1; No access and Write only take x away too (x alone
    /// still runs a binary). The special bits stay.
    public func setting(_ access: PermissionAccess, for who: Who, folder: Bool) -> FileMode {
        var b = bits & ~(0o7 << who.rawValue)
        let r = access == .readWrite || access == .readOnly
        let w = access == .readWrite || access == .writeOnly
        if r { b |= 0o4 << who.rawValue }
        if w { b |= 0o2 << who.rawValue }
        if folder {
            // Write only (a drop box) keeps x so files can be put in.
            if r || w { b |= 0o1 << who.rawValue }
        } else if r && canExecute(who) {
            b |= 0o1 << who.rawValue
        }
        return FileMode(b)
    }

    /// Whether the file runs as a program: x for anyone.
    public var isExecutable: Bool { bits & 0o111 != 0 }

    /// The mode with x on for every class that can read (chmod +x, as far as reading allows), or x off for all.
    public func settingExecutable(_ on: Bool) -> FileMode {
        guard on else { return FileMode(bits & ~0o111) }
        var b = bits
        for who in Who.allCases where bits & (0o4 << who.rawValue) != 0 { b |= 0o1 << who.rawValue }
        // Nobody can read it: the owner still gets x, so the switch does something.
        if b & 0o111 == 0 { b |= 0o100 }
        return FileMode(b)
    }

    /// "drwxr-xr-x", with s, S, t and T where the special bits are set.
    public func symbolic(folder: Bool) -> String {
        var out = folder ? "d" : "-"
        for who in Who.allCases {
            out += bits & (0o4 << who.rawValue) != 0 ? "r" : "-"
            out += bits & (0o2 << who.rawValue) != 0 ? "w" : "-"
            let x = canExecute(who)
            let special: Bool
            switch who {
            case .owner: special = bits & 0o4000 != 0
            case .group: special = bits & 0o2000 != 0
            case .everyone: special = bits & 0o1000 != 0
            }
            if special {
                let letter: Character = who == .everyone ? "t" : "s"
                out.append(x ? letter : Character(letter.uppercased()))
            } else {
                out += x ? "x" : "-"
            }
        }
        return out
    }

    /// "755", or "4755" with special bits.
    public var octal: String { String(bits, radix: 8) }
}

public enum FileModeError: Error, LocalizedError, Equatable {
    case notAllowed(String)
    case failed(String, String)

    public var errorDescription: String? {
        switch self {
        case .notAllowed(let name): return "Only the owner of “\(name)” (or an administrator) can change its permissions"
        case .failed(let name, let why): return "\(name): \(why)"
        }
    }
}

extension FileOps {
    /// The item's mode, without following a link.
    public static func mode(_ path: String) -> FileMode? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return FileMode(Int(st.st_mode))
    }

    /// Sets the item's mode: that 1 item, never what is inside a folder. A link is refused (chmod would change its target).
    /// Returns the mode it had, for Undo.
    @discardableResult
    public static func setMode(_ path: String, _ mode: FileMode) throws -> FileMode {
        let name = (path as NSString).lastPathComponent
        var st = stat()
        guard lstat(path, &st) == 0 else { throw FileModeError.failed(name, String(cString: strerror(errno))) }
        guard st.st_mode & S_IFMT != S_IFLNK else { throw FileModeError.failed(name, "a link's permissions are its target's") }
        let old = FileMode(Int(st.st_mode))
        if old == mode { return old }
        guard chmod(path, mode_t(mode.bits)) == 0 else {
            if errno == EPERM { throw FileModeError.notAllowed(name) }
            throw FileModeError.failed(name, String(cString: strerror(errno)))
        }
        return old
    }
}
