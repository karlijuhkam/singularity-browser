import Foundation
import Testing
@testable import SingularityCore

@Suite struct TopicMemoryTests {
    let w = UUID()
    let a = UUID(), b = UUID(), c = UUID()

    @Test func backAndForwardLikeABrowser() {
        var m = TopicMemory()
        m.visit(a, window: w); m.visit(b, window: w); m.visit(c, window: w)
        #expect(!m.canGoForward(window: w))
        #expect(m.back(window: w) == b)
        #expect(m.back(window: w) == a)
        #expect(!m.canGoBack(window: w))
        #expect(m.back(window: w) == nil)
        #expect(m.forward(window: w) == b)
        // Visiting after going back drops the forward part.
        m.visit(c, window: w)
        #expect(!m.canGoForward(window: w))
        #expect(m.back(window: w) == b)
    }

    @Test func visitingSameTopicTwiceAddsNothing() {
        var m = TopicMemory()
        m.visit(a, window: w); m.visit(a, window: w)
        #expect(!m.canGoBack(window: w))
        m.visit(b, window: w); m.visit(b, window: w)
        #expect(m.back(window: w) == a)
        #expect(!m.canGoBack(window: w))
    }

    @Test func historyIsCappedAt50() {
        var m = TopicMemory()
        let ids = (0..<60).map { _ in UUID() }
        for id in ids { m.visit(id, window: w) }
        var steps = 0
        var last: UUID?
        while let t = m.back(window: w) { steps += 1; last = t }
        #expect(steps == 49)
        #expect(last == ids[10])
    }

    @Test func historiesAreSeparatePerWindow() {
        var m = TopicMemory()
        let w2 = UUID()
        m.visit(a, window: w); m.visit(b, window: w)
        #expect(!m.canGoBack(window: w2))
        #expect(m.canGoBack(window: w))
    }

    @Test func forgetRemovesFromEveryWindow() {
        var m = TopicMemory()
        let w2 = UUID()
        m.visit(a, window: w); m.visit(b, window: w); m.visit(c, window: w)
        m.visit(b, window: w2); m.visit(a, window: w2)
        m.places[b] = TopicPlace(stageTabID: UUID(), stageOpen: true)
        m.forget(b)
        #expect(m.places[b] == nil)
        #expect(m.back(window: w) == a)
        #expect(m.forward(window: w) == c)
        #expect(!m.canGoBack(window: w2))
        // Forgetting the current topic moves the position to the one before it.
        m.forget(c)
        #expect(!m.canGoForward(window: w))
    }

    @Test func placeKeepsStagePerTopic() {
        var m = TopicMemory()
        let tab = UUID()
        m.places[a] = TopicPlace(stageTabID: tab, stageOpen: true)
        m.places[b] = TopicPlace(stageTabID: nil, stageOpen: false)
        #expect(m.places[a]?.stageTabID == tab)
        #expect(m.places[a]?.stageOpen == true)
        #expect(m.places[b] == TopicPlace(stageTabID: nil, stageOpen: false))
    }

    /// Badges per topic and tab: a count sets, 0 removes that tab only; forgetting the topic drops them.
    @Test func zeroBadgeRemoves() {
        var m = TopicMemory()
        let t1 = UUID(), t2 = UUID()
        m.setBadges([t1: 2, t2: 5], topic: a)
        m.setBadges([t1: 1], topic: b)
        #expect(m.badges[a] == [t1: 2, t2: 5])
        m.setBadges([t1: 0, t2: 7], topic: a)
        #expect(m.badges[a] == [t2: 7])
        #expect(m.badges[b] == [t1: 1])
        m.clearBadge(tab: t2, topic: a)
        #expect(m.badges[a] == nil)
        m.setBadges([t1: 0], topic: c)
        #expect(m.badges[c] == nil)
        m.forget(b)
        #expect(m.badges[b] == nil)
    }
}
