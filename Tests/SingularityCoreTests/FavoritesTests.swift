import Foundation
import Testing
@testable import SingularityCore

@Suite struct FavoritesTests {
    func site(_ s: String) -> String? { Favorites.site(of: URL(string: s)) }

    @Test func siteRules() {
        #expect(site("https://app.slack.com/client/T1") == "slack.com")
        #expect(site("https://WWW.Slack.com.") == "slack.com")
        #expect(site("https://news.bbc.co.uk") == "bbc.co.uk")
        #expect(site("https://me.github.io/x") == "me.github.io")
        #expect(site("https://github.io") == nil)
        #expect(site("http://127.0.0.1:8123/") == "127.0.0.1")
        #expect(site("http://localhost:3000") == "localhost")
        #expect(site("https://[::1]/") == "::1")
        #expect(site("file:///tmp/a.html") == nil)
        #expect(site("about:blank") == nil)
        #expect(site("singularity-note://x") == nil)
        #expect(Favorites.site(of: nil) == nil)
    }

    @Test func onSiteRules() {
        #expect(Favorites.isOnSite(scheme: "https", host: "app.slack.com", site: "slack.com"))
        #expect(Favorites.isOnSite(scheme: "https", host: "slack.com", site: "slack.com"))
        #expect(!Favorites.isOnSite(scheme: "https", host: "evilslack.com", site: "slack.com"))
        #expect(!Favorites.isOnSite(scheme: "https", host: "slack.com.evil.io", site: "slack.com"))
        #expect(!Favorites.isOnSite(scheme: "http", host: "app.slack.com", site: "slack.com"))
        #expect(Favorites.isOnSite(scheme: "http", host: "127.0.0.1", site: "127.0.0.1"))
        #expect(Favorites.isOnSite(scheme: "http", host: "localhost", site: "localhost"))
        // IPv6 with or without brackets, and a trailing dot, agree (the page's script strips them the same way).
        #expect(Favorites.isOnSite(scheme: "http", host: "[::1]", site: "::1"))
        #expect(Favorites.isOnSite(scheme: "http", host: "::1", site: "[::1]"))
        #expect(Favorites.isOnSite(scheme: "https", host: "Slack.com.", site: "slack.com"))
        #expect(!Favorites.isOnSite(scheme: "http", host: "[::2]", site: "::1"))
    }

    @Test func siteNameIsTheHost() {
        #expect(Favorites.siteName(host: "www.slack.com") == "slack.com")
        #expect(Favorites.siteName(host: "app.slack.com") == "app.slack.com")
        #expect(Favorites.siteName(host: nil) == "")
        #expect(Favorites.siteName(host: "a\u{202E}b.com") == "ab.com")
    }

    @Test func titleCountPatterns() {
        #expect(Favorites.titleCount("(3) Slack") == .count(3))
        #expect(Favorites.titleCount("Slack (12)") == .count(12))
        #expect(Favorites.titleCount("(99+) Slack") == .count(99))
        #expect(Favorites.titleCount("* Slack") == .dot)
        #expect(Favorites.titleCount("• Slack") == .dot)
        for t in ["Slack", "Report (2024)", "Inbox (3) - me@x.com", "(0) Slack", "(3)"] {
            #expect(Favorites.titleCount(t) == nil, "\(t)")
        }
    }

    @Test func badgePrefersTheTitle() {
        #expect(Favorites.badge(title: "(3) Slack", unseen: 5) == .count(3))
        #expect(Favorites.badge(title: "Slack", unseen: 5) == .count(5))
        #expect(Favorites.badge(title: "Slack", unseen: 0) == nil)
        #expect(Favorites.badge(title: "* Slack", unseen: 2) == .dot)
        #expect(FavoriteBadge.count(140).text == "99+")
        #expect(FavoriteBadge.count(7).text == "7")
        #expect(FavoriteBadge.dot.text == nil)
    }

    @Test func noticeParsingCleansAndCuts() {
        let n = FavoriteNotice(json: #"{"title":"Hi","body":"there","tag":"t","id":4}"#)
        #expect(n?.title == "Hi")
        #expect(n?.body == "there")
        #expect(n?.tag == "t")
        #expect(n?.pageID == 4)
        let long = FavoriteNotice(json: #"{"title":"\#(String(repeating: "a", count: 300))","body":"\#(String(repeating: "b", count: 900))"}"#)
        #expect(long?.title.count == 120)
        #expect(long?.title.hasSuffix("…") == true)
        #expect(long?.body.count == 500)
        #expect(FavoriteNotice(json: #"{"title":"‮x"}"#)?.title == "x")
        for bad in [#"{"title":"","body":""}"#, "[]", #""x""#, "nope",
                    #"{"title":"\#(String(repeating: "a", count: 16_001))"}"#] {
            #expect(FavoriteNotice(json: bad) == nil)
        }
        // Size is bytes, not characters: 20 000 combining marks count as one character.
        let marks = "a" + String(repeating: "\u{0301}", count: 20_000)
        #expect(marks.count == 1)
        #expect(FavoriteNotice(json: #"{"title":"\#(marks)"}"#) == nil)
        #expect(FavoriteNotice(json: #"{"title":"a","id":-1}"#)?.pageID == nil)
        #expect(FavoriteNotice(json: #"{"title":"a","id":"4"}"#)?.pageID == nil)
        #expect(FavoriteNotice(json: #"{"title":"a"}"#)?.tag == nil)
    }

    @Test func limiterHoldsOneEvery5sAnd30AnHour() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let a = UUID(), b = UUID()
        func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
        var l = FavoriteBannerLimiter()
        let first = l.allows(a, now: at(0)), tooSoon = l.allows(a, now: at(4.9)), second = l.allows(a, now: at(5))
        #expect(first && !tooSoon && second)
        var l2 = FavoriteBannerLimiter()
        var thirty = [Bool]()
        for i in 0..<30 { thirty.append(l2.allows(a, now: at(Double(i) * 5))) }
        #expect(thirty.allSatisfy { $0 })
        let thirtyFirst = l2.allows(a, now: at(150))
        let afterAnHour = l2.allows(a, now: at(3600))
        let otherTab = l2.allows(b, now: at(150))
        #expect(!thirtyFirst)
        #expect(afterAnHour)
        #expect(otherTab)
    }

    @Test func crashReloadDelayRules() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(Favorites.crashReloadDelay(lastReload: nil, now: now) == 0)
        #expect(Favorites.crashReloadDelay(lastReload: now.addingTimeInterval(-61), now: now) == 0)
        #expect(Favorites.crashReloadDelay(lastReload: now.addingTimeInterval(-10), now: now) == 50)
    }

    @Test func loadRetryBacksOffToFiveMinutes() {
        let delays = (0..<8).map { Favorites.loadRetryDelay(attempt: $0) }
        #expect(delays == [30, 60, 120, 240, 300, 300, 300, 300])
        #expect(Favorites.loadRetryDelay(attempt: 1_000) == 300)
    }

    @Test func loadsAtLaunchRules() {
        #expect(Favorites.loadsAtLaunch(environment: [:]))
        #expect(!Favorites.loadsAtLaunch(environment: ["SINGULARITY_HOME": "/tmp/x"]))
        #expect(Favorites.loadsAtLaunch(environment: ["SINGULARITY_HOME": "/tmp/x", "SINGULARITY_LOAD_FAVORITES": "1"]))
    }
}
