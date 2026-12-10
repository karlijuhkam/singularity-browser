import Foundation
import Testing
@testable import SingularityCore

@Suite struct FavoriteModelTests {
    func web(_ s: String) -> BrowserTab { .web(URL(string: s)!, title: s) }

    func space(_ tabs: [BrowserTab], folders: [Folder] = []) -> Space {
        Space(name: "S", slug: "s", colorHex: "#000000", folders: folders, tabs: tabs)
    }

    /// A Space with `count` favorites (a0, a1, ...) and returns it with their ids.
    func spaceWithFavorites(_ count: Int, extra: [BrowserTab] = []) -> (Space, [UUID]) {
        var s = space((0..<count).map { web("https://a\($0).example.com/") } + extra)
        let ids = s.tabs.prefix(count).map(\.id)
        for id in ids { let ok = s.makeFavorite(id); #expect(ok) }
        return (s, Array(ids))
    }

    @Test func makingAFavorite() {
        let folder = Folder(name: "F")
        var tab = web("https://app.slack.com/x")
        tab.folderID = folder.id
        tab.isOneOff = true
        let other = web("https://example.org/")
        var s = space([tab, other], folders: [folder])
        do { let r = s.split(other.id, beside: tab.id, edge: .right); #expect(r) }
        #expect(s.splitGroup(containing: tab.id) != nil)

        do { let ok = s.makeFavorite(tab.id); #expect(ok) }
        let fav = s.tab(tab.id)!
        #expect(fav.favoriteSite == "slack.com")
        #expect(fav.isFavorite)
        #expect(fav.section == .favorites)
        #expect(fav.folderID == nil)
        #expect(!fav.isPinned)
        #expect(!fav.isOneOff)
        #expect(s.splitGroup(containing: tab.id) == nil)
        #expect(s.splitGroup(containing: other.id) == nil)
        #expect(s.sidebarSections.first == .favorites)
        #expect(s.favorites.map(\.id) == [tab.id])
    }

    @Test func onlyWebTabsOnASite() {
        let tabs: [BrowserTab] = [.terminal(workingDirectory: "~"), .note(path: "a.md"), .home(),
                                  .artifact(path: "r/index.html"), web("about:blank")]
        var s = space(tabs)
        let before = s
        for tab in tabs {
            #expect(!s.canAddFavorite(tab.id))
            do { let r = s.makeFavorite(tab.id); #expect(!r) }
        }
        #expect(!s.canAddFavorite(UUID()))
        #expect(s == before)
    }

    @Test func canAddFavoriteStopsAt12() {
        let extra = web("https://thirteen.example.com/")
        var (s, _) = spaceWithFavorites(12, extra: [extra])
        #expect(s.favorites.count == Favorites.maxPerSpace)
        #expect(!s.canAddFavorite(extra.id))
        do { let r = s.makeFavorite(extra.id); #expect(!r) }
        #expect(!s.tab(extra.id)!.isFavorite)
    }

    @Test func orderAndMoving() {
        let a = web("https://a.example.com/"), b = web("https://b.example.com/"), c = web("https://c.example.com/")
        var pinned = web("https://p.example.com/")
        pinned.isPinned = true
        let open = web("https://o.example.com/")
        var s = space([pinned, a, b, c, open])
        do { let ok = s.makeFavorite(a.id); #expect(ok) }
        do { let ok = s.makeFavorite(b.id); #expect(ok) }
        do { let ok = s.makeFavorite(c.id, at: 0); #expect(ok) }
        #expect(s.favorites.map(\.id) == [c.id, a.id, b.id])
        s.moveFavorite(a.id, to: 2)
        #expect(s.favorites.map(\.id) == [c.id, b.id, a.id])
        #expect(s.tabs(in: .pinned).map(\.id) == [pinned.id])
        #expect(s.tabs(in: .open).map(\.id) == [open.id])
        #expect(s.tabsInSidebarOrder.map(\.id) == [c.id, b.id, a.id, pinned.id, open.id])
        #expect(s.tabsInListOrder.map(\.id) == [pinned.id, open.id])
    }

    @Test func removingGoesToPinned() {
        var p = web("https://p.example.com/")
        p.isPinned = true
        let a = web("https://a.example.com/")
        var s = space([p, a])
        do { let ok = s.makeFavorite(a.id); #expect(ok) }
        s.removeFavorite(a.id)
        let t = s.tab(a.id)!
        #expect(t.favoriteSite == nil)
        #expect(t.isPinned)
        #expect(t.section == .pinned)
        #expect(s.tabs(in: .pinned).map(\.id) == [p.id, a.id])
    }

    @Test func movesRefuseFavorites() {
        let folder = Folder(name: "F")
        let favTab = web("https://fav.example.com/")
        let x = web("https://x.example.com/"), tab = web("https://t.example.com/")
        var s = space([favTab, x, tab], folders: [folder])
        do { let ok = s.makeFavorite(favTab.id); #expect(ok) }
        let before = s

        s.moveTab(favTab.id, to: .open)
        #expect(s == before)
        s.moveTab(favTab.id, to: .folder(folder.id), atRow: 0)
        #expect(s == before)
        s.moveTab(favTab.id, to: .open, atRow: 0)
        #expect(s == before)
        s.moveTab(tab.id, to: .favorites)
        #expect(s == before)
        s.moveTab(tab.id, to: .favorites, atRow: 0)
        #expect(s == before)
        do { let r = s.split(favTab.id, beside: x.id, edge: .right); #expect(!r) }
        do { let r = s.split(x.id, beside: favTab.id, edge: .right); #expect(!r) }
        do { let r = s.addInSplit(.web(URL(string: "https://n.example.com/")!), beside: favTab.id, edge: .right); #expect(!r) }
        #expect(s == before)
        s.replaceInSplit(favTab.id, with: x.id)
        s.replaceInSplit(x.id, with: favTab.id)
        #expect(s == before)
    }

    @Test func decodingKeepsTwelve() throws {
        let ids = (0..<14).map { _ in UUID() }
        let tabs = ids.enumerated().map { i, id in
            """
            {"id":"\(id.uuidString)","kind":{"web":{"url":"https://s\(i).example.com/"}},"title":"t\(i)","isPinned":false,"favoriteSite":"s\(i).example.com"}
            """
        }.joined(separator: ",")
        let json = """
        {"id":"\(UUID().uuidString)","name":"S","slug":"s","colorHex":"#000000","tabs":[\(tabs)]}
        """
        let space = try JSONDecoder().decode(Space.self, from: Data(json.utf8))
        #expect(space.favorites.map(\.id) == Array(ids.prefix(12)))
        for id in ids.suffix(2) {
            let t = space.tab(id)!
            #expect(t.favoriteSite == nil)
            #expect(t.isPinned)
        }
        let plain = #"{"id":"\#(UUID().uuidString)","kind":{"web":{"url":"https://a.com/"}}}"#
        let old = try JSONDecoder().decode(BrowserTab.self, from: Data(plain.utf8))
        #expect(old.favoriteSite == nil)
        let empty = #"{"id":"\#(UUID().uuidString)","kind":{"web":{"url":"https://a.com/"}},"favoriteSite":""}"#
        #expect(try JSONDecoder().decode(BrowserTab.self, from: Data(empty.utf8)).favoriteSite == nil)
        let nonWeb = #"{"id":"\#(UUID().uuidString)","kind":{"home":{}},"favoriteSite":"a.com"}"#
        #expect(try JSONDecoder().decode(BrowserTab.self, from: Data(nonWeb.utf8)).favoriteSite == nil)
    }

    @Test func roundTripKeepsFavorite() throws {
        let (s, ids) = spaceWithFavorites(2)
        let back = try JSONDecoder().decode(Space.self, from: JSONEncoder().encode(s))
        #expect(back.favorites.map(\.id) == ids)
        #expect(back.tab(ids[0])!.favoriteSite == "example.com")
    }

    @Test func neighboursSkipFavorites() {
        var pinned = web("https://p.example.com/")
        pinned.isPinned = true
        let open = web("https://o.example.com/")
        let fav1 = web("https://f1.example.com/"), fav2 = web("https://f2.example.com/")
        var s = space([fav1, fav2, pinned, open])
        do { let ok = s.makeFavorite(fav1.id); #expect(ok) }
        do { let ok = s.makeFavorite(fav2.id); #expect(ok) }
        s.selectedTabID = pinned.id
        s.closeTab(pinned.id)
        #expect(s.selectedTabID == open.id)
        s.closeTab(open.id)
        #expect(s.selectedTabID == nil)
        #expect(s.favorites.count == 2)

        let t2 = web("https://q.example.com/")
        s.append(t2)
        let w = WindowLayout.freeTab(in: s, preferring: nil, taken: [])
        #expect(w == t2.id)
    }

    @Test func freeTabKeepsAPreferredFavorite() {
        var pinned = web("https://p.example.com/")
        pinned.isPinned = true
        let open = web("https://o.example.com/")
        let fav = web("https://f.example.com/")
        var s = space([fav, pinned, open])
        do { let ok = s.makeFavorite(fav.id); #expect(ok) }
        #expect(WindowLayout.freeTab(in: s, preferring: fav.id, taken: []) == fav.id)
        #expect(WindowLayout.freeTab(in: s, preferring: fav.id, taken: [fav.id]) == pinned.id)
        #expect(WindowLayout.freeTab(in: s, preferring: fav.id, taken: [fav.id, pinned.id]) == open.id)
        #expect(WindowLayout.freeTab(in: s, preferring: nil, taken: []) == pinned.id)
        #expect(WindowLayout.freeTab(in: s, preferring: open.id, taken: [open.id]) == pinned.id)
    }

    @Test func dragPayloadRoundTrip() {
        let id = UUID()
        #expect(TabDragPayload(string: "favorite:\(id.uuidString)") == .favorite(id))
        #expect(TabDragPayload.favorite(id).string == "favorite:\(id.uuidString)")
        #expect(TabDragPayload(string: TabDragPayload.favorite(id).string) == .favorite(id))
        #expect(TabDragPayload(string: "favorite:nope") == nil)
    }

    @Test func folderPayloadRoundTrips() {
        let id = UUID()
        #expect(TabDragPayload(string: "folder:\(id)") == .folder(id))
        #expect(TabDragPayload.folder(id).string == "folder:\(id.uuidString)")
        #expect(TabDragPayload(string: TabDragPayload.folder(id).string) == .folder(id))
        #expect(TabDragPayload(string: "folder:nope") == nil)
    }
}
