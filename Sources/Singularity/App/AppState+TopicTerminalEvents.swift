import Foundation
import os
import SingularityCore

private let topicTerminalLog = Logger(subsystem: "dev.roosa.Singularity", category: "topic-terminals")

/// A topic's terminal finished or needs the owner: its topic agent is told with a `terminal` topic
/// event (spec `docs/superpowers/specs/2026-12-10-topic-terminal-events-design.md`). The change is
/// read off `TerminalBoard` (the inbox's signals), held until it was quiet for 30 s and capped per
/// topic (`TopicTerminalEventGate`), and sent only while the topic may run between the owner's
/// messages. Nothing is saved; the log gets counts, never terminal text.
extension AppState {
    /// The open topic whose agent hears this terminal: the tab is in the topic's scope
    /// (`topicTabIDs`) and the topic may run between messages. Nil otherwise.
    func topicHearing(tabID: UUID) -> UUID? {
        guard let space = spaces.first(where: { $0.tabs.contains { $0.id == tabID } }) else { return nil }
        for topic in TopicRules.topics(in: space, threads: threads.threads) {
            guard topicTabIDs(topic.id, spaceID: space.id)?.contains(tabID) == true else { continue }
            return mayRunBetweenMessages(topic) ? topic.id : nil
        }
        return nil
    }

    /// The inbox's board row of a terminal changed (`InboxCenter.onBoardChange`). Working again, the
    /// row gone, or the owner looking at the terminal right now (the inbox's own "looked at":
    /// app active, window key, tab on screen) withdraws a waiting change and offers none; a move
    /// into done or "needs you" in a heard terminal is offered to the gate. Any other change (idle,
    /// say) leaves a waiting one alone.
    func terminalBoardChanged(tabID: UUID, before: TerminalBoard.Row?, after: TerminalBoard.Row?) {
        let lookedAt = InboxRules.isLookedAt(appIsActive: inbox.appIsActive(), windowIsKey: inbox.windowIsKey(),
                                             tabIsOnScreen: isTabOnScreen(tabID))
        if after == nil || after?.state == .working || lookedAt {
            topicTerminalGate.withdraw(tabID: tabID)
            scheduleTopicTerminalCheck()
            return
        }
        guard let state = TopicTerminalEvents.state(before: before, after: after),
              let topic = topicHearing(tabID: tabID) else { return }
        topicTerminalGate.offer(topic: topic, tabID: tabID, state: state, now: threads.now())
        scheduleTopicTerminalCheck()
    }

    /// The owner went to this terminal (`InboxCenter.onWentToTerminal`: selected it, its split or
    /// Space, clicked or typed in it): a change waiting for its agent is withdrawn, they saw it.
    /// Called on every keystroke in a terminal, so nothing is rescheduled unless one was waiting.
    func wentToTopicTerminal(_ tabID: UUID) {
        if topicTerminalGate.withdraw(tabID: tabID) { scheduleTopicTerminalCheck() }
    }

    /// Sends the changes that were quiet long enough, each only if the same topic still hears the
    /// terminal now (the tab may have moved, the topic closed or the switch gone off meanwhile).
    func checkTopicTerminalEvents() {
        let (due, dropped) = topicTerminalGate.due(now: threads.now())
        if dropped > 0 {
            topicTerminalLog.notice("terminal events over the hourly cap: \(dropped, privacy: .public) dropped")
        }
        for item in due where topicHearing(tabID: item.tabID) == item.topic {
            plugins.sendTopicEvent(.terminal, topic: item.topic, lastLook: topicRefreshGate.lastLook(item.topic),
                                   terminal: TopicTerminalNote(tabID: item.tabID.uuidString.lowercased(), state: item.state))
        }
        scheduleTopicTerminalCheck()
    }

    /// One check a little after the gate's next deadline, replacing any earlier one; none while
    /// nothing waits. Tests call `checkTopicTerminalEvents` by hand instead.
    func scheduleTopicTerminalCheck() {
        topicTerminalCheck?.cancel()
        topicTerminalCheck = nil
        guard let deadline = topicTerminalGate.nextDeadline else { return }
        let wait = max(0, deadline.timeIntervalSince(threads.now())) + 0.2
        topicTerminalCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.checkTopicTerminalEvents()
        }
    }

    /// The open topic whose scope holds this tab, whether or not its agent may run between messages.
    func topicOwning(tabID: UUID) -> UUID? {
        guard let space = spaces.first(where: { $0.tabs.contains { $0.id == tabID } }) else { return nil }
        return TopicRules.topics(in: space, threads: threads.threads).first {
            topicTabIDs($0.id, spaceID: space.id)?.contains(tabID) == true
        }?.id
    }

    /// Whether an inbox entry is still announced (banner, Dock badge): a terminal's "done" that a
    /// topic agent hears is not (`TopicTerminalEvents.announces`), and while a Today day runs
    /// other work's "done" and level-1 "waiting" are held (`TodayRules.announces`). Pure: it
    /// records nothing, so the Dock-count pass can call it as often as it likes.
    func inboxEntryAnnounces(_ entry: InboxEntry) -> Bool {
        var heard = false
        if case .done = entry.kind {
            heard = entry.tabID.map { topicHearing(tabID: $0) != nil } ?? false
        }
        guard TopicTerminalEvents.announces(entry.kind, heardByTopicAgent: heard) else { return false }
        guard let day = today else { return true }
        var currentTopic: UUID?
        if let current = day.current, day.items.indices.contains(current),
           case .topic(let id) = day.items[current].kind { currentTopic = id }
        // Only a held kind needs the topic lookup.
        var entryTopic: UUID?
        switch entry.kind {
        case .done, .waiting: entryTopic = entry.tabID.flatMap { topicOwning(tabID: $0) }
        default: break
        }
        return TodayRules.announces(entry.kind, entryTopic: entryTopic, currentTopic: currentTopic, dayRunning: true)
    }

    /// Remember a banner the day held back, once, so the day's end can post it. Called only where
    /// an entry arrives (not in the Dock-count pass).
    func holdForToday(_ entry: InboxEntry) {
        guard var day = today, !day.heldEntryIDs.contains(entry.id) else { return }
        // A "done" its topic agent hears is not held, it is told to the agent.
        if case .done = entry.kind, let tab = entry.tabID, topicHearing(tabID: tab) != nil { return }
        day.heldEntryIDs.append(entry.id)
        today = day
    }
}
