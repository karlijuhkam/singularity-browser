import Foundation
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

    /// P on a row: choose the thread's Space and folder. The picker (`PaletteMode.threadPlace`, a
    /// palette mode like the project picker) arrives with Task 10; until then P does nothing.
    func chooseThreadPlace(_ id: ThreadSummary.ID) {
        _ = id
    }
}
