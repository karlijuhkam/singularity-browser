import Foundation

/// The inbox: a list of things waiting for the owner, and every rule about what a terminal signal,
/// a held hook request or a browser approval does to it. Pure value type; the app owns one.
///
/// Kinds of entry:
/// - level 1 (`.waiting`, `.done`): learned from the terminal (status records, bells, notifications).
///   At most one per tab.
/// - level 2 (`.question`, `.permission`): a Claude Code hook request the app is holding open
///   ("held"). Several per tab are possible. While a tab has one, its level-1 entry is hidden.
/// - `.approval`: a browser approval. Leaves by answer, timeout or tab close only.
/// - `.site`: a favorite's web notification. One per favorite; after every agent entry, newest
///   first; counted in the tray and the panel only (not in `visible`).
public struct Inbox: Equatable, Sendable {
    public private(set) var entries: [InboxEntry] = []      // storage order = arrival
    public private(set) var workingTabs: Set<UUID> = []

    // Private bookkeeping.
    private var speaksStatus: Set<UUID> = []                // tabs that have sent a status record
    private var lastMessages: [UUID: String] = [:]          // Stop-hook texts (cleaned), by tab
    private var released: [InboxEntry] = []                 // held entries removed by apply/noteLastMessage

    public init() {}

    public enum Change: Equatable, Sendable {
        case none
        case added(InboxEntry)      // notify-worthy
        case changed                // list differs, nothing new to announce
    }

    // MARK: Reading

    /// Approvals, then held, then waiting, then done, oldest first in each group; then site
    /// entries, newest first (a new notice moves its entry up).
    public var ordered: [InboxEntry] {
        func rank(_ e: InboxEntry) -> Int {
            switch e.kind {
            case .approval: 0
            case .question, .permission: 1
            case .waiting: 2
            case .done: 3
            case .site: 4
            }
        }
        // The storage index breaks ties, so equal times keep arrival order (reversed for site
        // entries, which `noteSite` moves to the end of storage when they change).
        return entries.enumerated()
            .sorted { a, b in
                let (ra, rb) = (rank(a.element), rank(b.element))
                if ra != rb { return ra < rb }
                let newestFirst = ra == 4
                if a.element.arrived != b.element.arrived {
                    return newestFirst ? a.element.arrived > b.element.arrived : a.element.arrived < b.element.arrived
                }
                return newestFirst ? a.offset > b.offset : a.offset < b.offset
            }
            .map(\.element)
    }

    /// The agent entries the owner sees: `ordered` minus level-1 entries of tabs that have a held
    /// entry, and minus site entries (they count in the tray and the panel only: not in "needs
    /// you", the sidebar marks, the home, the overview or the Dock).
    public var visible: [InboxEntry] {
        let heldTabs = Set(entries.filter(\.isHeld).compactMap(\.tabID))
        return ordered.filter { entry in
            if Inbox.isSite(entry) { return false }
            guard Inbox.isLevelOne(entry), let tabID = entry.tabID else { return true }
            return !heldTabs.contains(tabID)
        }
    }

    /// Favorites' site entries, newest first.
    public var siteEntries: [InboxEntry] { ordered.filter(Inbox.isSite) }

    /// What the inbox panel lists: the agent entries, then the site entries.
    public var panelEntries: [InboxEntry] { visible + siteEntries }

    /// The tray button's number: everything in the panel.
    public var count: Int { panelEntries.count }

    /// What a Space circle in the rail counts: the Space's visible entries that need the owner to
    /// react (questions, permissions, approvals, waiting agents). "Done" entries are left out: they
    /// stay in the inbox and on their tab's row, but don't call the owner to the Space.
    public func needsYouCount(spaceID: UUID) -> Int {
        visible.filter { entry in
            if case .done = entry.kind { return false }
            return entry.spaceID == spaceID
        }.count
    }

    /// Working tabs that no visible entry already speaks for.
    public var workingCount: Int {
        workingTabs.subtracting(Set(visible.compactMap(\.tabID))).count
    }

    // MARK: Level 1

    public mutating func apply(_ signal: TerminalSignal, tab: TabFacts, agent: String, now: Date) -> Change {
        switch signal {
        case .status(let records):
            return applyStatus(records, tab: tab, agent: agent, now: now)

        case .notification(let title, let body):
            if speaksStatus.contains(tab.tabID) { return .none }
            // Entry messages share one limit; the shorter macOS notification body is the caller's job.
            let bodyText = InboxText.clean(body, limit: InboxText.messageLimit)
            let titleText = InboxText.clean(title, limit: InboxText.messageLimit)
            let message = !bodyText.isEmpty ? bodyText : (!titleText.isEmpty ? titleText : nil)
            return raise(.waiting(.attention), message: message, tab: tab, agent: agent, now: now)

        case .bell:
            if speaksStatus.contains(tab.tabID) || tab.foregroundProgram == nil { return .none }
            // A bell carries no text: a second one must not announce again or wipe a message.
            if let i = levelOneIndex(of: tab.tabID), entries[i].kind == .waiting(.attention) { return .none }
            return raise(.waiting(.attention), message: nil, tab: tab, agent: agent, now: now)

        case .programExited:
            let before = (entries, workingTabs)
            workingTabs.remove(tab.tabID)
            speaksStatus.remove(tab.tabID)
            lastMessages[tab.tabID] = nil
            removeLevelOne(of: tab.tabID)
            release(tab.tabID) { _ in true }
            return (entries, workingTabs) != before ? .changed : .none
        }
    }

    private mutating func applyStatus(_ records: [StatusRecord], tab: TabFacts, agent: String, now: Date) -> Change {
        let before = (entries, workingTabs)
        let id = tab.tabID
        if !records.isEmpty { speaksStatus.insert(id) }

        guard let summary = InboxRules.summarise(records), summary.state != .idle else {
            // Idle or no records: the agent is not doing anything any more.
            workingTabs.remove(id)
            removeLevelOne(of: id)
            release(id) { _ in true }
            return (entries, workingTabs) != before ? .changed : .none
        }

        let message = InboxText.clean(summary.message ?? "", limit: InboxText.messageLimit)
        switch summary.state {
        case .working:
            workingTabs.insert(id)
            lastMessages[id] = nil
            removeLevelOne(of: id)
            // The owner may have answered a permission dialog in the terminal without the held hook
            // being told, so release held permissions. A held question stays: the status is
            // `working` while a question hook is held.
            release(id) { if case .permission = $0.kind { true } else { false } }
            return (entries, workingTabs) != before ? .changed : .none

        case .done:
            workingTabs.remove(id)
            release(id) { _ in true }
            // The Stop hook's text is the real last message; the status text is a short summary.
            let text = lastMessages[id] ?? (message.isEmpty ? nil : message)
            return raise(.done, message: text, tab: tab, agent: agent, now: now)

        case .blocked, .error:
            workingTabs.remove(id)
            let kind: InboxKind = summary.state == .error ? .waiting(.error) : .waiting(summary.kind ?? .attention)
            return raise(kind, message: message.isEmpty ? nil : message, tab: tab, agent: agent, now: now)

        case .idle:
            return .none   // handled above
        }
    }

    /// Creates or updates the tab's level-1 entry.
    /// - Same state as the existing entry: updated in place (keeps `arrived`), `.changed`.
    /// - Tab looked at: no new entry; a stale entry in another state is dropped.
    private mutating func raise(_ kind: InboxKind, message: String?, tab: TabFacts, agent: String, now: Date) -> Change {
        let existing = levelOneIndex(of: tab.tabID)
        if let i = existing, entries[i].kind == kind {
            entries[i].message = message
            entries[i].agent = agent
            return .changed
        }
        if let i = existing { entries.remove(at: i) }
        if tab.isLookedAt { return existing == nil ? .none : .changed }
        let entry = InboxEntry(kind: kind, spaceID: tab.spaceID, tabID: tab.tabID, agent: agent,
                               message: message, arrived: now)
        entries.append(entry)
        return .added(entry)
    }

    /// The Stop hook: the agent's turn ended. Its text wins over the status record's short summary,
    /// whichever arrives first. Held requests of the tab can no longer be answered: released.
    public mutating func noteLastMessage(_ text: String, tabID: UUID) {
        let cleaned = InboxText.clean(text, limit: InboxText.messageLimit)
        lastMessages[tabID] = cleaned
        if let i = entries.firstIndex(where: { $0.tabID == tabID && $0.kind == .done }) {
            entries[i].message = cleaned.isEmpty ? nil : cleaned
        }
        release(tabID) { _ in true }
    }

    /// Held entries that `apply` / `noteLastMessage` removed since the last call. The caller replies
    /// "no decision" to each of them. Each is returned once.
    public mutating func takeReleased() -> [InboxEntry] {
        defer { released = [] }
        return released
    }

    // MARK: Level 2

    /// Returns nil (the caller replies "no decision") when the owner is looking at the tab.
    public mutating func hold(_ kind: InboxKind, tab: TabFacts, agent: String, now: Date) -> InboxEntry? {
        guard !tab.isLookedAt else { return nil }
        let entry = InboxEntry(kind: kind, spaceID: tab.spaceID, tabID: tab.tabID, agent: agent,
                               message: nil, arrived: now)
        entries.append(entry)
        return entry
    }

    /// Hold limit reached: the held entry becomes a level-1 waiting entry (same reason, same `arrived`).
    public mutating func demote(_ id: UUID) {
        guard let i = entries.firstIndex(where: { $0.id == id }), entries[i].isHeld,
              let tabID = entries[i].tabID else { return }
        let old = entries[i]
        let reason: InboxWaitingReason
        if case .question = old.kind { reason = .question } else { reason = .permission }
        let demoted = InboxEntry(kind: .waiting(reason), spaceID: old.spaceID, tabID: tabID,
                                 agent: old.agent, message: old.message, arrived: old.arrived)
        entries[i] = demoted
        // One level-1 entry per tab: an older one gives way.
        if let other = levelOneIndex(of: tabID, excluding: demoted.id) { entries.remove(at: other) }
    }

    // MARK: Approvals

    /// - Parameters:
    ///   - id: the entry's id, chosen by the caller (the app names it before the entry exists, so a
    ///     call cancelled at any moment can withdraw it).
    ///   - pluginID: the plugin whose own connection asked; nil for an outside agent or a page.
    ///   - topicID: the topic whose agent asked (that plugin's program for a topic); nil otherwise.
    public mutating func addApproval(_ approval: InboxApproval, id: UUID = UUID(), spaceID: UUID, tabID: UUID?,
                                     deadline: Date, now: Date, pluginID: String? = nil,
                                     topicID: UUID? = nil) -> InboxEntry {
        let entry = InboxEntry(id: id, kind: .approval(approval), spaceID: spaceID, tabID: tabID,
                               agent: approval.actor, message: nil, arrived: now, deadline: deadline, pluginID: pluginID,
                               topicID: topicID)
        entries.append(entry)
        return entry
    }

    public mutating func setDeadline(_ id: UUID, _ deadline: Date) {
        if let i = entries.firstIndex(where: { $0.id == id }) { entries[i].deadline = deadline }
    }

    // MARK: Site entries

    /// A favorite's page raised a web notification.
    /// - Favorite looked at: nothing (no entry, no number), `.none`.
    /// - Its entry has the same non-empty tag: title, body and page id replaced, no count, `.changed`.
    /// - Its entry otherwise: text replaced, count + 1, `arrived` = now, moved to the top of the
    ///   site entries, `.added` (same id).
    /// - No entry yet: a new one with count 1, `.added`.
    ///
    /// `counting`: the app writes a burst of notices as one (`InboxCenter.siteNotice`, at most one
    /// write per 250 ms per favorite) and says how many of them counted; the latest notice's text
    /// wins. 0 means every one of them only replaced the entry's tagged text. Nil: this notice
    /// alone, and its tag decides.
    public mutating func noteSite(_ notice: FavoriteNotice, siteName: String, tab: TabFacts, now: Date,
                                  counting: Int? = nil) -> Change {
        guard !tab.isLookedAt else { return .none }
        guard let i = entries.firstIndex(where: { $0.tabID == tab.tabID && Inbox.isSite($0) }),
              case .site(var shown) = entries[i].kind else {
            let entry = InboxEntry(kind: .site(SiteNotice(title: notice.title, body: notice.body,
                                                          count: max(counting ?? 1, 1),
                                                          tag: notice.tag, pageID: notice.pageID)),
                                   spaceID: tab.spaceID, tabID: tab.tabID, agent: siteName, message: nil, arrived: now)
            entries.append(entry)
            return .added(entry)
        }
        let replacesText = counting.map { $0 == 0 } ?? (notice.tag != nil && notice.tag == shown.tag)
        if replacesText {
            shown.title = notice.title
            shown.body = notice.body
            shown.pageID = notice.pageID   // onclick fires for the notice the entry shows
            entries[i].kind = .site(shown)
            return .changed
        }
        var updated = entries.remove(at: i)
        updated.kind = .site(SiteNotice(title: notice.title, body: notice.body, count: shown.count + (counting ?? 1),
                                        tag: notice.tag, pageID: notice.pageID))
        updated.arrived = now
        updated.agent = siteName
        entries.append(updated)
        return .added(updated)
    }

    /// Removes the favorite's site entry (it stopped being a favorite, or the owner went there).
    public mutating func removeSite(tabID: UUID) {
        entries.removeAll { $0.tabID == tabID && Inbox.isSite($0) }
    }

    // MARK: Leaving

    /// Removes one entry (answered, dismissed, timed out, connection dropped).
    @discardableResult
    public mutating func remove(_ id: UUID) -> InboxEntry? {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return nil }
        return entries.remove(at: i)
    }

    /// The owner went to the tab: removes its level-1, held and site entries (never approvals).
    /// Returns the removed held entries so the caller can reply "no decision" to each.
    public mutating func wentToTerminal(_ tabID: UUID) -> [InboxEntry] {
        let held = entries.filter { $0.tabID == tabID && $0.isHeld }
        entries.removeAll { $0.tabID == tabID && ($0.isHeld || Inbox.isLevelOne($0) || Inbox.isSite($0)) }
        return held
    }

    /// Tab closed: like `wentToTerminal`, plus approvals for that tab and all bookkeeping.
    /// Returns the removed held and approval entries (site entries just go).
    public mutating func tabClosed(_ tabID: UUID) -> [InboxEntry] {
        let gone = entries.filter { $0.tabID == tabID && ($0.isHeld || Inbox.isApproval($0)) }
        entries.removeAll { $0.tabID == tabID }
        workingTabs.remove(tabID)
        speaksStatus.remove(tabID)
        lastMessages[tabID] = nil
        return gone
    }

    // MARK: Helpers

    private static func isLevelOne(_ e: InboxEntry) -> Bool {
        switch e.kind {
        case .waiting, .done: true
        default: false
        }
    }

    private static func isSite(_ e: InboxEntry) -> Bool {
        if case .site = e.kind { true } else { false }
    }

    private static func isApproval(_ e: InboxEntry) -> Bool {
        if case .approval = e.kind { true } else { false }
    }

    private func levelOneIndex(of tabID: UUID, excluding: UUID? = nil) -> Int? {
        entries.firstIndex { $0.tabID == tabID && Inbox.isLevelOne($0) && $0.id != excluding }
    }

    private mutating func removeLevelOne(of tabID: UUID) {
        entries.removeAll { $0.tabID == tabID && Inbox.isLevelOne($0) }
    }

    /// Removes the tab's matching held entries and queues them for `takeReleased`.
    private mutating func release(_ tabID: UUID, where matches: (InboxEntry) -> Bool) {
        let gone = entries.filter { $0.tabID == tabID && $0.isHeld && matches($0) }
        guard !gone.isEmpty else { return }
        let ids = Set(gone.map(\.id))
        entries.removeAll { ids.contains($0.id) }
        released.append(contentsOf: gone)
    }
}
