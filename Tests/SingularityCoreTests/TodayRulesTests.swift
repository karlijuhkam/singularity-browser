import Foundation
import Testing
@testable import SingularityCore

/// Which inbox banners a running Today day holds back (Task 4): `TodayRules.announces`.
@Suite struct TodayRulesTests {
    private let current = UUID()
    private let other = UUID()

    @Test func heldWhileDayRuns() {
        #expect(!TodayRules.announces(.done, entryTopic: other, currentTopic: current, dayRunning: true))
        #expect(!TodayRules.announces(.waiting(.attention), entryTopic: nil, currentTopic: current, dayRunning: true))
    }

    @Test func currentTopicStillAnnounces() {
        #expect(TodayRules.announces(.done, entryTopic: current, currentTopic: current, dayRunning: true))
        #expect(TodayRules.announces(.waiting(.attention), entryTopic: current, currentTopic: current, dayRunning: true))
    }

    @Test func needsYouKindsAlwaysPass() {
        let approval = InboxApproval(actor: "a", action: "click", detail: "d")
        let kinds: [InboxKind] = [
            .question([]), .permission(tool: "Bash", input: "ls", isComplete: true), .approval(approval),
        ]
        for kind in kinds {
            #expect(TodayRules.announces(kind, entryTopic: other, currentTopic: current, dayRunning: true))
        }
    }

    @Test func nothingHeldWithoutDay() {
        #expect(TodayRules.announces(.done, entryTopic: other, currentTopic: current, dayRunning: false))
        #expect(TodayRules.announces(.waiting(.attention), entryTopic: nil, currentTopic: nil, dayRunning: false))
    }
}
