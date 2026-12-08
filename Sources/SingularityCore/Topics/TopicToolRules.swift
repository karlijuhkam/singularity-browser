import Foundation

/// The rules of a topic's agent's own tools (topic workspace spec, plan 2 Task 5): which keys it
/// may press, what command line it may start a terminal with, how its writes to its topic's file
/// are cleaned, merged and limited. Pure: the app applies them (`AgentToolbox+Topics`).
public enum TopicToolRules {
    /// `topic_start_terminal`'s command: one line, at most this many Unicode scalars.
    public static let commandLimit = 2000
    /// `next` and `waiting_on`, and each `sources` line.
    public static let textLimit = 1000
    public static let leftOffLimit = 4000
    /// `title`: the thread's `# heading` and the topic folder's name (as `makeTopic`'s 60).
    public static let titleLimit = 60
    /// An untitled topic's heading is this and the time New Chat made it ("New chat 14:05").
    public static let newChatPrefix = "New chat "
    public static let maxSources = 50
    /// `badges`: a count is at most this (and at least 0); at most `maxMarks` entries in
    /// `badges` and in `keep`.
    public static let badgeLimit = 99
    public static let maxMarks = 50
    /// At most this many `topic_start_terminal`s a minute per topic.
    public static let startsPerMinute = 5
    /// `topic_update`: at most one write in this many seconds per topic; later ones are merged.
    public static let updateWindow: TimeInterval = 10

    public static let holders = ["me", "agent", "other"]

    /// A refusal's text, for the agent.
    public struct Refusal: Error, Equatable, Sendable, ExpressibleByStringLiteral {
        public let message: String
        public init(_ message: String) { self.message = message }
        public init(stringLiteral value: String) { message = value }
    }

    // MARK: - Keys

    /// `topic_key`'s `key`: "escape" or "ctrl-c", exactly. Nothing else is a key.
    public static func key(_ name: String) -> TerminalKey? {
        switch name {
        case "escape": .escape
        case "ctrl-c": .ctrlC
        default: nil
        }
    }

    // MARK: - The start command

    /// The command a new terminal's shell gets typed (followed by Return): `TerminalSendRules`'
    /// text rules for a terminal without bracketed paste (so one line, no tab, no control or
    /// invisible character: no Esc, no way to type a second command after a hidden Return), at
    /// most 2000 scalars. Returns the trimmed command or the refusal's text.
    public static func checkCommand(_ text: String) -> Result<String, Refusal> {
        switch TerminalSendRules.check(text, bracketedPaste: false) {
        case .success(let trimmed):
            if trimmed.unicodeScalars.count > commandLimit { return .failure(Refusal("The command is longer than \(commandLimit) characters.")) }
            return .success(trimmed)
        case .failure(.needsOneLine): return .failure("The command must be one line.")
        case .failure(.empty): return .failure("There is no command.")
        case .failure(.tooLong): return .failure(Refusal("The command is longer than \(commandLimit) characters."))
        case .failure(let refusal): return .failure(Refusal(TerminalSendRules.message(refusal)))
        }
    }

    // MARK: - The topic's file

    /// Each source cleaned to one line (`InboxText.clean`: a newline could otherwise start a
    /// heading of its own in the file), at most 1000 characters; empty ones dropped; the first 50 kept.
    public static func cleanSources(_ items: [String]) -> [String] {
        Array(items.map { InboxText.clean($0, limit: textLimit) }.filter { !$0.isEmpty }.prefix(maxSources))
    }

    /// What one `topic_update` writes. nil = left as it is. An empty `next` or `waitingOn` removes
    /// the key; an empty `leftOff` empties the section.
    public struct Update: Equatable, Sendable {
        public var next: String?
        public var holder: String?
        public var waitingOn: String?
        public var leftOff: String?
        public var stage: UUID?
        public var sources: [String]?
        /// The topic's new name (one line, 80 characters at most, never empty): the file's `# heading`,
        /// its `folder` key, and (by the app) the topic folder's name.
        public var title: String?
        /// Counts of new things per tab (0 clears that tab's). Never written to the file and never
        /// merged: the app applies them at once, to tabs of the topic only.
        public var badges: [UUID: Int]?
        /// One-off pages to keep (their `isOneOff` cleared). Like `badges`: at once, never in the file.
        public var keep: [UUID]?

        public init(next: String? = nil, holder: String? = nil, waitingOn: String? = nil, leftOff: String? = nil,
                    stage: UUID? = nil, sources: [String]? = nil, title: String? = nil,
                    badges: [UUID: Int]? = nil, keep: [UUID]? = nil) {
            self.next = next
            self.holder = holder
            self.waitingOn = waitingOn
            self.leftOff = leftOff
            self.stage = stage
            self.sources = sources
            self.title = title
            self.badges = badges
            self.keep = keep
        }

        /// What goes to the file (through the 10 s merge): this update less `badges` and `keep`.
        public var fileUpdate: Update {
            var update = self
            update.badges = nil
            update.keep = nil
            return update
        }

        /// `later`'s values over this one's.
        public func merging(_ later: Update) -> Update {
            Update(next: later.next ?? next, holder: later.holder ?? holder, waitingOn: later.waitingOn ?? waitingOn,
                   leftOff: later.leftOff ?? leftOff, stage: later.stage ?? stage, sources: later.sources ?? sources,
                   title: later.title ?? title)
        }

        /// Only these keys and sections: never the status, topic, the Space or folder id, or any
        /// other line. A `title` renames the `# heading` and the `folder` key (the folder's name); the
        /// app adds the folder's id in the same write (`folder-id`), so the new name can never point
        /// the topic at another folder of that name.
        public var patch: ThreadPatch {
            var patch = ThreadPatch()
            func put(_ key: ThreadKey, _ value: String?) {
                guard let value else { return }
                if value.isEmpty { patch.remove.insert(key) } else { patch.set[key] = value }
            }
            put(.next, next)
            put(.holder, holder)
            put(.waitingOn, waitingOn)
            if let stage { patch.set[.stage] = stage.uuidString }
            patch.leftOff = leftOff
            patch.sources = sources
            if let title {
                patch.heading = title
                patch.set[.folder] = title
            }
            return patch
        }
    }

    /// The arguments of `topic_update`, cleaned: texts to one line (`InboxText.clean`; 1000
    /// characters, `left_off` 4000), `holder` one of me / agent / other (any case), sources as
    /// `cleanSources`, `title` as `cleanTitle` (empty after cleaning: left out), `badges` as
    /// `cleanBadges` and `keep` as `cleanKeep` (nothing left: left out). `stage`, and which tabs
    /// `badges` and `keep` name, are checked by the app (tabs of the topic). Fails with the text
    /// for the agent.
    public static func update(next: String?, holder: String?, waitingOn: String?, leftOff: String?, stage: UUID?,
                              sources: [String]?, title: String? = nil,
                              badges: [String: Int]? = nil, keep: [String]? = nil) -> Result<Update, Refusal> {
        var update = Update()
        update.title = title.flatMap(cleanTitle)
        update.badges = badges.map(cleanBadges).flatMap { $0.isEmpty ? nil : $0 }
        update.keep = keep.map(cleanKeep).flatMap { $0.isEmpty ? nil : $0 }
        update.next = next.map { InboxText.clean($0, limit: textLimit) }
        update.waitingOn = waitingOn.map { InboxText.clean($0, limit: textLimit) }
        update.leftOff = leftOff.map { InboxText.clean($0, limit: leftOffLimit) }
        if let holder {
            let value = holder.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard holders.contains(value) else { return .failure("holder must be me, agent or other.") }
            update.holder = value
        }
        update.stage = stage
        update.sources = sources.map(cleanSources)
        guard update != Update() else { return .failure("Nothing to update.") }
        return .success(update)
    }

    /// `badges`' entries: ids that aren't UUIDs dropped (the same id spelt twice is one entry),
    /// counts clamped to 0...99, at most 50 entries: the first 50 by id, so which are kept never
    /// depends on a dictionary's order.
    public static func cleanBadges(_ raw: [String: Int]) -> [UUID: Int] {
        var badges: [UUID: Int] = [:]
        for key in raw.keys.sorted() {
            guard badges.count < maxMarks, let id = UUID(uuidString: key.trimmingCharacters(in: .whitespaces)),
                  let count = raw[key] else { continue }
            badges[id] = min(max(count, 0), badgeLimit)
        }
        return badges
    }

    /// `keep`'s ids: UUIDs only, each once, in the order given, at most 50.
    public static func cleanKeep(_ raw: [String]) -> [UUID] {
        var ids: [UUID] = []
        for text in raw {
            guard ids.count < maxMarks, let id = UUID(uuidString: text.trimmingCharacters(in: .whitespaces)),
                  !ids.contains(id) else { continue }
            ids.append(id)
        }
        return ids
    }

    /// A topic's new name: newlines, tabs and other control or invisible characters gone
    /// (`InboxText.clean`), spaces collapsed and trimmed, at most 60 characters; nil when nothing is left.
    public static func cleanTitle(_ text: String) -> String? {
        let clean = InboxText.clean(text, limit: titleLimit).trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    /// New Chat's heading for a topic made at `date`: "New chat HH:mm" (24 h, the Mac's time zone).
    public static func newChatTitle(at date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm"
        return newChatPrefix + formatter.string(from: date)
    }

    /// Is `title` still New Chat's untitled heading ("New chat " and HH:mm)? Only such a topic
    /// may be named by its agent (`topic_update`'s `title`); a named one keeps its name.
    public static func isUntitledChat(_ title: String) -> Bool {
        guard title.hasPrefix(newChatPrefix) else { return false }
        let time = Array(title.dropFirst(newChatPrefix.count))
        guard time.count == 5, time[2] == ":" else { return false }
        return [0, 1, 3, 4].allSatisfy { time[$0].isASCII && time[$0].isNumber }
    }

    /// At most one write per `window` seconds for one topic. A write that comes sooner is merged
    /// into one pending write, due when the window since the last write ends; that write then
    /// counts as the last one.
    public struct UpdateGate: Sendable {
        public enum Offer: Equatable, Sendable {
            case writeNow(Update)
            case merged(due: Date)
        }

        public let window: TimeInterval
        public private(set) var lastWrite: Date?
        public private(set) var pending: Update?

        public init(window: TimeInterval = TopicToolRules.updateWindow) {
            self.window = window
        }

        public var due: Date? { pending == nil ? nil : lastWrite.map { $0.addingTimeInterval(window) } }

        public mutating func offer(_ update: Update, now: Date) -> Offer {
            if let lastWrite, now.timeIntervalSince(lastWrite) < window {
                pending = pending.map { $0.merging(update) } ?? update
                return .merged(due: lastWrite.addingTimeInterval(window))
            }
            if let earlier = pending {
                // A pending write whose time has passed and wasn't taken: this one goes with it.
                pending = nil
                lastWrite = now
                return .writeNow(earlier.merging(update))
            }
            lastWrite = now
            return .writeNow(update)
        }

        /// The merged write, once due (it then counts as the last write).
        public mutating func takeDue(now: Date) -> Update? {
            guard let pending, let due, now >= due else { return nil }
            self.pending = nil
            lastWrite = now
            return pending
        }

        /// The topic closed (or the write can't happen): the merged write is dropped.
        public mutating func dropPending() {
            pending = nil
        }
    }

    // MARK: - Starting terminals

    /// 5 a minute per topic, no minimum gap.
    public static func startLimit() -> PluginRateLimit {
        PluginRateLimit(limit: startsPerMinute, window: 60, minimumGap: 0)
    }
}
