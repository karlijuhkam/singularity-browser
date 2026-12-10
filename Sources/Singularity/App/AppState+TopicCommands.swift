import Foundation
import SingularityCore

/// What the menus, keys and palette do for topics (View → Topics/Classic, Go → Previous/Next
/// Topic, Topic Above/Below, the palette's topic entries, Edit Space's Topics fields). The rules
/// that decide when a command is on live here, so the menu and the tests read the same answer.
extension AppState {
    // MARK: - Enabled

    /// The window's Space has Topics on: ⌃⌘T and every topic command need it.
    func topicsAvailable(in windowID: UUID?) -> Bool {
        shownSpace(in: windowID)?.topicsEnabled == true
    }

    // ⌃⌘T (focus in and out) is in `AppState+Focus`.

    /// Topic commands (previous, next, above, below, the palette's topics) act wherever topics are
    /// shown: in focus, and in classic in a Space with Topics on (its sidebar lists the topics; a
    /// topic picked there is shown in the classic topic view).
    func topicCommandsAvailable(in windowID: UUID?) -> Bool {
        topicsAvailable(in: windowID)
    }

    func canTopicBack(in windowID: UUID?) -> Bool {
        guard topicCommandsAvailable(in: windowID), let window = windowID ?? frontWindowID else { return false }
        return topicMemory.canGoBack(window: window)
    }

    func canTopicForward(in windowID: UUID?) -> Bool {
        guard topicCommandsAvailable(in: windowID), let window = windowID ?? frontWindowID else { return false }
        return topicMemory.canGoForward(window: window)
    }

    /// Page commands (Find, Reload, Zoom, Print…) have no page in front while the topic view's
    /// stage is closed (the stage tab is only hidden, it still answers `frontController`).
    func pageCommandsAvailable(in windowID: UUID?) -> Bool {
        !showsTopicView(in: windowID) || (stageIsOpen(in: windowID) && outsideTab(in: windowID) == nil)
    }

    // MARK: - Above and below

    /// The topic `offset` places away in the sidebar's order as shown (groups top to bottom).
    /// With no topic shown (also classic showing a tab), +1 gives the first and -1 the last. Nil at either end.
    func adjacentTopic(_ offset: Int, in windowID: UUID?) -> ThreadSummary.ID? {
        guard topicCommandsAvailable(in: windowID) else { return nil }
        let order = topicGroups(in: windowID).flatMap(\.topics).map(\.id)
        guard !order.isEmpty else { return nil }
        // The topic on screen: in classic showing none, `selectedTopic` is only the last one.
        let shown = showsTopicView(in: windowID) ? selectedTopic(in: windowID)?.id : nil
        guard let current = shown, let index = order.firstIndex(of: current) else {
            return offset > 0 ? order.first : order.last
        }
        let target = index + offset
        return order.indices.contains(target) ? order[target] : nil
    }

    func canSelectAdjacentTopic(_ offset: Int, in windowID: UUID?) -> Bool {
        adjacentTopic(offset, in: windowID) != nil
    }

    func selectAdjacentTopic(_ offset: Int, in windowID: UUID?) {
        guard let id = adjacentTopic(offset, in: windowID) else { return }
        enterTopic(id, in: windowID)
    }

    // MARK: - Palette

    /// The topics of the shown Space, in the sidebar's order (what "Go to Topic" lists).
    func paletteTopics(in windowID: UUID?) -> [ThreadSummary] {
        guard topicCommandsAvailable(in: windowID) else { return [] }
        return topicGroups(in: windowID).flatMap(\.topics)
    }

    /// "New Topic…": topic mode (focus) if it is not on yet, with the topic list shown (focus
    /// hides the sidebar, and the "New topic" line is in it), then the line takes the keyboard.
    func startNewTopic(in windowID: UUID?) {
        guard topicsAvailable(in: windowID), let id = windowID ?? frontWindowID else { return }
        if windowMode(in: windowID) != .topics { setWindowMode(.topics, in: windowID) }
        setSidebarHidden(false, window: id)
        newTopicFocusPending = true
    }

    /// True once for each "New Topic…": the caller then focuses its line.
    func takeNewTopicFocus() -> Bool {
        defer { newTopicFocusPending = false }
        return newTopicFocusPending
    }

    /// The folder "Make Topic from Folder" would use from the palette: the selected tab's.
    func makeTopicFolderID(in spaceID: UUID) -> UUID? {
        guard let space = space(spaceID), space.topicsEnabled, let folderID = space.selectedTab?.folderID else { return nil }
        return folderID
    }

    // MARK: - Edit Space

    /// Edit Space's three Topics fields. The account folder is stored trimmed (empty → nil, the
    /// default account); the connectors are one server URL pattern per line, trimmed, empty lines dropped.
    func setTopicSettings(spaceID: UUID, enabled: Bool, claudeFolder: String, connectors: String) {
        let folder = claudeFolder.trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns = Self.connectorPatterns(connectors)
        // No write for a Space whose Topics fields did not change (a classic Space saved as before).
        guard let current = space(spaceID),
              current.topicsEnabled != enabled || current.claudeConfigFolder != (folder.isEmpty ? nil : folder)
                || current.topicConnectors != patterns else { return }
        // Topics going off, or another account, ends the Space's topic agents: each runs under the
        // account it was started with, so the next one starts under the new settings. A change of
        // the connectors alone stops nothing.
        let stopsAgents = (current.topicsEnabled && !enabled) || current.claudeConfigFolder != (folder.isEmpty ? nil : folder)
        mutateSpace(spaceID) {
            $0.topicsEnabled = enabled
            $0.claudeConfigFolder = folder.isEmpty ? nil : folder
            $0.topicConnectors = patterns
        }
        if stopsAgents { plugins.stopTopicPrograms(spaceID: spaceID) }
        switchOffAssistantForOtherAccounts()
        syncTopicRefreshGate()
    }

    /// Edit Space's "Let topic agents work between your messages: leave notes, check for news when you
    /// come back, and read a terminal that finishes or needs you".
    /// Nothing is written when it didn't change.
    func setTopicAgentBetweenMessages(_ on: Bool, spaceID: UUID) {
        guard let current = space(spaceID), current.topicAgentBetweenMessages != on else { return }
        mutateSpace(spaceID) { $0.topicAgentBetweenMessages = on }
    }

    /// Edit Space's "Connectors for topics" (R-38): a checkbox for each connector a topic plugin
    /// reported for the Space's account (`reportedConnectors`), checked where the Space stores its
    /// URL, and the Space's other patterns as free text. nil (a new Space) has nothing reported.
    /// The app never asks for a report: discovery runs in the plugin before a Space's first run.
    func topicConnectorChecklist(spaceID: UUID?) -> TopicConnectorChecklist {
        let reported = spaceID.map { reportedConnectors(spaceID: $0) } ?? []
        let stored = spaceID.flatMap { space($0) }?.topicConnectors ?? []
        return TopicConnectorChecklist(reported: reported, stored: stored)
    }

    /// Edit Space's save with the checkbox list: the checked URLs, then the free text's patterns.
    func setTopicSettings(spaceID: UUID, enabled: Bool, claudeFolder: String, connectors: TopicConnectorChecklist) {
        setTopicSettings(spaceID: spaceID, enabled: enabled, claudeFolder: claudeFolder,
                         connectors: connectors.patterns.joined(separator: "\n"))
    }

    nonisolated static func connectorPatterns(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

/// The checkbox model behind Edit Space's "Connectors for topics" (R-38). Each row is a connector a
/// topic plugin reported (name and URL, both already cleaned by `TopicCards.cleanConnectors`);
/// checking one stores its exact URL in `Space.topicConnectors`, which is also how the topic agent
/// tells a chosen connector's tools apart (R-35). Patterns that aren't a reported URL stay free text.
struct TopicConnectorChecklist: Equatable {
    struct Row: Equatable, Identifiable {
        let name: String
        let url: String
        var checked: Bool
        var id: String { url }
    }

    static let hint = "Open a topic in this Space once to list its connectors."

    var rows: [Row]
    /// One pattern per line, for connectors not reported (yet).
    var freeText: String

    init(reported: [(name: String, url: String)], stored: [String]) {
        let chosen = Set(stored)
        rows = reported.map { Row(name: $0.name, url: $0.url, checked: chosen.contains($0.url)) }
        let listed = Set(reported.map(\.url))
        freeText = stored.filter { !listed.contains($0) }.joined(separator: "\n")
    }

    /// Nothing reported yet: the sheet shows `hint` instead of checkboxes.
    var showsHint: Bool { rows.isEmpty }

    mutating func setChecked(_ url: String, _ checked: Bool) {
        guard let index = rows.firstIndex(where: { $0.url == url }) else { return }
        rows[index].checked = checked
    }

    /// What is stored: the checked rows' URLs in list order, then the free text's patterns
    /// (trimmed, empty lines dropped), each address once.
    var patterns: [String] {
        var seen = Set<String>()
        let all = rows.filter(\.checked).map(\.url) + AppState.connectorPatterns(freeText)
        return all.filter { seen.insert($0).inserted }
    }
}
