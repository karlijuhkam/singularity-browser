import Foundation

/// A window's place on screen, in screen coordinates (AppKit's: origin at the bottom left).
public struct WindowFrame: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// What a window shows in its content area: the classic tab view or the topic view.
public enum WindowMode: String, Codable, Sendable { case classic, topics }

/// One browser window as `state.json` keeps it (spec 2026-11-18-multi-window-design.md).
///
/// Tabs belong to Spaces, never to windows: a window only says which Space it shows, which tab
/// it has selected in each Space it showed, whether its sidebar is hidden, and where it was.
/// While a window is the front one, the app's live fields (`AppState.selectedSpaceID`, each
/// `Space.selectedTabID`) are its truth and this record is brought up to date on save and swap.
public struct BrowserWindowState: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// The Space this window shows; nil only while there is no Space at all.
    public var spaceID: UUID?
    /// Space id → the tab this window has selected there.
    public var selectedTabIDs: [UUID: UUID]
    public var sidebarHidden: Bool
    /// nil = let macOS place the window.
    public var frame: WindowFrame?
    /// The overview (threads across all Spaces) is shown above this window's Space rail.
    public var showsOverview: Bool
    /// Classic (tabs) or topics. A window starts classic.
    public var mode: WindowMode
    /// Space id → the topic (thread id) this window has selected there.
    public var selectedTopicIDs: [UUID: UUID]
    /// While the window is in topics (focus): whether its sidebar was hidden in classic, restored
    /// when it leaves focus. nil in classic (and for a window that went into topics before 0.24).
    public var sidebarHiddenBeforeFocus: Bool?
    /// The Spaces in which this window, in classic, shows its selected topic (`selectedTopicIDs`)
    /// in the topic view instead of a tab (owner correction 2, 2026-12-08: topics are topics in
    /// classic too). Set by entering a topic, cleared by selecting a tab in no topic. Kept through
    /// focus, so Back to Classic shows the topic again. Per Space, like `selectedTabIDs`.
    public var classicTopicSpaces: Set<UUID>

    public init(id: UUID = UUID(), spaceID: UUID? = nil, selectedTabIDs: [UUID: UUID] = [:],
                sidebarHidden: Bool = false, frame: WindowFrame? = nil, showsOverview: Bool = false,
                mode: WindowMode = .classic, selectedTopicIDs: [UUID: UUID] = [:], sidebarHiddenBeforeFocus: Bool? = nil,
                classicTopicSpaces: Set<UUID> = []) {
        self.id = id
        self.spaceID = spaceID
        self.selectedTabIDs = selectedTabIDs
        self.sidebarHidden = sidebarHidden
        self.frame = frame
        self.showsOverview = showsOverview
        self.mode = mode
        self.selectedTopicIDs = selectedTopicIDs
        self.sidebarHiddenBeforeFocus = sidebarHiddenBeforeFocus
        self.classicTopicSpaces = classicTopicSpaces
    }

    /// The tab this window has selected in the Space it shows.
    public var selectedTabID: UUID? {
        spaceID.flatMap { selectedTabIDs[$0] }
    }

    private enum CodingKeys: String, CodingKey { case id, spaceID, selectedTabIDs, sidebarHidden, frame, showsOverview, mode, selectedTopicIDs, sidebarHiddenBeforeFocus, classicTopicSpaces }

    // `[UUID: UUID]` would be written as a flat array of keys and values (JSON objects need
    // string keys), so the map is written as `{"<space id>": "<tab id>"}` instead.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        spaceID = try container.decodeIfPresent(UUID.self, forKey: .spaceID)
        let raw = (try? container.decodeIfPresent([String: String].self, forKey: .selectedTabIDs)) ?? [:]
        var map: [UUID: UUID] = [:]
        for (key, value) in raw {
            if let space = UUID(uuidString: key), let tab = UUID(uuidString: value) { map[space] = tab }
        }
        selectedTabIDs = map
        let rawTopics = (try? container.decodeIfPresent([String: String].self, forKey: .selectedTopicIDs)) ?? [:]
        var topics: [UUID: UUID] = [:]
        for (key, value) in rawTopics {
            if let space = UUID(uuidString: key), let topic = UUID(uuidString: value) { topics[space] = topic }
        }
        selectedTopicIDs = topics
        mode = (try? container.decodeIfPresent(WindowMode.self, forKey: .mode)) ?? .classic
        sidebarHidden = try container.decodeIfPresent(Bool.self, forKey: .sidebarHidden) ?? false
        frame = try? container.decodeIfPresent(WindowFrame.self, forKey: .frame)
        showsOverview = (try? container.decodeIfPresent(Bool.self, forKey: .showsOverview)) ?? false
        sidebarHiddenBeforeFocus = try? container.decodeIfPresent(Bool.self, forKey: .sidebarHiddenBeforeFocus)
        let rawClassic = (try? container.decodeIfPresent([String].self, forKey: .classicTopicSpaces)) ?? []
        classicTopicSpaces = Set(rawClassic.compactMap(UUID.init(uuidString:)))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(spaceID, forKey: .spaceID)
        var raw: [String: String] = [:]
        for (space, tab) in selectedTabIDs { raw[space.uuidString] = tab.uuidString }
        try container.encode(raw, forKey: .selectedTabIDs)
        try container.encode(sidebarHidden, forKey: .sidebarHidden)
        try container.encodeIfPresent(frame, forKey: .frame)
        try container.encode(showsOverview, forKey: .showsOverview)
        try container.encode(mode, forKey: .mode)
        var rawTopics: [String: String] = [:]
        for (space, topic) in selectedTopicIDs { rawTopics[space.uuidString] = topic.uuidString }
        try container.encode(rawTopics, forKey: .selectedTopicIDs)
        try container.encodeIfPresent(sidebarHiddenBeforeFocus, forKey: .sidebarHiddenBeforeFocus)
        try container.encode(classicTopicSpaces.map(\.uuidString).sorted(), forKey: .classicTopicSpaces)
    }
}

/// The rules that keep several windows apart. Pure: the app calls them after every change.
///
/// The one rule that matters: a tab is on screen in one window at most (its web view or terminal
/// view can only be in one place). The front window always wins; every other window that would
/// show the same tab (or a tab of the same split) moves to a free neighbour, or shows nothing.
public enum WindowLayout {
    /// What a window with `selected` selected in `space` shows: the tab and its whole split.
    public static func shownTabIDs(in space: Space, selected: UUID?) -> Set<UUID> {
        guard let selected, space.tab(selected) != nil else { return [] }
        return Set(space.splitGroup(containing: selected)?.root.tabIDs ?? [selected])
    }

    /// The tab a window should select in `space` when the tabs in `taken` are on screen elsewhere:
    /// `preferring` while it (with its split) is free, else the nearest free tab after it in sidebar
    /// order, then before it; without a usable `preferring`, the first free tab. nil when none is free.
    public static func freeTab(in space: Space, preferring: UUID?, taken: Set<UUID>) -> UUID? {
        func isFree(_ id: UUID) -> Bool { shownTabIDs(in: space, selected: id).isDisjoint(with: taken) }
        let order = space.tabsInSidebarOrder.map(\.id)
        // A favorite is kept while free (windows remember it as their selection), but is never
        // the replacement for a tab that isn't free.
        let listed = Set(space.tabsInListOrder.map(\.id))
        func isFreeListed(_ id: UUID) -> Bool { listed.contains(id) && isFree(id) }
        guard let preferring, let position = order.firstIndex(of: preferring) else {
            return order.first(where: isFreeListed)
        }
        if isFree(preferring) { return preferring }
        if let after = order[(position + 1)...].first(where: isFreeListed) { return after }
        return order[..<position].reversed().first(where: isFreeListed)
    }

    /// Fixes every window except the front one: a Space that is gone becomes the first Space; a
    /// selection that is gone or on screen in the front window (or an earlier window, in order)
    /// moves to `freeTab`; entries for Spaces or tabs that no longer exist are dropped. The front
    /// window's record is returned as it was: its truth is the live fields passed in.
    ///
    /// `stages`: windows in topic mode, each with its topic's stage tab (nil: the topic has none).
    /// Such a window shows its stage tab while it is free, else nothing: it never falls back to
    /// `freeTab`, which could put a tab from outside the topic on screen there.
    public static func reconcile(_ windows: [BrowserWindowState], frontID: UUID?, frontSpaceID: UUID?,
                                 frontSelected: UUID?, spaces: [Space],
                                 stages: [UUID: UUID?] = [:]) -> [BrowserWindowState] {
        let byID = Dictionary(spaces.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Space id → the tabs on screen in windows already settled.
        var taken: [UUID: Set<UUID>] = [:]
        if let frontSpaceID, let space = byID[frontSpaceID] {
            taken[frontSpaceID] = shownTabIDs(in: space, selected: frontSelected)
        }
        var result = windows
        for index in result.indices where result[index].id != frontID {
            var window = result[index]
            if window.spaceID.flatMap({ byID[$0] }) == nil { window.spaceID = spaces.first?.id }
            window.selectedTabIDs = window.selectedTabIDs.filter { spaceID, tabID in
                byID[spaceID]?.tab(tabID) != nil
            }
            if let spaceID = window.spaceID, let space = byID[spaceID], let pinned = stages[window.id] {
                let stage = pinned.flatMap { space.tab($0) != nil ? $0 : nil }
                let free = stage.map { shownTabIDs(in: space, selected: $0).isDisjoint(with: taken[spaceID] ?? []) } ?? false
                window.selectedTabIDs[spaceID] = free ? stage : nil
                taken[spaceID, default: []].formUnion(shownTabIDs(in: space, selected: window.selectedTabIDs[spaceID]))
            } else if let spaceID = window.spaceID, let space = byID[spaceID] {
                let current = window.selectedTabIDs[spaceID]
                let needsMove = current == nil
                    || !shownTabIDs(in: space, selected: current).isDisjoint(with: taken[spaceID] ?? [])
                // A window whose tab vanished keeps showing something when it can; one that never
                // had a tab here (an empty Space shown) is left empty until the owner picks one.
                let hadSelection = windows[index].selectedTabIDs[spaceID] != nil
                if needsMove && (current != nil || hadSelection) {
                    window.selectedTabIDs[spaceID] = freeTab(in: space, preferring: current, taken: taken[spaceID] ?? [])
                }
                taken[spaceID, default: []].formUnion(shownTabIDs(in: space, selected: window.selectedTabIDs[spaceID]))
            }
            result[index] = window
        }
        return result
    }
}
