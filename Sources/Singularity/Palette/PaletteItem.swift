import Foundation
import SingularityCore

/// One row in the command palette.
struct PaletteItem: Identifiable {
    enum Icon {
        case symbol(String)
        case favicon(host: String)
    }

    enum Action {
        case openURL(URL)
        case selectTab(UUID)
        case run(@MainActor () -> Void)
    }

    let id: String
    let title: String
    let subtitle: String
    let hint: String
    let icon: Icon
    let action: Action

    /// Commands that act on the overview itself: choosing them doesn't leave it.
    static let keepsOverview: Set<String> = ["cmd-show-overview", "cmd-close-thread"]
}

/// Builds the palette's result list for a query: open tabs, this Space's history and commands,
/// ranked by fuzzy score, with a "open URL" or "search" row derived from the text itself.
@MainActor
enum PaletteResults {
    static func items(for query: String, mode: PaletteMode, state: AppState) -> [PaletteItem] {
        // The thread's place picker lists every Space: it needs no selected one.
        if case .threadPlace(let threadID) = mode {
            return threadPlaceItems(threadID, matching: query.trimmingCharacters(in: .whitespacesAndNewlines), state: state)
        }
        guard let space = state.selectedSpace else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)

        // The "New terminal in" picker lists only the Space's projects: no tabs, no URLs.
        if case .newTerminalIn(let folderID, let adoptForFolder, let launcherID) = mode {
            return projectItems(space, matching: trimmed, state: state, folderID: folderID, adoptForFolder: adoptForFolder,
                                launcherID: launcherID)
        }

        // "Split with…": only things that can go into a pane (other tabs, a new terminal, a URL).
        var splitTarget: UUID?
        if case .splitWith(_, let beside) = mode { splitTarget = beside }
        // The home's own row doesn't offer the home itself (Return on "home" would do nothing).
        var leftOut = splitTarget
        if case .home(let homeID) = mode { leftOut = homeID }

        let tabs = tabItems(space).filter { $0.id != "tab-\(leftOut?.uuidString ?? "")" }
        let openURLs = Set(space.tabs.compactMap(\.url))
        let history = state.history(for: space.id)
            .filter { !openURLs.contains($0.url) }
            .prefix(500)
            .map(historyItem)
        let commands: [PaletteItem]
        if case .splitWith(let edge, let beside) = mode {
            commands = [
                PaletteItem(id: "cmd-split-tab", title: "New Tab", subtitle: "", hint: "Command",
                            icon: .symbol("plus.square"), action: .run { state.newInSplit(.tab, edge: edge, beside: beside) }),
                PaletteItem(id: "cmd-split-terminal", title: "New Terminal", subtitle: "", hint: "Command",
                            icon: .symbol("terminal"), action: .run { state.openTerminalInSplit(edge: edge, beside: beside) }),
                PaletteItem(id: "cmd-split-note", title: "New Note", subtitle: "", hint: "Command",
                            icon: .symbol("note.text.badge.plus"), action: .run { state.newInSplit(.note, edge: edge, beside: beside) }),
            ]
        } else {
            commands = commandItems(state: state, space: space)
        }
        let openArtifacts = Set(space.tabs.compactMap(\.artifactPath))
        let artifacts = (splitTarget != nil ? [] : state.artifacts.host(space.id)?.pages ?? [])
            .filter { !openArtifacts.contains($0) }
            .map { path in
                PaletteItem(id: "artifact-\(path)", title: (path as NSString).lastPathComponent, subtitle: "artifacts/\(path)",
                            hint: "Artifact", icon: .symbol("doc.richtext"), action: .run { state.openArtifact(path) })
            }

        // The Space's notes that have no tab (read from disk when the palette opened).
        let notes = (splitTarget != nil ? [] : state.paletteNotes).map { path in
            PaletteItem(id: "note-\(path)", title: NoteFiles.title(ofPath: path), subtitle: NoteFiles.subtitle(tabPath: path),
                        hint: "Note", icon: .symbol("note.text"), action: .run { state.openNote(path) })
        }

        if trimmed.isEmpty {
            return Array(tabs.prefix(8)) + commands
        }

        // Fuzzy subsequence matching accepts almost anything against a long URL, so require
        // roughly two points per typed character (see FuzzyMatcher's scoring).
        let threshold = trimmed.count * 200 - 100
        func ranked(_ items: [PaletteItem], bonus: Int) -> [(PaletteItem, Int)] {
            items.compactMap { item in
                guard let score = FuzzyMatcher.bestScore(trimmed, in: [item.title, item.subtitle]), score >= threshold else { return nil }
                return (item, score + bonus)
            }
        }
        let matches = (ranked(tabs, bonus: 300) + ranked(commands, bonus: 200) + ranked(artifacts, bonus: 100) + ranked(notes, bonus: 100)
            + ranked(Array(history), bonus: 0))
            .sorted { $0.1 > $1.1 }
            .prefix(30)
            .map(\.0)

        switch URLInput.classify(trimmed, searchTemplate: state.settings.searchTemplate) {
        case .url(let url):
            let open = PaletteItem(id: "open-url", title: url.absoluteString, subtitle: "", hint: "Open",
                                   icon: .symbol("arrow.up.forward.square"), action: .openURL(url))
            return [open] + matches
        case .search(let url):
            let search = PaletteItem(id: "search", title: trimmed, subtitle: "Search \(state.settings.searchEngineName)", hint: "Search",
                                     icon: .symbol("magnifyingglass"), action: .openURL(url))
            // After the matches that really contain the text, above the ones the fuzzy matcher
            // found by scattered letters; first (Return searches) when nothing really matches.
            return PaletteRanking.placingSearch(search, among: Array(matches)) {
                PaletteRanking.isConcrete(trimmed, in: [$0.title, $0.subtitle])
            }
        case nil:
            return matches
        }
    }

    /// The user chose `item` (Return or a click): closes the palette, then does it.
    ///
    /// Chosen from a home (the home's own row, or the palette over a selected home), anything
    /// that makes and selects a new tab takes the home's place (`AppState.replacingHome`); an
    /// address or search from the home's row turns the home itself into that page.
    static func perform(_ item: PaletteItem, mode: PaletteMode, state: AppState) {
        // Taken before anything else, so a home waits for at most one picker choice.
        let pickerHome = state.takeHomeAwaitingPicker()
        // The topic strip's "+": what this choice makes lands in the topic's folder.
        let topicFolder = state.takePaletteTargetFolder()
        state.palette = nil
        // A choice goes somewhere in the window (a tab, a page, a terminal): the overview steps
        // aside, except for the overview's own commands.
        // The place picker's choice is the overview's own too: P comes back to the list.
        let isPlacePicker = if case .threadPlace = mode { true } else { false }
        if !PaletteItem.keepsOverview.contains(item.id) && !isPlacePicker { state.leaveOverview() }
        // The user chose something: the welcome flow must not stay over it. (`showPalette` closed
        // the flow already; this keeps it true for the URL actions, which `openInNewTab` no longer does.)
        state.closeWelcome()
        let selectedHome = state.selectedSpace?.selectedTab.flatMap { $0.isHome ? $0.id : nil }
        let homeID: UUID? = switch mode {
        case .home(let id): id
        case .newTerminalIn: pickerHome
        case .newTab, .navigateCurrent: selectedHome
        case .splitWith: nil // a pane beside the home is not the home's replacement
        case .threadPlace: nil // writes a thread file, opens no tab
        }
        state.intoTopicFolder(topicFolder) { state.replacingHome(homeID) {
            switch item.action {
            case .openURL(let url):
                switch mode {
                case .newTab: state.openInNewTab(url, intoShownTopic: true)
                case .navigateCurrent: state.navigateSelectedTab(to: url)
                case .home(let id): state.homeNavigate(id, to: url)
                case .splitWith(let edge, let beside): state.openInSplit(url, edge: edge, beside: beside)
                case .newTerminalIn, .threadPlace: break // these modes have no URL rows
                }
            case .selectTab(let id):
                if case .splitWith(let edge, let beside) = mode {
                    state.splitTab(id, beside: beside, edge: edge)
                } else {
                    state.selectTab(id)
                }
            case .run(let action):
                action()
            }
        } }
    }

    /// The picker's rows, in Core's order (last used first, the Space's folder last). Typing
    /// filters them with the same fuzzy threshold as the rest of the palette, best match first.
    private static func projectItems(_ space: Space, matching query: String, state: AppState,
                                     folderID: UUID?, adoptForFolder: Bool, launcherID: UUID?) -> [PaletteItem] {
        let items = space.projectChoices.map { choice in
            PaletteItem(id: "project-\(choice.id)", title: choice.name, subtitle: choice.path,
                        hint: choice.projectID != nil && choice.projectID == space.lastProjectID ? "Last used" : "",
                        icon: .symbol(choice.projectID == nil ? "house" : "folder"),
                        action: .run {
                            state.startTerminal(choice: choice.projectID, inFolder: folderID, adoptForFolder: adoptForFolder,
                                                launcherID: launcherID)
                        })
        }
        guard !query.isEmpty else { return items }
        let threshold = query.count * 200 - 100
        return items
            .compactMap { item -> (PaletteItem, Int)? in
                guard let score = FuzzyMatcher.bestScore(query, in: [item.title, item.subtitle]), score >= threshold else { return nil }
                return (item, score)
            }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    /// The place picker (the overview's P): "No place", then every Space followed by its folders
    /// in the sidebar's tree order, indented by depth. The thread's present place says so. Typing
    /// filters by the names (a folder also by its Space's), best match first.
    private static func threadPlaceItems(_ threadID: UUID, matching query: String, state: AppState) -> [PaletteItem] {
        let current = state.threads.threads.first { $0.id == threadID }?.pointer
        var rows: [(item: PaletteItem, names: [String])] = []
        let noPlace: Bool = if case .noPlace = current { true } else { false }
        rows.append((PaletteItem(id: "place-none", title: "No place", subtitle: "", hint: noPlace ? "Current" : "",
                                 icon: .symbol("tray"), action: .run { state.setThreadPlace(threadID, spaceID: nil, folderID: nil) }),
                     ["No place"]))
        for space in state.spaces {
            let spaceIsCurrent: Bool = if case .spaceOnly(let id, _) = current { id == space.id } else { false }
            rows.append((PaletteItem(id: "place-\(space.id)", title: space.name, subtitle: "Space", hint: spaceIsCurrent ? "Current" : "",
                                     icon: .symbol("square.stack"),
                                     action: .run { state.setThreadPlace(threadID, spaceID: space.id, folderID: nil) }),
                         [space.name]))
            for entry in space.foldersInTreeOrder {
                let folder = entry.folder
                let isCurrent: Bool = if case .resolved(let s, let f) = current { s == space.id && f == folder.id } else { false }
                let indent = String(repeating: "    ", count: entry.depth + 1)
                rows.append((PaletteItem(id: "place-\(space.id)-\(folder.id)", title: indent + folder.name, subtitle: space.name,
                                         hint: isCurrent ? "Current" : "", icon: .symbol("folder"),
                                         action: .run { state.setThreadPlace(threadID, spaceID: space.id, folderID: folder.id) }),
                             [folder.name, space.name]))
            }
        }
        guard !query.isEmpty else { return rows.map(\.item) }
        let threshold = query.count * 200 - 100
        return rows
            .compactMap { row -> (PaletteItem, Int)? in
                guard let score = FuzzyMatcher.bestScore(query, in: row.names), score >= threshold else { return nil }
                return (row.item, score)
            }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    private static func tabItems(_ space: Space) -> [PaletteItem] {
        space.tabsInSidebarOrder.map { tab in
            let icon: PaletteItem.Icon = if tab.isTerminal {
                .symbol("terminal")
            } else if tab.isPlugin {
                .symbol("puzzlepiece.extension")
            } else if tab.isNote {
                .symbol("note.text")
            } else if tab.isHome {
                .symbol("house")
            } else if tab.isArtifact {
                .symbol("doc.richtext")
            } else {
                tab.url?.host().map { .favicon(host: $0) } ?? .symbol("globe")
            }
            return PaletteItem(
                id: "tab-\(tab.id)",
                title: tab.displayTitle,
                subtitle: tab.url?.absoluteString ?? tab.workingDirectory ?? tab.artifactPath.map { "artifacts/\($0)" }
                    ?? tab.notePath.map { NoteFiles.subtitle(tabPath: $0) } ?? "",
                hint: tab.id == space.selectedTabID ? "Current Tab" : "Switch to Tab",
                icon: icon,
                action: .selectTab(tab.id)
            )
        }
    }

    private static func historyItem(_ entry: HistoryEntry) -> PaletteItem {
        PaletteItem(
            id: "history-\(entry.url.absoluteString)",
            title: entry.title.isEmpty ? (entry.url.host() ?? entry.url.absoluteString) : entry.title,
            subtitle: entry.url.absoluteString,
            hint: "History",
            icon: entry.url.host().map { .favicon(host: $0) } ?? .symbol("clock"),
            action: .openURL(entry.url)
        )
    }

    /// Each panel plugin's page, as its place allows: shown in neither place, it can be shown in the
    /// panel or opened as a tab; in the panel, opened as a tab; as a tab, shown (its tab selected)
    /// or moved back to the panel.
    private static func pluginPageItems(
        state: AppState, command: (String, String, String, @escaping @MainActor () -> Void) -> PaletteItem
    ) -> [PaletteItem] {
        var items: [PaletteItem] = []
        for plugin in state.plugins.panelPlugins() {
            let id = plugin.id
            let title = state.pluginTitle(id)
            let show = command("plugin-show-\(id)", "Show \(title)", "puzzlepiece.extension") { state.showPluginPanel(id) }
            let asTab = command("plugin-tab-\(id)", "Open \(title) as Tab", "puzzlepiece.extension") { state.openPluginPageAsTab(id) }
            let toPanel = command("plugin-panel-\(id)", "Move \(title) to Side Panel", "sidebar.right") {
                state.movePluginPageToPanel(id)
            }
            switch PluginSurface.place(of: id, panel: state.settings.pluginPanel, spaces: state.spaces) {
            case .hidden: items += [show, asTab]
            case .panel: items += [asTab]
            case .tab: items += [show, toPanel]
            }
        }
        return items
    }

    /// Topic commands: only in a Space with Topics on. The topics themselves are listed in focus
    /// and in classic, whose sidebar lists them too (owner correction 2).
    private static func topicItems(state: AppState, space: Space,
                                   command: (String, String, String, @escaping @MainActor () -> Void) -> PaletteItem) -> [PaletteItem] {
        guard space.topicsEnabled else { return [] }
        var items = [command("new-chat", "New Chat", "bubble.left.and.bubble.right") { state.newChat(in: nil) },
                     command("new-topic", "New Topic…", "plus.bubble") { state.startNewTopic(in: nil) }]
        for topic in state.paletteTopics(in: nil) {
            let title = OverviewModel.clean(topic.title, limit: 80)
            items.append(command("go-topic-\(topic.id)", "Go to Topic: \(title)", "bubble.left") {
                state.enterTopic(topic.id, in: nil)
            })
        }
        if let folderID = state.makeTopicFolderID(in: space.id) {
            items.append(command("make-topic-folder", "Make Topic from Folder", "folder.badge.plus") {
                state.makeTopic(fromFolder: folderID, in: space.id)
            })
        }
        // ⌘⇧W is Close Window: closing a topic is a palette command and the topic header's menu.
        // Only for the topic on screen (focus or the classic topic view), never classic's last topic.
        if state.showsTopicView(in: nil), let topic = state.selectedTopic(in: nil) {
            let title = OverviewModel.clean(topic.title, limit: 80)
            items.append(command("close-topic", "Close Topic: \(title)", "xmark.circle") { state.closeTopic(topic.id) })
        }
        return items
    }

    private static func commandItems(state: AppState, space: Space) -> [PaletteItem] {
        func command(_ id: String, _ title: String, _ symbol: String, _ run: @escaping @MainActor () -> Void) -> PaletteItem {
            PaletteItem(id: "cmd-\(id)", title: title, subtitle: "", hint: "Command", icon: .symbol(symbol), action: .run(run))
        }

        var items: [PaletteItem] = []
        // A quiet notice instead of a sheet: new, changed or broken plugins wait here until the
        // user chooses to look (an automatic approval sheet would invite reflex approval).
        let needReview = state.plugins.plugins.filter(\.needsReview).count
        if let title = PluginStatusText.reviewTitle(count: needReview) {
            items.append(command("plugins-review", title, "puzzlepiece.extension") { state.showPluginSettings() })
        }
        for other in state.spaces where other.id != space.id {
            items.append(command("space-\(other.id)", "Switch to Space: \(other.name)", "square.stack") {
                state.userSelectSpace(other.id)
            })
        }
        items.append(command("new-terminal", "New Terminal", "terminal") { state.openTerminal() })
        items.append(command("new-note", "New Note", "note.text.badge.plus") { state.newNote() })
        items.append(command("new-window", "New Window", "macwindow.badge.plus") { state.newWindow() })
        items.append(command("private-window", "New Private Window", "eye.slash") { state.openPrivateWindow() })
        items.append(command("today-note", "Today's Note", "calendar") { state.openTodayNote() })
        if state.today != nil {
            // The owner ends the day without Today's model (also on the Now line's context menu).
            items.append(command("today-end-day", "End Day", "moon") { TodayNowLine.endDay(state) })
        }
        items.append(command("open-file", "Open Markdown File…", "doc.text") { state.openMarkdownFilePanel() })
        for launcher in state.launchers {
            items.append(command("launcher-\(launcher.id)", "New \(launcher.displayName) Terminal", "terminal") {
                state.openTerminal(launcher: launcher)
            })
        }
        items.append(command("toggle-sidebar", state.settings.sidebarHidden ? "Show Sidebar" : "Hide Sidebar", "sidebar.left") {
            state.toggleSidebar()
        })
        items.append(command("show-inbox", "Show Inbox", "tray") { state.inbox.showPanel(takingFocus: true) })
        items.append(command("show-overview", state.showsOverview(in: nil) ? "Hide Overview" : "Show Overview",
                             "list.bullet.rectangle") { state.toggleOverview() })
        if state.showsOverview(in: nil), let id = state.overview.selectedID,
           let thread = state.threads.threads.first(where: { $0.id == id }) {
            items.append(command("close-thread", "Close Thread: \(OverviewModel.clean(thread.title, limit: 80))",
                                 "checkmark.circle") { state.overview.press(.close) })
        } else if let thread = state.threadToClose() {
            items.append(command("close-thread", "Close Thread: \(OverviewModel.clean(thread.title, limit: 80))",
                                 "checkmark.circle") { state.closeThreadInFront() })
        }
        items += pluginPageItems(state: state, command: command)
        items += topicItems(state: state, space: space, command: command)
        if !space.projects.isEmpty {
            items.append(command("new-terminal-in", "New Terminal in…", "terminal") { state.openTerminalChoosingProject() })
        }
        if let tab = space.selectedTab {
            if tab.folderID == nil, !tab.isFavorite {
                items.append(command("pin", tab.isPinned ? "Unpin Current Tab" : "Pin Current Tab", "pin") {
                    state.togglePin(tab.id)
                })
            }
            if !tab.isTerminal && !tab.isPlugin && !tab.isNote && !tab.isHome {
                items.append(command("reload", "Reload Page", "arrow.clockwise") {
                    state.web.existingController(tab.id)?.reload()
                })
            }
            if !tab.isFavorite {
                items.append(command("close", "Close Current Tab", "xmark") {
                    state.closeTab(tab.id)
                })
            }
        }
        // A favorite is never in a split.
        if let tab = space.selectedTab, !tab.isFavorite {
            items.append(command("split-right", "Split Right with…", "rectangle.split.2x1") {
                state.showSplitPalette(.right, beside: tab.id)
            })
            items.append(command("split-down", "Split Down with…", "rectangle.split.1x2") {
                state.showSplitPalette(.bottom, beside: tab.id)
            })
            if space.splitGroup(containing: tab.id) != nil {
                items.append(command("split-remove", "Remove Current Tab from Split", "rectangle") {
                    state.removeFromSplit(tab.id)
                })
            }
        }
        items.append(command("new-folder", "New Folder…", "folder.badge.plus") { state.promptNewFolder() })
        items.append(command("artifacts-folder", "Show Artifacts Folder in Finder", "folder") { state.revealArtifactsFolder() })
        items.append(command("notes-folder", "Show Notes Folder in Finder", "folder") { state.revealNotesFolder() })
        items.append(command("agent-log", "Show Agent Log File", "doc.text.magnifyingglass") { state.revealAgentLog() })
        items.append(command("new-space", "New Space…", "plus.square.on.square") {
            state.showSpaceEditor(spaceID: nil)
        })
        items.append(command("edit-space", "Edit Space “\(space.name)”…", "slider.horizontal.3") {
            state.showSpaceEditor(spaceID: space.id)
        })
        items.append(command("welcome", "Welcome to Singularity…", "questionmark.circle") { state.showWelcome() })
        // Listed even in a copy that doesn't update itself (the palette has no disabled rows); it then does nothing.
        items.append(command("check-updates", "Check for Updates…", "arrow.down.circle") { state.updates.checkNow() })
        #if DEBUG
        items.append(command("plugins-test-op", "Plugins: Test 1Password CLI", "key") { PluginDebugCommands.testOnePasswordCLI() })
        #endif
        return items
    }
}
