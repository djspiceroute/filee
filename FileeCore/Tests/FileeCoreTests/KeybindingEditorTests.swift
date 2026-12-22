import XCTest
@testable import FileeCore

final class KeybindingEditorTests: XCTestCase {
    private let defaults: [KeyBinding] = [
        KeyBinding(chords: [KeyChord("cmd+r")!], command: "rename"),
        KeyBinding(chords: [KeyChord("shift+cmd+r")!], command: "reload"),
        KeyBinding(chords: [KeyChord("cmd+l")!], command: "editPath"),
        KeyBinding(chords: [KeyChord("ctrl+g")!], command: "editPath"),
        KeyBinding(chords: [KeyChord("cmd+g")!], command: "editPath"),
        KeyBinding(chords: [KeyChord("cmd+h")!], command: "go", args: "~"),
        KeyBinding(chords: [KeyChord("alt+cmd+d")!], command: "go", args: "~/Downloads"),
        KeyBinding(chords: [KeyChord("enter")!], command: "open"),
        KeyBinding(chords: [KeyChord("tab")!], command: "switchPane"),
        KeyBinding(chords: [KeyChord("space")!], command: "quickLook"),
        KeyBinding(chords: [KeyChord("cmd+j")!, KeyChord("h")!], command: "go", args: "~"),
    ]

    private let defaultFile = """
    // Header comment line 1
    // Header comment line 2 /* not a block */
    [
    ]
    """ + "\n"

    func testReplaceDefaultKeyRoundTrip() throws {
        let changed = try KeybindingEditor.replace(
            fileText: defaultFile,
            defaults: defaults,
            old: [KeyChord("cmd+r")!],
            with: KeyChord("cmd+e")!,
            id: "rename"
        )
        XCTAssertTrue(changed.contains("// Header comment line 1\n// Header comment line 2 /* not a block */\n"))
        XCTAssertTrue(changed.contains(#"{ "key": "cmd+r", "command": "-rename" }"#))
        XCTAssertTrue(changed.contains(#"{ "key": "cmd+e", "command": "rename" }"#))
        let parsed = KeybindingParser.parse(Data(changed.utf8), defaults: defaults).bindings
        XCTAssertFalse(parsed.contains(KeyBinding(chords: [KeyChord("cmd+r")!], command: "rename")))
        XCTAssertTrue(parsed.contains(KeyBinding(chords: [KeyChord("cmd+e")!], command: "rename")))

        let reverted = try KeybindingEditor.reset(fileText: changed, defaults: defaults, id: "rename")
        XCTAssertEqual(reverted, defaultFile)
    }

    func testGoingBackToDefaultRemovesEntries() throws {
        let moved = try KeybindingEditor.replace(
            fileText: defaultFile,
            defaults: defaults,
            old: [KeyChord("cmd+r")!],
            with: KeyChord("cmd+e")!,
            id: "rename"
        )
        let back = try KeybindingEditor.replace(
            fileText: moved,
            defaults: defaults,
            old: [KeyChord("cmd+e")!],
            with: KeyChord("cmd+r")!,
            id: "rename"
        )
        XCTAssertEqual(back, defaultFile)
    }

    func testTakeChordFromAnotherCommandAndResetRestoresIt() throws {
        // Give Rename's default cmd+r to Reload.
        let taken = try KeybindingEditor.replace(
            fileText: defaultFile,
            defaults: defaults,
            old: [KeyChord("shift+cmd+r")!],
            with: KeyChord("cmd+r")!,
            id: "reload"
        )
        let parsedTaken = KeybindingParser.parse(Data(taken.utf8), defaults: defaults).bindings
        XCTAssertTrue(parsedTaken.contains(KeyBinding(chords: [KeyChord("cmd+r")!], command: "reload")))
        XCTAssertFalse(parsedTaken.contains(KeyBinding(chords: [KeyChord("cmd+r")!], command: "rename")))

        // Resetting Rename removes Reload's entry for cmd+r and restores Rename's default.
        let restored = try KeybindingEditor.reset(fileText: taken, defaults: defaults, id: "rename")
        let parsedRestored = KeybindingParser.parse(Data(restored.utf8), defaults: defaults).bindings
        XCTAssertTrue(parsedRestored.contains(KeyBinding(chords: [KeyChord("cmd+r")!], command: "rename")))
        XCTAssertFalse(parsedRestored.contains(KeyBinding(chords: [KeyChord("cmd+r")!], command: "reload")))
        XCTAssertFalse(restored.contains(#""command": "reload""#))
    }

    func testCommentsPreservedByteForByte() throws {
        let file = """
        // Top banner
        /* Block comment with { "key": "fake", "command": "nope" } */
        [
          { "key": "cmd+e", "command": "rename" }, // inline keep me
          /* middle */ { "key": "alt+cmd+k", "command": "unknownCmd", "args": "foo\\"bar" },
        ]
        // Trailing note
        """ + "\n"
        let removed = try KeybindingEditor.remove(
            fileText: file,
            defaults: defaults,
            chords: [KeyChord("cmd+e")!],
            id: "rename"
        )
        XCTAssertTrue(removed.contains("// Top banner\n"))
        XCTAssertTrue(removed.contains("/* Block comment with { \"key\": \"fake\", \"command\": \"nope\" } */"))
        XCTAssertTrue(removed.contains("// inline keep me"))
        XCTAssertTrue(removed.contains("/* middle */ { \"key\": \"alt+cmd+k\", \"command\": \"unknownCmd\", \"args\": \"foo\\\"bar\" },"))
        XCTAssertTrue(removed.contains("// Trailing note\n"))
    }

    func testAppendPlacesCommaBeforeTrailingComment() throws {
        let file = """
        [
          { "key": "alt+cmd+k", "command": "unknownCmd" } // stay right here
        ]
        """
        let added = try KeybindingEditor.replace(
            fileText: file,
            defaults: defaults,
            old: nil,
            with: KeyChord("alt+cmd+j")!,
            id: "reload"
        )
        XCTAssertTrue(added.contains(#"{ "key": "alt+cmd+k", "command": "unknownCmd" }, // stay right here"#))
        XCTAssertTrue(added.contains("  { \"key\": \"alt+cmd+j\", \"command\": \"reload\" }\n]"))
    }

    func testCRLFLineEndingsPreserved() throws {
        let file = "// header\r\n[\r\n  { \"key\": \"cmd+e\", \"command\": \"rename\" }\r\n]\r\n"
        let added = try KeybindingEditor.replace(
            fileText: file,
            defaults: defaults,
            old: nil,
            with: KeyChord("alt+cmd+j")!,
            id: "reload"
        )
        XCTAssertTrue(added.contains("\r\n"))
        XCTAssertFalse(added.replacingOccurrences(of: "\r\n", with: "").contains("\n"))

        let cleared = try KeybindingEditor.resetAll(fileText: added, defaults: defaults)
        XCTAssertEqual(cleared, "// header\r\n[\r\n]\r\n")
    }

    func testOneLineFileAndEmptyAndBlankFiles() throws {
        let oneLine = #"[{"key":"cmd+e","command":"rename"},{"key":"alt+cmd+z","command":"reload"}]"#
        let removed = try KeybindingEditor.remove(
            fileText: oneLine,
            defaults: defaults,
            chords: [KeyChord("cmd+e")!],
            id: "rename"
        )
        XCTAssertEqual(removed, #"[{"key":"alt+cmd+z","command":"reload"}]"#)

        let addedToBlank = try KeybindingEditor.replace(
            fileText: "   \n  ",
            defaults: defaults,
            old: nil,
            with: KeyChord("cmd+e")!,
            id: "rename"
        )
        let parsedBlank = KeybindingParser.parse(Data(addedToBlank.utf8), defaults: defaults).bindings
        XCTAssertTrue(parsedBlank.contains(KeyBinding(chords: [KeyChord("cmd+e")!], command: "rename")))

        let addedToEmpty = try KeybindingEditor.replace(
            fileText: "[]",
            defaults: defaults,
            old: nil,
            with: KeyChord("cmd+e")!,
            id: "rename"
        )
        let parsedEmpty = KeybindingParser.parse(Data(addedToEmpty.utf8), defaults: defaults).bindings
        XCTAssertTrue(parsedEmpty.contains(KeyBinding(chords: [KeyChord("cmd+e")!], command: "rename")))
    }

    func testCommandWithMultipleKeysAndArgsDistinction() throws {
        // editPath has 3 default keys: change only ctrl+g.
        let changed = try KeybindingEditor.replace(
            fileText: defaultFile,
            defaults: defaults,
            old: [KeyChord("ctrl+g")!],
            with: KeyChord("alt+cmd+g")!,
            id: "editPath"
        )
        let parsed = KeybindingParser.parse(Data(changed.utf8), defaults: defaults).bindings
        XCTAssertTrue(parsed.contains(KeyBinding(chords: [KeyChord("cmd+l")!], command: "editPath")))
        XCTAssertTrue(parsed.contains(KeyBinding(chords: [KeyChord("cmd+g")!], command: "editPath")))
        XCTAssertTrue(parsed.contains(KeyBinding(chords: [KeyChord("alt+cmd+g")!], command: "editPath")))
        XCTAssertFalse(parsed.contains(KeyBinding(chords: [KeyChord("ctrl+g")!], command: "editPath")))

        // args nil differs from args "x".
        let withArgs = try KeybindingEditor.replace(
            fileText: defaultFile,
            defaults: defaults,
            old: nil,
            with: KeyChord("alt+cmd+1")!,
            id: "go",
            args: "~/Projects"
        )
        XCTAssertTrue(withArgs.contains(#""args": "~/Projects""#))
        let resetHome = try KeybindingEditor.reset(fileText: withArgs, defaults: defaults, id: "go", args: "~")
        let parsedAfter = KeybindingParser.parse(Data(resetHome.utf8), defaults: defaults).bindings
        XCTAssertTrue(parsedAfter.contains(KeyBinding(chords: [KeyChord("alt+cmd+1")!], command: "go", args: "~/Projects")))
    }

    func testJSONEscaping() throws {
        let added = try KeybindingEditor.replace(
            fileText: defaultFile,
            defaults: defaults,
            old: nil,
            with: KeyChord("alt+cmd+1")!,
            id: "go",
            args: "~/a\"b\\c\nd"
        )
        let parsed = KeybindingParser.parse(Data(added.utf8), defaults: defaults).bindings
        XCTAssertTrue(parsed.contains(KeyBinding(chords: [KeyChord("alt+cmd+1")!], command: "go", args: "~/a\"b\\c\nd")))
    }

    func testResetAllKeepsComments() throws {
        let file = """
        // Keep header
        [
          // Comment inside
          { "key": "cmd+e", "command": "rename" },
          { "key": "cmd+r", "command": "-rename" },
        ]
        // Keep footer
        """ + "\n"
        let cleared = try KeybindingEditor.resetAll(fileText: file, defaults: defaults)
        XCTAssertTrue(cleared.contains("// Keep header\n"))
        XCTAssertTrue(cleared.contains("// Comment inside\n"))
        XCTAssertTrue(cleared.contains("// Keep footer\n"))
        XCTAssertEqual(KeybindingParser.parse(Data(cleared.utf8), defaults: defaults).bindings, defaults)
    }

    /// Whole results, so a comment, a blank or a comma out of place shows.
    func testExactTextAfterRemoving() throws {
        let cases: [(String, String)] = [
            // The last entry, its neighbour's comma followed by a comment.
            ("[\n  { \"key\": \"alt+cmd+k\", \"command\": \"x\" }, // k\n  { \"key\": \"cmd+e\", \"command\": \"rename\" }, // e\n]\n",
             "[\n  { \"key\": \"alt+cmd+k\", \"command\": \"x\" }, // k\n   // e\n]\n"),
            ("[\n  { \"key\": \"alt+cmd+k\", \"command\": \"x\" }, // k\n  { \"key\": \"cmd+e\", \"command\": \"rename\" }\n]",
             "[\n  { \"key\": \"alt+cmd+k\", \"command\": \"x\" } // k\n]"),
            // A comment between the entry and its comma.
            ("[\n  { \"key\": \"cmd+e\", \"command\": \"rename\" } /* é] */,\n  { \"key\": \"alt+cmd+k\", \"command\": \"x\" }\n]",
             "[\n   /* é] */\n  { \"key\": \"alt+cmd+k\", \"command\": \"x\" }\n]"),
            // Commas at the start of the lines, and CRLF.
            ("[\r\n  { \"key\": \"alt+cmd+k\", \"command\": \"x\" } // a, b\r\n  , { \"key\": \"cmd+e\", \"command\": \"rename\" }\r\n]",
             "[\r\n  { \"key\": \"alt+cmd+k\", \"command\": \"x\" } // a, b\r\n]"),
        ]
        for (before, after) in cases {
            XCTAssertEqual(try KeybindingEditor.remove(fileText: before, defaults: defaults, chords: [KeyChord("cmd+e")!], id: "rename"), after)
        }
    }

    /// The entry itself gets the new key: its comments, `when` and whole `args` stay.
    func testChangingAKeyKeepsTheRestOfTheEntry() throws {
        let entry = { (key: String) in
            "[\n  {\n    // \"key\": why\n    \"args\": { \"key\": \"no\", \"path\": \"~/Work\" },\n    \"key\": /* old */ \"\(key)\",\n"
                + "    \"command\": \"go\", \"when\": 17\n  }, // after\n]\n"
        }
        let changed = try KeybindingEditor.replace(fileText: entry("alt+cmd+k"), defaults: defaults, old: [KeyChord("alt+cmd+k")!],
                                                   with: KeyChord("alt+cmd+u")!, id: "go", args: "~/Work")
        XCTAssertEqual(changed, entry("alt+cmd+u"))
        // Back on a default key too: the entry says more than the key.
        let home = "[{ \"key\": \"alt+cmd+k\", \"command\": \"go\", \"args\": \"~\", \"when\": 1 }]"
        XCTAssertEqual(try KeybindingEditor.replace(fileText: home, defaults: defaults, old: [KeyChord("alt+cmd+k")!],
                                                    with: KeyChord("cmd+h")!, id: "go", args: "~"),
                       home.replacingOccurrences(of: "alt+cmd+k", with: "cmd+h"))
    }

    func testRemovedEntryLeavesItsComments() throws {
        let cases: [(String, String)] = [
            ("[\r\n  {\r\n    // why\r\n    \"key\": \"cmd+e\", /* b */\r\n    \"command\": \"rename\"\r\n  }\r\n]\r\n",
             "[\r\n  // why\r\n  /* b */\r\n]\r\n"),
            // Not in front of what follows on the line.
            ("[{ // why\n \"key\": \"cmd+e\", \"command\": \"rename\" }, { \"key\": \"alt+cmd+k\", \"command\": \"x//y\" }]",
             "[// why\n { \"key\": \"alt+cmd+k\", \"command\": \"x//y\" }]"),
            ("[{ \"key\": \"cmd+e\", \"command\": \"rename\" // why\n}]", "[// why\n]"),
        ]
        for (before, after) in cases {
            XCTAssertEqual(try KeybindingEditor.remove(fileText: before, defaults: defaults, chords: [KeyChord("cmd+e")!], id: "rename"), after)
            XCTAssertTrue(KeybindingEditor.isValidArray(after))
        }
    }

    func testTooltipNamesTheKeyAsItIs() {
        let tip = KeybindingRules.tip
        XCTAssertEqual(tip("New Tab (⌘T)", ["⌘T", "⌃T"], "⌃T"), "New Tab (⌘T)", "still works")
        XCTAssertEqual(tip("Back (⌘[). Right-click for the history", ["⌥⌘B"], "⌥⌘B"), "Back (⌥⌘B). Right-click for the history")
        XCTAssertEqual(tip("Copy to a folder… (F5)", [], nil), "Copy to a folder…")
        XCTAssertEqual(tip("Quick Look (Space)", ["⌘Y"], "⌘Y"), "Quick Look (⌘Y)")
        XCTAssertEqual(tip("Drop files here (⌥ copies)", [], nil), "Drop files here (⌥ copies)")
        XCTAssertEqual(tip("Dual pane (⌘1, ⌘2)", [], nil), "Dual pane (⌘1, ⌘2)")
    }

    /// A key that starts with a combining accent joins the quote before it into 1 Character.
    func testScannerReadsBytesNotCharacters() throws {
        let file = "[\n  { \"key\": \"cmd+e\", \"command\": \"go\", \"args\": \"\u{301}]}\" }\n]\n"
        let added = try KeybindingEditor.replace(fileText: file, defaults: defaults, old: nil, with: KeyChord("cmd+u")!, id: "rename")
        XCTAssertEqual(try KeybindingEditor.reset(fileText: added, defaults: defaults, id: "rename"), file)
    }

    func testTrailingCommaBeforeAComment() throws {
        let file = "[\n  { \"key\": \"cmd+e\", \"command\": \"rename\" }, // last\n  /* end */\n]\n"
        XCTAssertTrue(KeybindingEditor.isValidArray(file))
        XCTAssertTrue(KeybindingParser.parse(Data(file.utf8), defaults: defaults).errors.isEmpty)
    }

    /// A key moved twice, then back: no "-command" is left behind and the other command has its key again.
    func testTakenKeyGoesBackWhenTheTakerMovesOn() throws {
        let taken = try KeybindingEditor.replace(fileText: defaultFile, defaults: defaults, old: [KeyChord("shift+cmd+r")!],
                                                 with: KeyChord("cmd+r")!, id: "reload")
        let back = try KeybindingEditor.reset(fileText: taken, defaults: defaults, id: "reload")
        XCTAssertEqual(back, defaultFile)
        XCTAssertEqual(KeybindingParser.parse(Data(back.utf8), defaults: defaults).bindings, defaults)
    }

    func testInvalidFilesThrowAndStayUntouched() {
        for bad in ["{}", "\"hello\"", "[{unquoted}]", "42", "// just a comment"] {
            XCTAssertThrowsError(try KeybindingEditor.replace(fileText: bad, defaults: defaults, old: nil, with: KeyChord("cmd+e")!, id: "rename"))
            XCTAssertThrowsError(try KeybindingEditor.remove(fileText: bad, defaults: defaults, chords: [KeyChord("cmd+r")!], id: "rename"))
            XCTAssertThrowsError(try KeybindingEditor.reset(fileText: bad, defaults: defaults, id: "rename"))
            XCTAssertThrowsError(try KeybindingEditor.resetAll(fileText: bad, defaults: defaults))
            XCTAssertFalse(KeybindingEditor.isValidArray(bad))
        }
    }

    func testRulesReservedUsableAndClash() {
        let reservedKeys = [
            "cmd+d", "cmd+f", "cmd+c", "cmd+x", "cmd+v", "cmd+q", "cmd+m", "cmd+z", "shift+cmd+z", "cmd+a",
            "cmd+space", "ctrl+cmd+space", "cmd+tab", "shift+cmd+tab", "cmd+`",
            "shift+cmd+3", "shift+cmd+4", "shift+cmd+5", "ctrl+cmd+q", "alt+cmd+escape",
        ]
        for k in reservedKeys {
            XCTAssertNotNil(KeybindingRules.reserved(KeyChord(k)!), "\(k) should be reserved")
        }
        XCTAssertNil(KeybindingRules.reserved(KeyChord("shift+cmd+d")!))
        XCTAssertNil(KeybindingRules.reserved(KeyChord("ctrl+cmd+d")!))
        XCTAssertNil(KeybindingRules.reserved(KeyChord("alt+cmd+d")!))
        XCTAssertNil(KeybindingRules.reserved(KeyChord("cmd+e")!))

        XCTAssertTrue(KeybindingRules.usable(KeyChord("cmd+e")!, defaults: defaults))
        XCTAssertTrue(KeybindingRules.usable(KeyChord("ctrl+e")!, defaults: defaults))
        XCTAssertTrue(KeybindingRules.usable(KeyChord("f1")!, defaults: defaults))
        XCTAssertTrue(KeybindingRules.usable(KeyChord("f15")!, defaults: defaults))
        XCTAssertTrue(KeybindingRules.usable(KeyChord("enter")!, defaults: defaults))
        XCTAssertTrue(KeybindingRules.usable(KeyChord("tab")!, defaults: defaults))
        XCTAssertTrue(KeybindingRules.usable(KeyChord("space")!, defaults: defaults))
        XCTAssertFalse(KeybindingRules.usable(KeyChord(key: "\u{F713}", cmd: true), defaults: defaults), "F16 has no name")
        XCTAssertFalse(KeybindingRules.usable(KeyChord("a")!, defaults: defaults))
        XCTAssertFalse(KeybindingRules.usable(KeyChord("shift+a")!, defaults: defaults))

        // Sequence clash for cmd+j.
        if case .sequence(let seq)? = KeybindingRules.clash(KeyChord("cmd+j")!, bindings: defaults, for: "rename") {
            XCTAssertEqual(seq.chords, [KeyChord("cmd+j")!, KeyChord("h")!])
        } else {
            XCTFail("Expected sequence clash for cmd+j")
        }

        // Command clash for cmd+r.
        if case .command(let other)? = KeybindingRules.clash(KeyChord("cmd+r")!, bindings: defaults, for: "reload") {
            XCTAssertEqual(other.command, "rename")
        } else {
            XCTFail("Expected command clash for cmd+r")
        }

        // Self is not a clash.
        XCTAssertNil(KeybindingRules.clash(KeyChord("cmd+r")!, bindings: defaults, for: "rename"))
        // Free key is not a clash.
        XCTAssertNil(KeybindingRules.clash(KeyChord("alt+cmd+k")!, bindings: defaults, for: "rename"))
    }
}
