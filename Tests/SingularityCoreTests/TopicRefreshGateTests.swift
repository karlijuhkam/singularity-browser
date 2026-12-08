import Foundation
import Testing
@testable import SingularityCore

/// When the app tells a topic plugin the owner came back (plan 3, Task 2): `TopicRefreshGate`.
@Suite struct TopicRefreshGateTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func refreshNeedsDwellAndSpacing() {
        var gate = TopicRefreshGate()
        let topics = (0..<10).map { _ in UUID() }
        // Stepping through ten topics 0.2 s apart: nothing is due along the way.
        for (index, topic) in topics.enumerated() {
            let at = t0.addingTimeInterval(Double(index) * 0.2)
            if index > 0 { gate.left(topics[index - 1], at: at) }
            gate.entered(topic, at: at)
            #expect(gate.due(now: at).isEmpty)
        }
        let last = topics[9]
        let enteredAt = t0.addingTimeInterval(1.8)
        #expect(gate.due(now: enteredAt.addingTimeInterval(4.9)).isEmpty)
        // Shown 5 s: exactly the last one, once.
        #expect(gate.due(now: enteredAt.addingTimeInterval(5)) == [last])
        #expect(gate.due(now: enteredAt.addingTimeInterval(6)).isEmpty)
        // Left and entered again: at +5 min nothing (spacing).
        gate.left(last, at: enteredAt.addingTimeInterval(60))
        gate.entered(last, at: enteredAt.addingTimeInterval(290))
        #expect(gate.due(now: enteredAt.addingTimeInterval(300)).isEmpty)
        // At +11 min it again.
        #expect(gate.due(now: enteredAt.addingTimeInterval(660)) == [last])
        // Shown on and on, never left: no second event for the same visit.
        #expect(gate.due(now: enteredAt.addingTimeInterval(1300)).isEmpty)
        #expect(gate.due(now: enteredAt.addingTimeInterval(5000)).isEmpty)
        // Nothing while no topic is shown.
        gate.left(last, at: enteredAt.addingTimeInterval(700))
        #expect(gate.due(now: enteredAt.addingTimeInterval(2000)).isEmpty)
    }

    @Test func oneEventPerVisit() {
        var gate = TopicRefreshGate()
        let topic = UUID()
        gate.entered(topic, at: t0)
        #expect(gate.due(now: t0.addingTimeInterval(5)) == [topic])
        // Never left: nothing at +11 min, nor later.
        #expect(gate.due(now: t0.addingTimeInterval(660)).isEmpty)
        #expect(gate.due(now: t0.addingTimeInterval(3600)).isEmpty)
        // Entered again (even with no leave in between from another topic) is a new visit.
        gate.left(topic, at: t0.addingTimeInterval(3601))
        gate.entered(topic, at: t0.addingTimeInterval(3700))
        #expect(gate.due(now: t0.addingTimeInterval(3705)) == [topic])
    }

    @Test func lastLookIsTheLastLeave() {
        var gate = TopicRefreshGate()
        let topic = UUID()
        #expect(gate.lastLook(topic) == nil)
        gate.entered(topic, at: t0)
        #expect(gate.lookBeforeVisit(topic) == nil)
        gate.left(topic, at: t0.addingTimeInterval(10))
        #expect(gate.lastLook(topic) == t0.addingTimeInterval(10))
        gate.entered(topic, at: t0.addingTimeInterval(20))
        gate.left(topic, at: t0.addingTimeInterval(30))
        #expect(gate.lastLook(topic) == t0.addingTimeInterval(30))
        // The visit that ended at +30 began after the look at +10.
        #expect(gate.lookBeforeVisit(topic) == t0.addingTimeInterval(10))
        // Another topic's leave is its own.
        gate.left(UUID(), at: t0.addingTimeInterval(40))
        #expect(gate.lastLook(topic) == t0.addingTimeInterval(30))
    }
}
