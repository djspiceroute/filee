import XCTest
@testable import FileeCore

final class ActionsEditorTests: XCTestCase {
    func testLoadBlankFileReturnsEmpty() throws {
        XCTAssertEqual(try ActionsEditor.load(""), [])
        XCTAssertEqual(try ActionsEditor.load("   \n\t\r\n  "), [])
    }

    func testDefaultActionsFileAddUpdateRemovePreservesHeader() throws {
        let base = DefaultActions.fileText
        let header = base.components(separatedBy: "\n[").first!
        let initial = try ActionsEditor.load(base)
        XCTAssertEqual(initial.count, DefaultActions.all.count)

        let added = CustomAction(
            name: "Say hi",
            command: ["/usr/bin/say", "{name}"],
            extensions: ["txt"],
            key: "ctrl+cmd+h"
        )
        let withAdded = try ActionsEditor.add(added, to: base)
        XCTAssertTrue(withAdded.hasPrefix(header + "\n["))
        XCTAssertTrue(withAdded.contains(#""name": "Say hi""#))
        XCTAssertFalse(withAdded.contains(#""mode":"#), "default mode should not be written")
        XCTAssertFalse(withAdded.contains(#""each":"#), "default each should not be written")
        XCTAssertFalse(withAdded.contains(#""shell":"#), "default shell should not be written")
        XCTAssertFalse(withAdded.contains(#""refresh":"#), "default refresh should not be written")

        var edited = added
        edited.name = "Say hello"
        edited.key = nil
        let withEdited = try ActionsEditor.update(at: initial.count, original: added, to: edited, in: withAdded)
        XCTAssertTrue(withEdited.hasPrefix(header + "\n["))
        XCTAssertTrue(withEdited.contains(#""name": "Say hello""#))
        XCTAssertTrue(withEdited.contains(#""key": null"#))

        let withRemoved = try ActionsEditor.remove(at: initial.count, original: edited, in: withEdited)
        XCTAssertTrue(withRemoved.hasPrefix(header + "\n["))
        XCTAssertEqual(try ActionsEditor.load(withRemoved).map(\.action), DefaultActions.all)
    }

    func testCRLFAndOneLineAndTrailingCommas() throws {
        let crlf = "// top\r\n[\r\n  {\r\n    \"name\": \"One\",\r\n    \"command\": [\"/bin/echo\", \"{path}\"],\r\n  },\r\n]\r\n"
        let added = CustomAction(name: "Two", command: ["/bin/ls", "{dir}"], refresh: false)
        let withTwo = try ActionsEditor.add(added, to: crlf)
        XCTAssertFalse(withTwo.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
        XCTAssertTrue(withTwo.contains("// top\r\n"))

        let oneLine = #"[{"name":"One","command":["/bin/echo","{path}"]}]"#
        let oneLineUpdated = try ActionsEditor.update(
            at: 0,
            original: CustomAction(name: "One", command: ["/bin/echo", "{path}"]),
            to: CustomAction(name: "Renamed", command: ["/bin/echo", "{path}"], each: false),
            in: oneLine
        )
        XCTAssertEqual(oneLineUpdated, #"[{"name":"Renamed","command":["/bin/echo","{path}"], "each": false}]"#)
    }

    func testCommentsBeforeInsideAndAfterAndUnknownMembersStayByteForByte() throws {
        let file = """
        // before file
        [
          // before action
          {
            /* inside comment */
            "name": "Keep me",
            "command": "/bin/echo",
            "unknownFlag": { "name": "nested", "key": "ctrl+cmd+z" },
            "note": "custom"
          }, // after action
          {
            "name": "Other",
            "command": ["/usr/bin/true"]
          }
        ]
        // footer
        """ + "\n"
        let entries = try ActionsEditor.load(file)
        XCTAssertEqual(entries.count, 2)
        var changed = entries[0].action
        changed.name = "Still keep me"
        changed.key = nil
        // command was a plain string and didn't change, key wasn't present and stays absent.
        let out = try ActionsEditor.update(at: 0, original: entries[0].action, to: changed, in: file)
        XCTAssertTrue(out.contains("// before file\n"))
        XCTAssertTrue(out.contains("// before action\n"))
        XCTAssertTrue(out.contains("/* inside comment */"))
        XCTAssertTrue(out.contains(#""command": "/bin/echo""#), "plain string command must stay a string when unchanged")
        XCTAssertTrue(out.contains(#""unknownFlag": { "name": "nested", "key": "ctrl+cmd+z" }"#))
        XCTAssertTrue(out.contains(#""note": "custom""#))
        XCTAssertTrue(out.contains("// after action\n"))
        XCTAssertTrue(out.contains("// footer\n"))
        XCTAssertFalse(out.contains(#""key": null"#), "key not in file must not be added when nil")
    }

    func testNestedMemberWithSameNameIsNotTouched() throws {
        let file = """
        [
          {
            "name": "Parent",
            "command": ["/bin/echo"],
            "meta": { "name": "Child", "mode": "terminal" }
          }
        ]
        """
        let original = try ActionsEditor.load(file)[0].action
        var updated = original
        updated.name = "Parent 2"
        updated.mode = .terminal
        let out = try ActionsEditor.update(at: 0, original: original, to: updated, in: file)
        XCTAssertTrue(out.contains(#""meta": { "name": "Child", "mode": "terminal" }"#))
        XCTAssertTrue(out.contains(#""name": "Parent 2""#))
    }

    func testDefaultsNotAddedWhenMissingAndKeyNullWhenCleared() throws {
        let file = """
        [
          {
            "name": "Minimal",
            "command": ["/bin/echo", "{path}"],
            "key": "ctrl+cmd+k"
          }
        ]
        """
        let original = try ActionsEditor.load(file)[0].action
        var updated = original
        updated.key = nil
        let out = try ActionsEditor.update(at: 0, original: original, to: updated, in: file)
        XCTAssertTrue(out.contains(#""key": null"#))
        XCTAssertFalse(out.contains(#""extensions""#))
        XCTAssertFalse(out.contains(#""mode""#))
        XCTAssertFalse(out.contains(#""each""#))
        XCTAssertFalse(out.contains(#""shell""#))
        XCTAssertFalse(out.contains(#""refresh""#))
    }

    func testEscapedQuotesInNames() throws {
        let file = "[]\n"
        let action = CustomAction(name: #"Say "Hi" \ now"#, command: ["/bin/echo", "{path}"])
        let out = try ActionsEditor.add(action, to: file)
        let loaded = try ActionsEditor.load(out)
        XCTAssertEqual(loaded.map(\.action), [action])
    }

    func testOriginalGuardFindsMovedActionAndThrowsWhenChangedOrAmbiguous() throws {
        let a = CustomAction(name: "A", command: ["/bin/echo", "a"])
        let b = CustomAction(name: "B", command: ["/bin/echo", "b"])
        let movedFile = """
        [
          { "name": "B", "command": ["/bin/echo", "b"] },
          { "name": "A", "command": ["/bin/echo", "a"] }
        ]
        """
        var a2 = a
        a2.name = "A2"
        // Originally at index 0, now at index 1: guard finds the unique match.
        let updated = try ActionsEditor.update(at: 0, original: a, to: a2, in: movedFile)
        XCTAssertEqual(try ActionsEditor.load(updated).map(\.action), [b, a2])

        // Missing original throws.
        let c = CustomAction(name: "C", command: ["/bin/echo", "c"])
        XCTAssertThrowsError(try ActionsEditor.update(at: 0, original: c, to: a2, in: movedFile)) { err in
            XCTAssertTrue(err.localizedDescription.contains("changed in actions.json"))
        }

        // Duplicate original throws.
        let dupFile = """
        [
          { "name": "A", "command": ["/bin/echo", "a"] },
          { "name": "A", "command": ["/bin/echo", "a"] }
        ]
        """
        XCTAssertThrowsError(try ActionsEditor.remove(at: 5, original: a, in: dupFile)) { err in
            XCTAssertTrue(err.localizedDescription.contains("changed in actions.json"))
        }
    }

    func testInvalidFilesReportLineOrActionAndStayUntouched() {
        let badJSON = """
        /*
         * Line 2
         * Line 3
         */
        [
          { "name": "Ok", "command": ["/bin/echo"] },
          @
        ]
        """
        XCTAssertThrowsError(try ActionsEditor.load(badJSON)) { err in
            XCTAssertTrue(err.localizedDescription.hasPrefix("Line 7:"), "got: \(err.localizedDescription)")
        }

        let noCommand = """
        [
          { "name": "One", "command": ["/bin/echo"] },
          { "name": "Two", "command": ["/bin/echo"] },
          { "name": "Back up" }
        ]
        """
        XCTAssertThrowsError(try ActionsEditor.load(noCommand)) { err in
            XCTAssertEqual(err.localizedDescription, "Action 3 (“Back up”) has no command")
        }

        let numericBool = """
        [
          { "name": "Bad flag", "command": ["/bin/echo"], "each": 1 }
        ]
        """
        XCTAssertThrowsError(try ActionsEditor.load(numericBool)) { err in
            XCTAssertTrue(err.localizedDescription.contains("Action 1 (“Bad flag”)"))
        }

        let notArray = #"{"name": "Oops"}"#
        XCTAssertThrowsError(try ActionsEditor.add(CustomAction(name: "X", command: ["/bin/true"]), to: notArray))
        XCTAssertThrowsError(try ActionsEditor.load("/* unclosed\n[]")) { err in
            XCTAssertTrue(err.localizedDescription.hasPrefix("Line 1:"))
        }
    }

    func testCommentsBetweenTheWordsOfACommandStay() throws {
        let file = """
        [
          {
            "name": "Example",
            "command": [
              "/bin/echo", // the program
              /* why */ "before",
              "last" // the end
            ],
            "extensions": [/* pictures */ "png", "jpg"]
          }
        ]
        """
        let original = try ActionsEditor.load(file)[0].action
        func edit(_ command: [String], _ extensions: [String]) throws -> String {
            var to = original
            to.command = command
            to.extensions = extensions
            // `update` itself checks that the new text gives exactly this action.
            return try ActionsEditor.update(at: 0, original: original, to: to, in: file)
        }
        XCTAssertEqual(try edit(["/bin/echo", "after", "last"], ["png", "jpg"]),
                       file.replacingOccurrences(of: "\"before\"", with: "\"after\""))
        let programs: [[String]] = [["/bin/echo"], ["last"], ["x"], ["a", "b", "c", "d", "e"], ["/bin/echo", "last"],
                                    ["/bin/echo", "before", "new", "last"], ["new", "/bin/echo", "before", "last"],
                                    ["/bin/echo", "before", "last", "new"], ["/bin/echo", "before"]]
        for command in programs {
            for extensions in [[], ["jpg"], ["png"], ["gif", "png", "jpg"], ["heic"]] {
                for crlf in [false, true] {
                    let base = crlf ? file.replacingOccurrences(of: "\n", with: "\r\n") : file
                    var to = original
                    to.command = command
                    to.extensions = extensions
                    let out = try ActionsEditor.update(at: 0, original: original, to: to, in: base)
                    for comment in ["// the program", "/* why */", "// the end", "/* pictures */"] {
                        XCTAssertTrue(out.contains(comment), "\(comment) lost for \(command) \(extensions):\n\(out)")
                    }
                    if crlf { XCTAssertFalse(out.replacingOccurrences(of: "\r\n", with: "").contains("\n")) }
                }
            }
        }
    }

    func testANameOrKeyThatCameIntoTheFileSinceTheCheckIsRefused() throws {
        let file = #"[{"name": "A", "command": ["/bin/ls"], "key": "ctrl+cmd+a"}, {"name": "B", "command": ["/bin/ls"]}]"#
        let b = try ActionsEditor.load(file)[1].action
        XCTAssertThrowsError(try ActionsEditor.add(CustomAction(name: "A", command: ["/bin/echo"]), to: file))
        XCTAssertThrowsError(try ActionsEditor.add(CustomAction(name: "C", command: ["/bin/echo"], key: "cmd+ctrl+a"), to: file))
        var renamed = b
        renamed.name = "A"
        XCTAssertThrowsError(try ActionsEditor.update(at: 1, original: b, to: renamed, in: file))
        var keyed = b
        keyed.key = "ctrl+cmd+a"
        XCTAssertThrowsError(try ActionsEditor.update(at: 1, original: b, to: keyed, in: file)) {
            XCTAssertEqual($0.localizedDescription, "“A” in actions.json has this key now.")
        }
        keyed.key = "ctrl+cmd+b"
        XCTAssertNoThrow(try ActionsEditor.update(at: 1, original: b, to: keyed, in: file))
    }
}
