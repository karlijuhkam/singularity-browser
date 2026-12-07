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

    /// The View menu's title: what ⌃⌘T switches to.
    func windowModeToggleTitle(in windowID: UUID?) -> String {
        windowMode(in: windowID) == .topics ? "Classic" : "Topics"
    }

    /// ⌃⌘T. Does nothing while the Space has Topics off.
    func toggleWindowMode(in windowID: UUID?) {
        guard topicsAvailable(in: windowID) else { return }
        setWindowMode(windowMode(in: windowID) == .topics ? .classic : .topics, in: windowID)
    }

    /// Topic commands (previous, next, above, below) act only in topic mode.
    func topicCommandsAvailable(in windowID: UUID?) -> Bool {
        windowMode(in: windowID) == .topics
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
        windowMode(in: windowID) != .topics || stageIsOpen(in: windowID)
    }

    // MARK: - Above and below

    /// The topic `offset` places away in the sidebar's order as shown (groups top to bottom).
    /// With no topic selected, +1 gives the first and -1 the last. Nil at either end.
    func adjacentTopic(_ offset: Int, in windowID: UUID?) -> ThreadSummary.ID? {
        guard topicCommandsAvailable(in: windowID) else { return nil }
        let order = topicGroups(in: windowID).flatMap(\.topics).map(\.id)
        guard !order.isEmpty else { return nil }
        guard let current = selectedTopic(in: windowID)?.id, let index = order.firstIndex(of: current) else {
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

    /// "New Topic…": topic mode if it is not on yet, then the "New topic" line takes the keyboard.
    func startNewTopic(in windowID: UUID?) {
        guard topicsAvailable(in: windowID) else { return }
        if windowMode(in: windowID) != .topics { setWindowMode(.topics, in: windowID) }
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
    }

    static func connectorPatterns(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
