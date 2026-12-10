import AppKit
import WebKit
import Foundation
import Testing
@testable import Singularity
import SingularityCore

extension AppTests {
/// The topic workspace's app state (spec 2026-12-07-topic-workspace-design.md): the window mode,
/// entering and leaving topics, the stage, making and closing topics. A real `AppState` on a
/// temporary root with its threads folder at `<root>/threads`; terminals are fakes (no shell); no
/// window is ever made (records only) and none is made key.
@MainActor
@Suite(.serialized) struct TopicStateTests {
    static let clock = Date(timeIntervalSince1970: 1_800_000_000)

    struct Fixture {
        let root: URL
        let state: AppState
        let workID: UUID
        /// "Alpha": pages a1, a2 and a terminal.
        let alphaID: UUID
        let a1: UUID
        let a2: UUID
        let aTerminal: UUID
        /// "Beta": page b1.
        let betaID: UUID
        let b1: UUID
        /// A page outside every folder (selected at the start).
        let loose: UUID
        /// Space "Other" with one page.
        let otherID: UUID
        var threads: URL { root.appending(path: "threads", directoryHint: .isDirectory) }
        @MainActor var work: Space { state.space(workID)! }
    }

    func make(topicsEnabled: Bool = true) throws -> Fixture {
        MainRunLoopGuard.start
        let root = TestAppState.makeRoot()
        let store = SpaceStore(paths: Paths(root: root))
        var work = Space(name: "Work", slug: "work", colorHex: "#5E81F4", workingDirectory: "~")
        work.topicsEnabled = topicsEnabled
        let alpha = Folder(name: "Alpha")
        let beta = Folder(name: "Beta")
        work.folders = [alpha, beta]
        let a1 = BrowserTab.web(URL(string: "about:blank")!, title: "a1")
        let a2 = BrowserTab.web(URL(string: "about:blank")!, title: "a2")
        let aTerminal = BrowserTab.terminal(workingDirectory: "~")
        let b1 = BrowserTab.web(URL(string: "about:blank")!, title: "b1")
        let loose = BrowserTab.web(URL(string: "about:blank")!, title: "Loose")
        for tab in [a1, a2, aTerminal, b1, loose] { work.append(tab) }
        for tab in [a1, a2, aTerminal] { work.moveTab(tab.id, to: .folder(alpha.id)) }
        work.moveTab(b1.id, to: .folder(beta.id))
        work.selectedTabID = loose.id
        try store.save(work)
        var other = Space(name: "Other", slug: "other", colorHex: "#E5534B", workingDirectory: "~")
        other.append(.web(URL(string: "about:blank")!, title: "o1"))
        try store.save(other)
        try FileManager.default.createDirectory(at: root.appending(path: "threads"), withIntermediateDirectories: true)

        let state = TestAppState.make(root: root)
        state.terminalHandleOverride = { _ in nil }
        state.inbox.appIsActive = { false }
        state.inbox.windowIsKey = { false }
        state.threads.now = { Self.clock }
        state.askToCloseTerminals = { _, _ in Issue.record("asked unexpectedly"); return false }
        state.selectSpace(work.id)
        return Fixture(root: root, state: state, workID: work.id, alphaID: alpha.id, a1: a1.id, a2: a2.id,
                       aTerminal: aTerminal.id, betaID: beta.id, b1: b1.id, loose: loose.id,
                       otherID: other.id)
    }

    func finish(_ f: Fixture) {
        TestAppState.shutDown(f.state)
        try? FileManager.default.removeItem(at: f.root)
    }

    /// Writes a thread file (its modification date is its `moved`).
    @discardableResult
    func writeThread(_ f: Fixture, _ name: String, title: String, fields: [ThreadKey: String], movedDaysAgo: Double = 0.1) throws -> URL {
        let moved = Self.clock.addingTimeInterval(-movedDaysAgo * 86_400)
        var set = fields
        set[.id] = set[.id] ?? UUID().uuidString
        set[.status] = set[.status] ?? "open"
        set[.moved] = OverviewModel.stamp(moved)
        set[.created] = set[.created] ?? OverviewModel.stamp(moved)
        let framed = try #require(ThreadFile.apply(ThreadPatch(set: set), to: ""))
        let file = f.threads.appending(path: name)
        try Data((framed + "\n# \(title)\n").utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: moved], ofItemAtPath: file.path)
        return file
    }

    func topicFields(_ f: Fixture, folder: UUID, name: String, _ more: [ThreadKey: String] = [:]) -> [ThreadKey: String] {
        var fields: [ThreadKey: String] = [.topic: "true", .space: "Work", .spaceID: f.workID.uuidString,
                                           .folder: name, .folderID: folder.uuidString]
        fields.merge(more) { $1 }
        return fields
    }

    /// Topic "Alpha topic" on Alpha and "Beta topic" on Beta; returns their ids.
    func writeTopics(_ f: Fixture, alphaStage: UUID? = nil) async throws -> (alpha: UUID, beta: UUID) {
        var more: [ThreadKey: String] = [:]
        if let alphaStage { more[.stage] = alphaStage.uuidString }
        try writeThread(f, "alpha.md", title: "Alpha topic", fields: topicFields(f, folder: f.alphaID, name: "Alpha", more))
        try writeThread(f, "beta.md", title: "Beta topic", fields: topicFields(f, folder: f.betaID, name: "Beta"), movedDaysAgo: 2)
        await f.state.threads.rescan()
        let alpha = try #require(f.state.threads.threads.first { $0.title == "Alpha topic" })
        let beta = try #require(f.state.threads.threads.first { $0.title == "Beta topic" })
        return (alpha.id, beta.id)
    }

    func text(_ file: URL) -> String { (try? String(contentsOf: file, encoding: .utf8)) ?? "" }

    // MARK: - The window mode

    @Test func modeIsClassicByDefault() throws {
        let f = try make()
        defer { finish(f) }
        #expect(f.state.windowMode(in: nil) == .classic)
        f.state.setWindowMode(.topics, in: nil)
        #expect(f.state.windowMode(in: nil) == .topics)
        #expect(f.state.windowsForSaving().first { $0.id == f.state.frontWindowID }?.mode == .topics)
        f.state.setWindowMode(.classic, in: nil)
        #expect(f.state.windowMode(in: nil) == .classic)
    }

    @Test func modeNeedsSpaceSwitch() throws {
        let f = try make(topicsEnabled: false)
        defer { finish(f) }
        f.state.setWindowMode(.topics, in: nil)
        // The Space has Topics off: focus doesn't hold (the record goes back to classic at once,
        // the sidebar as it was), so switching Topics on later doesn't bring the window into topics.
        #expect(f.state.windowMode(in: nil) == .classic)
        #expect(f.state.windowsForSaving().first { $0.id == f.state.frontWindowID }?.mode == .classic)
        #expect(!f.state.sidebarHidden(in: nil))
        f.state.mutateSpace(f.workID) { $0.topicsEnabled = true }
        #expect(f.state.windowMode(in: nil) == .classic)
    }

    // MARK: - Focus (owner correction: topics are a focus mode entered from classic)

    /// Entering focus hides the window's sidebar; the sidebar key then shows the topic list
    /// without touching what classic had; leaving puts classic's sidebar back.
    @Test func focusHidesSidebarAndLeavingRestoresIt() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        #expect(!f.state.sidebarHidden(in: nil))
        #expect(f.state.enterFocus(topics.alpha, in: nil) == .entered)
        #expect(f.state.windowMode(in: nil) == .topics)
        #expect(f.state.sidebarHidden(in: nil))
        #expect(f.state.settings.sidebarHidden)
        // ⌘S in focus: the topic list comes and goes; classic's state is kept apart.
        f.state.toggleSidebar()
        #expect(!f.state.sidebarHidden(in: nil))
        f.state.toggleSidebar()
        #expect(f.state.sidebarHidden(in: nil))
        f.state.leaveFocus(in: nil)
        #expect(f.state.windowMode(in: nil) == .classic)
        #expect(!f.state.sidebarHidden(in: nil))
        #expect(f.state.windowsForSaving().first?.sidebarHiddenBeforeFocus == nil)

        // Hidden in classic: hidden again after focus, even when the topic list was shown in focus.
        f.state.setFrontSidebarHidden(true)
        f.state.enterFocus(topics.alpha, in: nil)
        #expect(f.state.sidebarHidden(in: nil))
        f.state.toggleSidebar()
        #expect(!f.state.sidebarHidden(in: nil))
        f.state.leaveFocus(in: nil)
        #expect(f.state.sidebarHidden(in: nil))
    }

    /// The remembered state is saved with the window (a relaunch in focus still restores it).
    @Test func sidebarBeforeFocusIsSavedWithTheWindow() throws {
        let record = BrowserWindowState(sidebarHidden: true, mode: .topics, sidebarHiddenBeforeFocus: false)
        let data = try JSONEncoder().encode(record)
        let back = try JSONDecoder().decode(BrowserWindowState.self, from: data)
        #expect(back.sidebarHiddenBeforeFocus == false)
        let old = try JSONDecoder().decode(BrowserWindowState.self, from: Data(#"{"id":"\#(UUID().uuidString)"}"#.utf8))
        #expect(old.sidebarHiddenBeforeFocus == nil)
    }

    /// Back to Classic (owner correction 2): classic with the topic still shown in the classic
    /// topic view (its row selected), the stage item still selected and the stage as it was; the
    /// sidebar back. The topic's folder is not touched (it is not in the classic list any more).
    @Test func leavingFocusKeepsTheTopicShownInClassic() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        f.state.setFolderExpanded(f.alphaID, false)
        f.state.enterFocus(topics.alpha, in: nil)
        f.state.putOnStage(f.a2, in: nil)
        f.state.closeStage(in: nil)
        f.state.leaveFocus(in: nil)
        #expect(f.state.windowMode(in: nil) == .classic)
        #expect(!f.state.sidebarHidden(in: nil))
        #expect(f.state.showsClassicTopic(in: nil))
        #expect(f.state.browserLayout(in: nil) == .topics)
        #expect(f.state.selectedTopic(in: nil)?.id == topics.alpha)
        #expect(f.state.selectedSpace?.selectedTabID == f.a2)
        #expect(f.state.stageTabID(in: nil) == f.a2)
        #expect(!f.state.stageIsOpen(in: nil))
        #expect(f.work.folder(f.alphaID)?.isExpanded == false)
        // The header's button is Focus again: back into focus on the same topic, stage as it was.
        #expect(f.state.windowModeToggleTitle(in: nil) == "Focus on Topic")
        f.state.toggleWindowMode(in: nil)
        #expect(f.state.windowMode(in: nil) == .topics)
        #expect(f.state.selectedTopic(in: nil)?.id == topics.alpha)
        #expect(!f.state.stageIsOpen(in: nil))
    }

    /// A tab in no topic named on the stage ("Not in this topic"): Back to Classic shows that tab.
    @Test func leavingFocusKeepsAnOutsideTab() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        f.state.enterFocus(topics.alpha, in: nil)
        f.state.selectTab(f.loose)
        #expect(f.state.outsideTab(in: nil)?.id == f.loose)
        f.state.leaveFocus(in: nil)
        #expect(f.state.windowMode(in: nil) == .classic)
        #expect(f.state.selectedSpace?.selectedTabID == f.loose)
        // Classic shows that tab itself, not the topic.
        #expect(!f.state.showsClassicTopic(in: nil))
        #expect(f.state.browserLayout(in: nil) == .classic)
    }

    /// A topic closed while focused leaves focus with no topic: Back to Classic (always shown then)
    /// still gives classic with the sidebar as it was.
    @Test func leavingFocusAfterTopicClosed() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        f.state.enterFocus(topics.beta, in: nil)
        #expect(f.state.sidebarHidden(in: nil))
        await f.state.closeTopic(topics.beta)?.value
        #expect(f.state.selectedTopic(in: nil) == nil)
        #expect(f.state.windowMode(in: nil) == .topics)
        f.state.leaveFocus(in: nil)
        #expect(f.state.windowMode(in: nil) == .classic)
        #expect(!f.state.sidebarHidden(in: nil))
    }

    /// ⌃⌘T in classic: the topic of the selected tab's folder, with that tab on the stage; else
    /// the window's last topic; else nothing. In focus: back to classic.
    @Test func ctrlCmdTFromClassicFocusesSelectedFoldersTopic() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        // A loose tab and no topic shown yet: nothing to focus, ⌃⌘T is off and does nothing.
        #expect(f.state.focusTarget(in: nil) == nil)
        #expect(!f.state.windowModeToggleEnabled(in: nil))
        f.state.toggleWindowMode(in: nil)
        #expect(f.state.windowMode(in: nil) == .classic)
        // A tab of Beta's folder (the palette, a Go to): classic shows Beta with it on the stage,
        // and ⌃⌘T focuses Beta.
        f.state.selectTab(f.b1)
        #expect(f.state.showsClassicTopic(in: nil))
        #expect(f.state.focusTarget(in: nil) == topics.beta)
        #expect(f.state.windowModeToggleTitle(in: nil) == "Focus on Topic")
        f.state.toggleWindowMode(in: nil)
        #expect(f.state.windowMode(in: nil) == .topics)
        #expect(f.state.selectedTopic(in: nil)?.id == topics.beta)
        #expect(f.state.stageTabID(in: nil) == f.b1)
        #expect(f.state.windowModeToggleTitle(in: nil) == "Back to Classic")
        f.state.toggleWindowMode(in: nil)
        #expect(f.state.windowMode(in: nil) == .classic)
        // A tab of Alpha's folder that isn't Alpha's first item goes on Alpha's stage.
        f.state.selectTab(f.a2)
        f.state.toggleWindowMode(in: nil)
        #expect(f.state.selectedTopic(in: nil)?.id == topics.alpha)
        #expect(f.state.stageTabID(in: nil) == f.a2)
        f.state.toggleWindowMode(in: nil)
        // A loose tab now: classic shows it, and ⌃⌘T names the window's last topic.
        f.state.selectTab(f.loose)
        #expect(!f.state.showsClassicTopic(in: nil))
        #expect(f.state.focusTarget(in: nil) == topics.alpha)
    }

    /// Classic's sidebar (owner correction 2): a Topics section lists the Space's open topics in
    /// the topic list's order with its group for the dot; their folders and tabs are not in the
    /// tab list. With Topics off every folder is an ordinary one again.
    @Test func classicListsTopicsAndHidesTheirFolders() async throws {
        let f = try make()
        defer { finish(f) }
        // Before any topic: every folder is listed, nothing hidden, no Topics section.
        #expect(f.state.classicFolders(of: nil, in: f.work).map(\.id) == [f.alphaID, f.betaID])
        #expect(f.state.classicTopicRows(in: nil).isEmpty)
        let topics = try await writeTopics(f)
        let rows = f.state.classicTopicRows(in: nil)
        #expect(rows.map(\.topic.id) == f.state.topicGroups(in: nil).flatMap(\.topics).map(\.id))
        #expect(Set(rows.map(\.topic.id)) == [topics.alpha, topics.beta])
        #expect(rows.first { $0.topic.id == topics.alpha }?.kind == .waitingOnYou)
        #expect(f.state.classicFolders(of: nil, in: f.work).isEmpty)
        #expect(f.state.classicHiddenTabIDs(in: f.work) == [f.a1, f.a2, f.aTerminal, f.b1])
        // A folder inside a topic's folder is the topic's too: its tabs are hidden as well.
        let inner = Folder(name: "Inner", parentID: f.alphaID)
        let deep = BrowserTab.web(URL(string: "about:blank")!, title: "deep")
        f.state.mutateSpace(f.workID) { space in
            space.folders.append(inner)
            space.append(deep)
            space.moveTab(deep.id, to: .folder(inner.id))
        }
        #expect(f.state.classicHiddenTabIDs(in: f.work).contains(deep.id))
        // Topics off: the folders are ordinary again.
        f.state.mutateSpace(f.workID) { $0.topicsEnabled = false }
        #expect(f.state.classicTopicRows(in: nil).isEmpty)
        #expect(f.state.classicFolders(of: nil, in: f.work).map(\.id) == [f.alphaID, f.betaID])
        #expect(f.state.classicHiddenTabIDs(in: f.work).isEmpty)
    }

    /// A topic row in classic shows the topic view with the classic sidebar still there; an
    /// ordinary tab chosen in the sidebar leaves it and is shown; a tab of the shown topic goes on
    /// the stage; a tab of another topic shows that topic.
    @Test func classicTopicRowShowsTheTopicView() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        #expect(f.state.browserLayout(in: nil) == .classic)
        f.state.showTopic(topics.alpha, in: nil)
        #expect(f.state.windowMode(in: nil) == .classic)
        #expect(!f.state.sidebarHidden(in: nil))
        #expect(f.state.showsClassicTopic(in: nil))
        #expect(f.state.showsTopicView(in: nil))
        #expect(f.state.browserLayout(in: nil) == .topics)
        #expect(f.state.selectedTopic(in: nil)?.id == topics.alpha)
        #expect(f.state.selectedSpace?.selectedTabID == f.a1)
        // A tab of the shown topic (a pill, a card, the palette): on the stage, the stage open.
        f.state.closeStage(in: nil)
        f.state.selectTab(f.a2)
        #expect(f.state.showsClassicTopic(in: nil))
        #expect(f.state.stageTabID(in: nil) == f.a2)
        #expect(f.state.stageIsOpen(in: nil))
        // A tab of another topic: that topic is shown, with the tab on its stage.
        f.state.selectTab(f.b1)
        #expect(f.state.showsClassicTopic(in: nil))
        #expect(f.state.selectedTopic(in: nil)?.id == topics.beta)
        #expect(f.state.stageTabID(in: nil) == f.b1)
        // An ordinary tab (the sidebar's tab list): the topic view goes, the tab is shown.
        f.state.selectTab(f.loose)
        #expect(!f.state.showsClassicTopic(in: nil))
        #expect(f.state.browserLayout(in: nil) == .classic)
        #expect(f.state.selectedSpace?.selectedTabID == f.loose)
        // The window's record keeps it per Space, saved.
        #expect(f.state.windowsForSaving().first?.classicTopicSpaces.isEmpty == true)
        f.state.showTopic(topics.beta, in: nil)
        #expect(f.state.windowsForSaving().first?.classicTopicSpaces == [f.workID])
        // Another Space shows its own tab; back in Work, the topic is shown again.
        f.state.userSelectSpace(f.otherID)
        #expect(f.state.browserLayout(in: nil) == .classic)
        f.state.userSelectSpace(f.workID)
        #expect(f.state.showsClassicTopic(in: nil))
        #expect(f.state.selectedTopic(in: nil)?.id == topics.beta)
    }

    /// A classic window that had a topic's tab selected (0.24 and earlier, or "Make Topic" on the
    /// selected tab's folder) shows that topic, since the tab list no longer shows the tab.
    @Test func classicFollowsATopicMadeFromTheSelectedTabsFolder() async throws {
        let f = try make()
        defer { finish(f) }
        f.state.selectTab(f.a1)
        #expect(f.state.browserLayout(in: nil) == .classic)
        let made = try #require(f.state.makeTopic(fromFolder: f.alphaID, in: f.workID))
        let id = try #require(await made.value)
        #expect(f.state.showsClassicTopic(in: nil))
        #expect(f.state.selectedTopic(in: nil)?.id == id)
        #expect(f.state.selectedSpace?.selectedTabID == f.a1)
    }

    /// Closing an ordinary tab in classic never picks a topic's hidden tab as its neighbour.
    @Test func closingATabInClassicSkipsTopicsTabs() async throws {
        let f = try make()
        defer { finish(f) }
        _ = try await writeTopics(f)
        // Only the loose tab is listed; closing it leaves nothing listed to select.
        f.state.selectTab(f.loose)
        f.state.closeTab(f.loose)
        #expect(f.state.selectedSpace?.selectedTabID == nil)
        #expect(f.state.browserLayout(in: nil) == .classic)
    }

    /// R-24: an agent closes the selected tab in classic and its neighbour would be a topic's
    /// hidden tab: the listed tab chosen instead is the one marked as the agent's selection.
    @Test func agentsCloseInClassicMarksTheListedNeighbour() async throws {
        let f = try make()
        defer { finish(f) }
        _ = try await writeTopics(f)
        // Pinned, so the sidebar order is Extra, Alpha's and Beta's tabs, Loose: closing Loose
        // picks b1 (hidden) first.
        let extra = BrowserTab.web(URL(string: "about:blank")!, title: "Extra")
        f.state.mutateSpace(f.workID) { space in
            space.append(extra)
            space.moveTab(extra.id, to: .pinned)
        }
        f.state.selectTab(f.loose)
        f.state.closeTab(f.loose, byAgent: true)
        #expect(f.state.selectedSpace?.selectedTabID == extra.id)
        #expect(f.state.agentSelectedTabID == extra.id)
        #expect(f.state.browserLayout(in: nil) == .classic)
    }

    /// New Terminal, New Terminal in… and New Note while a topic view is shown land in the
    /// topic's folder and go on its stage, also in a topic with no tab yet: in the classic topic
    /// view and in focus.
    @Test func newTerminalAndNoteInATopicViewLandInTheTopic() async throws {
        let f = try make()
        defer { finish(f) }
        let id = try #require(f.state.newChat(in: nil))
        await f.state.topicEntry?.value
        #expect(f.state.showsClassicTopic(in: nil))
        #expect(f.state.topicStrip(in: nil).isEmpty)
        let folder = try #require(f.state.topicFolderID(in: nil))
        func newest(_ action: () -> Void) throws -> BrowserTab {
            let before = Set(f.work.tabs.map(\.id))
            action()
            return try #require(f.work.tabs.first { !before.contains($0.id) })
        }
        let terminal = try newest { f.state.openTerminal() }
        #expect(terminal.folderID == folder)
        #expect(f.state.stageTabID(in: nil) == terminal.id)
        #expect(f.state.stageIsOpen(in: nil))
        #expect(f.state.showsClassicTopic(in: nil))
        let note = try newest { f.state.newNote() }
        #expect(note.folderID == folder)
        #expect(f.state.stageTabID(in: nil) == note.id)
        #expect(f.state.selectedTopic(in: nil)?.id == id)
        // In focus too (New Terminal in…: no projects here, so it starts at once).
        f.state.enterFocus(id, in: nil)
        let second = try newest { f.state.openTerminalChoosingProject() }
        #expect(second.folderID == folder)
        #expect(f.state.stageTabID(in: nil) == second.id)
        #expect(f.state.windowMode(in: nil) == .topics)
        // Classic showing a tab in no topic: the Tabs section, as before.
        f.state.leaveFocus(in: nil)
        f.state.selectTab(f.loose)
        let plain = try newest { f.state.openTerminal() }
        #expect(plain.folderID == nil)
        #expect(!f.state.showsClassicTopic(in: nil))
    }

    /// Spec 2026-12-10 item 3: New Terminal inside a topic whose folder has no project starts in
    /// the Space's first project without the picker; "New Terminal in…" still asks; outside a topic
    /// a folder without a project still asks.
    @Test func newTerminalInATopicWithoutAProjectDoesNotAsk() async throws {
        let f = try make()
        defer { finish(f) }
        let web = Project(name: "web", path: "~/web"), api = Project(name: "api", path: "~/api")
        f.state.mutateSpace(f.workID) { $0.projects = [web, api] }
        let topics = try await writeTopics(f)
        #expect(f.state.enterTopic(topics.alpha, in: nil) == .entered)
        func newest(_ action: () -> Void) throws -> BrowserTab {
            let before = Set(f.work.tabs.map(\.id))
            action()
            return try #require(f.work.tabs.first { !before.contains($0.id) })
        }
        let terminal = try newest { f.state.openTerminal() }
        #expect(f.state.palette == nil)
        #expect(terminal.folderID == f.alphaID)
        #expect(terminal.projectID == web.id)
        #expect(terminal.workingDirectory == "~/web")
        // The folder is not given the project.
        #expect(f.work.folder(f.alphaID)?.projectID == nil)
        // New Terminal in… always asks.
        f.state.openTerminalChoosingProject()
        #expect(f.state.palette != nil)
        f.state.palette = nil
        // A folder in no topic still asks.
        let gamma = Folder(name: "Gamma")
        let loose = BrowserTab.web(URL(string: "about:blank")!, title: "g1")
        f.state.mutateSpace(f.workID) { space in
            space.folders.append(gamma)
            space.append(loose)
            space.moveTab(loose.id, to: .folder(gamma.id))
        }
        f.state.selectTab(loose.id)
        #expect(!f.state.showsClassicTopic(in: nil))
        f.state.openTerminal()
        #expect(f.state.palette == .newTerminalIn(folderID: gamma.id, adoptForFolder: true))
        f.state.palette = nil
    }

    /// Moving the selected tab of a classic window into a topic's folder (Move to Folder, a drag)
    /// makes it that topic's item: the window shows the topic with it on the stage.
    @Test func movingTheSelectedTabIntoATopicShowsTheTopic() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        f.state.selectTab(f.loose)
        #expect(!f.state.showsClassicTopic(in: nil))
        f.state.moveTab(f.loose, to: .folder(f.alphaID))
        #expect(f.state.showsClassicTopic(in: nil))
        #expect(f.state.selectedTopic(in: nil)?.id == topics.alpha)
        #expect(f.state.stageTabID(in: nil) == f.loose)
        #expect(f.state.selectedSpace?.selectedTabID == f.loose)
        // A drag of another ordinary tab onto Beta's folder.
        let extra = BrowserTab.web(URL(string: "about:blank")!, title: "Extra")
        f.state.mutateSpace(f.workID) { $0.append(extra) }
        f.state.selectTab(extra.id)
        #expect(!f.state.showsClassicTopic(in: nil))
        f.state.moveDropped(.tab(extra.id), to: .folder(f.betaID), atRow: .max)
        #expect(f.state.showsClassicTopic(in: nil))
        #expect(f.state.selectedTopic(in: nil)?.id == topics.beta)
        #expect(f.state.stageTabID(in: nil) == extra.id)
    }

    /// The classic topic view counts as the topic view for what is on screen: with the stage
    /// closed only the stream is, so the stage tab is not "looked at" and page commands are off.
    @Test func classicTopicViewWithStageClosedHasNoTabOnScreen() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        f.state.showTopic(topics.alpha, in: nil)
        #expect(f.state.isTabOnScreen(f.a1))
        #expect(f.state.pageCommandsAvailable(in: nil))
        f.state.closeStage(in: nil)
        #expect(f.state.selectedSpace?.selectedTabID == f.a1)
        #expect(!f.state.isTabOnScreen(f.a1))
        #expect(!f.state.pageCommandsAvailable(in: nil))
        // An ordinary tab shown in classic is on screen as before.
        f.state.selectTab(f.loose)
        #expect(f.state.isTabOnScreen(f.loose))
        #expect(f.state.pageCommandsAvailable(in: nil))
    }

    /// The front window's record (classic's per-Space "shows its topic" flag lives there).
    func frontRecord(_ state: AppState) -> BrowserWindowState? {
        state.windows.first { $0.id == state.frontWindowID }
    }

    /// A tab in a subfolder of a topic's folder is the topic's: its links, ⌘-clicks and pop-ups stay
    /// in the topic, in the source's own folder; a note's link from a topic's note stays there too.
    @Test func linksFromATopicsSubfolderAndNotesStayInTheTopic() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        let sub = Folder(name: "Sub", parentID: f.alphaID)
        let deep = BrowserTab.web(URL(string: "about:blank")!, title: "deep")
        let note = BrowserTab.note(path: "Topic note.md")
        f.state.mutateSpace(f.workID) {
            $0.folders.append(sub)
            $0.append(deep)
            $0.moveTab(deep.id, to: .folder(sub.id))
            $0.append(note)
            $0.moveTab(note.id, to: .folder(f.alphaID))
        }
        #expect(f.state.topicFolder(holding: deep.id, in: f.work) == f.alphaID)
        f.state.showTopic(topics.alpha, in: nil)
        f.state.putOnStage(deep.id, in: nil)
        func newest(_ action: () -> Void) throws -> BrowserTab {
            let before = Set(f.work.tabs.map(\.id))
            action()
            return try #require(f.work.tabs.first { !before.contains($0.id) })
        }
        let link = try newest { f.state.openInBackgroundTab(URL(string: "about:blank#l")!, spaceID: f.workID, after: deep.id) }
        #expect(link.folderID == sub.id)
        let popup = try newest {
            _ = f.state.openPopup(from: deep.id, spaceID: f.workID, configuration: WKWebViewConfiguration(),
                                  url: URL(string: "about:blank#p")!)
        }
        #expect(popup.folderID == sub.id)
        #expect(f.state.showsClassicTopic(in: nil))
        #expect(f.state.selectedTopic(in: nil)?.id == topics.alpha)
        #expect(f.state.stageTabID(in: nil) == popup.id)
        let fromNote = try newest { f.state.openLinkFromNote(URL(string: "about:blank#n")!, tabID: note.id, spaceID: f.workID) }
        #expect(fromNote.folderID == f.alphaID)
        #expect(f.state.showsClassicTopic(in: nil))
        #expect(f.state.stageTabID(in: nil) == fromNote.id)
        // A note in no topic: its link goes to the Tabs section, as before.
        let plainNote = BrowserTab.note(path: "Plain.md")
        f.state.mutateSpace(f.workID) { $0.append(plainNote) }
        let plain = try newest { f.state.openLinkFromNote(URL(string: "about:blank#q")!, tabID: plainNote.id, spaceID: f.workID) }
        #expect(plain.folderID == nil)
    }

    /// Tabs land in the shown topic only from the owner's own new tabs in that window (owner's
    /// ruling): Today's Note and Open in Space from a little window go to the Tabs section, and the
    /// classic topic view gives way to them.
    @Test func todaysNoteAndOpenInSpaceDontLandInTheShownTopic() async throws {
        let f = try make()
        defer {
            for little in f.state.little.windows { f.state.little.close(little) }
            finish(f)
        }
        let topics = try await writeTopics(f)
        f.state.showTopic(topics.alpha, in: nil)
        #expect(f.state.showsClassicTopic(in: nil))
        f.state.openTodayNote()
        let today = try #require(f.state.selectedSpace?.selectedTab)
        #expect(today.notePath == NoteFiles.todayPath())
        #expect(today.folderID == nil)
        #expect(!f.state.showsClassicTopic(in: nil))
        #expect(f.state.selectedTopic(in: nil)?.id == topics.alpha) // the window still knows its topic

        // A little window opened from Other, then "Open in Work" while Work shows its topic.
        f.state.little.staysOffScreen = true
        f.state.selectSpace(f.otherID)
        let little = try #require(f.state.little.open(URL(string: "http://127.0.0.1:9/")!))
        f.state.selectSpace(f.workID)
        f.state.showTopic(topics.alpha, in: nil)
        #expect(f.state.showsClassicTopic(in: nil))
        little.chosenSpaceID = f.workID
        let before = Set(f.work.tabs.map(\.id))
        f.state.little.openInSpace(little)
        let opened = try #require(f.work.tabs.first { !before.contains($0.id) })
        #expect(opened.folderID == nil)
        #expect(f.state.selectedSpace?.selectedTabID == opened.id)
        #expect(!f.state.showsClassicTopic(in: nil))
        // The palette's address is the owner's own new tab: it lands in the topic.
        f.state.showTopic(topics.alpha, in: nil)
        f.state.openInNewTab(URL(string: "about:blank#mine")!, intoShownTopic: true)
        #expect(f.state.selectedSpace?.selectedTab?.folderID == f.alphaID)
        #expect(f.state.showsClassicTopic(in: nil))
    }

    /// A relaunch keeps the classic topic view as saved: the first look at the threads folder
    /// comes after the window's selection is loaded, and must neither drop the view nor open its
    /// closed stage nor record a visit.
    @Test func launchKeepsTheClassicTopicViewWithItsStageClosed() async throws {
        let f = try make()
        var again: AppState?
        defer {
            if let again { TestAppState.shutDown(again) } else { TestAppState.shutDown(f.state) }
            try? FileManager.default.removeItem(at: f.root)
        }
        let topics = try await writeTopics(f)
        f.state.showTopic(topics.alpha, in: nil)
        f.state.closeStage(in: nil)
        #expect(f.state.selectedSpace?.selectedTabID == f.a1)
        TestAppState.shutDown(f.state)

        let state = TestAppState.make(root: f.root)
        again = state
        state.terminalHandleOverride = { _ in nil }
        state.threads.now = { Self.clock }
        // What the window does when it appears, before the threads folder was read.
        state.loadSelectedTab()
        #expect(frontRecord(state)?.classicTopicSpaces.contains(f.workID) == true)
        await state.threads.rescan()
        #expect(state.showsClassicTopic(in: nil))
        #expect(state.selectedTopic(in: nil)?.id == topics.alpha)
        #expect(!state.stageIsOpen(in: nil))
        #expect(state.selectedSpace?.selectedTabID == f.a1)
        let window = try #require(state.frontWindowID)
        #expect(state.topicMemory.visits(window: window).isEmpty)
    }

    /// The inbox's "went to it" follows what is on screen: entering a topic whose stage is closed
    /// shows only its stream, so a question its stage terminal asks stays in the inbox.
    @Test func enteringATopicWithItsStageClosedLeavesTheStageTerminalsQuestion() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f, alphaStage: f.aTerminal)
        f.state.showTopic(topics.alpha, in: nil)
        #expect(f.state.stageTabID(in: nil) == f.aTerminal)
        f.state.closeStage(in: nil)
        f.state.selectTab(f.loose)
        #expect(!f.state.showsClassicTopic(in: nil))
        let blocked = TerminalSignal.status([
            StatusRecord(id: "", state: .blocked, kind: .question, app: "claude-code", message: "Which branch?"),
        ])
        f.state.inbox.terminalSignal(blocked, tabID: f.aTerminal, spaceID: f.workID, foregroundProgram: "claude")
        #expect(f.state.inbox.inbox.visible.count == 1)
        // The topic row: the stage stays closed, so the terminal was not gone to.
        f.state.showTopic(topics.alpha, in: nil)
        #expect(f.state.selectedSpace?.selectedTabID == f.aTerminal)
        #expect(!f.state.stageIsOpen(in: nil))
        #expect(f.state.inbox.inbox.visible.count == 1)
        // Opening the stage on it is going there.
        f.state.putOnStage(f.aTerminal, in: nil)
        #expect(f.state.inbox.inbox.visible.isEmpty)
    }

    /// Closing the topic the classic window shows clears the window's flag, also when the topic
    /// had no tab (no selection follows to clear it).
    @Test func closingTheShownClassicTopicClearsTheFlag() async throws {
        let f = try make()
        defer { finish(f) }
        let id = try #require(f.state.newChat(in: nil))
        await f.state.topicEntry?.value
        #expect(f.state.showsClassicTopic(in: nil))
        #expect(f.state.selectedSpace?.selectedTabID == nil)
        await f.state.closeTopic(id)?.value
        #expect(frontRecord(f.state)?.classicTopicSpaces.contains(f.workID) == false)
    }

    /// ⌃⇧⇥ from the classic topic view (its stage tab is no row) goes to the last row, ⌃⇥ to the first.
    @Test func ctrlShiftTabFromTheClassicTopicViewGoesToTheLastRow() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        let extra = BrowserTab.web(URL(string: "about:blank")!, title: "Extra")
        f.state.mutateSpace(f.workID) { $0.append(extra) }
        f.state.showTopic(topics.alpha, in: nil)
        f.state.selectAdjacentTab(-1)
        #expect(f.state.selectedSpace?.selectedTabID == extra.id)
        f.state.showTopic(topics.alpha, in: nil)
        f.state.selectAdjacentTab(1)
        #expect(f.state.selectedSpace?.selectedTabID == f.loose)
    }

    /// ⌘W in the topic view with the stage closed closes nothing (the stage tab can't be seen), in
    /// classic and in focus; with the stage open it closes the stage tab as before.
    @Test func commandWWithTheStageClosedClosesNothing() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        f.state.showTopic(topics.alpha, in: nil)
        f.state.closeStage(in: nil)
        let count = f.work.tabs.count
        f.state.closeTabCommand()
        #expect(f.work.tabs.count == count)
        #expect(f.work.tab(f.a1) != nil)
        f.state.enterFocus(topics.alpha, in: nil)
        f.state.closeStage(in: nil)
        #expect(f.state.windowMode(in: nil) == .topics)
        f.state.closeTabCommand()
        #expect(f.work.tabs.count == count)
        f.state.putOnStage(f.a1, in: nil)
        f.state.closeTabCommand()
        #expect(f.work.tab(f.a1) == nil)
    }

    /// ⌘W closes the stage tab; the next pill to the right takes the stage and is selected.
    @Test func commandWClosesTheStageTabAndShowsTheNextPill() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        f.state.showTopic(topics.alpha, in: nil)
        f.state.putOnStage(f.a2, in: nil)
        f.state.closeTabCommand()
        #expect(f.work.tab(f.a2) == nil)
        #expect(f.state.stageTabID(in: nil) == f.aTerminal)
        #expect(f.state.stageIsOpen(in: nil))
        #expect(f.state.selectedSpace?.selectedTabID == f.aTerminal)
    }

    @Test func closingANonStagePillKeepsTheStage() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        f.state.showTopic(topics.alpha, in: nil)
        f.state.putOnStage(f.a2, in: nil)
        f.state.closeTab(f.a1)
        #expect(f.work.tab(f.a1) == nil)
        #expect(f.state.stageTabID(in: nil) == f.a2)
        #expect(f.state.selectedSpace?.selectedTabID == f.a2)
    }

    @Test func closingTheLastTopicTabKeepsTheTopicShown() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        // Classic topic view.
        f.state.showTopic(topics.beta, in: nil)
        #expect(f.state.showsClassicTopic(in: nil))
        f.state.closeTab(f.b1)
        #expect(f.work.tab(f.b1) == nil)
        #expect(f.state.showsClassicTopic(in: nil))
        #expect(f.state.selectedTopic(in: nil)?.id == topics.beta)
        #expect(f.state.stageTabID(in: nil) == nil)
        // Focus.
        let b2 = BrowserTab.web(URL(string: "about:blank")!, title: "b2")
        f.state.mutateSpace(f.workID) { space in
            space.append(b2)
            space.moveTab(b2.id, to: .folder(f.betaID))
        }
        f.state.enterFocus(topics.beta, in: nil)
        f.state.putOnStage(b2.id, in: nil)
        f.state.closeTab(b2.id)
        #expect(f.state.windowMode(in: nil) == .topics)
        #expect(f.state.selectedTopic(in: nil)?.id == topics.beta)
        #expect(f.state.stageTabID(in: nil) == nil)
    }

    /// The agent's close keeps today's rule: the first kept item takes the stage.
    @Test func anAgentsCloseIsUnchanged() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        f.state.showTopic(topics.alpha, in: nil)
        f.state.putOnStage(f.a2, in: nil)
        f.state.closeTab(f.a2, byAgent: true)
        #expect(f.state.stageTabID(in: nil) == f.a1)
    }

    @Test func closingABusyTerminalPillStillAsks() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        // A herdr-core terminal hangs under the tab: closing it asks, as for any tab.
        let line = String(decoding: try JSONSerialization.data(withJSONObject: ["seq": 1, "terminals": [
            ["address": "t1", "name": HerdrCore.terminalName(tabID: f.aTerminal), "parent": NSNull(), "state": "live",
             "labels": [String: String](), "status": NSNull(), "created_ms": 0],
            ["address": "t2", "name": "dev-server", "parent": "t1", "state": "live",
             "labels": [String: String](), "status": NSNull(), "created_ms": 1],
        ]]), as: UTF8.self)
        f.state.herdr.feed(line: line)
        var asked: [String] = []
        f.state.askToCloseTerminals = { asked.append($1); return false }
        f.state.showTopic(topics.alpha, in: nil)
        f.state.putOnStage(f.aTerminal, in: nil)
        f.state.closeTab(f.aTerminal)
        #expect(asked.count == 1)
        #expect(f.work.tab(f.aTerminal) != nil)
        #expect(f.state.stageTabID(in: nil) == f.aTerminal)
    }

    /// New Chat in classic: an untitled topic ("New chat HH:mm") on a new folder of the same name,
    /// shown once listed in the classic topic view (no focus, the sidebar stays), with the keyboard
    /// asked for its chat box.
    @Test func newChatInClassicShowsItInTheClassicTopicView() async throws {
        let f = try make()
        defer { finish(f) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        let expected = "New chat " + formatter.string(from: Self.clock)
        let id = try #require(f.state.newChat(in: nil))
        #expect(f.state.chatFocusTopic == id)
        await f.state.topicEntry?.value
        let thread = try #require(f.state.threads.threads.first { $0.id == id })
        #expect(thread.title == expected)
        #expect(TopicRules.isTopic(thread))
        guard case .resolved(let spaceID, let folderID) = thread.pointer else {
            Issue.record("not on a folder: \(thread.pointer)")
            return
        }
        #expect(spaceID == f.workID)
        #expect(f.work.folder(folderID)?.name == expected)
        #expect(f.state.windowMode(in: nil) == .classic)
        #expect(f.state.showsClassicTopic(in: nil))
        #expect(f.state.browserLayout(in: nil) == .topics)
        #expect(f.state.selectedTopic(in: nil)?.id == id)
        #expect(!f.state.sidebarHidden(in: nil))
        #expect(f.state.chatFocusTopic == id)
        // ⌘T there lands in the new topic and goes on its stage.
        f.state.openHome()
        let home = try #require(f.state.selectedSpace?.selectedTab)
        #expect(home.isHome && home.folderID == folderID)
        #expect(f.state.stageTabID(in: nil) == home.id)
        #expect(f.state.showsClassicTopic(in: nil))
    }

    /// New Chat in focus enters focus on the new topic.
    @Test func newChatInFocusEntersFocusOnIt() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        f.state.enterFocus(topics.alpha, in: nil)
        let id = try #require(f.state.newChat(in: nil))
        await f.state.topicEntry?.value
        #expect(f.state.windowMode(in: nil) == .topics)
        #expect(f.state.selectedTopic(in: nil)?.id == id)
        #expect(f.state.sidebarHidden(in: nil))
        #expect(f.state.chatFocusTopic == id)
    }

    /// New Chat needs the Space's Topics: off, it makes nothing (and the menu, button and palette are off).
    @Test func newChatNeedsTopics() async throws {
        let f = try make(topicsEnabled: false)
        defer { finish(f) }
        #expect(!f.state.newChatAvailable(in: nil))
        let folders = f.work.folders.count
        #expect(f.state.newChat(in: nil) == nil)
        await f.state.topicEntry?.value
        #expect(f.work.folders.count == folders)
        let files = try FileManager.default.contentsOfDirectory(atPath: f.threads.path)
        #expect(files.isEmpty)
        #expect(f.state.chatFocusTopic == nil)
        #expect(f.state.windowMode(in: nil) == .classic)
        let ids = PaletteResults.items(for: "", mode: .newTab, state: f.state).map(\.id)
        #expect(!ids.contains("cmd-new-chat"))
        f.state.mutateSpace(f.workID) { $0.topicsEnabled = true }
        #expect(PaletteResults.items(for: "", mode: .newTab, state: f.state).map(\.id).contains("cmd-new-chat"))
    }

    /// New Chat shows its topic in the window it was given when it was asked, not in whichever
    /// window is in front once the scan is done.
    @Test func newChatResolvesItsWindowAtOnce() async throws {
        let f = try make()
        defer { finish(f) }
        let first = try #require(f.state.frontWindowID)
        let id = try #require(f.state.newChat(in: nil))
        let second = f.state.addWindow()
        f.state.activateWindow(second)
        await f.state.topicEntry?.value
        #expect(f.state.showsClassicTopic(in: first))
        #expect(!f.state.showsClassicTopic(in: second))
        #expect(f.state.selectedTopic(in: first)?.id == id)
    }

    /// A second New Chat before the first one's scan finished: the first entry is cancelled, the
    /// second topic is the one entered and the one whose chat box gets the keyboard.
    @Test func secondNewChatCancelsTheFirstEntry() async throws {
        let f = try make()
        defer { finish(f) }
        _ = try #require(f.state.newChat(in: nil))
        let firstEntry = try #require(f.state.topicEntry)
        f.state.threads.now = { Self.clock.addingTimeInterval(60) }
        let second = try #require(f.state.newChat(in: nil))
        #expect(firstEntry.isCancelled)
        #expect(f.state.chatFocusTopic == second)
        await f.state.topicEntry?.value
        #expect(f.state.selectedTopic(in: nil)?.id == second)
        #expect(f.state.chatFocusTopic == second)
    }

    /// New Chat whose focus can't be entered (Topics went off before the scan was done): nobody
    /// keeps a request for the keyboard.
    @Test func newChatThatIsNotEnteredDropsTheKeyboardRequest() async throws {
        let f = try make()
        defer { finish(f) }
        let id = try #require(f.state.newChat(in: nil))
        #expect(f.state.chatFocusTopic == id)
        f.state.mutateSpace(f.workID) { $0.topicsEnabled = false }
        await f.state.topicEntry?.value
        #expect(f.state.windowMode(in: nil) == .classic)
        #expect(f.state.chatFocusTopic == nil)
    }

    /// Topics switched off for the Space a window is focused in: focus ends properly there, in the
    /// front window and in a background one (record classic, sidebar as it was, nothing
    /// remembered), and stays ended when Topics come back on (classic then shows the topic its
    /// tab belongs to).
    @Test func focusEndsWhenTopicsGoOff() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        let first = try #require(f.state.frontWindowID)
        let second = f.state.addWindow()
        f.state.activateWindow(second)
        f.state.setFrontSidebarHidden(true)
        #expect(f.state.enterFocus(topics.beta, in: second) == .entered)
        f.state.activateWindow(first)
        #expect(f.state.enterFocus(topics.alpha, in: first) == .entered)
        #expect(f.state.sidebarHidden(in: first) && f.state.sidebarHidden(in: second))
        f.state.mutateSpace(f.workID) { $0.topicsEnabled = false }
        for (id, hidden) in [(first, false), (second, true)] {
            let record = try #require(f.state.windows.first { $0.id == id })
            #expect(record.mode == .classic)
            #expect(f.state.sidebarHidden(in: id) == hidden)
        }
        #expect(f.state.windowsForSaving().allSatisfy { $0.sidebarHiddenBeforeFocus == nil })
        f.state.mutateSpace(f.workID) { $0.topicsEnabled = true }
        #expect(f.state.windowMode(in: first) == .classic && f.state.windowMode(in: second) == .classic)
        // Classic doesn't keep showing a topic through it, but the front window's tab is now
        // Alpha's hidden item again, so it shows Alpha (as any classic window whose tab is a
        // topic's); the background window keeps its record as it is until it comes forward.
        #expect(f.state.showsClassicTopic(in: first))
        #expect(f.state.selectedTopic(in: first)?.id == topics.alpha)
        #expect(!f.state.showsClassicTopic(in: second))
    }

    /// A Space switch to a Space with Topics off ends focus: record classic, the sidebar back as it
    /// was (here: hidden), nothing remembered; going back to the topic's Space stays classic.
    @Test func focusEndsOnASwitchToASpaceWithTopicsOff() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        f.state.setFrontSidebarHidden(true)
        #expect(f.state.enterFocus(topics.alpha, in: nil) == .entered)
        f.state.userSelectSpace(f.otherID)
        let front = try #require(f.state.frontWindowID)
        #expect(f.state.windows.first { $0.id == front }?.mode == .classic)
        #expect(f.state.sidebarHidden(in: nil))
        #expect(f.state.windowsForSaving().first?.sidebarHiddenBeforeFocus == nil)
        f.state.userSelectSpace(f.workID)
        #expect(f.state.windowMode(in: nil) == .classic)
    }

    // MARK: - Entering

    @Test func enterTopicSelectsStageAndRecordsVisit() async throws {
        let f = try make()
        defer { finish(f) }
        let (alpha, beta) = try await writeTopics(f, alphaStage: f.a2)
        f.state.setWindowMode(.topics, in: nil)
        let listed: Set<UUID> = Set(f.state.topicGroups(in: nil).flatMap(\.topics).map(\.id))
        #expect(listed == [alpha, beta])

        #expect(f.state.enterTopic(alpha, in: nil) == .entered)
        #expect(f.state.selectedTopic(in: nil)?.id == alpha)
        // The file's `stage` is the stage, and it is the window's selected tab.
        #expect(f.work.selectedTabID == f.a2)
        #expect(f.state.stageTabID(in: nil) == f.a2)
        #expect(f.state.topicMemory.places[alpha]?.stageTabID == f.a2)
        #expect(f.state.stageIsOpen(in: nil))
        let window = try #require(f.state.frontWindowID)
        #expect(!f.state.topicMemory.canGoBack(window: window))

        // Beta has no `stage`: its first kept item.
        #expect(f.state.enterTopic(beta, in: nil) == .entered)
        #expect(f.work.selectedTabID == f.b1)
        #expect(f.state.topicMemory.canGoBack(window: window))
    }

    @Test func enterTopicWithoutFolderRefuses() async throws {
        let f = try make()
        defer { finish(f) }
        try writeThread(f, "nofolder.md", title: "No folder", fields: [.topic: "true", .space: "Work", .spaceID: f.workID.uuidString])
        try writeThread(f, "plain.md", title: "Plain", fields: [.space: "Work", .spaceID: f.workID.uuidString,
                                                                  .folder: "Alpha", .folderID: f.alphaID.uuidString])
        await f.state.threads.rescan()
        let noFolder = try #require(f.state.threads.threads.first { $0.title == "No folder" })
        let plain = try #require(f.state.threads.threads.first { $0.title == "Plain" })
        #expect(f.state.enterTopic(noFolder.id, in: nil) == .noFolder)
        #expect(f.state.enterTopic(plain.id, in: nil) == .notATopic)
        #expect(f.state.enterTopic(UUID(), in: nil) == .notATopic)
        #expect(f.work.selectedTabID == f.loose)
        #expect(f.state.selectedTopic(in: nil) == nil)
    }

    /// Entering is not a move (R-10): the file isn't written, so the sidebar's order stays.
    @Test func enterTopicKeepsGroupOrder() async throws {
        let f = try make()
        defer { finish(f) }
        let (alpha, beta) = try await writeTopics(f)
        let before = f.state.topicGroups(in: nil)
        let bytes = text(f.threads.appending(path: "beta.md"))
        let alphaBytes = text(f.threads.appending(path: "alpha.md"))
        #expect(f.state.enterTopic(beta, in: nil) == .entered)
        #expect(f.state.enterTopic(alpha, in: nil) == .entered)
        await f.state.threads.rescan()
        #expect(text(f.threads.appending(path: "beta.md")) == bytes)
        #expect(text(f.threads.appending(path: "alpha.md")) == alphaBytes)
        #expect(f.state.topicGroups(in: nil).map { $0.topics.map(\.id) } == before.map { $0.topics.map(\.id) })
    }

    @Test func switchingKeepsEachTopicsStageAndDraft() async throws {
        let f = try make()
        defer { finish(f) }
        let (alpha, beta) = try await writeTopics(f)
        f.state.setWindowMode(.topics, in: nil)
        #expect(f.state.enterTopic(alpha, in: nil) == .entered)
        #expect(f.work.selectedTabID == f.a1)
        f.state.putOnStage(f.a2, in: nil)
        #expect(f.work.selectedTabID == f.a2)
        #expect(f.state.stageIsOpen(in: nil))

        #expect(f.state.enterTopic(beta, in: nil) == .entered)
        f.state.closeStage(in: nil)
        #expect(!f.state.stageIsOpen(in: nil))
        // The selected tab stays the stage item.
        #expect(f.work.selectedTabID == f.b1)

        #expect(f.state.enterTopic(alpha, in: nil) == .entered)
        #expect(f.work.selectedTabID == f.a2)
        #expect(f.state.stageIsOpen(in: nil))
        #expect(f.state.enterTopic(beta, in: nil) == .entered)
        #expect(f.work.selectedTabID == f.b1)
        #expect(!f.state.stageIsOpen(in: nil))
        // The draft and the stream's place live in the topic agent's page (plan 2), not here.
    }

    @Test func backForwardBetweenTopics() async throws {
        let f = try make()
        defer { finish(f) }
        let (alpha, beta) = try await writeTopics(f)
        _ = f.state.enterTopic(alpha, in: nil)
        _ = f.state.enterTopic(beta, in: nil)
        f.state.topicBack(in: nil)
        #expect(f.state.selectedTopic(in: nil)?.id == alpha)
        #expect(f.work.selectedTabID == f.a1)
        f.state.topicBack(in: nil) // nothing further back
        #expect(f.state.selectedTopic(in: nil)?.id == alpha)
        f.state.topicForward(in: nil)
        #expect(f.state.selectedTopic(in: nil)?.id == beta)
        #expect(f.work.selectedTabID == f.b1)
    }

    // MARK: - Making

    @Test func makeTopicCreatesFolderAndFile() async throws {
        let f = try make()
        defer { finish(f) }
        f.state.setWindowMode(.topics, in: nil)
        #expect(f.state.makeTopic(line: "   ", in: nil) == nil)
        #expect(f.work.folders.count == 2)

        let long = "PLAT-460 " + String(repeating: "x", count: 80)
        let id = try #require(f.state.makeTopic(line: long, in: nil))
        let folder = try #require(f.work.folders.first { $0.id != f.alphaID && $0.id != f.betaID })
        #expect(folder.name == String(long.prefix(60)))
        await f.state.topicEntry?.value
        let topic = try #require(f.state.threads.threads.first { $0.id == id })
        #expect(TopicRules.isTopic(topic))
        #expect(topic.pointer == .resolved(spaceID: f.workID, folderID: folder.id))
        #expect(f.state.selectedTopic(in: nil)?.id == id)
    }

    @Test func makeTopicFromFolderAddsKey() async throws {
        let f = try make()
        defer { finish(f) }
        // A plain thread on Alpha becomes its topic (no second file).
        let plain = try writeThread(f, "plain.md", title: "Plain", fields: [.space: "Work", .spaceID: f.workID.uuidString,
                                                                              .folder: "Alpha", .folderID: f.alphaID.uuidString])
        await f.state.threads.rescan()
        let made = await f.state.makeTopic(fromFolder: f.alphaID, in: f.workID)?.value
        let thread = try #require(f.state.threads.threads.first { $0.title == "Plain" })
        #expect(made == thread.id)
        #expect(TopicRules.isTopic(thread))
        #expect(text(plain).contains("topic: true"))
        #expect(f.state.threads.threads.count == 1)

        // Beta has no thread: a new topic file named after the folder.
        let beta = await f.state.makeTopic(fromFolder: f.betaID, in: f.workID)?.value
        let betaTopic = try #require(f.state.threads.threads.first { $0.id == beta })
        #expect(betaTopic.title == "Beta")
        #expect(betaTopic.pointer == .resolved(spaceID: f.workID, folderID: f.betaID))

        // A thread with a Space and no folder gets one named after its title.
        try writeThread(f, "loose.md", title: "Loose thread", fields: [.space: "Work", .spaceID: f.workID.uuidString])
        await f.state.threads.rescan()
        let loose = try #require(f.state.threads.threads.first { $0.title == "Loose thread" })
        await f.state.makeTopic(fromThread: loose.id)?.value
        let after = try #require(f.state.threads.threads.first { $0.id == loose.id })
        let folder = try #require(f.work.folders.first { $0.name == "Loose thread" })
        #expect(TopicRules.isTopic(after))
        #expect(after.pointer == .resolved(spaceID: f.workID, folderID: folder.id))
    }

    // MARK: - Make Topic from a tab or terminal (spec 2026-12-10, item 1)

    /// A Tabs row before and after Loose: Tabs is "Before", "Loose", "After".
    func surroundLoose(_ f: Fixture) -> (before: UUID, after: UUID) {
        let before = BrowserTab.web(URL(string: "about:blank")!, title: "Before")
        let after = BrowserTab.web(URL(string: "about:blank")!, title: "After")
        f.state.mutateSpace(f.workID) { space in
            space.tabs.insert(before, at: 0)
            space.append(after)
        }
        return (before.id, after.id)
    }

    func newFolder(_ f: Fixture, holding tabID: UUID) throws -> Folder {
        let id = try #require(f.work.tab(tabID)?.folderID)
        return try #require(f.work.folder(id))
    }

    @Test func makeTopicFromATabPutsItInANewFolderWhereItWas() async throws {
        let f = try make()
        defer { finish(f) }
        let around = surroundLoose(f)
        #expect(f.state.canMakeTopic(fromTab: f.loose, in: f.workID))
        let made = try #require(f.state.makeTopic(fromTab: f.loose, in: nil))
        let folder = try newFolder(f, holding: f.loose)
        #expect(folder.parentID == nil)
        #expect(f.work.sidebarEntries(in: .open) == [.item(.tab(around.before)), .folder(folder.id), .item(.tab(around.after))])
        let id = try #require(await made.value)
        let topic = try #require(f.state.threads.threads.first { $0.id == id })
        #expect(TopicRules.isTopic(topic))
        #expect(topic.pointer == .resolved(spaceID: f.workID, folderID: folder.id))
        // The topic's folder is now a topic's: the classic list leaves it out, the rows stay.
        #expect(f.state.classicEntries(in: .open, space: f.work) == [.item(.tab(around.before)), .item(.tab(around.after))])
        #expect(!f.state.canMakeTopic(fromTab: f.loose, in: f.workID))
    }

    @Test func makeTopicFromATabNamesTheTopicAfterTheTab() async throws {
        let f = try make()
        defer { finish(f) }
        let made = try #require(f.state.makeTopic(fromTab: f.loose, in: nil))
        let id = try #require(await made.value)
        let topic = try #require(f.state.threads.threads.first { $0.id == id })
        let folder = try newFolder(f, holding: f.loose)
        #expect(folder.name == "Loose")
        #expect(topic.title == folder.name)
        #expect(!topic.title.hasPrefix("New chat"))
    }

    @Test func makeTopicFromATerminalUsesItsOwnProject() async throws {
        let f = try make()
        defer { finish(f) }
        let web = Project(name: "web", path: "~/web"), api = Project(name: "api", path: "~/api")
        f.state.mutateSpace(f.workID) { space in
            space.projects = [web, api]
            if let index = space.folders.firstIndex(where: { $0.id == f.alphaID }) { space.folders[index].projectID = web.id }
            space.updateTab(f.aTerminal) { $0.projectID = api.id }
        }
        let made = try #require(f.state.makeTopic(fromTab: f.aTerminal, in: nil))
        let folder = try newFolder(f, holding: f.aTerminal)
        #expect(folder.parentID == f.alphaID)
        #expect(folder.projectID == api.id)
        #expect(f.work.childFolders(of: f.alphaID).map(\.id) == [folder.id])
        // The rest of Alpha stays where it was.
        #expect(f.work.tab(f.a1)?.folderID == f.alphaID)
        _ = await made.value

        // A terminal in its folder's own project: the new folder inherits it, no project of its own.
        let second = BrowserTab.terminal(workingDirectory: "~/web")
        f.state.mutateSpace(f.workID) { space in
            var tab = second
            tab.projectID = web.id
            space.append(tab)
            space.moveTab(tab.id, to: .folder(f.betaID))
            if let index = space.folders.firstIndex(where: { $0.id == f.betaID }) { space.folders[index].projectID = web.id }
        }
        _ = await f.state.makeTopic(fromTab: second.id, in: nil)?.value
        #expect(try newFolder(f, holding: second.id).projectID == nil)
    }

    @Test func makeTopicFromATabShowsItOnTheStage() async throws {
        let f = try make()
        defer { finish(f) }
        let made = try #require(f.state.makeTopic(fromTab: f.loose, in: nil))
        let id = try #require(await made.value)
        #expect(f.state.showsClassicTopic(in: nil))
        #expect(f.state.selectedTopic(in: nil)?.id == id)
        #expect(f.state.stageTabID(in: nil) == f.loose)
        #expect(f.state.stageIsOpen(in: nil))
        #expect(f.work.selectedTabID == f.loose)
    }

    @Test func makeTopicFromASplitTakesTheWholeSplit() async throws {
        let f = try make()
        defer { finish(f) }
        let around = surroundLoose(f)
        let beside = BrowserTab.web(URL(string: "about:blank")!, title: "Beside")
        f.state.mutateSpace(f.workID) { space in
            space.append(beside)
            _ = space.split(beside.id, beside: f.loose, edge: .right)
        }
        let made = try #require(f.state.makeTopic(fromTab: beside.id, in: nil))
        let folder = try newFolder(f, holding: f.loose)
        #expect(f.work.tab(beside.id)?.folderID == folder.id)
        #expect(f.work.splitGroup(containing: f.loose)?.root.tabIDs.contains(beside.id) == true)
        #expect(f.work.sidebarEntries(in: .open) == [.item(.tab(around.before)), .folder(folder.id), .item(.tab(around.after))])
        #expect(folder.name == "Beside")
        _ = try #require(await made.value)
        #expect(f.state.stageTabID(in: nil) == beside.id)
    }

    @Test func makeTopicFromATabRollsBackWhenTheFileCantBeWritten() async throws {
        let f = try make()
        defer { finish(f) }
        // The threads folder is a file now: `createTopic` can't write (`.failed`).
        try FileManager.default.removeItem(at: f.threads)
        try Data("not a folder".utf8).write(to: f.threads)
        let snapshot = f.work
        #expect(f.state.canMakeTopic(fromTab: f.loose, in: f.workID))
        #expect(f.state.makeTopic(fromTab: f.loose, in: nil) == nil)
        #expect(f.work == snapshot)
        #expect(f.work.folders.count == 2)
        #expect(f.work.tab(f.loose)?.folderID == nil)
    }

    @Test func makeTopicIsNotOfferedInsideATopicOrForAFavorite() async throws {
        let f = try make()
        defer { finish(f) }
        _ = try await writeTopics(f)
        // A topic's tab, also in a subfolder of the topic's folder.
        #expect(!f.state.canMakeTopic(fromTab: f.a1, in: f.workID))
        #expect(!f.state.canMakeTopic(fromTab: f.b1, in: f.workID))
        let sub = Folder(name: "Sub", parentID: f.alphaID)
        let deep = BrowserTab.web(URL(string: "about:blank")!, title: "Deep")
        f.state.mutateSpace(f.workID) { space in
            space.folders.append(sub)
            space.append(deep)
            space.moveTab(deep.id, to: .folder(sub.id))
        }
        #expect(!f.state.canMakeTopic(fromTab: deep.id, in: f.workID))
        #expect(f.state.makeTopic(fromTab: deep.id, in: nil) == nil)
        #expect(f.work.tab(deep.id)?.folderID == sub.id)

        let favorite = BrowserTab.web(URL(string: "https://fav.example.com/")!, title: "Fav")
        f.state.mutateSpace(f.workID) { space in
            space.append(favorite)
            _ = space.makeFavorite(favorite.id)
        }
        #expect(f.work.tab(favorite.id)?.isFavorite == true)
        #expect(!f.state.canMakeTopic(fromTab: favorite.id, in: f.workID))
        let folders = f.work.folders
        #expect(f.state.makeTopic(fromTab: favorite.id, in: nil) == nil)
        #expect(f.work.folders == folders)
    }

    @Test func makeTopicFromATabBesideATopicsFolderWorks() async throws {
        let f = try make()
        defer { finish(f) }
        // Outer holds the topic folder Alpha and a plain tab.
        let outer = Folder(name: "Outer")
        let plain = BrowserTab.web(URL(string: "about:blank")!, title: "Plain")
        f.state.mutateSpace(f.workID) { space in
            space.folders.append(outer)
            space.moveFolder(f.alphaID, into: outer.id)
            space.append(plain)
            space.moveTab(plain.id, to: .folder(outer.id))
        }
        _ = try await writeTopics(f)
        #expect(f.state.canMakeTopic(fromTab: plain.id, in: f.workID))
        let made = try #require(f.state.makeTopic(fromTab: plain.id, in: nil))
        let id = try #require(await made.value)
        let folder = try newFolder(f, holding: plain.id)
        #expect(folder.parentID == outer.id)
        #expect(f.work.childFolders(of: outer.id).map(\.id) == [f.alphaID, folder.id])
        #expect(f.state.threads.threads.first { $0.id == id }.map(TopicRules.isTopic) == true)
    }

    @Test func makeTopicIsNotOfferedWithTopicsOff() async throws {
        let f = try make(topicsEnabled: false)
        defer { finish(f) }
        #expect(!f.state.canMakeTopic(fromTab: f.loose, in: f.workID))
        #expect(f.state.makeTopic(fromTab: f.loose, in: nil) == nil)
        #expect(f.work.folders.count == 2)
        #expect(f.work.tab(f.loose)?.folderID == nil)
    }

    // MARK: - Closing

    @Test func closeTopicAsksForRunningTerminal() async throws {
        let f = try make()
        defer { finish(f) }
        let (alpha, _) = try await writeTopics(f)
        let fake = FakeTerminal()
        fake.foregroundProgram = "claude"
        let terminalID = f.aTerminal
        f.state.terminalHandleOverride = { $0 == terminalID ? fake : nil }
        var asked: [String] = []
        f.state.askToCloseTerminals = { asked.append($1); return false }
        #expect(f.state.closeTopic(alpha) == nil)
        #expect(asked.count == 1 && asked[0].contains("claude"))
        #expect(f.work.tab(f.aTerminal) != nil)
        #expect(f.state.threads.threads.first { $0.id == alpha }?.path == "alpha.md")

        f.state.askToCloseTerminals = { asked.append($1); return true }
        await f.state.closeTopic(alpha)?.value
        #expect(asked.count == 2)
        #expect(f.work.tab(f.aTerminal) == nil)
    }

    @Test func closeTopicClosesFolderTabsAndForgets() async throws {
        let f = try make()
        defer { finish(f) }
        let (alpha, beta) = try await writeTopics(f)
        _ = f.state.enterTopic(alpha, in: nil)
        _ = f.state.enterTopic(beta, in: nil)
        _ = f.state.enterTopic(alpha, in: nil)
        await f.state.closeTopic(alpha)?.value
        #expect(f.state.threads.threads.first { $0.id == alpha }?.path.hasPrefix("Closed/") == true)
        for tab in [f.a1, f.a2, f.aTerminal] { #expect(f.work.tab(tab) == nil) }
        #expect(f.work.tab(f.b1) != nil && f.work.tab(f.loose) != nil)
        #expect(f.state.topicMemory.places[alpha] == nil)
        #expect(f.state.selectedTopic(in: nil) == nil)
        let window = try #require(f.state.frontWindowID)
        #expect(!f.state.topicMemory.canGoBack(window: window))
        // The selection is not left on a closed tab.
        #expect(f.work.selectedTabID.map { f.work.tab($0) != nil } ?? true)
    }

    @Test func topicFollowsOutsideEdit() async throws {
        let f = try make()
        defer { finish(f) }
        let (alpha, _) = try await writeTopics(f)
        _ = f.state.enterTopic(alpha, in: nil)
        f.state.putOnStage(f.a2, in: nil)
        let file = f.threads.appending(path: "alpha.md")
        try Data(text(file).replacingOccurrences(of: "# Alpha topic", with: "# Alpha renamed").utf8).write(to: file)
        await f.state.threads.rescan()
        #expect(f.state.selectedTopic(in: nil)?.title == "Alpha renamed")
        #expect(f.state.topicMemory.places[alpha]?.stageTabID == f.a2)
        #expect(f.state.stageTabID(in: nil) == f.a2)
    }

    /// A Space switch in topic mode shows the Space's topic's stage, not the tab it last had.
    @Test func spaceSwitchInTopicModeRepinsTheStage() async throws {
        let f = try make()
        defer { finish(f) }
        // Other has Topics on too: a switch to a Space with Topics off ends focus.
        f.state.mutateSpace(f.otherID) { $0.topicsEnabled = true }
        let (alpha, _) = try await writeTopics(f, alphaStage: f.a2)
        f.state.setWindowMode(.topics, in: nil)
        #expect(f.state.enterTopic(alpha, in: nil) == .entered)
        f.state.userSelectSpace(f.otherID)
        // While away, Work's selection moved to a tab from outside the topic (a classic-era tab).
        f.state.mutateSpace(f.workID) { $0.selectedTabID = f.loose }
        f.state.userSelectSpace(f.workID)
        #expect(f.work.selectedTabID == f.a2)
        #expect(f.work.selectedTabID == f.state.stageTabID(in: nil))
    }

    /// The selected tab is taken by another window but the topic's own stage is free: the stage,
    /// not nothing.
    @Test func spaceSwitchPrefersTheFreeStageOverNothing() async throws {
        let f = try make()
        defer { finish(f) }
        // Other has Topics on too: a switch to a Space with Topics off ends focus.
        f.state.mutateSpace(f.otherID) { $0.topicsEnabled = true }
        let (alpha, _) = try await writeTopics(f, alphaStage: f.a2)
        let first = try #require(f.state.frontWindowID)
        f.state.setWindowMode(.topics, in: first)
        #expect(f.state.enterTopic(alpha, in: first) == .entered)
        f.state.userSelectSpace(f.otherID)
        f.state.mutateSpace(f.workID) { $0.selectedTabID = f.loose }
        // A classic window shows Loose.
        let second = f.state.addWindow()
        f.state.activateWindow(second)
        f.state.userSelectSpace(f.workID)
        f.state.selectTab(f.loose)
        f.state.activateWindow(first)
        f.state.userSelectSpace(f.workID)
        #expect(f.work.selectedTabID == f.a2)
        #expect(f.state.shownTabIDs(in: second) == [f.loose])
    }

    /// Topics switched on for the Space doesn't put a classic window into focus or move its
    /// selection: focus is entered by the owner only.
    @Test func topicsSwitchedOnLeavesTheWindowClassic() async throws {
        let f = try make(topicsEnabled: false)
        defer { finish(f) }
        let (alpha, _) = try await writeTopics(f, alphaStage: f.a2)
        f.state.setWindowMode(.topics, in: nil)
        #expect(f.state.windowMode(in: nil) == .classic)
        #expect(f.state.enterTopic(alpha, in: nil) == .entered)
        f.state.selectTab(f.loose) // classic: any tab
        #expect(f.work.selectedTabID == f.loose)
        f.state.mutateSpace(f.workID) { $0.topicsEnabled = true }
        #expect(f.state.windowMode(in: nil) == .classic)
        #expect(f.work.selectedTabID == f.loose)
    }

    // MARK: - Two windows

    /// R-8: the stage is the topic's, one place per tab: the front window has it live, the other
    /// says it is shown elsewhere and never shows a tab from outside the topic.
    @Test func stageInTwoWindowsFollowsFront() async throws {
        let f = try make()
        defer { finish(f) }
        let (alpha, _) = try await writeTopics(f, alphaStage: f.a2)
        let first = try #require(f.state.frontWindowID)
        f.state.setWindowMode(.topics, in: first)
        #expect(f.state.enterTopic(alpha, in: first) == .entered)

        let second = f.state.addWindow()
        f.state.activateWindow(second)
        f.state.setWindowMode(.topics, in: second)
        #expect(f.state.enterTopic(alpha, in: second) == .entered)
        // The front (second) has the stage; the first shows nothing rather than a free tab.
        #expect(f.work.selectedTabID == f.a2)
        #expect(f.state.shownTabIDs(in: first).isEmpty)
        #expect(f.state.stageShownElsewhere(in: first))
        #expect(!f.state.stageShownElsewhere(in: second))

        // The first window coming forward does not take the stage by itself.
        f.state.activateWindow(first)
        #expect(f.state.shownTabIDs(in: first).isEmpty)
        #expect(f.state.stageShownElsewhere(in: first))
        #expect(f.state.shownTabIDs(in: second) == [f.a2])
        // "Show it here" does.
        f.state.bringStageHere(in: first)
        #expect(f.state.frontWindowID == first)
        #expect(f.state.shownTabIDs(in: first) == [f.a2])
        #expect(f.state.stageShownElsewhere(in: second))
        #expect(f.state.shownTabIDs(in: second).isEmpty)

        // putOnStage from the background window: live in the front one, which shows the topic.
        f.state.putOnStage(f.a1, in: second)
        #expect(f.state.shownTabIDs(in: first) == [f.a1])
        #expect(f.state.shownTabIDs(in: second).isEmpty)
        // Never a tab from outside the topic in either.
        let topicTabs: Set<UUID> = [f.a1, f.a2, f.aTerminal]
        #expect(f.state.shownTabIDs(in: second).isSubset(of: topicTabs))
    }

    @Test func putOnStageGoesToMostRecentlyFrontWindowShowingTopic() async throws {
        let f = try make()
        defer { finish(f) }
        let (alpha, beta) = try await writeTopics(f)
        let first = try #require(f.state.frontWindowID)
        f.state.setWindowMode(.topics, in: first)
        _ = f.state.enterTopic(alpha, in: first)
        let second = f.state.addWindow()
        f.state.activateWindow(second)
        f.state.setWindowMode(.topics, in: second)
        _ = f.state.enterTopic(beta, in: second)
        // The front shows Beta; Alpha's item goes live in the first window (it shows Alpha).
        f.state.putOnStage(f.a2, in: first)
        #expect(f.state.shownTabIDs(in: first) == [f.a2])
        #expect(f.work.selectedTabID == f.b1)
    }

    // MARK: - One-off pages

    @Test func keepOneOffClearsTheMark() throws {
        let f = try make()
        defer { finish(f) }
        f.state.mutateSpace(f.workID) { space in
            if let i = space.tabs.firstIndex(where: { $0.id == f.a2 }) { space.tabs[i].isOneOff = true }
        }
        f.state.keepOneOff(f.a2)
        #expect(f.work.tab(f.a2)?.isOneOff == false)
    }

    func newest(_ f: Fixture, _ action: () -> Void) throws -> BrowserTab {
        let before = Set(f.work.tabs.map(\.id))
        action()
        return try #require(f.work.tabs.first { !before.contains($0.id) })
    }

    /// A ⌘-click and a pop-up from a topic's page open one-off pages; from a page in no topic, kept ones.
    @Test func linkFromTopicPageOpensOneOff() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        f.state.showTopic(topics.alpha, in: nil)
        let link = try newest(f) { f.state.openInBackgroundTab(URL(string: "about:blank#l")!, spaceID: f.workID, after: f.a1) }
        #expect(link.folderID == f.alphaID && link.isOneOff)
        let popup = try newest(f) {
            _ = f.state.openPopup(from: f.a1, spaceID: f.workID, configuration: WKWebViewConfiguration(),
                                  url: URL(string: "about:blank#p")!)
        }
        #expect(popup.folderID == f.alphaID && popup.isOneOff)
        // From a page in no topic: the Tabs section, kept.
        f.state.selectTab(f.loose)
        let plainLink = try newest(f) { f.state.openInBackgroundTab(URL(string: "about:blank#m")!, spaceID: f.workID, after: f.loose) }
        #expect(plainLink.folderID == nil && !plainLink.isOneOff)
        let plainPopup = try newest(f) {
            _ = f.state.openPopup(from: f.loose, spaceID: f.workID, configuration: WKWebViewConfiguration(),
                                  url: URL(string: "about:blank#q")!)
        }
        #expect(plainPopup.folderID == nil && !plainPopup.isOneOff)
    }

    // MARK: - Terminals that stay (herdr-core)

    /// The topic view's note: herdr-core off and a terminal tab in the topic. A topic with no
    /// terminal, or herdr-core on, says nothing.
    @Test func topicSaysTerminalsEndOnQuit() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        let alpha = try #require(f.state.threads.threads.first { $0.id == topics.alpha })
        let beta = try #require(f.state.threads.threads.first { $0.id == topics.beta })
        #expect(f.state.topicTerminalsEndOnQuit(alpha))
        #expect(!f.state.topicTerminalsEndOnQuit(beta))
        f.state.herdrLocator = { "/private/tmp/sg-no-hc/hc" }
        f.state.updateSettings { $0.terminalUsesHerdrCore = true }
        #expect(!f.state.topicTerminalsEndOnQuit(alpha))
    }

    /// Entering a topic with herdr-core on puts every terminal tab of the topic (also one in a
    /// subfolder) through the path a terminal coming on screen takes, and none outside it. The
    /// fakes (`terminalHandleOverride`) keep that path from starting anything; `herdrLocator` is a
    /// fake, so no `hc` is ever run. With herdr-core off nothing is warmed (it would start shells).
    @Test func enteringTopicWarmsItsTerminals() async throws {
        let f = try make()
        defer { finish(f) }
        let sub = Folder(name: "Sub")
        let subTerminal = BrowserTab.terminal(workingDirectory: "~")
        let betaTerminal = BrowserTab.terminal(workingDirectory: "~")
        let looseTerminal = BrowserTab.terminal(workingDirectory: "~")
        f.state.mutateSpace(f.workID) {
            $0.folders.append(sub)
            $0.moveFolder(sub.id, into: f.alphaID)
            for tab in [subTerminal, betaTerminal, looseTerminal] { $0.append(tab) }
            $0.moveTab(subTerminal.id, to: .folder(sub.id))
            $0.moveTab(betaTerminal.id, to: .folder(f.betaID))
        }
        // A page on the stage: only warming may load a terminal here.
        let topics = try await writeTopics(f, alphaStage: f.a1)
        var loaded: Set<UUID> = []
        f.state.terminalLoadedForTest = { loaded.insert($0) }

        // herdr-core off: nothing.
        f.state.herdrLocator = { "/private/tmp/sg-no-hc/hc" }
        #expect(f.state.enterTopic(topics.alpha, in: nil) == .entered)
        try await Task.sleep(for: .milliseconds(100))
        #expect(loaded.isEmpty)

        // herdr-core on: the topic's terminals whose own herdr terminal is alive, after entering.
        f.state.herdrLookup = { _, _ in true }
        f.state.updateSettings { $0.terminalUsesHerdrCore = true }
        #expect(f.state.enterTopic(topics.beta, in: nil) == .entered)
        try await waitUntil("beta's terminal warmed") { loaded.contains(betaTerminal.id) }
        loaded = []
        #expect(f.state.enterTopic(topics.alpha, in: nil) == .entered)
        try await waitUntil("alpha's terminals warmed") { loaded.count >= 2 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(loaded == [f.aTerminal, subTerminal.id])
        #expect(!loaded.contains(looseTerminal.id))

        // herdr-core on but no `hc`: nothing (the built-in terminal would start login shells).
        f.state.herdrLocator = { nil }
        loaded = []
        await f.state.warmTopicTerminals(topics.alpha)
        #expect(loaded.isEmpty)
    }

    /// Warming only attaches: a terminal tab whose own herdr terminal (`sg-<tab id>`) is gone gets
    /// no session (a shell would be started for it), a live one does. Liveness comes from the
    /// listener's picture when it has one, else from `herdrLookup` (a fake: never `hc`).
    @Test func warmingSkipsTerminalsWhoseShellIsGone() async throws {
        let f = try make()
        defer { finish(f) }
        let other = BrowserTab.terminal(workingDirectory: "~")
        f.state.mutateSpace(f.workID) {
            $0.append(other)
            $0.moveTab(other.id, to: .folder(f.alphaID))
        }
        let topics = try await writeTopics(f, alphaStage: f.a1)
        var loaded: Set<UUID> = []
        f.state.terminalLoadedForTest = { loaded.insert($0) }
        f.state.herdrLocator = { "/private/tmp/sg-no-hc/hc" }
        f.state.updateSettings { $0.terminalUsesHerdrCore = true }

        // No picture from the listener: asked per terminal; aTerminal's is alive, the other's gone.
        let aliveName = HerdrCore.terminalName(tabID: f.aTerminal)
        var asked: [String] = []
        f.state.herdrLookup = { _, name in asked.append(name); return name == aliveName }
        await f.state.warmTopicTerminals(topics.alpha)
        #expect(loaded == [f.aTerminal])
        #expect(Set(asked) == [aliveName, HerdrCore.terminalName(tabID: other.id)])

        // With a picture: it decides, nothing is asked. Now only the other one is alive.
        loaded = []
        asked = []
        func json(_ object: Any) -> String {
            String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        }
        f.state.herdr.feed(line: json(["seq": 1, "terminals": [
            ["address": "t1", "name": HerdrCore.terminalName(tabID: other.id), "state": "live", "labels": [:], "created_ms": 0],
            ["address": "t2", "name": aliveName, "state": "live", "labels": [:], "created_ms": 0],
        ]]))
        f.state.herdr.feed(line: json(["jsonrpc": "2.0", "method": "event",
                                       "params": ["type": "finished", "terminal": "t2", "data": [:]]]))
        await f.state.warmTopicTerminals(topics.alpha)
        #expect(loaded == [other.id])
        #expect(asked.isEmpty)
    }

    /// A note's link inside a topic opens a one-off page; from a note in no topic, a kept one.
    @Test func noteLinkInTopicOpensOneOff() async throws {
        let f = try make()
        defer { finish(f) }
        _ = try await writeTopics(f)
        let note = BrowserTab.note(path: "Topic note.md")
        let plainNote = BrowserTab.note(path: "Plain.md")
        f.state.mutateSpace(f.workID) {
            $0.append(note)
            $0.moveTab(note.id, to: .folder(f.alphaID))
            $0.append(plainNote)
        }
        let fromNote = try newest(f) { f.state.openLinkFromNote(URL(string: "about:blank#n")!, tabID: note.id, spaceID: f.workID) }
        #expect(fromNote.folderID == f.alphaID && fromNote.isOneOff)
        let plain = try newest(f) { f.state.openLinkFromNote(URL(string: "about:blank#o")!, tabID: plainNote.id, spaceID: f.workID) }
        #expect(plain.folderID == nil && !plain.isOneOff)
    }

    /// What the owner opens in the topic (⌘T, an address from the palette) and what its agent opens
    /// (a terminal) are kept items, never one-offs.
    @Test func ownerAndAgentTabsAreKept() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        f.state.showTopic(topics.alpha, in: nil)
        let home = try newest(f) { f.state.openHome() }
        #expect(home.isHome && home.folderID == f.alphaID && !home.isOneOff)
        let address = try newest(f) { f.state.openInNewTab(URL(string: "about:blank#a")!, intoShownTopic: true) }
        #expect(address.folderID == f.alphaID && !address.isOneOff)
        let terminalID = try #require(f.state.openTopicTerminal(spaceID: f.workID, folderID: f.alphaID, projectID: nil, command: "true"))
        #expect(f.work.tab(terminalID)?.isOneOff == false)
    }
}
}
