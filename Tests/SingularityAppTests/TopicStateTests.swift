import AppKit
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

    /// Back to Classic: the stage item is selected and the topic's folder is expanded.
    @Test func leavingFocusSelectsStageAndExpandsFolder() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        f.state.setFolderExpanded(f.alphaID, false)
        #expect(f.work.folder(f.alphaID)?.isExpanded == false)
        f.state.enterFocus(topics.alpha, in: nil)
        f.state.putOnStage(f.a2, in: nil)
        f.state.closeStage(in: nil)
        f.state.leaveFocus(in: nil)
        #expect(f.state.windowMode(in: nil) == .classic)
        #expect(f.state.selectedSpace?.selectedTabID == f.a2)
        #expect(f.work.folder(f.alphaID)?.isExpanded == true)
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
        // A tab of Beta's folder: Beta, with that tab on the stage.
        f.state.selectTab(f.b1)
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
        // A loose tab now: the window's last topic.
        f.state.selectTab(f.loose)
        #expect(f.state.focusTarget(in: nil) == topics.alpha)
    }

    /// The classic folder row's marks: which folders are topics, with the topic sidebar's group.
    @Test func classicFolderMarksNameTopics() async throws {
        let f = try make()
        defer { finish(f) }
        let topics = try await writeTopics(f)
        let marks = f.state.topicFolderMarks(in: f.work)
        #expect(marks[f.alphaID]?.topicID == topics.alpha)
        #expect(marks[f.betaID]?.topicID == topics.beta)
        #expect(marks[f.alphaID]?.kind == .waitingOnYou)
        f.state.focusTopic(onFolder: f.betaID, in: nil)
        #expect(f.state.windowMode(in: nil) == .topics)
        #expect(f.state.selectedTopic(in: nil)?.id == topics.beta)
        f.state.mutateSpace(f.workID) { $0.topicsEnabled = false }
        #expect(f.state.topicFolderMarks(in: f.work).isEmpty)
    }

    /// New Chat: an untitled topic ("New chat HH:mm") on a new folder of the same name, entered in
    /// focus once listed, with the keyboard asked for its chat box.
    @Test func newChatMakesTopicAndEntersFocus() async throws {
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
        #expect(f.state.windowMode(in: nil) == .topics)
        #expect(f.state.selectedTopic(in: nil)?.id == id)
        #expect(f.state.sidebarHidden(in: nil))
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

    /// New Chat enters focus in the window it was given when it was asked, not in whichever window
    /// is in front once the scan is done.
    @Test func newChatResolvesItsWindowAtOnce() async throws {
        let f = try make()
        defer { finish(f) }
        let first = try #require(f.state.frontWindowID)
        let id = try #require(f.state.newChat(in: nil))
        let second = f.state.addWindow()
        f.state.activateWindow(second)
        await f.state.topicEntry?.value
        #expect(f.state.windows.first { $0.id == first }?.mode == .topics)
        #expect(f.state.windows.first { $0.id == second }?.mode == .classic)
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
    /// remembered), and stays ended when Topics come back on.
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
}
}
