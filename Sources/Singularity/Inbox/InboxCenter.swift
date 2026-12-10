import AppKit
import Observation
import SingularityCore

/// The app's side of the agent inbox: owns the Core `Inbox` (all the rules live there) and feeds
/// it what happens in the app: terminal signals from `TerminalSession`, the owner going to a
/// terminal or closing it (from `AppState`), and browser approvals (from `AgentApprovals`), which
/// wait here for the owner's answer.
///
/// "Looked at" is decided once, when something arrives (`facts`): app active, window key, tab on
/// screen. After that only deliberate actions remove an entry (`wentToTerminal`), never the app
/// merely becoming active again; see the spec's "Leaving".
///
/// Nothing here is saved to disk. Log lines carry kinds, tab ids and counts, never agent text.
@MainActor
@Observable
final class InboxCenter {
    private(set) var inbox = Inbox()
    /// Every terminal tab's latest reported state (working, waiting, done, …), for the Assistant's
    /// `terminals` tool. Fed by every signal, whether or not the owner looks at the tab. Not
    /// observed: no view draws it, and status records arrive often.
    @ObservationIgnored private(set) var board = TerminalBoard()
    /// A favorite's notices since the owner last went there, per tab: the number on its tile.
    /// Observed (the sidebar grid draws it), so it is written only when a value really changes:
    /// `wentToTerminal` runs on every terminal keystroke.
    private(set) var favoriteUnseen: [UUID: Int] = [:]
    /// One banner per 5 s and 30 an hour per favorite; past it the entry and the number still update.
    @ObservationIgnored private var bannerLimiter = FavoriteBannerLimiter()
    /// Site banners by identifier (the entry's id), for a click: which favorite it came from.
    @ObservationIgnored private var siteTargets: [String: (tabID: UUID, spaceID: UUID)] = [:]
    /// A favorite's notices are written to the list at most once per this many seconds: a page
    /// notifying in a loop must not flood the main thread, the log and the notifier.
    static let siteWriteGap: TimeInterval = 0.25
    /// Per favorite: when its site entry was last written.
    @ObservationIgnored private var lastSiteWrite: [UUID: Date] = [:]
    /// Notices that came within `siteWriteGap` of the last write, waiting for the trailing write:
    /// the latest one (its text wins), how many of them counted, and the facts at their arrival.
    private struct WaitingSiteWrite {
        var notice: FavoriteNotice
        var counting: Int
        let tab: TabFacts
        let spaceID: UUID
        var siteName: String
    }
    @ObservationIgnored private var waitingSiteWrites: [UUID: WaitingSiteWrite] = [:]
    /// Moves on only when a tab's row on `board` really changed (state, reason, message or since),
    /// so the Space's home can redraw its Terminals section without the whole board being
    /// observed.
    private(set) var boardRevision = 0
    /// Whether the inbox panel is on screen. Change it through `showPanel` / `closePanel`.
    var isPanelShown = false

    @ObservationIgnored weak var state: AppState?
    /// Tests replace these.
    @ObservationIgnored var now: () -> Date = { Date() }
    /// Runs a favorite's trailing site write after `delay` seconds (see `siteNotice`).
    @ObservationIgnored var scheduleSiteWrite: (_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> Void = { delay, work in
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            work()
        }
    }
    /// `NSApp` is nil until `NSApplication.shared` was first asked for (a test run that shows no
    /// window): then the app is not active. The leave machine asks on every change of selection.
    @ObservationIgnored var appIsActive: () -> Bool = { NSApp?.isActive ?? false }
    @ObservationIgnored var windowIsKey: () -> Bool = { NSApp?.mainWindow?.isKeyWindow ?? false }
    /// Called with every announce-worthy entry (Task 5 hooks the notifier in here).
    @ObservationIgnored var onArrival: (InboxEntry) -> Void = { _ in }
    /// Called whenever the list changed (Task 5: withdraw notifications, Dock badge).
    @ObservationIgnored var onChange: () -> Void = {}
    /// A terminal's board row changed (only then): the app tells a topic agent that hears it
    /// (`AppState.terminalBoardChanged`).
    @ObservationIgnored var onBoardChange: (_ tabID: UUID, _ before: TerminalBoard.Row?, _ after: TerminalBoard.Row?) -> Void = { _, _, _ in }
    /// The owner went to a terminal (`wentToTerminal`, every call): the app withdraws a change still
    /// waiting for a topic agent (`AppState.wentToTopicTerminal`).
    @ObservationIgnored var onWentToTerminal: (_ tabID: UUID) -> Void = { _ in }
    /// A browser approval arrived while Singularity is in the background: bounce the Dock icon
    /// once, as the approval sheet did. Tests replace it.
    @ObservationIgnored var requestAttention: () -> Void = { NSApp.requestUserAttention(.informationalRequest) }

    /// A browser approval waiting for the owner: the paused `AgentApprovals.check` (its
    /// continuation) and the clock. Kept by entry id until it is answered, exactly once.
    private struct WaitingApproval {
        let continuation: CheckedContinuation<AgentApprovals.Outcome, Never>
        let pending: AgentApprovals.PendingApproval
        var deadline: ContinuousClock.Instant
        var timer: Task<Void, Never>?
    }
    @ObservationIgnored private var waitingApprovals: [UUID: WaitingApproval] = [:]

    /// A Claude Code hook call held open until the owner answers it in the inbox (a question or a
    /// permission request, see `hookArrived`). Kept by entry id until it gets its one reply.
    private struct HeldRequest {
        let connection: any HookReplying
        let tabID: UUID
        /// The question's original `tool_input` as JSON text, which `ClaudeHook.answerReply` reads
        /// again (the entry holds only cleaned text). Nil for a permission request.
        let toolInput: String?
        var timer: Task<Void, Never>?
    }
    @ObservationIgnored private var heldRequests: [UUID: HeldRequest] = [:]

    /// How long a request is held before it goes back to the terminal (its entry stays as a plain
    /// waiting entry). Safely below the hook's own `timeout` of 3600 s: when that runs out first,
    /// Claude Code kills the helper and the owner's answer would be lost. Tests shorten it.
    @ObservationIgnored var holdLimit: Duration = .seconds(3300)

    /// At most this many requests are held per tab; one more gets "no decision" at once (its
    /// prompt appears in the terminal). Bounds open connections and entries, e.g. for a runaway
    /// loop of nested `claude -p` runs, which inherit the tab's variables.
    static let maxHeldPerTab = 5

    /// The tab's shell process id, for the check that a hook request comes from inside that tab.
    /// Nil: ask the tab's terminal session. Tests set it (their helper is the test's own child).
    @ObservationIgnored var tabShellPID: ((UUID) -> pid_t?)?

    /// At most this many approvals wait at once per Space; one more is denied at once. The sheet
    /// showed one at a time, so a page calling `prompt()` in a loop could not flood anything;
    /// this keeps that true for entries, timers, notifications and Dock bounces.
    static let maxWaitingApprovalsPerSpace = 5

    /// Clicks on an approval's answer buttons (Allow, Allow on <site>, Deny) count only from this
    /// moment on. Moved `answerLockout` into the future when the panel appears and whenever a
    /// card is added, removed or moved: answering one card removes it and the next one moves up
    /// under the mouse, so the second click of a double-click on Deny could otherwise land on the
    /// next card's Allow; and a panel opening by itself could appear under a click meant for the
    /// window. A card whose text is updated in place does not move the lock: an agent rewriting
    /// its status quickly must not be able to keep the buttons locked.
    @ObservationIgnored private(set) var answersUnlockAt: Date = .distantPast
    static let answerLockout: TimeInterval = 0.5
    /// The visible entries' ids, in order, when `answersUnlockAt` was last moved.
    @ObservationIgnored private var lastVisibleIDs: [UUID] = []

    /// Whether plugin `id`'s page (its panel, or a tab of it) is on screen in the main window while
    /// the app is active (`AppState.pluginPageOnScreen`). Its approvals are then answered there.
    @ObservationIgnored var pluginPageOnScreen: (String) -> Bool = { _ in false }
    /// Whether plugin `id`'s stream page of topic `topic` is on screen in the front window while
    /// the app is active (`AppState.topicPageOnScreen`). A topic agent's approvals are answered there.
    @ObservationIgnored var topicPageOnScreen: (String, UUID) -> Bool = { _, _ in false }

    /// Where an approval of a plugin is drawn as a card instead of being announced.
    private func shownInPage(pluginID: String?, topicID: UUID?) -> Bool {
        InboxRules.shownInPluginPage(entryPluginID: pluginID, entryTopicID: topicID,
                                     pageOnScreen: pluginPageOnScreen, topicPageOnScreen: topicPageOnScreen)
    }

    /// False while the sidebar is hidden and not slid out (`AppState` sets this).
    @ObservationIgnored var trayIsOnScreen: () -> Bool = { true }
    /// The rail's tray button (its AppKit view), so the panel can open beside it.
    @ObservationIgnored weak var railAnchor: NSView?
    @ObservationIgnored private var panelStorage: InboxPanelController?
    /// The panel, made the first time it is needed. Tests set its window through this.
    var panelController: InboxPanelController {
        if let existing = panelStorage { return existing }
        let controller = InboxPanelController(center: self)
        panelStorage = controller
        return controller
    }

    // MARK: Signals

    func facts(tabID: UUID, spaceID: UUID, foregroundProgram: String?) -> TabFacts {
        let lookedAt = InboxRules.isLookedAt(appIsActive: appIsActive(), windowIsKey: windowIsKey(),
                                             tabIsOnScreen: state?.isTabOnScreen(tabID) ?? false)
        return TabFacts(tabID: tabID, spaceID: spaceID, foregroundProgram: foregroundProgram, isLookedAt: lookedAt)
    }

    /// A terminal tab reported something: a status record, a notification, a bell, or that its
    /// program went away.
    func terminalSignal(_ signal: TerminalSignal, tabID: UUID, spaceID: UUID, foregroundProgram: String?) {
        // The board first: it keeps the state whatever the looked-at rules below decide.
        let rowBefore = board.row(tabID)
        board.apply(signal, tabID: tabID, foregroundProgram: foregroundProgram, now: now())
        let rowAfter = board.row(tabID)
        if rowAfter != rowBefore {
            boardRevision &+= 1
            onBoardChange(tabID, rowBefore, rowAfter)
        }
        let tab = facts(tabID: tabID, spaceID: spaceID, foregroundProgram: foregroundProgram)
        var statusApp: String?
        if case .status(let records) = signal { statusApp = InboxRules.summarise(records)?.app }
        let agent = InboxRules.agentName(statusApp: statusApp, foregroundProgram: foregroundProgram)

        // Work on a copy and store it only when it differs: status records arrive often (every
        // "working" update), and every write to `inbox` makes SwiftUI look at it again.
        var updated = inbox
        let change = updated.apply(signal, tab: tab, agent: agent, now: now())
        let released = updated.takeReleased()
        let listChanged = store(updated)

        if listChanged { logChange(Self.name(of: signal), tabID: tabID) }
        if listChanged { listDidChange() }
        // Only an entry the owner can see is announced. One hidden behind a held request of the
        // same tab (Claude Code's `blocked` record arriving just after its PermissionRequest
        // hook) would be a second banner for the same thing.
        if case .added(let entry) = change, inbox.visible.contains(where: { $0.id == entry.id }) {
            onArrival(entry)
        }
        releaseHeld(released)
    }

    // MARK: The owner acts

    /// The owner went to this terminal on purpose: selected the tab, its split or its Space,
    /// or clicked or typed in it. Its waiting/done entry and held requests go; approvals stay.
    /// Called on every keystroke in a terminal, so it returns at once when there is nothing.
    func wentToTerminal(_ tabID: UUID) {
        onWentToTerminal(tabID)
        if favoriteUnseen[tabID] != nil { favoriteUnseen[tabID] = nil }
        dropWaitingSiteWrite(tabID)
        guard inbox.entries.contains(where: { $0.tabID == tabID && !Self.isApproval($0) }) else { return }
        let held = inbox.wentToTerminal(tabID)
        logChange("went to terminal", tabID: tabID)
        listDidChange()
        releaseHeld(held)
    }

    /// A favorite's page raised a web notification (`FavoriteBridge`, through `AppState.favoriteNotified`).
    /// Looked at (on screen, key window, app active): nothing. Else the favorite's site entry is
    /// made or updated and its number goes up (not for a notice with the entry's own tag: that
    /// replaces the text only). A banner is announced only when the limiter allows. The notice's
    /// text is untrusted: nothing here logs it.
    ///
    /// The number counts every notice at once, but the list is written (with its log line, the
    /// notifier's sync and a possible banner) at most once per `siteWriteGap` per favorite: a
    /// notice within the gap waits, and one trailing write carries the latest notice's text and
    /// how many counted (`Inbox.noteSite`'s `counting`).
    func siteNotice(_ notice: FavoriteNotice, tabID: UUID, spaceID: UUID, siteName: String) {
        let tab = facts(tabID: tabID, spaceID: spaceID, foregroundProgram: nil)
        if tab.isLookedAt { return }
        // A notice with the tag of the text shown (the waiting one's, else the entry's) only
        // replaces that text.
        let shownTag: String?
        if let waiting = waitingSiteWrites[tabID] {
            shownTag = waiting.notice.tag
        } else if case .site(let shown) = inbox.siteEntries.first(where: { $0.tabID == tabID })?.kind {
            shownTag = shown.tag
        } else {
            shownTag = nil
        }
        let counts = notice.tag == nil || notice.tag != shownTag
        if counts { favoriteUnseen[tabID, default: 0] += 1 }

        let arrived = now()
        if let last = lastSiteWrite[tabID], arrived.timeIntervalSince(last) < Self.siteWriteGap {
            if var waiting = waitingSiteWrites[tabID] {
                waiting.notice = notice
                waiting.siteName = siteName
                waiting.counting += counts ? 1 : 0
                waitingSiteWrites[tabID] = waiting
            } else {
                waitingSiteWrites[tabID] = WaitingSiteWrite(notice: notice, counting: counts ? 1 : 0, tab: tab,
                                                            spaceID: spaceID, siteName: siteName)
                // One trailing write per gap, never moved by later notices.
                let delay = Self.siteWriteGap - arrived.timeIntervalSince(last)
                scheduleSiteWrite(delay) { [weak self] in self?.writeWaitingSite(tabID) }
            }
            return
        }
        writeSite(notice, counting: counts ? 1 : 0, tab: tab, spaceID: spaceID, siteName: siteName)
    }

    /// The trailing write of `siteNotice`, if anything still waits (going to the favorite,
    /// removing it or closing it drops what waits).
    private func writeWaitingSite(_ tabID: UUID) {
        guard let waiting = waitingSiteWrites.removeValue(forKey: tabID) else { return }
        writeSite(waiting.notice, counting: waiting.counting, tab: waiting.tab, spaceID: waiting.spaceID,
                  siteName: waiting.siteName)
    }

    /// Writes a favorite's notice(s) to the list: log line, notifier, and a banner when the entry
    /// was added or moved up and the limiter allows.
    private func writeSite(_ notice: FavoriteNotice, counting: Int, tab: TabFacts, spaceID: UUID, siteName: String) {
        lastSiteWrite[tab.tabID] = now()
        let change = inbox.noteSite(notice, siteName: siteName, tab: tab, now: now(), counting: counting)
        logChange("site notice", tabID: tab.tabID)
        listDidChange()
        if case .added(let entry) = change {
            siteTargets[entry.id.uuidString] = (tab.tabID, spaceID)
            if bannerLimiter.allows(tab.tabID, now: now()) { onArrival(entry) }
        }
    }

    private func dropWaitingSiteWrite(_ tabID: UUID) {
        if waitingSiteWrites[tabID] != nil { waitingSiteWrites[tabID] = nil }
        if lastSiteWrite[tabID] != nil { lastSiteWrite[tabID] = nil }
    }

    /// The tab is no longer a favorite (or its Space is gone): its site entry, number and banner go.
    func removeSite(tabID: UUID) {
        if favoriteUnseen[tabID] != nil { favoriteUnseen[tabID] = nil }
        dropWaitingSiteWrite(tabID)
        siteTargets = siteTargets.filter { $0.value.tabID != tabID }
        guard inbox.siteEntries.contains(where: { $0.tabID == tabID }) else { return }
        inbox.removeSite(tabID: tabID)
        listDidChange()
    }

    /// The owner clicked a banner. A site banner whose favorite still exists does what Go does;
    /// anything else (an agent's banner, a favorite that is gone) opens the panel.
    func bannerClicked(identifier: String) {
        guard let target = siteTargets[identifier],
              state?.space(target.spaceID)?.tab(target.tabID)?.isFavorite == true else {
            showPanel(takingFocus: true)
            return
        }
        if let entry = inbox.siteEntries.first(where: { $0.id.uuidString == identifier }) {
            goTo(entry)
        } else {
            goToTerminal(tabID: target.tabID, spaceID: target.spaceID)
        }
    }

    /// The tab is gone: everything for it goes, approvals too.
    func tabClosed(_ tabID: UUID) {
        let rowBefore = board.row(tabID)
        if rowBefore != nil { boardRevision &+= 1 }
        board.remove(tabID)
        if rowBefore != nil { onBoardChange(tabID, rowBefore, nil) }
        if favoriteUnseen[tabID] != nil { favoriteUnseen[tabID] = nil }
        dropWaitingSiteWrite(tabID)
        var updated = inbox
        let gone = updated.tabClosed(tabID)
        if store(updated) {
            logChange("tab closed", tabID: tabID)
            listDidChange()
        }
        releaseHeld(gone)
    }

    /// "Go to terminal" on a card: shows the tab and closes the panel. For anything but an
    /// approval this also counts as going to the terminal. (An approval's "Show Tab" is
    /// `showApprovalTab`: it keeps the panel open and restarts the clock.)
    func goTo(_ entry: InboxEntry) {
        if Self.isApproval(entry) {
            showApprovalTab(entry.id)
            return
        }
        guard let tabID = entry.tabID else { closePanel(); return }
        // A favorite's entry also fires the page's `onclick` for the notice the card shows.
        var clickID: Int?
        if case .site(let notice) = entry.kind { clickID = notice.pageID }
        goToTerminal(tabID: tabID, spaceID: entry.spaceID)
        if let clickID, let webView = state?.web.existingController(tabID)?.webView {
            Task { await FavoriteNotificationScript.fireClick(pageID: clickID, in: webView) }
        }
    }

    /// Shows a terminal tab and closes the panel (a card's "Go to terminal", a Running row).
    func goToTerminal(tabID: UUID, spaceID: UUID) {
        closePanel()
        state?.showTab(tabID, in: spaceID)
        // `showTab` already counts as going there; this clears the entry anyway when the tab is gone.
        wentToTerminal(tabID)
    }

    func dismiss(_ id: UUID) {
        guard let removed = inbox.remove(id) else { return }
        // A favorite's number stays: it counts until the favorite is selected, not until its card goes.
        logChange("dismissed", tabID: removed.tabID)
        listDidChange()
        if removed.isHeld || Self.isApproval(removed) { releaseHeld([removed]) }
    }

    // MARK: Browser approvals

    /// `AgentApprovals`' presenter: adds an approval entry and waits for the owner's answer, the
    /// deadline (`.timedOut`), the entry leaving another way (tab closed, Space deleted, the
    /// plugin's Space switched off, app quitting: `.denied`), or the asking call being cancelled
    /// (`.cancelled`: the agent stopped it, or its connection closed). Never returns an allowed
    /// outcome on its own, except `.auto` for a request the rules let through at that moment
    /// (`releaseApprovalsThatNowPass`).
    func requestApproval(_ pending: AgentApprovals.PendingApproval) async -> AgentApprovals.Outcome {
        // A call that was already stopped asks nothing.
        if Task.isCancelled || pending.request.cancellation?.isCancelled == true { return .cancelled }
        // An answer to a held question that has already left the inbox (answered on its own card,
        // handed back to the terminal): nothing left to ask about.
        if let heldID = pending.request.heldEntryID, heldRequests[heldID] == nil { return .cancelled }
        // A request for a Space or tab that is already gone: no entry, "no".
        if let state {
            guard let space = state.space(pending.spaceID) else { return .denied }
            if let tabID = pending.request.tabID, space.tab(tabID) == nil { return .denied }
        }
        // Too many already waiting in this Space: "no" at once, without an entry.
        let waitingInSpace = waitingApprovals.values.filter { $0.pending.spaceID == pending.spaceID }.count
        if waitingInSpace >= Self.maxWaitingApprovalsPerSpace {
            logChange("approval refused: \(waitingInSpace) already waiting in the Space", tabID: pending.request.tabID)
            return .denied
        }
        let request = pending.request
        let approval = InboxApproval(
            actor: request.actor, action: request.action, detail: request.detail, url: request.url,
            tabTitle: request.tabTitle, text: request.text,
            // Text for a terminal is never allowed per site (the rules give no site for it anyway).
            siteHost: request.isTerminalRequest ? nil : pending.siteOrigin.map { URL(string: $0)?.host() ?? $0 },
            tabButton: request.tabButton, note: request.note)
        let arrived = now()
        // Named before the entry exists, so a cancellation at any moment can withdraw it.
        let id = UUID()

        // The check pauses here until `finishApproval` resumes it. The closure runs at once, on
        // the main actor, so the entry and its waiting record exist before anything can answer.
        // A cancellation of the calling task (the SDK cancels a tool call's task on the client's
        // `notifications/cancelled`, and `MCPHub` cancels a connection's calls when it closes)
        // withdraws the entry. Its handler runs on any thread, possibly at once; it hops to the
        // main actor, which runs it only after the closure below has made the record, and
        // `finishApproval` ignores an id that is already answered.
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let entry = inbox.addApproval(approval, id: id, spaceID: pending.spaceID, tabID: request.tabID,
                                              deadline: arrived.addingTimeInterval(Self.seconds(pending.timeout)),
                                              now: arrived, pluginID: request.pluginID, topicID: request.topicID)
                waitingApprovals[entry.id] = WaitingApproval(continuation: continuation, pending: pending,
                                                             deadline: .now + pending.timeout)
                startApprovalTimer(entry.id)
                logChange("approval added", tabID: entry.tabID)
                listDidChange()
                announceApproval(entry)
                // Asked on behalf of a call from another task (the navigation guard): that call's
                // cancellation withdraws it too.
                request.cancellation?.onCancel(id) { [weak self] in self?.withdrawApproval(id) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.withdrawApproval(id) }
        }
    }

    /// How many approvals wait in a Space right now (the limit is `maxWaitingApprovalsPerSpace`).
    func waitingApprovalCount(inSpace spaceID: UUID) -> Int {
        waitingApprovals.values.filter { $0.pending.spaceID == spaceID }.count
    }

    /// The call waiting for this approval was cancelled: the entry goes and the call gets
    /// `.cancelled` (logged as such). An approval that is no longer waiting: nothing.
    func withdrawApproval(_ id: UUID) {
        finishApproval(id, .cancelled)
    }

    /// The waiting approvals that plugin `pluginID`'s own connection asked for, oldest first:
    /// what its page area draws as cards. With `topic`: those its agent for that topic asked for
    /// (drawn under that topic's stream page); without: only those of no topic.
    func approvals(forPlugin pluginID: String, topic: UUID? = nil) -> [InboxEntry] {
        inbox.visible.filter { entry in
            guard entry.pluginID == pluginID, entry.topicID == topic, case .approval = entry.kind else { return false }
            return true
        }
    }

    /// The owner switched Space `spaceID` off for plugin `pluginID`: what that plugin's connection
    /// is waiting for there is denied (an outside agent's approvals and the plugin's in other
    /// Spaces wait on). Its topics' requests wait on too: that switch doesn't govern them.
    func denyApprovals(ofPlugin pluginID: String, inSpace spaceID: UUID) {
        for (id, waiting) in waitingApprovals
        where waiting.pending.spaceID == spaceID && waiting.pending.request.pluginID == pluginID
            && waiting.pending.request.topicID == nil {
            finishApproval(id, .denied)
        }
    }

    /// The owner switched the Terminals switch of Space `spaceID` off for plugin `pluginID` (or the
    /// Space itself, which takes the Terminals switch with it): its waiting terminal requests
    /// there are denied. Its browser approvals wait on (the Space switch decides those).
    func denyTerminalApprovals(ofPlugin pluginID: String, inSpace spaceID: UUID) {
        for (id, waiting) in waitingApprovals
        where waiting.pending.spaceID == spaceID && waiting.pending.request.pluginID == pluginID
            && waiting.pending.request.topicID == nil && waiting.pending.request.isTerminalRequest {
            finishApproval(id, .denied)
        }
    }

    /// The owner's answer from the card: `.approved`, `.approvedSite` or `.denied`. Anything else,
    /// or an entry that is no longer waiting, does nothing.
    func decideApproval(_ id: UUID, _ outcome: AgentApprovals.Outcome) {
        guard let waiting = waitingApprovals[id] else { return }
        switch outcome {
        case .approved, .denied:
            finishApproval(id, outcome)
        case .approvedSite:
            // Only offered when the rules name a site to allow, and never for text to a terminal
            // or an answer to its question (also when asked for in code, not from a card).
            guard waiting.pending.siteOrigin != nil, !waiting.pending.request.isTerminalRequest else { return }
            // The site is recorded now, so the other requests of that site are released now:
            // waiting for `check`'s task to record it raced the release under load (final review #20).
            waiting.pending.allowSite?()
            finishApproval(id, .approvedSite)
            releaseApprovalsThatNowPass()
            // A request without `allowSite` has its site recorded when `check`'s task runs on,
            // which the line above queued on the main actor; look again after that.
            Task { @MainActor [weak self] in
                await Task.yield()
                self?.releaseApprovalsThatNowPass()
            }
        case .auto, .timedOut, .cancelled, .refused:
            return
        }
    }

    /// "Show Tab" on the card: shows the tab the request is about and gives the owner the full
    /// time again. Does not answer, and does not take the entry away (going to a tab never
    /// removes approvals, see `wentToTerminal`).
    ///
    /// A plugin's approval that its page area drew as a card (`pluginPageOnScreen`): when showing
    /// the tab takes that page off screen (the page was a tab, or another Space came in front),
    /// the inbox panel opens, without the keyboard, so the entry is still in view.
    func showApprovalTab(_ id: UUID) {
        guard let waiting = waitingApprovals[id] else { return }
        let pluginID = waiting.pending.request.pluginID
        let topicID = waiting.pending.request.topicID
        let wasInPluginPage = shownInPage(pluginID: pluginID, topicID: topicID)
        defer {
            if wasInPluginPage, waitingApprovals[id] != nil, !shownInPage(pluginID: pluginID, topicID: topicID) {
                showPanel(takingFocus: false)
            }
        }
        if let showTab = waiting.pending.request.showTab {
            showTab()
        } else if let tabID = waiting.pending.request.tabID {
            state?.showTab(tabID, in: waiting.pending.spaceID)
        } else {
            return
        }
        // Showing the tab could have ended the request (it never should); then there is no clock.
        guard waitingApprovals[id] != nil else { return }
        let timeout = waiting.pending.timeout
        waitingApprovals[id]?.deadline = .now + timeout
        inbox.setDeadline(id, now().addingTimeInterval(Self.seconds(timeout)))
    }

    /// A click on an answer button of a card (through `perform`). Ignored, and nothing answered,
    /// while the answer buttons are locked (`answersUnlockAt`). `decideApproval` itself does not
    /// look at the lock.
    func answerFromCard(_ id: UUID, _ outcome: AgentApprovals.Outcome) {
        guard answerClickCounts() else { return }
        decideApproval(id, outcome)
    }

    /// An option or Send on a question card (through `perform`); under the same lock.
    func answerQuestionFromCard(_ id: UUID, answers: [String: [String]]) {
        guard answerClickCounts() else { return }
        answerQuestion(id, answers: answers)
    }

    /// Allow or Deny on a permission card (through `perform`); under the same lock.
    func decidePermissionFromCard(_ id: UUID, allow: Bool) {
        guard answerClickCounts() else { return }
        decidePermission(id, allow: allow)
    }

    /// Whether an answer click counts now (see `answersUnlockAt`).
    private func answerClickCounts() -> Bool {
        guard now() >= answersUnlockAt else {
            logChange("answer click ignored: the cards just moved", tabID: nil)
            return false
        }
        return true
    }

    /// The panel came on screen: lock the answer buttons for a moment (see `answersUnlockAt`).
    func panelAppeared() {
        lockAnswers()
    }

    /// Cards came on screen in a plugin's page area (the page was shown with approvals already
    /// waiting): the same lock as the panel's.
    func pageCardsAppeared() {
        lockAnswers()
    }

    private func lockAnswers() {
        answersUnlockAt = now().addingTimeInterval(Self.answerLockout)
    }

    /// After any change of the list: lock the answer buttons when the set or order of visible
    /// cards changed (added, removed, moved; not a text updated in place), then tell the
    /// notifier (`onChange`).
    private func listDidChange() {
        // The lock follows agent cards only, on purpose: site cards sit below every answer card,
        // so a page notifying in a loop can't keep Allow / Deny locked.
        let ids = inbox.visible.map(\.id)
        if ids != lastVisibleIDs {
            lastVisibleIDs = ids
            lockAnswers()
        }
        onChange()
    }

    /// After an "Allow on <site>": other waiting requests that the rules now let through go
    /// ahead (`.auto`). Each is asked at this moment; the always-ask cases never pass.
    private func releaseApprovalsThatNowPass() {
        for (id, waiting) in waitingApprovals where waiting.pending.passesNow() {
            finishApproval(id, .auto)
        }
    }

    /// The Space is being deleted: its waiting approvals (also those without a tab) are denied.
    func spaceDeleted(_ spaceID: UUID) {
        for (id, waiting) in waitingApprovals where waiting.pending.spaceID == spaceID {
            finishApproval(id, .denied)
        }
    }

    /// The app is quitting: every waiting approval is denied.
    func denyAllApprovals() {
        for id in waitingApprovals.keys {
            finishApproval(id, .denied)
        }
    }

    /// Answers a waiting approval and takes its entry away. Exactly once: the waiting record is
    /// taken out first, so any later call for the same id (a late answer, the timer, a tab
    /// closing) finds nothing and does nothing. Resuming a continuation twice would crash.
    private func finishApproval(_ id: UUID, _ outcome: AgentApprovals.Outcome) {
        guard let waiting = waitingApprovals.removeValue(forKey: id) else { return }
        waiting.timer?.cancel()
        waiting.pending.request.cancellation?.forget(id)
        if inbox.remove(id) != nil { listDidChange() }
        logChange("approval \(outcome.logValue)", tabID: waiting.pending.request.tabID)
        waiting.continuation.resume(returning: outcome)
    }

    /// Ends the request as `.timedOut` at its deadline. "Show Tab" moves the deadline, so the
    /// deadline is read again after every wake-up. The task holds the inbox strongly on purpose:
    /// a waiting request must always get its answer, so the inbox lives at least that long.
    private func startApprovalTimer(_ id: UUID) {
        waitingApprovals[id]?.timer = Task { @MainActor in
            while let deadline = self.waitingApprovals[id]?.deadline, ContinuousClock.now < deadline {
                do {
                    try await Task.sleep(until: deadline, clock: .continuous)
                } catch {
                    return   // cancelled: answered some other way
                }
            }
            self.finishApproval(id, .timedOut)
        }
    }

    /// Singularity active: the panel opens by itself, without the keyboard, and no notification
    /// (the owner is here). In the background, or when the panel could not open: a notification
    /// and a Dock bounce. A plugin's approval while that plugin's page is on screen: neither; its
    /// page area draws it as a card (`PluginPageCards`), and it is in the list and counts as any.
    private func announceApproval(_ entry: InboxEntry) {
        if shownInPage(pluginID: entry.pluginID, topicID: entry.topicID) { return }
        if appIsActive() {
            showPanel(takingFocus: false)
            if isPanelShown { return }
        }
        onArrival(entry)
        requestAttention()
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        let parts = duration.components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }

    // MARK: Claude Code's questions and permission requests (held hook calls)

    /// A hook call from `singularity-hook`, relayed by the hook socket. Decides at once, or holds
    /// it as an entry until the owner answers. Every call gets exactly one reply on `connection`:
    /// First the acknowledgement byte, written here on the main actor: the helper waits for it a
    /// few seconds, so a stuck app costs Claude Code seconds, not the hook's hour. Then:
    /// - a tab we don't know, a helper that does not run inside that tab's shell (see
    ///   `comesFromTheTab`), a hook that isn't ours, or the AskUserQuestion permission stage
    ///   (its dialog is the question itself): "no decision" at once;
    /// - Stop: "no decision" at once (it never waits), and its text becomes the done entry's;
    /// - a question or permission request while the owner looks at that terminal, or with
    ///   `maxHeldPerTab` already held for the tab: "no decision" at once, so Claude Code shows its
    ///   own prompt there;
    /// - otherwise held: answered in the inbox, or handed back to the terminal ("no decision") by
    ///   any of the ways listed at `finishHeld`.
    func hookArrived(tabID: UUID, hookInput: Data, connection: any HookReplying) {
        connection.acknowledge()
        guard let spaceID = state?.spaces.first(where: { $0.tab(tabID) != nil })?.id else {
            connection.reply(ClaudeHook.noDecision)
            return
        }
        guard comesFromTheTab(tabID, connection: connection) else {
            logChange("hook from outside the tab's shell: no decision", tabID: tabID)
            connection.reply(ClaudeHook.noDecision)
            return
        }
        switch ClaudeHook.parse(hookInput) {
        case .ignored:
            connection.reply(ClaudeHook.noDecision)
        case .stop(let lastMessage):
            connection.reply(ClaudeHook.noDecision)
            turnEnded(tabID: tabID, lastMessage: lastMessage)
        case .question(let questions, let toolInput):
            hold(.question(questions), toolInput: toolInput, tabID: tabID, spaceID: spaceID, connection: connection)
        case .permission(let tool, let input, let isComplete):
            hold(.permission(tool: tool, input: input, isComplete: isComplete), toolInput: nil, tabID: tabID,
                 spaceID: spaceID, connection: connection)
        }
    }

    /// The owner's answer to a held question: cleaned question text → cleaned labels, as the card
    /// shows them. `ClaudeHook.answerReply` maps them back to Claude Code's original strings; when
    /// nothing matches it gives "no decision", and the question goes back to the terminal.
    /// Returns false when the question is no longer held (already answered, handed back): nothing
    /// is sent then. Whichever answers first (the inbox card or the Assistant's approved answer) wins.
    @discardableResult
    func answerQuestion(_ id: UUID, answers: [String: [String]]) -> Bool {
        guard let toolInput = heldRequests[id]?.toolInput else { return false }
        finishHeld(id, reply: ClaudeHook.answerReply(toolInput: toolInput, answers: answers), why: "question answered")
        return true
    }

    /// The question Claude Code holds for this tab's terminal (the oldest, when there are several),
    /// as its card shows it: the entry's id (for `answerQuestion`) and the cleaned questions. Nil
    /// when none is held.
    func heldQuestion(forTab tabID: UUID) -> (entryID: UUID, questions: [InboxQuestion])? {
        let held = inbox.entries
            .filter { $0.tabID == tabID && heldRequests[$0.id]?.toolInput != nil }
            .min { $0.arrived < $1.arrived }
        guard let held, case .question(let questions) = held.kind else { return nil }
        return (held.id, questions)
    }

    /// Whether this tab's terminal waits for the owner's answer to a permission request: one held
    /// here, or the board saying so (the agent's status record, also without the inbox hook).
    func waitsOnPermission(tabID: UUID) -> Bool {
        let held = inbox.entries.contains { entry in
            guard entry.tabID == tabID, heldRequests[entry.id] != nil, case .permission = entry.kind else { return false }
            return true
        }
        if held { return true }
        guard let row = board.row(tabID) else { return false }
        return row.state == .waiting && row.reason == .permission
    }

    /// Allow (this once) or Deny for a held permission request. Allow is refused (nothing
    /// happens, the request keeps waiting) for a request whose input could not be shown in full:
    /// the owner must never approve what they can't see. The card offers only Deny then; this
    /// holds the rule for any other caller too.
    func decidePermission(_ id: UUID, allow: Bool) {
        guard heldRequests[id] != nil,
              case .permission(_, _, let isComplete) = inbox.entries.first(where: { $0.id == id })?.kind else { return }
        if allow, !isComplete {
            logChange("allow refused: the request was too long to show in full", tabID: heldRequests[id]?.tabID)
            return
        }
        finishHeld(id, reply: ClaudeHook.permissionReply(allow: allow), why: allow ? "permission allowed" : "permission denied")
    }

    /// The app is quitting: every held request goes back to its terminal. (Were this missed,
    /// the helper would still get an empty reply when the app's end closes the connection.)
    func handBackAllHeld() {
        for id in Array(heldRequests.keys) {
            finishHeld(id, reply: ClaudeHook.noDecision, why: "app quitting")
        }
    }

    /// SINGULARITY_TAB is inherited by everything started in the tab, including a tmux or screen
    /// server that later serves panes in Terminal.app; Claude Code there must not send its
    /// questions here. So the helper must run inside this tab's shell: a descendant of its
    /// process. Peer or shell unknown: "no". A tmux or screen server (or any multiplexer that
    /// daemonises) is not a descendant in either terminal mode, built-in or herdr-core, even
    /// when it was started in this tab: Claude Code running inside one gets "no decision" and
    /// shows its own prompt (no level 2; level 1 only as far as the multiplexer passes OSC on).
    private func comesFromTheTab(_ tabID: UUID, connection: any HookReplying) -> Bool {
        guard let peer = connection.peerPID,
              let shell = tabShellPID?(tabID) ?? state?.terminals.existingSession(tabID)?.shellPID else { return false }
        return ProcessInspector.isDescendant(peer, of: shell)
    }

    private func hold(_ kind: InboxKind, toolInput: String?, tabID: UUID, spaceID: UUID, connection: any HookReplying) {
        guard heldRequests.values.filter({ $0.tabID == tabID }).count < Self.maxHeldPerTab else {
            logChange("already \(Self.maxHeldPerTab) held for the tab: no decision", tabID: tabID)
            connection.reply(ClaudeHook.noDecision)
            return
        }
        let program = state?.terminals.existingSession(tabID)?.foregroundProgram
        let tab = facts(tabID: tabID, spaceID: spaceID, foregroundProgram: program)
        let agent = InboxRules.agentName(statusApp: "claude-code", foregroundProgram: program)
        guard let entry = inbox.hold(kind, tab: tab, agent: agent, now: now()) else {
            // The owner is looking at the terminal: its own prompt appears there at once.
            connection.reply(ClaudeHook.noDecision)
            return
        }
        heldRequests[entry.id] = HeldRequest(connection: connection, tabID: tabID, toolInput: toolInput)
        startHoldTimer(entry.id)
        // Set after the record exists: if the helper is already gone, this calls back at once.
        let id = entry.id
        connection.onClosedByPeer = { [weak self] in
            Task { @MainActor in self?.finishHeld(id, reply: nil, why: "hook went away") }
        }
        logChange(toolInput == nil ? "permission held" : "question held", tabID: tabID)
        listDidChange()
        onArrival(entry)
    }

    /// Stop: the agent's turn ended. Its last message becomes the done entry's text; held
    /// requests of the tab can no longer be answered and go back ("no decision").
    private func turnEnded(tabID: UUID, lastMessage: String?) {
        var updated = inbox
        var released: [InboxEntry]
        if let lastMessage {
            updated.noteLastMessage(lastMessage, tabID: tabID)
            released = updated.takeReleased()
        } else {
            // No text: leave the done entry's text alone, release the held requests all the same.
            released = updated.entries.filter { $0.tabID == tabID && $0.isHeld }
            for entry in released { updated.remove(entry.id) }
        }
        if store(updated) {
            logChange("stop", tabID: tabID)
            listDidChange()
        }
        releaseHeld(released)
    }

    /// The hold limit: hand the request back to the terminal and keep a plain waiting entry.
    private func startHoldTimer(_ id: UUID) {
        let limit = holdLimit
        heldRequests[id]?.timer = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: limit)
            } catch {
                return   // cancelled: ended some other way
            }
            guard let self, self.heldRequests[id] != nil else { return }
            // Reply first: `demote` gives the entry a new id, which no connection belongs to.
            self.finishHeld(id, reply: ClaudeHook.noDecision, why: "hold limit", removeEntry: false)
            self.inbox.demote(id)
            self.listDidChange()
        }
    }

    /// The one place a held request ends. Its record is taken out first, so whatever comes later
    /// for the same id finds nothing and does nothing: one reply per request, as for approvals.
    /// Ends: answered (`answerQuestion`), decided (`decidePermission`), handed back by the owner
    /// going to the terminal, the tab closing (also when its Space is deleted), the tab's status
    /// or a Stop releasing it, dismissal (`releaseHeld`), the hold limit, the app quitting
    /// (`handBackAllHeld`), and the helper going away (`reply` nil: nobody to answer).
    /// - Parameter removeEntry: false when the caller has already removed or will replace it.
    private func finishHeld(_ id: UUID, reply: Data?, why: String, removeEntry: Bool = true) {
        guard let held = heldRequests.removeValue(forKey: id) else { return }
        held.timer?.cancel()
        held.connection.onClosedByPeer = nil
        let removed = removeEntry ? inbox.remove(id) : nil
        if removed != nil { listDidChange() }
        logChange(why, tabID: held.tabID)
        if let reply { held.connection.reply(reply) }
        // An approval asked about this held request (the Assistant answering the question) can no
        // longer succeed: it ends `.cancelled`, and its caller says the question was answered.
        for (approvalID, waiting) in waitingApprovals where waiting.pending.request.heldEntryID == id {
            finishApproval(approvalID, .cancelled)
        }
    }

    /// Tests only: replaces the whole list (built with Core's `Inbox` methods) without announcing
    /// anything.
    func replaceInboxForTesting(_ inbox: Inbox) {
        self.inbox = inbox
    }

    // MARK: Helpers

    /// Entries that left the inbox while an agent (or a page) still waits for an answer: held hook
    /// requests and browser approvals. An approval that left without an answer (tab closed,
    /// dismissed) is denied; a held request goes back to the terminal ("no decision").
    private func releaseHeld(_ entries: [InboxEntry]) {
        for entry in entries {
            if Self.isApproval(entry) {
                finishApproval(entry.id, .denied)
            } else if entry.isHeld {
                finishHeld(entry.id, reply: ClaudeHook.noDecision, why: "handed back to the terminal")
            }
        }
    }

    /// Stores `updated` when it differs (bookkeeping included). Returns whether what the owner
    /// can see changed: the entries or the working tabs.
    private func store(_ updated: Inbox) -> Bool {
        guard updated != inbox else { return false }
        let listChanged = updated.entries != inbox.entries || updated.workingTabs != inbox.workingTabs
        inbox = updated
        return listChanged
    }

    private func logChange(_ what: String, tabID: UUID?) {
        terminalLog.notice("inbox: \(what, privacy: .public), tab \(tabID?.uuidString ?? "-", privacy: .public): \(self.inbox.count) entries, \(self.inbox.workingCount) more working")
    }

    private static func isApproval(_ entry: InboxEntry) -> Bool {
        if case .approval = entry.kind { true } else { false }
    }

    private static func name(of signal: TerminalSignal) -> String {
        switch signal {
        case .status(let records): "status \(InboxRules.summarise(records)?.state.rawValue ?? "none")"
        case .notification: "notification"
        case .bell: "bell"
        case .programExited: "program exited"
        }
    }
}
