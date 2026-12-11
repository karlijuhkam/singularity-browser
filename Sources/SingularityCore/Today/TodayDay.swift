import Foundation

public enum TodayItemKind: Codable, Equatable, Sendable {
    case topic(UUID)
    case line
}

public struct TodayItem: Codable, Equatable, Sendable {
    public var id: UUID
    public var kind: TodayItemKind
    public var title: String
    public var doneAt: Date?

    public init(id: UUID = UUID(), kind: TodayItemKind, title: String, doneAt: Date? = nil) {
        self.id = id
        self.kind = kind
        self.title = InboxText.clean(title, limit: 120)
        self.doneAt = doneAt
    }
}

/// The app owns the day: the plan, which item is current, and how long the owner has been active.
public struct TodayDay: Codable, Equatable, Sendable {
    public static let maxItems = 12
    /// Active time that must pass after the limit notice before the second ("over") notice.
    public static let overGraceSeconds: Double = 1800
    public static let idleCutoffSeconds: Double = 60

    public var dayKey: String
    public var items: [TodayItem]
    public var current: Int?
    public var startedAt: Date
    public var activeSeconds: Double
    public var limitNoticeAt: Date?
    public var overNoticeAt: Date?
    public var heldEntryIDs: [UUID]
    /// `activeSeconds` when the limit notice fired; the second notice counts from here. Nil in older files.
    public var activeAtLimitNotice: Double?

    public enum Notice: Equatable, Sendable { case limit, over }

    public init(dayKey: String, items: [TodayItem] = [], current: Int? = nil, startedAt: Date,
                activeSeconds: Double = 0, limitNoticeAt: Date? = nil, overNoticeAt: Date? = nil,
                heldEntryIDs: [UUID] = [], activeAtLimitNotice: Double? = nil) {
        self.dayKey = dayKey
        self.items = items
        self.current = current
        self.startedAt = startedAt
        self.activeSeconds = activeSeconds
        self.limitNoticeAt = limitNoticeAt
        self.overNoticeAt = overNoticeAt
        self.heldEntryIDs = heldEntryIDs
        self.activeAtLimitNotice = activeAtLimitNotice
    }

    /// The date whose 04:00 began the day that contains `date` ("2026-12-11" for 00:30 on the 12th).
    public static func dayKey(for date: Date, calendar: Calendar) -> String {
        let shifted = calendar.date(byAdding: .hour, value: -LaunchRule.dayStartHour, to: date) ?? date
        let c = calendar.dateComponents([.year, .month, .day], from: shifted)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public func isOver(now: Date, calendar: Calendar) -> Bool {
        Self.dayKey(for: now, calendar: calendar) != dayKey
    }

    public mutating func setPlan(_ newItems: [TodayItem], current newCurrent: Int?) {
        let capped = Array(newItems.prefix(Self.maxItems))
        items = capped
        if let newCurrent, !capped.isEmpty {
            current = min(max(newCurrent, 0), capped.count - 1)
        } else {
            current = nil
        }
    }

    /// Marks the current item done and moves to the next one that isn't; nil when none is left.
    @discardableResult
    public mutating func advance(now: Date) -> TodayItem? {
        if let c = current, items.indices.contains(c), items[c].doneAt == nil {
            items[c].doneAt = now
        }
        let start = (current ?? -1) + 1
        if start < items.count, let next = items[start...].firstIndex(where: { $0.doneAt == nil }) {
            current = next
            return items[next]
        }
        current = nil
        return nil
    }

    public mutating func addActivity(elapsed: Double, idleSeconds: Double) {
        guard idleSeconds < Self.idleCutoffSeconds, elapsed > 0 else { return }
        activeSeconds += elapsed
    }

    /// `.limit` once at the limit; `.over` once after 30 further active minutes; else nil.
    public mutating func dueNotice(now: Date, limitHours: Double) -> Notice? {
        let limit = limitHours * 3600
        guard activeSeconds >= limit else { return nil }
        if limitNoticeAt == nil {
            limitNoticeAt = now
            activeAtLimitNotice = activeSeconds
            return .limit
        }
        if overNoticeAt == nil, activeSeconds - (activeAtLimitNotice ?? limit) >= Self.overGraceSeconds {
            overNoticeAt = now
            return .over
        }
        return nil
    }
}

/// A day that ended and why ("owner", "boundary", "launch"), waiting in `today-ended.json`.
/// An entry written as a bare day (before reasons were kept) reads as ended at "launch".
public struct TodayEndedDay: Codable, Equatable, Sendable {
    public var day: TodayDay
    public var reason: String

    public init(day: TodayDay, reason: String) {
        self.day = day
        self.reason = reason
    }

    private enum CodingKeys: String, CodingKey { case day, reason }

    public init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self),
           let day = try? container.decode(TodayDay.self, forKey: .day) {
            self.day = day
            reason = (try? container.decode(String.self, forKey: .reason)) ?? "launch"
        } else {
            day = try TodayDay(from: decoder)
            reason = "launch"
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(day, forKey: .day)
        try container.encode(reason, forKey: .reason)
    }
}

/// `<root>/today.json`, written atomically like `state.json`.
public struct TodayStore {
    static func file(_ root: URL) -> URL { root.appendingPathComponent("today.json") }

    /// An unreadable file is nil and is never overwritten here.
    public static func load(root: URL) -> TodayDay? {
        guard let data = try? Data(contentsOf: file(root)) else { return nil }
        return try? decoder.decode(TodayDay.self, from: data)
    }

    public static func save(_ day: TodayDay, root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try encoder.encode(day).write(to: file(root), options: .atomic)
    }

    /// Removes the file (a day that ended). A missing file is fine.
    public static func remove(root: URL) throws {
        do {
            try FileManager.default.removeItem(at: file(root))
        } catch CocoaError.fileNoSuchFile {
        }
    }

    // MARK: Ended days not yet told to a plugin

    /// `<root>/today-ended.json`: every ended day (by the owner, at the boundary or at a launch)
    /// whose `dayEnded` no plugin has heard yet, oldest first, so its diary end survives a time
    /// with no plugin running and a quit.
    static func endedFile(_ root: URL) -> URL { root.appendingPathComponent("today-ended.json") }

    /// The ended days waiting; nil when the file is missing or unreadable (never overwritten here).
    public static func loadEnded(root: URL) -> [TodayEndedDay]? {
        guard let data = try? Data(contentsOf: endedFile(root)) else { return nil }
        return try? decoder.decode([TodayEndedDay].self, from: data)
    }

    /// Writes the waiting ended days atomically; an empty list removes the file.
    public static func saveEnded(_ days: [TodayEndedDay], root: URL) throws {
        guard !days.isEmpty else {
            do { try FileManager.default.removeItem(at: endedFile(root)) } catch CocoaError.fileNoSuchFile {}
            return
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try encoder.encode(days).write(to: endedFile(root), options: .atomic)
    }

    /// A file of ours that exists but can't be read is moved aside (`<name>.unreadable-<seconds>`)
    /// so that nothing later overwrites it. Returns where the moved files went.
    @discardableResult
    public static func moveAsideIfUnreadable(root: URL, now: Date) -> [URL] {
        var moved: [URL] = []
        let fm = FileManager.default
        for (url, readable) in [(file(root), load(root: root) != nil), (endedFile(root), loadEnded(root: root) != nil)] {
            guard !readable, fm.fileExists(atPath: url.path) else { continue }
            let aside = url.deletingLastPathComponent()
                .appendingPathComponent(url.lastPathComponent + ".unreadable-\(Int(now.timeIntervalSince1970))")
            if (try? fm.moveItem(at: url, to: aside)) != nil { moved.append(aside) }
        }
        return moved
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }
    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
