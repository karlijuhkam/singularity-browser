import Foundation
import Testing
@testable import SingularityCore

@Suite struct LeaveRulesTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let a = UUID(), b = UUID()
    func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    @Test func passingThroughWritesNothing() {
        var m = LeaveMachine()
        _ = m.handle(.inThreads([a], goneTo: nil), now: at(0))
        _ = m.handle(.inThreads([], goneTo: nil), now: at(60))
        #expect(m.handle(.tick, now: at(300)).isEmpty)
    }

    @Test func dwellThenAwayWrites() {
        var m = LeaveMachine()
        _ = m.handle(.inThreads([a], goneTo: nil), now: at(0))
        #expect(m.handle(.inThreads([], goneTo: nil), now: at(200)).isEmpty)
        #expect(m.handle(.tick, now: at(319)).isEmpty)
        #expect(m.handle(.tick, now: at(320)) == [a])
    }

    @Test func quickLookElsewhereIsNotALeave() {
        var m = LeaveMachine()
        _ = m.handle(.inThreads([a], goneTo: nil), now: at(0))
        _ = m.handle(.inThreads([], goneTo: nil), now: at(200))
        _ = m.handle(.inThreads([a], goneTo: nil), now: at(260))   // back within 120 s
        #expect(m.handle(.tick, now: at(400)).isEmpty)
        // the dwell kept adding up: 200 + the new stay
        _ = m.handle(.appInactive, now: at(400))
        #expect(m.handle(.tick, now: at(520)) == [a])
    }

    @Test func quitLeavesAtOnce() {
        var m = LeaveMachine()
        _ = m.handle(.inThreads([a], goneTo: nil), now: at(0))
        #expect(m.handle(.quit, now: at(200)) == [a])
        var short = LeaveMachine()
        _ = short.handle(.inThreads([a], goneTo: nil), now: at(0))
        #expect(short.handle(.quit, now: at(100)).isEmpty)
    }

    @Test func idleIsALeave() {
        var m = LeaveMachine()
        _ = m.handle(.inThreads([a], goneTo: nil), now: at(0))
        #expect(m.handle(.idle, now: at(900)) == [a])
    }

    @Test func oneNotePerTenMinutes() {
        var m = LeaveMachine()
        _ = m.handle(.inThreads([a], goneTo: nil), now: at(0))
        #expect(m.handle(.quit, now: at(200)) == [a])
        _ = m.handle(.inThreads([a], goneTo: nil), now: at(210))
        #expect(m.handle(.quit, now: at(420)).isEmpty)            // 220 s after the note
        _ = m.handle(.inThreads([a], goneTo: nil), now: at(430))
        #expect(m.handle(.quit, now: at(900)) == [a])             // 700 s after it
    }

    @Test func lastGoWinsWhenFoldersShared() {
        var m = LeaveMachine()
        _ = m.handle(.inThreads([a, b], goneTo: b), now: at(0))
        #expect(m.handle(.quit, now: at(200)) == [b])
    }

    @Test func textCapsAndCleans() {
        let long = String(repeating: "x", count: 200)
        var facts = LeaveFacts(
            tabs: (0..<10).map { LeaveFacts.Tab(kind: "web", title: "# Title \($0)\n\"q\" " + long, host: "h.ee", selected: $0 == 0) },
            terminals: [LeaveFacts.Terminal(folder: "~/firma", program: "claude", state: .done, since: at(-1500)),
                        LeaveFacts.Terminal(folder: "~/x", program: nil, state: .working, since: at(-120))],
            waiting: [])
        let text = LeaveRules.text(facts, now: t0, timeZone: TimeZone(identifier: "UTC")!)
        let lines = text.components(separatedBy: "\n")
        #expect(lines[0].hasPrefix("*") && lines[0].hasSuffix(" · written by Singularity*"))
        #expect(lines[1] == "")
        let bullets = Array(lines.dropFirst(2))
        #expect(bullets.count == 8)
        #expect(bullets.allSatisfy { $0.hasPrefix("- ") })
        #expect(bullets.contains("- Terminal in ~/firma: claude, done 25 min ago"))
        #expect(bullets.contains("- Terminal in ~/x: shell, working for 2 min"))
        #expect(bullets.last == "- Waiting for you: none")
        #expect(bullets[0].contains("(in front)"))
        #expect(bullets[0].contains("…"))
        facts.tabs = [LeaveFacts.Tab(kind: "note", title: "n", file: "Firma export")]
        facts.waiting = [LeaveFacts.Waiting(kind: "question", agent: "claude")]
        let t2 = LeaveRules.text(facts, now: t0, timeZone: TimeZone(identifier: "UTC")!)
        #expect(t2.contains("- Note \"Firma export\""))
        #expect(t2.contains("- Waiting for you: question (claude)"))
        #expect(t2.hasPrefix("*15 Jan, 08:00"))
    }

    @Test func noAgentTextInFacts() {
        // The facts carry names, kinds, states and times: no field holds a message.
        let names = Set(Mirror(reflecting: LeaveFacts.Waiting(kind: "k", agent: "a")).children.compactMap(\.label))
        #expect(names == ["kind", "agent"])
        let term = Set(Mirror(reflecting: LeaveFacts.Terminal(folder: "f", program: nil, state: .idle, since: t0)).children.compactMap(\.label))
        #expect(term == ["folder", "program", "state", "since"])
    }
}
