import AppKit
import Foundation
import Testing
import WebKit
@testable import Singularity
import SingularityCore

extension AppTests {
/// A favorite's notices as inbox entries, banners and the number on its tile (favorites plan,
/// Task 7). A real `AppState` with a fake notification backend; notices come through
/// `favoriteNotified` (or, once, through the page itself). No window is ever key.
@MainActor
@Suite(.serialized) struct FavoriteInboxTests {
    final class Clock { var now = Date(timeIntervalSince1970: 1_800_000_000) }

    struct Fixture {
        let root: URL
        let server: TitleFixtureServer
        let state: AppState
        let notifier: InboxNotifier
        let backend: InboxNotifierTests.FakeBackend
        let clock: Clock
        let workID: UUID
        let otherID: UUID
        let favoriteID: UUID
        let plainID: UUID
    }

    /// "Work" holds a favorite and a plain tab; the front Space is "Other", so a notice is never
    /// from the tab on screen unless a test selects it.
    func make(allowBanners: Bool = true) throws -> Fixture {
        MainRunLoopGuard.start
        let server = try TitleFixtureServer.start()
        let root = TestAppState.makeRoot()
        let store = SpaceStore(paths: Paths(root: root))
        var work = Space(name: "Work", slug: "work", colorHex: "#5E81F4", workingDirectory: "~")
        let fav = BrowserTab.web(server.url("/titled?t=Fav"), title: "Fav")
        let plain = BrowserTab.web(server.url("/titled?t=Plain"), title: "Plain")
        work.append(fav)
        work.append(plain)
        work.selectedTabID = plain.id
        try store.save(work)
        let other = Space(name: "Other", slug: "other", colorHex: "#E5534B", workingDirectory: "~")
        try store.save(other)
        try FileManager.default.createDirectory(at: root.appending(path: "threads"), withIntermediateDirectories: true)
        let state = TestAppState.make(root: root)
        state.terminalHandleOverride = { _ in nil }
        let backend = InboxNotifierTests.FakeBackend()
        backend.status = allowBanners ? .allowed : .notDetermined
        let notifier = InboxNotifier(onOpen: { [weak state] id in state?.inbox.bannerClicked(identifier: id) },
                                     backend: backend)
        state.installNotifier(notifier)
        let clock = Clock()
        state.inbox.now = { clock.now }
        state.inbox.appIsActive = { false }
        state.inbox.windowIsKey = { false }
        state.selectSpace(work.id)
        #expect(state.addFavorite(fav.id))
        state.loadFavorites()
        state.selectSpace(other.id)
        return Fixture(root: root, server: server, state: state, notifier: notifier, backend: backend, clock: clock,
                       workID: work.id, otherID: other.id, favoriteID: fav.id, plainID: plain.id)
    }

    /// An off-screen parent for the inbox panel, so "the panel opened" can be seen. Never key.
    func panelWindow(_ f: Fixture) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 900, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        f.state.inbox.panelController.parentWindow = { window }
        return window
    }

    func finish(_ f: Fixture) {
        TestAppState.shutDown(f.state)
        f.server.stop()
        try? FileManager.default.removeItem(at: f.root)
    }

    func notice(_ f: Fixture, _ title: String = "Hi", body: String = "there", tag: String? = nil,
                tab: UUID? = nil) {
        let tagPart = tag.map { #","tag":"\#($0)""# } ?? ""
        let n = FavoriteNotice(json: #"{"title":"\#(title)","body":"\#(body)"\#(tagPart)}"#)!
        f.state.favoriteNotified(tabID: tab ?? f.favoriteID, spaceID: f.workID, notice: n, host: "app.slack.com")
    }

    func panelEntries(_ f: Fixture) -> [InboxEntry] { f.state.inbox.inbox.panelEntries }

    @Test func aNoticeMakesEntryBannerAndNumber() async throws {
        let f = try make()
        defer { finish(f) }
        notice(f, "Hi", body: "there")
        await f.notifier.settle()
        let entries = panelEntries(f)
        #expect(entries.count == 1)
        #expect(f.backend.posted.count == 1)
        #expect(f.backend.posted[0].title == "app.slack.com · Work")
        #expect(f.backend.posted[0].body == "Hi: there")
        #expect(f.backend.posted[0].id == entries[0].id.uuidString)
        #expect(f.state.inbox.favoriteUnseen[f.favoriteID] == 1)
        #expect(f.backend.badges.last == .some(nil))
        #expect(f.state.inbox.inbox.needsYouCount(spaceID: f.workID) == 0)
        #expect(f.state.inbox.inbox.count == 1)
        // An unrelated later change of the list must not withdraw the site banner.
        f.state.inbox.terminalSignal(.bell, tabID: UUID(), spaceID: f.otherID, foregroundProgram: "claude")
        await f.notifier.settle()
        #expect(f.backend.removed.isEmpty)
        #expect(f.backend.delivered.contains(entries[0].id.uuidString))
    }

    @Test func bannersFollowTheLimit() async throws {
        let f = try make()
        defer { finish(f) }
        notice(f)
        f.clock.now += 1
        notice(f, "Again")
        await f.notifier.settle()
        #expect(f.backend.posted.count == 1)
        let entries = panelEntries(f)
        #expect(entries.count == 1)
        guard case .site(let shown) = entries[0].kind else { Issue.record("not a site entry"); return }
        #expect(shown.count == 2)
        #expect(f.state.inbox.favoriteUnseen[f.favoriteID] == 2)
        f.clock.now += 6
        notice(f, "Third")
        await f.notifier.settle()
        #expect(f.backend.posted.count == 2)
        #expect(f.backend.posted[1].id == f.backend.posted[0].id)
    }

    /// Captures the inbox's delayed site writes so a test runs them by hand.
    final class Scheduled {
        var works: [(delay: TimeInterval, work: @MainActor () -> Void)] = []
    }

    func captureWrites(_ f: Fixture) -> (Scheduled, () -> Int) {
        let scheduled = Scheduled()
        f.state.inbox.scheduleSiteWrite = { delay, work in scheduled.works.append((delay, work)) }
        final class Counter { var n = 0 }
        let counter = Counter()
        let previous = f.state.inbox.onChange
        f.state.inbox.onChange = { counter.n += 1; previous() }
        return (scheduled, { counter.n })
    }

    func shown(_ f: Fixture) -> SiteNotice? {
        if case .site(let n) = f.state.inbox.inbox.siteEntries.first?.kind { return n }
        return nil
    }

    /// A page notifying in a loop: the number counts every notice, but the list is written at most
    /// once per 250 ms per favorite (one write now, one trailing write with the latest text).
    @Test func aBurstIsWrittenAtMostEvery250ms() async throws {
        let f = try make()
        defer { finish(f) }
        let (scheduled, writes) = captureWrites(f)
        for i in 0..<50 {
            notice(f, "n\(i)")
            f.clock.now += 0.002
        }
        #expect(f.state.inbox.favoriteUnseen[f.favoriteID] == 50)
        #expect(writes() == 1)
        #expect(shown(f)?.title == "n0" && shown(f)?.count == 1)
        #expect(scheduled.works.count == 1)
        // Due 250 ms after the first write; the second notice came 2 ms after it.
        #expect(abs((scheduled.works.first?.delay ?? 0) - 0.248) < 0.0001)
        scheduled.works.first?.work()
        #expect(writes() == 2)
        #expect(shown(f)?.title == "n49" && shown(f)?.count == 50)
        await f.notifier.settle()
        #expect(f.backend.posted.count == 1)
        // A quiet favorite is written at once again.
        f.clock.now += 1
        notice(f, "late")
        #expect(writes() == 3 && scheduled.works.count == 1)
        #expect(shown(f)?.title == "late" && shown(f)?.count == 51)
        #expect(f.state.inbox.favoriteUnseen[f.favoriteID] == 51)
    }

    /// Going to the favorite drops what waits to be written: the trailing write makes nothing.
    @Test func goingThereDropsTheWaitingWrite() async throws {
        let f = try make()
        defer { finish(f) }
        let (scheduled, _) = captureWrites(f)
        notice(f, "a")
        notice(f, "b")
        #expect(scheduled.works.count == 1)
        f.state.selectSpace(f.workID)
        f.state.selectTab(f.favoriteID)
        #expect(panelEntries(f).isEmpty)
        scheduled.works.first?.work()
        #expect(panelEntries(f).isEmpty)
        #expect((f.state.inbox.favoriteUnseen[f.favoriteID] ?? 0) == 0)
    }

    @Test func siteBannersNeverAsk() async throws {
        let f = try make(allowBanners: false)
        defer { finish(f) }
        notice(f)
        await f.notifier.settle()
        #expect(panelEntries(f).count == 1)
        #expect(f.backend.authorisationRequests == 0 && f.backend.posted.isEmpty)
        f.backend.status = .allowed
        f.clock.now += 10
        notice(f, "Later")
        await f.notifier.settle()
        #expect(f.backend.posted.count == 1)
    }

    @Test func lookedAtMakesNothing() async throws {
        let f = try make()
        defer { finish(f) }
        f.state.selectSpace(f.workID)
        f.state.selectTab(f.favoriteID)
        f.state.inbox.appIsActive = { true }
        f.state.inbox.windowIsKey = { true }
        notice(f)
        await f.notifier.settle()
        #expect(panelEntries(f).isEmpty && f.backend.posted.isEmpty)
        #expect(f.state.inbox.favoriteUnseen[f.favoriteID] == nil)
    }

    @Test func selectingClearsEntryAndNumber() async throws {
        let f = try make()
        defer { finish(f) }
        notice(f)
        await f.notifier.settle()
        let id = panelEntries(f)[0].id.uuidString
        f.state.selectSpace(f.workID)
        f.state.selectTab(f.favoriteID)
        await f.notifier.settle()
        #expect(panelEntries(f).isEmpty)
        #expect(f.backend.removed == [id])
        #expect((f.state.inbox.favoriteUnseen[f.favoriteID] ?? 0) == 0)
    }

    /// The favorite is already selected, notices came while the app was in the background; a click
    /// in its page counts as going there.
    @Test func clickInTheSelectedFavoriteClearsEntryAndNumber() async throws {
        let f = try make()
        defer { finish(f) }
        f.state.selectSpace(f.workID)
        f.state.selectTab(f.favoriteID)
        notice(f)
        await f.notifier.settle()
        #expect(panelEntries(f).count == 1)
        #expect(f.state.inbox.favoriteUnseen[f.favoriteID] == 1)
        f.state.focusPane(f.favoriteID)
        await f.notifier.settle()
        #expect(panelEntries(f).isEmpty)
        #expect((f.state.inbox.favoriteUnseen[f.favoriteID] ?? 0) == 0)
    }

    @Test func goAndBannerClickShowTheFavorite() async throws {
        let f = try make()
        defer { finish(f) }
        let wv = try #require(f.state.web.existingController(f.favoriteID)).webView
        try await waitUntil("the page", limit: .seconds(10)) { wv.title == "Fav" && !wv.isLoading }
        let js = { (script: String) async throws -> Any? in
            try await wv.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        }
        // First the real way: the page raises it, with an onclick that renames the page.
        _ = try await js(#"window.n = new Notification("x", {body: "y"}); window.n.onclick = () => { document.title = "clicked" }; return 1"#)
        try await waitUntil("the entry") { !panelEntries(f).isEmpty }
        let entry = panelEntries(f)[0]
        f.state.inbox.goTo(entry)
        #expect(f.state.selectedSpaceID == f.workID && f.state.selectedSpace?.selectedTabID == f.favoriteID)
        #expect(panelEntries(f).isEmpty && (f.state.inbox.favoriteUnseen[f.favoriteID] ?? 0) == 0)
        try await waitUntil("onclick") { wv.title == "clicked" }

        // Then a banner click, from another Space.
        f.state.selectSpace(f.otherID)
        f.clock.now += 10
        notice(f)
        let second = panelEntries(f)[0]
        f.notifier.opened(identifier: second.id.uuidString)
        #expect(f.state.selectedSpaceID == f.workID && f.state.selectedSpace?.selectedTabID == f.favoriteID)
        #expect(panelEntries(f).isEmpty && (f.state.inbox.favoriteUnseen[f.favoriteID] ?? 0) == 0)
    }

    @Test func twoFavoritesKeepOneEntryEachNewestFirst() async throws {
        let f = try make()
        defer { finish(f) }
        f.state.selectSpace(f.workID)
        #expect(f.state.addFavorite(f.plainID))
        f.state.selectSpace(f.otherID)
        notice(f, "A1", tab: f.favoriteID)
        f.clock.now += 1
        notice(f, "B1", tab: f.plainID)
        f.clock.now += 1
        notice(f, "A2", tab: f.favoriteID)
        let sites = f.state.inbox.inbox.siteEntries
        #expect(sites.count == 2)
        #expect(sites.map(\.tabID) == [f.favoriteID, f.plainID])
    }

    /// The panel draws a favorite's card with the favorite's icon (`TabIcon`, which reads the app
    /// state from the environment). The panel's own hosting view must hand that state down, or
    /// opening the inbox with a Slack notice in it stopped the whole app (0.27.0, 0.27.1).
    @Test func thePanelDrawsAFavoritesCard() async throws {
        let f = try make()
        defer { finish(f) }
        let window = panelWindow(f)
        defer { window.orderOut(nil) }
        notice(f)
        f.state.inbox.showPanel(takingFocus: false)
        defer { f.state.inbox.closePanel() }
        let panel = try #require(f.state.inbox.panelController.panel)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.contentView?.display()
        try await Task.sleep(for: .milliseconds(300))
        #expect(panel.isVisible)
    }

    @Test func siteNoticesDontLockAnswers() async throws {
        let f = try make()
        defer { finish(f) }
        f.state.inbox.terminalSignal(.bell, tabID: UUID(), spaceID: f.otherID, foregroundProgram: "claude")
        #expect(f.state.inbox.inbox.visible.count == 1)
        let before = f.state.inbox.answersUnlockAt
        for i in 0..<3 {
            f.clock.now += 10
            notice(f, "n\(i)")
        }
        #expect(f.state.inbox.answersUnlockAt == before)
    }

    @Test func favoriteBadgeFollowsTitleAndUnseen() async throws {
        let f = try make()
        defer { finish(f) }
        #expect(f.state.favoriteBadge(f.favoriteID) == nil)
        notice(f)
        #expect(f.state.favoriteBadge(f.favoriteID) == .count(1))
        f.state.selectSpace(f.workID)
        f.state.selectTab(f.favoriteID)
        #expect(f.state.favoriteBadge(f.favoriteID) == nil)
        f.state.mutateSpace(f.workID) { $0.updateTab(f.favoriteID) { $0.title = "(3) Slack" } }
        #expect(f.state.favoriteBadge(f.favoriteID) == .count(3))
        f.state.selectSpace(f.otherID)
        notice(f)
        #expect(f.state.favoriteBadge(f.favoriteID) == .count(3))
    }

    @Test func dismissKeepsTheNumber() async throws {
        let f = try make()
        defer { finish(f) }
        notice(f)
        let entry = panelEntries(f)[0]
        f.state.inbox.dismiss(entry.id)
        #expect(panelEntries(f).isEmpty)
        #expect(f.state.inbox.favoriteUnseen[f.favoriteID] == 1)
        #expect(f.state.favoriteBadge(f.favoriteID) == .count(1))
        f.state.selectSpace(f.workID)
        f.state.selectTab(f.favoriteID)
        #expect(f.state.favoriteBadge(f.favoriteID) == nil)
    }

    @Test func removingAFavoriteDropsItsEntryAndBanner() async throws {
        let f = try make()
        defer { finish(f) }
        notice(f)
        await f.notifier.settle()
        let id = panelEntries(f)[0].id.uuidString
        f.state.selectSpace(f.workID)
        f.state.selectTab(f.plainID)
        f.state.removeFavorite(f.favoriteID)
        await f.notifier.settle()
        #expect(panelEntries(f).isEmpty && f.backend.removed.contains(id))
        #expect(f.state.inbox.favoriteUnseen[f.favoriteID] == nil)
        // A late click on that banner opens the panel and selects nothing.
        let window = panelWindow(f)
        defer { f.state.inbox.closePanel(); window.close() }
        let selected = f.state.selectedSpace?.selectedTabID
        f.notifier.opened(identifier: id)
        #expect(f.state.selectedSpace?.selectedTabID == selected)
        #expect(f.state.inbox.isPanelShown)
    }

    @Test func deletingTheSpaceDropsItsEntryAndBanner() async throws {
        let f = try make()
        defer { finish(f) }
        notice(f)
        await f.notifier.settle()
        let id = panelEntries(f)[0].id.uuidString
        let window = panelWindow(f)
        defer { f.state.inbox.closePanel(); window.close() }
        f.state.deleteSpace(f.workID)
        await f.notifier.settle()
        #expect(panelEntries(f).isEmpty && f.backend.removed.contains(id))
        f.notifier.opened(identifier: id)
        #expect(f.state.inbox.isPanelShown)
    }
}
}
