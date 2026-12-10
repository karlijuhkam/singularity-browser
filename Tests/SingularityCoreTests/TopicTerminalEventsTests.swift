import Foundation
import Testing
@testable import SingularityCore

@Suite struct TopicTerminalEventsTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func row(_ state: TerminalBoard.State, _ reason: InboxWaitingReason? = nil) -> TerminalBoard.Row {
        TerminalBoard.Row(state: state, reason: reason, since: t0)
    }

    @Test func stateOnlyOnTransitions() {
        #expect(TopicTerminalEvents.state(before: nil, after: row(.done)) == .done)
        #expect(TopicTerminalEvents.state(before: row(.done), after: row(.done)) == nil)
        #expect(TopicTerminalEvents.state(before: row(.working), after: row(.waiting, .question)) == .needsYou)
        #expect(TopicTerminalEvents.state(before: row(.waiting, .question), after: row(.waiting, .permission)) == .needsYou)
        #expect(TopicTerminalEvents.state(before: row(.waiting, .question), after: row(.waiting, .question)) == nil)
        #expect(TopicTerminalEvents.state(before: row(.done), after: row(.idle)) == nil)
        #expect(TopicTerminalEvents.state(before: row(.idle), after: row(.working)) == nil)
        #expect(TopicTerminalEvents.state(before: row(.done), after: nil) == nil)
    }

    @Test func gateWaitsThirtySecondsAfterLatestOffer() {
        var gate = TopicTerminalEventGate()
        let topic = UUID(), tab = UUID()
        gate.offer(topic: topic, tabID: tab, state: .done, now: t0)
        gate.offer(topic: topic, tabID: tab, state: .done, now: t0 + 10)
        #expect(gate.nextDeadline == t0 + 40)
        #expect(gate.due(now: t0 + 39).send.isEmpty)
        let out = gate.due(now: t0 + 40)
        #expect(out.send == [.init(topic: topic, tabID: tab, state: .done)])
        #expect(out.dropped == 0)
        #expect(gate.nextDeadline == nil)
    }

    @Test func latestStateWins() {
        var gate = TopicTerminalEventGate()
        let topic = UUID(), tab = UUID()
        gate.offer(topic: topic, tabID: tab, state: .needsYou, now: t0)
        gate.offer(topic: topic, tabID: tab, state: .done, now: t0 + 5)
        #expect(gate.due(now: t0 + 34).send.isEmpty)
        #expect(gate.due(now: t0 + 35).send == [.init(topic: topic, tabID: tab, state: .done)])
    }

    @Test func withdrawCancels() {
        var gate = TopicTerminalEventGate()
        let tab = UUID()
        gate.offer(topic: UUID(), tabID: tab, state: .done, now: t0)
        let first = gate.withdraw(tabID: tab)
        let second = gate.withdraw(tabID: tab)
        #expect(first)
        #expect(!second)   // nothing was waiting any more
        #expect(gate.due(now: t0 + 60).send.isEmpty)
        #expect(gate.nextDeadline == nil)
    }

    @Test func capTwelvePerTopicPerHour() {
        var gate = TopicTerminalEventGate()
        let a = UUID(), b = UUID()
        for _ in 0..<15 { gate.offer(topic: a, tabID: UUID(), state: .done, now: t0) }
        let first = gate.due(now: t0 + 30)
        #expect(first.send.count == 12)
        #expect(first.dropped == 3)
        #expect(gate.nextDeadline == nil)

        gate.offer(topic: b, tabID: UUID(), state: .done, now: t0 + 31)
        #expect(gate.due(now: t0 + 61).send.count == 1)

        gate.offer(topic: a, tabID: UUID(), state: .done, now: t0 + 3631)
        #expect(gate.due(now: t0 + 3661).send.count == 1)
    }

    @Test func announcesOnlyHidesHeardDone() {
        #expect(!TopicTerminalEvents.announces(.done, heardByTopicAgent: true))
        #expect(TopicTerminalEvents.announces(.done, heardByTopicAgent: false))
        #expect(TopicTerminalEvents.announces(.waiting(.question), heardByTopicAgent: true))
        #expect(TopicTerminalEvents.announces(.question([]), heardByTopicAgent: true))
    }
}
