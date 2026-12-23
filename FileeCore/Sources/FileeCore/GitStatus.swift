import Foundation

// Git in the path bar (SPEC 3.9): the branch and which files changed, read only. Adapted from Strata Files
// (github.com/cristipufu/strata-files, MIT, © 2026 Cristian Pufu; LICENSES/Strata-MIT.txt): finding the repository, the
// git runner that keeps a repository's own commands from running, and the status parser.

/// A git work tree, found by walking up from a folder.
public struct GitRepository: Hashable, Sendable {
    /// The folder that holds `.git`, spelled as the folder it was found from.
    public let root: String
    /// Where HEAD and the index live: `.git`, or the folder a `.git` file points to (a linked worktree, a submodule).
    public let gitDirectory: String

    public init(root: String, gitDirectory: String) {
        self.root = root
        self.gitDirectory = gitDirectory
    }

    /// The repository `folder` is in, nil outside one and inside `.git` itself. The home folder and "/" never count: a
    /// dotfiles repository there would make everything look new and run git over the whole home folder.
    public static func find(from folder: String, home: String = NSHomeDirectory()) -> GitRepository? {
        var path = DirectoryLister.normalised(folder)
        while !path.isEmpty, path != "/", path != home, (path as NSString).lastPathComponent != ".git" {
            let marker = DirectoryLister.join(path, ".git")
            var info = stat()
            if lstat(marker, &info) == 0 {
                if info.st_mode & S_IFMT == S_IFDIR, text(DirectoryLister.join(marker, "HEAD")) != nil {
                    return GitRepository(root: path, gitDirectory: marker)
                }
                if info.st_mode & S_IFMT == S_IFREG, let dir = linked(marker, in: path) {
                    return GitRepository(root: path, gitDirectory: dir)
                }
            }
            path = (path as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// A `.git` file holds "gitdir: <path>", relative to its folder.
    private static func linked(_ file: String, in folder: String) -> String? {
        guard let line = text(file)?.split(whereSeparator: \.isNewline).first, line.hasPrefix("gitdir:") else { return nil }
        let target = line.dropFirst(7).trimmingCharacters(in: .whitespaces)
        guard !target.isEmpty else { return nil }
        let full = target.hasPrefix("/") ? target : DirectoryLister.join(folder, target)
        let dir = DirectoryLister.resolvingDots(full)
        return text(DirectoryLister.join(dir, "HEAD")) == nil ? nil : dir
    }

    /// Where the branches live: `gitDirectory`, or the main repository's `.git` for a linked worktree, which names it in `commondir`.
    public var commonDirectory: String {
        guard let line = Self.text(DirectoryLister.join(gitDirectory, "commondir"))?.trimmingCharacters(in: .whitespacesAndNewlines),
              !line.isEmpty else { return gitDirectory }
        return DirectoryLister.resolvingDots(line.hasPrefix("/") ? line : DirectoryLister.join(gitDirectory, line))
    }

    /// A change of the content of `folder` can change the status. Inside the Git folder `git` only its top (HEAD, the index,
    /// packed-refs) and the branches count: a push or a fetch may touch nothing but a remote branch. Objects and logs come with them.
    public static func concernsStatus(_ folder: String, git: String) -> Bool {
        guard folder.hasPrefix(git + "/") else { return true }
        let top = folder.dropFirst(git.count + 1).split(separator: "/").first
        return top == "refs" || top == "reftable"
    }

    /// The branch HEAD names, or the commit's first 7 letters when no branch is checked out. Read from the file, without
    /// git, so the path bar shows it at once.
    public func readHead() -> GitHead? {
        guard let head = Self.text(DirectoryLister.join(gitDirectory, "HEAD"))?.trimmingCharacters(in: .whitespacesAndNewlines),
              !head.isEmpty else { return nil }
        let prefix = "ref: refs/heads/"
        if head.hasPrefix(prefix) { return GitHead(name: String(head.dropFirst(prefix.count)), detached: false) }
        guard head.count >= 40, head.allSatisfy(\.isHexDigit) else { return nil }
        return GitHead(name: String(head.prefix(7)), detached: true)
    }

    /// The first 64 KB of a plain file. Never a pipe or a device: opening one could wait for ever.
    private static func text(_ path: String) -> String? {
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        let n = read(fd, &buffer, buffer.count)
        return n > 0 ? String(decoding: buffer[..<n], as: UTF8.self) : nil
    }
}

/// What is checked out.
public struct GitHead: Equatable, Sendable {
    /// The branch, or a short commit when `detached`.
    public let name: String
    public let detached: Bool

    public init(name: String, detached: Bool) {
        self.name = name
        self.detached = detached
    }
}

/// How a file differs from the last commit, least to most notable: a folder shows its most notable change.
public enum GitChange: Int, Comparable, CaseIterable, Sendable {
    case untracked, added, renamed, deleted, modified, conflict

    public static func < (a: GitChange, b: GitChange) -> Bool { a.rawValue < b.rawValue }

    /// The tag after the name: a letter, so it never depends on colour alone.
    public var letter: String {
        switch self {
        case .untracked: return "U"
        case .added: return "A"
        case .renamed: return "R"
        case .deleted: return "D"
        case .modified: return "M"
        case .conflict: return "!"
        }
    }

    /// The tag's tooltip and VoiceOver label.
    public var title: String {
        switch self {
        case .untracked: return "New: Git doesn't track it yet"
        case .added: return "Added in Git, not committed"
        case .renamed: return "Renamed or copied, not committed"
        case .deleted: return "Deleted, not committed"
        case .modified: return "Changed since the last commit"
        case .conflict: return "Merge conflict"
        }
    }
}

/// A row's tag: its own change, or the most notable one inside a folder.
public struct GitMark: Equatable, Sendable {
    public let change: GitChange
    /// The change is inside this folder, not the folder's own.
    public let inside: Bool

    public init(_ change: GitChange, inside: Bool = false) {
        self.change = change
        self.inside = inside
    }

    public var letter: String { inside ? "•" : change.letter }
    public var title: String { inside ? "Holds files that changed since the last commit" : change.title }
}

/// 1 `git status`, ready for lookups by path.
public struct GitStatus: Equatable, Sendable {
    /// Paths are relative to the repository, without a trailing slash.
    public private(set) var changes: [String: GitChange] = [:]
    /// New folders git names as a whole: everything inside them is new too.
    public private(set) var newFolders: Set<String> = []
    /// What `.gitignore` leaves out inside those: no tag.
    public private(set) var ignored: Set<String> = []
    /// The most notable change inside each folder.
    public private(set) var folders: [String: GitChange] = [:]
    public private(set) var ahead = 0
    public private(set) var behind = 0

    public init() {}

    /// Parses `git status --porcelain=v2 -z --branch`.
    public init(porcelain data: Data) {
        var records = [UInt8](data).split(separator: 0, omittingEmptySubsequences: true)[...]
        while let r = records.popFirst() {
            /// The path after `n` fields; it may hold spaces.
            func path(after n: Int) -> String? {
                let f = r.split(separator: 0x20, maxSplits: n, omittingEmptySubsequences: false)
                return f.count == n + 1 ? String(decoding: f[n], as: UTF8.self) : nil
            }
            switch r.first {
            case UInt8(ascii: "#"):
                let p = String(decoding: r, as: UTF8.self).split(separator: " ")
                if p.count == 4, p[1] == "branch.ab" {
                    ahead = abs(Int(p[2]) ?? 0)
                    behind = abs(Int(p[3]) ?? 0)
                }
            case UInt8(ascii: "1"): // 1 XY sub mH mI mW hH hI path
                if let p = path(after: 8) { insert(p, Self.change(r)) }
            case UInt8(ascii: "2"): // 2 XY sub mH mI mW hH hI Xscore path NUL the old path
                _ = records.popFirst()
                if let p = path(after: 9) { insert(p, Self.change(r)) }
            case UInt8(ascii: "u"): // u XY sub m1 m2 m3 mW h1 h2 h3 path
                if let p = path(after: 10) { insert(p, .conflict) }
            case UInt8(ascii: "?"):
                guard var p = path(after: 1), !p.isEmpty else { continue }
                if p.hasSuffix("/") {
                    p.removeLast()
                    newFolders.insert(p)
                }
                insert(p, .untracked)
            default: continue
            }
        }
    }

    /// Takes `git ls-files -z --others --ignored --directory`'s answer: only what is inside a new folder matters.
    mutating func leaveOut(ignored data: Data) {
        for field in data.split(separator: 0) {
            var p = String(decoding: field, as: UTF8.self)
            if p.hasSuffix("/") { p.removeLast() }
            if isInNewFolder(p) { ignored.insert(p) }
        }
    }

    private func isInNewFolder(_ path: String) -> Bool {
        var p = path
        while let slash = p.lastIndex(of: "/") {
            p = String(p[..<slash])
            if newFolders.contains(p) { return true }
        }
        return false
    }

    /// XY: the change in the index, then in the work tree.
    private static func change(_ record: ArraySlice<UInt8>) -> GitChange {
        let xy = record.dropFirst(2).prefix(2)
        if xy.contains(UInt8(ascii: "D")) { return .deleted }
        if xy.contains(UInt8(ascii: "R")) || xy.contains(UInt8(ascii: "C")) { return .renamed }
        if xy.first == UInt8(ascii: "A") { return .added }
        return .modified
    }

    private mutating func insert(_ path: String, _ change: GitChange) {
        changes[path] = change
        var p = path
        while let slash = p.lastIndex(of: "/") {
            p = String(p[..<slash])
            if let known = folders[p], known >= change { return }
            folders[p] = change
        }
    }

    /// The tag of an item, by its path in the repository. Nil: unchanged.
    public func mark(_ path: String, isFolder: Bool) -> GitMark? {
        if let own = changes[path] { return GitMark(own) }
        if !newFolders.isEmpty {
            var p = path
            if ignored.contains(p) { return nil }
            while let slash = p.lastIndex(of: "/") {
                p = String(p[..<slash])
                if ignored.contains(p) { return nil }
                if newFolders.contains(p) { return GitMark(.untracked) }
            }
        }
        return isFolder ? folders[path].map { GitMark($0, inside: true) } : nil
    }

    /// "3 changed · 1 new · 1 conflict", or "No changes".
    public var summary: String {
        let new = changes.values.filter { $0 == .untracked }.count
        let conflicts = changes.values.filter { $0 == .conflict }.count
        let changed = changes.count - new - conflicts
        var parts: [String] = []
        if conflicts > 0 { parts.append(conflicts == 1 ? "1 conflict" : "\(conflicts.formatted()) conflicts") }
        if changed > 0 { parts.append("\(changed.formatted()) changed") }
        if new > 0 { parts.append("\(new.formatted()) new") }
        return parts.isEmpty ? "No changes" : parts.joined(separator: " · ")
    }

    /// "2 commits to push · 1 to pull", nil when level with the remote branch (or without one).
    public var remoteSummary: String? {
        var parts: [String] = []
        if ahead > 0 { parts.append(ahead == 1 ? "1 commit to push" : "\(ahead.formatted()) commits to push") }
        if behind > 0 { parts.append(behind == 1 ? "1 commit to pull" : "\(behind.formatted()) commits to pull") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Runs git for reading only. A repository you merely browse (one that came in a zip) has its own settings, and git runs
/// commands named there during a plain `git status`: a file system monitor, filters for changed files. Every call
/// switches those off, and allows no network, no lock, no prompt and no other program.
public enum GitRunner {
    /// The first git found, never the /usr/bin/git stub: on a Mac without developer tools that one opens an install window.
    public static let executable: String? = {
        var list: [String] = []
        if let dev = try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link") {
            list.append(DirectoryLister.join(dev, "usr/bin/git"))
        }
        list += ["/Library/Developer/CommandLineTools/usr/bin/git", "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
                 "/opt/homebrew/bin/git", "/usr/local/bin/git"]
        return list.first { FileManager.default.isExecutableFile(atPath: $0) }
    }()

    static let hardening = ["-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c", "protocol.allow=never"]

    /// The repository's status, nil when git is missing, fails, or takes longer than `timeout`. Blocks: call it off the main thread.
    public static func status(of repo: GitRepository, timeout: TimeInterval = 10) -> GitStatus? {
        // Its filters, by name, to switch each one off. Exit code 1: it has none.
        guard let config = run(["config", "--includes", "--name-only", "-z", "--get-regexp", #"^filter\..*\.(clean|smudge|process)$"#],
                               in: repo, timeout: timeout), config.code <= 1,
              let off = config.code == 1 ? [] : filterOverrides(config.output) else { return nil }
        // A submodule's own changes would run git with the submodule's settings: only its commit is compared.
        guard let out = run(off + ["status", "--porcelain=v2", "-z", "--branch", "--untracked-files=normal", "--ignore-submodules=dirty"],
                            in: repo, timeout: timeout), out.code == 0 else { return nil }
        var status = GitStatus(porcelain: out.output)
        // Git names a new folder as a whole: which files in it are ignored takes a 2nd question, asked only then.
        if !status.newFolders.isEmpty,
           let left = run(["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory"], in: repo, timeout: timeout),
           left.code == 0 {
            status.leaveOut(ignored: left.output)
        }
        return status
    }

    /// The `-c` settings that switch off every filter in `git config --name-only -z`'s answer. Nil when a name can't be
    /// switched off this way (it isn't UTF-8, or holds "=" or a line break): then git doesn't run at all.
    static func filterOverrides(_ output: Data) -> [String]? {
        var drivers = Set<Data>()
        for field in output.split(separator: 0) {
            guard let key = String(bytes: field, encoding: .utf8), !key.contains("="), !key.contains("\n"),
                  let dot = field.lastIndex(of: UInt8(ascii: ".")) else { return nil }
            // Compared as bytes, as git does: Swift takes 2 spellings of "é" for the same name.
            drivers.insert(Data(field[field.startIndex..<dot]))
        }
        return drivers.sorted { $0.lexicographicallyPrecedes($1) }.flatMap { d -> [String] in
            let name = String(decoding: d, as: UTF8.self)
            return ["clean=", "smudge=", "process=", "required=false"].flatMap { ["-c", name + "." + $0] }
        }
    }

    /// Starts git where it can't start anything else: with at most 1 process allowed, every fork of git's own fails. The
    /// overrides alone aren't enough, as git reads the settings again at each call and they can change in between. `-p`:
    /// the shell takes no start-up file and no functions from the environment.
    static let alone = ["-p", "-c", #"ulimit -u 1 || exit 125; exec "$@""#, "git"]

    /// No answer of git's that Filee reads is near this long.
    private static let outputLimit = 64 << 20

    /// Nil when git can't start, takes too long, or answers too much.
    static func run(_ arguments: [String], in repo: GitRepository, timeout: TimeInterval) -> (code: Int32, output: Data)? {
        guard let executable else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        // The work tree is named here: a repository's own core.worktree could point git at another folder.
        p.arguments = alone + [executable, "--no-optional-locks", "-C", repo.root, "--work-tree=" + repo.root] + hardening + arguments
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["GIT_NO_LAZY_FETCH"] = "1"
        env["GIT_ALLOW_PROTOCOL"] = ""
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["LC_ALL"] = "C"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let pid = p.processIdentifier
        let late = DispatchWorkItem { if p.isRunning { kill(pid, SIGKILL) } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: late)
        var output = Data(), whole = true
        while let part = try? pipe.fileHandleForReading.read(upToCount: 1 << 16), !part.isEmpty {
            output.append(part)
            if output.count > outputLimit {
                whole = false
                if p.isRunning { kill(pid, SIGKILL) }
                break
            }
        }
        p.waitUntilExit()
        late.cancel()
        guard whole, p.terminationReason == .exit else { return nil }
        return (p.terminationStatus, output)
    }
}
