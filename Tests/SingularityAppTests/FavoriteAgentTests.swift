import AppKit
import Foundation
import MCP
import Testing
@testable import Singularity
import SingularityCore

extension AppTests {
/// What agents may do with a favorite (favorites plan, Task 9): they list it, read it, navigate
/// it and open its address, but never close it, and a refused close asks nobody. A real
/// `AppState` on a temporary root; pages from `TitleFixtureServer`; no shell, no window.
@MainActor
@Suite(.serialized) struct FavoriteAgentTests {
    struct Fixture {
        let root: URL
        let server: TitleFixtureServer
        let state: AppState
        let spaceID: UUID
        let favorite: UUID
        let ordinary: UUID
        @MainActor var space: Space { state.space(spaceID)! }
    }

    /// Space "Work" with agents on and `policy`: one ordinary web tab (selected) and one web tab
    /// that is then made a favorite.
    func make(policy: AgentPolicy) throws -> Fixture {
        MainRunLoopGuard.start
        let server = try TitleFixtureServer.start()
        let root = TestAppState.makeRoot()
        let store = SpaceStore(paths: Paths(root: root))
        var work = Space(name: "Work", slug: "work", colorHex: "#5E81F4", workingDirectory: "~",
                         agentsEnabled: true, agentPolicy: policy)
        let ordinary = BrowserTab.web(server.url("/titled?t=Ordinary"), title: "Ordinary")
        let favorite = BrowserTab.web(server.url("/titled?t=Favorite"), title: "Favorite")
        work.append(ordinary)
        work.append(favorite)
        work.selectedTabID = ordinary.id
        try store.save(work)
        try FileManager.default.createDirectory(at: root.appending(path: "threads"), withIntermediateDirectories: true)
        let state = TestAppState.make(root: root)
        state.terminalHandleOverride = { _ in nil } // terminal tabs start no shell
        state.inbox.appIsActive = { false }
        state.inbox.windowIsKey = { false }
        state.selectSpace(work.id)
        #expect(state.addFavorite(favorite.id))
        return Fixture(root: root, server: server, state: state, spaceID: work.id,
                       favorite: favorite.id, ordinary: ordinary.id)
    }

    func finish(_ f: Fixture) {
        TestAppState.shutDown(f.state)
        f.server.stop()
        try? FileManager.default.removeItem(at: f.root)
    }

    private func text(_ result: CallTool.Result) -> String {
        result.content.compactMap { content -> String? in
            if case .text(let text, _, _) = content { return text }
            return nil
        }.joined(separator: "\n")
    }

    @Test func listTabsNamesTheFavoritesSection() async throws {
        let f = try make(policy: .allowAll)
        defer { finish(f) }
        let toolbox = AgentToolbox(state: f.state)
        let list = await toolbox.call("work.list_tabs", arguments: [:], client: "test", caller: .outside)
        #expect(list.isError != true)
        let body = text(list)
        // The favorite is the first entry, and its section says so.
        // Keys come out sorted, so each entry reads kind, section, tab_id: the first section and
        // the first tab_id both belong to the first entry.
        let firstID = try #require(body.firstMatch(of: /"tab_id"\s*:\s*"([0-9a-f-]{36})"/)?.1)
        #expect(String(firstID) == f.favorite.uuidString.lowercased())
        let firstSection = try #require(body.firstMatch(of: /"section"\s*:\s*"([^"]*)"/)?.1)
        #expect(String(firstSection) == "favorites")
    }

    @Test func closeRefusesAFavoriteWithoutAsking() async throws {
        let f = try make(policy: .ask)
        defer { finish(f) }
        let toolbox = AgentToolbox(state: f.state)
        let result = await toolbox.call("work.close",
                                        arguments: ["tab_id": .string(f.favorite.uuidString.lowercased())],
                                        client: "test", caller: .outside)
        #expect(result.isError == true)
        #expect(text(result) == "Favorites can't be closed by an agent.")
        #expect(f.state.inbox.inbox.entries.isEmpty) // the refusal comes before the owner is asked
        #expect(f.space.tab(f.favorite) != nil)
        #expect(f.space.tab(f.favorite)?.isFavorite == true)
    }

    @Test func agentsUseAFavoriteLikeAnyTab() async throws {
        let f = try make(policy: .allowAll)
        defer { finish(f) }
        let toolbox = AgentToolbox(state: f.state)
        let id = Value.string(f.favorite.uuidString.lowercased())

        let page = await toolbox.call("work.read_page", arguments: ["tab_id": id], client: "test", caller: .outside)
        #expect(page.isError != true, "\(text(page))")

        let target = f.server.url("/titled?t=Moved").absoluteString
        let moved = await toolbox.call("work.navigate", arguments: ["tab_id": id, "url": .string(target)],
                                       client: "test", caller: .outside)
        #expect(moved.isError != true, "\(text(moved))")
        #expect(f.space.tab(f.favorite)?.isFavorite == true)
    }

    @Test func openMakesAnOrdinaryTab() async throws {
        let f = try make(policy: .allowAll)
        defer { finish(f) }
        let toolbox = AgentToolbox(state: f.state)
        let address = f.server.url("/titled?t=Favorite").absoluteString
        let opened = await toolbox.call("work.open", arguments: ["url": .string(address)], client: "test", caller: .outside)
        #expect(opened.isError != true, "\(text(opened))")
        let newID = try #require(text(opened).firstMatch(of: /tab_id ([0-9a-f-]{36})/)?.1)
        let tab = try #require(f.space.tab(UUID(uuidString: String(newID))!))
        #expect(tab.isFavorite == false)
        #expect(f.space.tab(f.favorite)?.isFavorite == true)
    }
}
}
