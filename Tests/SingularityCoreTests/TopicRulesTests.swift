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

    /// Equal move dates: title, then file path, decide (the sort alone is not stable).
    @Test func groupsTieBreakOnTitleThenPath() {
        let w = world()
        func t(_ name: String, _ path: String, _ holder: String?) -> ThreadSummary {
            var s = topic(name, holder.map { [.holder: $0] } ?? [:], space: w.space, folder: w.folder.id)
            s.path = path
            return s
        }
        for holder in [nil, "other"] as [String?] {
            let items = [t("b", "2.md", holder), t("a", "9.md", holder), t("b", "1.md", holder), t("c", "0.md", holder)]
            for order in [items, items.reversed(), [items[2], items[0], items[3], items[1]]] {
                let g = TopicRules.groups(order, space: w.space, facts: ThreadFacts())
                #expect(g[0].topics.map(\.path) == ["9.md", "1.md", "2.md", "0.md"])
            }
        }
    }

    /// "Where I left off" without the plugin: Markdown markers drop out, the words stay.
    @Test func plainMarkdownDropsMarkers() {
        #expect(TopicRules.plainMarkdown("*waiting on* **Mart** for `PLAT-7`") == "waiting on Mart for PLAT-7")
        #expect(TopicRules.plainMarkdown("## Next\n* item one\n- item _two_\n~~old~~ new") == "Next\n- item one\n- item two\nold new")
        #expect(TopicRules.plainMarkdown("see [the PR](https://x.test/1) and __this__") == "see the PR and this")
        // Not emphasis: a lone star, a star between spaces, snake_case and arithmetic stay.
        #expect(TopicRules.plainMarkdown("2 * 3 = 6, my_var_name, a*") == "2 * 3 = 6, my_var_name, a*")
    }

    @Test func stripPutsOneOffLastAndKeepsHome() {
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
        #expect(items.map(\.tabID) == [inSub.id, kept.id, home.id, oneOff.id])
        #expect(items.map(\.isOneOff) == [false, false, false, true])
        #expect(items[0].board == row)
        #expect(items[1].board == nil)
        #expect(items[0].title == "Terminal")
        #expect(items[1].title == "kept")
    }

    private func item(_ id: UUID) -> TopicItem {
        TopicItem(tabID: id, kind: .web(url: url), title: "", isOneOff: false, board: nil)
    }

    @Test func stageAfterClosingTakesTheRightNeighbour() {
        let ids = (0..<3).map { _ in UUID() }
        let items = ids.map(item)
        #expect(TopicRules.stageAfterClosing(ids[0], items: items) == ids[1])
        #expect(TopicRules.stageAfterClosing(ids[1], items: items) == ids[2])
    }

    @Test func stageAfterClosingTakesTheLeftAtTheEnd() {
        let ids = (0..<3).map { _ in UUID() }
        #expect(TopicRules.stageAfterClosing(ids[2], items: ids.map(item)) == ids[1])
    }

    @Test func stageAfterClosingTheOnlyItemIsNil() {
        let id = UUID()
        #expect(TopicRules.stageAfterClosing(id, items: [item(id)]) == nil)
        #expect(TopicRules.stageAfterClosing(UUID(), items: []) == nil)
    }

    @Test func oneOffsToDropTakesOnlyOffScreenOneOffsUnderTheTopic() {
        var w = world()
        let sub = Folder(name: "Sub", parentID: w.folder.id)
        let elsewhere = Folder(name: "Elsewhere")
        w.space.folders += [sub, elsewhere]
        func tab(_ kind: TabKind, _ folder: UUID, oneOff: Bool) -> BrowserTab {
            var t = BrowserTab(kind: kind, title: "", folderID: folder)
            t.isOneOff = oneOff
            return t
        }
        let kept = tab(.web(url: url), w.folder.id, oneOff: false)
        let shown = tab(.web(url: url), w.folder.id, oneOff: true)
        let inSub = tab(.web(url: url), sub.id, oneOff: true)
        let other = tab(.web(url: url), elsewhere.id, oneOff: true)
        let terminal = tab(.terminal(workingDirectory: "~"), w.folder.id, oneOff: true)
        let note = tab(.note(path: "n.md"), w.folder.id, oneOff: true)
        w.space.tabs = [kept, shown, inSub, other, terminal, note]
        let drop = TopicRules.oneOffsToDrop(folderID: w.folder.id, space: w.space, onScreen: [shown.id], otherTopicFolders: [])
        #expect(drop == [inSub.id])
        // Without anything on screen both of the topic's one-offs go, in tab order.
        #expect(TopicRules.oneOffsToDrop(folderID: w.folder.id, space: w.space, onScreen: [], otherTopicFolders: []) == [shown.id, inSub.id])
        // Another topic's folder inside it is not this topic's.
        #expect(TopicRules.oneOffsToDrop(folderID: w.folder.id, space: w.space, onScreen: [],
                                         otherTopicFolders: [sub.id]) == [shown.id])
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

    /// Classic's tab list leaves out topics' folders at every level; ordinary folders (also one
    /// that holds a topic's folder) stay, in their order.
    @Test func classicFoldersLeaveOutTopicFolders() {
        let docs = Folder(name: "Docs")
        let topicTop = Folder(name: "Topic")
        let inDocs = Folder(name: "Nested topic", parentID: docs.id)
        let plainInDocs = Folder(name: "Plain", parentID: docs.id)
        let insideTopic = Folder(name: "Inside", parentID: topicTop.id)
        let space = Space(name: "Work", slug: "work", colorHex: "#000000",
                          folders: [docs, topicTop, inDocs, plainInDocs, insideTopic])
        let topics: Set<UUID> = [topicTop.id, inDocs.id]
        #expect(TopicRules.classicFolders(of: nil, in: space, topicFolders: topics).map(\.id) == [docs.id])
        #expect(TopicRules.classicFolders(of: docs.id, in: space, topicFolders: topics).map(\.id) == [plainInDocs.id])
        #expect(TopicRules.classicFolders(of: nil, in: space, topicFolders: []).map(\.id) == [docs.id, topicTop.id])
    }

    // MARK: Folder moves keep topics apart (Task 3)

    /// Top-level P (plain, with child C), T (a topic's folder, with child TI), O (holding topic U).
    private func folderWorld() -> (space: Space, p: UUID, c: UUID, t: UUID, ti: UUID, o: UUID, u: UUID) {
        let p = Folder(name: "P"), t = Folder(name: "T"), o = Folder(name: "O")
        let c = Folder(name: "C", parentID: p.id), ti = Folder(name: "TI", parentID: t.id), u = Folder(name: "U", parentID: o.id)
        let space = Space(name: "Work", slug: "work", colorHex: "#000000", folders: [p, c, t, ti, o, u])
        return (space, p.id, c.id, t.id, ti.id, o.id, u.id)
    }

    @Test func folderMoveIntoATopicsFolderIsRefused() {
        let w = folderWorld(), topics: Set<UUID> = [w.t, w.u]
        #expect(!TopicRules.folderMoveAllowed(w.p, to: .folder(w.t), space: w.space, topicFolders: topics))
        #expect(!TopicRules.folderMoveAllowed(w.p, to: .folder(w.ti), space: w.space, topicFolders: topics))
        #expect(!TopicRules.folderMoveAllowed(w.p, to: .folder(w.u), space: w.space, topicFolders: topics))
    }

    @Test func aTopicsFolderNeverMoves() {
        let w = folderWorld(), topics: Set<UUID> = [w.t, w.u]
        for section in [SidebarSection.pinned, .open, .folder(w.p)] {
            #expect(!TopicRules.folderMoveAllowed(w.t, to: section, space: w.space, topicFolders: topics))
            #expect(!TopicRules.folderMoveAllowed(w.ti, to: section, space: w.space, topicFolders: topics))
            #expect(!TopicRules.folderMoveAllowed(w.u, to: section, space: w.space, topicFolders: topics))
        }
    }

    @Test func folderMoveIntoItsOwnChildIsRefused() {
        let w = folderWorld()
        #expect(!TopicRules.folderMoveAllowed(w.p, to: .folder(w.p), space: w.space, topicFolders: []))
        #expect(!TopicRules.folderMoveAllowed(w.p, to: .folder(w.c), space: w.space, topicFolders: []))
    }

    @Test func aPlainFolderMoveIsAllowed() {
        let w = folderWorld(), topics: Set<UUID> = [w.t, w.u]
        #expect(TopicRules.folderMoveAllowed(w.c, to: .pinned, space: w.space, topicFolders: topics))
        #expect(TopicRules.folderMoveAllowed(w.c, to: .open, space: w.space, topicFolders: topics))
        #expect(TopicRules.folderMoveAllowed(w.c, to: .folder(w.o), space: w.space, topicFolders: topics))
        #expect(TopicRules.folderMoveAllowed(w.p, to: .open, space: w.space, topicFolders: topics))
        #expect(!TopicRules.folderMoveAllowed(w.p, to: .favorites, space: w.space, topicFolders: topics))
    }

    @Test func aFolderHoldingATopicMayMoveToTheTopLevel() {
        let w = folderWorld(), topics: Set<UUID> = [w.t, w.u]
        #expect(TopicRules.folderMoveAllowed(w.o, to: .open, space: w.space, topicFolders: topics))
        #expect(TopicRules.folderMoveAllowed(w.o, to: .pinned, space: w.space, topicFolders: topics))
    }

    // MARK: - Make Topic from a tab

    @Test func folderNameForTabTopic() {
        #expect(TopicRules.folderName(forTabTitle: "") == "Topic")
        #expect(TopicRules.folderName(forTabTitle: "  \n ") == "Topic")
        let long = String(repeating: "y", count: 70)
        #expect(TopicRules.folderName(forTabTitle: long) == String(repeating: "y", count: 60))
        #expect(TopicRules.folderName(forTabTitle: "one\ntwo\r\nthree") == CaptureRules.clean("one\ntwo\r\nthree"))
        #expect(TopicRules.folderName(forTabTitle: "one\ntwo") == "one two")
    }

    private func projectWorld() -> (space: Space, folder: Folder, folderProject: Project, own: Project) {
        let folderProject = Project(name: "web", path: "~/web"), own = Project(name: "api", path: "~/api")
        let folder = Folder(name: "F", projectID: folderProject.id)
        var space = Space(name: "Work", slug: "work", colorHex: "#000000", folders: [folder])
        space.projects = [folderProject, own]
        return (space, folder, folderProject, own)
    }

    @Test func projectForTabTopicUsesTheTerminalsOwn() {
        let w = projectWorld()
        var t = BrowserTab.terminal(workingDirectory: "~/api")
        t.projectID = w.own.id
        t.folderID = w.folder.id
        #expect(TopicRules.projectForTabTopic(tab: t, space: w.space, parentFolder: w.folder.id) == w.own.id)
        // At the top level (no inherited project) too.
        #expect(TopicRules.projectForTabTopic(tab: t, space: w.space, parentFolder: nil) == w.own.id)
        // A project that no longer exists counts as none.
        t.projectID = UUID()
        #expect(TopicRules.projectForTabTopic(tab: t, space: w.space, parentFolder: w.folder.id) == nil)
    }

    @Test func projectForTabTopicIsNilWhenItMatchesTheParent() {
        let w = projectWorld()
        var t = BrowserTab.terminal(workingDirectory: "~/web")
        t.projectID = w.folderProject.id
        #expect(TopicRules.projectForTabTopic(tab: t, space: w.space, parentFolder: w.folder.id) == nil)
    }

    @Test func projectForTabTopicIsNilForAPage() {
        let w = projectWorld()
        var t = BrowserTab.web(url, title: "page")
        t.projectID = w.own.id
        #expect(TopicRules.projectForTabTopic(tab: t, space: w.space, parentFolder: nil) == nil)
    }


    // MARK: - Where a topic starts (spec 2026-12-10, item 3)

    /// Space "Work": projects first and second; folder `own` (project second) holding `inner`;
    /// folder `bare` (no project).
    private func startWorld() -> (space: Space, first: Project, second: Project, own: Folder, inner: Folder, bare: Folder) {
        let first = Project(name: "first", path: "/p/first"), second = Project(name: "second", path: "/p/second")
        let own = Folder(name: "Own", projectID: second.id)
        let inner = Folder(name: "Inner", parentID: own.id)
        let bare = Folder(name: "Bare")
        let space = Space(name: "Work", slug: "work", colorHex: "#000000", folders: [own, inner, bare], projects: [first, second])
        return (space, first, second, own, inner, bare)
    }

    @Test func topicProjectFallsBackToTheSpacesFirst() {
        let w = startWorld()
        #expect(TopicRules.topicProject(folderID: w.bare.id, in: w.space) == w.first)
        #expect(TopicRules.topicProject(folderID: UUID(), in: w.space) == w.first)
    }

    @Test func topicProjectPrefersTheFoldersOwn() {
        let w = startWorld()
        #expect(TopicRules.topicProject(folderID: w.own.id, in: w.space) == w.second)
        #expect(TopicRules.topicProject(folderID: w.inner.id, in: w.space) == w.second)
    }

    @Test func topicProjectIsNilWithoutProjects() {
        var w = startWorld()
        w.space.setProjects([])
        #expect(TopicRules.topicProject(folderID: w.bare.id, in: w.space) == nil)
        #expect(TopicRules.topicProject(folderID: w.own.id, in: w.space) == nil)
    }

    /// The fallback is the topic's only: a folder's own project rule doesn't change.
    @Test func effectiveProjectIsUnchanged() {
        let w = startWorld()
        #expect(w.space.effectiveProject(ofFolder: w.bare.id) == nil)
        #expect(w.space.effectiveProject(ofFolder: w.inner.id) == w.second)
    }
}
