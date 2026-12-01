import AppKit
import Foundation
import Testing
@testable import Singularity
import SingularityCore
import SwiftUI

extension AppTests {
/// The overview (spec 2026-11-30, "The overview"), against a real `AppState` on a temporary root
/// with its threads folder at `<root>/threads`. Keys are played through `OverviewModel.press`,
/// never as real key events; terminals are fakes (no shell); no window is ever made key.
@MainActor
@Suite(.serialized) struct OverviewTests {
    static let clock = Date(timeIntervalSince1970: 1_800_000_000) // a fixed "now"

    struct Fixture {
        let root: URL
        let state: AppState
        let workID: UUID
        let otherID: UUID
        /// "Firma invoices" in Work: a web page and a terminal.
        let folderID: UUID
        let pageID: UUID
        let terminalID: UUID
        /// "Empty" in Work: nothing in it, folded.
        let emptyFolderID: UUID
        /// A web page in Work outside every folder.
        let looseID: UUID
        var threads: URL { root.appending(path: "threads", directoryHint: .isDirectory) }
        @MainActor var model: OverviewModel { state.overview }
        @MainActor var work: Space { state.space(workID)! }
    }

    func make() throws -> Fixture {
        MainRunLoopGuard.start
        let root = TestAppState.makeRoot()
        let store = SpaceStore(paths: Paths(root: root))
        var work = Space(name: "Work", slug: "work", colorHex: "#5E81F4", workingDirectory: "~/Developer")
        let folder = Folder(name: "Firma invoices")
        let empty = Folder(name: "Empty", isExpanded: false)
        work.folders = [folder, empty]
        let page = BrowserTab.web(URL(string: "about:blank")!, title: "Invoices")
        let terminal = BrowserTab.terminal(workingDirectory: "~/Developer")
        let loose = BrowserTab.web(URL(string: "about:blank")!, title: "Loose")
        work.append(page)
        work.append(terminal)
        work.append(loose)
        work.moveTab(page.id, to: .folder(folder.id))
        work.moveTab(terminal.id, to: .folder(folder.id))
        work.selectedTabID = loose.id
        try store.save(work)
        let other = Space(name: "Other", slug: "other", colorHex: "#E5534B", workingDirectory: "~")
        try store.save(other)
        try FileManager.default.createDirectory(at: root.appending(path: "threads"), withIntermediateDirectories: true)

        let state = TestAppState.make(root: root)
        state.terminalHandleOverride = { _ in nil } // terminal tabs start no shell
        state.inbox.appIsActive = { false }
        state.inbox.windowIsKey = { false }
        state.threads.now = { Self.clock }
        state.overview.now = { Self.clock }
        state.selectSpace(work.id)
        return Fixture(root: root, state: state, workID: work.id, otherID: other.id, folderID: folder.id,
                       pageID: page.id, terminalID: terminal.id, emptyFolderID: empty.id, looseID: loose.id)
    }

    func finish(_ f: Fixture) {
        f.state.overview.left()
        TestAppState.shutDown(f.state)
        try? FileManager.default.removeItem(at: f.root)
    }

    /// Writes a thread file whose modification date is its `moved` (so the outside-edit rule
    /// doesn't take the file's date as a newer move). `movedDaysAgo` counts back from `clock`.
    @discardableResult
    func writeThread(_ f: Fixture, _ name: String, title: String, fields: [ThreadKey: String] = [:],
                     movedDaysAgo: Double = 0.1, body: String = "") throws -> URL {
        let moved = Self.clock.addingTimeInterval(-movedDaysAgo * 86_400)
        var set = fields
        set[.id] = set[.id] ?? UUID().uuidString
        set[.status] = set[.status] ?? "open"
        set[.moved] = OverviewModel.stamp(moved)
        set[.created] = set[.created] ?? OverviewModel.stamp(moved)
        let framed = try #require(ThreadFile.apply(ThreadPatch(set: set), to: ""))
        let file = f.threads.appending(path: name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((framed + "\n# \(title)\n" + body).utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: moved], ofItemAtPath: file.path)
        return file
    }

    /// A thread pointing at Work's "Firma invoices".
    func inFolder(_ f: Fixture, _ more: [ThreadKey: String] = [:]) -> [ThreadKey: String] {
        var fields: [ThreadKey: String] = [.space: "Work", .spaceID: f.workID.uuidString,
                                           .folder: "Firma invoices", .folderID: f.folderID.uuidString]
        fields.merge(more) { $1 }
        return fields
    }

    func thread(_ f: Fixture, titled title: String) throws -> ThreadSummary {
        try #require(f.state.threads.threads.first { $0.title == title })
    }

    func text(_ file: URL) -> String { (try? String(contentsOf: file, encoding: .utf8)) ?? "" }

    // MARK: - The window mode

    @Test func buttonTogglesWindowMode() throws {
        let f = try make()
        defer { finish(f) }
        let window = f.state.frontWindowID
        #expect(!f.state.showsOverview(in: window))
        f.state.toggleOverview(in: window)
        #expect(f.state.showsOverview(in: window))
        // Saved with the window.
        #expect(f.state.windowsForSaving().first { $0.id == window }?.showsOverview == true)
        // The front tab is not on screen while the overview covers it (its questions reach the inbox).
        #expect(!f.state.isTabOnScreen(f.looseID))
        // The rail stays on screen with the sidebar hidden.
        f.state.setFrontSidebarHidden(true)
        #expect(!f.state.sidebarIsOffScreen(in: window))
        f.state.setFrontSidebarHidden(false)
        f.state.toggleOverview(in: window)
        #expect(!f.state.showsOverview(in: window))
        #expect(f.state.windowsForSaving().first { $0.id == window }?.showsOverview == false)
        #expect(f.state.isTabOnScreen(f.looseID))
    }

    @Test func spaceClickLeavesOverview() throws {
        let f = try make()
        defer { finish(f) }
        f.state.toggleOverview()
        f.state.userSelectSpace(f.otherID)
        #expect(!f.state.showsOverview(in: nil))
        #expect(f.state.selectedSpaceID == f.otherID)

        // Esc with no filter goes back to the Space the window showed.
        f.state.toggleOverview()
        f.model.press(.filter)
        f.model.filter = "x"
        f.model.press(.escape) // clears the filter (the field doesn't have the keyboard here)
        #expect(f.state.showsOverview(in: nil))
        #expect(f.model.filter.isEmpty)
        f.model.press(.escape)
        #expect(!f.state.showsOverview(in: nil))
        #expect(f.state.selectedSpaceID == f.otherID)
    }

    // MARK: - Sections

    @Test func rowsInSpecOrder() async throws {
        let f = try make()
        defer { finish(f) }
        // A second folder with a working terminal, for "With agents".
        var agentFolder: Folder?
        var workingID: UUID?
        f.state.mutateSpace(f.workID) { space in
            let folder = Folder(name: "Agents")
            space.folders.append(folder)
            workingID = space.addTerminal(directory: "~", projectID: nil, inFolder: folder.id, select: false)
            agentFolder = folder
        }
        let agents = try #require(agentFolder)
        f.state.inbox.terminalSignal(.status([StatusRecord(id: "main", state: .working, kind: nil, app: "claude", message: nil)]),
                                     tabID: try #require(workingID), spaceID: f.workID, foregroundProgram: "claude")
        // "Needs you": a question from the terminal in Firma invoices.
        f.state.inbox.terminalSignal(.notification(title: "x", body: "Which file?"), tabID: f.terminalID,
                                     spaceID: f.workID, foregroundProgram: "claude")

        try writeThread(f, "needs.md", title: "Needs", fields: inFolder(f))
        try writeThread(f, "quiet.md", title: "Quiet", fields: [.space: "Work"], movedDaysAgo: 4)
        try writeThread(f, "captured.md", title: "Buy milk", fields: [.captured: "Buy milk"])
        try writeThread(f, "mine.md", title: "Mine", fields: [.space: "Work"])
        try writeThread(f, "agent.md", title: "Agent", fields: [.space: "Work", .spaceID: f.workID.uuidString,
                                                                  .folderID: agents.id.uuidString, .folder: "Agents"])
        try writeThread(f, "waiting.md", title: "Waiting", fields: [.space: "Work", .holder: "other", .waitingOn: "Mari"])
        try writeThread(f, "noplace.md", title: "Lost", fields: [.space: "Gone"])
        try writeThread(f, "Closed/closed.md", title: "Done", fields: [.status: "closed", .closed: OverviewModel.stamp(Self.clock.addingTimeInterval(-86_400))])
        await f.state.threads.rescan()

        let sections = f.model.sections()
        #expect(sections.map(\.section) == [.needsYou, .goneQuiet, .captured, .mine, .withAgents, .waitingOnOthers, .noPlace, .closed])
        #expect(sections.map { $0.rows.map(\.title) } == [["Needs"], ["Quiet"], ["Buy milk"], ["Mine"], ["Agent"], ["Waiting"], ["Lost"], ["Done"]])
        let chips = Dictionary(uniqueKeysWithValues: sections.flatMap(\.rows).map { ($0.title, $0.chip) })
        #expect(chips["Needs"] == "needs you 1")
        #expect(chips["Agent"] == "agent working")
        #expect(chips["Waiting"] == "waiting on Mari")
        #expect(chips["Buy milk"] == "captured")
        #expect(chips["Mine"] == "mine")
        let rows = Dictionary(uniqueKeysWithValues: sections.flatMap(\.rows).map { ($0.title, $0) })
        #expect(rows["Lost"]?.placeNote == "Gone — not found")
        #expect(rows["Needs"]?.place == "Work › Firma invoices")
        #expect(rows["Quiet"]?.age == "4 d")
        // The folded Closed section is not in the keyboard's order.
        #expect(!f.model.orderedIDs(sections).contains(try thread(f, titled: "Done").id))
        f.model.closedFolded = false
        #expect(f.model.orderedIDs(sections).contains(try thread(f, titled: "Done").id))
        // The rail's count: needs you + gone quiet.
        #expect(f.state.overviewRailCount == 2)
    }

    // MARK: - Go

    @Test func goSelectsFolderAndLastTab() async throws {
        let f = try make()
        defer { finish(f) }
        let file = try writeThread(f, "firma.md", title: "Firma", fields: inFolder(f), movedDaysAgo: 2)
        await f.state.threads.rescan()
        let id = try thread(f, titled: "Firma").id

        // Without a remembered tab: the folder's first tab.
        f.state.toggleOverview()
        f.model.selectedID = id
        f.model.press(.go)
        await f.model.lastAction?.value
        #expect(!f.state.showsOverview(in: nil))
        #expect(f.work.selectedTabID == f.pageID)
        #expect(text(file).contains("moved: \(OverviewModel.stamp(Self.clock))")) // a Go is a move

        // The owner goes to the terminal in it, then away; Go comes back to the terminal.
        f.state.selectTab(f.terminalID)
        f.state.selectTab(f.looseID)
        f.state.setFolderExpanded(f.folderID, false)
        f.state.userSelectSpace(f.otherID)
        f.state.toggleOverview()
        f.model.selectedID = id
        f.model.press(.go)
        #expect(f.state.selectedSpaceID == f.workID)
        #expect(f.work.selectedTabID == f.terminalID)
        #expect(f.work.folder(f.folderID)?.isExpanded == true)
        await f.model.lastAction?.value
    }

    @Test func goWithEmptyFolderMakesHomeThere() async throws {
        let f = try make()
        defer { finish(f) }
        try writeThread(f, "empty.md", title: "Empty one", fields: [.space: "Work", .spaceID: f.workID.uuidString,
                                                                      .folder: "Empty", .folderID: f.emptyFolderID.uuidString])
        await f.state.threads.rescan()
        f.state.toggleOverview()
        f.model.selectedID = try thread(f, titled: "Empty one").id
        f.model.press(.go)
        await f.model.lastAction?.value
        let selected = try #require(f.work.selectedTab)
        #expect(selected.isHome)
        #expect(selected.folderID == f.emptyFolderID)
        #expect(f.work.folder(f.emptyFolderID)?.isExpanded == true)
        #expect(f.work.tabs.filter(\.isHome).count == 1)
    }

    // MARK: - Keys that write

    @Test func xClosesAndUndoReopens() async throws {
        let f = try make()
        defer { finish(f) }
        try writeThread(f, "close me.md", title: "Close me", fields: inFolder(f))
        await f.state.threads.rescan()
        f.state.toggleOverview()
        let id = try thread(f, titled: "Close me").id
        f.model.selectedID = id
        #expect(f.model.press(.close))
        await f.model.lastAction?.value
        let closed = f.threads.appending(path: "Closed/close me.md")
        #expect(FileManager.default.fileExists(atPath: closed.path))
        #expect(text(closed).contains("status: closed"))
        #expect(f.model.undoStack == [id])

        f.model.undoClose()
        await f.model.lastAction?.value
        let back = f.threads.appending(path: "close me.md")
        #expect(FileManager.default.fileExists(atPath: back.path))
        #expect(!FileManager.default.fileExists(atPath: closed.path))
        #expect(text(back).contains("status: open"))
        #expect(!text(back).contains("closed:"))
        // Leaving the overview forgets what ⌘Z could take back.
        f.model.selectedID = id
        f.model.press(.close)
        await f.model.lastAction?.value
        f.state.leaveOverview()
        #expect(f.model.undoStack.isEmpty)
    }

    @Test func closeThreadOutsideOverviewShowsStrip() async throws {
        let f = try make()
        defer { finish(f) }
        try writeThread(f, "here.md", title: "Here", fields: inFolder(f))
        await f.state.threads.rescan()
        // Not in a thread: nothing to close.
        #expect(f.state.threadToClose() == nil)
        #expect(f.state.closeThreadInFront() == nil)
        #expect(f.model.closedStrip == nil)
        // On the terminal in its folder: ⌃⌘⌫ closes it and shows the strip; Undo reopens.
        f.state.selectTab(f.terminalID)
        await f.state.closeThreadInFront()?.value
        #expect(f.model.closedStrip?.title == "Here")
        #expect(FileManager.default.fileExists(atPath: f.threads.appending(path: "Closed/here.md").path))
        f.model.undoStrip()
        await f.model.lastAction?.value
        #expect(f.model.closedStrip == nil)
        #expect(FileManager.default.fileExists(atPath: f.threads.appending(path: "here.md").path))
    }

    @Test func nWritesNext() async throws {
        let f = try make()
        defer { finish(f) }
        let file = try writeThread(f, "n.md", title: "N", fields: inFolder(f))
        await f.state.threads.rescan()
        f.state.toggleOverview()
        f.model.selectedID = try thread(f, titled: "N").id
        f.model.press(.next)
        #expect(f.model.editing == .next(f.model.selectedID!))
        f.model.editText = "Ask Mari again\non Wednesday"
        f.model.commitEdit()
        await f.model.lastAction?.value
        #expect(f.model.editing == nil)
        #expect(text(file).contains("next: Ask Mari again on Wednesday"))
        let row = try #require(f.model.sections().flatMap(\.rows).first { $0.title == "N" })
        #expect(row.secondLine == "next: Ask Mari again on Wednesday")
    }

    @Test func wAndMSetHolder() async throws {
        let f = try make()
        defer { finish(f) }
        let file = try writeThread(f, "w.md", title: "W", fields: inFolder(f))
        await f.state.threads.rescan()
        f.state.toggleOverview()
        f.model.selectedID = try thread(f, titled: "W").id
        f.model.press(.waitingOn)
        f.model.editText = "Mari"
        f.model.commitEdit()
        await f.model.lastAction?.value
        #expect(text(file).contains("holder: other"))
        #expect(text(file).contains("waiting-on: Mari"))

        f.model.press(.mine)
        await f.model.lastAction?.value
        #expect(text(file).contains("holder: me"))
        #expect(!text(file).contains("waiting-on"))
    }

    @Test func sSnoozesSevenDays() async throws {
        let f = try make()
        defer { finish(f) }
        let file = try writeThread(f, "s.md", title: "S", fields: [.space: "Work"], movedDaysAgo: 4)
        await f.state.threads.rescan()
        #expect(f.model.sections().first?.section == .goneQuiet)
        f.state.toggleOverview()
        f.model.selectedID = try thread(f, titled: "S").id
        f.model.press(.snooze)
        await f.model.lastAction?.value
        // A snooze is not a move: `moved` stays what it was (4 days ago).
        let moved = OverviewModel.stamp(Self.clock.addingTimeInterval(-4 * 86_400))
        #expect(text(file).contains("moved: \(moved)"))
        #expect(!text(file).contains("moved: \(OverviewModel.stamp(Self.clock))"))
        let until = OverviewModel.stamp(Self.clock.addingTimeInterval(7 * 86_400))
        #expect(text(file).contains("snoozed-until: \(until)") || text(file).contains("snoozed-until: \"\(until)\""))
        #expect(f.model.sections().first?.section != .goneQuiet)
    }

    @Test func lettersIgnoredWhileEditing() async throws {
        let f = try make()
        defer { finish(f) }
        let file = try writeThread(f, "e.md", title: "E", fields: inFolder(f))
        await f.state.threads.rescan()
        f.state.toggleOverview()
        f.model.selectedID = try thread(f, titled: "E").id
        f.model.press(.next)
        #expect(f.model.editing != nil)
        // Typing "x", "m", "s" into the field must not close, take or snooze the thread.
        #expect(!f.model.press(.close))
        #expect(!f.model.press(.mine))
        #expect(!f.model.press(.snooze))
        #expect(!f.model.press(.go))
        f.model.cancelEdit()
        // The same while the filter field has the keyboard.
        f.model.press(.filter)
        f.model.textFieldHasFocus = true
        #expect(!f.model.press(.close))
        #expect(f.state.showsOverview(in: nil))
        await f.model.lastAction?.value
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(!text(file).contains("status: closed"))
        #expect(!text(file).contains("snoozed-until"))
    }

    @Test func keysActOnlyOnAHighlightedRow() async throws {
        let f = try make()
        defer { finish(f) }
        let file = try writeThread(f, "top.md", title: "Top", fields: inFolder(f))
        await f.state.threads.rescan()
        f.state.toggleOverview()
        // Opening highlights the top row.
        #expect(f.model.selectedID == (try thread(f, titled: "Top").id))
        // With nothing highlighted, X only highlights; it closes nothing.
        f.model.selectedID = nil
        #expect(f.model.press(.close))
        await f.model.lastAction?.value
        #expect(f.model.selectedID == (try thread(f, titled: "Top").id))
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(f.model.undoStack.isEmpty)
    }

    @Test func commandWAndPageCommandsDontReachTheHiddenTab() throws {
        let f = try make()
        defer { finish(f) }
        let before = f.work.tabs.count
        f.state.toggleOverview()
        #expect(f.state.frontController == nil)
        f.state.closeTabCommand()
        #expect(!f.state.showsOverview(in: nil))
        #expect(f.work.tabs.count == before)
    }

    @Test func showOverviewFocusesANewFile() async throws {
        let f = try make()
        defer { finish(f) }
        try writeThread(f, "older.md", title: "Older", fields: inFolder(f))
        await f.state.threads.rescan()
        // Written as a capture would be, and not read yet: the selection waits for the look.
        try writeThread(f, "just captured.md", title: "Just captured", fields: [.captured: "Just captured"])
        f.state.showOverview(focus: "just captured.md")
        #expect(f.state.showsOverview(in: nil))
        try await waitUntil("the new thread to be selected") {
            f.model.selectedID != nil && f.model.selectedID == f.state.threads.threads.first { $0.path == "just captured.md" }?.id
        }
    }

    @Test func xOnATooLargeThreadDoesNothing() async throws {
        let f = try make()
        defer { finish(f) }
        let big = f.threads.appending(path: "big.md")
        try Data(repeating: UInt8(ascii: "a"), count: ThreadFolder.maxBytes + 1).write(to: big)
        await f.state.threads.rescan()
        let id = try #require(f.state.threads.threads.first { $0.path == "big.md" }?.id)
        #expect(f.state.threads.tooLarge.contains(id))
        f.state.toggleOverview()
        f.model.selectedID = id
        f.model.press(.close)
        await f.model.lastAction?.value
        #expect(f.model.selectedID == id)
        #expect(f.model.undoStack.isEmpty)
        #expect(FileManager.default.fileExists(atPath: big.path))
    }

    @Test func onlyTheOwnerLeavesTheOverview() throws {
        let f = try make()
        defer { finish(f) }
        f.state.toggleOverview()
        // An extension's tabs.update or another program selecting a tab: the overview stays.
        f.state.selectTab(f.pageID)
        #expect(f.state.showsOverview(in: nil))
        #expect(f.work.selectedTabID == f.pageID)
        // The owner's Show Tab (an inbox card) leaves it.
        f.state.showTab(f.terminalID, in: f.workID)
        #expect(!f.state.showsOverview(in: nil))
        // The palette's tab row is the owner's too.
        f.state.toggleOverview()
        PaletteResults.perform(PaletteItem(id: "tab", title: "", subtitle: "", hint: "", icon: .symbol("doc"),
                                           action: .selectTab(f.looseID)), mode: .newTab, state: f.state)
        #expect(!f.state.showsOverview(in: nil))
    }

    @Test func emptyHintNamesTheCaptureChord() {
        #expect(OverviewModel.captureHint("Control+Option+Space") == "No open threads. ⌃⌥Space captures one from anywhere.")
        #expect(OverviewModel.captureHint(nil) == "No open threads. The capture shortcut captures one from anywhere.")
        #expect(OverviewModel.captureHint("") == "No open threads. The capture shortcut captures one from anywhere.")
    }

    // MARK: - The inbox in the overview

    @Test func inboxEntriesShowOnThreadRow() async throws {
        let f = try make()
        defer { finish(f) }
        try writeThread(f, "firma.md", title: "Firma", fields: inFolder(f))
        await f.state.threads.rescan()
        f.state.inbox.terminalSignal(.notification(title: "x", body: "Which file?"), tabID: f.terminalID,
                                     spaceID: f.workID, foregroundProgram: "claude")
        let sections = f.model.sections()
        #expect(sections.first?.section == .needsYou)
        let row = try #require(sections.first?.rows.first)
        #expect(row.title == "Firma")
        #expect(row.chip == "needs you 1")
        #expect(row.marks == [.needsYou])
        #expect(f.state.entriesOutsideThreads.isEmpty)
    }

    @Test func entriesOutsideThreadsListedWithShow() async throws {
        let f = try make()
        defer { finish(f) }
        // A terminal in no thread's folder.
        var outsideID: UUID?
        f.state.mutateSpace(f.workID) { outsideID = $0.addTerminal(directory: "~", projectID: nil, inFolder: nil, select: false) }
        let outside = try #require(outsideID)
        try writeThread(f, "firma.md", title: "Firma", fields: inFolder(f))
        await f.state.threads.rescan()
        f.state.inbox.terminalSignal(.notification(title: "x", body: "Which database?"), tabID: outside,
                                     spaceID: f.workID, foregroundProgram: "claude")
        let rows = f.state.entriesOutsideThreads
        #expect(rows.map(\.tabID) == [outside])
        #expect(rows.first?.line == "Which database?")
        // Its thread-less entry doesn't make any thread "needs you".
        #expect(f.model.sections().first?.section != .needsYou)
        // Each such row has Show (`OverviewEntryRow`: opens the inbox panel) and no answer button.
        // SwiftUI draws its buttons itself (no NSButtons, no accessibility nodes without an
        // assistive client), so the rendering is checked by eye with SG_OVERVIEW_SNAPSHOT; here it
        // only has to draw in a window that never becomes key.
        let (window, host) = render(f)
        defer { window.orderOut(nil); window.close() }
        #expect(!window.isKeyWindow)
        #expect(host.bounds.width > 0)
    }

    @Test func titlesAreVerbatim() async throws {
        let f = try make()
        defer { finish(f) }
        try writeThread(f, "md.md", title: "**Ship** the [export](https://example.com) `now`\u{202E} <b>x</b>", fields: inFolder(f),
                        body: "## Where I left off\n*2026-11-29 18:00 · written by Singularity*\n- **was** on _it_\n")
        await f.state.threads.rescan()
        let row = try #require(f.model.sections().flatMap(\.rows).first)
        #expect(row.title == "**Ship** the [export](https://example.com) `now` <b>x</b>")
        #expect(!row.title.unicodeScalars.contains { $0.value == 0x202E })
        // The second line skips the stamp line and keeps the Markdown as text.
        #expect(row.secondLine == "- **was** on _it_")
        // A file's body is shown as text: no frontmatter, nothing parsed.
        let body = OverviewDetail.readBody(f.threads.appending(path: "md.md"))
        #expect(body?.hasPrefix("## Where I left off") == true)
        #expect(body?.contains("- **was** on _it_") == true)
        #expect(body?.contains("status:") == false)
    }

    // MARK: - Rendering

    /// The overview in a window far off screen that is never made key.
    /// `wholeWindow`: the main window's view in overview mode (rail and overview), not the overview alone.
    func render(_ f: Fixture, appearance: NSAppearance.Name = .aqua, wholeWindow: Bool = false) -> (NSWindow, NSView) {
        let size = NSSize(width: 1100, height: 720)
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: size.width, height: size.height),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let root: AnyView = wholeWindow ? AnyView(MainView()) : AnyView(OverviewView())
        let host = NSHostingView(rootView: root.environment(f.state)
            .frame(width: size.width, height: size.height))
        window.contentView = host
        window.orderFront(nil) // never made key or active
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        return (window, host)
    }

    /// Not a check: with SG_OVERVIEW_SNAPSHOT=<file.png> it writes a picture of a filled overview
    /// in light appearance to that file, in dark to `<file>-dark.png`, and the whole window in overview
    /// mode (rail and overview) to `<file>-window.png`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SG_OVERVIEW_SNAPSHOT"] != nil))
    func snapshot() async throws {
        let target = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SG_OVERVIEW_SNAPSHOT"]!)
        let f = try make()
        defer { finish(f) }
        f.state.inbox.terminalSignal(.notification(title: "x", body: "Which invoice template?"), tabID: f.terminalID,
                                     spaceID: f.workID, foregroundProgram: "claude")
        try writeThread(f, "firma.md", title: "Invoice export for Firma", fields: inFolder(f, [.next: "Ask Mari again on Wednesday, then run the export"]))
        try writeThread(f, "quiet.md", title: "Renew the domain", fields: [.space: "Work"], movedDaysAgo: 4)
        try writeThread(f, "captured.md", title: "Look at the new Bun release", fields: [.captured: "Look at the new Bun release"])
        try writeThread(f, "mine.md", title: "Write the release notes", fields: [.space: "Other"],
                        body: "## Where I left off\n*2026-11-29 18:00 · written by Singularity*\n- Drafted the first half in Notes\n")
        try writeThread(f, "waiting.md", title: "Contract with the printer", fields: [.space: "Work", .holder: "other", .waitingOn: "Mari"], movedDaysAgo: 1)
        try writeThread(f, "lost.md", title: "Old project", fields: [.space: "Archive"])
        await f.state.threads.rescan()
        f.model.selectedID = try thread(f, titled: "Invoice export for Firma").id
        f.model.detailShown = true

        f.state.openOverview(in: nil)

        func named(_ suffix: String) -> URL {
            target.deletingLastPathComponent().appending(path: target.deletingPathExtension().lastPathComponent + suffix + ".png")
        }
        // The overview alone, light and dark, and the whole window around it.
        for (appearance, file, whole) in [(NSAppearance.Name.aqua, target, false), (.darkAqua, named("-dark"), false),
                                          (.darkAqua, named("-window"), true)] {
            let (window, host) = render(f, appearance: appearance, wholeWindow: whole)
            try await Task.sleep(for: .milliseconds(500)) // the detail pane reads the file off the main actor
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            #expect(!window.isKeyWindow)
            window.orderOut(nil)
            window.close()
            let png = try #require(rep.representation(using: .png, properties: [:]))
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: file)
        }
    }
}
}
