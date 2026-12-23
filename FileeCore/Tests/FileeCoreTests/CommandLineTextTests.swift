import XCTest
@testable import FileeCore

final class CommandLineTextTests: XCTestCase {
    func testRoundTripOddArguments() throws {
        let cases: [[String]] = [
            [],
            [""],
            ["/bin/echo", ""],
            ["/usr/bin/touch", "{path}.done"],
            ["/bin/echo", "hello world", "two\twords"],
            ["/bin/echo", "it's", "say \"hi\"", "both ' and \""],
            ["/bin/echo", "trail\\", "mid\\slash", "quote'\\trail"],
            ["/bin/echo", "line1\nline2", "emoji 🎉🚀"],
            ["/bin/echo", "$HOME", "~", "*.txt", "`date`"],
            ["", "", ""],
        ]
        for args in cases {
            let line = CommandLineText.text(from: args)
            let parsed = try CommandLineText.split(line)
            XCTAssertEqual(parsed, args, "failed round-trip for \(args) via \(line)")
        }
    }

    func testSplitBackslashAndQuoteRules() throws {
        XCTAssertEqual(try CommandLineText.split(#"/bin/echo a\ b "c\"d\\e\f" 'g\h'"#), [
            "/bin/echo", "a b", #"c"d\e\f"#, #"g\h"#,
        ])
        XCTAssertEqual(try CommandLineText.split(#"/bin/echo $VAR ~ * `ls` {path}"#), [
            "/bin/echo", "$VAR", "~", "*", "`ls`", "{path}",
        ])
        XCTAssertEqual(try CommandLineText.split(#"/bin/echo "" ''"#), ["/bin/echo", "", ""])
        XCTAssertEqual(try CommandLineText.split(#"  a   b  "#), ["a", "b"])
    }

    func testUnclosedQuoteThrowsReadableError() {
        for bad in [#"/bin/echo "oops"#, "/bin/echo 'oops", #"a "b\"#] {
            XCTAssertThrowsError(try CommandLineText.split(bad), bad) { err in
                XCTAssertEqual(err.localizedDescription, "A quote isn't closed")
            }
        }
    }
}
