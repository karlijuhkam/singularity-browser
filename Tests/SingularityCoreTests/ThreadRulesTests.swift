import Foundation
import Testing
@testable import SingularityCore

@Suite struct ThreadRulesTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let hour: TimeInterval = 3600

    private func world() -> (space: Space, folder: Folder, tab: BrowserTab, other: BrowserTab) {
        let folder = Folder(name: "Deep")
        let tab = BrowserTab(kind: .web(url: URL(string: "https://a.test")!), title: "t", folderID: folder.id)
        let other = BrowserTab(kind: .web(url: URL(string: "https://a.test")!), title: "o")
        var space = Space(name: "Work", slug: "work", colorHex: "#000000", folders: [folder])
        space.tabs = [tab, other]
        return (space, folder, tab, other)
    }
    private func fields(_ pairs: [ThreadKey: String]) -> ThreadFields { ThreadFields(values: pairs) }
    private func iso(_ d: Date) -> String { ISO8601DateFormatter().string(from: d) }
    private func summary(_ name: String, _ f: [ThreadKey: String], title: String? = nil, pointer: PointerResult = .noPlace(namedSpace: nil),
                         modified: Date? = nil, created: Date? = nil) -> ThreadSummary {
        ThreadSummary(id: UUID(), path: name + ".md", fields: fields(f), title: title ?? name, leftOff: nil, unreadable: [],
                      pointer: pointer, modified: modified ?? now, created: created ?? now)
    }

    @Test func summaryCarriesTheSourcesLines() {
        let text = "---\nid: x\n---\n# T\n\n## Sources\n- PLAT-451\n- https://example.test/pr/1\n\n## Where I left off\nnote\n"
        let s = ThreadSummary(path: "t.md", text: text, modified: now, created: now, spaces: [])
        #expect(s.sources == ["PLAT-451", "https://example.test/pr/1"])
        #expect(summary("plain", [:]).sources == [])
    }

    @Test func needsYouBeatsWorking() {
        let w = world()
        let p = PointerResult.resolved(spaceID: w.space.id, folderID: w.folder.id)
        let facts = ThreadFacts(needsYou: [w.tab.id: 2], board: [w.tab.id: .init(state: .working, since: now)])
        #expect(ThreadRules.state(fields: fields([:]), pointer: p, space: w.space, facts: facts) == .needsYou(2))
        let work = ThreadFacts(needsYou: [w.other.id: 1], board: [w.tab.id: .init(state: .working, since: now)])
        #expect(ThreadRules.state(fields: fields([:]), pointer: p, space: w.space, facts: work) == .agentWorking)
        #expect(ThreadRules.state(fields: fields([.status: "closed"]), pointer: p, space: w.space, facts: facts) == .closed)
    }

    @Test func spaceWithoutFolderHasNoLiveState() {
        let w = world()
        let facts = ThreadFacts(needsYou: [w.tab.id: 2], board: [w.tab.id: .init(state: .working, since: now)])
        let p = PointerResult.spaceOnly(spaceID: w.space.id, folderGone: false)
        #expect(ThreadRules.state(fields: fields([.holder: "agent"]), pointer: p, space: w.space, facts: facts) == .agent(nil))
        #expect(ThreadRules.state(fields: fields([.holder: "other", .waitingOn: "Bob"]), pointer: p, space: w.space, facts: facts) == .waitingOn("Bob"))
        #expect(ThreadRules.state(fields: fields([.holder: "weird"]), pointer: p, space: w.space, facts: facts) == .mine)
    }

    @Test func outsideEditCountsAsMove() {
        let moved = now
        let f = fields([.moved: iso(moved)])
        #expect(ThreadRules.lastMove(fields: f, modified: moved.addingTimeInterval(60)) == moved)
        let later = moved.addingTimeInterval(61)
        #expect(ThreadRules.lastMove(fields: f, modified: later) == later)
        #expect(ThreadRules.lastMove(fields: fields([:]), modified: later) == later)
        #expect(ThreadRules.lastMove(fields: fields([.moved: "junk"]), modified: later) == later)
    }

    @Test func staleNumbers() {
        let cases: [(ThreadState, Bool, Int)] = [(.mine, false, 3), (.waitingOn(nil), false, 5), (.agent(nil), false, 1), (.mine, true, 2)]
        for (state, captured, days) in cases {
            let n = TimeInterval(days) * 24 * hour
            #expect(!ThreadRules.isQuiet(state: state, captured: captured, lastMove: now.addingTimeInterval(-(n - hour)), snoozedUntil: nil, now: now))
            #expect(ThreadRules.isQuiet(state: state, captured: captured, lastMove: now.addingTimeInterval(-n), snoozedUntil: nil, now: now))
        }
        let old = now.addingTimeInterval(-100 * 24 * hour)
        for live in [ThreadState.closed, .needsYou(1), .agentWorking] {
            #expect(!ThreadRules.isQuiet(state: live, captured: false, lastMove: old, snoozedUntil: nil, now: now))
        }
    }

    @Test func snoozeIsNotAMove() {
        let old = now.addingTimeInterval(-10 * 24 * hour)
        #expect(!ThreadRules.isQuiet(state: .mine, captured: false, lastMove: old, snoozedUntil: now.addingTimeInterval(hour), now: now))
        #expect(ThreadRules.isQuiet(state: .mine, captured: false, lastMove: old, snoozedUntil: now.addingTimeInterval(-hour), now: now))
        // the snooze key doesn't change the last move
        let f = fields([.moved: iso(old), .snoozedUntil: iso(now.addingTimeInterval(hour))])
        #expect(ThreadRules.lastMove(fields: f, modified: old) == old)
    }

    @Test func capturedMarkOnlyWhileUnsorted() {
        let w = world()
        let f = fields([.captured: "call Bob"])
        #expect(ThreadRules.isCapturedUnsorted(fields: f, pointer: .noPlace(namedSpace: nil), title: " call Bob "))
        #expect(!ThreadRules.isCapturedUnsorted(fields: f, pointer: .noPlace(namedSpace: nil), title: "Call Bob about rent"))
        #expect(!ThreadRules.isCapturedUnsorted(fields: f, pointer: .spaceOnly(spaceID: w.space.id, folderGone: false), title: "call Bob"))
        #expect(!ThreadRules.isCapturedUnsorted(fields: f, pointer: .resolved(spaceID: w.space.id, folderID: w.folder.id), title: "call Bob"))
        #expect(!ThreadRules.isCapturedUnsorted(fields: fields([:]), pointer: .noPlace(namedSpace: nil), title: "x"))
    }

    @Test func sectionOrderAndCaps() {
        let w = world()
        let p = PointerResult.resolved(spaceID: w.space.id, folderID: w.folder.id)
        let day = 24 * hour
        var all: [ThreadSummary] = []
        all.append(summary("needs", [:], pointer: p))
        // 7 quiet mine threads, ages 4...10 days
        for i in 0..<7 { all.append(summary("quiet\(i)", [:], pointer: .spaceOnly(spaceID: w.space.id, folderGone: false), modified: now.addingTimeInterval(-Double(4 + i) * day))) }
        all.append(summary("cap", [.captured: "cap"], created: now))
        all.append(summary("mine", [:], pointer: .spaceOnly(spaceID: w.space.id, folderGone: false)))
        all.append(summary("agent", [.holder: "agent"], pointer: .spaceOnly(spaceID: w.space.id, folderGone: false)))
        all.append(summary("wait", [.holder: "other"], pointer: .spaceOnly(spaceID: w.space.id, folderGone: false)))
        all.append(summary("lost", [.captured: "other line"], title: "Sorted title"))
        all.append(summary("done", [.status: "closed", .closed: iso(now.addingTimeInterval(-6 * day))]))
        all.append(summary("older", [.status: "closed", .closed: iso(now.addingTimeInterval(-8 * day))]))
        let facts = ThreadFacts(needsYou: [w.tab.id: 1])
        let groups = ThreadRules.sections(all, spaces: [w.space], facts: facts, now: now)
        #expect(groups.map(\.section) == [.needsYou, .goneQuiet, .captured, .mine, .withAgents, .waitingOnOthers, .noPlace, .closed])
        let quiet = groups[1]
        #expect(quiet.threads.count == 5 && quiet.hidden == 2)
        #expect(quiet.threads.first?.path == "quiet6.md")
        #expect(groups.last?.threads.map(\.path) == ["done.md"])
        #expect(ThreadRules.railCount(groups) == 1 + 7)
        // each thread appears once
        let paths = groups.flatMap { $0.threads.map(\.path) }
        #expect(Set(paths).count == paths.count)
    }

    @Test func holderAtLeaveNeverTouchesOther() {
        #expect(ThreadRules.holderAtLeave(current: "other", folderHasWorking: true, folderHasWaiting: false) == nil)
        #expect(ThreadRules.holderAtLeave(current: "other", folderHasWorking: false, folderHasWaiting: false) == nil)
        #expect(ThreadRules.holderAtLeave(current: "me", folderHasWorking: true, folderHasWaiting: false) == "agent")
        #expect(ThreadRules.holderAtLeave(current: nil, folderHasWorking: true, folderHasWaiting: false) == "agent")
        #expect(ThreadRules.holderAtLeave(current: "agent", folderHasWorking: true, folderHasWaiting: false) == nil)
        #expect(ThreadRules.holderAtLeave(current: "agent", folderHasWorking: false, folderHasWaiting: false) == "me")
        #expect(ThreadRules.holderAtLeave(current: "agent", folderHasWorking: false, folderHasWaiting: true) == nil)
        #expect(ThreadRules.holderAtLeave(current: "me", folderHasWorking: false, folderHasWaiting: false) == nil)
    }

    @Test func derivedIDIsStable() {
        #expect(ThreadSummary.derivedID(path: "a.md") == ThreadSummary.derivedID(path: "a.md"))
        #expect(ThreadSummary.derivedID(path: "a.md") != ThreadSummary.derivedID(path: "b.md"))
    }
}
