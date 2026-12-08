import AppKit
import Foundation
import Testing
import WebKit
@testable import Singularity
import SingularityCore

extension AppTests {
/// Making, removing, closing and loading favorites (favorites plan, Task 5). A real `AppState`
/// on a temporary root; pages from `TitleFixtureServer`; no shell, no window.
@MainActor
@Suite(.serialized) struct FavoriteStateTests {
    struct Fixture {
        let root: URL
        let server: TitleFixtureServer
        let state: AppState
        let workID: UUID
        let otherID: UUID
        let tabs: [UUID]      // five web tabs in Work, the first selected
        let terminal: UUID
        let folderID: UUID
        let inFolder: UUID    // a web tab in the folder "Alpha"
        let otherTab: UUID    // a web tab in Space "Other"
        @MainActor var work: Space { state.space(workID)! }
    }

    func make(topicsEnabled: Bool = false) throws -> Fixture {
        MainRunLoopGuard.start
        let server = try TitleFixtureServer.start()
        let root = TestAppState.makeRoot()
        let store = SpaceStore(paths: Paths(root: root))
        var work = Space(name: "Work", slug: "work", colorHex: "#5E81F4", workingDirectory: "~")
        work.topicsEnabled = topicsEnabled
        let folder = Folder(name: "Alpha")
        work.folders = [folder]
        let tabs = (0..<5).map { BrowserTab.web(server.url("/titled?t=T\($0)"), title: "T\($0)") }
        for tab in tabs { work.append(tab) }
        let terminal = BrowserTab.terminal(workingDirectory: "~")
        work.append(terminal)
        let inFolder = BrowserTab.web(server.url("/titled?t=Folder"), title: "Folder")
        work.append(inFolder)
        work.moveTab(inFolder.id, to: .folder(folder.id))
        work.selectedTabID = tabs[0].id
        try store.save(work)
        var other = Space(name: "Other", slug: "other", colorHex: "#E5534B", workingDirectory: "~")
        let o1 = BrowserTab.web(server.url("/titled?t=Other"), title: "Other")
        other.append(o1)
        try store.save(other)
        try FileManager.default.createDirectory(at: root.appending(path: "threads"), withIntermediateDirectories: true)
        let state = TestAppState.make(root: root)
        state.terminalHandleOverride = { _ in nil }
        state.inbox.appIsActive = { false }
        state.inbox.windowIsKey = { false }
        state.askToCloseTerminals = { _, _ in Issue.record("asked unexpectedly"); return false }
        state.selectSpace(work.id)
        return Fixture(root: root, server: server, state: state, workID: work.id, otherID: other.id,
                       tabs: tabs.map(\.id), terminal: terminal.id, folderID: folder.id,
                       inFolder: inFolder.id, otherTab: o1.id)
    }

    func finish(_ f: Fixture) {
        TestAppState.shutDown(f.state)
        f.server.stop()
        try? FileManager.default.removeItem(at: f.root)
    }

    // MARK: - Making and removing

    @Test func addingRebuildsTheWebView() throws {
        let f = try make()
        defer { finish(f) }
        let id = f.tabs[1]
        let before = f.state.web.controller(for: f.work.tab(id)!, in: f.work)
        #expect(before.webView.configuration.preferences.inactiveSchedulingPolicy != .none)
        #expect(f.state.addFavorite(id))
        #expect(f.work.tab(id)?.isFavorite == true)
        let after = try #require(f.state.web.existingController(id))
        #expect(after !== before)
        #expect(after.webView.configuration.preferences.inactiveSchedulingPolicy == .none)
    }

    @Test func removingPinsAndRebuilds() throws {
        let f = try make()
        defer { finish(f) }
        let id = f.tabs[1]
        f.state.addFavorite(id)
        let favorite = try #require(f.state.web.existingController(id))
        f.state.removeFavorite(id)
        let tab = try #require(f.work.tab(id))
        #expect(!tab.isFavorite)
        #expect(tab.isPinned)
        let after = try #require(f.state.web.existingController(id))
        #expect(after !== favorite)
        #expect(after.webView.configuration.preferences.inactiveSchedulingPolicy != .none)
    }

    @Test func removingTheSelectedFavoriteKeepsItSelected() throws {
        let f = try make()
        defer { finish(f) }
        let id = f.tabs[0]
        f.state.addFavorite(id)
        #expect(f.work.selectedTabID == id)
        f.state.removeFavorite(id)
        #expect(f.work.selectedTabID == id)
    }

    @Test func favoritesCantBeClosed() throws {
        let f = try make()
        defer { finish(f) }
        let id = f.tabs[0] // selected
        f.state.addFavorite(id)
        let controller = try #require(f.state.web.existingController(id))
        f.state.closeTab(id)
        #expect(f.work.tab(id) != nil)
        #expect(f.state.web.existingController(id) === controller)
        f.state.closeTabCommand()
        #expect(f.work.tab(id) != nil)
        #expect(f.state.web.existingController(id) === controller)
        controller.webViewDidClose(controller.webView)
        #expect(f.work.tab(id) != nil)
        #expect(f.state.web.existingController(id) === controller)
        // An ordinary tab still closes.
        f.state.closeTab(f.tabs[2])
        #expect(f.work.tab(f.tabs[2]) == nil)
    }

    @Test func crashReloadLoadsTheStoredAddressWhenNothingCommitted() async throws {
        let f = try make()
        defer { finish(f) }
        let id = f.tabs[1]
        f.state.addFavorite(id)
        let controller = try #require(f.state.web.existingController(id))
        // Nothing has committed yet in this test's fresh web view (no run loop turn): no address.
        controller.webView.stopLoading()
        controller.webViewWebContentProcessDidTerminate(controller.webView)
        try await waitUntil("the stored address to load", limit: .seconds(10)) {
            controller.webView.url != nil || controller.webView.isLoading
        }
    }

    final class Delay { var seconds: TimeInterval = 0.05 }

    /// Offline at launch: the favorite's load fails onto the error page and is tried again with a
    /// backoff (shortened here) until a page loads; then the retries stop.
    @Test func aFailedLoadRetriesUntilAPageLoads() async throws {
        let f = try make()
        defer { finish(f) }
        let delay = Delay()
        f.state.favoriteLoadRetryDelay = { _ in delay.seconds }
        let id = f.tabs[1]
        f.state.mutateSpace(f.workID) { $0.updateTab(id) { $0.kind = .web(url: URL(string: "http://127.0.0.1:9/")!) } }
        #expect(f.state.addFavorite(id))
        let controller = try #require(f.state.web.existingController(id))
        try await waitUntil("two retries", limit: .seconds(15)) { controller.favoriteRetryLoads >= 2 }
        // The network is back: the next retry loads the stored address and the retries stop.
        delay.seconds = 0.3
        try await waitUntil("the error page, settled", limit: .seconds(15)) {
            controller.failedURL != nil && !controller.webView.isLoading
        }
        f.state.mutateSpace(f.workID) { $0.updateTab(id) { $0.kind = .web(url: f.server.url("/titled?t=Back")) } }
        try await waitUntil("the page", limit: .seconds(15)) {
            controller.webView.title == "Back" && !controller.webView.isLoading
        }
        let loads = controller.favoriteRetryLoads
        try await Task.sleep(for: .milliseconds(600))
        #expect(controller.favoriteRetryLoads == loads)
        #expect(controller.failedURL == nil)
    }

    /// Removed from Favorites while offline: nothing retries any more.
    @Test func removingAFavoriteStopsItsRetries() async throws {
        let f = try make()
        defer { finish(f) }
        f.state.favoriteLoadRetryDelay = { _ in 0.05 }
        let id = f.tabs[1]
        f.state.mutateSpace(f.workID) { $0.updateTab(id) { $0.kind = .web(url: URL(string: "http://127.0.0.1:9/")!) } }
        #expect(f.state.addFavorite(id))
        let old = try #require(f.state.web.existingController(id))
        try await waitUntil("a retry", limit: .seconds(15)) { old.favoriteRetryLoads >= 1 }
        f.state.removeFavorite(id, in: f.workID)
        let oldLoads = old.favoriteRetryLoads
        let new = f.state.web.existingController(id)
        #expect(new !== old)
        try await Task.sleep(for: .milliseconds(600))
        #expect(old.favoriteRetryLoads == oldLoads)
        #expect((new?.favoriteRetryLoads ?? 0) == 0)
    }

    // MARK: - Loading

    @Test func loadFavoritesLoadsEverySpace() throws {
        let f = try make()
        defer { finish(f) }
        f.state.addFavorite(f.tabs[1])
        f.state.mutateSpace(f.otherID) { $0.makeFavorite(f.otherTab) }
        // Drop the controllers as a fresh launch has none.
        f.state.web.removeControllers(for: [f.tabs[1], f.otherTab])
        let selection = f.state.selectedSpaceID
        let tab = f.work.selectedTabID
        #expect(f.state.web.existingController(f.tabs[1]) == nil)
        #expect(f.state.web.existingController(f.otherTab) == nil)
        f.state.loadFavorites()
        #expect(f.state.web.existingController(f.tabs[1]) != nil)
        #expect(f.state.web.existingController(f.otherTab) != nil)
        #expect(f.state.web.existingController(f.otherTab)?.webView.configuration.preferences.inactiveSchedulingPolicy == WKPreferences.InactiveSchedulingPolicy.none)
        #expect(f.state.selectedSpaceID == selection)
        #expect(f.work.selectedTabID == tab)
    }

    @Test func launchLoadsOnceAndHonoursTheTestHome() throws {
        let f = try make()
        defer { finish(f) }
        f.state.addFavorite(f.tabs[1])
        f.state.web.removeControllers(for: [f.tabs[1]])
        f.state.loadFavoritesAtLaunch(environment: ["SINGULARITY_HOME": "/x"])
        #expect(f.state.web.existingController(f.tabs[1]) == nil)
        // The flag is spent by the first call, even when it loaded nothing.
        f.state.loadFavoritesAtLaunch(environment: [:])
        #expect(f.state.web.existingController(f.tabs[1]) == nil)
    }

    @Test func launchLoadsWithoutATestHome() throws {
        let f = try make()
        defer { finish(f) }
        f.state.addFavorite(f.tabs[1])
        f.state.web.removeControllers(for: [f.tabs[1]])
        f.state.loadFavoritesAtLaunch(environment: [:])
        #expect(f.state.web.existingController(f.tabs[1]) != nil)
    }

    // MARK: - Dropping

    @Test func dropOnFavoritesRules() throws {
        let f = try make()
        defer { finish(f) }
        #expect(f.state.dropOnFavorites(.tab(f.tabs[1]), at: 0))
        #expect(f.state.dropOnFavorites(.tab(f.tabs[2]), at: 0))
        #expect(f.work.favorites.map(\.id) == [f.tabs[2], f.tabs[1]])
        // A favorite's own tile reorders.
        #expect(f.state.dropOnFavorites(.favorite(f.tabs[2]), at: 5))
        #expect(f.work.favorites.map(\.id) == [f.tabs[1], f.tabs[2]])
        let before = f.work
        #expect(!f.state.dropOnFavorites(.tab(f.terminal), at: 0))
        #expect(!f.state.dropOnFavorites(.split(groupID: UUID()), at: 0))
        #expect(!f.state.dropOnFavorites(.favorite(f.tabs[3]), at: 0)) // not a favorite
        #expect(f.work == before)
        // A 13th is refused.
        for _ in 0..<10 {
            let tab = BrowserTab.web(f.server.url("/titled?t=x"), title: "x")
            f.state.mutateSpace(f.workID) { $0.append(tab) }
            #expect(f.state.dropOnFavorites(.tab(tab.id), at: .max))
        }
        #expect(f.work.favorites.count == 12)
        let extra = f.tabs[3]
        #expect(!f.state.dropOnFavorites(.tab(extra), at: 0))
        #expect(f.work.tab(extra)?.isFavorite == false)
        #expect(f.work.favorites.count == 12)
    }

    // MARK: - Topics

    @Test func makingAFavoriteLeavesItsTopic() throws {
        let f = try make(topicsEnabled: true)
        defer { finish(f) }
        f.state.selectTab(f.inFolder)
        #expect(f.work.tab(f.inFolder)?.folderID == f.folderID)
        f.state.addFavorite(f.inFolder)
        let tab = try #require(f.work.tab(f.inFolder))
        #expect(tab.isFavorite)
        #expect(tab.folderID == nil)
        #expect(!f.state.showsClassicTopic(in: f.state.frontWindowID))
    }

    @Test func focusNamesAFavoriteWithoutMoveToTopic() throws {
        let f = try make(topicsEnabled: true)
        defer { finish(f) }
        f.state.addFavorite(f.tabs[1])
        f.state.setWindowMode(.topics, in: nil)
        f.state.showTab(f.tabs[1], in: f.workID)
        #expect(f.state.outsideTab(in: nil)?.id == f.tabs[1])
        f.state.moveOutsideTabIntoTopic(in: nil)
        let tab = try #require(f.work.tab(f.tabs[1]))
        #expect(tab.isFavorite)
        #expect(tab.folderID == nil)
    }

    // MARK: - Palette and ⌃⇥

    @Test func paletteListsFavoritesAndControlTabSkipsThem() throws {
        let f = try make()
        defer { finish(f) }
        f.state.addFavorite(f.tabs[1])
        let items = PaletteResults.items(for: "", mode: .newTab, state: f.state).map(\.id)
        #expect(items.contains("tab-\(f.tabs[1])"))
        // The list below the grid, in order; from its last tab ⌃⇥ wraps to its first.
        let listed = f.work.tabsInListOrder.map(\.id)
        #expect(!listed.contains(f.tabs[1]))
        f.state.selectTab(try #require(listed.last))
        f.state.selectAdjacentTab(1)
        #expect(f.work.selectedTabID == listed.first)
        f.state.selectAdjacentTab(-1)
        #expect(f.work.selectedTabID == listed.last)
    }

    @Test func paletteOffersNoCloseOrSplitForAFavorite() throws {
        let f = try make()
        defer { finish(f) }
        f.state.addFavorite(f.tabs[0]) // selected
        let titles = PaletteResults.items(for: "", mode: .newTab, state: f.state).map(\.title)
        for gone in ["Pin Current Tab", "Unpin Current Tab", "Close Current Tab", "Split Right with…", "Split Down with…"] {
            #expect(!titles.contains(gone), "\(gone)")
        }
        #expect(titles.contains("Reload Page"))
    }
}
}
