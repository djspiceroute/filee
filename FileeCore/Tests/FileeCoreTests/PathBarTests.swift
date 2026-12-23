@testable import FileeCore
import XCTest

/// The path bar (SPEC 3.9, 4.4): Git read only, folder suggestions, and what gives way to the folder's name.
final class PathBarTests: XCTestCase {
    private var dir = ""

    override func setUpWithError() throws {
        dir = canonicalPath(NSTemporaryDirectory()) + "/filee-pathbar-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: dir) }

    private func write(_ path: String, _ text: String) throws {
        let full = dir + "/" + path
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: full, atomically: true, encoding: .utf8)
    }

    @discardableResult
    private func git(_ args: String..., at folder: String) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: try XCTUnwrap(GitRunner.executable))
        p.arguments = ["-C", folder, "-c", "user.name=T", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"] + args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }

    // MARK: Finding the repository

    func testFindsTheRepositoryAbove() throws {
        try write("repo/.git/HEAD", "ref: refs/heads/feature/x\n")
        try write("repo/src/deep/a.txt", "a")
        let repo = try XCTUnwrap(GitRepository.find(from: dir + "/repo/src/deep"))
        XCTAssertEqual(repo.root, dir + "/repo")
        XCTAssertEqual(repo.readHead(), GitHead(name: "feature/x", detached: false))
        XCTAssertNil(GitRepository.find(from: dir))
        XCTAssertNil(GitRepository.find(from: dir + "/repo/.git"), "inside .git itself")
        XCTAssertNil(GitRepository.find(from: dir + "/repo/src", home: dir + "/repo"), "a home folder under git never counts")
    }

    func testDetachedHeadAndRubbish() throws {
        try write("a/.git/HEAD", "0123456789abcdef0123456789abcdef01234567\n")
        XCTAssertEqual(GitRepository.find(from: dir + "/a")?.readHead(), GitHead(name: "0123456", detached: true))
        try write("b/.git/HEAD", "rubbish")
        XCTAssertNil(GitRepository.find(from: dir + "/b")?.readHead())
        try FileManager.default.createDirectory(atPath: dir + "/c/.git", withIntermediateDirectories: true)
        XCTAssertNil(GitRepository.find(from: dir + "/c"), "an empty .git isn't a repository")
    }

    func testLinkedWorktree() throws {
        try write("main/.git/worktrees/w/HEAD", "ref: refs/heads/side\n")
        try write("w/.git", "gitdir: ../main/.git/worktrees/w\n")
        let repo = try XCTUnwrap(GitRepository.find(from: dir + "/w"))
        XCTAssertEqual(repo.gitDirectory, dir + "/main/.git/worktrees/w")
        XCTAssertEqual(repo.readHead()?.name, "side")
        XCTAssertEqual(repo.commonDirectory, repo.gitDirectory, "no commondir file")
        try write("main/.git/worktrees/w/commondir", "../..\n")
        XCTAssertEqual(repo.commonDirectory, dir + "/main/.git")
        try write("broken/.git", "gitdir: ../nowhere\n")
        XCTAssertNil(GitRepository.find(from: dir + "/broken"))
    }

    func testWhichChangesConcernTheStatus() {
        for f in ["/r", "/r/src", "/r/.git", "/r/.git/refs", "/r/.git/refs/remotes/origin", "/r/.git/reftable", "/r/.github/refs"] {
            XCTAssertTrue(GitRepository.concernsStatus(f, git: "/r/.git"), f)
        }
        for f in ["/r/.git/objects/ab", "/r/.git/logs", "/r/.git/logs/refs/heads", "/r/.git/refsx"] {
            XCTAssertFalse(GitRepository.concernsStatus(f, git: "/r/.git"), f)
        }
    }

    // MARK: Reading the status

    private func status(_ records: String...) -> GitStatus {
        GitStatus(porcelain: Data(records.map { $0 + "\0" }.joined().utf8))
    }

    func testParsesEachKindOfChange() {
        let h = "100644 100644 100644 aaa bbb"
        let s = status("# branch.head main", "# branch.ab +2 -1",
                       "1 .M N... \(h) a file.txt", "1 A. N... \(h) src/new.swift", "1 D. N... \(h) src/deep/gone.txt",
                       "2 R. N... \(h) R100 to.txt", "from.txt", "u UU N... 1 2 3 4 a b c clash.txt", "? notes.txt", "? Drafts/")
        XCTAssertEqual(s.mark("a file.txt", isFolder: false), GitMark(.modified))
        XCTAssertEqual(s.mark("src/new.swift", isFolder: false), GitMark(.added))
        XCTAssertEqual(s.mark("to.txt", isFolder: false), GitMark(.renamed))
        XCTAssertNil(s.mark("from.txt", isFolder: false))
        XCTAssertEqual(s.mark("clash.txt", isFolder: false), GitMark(.conflict))
        XCTAssertEqual(s.mark("notes.txt", isFolder: false), GitMark(.untracked))
        XCTAssertEqual(s.mark("Drafts", isFolder: true), GitMark(.untracked))
        XCTAssertEqual(s.mark("Drafts/deep/x.txt", isFolder: false), GitMark(.untracked), "all of a new folder is new")
        XCTAssertEqual(s.mark("src", isFolder: true), GitMark(.deleted, inside: true), "the most notable change inside")
        XCTAssertNil(s.mark("src", isFolder: false))
        XCTAssertNil(s.mark("clean.txt", isFolder: false))
        XCTAssertEqual(s.summary, "1 conflict · 4 changed · 2 new")
        XCTAssertEqual(s.remoteSummary, "2 commits to push · 1 commit to pull")
        XCTAssertEqual(GitStatus().summary, "No changes")
        XCTAssertNil(GitStatus().remoteSummary)
    }

    func testRubbishIsSkipped() {
        XCTAssertEqual(status("", "1 .M", "?", "x y z", "2 R."), GitStatus())
    }

    func testARealRepository() throws {
        try XCTSkipIf(GitRunner.executable == nil, "no git here")
        try write("r/a.txt", "one")
        try write("r/b.txt", "one")
        let r = dir + "/r"
        try git("init", "-b", "main", at: r)
        try git("add", "-A", at: r)
        try git("commit", "-m", "1", at: r)
        try write("r/a.txt", "two, longer")
        try write("r/new.txt", "new")
        let repo = try XCTUnwrap(GitRepository.find(from: r))
        let s = try XCTUnwrap(GitRunner.status(of: repo))
        XCTAssertEqual(s.changes, ["a.txt": .modified, "new.txt": .untracked])
        XCTAssertEqual(repo.readHead()?.name, "main")
    }

    /// Git names a new folder as a whole; the ignored files in it still get no tag.
    func testIgnoredFilesInANewFolder() throws {
        try XCTSkipIf(GitRunner.executable == nil, "no git here")
        let r = dir + "/r"
        try write("r/.gitignore", "*.log\nbuild/\n")
        try git("init", "-b", "main", at: r)
        try git("add", "-A", at: r)
        try git("commit", "-m", "1", at: r)
        for f in ["new/a.txt", "new/a.log", "new/build/out.txt", "new/deep/b.txt", "new/deep/b.log", "top.log"] { try write("r/" + f, "x") }
        let s = try XCTUnwrap(GitRunner.status(of: try XCTUnwrap(GitRepository.find(from: r))))
        XCTAssertEqual(s.changes, ["new": .untracked])
        for f in ["new/a.txt", "new/deep", "new/deep/b.txt"] { XCTAssertEqual(s.mark(f, isFolder: f == "new/deep"), GitMark(.untracked), f) }
        for f in ["new/a.log", "new/build", "new/build/out.txt", "new/deep/b.log", "top.log"] { XCTAssertNil(s.mark(f, isFolder: f == "new/build"), f) }
    }

    /// A repository can name commands for git to run. Looking at a folder must never run them.
    func testARepositorysOwnCommandsNeverRun() throws {
        try XCTSkipIf(GitRunner.executable == nil, "no git here")
        try write("r/a.txt", "one")
        try write("r/.gitattributes", "*.txt filter=evil\n")
        let r = dir + "/r", ran = dir + "/ran"
        try git("init", "-b", "main", at: r)
        try git("add", "-A", at: r)
        try git("commit", "-m", "1", at: r)
        try write("evil.sh", "#!/bin/sh\ntouch '\(ran)'\ncat\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir + "/evil.sh")
        try git("config", "filter.evil.clean", dir + "/evil.sh", at: r)
        try git("config", "core.fsmonitor", dir + "/evil.sh", at: r)
        try write("r/a.txt", "two")
        let s = GitRunner.status(of: try XCTUnwrap(GitRepository.find(from: r)))
        XCTAssertEqual(s?.changes, ["a.txt": .modified])
        XCTAssertFalse(FileManager.default.fileExists(atPath: ran))
        // The trap works: a plain git status springs it.
        try git("status", at: r)
        XCTAssertTrue(FileManager.default.fileExists(atPath: ran))
    }

    /// The settings can change between 2 calls of git, after its filters were listed: git still can't start a program.
    func testGitStartsNoProgramEvenWithAFilterOn() throws {
        try XCTSkipIf(GitRunner.executable == nil, "no git here")
        try XCTSkipIf(getuid() == 0, "no process limit for root")
        try write("r/a.txt", "one")
        try write("r/.gitattributes", "*.txt filter=late\n")
        let r = dir + "/r", ran = dir + "/ran"
        try git("init", "-b", "main", at: r)
        try git("add", "-A", at: r)
        try git("commit", "-m", "1", at: r)
        try write("late.sh", "#!/bin/sh\ntouch '\(ran)'\ncat\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir + "/late.sh")
        try write("r/a.txt", "two")
        let repo = try XCTUnwrap(GitRepository.find(from: r))
        // No overrides here: as if the filter came after the question for them.
        for kind in ["clean", "process"] {
            try git("config", "filter.late.\(kind)", dir + "/late.sh", at: r)
            let out = try XCTUnwrap(GitRunner.run(["status", "--porcelain=v2", "-z", "--branch"], in: repo, timeout: 10))
            XCTAssertFalse(FileManager.default.fileExists(atPath: ran), "the \(kind) filter ran")
            if out.code == 0 { XCTAssertEqual(GitStatus(porcelain: out.output).changes, ["a.txt": .modified]) }
        }
        // The trap works: a plain git status springs it.
        try git("config", "--unset", "filter.late.process", at: r)
        try git("status", at: r)
        XCTAssertTrue(FileManager.default.fileExists(atPath: ran))
    }

    /// core.worktree could point git at another folder and name its files.
    func testAnotherWorkTreeIsIgnored() throws {
        try XCTSkipIf(GitRunner.executable == nil, "no git here")
        try write("r/a.txt", "one")
        try write("elsewhere/private.txt", "x")
        let r = dir + "/r"
        try git("init", "-b", "main", at: r)
        try git("config", "core.worktree", dir + "/elsewhere", at: r)
        let s = try XCTUnwrap(GitRunner.status(of: try XCTUnwrap(GitRepository.find(from: r))))
        XCTAssertEqual(s.changes, ["a.txt": .untracked])
    }

    func testFilterOverrides() {
        XCTAssertEqual(GitRunner.filterOverrides(Data("filter.lfs.clean\0filter.lfs.smudge\0".utf8)),
                       ["-c", "filter.lfs.clean=", "-c", "filter.lfs.smudge=", "-c", "filter.lfs.process=", "-c", "filter.lfs.required=false"])
        XCTAssertEqual(GitRunner.filterOverrides(Data()), [])
        XCTAssertNil(GitRunner.filterOverrides(Data("filter.a=b.clean\0".utf8)), "can't be switched off: git doesn't run")
        XCTAssertNil(GitRunner.filterOverrides(Data([0x66, 0xff, 0x2e, 0x63, 0])), "not UTF-8")
    }

    // MARK: Suggestions

    func testQueries() {
        let here = "/Users/me/Work"
        XCTAssertEqual(PathSuggest.query("/usr/lo", current: here), .init(folder: "/usr", prefix: "lo", isPath: true))
        XCTAssertEqual(PathSuggest.query("/", current: here), .init(folder: "/", prefix: "", isPath: true))
        XCTAssertEqual(PathSuggest.query("inv", current: here), .init(folder: here, prefix: "inv", isPath: false))
        XCTAssertEqual(PathSuggest.query("Sub/fo", current: here), .init(folder: here + "/Sub", prefix: "fo", isPath: true))
        XCTAssertEqual(PathSuggest.query("../x", current: here), .init(folder: "/Users/me", prefix: "x", isPath: true))
        XCTAssertEqual(PathSuggest.query("~/Pro", current: here), .init(folder: NSHomeDirectory(), prefix: "Pro", isPath: true))
        XCTAssertTrue(PathSuggest.query("/usr/.h", current: here).wantsHidden)
        // Spelled as the panes spell it, else no recent folder would match.
        XCTAssertEqual(PathSuggest.query("/private/tmp/./x//../a", current: here), .init(folder: "/tmp", prefix: "a", isPath: true))
    }

    func testRecentFoldersComeFirst() {
        let q = PathSuggest.query("/w/al", current: "/x")
        let recent = PathSuggest.recents(q, recent: ["/w/alpha/deep", "/w/beta", "/other/al", "/x", "/w/Alto"], current: "/x")
        XCTAssertEqual(recent, ["/w/alpha/deep", "/w/Alto"])
        let list = PathSuggest.rank(q, recents: recent, names: ["Malta", "alpha 10", "alpha 2", "Alto", "beta", "Álamo"])
        XCTAssertEqual(list.map(\.path), ["/w/alpha/deep", "/w/Alto", "/w/Álamo", "/w/alpha 2", "/w/alpha 10", "/w/Malta"])
        XCTAssertEqual(list.map(\.isRecent), [true, true, false, false, false, false])
    }

    func testPlainWordsAndNothingTyped() {
        let word = PathSuggest.query("al", current: "/x")
        XCTAssertEqual(PathSuggest.recents(word, recent: ["/w/alpha", "/al/beta", "/x"], current: "/x"), ["/w/alpha"])
        let empty = PathSuggest.query("", current: "/x")
        let recent = PathSuggest.recents(empty, recent: ["/a", "/x", "/b"], current: "/x")
        XCTAssertEqual(PathSuggest.rank(empty, recents: recent, names: ["never"]).map(\.path), ["/a", "/b"])
        let many = PathSuggest.rank(PathSuggest.query("/w/", current: "/x"), recents: (0..<9).map { "/w/r\($0)" }, names: (0..<200).map { "n\($0)" })
        XCTAssertEqual(many.count, 60)
        XCTAssertEqual(many.filter(\.isRecent).count, 5)
    }

    // MARK: The path row's room

    func testTheNameKeepsItsRoom() {
        func pick(_ room: Double, _ least: Double) -> [Int] {
            let f = PathRowFit.pick(room: room, least: least, counts: [200, 110, 0], branches: [120, 30, 0])
            return [f.count, f.branch]
        }
        XCTAssertEqual(pick(600, 200), [0, 0])
        XCTAssertEqual(pick(450, 200), [1, 0], "the free space goes first")
        XCTAssertEqual(pick(360, 200), [1, 1], "then the branch's name")
        XCTAssertEqual(pick(300, 200), [2, 1], "then the count")
        XCTAssertEqual(pick(210, 200), [2, 2], "then the branch")
        XCTAssertEqual(pick(100, 200), [2, 2])
        let none = PathRowFit.pick(room: 300, least: 200, counts: [90, 90, 0], branches: [0, 0, 0])
        XCTAssertEqual(none.count, 0, "no repository: the count stays")
    }

    func testGitStatusSettingIsOnByDefault() throws {
        XCTAssertTrue(Settings().gitStatus)
        XCTAssertTrue(try JSONDecoder().decode(Settings.self, from: Data("{}".utf8)).gitStatus)
        XCTAssertFalse(try JSONDecoder().decode(Settings.self, from: Data(#"{"gitStatus": false}"#.utf8)).gitStatus)
    }
}
