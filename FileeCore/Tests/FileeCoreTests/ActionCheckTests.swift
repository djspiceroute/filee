import XCTest
@testable import FileeCore

final class ActionCheckTests: XCTestCase {
    private let defaults: [KeyBinding] = [
        KeyBinding(chords: [KeyChord("cmd+r")!], command: "rename"),
        KeyBinding(chords: [KeyChord("cmd+j")!, KeyChord("h")!], command: "go", args: "~"),
    ]

    private func run(
        _ draft: ActionCheck.Draft,
        original: CustomAction? = nil,
        others: [CustomAction] = [],
        bindings: [KeyBinding]? = nil,
        fileInfo: @escaping (String) -> ActionCheck.FileInfo = { _ in .executable },
        find: @escaping (String) -> String? = { $0 == "python3" ? "/opt/homebrew/bin/python3" : nil }
    ) -> ActionCheck.Result {
        ActionCheck.check(
            draft: draft,
            original: original,
            otherActions: others,
            bindings: bindings ?? defaults,
            defaults: defaults,
            commandTitle: { $0.command == "rename" ? "Rename…" : $0.command },
            fileInfo: fileInfo,
            find: find
        )
    }

    func testNameEmptyAndDuplicateAreErrors() {
        let empty = run(ActionCheck.Draft(name: "  ", commandText: "/bin/echo {path}"))
        XCTAssertNil(empty.action)
        XCTAssertTrue(empty.findings.contains { $0.field == .name && $0.level == .error })

        let dup = run(
            ActionCheck.Draft(name: "Back up", commandText: "/bin/echo {path}"),
            others: [CustomAction(name: "Back up", command: ["/bin/cp", "{path}", "{path}.bak"])]
        )
        XCTAssertNil(dup.action)
        XCTAssertTrue(dup.findings.contains { $0.field == .name && $0.level == .error && $0.text.contains("Another action") })
    }

    func testCommandChecksAndFixes() {
        let openQuote = run(ActionCheck.Draft(name: "Bad", commandText: #"/bin/echo "oops"#))
        XCTAssertNil(openQuote.action)
        XCTAssertTrue(openQuote.findings.contains { $0.field == .command && $0.level == .error && $0.text.contains("quote") })

        let bare = run(ActionCheck.Draft(name: "Py", commandText: "python3 script.py {path}"))
        XCTAssertNil(bare.action)
        let bareFinding = bare.findings.first { $0.field == .command && $0.level == .error }
        XCTAssertEqual(bareFinding?.fix, ActionCheck.Fix(title: "Use /opt/homebrew/bin/python3", action: .replaceProgram("/opt/homebrew/bin/python3")))

        let missing = run(ActionCheck.Draft(name: "Miss", commandText: "/no/such/tool {path}"), fileInfo: { _ in .missing })
        XCTAssertNotNil(missing.action)
        XCTAssertTrue(missing.findings.contains { $0.field == .command && $0.level == .warning })

        let notExec = run(ActionCheck.Draft(name: "Script", commandText: "~/s.sh {path}"), fileInfo: { _ in .notExecutable })
        XCTAssertNotNil(notExec.action)
        XCTAssertTrue(notExec.findings.contains { $0.field == .command && $0.level == .warning && $0.text.contains("executable") })

        let folder = run(ActionCheck.Draft(name: "Dir", commandText: "/tmp/folder {path}"), fileInfo: { _ in .folder })
        XCTAssertNil(folder.action)
        XCTAssertTrue(folder.findings.contains { $0.field == .command && $0.level == .error && $0.fix == nil })

        let app = run(ActionCheck.Draft(name: "App", commandText: "/Applications/Preview.app"), fileInfo: { _ in .folder })
        XCTAssertNil(app.action)
        XCTAssertEqual(
            app.findings.first { $0.field == .command && $0.level == .error }?.fix?.action,
            .openApp(path: "/Applications/Preview.app")
        )
        XCTAssertEqual(ActionCheck.appCommand(appPath: "/Applications/My App.app"), #"/usr/bin/open -a "/Applications/My App.app" {paths}"#)
    }

    func testPlaceholdersAndShellWarnings() {
        let unknown = run(ActionCheck.Draft(name: "U", commandText: "/bin/echo {file} {path}"))
        XCTAssertTrue(unknown.findings.contains { $0.field == .command && $0.level == .warning && $0.text.contains("{file}") })

        let noPlaceholder = run(ActionCheck.Draft(name: "None", commandText: "/bin/echo hi"))
        XCTAssertTrue(noPlaceholder.findings.contains { $0.text == "This runs without the selected files." })

        let joinedPaths = run(ActionCheck.Draft(name: "Paths", commandText: "/bin/echo --in={paths}"))
        XCTAssertTrue(joinedPaths.findings.contains { $0.field == .command && $0.level == .warning && $0.text.contains("{paths}") })

        let pipe = run(ActionCheck.Draft(name: "Pipe", commandText: "/bin/echo {path} | /usr/bin/wc"))
        let pipeFinding = pipe.findings.first { $0.field == .shell && $0.level == .warning }
        XCTAssertEqual(pipeFinding?.text, "| only works through the shell.")
        XCTAssertEqual(pipeFinding?.fix, ActionCheck.Fix(title: "Turn Shell on", action: .enableShell))

        let semi = run(ActionCheck.Draft(name: "Semi", commandText: "/bin/echo {path};"))
        XCTAssertTrue(semi.findings.contains { $0.field == .shell && $0.level == .warning })

        let shellOk = run(ActionCheck.Draft(name: "Sh", commandText: "cat {path} | wc -l > $HOME/out", shell: true))
        XCTAssertNotNil(shellOk.action)
        XCTAssertTrue(shellOk.findings.isEmpty)
    }

    func testParseTypesAndEmptyTypesError() {
        XCTAssertEqual(ActionCheck.parseTypes("jpg, .PNG; heic  jpg"), ["jpg", "png", "heic"])
        let emptyTypes = run(ActionCheck.Draft(name: "T", commandText: "/bin/echo {path}", appliesTo: .types(" , . ", includeFolders: false)))
        XCTAssertNil(emptyTypes.action)
        XCTAssertTrue(emptyTypes.findings.contains { $0.field == .types && $0.level == .error })

        let withFolders = run(ActionCheck.Draft(name: "T", commandText: "/bin/echo {path}", appliesTo: .types("jpg, .PNG", includeFolders: true)))
        XCTAssertEqual(withFolders.action?.extensions, ["jpg", "png", "/"])
    }

    func testKeyRulesAndErrorsOrderedFirst() {
        let reserved = run(ActionCheck.Draft(name: "R", commandText: "/bin/echo", key: "cmd+d"))
        XCTAssertNil(reserved.action)
        XCTAssertEqual(reserved.findings.first?.field, .key)
        XCTAssertEqual(reserved.findings.first?.level, .error)
        XCTAssertTrue(reserved.findings.last?.level == .warning, "errors must come before warnings")

        let plain = run(ActionCheck.Draft(name: "P", commandText: "/bin/echo {path}", key: "k"))
        XCTAssertNil(plain.action)
        XCTAssertTrue(plain.findings.contains { $0.field == .key && $0.level == .error })

        let otherAction = run(
            ActionCheck.Draft(name: "K", commandText: "/bin/echo {path}", key: "ctrl+cmd+m"),
            others: [CustomAction(name: "Mark done", command: ["/usr/bin/touch", "{path}"], key: "ctrl+cmd+m")]
        )
        XCTAssertNil(otherAction.action)
        XCTAssertTrue(otherAction.findings.contains { $0.field == .key && $0.level == .error })

        let cmdClash = run(ActionCheck.Draft(name: "C", commandText: "/bin/echo {path}", key: "cmd+r"))
        XCTAssertNotNil(cmdClash.action)
        XCTAssertTrue(cmdClash.findings.contains { $0.field == .key && $0.level == .warning && $0.text == "⌘R is “Rename…”: this action runs instead." })

        let prefix = run(ActionCheck.Draft(name: "J", commandText: "/bin/echo {path}", key: "cmd+j"))
        XCTAssertNil(prefix.action)
        XCTAssertTrue(prefix.findings.contains { $0.field == .key && $0.level == .error })

        let multi = run(ActionCheck.Draft(name: "M", commandText: "/bin/echo {path}", key: "ctrl+x k"))
        XCTAssertEqual(multi.action?.key, "ctrl+x k")
        XCTAssertTrue(multi.findings.isEmpty)

        let bad = run(ActionCheck.Draft(name: "B", commandText: "/bin/echo {path}", key: "ctrl+x bogus"))
        XCTAssertNotNil(bad.action)
        XCTAssertTrue(bad.findings.contains { $0.field == .key && $0.level == .warning })
        // Not `KeybindingParser.chords`: it takes any word as a key's name, and keybindings.json relies on it.
        XCTAssertNil(CustomAction.keyPresses("ctrl+x bogus"))
        XCTAssertNil(CustomAction.keyPresses("ctrl+x hyper+k"))
        XCTAssertEqual(CustomAction.keyPresses("ctrl+x f5")?.count, 2)
        XCTAssertEqual(CustomAction.keyPresses("cmd++")?.first?.key, "+")
    }

    func testShellActionPreservesOriginalArrayWhenUnchanged() {
        let orig = CustomAction(name: "S", command: ["echo", "{path}"], shell: true)
        let draft = ActionCheck.draft(from: orig)
        XCTAssertEqual(draft.commandText, "echo {path}")
        let same = run(draft, original: orig)
        XCTAssertEqual(same.action?.command, ["echo", "{path}"])

        var changed = draft
        changed.commandText = "echo {name}"
        let updated = run(changed, original: orig)
        XCTAssertEqual(updated.action?.command, ["echo {name}"])
    }

    func testUntouchedKeyAndTypesOfAHandWrittenActionStay() {
        let orig = CustomAction(name: "K", command: ["/bin/echo", "{path}"], extensions: ["/", "txt"], key: "k")
        var draft = ActionCheck.draft(from: orig)
        draft.name = "K2"
        let kept = run(draft, original: orig)
        XCTAssertEqual(kept.action?.extensions, ["/", "txt"])
        XCTAssertEqual(kept.action?.key, "k")
        XCTAssertTrue(kept.findings.contains { $0.field == .key && $0.level == .warning })

        draft.key = "j"
        XCTAssertNil(run(draft, original: orig).action)
    }

    func testChosenScriptRunsWithAndWithoutTheShell() throws {
        let home = "~".expandingHome
        XCTAssertEqual(ActionCheck.scriptText(path: home + "/bin/tool.sh"), "~/bin/tool.sh")
        for path in [home + "/My Scripts/tool.sh", "/tmp/it's (new) $HOME & co/a.sh"] {
            let text = ActionCheck.scriptText(path: path)
            XCTAssertEqual(try CommandLineText.split(text), [path])
            let p = Process()
            let out = Pipe()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", "printf %s " + text]
            p.standardOutput = out
            try p.run()
            p.waitUntilExit()
            XCTAssertEqual(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), path)
        }
        XCTAssertEqual(ActionCheck.shellText(from: "'~/My Scripts/a.sh' \"~/b c\" {path} x'~/y'"),
                       "'\(home)/My Scripts/a.sh' \"\(home)/b c\" {path} x'~/y'")
    }

    func testPreviewUsesRealInvocations() {
        let action = CustomAction(name: "Touch", command: ["/usr/bin/touch", "{path}.done"])
        XCTAssertEqual(
            ActionCheck.preview(action: action, itemPath: "/tmp/a b/note.txt", dir: "/tmp/a b"),
            "/usr/bin/touch '/tmp/a b/note.txt.done'"
        )
    }
}
