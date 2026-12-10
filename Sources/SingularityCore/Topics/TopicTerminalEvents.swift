import Foundation

/// What a topic's terminal changed to, as the topic agent is told (`PluginWire.topicEvent` with
/// event `terminal`; spec `docs/superpowers/specs/2026-12-10-topic-terminal-events-design.md`).
public enum TopicTerminalState: String, Codable, Sendable {
    case done
    case needsYou = "needs_you"
}

/// The payload of a `terminal` event: which of the topic's tabs, and what it changed to.
public struct TopicTerminalNote: Codable, Equatable, Sendable {
    public var tabID: String
    public var state: TopicTerminalState

    public init(tabID: String, state: TopicTerminalState) {
        self.tabID = tabID
        self.state = state
    }
}

/// The rules for telling a topic's agent that one of its terminals finished or needs the owner.
/// Pure: no clock of its own (the app passes the time in) and nothing saved.
public enum TopicTerminalEvents {
    /// Seconds a state must stay put after the latest change before the agent hears of it.
    public static let quiet: TimeInterval = 30
    /// Most events one topic's agent is sent in any rolling hour; the rest are dropped.
    public static let perHour = 12

    /// What the board row changed to, if that is worth telling: a move *into* done, or a new
    /// "needs you" (a move into waiting, or a change of what it waits for). Staying put, going
    /// idle or working, and a row that vanished are nothing.
    public static func state(before: TerminalBoard.Row?, after: TerminalBoard.Row?) -> TopicTerminalState? {
        guard let after else { return nil }
        switch after.state {
        case .done:
            return before?.state == .done ? nil : .done
        case .waiting:
            if before?.state == .waiting, before?.reason == after.reason { return nil }
            return .needsYou
        case .working, .idle, .unknown:
            return nil
        }
    }

    /// Whether an inbox entry of a terminal should still be announced (banner, Dock) given that the
    /// topic agent hears about it: a "done" the agent is told about stays quiet, since the agent
    /// speaks up itself; everything that needs the owner is always announced.
    public static func announces(_ kind: InboxKind, heardByTopicAgent: Bool) -> Bool {
        if case .done = kind { return !heardByTopicAgent }
        return true
    }
}

/// Holds terminal changes until they have been quiet for `TopicTerminalEvents.quiet` seconds, so a
/// flapping terminal sends once with its last state, and caps what one topic's agent is sent per
/// hour. One entry per tab: a later offer for the tab replaces the earlier and restarts the wait.
public struct TopicTerminalEventGate: Sendable {
    public struct Due: Equatable, Sendable {
        public var topic: UUID
        public var tabID: UUID
        public var state: TopicTerminalState

        public init(topic: UUID, tabID: UUID, state: TopicTerminalState) {
            self.topic = topic
            self.tabID = tabID
            self.state = state
        }
    }

    private struct Pending: Sendable {
        var topic: UUID
        var state: TopicTerminalState
        var deadline: Date
    }

    /// Waiting changes, by tab.
    private var pending: [UUID: Pending] = [:]
    /// When events were sent for each topic, within the last hour.
    private var sent: [UUID: [Date]] = [:]

    public init() {}

    /// The tab changed to `state` at `now`: it is sent once `quiet` seconds pass without another change.
    public mutating func offer(topic: UUID, tabID: UUID, state: TopicTerminalState, now: Date) {
        pending[tabID] = Pending(topic: topic, state: state, deadline: now.addingTimeInterval(TopicTerminalEvents.quiet))
    }

    /// The tab's change no longer matters: its terminal works again, its board row is gone (the tab
    /// closed or its program ended), or the owner went to the tab or is looking at it. Whether one
    /// was waiting.
    @discardableResult
    public mutating func withdraw(tabID: UUID) -> Bool {
        pending.removeValue(forKey: tabID) != nil
    }

    /// The changes that have been quiet long enough, oldest first, removed from the gate. Those over
    /// the topic's hourly cap are removed too and only counted in `dropped`.
    public mutating func due(now: Date) -> (send: [Due], dropped: Int) {
        let ready = pending.filter { $0.value.deadline <= now }.sorted { $0.value.deadline < $1.value.deadline }
        var out: [Due] = []
        var dropped = 0
        for (tabID, item) in ready {
            pending[tabID] = nil
            // Keep only the sends of the last hour.
            let recent = (sent[item.topic] ?? []).filter { now.timeIntervalSince($0) < 3600 }
            if recent.count >= TopicTerminalEvents.perHour {
                sent[item.topic] = recent
                dropped += 1
            } else {
                sent[item.topic] = recent + [now]
                out.append(Due(topic: item.topic, tabID: tabID, state: item.state))
            }
        }
        return (out, dropped)
    }

    /// When the next waiting change is due; nil with none waiting.
    public var nextDeadline: Date? {
        pending.values.map(\.deadline).min()
    }
}
