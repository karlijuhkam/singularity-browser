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
    /// The count of new things the topic's agent set on this tab (`topic_update`'s `badges`); nil: none.
    public var badge: Int? = nil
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
            // Equal moves: title, then the file's path, so the order never depends on the input's.
            func tie(_ a: Item, _ b: Item) -> Bool {
                a.t.title != b.t.title ? a.t.title < b.t.title : a.t.path < b.t.path
            }
            let ordered: [Item]
            if kind == .waitingOnYou {
                ordered = items.sorted { a, b in
                    if a.needsYou != b.needsYou { return a.needsYou }
                    return a.move != b.move ? a.move < b.move : tie(a, b)
                }
            } else {
                ordered = items.sorted { a, b in a.move != b.move ? a.move > b.move : tie(a, b) }
            }
            return TopicGroup(kind: kind, topics: ordered.map(\.t))
        }
    }

    /// Markdown as plain text, for the topic's "Where I left off" when no plugin draws it: headings'
    /// `#`, emphasis (`*x*`, `**x**`, `_x_`, `__x__`, `~~x~~`), code ticks and link targets
    /// (`[text](url)` → text) drop out; a `*` or `+` bullet becomes `-`. Words are never removed, and a
    /// marker that isn't one (`2 * 3`, `snake_case`) stays. The result is still untrusted text.
    public static func plainMarkdown(_ text: String) -> String {
        let rules: [(String, String)] = [
            (#"(?m)^[ \t]{0,3}#{1,6}[ \t]+"#, ""),
            (#"(?m)^([ \t]*)[*+][ \t]+"#, "$1- "),
            (#"\[([^\]\n]+)\]\([^)\n]*\)"#, "$1"),
            (#"\*\*(?=\S)([^\n]*?\S)\*\*"#, "$1"),
            (#"(?<![\w])__(?=\S)([^\n]*?\S)__(?![\w])"#, "$1"),
            (#"~~(?=\S)([^\n]*?\S)~~"#, "$1"),
            (#"(?<![\w*])\*(?=[^\s*])([^\n*]*?[^\s*])?\*(?![\w*])"#, "$1"),
            (#"(?<![\w])_(?=[^\s_])([^\n_]*?[^\s_])?_(?![\w])"#, "$1"),
            (#"`([^`\n]+)`"#, "$1"),
        ]
        var result = text
        for (pattern, template) in rules {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: template)
        }
        return result
    }

    /// The folder's tabs (and its subfolders') in sidebar order, kept ones first, one-off last.
    /// A home tab in the folder is an item too: ⌘T in topic mode makes the home inside the topic.
    /// `badges`: the topic's badges (`TopicMemory.badges`), carried on the items.
    public static func strip(folderID: UUID, space: Space, board: [UUID: TerminalBoard.Row],
                             badges: [UUID: Int] = [:]) -> [TopicItem] {
        let inFolder = Set(ThreadRules.tabs(inFolder: folderID, of: space))
        let items = space.tabsInSidebarOrder.filter { inFolder.contains($0.id) }.map { tab in
            TopicItem(tabID: tab.id, kind: tab.kind, title: tab.displayTitle, isOneOff: tab.isOneOff, board: board[tab.id],
                      badge: badges[tab.id])
        }
        return items.filter { !$0.isOneOff } + items.filter(\.isOneOff)
    }

    /// Where a pill dragged on the strip goes in the sidebar: the section and row to hand to
    /// `Space.moveTab(_:to:atRow:)`, so the sidebar's order is the only order there is.
    /// `target` is the pill the dragged one was dropped in front of (nil: after the last kept pill).
    /// The row counts `sidebarItems(in:)` of the folder the target is in (the topic's folder or one
    /// inside it), so a drop in front of a pill from a subfolder puts the tab into that subfolder.
    /// One-off pages stay at the end of the strip: they are neither dragged nor dropped in front of
    /// (nil), and a drop after the last kept pill lands at the end of the topic's own folder, which
    /// is still in front of them. Also nil for a drop onto the pill itself or onto a pill of its own
    /// split (nothing moves), and for tabs that are not in `items`.
    public static func stripMove(_ dragged: UUID, before target: UUID?, items: [TopicItem], topicFolder: UUID,
                                 space: Space) -> (section: SidebarSection, row: Int)? {
        guard let item = items.first(where: { $0.tabID == dragged }), !item.isOneOff else { return nil }
        guard let target else { return (.folder(topicFolder), .max) }
        guard target != dragged, let targetItem = items.first(where: { $0.tabID == target }), !targetItem.isOneOff,
              let folderID = space.tab(target)?.folderID else { return nil }
        if let group = space.splitGroup(containing: dragged), group.root.tabIDs.contains(target) { return nil }
        let section = SidebarSection.folder(folderID)
        guard let row = space.sidebarItems(in: section).firstIndex(where: { $0.tabIDs.contains(target) }) else { return nil }
        return (section, row)
    }

    /// The one-off pages leaving the topic drops: web tabs marked `isOneOff` in the topic's folder
    /// or a folder inside it (the walk of `TopicScope.tabIDs`, less any other topic's folder inside
    /// it), never one in `onScreen`. A terminal, note or other kind is never dropped, even if
    /// marked. In the Space's tab order.
    public static func oneOffsToDrop(folderID: UUID, space: Space, onScreen: Set<UUID>,
                                     otherTopicFolders: Set<UUID>) -> [UUID] {
        let scope = TopicScope.tabIDs(topicFolder: folderID, space: space, otherTopicFolders: otherTopicFolders)
        return space.tabs.filter { tab in
            guard tab.isOneOff, scope.contains(tab.id), !onScreen.contains(tab.id), case .web = tab.kind else { return false }
            return true
        }.map(\.id)
    }

    /// `stage` if it is one of the items, else the first kept item, else nil.
    public static func firstStage(stage: UUID?, items: [TopicItem]) -> UUID? {
        if let stage, items.contains(where: { $0.tabID == stage }) { return stage }
        return items.first { !$0.isOneOff }?.tabID
    }

    /// The item that takes the stage when `closed` goes: the one right of it in strip order, else
    /// the one to its left, else nil (it was the only one, or isn't in `items`).
    public static func stageAfterClosing(_ closed: UUID, items: [TopicItem]) -> UUID? {
        guard let index = items.firstIndex(where: { $0.tabID == closed }) else { return nil }
        if items.indices.contains(index + 1) { return items[index + 1].tabID }
        return index > 0 ? items[index - 1].tabID : nil
    }

    /// The folders the classic tab list shows under `parentID` (nil: the top level): every child
    /// folder but the folders of open topics (`topicFolders`), which are rows of the Topics section
    /// instead (owner correction 2). A topic folder's own subfolders and tabs are its items, so they
    /// are never listed either: the list never descends into a folder it leaves out.
    public static func classicFolders(of parentID: UUID?, in space: Space, topicFolders: Set<UUID>) -> [Folder] {
        space.childFolders(of: parentID).filter { !topicFolders.contains($0.id) }
    }

    /// Where a topic works (spec 2026-12-10, item 3): its folder's project (own or inherited),
    /// else the Space's first project; nil only in a Space without projects (the topic agent then
    /// starts in its own empty work folder). `Space.effectiveProject` itself is unchanged.
    public static func topicProject(folderID: UUID, in space: Space) -> Project? {
        space.effectiveProject(ofFolder: folderID) ?? space.projects.first
    }

    /// "Make Topic" on a tab or terminal (spec 2026-12-10, item 1): the new folder's name, the tab's
    /// title cleaned as a captured line (`CaptureRules.clean`: one line, no control characters) and
    /// cut to 60 characters, or "Topic" when nothing is left.
    public static func folderName(forTabTitle title: String) -> String {
        guard let clean = CaptureRules.clean(title) else { return "Topic" }
        return String(clean.prefix(60))
    }

    /// The project of the folder "Make Topic" makes around a tab: a terminal's own project (one the
    /// Space still has) when it differs from what the folder would inherit from `parentFolder`, so
    /// the topic's agent starts where the terminal works. Nil otherwise (a page, a terminal without
    /// a project, or one already in the inherited project): the folder inherits.
    public static func projectForTabTopic(tab: BrowserTab, space: Space, parentFolder: UUID?) -> UUID? {
        guard tab.isTerminal, let own = space.project(tab.projectID) else { return nil }
        return own.id == space.effectiveProject(ofFolder: parentFolder)?.id ? nil : own.id
    }

    /// May the owner move folder `id` to `section` (a drag of its header, the menu's Move to)?
    /// Topics never nest and a topic's folder stays where it is: no when `id` is a topic's folder
    /// or inside one, when the target folder is a topic's folder or inside one, when the target is
    /// `id` or inside it, or for favorites. A folder holding a topic may move (the topic goes along,
    /// still nested in nothing that is a topic).
    public static func folderMoveAllowed(_ id: UUID, to section: SidebarSection, space: Space, topicFolders: Set<UUID>) -> Bool {
        if topicFolders.contains(where: { space.isFolder(id, inside: $0) }) { return false }
        switch section {
        case .favorites:
            return false
        case .pinned, .open:
            return true
        case .folder(let target):
            if target == id || space.isFolder(target, inside: id) { return false }
            return !topicFolders.contains { space.isFolder(target, inside: $0) }
        }
    }
}
