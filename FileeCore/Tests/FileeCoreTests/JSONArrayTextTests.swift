import XCTest
@testable import FileeCore

final class JSONArrayTextTests: XCTestCase {
    func testSetMemberReplacesOwnMemberOnlyNotNested() throws {
        let input = """
        [
          {
            "name": "Outer",
            "extra": {
              "name": "Inner",
              "key": "nested"
            },
            "key": "cmd+e"
          }
        ]
        """
        let out = try JSONArrayText.setMember("key", to: JSONArrayText.jsonString("ctrl+cmd+k"), ofElement: 0, in: input)
        XCTAssertTrue(out.contains(#""key": "nested""#), "nested member must stay untouched")
        XCTAssertTrue(out.contains(#""key": "ctrl+cmd+k""#))
        XCTAssertFalse(out.contains(#""key": "cmd+e""#))
    }

    func testSetMemberAddsMultilineWithIndentAndNoTrailingComma() throws {
        let input = """
        [
          {
            "name": "A",
            "command": ["/bin/echo", "{path}"]
          }
        ]
        """
        let out = try JSONArrayText.setMember("each", to: "false", ofElement: 0, in: input)
        let expected = """
        [
          {
            "name": "A",
            "command": ["/bin/echo", "{path}"],
            "each": false
          }
        ]
        """
        XCTAssertEqual(out, expected)
    }

    func testSetMemberAddsMultilinePreservingTrailingCommaAndComment() throws {
        let input = """
        [
          {
            "name": "A",
            "command": ["/bin/echo", "{path}"], // keep comment
          }
        ]
        """
        let out = try JSONArrayText.setMember("each", to: "false", ofElement: 0, in: input)
        let expected = """
        [
          {
            "name": "A",
            "command": ["/bin/echo", "{path}"], // keep comment
            "each": false,
          }
        ]
        """
        XCTAssertEqual(out, expected)
    }

    func testSetMemberAddsSingleLineWithAndWithoutTrailingComma() throws {
        let plain = #"[{"name": "A", "command": ["x"]}]"#
        XCTAssertEqual(
            try JSONArrayText.setMember("each", to: "false", ofElement: 0, in: plain),
            #"[{"name": "A", "command": ["x"], "each": false}]"#
        )

        let trailing = #"[{"name": "A", "command": ["x"],}]"#
        XCTAssertEqual(
            try JSONArrayText.setMember("each", to: "false", ofElement: 0, in: trailing),
            #"[{"name": "A", "command": ["x"], "each": false,}]"#
        )

        let spaced = #"[ { "name": "A", "command": ["x"] } ]"#
        XCTAssertEqual(
            try JSONArrayText.setMember("each", to: "false", ofElement: 0, in: spaced),
            #"[ { "name": "A", "command": ["x"], "each": false } ]"#
        )
    }

    func testSetMemberSingleLineWithBlockCommentAfterLastMember() throws {
        let input = #"[{"name": "A", "command": ["x"] /* note */ }]"#
        let out = try JSONArrayText.setMember("each", to: "false", ofElement: 0, in: input)
        XCTAssertEqual(out, #"[{"name": "A", "command": ["x"] /* note */, "each": false }]"#)
        let parsed = try JSONC.object(from: Data(out.utf8)) as? [[String: Any]]
        XCTAssertEqual(parsed?.first?["each"] as? Bool, false)
    }

    func testSetMemberMultilineCRLFAndCommentAfterLastMember() throws {
        let input = "[\r\n  {\r\n    \"name\": \"A\",\r\n    \"command\": [\"x\"] // trailing\r\n  }\r\n]\r\n"
        let out = try JSONArrayText.setMember("shell", to: "true", ofElement: 0, in: input)
        XCTAssertEqual(
            out,
            "[\r\n  {\r\n    \"name\": \"A\",\r\n    \"command\": [\"x\"], // trailing\r\n    \"shell\": true\r\n  }\r\n]\r\n"
        )
    }

    func testUnclosedBlockCommentLineNumber() {
        let text = "[\n  // ok\n  /* unclosed\n  {}\n]"
        XCTAssertEqual(JSONArrayText.unclosedBlockCommentLine(text), 3)
        XCTAssertNil(JSONArrayText.unclosedBlockCommentLine(#"[{"name": "/* not a comment"}]"#))
    }

    func testSetMemberAddIfMissingFalseLeavesTextUnchanged() throws {
        let input = #"[{"name": "A", "command": ["x"]}]"#
        XCTAssertEqual(
            try JSONArrayText.setMember("key", to: "null", ofElement: 0, in: input, addIfMissing: false),
            input
        )
    }
}
