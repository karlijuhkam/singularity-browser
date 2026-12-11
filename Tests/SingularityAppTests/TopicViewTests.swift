import AppKit
import Foundation
import Testing
@testable import Singularity
import SingularityCore
import SwiftUI
import WebKit

extension AppTests {
/// The topic view and the topic sidebar (spec 2026-12-07-topic-workspace-design.md, "Topic view",
/// "Topic sidebar"). A real `AppState` on a temporary root with its threads folder at
/// `<root>/threads`; terminals are fakes (no shell). Views are drawn in off-screen windows that are
/// never made key. SwiftUI's buttons are no NSButtons, so a test calls the function a button calls
/// and checks what the view draws through the AppKit views it hosts: the classic tab list is an
/// `NSOutlineView`, the "New topic" line an `NSTextField`, the stage's live view a `PaneContainerView`.
@MainActor
@Suite(.serialized) struct TopicViewTests {
    static let clock = Date(timeIntervalSince1970: 1_800_000_000)

    struct Fixture {
        let root: URL
        let state: AppState
        let workID: UUID
        /// "PLAT-451": a one-off page first in the sidebar, then a page and a terminal.
        let folderID: UUID
        let oneOff: UUID
        let page: UUID
        let terminal: UUID
        let loose: UUID
        var threads: URL { root.appending(path: "threads", directoryHint: .isDirectory) }
        @MainActor var work: Space { state.space(workID)! }
    }

    func make(topicsEnabled: Bool = true) throws -> Fixture {
        MainRunLoopGuard.start
        let root = TestAppState.makeRoot()
        let store = SpaceStore(paths: Paths(root: root))
        var work = Space(name: "GWB", slug: "gwb", colorHex: "#5E81F4", workingDirectory: "~")
        work.topicsEnabled = topicsEnabled
        let folder = Folder(name: "PLAT-451")
        work.folders = [folder]
        var oneOff = BrowserTab.web(URL(string: "about:blank")!, title: "Spec draft that somebody linked in Slack yesterday")
        oneOff.isOneOff = true
        let page = BrowserTab.web(URL(string: "about:blank")!, title: "PR 3004 · Backlog pilot")
        let terminal = BrowserTab.terminal(workingDirectory: "~")
        let loose = BrowserTab.web(URL(string: "about:blank")!, title: "Loose")
        for tab in [oneOff, page, terminal, loose] { work.append(tab) }
        for tab in [oneOff, page, terminal] { work.moveTab(tab.id, to: .folder(folder.id)) }
        work.selectedTabID = loose.id
        try store.save(work)
        try FileManager.default.createDirectory(at: root.appending(path: "threads"), withIntermediateDirectories: true)

        let state = TestAppState.make(root: root)
        state.terminalHandleOverride = { _ in nil } // terminal tabs start no shell
        state.inbox.appIsActive = { false }
        state.inbox.windowIsKey = { false }
        state.threads.now = { Self.clock }
        state.askToCloseTerminals = { _, _ in Issue.record("asked unexpectedly"); return false }
        state.selectSpace(work.id)
        return Fixture(root: root, state: state, workID: work.id, folderID: folder.id, oneOff: oneOff.id,
                       page: page.id, terminal: terminal.id, loose: loose.id)
    }

    func finish(_ f: Fixture) {
        TestAppState.shutDown(f.state)
        try? FileManager.default.removeItem(at: f.root)
    }

    /// The topic "Backlog pilot v2" on PLAT-451, entered in the front window in topic mode.
    @discardableResult
    func enterTopic(_ f: Fixture, stage: UUID? = nil) async throws -> UUID {
        var set: [ThreadKey: String] = [.id: UUID().uuidString, .status: "open", .topic: "true",
                                        .space: "GWB", .spaceID: f.workID.uuidString,
                                        .folder: "PLAT-451", .folderID: f.folderID.uuidString,
                                        .moved: OverviewModel.stamp(Self.clock), .created: OverviewModel.stamp(Self.clock)]
        if let stage { set[.stage] = stage.uuidString }
        let framed = try #require(ThreadFile.apply(ThreadPatch(set: set), to: ""))
        let body = "\n# Backlog pilot v2\n\n## Where I left off\n*2026-12-06 18:00 · written by Singularity*\n- Allan left two comments on the PR\n"
        try Data((framed + body).utf8).write(to: f.threads.appending(path: "plat-451.md"))
        await f.state.threads.rescan()
        let topic = try #require(f.state.threads.threads.first { $0.title == "Backlog pilot v2" })
        f.state.setWindowMode(.topics, in: nil)
        #expect(f.state.enterTopic(topic.id, in: nil) == .entered)
        return topic.id
    }

    // MARK: - Rendering

    /// `MainView` (or another view) in a window far off screen that is never made key.
    func render(_ f: Fixture, _ view: AnyView = AnyView(MainView()), appearance: NSAppearance.Name = .aqua,
                size: NSSize = NSSize(width: 1200, height: 760)) async throws -> (NSWindow, NSView) {
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: size.width, height: size.height),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: view.environment(f.state).frame(width: size.width, height: size.height))
        window.contentView = host
        window.orderFront(nil) // never made key or active
        host.layoutSubtreeIfNeeded()
        // Awaited, not `RunLoop.run`: a nested run loop in a synchronous test would pick up
        // `MainRunLoopGuard`'s parked loop and never return.
        try await Task.sleep(for: .milliseconds(300))
        return (window, host)
    }

    func close(_ window: NSWindow) {
        #expect(!window.isKeyWindow)
        window.orderOut(nil)
        window.close()
    }

    func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
    func hasTabList(_ view: NSView) -> Bool { all(view).contains { $0 is NSOutlineView } }
    func newTopicFields(_ view: NSView) -> [NSTextField] {
        all(view).compactMap { $0 as? NSTextField }.filter { $0.placeholderString == "New topic" }
    }
    func panes(_ view: NSView) -> [PaneContainerView] { all(view).compactMap { $0 as? PaneContainerView } }

    // MARK: - Mode

    /// R-19: a window record in topic mode whose Space has Topics off draws the classic layout.
    @Test func modeFallsBackToClassicWhenSpaceIsOff() async throws {
        let f = try make(topicsEnabled: false)
        defer { finish(f) }
        f.state.setWindowMode(.topics, in: nil)
        #expect(f.state.browserLayout(in: nil) == .classic)
        let (window, host) = try await render(f)
        defer { close(window) }
        #expect(hasTabList(host))
        #expect(newTopicFields(host).isEmpty)
    }

    /// Owner correction: the 0.23.1 Classic | Topics switch is gone from the sidebar; classic is
    /// home, and (owner correction 2) shows the topic left in focus beside its tab list.
    @Test func sidebarHasNoModeSwitch() async throws {
        let f = try make()
        defer { finish(f) }
        _ = try await enterTopic(f)
        f.state.leaveFocus(in: nil)
        #expect(f.state.browserLayout(in: nil) == .topics)
        #expect(f.state.windowMode(in: nil) == .classic)
        #expect(f.state.topicsAvailable(in: nil))
        let (window, host) = try await render(f)
        defer { close(window) }
        #expect(hasTabList(host))
        #expect(!all(host).contains { $0 is NSSegmentedControl })
    }

    /// The keyboard counts as free (New Chat's late chat box may take it) only while no page,
    /// terminal or text field holds it.
    @Test func keyboardIsFreeOnlyWithoutAKeyboardOwner() async throws {
        #expect(AppState.keyboardIsFree(firstResponder: nil))
        #expect(AppState.keyboardIsFree(firstResponder: NSView()))
        #expect(AppState.keyboardIsFree(firstResponder: NSWindow()))
        #expect(!AppState.keyboardIsFree(firstResponder: NSTextView()))
        let web = WKWebView(frame: .zero)
        let inside = NSView()
        web.addSubview(inside)
        #expect(!AppState.keyboardIsFree(firstResponder: web))
        #expect(!AppState.keyboardIsFree(firstResponder: inside))
        #expect(!AppState.keyboardIsFree(firstResponder: SingularityTerminalView(frame: .zero)))
    }

    /// Owner's ruling: no Esc out of focus. The ways out are Back to Classic and ⌃⌘T; the topic
    /// view has no exit command (nor the focusable wrapper it needed), in either branch. Esc sent to
    /// the drawn view leaves the window in focus.
    @Test func escapeDoesNotLeaveFocus() async throws {
        let source = try String(contentsOf: URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/Singularity/Topics/TopicView.swift"), encoding: .utf8)
        #expect(!source.contains(".onExitCommand"))
        #expect(!source.contains(".focusable()"))
        let f = try make()
        defer { finish(f) }
        _ = try await enterTopic(f)
        let (window, host) = try await render(f)
        defer { close(window) }
        let esc = #selector(NSResponder.cancelOperation(_:))
        for view in all(host) where view.responds(to: esc) { view.cancelOperation(nil) }
        #expect(f.state.windowMode(in: nil) == .topics)
    }

    @Test func emptySpaceShowsNewTopicField() async throws {
        let f = try make()
        defer { finish(f) }
        f.state.setWindowMode(.topics, in: nil)
        #expect(f.state.browserLayout(in: nil) == .topics)
        #expect(f.state.topicGroups(in: nil).isEmpty)
        let (window, host) = try await render(f)
        defer { close(window) }
        #expect(!hasTabList(host))
        // The sidebar's line and the centred one in the page's place.
        #expect(newTopicFields(host).count == 2)
        #expect(panes(host).isEmpty) // no tab drawn: no topic, no stage
    }

    // MARK: - The strip

    @Test func stripListsItemsAndOneOffLast() async throws {
        let f = try make()
        defer { finish(f) }
        try await enterTopic(f)
        let items = f.state.topicStrip(in: nil)
        #expect(items.map(\.tabID) == [f.page, f.terminal, f.oneOff])
        #expect(items.map(\.isOneOff) == [false, false, true])
        // Titles are cut to 40 characters.
        #expect(TopicStrip.pillTitle("Spec draft that somebody linked in Slack yesterday") == "Spec draft that somebody linked in Slac…")
        #expect(TopicStrip.pillTitle("Spec draft that somebody linked in Slack yesterday").count == 40)
        #expect(TopicStrip.pillTitle("PR\u{202E} 3004") == "PR 3004")
        // The terminal's dot (R-12).
        #expect(TopicStrip.dotColor(.working) == .accentColor)
        #expect(TopicStrip.dotColor(.waiting) == .orange)
        #expect(TopicStrip.dotColor(.done) == .green)
        #expect(TopicStrip.dotKind(.idle) == .idle)
        #expect(TopicStrip.dotKind(nil) == .idle)
        // Keep turns the one-off into a kept item, before the strip's end.
        f.state.keepOneOff(f.oneOff)
        #expect(f.state.topicStrip(in: nil).allSatisfy { !$0.isOneOff })
    }

    /// A badge the topic's agent set reaches the strip's items, and `pillLabel` (the pill's
    /// accessibility label, `TopicPill`) ends with ", <n> new". This covers the item and the label
    /// text only, not the drawn view: an off-screen `NSHostingView` that is never key builds no
    /// accessibility elements to read the label back (tried, final review #13), so no render here.
    @Test func pillDrawsBadge() async throws {
        let f = try make()
        defer { finish(f) }
        let topic = try await enterTopic(f)
        f.state.topicMemory.setBadges([f.terminal: 2], topic: topic)
        let items = f.state.topicStrip(in: nil)
        #expect(items.first { $0.tabID == f.terminal }?.badge == 2)
        #expect(items.first { $0.tabID == f.page }?.badge == nil)
        #expect(TopicStrip.pillLabel(title: "claude", badge: 2) == "claude, 2 new")
        #expect(TopicStrip.pillLabel(title: "claude", badge: nil) == "claude")
        #expect(TopicStrip.pillLabel(title: "PR\u{202E} 3004", badge: 99).hasSuffix(", 99 new"))
    }

    @Test func aPillsMenuOffersClose() {
        #expect(TopicStrip.pillMenuTitles(isOneOff: false) == ["Rename…", "Close"])
        #expect(TopicStrip.pillMenuTitles(isOneOff: true) == ["Rename…", "Close", "Keep"])
    }

    @Test func pillClickPutsOnStage() async throws {
        let f = try make()
        defer { finish(f) }
        try await enterTopic(f)
        f.state.closeStage(in: nil)
        #expect(!f.state.stageIsOpen(in: nil))
        // What a pill's button calls.
        f.state.putOnStage(f.page, in: nil)
        #expect(f.state.stageIsOpen(in: nil))
        #expect(f.state.stageTabID(in: nil) == f.page)
        #expect(f.state.selectedSpace?.selectedTabID == f.page)
        let (window, host) = try await render(f)
        defer { close(window) }
        // The stage hosts the page's own pane, the same view a lone tab gets in classic mode.
        #expect(panes(host).count == 1)
        #expect(!hasTabList(host))
    }

    @Test func stageCloseShowsFullWidthStream() async throws {
        let f = try make()
        defer { finish(f) }
        try await enterTopic(f, stage: f.page)
        #expect(f.state.stageIsOpen(in: nil)) // entering opens the stage item
        let (window, host) = try await render(f)
        defer { close(window) }
        #expect(panes(host).count == 1)
        // What the stage's close button calls.
        f.state.closeStage(in: nil)
        #expect(!f.state.stageIsOpen(in: nil))
        #expect(f.state.stageTabID(in: nil) == f.page) // the item stays the topic's stage
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        #expect(panes(host).isEmpty)
        // The stream's width: all of it while closed, 40 % (at least 320 pt) while open.
        #expect(TopicLayout.streamWidth(total: 1000, stageOpen: false) == 1000)
        #expect(TopicLayout.streamWidth(total: 1000, stageOpen: true) == 400)
        #expect(TopicLayout.streamWidth(total: 600, stageOpen: true) == 320)
        #expect(TopicLayout.streamWidth(total: 300, stageOpen: true) == 300)
    }

    // MARK: - A selection in topic mode (review fix: the live view is always on the stage)

    /// The bottom row's New Terminal: it lands in the stage tab's folder, the topic's, and goes on
    /// the stage (never a blank stage with the terminal shown nowhere).
    @Test func newTerminalInTopicModeEndsOnStage() async throws {
        let f = try make()
        defer { finish(f) }
        try await enterTopic(f, stage: f.page)
        f.state.closeStage(in: nil)
        let before = Set(f.work.tabs.map(\.id))
        f.state.openTerminal()
        let made = try #require(f.work.tabs.first { !before.contains($0.id) })
        #expect(made.folderID == f.folderID)
        #expect(f.state.windowMode(in: nil) == .topics)
        #expect(f.state.stageTabID(in: nil) == made.id)
        #expect(f.state.stageIsOpen(in: nil))
        #expect(f.state.selectedSpace?.selectedTabID == made.id)
        #expect(f.state.topicStrip(in: nil).contains { $0.tabID == made.id })
    }

    /// The inbox's Go to a tab in no topic: the window stays in topics (only the owner switches
    /// modes); the stage names the tab with "Back to Classic" and "Move to This Topic".
    @Test func goToTabOutsideTopicStaysInTopics() async throws {
        let f = try make()
        defer { finish(f) }
        try await enterTopic(f, stage: f.page)
        f.state.closeStage(in: nil)
        f.state.inbox.goToTerminal(tabID: f.loose, spaceID: f.workID)
        #expect(f.state.selectedSpace?.selectedTabID == f.loose)
        #expect(f.state.windowMode(in: nil) == .topics)
        #expect(f.state.stageIsOpen(in: nil))
        #expect(f.state.outsideTab(in: nil)?.id == f.loose)
        // Named, not drawn: not on screen (its prompts reach the inbox), no page commands.
        #expect(!f.state.isTabOnScreen(f.loose))
        #expect(!f.state.pageCommandsAvailable(in: nil))
        // Move to This Topic: it joins the topic and goes on the stage.
        f.state.moveOutsideTabIntoTopic(in: nil)
        #expect(f.work.tab(f.loose)?.folderID == f.folderID)
        #expect(f.state.outsideTab(in: nil) == nil)
        #expect(f.state.stageTabID(in: nil) == f.loose)
        #expect(f.state.windowMode(in: nil) == .topics)
    }

    /// ⌘T in topic mode: the home is made in the topic and goes on the stage; the window stays.
    @Test func newTabInTopicModeStaysInTopic() async throws {
        let f = try make()
        defer { finish(f) }
        try await enterTopic(f, stage: f.page)
        f.state.openHome()
        let home = try #require(f.work.tabs.first { $0.isHome })
        #expect(home.folderID == f.folderID)
        #expect(f.state.windowMode(in: nil) == .topics)
        #expect(f.state.stageTabID(in: nil) == home.id)
        // ⌘T again reuses the topic's home, not one among the classic tabs.
        f.state.openHome()
        #expect(f.work.tabs.filter(\.isHome).count == 1)
        // An address from the palette lands in the topic too.
        f.state.openInNewTab(URL(string: "about:blank#x")!, intoShownTopic: true)
        #expect(f.state.selectedSpace?.selectedTab?.folderID == f.folderID)
        #expect(f.state.windowMode(in: nil) == .topics)
        // Classic showing no topic: ⌘T never jumps into the topic's home, it makes the Space's own.
        f.state.setWindowMode(.classic, in: nil)
        f.state.selectTab(f.loose)
        #expect(!f.state.showsClassicTopic(in: nil))
        f.state.openHome()
        let selected = try #require(f.state.selectedSpace?.selectedTab)
        #expect(selected.isHome && selected.id != home.id && selected.folderID == nil)
    }

    /// A link opened from a topic's page (Cmd-click) stays in that topic; from a classic tab it
    /// stays in the Tabs section, as before.
    @Test func linkFromTopicPageStaysInTopic() async throws {
        let f = try make()
        defer { finish(f) }
        try await enterTopic(f, stage: f.page)
        let before = Set(f.work.tabs.map(\.id))
        f.state.openInBackgroundTab(URL(string: "about:blank#a")!, spaceID: f.workID, after: f.page)
        let made = try #require(f.work.tabs.first { !before.contains($0.id) })
        #expect(made.folderID == f.folderID)
        let before2 = Set(f.work.tabs.map(\.id))
        f.state.openInBackgroundTab(URL(string: "about:blank#b")!, spaceID: f.workID, after: f.loose)
        let made2 = try #require(f.work.tabs.first { !before2.contains($0.id) })
        #expect(made2.folderID == nil)
    }

    /// Go to a tab of another topic of the Space: the window enters that topic with it on the stage.
    @Test func goToTabOfAnotherTopicEntersIt() async throws {
        let f = try make()
        defer { finish(f) }
        let first = try await enterTopic(f, stage: f.page)
        let other = Folder(name: "PLAT-460")
        f.state.mutateSpace(f.workID) { space in
            space.folders.append(other)
            space.moveTab(f.loose, to: .folder(other.id), atRow: .max)
        }
        let set: [ThreadKey: String] = [.id: UUID().uuidString, .status: "open", .topic: "true",
                                        .space: "GWB", .spaceID: f.workID.uuidString,
                                        .folder: "PLAT-460", .folderID: other.id.uuidString,
                                        .moved: OverviewModel.stamp(Self.clock), .created: OverviewModel.stamp(Self.clock)]
        let framed = try #require(ThreadFile.apply(ThreadPatch(set: set), to: ""))
        try Data((framed + "\n# Second topic\n").utf8).write(to: f.threads.appending(path: "plat-460.md"))
        await f.state.threads.rescan()
        let second = try #require(f.state.threads.threads.first { $0.title == "Second topic" })
        f.state.inbox.goToTerminal(tabID: f.loose, spaceID: f.workID)
        #expect(f.state.windowMode(in: nil) == .topics)
        #expect(f.state.selectedTopic(in: nil)?.id == second.id)
        #expect(f.state.stageTabID(in: nil) == f.loose)
        #expect(f.state.stageIsOpen(in: nil))
        #expect(f.state.selectedSpace?.selectedTabID == f.loose)
        // Back goes to the first topic.
        #expect(f.state.topicMemory.canGoBack(window: try #require(f.state.frontWindowID)))
        _ = first
    }

    // MARK: - Topics in classic (owner correction 2)

    /// A classic window showing a topic draws the topic view in the page's place with the classic
    /// sidebar beside it, whose tab list no longer has the topic's folder or tabs: only "Tabs" and
    /// the loose tab are rows.
    @Test func classicTopicViewKeepsTheTabListWithoutTheTopicsFolder() async throws {
        let f = try make()
        defer { finish(f) }
        let topic = try await enterTopic(f, stage: f.page)
        f.state.setWindowMode(.classic, in: nil)
        #expect(f.state.showsClassicTopic(in: nil))
        #expect(f.state.selectedTopic(in: nil)?.id == topic)
        #expect(f.state.browserLayout(in: nil) == .topics)
        let (window, host) = try await render(f)
        defer { close(window) }
        let outline = try #require(all(host).compactMap { $0 as? NSOutlineView }.first)
        #expect(outline.numberOfRows == 2)
        // The stage's live view is drawn (a pane), and no "New topic" line: a topic is shown.
        #expect(!panes(host).isEmpty)
        #expect(newTopicFields(host).isEmpty)
    }

    /// In the classic topic view ⌘T, an address from the palette and a link from the topic's page
    /// land in the topic and go on its stage; the window stays classic with the topic shown.
    @Test func newTabsAndLinksInTheClassicTopicViewStayInTheTopic() async throws {
        let f = try make()
        defer { finish(f) }
        try await enterTopic(f, stage: f.page)
        f.state.setWindowMode(.classic, in: nil)
        f.state.openHome()
        let home = try #require(f.state.selectedSpace?.selectedTab)
        #expect(home.isHome && home.folderID == f.folderID)
        #expect(f.state.stageTabID(in: nil) == home.id)
        f.state.openInNewTab(URL(string: "about:blank#x")!, intoShownTopic: true)
        let page = try #require(f.state.selectedSpace?.selectedTab)
        #expect(page.folderID == f.folderID)
        #expect(f.state.stageTabID(in: nil) == page.id)
        let before = Set(f.work.tabs.map(\.id))
        f.state.openInBackgroundTab(URL(string: "about:blank#a")!, spaceID: f.workID, after: page.id)
        let link = try #require(f.work.tabs.first { !before.contains($0.id) })
        #expect(link.folderID == f.folderID)
        #expect(f.state.windowMode(in: nil) == .classic)
        #expect(f.state.showsClassicTopic(in: nil))
    }

    // MARK: - The sidebar

    @Test func collapsedGroupsPersistInSettings() throws {
        let f = try make()
        var again: AppState?
        defer {
            if let again { TestAppState.shutDown(again) } else { TestAppState.shutDown(f.state) }
            try? FileManager.default.removeItem(at: f.root)
        }
        // Only "waiting on you" is open by default (R-12).
        #expect(f.state.topicGroupIsOpen(.waitingOnYou))
        #expect(!f.state.topicGroupIsOpen(.waitingOnOthers))
        #expect(!f.state.topicGroupIsOpen(.agentWorking))
        // What a group header's button calls.
        f.state.toggleTopicGroup(.waitingOnYou)
        f.state.toggleTopicGroup(.agentWorking)
        #expect(!f.state.topicGroupIsOpen(.waitingOnYou))
        #expect(f.state.topicGroupIsOpen(.agentWorking))
        #expect(Set(f.state.settings.collapsedTopicGroups) == ["waitingOnOthers", "waitingOnYou"])
        // Saved in settings.json: a new app state on the same root reads it back.
        TestAppState.shutDown(f.state)
        let reread = TestAppState.make(root: f.root)
        again = reread
        #expect(!reread.topicGroupIsOpen(.waitingOnYou))
        #expect(!reread.topicGroupIsOpen(.waitingOnOthers))
        #expect(reread.topicGroupIsOpen(.agentWorking))
        // A file without the key gets the default; an empty list stays empty (all open).
        let missing = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(missing.collapsedTopicGroups == ["waitingOnOthers", "agentWorking"])
        let empty = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"collapsedTopicGroups": []}"#.utf8))
        #expect(empty.collapsedTopicGroups.isEmpty)
    }

    // MARK: - The strip's "+" (R-20)

    @Test func plusLandsNewTabsInTheTopicFolder() async throws {
        let f = try make()
        defer { finish(f) }
        try await enterTopic(f, stage: f.page)
        let before = Set(f.work.tabs.map(\.id))
        // What "+" calls: the palette, carrying the topic's folder.
        f.state.showTopicPalette(in: nil)
        #expect(f.state.palette == .newTab)
        #expect(f.state.paletteTargetFolder == f.folderID)
        let item = PaletteItem(id: "url", title: "Open", subtitle: "", hint: "", icon: .symbol("globe"),
                               action: .openURL(URL(string: "about:blank")!))
        PaletteResults.perform(item, mode: .newTab, state: f.state)
        let made = try #require(f.work.tabs.first { !before.contains($0.id) })
        #expect(f.work.tab(made.id)?.folderID == f.folderID)
        #expect(f.work.tab(made.id)?.isOneOff == false) // every new tab is kept here
        #expect(f.state.stageTabID(in: nil) == made.id)
        #expect(f.state.stageIsOpen(in: nil))
        #expect(f.state.paletteTargetFolder == nil)
        // Any other palette carries no folder: its new tab lands where New Tab puts it.
        f.state.showPalette(.newTab)
        #expect(f.state.paletteTargetFolder == nil)
        f.state.showTopicPalette(in: nil)
        f.state.closePalette()
        #expect(f.state.paletteTargetFolder == nil)
    }

    // MARK: - Pictures

    /// Not a check: with SG_TOPIC_SNAPSHOT=<file.png> it writes the whole window in topic mode, a
    /// topic with three pills and a page on the open stage, in light to that file and in dark to
    /// `<file>-dark.png`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SG_TOPIC_SNAPSHOT"] != nil))
    func snapshot() async throws {
        let target = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SG_TOPIC_SNAPSHOT"]!)
        let f = try make()
        defer { finish(f) }
        f.state.inbox.terminalSignal(.notification(title: "x", body: "Which branch?"), tabID: f.terminal,
                                     spaceID: f.workID, foregroundProgram: "claude")
        try await enterTopic(f, stage: f.page)
        func named(_ suffix: String) -> URL {
            target.deletingLastPathComponent().appending(path: target.deletingPathExtension().lastPathComponent + suffix + ".png")
        }
        for (appearance, file) in [(NSAppearance.Name.aqua, target), (.darkAqua, named("-dark"))] {
            let (window, host) = try await render(f, appearance: appearance)
            try await Task.sleep(for: .milliseconds(500))
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            close(window)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: file)
        }
    }

    /// Not a check: with SG_TOPIC_SNAPSHOT=<file.png> it also writes `<file>-classic.png`, the
    /// classic topic view (owner correction 2) beside the classic sidebar with twelve topics in
    /// its Topics section (they scroll past about eight rows).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SG_TOPIC_SNAPSHOT"] != nil))
    func classicSnapshot() async throws {
        let target = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SG_TOPIC_SNAPSHOT"]!)
        let f = try make()
        defer { finish(f) }
        for index in 1...11 {
            let folder = Folder(name: "Chat \(index)")
            f.state.mutateSpace(f.workID) { $0.folders.append(folder) }
            let set: [ThreadKey: String] = [.id: UUID().uuidString, .status: "open", .topic: "true",
                                            .space: "GWB", .spaceID: f.workID.uuidString,
                                            .folder: folder.name, .folderID: folder.id.uuidString,
                                            .moved: OverviewModel.stamp(Self.clock), .created: OverviewModel.stamp(Self.clock)]
            let framed = try #require(ThreadFile.apply(ThreadPatch(set: set), to: ""))
            try Data((framed + "\n# Chat \(index)\n").utf8).write(to: f.threads.appending(path: "chat-\(index).md"))
        }
        try await enterTopic(f, stage: f.page)
        f.state.setWindowMode(.classic, in: nil)
        #expect(f.state.classicTopicRows(in: nil).count == 12)
        let (window, host) = try await render(f)
        try await Task.sleep(for: .milliseconds(500))
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        close(window)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        let file = target.deletingLastPathComponent()
            .appending(path: target.deletingPathExtension().lastPathComponent + "-classic.png")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: file)
    }
}
}
