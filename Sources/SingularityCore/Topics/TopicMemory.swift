import Foundation

// Where each topic was left (its stage) and each window's back/forward through topics.
// In memory only; nothing here is written to disk. The draft and scroll position live in the
// agent's live page, not here.

/// A topic's place: which tab is on its stage and whether the stage is open.
public struct TopicPlace: Equatable, Sendable {
    public var stageTabID: UUID?
    public var stageOpen: Bool

    public init(stageTabID: UUID? = nil, stageOpen: Bool = false) {
        self.stageTabID = stageTabID
        self.stageOpen = stageOpen
    }
}

public struct TopicMemory: Sendable {
    public static let historyLimit = 50

    public var places: [UUID: TopicPlace] = [:]

    /// Per topic, per tab: the count of new things its agent set (`topic_update`'s `badges`).
    /// Only counts above 0 are kept. The owner putting the tab on the stage clears it.
    public var badges: [UUID: [UUID: Int]] = [:]

    /// One browser-style history per window: visited topics, oldest first, and the current position.
    private struct History: Sendable {
        var entries: [UUID] = []
        var index = -1
    }
    private var histories: [UUID: History] = [:]

    public init() {}

    public mutating func visit(_ topicID: UUID, window: UUID) {
        var h = histories[window] ?? History()
        if h.index >= 0, h.entries[h.index] == topicID { return }
        // Visiting after going back drops the forward part, like a browser.
        h.entries.removeSubrange((h.index + 1)...)
        h.entries.append(topicID)
        if h.entries.count > Self.historyLimit { h.entries.removeFirst(h.entries.count - Self.historyLimit) }
        h.index = h.entries.count - 1
        histories[window] = h
    }

    /// The window's visited topics, oldest first.
    public func visits(window: UUID) -> [UUID] {
        histories[window]?.entries ?? []
    }

    public func canGoBack(window: UUID) -> Bool {
        (histories[window]?.index ?? -1) > 0
    }

    public func canGoForward(window: UUID) -> Bool {
        guard let h = histories[window] else { return false }
        return h.index < h.entries.count - 1
    }

    public mutating func back(window: UUID) -> UUID? {
        guard canGoBack(window: window) else { return nil }
        histories[window]!.index -= 1
        return histories[window]!.entries[histories[window]!.index]
    }

    public mutating func forward(window: UUID) -> UUID? {
        guard canGoForward(window: window) else { return nil }
        histories[window]!.index += 1
        return histories[window]!.entries[histories[window]!.index]
    }

    /// Sets the topic's badges tab by tab: a count above 0 replaces that tab's, 0 removes it.
    /// Tabs not named keep theirs.
    public mutating func setBadges(_ counts: [UUID: Int], topic: UUID) {
        var topicBadges = badges[topic] ?? [:]
        for (tab, count) in counts { topicBadges[tab] = count > 0 ? count : nil }
        badges[topic] = topicBadges.isEmpty ? nil : topicBadges
    }

    public mutating func clearBadge(tab: UUID, topic: UUID) {
        setBadges([tab: 0], topic: topic)
    }

    /// A closed topic: out of the places, its badges and every window's history.
    public mutating func forget(_ topicID: UUID) {
        places[topicID] = nil
        badges[topicID] = nil
        for (window, h) in histories {
            var kept: [UUID] = []
            var index = -1
            for (i, id) in h.entries.enumerated() where id != topicID {
                // Two neighbours that were split by the forgotten topic become one stop.
                if kept.last == id {
                    if i <= h.index { index = kept.count - 1 }
                    continue
                }
                kept.append(id)
                if i <= h.index { index = kept.count - 1 }
            }
            histories[window] = kept.isEmpty ? nil : History(entries: kept, index: max(index, 0))
        }
    }
}
