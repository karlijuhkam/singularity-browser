import Foundation

/// The facts Today reads instead of terminals or pages: one JSON value, built from threads and the
/// board's states. Pure. Every string is cleaned and cut; no screen, page or file text beyond the
/// thread's own fields.
public enum TodayFacts {
    public static let maxTopics = 60
    public static let fieldLimit = 200
    public static let leftOffLimit = 1000

    /// `board`: a terminal tab's state name and since; `waiting`: the kinds of inbox entries waiting on a tab.
    public static func make(spaces: [Space], threads: [ThreadSummary],
                            board: (UUID) -> (state: String, since: Date)?,
                            waiting: (UUID) -> [String],
                            day: TodayDay?, now: Date, limitHours: Double? = nil) -> JSONValue {
        func str(_ s: String?, _ limit: Int = fieldLimit) -> JSONValue { .string(InboxText.clean(s ?? "", limit: limit)) }

        var topics: [JSONValue] = []
        var openIDs: Set<UUID> = []
        for space in spaces where space.topicsEnabled {
            let spaceTopics = TopicRules.topics(in: space, threads: threads)
            let topicFolders: Set<UUID> = Set(spaceTopics.compactMap {
                if case .resolved(_, let f) = $0.pointer { return f } else { return nil }
            })
            for t in spaceTopics {
                openIDs.insert(t.id)
                var terminals: [JSONValue] = []
                var waits: [JSONValue] = []
                if case .resolved(_, let folderID) = t.pointer {
                    let tabs = TopicScope.tabIDs(topicFolder: folderID, space: space, otherTopicFolders: topicFolders)
                    for tab in space.tabs where tabs.contains(tab.id) {
                        waits += waiting(tab.id).map { str($0, 40) }
                        guard case .terminal = tab.kind, let row = board(tab.id) else { continue }
                        terminals.append(.object([
                            "state": str(row.state, 40),
                            "sinceMinutes": .number(max(0, (now.timeIntervalSince(row.since) / 60).rounded(.down))),
                        ]))
                    }
                }
                topics.append(.object([
                    "id": .string(t.id.uuidString),
                    "title": str(t.title),
                    "space": .object(["slug": str(space.slug, 60), "name": str(space.name, 60)]),
                    "next": str(t.fields[.next]),
                    "holder": str(t.fields[.holder]),
                    "waitingOn": str(t.fields[.waitingOn]),
                    "leftOff": str(t.leftOff, leftOffLimit),
                    "closed": .bool(false),
                    "terminals": .array(terminals),
                    "waiting": .array(waits),
                ]))
            }
        }

        // A day item whose topic is no longer open: listed as closed, title from the item.
        var closed: [JSONValue] = []
        var seenClosed: Set<UUID> = []
        for item in day?.items ?? [] {
            guard case .topic(let id) = item.kind, !openIDs.contains(id), seenClosed.insert(id).inserted else { continue }
            closed.append(.object([
                "id": .string(id.uuidString), "title": str(item.title),
                "space": .null, "next": .string(""), "holder": .string(""), "waitingOn": .string(""), "leftOff": .string(""),
                "closed": .bool(true), "terminals": .array([]), "waiting": .array([]),
            ]))
        }

        let all = topics + closed
        var out: [String: JSONValue] = [
            "day": dayJSON(day, limitHours: limitHours),
            "topics": .array(Array(all.prefix(maxTopics))),
        ]
        if all.count > maxTopics { out["more"] = .number(Double(all.count - maxTopics)) }
        return .object(out)
    }

    /// The day as `today.facts` and `today.state` give it (null without one).
    public static func dayJSON(_ day: TodayDay?, limitHours: Double?) -> JSONValue {
        var o: [String: JSONValue] = [:]
        guard let day else { return .null }
        o["key"] = .string(day.dayKey)
        o["items"] = .array(day.items.map { item in
            var i: [String: JSONValue] = [
                "id": .string(item.id.uuidString),
                "title": .string(InboxText.clean(item.title, limit: fieldLimit)),
                "done": .bool(item.doneAt != nil),
            ]
            switch item.kind {
            case .topic(let id): i["kind"] = .string("topic"); i["topicID"] = .string(id.uuidString)
            case .line: i["kind"] = .string("line")
            }
            return .object(i)
        })
        o["current"] = day.current.map { .number(Double($0)) } ?? .null
        o["activeMinutes"] = .number((day.activeSeconds / 60).rounded(.down))
        if let limitHours { o["limitHours"] = .number(limitHours) }
        return .object(o)
    }
}
