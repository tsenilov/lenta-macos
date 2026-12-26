import Foundation
import XCTest
import LentaCore
@testable import Lenta

final class QuickSearchCandidateTests: XCTestCase {
    func testLateLiteralOverridesFullLayoutPageButOnlyInScope() async {
        var replica = Replica(device: "local")
        func insert(_ text: String, favorite: Bool) -> UUID {
            let id = UUID()
            replica.make(.insert(.init(kind: .text, text: text, source: "Editor", deviceName: "Mac",
                                       fingerprint: id.uuidString)), clipID: id)
            if favorite { replica.make(.favorite(true), clipID: id) }
            return id
        }
        let converted = (0...QuickSearch.limit).map { insert("привет \($0)", favorite: true) }
        let literal = insert("GHBDTN", favorite: false)
        let records = (converted + [literal]).compactMap { replica.clips[$0] }
        func request(_ scope: QuickSearch.Scope) -> QuickSearch.Request {
            .init(term: "ghbdtn", scope: scope, rule: nil, available: true, revision: 1, indexGeneration: nil)
        }
        let exact = await QuickSearch.results(records, request: request(.all), entries: [:])
        XCTAssertNil(exact.variant)
        XCTAssertEqual(exact.rows.map(\.id), [literal])
        let scoped = await QuickSearch.results(records, request: request(.favorites), entries: [:])
        XCTAssertEqual(scoped.variant, "привет")
        XCTAssertEqual(scoped.rows.map(\.id), Array(converted.prefix(QuickSearch.limit)))
    }

    func testLayoutHonorsCompositeOCRFingerprintAndExplicitWordMode() async {
        var replica = Replica(device: "local")
        let composite = UUID(), scan = UUID()
        replica.make(.insert(.init(kind: .text, text: "Summary", source: "Notes", deviceName: "Mac",
                                   fingerprint: "summary", additionalItems: [
                                       ClipItem(representations: [:], text: "привет мир")
                                   ])), clipID: composite)
        replica.make(.insert(.init(kind: .image, text: "Scan", source: "Notes", deviceName: "Mac",
                                   fingerprint: "current")), clipID: scan)
        let records = [composite, scan].compactMap { replica.clips[$0] }
        var input = QuickSearch.Request(term: "ghbdtn vbh", scope: .all, rule: nil, available: true,
                                        revision: 1, indexGeneration: UUID())
        let stale = await QuickSearch.results(records, request: input, entries: [
            scan: .init(fingerprint: "old", text: input.term, formatVersion: 2)
        ])
        XCTAssertEqual(stale.rows.map(\.id), [composite])
        XCTAssertEqual(stale.variant, "привет мир")
        let literal = await QuickSearch.results(records, request: input, entries: [
            scan: .init(fingerprint: "current", text: input.term, formatVersion: 2)
        ])
        XCTAssertEqual(literal.rows.map(\.id), [scan])
        XCTAssertNil(literal.variant)
        input.allWords = true
        let words = await QuickSearch.results(records, request: input, entries: [:])
        XCTAssertTrue(words.rows.isEmpty)
        XCTAssertNil(words.variant)
    }

    func testOrderedResultsMatchFullPredicateAcrossFieldsAndUnicode() async {
        var replica = Replica(device: "local")
        @discardableResult
        func insert(_ text: String, kind: ClipKind = .text, data: [String: Data] = [:],
                    items: [ClipItem]? = nil) -> UUID {
            let id = UUID()
            replica.make(.insert(.init(kind: kind, text: text, source: "Editor", deviceName: "Mac",
                                       fingerprint: id.uuidString, representations: data, additionalItems: items)), clipID: id)
            return id
        }

        for text in ["Invoice", "in\u{ad}voice", "ＩＮＶＯＩＣＥ", "café", "CAFE\u{301}", "ёжик", "раи\u{306}он", "👩‍💻"] {
            insert(text)
        }
        let titled = insert("Report")
        replica.make(.title("Invoice"), clipID: titled)
        insert("Link", kind: .link, data: ["public.url": Data("https://invoice.example".utf8)])
        insert("Summary", data: ["public.utf8-plain-text": Data("invoice".utf8)])
        insert("Summary", items: [ClipItem(representations: [:], text: "invoice")])
        let scan = insert("Report", kind: .image)
        let stale = insert("Report", kind: .image)
        let records = replica.visible
        for query in ["invoice", "cafe", "ежик", "район", "👩‍💻", "in", "invoice report", "absent"] {
            let search = AppModel.TextSearch(query: query, recognized: [
                scan: .init(fingerprint: scan.uuidString, text: "INVOICE", formatVersion: 2),
                stale: .init(fingerprint: "old", text: "INVOICE", formatVersion: 2)
            ], ruleQuery: "editor", words: AppModel.TextSearch.wordTerms(query))
            let expected = records.filter(search.matches).map(\.id)
            let rows = await QuickSearch.results(records, matching: search)
            XCTAssertEqual(rows.map(\.id), expected, query)
        }
    }
}
