import AppKit
import Foundation
import Testing
@testable import Singularity
import SingularityCore

extension AppTests {
/// The place picker, leave notes and the launch rule (spec 2026-11-30: "Pointers", "Being in a
/// thread, and leaving it", "Where I left off", "Should the app open there?"). A real `AppState` on
/// a temporary root; the clock is a fake (`threads.now`), the app's activity and input are seams
/// (`inbox.appIsActive`, `secondsSinceInput`), the leave timer is stopped and ticked by hand,
/// terminals are fakes. No window is made key, no shell starts, no web page leaves this Mac.
@MainActor
@Suite(.serialized) struct ThreadLeaveTests {
    static let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// A mutable clock the closures read.
    @MainActor final class Clock {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
    }

    struct Fixture {
        let root: URL
        let state: AppState
        let clock: Clock
        let workID: UUID
        let otherID: UUID
        /// "Firma invoices": a web page (never selected, so never loaded) and two terminals.
        let folderID: UUID
        let pageID: UUID
        let terminalID: UUID
        let secondTerminalID: UUID
        /// "Sibling": a web page outside the thread's folder.
        let siblingID: UUID
        /// A page in Work outside every folder (about:blank).
        let looseID: UUID
        let terminals: [UUID: FakeTerminal]
        var threads: URL { root.appending(path: "threads", directoryHint: .isDirectory) }
    }

    func make() throws -> Fixture {
        MainRunLoopGuard.start
        let root = TestAppState.makeRoot()
        let store = SpaceStore(paths: Paths(root: root))
        var work = Space(name: "Work", slug: "work", colorHex: "#5E81F4", workingDirectory: "~/Developer")
        let folder = Folder(name: "Firma invoices")
        let sibling = Folder(name: "Sibling")
        work.folders = [folder, sibling]
        let page = BrowserTab.web(URL(string: "https://merit.ee/PATH-SECRET/export?token=QUERY-SECRET")!, title: "Merit Aktiva")
        let terminal = BrowserTab.terminal(workingDirectory: NSHomeDirectory() + "/Developer/firma")
        let second = BrowserTab.terminal(workingDirectory: "~/Developer/firma")
        let siblingPage = BrowserTab.web(URL(string: "https://sibling.example/")!, title: "Sibling page")
        let loose = BrowserTab.web(URL(string: "about:blank")!, title: "Loose")
        for tab in [page, terminal, second, siblingPage, loose] { work.append(tab) }
        work.moveTab(page.id, to: .folder(folder.id))
        work.moveTab(terminal.id, to: .folder(folder.id))
        work.moveTab(second.id, to: .folder(folder.id))
        work.moveTab(siblingPage.id, to: .folder(sibling.id))
        work.selectedTabID = loose.id
        try store.save(work)
        var other = Space(name: "Other", slug: "other", colorHex: "#E5534B", workingDirectory: "~")
        let otherFolder = Folder(name: "Elsewhere")
        other.folders = [otherFolder]
        try store.save(other)
        try FileManager.default.createDirectory(at: root.appending(path: "threads"), withIntermediateDirectories: true)

        let state = TestAppState.make(root: root)
        let fakes: [UUID: FakeTerminal] = [terminal.id: FakeTerminal(), second.id: FakeTerminal()]
        fakes[terminal.id]?.rows = ["$ export --all", "SCREEN-SECRET 4111 1111"]
        fakes[second.id]?.foregroundProgram = nil
        state.terminalHandleOverride = { fakes[$0] }
        let clock = Clock()
        state.threads.now = { clock.now }
        state.overview.now = { clock.now }
        state.inbox.now = { clock.now }
        state.inbox.appIsActive = { true }
        state.inbox.windowIsKey = { false }
        state.secondsSinceInput = { 1 }
        state.selectSpace(work.id)
        return Fixture(root: root, state: state, clock: clock, workID: work.id, otherID: other.id, folderID: folder.id,
                       pageID: page.id, terminalID: terminal.id, secondTerminalID: second.id, siblingID: siblingPage.id,
                       looseID: loose.id, terminals: fakes)
    }

    func finish(_ f: Fixture) {
        f.state.overview.left()
        TestAppState.shutDown(f.state)
        try? FileManager.default.removeItem(at: f.root)
    }

    /// A thread file pointing at Work's "Firma invoices" (unless `fields` says otherwise).
    @discardableResult
    func writeThread(_ f: Fixture, _ name: String, title: String, fields: [ThreadKey: String]? = nil) throws -> URL {
        var set = fields ?? [.space: "Work", .spaceID: f.workID.uuidString,
                             .folder: "Firma invoices", .folderID: f.folderID.uuidString]
        set[.id] = UUID().uuidString
        set[.status] = "open"
        set[.moved] = OverviewModel.stamp(Self.start.addingTimeInterval(-3600))
        set[.created] = OverviewModel.stamp(Self.start.addingTimeInterval(-3600))
        let framed = try #require(ThreadFile.apply(ThreadPatch(set: set), to: ""))
        let file = f.threads.appending(path: name)
        try Data((framed + "\n# \(title)\n\nMy own words.\n").utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Self.start.addingTimeInterval(-3600)], ofItemAtPath: file.path)
        return file
    }

    func thread(_ f: Fixture, titled title: String) throws -> ThreadSummary {
        try #require(f.state.threads.threads.first { $0.title == title })
    }

    func text(_ file: URL) -> String { (try? String(contentsOf: file, encoding: .utf8)) ?? "" }

    /// The owner goes into the thread's folder (its first terminal), stays `seconds`, and leaves
    /// through the overview.
    func dwellInFolder(_ f: Fixture, seconds: TimeInterval) {
        f.state.selectTab(f.terminalID)
        f.clock.advance(seconds)
        f.state.openOverview(in: nil)
    }

    // MARK: - P: the place picker

    @Test func pickerSetsIdsAndNames() async throws {
        let f = try make()
        defer { finish(f) }
        let file = try writeThread(f, "loose.md", title: "Loose end", fields: [:])
        await f.state.threads.rescan()
        let id = try thread(f, titled: "Loose end").id
        f.state.openOverview(in: nil)
        f.state.overview.selectedID = id

        // P opens the picker.
        #expect(f.state.overview.press(.place))
        #expect(f.state.palette == .threadPlace(threadID: id))
        let mode = PaletteMode.threadPlace(threadID: id)
        let all = PaletteResults.items(for: "", mode: mode, state: f.state)
        let folderRow = "place-\(f.workID)-\(f.folderID)"
        #expect(all.first?.id == "place-none")
        #expect(all.first?.hint == "Current")
        // Every Space, each followed by its folders, indented.
        let ids = all.map(\.id)
        #expect(ids.contains("place-\(f.workID)") && ids.contains(folderRow) && ids.contains("place-\(f.otherID)"))
        #expect(ids.firstIndex(of: "place-\(f.workID)")! < ids.firstIndex(of: folderRow)!)
        #expect(all.first { $0.id == folderRow }?.title == "    Firma invoices")
        // Typing filters by name.
        #expect(PaletteResults.items(for: "firma", mode: mode, state: f.state).first?.id == folderRow)

        // Choosing a folder: ids and names, a move; the overview stays.
        PaletteResults.perform(try #require(all.first { $0.id == folderRow }), mode: mode, state: f.state)
        await f.state.overview.lastAction?.value
        #expect(f.state.palette == nil)
        #expect(f.state.showsOverview(in: nil))
        var written = ThreadFile(text: text(file)).fields
        #expect(written[.spaceID] == f.workID.uuidString)
        #expect(written[.space] == "Work")
        #expect(written[.folderID] == f.folderID.uuidString)
        #expect(written[.folder] == "Firma invoices")
        #expect(written[.moved] == OverviewModel.stamp(Self.start))
        #expect(text(file).contains("My own words."))
        #expect(try thread(f, titled: "Loose end").pointer == .resolved(spaceID: f.workID, folderID: f.folderID))
        #expect(PaletteResults.items(for: "", mode: mode, state: f.state).first { $0.id == folderRow }?.hint == "Current")

        // A Space alone: the folder's keys go.
        let spaceRow = try #require(PaletteResults.items(for: "", mode: mode, state: f.state).first { $0.id == "place-\(f.otherID)" })
        PaletteResults.perform(spaceRow, mode: mode, state: f.state)
        await f.state.overview.lastAction?.value
        written = ThreadFile(text: text(file)).fields
        #expect(written[.spaceID] == f.otherID.uuidString && written[.space] == "Other")
        #expect(written[.folderID] == nil && written[.folder] == nil)

        // "No place": all four go.
        let none = try #require(PaletteResults.items(for: "", mode: mode, state: f.state).first { $0.id == "place-none" })
        PaletteResults.perform(none, mode: mode, state: f.state)
        await f.state.overview.lastAction?.value
        written = ThreadFile(text: text(file)).fields
        #expect(written[.spaceID] == nil && written[.space] == nil && written[.folderID] == nil && written[.folder] == nil)
        #expect(f.state.showsOverview(in: nil))
    }

    // MARK: - Leave notes

    @Test func leaveNoteAfterDwellAndAway() async throws {
        let f = try make()
        defer { finish(f) }
        let file = try writeThread(f, "firma.md", title: "Invoice export")
        await f.state.threads.rescan()
        f.state.inbox.terminalSignal(.status([StatusRecord(id: "main", state: .working, kind: nil, app: "claude", message: nil)]),
                                     tabID: f.terminalID, spaceID: f.workID, foregroundProgram: "claude")

        // Passing through (under 3 minutes) writes nothing, however long the owner is away.
        f.state.selectTab(f.terminalID)
        f.clock.advance(60)
        f.state.selectTab(f.looseID)
        f.clock.advance(600)
        f.state.threadLeaveTick()
        await f.state.leaveWrite?.value
        #expect(!text(file).contains("Where I left off"))

        // Back in: the dwell sums (60 + 150 s), then away. Coming back within 2 minutes is no leave.
        f.state.selectTab(f.terminalID)
        f.clock.advance(150)
        f.state.selectTab(f.looseID)
        f.clock.advance(60)
        f.state.threadLeaveTick()
        f.state.selectTab(f.terminalID)
        f.clock.advance(30)
        f.state.threadLeaveTick()
        await f.state.leaveWrite?.value
        #expect(!text(file).contains("Where I left off"))

        // Away for 2 minutes: the note.
        f.state.selectTab(f.looseID)
        f.clock.advance(125)
        f.state.threadLeaveTick()
        await f.state.leaveWrite?.value
        let written = text(file)
        #expect(written.contains("## Where I left off"))
        #expect(written.contains("written by Singularity*"))
        #expect(written.contains("- Tab: \"Merit Aktiva\" (merit.ee)"))
        #expect(written.contains("- Terminal in ~/Developer/firma: claude, working for"))
        #expect(written.contains("- Waiting for you: none"))
        #expect(written.contains("My own words."))
        let fields = ThreadFile(text: written).fields
        // A working terminal in the folder: the holder is the agent now. The leave is a move.
        #expect(fields[.holder] == "agent")
        #expect(fields[.moved] == OverviewModel.stamp(f.clock.now))

        // Another app in front counts as away too; the agent finished, so the holder goes back.
        f.state.inbox.terminalSignal(.status([StatusRecord(id: "main", state: .idle, kind: nil, app: "claude", message: nil)]),
                                     tabID: f.terminalID, spaceID: f.workID, foregroundProgram: "claude")
        f.clock.advance(700) // past the 10 minutes between notes
        f.state.selectTab(f.terminalID)
        f.clock.advance(200)
        f.state.inbox.appIsActive = { false }
        f.state.threadAppBecameInactive()
        f.clock.advance(130)
        f.state.threadLeaveTick()
        await f.state.leaveWrite?.value
        #expect(ThreadFile(text: text(file)).fields[.holder] == "me")
    }

    @Test func idleIsALeave() async throws {
        let f = try make()
        defer { finish(f) }
        let file = try writeThread(f, "firma.md", title: "Invoice export")
        await f.state.threads.rescan()
        f.state.selectTab(f.terminalID)
        f.clock.advance(900)
        f.state.secondsSinceInput = { 900 }
        f.state.threadLeaveTick()
        await f.state.leaveWrite?.value
        #expect(text(file).contains("## Where I left off"))
        #expect(f.state.threadsOwnerIsIn().isEmpty)
        // Input again: in the thread once more.
        f.state.secondsSinceInput = { 2 }
        f.state.threadLeaveTick()
        let id = try thread(f, titled: "Invoice export").id
        #expect(f.state.threadsOwnerIsIn() == [id])
    }

    @Test func factsStayInFolder() async throws {
        let f = try make()
        defer { finish(f) }
        let file = try writeThread(f, "firma.md", title: "Invoice export")
        await f.state.threads.rescan()
        let summary = try thread(f, titled: "Invoice export")
        let work = try #require(f.state.space(f.workID))
        let facts = f.state.leaveFacts(for: summary, folderID: f.folderID, in: work, now: f.clock.now).facts
        #expect(facts.tabs.map(\.title) == ["Merit Aktiva"])
        #expect(facts.terminals.count == 2)
        #expect(facts.terminals.map(\.folder) == ["~/Developer/firma", "~/Developer/firma"])
        #expect(facts.terminals.map(\.program) == ["claude", nil])

        dwellInFolder(f, seconds: 200)
        f.clock.advance(125)
        f.state.threadLeaveTick()
        await f.state.leaveWrite?.value
        let written = text(file)
        #expect(written.contains("Merit Aktiva"))
        #expect(!written.contains("Sibling"))
        #expect(!written.contains("sibling.example"))
        #expect(!written.contains("Loose"))
        // The tab the owner was on last in the folder is "in front".
        #expect(written.contains("- Terminal in ~/Developer/firma: claude"))
    }

    @Test func noPageOrScreenText() async throws {
        let f = try make()
        defer { finish(f) }
        let file = try writeThread(f, "firma.md", title: "Invoice export")
        await f.state.threads.rescan()
        // An agent's message on the board, a notification's text in the inbox, a screen full of
        // secrets, an address with a path and a query: none of it may reach the file.
        f.state.inbox.terminalSignal(
            .status([StatusRecord(id: "main", state: .done, kind: nil, app: "claude", message: "AGENT-MSG-SECRET")]),
            tabID: f.terminalID, spaceID: f.workID, foregroundProgram: "claude")
        f.state.inbox.terminalSignal(.notification(title: "TITLE-SECRET", body: "ENTRY-SECRET which file?"),
                                     tabID: f.secondTerminalID, spaceID: f.workID, foregroundProgram: "codex")
        #expect(f.state.inbox.inbox.visible.contains { $0.tabID == f.secondTerminalID })

        dwellInFolder(f, seconds: 200)
        f.clock.advance(125)
        f.state.threadLeaveTick()
        await f.state.leaveWrite?.value
        let written = text(file)
        #expect(written.contains("## Where I left off"))
        #expect(written.contains("(merit.ee)"))
        #expect(written.contains("- Waiting for you: waiting ("))
        for secret in ["AGENT-MSG-SECRET", "ENTRY-SECRET", "TITLE-SECRET", "SCREEN-SECRET", "4111", "PATH-SECRET",
                       "QUERY-SECRET", "https://"] {
            #expect(!written.contains(secret), "\(secret) leaked")
        }
    }

    @Test func quitWritesLeaveNotes() async throws {
        let f = try make()
        defer { finish(f) }
        let file = try writeThread(f, "firma.md", title: "Invoice export")
        let shortVisit = try writeThread(f, "short.md", title: "Short visit", fields: [
            .space: "Work", .spaceID: f.workID.uuidString, .folder: "Sibling",
            .folderID: try #require(f.state.space(f.workID)?.folders.first { $0.name == "Sibling" }?.id).uuidString])
        await f.state.threads.rescan()
        f.state.selectTab(f.terminalID)
        f.clock.advance(200) // still in the thread when the app quits

        f.state.threadsWillQuit()
        // Written before `threadsWillQuit` returned: no await.
        let written = text(file)
        #expect(written.contains("## Where I left off"))
        #expect(written.contains("- Terminal in ~/Developer/firma: claude"))
        #expect(ThreadFile(text: written).fields[.moved] == OverviewModel.stamp(f.clock.now))
        #expect(!text(shortVisit).contains("Where I left off"))
    }

    // MARK: - Topics: one-off pages and the topic view

    /// Topics on in Work, and a topic on a new folder "Research" with a kept page and a one-off
    /// page (both about:blank). `stage` names the topic's stage tab in its file.
    func makeTopic(_ f: Fixture, stageOnOneOff: Bool = false) async throws -> (topic: UUID, kept: UUID, oneOff: UUID) {
        let folder = Folder(name: "Research")
        let kept = BrowserTab.web(URL(string: "about:blank")!, title: "Kept page")
        var oneOff = BrowserTab.web(URL(string: "about:blank")!, title: "One-off page")
        oneOff.isOneOff = true
        f.state.mutateSpace(f.workID) {
            $0.topicsEnabled = true
            $0.folders.append(folder)
            $0.append(kept)
            $0.append(oneOff)
            $0.moveTab(kept.id, to: .folder(folder.id))
            $0.moveTab(oneOff.id, to: .folder(folder.id))
        }
        var fields: [ThreadKey: String] = [.topic: "true", .space: "Work", .spaceID: f.workID.uuidString,
                                           .folder: "Research", .folderID: folder.id.uuidString]
        if stageOnOneOff { fields[.stage] = oneOff.id.uuidString }
        try writeThread(f, "research.md", title: "Research", fields: fields)
        await f.state.threads.rescan()
        return (try thread(f, titled: "Research").id, kept.id, oneOff.id)
    }

    /// Every window's selection: the front's live one and each record's.
    func selections(_ f: Fixture) -> [String] {
        [String(describing: f.state.space(f.workID)?.selectedTabID)]
            + f.state.windows.map { "\($0.id): \($0.selectedTabIDs[f.workID].map(\.uuidString) ?? "-")" }
    }

    /// Leaving the topic (dwell 180 s in its view, away 120 s) closes its one-off page; the kept
    /// page stays, and no window's selection changes.
    @Test func leaveDropsTopicOneOffs() async throws {
        let f = try make()
        defer { finish(f) }
        let (topic, kept, oneOff) = try await makeTopic(f)
        f.state.showTopic(topic, in: nil)
        #expect(f.state.showsTopicView(in: nil))
        #expect(f.state.threadsOwnerIsIn().contains(topic))
        f.clock.advance(200)
        f.state.selectTab(f.looseID)
        #expect(!f.state.threadsOwnerIsIn().contains(topic))
        f.clock.advance(125)
        #expect(f.state.space(f.workID)?.tab(oneOff)?.isOneOff == true)
        let before = selections(f)
        f.state.threadLeaveTick()
        await f.state.leaveWrite?.value
        #expect(f.state.space(f.workID)?.tab(oneOff) == nil)
        #expect(f.state.space(f.workID)?.tab(kept) != nil)
        #expect(selections(f) == before)
        #expect(f.state.space(f.workID)?.selectedTabID == f.looseID)
        // The note was written too, without the dropped page.
        let written = text(f.threads.appending(path: "research.md"))
        #expect(written.contains("## Where I left off"))
        #expect(written.contains("Kept page"))
        #expect(!written.contains("One-off page"))
    }

    /// A one-off another window has on its open stage is on screen: leaving doesn't drop it.
    @Test func oneOffOnScreenIsNotDropped() async throws {
        let f = try make()
        defer { finish(f) }
        let (topic, kept, oneOff) = try await makeTopic(f, stageOnOneOff: true)
        let first = try #require(f.state.frontWindowID)
        f.state.showTopic(topic, in: first)
        #expect(f.state.space(f.workID)?.selectedTabID == oneOff)
        f.clock.advance(200)
        let second = f.state.addWindow()
        f.state.activateWindow(second)
        #expect(f.state.enterTopic(topic, in: second) == .entered)
        f.state.activateWindow(first)
        f.state.selectTab(f.looseID)
        #expect(f.state.shownTabIDs(in: second).contains(oneOff))
        #expect(f.state.stageIsOpen(in: second))
        #expect(!f.state.isTabOnScreen(oneOff))
        #expect(!f.state.threadsOwnerIsIn().contains(topic))
        f.clock.advance(125)
        let before = selections(f)
        f.state.threadLeaveTick()
        await f.state.leaveWrite?.value
        // The leave happened (its note), and the one-off stayed.
        #expect(text(f.threads.appending(path: "research.md")).contains("## Where I left off"))
        #expect(f.state.space(f.workID)?.tab(oneOff)?.isOneOff == true)
        #expect(f.state.space(f.workID)?.tab(kept) != nil)
        #expect(selections(f) == before)
    }

    /// A New Chat topic with no tab, shown in the classic topic view, is a topic the owner is in.
    @Test func topicViewCountsAsBeingInTheTopic() async throws {
        let f = try make()
        defer { finish(f) }
        f.state.mutateSpace(f.workID) { $0.topicsEnabled = true }
        let id = try #require(f.state.newChat(in: nil))
        await f.state.topicEntry?.value
        #expect(f.state.showsClassicTopic(in: nil))
        #expect(f.state.selectedSpace?.selectedTabID == nil)
        #expect(f.state.threadsOwnerIsIn() == [id])
        // The overview covers it: not in it then.
        f.state.openOverview(in: nil)
        #expect(f.state.threadsOwnerIsIn().isEmpty)
    }

    // MARK: - Opening there

    /// Today at `hour`, in this Mac's own calendar (the rule reads the local day).
    func today(_ hour: Int) -> Date {
        Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date())!
    }

    /// A root with one Space and two saved windows, and `lastLaunch`.
    func savedRoot(lastLaunch: Date?) throws -> (URL, [UUID]) {
        let root = TestAppState.makeRoot()
        let store = SpaceStore(paths: Paths(root: root))
        var work = Space(name: "Work", slug: "work", colorHex: "#5E81F4", workingDirectory: "~")
        let a = BrowserTab.web(URL(string: "about:blank")!, title: "A")
        let b = BrowserTab.web(URL(string: "about:blank")!, title: "B")
        work.append(a)
        work.append(b)
        work.selectedTabID = a.id
        try store.save(work)
        let first = BrowserWindowState(spaceID: work.id, selectedTabIDs: [work.id: a.id])
        let second = BrowserWindowState(spaceID: work.id, selectedTabIDs: [work.id: b.id])
        try store.save(AppStateFile(spaceOrder: [work.id], selectedSpaceID: work.id, windows: [first, second],
                                    frontWindowID: first.id, lastLaunch: lastLaunch))
        return (root, [first.id, second.id])
    }

    @Test func firstLaunchOfDayOpensOverview() throws {
        MainRunLoopGuard.start
        let (root, windows) = try savedRoot(lastLaunch: today(12).addingTimeInterval(-86_400))
        defer { try? FileManager.default.removeItem(at: root) }
        let state = TestAppState.make(root: root, launchedAt: today(12))
        defer { TestAppState.shutDown(state) }
        #expect(state.windows.map(\.id) == windows)
        for id in windows { #expect(state.showsOverview(in: id)) }
        #expect(state.lastLaunch == today(12))
        state.flushSaves()
        let saved = SpaceStore(paths: Paths(root: root)).load().state
        #expect(saved.lastLaunch == today(12))
        let allInOverview = saved.windows.allSatisfy { $0.showsOverview }
        #expect(allInOverview)
    }

    @Test func secondLaunchRestores() throws {
        MainRunLoopGuard.start
        let (root, windows) = try savedRoot(lastLaunch: nil)
        defer { try? FileManager.default.removeItem(at: root) }

        // The day's first launch: every window in the overview. The owner leaves it in the front one.
        let first = TestAppState.make(root: root, launchedAt: today(12))
        #expect(windows.allSatisfy { first.showsOverview(in: $0) })
        first.leaveOverview(in: windows[0])
        TestAppState.shutDown(first)

        // Later the same day: each window as it was saved.
        let second = TestAppState.make(root: root, launchedAt: today(13))
        defer { TestAppState.shutDown(second) }
        #expect(!second.showsOverview(in: windows[0]))
        #expect(second.showsOverview(in: windows[1]))
        #expect(second.lastLaunch == today(13))
        second.flushSaves()
        #expect(SpaceStore(paths: Paths(root: root)).load().state.lastLaunch == today(13))
    }
}
}
