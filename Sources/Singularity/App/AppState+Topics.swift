import AppKit
import SingularityCore

/// What a browser window draws (`AppState.browserLayout(in:)`, `MainView.browser(windowWidth:)`).
enum BrowserLayout: Equatable {
    case overview, topics, classic
}

/// What `enterTopic` did.
enum EnterTopicResult: Equatable {
    case entered
    /// A topic whose folder is gone (or that never had one): nothing to show.
    case noFolder
    /// Not a topic (no `topic: true`, closed, or no such thread).
    case notATopic
}

/// The topic workspace in a browser window (spec 2026-12-07-topic-workspace-design.md): the
/// window's mode, the topic it shows, the stage, making and closing topics. Like the overview, the
/// mode lives in the window's record (`BrowserWindowState.mode`, `selectedTopicIDs`) for every
/// window, the front one included. The rules are Core's (`TopicRules`, `TopicMemory`); the files
/// are `ThreadCenter`'s.
///
/// **The stage and one place per tab.** In topic mode a window's stage is its topic's
/// `TopicPlace.stageTabID` (through `TopicRules.firstStage`), not whatever happens to be selected.
/// The stage tab is also the window's selected tab, so the existing one-place rule keeps it live in
/// one window: the front window wins, and `reconcileWindows` pins every other topic-mode window to
/// its stage tab while it is free, else to nothing (never to a free tab from outside the topic).
/// Such a window then reports `stageShownElsewhere(in:)` and the view draws a placeholder whose
/// button calls `bringStageHere(in:)`. A window coming forward does not take the stage by itself
/// (a window coming forward is not going to a tab).
extension AppState {
    // MARK: - The window mode

    private func windowRecord(_ windowID: UUID?) -> BrowserWindowState? {
        guard let id = windowID ?? frontWindowID else { return nil }
        return windows.first { $0.id == id }
    }

    /// `.topics` only when the window's record says so and the Space it shows has Topics on.
    func windowMode(in windowID: UUID?) -> WindowMode {
        guard windowRecord(windowID)?.mode == .topics, shownSpace(in: windowID)?.topicsEnabled == true else { return .classic }
        return .topics
    }

    /// Switches a window between classic and topics (nil: the front window). Saved with the window.
    /// Topics is a focus mode (owner correction, 2026-12-08): going in remembers whether the
    /// window's sidebar was hidden and hides it (the sidebar key then shows the topic list);
    /// coming out puts the sidebar back as it was (shown when nothing was remembered: a window
    /// that went into topics before 0.24). Use `enterFocus` / `leaveFocus` for the owner's commands.
    func setWindowMode(_ mode: WindowMode, in windowID: UUID?) {
        guard let id = windowID ?? frontWindowID, let index = windows.firstIndex(where: { $0.id == id }),
              windows[index].mode != mode else { return }
        windows[index].mode = mode
        if mode == .topics {
            windows[index].sidebarHiddenBeforeFocus = windows[index].sidebarHidden
            setSidebarHidden(true, window: id)
        } else {
            let before = windows[index].sidebarHiddenBeforeFocus ?? false
            windows[index].sidebarHiddenBeforeFocus = nil
            setSidebarHidden(before, window: id)
        }
        stateFileDirty = true
        scheduleSave()
        if isFront(id) { repinFrontStage() }
        reconcileWindows()
    }

    // MARK: - The topic view in classic

    /// The window draws the topic view: in focus, or in classic while it shows a topic
    /// (`showsClassicTopic`). Everything about the stage, the stream page, new tabs and what is on
    /// screen reads this; only the sidebar (the tab list or the topic list) and the header's button
    /// (Focus or Back to Classic) ask which of the two it is (`windowMode`).
    func showsTopicView(in windowID: UUID?) -> Bool {
        windowMode(in: windowID) == .topics || showsClassicTopic(in: windowID)
    }

    /// Classic with a topic shown in the page's place (owner correction 2): the Space has Topics on,
    /// the window's record says it shows its topic in this Space (`classicTopicSpaces`), and that
    /// topic is still open on a folder of the Space.
    func showsClassicTopic(in windowID: UUID?) -> Bool {
        guard windowMode(in: windowID) == .classic, let space = shownSpace(in: windowID), space.topicsEnabled,
              windowRecord(windowID)?.classicTopicSpaces.contains(space.id) == true else { return false }
        return selectedTopic(in: windowID) != nil
    }

    /// Classic shows (true) or stops showing (false) the window's topic in `spaceID`. Saved with
    /// the window. Focus doesn't read it, so it is kept through focus.
    func setClassicTopicShown(_ shown: Bool, spaceID: UUID, in windowID: UUID?) {
        guard let id = windowID ?? frontWindowID, let index = windows.firstIndex(where: { $0.id == id }) else { return }
        let changed = shown ? windows[index].classicTopicSpaces.insert(spaceID).inserted
            : windows[index].classicTopicSpaces.remove(spaceID) != nil
        guard changed else { return }
        stateFileDirty = true
        scheduleSave()
        // The front window's topic view counts as being in its topic (`threadsOwnerIsIn`): the
        // leave machine must hear when it stops (this runs after the selection was loaded).
        if isFront(id) { feedThreadLeaves() }
    }

    /// A classic topic row: the window shows that topic in the topic view, its sidebar staying.
    /// The same as entering it in focus (`enterTopic` marks the Space in `classicTopicSpaces`).
    func showTopic(_ id: ThreadSummary.ID, in windowID: UUID?) {
        enterTopic(id, in: windowID)
    }

    /// The tabs the classic tab list doesn't show: every tab of an open topic's folder and its
    /// subfolders (they are the topic's items, on its strip). Empty in a Space with Topics off.
    func classicHiddenTabIDs(in space: Space) -> Set<UUID> {
        guard space.topicsEnabled else { return [] }
        var hidden = Set<UUID>()
        for folder in topicFolderIDs(in: space) { hidden.formUnion(ThreadRules.tabs(inFolder: folder, of: space)) }
        return hidden
    }

    /// The top-level folders the classic tab list leaves out: open topics' folders (in a Space
    /// with Topics on; with it off none). Every move the app makes by a drawn row passes these as
    /// `hiding:`, so a row number counts what the owner sees.
    func classicHiddenFolderIDs(in space: Space) -> Set<UUID> {
        space.topicsEnabled ? topicFolderIDs(in: space) : []
    }

    /// Pinned's or Tabs' entries as the classic tab list draws them: rows and top-level folders,
    /// topics' folders left out.
    func classicEntries(in section: FolderSection, space: Space) -> [SidebarEntry] {
        space.sidebarEntries(in: section, hiding: classicHiddenFolderIDs(in: space))
    }

    /// May folder `folderID` move to `section` (`TopicRules.folderMoveAllowed`)? The one rule for
    /// the drop, the menu's items and `moveFolder`. With Topics off too: a former topic's folder is
    /// drawn as an ordinary one then, but topics never nest when Topics comes back on, so it keeps
    /// its place and its menu items are disabled.
    func mayMoveFolder(_ folderID: UUID, to section: SidebarSection, in space: Space) -> Bool {
        TopicRules.folderMoveAllowed(folderID, to: section, space: space, topicFolders: topicFolderIDs(in: space))
    }

    /// The folders the folder menu's "Move Folder to" offers for `folderID`: every folder it may go
    /// into (`TopicRules.folderMoveAllowed`), so never itself, a folder inside it, or a topic's
    /// folder or one inside it. Tree order, with depth.
    func folderMoveTargets(for folderID: UUID, in space: Space) -> [(folder: Folder, depth: Int)] {
        let topicFolders = topicFolderIDs(in: space)
        return space.foldersInTreeOrder.filter { target in
            TopicRules.folderMoveAllowed(folderID, to: .folder(target.folder.id), space: space, topicFolders: topicFolders)
        }
    }

    /// The folders the classic tab list shows under `parentID`: all but open topics' folders (in a
    /// Space with Topics on; with it off every folder is an ordinary one).
    func classicFolders(of parentID: UUID?, in space: Space) -> [Folder] {
        TopicRules.classicFolders(of: parentID, in: space, topicFolders: space.topicsEnabled ? topicFolderIDs(in: space) : [])
    }

    /// The classic sidebar's Topics section: the Space's open topics, one row each, in the topic
    /// list's order (its groups one after the other) with each one's group for the state dot.
    func classicTopicRows(in windowID: UUID?) -> [(topic: ThreadSummary, kind: TopicGroupKind)] {
        guard shownSpace(in: windowID)?.topicsEnabled == true else { return [] }
        return topicGroups(in: windowID).flatMap { group in group.topics.map { ($0, group.kind) } }
    }

    // MARK: - Reading

    /// The sidebar's groups for the Space the window shows.
    func topicGroups(in windowID: UUID?) -> [TopicGroup] {
        guard let space = shownSpace(in: windowID) else { return [] }
        return TopicRules.groups(TopicRules.topics(in: space, threads: threads.threads), space: space, facts: threadFacts)
    }

    /// The topic the window shows in its Space: still a topic, still on a folder of that Space.
    func selectedTopic(in windowID: UUID?) -> ThreadSummary? {
        guard let space = shownSpace(in: windowID), let id = windowRecord(windowID)?.selectedTopicIDs[space.id],
              let thread = threads.threads.first(where: { $0.id == id }) else { return nil }
        return TopicRules.topics(in: space, threads: [thread]).first
    }

    /// The topic's items, in strip order.
    private func topicItems(_ topic: ThreadSummary) -> (space: Space, items: [TopicItem])? {
        guard case .resolved(let spaceID, let folderID) = topic.pointer, let space = space(spaceID),
              space.folder(folderID) != nil else { return nil }
        return (space, TopicRules.strip(folderID: folderID, space: space, board: threadFacts.board,
                                        badges: topicMemory.badges[topic.id] ?? [:]))
    }

    /// The topic's stage item: where it was left, else the file's `stage`, else its first kept item.
    private func stage(of topic: ThreadSummary) -> UUID? {
        guard let (_, items) = topicItems(topic) else { return nil }
        let fileStage = topic.fields[.stage].flatMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespaces)) }
        return TopicRules.firstStage(stage: topicMemory.places[topic.id]?.stageTabID ?? fileStage, items: items)
    }

    /// The tab on the window's stage (its selected topic's), whether or not the stage is open.
    func stageTabID(in windowID: UUID?) -> UUID? {
        selectedTopic(in: windowID).flatMap(stage(of:))
    }

    /// The stage is open (the stream narrowed to the left) for the window's topic.
    func stageIsOpen(in windowID: UUID?) -> Bool {
        guard let topic = selectedTopic(in: windowID) else { return false }
        return topicMemory.places[topic.id]?.stageOpen ?? false
    }

    /// For the view (a placeholder instead of the stage): the window is in topic mode and its stage
    /// tab is live in another window. `bringStageHere(in:)` takes it back.
    func stageShownElsewhere(in windowID: UUID?) -> Bool {
        guard showsTopicView(in: windowID), let stage = stageTabID(in: windowID),
              let shower = windowIDShowing(stage) else { return false }
        return shower != (windowID ?? frontWindowID)
    }

    // MARK: - Entering

    /// Shows a topic in a window: the place of the topic being left is kept, the visit is recorded
    /// for back/forward, and the stage item becomes the window's selected tab. Writes nothing to the
    /// thread's file (entering is not a move).
    @discardableResult
    func enterTopic(_ id: ThreadSummary.ID, in windowID: UUID?) -> EnterTopicResult {
        guard let thread = threads.threads.first(where: { $0.id == id }), TopicRules.isTopic(thread) else { return .notATopic }
        guard case .resolved(let spaceID, let folderID) = thread.pointer, let space = space(spaceID),
              space.folder(folderID) != nil else { return .noFolder }
        guard let windowID = windowID ?? frontWindowID, windows.contains(where: { $0.id == windowID }) else { return .notATopic }
        let front = isFront(windowID)
        // New Chat's request for the keyboard belongs to its topic only.
        if chatFocusTopic != id { chatFocusTopic = nil }

        // The topic being left keeps the tab its window had on the stage.
        if let leaving = selectedTopic(in: windowID), leaving.id != id, let shown = shownSpace(in: windowID),
           let selected = shownTabID(in: windowID, space: shown),
           topicItems(leaving)?.items.contains(where: { $0.tabID == selected }) == true {
            topicMemory.places[leaving.id, default: TopicPlace()].stageTabID = selected
        }

        if front {
            leaveOverview(in: windowID)
            if selectedSpaceID != spaceID {
                // The Space switch's own selection is not a choice of a tab: it must not show
                // another topic on the way (`followSelectionOntoStage`).
                let paused = topicFollowPaused
                topicFollowPaused = true
                userSelectSpace(spaceID)
                topicFollowPaused = paused
            }
        } else if let index = windows.firstIndex(where: { $0.id == windowID }), windows[index].spaceID != spaceID {
            windows[index].spaceID = spaceID
        }
        topicMemory.visit(id, window: windowID)
        // Its stream page becomes the most recently entered (the six kept pages follow entries).
        plugins.topicEntered(id)
        if let index = windows.firstIndex(where: { $0.id == windowID }) {
            windows[index].selectedTopicIDs[spaceID] = id
            // Classic shows it too (and shows it again after focus): owner correction 2.
            windows[index].classicTopicSpaces.insert(spaceID)
        }
        stateFileDirty = true
        scheduleSave()

        let stage = stage(of: thread)
        if var place = topicMemory.places[id] {
            place.stageTabID = stage
            topicMemory.places[id] = place
        } else {
            topicMemory.places[id] = TopicPlace(stageTabID: stage, stageOpen: stage != nil)
        }

        // The owner comes (back) to the topic with its stage open: what is on it has been seen.
        // Not for an agent's select that made the window follow (`agentSelectedTabID`).
        if let stage, topicMemory.places[id]?.stageOpen == true, agentSelectedTabID != stage {
            ownerStaged(stage, topic: id)
        }
        if front {
            if let stage {
                selectTab(stage)
            } else if self.space(spaceID)?.selectedTabID != nil {
                mutateSpace(spaceID) { $0.selectedTabID = nil }
            }
        } else if let index = windows.firstIndex(where: { $0.id == windowID }) {
            windows[index].selectedTabIDs[spaceID] = stage
            reconcileWindows()
            loadBackgroundWindows()
        }
        // Being in the topic counts from here, also for a topic with no tab (no selection to load).
        if front { feedThreadLeaves() }
        // Its herdr-core terminals attach after the view is drawn: entering never waits on them.
        Task { @MainActor [weak self] in await self?.warmTopicTerminals(id) }
        return .entered
    }

    // MARK: - Terminals that stay (herdr-core)

    /// Attaches the topic's herdr-core terminals, so their live views are ready when the owner puts
    /// one on the stage. Attach only, nothing is restarted: a terminal tab is warmed only while its
    /// own herdr terminal (`sg-<tab id>`) is alive (`herdrTerminalIsLive`); one whose shell is gone
    /// is skipped and gets a shell only when the owner shows it, as before. A live one goes through
    /// the path a terminal coming on screen takes (`loadTab`), which for a live terminal runs only
    /// `hc attach`. Only with herdr-core terminals on and `hc` installed: with the built-in terminal
    /// it would start login shells the owner didn't open. With fakes in place
    /// (`terminalHandleOverride`) it starts nothing, as `loadTab` does.
    func warmTopicTerminals(_ id: ThreadSummary.ID) async {
        guard settings.terminalUsesHerdrCore, let hc = herdrLocator(),
              let topic = threads.threads.first(where: { $0.id == id }), let (space, items) = topicItems(topic) else { return }
        let candidates = items.map(\.tabID).filter { tabID in
            space.tab(tabID)?.isTerminal == true && terminals.existingSession(tabID) == nil
        }
        for tabID in candidates {
            guard await herdrTerminalIsLive(tabID, hc: hc) else { continue }
            // Things may have moved while `hc get` ran: read the tab and the setting again.
            guard settings.terminalUsesHerdrCore, let current = self.space(space.id),
                  let tab = current.tab(tabID), tab.isTerminal, terminals.existingSession(tabID) == nil else { continue }
            loadTab(tab, in: current)
        }
    }

    /// Is tab `tabID`'s own herdr terminal alive? From the listener's picture when it has one
    /// (`HerdrWatcher.facts`: no process), else one `hc get` off the main actor (`herdrLookup`).
    func herdrTerminalIsLive(_ tabID: UUID, hc: String) async -> Bool {
        let name = HerdrCore.terminalName(tabID: tabID)
        if !herdr.facts.terminals.isEmpty {
            return herdr.facts.terminals.values.contains { $0.name == name && $0.isLive }
        }
        return await herdrLookup(hc, name)
    }

    /// The topic view's note (`TopicTerminalsEndNote`): herdr-core terminals are off and the topic has
    /// a terminal tab, whose shell ends when Singularity quits.
    func topicTerminalsEndOnQuit(_ topic: ThreadSummary) -> Bool {
        guard !settings.terminalUsesHerdrCore, let (space, items) = topicItems(topic) else { return false }
        return items.contains { space.tab($0.tabID)?.isTerminal == true }
    }

    /// Back through the topics this window visited (⌘[ in topic mode).
    func topicBack(in windowID: UUID?) {
        guard let window = windowID ?? frontWindowID, let id = topicMemory.back(window: window) else { return }
        enterTopic(id, in: window)
    }

    func topicForward(in windowID: UUID?) {
        guard let window = windowID ?? frontWindowID, let id = topicMemory.forward(window: window) else { return }
        enterTopic(id, in: window)
    }

    // MARK: - The stage

    /// A pill or a card: the item goes on the window's topic's stage, and the stage opens. It is
    /// made live in the front window when that window shows the topic, else in the window that was
    /// front most recently among those that show it.
    func putOnStage(_ tabID: UUID, in windowID: UUID?) {
        guard let topic = selectedTopic(in: windowID), let (space, items) = topicItems(topic),
              items.contains(where: { $0.tabID == tabID }) else { return }
        topicMemory.places[topic.id, default: TopicPlace()].stageTabID = tabID
        topicMemory.places[topic.id]?.stageOpen = true
        ownerStaged(tabID, topic: topic.id)
        guard let target = windowShowingTopic(topic.id) else { return }
        if isFront(target) {
            leaveOverview(in: target)
            selectTab(tabID)
        } else {
            selectInBackground(tabID, spaceID: space.id, windowID: target)
        }
    }

    /// The owner put `tabID` on the topic's stage (a pill, back/forward, selecting it in the topic
    /// view): its badge is gone. Never called for an agent's select (`topic_show`, R-24).
    func ownerStaged(_ tabID: UUID, topic topicID: UUID) {
        guard topicMemory.badges[topicID]?[tabID] != nil else { return }
        topicMemory.clearBadge(tab: tabID, topic: topicID)
    }

    /// The stage closes; the stage item stays the window's selected tab (and the topic's stage).
    func closeStage(in windowID: UUID?) {
        guard let topic = selectedTopic(in: windowID) else { return }
        topicMemory.places[topic.id, default: TopicPlace()].stageOpen = false
    }

    /// The placeholder's button: this window comes forward and its stage tab is live here (the
    /// other window then shows the placeholder).
    func bringStageHere(in windowID: UUID?) {
        guard let window = windowID ?? frontWindowID, let stage = stageTabID(in: window) else { return }
        if !isFront(window) {
            activateWindow(window)
            // A click on the placeholder has already made the window key; from elsewhere (a key,
            // the palette) bring the NSWindow forward too. No NSWindow in tests.
            nsWindow(for: window)?.makeKeyAndOrderFront(nil)
        }
        if let topic = selectedTopic(in: window) { topicMemory.places[topic.id, default: TopicPlace()].stageOpen = true }
        selectTab(stage)
    }

    /// The front window if it shows the topic in topic mode, else the most recently front one that does.
    func windowShowingTopic(_ topicID: UUID) -> UUID? {
        func shows(_ id: UUID) -> Bool { showsTopicView(in: id) && selectedTopic(in: id)?.id == topicID }
        if let front = frontWindowID, shows(front) { return front }
        let others = windows.map(\.id).filter { $0 != frontWindowID && shows($0) }
        return others.min { (recentFronts.firstIndex(of: $0) ?? .max) < (recentFronts.firstIndex(of: $1) ?? .max) }
    }

    /// Topic-mode windows other than the front one and their stage tab, for `WindowLayout.reconcile`.
    func topicStages() -> [UUID: UUID?] {
        var stages: [UUID: UUID?] = [:]
        for window in windows where window.id != frontWindowID {
            guard showsTopicView(in: window.id) else { continue }
            stages[window.id] = .some(stageTabID(in: window.id))
        }
        return stages
    }

    /// A topic's tab is about to be closed by the owner: when it is the topic's stage, the next
    /// pill to the right (else the left) takes the stage, so the strip doesn't jump back to its
    /// first item. `stageOpen` stays as it is. Called before the tab leaves its Space; the agent's
    /// close doesn't call it (it keeps `firstStage`'s rule).
    func stepStageAside(closing tabID: UUID, spaceID: UUID) {
        guard let space = space(spaceID), let folderID = topicFolder(holding: tabID, in: space),
              let topic = TopicRules.topics(in: space, threads: threads.threads).first(where: {
                  if case .resolved(_, let folder) = $0.pointer { return folder == folderID }
                  return false
              }),
              stage(of: topic) == tabID, let (_, items) = topicItems(topic) else { return }
        topicMemory.places[topic.id, default: TopicPlace()].stageTabID = TopicRules.stageAfterClosing(tabID, items: items)
    }

    /// The front window in topic mode with a topic: its selected tab is the topic's stage while no
    /// other window shows it, else nothing (the view then says it is shown elsewhere). Called after
    /// a tab closed and its neighbour was picked, after a Space switch, and when topic mode or a
    /// Space's Topics switch came on. Like a Space switch, it never takes a tab from another window:
    /// only entering a topic, `putOnStage` and `bringStageHere` do.
    /// `byAgent`: after an agent's close, the stage comes back as the agent's selection.
    func repinFrontStage(byAgent: Bool = false) {
        guard showsTopicView(in: frontWindowID), let topic = selectedTopic(in: frontWindowID),
              let spaceID = selectedSpaceID else { return }
        let stage = stage(of: topic)
        topicMemory.places[topic.id, default: TopicPlace()].stageTabID = stage
        let pinned = freeFrontStage()
        guard space(spaceID)?.selectedTabID != pinned else { return }
        if let pinned {
            if byAgent { selectTabForAgent(pinned) } else { selectTab(pinned) }
        } else { mutateSpace(spaceID) { $0.selectedTabID = nil } }
    }

    /// The front window's stage tab when no other window shows it (nor a tab of its split); nil
    /// otherwise, or when the front window is not in topic mode with a topic.
    func freeFrontStage() -> UUID? {
        guard showsTopicView(in: frontWindowID), let space = selectedSpace,
              let stage = stageTabID(in: frontWindowID) else { return nil }
        let taken = takenByOtherWindows(spaceID: space.id, except: frontWindowID)
        return WindowLayout.shownTabIDs(in: space, selected: stage).isDisjoint(with: taken) ? stage : nil
    }

    // MARK: - Making

    /// The topic sidebar's or the palette's one line: a folder named after the cleaned line (60
    /// characters at most) in the window's Space, then the topic's file on it. Returns its id; the
    /// window enters it once the threads folder's scan lists it (`topicEntry`). nil (and no folder
    /// left behind) for an empty line or a file that couldn't be written: the caller keeps the line.
    /// The window shows it where the owner is: in focus in focus, in the classic topic view in
    /// classic (owner correction 2). `focusChat` (New Chat): the keyboard goes into its chat box.
    func makeTopic(line: String, in windowID: UUID?, focusChat: Bool = false) -> ThreadSummary.ID? {
        guard let clean = CaptureRules.clean(line), let space = shownSpace(in: windowID) else { return nil }
        let folder = Folder(name: String(clean.prefix(60)))
        mutateSpace(space.id) { $0.folders.append(folder) }
        let made = threads.createTopic(line: line, place: CapturePlace(spaceID: space.id, spaceName: space.name,
                                                                      folderID: folder.id, folderName: folder.name))
        guard let id = made.id else {
            mutateSpace(space.id) { $0.deleteFolder(folder.id) }
            return nil
        }
        let threads = self.threads
        // The window now, not when the scan is done: the owner may have clicked into another one.
        let window = windowID ?? frontWindowID
        // A second New Chat (or new topic) before the first one's scan finished wins: the first
        // one's entry is dropped, and so is its request for the keyboard.
        topicEntry?.cancel()
        chatFocusTopic = focusChat ? id : nil
        topicEntry = Task { [weak self] in
            await threads.rescan()
            guard !Task.isCancelled, let self else { return }
            // Only an open topic in a Space with Topics on is shown (as `enterFocus` checks).
            let shown = self.topicProgramContext(id) != nil && self.enterTopic(id, in: window) == .entered
            // Not shown (the Space's Topics went off, the topic is gone): nobody takes the keyboard.
            if !shown, self.chatFocusTopic == id { self.chatFocusTopic = nil }
        }
        return id
    }

    /// Classic's "Make Topic" on a folder: the open thread already on that folder becomes its topic
    /// (`topic: true`), else a new topic file named after the folder. The task gives the topic's id.
    /// Nil, with nothing written, for a folder inside another topic's folder or containing one:
    /// topics never nest, or one topic's agent would reach the other's tabs.
    @discardableResult
    func makeTopic(fromFolder folderID: UUID, in spaceID: UUID) -> Task<ThreadSummary.ID?, Never>? {
        guard let space = space(spaceID), let folder = space.folder(folderID),
              !folderNestsWithTopic(folderID, in: space) else { return nil }
        let threads = self.threads
        let here = PointerResult.resolved(spaceID: spaceID, folderID: folderID)
        if let existing = threads.threads.first(where: { $0.pointer == here && !Self.isClosed($0) }) {
            if TopicRules.isTopic(existing) { return Task { existing.id } }
            return Task {
                await threads.apply(ThreadPatch(set: [.topic: "true"]), to: existing.id)
                return existing.id
            }
        }
        let made = threads.createTopic(line: folder.name, place: CapturePlace(spaceID: spaceID, spaceName: space.name,
                                                                             folderID: folderID, folderName: folder.name))
        guard let id = made.id else { return nil }
        return Task {
            await threads.rescan()
            return id
        }
    }

    /// Whether a tab's or terminal's menu offers "Make Topic" (spec 2026-12-10, item 1): the Space
    /// has Topics on, the tab is no favorite, and it is in no topic: neither the folder it is shown
    /// in nor any folder above it is a topic's (`topicFolder(holding:in:)` walks up from
    /// `folderShowing`). A topic's folder beside it in the same parent doesn't count: the new
    /// folder would not nest with it.
    func canMakeTopic(fromTab tabID: UUID, in spaceID: UUID) -> Bool {
        guard let space = space(spaceID), space.topicsEnabled, let tab = space.tab(tabID), !tab.isFavorite else { return false }
        return topicFolder(holding: tabID, in: space) == nil
    }

    /// "Make Topic" on a tab or terminal: a new folder named after the tab (`TopicRules.folderName`)
    /// takes the tab's place and the tab (a split: the whole split) moves into it; a terminal whose
    /// own project differs from the one the folder would inherit gives the folder that project. Then
    /// the folder becomes a topic (`makeTopic(fromFolder:in:)`). If the topic's file can't be
    /// written, the Space is put back as it was in the same main-actor turn (no folder left behind,
    /// the tab where it was) and the result is nil. Otherwise the task waits for the topic's id,
    /// shows it in the window (taken now: the owner may click into another one meanwhile) and puts
    /// the tab on its stage.
    @discardableResult
    func makeTopic(fromTab tabID: UUID, in windowID: UUID?) -> Task<ThreadSummary.ID?, Never>? {
        guard let space = spaces.first(where: { $0.tab(tabID) != nil }), let tab = space.tab(tabID),
              canMakeTopic(fromTab: tabID, in: space.id) else { return nil }
        let snapshot = space
        let folder = Folder(name: TopicRules.folderName(forTabTitle: tab.displayTitle),
                            projectID: TopicRules.projectForTabTopic(tab: tab, space: space, parentFolder: space.folderShowing(tab)))
        let hiding = classicHiddenFolderIDs(in: space)
        var wrapped = false
        mutateSpace(space.id) { wrapped = $0.wrapInNewFolder(tabID, folder: folder, hiding: hiding) }
        guard wrapped, let made = makeTopic(fromFolder: folder.id, in: space.id) else {
            if wrapped { mutateSpace(space.id) { $0 = snapshot } }
            return nil
        }
        let window = windowID ?? frontWindowID
        return Task { [weak self] in
            guard let id = await made.value else { return nil }
            // Only an open topic in a Space with Topics on is shown (as `makeTopic(line:)` checks).
            if let self, self.topicProgramContext(id) != nil, self.enterTopic(id, in: window) == .entered {
                self.putOnStage(tabID, in: window)
            }
            return id
        }
    }

    /// Classic's "Make Topic" on a thread: `topic: true`; a thread without a folder gets one named
    /// after its title (in its Space, else the front window's). Nil, with nothing written, for a
    /// thread whose folder nests with a topic (`folderNestsWithTopic`).
    @discardableResult
    func makeTopic(fromThread id: ThreadSummary.ID) -> Task<Void, Never>? {
        guard let thread = threads.threads.first(where: { $0.id == id }), !Self.isClosed(thread) else { return nil }
        let threads = self.threads
        var patch = ThreadPatch(set: [.topic: "true"])
        let spaceID: UUID?
        switch thread.pointer {
        case .resolved(let spaceID, let folderID):
            if let space = space(spaceID), folderNestsWithTopic(folderID, in: space) { return nil }
            return Task { await threads.apply(patch, to: id) }
        case .spaceOnly(let known, _):
            spaceID = known
        case .noPlace:
            spaceID = shownSpace(in: nil)?.id
        }
        guard let spaceID, let space = space(spaceID) else { return nil }
        let folder = Folder(name: String((CaptureRules.clean(thread.title) ?? "Topic").prefix(60)))
        mutateSpace(spaceID) { $0.folders.append(folder) }
        patch.set[.space] = space.name
        patch.set[.spaceID] = space.id.uuidString
        patch.set[.folder] = folder.name
        patch.set[.folderID] = folder.id.uuidString
        return Task { [weak self] in
            let outcome = await threads.apply(patch, to: id)
            // Not written: the folder made for it would be left pointing at nothing.
            if outcome != .written && outcome != .unchanged {
                self?.mutateSpace(spaceID) { $0.deleteFolder(folder.id) }
            }
        }
    }

    private static func isClosed(_ thread: ThreadSummary) -> Bool {
        thread.path.hasPrefix(ThreadFolder.closedFolder + "/")
            || thread.fields[.status]?.trimmingCharacters(in: .whitespaces).lowercased() == "closed"
    }

    // MARK: - Closing

    /// Closes a topic: asks first when a terminal of its folder has a program in front (or herdr
    /// terminals under it), then the file moves to `Closed/`, the folder's tabs close and the
    /// topic's place and history go. nil when the owner said no (nothing changed). A close that
    /// didn't happen (refused, failed) closes no tab.
    @discardableResult
    func closeTopic(_ id: ThreadSummary.ID) -> Task<Void, Never>? {
        guard threads.threads.contains(where: { $0.id == id }) else { return nil }
        var spaceID: UUID?
        var tabIDs: [UUID] = []
        if let thread = threads.threads.first(where: { $0.id == id }),
           case .resolved(let found, let folderID) = thread.pointer, let space = space(found) {
            spaceID = found
            tabIDs = ThreadRules.tabs(inFolder: folderID, of: space)
            let warnings = tabIDs.compactMap { tabID -> String? in
                guard space.tab(tabID)?.isTerminal == true else { return nil }
                return herdr.children(of: tabID).closeWarning(program: terminalHandle(tabID)?.foregroundProgram)
            }
            if !warnings.isEmpty, !askToCloseTerminals("Close this topic?", warnings.joined(separator: " ")) { return nil }
        }
        let threads = self.threads
        // A `topic_update` merged and still waiting is dropped: the file is about to be closed.
        topicTools.dropPendingUpdate(id)
        return Task { [weak self] in
            await threads.close(id)
            guard let self,
                  threads.threads.first(where: { $0.id == id })?.path.hasPrefix(ThreadFolder.closedFolder + "/") == true
            else { return }
            if let spaceID {
                for tabID in tabIDs where self.space(spaceID)?.tab(tabID) != nil {
                    self.closeTab(tabID, in: spaceID, confirmIfBusy: false)
                }
            }
            // Its agent and its stream page go with it (the plugin hears the exit as for any end).
            self.plugins.stopTopicProgram(topic: id)
            self.plugins.endTopics { $0 == id }
            self.topicMemory.forget(id)
            for index in self.windows.indices where self.windows[index].selectedTopicIDs.values.contains(id) {
                // A window whose classic showed it shows classic's page again (also with no tab
                // selected, where no selection follows to clear it).
                for (space, topic) in self.windows[index].selectedTopicIDs where topic == id {
                    self.windows[index].classicTopicSpaces.remove(space)
                }
                self.windows[index].selectedTopicIDs = self.windows[index].selectedTopicIDs.filter { $0.value != id }
                self.stateFileDirty = true
            }
            self.scheduleSave()
            // A window that showed it no longer does: the topic is left.
            self.syncTopicRefreshGate()
        }
    }

    // MARK: - Telling the topic plugin: the owner leaves and comes back

    /// May the topic's agent run between the owner's messages (a leave note, the on-entry refresh)?
    /// Only for an open topic on a folder of a Space with Topics on, whose "between messages" switch
    /// is on and whose policy is not read-only, while a plugin with `topics` runs.
    func mayRunBetweenMessages(_ topic: ThreadSummary) -> Bool {
        guard !Self.isClosed(topic), topicProgramContext(topic.id) != nil,
              case .resolved(let spaceID, _) = topic.pointer, let space = space(spaceID),
              space.topicAgentBetweenMessages, space.agentPolicy != .readOnly else { return false }
        return !plugins.pluginsWithTopicCards().isEmpty
    }

    /// The topic the front window's topic view shows (focus, or classic showing a topic) while the
    /// owner is in it (`threadsOwnerIsIn`: the app active, the owner not idle, no overview); nil
    /// otherwise. So another app or idleness ends the visit, and coming back starts a new one.
    private func frontShownTopicID() -> UUID? {
        guard showsTopicView(in: frontWindowID), let id = selectedTopic(in: frontWindowID)?.id,
              threadsOwnerIsIn().contains(id) else { return nil }
        return id
    }

    /// Tells the gate which topic the front window shows now: the one it showed before is left,
    /// the new one entered, with one check `TopicRefreshGate.dwell` later. Called with the leave
    /// machine (`feedThreadLeaves`: entering, classic's topic view on and off, a selection, the
    /// overview), after a topic closes, when Topics change, and at every tick. Nothing when unchanged.
    func syncTopicRefreshGate() {
        let shown = frontShownTopicID()
        let previous = topicRefreshGate.shownTopic
        guard shown != previous else { return }
        let now = threads.now()
        if let previous { topicRefreshGate.left(previous, at: now) }
        topicRefreshCheck?.cancel()
        topicRefreshCheck = nil
        guard let shown else { return }
        topicRefreshGate.entered(shown, at: now)
        // A little past the dwell, so the clock has surely moved on by then.
        topicRefreshCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(TopicRefreshGate.dwell + 0.2))
            guard !Task.isCancelled else { return }
            self?.checkTopicRefresh()
        }
    }

    /// The on-entry refresh: `entered` for the topic shown long enough and not too recently
    /// refreshed (`TopicRefreshGate.due`), if it may run between messages. Asked only for that topic,
    /// so a topic that may not run uses none of its spacing. Never waits on the plugin.
    func checkTopicRefresh() {
        syncTopicRefreshGate()
        guard let shown = topicRefreshGate.shownTopic,
              let topic = threads.threads.first(where: { $0.id == shown }), mayRunBetweenMessages(topic) else { return }
        for id in topicRefreshGate.due(now: threads.now()) {
            plugins.sendTopicEvent(.entered, topic: id, lastLook: topicRefreshGate.lastLook(id))
        }
    }

    // MARK: - The stream column: one page per topic

    /// Ends the agent and the stream page of every topic that is no longer an open topic on a
    /// folder that exists in a Space with Topics on (`topicProgramContext` nil), whatever the path:
    /// its file closed, moved to `Closed/` or deleted by someone else, Topics switched off, its
    /// Space or folder deleted. Called when the thread list changes, when a Space's Topics switch
    /// changes, after a Space is deleted, and once a new threads folder has been read. A file that
    /// merely failed to read stays in the list (`ThreadCenter.read`), so it ends nothing.
    func endGoneTopicAgents() {
        plugins.endTopics { [weak self] topic in self?.topicProgramContext(topic) == nil }
    }

    /// Some browser window shows `topicID` in topic mode now (its stream page is not evicted).
    func topicIsShownInAnyWindow(_ topicID: UUID) -> Bool {
        windows.contains { showsTopicView(in: $0.id) && selectedTopic(in: $0.id)?.id == topicID }
    }

    /// What the stream column of `windowID` draws for `topicID` (asked in the view's body every
    /// time, never kept: a page can be torn down and made again). One place per page: the window
    /// `windowShowingTopic` names (the front one when it shows the topic) has it live, any other
    /// window showing the topic gets `.shownElsewhere`.
    func topicStreamContent(_ topicID: UUID, in windowID: UUID?) -> TopicStreamContent {
        guard let id = plugins.topicPagePlugin() else { return .leftOff }
        if let live = windowShowingTopic(topicID), let here = windowID ?? frontWindowID, live != here {
            return .shownElsewhere
        }
        if let host = plugins.pageHost(for: id, topic: topicID) { return .page(host, pluginID: id) }
        if plugins.pageIsStarting(id) { return .starting(title: "\(pluginTitle(id)) is starting", pluginID: id) }
        return .notRunning(title: "\(pluginTitle(id)) isn't running", reason: plugins.notRunningReason(id), pluginID: id)
    }

    /// The placeholder's button: this window comes forward, and with it the topic's stream page.
    func bringTopicStreamHere(in windowID: UUID?) {
        guard let window = windowID ?? frontWindowID, !isFront(window) else { return }
        activateWindow(window)
        // No NSWindow in tests.
        nsWindow(for: window)?.makeKeyAndOrderFront(nil)
    }

    /// Plugin `pluginID`'s stream page of `topic` is where the owner looks: the app is active, the
    /// main window is visible and key or main, and `topicPageIsShown`. A topic agent's approvals
    /// are then answered there instead of opening the inbox panel.
    func topicPageOnScreen(pluginID: String, topic: UUID) -> Bool {
        guard NSApp.isActive, let window = mainWindow, window.isVisible,
              window.isKeyWindow || window.isMainWindow else { return false }
        return topicPageIsShown(pluginID: pluginID, topic: topic)
    }

    /// The front window shows `topic` in topic mode (the welcome flow doesn't cover it), and its
    /// stream column is `pluginID`'s page area (whose cards are drawn whatever state the page is in).
    func topicPageIsShown(pluginID: String, topic: UUID) -> Bool {
        guard !welcomeCoversWindow, showsTopicView(in: frontWindowID),
              selectedTopic(in: frontWindowID)?.id == topic else { return false }
        return plugins.topicPagePlugin() == pluginID
    }

    // MARK: - A topic's agent program

    /// What a plugin with `topics` gets for a program it starts for `topicID`: the topic's Space,
    /// that Space's Claude account folder (nil = the default account) and the topic's project
    /// (`TopicRules.topicProject`: the folder's, else the Space's first) as its working folder
    /// (nil, a Space without projects = the topic's own work folder in the plugin's data
    /// folder, R-39). Nil, so the start is refused
    /// as "not a topic", unless `topicID` is an open topic on a folder that exists, in a Space with
    /// Topics on. The plugin chooses none of it.
    func topicProgramContext(_ topicID: UUID) -> ProgramTopicContext? {
        guard let thread = threads.threads.first(where: { $0.id == topicID }), TopicRules.isTopic(thread),
              case .resolved(let spaceID, let folderID) = thread.pointer,
              let space = space(spaceID), space.topicsEnabled,
              TopicRules.topics(in: space, threads: [thread]).contains(where: { $0.id == topicID })
        else { return nil }
        return ProgramTopicContext(spaceID: spaceID, configFolder: space.claudeConfigFolder,
                                   workingDirectory: TopicRules.topicProject(folderID: folderID, in: space)?.path)
    }

    /// Is the topic's heading still New Chat's "New chat HH:mm"? Only then may its agent name it.
    func topicIsUntitledChat(_ topicID: UUID) -> Bool {
        guard let thread = threads.threads.first(where: { $0.id == topicID }) else { return false }
        return TopicToolRules.isUntitledChat(thread.title)
    }

    /// The folder a topic's agent is scoped to (`TopicScope`): the topic's folder while
    /// `topicProgramContext` holds (an open topic on a folder that exists, in a Space with Topics
    /// on), and only in that Space. Nil otherwise: the agent then reaches no tab.
    func topicScopeFolder(_ topicID: UUID, spaceID: UUID) -> UUID? {
        guard topicProgramContext(topicID)?.spaceID == spaceID,
              let thread = threads.threads.first(where: { $0.id == topicID }),
              case .resolved(let resolvedSpace, let folderID) = thread.pointer, resolvedSpace == spaceID else { return nil }
        return folderID
    }

    /// Where a new tab the owner starts in the front window goes (⌘T, an address from the palette):
    /// the window's topic folder while it shows `spaceID` in the topic view (focus, or classic with
    /// a topic shown), so the tab is one of the topic's items and goes on its stage. Nil in classic
    /// without a topic: the Space's Tabs section.
    func frontTopicFolder(for spaceID: UUID) -> UUID? {
        guard selectedSpaceID == spaceID, showsTopicView(in: frontWindowID) else { return nil }
        return topicFolderID(in: frontWindowID)
    }

    /// The open topic's folder that holds `tabID` in `space`: the tab's own folder or one of its
    /// enclosing folders (a tab in a topic's subfolder is the topic's too). Nil for a tab in no
    /// topic, and in a Space with Topics off.
    func topicFolder(holding tabID: UUID, in space: Space) -> UUID? {
        guard space.topicsEnabled, let tab = space.tab(tabID), let shown = space.folderShowing(tab) else { return nil }
        return topicFolderIDs(in: space).first { space.isFolder(shown, inside: $0) }
    }

    /// Where a tab opened from `sourceTabID` goes (a link, a pop-up, a ⌘-click, a note's link):
    /// the source's own folder when the source is a topic's (also a subfolder of it), so it stays
    /// in the topic next to its source; nil (the Tabs section, as before) otherwise.
    func linkFolder(from sourceTabID: UUID, in space: Space) -> UUID? {
        guard topicFolder(holding: sourceTabID, in: space) != nil, let tab = space.tab(sourceTabID) else { return nil }
        return space.folderShowing(tab)
    }

    /// The tab the window shows when it is in no topic of its Space while the window is in focus
    /// (a Go to from the inbox or the palette): the stage names it instead of showing it. Never in
    /// classic: there selecting a tab in no topic simply shows it (`followSelectionOntoStage`).
    func outsideTab(in windowID: UUID?) -> BrowserTab? {
        guard windowMode(in: windowID) == .topics, let space = shownSpace(in: windowID),
              let tab = shownTab(in: windowID), tab.id != stageTabID(in: windowID) else { return nil }
        let topics = TopicRules.topics(in: space, threads: threads.threads)
        let inTopic = topics.contains { topic in topicItems(topic)?.items.contains { $0.tabID == tab.id } == true }
        return inTopic ? nil : tab
    }

    /// "Move to This Topic": the outside tab joins the window's topic and goes on its stage.
    func moveOutsideTabIntoTopic(in windowID: UUID?) {
        // A favorite never joins a topic: it stays in its own section.
        guard let tab = outsideTab(in: windowID), !tab.isFavorite, let folderID = topicFolderID(in: windowID),
              let space = shownSpace(in: windowID) else { return }
        mutateSpace(space.id) { $0.moveTab(tab.id, to: .folder(folderID), atRow: .max) }
        putOnStage(tab.id, in: windowID)
    }

    /// The folders of the open topics of `space` (`TopicRules.topics`).
    func topicFolderIDs(in space: Space) -> Set<UUID> {
        Set(TopicRules.topics(in: space, threads: threads.threads).compactMap { topic -> UUID? in
            guard case .resolved(_, let folderID) = topic.pointer else { return nil }
            return folderID
        })
    }

    /// The tabs a topic's agent may reach in `spaceID` (`TopicScope.tabIDs`, less any other topic's
    /// folder inside it); nil when `topicScopeFolder` finds no folder (it then reaches none).
    func topicTabIDs(_ topicID: UUID, spaceID: UUID) -> Set<UUID>? {
        guard let folder = topicScopeFolder(topicID, spaceID: spaceID), let space = space(spaceID) else { return nil }
        return TopicScope.tabIDs(topicFolder: folder, space: space, otherTopicFolders: topicFolderIDs(in: space))
    }

    /// Topics never nest: `folderID` lies inside an open topic's folder or contains one.
    func folderNestsWithTopic(_ folderID: UUID, in space: Space) -> Bool {
        TopicScope.nestsWithTopic(folderID: folderID, topicFolders: topicFolderIDs(in: space), space: space)
    }

    /// A Space with Topics on under another Claude account than the Assistant's is switched off for
    /// the Assistant (`TopicScope.assistantSpacesToSwitchOff`, `PluginManager.switchOffSpaces`).
    /// The app can't read the Assistant's own account folder (it is in the plugin's storage), so
    /// it is taken to be the default account (R-13). At launch and when a Space's topic settings change.
    func switchOffAssistantForOtherAccounts() {
        plugins.switchOffSpaces(TopicScope.assistantSpacesToSwitchOff(spaces: spaces, assistantConfigFolder: nil))
    }

    // MARK: - A selection in topic mode

    /// Called at the end of `loadSelectedTab`, where every change of the selected tab ends (New
    /// Tab, New Terminal, a launcher, the inbox's Go to terminal, a ⌘-click, a sidebar click).
    ///
    /// In focus the live view is always on the stage, so a tab selected there must be the stage:
    /// - an item of the window's topic goes on the stage, and the stage opens;
    /// - an item of another topic of the Space: the window enters that topic with it on the stage;
    /// - a tab in no topic: the window stays in topics; the stage names it (`outsideTab`).
    /// It acts only when the selected tab changed within one Space since it last looked (per
    /// window): switching the mode on, a window coming forward or a Space switch (going to a Space,
    /// not to a tab; `repinFrontStage` handles it) change nothing. The stage tab itself (entering a
    /// topic, `repinFrontStage`) is left as it is.
    ///
    /// In classic (`followSelectionInClassic`) the selected tab decides what the window shows.
    func followSelectionOntoStage() {
        guard !topicFollowPaused, let window = frontWindowID, let space = selectedSpace else { return }
        let seen = topicSelectionSeen[window]
        topicSelectionSeen[window] = (space.id, space.selectedTabID)
        if windowMode(in: window) == .classic {
            followSelectionInClassic(window: window, space: space)
            return
        }
        // The remembered stage, not `stageTabID`: in a topic that had no tab, a new one is its
        // first item (so `stageTabID` already names it) but still has to go on the stage.
        guard let selected = space.selectedTabID, let seen, seen.space == space.id, seen.tab != selected,
              selected != rememberedStage(in: window) else { return }
        if let topic = selectedTopic(in: window), topicItems(topic)?.items.contains(where: { $0.tabID == selected }) == true {
            topicMemory.places[topic.id, default: TopicPlace()].stageTabID = selected
            topicMemory.places[topic.id]?.stageOpen = true
            if agentSelectedTabID != selected { ownerStaged(selected, topic: topic.id) }
            return
        }
        let other = TopicRules.topics(in: space, threads: threads.threads).first { topic in
            topicItems(topic)?.items.contains { $0.tabID == selected } == true
        }
        if let other {
            // `enterTopic` takes the remembered stage when it is one of the topic's items.
            topicMemory.places[other.id, default: TopicPlace()].stageTabID = selected
            topicMemory.places[other.id]?.stageOpen = true
            enterTopic(other.id, in: window)
        } else if let topic = selectedTopic(in: window) {
            // A tab in no topic: the window stays in topics (classic and focus are switched only
            // by the owner). The stage opens on it with "Not in this topic" (`outsideTab`).
            topicMemory.places[topic.id, default: TopicPlace()].stageOpen = true
        }
    }

    /// The stage the window's topic remembers (`TopicPlace.stageTabID`; entering a topic and
    /// `repinFrontStage` write it before they select it).
    private func rememberedStage(in window: UUID) -> UUID? {
        selectedTopic(in: window).flatMap { topicMemory.places[$0.id]?.stageTabID }
    }

    /// Classic (owner correction 2): the tab list doesn't show topics' tabs, so a selected tab that
    /// is a topic's item always means that topic, and one in no topic always means classic's page:
    /// - an item of the topic the window shows: it goes on the stage (the stage opens), unless it
    ///   is the stage already (entering a topic selects its stage; a closed stage stays closed);
    /// - an item of a topic not shown (the palette, the inbox's Go to, a classic window that had a
    ///   topic's tab selected before 0.25): that topic is shown, with the tab on its stage;
    /// - a tab in no topic (the sidebar, the palette, the inbox): the topic view goes and the tab
    ///   is shown; a New Chat request for the keyboard goes with it.
    /// Unlike focus this needs no "changed since it last looked": the answer depends only on the tab.
    /// Also called when the thread list changes (`followClassicTopics`, `threadsChanged`): then a
    /// tab of the topic already shown changes nothing (a launch's first look at the threads folder
    /// must not open a stage that was closed, nor record a visit). Nothing for no tab, a Space
    /// with Topics off, or before the threads folder was first read (at launch the list is empty
    /// only because it wasn't read yet: the saved topic view must stay).
    private func followSelectionInClassic(window: UUID, space: Space, threadsChanged: Bool = false) {
        guard threads.hasScanned, space.topicsEnabled, let selected = space.selectedTabID else { return }
        let holder = TopicRules.topics(in: space, threads: threads.threads).first { topic in
            topicItems(topic)?.items.contains { $0.tabID == selected } == true
        }
        if let holder {
            if showsClassicTopic(in: window), selectedTopic(in: window)?.id == holder.id {
                guard !threadsChanged, topicMemory.places[holder.id]?.stageTabID != selected else { return }
                topicMemory.places[holder.id, default: TopicPlace()].stageTabID = selected
                topicMemory.places[holder.id]?.stageOpen = true
                if agentSelectedTabID != selected { ownerStaged(selected, topic: holder.id) }
                return
            }
            topicMemory.places[holder.id, default: TopicPlace()].stageTabID = selected
            topicMemory.places[holder.id]?.stageOpen = true
            enterTopic(holder.id, in: window)
        } else if windowRecord(window)?.classicTopicSpaces.contains(space.id) == true {
            setClassicTopicShown(false, spaceID: space.id, in: window)
            chatFocusTopic = nil
        }
    }

    /// The thread list changed (a folder became a topic, a topic closed): the front window in
    /// classic shows what its selected tab now belongs to (`followSelectionInClassic`).
    func followClassicTopics() {
        guard !topicFollowPaused, let window = frontWindowID, windowMode(in: window) == .classic,
              let space = selectedSpace else { return }
        followSelectionInClassic(window: window, space: space, threadsChanged: true)
    }

    /// Classic without the topic view: a tab picked by the app (a closed tab's neighbour) must be
    /// one the tab list shows, never a topic's hidden item. Picks the nearest shown, free tab.
    func keepClassicSelectionOffTopics(spaceID: UUID) {
        guard spaceID == selectedSpaceID, windowMode(in: frontWindowID) == .classic, !showsClassicTopic(in: frontWindowID),
              let space = space(spaceID), let selected = space.selectedTabID else { return }
        let hidden = classicHiddenTabIDs(in: space)
        guard hidden.contains(selected) else { return }
        let taken = takenByOtherWindows(spaceID: spaceID, except: frontWindowID).union(hidden)
        let free = WindowLayout.freeTab(in: space, preferring: selected, taken: taken)
        withoutTakingTabs { mutateSpace(spaceID) { $0.selectedTabID = free } }
    }

    // MARK: - For the topic view

    /// What a browser window draws: the overview, the topic view (focus, or classic with a topic
    /// shown: the sidebar decides by itself which list it shows), or classic sidebar and page.
    func browserLayout(in windowID: UUID?) -> BrowserLayout {
        if showsOverview(in: windowID) { return .overview }
        return showsTopicView(in: windowID) ? .topics : .classic
    }

    /// The window's topic's strip: its folder's tabs, kept ones first, one-off pages last.
    func topicStrip(in windowID: UUID?) -> [TopicItem] {
        selectedTopic(in: windowID).flatMap(topicItems)?.items ?? []
    }

    /// A pill dragged on the strip, dropped in front of `target` (nil: after the last kept pill).
    /// It goes through `Space.moveTab(_:to:atRow:)`, so the sidebar's order changes with the strip's
    /// and no second order is kept (`TopicRules.stripMove`).
    func moveStripItem(_ dragged: UUID, before target: UUID?, in windowID: UUID?) {
        guard let topic = selectedTopic(in: windowID), let (space, items) = topicItems(topic),
              case .resolved(_, let folderID) = topic.pointer,
              let move = TopicRules.stripMove(dragged, before: target, items: items, topicFolder: folderID, space: space)
        else { return }
        let hidden = classicHiddenFolderIDs(in: space)
        mutateSpace(space.id) { $0.moveTab(dragged, to: move.section, atRow: move.row, hiding: hidden) }
        followClassicTopics()
    }

    /// The window's topic's folder (where the strip's "+" puts new tabs).
    func topicFolderID(in windowID: UUID?) -> UUID? {
        guard case .resolved(_, let folderID) = selectedTopic(in: windowID)?.pointer else { return nil }
        return folderID
    }

    /// The topic sidebar's group is open (not in `AppSettings.collapsedTopicGroups`).
    func topicGroupIsOpen(_ kind: TopicGroupKind) -> Bool {
        !settings.collapsedTopicGroups.contains(kind.rawValue)
    }

    /// A click on a group's header: folds or unfolds it, in every window (it is a setting).
    func toggleTopicGroup(_ kind: TopicGroupKind) {
        updateSettings { settings in
            if settings.collapsedTopicGroups.contains(kind.rawValue) {
                settings.collapsedTopicGroups.removeAll { $0 == kind.rawValue }
            } else {
                settings.collapsedTopicGroups.append(kind.rawValue)
            }
        }
    }

    /// The strip's "+": the palette, whose new tabs land in the window's topic folder.
    func showTopicPalette(in windowID: UUID?) {
        guard let folderID = topicFolderID(in: windowID) else { return }
        showPalette(.newTab, intoFolder: folderID)
    }

    /// The palette's target folder, taken once (`PaletteItem.perform`).
    func takePaletteTargetFolder() -> UUID? {
        defer { paletteTargetFolder = nil }
        return paletteTargetFolder
    }

    /// Runs a palette choice opened by the strip's "+" (`folderID`; nil: just run it). Tabs the
    /// choice made in the folder's Space move into the folder, and the one selected (else the first)
    /// goes on the topic's stage. Every new tab is kept: only pages opened from a link elsewhere
    /// are one-off (plan 3). When the choice opened the palette again (the project picker), the
    /// folder carries over to that palette's choice.
    func intoTopicFolder(_ folderID: UUID?, _ action: () -> Void) {
        guard let folderID, let spaceID = spaces.first(where: { $0.folder(folderID) != nil })?.id,
              let before = space(spaceID).map({ Set($0.tabs.map(\.id)) }) else {
            action()
            return
        }
        topicFollowPaused = true
        action()
        topicFollowPaused = false
        if palette != nil {
            paletteTargetFolder = folderID
            return
        }
        guard let after = space(spaceID) else { return }
        let made = after.tabs.map(\.id).filter { !before.contains($0) }
        // No new tab (the choice went to an existing tab): the usual rule for a selection.
        guard !made.isEmpty else { return followSelectionOntoStage() }
        mutateSpace(spaceID) { space in
            for id in made { space.moveTab(id, to: .folder(folderID), atRow: .max) }
        }
        let selected = space(spaceID)?.selectedTabID
        let staged = made.first { $0 == selected } ?? made[0]
        // The palette is shown only in the front window, so nil (the front window) is its window.
        if spaceID == selectedSpaceID { putOnStage(staged, in: nil) }
    }

    // MARK: - One-off pages

    /// The strip's "Keep": a one-off page becomes one of the topic's items.
    func keepOneOff(_ tabID: UUID) {
        guard let spaceID = spaces.first(where: { $0.tab(tabID)?.isOneOff == true })?.id else { return }
        mutateSpace(spaceID) { space in
            if let index = space.tabs.firstIndex(where: { $0.id == tabID }) { space.tabs[index].isOneOff = false }
        }
    }

    /// The question before closing terminals with a program in front (a tab or a topic). Tests
    /// replace it through `askToCloseTerminals`: no real alert.
    static func closeTerminalsAlert(_ title: String, _ warning: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = warning
        alert.addButton(withTitle: "Close")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

// MARK: - A topic's agent: the stage and its file

/// What `showTopicTab` did.
enum TopicShowResult: Equatable {
    /// Live on the stage of the window that shows the topic (the front one first).
    case shown
    /// No window shows the topic: it is the topic's stage when the topic is next entered.
    case remembered
}

/// What `offerTopicUpdate` did.
enum TopicUpdateResult: Equatable {
    case written
    /// Merged into the write that comes when the 10 s since the last one are over.
    case merged
    /// The file couldn't be written (gone, refused, the disk said no).
    case failed
}

/// Per topic, in memory: `topic_start_terminal`'s limit and `topic_update`'s 10 s merge
/// (`TopicToolRules`). Lives on `AppState` so closing a topic can drop a waiting write.
@MainActor
final class TopicToolMemory {
    /// `topic_update`'s window in seconds (10); a test may shorten it before the first update.
    var updateWindow: TimeInterval = TopicToolRules.updateWindow
    var startLimits: [UUID: PluginRateLimit] = [:]
    var gates: [UUID: TopicToolRules.UpdateGate] = [:]
    var flushes: [UUID: Task<Void, Never>] = [:]

    func dropPendingUpdate(_ topic: UUID) {
        gates[topic]?.dropPending()
        flushes.removeValue(forKey: topic)?.cancel()
    }
}

extension AppState {
    /// `topic_show`: the topic's stage becomes `tabID` (a tab of the topic, checked by the
    /// caller), live in the window `putOnStage` would pick (R-8: the front window when it shows the
    /// topic, else the most recently front one that does). In the front window through
    /// `selectTabForAgent`: no keyboard, and nothing held is handed back to a terminal (R-24).
    /// No window shows the topic: remembered for the next time it is entered.
    func showTopicTab(_ tabID: UUID, topic topicID: UUID) -> TopicShowResult {
        guard let thread = threads.threads.first(where: { $0.id == topicID }),
              case .resolved(let spaceID, _) = thread.pointer else { return .remembered }
        topicMemory.places[topicID, default: TopicPlace()].stageTabID = tabID
        topicMemory.places[topicID]?.stageOpen = true
        guard let target = windowShowingTopic(topicID) else { return .remembered }
        if isFront(target) {
            selectTabForAgent(tabID)
        } else {
            selectInBackground(tabID, spaceID: spaceID, windowID: target)
        }
        return .shown
    }

    /// `topic_update`: written now, or merged into one write when 10 s since the last write are
    /// over (`TopicToolRules.UpdateGate`). Every write, the merged one too, happens only while the
    /// topic is still open (`topicProgramContext`), and a stage that left the topic meanwhile is
    /// left out. Closing the topic drops a merged write (`closeTopic`).
    func offerTopicUpdate(_ update: TopicToolRules.Update, topic topicID: UUID) async -> TopicUpdateResult {
        var gate = topicTools.gates[topicID] ?? TopicToolRules.UpdateGate(window: topicTools.updateWindow)
        let offer = gate.offer(update, now: Date())
        topicTools.gates[topicID] = gate
        switch offer {
        case .writeNow(let update):
            return await writeTopicUpdate(update, topic: topicID) ? .written : .failed
        case .merged(let due):
            if topicTools.flushes[topicID] == nil {
                topicTools.flushes[topicID] = Task { [weak self] in
                    let wait = max(0, due.timeIntervalSinceNow)
                    try? await Task.sleep(for: .milliseconds(Int(wait * 1000) + 10))
                    guard !Task.isCancelled, let self else { return }
                    self.topicTools.flushes[topicID] = nil
                    guard var gate = self.topicTools.gates[topicID], let pending = gate.takeDue(now: Date()) else { return }
                    self.topicTools.gates[topicID] = gate
                    _ = await self.writeTopicUpdate(pending, topic: topicID)
                }
            }
            return .merged
        }
    }

    private func writeTopicUpdate(_ update: TopicToolRules.Update, topic topicID: UUID) async -> Bool {
        // Checked right before the write: `ThreadCenter.apply` finds a thread by id in Closed/ too.
        guard let context = topicProgramContext(topicID), space(context.spaceID)?.agentPolicy != .readOnly else { return false }
        var update = update
        if let stage = update.stage, topicTabIDs(topicID, spaceID: context.spaceID)?.contains(stage) != true {
            update.stage = nil
        }
        // The folder the topic is on now, taken before the write: after it, a name-only pointer
        // could resolve to another folder that already has the new name.
        let folderID = topicScopeFolder(topicID, spaceID: context.spaceID)
        // Only an untitled chat is named, checked again here (a merged write comes 10 s later).
        if update.title != nil, folderID == nil || !topicIsUntitledChat(topicID) { update.title = nil }
        var patch = update.patch
        if update.title != nil, let folderID { patch.set[.folderID] = folderID.uuidString }
        guard patch != ThreadPatch() else { return true }
        switch await threads.apply(patch, to: topicID) {
        case .written, .unchanged:
            // A new name renames that folder too, and only it (after the file: a failed write renames nothing).
            if let title = update.title, let folderID {
                mutateSpace(context.spaceID) { space in
                    if let index = space.folders.firstIndex(where: { $0.id == folderID }) { space.folders[index].name = title }
                }
            }
            // The agent's stage (its leave note's "what comes first") applies on the next entry,
            // as `topic_show` does: the memory place beats the file's `stage`. Only while no
            // window shows the topic: the owner's live view is never moved (R-24), and then the
            // stage is only in the file. `stageOpen` stays as it is.
            if let stage = update.stage, windowShowingTopic(topicID) == nil {
                topicMemory.places[topicID, default: TopicPlace()].stageTabID = stage
            }
            return true
        default: return false
        }
    }
}
