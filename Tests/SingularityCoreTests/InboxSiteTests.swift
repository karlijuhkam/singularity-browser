import Foundation
import Testing
@testable import SingularityCore

/// The `site` entry: a favorite's web notification in the inbox (one per favorite, after every
/// agent entry, newest first; counted in the tray only).
@Suite struct InboxSiteTests {
    let space = UUID()
    let favorite = UUID()
    let t0 = Date(timeIntervalSince1970: 1_000)

    func notice(_ title: String, _ body: String, tag: String? = nil, id: Int? = 4) -> FavoriteNotice {
        var dict: [String: Any] = ["title": title, "body": body]
        if let tag { dict["tag"] = tag }
        if let id { dict["id"] = id }
        let data = try! JSONSerialization.data(withJSONObject: dict)
        return FavoriteNotice(json: String(decoding: data, as: UTF8.self))!
    }

    func facts(_ tabID: UUID, lookedAt: Bool = false, spaceID: UUID? = nil) -> TabFacts {
        TabFacts(tabID: tabID, spaceID: spaceID ?? space, foregroundProgram: nil, isLookedAt: lookedAt)
    }

    func siteNotice(_ entry: InboxEntry?) -> SiteNotice? {
        if case .site(let n) = entry?.kind { return n }
        return nil
    }

    @Test func firstNoticeMakesOneEntry() {
        var inbox = Inbox()
        let change = inbox.noteSite(notice("Hi", "there"), siteName: "slack.com", tab: facts(favorite), now: t0)
        guard case .added(let e) = change else { Issue.record("expected .added, got \(change)"); return }
        #expect(e.kind == .site(SiteNotice(title: "Hi", body: "there", count: 1, tag: nil, pageID: 4)))
        #expect(e.agent == "slack.com")
        #expect(e.tabID == favorite)
        #expect(e.spaceID == space)
        #expect(e.arrived == t0)
        #expect(inbox.count == 1)
        #expect(inbox.visible.isEmpty)
        #expect(inbox.siteEntries == [e])
        #expect(inbox.panelEntries == [e])
    }

    @Test func aSecondNoticeReplacesAndCounts() {
        var inbox = Inbox()
        guard case .added(let first) = inbox.noteSite(notice("Hi", "there"), siteName: "slack.com",
                                                      tab: facts(favorite), now: t0) else { Issue.record(); return }
        let later = t0.addingTimeInterval(10)
        let change = inbox.noteSite(notice("Ann", "lunch?", id: 5), siteName: "slack.com", tab: facts(favorite), now: later)
        guard case .added(let second) = change else { Issue.record("expected .added, got \(change)"); return }
        #expect(second.id == first.id)
        #expect(siteNotice(second) == SiteNotice(title: "Ann", body: "lunch?", count: 2, tag: nil, pageID: 5))
        #expect(second.arrived == later)
        #expect(inbox.siteEntries.count == 1)
        #expect(inbox.siteEntries.first == second)
        #expect(inbox.count == 1)
    }

    /// A coalesced write (`counting`) stands for that many notices; 0 means they all replaced the
    /// entry's tagged text.
    @Test func aCoalescedWriteCountsEveryNotice() {
        var inbox = Inbox()
        guard case .added(let first) = inbox.noteSite(notice("Hi", "there", tag: "t"), siteName: "slack.com",
                                                      tab: facts(favorite), now: t0, counting: 3) else { Issue.record(); return }
        #expect(siteNotice(first)?.count == 3)
        // The same tag, but standing for 5 notices that counted: it counts and moves up.
        let change = inbox.noteSite(notice("Last", "x", tag: "t", id: 9), siteName: "slack.com",
                                    tab: facts(favorite), now: t0.addingTimeInterval(1), counting: 5)
        guard case .added(let second) = change else { Issue.record("expected .added, got \(change)"); return }
        #expect(second.id == first.id)
        #expect(siteNotice(second) == SiteNotice(title: "Last", body: "x", count: 8, tag: "t", pageID: 9))
        // Standing for none that counted (all replaced the text): text only.
        let replace = inbox.noteSite(notice("Other", "y", tag: "t", id: 10), siteName: "slack.com",
                                     tab: facts(favorite), now: t0.addingTimeInterval(2), counting: 0)
        #expect(replace == .changed)
        #expect(siteNotice(inbox.siteEntries.first) == SiteNotice(title: "Other", body: "y", count: 8, tag: "t", pageID: 10))
        // A new entry never starts below 1.
        var empty = Inbox()
        _ = empty.noteSite(notice("A", "b"), siteName: "slack.com", tab: facts(favorite), now: t0, counting: 0)
        #expect(siteNotice(empty.siteEntries.first)?.count == 1)
    }

    @Test func sameTagReplacesWithoutCounting() {
        var inbox = Inbox()
        guard case .added(let first) = inbox.noteSite(notice("Hi", "there", tag: "t"), siteName: "slack.com",
                                                      tab: facts(favorite), now: t0) else { Issue.record(); return }
        let change = inbox.noteSite(notice("Hi again", "still there", tag: "t", id: 9), siteName: "slack.com",
                                    tab: facts(favorite), now: t0.addingTimeInterval(10))
        #expect(change == .changed)
        let entry = inbox.siteEntries.first
        #expect(inbox.siteEntries.count == 1)
        #expect(entry?.id == first.id)
        #expect(siteNotice(entry)?.count == 1)
        #expect(siteNotice(entry)?.title == "Hi again")
        #expect(siteNotice(entry)?.body == "still there")
        #expect(siteNotice(entry)?.pageID == 9)   // onclick fires for the notice the entry shows
        #expect(entry?.arrived == t0)
    }

    @Test func aDifferentTagCounts() {
        var inbox = Inbox()
        _ = inbox.noteSite(notice("Hi", "there", tag: "t"), siteName: "slack.com", tab: facts(favorite), now: t0)
        let change = inbox.noteSite(notice("Ho", "x", tag: "u"), siteName: "slack.com", tab: facts(favorite),
                                    now: t0.addingTimeInterval(1))
        guard case .added(let e) = change else { Issue.record("expected .added, got \(change)"); return }
        #expect(siteNotice(e)?.count == 2)
        #expect(siteNotice(e)?.tag == "u")
    }

    @Test func lookedAtMakesNothing() {
        var inbox = Inbox()
        let change = inbox.noteSite(notice("Hi", "there"), siteName: "slack.com",
                                    tab: facts(favorite, lookedAt: true), now: t0)
        #expect(change == .none)
        #expect(inbox.entries.isEmpty)
        #expect(inbox.count == 0)
    }

    @Test func siteEntriesComeLastNewestFirst() {
        var inbox = Inbox()
        let terminal = UUID(), siteA = UUID(), siteB = UUID()
        let doneRecord = StatusRecord(id: "", state: .done, kind: nil, app: "claude", message: "ok")
        // The done entry arrives last of all, yet stays above both site entries.
        _ = inbox.noteSite(notice("A", "1"), siteName: "a.com", tab: facts(siteA), now: t0.addingTimeInterval(1))
        _ = inbox.noteSite(notice("B", "2"), siteName: "b.com", tab: facts(siteB), now: t0.addingTimeInterval(2))
        _ = inbox.apply(.status([doneRecord]), tab: TabFacts(tabID: terminal, spaceID: space, foregroundProgram: "claude",
                                                             isLookedAt: false), agent: "Claude Code", now: t0.addingTimeInterval(5))
        #expect(inbox.panelEntries.map(\.tabID) == [terminal, siteB, siteA])
        _ = inbox.noteSite(notice("A", "3"), siteName: "a.com", tab: facts(siteA), now: t0.addingTimeInterval(6))
        #expect(inbox.panelEntries.map(\.tabID) == [terminal, siteA, siteB])
        #expect(inbox.siteEntries.map(\.tabID) == [siteA, siteB])
    }

    @Test func equalTimesPutTheLaterNoticeFirst() {
        var inbox = Inbox()
        let siteA = UUID(), siteB = UUID()
        _ = inbox.noteSite(notice("A", "1"), siteName: "a.com", tab: facts(siteA), now: t0)
        _ = inbox.noteSite(notice("B", "2"), siteName: "b.com", tab: facts(siteB), now: t0)
        #expect(inbox.siteEntries.map(\.tabID) == [siteB, siteA])
        _ = inbox.noteSite(notice("A", "3"), siteName: "a.com", tab: facts(siteA), now: t0)
        #expect(inbox.siteEntries.map(\.tabID) == [siteA, siteB])
    }

    @Test func siteCountsInTheTrayOnly() {
        var inbox = Inbox()
        let terminal = UUID()
        _ = inbox.noteSite(notice("Hi", "there"), siteName: "slack.com", tab: facts(favorite), now: t0)
        _ = inbox.apply(.notification(title: "", body: "Waiting"),
                        tab: TabFacts(tabID: terminal, spaceID: space, foregroundProgram: "claude", isLookedAt: false),
                        agent: "Claude Code", now: t0)
        #expect(inbox.count == 2)
        #expect(inbox.needsYouCount(spaceID: space) == 1)
        #expect(inbox.tabAttention[favorite] == nil)
        #expect(inbox.tabAttention[terminal] == .needsYou)
        #expect(inbox.visible.map(\.tabID) == [terminal])
    }

    @Test func goingToTheFavoriteRemovesIt() {
        var inbox = Inbox()
        _ = inbox.noteSite(notice("Hi", "there"), siteName: "slack.com", tab: facts(favorite), now: t0)
        #expect(inbox.wentToTerminal(favorite) == [])
        #expect(inbox.siteEntries.isEmpty)

        _ = inbox.noteSite(notice("Hi", "there"), siteName: "slack.com", tab: facts(favorite), now: t0)
        inbox.removeSite(tabID: favorite)
        #expect(inbox.siteEntries.isEmpty)

        _ = inbox.noteSite(notice("Hi", "there"), siteName: "slack.com", tab: facts(favorite), now: t0)
        #expect(inbox.tabClosed(favorite) == [])
        #expect(inbox.siteEntries.isEmpty)
        #expect(inbox.count == 0)
    }

    @Test func removeSiteLeavesOtherEntriesOfTheTab() {
        var inbox = Inbox()
        _ = inbox.noteSite(notice("Hi", "there"), siteName: "slack.com", tab: facts(favorite), now: t0)
        let approval = inbox.addApproval(InboxApproval(actor: "Agent", action: "click", detail: "x"),
                                         spaceID: space, tabID: favorite, deadline: t0.addingTimeInterval(60), now: t0)
        inbox.removeSite(tabID: favorite)
        #expect(inbox.entries == [approval])
    }

    @Test func bannerTextForASite() {
        var inbox = Inbox()
        _ = inbox.noteSite(notice("Hi", "there"), siteName: "slack.com", tab: facts(favorite), now: t0)
        let entry = inbox.siteEntries[0]
        let text = InboxNotificationText.make(entry, spaceName: "Work")
        #expect(text.title == "slack.com · Work")
        #expect(text.body == "Hi: there")

        var titleOnly = entry
        titleOnly.kind = .site(SiteNotice(title: "Hi", body: "", count: 1, tag: nil, pageID: nil))
        #expect(InboxNotificationText.make(titleOnly, spaceName: "Work").body == "Hi")

        var bodyOnly = entry
        bodyOnly.kind = .site(SiteNotice(title: "", body: "there", count: 1, tag: nil, pageID: nil))
        #expect(InboxNotificationText.make(bodyOnly, spaceName: "Work").body == "there")
    }
}
