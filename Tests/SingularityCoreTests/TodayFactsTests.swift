import Foundation
import Testing
@testable import SingularityCore

@Suite struct TodayFactsTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func space(_ name: String, topics: Bool = true, account: String? = nil, tabs: [BrowserTab] = [], folder: Folder = Folder(name: "F")) -> (Space, Folder) {
        var s = Space(name: name, slug: name.lowercased(), colorHex: "#000000", folders: [folder], tabs: tabs)
        s.topicsEnabled = topics
        s.claudeConfigFolder = account
        return (s, folder)
    }
    private func topic(_ title: String, in s: Space, _ f: Folder, _ values: [ThreadKey: String] = [:], leftOff: String? = nil) -> ThreadSummary {
        var v = values
        v[.topic] = "true"
        return ThreadSummary(id: UUID(), path: title + ".md", fields: ThreadFields(values: v), title: title, leftOff: leftOff,
                             unreadable: [], pointer: .resolved(spaceID: s.id, folderID: f.id), modified: now, created: now)
    }
    private func make(_ spaces: [Space], _ threads: [ThreadSummary], day: TodayDay? = nil,
                      board: @escaping (UUID) -> (state: String, since: Date)? = { _ in nil },
                      waiting: @escaping (UUID) -> [String] = { _ in [] }) -> JSONValue {
        TodayFacts.make(spaces: spaces, threads: threads, board: board, waiting: waiting, day: day, now: now)
    }
    private func topics(_ j: JSONValue) -> [[String: JSONValue]] {
        guard case .object(let o) = j, case .array(let a)? = o["topics"] else { return [] }
        return a.compactMap { if case .object(let t) = $0 { return t } else { return nil } }
    }

    @Test func onlySpacesWithTopicsOn() {
        let (a, fa) = space("A"); let (b, fb) = space("B", topics: false)
        let out = topics(make([a, b], [topic("one", in: a, fa), topic("two", in: b, fb)]))
        #expect(out.count == 1)
        #expect(out[0]["title"] == .string("one"))
    }

    @Test func allAccountsIncluded() {
        let (a, fa) = space("A"); let (b, fb) = space("B", account: "~/.claude-gwb")
        let out = topics(make([a, b], [topic("one", in: a, fa), topic("two", in: b, fb)]))
        #expect(out.map { $0["title"] } == [.string("one"), .string("two")])
        #expect(out[1]["space"] == .object(["slug": .string("b"), "name": .string("B")]))
    }

    @Test func fieldsAreCleanedAndCut() {
        let (a, fa) = space("A")
        let long = String(repeating: "x", count: 3000)
        let t = topic("ti\u{0007}tle", in: a, fa, [.next: "do\u{202E} it\nnow", .holder: "me", .waitingOn: long], leftOff: long)
        let o = topics(make([a], [t]))[0]
        #expect(o["title"] == .string("title"))
        #expect(o["next"] == .string("do it now"))
        guard case .string(let w)? = o["waitingOn"], case .string(let l)? = o["leftOff"] else { Issue.record("missing"); return }
        #expect(w.count <= 200)
        #expect(l.count <= 1000 && l.count > 200)
    }

    @Test func terminalStatesFromBoard() {
        let tab = BrowserTab(kind: .terminal(workingDirectory: "/"))
        let web = BrowserTab(kind: .web(url: URL(string: "https://x.test")!))
        var (a, fa) = space("A")
        var t1 = tab; t1.folderID = fa.id
        var t2 = web; t2.folderID = fa.id
        a.tabs = [t1, t2]
        let th = topic("one", in: a, fa)
        let o = topics(make([a], [th], board: { id in id == t1.id ? ("working", self.now.addingTimeInterval(-600)) : nil },
                            waiting: { id in id == t1.id ? ["permission"] : [] }))[0]
        #expect(o["terminals"] == .array([.object(["state": .string("working"), "sinceMinutes": .number(10)])]))
        #expect(o["waiting"] == .array([.string("permission")]))
    }

    @Test func closedTopicIsMarkedClosed() {
        let (a, fa) = space("A")
        let gone = UUID()
        let open = topic("open", in: a, fa)
        let day = TodayDay(dayKey: "2026-12-11", items: [
            TodayItem(kind: .topic(gone), title: "Old one"),
            TodayItem(kind: .topic(open.id), title: "x"),
            TodayItem(kind: .line, title: "call")], current: 0, startedAt: now)
        let out = topics(make([a], [open], day: day))
        #expect(out.count == 2)
        let closed = out.first { $0["closed"] == .bool(true) }
        #expect(closed?["title"] == .string("Old one"))
        #expect(closed?["id"] == .string(gone.uuidString))
        #expect(out.first { $0["closed"] == .bool(false) }?["title"] == .string("open"))
    }

    @Test func capsAtSixty() {
        let (a, fa) = space("A")
        let ts = (0..<65).map { topic("t\($0)", in: a, fa) }
        let j = make([a], ts)
        #expect(topics(j).count == 60)
        guard case .object(let o) = j else { return }
        #expect(o["more"] == .number(5))
    }

    @Test func noScreenOrPageText() {
        let (a, fa) = space("A")
        let tab = BrowserTab(kind: .terminal(workingDirectory: "/secret"), title: "SCREEN TEXT", folderID: fa.id)
        var a2 = a; a2.tabs = [tab]
        let th = topic("one", in: a2, fa, [.next: "n", .holder: "h", .waitingOn: "w", .stage: "STAGE"], leftOff: "l")
        let day = TodayDay(dayKey: "2026-12-11", items: [TodayItem(kind: .topic(th.id), title: "one", doneAt: now), TodayItem(kind: .line, title: "c")],
                           current: 1, startedAt: now, activeSeconds: 900)
        let j = TodayFacts.make(spaces: [a2], threads: [th], board: { _ in ("done", self.now) }, waiting: { _ in ["question"] },
                                day: day, now: now, limitHours: 4)
        guard case .object(let o) = j, case .object(let d)? = o["day"] else { Issue.record("shape"); return }
        #expect(Set(o.keys) == ["day", "topics"])
        #expect(Set(d.keys) == ["key", "items", "current", "activeMinutes", "limitHours"])
        #expect(d["activeMinutes"] == .number(15))
        guard case .array(let items)? = d["items"], case .object(let i0) = items[0], case .object(let i1) = items[1] else { Issue.record("items"); return }
        #expect(Set(i0.keys) == ["id", "kind", "topicID", "title", "done"])
        #expect(Set(i1.keys) == ["id", "kind", "title", "done"])
        let t = topics(j)[0]
        #expect(Set(t.keys) == ["id", "title", "space", "next", "holder", "waitingOn", "leftOff", "closed", "terminals", "waiting"])
        guard case .array(let terms)? = t["terminals"], case .object(let t0) = terms[0] else { Issue.record("terms"); return }
        #expect(Set(t0.keys) == ["state", "sinceMinutes"])
    }

    @Test func nestedTopicTerminalsStayWithTheInnerTopic() {
        let outerF = Folder(name: "Outer")
        let innerF = Folder(name: "Inner", parentID: outerF.id)
        var s = Space(name: "A", slug: "a", colorHex: "#000000", folders: [outerF, innerF])
        s.topicsEnabled = true
        let outerTab = BrowserTab(kind: .terminal(workingDirectory: "/"), folderID: outerF.id)
        let innerTab = BrowserTab(kind: .terminal(workingDirectory: "/"), folderID: innerF.id)
        s.tabs = [outerTab, innerTab]
        let outer = topic("outer", in: s, outerF), inner = topic("inner", in: s, innerF)
        let out = topics(make([s], [outer, inner], board: { _ in ("working", self.now) }, waiting: { $0 == innerTab.id ? ["question"] : [] }))
        let o = out.first { $0["title"] == .string("outer") }!, i = out.first { $0["title"] == .string("inner") }!
        guard case .array(let ot)? = o["terminals"], case .array(let it)? = i["terminals"] else { Issue.record("shape"); return }
        #expect(ot.count == 1 && it.count == 1)
        #expect(o["waiting"] == .array([]))
        #expect(i["waiting"] == .array([.string("question")]))
    }

    @Test func duplicateClosedItemsListedOnce() {
        let (a, fa) = space("A")
        _ = fa
        let gone = UUID()
        let day = TodayDay(dayKey: "k", items: [TodayItem(kind: .topic(gone), title: "x"), TodayItem(kind: .topic(gone), title: "x")], startedAt: now)
        #expect(topics(make([a], [], day: day)).count == 1)
    }
}
