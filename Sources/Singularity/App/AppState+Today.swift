import AppKit
import OSLog
import SingularityCore

let todayLog = Logger(subsystem: "dev.roosa.Singularity", category: "today")

/// Who moved the day on: the owner (the Now line's Done) or Today (the plugin's `today.advance`,
/// after the owner said yes in its panel).
enum TodayAdvancer: String {
    case owner, today
}

/// The current topic's facts as last seen (a clock-free signature: the thread's fields and its
/// terminals' board states), and the change waiting to be told as `currentChanged`.
struct TodayCurrentWatch {
    /// A change is told after this many seconds without another.
    static let quiet: TimeInterval = 30
    /// At most this many `currentChanged` a rolling hour; more wait until the hour has room.
    static let perHour = 6

    var itemID: UUID?
    var signature: String?
    var pendingSince: Date?
    var sent: [Date] = []
}

/// The day in the app (spec `2026-12-11-today-design.md`): the app owns the day. It holds the plan
/// and the current item (Core `TodayDay`, kept in `<root>/today.json`), counts active hours on a
/// 30 s tick (the leave machine's timer), gives the hour-limit notices, ends the day (by the owner,
/// at the 04:00 boundary, or at a launch on a later day), posts the banners it held only when the owner ended it, and answers
/// the plugin's `today.*` requests (`PluginManager.answerTodayRequest` checked `today` first).
///
/// Events go out through `PluginManager.sendTodayEvent`: `dayStarted {dayKey}`, `currentChanged
/// {itemID}`, `advanced {itemID, nextItemID, by}`, `limit` / `over {activeMinutes}`, `dayEnded
/// {dayKey, reason, day}`. With no plugin running they go nowhere: the Now line still works.
/// Logs carry kinds, ids and counts, never titles or facts.
extension AppState {
    static let todayTickSeconds: TimeInterval = 30

    // MARK: - Reading

    /// The item the Now line shows; nil without a day or with nothing next.
    var todayCurrentItem: TodayItem? {
        guard let day = today, let current = day.current, day.items.indices.contains(current) else { return nil }
        return day.items[current]
    }

    /// The current item is a topic that is no longer open (closed, its folder or Space gone, Topics
    /// off). False before the threads folder's first read, when nothing is known yet.
    var todayCurrentClosed: Bool {
        guard case .topic(let id)? = todayCurrentItem?.kind, threads.hasScanned else { return false }
        return topicProgramContext(id) == nil
    }

    // MARK: - Starting, advancing, ending

    /// Sets the day's plan; the start of a day when none runs (`dayStarted`). A plan given again the
    /// same day keeps the ids and done marks of the items it repeats (the same topic, or a line with
    /// the same title).
    func todayStart(plan: [TodayItem], current: Int?) {
        let now = todayClock()
        if let day = today, day.isOver(now: now, calendar: todayCalendar) {
            todayEnd(reason: "boundary")
            // The ended day couldn't be kept (its file failed): it isn't overwritten by a new one.
            guard today == nil else { return }
        }
        let starting = today == nil
        var day = today ?? TodayDay(dayKey: TodayDay.dayKey(for: now, calendar: todayCalendar), startedAt: now)
        day.setPlan(Self.keepingDone(plan, from: day.items), current: current)
        today = day
        if starting {
            todayLastTick = now
            todayLog.info("Day started: \(day.items.count, privacy: .public) items")
            plugins.sendTodayEvent(kind: "dayStarted", payload: .object(["dayKey": .string(day.dayKey)]))
        }
        todayCurrentMayHaveMoved()
    }

    /// Marks the current item done and moves to the next one not done (none: the day runs on with
    /// nothing next). Works with no plugin at all: the app owns the day.
    func todayAdvance(by advancer: TodayAdvancer) {
        guard var day = today else { return }
        let finished = todayCurrentItem?.id
        let next = day.advance(now: todayClock())
        today = day
        todayCurrentMayHaveMoved()
        todayLog.info("Advanced by \(advancer.rawValue, privacy: .public)")
        plugins.sendTodayEvent(kind: "advanced", payload: .object([
            "itemID": finished.map { .string($0.uuidString) } ?? .null,
            "nextItemID": next.map { .string($0.id.uuidString) } ?? .null,
            "by": .string(advancer.rawValue),
        ]))
    }

    /// Ends the day (`reason`: "owner", "boundary" or "launch"): the day goes on the ended list (on
    /// disk); when the owner ended it ("owner": End Day, Today's `end_day`) the banners it held that
    /// are still in the inbox are posted now, while a day that ends by itself ("boundary", "launch")
    /// posts none and its entries simply stay in the inbox (owner decision 2026-12-11); either way
    /// the Dock count follows again,
    /// `today.json` goes (at once, not on the debounce), and `dayEnded` is sent now if a plugin
    /// hears, else later. When the ended day can't be written, nothing ends: the day and
    /// `today.json` stay, and the next tick or click tries again.
    func todayEnd(reason: String) {
        guard let day = today else { return }
        // On the waiting list (and on disk) before today.json goes; sent below when a plugin hears.
        guard queueTodayEnd(day, reason: reason) else {
            todayPendingEnds.removeLast()
            todayLog.error("The day was not ended: the ended day couldn't be kept")
            return
        }
        let held = Set(day.heldEntryIDs)
        // Only a day the owner ended posts what it held; one that ended by itself stays quiet.
        let release = reason == "owner" ? inbox.inbox.visible.filter { held.contains($0.id) } : []
        today = nil
        removeTodayFileNow()
        todayWatch = TodayCurrentWatch()
        todayCurrentCheck?.cancel()
        todayCurrentCheck = nil
        for entry in release where inboxEntryAnnounces(entry) {
            inboxNotifier?.post(entry, spaceName: space(entry.spaceID)?.name ?? "")
        }
        inbox.onChange()
        todayLog.info("Day ended (\(reason, privacy: .public)): \(release.count, privacy: .public) held banners posted")
        deliverPendingTodayEnd()
    }

    /// `today.json` goes now, not on the debounce: a crash before the save can't bring an ended
    /// day back (its end is already in `today-ended.json`).
    private func removeTodayFileNow() {
        do {
            try TodayStore.remove(root: paths.root)
            todayFileDirty = false
        } catch {
            todayLog.error("Could not remove today.json: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Puts an ended day on the waiting list and writes `today-ended.json` (atomically) before the
    /// caller lets `today.json` go: its `dayEnded` survives a time with no plugin and a quit.
    /// False when the file couldn't be written (the day still waits in memory).
    @discardableResult
    private func queueTodayEnd(_ day: TodayDay, reason: String) -> Bool {
        todayPendingEnds.append(TodayEndedDay(day: day, reason: reason))
        do {
            try TodayStore.saveEnded(todayPendingEnds, root: paths.root)
            return true
        } catch {
            todayLog.error("Could not keep the ended day: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// The owner's click on the Now line's name: shows the current topic in the front window (the
    /// owner switches, never Today). A plain line, or a topic no longer open, goes nowhere.
    func todayGo() {
        guard case .topic(let id)? = todayCurrentItem?.kind, topicProgramContext(id) != nil else { return }
        closeWelcome()
        enterTopic(id, in: nil)
    }

    /// `dayEnded`'s payload: the key, why, and the ended day itself (as `today.state` gave it), since
    /// `today` is nil by the time the plugin writes the diary's end.
    private static func todayEndedPayload(_ day: TodayDay, reason: String, limitHours: Double) -> JSONValue {
        .object(["dayKey": .string(day.dayKey), "reason": .string(reason),
                 "day": TodayFacts.dayJSON(day, limitHours: limitHours)])
    }

    /// The new plan with the ids and done marks of the old items it repeats.
    private static func keepingDone(_ plan: [TodayItem], from old: [TodayItem]) -> [TodayItem] {
        var unused = old
        return plan.map { item in
            guard let index = unused.firstIndex(where: { previous in
                switch (previous.kind, item.kind) {
                case (.topic(let a), .topic(let b)): return a == b
                case (.line, .line): return previous.title == item.title
                default: return false
                }
            }) else { return item }
            let previous = unused.remove(at: index)
            var kept = item
            kept.id = previous.id
            kept.doneAt = previous.doneAt
            return kept
        }
    }

    /// After the plan or the current item changed: a new baseline for the watch (a move is no
    /// change of facts) and the Dock count again (what is held depends on the current topic).
    private func todayCurrentMayHaveMoved() {
        todayCurrentSeen(todayCurrentFacts())
        inbox.onChange()
    }

    // MARK: - Launch and the tick

    /// At launch: the day an earlier run saved. One from an earlier day (04:00 boundary) is ended
    /// now ("launch"); its `dayEnded` waits for a plugin that can hear it (`deliverPendingTodayEnd`),
    /// kept in `today-ended.json` until then, so a quit before any plugin runs loses no diary end.
    /// A file that exists but can't be read is moved aside first, so nothing overwrites it.
    func loadToday() {
        let now = todayClock()
        let aside = TodayStore.moveAsideIfUnreadable(root: paths.root, now: now)
        if !aside.isEmpty { todayLog.error("Moved \(aside.count, privacy: .public) unreadable Today files aside") }
        todayPendingEnds = TodayStore.loadEnded(root: paths.root) ?? []
        guard let saved = TodayStore.load(root: paths.root) else { return }
        if saved.isOver(now: now, calendar: todayCalendar) {
            // Kept as an ended day first; only then may today.json go.
            guard queueTodayEnd(saved, reason: "launch") else {
                todayPendingEnds.removeLast()
                return   // today.json stays; the next launch tries again
            }
            // Nothing is held in a fresh inbox, so there is nothing to post; only the file goes, now.
            removeTodayFileNow()
            todayLog.info("A day from an earlier launch ended")
        } else {
            today = saved
            todayLastTick = now
        }
    }

    /// A told `dayEnded` that no plugin acknowledged is sent again after this many seconds.
    static let todayEndResendSeconds: TimeInterval = 60

    /// Sends the `dayEnded` of every waiting ended day, oldest first, once a plugin with `today`
    /// runs (or a test's sink listens): at once from `todayEnd` when one runs, else at a later tick
    /// or `today.*` request. They stay on the list (and in `today-ended.json`) until the plugin
    /// acknowledges them (`today.endsReceived`, once it saved them); one not acknowledged is sent
    /// again at most once a minute (`todayEndResendSeconds`). The plugin dedupes by day key, so a
    /// second delivery is harmless.
    func deliverPendingTodayEnd() {
        guard !todayPendingEnds.isEmpty,
              plugins.todayEventSink != nil || !plugins.pluginsWithToday().isEmpty else { return }
        let now = todayClock()
        for item in todayPendingEnds {
            // One ended day (a day key can end twice: a day started again after an End Day).
            let key = "\(item.day.dayKey) \(item.day.startedAt.timeIntervalSince1970)"
            if let sent = todayEndSentAt[key], now.timeIntervalSince(sent) < Self.todayEndResendSeconds { continue }
            todayEndSentAt[key] = now
            plugins.sendTodayEvent(kind: "dayEnded",
                                   payload: Self.todayEndedPayload(item.day, reason: item.reason, limitHours: settings.todayHourLimit))
        }
    }

    /// `today.endsReceived {dayKeys}`: the plugin saved these ended days; they leave the list and
    /// `today-ended.json`. A key that isn't waiting is ignored.
    private func todayEndsReceived(_ fields: [String: JSONValue]) -> JSONValue {
        guard case .array(let list)? = fields["dayKeys"] else {
            return .object(["ok": .bool(false), "error": .string("dayKeys must be a list of day keys")])
        }
        let keys = Set(list.prefix(100).compactMap { value -> String? in
            if case .string(let key) = value { return key }
            return nil
        })
        let before = todayPendingEnds.count
        todayPendingEnds.removeAll { keys.contains($0.day.dayKey) }
        todayEndSentAt = todayEndSentAt.filter { entry in !keys.contains(String(entry.key.prefix { $0 != " " })) }
        let removed = before - todayPendingEnds.count
        if removed > 0 {
            do {
                try TodayStore.saveEnded(todayPendingEnds, root: paths.root)
            } catch {
                todayLog.error("Could not remove the acknowledged ended days: \(error.localizedDescription, privacy: .public)")
            }
            todayLog.info("Ended days acknowledged: \(removed, privacy: .public)")
        }
        return .object(["ok": .bool(true), "removed": .number(Double(removed))])
    }

    /// Every 30 s (with the leave machine's tick): the 04:00 boundary, active time (only while
    /// Singularity is the active app and the owner gave input in the last minute; at most one interval per tick, so waking the Mac adds
    /// no hours), the hour-limit notices, and a waiting `currentChanged`.
    func todayTick() {
        let now = todayClock()
        let last = todayLastTick
        todayLastTick = now
        deliverPendingTodayEnd()
        guard var day = today else { return }
        if day.isOver(now: now, calendar: todayCalendar) {
            todayEnd(reason: "boundary")
            return
        }
        let elapsed = min(max(0, now.timeIntervalSince(last ?? now)), Self.todayTickSeconds)
        // Only time in Singularity counts: breaks and meetings in other apps don't (as leave notes).
        if inbox.appIsActive() {
            day.addActivity(elapsed: elapsed, idleSeconds: secondsSinceInput())
        }
        let notice = day.dueNotice(now: now, limitHours: settings.todayHourLimit)
        if day != today { today = day }
        if let notice {
            let kind = notice == .limit ? "limit" : "over"
            todayLog.info("Hour notice: \(kind, privacy: .public)")
            plugins.sendTodayEvent(kind: kind, payload: .object(["activeMinutes": .number((day.activeSeconds / 60).rounded(.down))]))
        }
        checkTodayCurrent()
    }

    // MARK: - The current topic's facts

    /// Watches the current topic's facts the way `watchTopicStrips` watches the strips: whenever
    /// the day, the threads or the board change, the signature is read again; only a real change of
    /// it counts.
    func watchTodayCurrent() {
        let seen = withObservationTracking {
            todayCurrentFacts()
        } onChange: { [weak self] in
            Task { @MainActor in self?.watchTodayCurrent() }
        }
        todayCurrentSeen(seen)
    }

    /// The current item (a topic) and its facts' signature: the thread's fields, "Where I left
    /// off" and place, and its terminals' board states (never "since", which moves with the clock).
    private func todayCurrentFacts() -> (item: UUID, signature: String)? {
        // Read whatever happens, so a later change is seen.
        _ = today
        _ = threads.threads
        _ = inbox.boardRevision
        guard threads.hasScanned, let item = todayCurrentItem, case .topic(let id) = item.kind else { return nil }
        guard let thread = threads.threads.first(where: { $0.id == id }) else { return (item.id, "gone") }
        var parts = thread.fields.values.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.rawValue)=\($0.value)" }
        parts.append("left-off=\(thread.leftOff ?? "")")
        parts.append("path=\(thread.path)")
        if case .resolved(let spaceID, _) = thread.pointer, let tabs = topicTabIDs(id, spaceID: spaceID) {
            for tab in tabs.sorted(by: { $0.uuidString < $1.uuidString }) {
                if let row = inbox.board.row(tab) { parts.append("\(tab.uuidString)=\(row.state.rawValue)") }
            }
        }
        return (item.id, parts.joined(separator: "\n"))
    }

    private func todayCurrentSeen(_ seen: (item: UUID, signature: String)?) {
        guard let seen else {
            todayWatch.itemID = nil
            todayWatch.signature = nil
            todayWatch.pendingSince = nil
            return
        }
        if seen.item != todayWatch.itemID {
            todayWatch.itemID = seen.item
            todayWatch.signature = seen.signature
            todayWatch.pendingSince = nil
            return
        }
        guard seen.signature != todayWatch.signature else { return }
        todayWatch.signature = seen.signature
        todayWatch.pendingSince = todayClock()
        todayCurrentCheck?.cancel()
        todayCurrentCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(TodayCurrentWatch.quiet))
            guard !Task.isCancelled else { return }
            self?.checkTodayCurrent()
        }
    }

    /// Sends `currentChanged` once the change has been quiet 30 s, at most 6 a rolling hour; one
    /// over that waits (checked again at the next tick).
    func checkTodayCurrent() {
        guard let since = todayWatch.pendingSince, let item = todayWatch.itemID else { return }
        let now = todayClock()
        guard now.timeIntervalSince(since) >= TodayCurrentWatch.quiet else { return }
        todayWatch.sent.removeAll { now.timeIntervalSince($0) >= 3600 }
        guard todayWatch.sent.count < TodayCurrentWatch.perHour else { return }
        todayWatch.sent.append(now)
        todayWatch.pendingSince = nil
        plugins.sendTodayEvent(kind: "currentChanged", payload: .object(["itemID": .string(item.uuidString)]))
    }

    // MARK: - The plugin's requests

    /// `singularity.today.*` for a plugin approved with `today` (checked by `PluginManager`).
    /// Everything the plugin sends is checked here; answers are `{ok: true, …}` or `{ok: false, error}`.
    func answerTodayRequest(pluginID: String, name: String, fields: [String: JSONValue]) async -> JSONValue {
        func refuse(_ why: String) -> JSONValue { .object(["ok": .bool(false), "error": .string(why)]) }
        // Not from inside the acknowledgement itself.
        if name != "today.endsReceived" { deliverPendingTodayEnd() }
        switch name {
        case "today.facts":
            guard case .object(var facts) = todayFacts() else { return refuse("no facts") }
            facts["ok"] = .bool(true)
            return .object(facts)
        case "today.state":
            return todayState()
        case "today.setPlan":
            switch todayPlan(from: fields) {
            case .failure(let problem): return refuse(problem.text)
            case .success(let (items, current)):
                todayStart(plan: items, current: current)
                return todayState()
            }
        case "today.advance":
            guard today != nil else { return refuse("no day is running") }
            todayAdvance(by: .today)
            return todayState()
        case "today.endDay":
            guard today != nil else { return refuse("no day is running") }
            todayEnd(reason: "owner")
            return today == nil ? .object(["ok": .bool(true)]) : refuse("the day couldn't be ended: its end couldn't be kept")
        case "today.reportConnectors":
            guard case .array(let list)? = fields["connectors"] else { return refuse("connectors must be a list of {name, url}") }
            let given: [(name: String, url: String)] = list.prefix(500).compactMap { entry in
                guard case .object(let item) = entry, case .string(let url)? = item["url"] else { return nil }
                if case .string(let name)? = item["name"] { return (name, url) }
                return ("", url)
            }
            todayReportedConnectors = TopicCards.cleanConnectors(given)
            return .object(["ok": .bool(true), "kept": .number(Double(todayReportedConnectors.count))])
        case "today.closeTopic":
            return await todayCloseTopic(fields)
        case "today.endsReceived":
            return todayEndsReceived(fields)
        default:
            return refuse("unknown request")
        }
    }

    /// `today.state`: the day (as `today.facts` gives it), its key (today's when none runs), the
    /// hour limit and the connectors the owner chose for Today.
    func todayState() -> JSONValue {
        let key = today?.dayKey ?? TodayDay.dayKey(for: todayClock(), calendar: todayCalendar)
        return .object([
            "ok": .bool(true),
            "day": TodayFacts.dayJSON(today, limitHours: settings.todayHourLimit),
            "dayKey": .string(key),
            "currentClosed": .bool(todayCurrentClosed),
            "limitHours": .number(settings.todayHourLimit),
            "connectors": .array(settings.todayConnectors.map { .string($0) }),
        ])
    }

    /// `today.facts`: every open topic of every Space with Topics on, with its terminals' states
    /// and the kinds of what waits in the inbox (never an entry's text).
    private func todayFacts() -> JSONValue {
        var waiting: [UUID: [String]] = [:]
        for entry in inbox.inbox.visible {
            guard let tab = entry.tabID else { continue }
            waiting[tab, default: []].append(Self.todayKindName(entry.kind))
        }
        let board = inbox.board
        return TodayFacts.make(spaces: spaces, threads: threads.threads,
                               board: { tab in board.row(tab).map { ($0.state.rawValue, $0.since) } },
                               waiting: { waiting[$0] ?? [] },
                               day: today, now: todayClock(), limitHours: settings.todayHourLimit)
    }

    private static func todayKindName(_ kind: InboxKind) -> String {
        switch kind {
        case .question: "question"
        case .permission: "permission"
        case .approval: "approval"
        case .waiting: "waiting"
        case .done: "done"
        case .site: "site"
        }
    }

    struct TodayPlanProblem: Error { let text: String }

    /// A `setPlan`'s items and current index, checked: at most 12, only topics (open, in a Space
    /// with Topics on; the title is the thread's, never the plugin's) and lines (a cleaned,
    /// non-empty title), and `current` a whole index in range or null.
    private func todayPlan(from fields: [String: JSONValue]) -> Result<([TodayItem], Int?), TodayPlanProblem> {
        func problem(_ text: String) -> Result<([TodayItem], Int?), TodayPlanProblem> { .failure(TodayPlanProblem(text: text)) }
        guard case .array(let raw)? = fields["items"] else { return problem("items must be a list") }
        guard raw.count <= TodayDay.maxItems else { return problem("at most \(TodayDay.maxItems) items") }
        var items: [TodayItem] = []
        for entry in raw {
            guard case .object(let item) = entry, case .string(let kind)? = item["kind"] else {
                return problem("an item needs a kind")
            }
            switch kind {
            case "topic":
                guard case .string(let text)? = item["topicID"], let id = UUID(uuidString: text),
                      topicProgramContext(id) != nil, let thread = threads.threads.first(where: { $0.id == id }) else {
                    return problem("not an open topic")
                }
                guard !items.contains(where: { $0.kind == .topic(id) }) else { return problem("a topic is in the plan twice") }
                items.append(TodayItem(kind: .topic(id), title: thread.title))
            case "line":
                guard case .string(let title)? = item["title"] else { return problem("a line needs a title") }
                let line = TodayItem(kind: .line, title: title)
                guard !line.title.isEmpty else { return problem("a line needs a title") }
                items.append(line)
            default:
                return problem("an item is a topic or a line")
            }
        }
        var current: Int?
        switch fields["current"] {
        case nil, .null?:
            current = nil
        case .number(let n)? where n >= 0 && n < Double(items.count) && n == n.rounded():
            current = Int(n)
        default:
            return problem("current must be an item's index or null")
        }
        return .success((items, current))
    }

    /// `today.closeTopic` (only from the owner's click on a Close button in Today's panel): closes
    /// the topic's thread as the overview's X does (into `Closed/`, nothing else), with the undo
    /// strip. A topic that isn't open, or a file too large to read, is refused.
    private func todayCloseTopic(_ fields: [String: JSONValue]) async -> JSONValue {
        func refuse(_ why: String) -> JSONValue { .object(["ok": .bool(false), "error": .string(why)]) }
        guard case .string(let text)? = fields["topicID"], let id = UUID(uuidString: text),
              topicProgramContext(id) != nil, let thread = threads.threads.first(where: { $0.id == id }),
              !threads.tooLarge.contains(id) else { return refuse("not an open topic") }
        let threads = self.threads
        let overview = self.overview
        let task = Task { await threads.close(id) }
        overview.lastAction = task   // the strip's Undo waits for it
        await task.value
        guard threads.threads.first(where: { $0.id == id })?.path.hasPrefix(ThreadFolder.closedFolder + "/") == true else {
            return refuse(threads.problem ?? "the topic could not be closed")
        }
        overview.showClosedStrip(id: id, title: thread.title)
        todayLog.info("Closed a topic from Today's panel")
        return .object(["ok": .bool(true)])
    }
}

// MARK: - Settings → General → Today

/// The checkbox model behind Settings → General → Today → "Connectors": the same rows and patterns
/// as Edit Space's (`TopicConnectorChecklist`), over what the plugin reported for Today's account.
/// The free text is a draft until committed (the field loses focus, or Settings closes): a
/// half-typed pattern such as `https://*` is never live. A checkbox saves at once, with the
/// committed free text.
struct TodayConnectorChecklist: Equatable {
    static let hint = "Open Today once to list its connectors."
    var base: TopicConnectorChecklist
    /// The free text as last committed: what `patterns` stores.
    var committedFreeText: String

    init(base: TopicConnectorChecklist) {
        self.base = base
        committedFreeText = base.freeText
    }

    var showsHint: Bool { base.showsHint }
    var rows: [TopicConnectorChecklist.Row] { get { base.rows } set { base.rows = newValue } }
    /// The field's text (the draft).
    var freeText: String { get { base.freeText } set { base.freeText = newValue } }
    /// What is stored: the checked rows' URLs, then the committed free text's patterns.
    var patterns: [String] {
        var committed = base
        committed.freeText = committedFreeText
        return committed.patterns
    }
    mutating func setChecked(_ url: String, _ checked: Bool) { base.setChecked(url, checked) }
    /// The draft becomes what is stored.
    mutating func commitFreeText() { committedFreeText = base.freeText }
}

extension AppState {
    /// The checklist from what is stored; `keepingDraftOf` keeps an uncommitted draft of the field
    /// (the list is rebuilt when Today reports its connectors).
    func todayConnectorChecklist(keepingDraftOf old: TodayConnectorChecklist? = nil) -> TodayConnectorChecklist {
        var list = TodayConnectorChecklist(base: TopicConnectorChecklist(
            reported: todayReportedConnectors.map { ($0.name, $0.url) }, stored: settings.todayConnectors))
        if let old, old.freeText != old.committedFreeText { list.freeText = old.freeText }
        return list
    }

    /// The checked URLs, then the free text's patterns, through `updateSettings`.
    func setTodayConnectors(_ list: TodayConnectorChecklist) {
        let patterns = list.patterns
        updateSettings { $0.todayConnectors = patterns }
    }

    /// "Hours a day", held to the limits the settings decode with.
    func setTodayHourLimit(_ hours: Double) {
        let range = AppSettings.todayHourLimitRange
        let value = min(max(hours, range.lowerBound), range.upperBound)
        updateSettings { $0.todayHourLimit = value }
    }
}
