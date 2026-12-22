import XCTest
@testable import FileeCore

/// Disk search (SPEC 7.3, phase 2a): the query language, its Spotlight predicate and the folder walk.
final class SearchQueryTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testWordsAndForms() {
        let q = SearchQuery.parse("invoice !draft 'report.pdf ^2026 final$ IMG_*.png \"annual review\"", base: "/tmp", now: now)
        XCTAssertEqual(q.names.map(\.text), ["invoice", "draft", "report.pdf", "2026", "final", "IMG_*.png", "annual review"])
        XCTAssertEqual(q.names.map(\.match), [.contains, .contains, .exact, .prefix, .suffix, .glob, .contains])
        XCTAssertEqual(q.names.map(\.negated), [false, true, false, false, false, false, false])
        XCTAssertEqual(q.names[0].pattern, "*invoice*")
        XCTAssertEqual(q.names[3].pattern, "2026*")
        XCTAssertEqual(q.names[4].pattern, "*final")
        XCTAssertEqual(q.names[5].pattern, "IMG_*.png")
        XCTAssertTrue(q.problems.isEmpty)
        XCTAssertFalse(q.isEmpty)
        // ^x$ is the whole name; a plain word's * is a character, not a wildcard, only when it isn't a glob.
        XCTAssertEqual(SearchQuery.parse("^notes.md$").names.first?.match, .exact)
        XCTAssertEqual(SearchQuery.escapeLike("a*b?c\\"), "a\\*b\\?c\\\\")
    }

    func testFilters() {
        let q = SearchQuery.parse("ext:.PDF,docx type:image,folders in:~/Projects in:sub size:>10mb modified:<7d text:budget path:clients re:^\\d+",
                                  base: "/Users/me/Base", now: now)
        XCTAssertEqual(q.extensions, ["pdf", "docx"])
        XCTAssertEqual(q.kinds, [.image, .folder])
        XCTAssertEqual(q.scopes, [NSHomeDirectory() + "/Projects", "/Users/me/Base/sub"])
        XCTAssertEqual(q.minSize, 10_000_001)
        XCTAssertNil(q.maxSize)
        XCTAssertEqual(q.modifiedAfter, now.timeIntervalSince1970 - 7 * 86400)
        XCTAssertEqual(q.text, ["budget"])
        XCTAssertEqual(q.paths, ["clients"])
        XCTAssertEqual(q.regex, "^\\d+")
        XCTAssertTrue(q.names.isEmpty)
        XCTAssertTrue(q.needsSpotlight)
        XCTAssertTrue(q.problems.isEmpty, "\(q.problems)")
        // A quoted folder keeps its spaces; an unknown filter word is a name.
        let spaced = SearchQuery.parse("in:\"~/My Folder\" foo:bar")
        XCTAssertEqual(spaced.scopes, [NSHomeDirectory() + "/My Folder"])
        XCTAssertEqual(spaced.names.map(\.text), ["foo:bar"])
        // Bad values are reported, not searched.
        let bad = SearchQuery.parse("size:huge type:spaceship modified:soon re:(")
        XCTAssertEqual(bad.problems, ["size:huge", "type:spaceship", "modified:soon", "re:("])
        XCTAssertTrue(bad.isEmpty)
        XCTAssertTrue(SearchQuery.parse("in:~/Projects").isEmpty, "a scope alone isn't a search")
    }

    func testSizesAndDates() {
        XCTAssertEqual(SearchQuery.sizeRange("1mb..1gb")?.min, 1_000_000)
        XCTAssertEqual(SearchQuery.sizeRange("1mb..1gb")?.max, 1_000_000_000)
        XCTAssertEqual(SearchQuery.sizeRange("<=5k")?.max, 5000)
        XCTAssertEqual(SearchQuery.sizeRange("<5k")?.max, 4999)
        XCTAssertEqual(SearchQuery.sizeRange("2.5g")?.min, 2_500_000_000)
        XCTAssertNil(SearchQuery.sizeRange("10 parsecs"))
        let today = Calendar.current.startOfDay(for: now).timeIntervalSince1970
        XCTAssertEqual(SearchQuery.dateRange("today", now: now)?.after, today)
        XCTAssertEqual(SearchQuery.dateRange("yesterday", now: now)?.before, today)
        XCTAssertEqual(SearchQuery.dateRange(">1y", now: now)?.before, now.timeIntervalSince1970 - 365 * 86400)
        let day = SearchQuery.day("2026-12-01")!
        XCTAssertEqual(SearchQuery.dateRange("2026-12-01", now: now)?.after, day)
        XCTAssertEqual(SearchQuery.dateRange("2026-12-01", now: now)?.before, day + 86400)
        XCTAssertEqual(SearchQuery.dateRange(">2026-12-01", now: now)?.after, day + 86400)
        XCTAssertEqual(SearchQuery.dateRange("..2026-12-01", now: now)?.before, day + 86400)
        XCTAssertNil(SearchQuery.day("2026-13-01"))
        XCTAssertNil(SearchQuery.dateRange("3 fortnights", now: now))
    }

    func testSpotlightPredicate() {
        let f = SearchQuery.parse("invoice !draft ext:pdf size:>1mb", now: now).spotlightPredicate.predicateFormat
        XCTAssertTrue(f.contains("kMDItemFSName LIKE[cd] \"*invoice*\""), f)
        XCTAssertTrue(f.contains("NOT kMDItemFSName LIKE[cd] \"*draft*\""), f)
        XCTAssertTrue(f.contains("kMDItemFSName LIKE[c] \"*.pdf\""), f)
        XCTAssertTrue(f.contains("kMDItemFSSize >= 1000001"), f)
        // 1 extension: no OR of 1, which NSMetadataQuery refuses.
        XCTAssertFalse(SearchQuery.parse("ext:app").spotlightPredicate is NSCompoundPredicate)
        let kinds = SearchQuery.parse("type:folder,word").spotlightPredicate.predicateFormat
        XCTAssertTrue(kinds.contains("kMDItemContentTypeTree == \"public.folder\""), kinds)
        XCTAssertTrue(kinds.contains("\"*.docx\""), kinds)
        XCTAssertTrue(SearchQuery.parse("'ReadMe.txt").spotlightPredicate.predicateFormat.contains("kMDItemFSName ==[cd] \"ReadMe.txt\""))
        // path: and re: alone: everything, then filtered in memory.
        XCTAssertEqual(SearchQuery.parse("path:clients").spotlightPredicate.predicateFormat, "kMDItemFSName LIKE \"*\"")
        XCTAssertTrue(SearchQuery.spotlightSkips(NSTemporaryDirectory()))
        XCTAssertFalse(SearchQuery.spotlightSkips(NSHomeDirectory()))
    }

    func testLocalMatcherAndWalk() throws {
        let fm = FileManager.default
        let root = (NSTemporaryDirectory() as NSString).appendingPathComponent("filee-search-\(UUID().uuidString)")
        defer { try? fm.removeItem(atPath: root) }
        func touch(_ rel: String, _ bytes: Int = 1) {
            let p = (root as NSString).appendingPathComponent(rel)
            try? fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            fm.createFile(atPath: p, contents: Data(repeating: 65, count: bytes))
        }
        touch("Invoice-2026.pdf", 2000)
        touch("clients/Acme/invoice-draft.pdf")
        touch("clients/Acme/Résumé.docx")
        touch("clients/.secret/invoice-hidden.pdf")
        touch("Tools.app/Contents/invoice-inside.pdf")
        try fm.createDirectory(atPath: root + "/Invoices", withIntermediateDirectories: true)

        func names(_ text: String, hidden: Bool = false, limit: Int = 100) -> [String] {
            let q = SearchQuery.parse(text, base: root)
            return SearchWalker.walk(q, scopes: [root], showHidden: hidden, limit: limit).items.map(\.name).sorted()
        }
        // Breadth first, no package contents, no hidden folders unless shown.
        XCTAssertEqual(names("invoice"), ["Invoice-2026.pdf", "Invoices", "invoice-draft.pdf"])
        XCTAssertEqual(names("invoice", hidden: true), ["Invoice-2026.pdf", "Invoices", "invoice-draft.pdf", "invoice-hidden.pdf"])
        XCTAssertEqual(names("invoice !draft ext:pdf"), ["Invoice-2026.pdf"])
        XCTAssertEqual(names("invoice type:folder"), ["Invoices"])
        XCTAssertEqual(names("ext:pdf size:>1k"), ["Invoice-2026.pdf"])
        XCTAssertEqual(names("resume"), ["Résumé.docx"], "accents are ignored")
        XCTAssertEqual(names("path:acme ext:pdf"), ["invoice-draft.pdf"])
        XCTAssertEqual(names("re:^invoice-\\d"), ["Invoice-2026.pdf"])
        XCTAssertEqual(names("^tools"), ["Tools.app"])
        XCTAssertEqual(names("modified:today ext:docx"), ["Résumé.docx"])
        XCTAssertEqual(names("modified:<2000-01-01"), [])
        let capped = SearchWalker.walk(SearchQuery.parse("invoice"), scopes: [root], showHidden: false, limit: 2)
        XCTAssertEqual(capped.items.count, 2)
        XCTAssertTrue(capped.truncated)
    }

    func testOversizedSizeIsAProblemNotACrash() {
        XCTAssertNil(SearchQuery.bytes("10000000tb"))
        XCTAssertNil(SearchQuery.bytes("1e300"))
        XCTAssertEqual(SearchQuery.bytes("2tb"), 2_000_000_000_000)
        XCTAssertFalse(SearchQuery.parse("size:>10000000tb").problems.isEmpty)
    }

    func testCalendarDaysAcrossDaylightSaving() {
        let saved = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "America/New_York")!
        defer { NSTimeZone.default = saved }
        let day = SearchQuery.day("2026-11-01")!   // 25 hours: clocks go back
        let r = SearchQuery.dateRange("2026-11-01", now: Date())!
        XCTAssertEqual(r.before! - r.after!, 25 * 3600)
        XCTAssertEqual(r.after, day)
        XCTAssertEqual(SearchQuery.dateRange("..2026-03-08", now: Date())?.before,
                       SearchQuery.day("2026-03-09"))   // 23 hours: clocks go forward
    }

    func testResultPathStartsAtTheSearchedFolder() {
        let one = ["/Volumes/Work/Clients/Acme"]
        XCTAssertEqual(ResultPath.shown("/Volumes/Work/Clients/Acme", scopes: one), "Acme")
        XCTAssertEqual(ResultPath.shown("/Volumes/Work/Clients/Acme/2026/Q4", scopes: one), "Acme/2026/Q4")
        XCTAssertEqual(ResultPath.shown("/Volumes/Work/Clients/Acme/2026", scopes: ["/Volumes/Work/Clients/Acme/"]), "Acme/2026")
        // Not inside it: a folder that only starts with the same letters, or anywhere else.
        XCTAssertEqual(ResultPath.shown("/Volumes/Work/Clients/Acme Old", scopes: one), "/Volumes/Work/Clients/Acme Old")
        // The whole Mac, the startup disk and home: the path as everywhere else.
        let home = NSHomeDirectory()
        XCTAssertEqual(ResultPath.shown(home + "/Projects", scopes: []), "~/Projects")
        XCTAssertEqual(ResultPath.shown(home + "/Projects", scopes: ["/"]), "~/Projects")
        XCTAssertEqual(ResultPath.shown(home + "/Projects", scopes: [home]), "~/Projects")
        // 2 folders: each by its name, or whole when the names are the same.
        XCTAssertEqual(ResultPath.shown("/b/Beta/x", scopes: ["/a/Alpha", "/b/Beta"]), "Beta/x")
        XCTAssertEqual(ResultPath.shown("/b/Photos/x", scopes: ["/a/Photos", "/b/Photos"]), "/b/Photos/x")
        // 1 inside the other: from the outer one.
        XCTAssertEqual(ResultPath.shown("/a/Alpha/in/x", scopes: ["/a/Alpha/in", "/a/Alpha"]), "Alpha/in/x")
    }

    func testOverlappingScopesWalkOnce() throws {
        XCTAssertEqual(SearchWalker.disjoint(["/a/b", "/a", "/a/", "/c", "/ab"]), ["/a", "/c", "/ab"])
        XCTAssertEqual(SearchWalker.disjoint(["/x", "/"]), ["/"])
        let root = NSTemporaryDirectory() + "filee-scopes-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: root + "/sub", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        FileManager.default.createFile(atPath: root + "/sub/note.txt", contents: Data())
        let r = SearchWalker.walk(SearchQuery.parse("note"), scopes: [root, root + "/sub"], showHidden: false, limit: 100)
        XCTAssertEqual(r.items.map(\.name), ["note.txt"])
    }
}
