import Foundation
import Testing
@testable import SingularityCore

@Suite struct TopicRulesTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let hour: TimeInterval = 3600
    private let url = URL(string: "https://a.test")!

    private func world() -> (space: Space, folder: Folder) {
        let folder = Folder(name: "Deep")
        let space = Space(name: "Work", slug: "work", colorHex: "#000000", folders: [folder])
        return (space, folder)
    }
    private func topic(_ name: String, _ f: [ThreadKey: String] = [:], space: Space, folder: UUID?, modified: Date? = nil) -> ThreadSummary {
        var values = f
        values[.topic] = "true"
        let pointer: PointerResult = folder.map { .resolved(spaceID: space.id, folderID: $0) } ?? .noPlace(namedSpace: nil)
        return ThreadSummary(id: UUID(), path: name + ".md", fields: ThreadFields(values: values), title: name, leftOff: nil,
                             unreadable: [], pointer: pointer, modified: modified ?? now, created: now)
    }

    @Test func plainThreadIsNotATopic() {
        let w = world()
        var t = topic("a", space: w.space, folder: w.folder.id)
        t.fields = ThreadFields(values: [:])
        #expect(!TopicRules.isTopic(t))
        t.fields = ThreadFields(values: [.topic: " True "])
        #expect(TopicRules.isTopic(t))
        t.fields = ThreadFields(values: [.topic: "false"])
        #expect(!TopicRules.isTopic(t))
    }

    @Test func closedTopicIsNotListed() {
        let w = world()
        let closed = topic("c", [.status: "closed"], space: w.space, folder: w.folder.id)
        let open = topic("o", space: w.space, folder: w.folder.id)
        #expect(!TopicRules.isTopic(closed))
        #expect(TopicRules.topics(in: w.space, threads: [closed, open]).map(\.title) == ["o"])
    }

    @Test func topicWithMissingFolderIsNotListed() {
        let w = world()
        let gone = topic("gone", space: w.space, folder: UUID())
        let noPlace = topic("none", space: w.space, folder: nil)
        let otherSpace = topic("elsewhere", space: Space(name: "X", slug: "x", colorHex: "#000000"), folder: w.folder.id)
        let ok = topic("ok", space: w.space, folder: w.folder.id)
        #expect(TopicRules.topics(in: w.space, threads: [gone, noPlace, otherSpace, ok]).map(\.title) == ["ok"])
    }

    @Test func groupsByHolder() {
        var w = world()
        let working = BrowserTab(kind: .terminal(workingDirectory: "~"), title: "t", folderID: w.folder.id)
        w.space.tabs = [working]
        let facts = ThreadFacts(board: [working.id: .init(state: .working, since: now)])
        let me = topic("me", space: w.space, folder: w.folder.id)
        let other = topic("other", [.holder: "other"], space: w.space, folder: w.folder.id)
        let agent = topic("agent", [.holder: "agent"], space: w.space, folder: w.folder.id)
        let groups = TopicRules.groups([agent, other, me], space: w.space, facts: facts)
        // the working terminal is in every topic's folder, so all three are working here; use
        // separate folders for the real split below
        #expect(groups.map(\.kind) == [.agentWorking])

        var w2 = world()
        let other2 = Folder(name: "Other"), agentFolder = Folder(name: "Agent")
        w2.space.folders += [other2, agentFolder]
        let term = BrowserTab(kind: .terminal(workingDirectory: "~"), title: "t", folderID: agentFolder.id)
        w2.space.tabs = [term]
        let facts2 = ThreadFacts(board: [term.id: .init(state: .working, since: now)])
        let a = topic("agent", [.holder: "agent"], space: w2.space, folder: agentFolder.id)
        let o = topic("other", [.holder: "other"], space: w2.space, folder: other2.id)
        let m = topic("me", space: w2.space, folder: w2.folder.id)
        let g = TopicRules.groups([a, o, m], space: w2.space, facts: facts2)
        #expect(g.map(\.kind) == [.waitingOnYou, .waitingOnOthers, .agentWorking])
        #expect(g.map { $0.topics.map(\.title) } == [["me"], ["other"], ["agent"]])
    }

    @Test func groupOrderAndRawValues() {
        #expect(TopicGroupKind.allCases == [.waitingOnYou, .waitingOnOthers, .agentWorking])
        #expect(TopicGroupKind.waitingOnYou.rawValue == "waitingOnYou")
    }

    @Test func needsYouLeadsWaitingOnYou() {
        var w = world()
        let f2 = Folder(name: "Two"), f3 = Folder(name: "Three")
        w.space.folders += [f2, f3]
        let tab = BrowserTab(kind: .terminal(workingDirectory: "~"), title: "t", folderID: f3.id)
        w.space.tabs = [tab]
        let facts = ThreadFacts(needsYou: [tab.id: 1])
        let old = topic("old", space: w.space, folder: w.folder.id, modified: now.addingTimeInterval(-10 * hour))
        let newer = topic("newer", space: w.space, folder: f2.id, modified: now.addingTimeInterval(-1 * hour))
        let needs = topic("needs", space: w.space, folder: f3.id, modified: now)
        let g = TopicRules.groups([newer, needs, old], space: w.space, facts: facts)
        #expect(g.count == 1)
        #expect(g[0].topics.map(\.title) == ["needs", "old", "newer"])
    }

    @Test func otherGroupsNewestMoveFirst() {
        let w = world()
        let a = topic("a", [.holder: "other"], space: w.space, folder: w.folder.id, modified: now.addingTimeInterval(-5 * hour))
        let b = topic("b", [.holder: "other"], space: w.space, folder: w.folder.id, modified: now)
        let g = TopicRules.groups([a, b], space: w.space, facts: ThreadFacts())
        #expect(g[0].topics.map(\.title) == ["b", "a"])
    }

    @Test func stripPutsOneOffLastAndSkipsHome() {
        var w = world()
        let sub = Folder(name: "Sub", parentID: w.folder.id)
        w.space.folders.append(sub)
        var oneOff = BrowserTab(kind: .web(url: url), title: "one", folderID: w.folder.id)
        oneOff.isOneOff = true
        let kept = BrowserTab(kind: .web(url: url), title: "kept", folderID: w.folder.id)
        let home = BrowserTab(kind: .home, title: "", folderID: w.folder.id)
        let inSub = BrowserTab(kind: .terminal(workingDirectory: "~"), title: "", folderID: sub.id)
        let outside = BrowserTab(kind: .web(url: url), title: "out")
        w.space.tabs = [oneOff, kept, home, inSub, outside]
        let row = TerminalBoard.Row(state: .done, since: now)
        let items = TopicRules.strip(folderID: w.folder.id, space: w.space, board: [inSub.id: row])
        // sidebar order shows a folder's subfolders first, then its own tabs
        #expect(items.map(\.tabID) == [inSub.id, kept.id, oneOff.id])
        #expect(items.map(\.isOneOff) == [false, false, true])
        #expect(items[0].board == row)
        #expect(items[1].board == nil)
        #expect(items[0].title == "Terminal")
        #expect(items[1].title == "kept")
    }

    @Test func stripFollowsSidebarOrderNotStorageOrder() {
        var w = world()
        let sub = Folder(name: "Sub", parentID: w.folder.id)
        w.space.folders.append(sub)
        let own = BrowserTab(kind: .web(url: url), title: "own", folderID: w.folder.id)
        let nested = BrowserTab(kind: .web(url: url), title: "nested", folderID: sub.id)
        w.space.tabs = [own, nested]   // storage order: own first
        #expect(w.space.tabsInSidebarOrder.map(\.id) == [nested.id, own.id])
        let items = TopicRules.strip(folderID: w.folder.id, space: w.space, board: [:])
        #expect(items.map(\.tabID) == [nested.id, own.id])
    }

    @Test func firstStageFallsBackToFirstKeptItem() {
        func item(_ oneOff: Bool) -> TopicItem {
            TopicItem(tabID: UUID(), kind: .web(url: url), title: "x", isOneOff: oneOff, board: nil)
        }
        let a = item(true), b = item(false), c = item(false)
        #expect(TopicRules.firstStage(stage: c.tabID, items: [a, b, c]) == c.tabID)
        #expect(TopicRules.firstStage(stage: UUID(), items: [a, b, c]) == b.tabID)
        #expect(TopicRules.firstStage(stage: nil, items: [a, b, c]) == b.tabID)
        #expect(TopicRules.firstStage(stage: nil, items: [a]) == nil)
        #expect(TopicRules.firstStage(stage: nil, items: []) == nil)
    }
}
