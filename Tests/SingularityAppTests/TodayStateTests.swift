import Foundation
import Testing
@testable import Singularity
import SingularityCore

private let repoRoot = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let bunPath = repoRoot.appending(path: "Vendor/bun/bun")
private let hostScript = repoRoot.appending(path: "Resources/plugin-host/host.ts")
private let hasBun = FileManager.default.isExecutableFile(atPath: bunPath.path)
private let echoProgram = repoRoot.appending(path: "Tests/SingularityCoreTests/Fixtures/echo-program.sh")

extension AppTests {
/// The day in the app (`AppState+Today`): the plan and the current item, active hours and the two
/// notices, the 04:00 boundary, a day left from an earlier launch, held banners, the current
/// topic's change events, and the plugin's `today.*` requests. A real `AppState` on a temporary
/// root; terminals are fakes (no shell); no window is made key. Events are read through
/// `plugins.todayEventSink`; the clock is `todayClock` and input is `secondsSinceInput`.
@MainActor
@Suite(.serialized) struct TodayStateTests {
    /// 2027-01-15 08:00 UTC.
    static let clock = Date(timeIntervalSince1970: 1_800_000_000)
    static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    @MainActor final class Log {
        var now = TodayStateTests.clock
        var events: [(kind: String, payload: JSONValue)] = []
        func kinds() -> [String] { events.map(\.kind) }
        func of(_ kind: String) -> [JSONValue] { events.filter { $0.kind == kind }.map(\.payload) }
        /// `dayEnded`'s key and reason (its `day` is checked on its own).
        func ended() -> [JSONValue] {
            of("dayEnded").map { payload in
                guard case .object(var o) = payload else { return payload }
                o["day"] = nil
                return .object(o)
            }
        }
    }

    struct Fixture {
        let root: URL
        let state: AppState
        let log: Log
        let workID: UUID
        let alphaFolder: UUID
        let alphaTerm: UUID
        let looseTerm: UUID
        let alpha: UUID
        let beta: UUID
    }

    func make() async throws -> Fixture {
        MainRunLoopGuard.start
        let root = TestAppState.makeRoot()
        let store = SpaceStore(paths: Paths(root: root))
        var work = Space(name: "Work", slug: "work", colorHex: "#5E81F4", workingDirectory: "~")
        work.topicsEnabled = true
        let alphaFolder = Folder(name: "Alpha")
        let betaFolder = Folder(name: "Beta")
        work.folders = [alphaFolder, betaFolder]
        let a1 = BrowserTab.web(URL(string: "about:blank")!, title: "a1")
        let alphaTerm = BrowserTab.terminal(workingDirectory: "~")
        let b1 = BrowserTab.web(URL(string: "about:blank")!, title: "b1")
        let looseTerm = BrowserTab.terminal(workingDirectory: "~")
        let loose = BrowserTab.web(URL(string: "about:blank")!, title: "Loose")
        for tab in [a1, alphaTerm, b1, looseTerm, loose] { work.append(tab) }
        for tab in [a1, alphaTerm] { work.moveTab(tab.id, to: .folder(alphaFolder.id)) }
        work.moveTab(b1.id, to: .folder(betaFolder.id))
        work.selectedTabID = loose.id
        try store.save(work)
        try store.save(AppStateFile(spaceOrder: [work.id], selectedSpaceID: work.id))

        let threads = root.appending(path: "threads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: threads, withIntermediateDirectories: true)
        func topic(_ name: String, title: String, folder: Folder) throws -> UUID {
            let id = UUID()
            let fields: [ThreadKey: String] = [.id: id.uuidString, .status: "open", .space: work.name,
                                               .spaceID: work.id.uuidString, .folder: folder.name,
                                               .folderID: folder.id.uuidString, .topic: "true",
                                               .moved: OverviewModel.stamp(Self.clock), .created: OverviewModel.stamp(Self.clock)]
            let text = try #require(ThreadFile.apply(ThreadPatch(set: fields), to: ""))
            try Data((text + "\n# \(title)\n").utf8).write(to: threads.appending(path: "\(name).md"))
            return id
        }
        let alpha = try topic("alpha", title: "Alpha topic", folder: alphaFolder)
        let beta = try topic("beta", title: "Beta topic", folder: betaFolder)

        let state = TestAppState.make(root: root)
        state.closeWelcome()
        state.terminalHandleOverride = { _ in nil }
        let log = Log()
        state.threads.now = { log.now }
        state.inbox.now = { log.now }
        state.inbox.appIsActive = { false }
        state.inbox.windowIsKey = { false }
        state.askToCloseTerminals = { _, _ in Issue.record("asked unexpectedly"); return false }
        state.todayClock = { log.now }
        state.todayCalendar = Self.utc
        state.secondsSinceInput = { 1 }
        state.plugins.todayEventSink = { kind, payload in log.events.append((kind, payload)) }
        await state.threads.rescan()
        #expect(state.threads.threads.count == 2)
        return Fixture(root: root, state: state, log: log, workID: work.id, alphaFolder: alphaFolder.id,
                       alphaTerm: alphaTerm.id, looseTerm: looseTerm.id, alpha: alpha, beta: beta)
    }

    func finish(_ f: Fixture) {
        TestAppState.shutDown(f.state)
        try? FileManager.default.removeItem(at: f.root)
    }

    private func request(_ f: Fixture, _ name: String, _ fields: [String: JSONValue] = [:]) async -> [String: JSONValue] {
        guard case .object(let answer) = await f.state.answerTodayRequest(pluginID: "today", name: name, fields: fields) else {
            Issue.record("no object for \(name)")
            return [:]
        }
        return answer
    }

    private func topicItem(_ id: UUID) -> JSONValue { .object(["kind": .string("topic"), "topicID": .string(id.uuidString)]) }
    private func lineItem(_ title: String) -> JSONValue { .object(["kind": .string("line"), "title": .string(title)]) }

    /// Moves the clock on by `seconds` in 30 s ticks, as the timer would.
    private func tick(_ f: Fixture, for seconds: TimeInterval) {
        var left = seconds
        while left > 0 {
            f.log.now = f.log.now.addingTimeInterval(30)
            f.state.todayTick()
            left -= 30
        }
    }

    private func record(_ state: ProgramState) -> TerminalSignal {
        .status([StatusRecord(id: "", state: state, kind: nil, app: "claude-code", message: "m")])
    }

    // MARK: - Starting and the plan

    @Test func setPlanStartsADay() async throws {
        let f = try await make()
        defer { finish(f) }
        #expect(f.state.today == nil)
        let a = await request(f, "today.setPlan", ["items": .array([topicItem(f.alpha), lineItem("Call Pavel")]),
                                                   "current": .number(0)])
        #expect(a["ok"] == .bool(true))
        let day = try #require(f.state.today)
        #expect(day.dayKey == "2027-01-15")
        #expect(day.items.map(\.title) == ["Alpha topic", "Call Pavel"])   // a topic's title is the thread's
        #expect(day.items.first?.kind == .topic(f.alpha))
        #expect(f.state.todayCurrentItem?.title == "Alpha topic")
        #expect(f.state.todayCurrentClosed == false)
        #expect(f.log.of("dayStarted") == [.object(["dayKey": .string("2027-01-15")])])

        // A second plan the same day is not a second start, and keeps a done item done.
        f.state.todayAdvance(by: .owner)
        let doneID = try #require(f.state.today?.items.first?.id)
        _ = await request(f, "today.setPlan", ["items": .array([lineItem("New"), topicItem(f.alpha)]), "current": .number(0)])
        #expect(f.log.of("dayStarted").count == 1)
        #expect(f.state.today?.items.last?.id == doneID)
        #expect(f.state.today?.items.last?.doneAt != nil)

        // Refusals change nothing.
        let before = f.state.today
        for bad: [String: JSONValue] in [
            ["items": .array([topicItem(UUID())]), "current": .null],                       // not an open topic
            ["items": .array(Array(repeating: lineItem("x"), count: 13)), "current": .null],  // too many
            ["items": .array([lineItem("x")]), "current": .number(3)],                       // out of range
            ["items": .array([lineItem("x")]), "current": .string("t1")],                    // not an index
            ["items": .array([.object(["kind": .string("folder")])]), "current": .null],     // unknown kind
            ["items": .array([lineItem("   ")]), "current": .null],                          // empty line
            ["items": .array([topicItem(f.alpha), topicItem(f.alpha)]), "current": .null],   // a topic twice
        ] {
            let r = await request(f, "today.setPlan", bad)
            #expect(r["ok"] == .bool(false))
        }
        #expect(f.state.today == before)
    }

    @Test func advanceWorksWithoutPlugin() async throws {
        let f = try await make()
        defer { finish(f) }
        f.state.plugins.todayEventSink = nil   // no plugin runs: events go nowhere
        f.state.todayStart(plan: [TodayItem(kind: .line, title: "One"), TodayItem(kind: .line, title: "Two")], current: 0)
        // A running day is kept in today.json (across a quit).
        f.state.flushSaves()
        #expect(TodayStore.load(root: f.root) == f.state.today)
        let first = try #require(f.state.today?.items.first?.id)
        f.state.todayAdvance(by: .owner)
        #expect(f.state.today?.items.first(where: { $0.id == first })?.doneAt != nil)
        f.state.flushSaves()
        #expect(TodayStore.load(root: f.root)?.items.first?.doneAt != nil)
        #expect(TodayStore.load(root: f.root)?.current == 1)
        #expect(f.state.todayCurrentItem?.title == "Two")
        f.state.todayAdvance(by: .owner)
        #expect(f.state.todayCurrentItem == nil)
        #expect(f.state.today != nil)   // the day runs on with nothing next

        // With the sink back: the event names the finished item and who advanced.
        f.state.plugins.todayEventSink = { kind, payload in f.log.events.append((kind, payload)) }
        f.state.todayStart(plan: [TodayItem(kind: .line, title: "Three"), TodayItem(kind: .line, title: "Four")], current: 0)
        let three = try #require(f.state.today?.items.first?.id)
        let four = try #require(f.state.today?.items.last?.id)
        let answer = await request(f, "today.advance")
        #expect(answer["ok"] == .bool(true))
        #expect(f.log.of("advanced") == [.object(["itemID": .string(three.uuidString), "nextItemID": .string(four.uuidString),
                                                 "by": .string("today")])])
    }

    // MARK: - Hours

    @Test func noLimitNoticeWhileIdle() async throws {
        let f = try await make()
        defer { finish(f) }
        f.state.todayStart(plan: [TodayItem(kind: .line, title: "One")], current: 0)
        f.state.secondsSinceInput = { 120 }
        tick(f, for: 6 * 3600)
        #expect(f.state.today?.activeSeconds == 0)
        #expect(!f.log.kinds().contains("limit"))
        // Input, but in another app: none of it counts either.
        f.state.secondsSinceInput = { 1 }
        tick(f, for: 3600)
        #expect(f.state.today?.activeSeconds == 0)
        // A tick long after the last (the Mac slept) counts at most one interval.
        f.state.inbox.appIsActive = { true }
        f.log.now = f.log.now.addingTimeInterval(3 * 3600)
        f.state.todayTick()
        #expect((f.state.today?.activeSeconds ?? 0) <= 30)
    }

    @Test func limitThenOverThenSilence() async throws {
        let f = try await make()
        defer { finish(f) }
        #expect(f.state.settings.todayHourLimit == 4)
        f.state.inbox.appIsActive = { true }
        f.state.todayStart(plan: [TodayItem(kind: .line, title: "One")], current: 0)
        tick(f, for: 4 * 3600 - 30)
        #expect(f.log.of("limit").isEmpty)
        tick(f, for: 30)
        #expect(f.log.of("limit") == [.object(["activeMinutes": .number(240)])])
        tick(f, for: 1800 - 30)
        #expect(f.log.of("over").isEmpty)
        tick(f, for: 30)
        #expect(f.log.of("over") == [.object(["activeMinutes": .number(270)])])
        tick(f, for: 3 * 3600)
        #expect(f.log.of("limit").count == 1 && f.log.of("over").count == 1)
        #expect(f.state.today != nil)   // going over doesn't end the day
    }

    // MARK: - Ending

    @Test func boundaryEndsTheDay() async throws {
        let f = try await make()
        defer { finish(f) }
        f.log.now = Self.utc.date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 10))!
        f.state.todayStart(plan: [TodayItem(kind: .line, title: "One")], current: 0)
        f.log.now = Self.utc.date(from: DateComponents(year: 2027, month: 1, day: 16, hour: 3, minute: 59))!
        f.state.todayTick()
        #expect(f.state.today != nil)
        f.state.flushSaves()
        #expect(TodayStore.load(root: f.root) == f.state.today)
        f.log.now = f.log.now.addingTimeInterval(90)
        f.state.todayTick()
        #expect(f.state.today == nil)
        #expect(f.log.ended() == [.object(["dayKey": .string("2027-01-15"), "reason": .string("boundary")])])
        // The ended day goes with the event: the plugin writes the diary's end from it.
        guard case .object(let ended)? = f.log.of("dayEnded").first, case .object(let day)? = ended["day"] else {
            Issue.record("no day in dayEnded"); return
        }
        #expect(day["key"] == .string("2027-01-15"))
        #expect(day["current"] == .number(0))
        f.state.flushSaves()
        #expect(TodayStore.load(root: f.root) == nil)
    }

    @Test func launchEndsYesterdaysDay() async throws {
        MainRunLoopGuard.start
        let root = TestAppState.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try TodayStore.save(TodayDay(dayKey: "2020-01-01", items: [TodayItem(kind: .line, title: "Old")], current: 0,
                                     startedAt: Date(timeIntervalSince1970: 1_577_872_800)), root: root)
        let first = TestAppState.make(root: root)
        #expect(first.today == nil)
        first.flushSaves()
        #expect(TodayStore.load(root: root) == nil)
        // No plugin runs: the ended day is kept on disk, across a quit.
        first.todayTick()
        #expect(TodayStore.loadEnded(root: root)?.map(\.day.dayKey) == ["2020-01-01"])
        TestAppState.shutDown(first)
        let state2 = TestAppState.make(root: root)
        // A new day may start meanwhile; the ended one still waits.
        state2.todayStart(plan: [TodayItem(kind: .line, title: "Fresh")], current: 0)
        state2.flushSaves()
        #expect(TodayStore.loadEnded(root: root)?.map(\.day.dayKey) == ["2020-01-01"])
        #expect(TodayStore.load(root: root)?.items.first?.title == "Fresh")
        let freshKey = try #require(state2.today?.dayKey)
        // The owner ends it with no plugin running: it waits behind the launch-ended one.
        state2.todayEnd(reason: "owner")
        state2.flushSaves()
        #expect(TodayStore.loadEnded(root: root)?.map(\.reason) == ["launch", "owner"])
        #expect(TodayStore.loadEnded(root: root)?.last?.day.dayKey == freshKey)
        TestAppState.shutDown(state2)
        let state = TestAppState.make(root: root)

        // The plugin hears it once something can hear it (no plugin runs during launch).
        var events: [(String, JSONValue)] = []
        state.plugins.todayEventSink = { kind, payload in events.append((kind, payload)) }
        state.todayTick()
        state.todayTick()
        #expect(events.count == 2)
        #expect(events.allSatisfy { $0.0 == "dayEnded" })
        #expect(events.last?.1.objectValue?["reason"] == .string("owner"))
        #expect(events.last?.1.objectValue?["dayKey"] == .string(freshKey))
        guard case .object(var launchEnd)? = events.first?.1 else { Issue.record("no payload"); return }
        guard case .object(let oldDay)? = launchEnd.removeValue(forKey: "day") else { Issue.record("no day"); return }
        #expect(launchEnd == ["dayKey": .string("2020-01-01"), "reason": .string("launch")])
        #expect(oldDay["key"] == .string("2020-01-01"))
        // Told, but kept until the plugin acknowledges them.
        #expect(TodayStore.loadEnded(root: root)?.count == 2)
        _ = await state.answerTodayRequest(pluginID: "today", name: "today.endsReceived",
                                           fields: ["dayKeys": .array([.string("2020-01-01"), .string(freshKey)])])
        #expect(TodayStore.loadEnded(root: root) == nil)
        TestAppState.shutDown(state)

        // Today's day, saved, comes back as it was.
        let key = TodayDay.dayKey(for: Date(), calendar: .current)
        try TodayStore.save(TodayDay(dayKey: key, items: [TodayItem(kind: .line, title: "Now")], current: 0,
                                     startedAt: Date()), root: root)
        let again = TestAppState.make(root: root)
        defer { TestAppState.shutDown(again) }
        #expect(again.today?.dayKey == key)
        #expect(again.todayCurrentItem?.title == "Now")
    }

    /// Every day end waits on disk until a plugin hears it: the owner's and the boundary's too.
    @Test func endsWithoutAPluginWaitUntilOneRuns() async throws {
        let f = try await make()
        defer { finish(f) }
        f.state.plugins.todayEventSink = nil   // no plugin with `today` runs
        f.state.todayStart(plan: [TodayItem(kind: .line, title: "One")], current: 0)
        f.state.todayEnd(reason: "owner")
        #expect(TodayStore.loadEnded(root: f.root)?.map(\.reason) == ["owner"])
        // The boundary, still with no plugin.
        f.log.now = Self.utc.date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 10))!
        f.state.todayStart(plan: [TodayItem(kind: .line, title: "Two")], current: 0)
        f.log.now = Self.utc.date(from: DateComponents(year: 2027, month: 1, day: 16, hour: 4, minute: 1))!
        f.state.todayTick()
        #expect(f.state.today == nil)
        #expect(TodayStore.loadEnded(root: f.root)?.map(\.reason) == ["owner", "boundary"])
        f.state.todayTick()
        #expect(f.log.events.filter { $0.kind == "dayEnded" }.isEmpty)
        // A plugin runs: both are told once, oldest first; the file stays until acknowledged.
        f.state.plugins.todayEventSink = { kind, payload in f.log.events.append((kind, payload)) }
        f.state.todayTick()
        f.state.todayTick()
        #expect(f.log.ended().map { $0.objectValue?["reason"] } == [.string("owner"), .string("boundary")])
        #expect(TodayStore.loadEnded(root: f.root)?.count == 2)
        let answer = await request(f, "today.endsReceived", ["dayKeys": .array([.string("2027-01-15")])])
        #expect(answer["ok"] == .bool(true) && answer["removed"] == .number(2))
        #expect(TodayStore.loadEnded(root: f.root) == nil)
        #expect(f.state.todayPendingEnds.isEmpty)
    }

    /// With a plugin running, an end is told at once; it stays on disk until the plugin
    /// acknowledges it, and is sent again (at most once a minute) until then.
    @Test func endWithAPluginIsToldAtOnce() async throws {
        let f = try await make()
        defer { finish(f) }
        f.state.todayStart(plan: [TodayItem(kind: .line, title: "One")], current: 0)
        f.state.todayEnd(reason: "owner")
        #expect(f.log.ended() == [.object(["dayKey": .string("2027-01-15"), "reason": .string("owner")])])
        #expect(f.state.todayPendingEnds.count == 1)
        #expect(TodayStore.loadEnded(root: f.root)?.count == 1)
        // Any request or tick within the minute sends nothing more (no ping-pong with today.state).
        _ = await request(f, "today.state")
        f.state.todayTick()
        #expect(f.log.ended().count == 1)
        // Unacknowledged after a minute: sent again.
        f.log.now = f.log.now.addingTimeInterval(61)
        f.state.todayTick()
        #expect(f.log.ended().count == 2)
        // The acknowledgement itself sends nothing; then nothing is left.
        f.log.now = f.log.now.addingTimeInterval(61)
        _ = await request(f, "today.endsReceived", ["dayKeys": .array([.string("2027-01-15"), .string("1999-01-01")])])
        #expect(f.log.ended().count == 2)
        #expect(f.state.todayPendingEnds.isEmpty)
        #expect(TodayStore.loadEnded(root: f.root) == nil)
        f.state.todayTick()
        #expect(f.log.ended().count == 2)
        #expect(await request(f, "today.endsReceived", ["dayKeys": .string("x")])["ok"] == .bool(false))
    }

    /// The ended day leaves `today.json` at once (no debounce), so a crash can't bring it back.
    @Test func endRemovesTodayFileAtOnce() async throws {
        let f = try await make()
        defer { finish(f) }
        f.state.todayStart(plan: [TodayItem(kind: .line, title: "One")], current: 0)
        f.state.flushSaves()
        #expect(TodayStore.load(root: f.root) != nil)
        f.state.todayEnd(reason: "owner")
        #expect(TodayStore.load(root: f.root) == nil)   // before any flush
    }

    /// An ended day that can't be written ends nothing: the day and today.json stay.
    @Test func endThatCantBeKeptKeepsTheDay() async throws {
        let f = try await make()
        defer { finish(f) }
        f.state.todayStart(plan: [TodayItem(kind: .line, title: "One")], current: 0)
        f.state.flushSaves()
        // A folder where today-ended.json goes: the atomic write fails.
        try FileManager.default.createDirectory(at: f.root.appending(path: "today-ended.json"), withIntermediateDirectories: true)
        f.state.todayEnd(reason: "owner")
        #expect(f.state.today != nil)
        #expect(f.state.todayPendingEnds.isEmpty)
        #expect(TodayStore.load(root: f.root) != nil)
        #expect(f.log.ended().isEmpty)
        let answer = await request(f, "today.endDay")
        #expect(answer["ok"] == .bool(false))
        #expect(f.state.today != nil)
    }

    @Test func unreadableFileIsMovedAside() async throws {
        MainRunLoopGuard.start
        let root = TestAppState.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let garbage = Data("{not json".utf8)
        try garbage.write(to: root.appending(path: "today.json"))
        let state = TestAppState.make(root: root)
        defer { TestAppState.shutDown(state) }
        #expect(state.today == nil)
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        let aside = try #require(names.first { $0.hasPrefix("today.json.unreadable-") })
        state.todayStart(plan: [TodayItem(kind: .line, title: "New")], current: 0)
        state.flushSaves()
        #expect(TodayStore.load(root: root)?.items.first?.title == "New")
        #expect(try Data(contentsOf: root.appending(path: aside)) == garbage)
    }

    @Test func heldBannersPostedAtDayEnd() async throws {
        let f = try await make()
        defer { finish(f) }
        let backend = InboxNotifierTests.FakeBackend()
        backend.status = .allowed
        let notifier = InboxNotifier(onOpen: { _ in }, backend: backend)
        f.state.installNotifier(notifier)
        f.state.todayStart(plan: [TodayItem(kind: .topic(f.alpha), title: "Alpha topic")], current: 0)

        // A terminal outside the current item finishes: no banner, no Dock count, but the entry stays.
        f.state.inbox.terminalSignal(record(.done), tabID: f.looseTerm, spaceID: f.workID, foregroundProgram: "claude")
        await notifier.settle()
        let entry = try #require(f.state.inbox.inbox.visible.first { $0.tabID == f.looseTerm })
        #expect(backend.posted.isEmpty)
        #expect(f.state.today?.heldEntryIDs == [entry.id])
        #expect((backend.badges.last ?? nil) == nil)

        f.state.todayEnd(reason: "owner")
        await notifier.settle()
        #expect(backend.posted.map(\.id) == [entry.id.uuidString])
        #expect(backend.badges.last == "1")
        #expect(f.log.ended() == [.object(["dayKey": .string("2027-01-15"), "reason": .string("owner")])])
    }

    /// Owner decision (2026-12-11): a day that ends by itself (04:00, or an old day at launch)
    /// posts no held banners; the entries stay in the inbox and the Dock count follows.
    @Test(arguments: ["boundary", "launch"])
    func heldBannersStayQuietWhenTheDayEndsByItself(reason: String) async throws {
        let f = try await make()
        defer { finish(f) }
        let backend = InboxNotifierTests.FakeBackend()
        backend.status = .allowed
        let notifier = InboxNotifier(onOpen: { _ in }, backend: backend)
        f.state.installNotifier(notifier)
        f.state.todayStart(plan: [TodayItem(kind: .topic(f.alpha), title: "Alpha topic")], current: 0)
        f.state.inbox.terminalSignal(record(.done), tabID: f.looseTerm, spaceID: f.workID, foregroundProgram: "claude")
        await notifier.settle()
        let entry = try #require(f.state.inbox.inbox.visible.first { $0.tabID == f.looseTerm })
        #expect(f.state.today?.heldEntryIDs == [entry.id])

        f.state.todayEnd(reason: reason)
        await notifier.settle()
        #expect(f.state.today == nil)
        #expect(backend.posted.isEmpty)
        #expect(f.state.inbox.inbox.visible.contains { $0.id == entry.id })
        #expect(backend.badges.last == "1")
        #expect(f.log.ended() == [.object(["dayKey": .string("2027-01-15"), "reason": .string(reason)])])
    }

    /// The Dock count follows the hold rule as the day starts, moves on and ends.
    @Test func dockCountFollowsTheDay() async throws {
        let f = try await make()
        defer { finish(f) }
        let backend = InboxNotifierTests.FakeBackend()
        backend.status = .allowed
        let notifier = InboxNotifier(onOpen: { _ in }, backend: backend)
        f.state.installNotifier(notifier)
        f.state.inbox.terminalSignal(record(.done), tabID: f.looseTerm, spaceID: f.workID, foregroundProgram: "claude")
        await notifier.settle()
        #expect(backend.badges.last == "1")
        f.state.todayStart(plan: [TodayItem(kind: .topic(f.alpha), title: "Alpha topic")], current: 0)
        await notifier.settle()
        #expect((backend.badges.last ?? nil) == nil)
        f.state.todayEnd(reason: "owner")
        await notifier.settle()
        #expect(backend.badges.last == "1")
    }

    // MARK: - The current item

    @Test func currentChangedIsDebounced() async throws {
        let f = try await make()
        defer { finish(f) }
        f.state.todayStart(plan: [TodayItem(kind: .topic(f.alpha), title: "Alpha topic"),
                                  TodayItem(kind: .line, title: "Two")], current: 0)
        let itemID = try #require(f.state.todayCurrentItem?.id)
        let start = f.log.now
        func signal(_ s: ProgramState, at seconds: TimeInterval) async throws {
            f.log.now = start.addingTimeInterval(seconds)
            f.state.inbox.terminalSignal(record(s), tabID: f.alphaTerm, spaceID: f.workID, foregroundProgram: "claude")
            try await waitUntil("the change to be seen") { f.state.todayWatch.pendingSince == f.log.now }
        }
        func check(at seconds: TimeInterval) {
            f.log.now = start.addingTimeInterval(seconds)
            f.state.checkTodayCurrent()
        }
        try await signal(.working, at: 0)
        try await signal(.done, at: 10)
        check(at: 39)
        #expect(f.log.of("currentChanged").isEmpty)
        check(at: 40)
        #expect(f.log.of("currentChanged") == [.object(["itemID": .string(itemID.uuidString)])])

        // A change in a terminal of no day item is not watched.
        f.state.inbox.terminalSignal(record(.working), tabID: f.looseTerm, spaceID: f.workID, foregroundProgram: "claude")
        check(at: 200)
        #expect(f.log.of("currentChanged").count == 1)

        // At most 6 an hour: the seventh waits until the hour has room.
        var t: TimeInterval = 300
        for i in 0..<6 {
            try await signal(i % 2 == 0 ? .working : .done, at: t)
            check(at: t + 30)
            t += 60
        }
        #expect(f.log.of("currentChanged").count == 6)
        check(at: 40 + 3600)   // the first send leaves the hour
        #expect(f.log.of("currentChanged").count == 7)

        // Moving to another item takes a new baseline: no event for the move itself.
        f.state.todayAdvance(by: .owner)
        check(at: 8000)
        #expect(f.log.of("currentChanged").count == 7)
    }

    @Test func todayGoEntersTheTopic() async throws {
        let f = try await make()
        defer { finish(f) }
        f.state.todayStart(plan: [TodayItem(kind: .topic(f.alpha), title: "Alpha topic"),
                                  TodayItem(kind: .line, title: "Line")], current: 0)
        f.state.todayGo()
        #expect(f.state.selectedTopic(in: nil)?.id == f.alpha)
        // A plain line goes nowhere.
        f.state.todayAdvance(by: .owner)
        let selected = f.state.space(f.workID)?.selectedTabID
        f.state.todayGo()
        #expect(f.state.space(f.workID)?.selectedTabID == selected)
    }

    // MARK: - Requests

    @Test func stateFactsConnectorsAndClose() async throws {
        let f = try await make()
        defer { finish(f) }
        f.state.updateSettings { $0.todayConnectors = ["https://second.example/mcp"] }
        var s = await request(f, "today.state")
        #expect(s["ok"] == .bool(true))
        #expect(s["day"] == .null)
        #expect(s["dayKey"] == .string("2027-01-15"))
        #expect(s["connectors"] == .array([.string("https://second.example/mcp")]))
        f.state.todayStart(plan: [TodayItem(kind: .topic(f.alpha), title: "Alpha topic")], current: 0)
        s = await request(f, "today.state")
        guard case .object(let day)? = s["day"] else { Issue.record("no day"); return }
        #expect(day["current"] == .number(0))

        let facts = await request(f, "today.facts")
        #expect(facts["ok"] == .bool(true))
        guard case .array(let topics)? = facts["topics"] else { Issue.record("no topics"); return }
        #expect(topics.count == 2)

        let many: [JSONValue] = (0..<80).map { .object(["name": .string("c\($0)"), "url": .string("https://c\($0).example/mcp")]) }
        let r = await request(f, "today.reportConnectors", ["connectors": .array(many)])
        #expect(r["ok"] == .bool(true))
        #expect(f.state.todayReportedConnectors.count == 50)
        #expect(await request(f, "today.reportConnectors", ["connectors": .string("x")])["ok"] == .bool(false))

        // Close: as the overview's X, with the undo strip; a closed or unknown topic is refused.
        let closed = await request(f, "today.closeTopic", ["topicID": .string(f.beta.uuidString)])
        #expect(closed["ok"] == .bool(true))
        #expect(f.state.threads.threads.first { $0.id == f.beta }?.path.hasPrefix(ThreadFolder.closedFolder + "/") == true)
        #expect(f.state.overview.closedStrip?.id == f.beta)
        #expect(await request(f, "today.closeTopic", ["topicID": .string(f.beta.uuidString)])["ok"] == .bool(false))
        #expect(await request(f, "today.closeTopic", ["topicID": .string(UUID().uuidString)])["ok"] == .bool(false))

        // The current topic closed elsewhere: still the current item, marked closed.
        let alphaClosed = await request(f, "today.closeTopic", ["topicID": .string(f.alpha.uuidString)])
        #expect(alphaClosed["ok"] == .bool(true))
        #expect(f.state.todayCurrentClosed)

        let ended = await request(f, "today.endDay")
        #expect(ended["ok"] == .bool(true))
        #expect(f.state.today == nil)
        #expect(f.log.ended().first == .object(["dayKey": .string("2027-01-15"), "reason": .string("owner")]))
        #expect(await request(f, "today.nope")["ok"] == .bool(false))
    }

    // MARK: - Today's program

    /// Today runs as the plugin's own untagged program: whatever Space has an account folder, it
    /// gets no `CLAUDE_CONFIG_DIR` (the default, personal account).
    @Test(.enabled(if: hasBun, "Vendor/bun/bun is missing (run scripts/fetch-bun.sh)"), .timeLimit(.minutes(2)))
    func todayProgramHasNoConfigDir() async throws {
        MainRunLoopGuard.start
        let fm = FileManager.default
        let pluginsRoot = URL(filePath: "/private/tmp/sg-tdp-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: pluginsRoot) }
        let pluginsPaths = Paths(root: pluginsRoot)
        let plugin = pluginsPaths.pluginsDirectory.appending(path: "todayenv", directoryHint: .isDirectory)
        try fm.createDirectory(at: plugin, withIntermediateDirectories: true)
        let program = pluginsRoot.appending(path: "fixture-program")
        try fm.copyItem(at: echoProgram, to: program)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        func write(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: plugin.appending(path: path)) }
        try write("plugin.json", """
            {"id": "todayenv", "name": "Today Env", "version": "1.0.0", "description": "A test plugin.",
             "author": "Tests", "background": "background.ts",
             "panel": {"page": "panel.html", "title": "Today"},
             "permissions": {"programs": ["fixture"], "browser": true, "topics": true, "today": true}}
            """)
        try write("panel.html", "<!doctype html><html><head><title>t</title></head><body></body></html>")
        try write("background.ts", """
            import { singularity } from "singularity";
            let text = ""; let done = false; let error: string | null = null;
            singularity.onPageMessage(async ({ payload }) => {
              const p = payload as any;
              if (p.start) {
                const run = singularity.spawn("fixture", ["env"], {});
                run.on("error", (e: Error) => { error = e.message; });
                run.on("exit", () => { done = true; });
                run.stdout.on("data", (c: Buffer) => { text += c.toString(); });
                return { started: true };
              }
              return { text, done, error };
            });
            """)
        let scan = PluginScan.scan(folder: plugin)
        let manifest = try #require(scan.validManifest)
        let snapshot = try #require(scan.snapshot)
        try PluginStateStore(file: pluginsPaths.pluginStateFile).save(["todayenv": PluginApproval(
            fingerprint: snapshot.fingerprint, permissions: manifest.permissions, commandPaths: ["fixture": program.path],
            enabledSpaces: [], developmentMode: false, approvedAt: Date(), fileHashes: snapshot.fileHashes)])

        let root = TestAppState.makeRoot()
        defer { try? fm.removeItem(at: root) }
        var gwb = Space(name: "gwb", slug: "gwb", colorHex: "#5E81F4", workingDirectory: "~")
        gwb.topicsEnabled = true
        gwb.claudeConfigFolder = "~/claude-gwb"
        try SpaceStore(paths: Paths(root: root)).save(gwb)
        let manager = PluginManager(paths: pluginsPaths, runtime: bunPath, host: hostScript,
                                    programs: .live(environment: [:], loginPath: { "/usr/bin:/bin" }))
        let state = TestAppState.make(root: root, plugins: manager)
        defer { manager.terminateAll(); TestAppState.shutDown(state) }
        #expect(state.spaces.contains { $0.claudeConfigFolder == "~/claude-gwb" })
        manager.start()
        try await waitUntil("the plugin to run", limit: .seconds(20)) { manager.plugin("todayenv")?.runState == .running }
        _ = await manager.sendFromPanel(pluginID: "todayenv", payload: .object(["start": .bool(true)]))
        var output = ""
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            guard case .object(let r)? = await manager.sendFromPanel(pluginID: "todayenv", payload: .object([:])) else { break }
            if case .string(let e)? = r["error"] { Issue.record("program refused: \(e)"); break }
            if r["done"] == .bool(true), case .string(let t)? = r["text"] { output = t; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(output.contains("CLAUDE_AGENT_SDK_CLIENT_APP="))   // the environment was printed
        #expect(!output.contains("CLAUDE_CONFIG_DIR"))
    }

    // MARK: settings (Settings → General → Today)

    @Test func reportedConnectorsShowAsCheckboxes() throws {
        let root = TestAppState.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let state = TestAppState.make(root: root)
        defer { TestAppState.shutDown(state) }
        #expect(state.todayConnectorChecklist().showsHint)
        #expect(TodayConnectorChecklist.hint == "Open Today once to list its connectors.")
        state.todayReportedConnectors = [ReportedConnector(name: "Slack", url: "https://mcp.slack.com/mcp"),
                                         ReportedConnector(name: "Mail", url: "https://mail.example/mcp")]
        state.updateSettings { $0.todayConnectors = ["https://mail.example/mcp", "https://other.example/*"] }
        var list = state.todayConnectorChecklist()
        #expect(!list.showsHint)
        #expect(list.rows.map(\.checked) == [false, true])
        #expect(list.freeText == "https://other.example/*")
        list.setChecked("https://mcp.slack.com/mcp", true)
        state.setTodayConnectors(list)
        #expect(state.settings.todayConnectors == ["https://mcp.slack.com/mcp", "https://mail.example/mcp", "https://other.example/*"])
    }

    /// The free-text patterns are saved only once committed: a half-typed `https://*` is never
    /// live; a checkbox saves at once with the committed text; a rebuilt list keeps the draft.
    @Test func freeTextPatternsSaveOnCommit() throws {
        let root = TestAppState.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let state = TestAppState.make(root: root)
        defer { TestAppState.shutDown(state) }
        state.todayReportedConnectors = [ReportedConnector(name: "Slack", url: "https://mcp.slack.com/mcp")]
        state.updateSettings { $0.todayConnectors = ["https://other.example/*"] }
        var list = state.todayConnectorChecklist()
        list.freeText = "https://other.example/*\nhttps://*"
        #expect(list.patterns == ["https://other.example/*"])
        // A checkbox while the draft is half-typed: saved with the committed text only.
        list.setChecked("https://mcp.slack.com/mcp", true)
        state.setTodayConnectors(list)
        #expect(state.settings.todayConnectors == ["https://mcp.slack.com/mcp", "https://other.example/*"])
        // Today reports again: the draft stays in the field, still not saved.
        let rebuilt = state.todayConnectorChecklist(keepingDraftOf: list)
        #expect(rebuilt.freeText == "https://other.example/*\nhttps://*")
        #expect(rebuilt.patterns == ["https://mcp.slack.com/mcp", "https://other.example/*"])
        // Committed (focus left the field): now it is saved.
        list.freeText = "https://other.example/*\nhttps://mcp.linear.app/*"
        list.commitFreeText()
        state.setTodayConnectors(list)
        #expect(state.settings.todayConnectors == ["https://mcp.slack.com/mcp", "https://other.example/*", "https://mcp.linear.app/*"])
    }

    @Test func hourLimitIsSaved() throws {
        let root = TestAppState.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let state = TestAppState.make(root: root)
        defer { TestAppState.shutDown(state) }
        #expect(state.settings.todayHourLimit == 4)
        state.setTodayHourLimit(5.5)
        #expect(state.settings.todayHourLimit == 5.5)
        state.setTodayHourLimit(40)
        #expect(state.settings.todayHourLimit == 12)
        state.setTodayHourLimit(0)
        #expect(state.settings.todayHourLimit == 1)
    }
}
}

private extension JSONValue {
    var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }
}
