import Foundation

// Being in a thread and leaving it (spec "Being in a thread, and leaving it").
// Pure: the app feeds events with the time, and gets back the threads whose
// "Where I left off" is due for a rewrite. Nothing here reads a clock or a file.

public enum LeaveEvent: Equatable, Sendable {
    /// The front selection is now in these threads' folders (empty: in none).
    /// `goneTo` is the thread the owner last went to with Go; when it is among
    /// the set it wins, so several threads sharing a folder don't all count as "in".
    case inThreads(Set<UUID>, goneTo: UUID?)
    /// Selection is away (the app is not active).
    case appInactive
    /// The app decided the owner is idle (15 minutes): a leave at once.
    case idle
    /// The app is quitting: a leave at once.
    case quit
    /// Time passes: check the away timers.
    case tick
}

public struct LeaveMachine: Sendable {
    public static let dwell: TimeInterval = 180
    public static let away: TimeInterval = 120
    public static let idle: TimeInterval = 900
    public static let noteSpacing: TimeInterval = 600

    private struct Progress {
        var dwell: TimeInterval = 0     // summed over visits, since the last note
        var enteredAt: Date?            // set while the owner is in the thread
        var awaySince: Date?            // set while a leave waits out its away time
        var lastNote: Date?
    }

    private var threads: [UUID: Progress] = [:]

    public init() {}

    /// Feeds one event; returns the ids whose leave note is due now.
    public mutating func handle(_ event: LeaveEvent, now: Date) -> [UUID] {
        var due: [UUID] = []

        // Away timers that ran out before this event count first: coming back
        // after 120 s does not cancel the leave.
        for (id, p) in threads {
            if let since = p.awaySince, now.timeIntervalSince(since) >= Self.away {
                threads[id]?.awaySince = nil
                if noteIsDue(id, now: now) { due.append(id) }
            }
        }

        switch event {
        case .tick:
            break
        case .inThreads(let ids, let goneTo):
            let here: Set<UUID> = (goneTo.map { ids.contains($0) } ?? false) ? [goneTo!] : ids
            for id in here {
                var p = threads[id] ?? Progress()
                p.awaySince = nil                       // back in time: the leave is off
                if p.enteredAt == nil { p.enteredAt = now }
                threads[id] = p
            }
            for (id, p) in threads where p.enteredAt != nil && !here.contains(id) {
                startAway(id, now: now)
            }
        case .appInactive:
            for (id, p) in threads where p.enteredAt != nil { startAway(id, now: now) }
        case .idle, .quit:
            for (id, p) in threads where p.enteredAt != nil || p.awaySince != nil {
                if p.enteredAt != nil { stopDwelling(id, now: now) }
                threads[id]?.awaySince = nil
                if noteIsDue(id, now: now) { due.append(id) }
            }
        }
        return due.sorted { $0.uuidString < $1.uuidString }
    }

    /// Adds the time of this visit to the dwell and begins the away count.
    private mutating func startAway(_ id: UUID, now: Date) {
        stopDwelling(id, now: now)
        threads[id]?.awaySince = now
    }

    private mutating func stopDwelling(_ id: UUID, now: Date) {
        guard var p = threads[id], let entered = p.enteredAt else { return }
        p.dwell += max(0, now.timeIntervalSince(entered))
        p.enteredAt = nil
        threads[id] = p
    }

    /// Enough dwell and not within 10 minutes of the last note. A note resets
    /// the dwell; a leave refused by the spacing keeps it for the next one.
    private mutating func noteIsDue(_ id: UUID, now: Date) -> Bool {
        guard var p = threads[id], p.dwell >= Self.dwell else { return false }
        if let last = p.lastNote, now.timeIntervalSince(last) < Self.noteSpacing { return false }
        p.dwell = 0
        p.lastNote = now
        threads[id] = p
        return true
    }
}

// MARK: - The facts and the section's text

/// What the app knows at a leave. There is deliberately no field for an
/// agent's message text: the note holds facts only.
public struct LeaveFacts: Equatable, Sendable {
    public struct Tab: Equatable, Sendable {
        public var kind: String        // "web", "note", "terminal", ...
        public var title: String
        public var host: String?
        public var file: String?
        public var selected: Bool
        public init(kind: String, title: String, host: String? = nil, file: String? = nil, selected: Bool = false) {
            self.kind = kind; self.title = title; self.host = host; self.file = file; self.selected = selected
        }
    }
    public struct Terminal: Equatable, Sendable {
        public var folder: String
        public var program: String?
        public var state: TerminalBoard.State
        public var since: Date
        public init(folder: String, program: String?, state: TerminalBoard.State, since: Date) {
            self.folder = folder; self.program = program; self.state = state; self.since = since
        }
    }
    public struct Waiting: Equatable, Sendable {
        public var kind: String
        public var agent: String
        public init(kind: String, agent: String) { self.kind = kind; self.agent = agent }
    }

    public var tabs: [Tab]
    public var terminals: [Terminal]
    public var waiting: [Waiting]

    public init(tabs: [Tab] = [], terminals: [Terminal] = [], waiting: [Waiting] = []) {
        self.tabs = tabs; self.terminals = terminals; self.waiting = waiting
    }
}

public enum LeaveRules {
    public static let maxBullets = 8
    public static let cut = 80

    /// The body of "## Where I left off" (without the heading):
    ///
    ///     *30 Nov, 14:40 · written by Singularity*
    ///
    ///     - Tab: "Merit Aktiva" (merit.ee) (in front)
    ///     - Note "Firma export"
    ///     - Terminal in firma: claude, done 25 min ago
    ///     - Waiting for you: none
    ///
    /// Every bullet is one line and starts with "- ", so none can be read as a
    /// heading. The waiting lines always fit; terminals get up to 3 places.
    public static func text(_ facts: LeaveFacts, now: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "d MMM, HH:mm"

        var waitingLines = facts.waiting.prefix(2).map {
            "- Waiting for you: \(clean($0.kind)) (\(clean($0.agent)))"
        }
        if waitingLines.isEmpty { waitingLines = ["- Waiting for you: none"] }

        let slots = maxBullets - waitingLines.count
        let terminalCount = min(facts.terminals.count, min(3, slots))
        let tabCount = min(facts.tabs.count, slots - terminalCount)
        let terminalRoom = slots - tabCount

        let tabLines = facts.tabs.prefix(tabCount).map(tabLine)
        let terminalLines = facts.terminals.prefix(terminalRoom).map { terminalLine($0, now: now) }

        let bullets = tabLines + terminalLines + waitingLines
        return "*\(formatter.string(from: now)) · written by Singularity*\n\n" + bullets.joined(separator: "\n")
    }

    /// Clean, one line, cut, and no double quote (the line quotes titles itself).
    private static func clean(_ text: String) -> String {
        InboxText.clean(text, limit: cut).replacingOccurrences(of: "\"", with: "'")
    }

    private static func tabLine(_ tab: LeaveFacts.Tab) -> String {
        var line: String
        if tab.kind == "note", let file = tab.file {
            line = "- Note \"\(clean(file))\""
        } else {
            let title = clean(tab.title)
            line = "- Tab: \"\(title)\""
            if let host = tab.host, !host.isEmpty { line += " (\(clean(host)))" }
        }
        if tab.selected { line += " (in front)" }
        return line
    }

    private static func terminalLine(_ t: LeaveFacts.Terminal, now: Date) -> String {
        let program = t.program.map(clean).flatMap { $0.isEmpty ? nil : $0 } ?? "shell"
        let age = ageText(now.timeIntervalSince(t.since))
        let state = t.state == .working ? "working for \(age)" : "\(t.state.rawValue) \(age) ago"
        return "- Terminal in \(clean(t.folder)): \(program), \(state)"
    }

    static func ageText(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        if s < 60 { return "under a minute" }
        if s < 3600 { return "\(s / 60) min" }
        if s < 86400 { return "\(s / 3600) h" }
        return "\(s / 86400) d"
    }
}

// MARK: - Opening in the overview

/// "Should the app open there?" (spec, "The overview"; owner decision 2026-11-30): on the first
/// launch of the day every window opens in the overview. A day starts at 04:00 local time, so a
/// launch after midnight that follows one late in the evening is still the same day.
public enum LaunchRule {
    public static let dayStartHour = 4

    /// True when there was no launch since the latest 04:00 at or before `now` (today's when it is
    /// past 04:00, else yesterday's). No last launch at all counts as the first.
    public static func isFirstLaunchOfDay(lastLaunch: Date?, now: Date, calendar: Calendar = .current) -> Bool {
        guard let lastLaunch else { return true }
        guard let todayStart = calendar.date(bySettingHour: dayStartHour, minute: 0, second: 0, of: now) else { return true }
        let dayStart = todayStart <= now ? todayStart : (calendar.date(byAdding: .day, value: -1, to: todayStart) ?? todayStart)
        return lastLaunch < dayStart
    }
}
