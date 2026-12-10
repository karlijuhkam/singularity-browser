import Foundation

/// What the app tells a topic plugin about the owner (`PluginWire.topicEvent`): the owner left a
/// topic (its leave note was written) or came back to it (shown long enough, not too often), or
/// one of the topic's terminals finished or needs the owner (`terminal`, `TopicTerminalEvents`).
public enum TopicEventKind: String, Codable, Sendable {
    case left, entered, terminal
}

/// When a topic's `entered` event is due (plan 3, the on-entry refresh). The app tells the gate
/// which topic the front window's topic view shows (`entered`) and when it stops (`left`); `due`
/// names the shown topic once it has been shown for `dwell` seconds and its last `entered` event is
/// at least `spacing` seconds old (or there was none), at most once per visit: a topic that simply
/// stays shown is not refreshed again. Stepping through topics quickly therefore sends nothing,
/// and coming back within ten minutes sends nothing again. Pure: the clock is passed in.
public struct TopicRefreshGate: Sendable {
    /// Seconds a topic must stay shown before its `entered` event.
    public static let dwell: TimeInterval = 5
    /// Seconds between two `entered` events of one topic.
    public static let spacing: TimeInterval = 600

    /// The topic shown now, since when, and whether this visit already had its event; nil while none is.
    private var shown: (topic: UUID, since: Date, served: Bool)?
    /// When each topic's last `entered` event was given out by `due`.
    private var lastEntered: [UUID: Date] = [:]
    /// When the owner last left each topic.
    private var lastLeft: [UUID: Date] = [:]
    /// `lastLook` as it was when the owner last entered each topic: the look before this visit.
    private var lookAtEntry: [UUID: Date] = [:]

    public init() {}

    /// The topic is shown from `at`. Showing it again while it is shown keeps the first time; any
    /// other topic shown before stops being the one shown (without counting as a leave: the app
    /// calls `left` for that).
    public mutating func entered(_ topic: UUID, at: Date) {
        if shown?.topic == topic { return }
        shown = (topic, at, false)
        lookAtEntry[topic] = lastLeft[topic]
    }

    /// The topic stopped being shown at `at`: its last look.
    public mutating func left(_ topic: UUID, at: Date) {
        if shown?.topic == topic { shown = nil }
        lastLeft[topic] = at
    }

    /// The topic due for an `entered` event now (at most one), recorded as sent. One per visit: a
    /// visit that began within the spacing gets its event once the spacing has passed (if it lasts
    /// that long), and never a second one.
    public mutating func due(now: Date) -> [UUID] {
        guard let current = shown, !current.served, now.timeIntervalSince(current.since) >= Self.dwell else { return [] }
        if let last = lastEntered[current.topic], now.timeIntervalSince(last) < Self.spacing { return [] }
        shown?.served = true
        lastEntered[current.topic] = now
        return [current.topic]
    }

    /// When the owner last left the topic; nil if never.
    public func lastLook(_ topic: UUID) -> Date? {
        lastLeft[topic]
    }

    /// The last look before the owner's latest visit to the topic (what a `left` event carries:
    /// the visit that just ended began after it). nil if never left before that visit, or never entered.
    public func lookBeforeVisit(_ topic: UUID) -> Date? {
        lookAtEntry[topic]
    }

    /// The topic the gate counts as shown now.
    public var shownTopic: UUID? { shown?.topic }
}
