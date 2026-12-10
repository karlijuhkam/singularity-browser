import Foundation
import Testing
@testable import SingularityCore

/// A folder's place in Pinned or Tabs (spec docs/superpowers/specs/2026-12-10-sidebar-topics-polish-design.md,
/// items 2 and 6): folders and tabs share one drawn order within a section.
@Suite struct FolderPlaceTests {
    func web(_ title: String, pinned: Bool = false, in folder: UUID? = nil) -> BrowserTab {
        var tab = BrowserTab.web(URL(string: "https://\(title.lowercased()).example.com/")!, title: title)
        tab.isPinned = pinned
        tab.folderID = folder
        return tab
    }

    func space(_ tabs: [BrowserTab], folders: [Folder] = []) -> Space {
        Space(name: "S", slug: "s", colorHex: "#000000", folders: folders, tabs: tabs)
    }

    @Test func filesWithoutPlacesMigrateToTheEndOfPinned() throws {
        let p = UUID(), f1 = UUID(), f2 = UUID(), child = UUID(), open = UUID()
        let json = """
        {"id": "6F1B1F0E-7C0B-4E9B-8B8F-0A1B2C3D4E5F", "name": "Work", "slug": "work", "colorHex": "#5E81F4",
         "folders": [
           {"id": "\(f1)", "name": "F1", "isExpanded": true},
           {"id": "\(child)", "name": "C", "isExpanded": true, "parentID": "\(f1)"},
           {"id": "\(f2)", "name": "F2", "isExpanded": false}
         ],
         "tabs": [
           {"id": "\(open)", "kind": {"home": {}}, "title": "O", "isPinned": false},
           {"id": "\(p)", "kind": {"home": {}}, "title": "P", "isPinned": true}
         ]}
        """
        let s = try JSONDecoder().decode(Space.self, from: Data(json.utf8))
        #expect(s.sidebarEntries(in: .pinned) == [.item(.tab(p)), .folder(f1), .folder(f2)])
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(open))])
        #expect(s.folder(child)?.place == nil)
        #expect(s.folder(f1)?.place == nil)
    }

    @Test func aFolderSitsBetweenTwoTabs() {
        let a = web("A"), b = web("B")
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: a.id))
        let s = space([a, b], folders: [f])
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .folder(f.id), .item(.tab(b.id))])
        #expect(s.sidebarEntries(in: .pinned) == [])
    }

    @Test func aFolderFirstInASection() {
        let a = web("A")
        let f = Folder(name: "F", place: FolderPlace(section: .pinned, after: nil))
        let p = web("P", pinned: true)
        let s = space([a, p], folders: [f])
        #expect(s.sidebarEntries(in: .pinned) == [.folder(f.id), .item(.tab(p.id))])
    }

    @Test func aNewTopLevelFolderWithoutPlaceIsLastInPinned() {
        let p1 = web("P1", pinned: true), p2 = web("P2", pinned: true)
        let placed = Folder(name: "Placed", place: FolderPlace(section: .pinned, after: p1.id))
        var s = space([p1, p2], folders: [placed])
        let new = Folder(name: "New")
        s.folders.append(new)
        #expect(s.sidebarEntries(in: .pinned) == [.item(.tab(p1.id)), .folder(placed.id), .item(.tab(p2.id)), .folder(new.id)])
    }

    @Test func foldersChainAndTiesKeepFoldersOrder() {
        let a = web("A"), b = web("B")
        let f1 = Folder(name: "F1", place: FolderPlace(section: .open, after: a.id))
        let f2 = Folder(name: "F2", place: FolderPlace(section: .open, after: a.id))
        let g = Folder(name: "G", place: FolderPlace(section: .open, after: f1.id))
        let s = space([a, b], folders: [f1, f2, g])
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .folder(f1.id), .folder(g.id), .folder(f2.id), .item(.tab(b.id))])
    }

    @Test func anchorCyclesAndSelfAnchorsStillShow() {
        let a = web("A")
        let id1 = UUID(), id2 = UUID(), id3 = UUID()
        let f1 = Folder(id: id1, name: "F1", place: FolderPlace(section: .open, after: id2))
        let f2 = Folder(id: id2, name: "F2", place: FolderPlace(section: .open, after: id1))
        let f3 = Folder(id: id3, name: "F3", place: FolderPlace(section: .open, after: id3))
        let s = space([a], folders: [f1, f2, f3])
        let entries = s.sidebarEntries(in: .open)
        #expect(entries.first == .item(.tab(a.id)))
        #expect(Set(entries) == [.item(.tab(a.id)), .folder(id1), .folder(id2), .folder(id3)])
        #expect(entries.count == 4)
    }

    @Test func closingTheTabAboveAFolderKeepsItsPlace() {
        let a = web("A"), b = web("B")
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: a.id))
        var s = space([a, b], folders: [f])
        s.closeTab(a.id)
        #expect(s.sidebarEntries(in: .open) == [.folder(f.id), .item(.tab(b.id))])
        #expect(s.folder(f.id)?.place?.after == nil)
        #expect(s.folder(f.id)?.place?.section == .open)
    }

    @Test func closingTheTabAboveTakesTheRowAboveIt() {
        let a = web("A"), b = web("B"), c = web("C")
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: b.id))
        var s = space([a, b, c], folders: [f])
        s.closeTab(b.id)
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .folder(f.id), .item(.tab(c.id))])
        #expect(s.folder(f.id)?.place?.after == a.id)
    }

    @Test func aHiddenFolderComesBackWhereItSat() {
        let a = web("A"), b = web("B")
        let h = Folder(name: "H", place: FolderPlace(section: .open, after: a.id))
        var s = space([a, b], folders: [h])
        #expect(s.sidebarEntries(in: .open, hiding: [h.id]) == [.item(.tab(a.id)), .item(.tab(b.id))])
        s.closeTab(a.id)
        #expect(s.sidebarEntries(in: .open, hiding: [h.id]) == [.item(.tab(b.id))])
        #expect(s.sidebarEntries(in: .open) == [.folder(h.id), .item(.tab(b.id))])
    }

    @Test func aFolderAfterAHiddenOneKeepsItsPlace() {
        let a = web("A"), b = web("B")
        let h = Folder(name: "H", place: FolderPlace(section: .open, after: a.id))
        let g = Folder(name: "G", place: FolderPlace(section: .open, after: h.id))
        let s = space([a, b], folders: [h, g])
        #expect(s.sidebarEntries(in: .open, hiding: [h.id]) == [.item(.tab(a.id)), .folder(g.id), .item(.tab(b.id))])
    }

    @Test func aMissingAnchorGoesToTheEnd() {
        let a = web("A"), b = web("B")
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: UUID()))
        let s = space([a, b], folders: [f])
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .item(.tab(b.id)), .folder(f.id)])
    }

    @Test func anAnchorInAnotherSectionGoesToTheEnd() {
        let p = web("P", pinned: true), a = web("A"), b = web("B")
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: p.id))
        let s = space([p, a, b], folders: [f])
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .item(.tab(b.id)), .folder(f.id)])
        #expect(s.sidebarEntries(in: .pinned) == [.item(.tab(p.id))])
    }

    @Test func aFolderAnchoredToATabThatJoinsASplitStaysAfterItsRow() {
        let a = web("A"), b = web("B"), c = web("C")
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: c.id))
        var s = space([a, b, c], folders: [f])
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .item(.tab(b.id)), .item(.tab(c.id)), .folder(f.id)])
        // C joins A's split: the split's row is drawn where A was, and F follows that row.
        do { let r = s.split(c.id, beside: a.id, edge: .right); #expect(r) }
        let group = s.splitGroup(containing: a.id)!
        let row = SidebarItem.split(groupID: group.id, tabIDs: group.root.tabIDs)
        #expect(s.sidebarEntries(in: .open) == [.item(row), .folder(f.id), .item(.tab(b.id))])
    }

    @Test func aFolderAnchoredToASplitMemberStaysWhenThatTabLeavesTheSplit() {
        let a = web("A"), c = web("C"), b = web("B")
        var s = space([a, c, b])
        do { let r = s.split(b.id, beside: a.id, edge: .right); #expect(r) }
        let group = s.splitGroup(containing: a.id)!
        let row = SidebarItem.split(groupID: group.id, tabIDs: group.root.tabIDs)
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: SidebarEntry.item(row).anchorID))
        s.folders.append(f)
        #expect(s.sidebarEntries(in: .open) == [.item(row), .folder(f.id), .item(.tab(c.id))])
        s.removeFromSplit(b.id)
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .folder(f.id), .item(.tab(c.id)), .item(.tab(b.id))])
    }

    @Test func aFolderAfterASplitStaysWhenItsFirstTabLeavesTheSplit() {
        let a = web("A"), c = web("C"), b = web("B")
        var s = space([a, c, b])
        do { let r = s.split(b.id, beside: a.id, edge: .right); #expect(r) }
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: b.id))
        s.folders.append(f)
        // A keeps the row's slot (the row was drawn at A): F stays right below it.
        s.removeFromSplit(a.id)
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .folder(f.id), .item(.tab(c.id)), .item(.tab(b.id))])
    }

    @Test func aFolderFollowsWhatIsLeftOfABiggerSplit() {
        let a = web("A"), c = web("C"), b = web("B"), d = web("D")
        var s = space([a, c, b, d])
        do { let r = s.split(b.id, beside: a.id, edge: .right); #expect(r) }
        do { let r = s.split(d.id, beside: b.id, edge: .right); #expect(r) }
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: d.id))
        s.folders.append(f)
        s.removeFromSplit(b.id)
        let group = s.splitGroup(containing: a.id)!
        let row = SidebarItem.split(groupID: group.id, tabIDs: group.root.tabIDs)
        #expect(s.sidebarEntries(in: .open) == [.item(row), .folder(f.id), .item(.tab(c.id)), .item(.tab(b.id))])
    }

    @Test func aTabMovingToAnotherSplitLeavesTheFolderAfterItsOldRow() {
        let a = web("A"), b = web("B"), c = web("C"), d = web("D")
        var s = space([a, b, c, d])
        do { let r = s.split(b.id, beside: a.id, edge: .right); #expect(r) }
        do { let r = s.split(d.id, beside: c.id, edge: .right); #expect(r) }
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: a.id))
        s.folders.append(f)
        do { let r = s.split(a.id, beside: c.id, edge: .left); #expect(r) }
        let group = s.splitGroup(containing: c.id)!
        let row = SidebarItem.split(groupID: group.id, tabIDs: group.root.tabIDs)
        // The C|D split now has A, so its row is drawn where A is; F stays after B, what is left of its old row.
        #expect(s.sidebarEntries(in: .open) == [.item(row), .item(.tab(b.id)), .folder(f.id)])
        #expect(s.folder(f.id)?.place?.after == b.id)
    }

    @Test func closingTheAnchorOfASplitKeepsTheFolderAfterTheRest() {
        let a = web("A"), b = web("B"), d = web("D"), c = web("C")
        var s = space([a, b, d, c])
        do { let r = s.split(b.id, beside: a.id, edge: .right); #expect(r) }
        do { let r = s.split(d.id, beside: b.id, edge: .right); #expect(r) }
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: d.id))
        s.folders.append(f)
        s.closeTab(d.id)
        let group = s.splitGroup(containing: a.id)!
        let row = SidebarItem.split(groupID: group.id, tabIDs: group.root.tabIDs)
        #expect(s.sidebarEntries(in: .open) == [.item(row), .folder(f.id), .item(.tab(c.id))])
    }

    @Test func movingASplitAwayKeepsTheFolderWhereItWas() {
        let x = web("X"), a = web("A"), b = web("B"), c = web("C")
        var s = space([x, a, b, c])
        do { let r = s.split(b.id, beside: a.id, edge: .right); #expect(r) }
        let group = s.splitGroup(containing: a.id)!
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: b.id))
        s.folders.append(f)
        s.moveSplit(group.id, to: .pinned, atRow: 0)
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(x.id)), .folder(f.id), .item(.tab(c.id))])
        #expect(s.folder(f.id)?.place?.after == x.id)
    }

    @Test func movingATabToAnotherSectionKeepsTheFolderWhereItWas() {
        let a = web("A"), b = web("B")
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: a.id))
        var s = space([a, b], folders: [f])
        s.moveTab(a.id, to: .pinned)
        #expect(s.sidebarEntries(in: .open) == [.folder(f.id), .item(.tab(b.id))])
        #expect(s.sidebarEntries(in: .pinned) == [.item(.tab(a.id))])
    }

    @Test func droppingATabOnItsOwnRowChangesNothing() {
        let a = web("A"), b = web("B")
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: a.id))
        var s = space([a, b], folders: [f])
        let before = s
        s.moveTab(a.id, to: .open, atRow: 0)
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .folder(f.id), .item(.tab(b.id))])
        #expect(s == before)
    }

    // Task 2's review: with entries A, F, B a drop meaning "A below F" (row 2, in front of B)
    // was taken for no move, because rows counted tabs only.
    @Test func aTabDroppedBelowAFolderMovesThere() {
        let a = web("A"), b = web("B")
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: a.id))
        var s = space([a, b], folders: [f])
        s.moveTab(a.id, to: .open, atRow: 2)
        #expect(s.sidebarEntries(in: .open) == [.folder(f.id), .item(.tab(a.id)), .item(.tab(b.id))])
        s.moveTab(a.id, to: .open, atRow: 0)
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .folder(f.id), .item(.tab(b.id))])
    }

    // MARK: Moves by drawn row (Task 3)

    @Test func setEntryOrderGivesBackTheSameEntries() {
        let p = web("P", pinned: true), a = web("A"), b = web("B"), c = web("C")
        var s = space([a, p, b, c])
        do { let r = s.split(c.id, beside: b.id, edge: .right); #expect(r) }
        let group = s.splitGroup(containing: b.id)!
        let row = SidebarItem.split(groupID: group.id, tabIDs: group.root.tabIDs)
        let f = Folder(name: "F"), g = Folder(name: "G")
        s.folders = [f, g]
        let order: [SidebarEntry] = [.folder(g.id), .item(row), .folder(f.id), .item(.tab(a.id))]
        s.setEntryOrder(order, in: .open)
        #expect(s.sidebarEntries(in: .open) == order)
        #expect(s.folder(g.id)?.place == FolderPlace(section: .open, after: nil))
        #expect(s.folder(f.id)?.place == FolderPlace(section: .open, after: c.id))
        #expect(s.sidebarEntries(in: .pinned) == [.item(.tab(p.id))])
        #expect(s.tabs.map(\.id) == [b.id, p.id, c.id, a.id]) // Pinned's slot stays where it was
    }

    @Test func aFolderMovesBetweenPinnedRows() {
        let p1 = web("P1", pinned: true), p2 = web("P2", pinned: true)
        let f = Folder(name: "F")
        var s = space([p1, p2], folders: [f])
        #expect(s.sidebarEntries(in: .pinned) == [.item(.tab(p1.id)), .item(.tab(p2.id)), .folder(f.id)])
        let moved = s.moveFolder(f.id, to: .pinned, atRow: 1)
        #expect(moved)
        #expect(s.sidebarEntries(in: .pinned) == [.item(.tab(p1.id)), .folder(f.id), .item(.tab(p2.id))])
    }

    @Test func aFolderMovesWithinItsSection() {
        let a = web("A"), b = web("B"), c = web("C")
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: a.id))
        var s = space([a, b, c], folders: [f])
        // Row 3 counts the entries before the move: in front of C.
        s.moveFolder(f.id, to: .open, atRow: 3)
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .item(.tab(b.id)), .folder(f.id), .item(.tab(c.id))])
        s.moveFolder(f.id, to: .open, atRow: 0)
        #expect(s.sidebarEntries(in: .open) == [.folder(f.id), .item(.tab(a.id)), .item(.tab(b.id)), .item(.tab(c.id))])
        s.moveFolder(f.id, to: .open, atRow: .max)
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .item(.tab(b.id)), .item(.tab(c.id)), .folder(f.id)])
        // Onto its own row or the gap right after it: nothing changes.
        let before = s
        s.moveFolder(f.id, to: .open, atRow: 3)
        s.moveFolder(f.id, to: .open, atRow: 4)
        #expect(s == before)
    }

    @Test func aFolderMovesFromPinnedToTabs() {
        let p = web("P", pinned: true), a = web("A"), b = web("B")
        let f = Folder(name: "F", place: FolderPlace(section: .pinned, after: p.id))
        let g = Folder(name: "G", place: FolderPlace(section: .pinned, after: f.id))
        var s = space([p, a, b], folders: [f, g])
        let moved = s.moveFolder(f.id, to: .open, atRow: 1)
        #expect(moved)
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .folder(f.id), .item(.tab(b.id))])
        // G, drawn after F, stays where it was.
        #expect(s.sidebarEntries(in: .pinned) == [.item(.tab(p.id)), .folder(g.id)])
    }

    @Test func aFolderGoesInsideAnotherAtTheEnd() {
        let a = web("A")
        let g = Folder(name: "G", place: FolderPlace(section: .open, after: nil))
        let x = Folder(name: "X", parentID: g.id)
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: a.id))
        let h = Folder(name: "H", place: FolderPlace(section: .open, after: f.id))
        var s = space([a], folders: [g, x, f, h])
        let moved = s.moveFolder(f.id, to: .folder(g.id), atRow: .max)
        #expect(moved)
        #expect(s.childFolders(of: g.id).map(\.id) == [x.id, f.id])
        #expect(s.folder(f.id)?.place == nil)
        #expect(s.sidebarEntries(in: .open) == [.folder(g.id), .item(.tab(a.id)), .folder(h.id)])
    }

    @Test func aFolderDropsBetweenChildFolders() {
        let g = Folder(name: "G")
        let x = Folder(name: "X", parentID: g.id), y = Folder(name: "Y", parentID: g.id)
        let f = Folder(name: "F")
        let inside = web("I", in: g.id)
        var s = space([inside], folders: [g, x, y, f])
        s.moveFolder(f.id, to: .folder(g.id), atRow: 1)
        #expect(s.childFolders(of: g.id).map(\.id) == [x.id, f.id, y.id])
        // Within the same folder the row counts the child folders before the move.
        s.moveFolder(y.id, to: .folder(g.id), atRow: 0)
        #expect(s.childFolders(of: g.id).map(\.id) == [y.id, x.id, f.id])
        s.moveFolder(y.id, to: .folder(g.id), atRow: 2)
        #expect(s.childFolders(of: g.id).map(\.id) == [x.id, y.id, f.id])
        // A row among the folder's tabs is clamped: last of the folders.
        s.moveFolder(x.id, to: .folder(g.id), atRow: 7)
        #expect(s.childFolders(of: g.id).map(\.id) == [y.id, f.id, x.id])
        #expect(s.tab(inside.id)?.folderID == g.id)
    }

    @Test func aFolderIsRefusedIntoItselfOrItsChild() {
        let f = Folder(name: "F")
        let c = Folder(name: "C", parentID: f.id)
        var s = space([], folders: [f, c])
        let before = s.folders
        let results = [
            s.moveFolder(f.id, to: .folder(f.id), atRow: 0),
            s.moveFolder(f.id, to: .folder(c.id), atRow: .max),
            s.moveFolder(f.id, to: .favorites, atRow: 0),
            s.moveFolder(UUID(), to: .open, atRow: 0),
            s.moveFolder(f.id, to: .folder(UUID()), atRow: 0),
        ]
        #expect(results == [false, false, false, false, false])
        #expect(s.folders == before)
    }

    @Test func moveFolderIntoNilMeansTheEndOfTabs() {
        let p = web("P", pinned: true), a = web("A")
        let g = Folder(name: "G")
        let f = Folder(name: "F", parentID: g.id)
        var s = space([p, a], folders: [g, f])
        s.moveFolder(f.id, into: nil)
        #expect(s.folder(f.id)?.parentID == nil)
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .folder(f.id)])
        #expect(s.sidebarEntries(in: .pinned) == [.item(.tab(p.id)), .folder(g.id)])
    }

    @Test func aTabDropsBetweenAFolderAndATab() {
        let a = web("A"), b = web("B"), c = web("C", pinned: true)
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: a.id))
        var s = space([a, b, c], folders: [f])
        var t = s
        s.moveTab(c.id, to: .open, atRow: 1)
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .item(.tab(c.id)), .folder(f.id), .item(.tab(b.id))])
        t.moveTab(c.id, to: .open, atRow: 2)
        #expect(t.sidebarEntries(in: .open) == [.item(.tab(a.id)), .folder(f.id), .item(.tab(c.id)), .item(.tab(b.id))])
    }

    @Test func aSplitRowDropsBeforeAFolder() {
        let a = web("A"), b = web("B"), c = web("C", pinned: true), d = web("D", pinned: true)
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: a.id))
        var s = space([a, b, c, d], folders: [f])
        do { let r = s.split(d.id, beside: c.id, edge: .right); #expect(r) }
        let group = s.splitGroup(containing: c.id)!
        let row = SidebarItem.split(groupID: group.id, tabIDs: group.root.tabIDs)
        s.moveSplit(group.id, to: .open, atRow: 1)
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .item(row), .folder(f.id), .item(.tab(b.id))])
        #expect(s.sidebarEntries(in: .pinned) == [])
        // And below the folder: row 3 is in front of B.
        s.moveSplit(group.id, to: .open, atRow: 3)
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .folder(f.id), .item(row), .item(.tab(b.id))])
    }

    @Test func aDropNextToAHiddenTopicFolderLandsWhereDrawn() {
        let a = web("A"), b = web("B"), c = web("C", pinned: true)
        let h = Folder(name: "H", place: FolderPlace(section: .open, after: a.id))
        var s = space([a, b, c], folders: [h])
        #expect(s.sidebarEntries(in: .open, hiding: [h.id]) == [.item(.tab(a.id)), .item(.tab(b.id))])
        s.moveTab(c.id, to: .open, atRow: 1, hiding: [h.id])
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .folder(h.id), .item(.tab(c.id)), .item(.tab(b.id))])
    }

    @Test func aHiddenFolderStaysWhereItSatWhenATabMovesOverIt() {
        let a = web("A"), b = web("B")
        let h = Folder(name: "H", place: FolderPlace(section: .open, after: a.id))
        var s = space([a, b], folders: [h])
        let before = s
        // A dropped in the gap right after its own drawn row: no move, H stays after A.
        s.moveTab(a.id, to: .open, atRow: 1, hiding: [h.id])
        #expect(s == before)
    }

    @Test func withoutFoldersRowsCountAsBefore() throws {
        // The cases of CoreTests' dropsATabAtARowOfAnotherSection and SplitTests' split moves,
        // in a Space without folders: rows count as they did.
        var s = space((0..<5).map { web("T\($0)") })
        let ids = s.tabs.map(\.id)
        func rows(_ section: SidebarSection) -> [UUID] { s.sidebarItems(in: section).flatMap(\.tabIDs) }
        s.moveTab(ids[0], to: .pinned, atRow: 0)
        s.moveTab(ids[1], to: .pinned, atRow: 0)
        #expect(rows(.pinned) == [ids[1], ids[0]])
        s.moveTab(ids[3], to: .open, atRow: 2)        // [2,3,4]: onto the gap after itself
        #expect(rows(.open) == [ids[2], ids[3], ids[4]])
        s.moveTab(ids[2], to: .open, atRow: 3)
        #expect(rows(.open) == [ids[3], ids[4], ids[2]])
        s.moveTab(ids[2], to: .open, atRow: 0)
        #expect(rows(.open) == [ids[2], ids[3], ids[4]])
        s.moveTab(ids[2], to: .open, atRow: 99)
        #expect(rows(.open) == [ids[3], ids[4], ids[2]])
        s.moveTab(ids[0], to: .open, atRow: 1)
        #expect(rows(.open) == [ids[3], ids[0], ids[4], ids[2]])
        #expect(rows(.pinned) == [ids[1]])
        #expect(s.folders.isEmpty)
        // A split's row, by one of its tabs.
        do { let r = s.split(ids[4], beside: ids[3], edge: .right); #expect(r) }
        let group = try #require(s.splitGroup(containing: ids[3]))
        s.moveTab(ids[4], to: .open, atRow: 3)        // rows: [3,4], 0, 2
        #expect(s.sidebarItems(in: .open).map(\.tabIDs) == [[ids[0]], [ids[2]], [ids[3], ids[4]]])
        s.moveSplit(group.id, to: .pinned, atRow: 0)
        #expect(s.sidebarItems(in: .pinned).map(\.tabIDs) == [[ids[3], ids[4]], [ids[1]]])
    }

    @Test func droppingASplitOnItsOwnRowChangesNothing() {
        let a = web("A"), b = web("B"), c = web("C")
        var s = space([a, b, c])
        do { let r = s.split(b.id, beside: a.id, edge: .right); #expect(r) }
        let group = s.splitGroup(containing: a.id)!
        s.folders.append(Folder(name: "F", place: FolderPlace(section: .open, after: b.id)))
        let before = s
        s.moveSplit(group.id, to: .open, atRow: 0)
        #expect(s == before)
    }

    @Test func makingTheAnchorAFavoriteKeepsTheFolderWhereItWas() {
        let p = web("P", pinned: true), q = web("Q", pinned: true)
        let f = Folder(name: "F", place: FolderPlace(section: .pinned, after: q.id))
        var s = space([p, q], folders: [f])
        do { let ok = s.makeFavorite(q.id); #expect(ok) }
        #expect(s.sidebarEntries(in: .pinned) == [.item(.tab(p.id)), .folder(f.id)])
        #expect(s.folder(f.id)?.place?.after == p.id)
    }

    @Test func replacingAHomeKeepsTheFolderBelowIt() {
        let a = web("A")
        let home = BrowserTab.home()
        let b = web("B")
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: home.id))
        var s = space([a, home, b], folders: [f])
        let new = web("New")
        s.append(new)
        s.replaceHome(home.id, with: new.id)
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .item(.tab(new.id)), .folder(f.id), .item(.tab(b.id))])
        #expect(s.folder(f.id)?.place?.after == new.id)
    }

    @Test func replacingAHomeTakesTheFoldersAfterTheNewTabAlong() {
        let home = BrowserTab.home(), a = web("A"), new = web("New")
        let g = Folder(name: "G", place: FolderPlace(section: .open, after: new.id))
        var s = space([home, a, new], folders: [g])
        s.replaceHome(home.id, with: new.id)
        // New took the home's row; G stays where it was drawn, after A.
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(new.id)), .item(.tab(a.id)), .folder(g.id)])
    }

    @Test func deletingATopLevelFolderKeepsItsChildrenWhereItWas() {
        let a = web("A"), b = web("B")
        let parent = Folder(name: "Parent", place: FolderPlace(section: .open, after: a.id))
        let c1 = Folder(name: "C1", parentID: parent.id), c2 = Folder(name: "C2", parentID: parent.id)
        let after = Folder(name: "After", place: FolderPlace(section: .open, after: parent.id))
        let inside = web("I", in: parent.id)
        var s = space([a, b, inside], folders: [c1, parent, after, c2])
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .folder(parent.id), .folder(after.id), .item(.tab(b.id))])
        s.deleteFolder(parent.id)
        #expect(s.sidebarEntries(in: .open) == [
            .item(.tab(a.id)), .folder(c1.id), .folder(c2.id), .folder(after.id), .item(.tab(b.id)), .item(.tab(inside.id)),
        ])
        #expect(s.sidebarEntries(in: .pinned) == [])
    }

    @Test func deletingAPlacelessFolderKeepsItsChildrenAtTheEndOfPinned() {
        let p = web("P", pinned: true)
        let parent = Folder(name: "Parent")
        let other = Folder(name: "Other")
        let child = Folder(name: "Child", parentID: parent.id)
        var s = space([p], folders: [child, parent, other])
        s.deleteFolder(parent.id)
        #expect(s.sidebarEntries(in: .pinned) == [.item(.tab(p.id)), .folder(child.id), .folder(other.id)])
    }

    @Test func nestingAFolderKeepsTheFoldersAfterItInPlace() {
        let a = web("A"), b = web("B")
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: a.id))
        let g = Folder(name: "G", place: FolderPlace(section: .open, after: f.id))
        let target = Folder(name: "Target", place: FolderPlace(section: .pinned, after: nil))
        var s = space([a, b], folders: [f, g, target])
        s.moveFolder(f.id, into: target.id)
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .folder(g.id), .item(.tab(b.id))])
        #expect(s.folder(f.id)?.place == nil)
    }

    @Test func itemsInDrawnOrderSkipsHiddenFolders() {
        let p = web("P", pinned: true), a = web("A"), b = web("B")
        let visible = Folder(name: "V", place: FolderPlace(section: .open, after: a.id))
        let hidden = Folder(name: "H", place: FolderPlace(section: .pinned, after: p.id))
        let inner = Folder(name: "Inner", parentID: visible.id)
        let hiddenInner = Folder(name: "HiddenInner", parentID: visible.id)
        let x = web("X", in: visible.id), y = web("Y", in: inner.id), z = web("Z", in: hidden.id), w = web("W", in: hiddenInner.id)
        let s = space([p, a, b, x, y, z, w], folders: [visible, hidden, inner, hiddenInner])
        #expect(s.itemsInDrawnOrder() == [.tab(p.id), .tab(z.id), .tab(a.id), .tab(y.id), .tab(w.id), .tab(x.id), .tab(b.id)])
        #expect(s.itemsInDrawnOrder(hiding: [hidden.id, hiddenInner.id]) == [.tab(p.id), .tab(a.id), .tab(y.id), .tab(x.id), .tab(b.id)])
    }

    @Test func tabsInSidebarOrderFollowsTheDrawnOrder() {
        let p1 = web("P1", pinned: true), p2 = web("P2", pinned: true)
        let f = Folder(name: "F", place: FolderPlace(section: .pinned, after: p1.id))
        let x = web("X", in: f.id)
        var s = space([p1, p2, x], folders: [f])
        #expect(s.tabsInSidebarOrder.map(\.id) == [p1.id, x.id, p2.id])
        #expect(s.sidebarSections == [.favorites, .pinned, .folder(f.id), .open])
        // Closing X selects the next tab in that order: P2.
        s.selectedTabID = x.id
        s.closeTab(x.id)
        #expect(s.selectedTabID == p2.id)
    }

    @Test func sidebarSectionsFollowTheDrawnOrder() {
        let a = web("A")
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: a.id))
        let g = Folder(name: "G")
        let s = space([a], folders: [f, g])
        #expect(s.sidebarSections == [.favorites, .pinned, .folder(g.id), .open, .folder(f.id)])
        #expect(Set(s.sidebarSections).count == s.sidebarSections.count)
    }

    @Test func movingAFolderDoesNotChangeItsTabsPinned() {
        let p = web("P", pinned: true)
        let f = Folder(name: "F", place: FolderPlace(section: .pinned, after: p.id))
        var inside = web("I", in: f.id)
        inside.isPinned = true
        var s = space([p, inside], folders: [f])
        s.folders[0].place = FolderPlace(section: .open, after: nil)
        #expect(s.tab(inside.id)?.isPinned == true)
        #expect(s.sidebarEntries(in: .open) == [.folder(f.id)])
        #expect(s.sidebarEntries(in: .pinned) == [.item(.tab(p.id))])
        #expect(s.tabsInSidebarOrder.map(\.id) == [p.id, inside.id])
    }

    @Test func placesRoundTrip() throws {
        let a = web("A")
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: a.id))
        let s = space([a], folders: [f, Folder(name: "G")])
        let back = try JSONDecoder().decode(Space.self, from: JSONEncoder().encode(s))
        #expect(back == s)
    }

    @Test func anUnreadablePlaceReadsAsNone() throws {
        let json = #"{"id":"AAAAAAAA-0000-0000-0000-000000000001","name":"F","isExpanded":true,"place":{"section":"sideways"}}"#
        let folder = try JSONDecoder().decode(Folder.self, from: Data(json.utf8))
        #expect(folder.place == nil)
        #expect(folder.name == "F")
    }

    /// Folder as builds before places knew it.
    struct LegacyFolder: Codable {
        var id: UUID
        var name: String
        var isExpanded: Bool
        var parentID: UUID?
        var projectID: UUID?
    }

    struct LegacySpace: Codable {
        var id: UUID
        var folders: [LegacyFolder]
    }

    @Test func oldDecoderIgnoresPlace() throws {
        let a = web("A")
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: a.id))
        let data = try JSONEncoder().encode(space([a], folders: [f]))
        #expect(String(decoding: data, as: UTF8.self).contains("\"place\""))
        let old = try JSONDecoder().decode(LegacySpace.self, from: data)
        #expect(old.folders.map(\.id) == [f.id])
    }

    // MARK: - Make Topic from a tab: a new folder in the tab's place

    @Test func wrapInNewFolderKeepsThePlace() {
        let a = web("A"), b = web("B"), c = web("C")
        let f = Folder(name: "F", place: FolderPlace(section: .open, after: b.id))
        var s = space([a, b, c], folders: [f])
        let new = Folder(name: "B")
        do { let r = s.wrapInNewFolder(b.id, folder: new, hiding: []); #expect(r) }
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .folder(new.id), .folder(f.id), .item(.tab(c.id))])
        #expect(s.tab(b.id)?.folderID == new.id)
        #expect(s.folder(new.id)?.parentID == nil)
        // An unknown tab: nothing changes.
        let before = s
        do { let r = s.wrapInNewFolder(UUID(), folder: Folder(name: "X"), hiding: []); #expect(!r) }
        #expect(s == before)
    }

    @Test func wrapInNewFolderNextToAHiddenTopicFolder() {
        let a = web("A"), b = web("B")
        let h = Folder(name: "H", place: FolderPlace(section: .open, after: a.id))
        var s = space([a, b], folders: [h])
        let new = Folder(name: "B")
        do { let r = s.wrapInNewFolder(b.id, folder: new, hiding: [h.id]); #expect(r) }
        #expect(s.sidebarEntries(in: .open, hiding: [h.id]) == [.item(.tab(a.id)), .folder(new.id)])
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .folder(h.id), .folder(new.id)])
    }

    @Test func wrapInNewFolderInPinned() {
        let p1 = web("P1", pinned: true), p2 = web("P2", pinned: true)
        var s = space([p1, p2])
        let new = Folder(name: "P1")
        do { let r = s.wrapInNewFolder(p1.id, folder: new, hiding: []); #expect(r) }
        #expect(s.sidebarEntries(in: .pinned) == [.folder(new.id), .item(.tab(p2.id))])
        #expect(s.tab(p1.id)?.folderID == new.id)
    }

    @Test func wrapInNewFolderInsideAFolder() {
        let parent = Folder(name: "P", place: FolderPlace(section: .open, after: nil))
        let child = Folder(name: "C", parentID: parent.id)
        let a = web("A", in: parent.id), b = web("B", in: parent.id)
        var s = space([a, b], folders: [parent, child])
        let new = Folder(name: "B")
        do { let r = s.wrapInNewFolder(b.id, folder: new, hiding: []); #expect(r) }
        #expect(s.childFolders(of: parent.id).map(\.id) == [child.id, new.id])
        #expect(s.folder(new.id)?.place == nil)
        #expect(s.tab(b.id)?.folderID == new.id)
        #expect(s.tab(a.id)?.folderID == parent.id)
        #expect(s.sidebarEntries(in: .open) == [.folder(parent.id)])
    }

    @Test func wrapInNewFolderTakesTheWholeSplit() {
        let a = web("A"), b = web("B"), c = web("C"), d = web("D")
        var s = space([a, b, c, d])
        do { let r = s.split(c.id, beside: b.id, edge: .right); #expect(r) }
        let new = Folder(name: "C")
        do { let r = s.wrapInNewFolder(c.id, folder: new, hiding: []); #expect(r) }
        #expect(s.sidebarEntries(in: .open) == [.item(.tab(a.id)), .folder(new.id), .item(.tab(d.id))])
        #expect(s.tab(b.id)?.folderID == new.id)
        #expect(s.tab(c.id)?.folderID == new.id)
        #expect(s.splitGroup(containing: b.id)?.root.tabIDs.count == 2)
    }

    @Test func wrapInNewFolderRefusesAFavorite() {
        var fav = BrowserTab.web(URL(string: "https://fav.example.com/")!, title: "Fav")
        fav.favoriteSite = "fav.example.com"
        var s = space([fav])
        let before = s
        do { let r = s.wrapInNewFolder(fav.id, folder: Folder(name: "F"), hiding: []); #expect(!r) }
        #expect(s == before)
    }

}
