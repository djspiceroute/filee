import XCTest
@testable import FileeCore

/// Roadmap R2: Select by Pattern (wildcards, regular expressions, time bound) and the Names / Contents switch.
final class SelectAndContentsTests: XCTestCase {
    let names = ["Report.PDF", "report-2026.pdf", "notes.md", "IMG_0001.jpg", "IMG_0002.png", "Café.txt",
                 "Cafe\u{301} menu.txt", "a[1].txt", "README", ".hidden.pdf"]

    private func selected(_ p: String, _ mode: SelectPattern.Mode = .wildcard, caseSensitive: Bool = false) throws -> [String] {
        try SelectPattern(p, mode: mode, caseSensitive: caseSensitive).match(names).matches.map { names[$0] }
    }

    func testWildcards() throws {
        XCTAssertEqual(try selected("*.pdf"), ["Report.PDF", "report-2026.pdf", ".hidden.pdf"])
        XCTAssertEqual(try selected("IMG_000?.*"), ["IMG_0001.jpg", "IMG_0002.png"])
        XCTAssertEqual(try selected("*.jpg; *.png"), ["IMG_0001.jpg", "IMG_0002.png"])
        XCTAssertEqual(try selected("IMG_000[2-9]*"), ["IMG_0002.png"])
        XCTAssertEqual(try selected("IMG_000[!2]*"), ["IMG_0001.jpg"])
        // No wildcard: contains, as the filter does.
        XCTAssertEqual(try selected("report"), ["Report.PDF", "report-2026.pdf"])
        // The whole name must match a wildcard pattern.
        XCTAssertEqual(try selected("report*"), ["Report.PDF", "report-2026.pdf"])
        XCTAssertEqual(try selected("*.PDF", caseSensitive: true), ["Report.PDF"])
        // Accents and decomposed names (NFD on disk).
        XCTAssertEqual(try selected("cafe*"), ["Café.txt", "Cafe\u{301} menu.txt"])
        // An unclosed [ is a character; a ] right after [ is in the set.
        XCTAssertEqual(try selected("a[1*"), ["a[1].txt"])
        XCTAssertEqual(try selected("a[]1][1]].txt"), [])
        XCTAssertEqual(try selected("README"), ["README"])
        XCTAssertTrue(try SelectPattern("  ;  ", mode: .wildcard).isEmpty)
        XCTAssertEqual(try selected(""), [])
    }

    func testRegex() throws {
        XCTAssertEqual(try selected("^img_\\d+\\.(jpg|png)$", .regex), ["IMG_0001.jpg", "IMG_0002.png"])
        XCTAssertEqual(try selected("2026", .regex), ["report-2026.pdf"])
        XCTAssertEqual(try selected("^R", .regex, caseSensitive: true), ["Report.PDF", "README"])
        XCTAssertThrowsError(try SelectPattern("(unclosed", mode: .regex)) { error in
            guard case .invalid = (error as? SelectPattern.PatternError)?.problem else { return XCTFail("\(error)") }
        }
        XCTAssertThrowsError(try SelectPattern(String(repeating: "a", count: 1001), mode: .wildcard)) { error in
            XCTAssertEqual((error as? SelectPattern.PatternError)?.problem, .tooLong)
        }
    }

    /// A catastrophic pattern on long names stops within the budget instead of hanging.
    func testRegexTimeBound() throws {
        let long = Array(repeating: String(repeating: "a", count: 40) + "!", count: 200)
        let p = try SelectPattern("^(a+)+$", mode: .regex)
        let start = Date()
        let r = p.match(long)
        XCTAssertLessThan(Date().timeIntervalSince(start), SelectPattern.totalBudget + 1.5)
        XCTAssertTrue(r.timedOut)
        XCTAssertTrue(r.matches.isEmpty)
    }

    func testWildcardSpeed() throws {
        let many = (0..<10_000).map { "file-\($0)-" + String(repeating: "x", count: 40) + ($0 % 3 == 0 ? ".pdf" : ".txt") }
        let p = try SelectPattern("*-*-*x*.pdf", mode: .wildcard)
        let start = Date()
        let r = p.match(many)
        XCTAssertEqual(r.matches.count, 3334)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
    }

    func testCancel() throws {
        let p = try SelectPattern("*", mode: .wildcard)
        var n = 0
        let r = p.match(names) { n += 1; return n > 3 }
        XCTAssertEqual(r.matches.count, 3)
        XCTAssertFalse(r.timedOut)
    }

    // MARK: Names / Contents

    func testContentsRewrite() {
        XCTAssertEqual(SearchQuery.contentsText("invoice 2027"), "text:invoice text:2027")
        XCTAssertEqual(SearchQuery.contentsText("invoice \"Q1 total\" ext:pdf in:\"~/My Folder\""),
                       "text:invoice text:\"Q1 total\" ext:pdf in:\"~/My Folder\"")
        // Name syntax stays name syntax.
        XCTAssertEqual(SearchQuery.contentsText("budget !draft ^2026 IMG_*.png text:already"),
                       "text:budget !draft ^2026 IMG_*.png text:already")
        // An unknown key is a word.
        XCTAssertEqual(SearchQuery.contentsText("note:x"), "text:note:x")
        let q = SearchQuery.parse(SearchQuery.contentsText("invoice \"Q1 total\" ext:pdf"), base: "/tmp")
        XCTAssertEqual(q.text, ["invoice", "Q1 total"])
        XCTAssertTrue(q.names.isEmpty)
        XCTAssertEqual(q.extensions, ["pdf"])
        XCTAssertTrue(q.needsSpotlight)
    }

    func testNamesRewriteRoundTrip() {
        for typed in ["invoice 2027", "invoice \"Q1 total\" ext:pdf", "budget !draft ext:xlsx modified:<30d"] {
            XCTAssertEqual(SearchQuery.namesText(SearchQuery.contentsText(typed)), typed, typed)
        }
        // A text: value that would read as name syntax keeps its quotes.
        XCTAssertEqual(SearchQuery.namesText("text:^x text:a:b"), "\"^x\" \"a:b\"")
        XCTAssertEqual(SearchQuery.namesText("text:"), "")
    }

    func testFieldOfTypedSearch() {
        XCTAssertEqual(SearchQuery.field(of: "text:invoice text:2027 ext:pdf"), .contents)
        XCTAssertEqual(SearchQuery.field(of: "invoice text:2027"), .names)
        XCTAssertEqual(SearchQuery.field(of: "invoice"), .names)
        XCTAssertEqual(SearchQuery.field(of: "!draft text:budget"), .contents)
        XCTAssertEqual(SearchQuery.field(of: ""), .names)
    }

    func testContentsBlindSpot() {
        XCTAssertEqual(SearchQuery.contentsBlindSpot(scopes: ["/Users/x/Projects", "/private/tmp/qa"], isLocal: { _ in true }), "/private/tmp/qa")
        XCTAssertEqual(SearchQuery.contentsBlindSpot(scopes: ["/Volumes/Share"], isLocal: { _ in false }), "/Volumes/Share")
        XCTAssertNil(SearchQuery.contentsBlindSpot(scopes: [], isLocal: { _ in true }))
        XCTAssertNil(SearchQuery.contentsBlindSpot(scopes: ["/Users/x"], isLocal: { _ in true }))
    }

    func testSettings() throws {
        let d = Settings()
        XCTAssertTrue(d.searchContentsSwitch)
        XCTAssertEqual(d.selectPatternMode, "wildcard")
        let read = try JSONDecoder().decode(Settings.self, from: Data(#"{"searchContentsSwitch": false, "selectPatternMode": "regex"}"#.utf8))
        XCTAssertFalse(read.searchContentsSwitch)
        XCTAssertEqual(read.selectPatternMode, "regex")
        // A misspelled mode falls back to wildcards.
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: Data(#"{"selectPatternMode": "glob"}"#.utf8)).selectPatternMode, "wildcard")
        XCTAssertTrue(Settings.fileText.contains("\"selectPatternMode\""))
    }
}
