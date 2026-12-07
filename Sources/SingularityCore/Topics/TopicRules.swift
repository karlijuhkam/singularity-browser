import Foundation

// Which threads are topics, how the topic sidebar groups them, and a topic's strip of items
// (spec 2026-12-07-topic-workspace-design.md). Pure: facts come in as arguments.

/// The sidebar's groups, in the order they are shown. Raw values are stored (collapsed groups).
public enum TopicGroupKind: String, CaseIterable, Sendable {
    case waitingOnYou, waitingOnOthers, agentWorking
}

public struct TopicGroup: Equatable, Sendable {
    public var kind: TopicGroupKind
    public var topics: [ThreadSummary]
}

/// One tab in a topic's strip. `board` is the terminal's row (working / waiting / done / idle) if it has one.
public struct TopicItem: Equatable, Sendable {
    public var tabID: UUID
    public var kind: TabKind
    public var title: String
    public var isOneOff: Bool
    public var board: TerminalBoard.Row?
}

public enum TopicRules {
    /// A thread with `topic: true` that is not closed.
    public static func isTopic(_ t: ThreadSummary) -> Bool {
        guard t.fields[.topic]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true" else { return false }
        return (t.fields[.status] ?? "open").trimmingCharacters(in: .whitespaces).lowercased() != "closed"
    }

    /// Topics placed in `space`, on a folder that still exists there.
    public static func topics(in space: Space, threads: [ThreadSummary]) -> [ThreadSummary] {
        threads.filter { t in
            guard isTopic(t), case .resolved(let spaceID, let folderID) = t.pointer, spaceID == space.id else { return false }
            return space.folder(folderID) != nil
        }
    }

    /// The sidebar groups (empty ones left out). Waiting on you: needs-you first, then the oldest
    /// move first; the other groups: newest move first.
    public static func groups(_ topics: [ThreadSummary], space: Space, facts: ThreadFacts) -> [TopicGroup] {
        struct Item { var t: ThreadSummary; var needsYou: Bool; var move: Date }
        var buckets: [TopicGroupKind: [Item]] = [:]
        for t in topics {
            let state = ThreadRules.state(fields: t.fields, pointer: t.pointer, space: space, facts: facts)
            let kind: TopicGroupKind
            var needsYou = false
            switch state {
            case .closed: continue
            case .needsYou: kind = .waitingOnYou; needsYou = true
            case .mine: kind = .waitingOnYou
            case .agentWorking, .agent: kind = .agentWorking
            case .waitingOn: kind = .waitingOnOthers
            }
            buckets[kind, default: []].append(Item(t: t, needsYou: needsYou, move: ThreadRules.lastMove(fields: t.fields, modified: t.modified)))
        }
        return TopicGroupKind.allCases.compactMap { kind in
            guard let items = buckets[kind], !items.isEmpty else { return nil }
            let ordered: [Item]
            if kind == .waitingOnYou {
                ordered = items.sorted { a, b in a.needsYou != b.needsYou ? a.needsYou : a.move < b.move }
            } else {
                ordered = items.sorted { $0.move > $1.move }
            }
            return TopicGroup(kind: kind, topics: ordered.map(\.t))
        }
    }

    /// The folder's tabs (and its subfolders') in sidebar order, kept ones first, one-off last.
    /// Home tabs are left out.
    public static func strip(folderID: UUID, space: Space, board: [UUID: TerminalBoard.Row]) -> [TopicItem] {
        let inFolder = Set(ThreadRules.tabs(inFolder: folderID, of: space))
        let items = space.tabsInSidebarOrder.filter { inFolder.contains($0.id) && !$0.isHome }.map { tab in
            TopicItem(tabID: tab.id, kind: tab.kind, title: tab.displayTitle, isOneOff: tab.isOneOff, board: board[tab.id])
        }
        return items.filter { !$0.isOneOff } + items.filter(\.isOneOff)
    }

    /// `stage` if it is one of the items, else the first kept item, else nil.
    public static func firstStage(stage: UUID?, items: [TopicItem]) -> UUID? {
        if let stage, items.contains(where: { $0.tabID == stage }) { return stage }
        return items.first { !$0.isOneOff }?.tabID
    }
}
