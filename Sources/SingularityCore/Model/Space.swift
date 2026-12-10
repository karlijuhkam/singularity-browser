import Foundation

/// The organising unit of the browser. Each Space has its own folder on disk, its own
/// website data store (cookies, storage), and its own tabs.
public struct Space: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// URL-safe name used for the folder on disk and the MCP tool names ("work.list_tabs").
    /// Fixed at creation: renaming a Space only changes `name`. The one exception: the Space a
    /// brand-new install makes at its first launch takes the name chosen in the welcome flow's
    /// Space step, slug included, while it has no tabs (`FirstRun.mayReslug`, `AppState.applyWelcomeSpace`).
    public var slug: String
    /// Colour as "#RRGGBB".
    public var colorHex: String
    /// Default working directory for terminal tabs (Phase 2). Stored with `~` unexpanded.
    public var workingDirectory: String
    public var folders: [Folder]
    /// All tabs in this Space. Order within each sidebar section is the order in this array.
    public var tabs: [BrowserTab]
    public var selectedTabID: UUID?
    /// Whether external agents may see and control this Space through the MCP server.
    /// Off by default; switched on per Space in the Space settings.
    public var agentsEnabled: Bool
    /// What agents may do without asking (when `agentsEnabled`). Default: ask before acting.
    public var agentPolicy: AgentPolicy
    /// Remembered split views (see SplitLayout.swift). A tab is in at most one.
    public var splits: [SplitGroup]
    /// "Let agents see console and network" for this Space (off by default). A site must be
    /// switched on as well (`SiteSettings.agentsCanInspect`); see `InspectionRules`.
    public var agentInspection: Bool
    /// The owner's per-site choices (camera, microphone, agents, plugins), keyed by site
    /// ("https://example.com"). Sites with nothing chosen are not listed.
    public var siteSettings: [String: SiteSettings]
    /// The Space's projects: named folders a terminal can start in (see Project.swift).
    public var projects: [Project]
    /// The project last chosen in the "New terminal in" picker; it is listed first there.
    public var lastProjectID: UUID?
    /// One emoji shown in the Space's circle in the rail instead of the first letter of its name
    /// (Edit Space). Nil = the letter. Only for show: the slug and tool names don't depend on it.
    public var icon: String?
    /// What the owner allowed each app of this Space (hosts it may reach, the names of its keys),
    /// keyed by the app's path inside `artifacts/` ("firma"). Apps with nothing allowed are not
    /// listed. See ArtifactApps.swift.
    public var apps: [String: AppRecord] = [:]
    /// "Topics" for this Space (Edit Space; off by default): the topic view may be used here.
    public var topicsEnabled: Bool = false
    /// The Claude config folder topics in this Space run `claude` with (stored with `~`
    /// unexpanded). Nil = the default account.
    public var claudeConfigFolder: String?
    /// Connector server URL patterns a topic's Claude may use (e.g. "https://mcp.slack.com/*").
    /// URLs, not names: Claude Code matches claude.ai connectors only by URL. Default none.
    public var topicConnectors: [String] = []
    /// "Let topic agents work between your messages: leave notes, check for news when you come back,
    /// and read a terminal that finishes or needs you" (Edit Space, on by default): the app tells the
    /// topic plugin when the owner leaves a topic, comes back to it, and when one of its terminals
    /// finishes or needs the owner.
    public var topicAgentBetweenMessages: Bool = true

    public init(
        id: UUID = UUID(),
        name: String,
        slug: String,
        colorHex: String,
        workingDirectory: String = "~",
        folders: [Folder] = [],
        tabs: [BrowserTab] = [],
        selectedTabID: UUID? = nil,
        agentsEnabled: Bool = false,
        agentPolicy: AgentPolicy = .ask,
        splits: [SplitGroup] = [],
        agentInspection: Bool = false,
        siteSettings: [String: SiteSettings] = [:],
        projects: [Project] = [],
        lastProjectID: UUID? = nil,
        icon: String? = nil
    ) {
        self.id = id
        self.name = name
        self.slug = slug
        self.colorHex = colorHex
        self.workingDirectory = workingDirectory
        self.folders = folders
        self.tabs = tabs
        self.selectedTabID = selectedTabID
        self.agentsEnabled = agentsEnabled
        self.agentPolicy = agentPolicy
        self.splits = splits
        self.agentInspection = agentInspection
        self.siteSettings = siteSettings
        self.projects = projects
        self.lastProjectID = lastProjectID
        self.icon = icon
    }

    /// Decoding by hand so that space.json files written before a field existed still load
    /// (a missing field gets its default instead of failing the whole file).
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        slug = try container.decode(String.self, forKey: .slug)
        colorHex = try container.decode(String.self, forKey: .colorHex)
        workingDirectory = try container.decodeIfPresent(String.self, forKey: .workingDirectory) ?? "~"
        folders = try container.decodeIfPresent([Folder].self, forKey: .folders) ?? []
        tabs = try container.decodeIfPresent([BrowserTab].self, forKey: .tabs) ?? []
        selectedTabID = try container.decodeIfPresent(UUID.self, forKey: .selectedTabID)
        agentsEnabled = try container.decodeIfPresent(Bool.self, forKey: .agentsEnabled) ?? false
        agentPolicy = try container.decodeIfPresent(AgentPolicy.self, forKey: .agentPolicy) ?? .ask
        splits = try container.decodeIfPresent([SplitGroup].self, forKey: .splits) ?? []
        agentInspection = try container.decodeIfPresent(Bool.self, forKey: .agentInspection) ?? false
        siteSettings = (try? container.decodeIfPresent([String: SiteSettings].self, forKey: .siteSettings)) ?? [:]
        projects = try container.decodeIfPresent([Project].self, forKey: .projects) ?? []
        lastProjectID = try container.decodeIfPresent(UUID.self, forKey: .lastProjectID)
        // Kept to one emoji whatever the file says; anything else reads as "no icon".
        icon = (try? container.decodeIfPresent(String.self, forKey: .icon)).flatMap { $0 }.flatMap(Emoji.single)
        // An unreadable value reads as "nothing allowed": the safe side.
        apps = ((try? container.decodeIfPresent([String: AppRecord].self, forKey: .apps)) ?? [:])
            .filter { ArtifactApps.isValidAppPath($0.key) }
        topicsEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .topicsEnabled)) ?? false
        claudeConfigFolder = (try? container.decodeIfPresent(String.self, forKey: .claudeConfigFolder)) ?? nil
        topicConnectors = (try? container.decodeIfPresent([String].self, forKey: .topicConnectors)) ?? []
        topicAgentBetweenMessages = (try? container.decodeIfPresent(Bool.self, forKey: .topicAgentBetweenMessages)) ?? true
        // At most 12 favorites: the first 12 (array order) stay, the rest become pinned tabs. A
        // favorite is never in a split.
        var kept = 0
        for index in tabs.indices where tabs[index].isFavorite {
            kept += 1
            if kept > Favorites.maxPerSpace {
                tabs[index].favoriteSite = nil
                tabs[index].isPinned = true
            }
        }
        for tab in tabs where tab.isFavorite { removeFromSplit(tab.id) }
    }

    // MARK: - Reading

    public func tab(_ id: UUID) -> BrowserTab? {
        tabs.first { $0.id == id }
    }

    public var selectedTab: BrowserTab? {
        selectedTabID.flatMap { tab($0) }
    }

    public func tabs(in section: SidebarSection) -> [BrowserTab] {
        tabs.filter { $0.section == section }
    }

    /// Tabs in the order the sidebar draws them: favorites, then Pinned's rows and folders, then
    /// Tabs'. A folder stands for the folders inside it (first, recursively), then its own tabs; a
    /// split's row for all its tabs. Built from the rows (`itemsInDrawnOrder`), never the other way
    /// round: `sidebarItems` decides a split's home without it (`splitHomeSections`).
    public var tabsInSidebarOrder: [BrowserTab] {
        let byID = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rank = fixedSectionRank()
        let position = Dictionary(tabs.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = itemsInDrawnOrder().flatMap { item -> [UUID] in
            guard case .split = item else { return item.tabIDs }
            // A split's tabs in the order they had before folders had places: by section, then array.
            return item.tabIDs.sorted { a, b in
                let ra = byID[a].flatMap { rank[$0.section] } ?? .max, rb = byID[b].flatMap { rank[$0.section] } ?? .max
                if ra != rb { return ra < rb }
                return (position[a] ?? .max) < (position[b] ?? .max)
            }
        }
        return favorites + rows.compactMap { byID[$0] }
    }

    /// The favorites, in the order the grid shows them.
    public var favorites: [BrowserTab] { tabs(in: .favorites) }

    /// The tabs of the list below the grid (sidebar order without favorites): what ⌃⇥ walks and
    /// what takes over a closed tab's selection.
    public var tabsInListOrder: [BrowserTab] {
        tabsInSidebarOrder.filter { !$0.isFavorite }
    }

    /// The sidebar's sections, each once, in the order their rows are first drawn: favorites,
    /// Pinned (listed at its first row of tabs) with the folders placed in it, then Tabs likewise.
    /// A folder shows the folders inside it first and its own tabs after them, so its section
    /// comes after those of the folders inside it. A section without rows is still listed.
    public var sidebarSections: [SidebarSection] {
        var result: [SidebarSection] = [.favorites]
        var seen = Set<UUID>()
        func visit(_ folderID: UUID) {
            guard seen.insert(folderID).inserted else { return }
            for child in childFolders(of: folderID) { visit(child.id) }
            result.append(.folder(folderID))
        }
        for section in [FolderSection.pinned, .open] {
            let entries = sidebarEntries(in: section)
            let firstRow = entries.firstIndex { if case .item = $0 { return true } else { return false } } ?? 0
            if entries.isEmpty { result.append(section.sidebarSection) }
            for (index, entry) in entries.enumerated() {
                if index == firstRow { result.append(section.sidebarSection) }
                if case .folder(let id) = entry { visit(id) }
            }
        }
        return result
    }

    /// The sections in the fixed order the sidebar had before folders had places: favorites,
    /// Pinned, every folder (inner ones first), Tabs. Only a split's home section is decided by it
    /// (`splitHomeSections`), so the rows never depend on the drawn order they make up.
    func fixedSectionRank() -> [SidebarSection: Int] {
        var order: [SidebarSection] = [.favorites, .pinned]
        var seen = Set<UUID>()
        func visit(_ parentID: UUID?) {
            for folder in childFolders(of: parentID) where seen.insert(folder.id).inserted {
                visit(folder.id)
                order.append(.folder(folder.id))
            }
        }
        visit(nil)
        order.append(.open)
        return Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: - Folders (a tree: see `Folder.parentID`)

    public func folder(_ id: UUID) -> Folder? {
        folders.first { $0.id == id }
    }

    /// The folders directly inside a folder, or the top-level ones for nil. A folder whose parent
    /// no longer exists counts as top-level, so it can never disappear from the sidebar.
    public func childFolders(of parentID: UUID?) -> [Folder] {
        folders.filter { child in
            let parent = child.parentID.flatMap { folder($0) }?.id
            return parent == parentID
        }
    }

    /// Every folder with how deep it is nested (0 = top level), parents before their children.
    public var foldersInTreeOrder: [(folder: Folder, depth: Int)] {
        var result: [(folder: Folder, depth: Int)] = []
        func visit(_ parentID: UUID?, _ depth: Int) {
            for folder in childFolders(of: parentID) {
                result.append((folder, depth))
                visit(folder.id, depth + 1)
            }
        }
        visit(nil, 0)
        return result
    }

    /// "Outer / Inner": a folder's name with the folders it is inside.
    public func folderPath(_ id: UUID) -> String {
        var names: [String] = []
        var seen = Set<UUID>()
        var current = folder(id)
        while let folder = current, seen.insert(folder.id).inserted {
            names.insert(folder.name, at: 0)
            current = folder.parentID.flatMap { self.folder($0) }
        }
        return names.joined(separator: " / ")
    }

    /// Whether `id` is `ancestorID` or somewhere inside it.
    public func isFolder(_ id: UUID, inside ancestorID: UUID) -> Bool {
        var seen = Set<UUID>()
        var current = folder(id)
        while let folder = current, seen.insert(folder.id).inserted {
            if folder.id == ancestorID { return true }
            current = folder.parentID.flatMap { self.folder($0) }
        }
        return false
    }

    /// Puts a folder inside another one, as the last folder there, or (nil) at the end of Tabs.
    /// Refused when the target is the folder itself or inside it (see `moveFolder(_:to:atRow:hiding:)`).
    public mutating func moveFolder(_ id: UUID, into parentID: UUID?) {
        if let parentID {
            moveFolder(id, to: .folder(parentID), atRow: .max)
        } else {
            moveFolder(id, to: .open, atRow: .max)
        }
    }

    /// Moves a folder (a drop of its header row, or the menu's Move to):
    /// - `.pinned` / `.open`: a top-level folder of that section, in front of the drawn entry at
    ///   `row` (counted before the move, `hiding` left out; past the end = last), as `moveTab` does.
    /// - `.folder(p)`: inside `p`, in front of `p`'s drawn child folder at `row` (counted before the
    ///   move, `hiding` left out); a row past them (among `p`'s tabs, which come after its folders)
    ///   or `.max` = the last of them.
    /// A top-level folder that leaves its section takes nothing along: the folders drawn after it
    /// are re-anchored to what stays. A nested folder has no `place`. False, with nothing changed,
    /// for an unknown folder or target, `.favorites`, or a target that is the folder or inside it
    /// (that would cut it off from the tree). Topics' folders are `TopicRules.folderMoveAllowed`'s.
    @discardableResult
    public mutating func moveFolder(_ id: UUID, to section: SidebarSection, atRow row: Int, hiding: Set<UUID> = []) -> Bool {
        guard folder(id) != nil else { return false }
        let wasTopLevel = childFolders(of: nil).contains { $0.id == id }
        switch section {
        case .favorites:
            return false
        case .pinned, .open:
            guard let top = FolderSection(section) else { return false }
            moveEntry(.folder(id), to: top, atRow: row, hiding: hiding) { space in
                if wasTopLevel { space.reanchorFolders(leaving: [id]) }
                guard let index = space.folders.firstIndex(where: { $0.id == id }) else { return }
                space.folders[index].parentID = nil
                space.folders[index].place = FolderPlace(section: top, after: nil) // placed for real by `setEntryOrder`
            }
            return true
        case .folder(let parentID):
            guard folder(parentID) != nil, !isFolder(parentID, inside: id) else { return false }
            let drawn = childFolders(of: parentID).map(\.id).filter { !hiding.contains($0) }
            var targetIndex = max(0, row)
            if targetIndex < drawn.count, drawn[targetIndex] == id { targetIndex += 1 }
            let target = targetIndex < drawn.count ? drawn[targetIndex] : nil
            let foldersBefore = folders, childrenBefore = childFolders(of: parentID).map(\.id)
            let wasInside = folder(id)?.parentID == parentID && childrenBefore.contains(id)

            if wasTopLevel { reanchorFolders(leaving: [id]) }
            guard let index = folders.firstIndex(where: { $0.id == id }) else { return false }
            var moved = folders.remove(at: index)
            moved.parentID = parentID
            moved.place = nil
            // `childFolders` keeps `folders` order: right before the target, or last of them.
            if let target, let at = folders.firstIndex(where: { $0.id == target }) {
                folders.insert(moved, at: at)
            } else {
                folders.append(moved)
            }
            // Dropped where it was: nothing changes.
            if wasInside, childFolders(of: parentID).map(\.id) == childrenBefore { folders = foldersBefore }
            return true
        }
    }

    /// "Make Topic" on a tab (spec 2026-12-10, item 1): adds `folder` where the tab's row is drawn
    /// (for a tab in a split, the split's row), then moves the tab, or the whole split, into it.
    /// - In Pinned or Tabs the folder becomes a top-level folder at the row's drawn place, so it
    ///   is drawn where the row was (`hiding`: topics' folders, as for every move by a drawn row).
    /// - In folder P it becomes a child of P, the last of P's child folders (a folder draws its
    ///   folders before its tabs, so it can't take the row's own place there).
    /// The folder's `parentID` and `place` are set here. False, with nothing changed, for a
    /// favorite, an unknown tab, a tab whose folder is gone, or a folder id already in use.
    @discardableResult
    public mutating func wrapInNewFolder(_ tabID: UUID, folder: Folder, hiding: Set<UUID>) -> Bool {
        guard let tab = tab(tabID), !tab.isFavorite, self.folder(folder.id) == nil else { return false }
        let group = splitGroup(containing: tabID)
        // The section the row is drawn in: a split's home, else the tab's own.
        let rowSection = group.flatMap { splitHomeSections()[$0.id] } ?? tab.section
        var added = folder
        switch rowSection {
        case .favorites:
            return false
        case .pinned, .open:
            guard let top = FolderSection(rowSection),
                  let row = sidebarEntries(in: top, hiding: hiding).firstIndex(where: { $0.ids.contains(tabID) })
            else { return false }
            added.parentID = nil
            added.place = FolderPlace(section: top, after: nil) // placed for real by `moveEntry`
            moveEntry(.folder(added.id), to: top, atRow: row, hiding: hiding) { $0.folders.append(added) }
        case .folder(let parentID):
            guard self.folder(parentID) != nil else { return false }
            added.parentID = parentID
            added.place = nil
            folders.append(added) // `childFolders` keeps `folders` order: the last of P's
        }
        moveTab(tabID, to: .folder(added.id), atRow: .max, hiding: hiding)
        return true
    }

    // MARK: - Favorites

    /// Whether the tab may become a favorite: a web tab on a site, not one already, with room (12).
    public func canAddFavorite(_ id: UUID) -> Bool {
        guard let tab = tab(id), !tab.isFavorite, Favorites.site(of: tab.url) != nil else { return false }
        return favorites.count < Favorites.maxPerSpace
    }

    /// Makes a tab a favorite at grid position `index` (past the end = last). It leaves its folder,
    /// pin, one-off mark and split. False (nothing changes) when `canAddFavorite` says no.
    @discardableResult
    public mutating func makeFavorite(_ id: UUID, at index: Int = .max) -> Bool {
        guard canAddFavorite(id), let position = tabs.firstIndex(where: { $0.id == id }) else { return false }
        reanchorFolders(leaving: [id])
        removeFromSplit(id, keepingFolders: false)
        var tab = tabs.remove(at: position)
        tab.favoriteSite = Favorites.site(of: tab.url)
        tab.isOneOff = false
        tab.place(in: .favorites)
        let current = favorites
        if index < current.count, let anchor = tabs.firstIndex(where: { $0.id == current[max(0, index)].id }) {
            tabs.insert(tab, at: anchor)
        } else {
            tabs.append(tab)
        }
        return true
    }

    /// Takes a tab out of the favorites: it becomes the last pinned tab.
    public mutating func removeFavorite(_ id: UUID) {
        guard let position = tabs.firstIndex(where: { $0.id == id }), tabs[position].isFavorite else { return }
        var tab = tabs.remove(at: position)
        tab.favoriteSite = nil
        tab.place(in: .pinned)
        tabs.append(tab)
    }

    /// Moves a favorite to grid position `index` (clamped); other sections keep their order.
    public mutating func moveFavorite(_ id: UUID, to index: Int) {
        let ids = favorites.map(\.id)
        guard let from = ids.firstIndex(of: id) else { return }
        var order = ids
        order.remove(at: from)
        order.insert(id, at: max(0, min(index, order.count)))
        let slots = tabs.indices.filter { tabs[$0].isFavorite }
        let byID = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
        for (slot, tabID) in zip(slots, order) {
            if let tab = byID[tabID] { tabs[slot] = tab }
        }
    }

    // MARK: - Changing

    /// Adds a tab to the end of its section (array order is per-section, so appending is enough).
    public mutating func append(_ tab: BrowserTab) {
        tabs.append(tab)
    }

    /// Inserts a tab right after another tab (used for links opened from a page).
    public mutating func insert(_ tab: BrowserTab, after otherID: UUID?) {
        if let otherID, let index = tabs.firstIndex(where: { $0.id == otherID }) {
            tabs.insert(tab, at: index + 1)
        } else {
            tabs.append(tab)
        }
    }

    public mutating func updateTab(_ id: UUID, _ change: (inout BrowserTab) -> Void) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        change(&tabs[index])
    }

    /// Removes a tab. If it was selected, selects its neighbour in sidebar order
    /// (the next one, or the previous one when it was last).
    public mutating func closeTab(_ id: UUID) {
        // A tab in a split hands its selection to a neighbouring pane, so the split stays on screen.
        let splitNeighbour = splitGroup(containing: id)?.root.tabIDs.first { $0 != id }
        reanchorFolders(leaving: [id])
        removeFromSplit(id, keepingFolders: false)
        let order = tabsInListOrder.map(\.id)
        tabs.removeAll { $0.id == id }
        guard selectedTabID == id else { return }
        if let splitNeighbour {
            selectedTabID = splitNeighbour
            return
        }
        guard let position = order.firstIndex(of: id) else {
            selectedTabID = nil
            return
        }
        let remaining = order.filter { $0 != id }
        if remaining.isEmpty {
            selectedTabID = nil
        } else {
            selectedTabID = remaining[min(position, remaining.count - 1)]
        }
    }

    /// Reorders tabs within one section, using SwiftUI's `onMove` semantics:
    /// `offsets` and `destination` are indices into `tabs(in: section)`.
    /// Tabs in other sections keep their positions in the array.
    public mutating func moveTabs(in section: SidebarSection, fromOffsets offsets: IndexSet, toOffset destination: Int) {
        // Indices in `tabs` that belong to this section, in order.
        let slots = tabs.indices.filter { tabs[$0].section == section }
        var sectionTabs = slots.map { tabs[$0] }

        let moving = offsets.sorted().map { sectionTabs[$0] }
        // Destination is expressed before removal; shift it left for every moved item above it.
        let adjusted = destination - offsets.filter { $0 < destination }.count
        for offset in offsets.sorted(by: >) {
            sectionTabs.remove(at: offset)
        }
        sectionTabs.insert(contentsOf: moving, at: adjusted)

        // Write the reordered tabs back into the same array slots.
        for (slot, tab) in zip(slots, sectionTabs) {
            tabs[slot] = tab
        }
    }

    /// Moves a tab to another section. It is appended at the end of that section.
    public mutating func moveTab(_ id: UUID, to section: SidebarSection) {
        guard section != .favorites, tab(id)?.isFavorite == false else { return }
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        reanchorFolders(leaving: [id])
        var tab = tabs.remove(at: index)
        tab.place(in: section)
        tabs.append(tab)
    }

    /// Deletes a folder and keeps what was in it: its tabs and the folders inside it move one
    /// level up (tabs of a top-level folder go to the open section). The folders inside a
    /// top-level folder take its place, one after the other, so they are drawn where it was; the
    /// folders that were drawn right after it follow the last of them.
    public mutating func deleteFolder(_ id: UUID) {
        guard let deleted = folder(id) else { return }
        let parentID = deleted.parentID.flatMap { folder($0) }?.id
        if childFolders(of: nil).contains(where: { $0.id == id }) {
            let section = deleted.place?.section ?? .pinned
            let children = childFolders(of: id).map(\.id)
            if children.isEmpty {
                reanchorFolders(leaving: [id])
            } else {
                let entries = sidebarEntries(in: section)
                var previous = entries.firstIndex(of: .folder(id))
                    .flatMap { survivingAnchor(in: entries, from: $0, leaving: [id], section: section) }
                for child in children {
                    if let index = folders.firstIndex(where: { $0.id == child }) {
                        folders[index].place = FolderPlace(section: section, after: previous)
                    }
                    previous = child
                }
                for index in folders.indices where folders[index].place == FolderPlace(section: section, after: id) {
                    folders[index].place?.after = previous
                }
            }
        }
        folders.removeAll { $0.id == id }
        for index in folders.indices where folders[index].parentID == id {
            folders[index].parentID = parentID
        }
        for index in tabs.indices where tabs[index].folderID == id {
            tabs[index].folderID = parentID
            if parentID == nil { tabs[index].isPinned = false }
        }
    }
}

// MARK: - The drawn order: folders among the rows of Pinned and Tabs

extension Space {
    /// The rows of Pinned or Tabs with the section's top-level folders merged in, as the sidebar
    /// draws them. A folder follows the row its `place.after` names: the row that draws that tab
    /// now (a split's row once the tab has joined a split), or another folder of the section.
    /// Folders after the same row keep `folders` order; a folder without a place, or whose anchor
    /// is in no row of the section, goes to the end. Folders in `hidden` (topics' folders) are
    /// placed first, so those chained after them keep their spot, and then left out.
    public func sidebarEntries(in section: FolderSection, hiding hidden: Set<UUID> = []) -> [SidebarEntry] {
        let rows = sidebarItems(in: section.sidebarSection)
        let candidates = childFolders(of: nil).filter { ($0.place?.section ?? .pinned) == section }
        let candidateIDs = Set(candidates.map(\.id))
        var rowOf: [UUID: Int] = [:]
        for (index, row) in rows.enumerated() {
            for id in row.tabIDs where rowOf[id] == nil { rowOf[id] = index }
        }

        enum Slot: Hashable { case start, row(Int), folder(UUID), end }
        var following: [Slot: [UUID]] = [:]
        for folder in candidates {
            let slot: Slot
            switch folder.place?.after {
            case .none:
                slot = folder.place == nil ? .end : .start
            case .some(let after):
                if let row = rowOf[after] {
                    slot = .row(row)
                } else if after != folder.id, candidateIDs.contains(after) {
                    slot = .folder(after)
                } else {
                    slot = .end
                }
            }
            following[slot, default: []].append(folder.id)
        }

        var result: [SidebarEntry] = []
        var emitted = Set<UUID>()
        func emit(after slot: Slot) {
            for id in following[slot] ?? [] where emitted.insert(id).inserted {
                result.append(.folder(id))
                emit(after: .folder(id))
            }
        }
        emit(after: .start)
        for (index, row) in rows.enumerated() {
            result.append(.item(row))
            emit(after: .row(index))
        }
        emit(after: .end)
        // Folders anchored to each other in a ring are reached by nothing: still drawn, last.
        for folder in candidates where emitted.insert(folder.id).inserted {
            result.append(.folder(folder.id))
            emit(after: .folder(folder.id))
        }
        guard !hidden.isEmpty else { return result }
        return result.filter { entry in
            if case .folder(let id) = entry { return !hidden.contains(id) }
            return true
        }
    }

    /// Every row of the tab list in drawn order, favorites left out: Pinned's, then Tabs', each
    /// folder standing for the rows of the folders inside it (first, recursively) and then its own.
    /// Folders in `hidden` and everything inside them are left out. ⌃Tab walks this.
    public func itemsInDrawnOrder(hiding hidden: Set<UUID> = []) -> [SidebarItem] {
        var result: [SidebarItem] = []
        var seen = Set<UUID>()
        func visit(_ folderID: UUID) {
            guard !hidden.contains(folderID), seen.insert(folderID).inserted else { return }
            for child in childFolders(of: folderID) { visit(child.id) }
            result += sidebarItems(in: .folder(folderID))
        }
        for section in [FolderSection.pinned, .open] {
            for entry in sidebarEntries(in: section) {
                switch entry {
                case .item(let item): result.append(item)
                case .folder(let id): visit(id)
                }
            }
        }
        return result
    }

    /// Call before tabs or top-level folders (`ids`) leave the row they are drawn in (closed,
    /// moved, out of a split, nested, deleted): every top-level folder drawn after such a row is
    /// anchored to what stays, so it keeps its place. That is the same row when other tabs of it
    /// stay (a split), else the nearest row or folder above it that stays, else the section's top.
    mutating func reanchorFolders(leaving ids: Set<UUID>) {
        guard !ids.isEmpty, folders.contains(where: { $0.place != nil }) else { return }
        var changes: [(folder: UUID, after: UUID?)] = []
        for section in [FolderSection.pinned, .open] {
            let entries = sidebarEntries(in: section)
            var entryOf: [UUID: Int] = [:]
            for (index, entry) in entries.enumerated() {
                for id in entry.ids where entryOf[id] == nil { entryOf[id] = index }
            }
            for folder in childFolders(of: nil) where folder.place?.section == section {
                guard let after = folder.place?.after, let index = entryOf[after],
                      entries[index].ids.contains(where: ids.contains) else { continue }
                changes.append((folder.id, survivingAnchor(in: entries, from: index, leaving: ids, section: section)))
            }
        }
        for change in changes {
            guard let index = folders.firstIndex(where: { $0.id == change.folder }) else { continue }
            folders[index].place?.after = change.after
        }
    }

    /// The anchor nearest above (and including) `entries[index]` that doesn't leave: a folder's id,
    /// or the last of a row's staying tabs in the section's array order. Nil: the section's top.
    func survivingAnchor(in entries: [SidebarEntry], from index: Int, leaving ids: Set<UUID>, section: FolderSection) -> UUID? {
        guard index >= 0, index < entries.count else { return nil }
        for position in stride(from: index, through: 0, by: -1) {
            switch entries[position] {
            case .folder(let id):
                if !ids.contains(id) { return id }
            case .item(let item):
                let kept = Set(item.tabIDs.filter { !ids.contains($0) })
                if let inSection = tabs.last(where: { kept.contains($0.id) && $0.section == section.sidebarSection }) {
                    return inSection.id
                }
                if let any = item.tabIDs.last(where: kept.contains) { return any }
            }
        }
        return nil
    }
}

/// Preset colours offered when creating or editing a Space.
public enum SpaceColors {
    public static let presets: [String] = [
        "#5E81F4", // blue
        "#9B6BDF", // violet
        "#E8618C", // pink
        "#F07B4F", // orange
        "#E9B949", // yellow
        "#4FB286", // green
        "#3BA7B5", // teal
        "#8A8F98", // grey
    ]
}

extension BrowserTab {
    /// Sets the fields that say which sidebar section the tab is in (not its place in that section).
    mutating func place(in section: SidebarSection) {
        switch section {
        case .favorites:
            isPinned = false
            folderID = nil
        case .pinned:
            isPinned = true
            folderID = nil
        case .open:
            isPinned = false
            folderID = nil
        case .folder(let folderID):
            self.folderID = folderID
        }
    }
}
