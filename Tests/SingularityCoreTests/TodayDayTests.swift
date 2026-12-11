import Foundation
import Testing
@testable import SingularityCore

@Suite struct TodayDayTests {
    var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    func date(_ day: Int, _ h: Int, _ m: Int) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))!
    }
    func item(_ t: String, done: Bool = false) -> TodayItem {
        TodayItem(id: UUID(), kind: .line, title: t, doneAt: done ? Date(timeIntervalSince1970: 1) : nil)
    }
    func day(_ items: [TodayItem] = [], current: Int? = nil) -> TodayDay {
        var d = TodayDay(dayKey: "2026-12-11", startedAt: date(11, 8, 0))
        d.setPlan(items, current: current)
        return d
    }

    @Test func dayKeyUsesFourOClock() {
        #expect(TodayDay.dayKey(for: date(12, 3, 59), calendar: cal) == "2026-12-11")
        #expect(TodayDay.dayKey(for: date(12, 4, 0), calendar: cal) == "2026-12-12")
        #expect(TodayDay.dayKey(for: date(12, 0, 30), calendar: cal) == "2026-12-11")
    }

    @Test func advanceMarksDoneAndMovesOn() {
        var d = day([item("a"), item("b"), item("c")], current: 0)
        let next = d.advance(now: date(11, 9, 0))
        #expect(d.items[0].doneAt == date(11, 9, 0))
        #expect(d.current == 1)
        #expect(next?.title == "b")
    }

    @Test func advanceSkipsDone() {
        var d = day([item("a"), item("b", done: true), item("c")], current: 0)
        let next = d.advance(now: date(11, 9, 0))
        #expect(d.current == 2)
        #expect(next?.title == "c")
    }

    @Test func lastAdvanceLeavesNoCurrent() {
        var d = day([item("a")], current: 0)
        #expect(d.advance(now: date(11, 9, 0)) == nil)
        #expect(d.current == nil)
        #expect(d.items[0].doneAt != nil)
    }

    @Test func idleTimeDoesNotCount() {
        var d = day()
        d.addActivity(elapsed: 30, idleSeconds: 61)
        #expect(d.activeSeconds == 0)
        d.addActivity(elapsed: 30, idleSeconds: 59)
        #expect(d.activeSeconds == 30)
    }

    @Test func limitNoticeOnce() {
        var d = day()
        d.addActivity(elapsed: 4 * 3600 - 1, idleSeconds: 0)
        #expect(d.dueNotice(now: date(11, 12, 0), limitHours: 4) == nil)
        d.addActivity(elapsed: 1, idleSeconds: 0)
        #expect(d.dueNotice(now: date(11, 12, 0), limitHours: 4) == .limit)
        #expect(d.dueNotice(now: date(11, 12, 0), limitHours: 4) == nil)
    }

    @Test func overNoticeAfterThirtyActiveMinutes() {
        var d = day()
        d.addActivity(elapsed: 4 * 3600, idleSeconds: 0)
        #expect(d.dueNotice(now: date(11, 12, 0), limitHours: 4) == .limit)
        d.addActivity(elapsed: 1799, idleSeconds: 0)
        #expect(d.dueNotice(now: date(11, 12, 30), limitHours: 4) == nil)
        d.addActivity(elapsed: 1, idleSeconds: 0)
        #expect(d.dueNotice(now: date(11, 12, 31), limitHours: 4) == .over)
        d.addActivity(elapsed: 7200, idleSeconds: 0)
        #expect(d.dueNotice(now: date(11, 15, 0), limitHours: 4) == nil)
    }

    @Test func overCountsFromTheLimitNotice() {
        var d = day()
        d.addActivity(elapsed: 4 * 3600 + 2000, idleSeconds: 0)
        #expect(d.dueNotice(now: date(11, 12, 0), limitHours: 4) == .limit)
        #expect(d.dueNotice(now: date(11, 12, 0), limitHours: 4) == nil)
        d.addActivity(elapsed: 1799, idleSeconds: 0)
        #expect(d.dueNotice(now: date(11, 12, 30), limitHours: 4) == nil)
        d.addActivity(elapsed: 1, idleSeconds: 0)
        #expect(d.dueNotice(now: date(11, 12, 31), limitHours: 4) == .over)
    }

    @Test func dayFromYesterdayEndsAtLaunch() {
        let d = day()
        #expect(!d.isOver(now: date(12, 3, 59), calendar: cal))
        #expect(d.isOver(now: date(12, 4, 1), calendar: cal))
    }

    @Test func storeRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sg-today-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        var d = day([item("a"), item("b")], current: 1)
        d.addActivity(elapsed: 12, idleSeconds: 0)
        d.heldEntryIDs = [UUID()]
        try TodayStore.save(d, root: root)
        #expect(TodayStore.load(root: root) == d)
    }

    @Test func unreadableStoreIsNil() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sg-today-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(TodayStore.load(root: root) == nil)
        let file = root.appendingPathComponent("today.json")
        try Data("not json".utf8).write(to: file)
        #expect(TodayStore.load(root: root) == nil)
        #expect(try Data(contentsOf: file) == Data("not json".utf8))
    }

    @Test func planIsCappedAtTwelve() {
        let d = day((0..<20).map { item("t\($0)") }, current: 15)
        #expect(d.items.count == 12)
        #expect(d.current == 11)
    }

    @Test func titlesAreCleaned() {
        let d = day([item("a\u{0007}b" + String(repeating: "x", count: 300))])
        #expect(d.items[0].title.count <= 120)
        #expect(!d.items[0].title.contains("\u{0007}"))
    }
}
