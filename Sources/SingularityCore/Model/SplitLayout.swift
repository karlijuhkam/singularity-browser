import Foundation

/// Split view ("tiling"): several tabs of a Space shown side by side and/or stacked.
///
/// A split is a tree. Leaves are panes (one tab each); inner nodes lay their children out
/// horizontally (side by side) or vertically (stacked), each child getting a fraction of the space.
/// Splits behave like Arc's: a `SplitGroup` remembers its tabs, selecting any of them shows the
/// whole group, and selecting a tab outside it shows that tab alone.
public enum SplitAxis: String, Codable, Hashable, Sendable {
    /// Children side by side, left to right.
    case horizontal
    /// Children stacked, top to bottom.
    case vertical
}

/// Where a new pane goes, relative to an existing one.
public enum SplitEdge: Hashable, Sendable {
    case left, right, top, bottom

    public var axis: SplitAxis {
        switch self {
        case .left, .right: return .horizontal
        case .top, .bottom: return .vertical
        }
    }

    /// Whether the new pane goes before (left/above) the existing one.
    var isBefore: Bool { self == .left || self == .top }
}

/// Direction for moving keyboard focus between panes.
public enum PaneDirection: Sendable {
    case left, right, up, down
}

/// A rectangle in a 0…1 coordinate space (the whole split is 0,0 to 1,1; y grows downwards).
public struct UnitRect: Equatable, Sendable {
    public var x, y, width, height: Double
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public indirect enum SplitNode: Codable, Hashable, Sendable {
    case pane(tabID: UUID)
    /// `fractions` has one entry per child and sums to 1.
    case split(axis: SplitAxis, children: [SplitNode], fractions: [Double])

    /// All tabs in this subtree, in reading order (left to right, top to bottom).
    public var tabIDs: [UUID] {
        switch self {
        case .pane(let id): return [id]
        case .split(_, let children, _): return children.flatMap(\.tabIDs)
        }
    }

    public func contains(_ tabID: UUID) -> Bool {
        tabIDs.contains(tabID)
    }

    /// Puts `newTab` next to `target` on the given edge.
    /// If the target already sits in a container with the same axis, the new pane becomes its
    /// sibling (sharing the target's space) instead of nesting another container.
    func inserting(_ newTab: UUID, beside target: UUID, edge: SplitEdge) -> SplitNode {
        switch self {
        case .pane(let id):
            guard id == target else { return self }
            let children: [SplitNode] = edge.isBefore ? [.pane(tabID: newTab), self] : [self, .pane(tabID: newTab)]
            return .split(axis: edge.axis, children: children, fractions: [0.5, 0.5])

        case .split(let axis, var children, var fractions):
            if axis == edge.axis, let index = children.firstIndex(of: .pane(tabID: target)) {
                let half = fractions[index] / 2
                fractions[index] = half
                let insertAt = edge.isBefore ? index : index + 1
                children.insert(.pane(tabID: newTab), at: insertAt)
                fractions.insert(half, at: insertAt)
                return .split(axis: axis, children: children, fractions: fractions)
            }
            return .split(axis: axis, children: children.map { $0.inserting(newTab, beside: target, edge: edge) }, fractions: fractions)
        }
    }

    /// The tree without `tabID`; nil if nothing is left. The remaining siblings share the space.
    func removing(_ tabID: UUID) -> SplitNode? {
        switch self {
        case .pane(let id):
            return id == tabID ? nil : self
        case .split(let axis, let children, let fractions):
            var keptChildren: [SplitNode] = []
            var keptFractions: [Double] = []
            for (child, fraction) in zip(children, fractions) {
                if let kept = child.removing(tabID) {
                    keptChildren.append(kept)
                    keptFractions.append(fraction)
                }
            }
            if keptChildren.isEmpty { return nil }
            if keptChildren.count == 1 { return keptChildren[0] }
            return .split(axis: axis, children: keptChildren, fractions: Self.normalised(keptFractions))
        }
    }

    /// Replaces the pane showing `old` with one showing `new`.
    func replacing(_ old: UUID, with new: UUID) -> SplitNode {
        switch self {
        case .pane(let id):
            return id == old ? .pane(tabID: new) : self
        case .split(let axis, let children, let fractions):
            return .split(axis: axis, children: children.map { $0.replacing(old, with: new) }, fractions: fractions)
        }
    }

    /// Simplifies the tree: a container with one child becomes that child, and a container
    /// inside a container of the same axis is merged into its parent.
    func simplified() -> SplitNode {
        guard case .split(let axis, let children, let fractions) = self else { return self }
        var flatChildren: [SplitNode] = []
        var flatFractions: [Double] = []
        for (child, fraction) in zip(children, fractions) {
            let child = child.simplified()
            if case .split(let childAxis, let grandchildren, let childFractions) = child, childAxis == axis {
                flatChildren += grandchildren
                flatFractions += childFractions.map { $0 * fraction }
            } else {
                flatChildren.append(child)
                flatFractions.append(fraction)
            }
        }
        if flatChildren.count == 1 { return flatChildren[0] }
        return .split(axis: axis, children: flatChildren, fractions: Self.normalised(flatFractions))
    }

    /// New fractions for the container at `path` (child indices from this node down).
    func settingFractions(_ newFractions: [Double], at path: [Int]) -> SplitNode {
        guard case .split(let axis, var children, let fractions) = self else { return self }
        guard let first = path.first else {
            guard newFractions.count == children.count else { return self }
            return .split(axis: axis, children: children, fractions: Self.normalised(newFractions))
        }
        guard children.indices.contains(first) else { return self }
        children[first] = children[first].settingFractions(newFractions, at: Array(path.dropFirst()))
        return .split(axis: axis, children: children, fractions: fractions)
    }

    /// Where each pane sits, in 0…1 coordinates.
    public func layoutRects(in rect: UnitRect = UnitRect(x: 0, y: 0, width: 1, height: 1)) -> [UUID: UnitRect] {
        switch self {
        case .pane(let id):
            return [id: rect]
        case .split(let axis, let children, let fractions):
            var result: [UUID: UnitRect] = [:]
            var offset = 0.0
            for (child, fraction) in zip(children, fractions) {
                let childRect = axis == .horizontal
                    ? UnitRect(x: rect.x + offset * rect.width, y: rect.y, width: fraction * rect.width, height: rect.height)
                    : UnitRect(x: rect.x, y: rect.y + offset * rect.height, width: rect.width, height: fraction * rect.height)
                result.merge(child.layoutRects(in: childRect)) { first, _ in first }
                offset += fraction
            }
            return result
        }
    }

    /// The pane next to `tabID` in a direction: the closest pane on that side that overlaps it
    /// along the other axis. Ties go to the one overlapping most, then the topmost/leftmost.
    public func neighbour(of tabID: UUID, _ direction: PaneDirection) -> UUID? {
        let rects = layoutRects()
        guard let current = rects[tabID] else { return nil }
        let epsilon = 1e-9

        func overlap(_ a0: Double, _ a1: Double, _ b0: Double, _ b1: Double) -> Double {
            max(0, min(a1, b1) - max(a0, b0))
        }

        var best: (id: UUID, distance: Double, overlap: Double, position: Double)?
        for (id, rect) in rects where id != tabID {
            let distance: Double
            let shared: Double
            switch direction {
            case .right:
                guard rect.x >= current.maxX - epsilon else { continue }
                distance = rect.x - current.maxX
                shared = overlap(rect.y, rect.maxY, current.y, current.maxY)
            case .left:
                guard rect.maxX <= current.x + epsilon else { continue }
                distance = current.x - rect.maxX
                shared = overlap(rect.y, rect.maxY, current.y, current.maxY)
            case .down:
                guard rect.y >= current.maxY - epsilon else { continue }
                distance = rect.y - current.maxY
                shared = overlap(rect.x, rect.maxX, current.x, current.maxX)
            case .up:
                guard rect.maxY <= current.y + epsilon else { continue }
                distance = current.y - rect.maxY
                shared = overlap(rect.x, rect.maxX, current.x, current.maxX)
            }
            guard shared > epsilon else { continue }
            // Final tie-breaker: the topmost (moving sideways) or leftmost (moving up/down) pane.
            let position = (direction == .left || direction == .right) ? rect.y : rect.x
            let candidate = (id: id, distance: distance, overlap: shared, position: position)
            guard let current = best else {
                best = candidate
                continue
            }
            if distance < current.distance - epsilon {
                best = candidate
            } else if abs(distance - current.distance) <= epsilon {
                if shared > current.overlap + epsilon
                    || (abs(shared - current.overlap) <= epsilon && position < current.position) {
                    best = candidate
                }
            }
        }
        return best?.id
    }

    static func normalised(_ fractions: [Double]) -> [Double] {
        let total = fractions.reduce(0, +)
        guard total > 0 else { return fractions.map { _ in 1 / Double(max(fractions.count, 1)) } }
        return fractions.map { $0 / total }
    }
}

/// A remembered split: one tree of panes.
public struct SplitGroup: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var root: SplitNode

    public init(id: UUID = UUID(), root: SplitNode) {
        self.id = id
        self.root = root
    }
}

// MARK: - Space operations

extension Space {
    /// At most this many panes in one split; beyond that panes get too small to be useful.
    public static let maxPanesPerSplit = 6

    public func splitGroup(containing tabID: UUID) -> SplitGroup? {
        splits.first { $0.root.contains(tabID) }
    }

    /// Tabs on screen: the selected tab's whole split, or just the selected tab.
    public var visibleTabIDs: [UUID] {
        guard let selected = selectedTabID else { return [] }
        return splitGroup(containing: selected)?.root.tabIDs ?? [selected]
    }

    /// Shows `tabID` next to `target` on `edge`. If `tabID` was in another split, it leaves it.
    /// Returns false (and changes nothing) for the same tab twice, unknown tabs, or a full split.
    @discardableResult
    public mutating func split(_ tabID: UUID, beside target: UUID, edge: SplitEdge) -> Bool {
        guard tabID != target, let moving = tab(tabID), let targetTab = tab(target),
              !moving.isFavorite, !targetTab.isFavorite else { return false }
        if let group = splitGroup(containing: target), !group.root.contains(tabID),
           group.root.tabIDs.count >= Self.maxPanesPerSplit {
            return false
        }
        leaveSplitForAnother(tabID)
        if let index = splits.firstIndex(where: { $0.root.contains(target) }) {
            splits[index].root = splits[index].root.inserting(tabID, beside: target, edge: edge).simplified()
        } else {
            splits.append(SplitGroup(root: SplitNode.pane(tabID: target).inserting(tabID, beside: target, edge: edge)))
        }
        return true
    }

    /// Whether one more pane fits beside `target` (a tab not in a split always has room).
    public func hasRoomInSplit(beside target: UUID) -> Bool {
        // A favorite is never in a split (the split commands refuse it), so no room beside one.
        guard let targetTab = tab(target), !targetTab.isFavorite else { return false }
        return (splitGroup(containing: target)?.root.tabIDs.count ?? 1) < Self.maxPanesPerSplit
    }

    /// Adds a new tab and shows it straight away beside `target` (right-click → Split Right →
    /// New Terminal, the split palette), selected.
    ///
    /// The tab goes where the split's sidebar row is: into the folder `folderShowing(target)`
    /// (else Tabs; never pinned), right after the split's last tab in that section (else at the
    /// section's end). The row's first tab doesn't change, so the row stays where it was.
    /// Changes nothing and returns false for a tab that is already there, an unknown target or a
    /// full split, so no stray tab is ever left at the end of Tabs.
    @discardableResult
    public mutating func addInSplit(_ newTab: BrowserTab, beside target: UUID, edge: SplitEdge) -> Bool {
        guard tab(newTab.id) == nil, !newTab.isFavorite, let targetTab = tab(target), !targetTab.isFavorite,
              hasRoomInSplit(beside: target) else { return false }
        var added = newTab
        added.isPinned = false
        added.folderID = folderShowing(targetTab)

        let members = Set(splitGroup(containing: target)?.root.tabIDs ?? [target])
        // The array order is per section, so "right after a member of the same section" is
        // right after it in the sidebar.
        if let last = tabs.lastIndex(where: { members.contains($0.id) && $0.section == added.section }) {
            tabs.insert(added, at: last + 1)
        } else {
            tabs.append(added)
        }
        guard split(added.id, beside: target, edge: edge) else {
            // Can't happen after the checks above; never leave the tab behind if it does.
            tabs.removeAll { $0.id == added.id }
            return false
        }
        selectedTabID = added.id
        return true
    }

    /// Takes a tab out of its split. A split left with one tab dissolves.
    public mutating func removeFromSplit(_ tabID: UUID) {
        removeFromSplit(tabID, keepingFolders: true)
    }

    /// `keepingFolders`: the tab stays in the sidebar as its own row, so a folder drawn after the
    /// split's row follows the tab that keeps the row's slot (its first tab in the section's array
    /// order; the row is drawn there before and after). Callers that take the tab away altogether
    /// re-anchor first (`reanchorFolders`) and pass false.
    mutating func removeFromSplit(_ tabID: UUID, keepingFolders: Bool) {
        guard let index = splits.firstIndex(where: { $0.root.contains(tabID) }) else { return }
        if keepingFolders { keepFoldersAfterSplitRow(splits[index]) }
        guard let remaining = splits[index].root.removing(tabID)?.simplified(), case .split = remaining else {
            splits.remove(at: index)
            return
        }
        splits[index].root = remaining
    }

    /// Swaps the panes of two tabs in the same split (a pane dropped onto another pane's middle).
    @discardableResult
    public mutating func swapInSplit(_ first: UUID, _ second: UUID) -> Bool {
        guard first != second, let index = splits.firstIndex(where: { $0.root.contains(first) }),
              splits[index].root.contains(second) else { return false }
        // Swap via a placeholder id so the two replacements don't overwrite each other.
        let placeholder = UUID()
        splits[index].root = splits[index].root
            .replacing(first, with: placeholder)
            .replacing(second, with: first)
            .replacing(placeholder, with: second)
        return true
    }

    /// Shows `newTab` in the pane that currently shows `oldTab` (dropping a tab from outside the
    /// split onto a pane's middle). Tabs of the same split are swapped instead.
    public mutating func replaceInSplit(_ oldTab: UUID, with newTab: UUID) {
        if swapInSplit(oldTab, newTab) { return }
        guard oldTab != newTab, let new = tab(newTab), !new.isFavorite, splitGroup(containing: oldTab) != nil else { return }
        leaveSplitForAnother(newTab)
        guard let index = splits.firstIndex(where: { $0.root.contains(oldTab) }) else { return }
        reanchorFolders(leaving: [oldTab]) // it leaves the split's row
        splits[index].root = splits[index].root.replacing(oldTab, with: newTab)
    }

    /// A tab about to join another split leaves its own: folders drawn after its old row stay
    /// after what is left of that row, not after the tab (which goes to the other split's row).
    private mutating func leaveSplitForAnother(_ tabID: UUID) {
        guard splitGroup(containing: tabID) != nil else { return }
        reanchorFolders(leaving: [tabID])
        removeFromSplit(tabID, keepingFolders: false)
    }

    /// Points the top-level folders drawn after `group`'s row at the tab in the row's slot.
    private mutating func keepFoldersAfterSplitRow(_ group: SplitGroup) {
        let members = group.root.tabIDs
        guard folders.contains(where: { $0.place?.after.map(members.contains) == true }) else { return }
        let home = splitHomeSections()[group.id]
        let section: FolderSection
        switch home {
        case .pinned: section = .pinned
        case .open: section = .open
        default: return // a row in a folder or nowhere: no top-level folder follows it
        }
        guard let slot = tabs.first(where: { members.contains($0.id) && $0.section == home })?.id else { return }
        let topLevel = Set(childFolders(of: nil).map(\.id))
        for index in folders.indices where topLevel.contains(folders[index].id) && folders[index].place?.section == section {
            if let after = folders[index].place?.after, members.contains(after) {
                folders[index].place?.after = slot
            }
        }
    }

    /// Resizes the container at `path` inside a split (after a divider drag).
    public mutating func setSplitFractions(groupID: UUID, path: [Int], fractions: [Double]) {
        guard let index = splits.firstIndex(where: { $0.id == groupID }) else { return }
        splits[index].root = splits[index].root.settingFractions(fractions, at: path)
    }
}

// MARK: - Sidebar rows

/// One row in a sidebar section: a single tab, or a whole split shown as one row (like Arc).
public enum SidebarItem: Hashable, Identifiable, Sendable {
    case tab(UUID)
    case split(groupID: UUID, tabIDs: [UUID])

    public var id: String {
        switch self {
        case .tab(let id): return "tab-\(id)"
        case .split(let groupID, _): return "split-\(groupID)"
        }
    }

    /// The tabs this row stands for.
    public var tabIDs: [UUID] {
        switch self {
        case .tab(let id): return [id]
        case .split(_, let ids): return ids
        }
    }
}

/// One row of Pinned or Tabs as drawn: a tab's or split's row, or a top-level folder (its header,
/// standing for everything inside it). See `Space.sidebarEntries`.
public enum SidebarEntry: Hashable, Identifiable, Sendable {
    case item(SidebarItem)
    case folder(UUID)

    public var id: String {
        switch self {
        case .item(let item): return item.id
        case .folder(let id): return "folder-\(id)"
        }
    }

    /// What a folder placed right below this entry stores as `FolderPlace.after`: the tab, a
    /// split's last pane (any of its tabs finds the row), or the folder.
    public var anchorID: UUID {
        switch self {
        case .item(.tab(let id)): return id
        case .item(.split(let groupID, let tabIDs)): return tabIDs.last ?? groupID
        case .folder(let id): return id
        }
    }

    /// Every id that finds this entry as an anchor.
    var ids: [UUID] {
        switch self {
        case .item(let item): return item.tabIDs
        case .folder(let id): return [id]
        }
    }
}

extension Space {
    /// Where each split's row is drawn (its "home"): the section of its first tab in the fixed
    /// section order (favorites, Pinned, folders, Tabs; `fixedSectionRank`), then array order. Not
    /// the drawn order, which is made of these rows: deciding it from that would go round in a circle.
    func splitHomeSections() -> [UUID: SidebarSection] {
        guard !splits.isEmpty else { return [:] }
        let rank = fixedSectionRank()
        var position: [UUID: Int] = [:]
        for (index, tab) in tabs.enumerated() where position[tab.id] == nil { position[tab.id] = index }
        var homes: [UUID: SidebarSection] = [:]
        for group in splits {
            let first = group.root.tabIDs.compactMap { id in tab(id) }.min { a, b in
                let ra = rank[a.section] ?? .max, rb = rank[b.section] ?? .max
                if ra != rb { return ra < rb }
                return (position[a.id] ?? .max) < (position[b.id] ?? .max)
            }
            if let first, rank[first.section] != nil { homes[group.id] = first.section }
        }
        return homes
    }

    /// The rows of a sidebar section. A split appears once, as one row, in the section of its
    /// first tab in the fixed section order (its "home"); its other tabs are not listed separately.
    public func sidebarItems(in section: SidebarSection) -> [SidebarItem] {
        let homeSection = splitHomeSections()
        var items: [SidebarItem] = []
        var emitted = Set<UUID>()
        for tab in tabs(in: section) {
            guard let group = splitGroup(containing: tab.id) else {
                items.append(.tab(tab.id))
                continue
            }
            guard homeSection[group.id] == section, emitted.insert(group.id).inserted else { continue }
            items.append(.split(groupID: group.id, tabIDs: group.root.tabIDs))
        }
        return items
    }

    /// Reorders rows within a section (SwiftUI `onMove` indices into `sidebarItems(in:)`).
    /// A split row moves all of its tabs in that section together.
    public mutating func moveSidebarItems(in section: SidebarSection, fromOffsets offsets: IndexSet, toOffset destination: Int) {
        var items = sidebarItems(in: section)
        let moving = offsets.sorted().map { items[$0] }
        let adjusted = destination - offsets.filter { $0 < destination }.count
        for offset in offsets.sorted(by: >) { items.remove(at: offset) }
        items.insert(contentsOf: moving, at: adjusted)
        fillSlots(of: section, with: items)
    }

    /// Puts `section`'s tabs into the array slots the section already has, in the order of `items`:
    /// each row's tabs (in their current array order), then any tabs not shown as rows here
    /// (members of a split whose row lives in another section). Other sections' tabs keep their slots.
    private mutating func fillSlots(of section: SidebarSection, with items: [SidebarItem]) {
        let sectionTabs = tabs(in: section).map(\.id)
        var newOrder: [UUID] = []
        var placed = Set<UUID>()
        for item in items {
            let members = Set(item.tabIDs)
            for id in sectionTabs where members.contains(id) && placed.insert(id).inserted { newOrder.append(id) }
        }
        newOrder += sectionTabs.filter { !placed.contains($0) }

        let slots = tabs.indices.filter { tabs[$0].section == section }
        let byID = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (slot, id) in zip(slots, newOrder) {
            if let tab = byID[id] { tabs[slot] = tab }
        }
    }

    /// Lays out Pinned or Tabs as `entries`, the section's full list (hidden folders included, as
    /// `sidebarEntries(in:)` gives it): the rows' tabs take the section's array slots in this order
    /// (as `moveSidebarItems` does), and each folder is placed after the entry before it (its
    /// `anchorID`; the first entry: the section's top). Only the folders' places change.
    public mutating func setEntryOrder(_ entries: [SidebarEntry], in section: FolderSection) {
        fillSlots(of: section.sidebarSection, with: entries.compactMap { entry in
            if case .item(let item) = entry { return item }
            return nil
        })
        var previous: UUID?
        for entry in entries {
            if case .folder(let id) = entry, let index = folders.firstIndex(where: { $0.id == id }) {
                folders[index].place = FolderPlace(section: section, after: previous)
            }
            previous = entry.anchorID
        }
    }

    /// Moves a single tab to row `row` of a section (a drop between rows in the sidebar). Works
    /// within a section too. A tab that is part of a split stands for the split's row (a pane
    /// header's drag carries one tab of its split): the whole split moves, as `moveSplit` does.
    /// In Pinned and Tabs `row` counts the drawn entries before the move (`sidebarEntries(in:hiding:)`,
    /// folders included, `hiding` left out) and the tab goes in front of the entry at `row`; past the
    /// end = last (see `moveEntry`). In a folder `row` counts `sidebarItems(in:)` as before.
    public mutating func moveTab(_ id: UUID, to section: SidebarSection, atRow row: Int, hiding: Set<UUID> = []) {
        guard let tab = tab(id), !tab.isFavorite, section != .favorites else { return }
        if let group = splitGroup(containing: id) {
            moveSplit(group.id, to: section, atRow: row, hiding: hiding)
            return
        }
        if let top = FolderSection(section) {
            moveEntry(.item(.tab(id)), to: top, atRow: row, hiding: hiding) { $0.moveTab(id, to: section) }
            return
        }
        if case .folder(let folderID) = section, !folders.contains(where: { $0.id == folderID }) { return }
        let foldersBefore = folders, rowsBefore = rowsOf(section)

        // Taking the tab out of the same section shifts the rows below it up by one.
        var target = row
        if tab.section == section,
           let current = sidebarItems(in: section).firstIndex(of: .tab(id)), current < row {
            target -= 1
        }
        moveTab(id, to: section) // now the section's last row
        let items = sidebarItems(in: section)
        guard let last = items.firstIndex(of: .tab(id)) else { return }
        moveSidebarItems(in: section, fromOffsets: [last], toOffset: max(0, min(target, last)))
        // Dropped where it already was: the folders keep the anchors they had.
        if rowsOf(section) == rowsBefore { folders = foldersBefore }
    }

    /// The rows of Pinned, Tabs and `section`: what a move must leave alone to count as no move.
    private func rowsOf(_ section: SidebarSection) -> [[SidebarItem]] {
        [sidebarItems(in: .pinned), sidebarItems(in: .open), sidebarItems(in: section)]
    }

    /// Moves a split's row to row `row` of `section` (past the end = last; in Pinned and Tabs `row`
    /// counts drawn entries, as for `moveTab`). Every tab of the split goes to that section, side by
    /// side in their current sidebar order, also those that were in another section (a split can
    /// span sections, e.g. a terminal opened in a split in a folder lands in Tabs). The split itself
    /// (`splits`) doesn't change. An unknown split or folder: nothing moves.
    public mutating func moveSplit(_ groupID: UUID, to section: SidebarSection, atRow row: Int, hiding: Set<UUID> = []) {
        guard let group = splits.first(where: { $0.id == groupID }), section != .favorites else { return }
        if case .folder(let folderID) = section, !folders.contains(where: { $0.id == folderID }) { return }
        let memberIDs = Set(group.root.tabIDs)
        if let top = FolderSection(section) {
            let entry = SidebarEntry.item(.split(groupID: groupID, tabIDs: group.root.tabIDs))
            moveEntry(entry, to: top, atRow: row, hiding: hiding) { space in
                space.reanchorFolders(leaving: memberIDs)
                var members = space.tabsInSidebarOrder.filter { memberIDs.contains($0.id) }
                space.tabs.removeAll { memberIDs.contains($0.id) }
                for index in members.indices { members[index].place(in: section) }
                space.tabs.append(contentsOf: members) // `setEntryOrder` gives them their slots
            }
            return
        }

        // The row the split goes in front of (nil: the end). Members may be scattered, so the
        // place is found by that row's tab, not by counting. Dropped onto its own position (its
        // own row, or the gap right after it), the next row is the anchor: nothing changes.
        let rows = sidebarItems(in: section)
        var anchorRow = max(0, row)
        if anchorRow < rows.count, case .split(let id, _) = rows[anchorRow], id == groupID {
            anchorRow += 1
        }
        let anchorTabs = anchorRow < rows.count ? Set(rows[anchorRow].tabIDs) : []
        let anchor = tabs.first { anchorTabs.contains($0.id) && $0.section == section }?.id

        let foldersBefore = folders, rowsBefore = rowsOf(section)
        defer { if rowsOf(section) == rowsBefore { folders = foldersBefore } } // dropped where it was
        reanchorFolders(leaving: memberIDs)
        var members = tabsInSidebarOrder.filter { memberIDs.contains($0.id) }
        tabs.removeAll { memberIDs.contains($0.id) }
        for index in members.indices {
            members[index].place(in: section)
        }
        if let anchor, let index = tabs.firstIndex(where: { $0.id == anchor }) {
            tabs.insert(contentsOf: members, at: index)
        } else {
            tabs.append(contentsOf: members) // array order is per section: the section's end
        }
    }

    /// One move into Pinned or Tabs at a drawn row, for a tab's or split's row or a folder:
    /// 1. The entry it goes in front of is picked from the drawn entries (`hiding` left out) before
    ///    anything changes: the one at `row`, or the next one when that is `moving` itself (dropped
    ///    onto its own row); none past the end.
    /// 2. `change` puts it into the section as before (a tab's `place(in:)`, a split's gathered
    ///    members, a folder made top-level), re-anchoring what it leaves.
    /// 3. In the section's full list (hidden folders included) it goes right before that entry,
    ///    so after any hidden folder between the two drawn rows, or last; `setEntryOrder` lays it out.
    /// 4. When Pinned and Tabs are drawn as before, it was dropped where it was: the folders keep
    ///    the places they had (a hidden folder isn't moved by a drop that changes nothing drawn).
    mutating func moveEntry(_ moving: SidebarEntry, to section: FolderSection, atRow row: Int, hiding: Set<UUID>,
                   change: (inout Space) -> Void) {
        let drawn = sidebarEntries(in: section, hiding: hiding)
        var targetIndex = max(0, row)
        if targetIndex < drawn.count, drawn[targetIndex].id == moving.id { targetIndex += 1 }
        let target = targetIndex < drawn.count ? drawn[targetIndex].id : nil
        let foldersBefore = folders
        let drawnBefore = [sidebarEntries(in: .pinned, hiding: hiding), sidebarEntries(in: .open, hiding: hiding)]

        change(&self)
        var full = sidebarEntries(in: section).filter { $0.id != moving.id }
        let index = target.flatMap { target in full.firstIndex { $0.id == target } } ?? full.count
        full.insert(moving, at: index)
        setEntryOrder(full, in: section)

        if [sidebarEntries(in: .pinned, hiding: hiding), sidebarEntries(in: .open, hiding: hiding)] == drawnBefore {
            folders = foldersBefore
        }
    }
}
