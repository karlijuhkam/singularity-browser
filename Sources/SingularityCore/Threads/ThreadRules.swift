import Foundation

// What the overview shows for a thread: its state, when it last moved, when it went quiet, and
// which section it sits in (spec 2026-11-30-overview-threads-design.md: "States", "What moved
// means, and the stale rule", "Sections"). Pure: facts and the clock come in as arguments.

/// One thread as the overview knows it: the file's facts, already read. Built by whoever scans the
/// folder; `init(path:text:modified:created:spaces:)` does the reading with ThreadFile and ThreadPointer.
public struct ThreadSummary: Identifiable, Equatable, Sendable {
    /// The file's `id`, or (when it has none or lost a copy's tie) a stable id derived from the path:
    /// `derivedID(path:)`, a name-based hash, so the same file keeps one id between scans.
    public var id: UUID
    /// Relative to the threads folder. Starts with "Closed/" when closed by location.
    public var path: String
    public var fields: ThreadFields
    /// The heading, else the file name without ".md".
    public var title: String
    public var leftOff: String?
    /// The `## Sources` lines (what the topic view shows as sources); empty when the file has none.
    public var sources: [String]
    public var unreadable: Set<ThreadKey>
    public var pointer: PointerResult
    public var modified: Date
    public var created: Date

    public init(id: UUID, path: String, fields: ThreadFields, title: String, leftOff: String?,
                unreadable: Set<ThreadKey>, pointer: PointerResult, modified: Date, created: Date, sources: [String] = []) {
        self.id = id; self.path = path; self.fields = fields; self.title = title; self.leftOff = leftOff
        self.sources = sources
        self.unreadable = unreadable; self.pointer = pointer; self.modified = modified; self.created = created
    }

    /// Reads a file's text. `created` falls back to the `created` key, then to `fallbackCreated`.
    public init(path: String, text: String, modified: Date, created: Date, spaces: [Space]) {
        let file = ThreadFile(text: text)
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let heading = file.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(
            id: file.fields[.id].flatMap(UUID.init(uuidString:)) ?? ThreadSummary.derivedID(path: path),
            path: path, fields: file.fields,
            title: (heading?.isEmpty == false ? heading! : name),
            leftOff: file.leftOff, unreadable: file.unreadable,
            pointer: ThreadPointer.resolve(fields: file.fields, spaces: spaces),
            modified: modified, created: ThreadRules.date(file.fields[.created]) ?? created,
            sources: file.sources)
    }

    /// A stable UUID from a path: FNV-1a over the UTF-8 bytes (two rounds with different seeds fill 16
    /// bytes), version/variant bits set. Not secret, only stable.
    public static func derivedID(path: String) -> UUID {
        func fnv(_ seed: UInt64) -> UInt64 {
            var h = seed
            for b in path.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
            return h
        }
        var bytes = [UInt8](repeating: 0, count: 16)
        let a = fnv(0xcbf29ce484222325), b = fnv(0x84222325cbf29ce4)
        for i in 0..<8 { bytes[i] = UInt8(truncatingIfNeeded: a >> (8 * UInt64(i))) }
        for i in 0..<8 { bytes[8 + i] = UInt8(truncatingIfNeeded: b >> (8 * UInt64(i))) }
        bytes[6] = (bytes[6] & 0x0f) | 0x50
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

/// Live facts the app already has. Keys are tab ids.
public struct ThreadFacts: Sendable {
    /// Inbox entries that need the owner (questions, permissions, approvals, waiting), per tab.
    public var needsYou: [UUID: Int]
    public var board: [UUID: TerminalBoard.Row]
    public init(needsYou: [UUID: Int] = [:], board: [UUID: TerminalBoard.Row] = [:]) {
        self.needsYou = needsYou; self.board = board
    }
}

public enum ThreadState: Equatable, Sendable {
    case closed
    case needsYou(Int)
    case agentWorking
    case mine
    /// Held by an agent that isn't working now; the row (if any) says "done 2 h ago" / "idle".
    case agent(TerminalBoard.Row?)
    case waitingOn(String?)
}

public enum OverviewSection: CaseIterable, Sendable {
    case needsYou, goneQuiet, captured, mine, withAgents, waitingOnOthers, noPlace, closed
}

/// One visible section. `hidden` is the "and N more" of Gone quiet (0 elsewhere).
public struct OverviewGroup: Equatable, Sendable {
    public var section: OverviewSection
    public var threads: [ThreadSummary]
    public var hidden: Int
}

public enum ThreadRules {
    // MARK: constants (Core, not settings: owner decision 2026-11-30)
    public static let quietDaysMine = 3
    public static let quietDaysWaitingOn = 5
    public static let quietDaysAgent = 1
    public static let quietDaysCaptured = 2
    public static let goneQuietShown = 5
    public static let closedDays = 7
    /// An outside edit counts as a move when the file is this much newer than `moved`.
    public static let outsideEditSlack: TimeInterval = 60

    /// ISO 8601 with offset, with or without fractional seconds. Unparseable = nil.
    public static func date(_ text: String?) -> Date? {
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let d = plain.date(from: t) { return d }
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return frac.date(from: t)
    }

    // MARK: tabs and state

    /// Terminal-or-any tabs of `space` whose folder (a split's pane counts as its row's folder) is
    /// `folderID` or inside it.
    public static func tabs(inFolder folderID: UUID, of space: Space) -> [UUID] {
        space.tabs.filter { tab in
            guard let f = space.folderShowing(tab) else { return false }
            return f == folderID || space.isFolder(f, inside: folderID)
        }.map(\.id)
    }

    /// The derived state. Live state (needs you, working) applies only when the pointer is
    /// `.resolved` and `space` is that Space.
    public static func state(fields: ThreadFields, pointer: PointerResult, space: Space?, facts: ThreadFacts) -> ThreadState {
        if status(fields) == "closed" { return .closed }
        var folderRows: [TerminalBoard.Row] = []
        if case .resolved(let spaceID, let folderID) = pointer, let space, space.id == spaceID {
            let ids = tabs(inFolder: folderID, of: space)
            let waiting = ids.reduce(0) { $0 + (facts.needsYou[$1] ?? 0) }
            if waiting > 0 { return .needsYou(waiting) }
            folderRows = ids.compactMap { facts.board[$0] }
            if folderRows.contains(where: { $0.state == .working }) { return .agentWorking }
        }
        switch holder(fields) {
        case "agent": return .agent(folderRows.max { $0.since < $1.since })
        case "other": return .waitingOn(trimmed(fields[.waitingOn]))
        default: return .mine
        }
    }

    // MARK: moved and stale

    /// `moved`, or the file's modification date when that is more than 60 s later (an outside edit).
    /// No `moved` at all: the modification date.
    public static func lastMove(fields: ThreadFields, modified: Date) -> Date {
        guard let moved = date(fields[.moved]) else { return modified }
        return modified.timeIntervalSince(moved) > outsideEditSlack ? modified : moved
    }

    public static func quietDays(for state: ThreadState, captured: Bool) -> Int? {
        if captured { return quietDaysCaptured }
        switch state {
        case .mine: return quietDaysMine
        case .waitingOn: return quietDaysWaitingOn
        case .agent: return quietDaysAgent
        case .closed, .needsYou, .agentWorking: return nil
        }
    }

    /// True when the thread has gone quiet: open, not snoozed, not live, and the last move is at
    /// least the kind's number of 24-hour periods ago.
    public static func isQuiet(state: ThreadState, captured: Bool, lastMove: Date, snoozedUntil: Date?, now: Date) -> Bool {
        if let snoozedUntil, snoozedUntil > now { return false }
        guard let days = quietDays(for: state, captured: captured) else { return false }
        return now.timeIntervalSince(lastMove) >= Double(days) * 86_400
    }

    /// An unsorted captured line: `captured` is there, there is no place, and the heading is still it.
    public static func isCapturedUnsorted(fields: ThreadFields, pointer: PointerResult, title: String) -> Bool {
        guard let line = trimmed(fields[.captured]) else { return false }
        guard case .noPlace = pointer else { return false }
        return title.trimmingCharacters(in: .whitespacesAndNewlines) == line
    }

    // MARK: sections

    /// Every thread in exactly one section, the spec's order; empty sections are left out.
    /// `spaces` and `facts` give the live state. Orders: Needs you by last move (oldest first: the
    /// entries' own ages are not in the facts); Gone quiet oldest first, 5 shown and `hidden`
    /// counts the rest; Captured newest `created` first; Mine newest move first; With agents
    /// working first, then by board `since` (oldest first, no row last); Waiting oldest move first;
    /// No place (pointer `.noPlace`, not a captured line) newest move first; Closed (closed within
    /// 7 days by `closed`, else last move) newest first. `spaceOnly` threads go by holder.
    public static func sections(_ threads: [ThreadSummary], spaces: [Space], facts: ThreadFacts, now: Date) -> [OverviewGroup] {
        struct Item { var t: ThreadSummary; var state: ThreadState; var move: Date }
        var buckets: [OverviewSection: [Item]] = [:]
        for t in threads {
            let space: Space?
            if case .resolved(let sid, _) = t.pointer { space = spaces.first { $0.id == sid } } else { space = nil }
            let st = state(fields: t.fields, pointer: t.pointer, space: space, facts: facts)
            let move = lastMove(fields: t.fields, modified: t.modified)
            let item = Item(t: t, state: st, move: move)
            let isClosed = st == .closed
            if isClosed {
                let when = date(t.fields[.closed]) ?? move
                if now.timeIntervalSince(when) <= Double(closedDays) * 86_400 { buckets[.closed, default: []].append(item) }
                continue
            }
            let captured = isCapturedUnsorted(fields: t.fields, pointer: t.pointer, title: t.title)
            if case .needsYou = st { buckets[.needsYou, default: []].append(item); continue }
            if isQuiet(state: st, captured: captured, lastMove: move, snoozedUntil: date(t.fields[.snoozedUntil]), now: now) {
                buckets[.goneQuiet, default: []].append(item); continue
            }
            if captured { buckets[.captured, default: []].append(item); continue }
            if case .noPlace = t.pointer { buckets[.noPlace, default: []].append(item); continue }
            switch st {
            case .agentWorking, .agent: buckets[.withAgents, default: []].append(item)
            case .waitingOn: buckets[.waitingOnOthers, default: []].append(item)
            default: buckets[.mine, default: []].append(item)
            }
        }
        func order(_ s: OverviewSection, _ items: [Item]) -> [Item] {
            switch s {
            case .needsYou, .goneQuiet, .waitingOnOthers: return items.sorted { $0.move < $1.move }
            case .captured: return items.sorted { $0.t.created > $1.t.created }
            case .mine, .noPlace: return items.sorted { $0.move > $1.move }
            case .closed:
                return items.sorted {
                    (date($0.t.fields[.closed]) ?? $0.move) > (date($1.t.fields[.closed]) ?? $1.move)
                }
            case .withAgents:
                func rank(_ i: Item) -> (Int, Date) {
                    if i.state == .agentWorking { return (0, .distantPast) }
                    if case .agent(let row?) = i.state { return (1, row.since) }
                    return (2, .distantPast)
                }
                return items.sorted { a, b in
                    let ra = rank(a), rb = rank(b)
                    return ra.0 != rb.0 ? ra.0 < rb.0 : ra.1 < rb.1
                }
            }
        }
        var result: [OverviewGroup] = []
        for s in OverviewSection.allCases {
            guard let items = buckets[s], !items.isEmpty else { continue }
            var ordered = order(s, items).map(\.t)
            var hidden = 0
            if s == .goneQuiet, ordered.count > goneQuietShown {
                hidden = ordered.count - goneQuietShown
                ordered = Array(ordered.prefix(goneQuietShown))
            }
            result.append(OverviewGroup(section: s, threads: ordered, hidden: hidden))
        }
        return result
    }

    /// The rail's count: threads that need the owner plus threads gone quiet (all of them, not
    /// only the five shown).
    public static func railCount(_ groups: [OverviewGroup]) -> Int {
        groups.reduce(0) { sum, g in
            switch g.section {
            case .needsYou, .goneQuiet: return sum + g.threads.count + g.hidden
            default: return sum
            }
        }
    }

    // MARK: leave

    /// The holder to write when the owner leaves a thread's folder: a working terminal makes it
    /// `agent`; with none working or waiting an `agent` holder goes back to `me`. `other` is never
    /// touched. nil = write nothing.
    public static func holderAtLeave(current: String?, folderHasWorking: Bool, folderHasWaiting: Bool) -> String? {
        let h = (current ?? "me").trimmingCharacters(in: .whitespaces).lowercased()
        if h == "other" { return nil }
        if folderHasWorking { return h == "agent" ? nil : "agent" }
        if h == "agent", !folderHasWaiting { return "me" }
        return nil
    }

    // MARK: small helpers

    private static func status(_ f: ThreadFields) -> String { (f[.status] ?? "open").trimmingCharacters(in: .whitespaces).lowercased() }
    private static func holder(_ f: ThreadFields) -> String { (f[.holder] ?? "me").trimmingCharacters(in: .whitespaces).lowercased() }
    private static func trimmed(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}
