import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Singularity
import SingularityCore

extension AppTests {
/// The favorites grid in the sidebar (favorites plan, Task 8). A real `AppState` on a temporary
/// root; no shell; the windows are never made key.
@MainActor
@Suite(.serialized) struct FavoritesGridTests {
    struct Fixture {
        let root: URL
        let state: AppState
        let tabs: [UUID] // web tabs in Work (none selected)
        @MainActor var space: Space { state.selectedSpace! }
    }

    func make(webTabs: Int = 5) throws -> Fixture {
        MainRunLoopGuard.start
        let root = TestAppState.makeRoot()
        var work = Space(name: "Work", slug: "work", colorHex: "#5E81F4", workingDirectory: "~")
        let tabs = (0..<webTabs).map { BrowserTab.web(URL(string: "https://site\($0).example/")!, title: "T\($0)") }
        for tab in tabs { work.append(tab) }
        work.selectedTabID = nil
        try SpaceStore(paths: Paths(root: root)).save(work)
        let state = TestAppState.make(root: root)
        state.inbox.appIsActive = { false }
        state.inbox.windowIsKey = { false }
        return Fixture(root: root, state: state, tabs: tabs.map(\.id))
    }

    func finish(_ f: Fixture) {
        TestAppState.shutDown(f.state)
        try? FileManager.default.removeItem(at: f.root)
    }

    func host(_ view: some View, size: NSSize) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: size.width, height: size.height),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor)))
        window.orderFront(nil) // in front of nothing on screen; never made key or active
        return window
    }

    // MARK: Layout

    @Test func gridIsFourAcrossAtTheDefaultWidth() {
        #expect(FavoritesGrid.columnCount(width: 216) == 4) // 270 - 48 rail - 6
        #expect(FavoritesGrid.columnCount(width: 166) == 3)
        #expect(FavoritesGrid.columnCount(width: 426) == 8)
        #expect(FavoritesGrid.columnCount(width: 0) == 1)
    }

    // MARK: Clicks, drags, drops

    @Test func tileClickSelectsAndDragKeepsPanesDown() async throws {
        let f = try make()
        defer { finish(f) }
        let id = f.tabs[2]
        #expect(f.state.addFavorite(id))
        let window = host(FavoritesGrid().environment(f.state), size: NSSize(width: 216, height: 120))
        defer { window.orderOut(nil) }
        var handles: [SidebarDragHandleView] = []
        for _ in 0..<30 {
            handles = SidebarDragHandleProbe.handles(in: window.contentView!)
            if handles.count == 1 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let handle = try #require(handles.first)
        #expect(handles.count == 1)
        #expect(SidebarDragHandleProbe.hitView(at: handle) === handle)

        // A session left by an earlier test would make `begin` do nothing: let it end first.
        try await Task.sleep(for: .milliseconds(600))
        var raised: [Bool?] = []
        let begun = NotificationCenter.default.addObserver(forName: TabDragSession.didBegin, object: nil, queue: nil) { note in
            raised.append(note.userInfo?[TabDragSession.raisesPanesKey] as? Bool)
        }
        defer { NotificationCenter.default.removeObserver(begun) }
        #expect(SidebarDragHandleProbe.drag(handle) == .favorite(id))
        #expect(raised == [false])
        #expect(f.space.selectedTabID == nil) // a drag is not a click

        SidebarDragHandleProbe.click(handle)
        #expect(f.space.selectedTabID == id)
    }

    @Test func dropOnFullGridIsRefused() throws {
        let f = try make(webTabs: 13)
        defer { finish(f) }
        for id in f.tabs.prefix(12) { #expect(f.state.addFavorite(id)) }
        #expect(f.space.favorites.count == 12)
        let web = f.tabs[12]
        #expect(!f.state.dropOnFavorites(.tab(web), at: 0))
        #expect(f.space.favorites.count == 12)
        #expect(f.space.tab(web)?.isFavorite == false)
    }

    /// What the grid does on a drop on tile `index`, through the same function the view calls.
    func dropTile(_ f: Fixture, _ payload: TabDragPayload, onTile index: Int) {
        _ = f.state.dropOnFavorites(payload, at: FavoritesGrid.slot(for: payload, droppedOnTileAt: index, in: f.space.favorites.map(\.id)))
    }

    @Test func aTileTakesTheSlotItIsDroppedOn() throws {
        let f = try make()
        defer { finish(f) }
        let (a, b, c) = (f.tabs[0], f.tabs[1], f.tabs[2])
        for id in [a, b, c] { #expect(f.state.addFavorite(id)) }
        func order() -> [UUID] { f.space.favorites.map(\.id) }
        dropTile(f, .favorite(a), onTile: 1)
        #expect(order() == [b, a, c])
        dropTile(f, .favorite(a), onTile: 2)
        #expect(order() == [b, c, a])
        dropTile(f, .favorite(a), onTile: 0)
        #expect(order() == [a, b, c])
        dropTile(f, .favorite(c), onTile: 0)
        #expect(order() == [c, a, b])
        // A web tab dropped on a tile goes in before it.
        dropTile(f, .tab(f.tabs[3]), onTile: 1)
        #expect(order() == [c, f.tabs[3], a, b])
        // The space after the last tile appends.
        _ = f.state.dropOnFavorites(.favorite(c), at: .max)
        #expect(order() == [f.tabs[3], a, b, c])
    }

    @Test func theGridActsOnItsOwnSpace() throws {
        let f = try make()
        defer { finish(f) }
        let otherTab = BrowserTab.web(URL(string: "https://other.example/")!, title: "O")
        let workID = f.space.id
        let other = f.state.createSpace(name: "Other", colorHex: "#E5534B", workingDirectory: "~")
        f.state.mutateSpace(other.id) { $0.append(otherTab) }
        f.state.selectSpace(workID) // Work stays the front Space
        #expect(f.state.selectedSpaceID != other.id)
        #expect(f.state.addFavorite(otherTab.id, in: other.id))
        #expect(f.state.space(other.id)?.tab(otherTab.id)?.isFavorite == true)
        #expect(f.space.favorites.isEmpty)
        f.state.removeFavorite(otherTab.id, in: other.id)
        #expect(f.state.space(other.id)?.tab(otherTab.id)?.isFavorite == false)
    }

    // MARK: Menus

    @Test func aFavoritesMenuOffersNoSplitPinOrClose() throws {
        let f = try make()
        defer { finish(f) }
        _ = f.state.addFavorite(f.tabs[0])
        let favorite = try #require(f.space.tab(f.tabs[0]))
        let plain = try #require(f.space.tab(f.tabs[1]))
        let onFavorite = TabContextMenu.offers(for: favorite, in: f.space)
        #expect(!onFavorite.pin && !onFavorite.moveToFolder && !onFavorite.split && !onFavorite.close)
        #expect(!onFavorite.addToFavorites && onFavorite.removeFromFavorites)
        let onPlain = TabContextMenu.offers(for: plain, in: f.space)
        #expect(onPlain.pin && onPlain.moveToFolder && onPlain.split && onPlain.close)
        #expect(onPlain.addToFavorites && !onPlain.removeFromFavorites)
        // With a favorite selected, "Open in Split View" on another tab is not offered either.
        f.state.selectTab(favorite.id)
        #expect(!TabContextMenu.offers(for: plain, in: f.space).openInSplitBesideSelected)
    }

    // MARK: Views

    @Test func theGridRenders() async throws {
        let f = try make(webTabs: 6)
        defer { finish(f) }
        for id in f.tabs.prefix(5) { _ = f.state.addFavorite(id) }
        f.state.selectTab(f.tabs[1])
        let notice = try #require(FavoriteNotice(json: #"{"title":"Hi","body":"there"}"#))
        f.state.favoriteNotified(tabID: f.tabs[3], spaceID: f.space.id, notice: notice, host: "site3.example")
        #expect(f.state.favoriteBadge(f.tabs[3]) != nil)
        let window = host(SidebarView().environment(f.state), size: NSSize(width: 270, height: 520))
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(400))
        let view = try #require(window.contentView)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let first = rep.colorAt(x: 2, y: 2)
        var drawn = false
        for x in stride(from: 4, to: rep.pixelsWide, by: 7) {
            for y in stride(from: 4, to: rep.pixelsHigh, by: 7) where rep.colorAt(x: x, y: y) != first { drawn = true }
        }
        #expect(drawn)
        // Five tiles, each with its own click and drag surface, are in the sidebar.
        #expect(SidebarDragHandleProbe.handles(in: view).count >= 5)
        if let folder = ProcessInfo.processInfo.environment["SG_SNAPSHOT_DIR"], let png = rep.representation(using: .png, properties: [:]) {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try png.write(to: URL(filePath: folder).appending(path: "favorites-grid.png"))
        }
    }
}
}
