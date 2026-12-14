import Testing
@testable import SingularityCore

/// The palette's search row is always first for typed text that is not a URL.
@Suite struct PaletteRankingTests {
    @Test func searchComesFirstWithoutMatches() {
        #expect(PaletteRanking.placingSearch("search", among: [String]()) == ["search"])
    }

    @Test func searchComesFirstAmongManyMatches() {
        let matches = (1...30).map { "match\($0)" }
        let order = PaletteRanking.placingSearch("search", among: matches)
        #expect(order.first == "search")
        #expect(Array(order.dropFirst()) == matches)
    }

    @Test func urlInputKeepsTheOpenRowFirst() {
        // `.url` input never goes through placingSearch: the "Open" row is put first by the palette.
        if case .url = URLInput.classify("example.com", searchTemplate: "https://duckduckgo.com/?q=%s") {} else {
            Issue.record("example.com should classify as a URL")
        }
        if case .search = URLInput.classify("swift concurrency", searchTemplate: "https://duckduckgo.com/?q=%s") {} else {
            Issue.record("two words should classify as a search")
        }
    }
}
