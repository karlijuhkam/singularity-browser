import AppKit
import SingularityCore

/// Threads in the browser window: the overview as a window mode, the facts it shows, and what its
/// keys do (spec 2026-11-30-overview-threads-design.md, "The overview"). The rules are Core's
/// (`ThreadRules`); the files are `ThreadCenter`'s; the overview's selection, filter and undo are
/// `OverviewModel`'s. Nothing here writes a thread file except through `threads.apply`, `close`
/// and `reopen`.
extension AppState {
    // MARK: - The window mode

    /// The rail's button, ⌃⌘O, the palette: the window's overview on or off (nil: the front window).
    func toggleOverview(in windowID: UUID? = nil) {
        if showsOverview(in: windowID) {
            leaveOverview(in: windowID)
        } else {
            openOverview(in: windowID)
        }
    }

    /// Shows the overview in a window. The rail stays; the tab list and the page give way to it.
    func openOverview(in windowID: UUID?) {
        threads.refreshPointers()
        if !showsOverview(in: windowID) { overview.opened() }
        setShowsOverview(true, in: windowID)
    }

    /// Back to the window's Space as it was (nil: the front window). Nothing when it isn't shown,
    /// so every "the owner went somewhere" path may call it.
    func leaveOverview(in windowID: UUID? = nil) {
        guard showsOverview(in: windowID) else { return }
        setShowsOverview(false, in: windowID)
        overview.left()
    }

    // MARK: - Opening there

    /// The first launch of the day (no launch since 04:00 local time, Core's `LaunchRule`) opens
    /// every window in the overview; a later launch leaves the windows as saved. Not over the
    /// welcome flow of a brand-new install. `launchedAt` nil (tests that don't test this) applies
    /// nothing and keeps the stored date.
    func applyLaunchRule(lastLaunch previous: Date?, launchedAt: Date?) {
        guard let launchedAt else {
            lastLaunch = previous
            return
        }
        if onboarding == nil, LaunchRule.isFirstLaunchOfDay(lastLaunch: previous, now: launchedAt) {
            for index in windows.indices { windows[index].showsOverview = true }
        }
        lastLaunch = launchedAt
        stateFileDirty = true
        scheduleSave()
    }

    // MARK: - Places

    /// The Spaces' ids, names and folders (with their parents): what a thread's place depends on.
    func threadPlacesSignatureNow() -> String {
        spaces.map { space in
            space.id.uuidString + "\u{1}" + space.name + "\u{1}"
                + space.folders.map { "\($0.id.uuidString)\u{2}\($0.name)\u{2}\($0.parentID?.uuidString ?? "")" }
                    .joined(separator: "\u{3}")
        }.joined(separator: "\u{4}")
    }

    /// Called after every change of the Spaces: resolves the threads' places again, but only when
    /// a Space or folder was added, removed, renamed or moved (reading the summaries again is not
    /// free, and Spaces change on every tab title).
    func threadPlacesMayHaveChanged() {
        let now = threadPlacesSignatureNow()
        guard now != threadPlacesSignature else { return }
        threadPlacesSignature = now
        threads.refreshPointers()
    }

    /// The Space a thread's place names (resolved or Space only), nil for no place.
    func threadSpaceID(_ thread: ThreadSummary) -> UUID? {
        switch thread.pointer {
        case .resolved(let spaceID, _), .spaceOnly(let spaceID, _): return space(spaceID) != nil ? spaceID : nil
        case .noPlace: return nil
        }
    }

    /// The tabs of a thread's folder (with the folders inside it, and splits shown there).
    /// Empty for a thread without a resolved folder.
    func threadTabIDs(_ thread: ThreadSummary) -> [UUID] {
        guard case .resolved(let spaceID, let folderID) = thread.pointer, let space = space(spaceID) else { return [] }
        return ThreadRules.tabs(inFolder: folderID, of: space)
    }

    // MARK: - Live facts

    /// What the inbox and the terminal board say now, per tab: entries that need the owner (not
    /// "done") and board rows. The board isn't observed itself; `boardRevision` is read first so a
    /// view redraws when a terminal's state changes (as `runningAgents` does).
    var threadFacts: ThreadFacts {
        _ = inbox.boardRevision
        var needsYou: [UUID: Int] = [:]
        for entry in inbox.inbox.visible {
            if case .done = entry.kind { continue }
            if let tabID = entry.tabID { needsYou[tabID, default: 0] += 1 }
        }
        var board: [UUID: TerminalBoard.Row] = [:]
        for space in spaces {
            for tab in space.tabs where tab.isTerminal {
                if let row = inbox.board.row(tab.id) { board[tab.id] = row }
            }
        }
        return ThreadFacts(needsYou: needsYou, board: board)
    }

    /// The overview's sections for these threads (all of them by default), Core's order.
    func overviewGroups(_ threads: [ThreadSummary]? = nil, now: Date) -> [OverviewGroup] {
        ThreadRules.sections(threads ?? self.threads.threads, spaces: spaces, facts: threadFacts, now: now)
    }

    /// The count on the rail's overview button: threads that need the owner or went quiet.
    var overviewRailCount: Int {
        ThreadRules.railCount(overviewGroups(now: overview.now()))
    }

    /// Inbox entries that need the owner and whose tab is in no open thread's folder (or that
    /// have no tab): the overview's "Not in a thread", in the inbox's order, as the home shows them.
    var entriesOutsideThreads: [HomeOverview.WaitingRow] {
        var inThreads = Set<UUID>()
        for thread in threads.threads where (thread.fields[.status] ?? "open").lowercased() != "closed" {
            inThreads.formUnion(threadTabIDs(thread))
        }
        return spaces.flatMap { HomeOverview.waiting(state: self, space: $0) }
            .filter { row in
                if case .done = row.entry.kind { return false }
                guard let tabID = row.tabID else { return true }
                return !inThreads.contains(tabID)
            }
    }

    // MARK: - Being in a thread

    /// Open threads whose folder holds the front window's selected tab (or the split it is in).
    func threadsContainingSelection() -> [ThreadSummary] {
        guard let space = selectedSpace, let tab = space.selectedTab,
              let folder = space.folderShowing(tab) else { return [] }
        return threads.threads.filter { thread in
            guard (thread.fields[.status] ?? "open").lowercased() != "closed",
                  case .resolved(let spaceID, let folderID) = thread.pointer, spaceID == space.id else { return false }
            return folder == folderID || space.isFolder(folder, inside: folderID)
        }
    }

    /// Remembers, per thread, the tab the owner was on last in its folder (in memory), so Go
    /// comes back to it. Called from `loadSelectedTab`, which every change of selection passes.
    func noteThreadTab() {
        guard !showsOverview(in: frontWindowID), let tabID = selectedSpace?.selectedTabID else { return }
        for thread in threadsContainingSelection() { overview.lastTab[thread.id] = tabID }
    }

    /// The thread ⌃⌘⌫ closes outside the overview: the one the owner is in. With several on the
    /// same folder, the one last gone to with Go, else the one moved last. nil: in none.
    func threadToClose() -> ThreadSummary? {
        let candidates = threadsContainingSelection()
        if let last = overview.lastGo, let thread = candidates.first(where: { $0.id == last }) { return thread }
        return candidates.max {
            ThreadRules.lastMove(fields: $0.fields, modified: $0.modified)
                < ThreadRules.lastMove(fields: $1.fields, modified: $1.modified)
        }
    }

    // MARK: - Go

    /// Return on a row: leave the overview, go to the thread's Space, unfold its folder and select
    /// the tab the owner was on last there, else its first tab, else a home tab placed in it.
    /// A Go is a move: `moved` is stamped (an empty patch). The returned task is the write.
    @discardableResult
    func goToThread(_ id: ThreadSummary.ID) -> Task<Void, Never>? {
        guard let thread = threads.threads.first(where: { $0.id == id }) else { return nil }
        leaveOverview()
        overview.lastGo = id
        let pointer = ThreadPointer.resolve(fields: thread.fields, spaces: spaces)
        switch pointer {
        case .resolved(let spaceID, let folderID):
            if selectedSpaceID != spaceID { userSelectSpace(spaceID) }
            // The folder and every folder it is inside, unfolded (after the Space switch: the
            // unfolding acts on the selected Space).
            var current = space(spaceID)?.folder(folderID)
            var seen = Set<UUID>()
            while let folder = current, seen.insert(folder.id).inserted {
                if !folder.isExpanded { setFolderExpanded(folder.id, true) }
                current = folder.parentID.flatMap { space(spaceID)?.folder($0) }
            }
            guard let space = space(spaceID) else { break }
            let inFolder = Set(ThreadRules.tabs(inFolder: folderID, of: space))
            if let last = overview.lastTab[id], inFolder.contains(last) {
                selectTab(last)
            } else if let first = space.tabsInSidebarOrder.first(where: { inFolder.contains($0.id) }) {
                selectTab(first.id)
            } else {
                // An empty folder: the Space's home, put into the folder (one home per Space, so an
                // existing home elsewhere moves there).
                openHome()
                if let home = selectedSpace?.selectedTab, home.isHome {
                    moveTab(home.id, to: .folder(folderID))
                }
            }
        case .spaceOnly(let spaceID, _):
            if selectedSpaceID != spaceID { userSelectSpace(spaceID) }
        case .noPlace:
            break
        }
        // `lastGo` changed after the selection did: tell the leave machine which thread this is.
        feedThreadLeaves()
        let threads = self.threads
        return Task { await threads.apply(ThreadPatch(), to: id) }
    }

    // MARK: - Close and reopen

    /// ⌃⌘⌫ outside the overview: closes the thread the owner is in and shows the strip at the
    /// bottom of the window ("Closed “…”. Undo"). Nothing (and no strip) when the owner is in none.
    @discardableResult
    func closeThreadInFront() -> Task<Void, Never>? {
        guard let thread = threadToClose() else { return nil }
        let threads = self.threads
        let overview = self.overview
        let task = Task {
            await threads.close(thread.id)
            // The strip only for a close that happened (a refused or failed one says so in `problem`).
            guard threads.threads.first(where: { $0.id == thread.id })?.path.hasPrefix(ThreadFolder.closedFolder + "/") == true
            else { return }
            overview.showClosedStrip(id: thread.id, title: thread.title)
        }
        overview.lastAction = task // the strip's Undo waits for it
        return task
    }

    // MARK: - E: the file as a note

    /// Opens the thread's file as a note tab (by its absolute path) in the thread's Space, or the
    /// front Space when it has none.
    func openThreadAsNote(_ id: ThreadSummary.ID) {
        guard let thread = threads.threads.first(where: { $0.id == id }),
              let file = ThreadFolder.file(thread.path, root: threads.folder) else { return }
        leaveOverview()
        if let spaceID = threadSpaceID(thread), spaceID != selectedSpaceID { userSelectSpace(spaceID) }
        openMarkdownFile(file)
    }

    // MARK: - P: attach to a place

    /// P on a row (and the detail pane's "Attach to…"): the palette's picker of Spaces and their
    /// folders (`PaletteMode.threadPlace`). Not for a file too large to read, which is never written.
    func chooseThreadPlace(_ id: ThreadSummary.ID) {
        guard threads.threads.contains(where: { $0.id == id }), !threads.tooLarge.contains(id) else { return }
        showPalette(.threadPlace(threadID: id))
    }

    /// The picker's choice: a Space (and a folder in it), or none ("No place"). Writes both ids and
    /// both names, or removes them (spec, "Pointers"). A move. The returned task is the write.
    @discardableResult
    func setThreadPlace(_ id: ThreadSummary.ID, spaceID: UUID?, folderID: UUID?) -> Task<Void, Never>? {
        var patch = ThreadPatch()
        if let spaceID, let space = space(spaceID) {
            patch.set[.spaceID] = space.id.uuidString
            patch.set[.space] = space.name
            if let folderID, let folder = space.folder(folderID) {
                patch.set[.folderID] = folder.id.uuidString
                patch.set[.folder] = folder.name
            } else {
                patch.remove = [.folderID, .folder]
            }
        } else {
            patch.remove = [.spaceID, .space, .folderID, .folder]
        }
        let threads = self.threads
        let task = Task { _ = await threads.apply(patch, to: id) }
        overview.lastAction = task
        return task
    }

    // MARK: - Leaving a thread, and the note it leaves

    /// The threads the owner is in now (spec, "Being in a thread, and leaving it"): those whose
    /// folder holds the front window's selected tab (or the focused pane of its split), while
    /// Singularity is the active app, the front window doesn't show the overview, and the owner
    /// isn't idle. Empty otherwise. The topic the front window's topic view shows (focus, or classic
    /// showing a topic) counts too, also one with no tab yet or with a tab from outside on its stage.
    func threadsOwnerIsIn() -> Set<UUID> {
        guard inbox.appIsActive(), !leaveIdle, !showsOverview(in: frontWindowID) else { return [] }
        var ids = Set(threadsContainingSelection().map(\.id))
        if showsTopicView(in: frontWindowID), let topic = selectedTopic(in: frontWindowID) { ids.insert(topic.id) }
        return ids
    }

    /// Tells the leave machine where the owner is. Called on every change of selection
    /// (`loadSelectedTab`, which a window coming forward passes too), of the overview, after Go and
    /// when the app becomes active. Sending the same set again changes nothing.
    func feedThreadLeaves() {
        // Input came back since the idle leave: the owner may be in a thread again.
        if leaveIdle, secondsSinceInput() < LeaveMachine.idle { leaveIdle = false }
        handleLeave(.inThreads(threadsOwnerIsIn(), goneTo: overview.lastGo))
        // The on-entry refresh hears the same changes: the topic the front window shows.
        syncTopicRefreshGate()
    }

    /// Another app came to the front: the away count starts for the threads the owner was in.
    func threadAppBecameInactive() {
        handleLeave(.appInactive)
        // The on-entry refresh's visit ends too; coming back is a new one.
        syncTopicRefreshGate()
    }

    /// Every 30 s: the idle check, then the machine's away timers.
    func threadLeaveTick() {
        let quietFor = secondsSinceInput()
        if !leaveIdle, inbox.appIsActive(), quietFor >= LeaveMachine.idle {
            leaveIdle = true
            handleLeave(.idle)
        } else if leaveIdle, quietFor < LeaveMachine.idle {
            feedThreadLeaves()
        }
        handleLeave(.tick)
        checkTopicRefresh()
    }

    /// The app is quitting: a leave at once, written before this returns (a task started while
    /// the app terminates never runs). Called first in the quit notification, while the inbox and
    /// the terminals still say what they said.
    func threadsWillQuit() {
        leaveTimer?.invalidate()
        leaveTimer = nil
        topicRefreshCheck?.cancel()
        topicRefreshCheck = nil
        topicTerminalCheck?.cancel()
        topicTerminalCheck = nil
        let due = leaveMachine.handle(.quit, now: threads.now())
        writeLeaveNotes(due, synchronously: true)
    }

    /// The timer and the app's active/inactive notifications. Called once from `init`.
    func startThreadLeaves() {
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.threadLeaveTick()
                self?.todayTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        leaveTimer = timer
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.threadAppBecameInactive() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.feedThreadLeaves() }
        }
    }

    private func handleLeave(_ event: LeaveEvent) {
        let due = leaveMachine.handle(event, now: threads.now())
        writeLeaveNotes(due, synchronously: false)
    }

    /// One patch per due thread: "Where I left off" from the folder's facts, the holder rule, and
    /// `moved` (every write stamps it). A thread closed, too large to read, or without a folder
    /// by now gets nothing.
    func writeLeaveNotes(_ ids: [UUID], synchronously: Bool) {
        guard !ids.isEmpty else { return }
        // Leaving a topic drops its one-off pages first, so the note doesn't list pages that are gone.
        for id in ids { dropOneOffs(ofTopic: id) }
        let now = threads.now()
        var patches: [(UUID, ThreadPatch)] = []
        for id in ids {
            guard let thread = threads.threads.first(where: { $0.id == id }),
                  (thread.fields[.status] ?? "open").trimmingCharacters(in: .whitespaces).lowercased() != "closed",
                  !thread.path.hasPrefix(ThreadFolder.closedFolder + "/"),
                  !threads.tooLarge.contains(id),
                  case .resolved(let spaceID, let folderID) = thread.pointer,
                  let space = space(spaceID) else { continue }
            let found = leaveFacts(for: thread, folderID: folderID, in: space, now: now)
            var patch = ThreadPatch(leftOff: LeaveRules.text(found.facts, now: now))
            if let holder = ThreadRules.holderAtLeave(current: thread.fields[.holder], folderHasWorking: found.working,
                                                      folderHasWaiting: found.waiting) {
                patch.set[.holder] = holder
            }
            patches.append((id, patch))
        }
        // The topic plugin hears of each leave after the app's own note is written, with the look
        // before the visit that just ended (taken now, before anything moves on).
        let looks = patches.map { (id: $0.0, look: topicRefreshGate.lookBeforeVisit($0.0)) }
        if synchronously {
            // Quit is the only synchronous caller: no `left` then. The plugin would start a quiet
            // turn (resume the session, send LEAVE_PROMPT) that the app kills a moment later,
            // possibly leaving a half-written turn in the session. The app's own note stays.
            for (id, patch) in patches { threads.applyNow(patch, to: id) }
            return
        }
        let threads = self.threads
        leaveWrite = Task { [weak self] in
            for (id, patch) in patches { _ = await threads.apply(patch, to: id) }
            self?.sendLeftEvents(looks)
        }
    }

    /// `left` for each topic whose leave note was just written and that may run between the owner's
    /// messages now (checked after the write: the switch or the plugin may have changed meanwhile).
    private func sendLeftEvents(_ looks: [(id: UUID, look: Date?)]) {
        for (id, look) in looks {
            guard let thread = threads.threads.first(where: { $0.id == id }), mayRunBetweenMessages(thread) else { continue }
            plugins.sendTopicEvent(.left, topic: id, lastLook: look)
        }
    }

    /// Closes the open topic's one-off pages (`TopicRules.oneOffsToDrop`) that no window has on
    /// screen and none has selected, so no window's selection moves. Nothing for a thread that is
    /// not an open topic on a folder of a Space with Topics on.
    func dropOneOffs(ofTopic id: ThreadSummary.ID) {
        guard let thread = threads.threads.first(where: { $0.id == id }), TopicRules.isTopic(thread),
              case .resolved(let spaceID, let folderID) = thread.pointer,
              let space = space(spaceID), space.topicsEnabled, space.folder(folderID) != nil else { return }
        let candidates = space.tabs.filter(\.isOneOff).map(\.id)
        guard !candidates.isEmpty else { return }
        var onScreen = Set(candidates.filter { isTabOnScreen($0) })
        for window in windows where window.id != frontWindowID {
            // A window in the topic view shows its stage only while the stage is open.
            if showsTopicView(in: window.id) && !stageIsOpen(in: window.id) { continue }
            onScreen.formUnion(shownTabIDs(in: window.id))
        }
        // A selected tab, even one not drawn (overview, a closed stage), would move its window's
        // selection when closed: kept for the next leave.
        onScreen.formUnion(candidates.filter { isTabSelectedInAnyWindow($0, spaceID: spaceID) })
        let drop = TopicRules.oneOffsToDrop(folderID: folderID, space: space, onScreen: onScreen,
                                            otherTopicFolders: topicFolderIDs(in: space))
        for tabID in drop { closeTab(tabID, in: spaceID, confirmIfBusy: false) }
    }

    /// The facts of "Where I left off" (spec): only the thread's own folder in its own Space.
    /// Tabs: kind, title, a web page's host (never its address), a note's or artifact's file name,
    /// which one the owner was on last. Terminals: folder, program in front (an existing session
    /// only, never a new shell), board state and since. Entries waiting for the owner: kind and
    /// agent name. Never page content, screen text, an agent's message or an entry's text.
    func leaveFacts(for thread: ThreadSummary, folderID: UUID, in space: Space,
                    now: Date) -> (facts: LeaveFacts, working: Bool, waiting: Bool) {
        let ids = Set(ThreadRules.tabs(inFolder: folderID, of: space))
        let selected = overview.lastTab[thread.id] ?? space.selectedTabID
        var facts = LeaveFacts()
        var working = false
        var waiting = false
        for tab in space.tabsInSidebarOrder where ids.contains(tab.id) {
            if let directory = tab.workingDirectory {
                let row = inbox.board.row(tab.id)
                if row?.state == .working { working = true }
                if row?.state == .waiting { waiting = true }
                facts.terminals.append(LeaveFacts.Terminal(
                    folder: HomePath.abbreviate(HomePath.expand(directory)),
                    program: terminalHandle(tab.id)?.foregroundProgram,
                    state: row?.state ?? .unknown, since: row?.since ?? now))
            } else if tab.isHome || tab.isPlugin {
                continue // nothing of the work: an empty new tab, a plugin's own page
            } else if let path = tab.notePath {
                facts.tabs.append(LeaveFacts.Tab(kind: "note", title: tab.displayTitle, file: NoteFiles.title(ofPath: path),
                                                 selected: tab.id == selected))
            } else if let path = tab.artifactPath {
                facts.tabs.append(LeaveFacts.Tab(kind: "artifact", title: tab.displayTitle,
                                                 file: (path as NSString).lastPathComponent, selected: tab.id == selected))
            } else {
                facts.tabs.append(LeaveFacts.Tab(kind: "web", title: tab.displayTitle, host: tab.url?.host(),
                                                 selected: tab.id == selected))
            }
        }
        for entry in inbox.inbox.visible {
            guard let tabID = entry.tabID, ids.contains(tabID) else { continue }
            let kind: String
            switch entry.kind {
            case .done, .site: continue   // .site: never in `visible`
            case .question: kind = "question"
            case .permission: kind = "permission"
            case .approval: kind = "approval"
            case .waiting: kind = "waiting"
            }
            waiting = true
            facts.waiting.append(LeaveFacts.Waiting(kind: kind, agent: entry.agent))
        }
        return (facts, working, waiting)
    }
}

/// The owner's answer to "Move N threads to <folder>?".
enum ThreadsFolderMoveAnswer: Equatable {
    case move
    case leave
}

extension AppState {
    // MARK: - The threads folder setting (spec, "Writing safely while others write": the setting changed)

    /// The text the setting would hold for `text`, or why it can't: empty means the default folder
    /// (nil); anything else must be a full path once `~` is expanded.
    static func threadsFolderSetting(_ text: String) -> Result<String?, ThreadsFolderRefusal> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .success(nil) }
        guard (trimmed as NSString).expandingTildeInPath.hasPrefix("/") else { return .failure(.notAbsolute) }
        return .success(trimmed)
    }

    /// Points the threads at another folder (`text` as typed or chosen; empty = the default,
    /// `<root>/threads`). A relative path is refused and the old value kept. When the old folder
    /// holds threads (top level or `Closed/`), the owner is asked once: Move takes each file across
    /// (open note editors of it save first; coordinated, never over a file of the same name: " 2"),
    /// Leave leaves them, and the old folder is simply no longer read. Then a new `ThreadCenter`
    /// reads the new folder; captures that wait in `<root>/threads-pending` move there when it is.
    ///
    /// Synchronous up to the answer, so the alert's modal loop never runs inside a main-queue job
    /// (a `Task` on the main actor is one: the main queue would stall under the alert). The move
    /// and the new center's first look are the returned task. nil when nothing more happens
    /// (refused, the same folder, or a change already under way).
    @discardableResult
    func changeThreadsFolder(to text: String) -> Task<Void, Never>? {
        guard threadsFolderChange == nil else {
            threadsFolderProblem = Self.changeUnderWay
            return nil
        }
        let setting: String?
        switch Self.threadsFolderSetting(text) {
        case .failure(let refusal):
            threadsFolderProblem = refusal.text
            return nil
        case .success(let value):
            setting = value
        }
        var next = settings
        next.threadsFolder = setting
        let newFolder = Self.threadsFolder(next, paths: paths)
        let oldFolder = threads.folder
        threadsFolderProblem = nil
        if Self.sameFolder(oldFolder, newFolder) {
            // Same place, other spelling (or the same text): keep the center, store the text.
            updateSettings { $0.threadsFolder = setting }
            return nil
        }
        // One folder can't be the other's Closed/: its threads would be closed (or opened) by the move.
        if Self.sameFolder(oldFolder.appending(path: ThreadFolder.closedFolder, directoryHint: .isDirectory), newFolder)
            || Self.sameFolder(newFolder.appending(path: ThreadFolder.closedFolder, directoryHint: .isDirectory), oldFolder) {
            threadsFolderProblem = "The threads folder can't be inside the other's Closed folder."
            return nil
        }

        // From here nothing is written into the old folder: a capture (even one made while the
        // question is up) waits in the pending folder and the new center moves it in; overview keys
        // and leave notes are refused. The old folder is no longer watched.
        let old = threads
        old.retiredTarget = newFolder
        old.isRetired = true
        old.stop()

        let files = Self.threadFiles(in: oldFolder)
        let answer = files.isEmpty ? ThreadsFolderMoveAnswer.leave : askThreadsFolderMove(files.count, newFolder)
        updateSettings { $0.threadsFolder = setting }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            if answer == .move {
                // A note tab with unsaved typing in one of these files writes it first.
                let oldRoot = oldFolder.resolvingSymlinksInPath()
                for path in files { await self.notes.flushNotes(showing: oldRoot.appending(path: path)) }
                let result = await Task.detached(priority: .userInitiated) {
                    Self.moveThreads(files, from: oldFolder, to: newFolder)
                }.value
                self.notesFollowMovedThreads(result.moved)
                self.threadsFolderProblem = result.problemText(oldFolder: oldFolder)
            }
            let center = ThreadCenter(folder: newFolder, pendingFolder: self.paths.threadsPendingDirectory,
                                      createsFolderOnCapture: setting == nil)
            center.now = old.now
            center.missingFolderPoll = old.missingFolderPoll
            self.wireThreads(center)
            self.replaceThreadCenter(with: center)
            center.start()
            await center.rescan()
            // The new folder has been read: topics not in it (left behind, not moved) end now, even
            // if its list didn't change from empty. Not while it is missing: that proves nothing.
            if center.folderMissing == nil { self.endGoneTopicAgents() }
            if self.threadsFolderProblem == Self.changeUnderWay { self.threadsFolderProblem = nil }
            self.threadsFolderChange = nil
        }
        threadsFolderChange = task
        return task
    }

    static let changeUnderWay = "A folder change is under way."

    /// Note tabs that showed a moved thread file now show it at its new place. Their editors are
    /// dropped without a last save (they saved before the move; a save now would make the file
    /// again at the old place); a tab gets a new editor for the new path when it is shown.
    func notesFollowMovedThreads(_ moved: [(from: URL, to: URL)]) {
        guard !moved.isEmpty else { return }
        let byOldPath = Dictionary(moved.map { ($0.from.standardizedFileURL.path, $0.to) }, uniquingKeysWith: { a, _ in a })
        var dropped: [UUID] = []
        for space in spaces {
            let notesRoot = paths.notesDirectory(space.slug)
            for tab in space.tabs {
                guard let tabPath = tab.notePath else { continue }
                let location = NoteFiles.location(tabPath: tabPath, notesRoot: notesRoot)
                let file = location.root.appending(path: location.path).resolvingSymlinksInPath().standardizedFileURL
                guard let newFile = byOldPath[file.path],
                      let newTabPath = NoteFiles.tabPath(forFile: newFile, notesRoot: notesRoot) else { continue }
                dropped.append(tab.id)
                mutateSpace(space.id) {
                    $0.updateTab(tab.id) {
                        $0.kind = .note(path: newTabPath)
                        $0.title = NoteFiles.title(ofPath: newTabPath)
                    }
                }
            }
        }
        notes.dropHostsWithoutSaving(for: dropped)
    }

    /// Choose… in Settings and Choose Folder… on the overview's "isn't there" banner. Synchronous
    /// for the same reason as `changeThreadsFolder` (the panel is modal).
    @discardableResult
    func chooseThreadsFolder() -> Task<Void, Never>? {
        guard threadsFolderChange == nil else {
            threadsFolderProblem = Self.changeUnderWay
            return nil
        }
        guard let folder = chooseFolderPanel(threads.folder) else { return nil }
        return changeThreadsFolder(to: folder.path)
    }

    /// What a threads center needs from the app (both the first one and one made for a new folder).
    func wireThreads(_ center: ThreadCenter) {
        center.spaces = { [weak self] in self?.spaces ?? [] }
        center.beforeWrite = { [weak self] file in await self?.notes.flushNotes(showing: file) }
    }

    /// The thread files of a folder as paths relative to it: `*.md` at the top level and in
    /// `Closed/`, by `ThreadFolder`'s rules (the same files the center lists, links that stay
    /// inside the folder included: they are counted, and reported when they can't be moved).
    nonisolated static func threadFiles(in folder: URL) -> [String] {
        let manager = FileManager.default
        let top = (try? manager.contentsOfDirectory(atPath: folder.path)) ?? []
        let closed = (try? manager.contentsOfDirectory(
            atPath: folder.appending(path: ThreadFolder.closedFolder).path)) ?? []
        let paths = top + closed.map { ThreadFolder.closedFolder + "/" + $0 }
        return paths.sorted().filter { path in
            guard let file = ThreadFolder.file(path, root: folder),
                  let type = try? manager.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType else { return false }
            return type == .typeRegular || type == .typeSymbolicLink
        }
    }

    /// What a move of the thread files did: each file moved (old and new address), and how many
    /// stayed behind (links, which may point into the old folder, apart).
    struct ThreadsMoveResult: Sendable {
        var moved: [(from: URL, to: URL)] = []
        var failed = 0
        var links = 0

        /// The line for Settings, nil when everything moved.
        func problemText(oldFolder: URL) -> String? {
            var parts: [String] = []
            if links > 0 {
                parts.append(links == 1
                    ? "1 thread is a link to a file and wasn't moved"
                    : "\(links) threads are links to files and weren't moved")
            }
            if failed > 0 {
                parts.append(failed == 1 ? "1 thread couldn't be moved" : "\(failed) threads couldn't be moved")
            }
            guard !parts.isEmpty else { return nil }
            return parts.joined(separator: "; ") + ". They are still in \(oldFolder.path)."
        }
    }

    /// Moves each file to the same place under `to` (`Closed/` into the new `Closed/`, made when
    /// needed; the new folder itself is made only when it is missing and its parent is there),
    /// coordinated, never over a file of the same name (" 2"). A link is not moved (it may point
    /// into the old folder): it is counted in `links`.
    nonisolated static func moveThreads(_ files: [String], from: URL, to: URL) -> ThreadsMoveResult {
        let manager = FileManager.default
        let oldRoot = from.resolvingSymlinksInPath()
        if !manager.fileExists(atPath: to.path) {
            try? manager.createDirectory(at: to, withIntermediateDirectories: false)
        }
        let newRoot = to.resolvingSymlinksInPath()
        var result = ThreadsMoveResult()
        for path in files {
            let source = oldRoot.appending(path: path)
            if (try? manager.destinationOfSymbolicLink(atPath: source.path)) != nil {
                result.links += 1
                continue
            }
            let inClosed = path.hasPrefix(ThreadFolder.closedFolder + "/")
            // A new `Closed` that leads outside the new folder (a link elsewhere) takes nothing:
            // the file stays in the old folder and is counted as not moved.
            guard let target = inClosed ? ThreadFolder.closedFolder(in: newRoot) : newRoot else {
                result.failed += 1
                continue
            }
            if inClosed, !manager.fileExists(atPath: target.path) {
                try? manager.createDirectory(at: target, withIntermediateDirectories: false)
            }
            if let name = ThreadWriter.coordinatedMove(source, into: target, name: source.lastPathComponent) {
                result.moved.append((from: source, to: target.appending(path: name)))
            } else {
                result.failed += 1
            }
        }
        return result
    }

    /// Two folder addresses name the same folder (links resolved, "/private" and the like ignored).
    nonisolated static func sameFolder(_ a: URL, _ b: URL) -> Bool {
        a.resolvingSymlinksInPath().standardizedFileURL.path == b.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// The real question: an alert with Move and Leave and **no default button**: neither Return
    /// nor Escape answers it (NSAlert gives its first button Return and a "Cancel" one Escape; both
    /// key equivalents are taken off), so a key typed elsewhere can't move the owner's files.
    static func threadsFolderMoveAlert(count: Int, folder: URL) -> ThreadsFolderMoveAnswer {
        let alert = NSAlert()
        alert.messageText = count == 1 ? "Move 1 thread to \(folder.path)?" : "Move \(count) threads to \(folder.path)?"
        alert.informativeText = "Move takes the thread files (and those in Closed) to the new folder; a file with a name that is already there gets “ 2”. Leave keeps them where they are, and that folder is no longer read."
        let move = alert.addButton(withTitle: "Move")
        let leave = alert.addButton(withTitle: "Leave")
        move.keyEquivalent = ""
        leave.keyEquivalent = ""
        return alert.runModal() == .alertFirstButtonReturn ? .move : .leave
    }

    /// The real Open panel: folders only, may make a new one.
    static func threadsFolderPanel(startingAt folder: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder that holds your threads."
        if let folder, FileManager.default.fileExists(atPath: folder.path) { panel.directoryURL = folder }
        return panel.runModal() == .OK ? panel.url : nil
    }

    // MARK: - The capture shortcut setting

    /// Sets the capture shortcut from what the owner typed ("Control+Option+Space"). Empty turns it
    /// off. Text `KeyChord.hotKey` can't use is refused: the setting keeps its old value and the
    /// reason is returned for Settings to show. A change re-registers (`updateSettings`).
    @discardableResult
    func setCaptureHotKey(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, KeyChord.hotKey(trimmed) == nil {
            return "“\(trimmed)” can't be a shortcut. Write modifiers and a key joined with +, such as Control+Option+Space; at least one of Control, Option, Shift or Command."
        }
        updateSettings { $0.captureHotKey = trimmed }
        return nil
    }
}

/// Why a threads folder was refused.
enum ThreadsFolderRefusal: Error, Equatable {
    case notAbsolute

    var text: String {
        switch self {
        case .notAbsolute: "Use a full path, starting with / or ~/. The folder wasn't changed."
        }
    }
}
