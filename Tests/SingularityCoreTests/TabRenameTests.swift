import Foundation
import Testing
@testable import SingularityCore

/// A tab's own name (`customTitle`) and the strip's drag mapping (`TopicRules.stripMove`).
@Suite struct TabRenameTests {
    private let url = URL(string: "https://a.test")!

    @Test func customTitleRoundTrips() throws {
        var tab = BrowserTab.web(url, title: "Page")
        tab.rename(to: "  My name ")
        #expect(tab.customTitle == "My name")
        let back = try JSONDecoder().decode(BrowserTab.self, from: JSONEncoder().encode(tab))
        #expect(back.customTitle == "My name")
        #expect(back.title == "Page")
    }

    @Test func fileWithoutTheFieldStillLoads() throws {
        let json = #"{"id":"AAAAAAAA-0000-0000-0000-000000000001","kind":{"web":{"url":"https://a.test"}},"title":"Old","isPinned":false}"#
        let tab = try JSONDecoder().decode(BrowserTab.self, from: Data(json.utf8))
        #expect(tab.customTitle == nil)
        #expect(tab.displayTitle == "Old")
        // An empty stored value reads as none.
        let empty = json.replacingOccurrences(of: #""isPinned":false"#, with: #""isPinned":false,"customTitle":"  ""#)
        #expect(try JSONDecoder().decode(BrowserTab.self, from: Data(empty.utf8)).customTitle == nil)
    }

    @Test func displayTitlePrecedence() {
        var tab = BrowserTab.web(url)
        #expect(tab.displayTitle == "a.test")          // host
        tab.title = "Page"
        #expect(tab.displayTitle == "Page")            // page title
        tab.rename(to: "Mine")
        #expect(tab.displayTitle == "Mine")            // own name wins
        tab.title = "Another page"                     // a page load writes `title` only
        #expect(tab.displayTitle == "Mine")
        var terminal = BrowserTab.terminal(workingDirectory: "~")
        terminal.title = "zsh"
        terminal.rename(to: "Server")
        #expect(terminal.displayTitle == "Server")
    }

    @Test func emptyRenameRestoresPageTitle() {
        var tab = BrowserTab.web(url, title: "Page")
        tab.rename(to: "Mine")
        tab.rename(to: "   ")
        #expect(tab.customTitle == nil)
        #expect(tab.displayTitle == "Page")
    }

    // MARK: - Strip reorder

    private struct World {
        var space: Space
        var folder: Folder
        var ids: [UUID]
    }

    /// A topic folder holding tabs a, b, c (in this order) and a one-off page.
    private func world() -> World {
        let folder = Folder(name: "Topic")
        var tabs = ["a", "b", "c"].map { BrowserTab(kind: .web(url: url), title: $0, folderID: folder.id) }
        var oneOff = BrowserTab(kind: .web(url: url), title: "one", folderID: folder.id)
        oneOff.isOneOff = true
        tabs.append(oneOff)
        let space = Space(name: "W", slug: "w", colorHex: "#000000", folders: [folder], tabs: tabs)
        return World(space: space, folder: folder, ids: tabs.map(\.id))
    }

    private func items(_ w: World) -> [TopicItem] {
        TopicRules.strip(folderID: w.folder.id, space: w.space, board: [:])
    }

    private func order(_ space: Space, _ folder: Folder) -> [String] {
        space.sidebarItems(in: .folder(folder.id)).compactMap { item in
            if case .tab(let id) = item { return space.tab(id)?.title }
            return nil
        }
    }

    @Test func dropInFrontOfAPillMapsToItsRow() throws {
        var w = world()
        let (a, _, c) = (w.ids[0], w.ids[1], w.ids[2])
        // c dropped in front of a: row 0 of the topic's folder.
        let move = try #require(TopicRules.stripMove(c, before: a, items: items(w), topicFolder: w.folder.id, space: w.space))
        #expect(move.section == .folder(w.folder.id))
        #expect(move.row == 0)
        w.space.moveTab(c, to: move.section, atRow: move.row)
        #expect(order(w.space, w.folder) == ["c", "a", "b", "one"])
        #expect(items(w).map(\.tabID).prefix(3) == [c, a, w.ids[1]])
    }

    @Test func movingRightCountsTheRowBeforeTheMove() throws {
        var w = world()
        let (a, b, c) = (w.ids[0], w.ids[1], w.ids[2])
        // a dropped in front of c: it ends up between b and c.
        let move = try #require(TopicRules.stripMove(a, before: c, items: items(w), topicFolder: w.folder.id, space: w.space))
        #expect(move.row == 2)
        w.space.moveTab(a, to: move.section, atRow: move.row)
        #expect(order(w.space, w.folder).prefix(3) == ["b", "a", "c"])
        #expect(items(w).map(\.tabID).prefix(3) == [b, a, c])
    }

    @Test func dropAfterTheLastKeptPillGoesToTheEndButBeforeOneOffs() throws {
        var w = world()
        let a = w.ids[0]
        let move = try #require(TopicRules.stripMove(a, before: nil, items: items(w), topicFolder: w.folder.id, space: w.space))
        #expect(move.section == .folder(w.folder.id))
        #expect(move.row == .max)
        w.space.moveTab(a, to: move.section, atRow: move.row)
        // The strip still lists the one-off page last.
        #expect(items(w).map(\.title) == ["b", "c", "a", "one"])
    }

    @Test func oneOffsAndNoOpsAreRefused() {
        let w = world()
        let (a, b, oneOff) = (w.ids[0], w.ids[1], w.ids[3])
        let all = items(w)
        #expect(TopicRules.stripMove(oneOff, before: a, items: all, topicFolder: w.folder.id, space: w.space) == nil)
        #expect(TopicRules.stripMove(a, before: oneOff, items: all, topicFolder: w.folder.id, space: w.space) == nil)
        #expect(TopicRules.stripMove(a, before: a, items: all, topicFolder: w.folder.id, space: w.space) == nil)
        #expect(TopicRules.stripMove(UUID(), before: b, items: all, topicFolder: w.folder.id, space: w.space) == nil)
        #expect(TopicRules.stripMove(a, before: UUID(), items: all, topicFolder: w.folder.id, space: w.space) == nil)
    }

    @Test func dropInFrontOfASubfolderPillPutsTheTabThere() throws {
        var w = world()
        let sub = Folder(name: "Sub", parentID: w.folder.id)
        w.space.folders.append(sub)
        let inSub = BrowserTab(kind: .web(url: url), title: "s", folderID: sub.id)
        w.space.tabs.append(inSub)
        let a = w.ids[0]
        let move = try #require(TopicRules.stripMove(a, before: inSub.id, items: items(w), topicFolder: w.folder.id, space: w.space))
        #expect(move.section == .folder(sub.id))
        #expect(move.row == 0)
        w.space.moveTab(a, to: move.section, atRow: move.row)
        #expect(w.space.tab(a)?.folderID == sub.id)
    }
}
