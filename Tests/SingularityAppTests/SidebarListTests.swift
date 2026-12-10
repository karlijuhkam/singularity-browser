import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Singularity
import SingularityCore

extension AppTests {
/// The sidebar's tab list through the AppKit outline view SwiftUI builds for it: dragging a tab
/// between Pinned, a folder and Tabs, and clicking a folder. No input is sent and no window is
/// made key: the tests call the outline view's data source and delegate the way a drag or a
/// click would.
@MainActor
@Suite(.serialized) struct SidebarListTests {
    @MainActor struct Fixture {
        let root: URL
        let state: AppState
        let window: NSWindow
        let outline: NSOutlineView
        let pinned: UUID, inFolder: UUID, open: UUID
        let folder: UUID
        var space: Space { state.selectedSpace! }
    }

    /// Rows: 0 "Pinned", 1 the pinned tab, 2 folder F (no place yet: the end of Pinned), 3 its tab,
    /// 4 "Tabs", 5 and 6 the open tabs. The open tab in row 5 is selected (no page loads).
    func make() async throws -> Fixture {
        MainRunLoopGuard.start
        let root = TestAppState.makeRoot()
        var space = Space(name: "Music", slug: "music", colorHex: "#5E81F4", workingDirectory: "~/Developer")
        let pinned = BrowserTab.web(URL(string: "https://pinned.example/")!, title: "Pinned")
        space.append(pinned)
        space.moveTab(pinned.id, to: .pinned)
        let folder = Folder(name: "F")
        space.folders.append(folder)
        let inFolder = BrowserTab.web(URL(string: "https://infolder.example/")!, title: "In folder")
        space.append(inFolder)
        space.moveTab(inFolder.id, to: .folder(folder.id))
        let open = BrowserTab.web(URL(string: "https://open.example/")!, title: "Open")
        space.append(open)
        space.append(BrowserTab.web(URL(string: "https://open2.example/")!, title: "Open 2"))
        space.selectedTabID = nil
        try SpaceStore(paths: Paths(root: root)).save(space)
        let state = TestAppState.make(root: root)
        state.mutateSpace(state.selectedSpaceID!) { $0.selectedTabID = open.id } // selected, but not loaded

        let window = NeverKeyWindow(contentRect: NSRect(x: -5000, y: -5000, width: 270, height: 520),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SidebarView().environment(state).frame(width: 270, height: 520))
        window.orderFront(nil) // in front of nothing on screen; never made key or active
        try await Task.sleep(for: .milliseconds(500))
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let outline = try #require(all(window.contentView!).compactMap { $0 as? NSOutlineView }.first)
        #expect(outline.numberOfRows == 7)
        return Fixture(root: root, state: state, window: window, outline: outline,
                       pinned: pinned.id, inFolder: inFolder.id, open: open.id, folder: folder.id)
    }

    func finish(_ f: Fixture) {
        f.window.close()
        TestAppState.shutDown(f.state)
        try? FileManager.default.removeItem(at: f.root)
    }

    static var sessions: [NSDraggingSession] = []

    /// What the outline view, as the drag's source, allows for a drag that stays in the app.
    /// (`draggingSourceOperationMaskForLocal:` is what NSTableView's own
    /// `draggingSession(_:sourceOperationMaskFor:)` answers with; SwiftUI doesn't override it.)
    func localSourceMask(_ outline: NSOutlineView) -> NSDragOperation {
        typealias Getter = @convention(c) (AnyObject, Selector, ObjCBool) -> UInt
        let selector = NSSelectorFromString("draggingSourceOperationMaskForLocal:")
        guard let method = class_getInstanceMethod(type(of: outline), selector) else { return [] }
        let getter = unsafeBitCast(method_getImplementation(method), to: Getter.self)
        return NSDragOperation(rawValue: getter(outline, selector, true))
    }

    /// Drags row `fromRow` onto `item`'s child `index` as AppKit would: the drop happens only when
    /// the source's operations and the destination's proposal have one in common. With `perform`
    /// false it only asks whether the drop would happen: a drop *on* a row goes through SwiftUI's
    /// `onDrop`, which AppKit lets read the drag's data only during a real drag.
    @discardableResult
    /// With `settle`, the List gets a moment after the drag began (and may add rows, as it does
    /// for an empty Pinned section) before `toRow` is read, as in a real drag.
    func drag(_ f: Fixture, fromRow: Int, toRow: @autoclosure () -> Int, childIndex: Int, perform: Bool = true,
              settle: Bool = false) async throws -> Bool {
        let dataSource = try #require(f.outline.dataSource)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("sg-test-drag-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let writer = try #require(dataSource.outlineView?(f.outline, pasteboardWriterForItem: f.outline.item(atRow: fromRow) as Any))
        pasteboard.clearContents()
        pasteboard.writeObjects([writer])
        // The drag begins: SwiftUI notes which rows it carries (that is how it knows a reorder).
        // A bare session object (AppKit makes real ones only for a real mouse drag). Never freed:
        // freeing one that AppKit didn't set up crashes.
        let session = class_createInstance(NSDraggingSession.self, 0) as! NSDraggingSession
        Self.sessions.append(session)
        let draggedItem = f.outline.item(atRow: fromRow) as Any
        dataSource.outlineView?(f.outline, draggingSession: session, willBeginAt: .zero, forItems: [draggedItem])
        defer { dataSource.outlineView?(f.outline, draggingSession: session, endedAt: .zero, operation: []) }
        if settle { try await Task.sleep(for: .milliseconds(100)) }
        let info = StubDrag(pasteboard: pasteboard, source: f.outline, window: f.window, mask: localSourceMask(f.outline))
        return try await drop(f, info, toRow: toRow(), childIndex: childIndex, perform: perform)
    }

    /// A drag that doesn't come from the List itself: `payload` on the pasteboard as a
    /// `SidebarDragHandleView` puts it there (a folder's header, a split's chip), offering move
    /// and copy as that view does. The List knows of no row being dragged.
    @discardableResult
    func drag(_ f: Fixture, payload: TabDragPayload, toRow: Int, childIndex: Int, perform: Bool = true) async throws -> Bool {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("sg-test-drag-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        item.setData(Data(payload.string.utf8), forType: .singularityTab)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        let info = StubDrag(pasteboard: pasteboard, source: nil, window: f.window, mask: [.move, .copy])
        return try await drop(f, info, toRow: toRow, childIndex: childIndex, perform: perform)
    }

    private func drop(_ f: Fixture, _ info: StubDrag, toRow: Int, childIndex: Int, perform: Bool) async throws -> Bool {
        let dataSource = try #require(f.outline.dataSource)
        let item = f.outline.item(atRow: toRow)
        let proposed = dataSource.outlineView?(f.outline, validateDrop: info, proposedItem: item, proposedChildIndex: childIndex) ?? []
        guard !proposed.intersection(info.draggingSourceOperationMask).isEmpty else { return false }
        guard perform else { return true }
        let accepted = dataSource.outlineView?(f.outline, acceptDrop: info, item: item, childIndex: childIndex) ?? false
        try await Task.sleep(for: .milliseconds(300)) // the item provider hands its data over asynchronously
        return accepted
    }

    /// Waits (not a fixed pause: a busy Mac, e.g. during a release's build, once needed more than
    /// 300 ms) until the List has caught up.
    func waitFor(_ check: () -> Bool) async throws {
        for _ in 0..<30 where !check() { try await Task.sleep(for: .milliseconds(100)) }
    }

    /// Nothing pinned: the pinned tab first in Tabs, folder F last there.
    /// Rows then: 0 "Tabs", 1 Pinned, 2 Open, 3 Open 2, 4 F, 5 its tab.
    func emptyPinned(_ f: Fixture) async throws {
        f.state.moveTab(f.pinned, to: .open, atRow: 0)
        f.state.moveFolder(f.folder, to: .open, atRow: .max)
        try await waitFor { f.outline.numberOfRows == 6 }
        #expect(f.outline.numberOfRows == 6)
        #expect(f.state.classicEntries(in: .open, space: f.space).last == .folder(f.folder))
    }

    @Test func aTabMovesBetweenPinnedFoldersAndTabs() async throws {
        let f = try await make()
        defer { finish(f) }

        // The pinned tab to the end of Tabs.
        #expect(try await drag(f, fromRow: 1, toRow: 4, childIndex: 2))
        #expect(f.space.tab(f.pinned)?.section == .open)
        #expect(f.space.sidebarItems(in: .open).last == .tab(f.pinned))
        // The list catches up: rows 0 "Pinned", 1 F, 2 its tab, 3 "Tabs", 4…6 the open tabs.
        try await waitFor { f.outline.level(forRow: 1) == 1 && f.outline.isExpandable(f.outline.item(atRow: 1)) }

        // An open tab into the folder, as its first row.
        #expect(f.outline.numberOfRows == 7)
        #expect(try await drag(f, fromRow: 4, toRow: 1, childIndex: 0))
        #expect(f.space.tab(f.open)?.section == .folder(f.folder))
        #expect(f.space.sidebarItems(in: .folder(f.folder)).first == .tab(f.open))
    }

    @Test func aTabCanBeDroppedOnAFolder() async throws {
        let f = try await make()
        defer { finish(f) }
        #expect(try await drag(f, fromRow: 1, toRow: 2, childIndex: NSOutlineViewDropOnItemIndex, perform: false))
    }

    @Test func anEmptyTabsSectionShowsWhereToDrop() async throws {
        let f = try await make()
        defer { finish(f) }
        f.state.moveTab(f.open, to: .pinned)
        f.state.moveTab(f.space.sidebarItems(in: .open)[0].tabIDs[0], to: .pinned)
        try await Task.sleep(for: .milliseconds(300))
        // Rows: 0 "Pinned", 1 the pinned tab, 2 F, 3 its tab, 4 and 5 the newly pinned tabs, 6 "Tabs".
        #expect(f.outline.numberOfRows == 7)
        NotificationCenter.default.post(name: TabDragSession.didBegin, object: nil)
        try await Task.sleep(for: .milliseconds(300))
        #expect(f.outline.numberOfRows == 8)
        #expect(try await drag(f, fromRow: 3, toRow: 7, childIndex: NSOutlineViewDropOnItemIndex, perform: false))
        NotificationCenter.default.post(name: TabDragSession.didEnd, object: nil)
    }

    @Test func withNothingPinnedADragShowsWhereToPin() async throws {
        let f = try await make()
        defer { finish(f) }
        try await emptyPinned(f)

        // A tab drag begins: "Pinned" and its one row appear at the top of the list.
        NotificationCenter.default.post(name: TabDragSession.didBegin, object: nil)
        try await Task.sleep(for: .milliseconds(300))
        #expect(f.outline.numberOfRows == 8)
        // Rows: 0 "Pinned", 1 "Drop here to pin", 2 "Tabs", 3 Pinned, 4 Open, 5 Open 2, 6 F, 7.
        #expect(try await drag(f, fromRow: 4, toRow: 1, childIndex: NSOutlineViewDropOnItemIndex, perform: false))
        NotificationCenter.default.post(name: TabDragSession.didEnd, object: nil)
        try await Task.sleep(for: .milliseconds(300))
        #expect(f.outline.numberOfRows == 6)
    }

    @Test func whileTheListAddsPinnedTheDropStillLands() async throws {
        let f = try await make()
        defer { finish(f) }
        try await emptyPinned(f)
        // The drag of an open tab begins; the List adds "Pinned" and its row before the drop.
        // Rows then: 0 "Pinned", 1 its drop row, 2 "Tabs", 3 Pinned, 4 Open, 5 Open 2, 6 F, 7 its tab.
        var rowsDuringDrag = 0
        // Before it: 0 "Tabs", 1 Pinned, 2 Open, 3 Open 2, 4 F, 5 its tab.
        #expect(try await drag(f, fromRow: 2, toRow: { rowsDuringDrag = f.outline.numberOfRows; return 6 }(),
                               childIndex: 1, settle: true))
        #expect(rowsDuringDrag == 8)
        #expect(f.space.tab(f.open)?.section == .folder(f.folder))
        #expect(f.space.sidebarItems(in: .folder(f.folder)).last == .tab(f.open))
    }

    @Test func aSplitsRowMovesWithinItsSectionAndToAnother() async throws {
        let f = try await make()
        defer { finish(f) }
        let open2 = f.space.sidebarItems(in: .open)[1].tabIDs[0]
        let third = BrowserTab.web(URL(string: "https://third.example/")!, title: "Third")
        f.state.mutateSpace(f.state.selectedSpaceID!) {
            _ = $0.split(open2, beside: f.open, edge: .right)
            $0.append(third)
        }
        try await Task.sleep(for: .milliseconds(300))
        // Rows: … 2 F, 3 its tab, 4 "Tabs", 5 the split, 6 Third.
        #expect(f.outline.numberOfRows == 7)
        #expect(try await drag(f, fromRow: 5, toRow: 4, childIndex: 2))
        #expect(f.space.sidebarItems(in: .open).map(\.tabIDs.count) == [1, 2])
        #expect(f.space.sidebarItems(in: .open).first == .tab(third.id))
        // Into folder F, as its first row: both of its tabs go, and it stays a split.
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await drag(f, fromRow: 6, toRow: 2, childIndex: 0))
        #expect(f.space.splitGroup(containing: f.open) != nil)
        #expect(f.space.tab(f.open)?.section == .folder(f.folder))
        #expect(f.space.tab(open2)?.section == .folder(f.folder))
        #expect(f.space.sidebarItems(in: .folder(f.folder)).map(\.tabIDs.count) == [2, 1])
        #expect(f.space.sidebarItems(in: .open) == [.tab(third.id)])
    }

    @Test func withNothingPinnedASplitsRowCanBePinned() async throws {
        let f = try await make()
        defer { finish(f) }
        try await emptyPinned(f)
        f.state.mutateSpace(f.state.selectedSpaceID!) { _ = $0.split(f.pinned, beside: f.open, edge: .right) }
        // Rows: 0 "Tabs", 1 the split, 2 Open 2, 3 F, 4 its tab.
        try await waitFor { f.outline.numberOfRows == 5 }
        #expect(f.outline.numberOfRows == 5)
        // The split's row is dragged: "Pinned" and its drop row appear at the top, and that row
        // takes the drop. Rows then: 0 "Pinned", 1 "Drop here to pin", 2 "Tabs", …
        // (Only asked, not dropped: a drop *on* a row goes through SwiftUI's `onDrop`, which can
        // read the drag's data only in a real drag; see `drag`.)
        var rowsDuringDrag = 0
        let wouldLand = try await drag(f, fromRow: 1, toRow: { rowsDuringDrag = f.outline.numberOfRows; return 1 }(),
                                       childIndex: NSOutlineViewDropOnItemIndex, perform: false, settle: true)
        #expect(rowsDuringDrag == 7)
        #expect(wouldLand)
        // What that row does with the split's payload: the whole split is pinned.
        let groupID = try #require(f.space.splitGroup(containing: f.open)?.id)
        f.state.moveDropped(.split(groupID: groupID), to: .pinned, atRow: .max)
        #expect(f.space.tab(f.open)?.section == .pinned)
        #expect(f.space.tab(f.pinned)?.section == .pinned)
        #expect(f.space.splitGroup(containing: f.open) != nil)
    }

    /// 0.18.1 could not drag a split's row with the mouse: each chip's `.onTapGesture` took the
    /// mouse-down from the List. Now each chip carries a `SidebarDragHandle` on top: a left click
    /// lands in it and selects that chip's tab, a drag carries the whole split.
    @Test func aSplitsChipsTakeTheClickAndTheDrag() async throws {
        let f = try await make()
        defer { finish(f) }
        let open2 = f.space.sidebarItems(in: .open)[1].tabIDs[0]
        f.state.mutateSpace(f.state.selectedSpaceID!) { _ = $0.split(open2, beside: f.open, edge: .right) }
        let groupID = try #require(f.space.splitGroup(containing: f.open)?.id)
        var handles: [SidebarDragHandleView] = []
        for _ in 0..<30 {
            // The folder's header has one too.
            handles = SidebarDragHandleProbe.handles(in: f.window.contentView!).filter { $0.payload != .folder(f.folder) }
            if handles.count == 2 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(handles.count == 2) // one per chip
        for handle in handles {
            // Nothing SwiftUI put on top takes the click first.
            #expect(SidebarDragHandleProbe.hitView(at: handle) === handle)
            #expect(SidebarDragHandleProbe.drag(handle) == .split(groupID: groupID))
        }
        // A plain click selects that chip's tab (the right-hand chip is the second pane).
        let right = try #require(handles.max { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX })
        SidebarDragHandleProbe.click(right)
        #expect(f.space.selectedTabID == open2)
        // A drag is not a click as well.
        f.state.selectTab(f.open)
        _ = SidebarDragHandleProbe.drag(right)
        #expect(f.space.selectedTabID == f.open)
        // Right-clicks and control-clicks are left to the chip's SwiftUI context menu.
        let rightClick = NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        let controlClick = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: .control, timestamp: 0,
                                              windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        #expect(!SidebarDragHandleView.takes(rightClick))
        #expect(!SidebarDragHandleView.takes(controlClick))
        #expect(SidebarDragHandleView.takes(nil))
    }

    @Test func aSplitsRowDragLeavesThePanesDropLayersDown() async throws {
        MainRunLoopGuard.start
        let pane = PaneContainerView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        pane.onDrop = { _, _ in }
        func hasOverlay() -> Bool { pane.subviews.contains { $0 is PaneDropOverlay } }
        func waitForEnd() async throws {
            // The session ends on a timer once no mouse button is down (none is, in a test).
            var ended = false
            let token = NotificationCenter.default.addObserver(forName: TabDragSession.didEnd, object: nil, queue: nil) { _ in ended = true }
            defer { NotificationCenter.default.removeObserver(token) }
            for _ in 0..<30 where !ended { try await Task.sleep(for: .milliseconds(100)) }
        }

        // A session left by an earlier test would make `begin` do nothing: let it end first.
        try await Task.sleep(for: .milliseconds(600))
        var raised: [Bool?] = []
        let begun = NotificationCenter.default.addObserver(forName: TabDragSession.didBegin, object: nil, queue: nil) { note in
            raised.append(note.userInfo?[TabDragSession.raisesPanesKey] as? Bool)
        }
        defer { NotificationCenter.default.removeObserver(begun) }

        TabDragSession.begin(raisesPanes: false)
        #expect(raised == [false]) // the session did begin (the sidebar shows its drop rows)
        #expect(!hasOverlay())
        try await waitForEnd()
        TabDragSession.begin()
        #expect(raised == [false, true])
        #expect(hasOverlay())
        try await waitForEnd()
        #expect(!hasOverlay())
    }

    @Test func aDropInAFolderCountsItsTabsNotItsFolders() async throws {
        let f = try await make()
        defer { finish(f) }
        let second = BrowserTab.web(URL(string: "https://second.example/")!, title: "Second")
        f.state.mutateSpace(f.state.selectedSpaceID!) {
            $0.append(second)
            $0.moveTab(second.id, to: .folder(f.folder))
        }
        _ = f.state.createFolder(named: "Inner", inside: f.folder)
        try await Task.sleep(for: .milliseconds(300))
        // Rows: 2 F, 3 Inner, 4 its first tab, 5 Second, 6 "Tabs", 7 Open, 8 Open 2.
        #expect(f.outline.numberOfRows == 9)
        // Open dropped after F's first tab: F's third child in the outline, its second tab row.
        #expect(try await drag(f, fromRow: 7, toRow: 2, childIndex: 2))
        #expect(f.space.sidebarItems(in: .folder(f.folder)) == [.tab(f.inFolder), .tab(f.open), .tab(second.id)])
    }

    @Test func reorderingWithinASectionStillWorks() async throws {
        let f = try await make()
        defer { finish(f) }
        #expect(try await drag(f, fromRow: 6, toRow: 4, childIndex: 0))
        #expect(f.space.sidebarItems(in: .open).first != .tab(f.open))
        #expect(f.space.sidebarItems(in: .open).count == 2)
    }

    /// The click itself (SwiftUI's tap on the folder's name) can't be sent here: a test window
    /// never becomes key, and the outline view takes no click in a window that isn't.
    /// The menu a right-click at `point` (in the outline view's coordinates) would show, as AppKit
    /// finds it: the view under the pointer, then up its superviews, the first that has a menu.
    /// Its item titles, after the menu's delegate filled it in (SwiftUI's are filled when opened).
    func menuTitles(_ f: Fixture, at point: NSPoint) throws -> [String] {
        let inWindow = f.outline.convert(point, to: nil)
        let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: inWindow, modifierFlags: [],
                                                    timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: f.window.windowNumber, context: nil,
                                                    eventNumber: 0, clickCount: 1, pressure: 1))
        let frameView = try #require(f.window.contentView?.superview)
        var view = frameView.hitTest(frameView.convert(inWindow, from: nil))
        while let current = view {
            if let menu = current.menu(for: event) {
                menu.delegate?.menuNeedsUpdate?(menu)
                return menu.items.filter { !$0.isSeparatorItem }.map(\.title)
            }
            view = current.superview
        }
        return []
    }

    @Test func aRightClickOnEmptySpaceOffersNewTabTerminalNoteFolderAndChat() async throws {
        let f = try await make()
        defer { finish(f) }
        let lastRow = f.outline.rect(ofRow: f.outline.numberOfRows - 1)
        let below = NSPoint(x: lastRow.midX, y: lastRow.maxY + 40)
        #expect(f.outline.bounds.contains(below))
        #expect(f.outline.row(at: below) == -1)
        #expect(try menuTitles(f, at: below) == ["New Tab", "New Terminal", "New Note", "New Folder…"])
        // A section's title (row 4, "Tabs") is no tab either.
        let title = f.outline.rect(ofRow: 4)
        #expect(try menuTitles(f, at: NSPoint(x: title.midX, y: title.midY)) == ["New Tab", "New Terminal", "New Note", "New Folder…"])

        // With Topics on, it also offers New Chat (a new topic).
        f.state.mutateSpace(f.state.selectedSpaceID!) { $0.topicsEnabled = true }
        try await Task.sleep(for: .milliseconds(300))
        #expect(try menuTitles(f, at: below) == ["New Tab", "New Terminal", "New Note", "New Folder…", "New Chat"])

        // A tab's row keeps its own menu, without these.
        let tabRow = f.outline.rect(ofRow: 5)
        let titles = try menuTitles(f, at: NSPoint(x: tabRow.midX, y: tabRow.midY))
        #expect(titles.contains("Move to Folder"))
        #expect(!titles.contains("New Note"))
        // And so does a folder's.
        let folderRow = f.outline.rect(ofRow: 2)
        let folderTitles = try menuTitles(f, at: NSPoint(x: folderRow.midX, y: folderRow.midY))
        #expect(folderTitles.contains("Rename…"))
        #expect(!folderTitles.contains("New Note"))
    }

    @Test func aFoldersRowIsNotSelectableAndItsToggleKeepsTheTab() async throws {
        let f = try await make()
        defer { finish(f) }
        #expect(f.outline.selectedRow == 5)
        let delegate = try #require(f.outline.delegate)
        // The outline view won't select the folder's row; its tab's row and the others still can be.
        #expect(delegate.outlineView?(f.outline, shouldSelectItem: f.outline.item(atRow: 2) as Any) == false)
        #expect(delegate.outlineView?(f.outline, shouldSelectItem: f.outline.item(atRow: 3) as Any) == true)
        #expect(delegate.outlineView?(f.outline, shouldSelectItem: f.outline.item(atRow: 1) as Any) == true)

        // What the click does: the folder folds and unfolds, the tab and its row stay selected.
        f.state.toggleFolder(f.folder)
        try await Task.sleep(for: .milliseconds(300))
        #expect(f.space.folders.first?.isExpanded == false)
        #expect(f.space.selectedTabID == f.open)
        #expect(f.outline.numberOfRows == 6)
        #expect(f.outline.selectedRowIndexes == IndexSet(integer: 4)) // the open tab, one row up now
        f.state.toggleFolder(f.folder)
        try await Task.sleep(for: .milliseconds(300))
        #expect(f.space.folders.first?.isExpanded == true)
        #expect(f.outline.selectedRowIndexes == IndexSet(integer: 5))

        // Even if the folder's row became the selection some other way, no tab that isn't one
        // gets selected (that showed an empty page).
        f.outline.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        try await Task.sleep(for: .milliseconds(200))
        #expect(f.space.selectedTabID == f.open)
    }

    // MARK: Folders in Pinned and Tabs (spec items 2 and 6)

    /// The outline's top-level rows are the sections' titles.
    func sectionRows(_ f: Fixture) -> [Int] {
        (0..<f.outline.numberOfRows).filter { f.outline.level(forRow: $0) == 0 }
    }

    @Test func thereIsNoFoldersSection() async throws {
        let f = try await make()
        defer { finish(f) }
        // "Pinned" and "Tabs" only; the folder is a row of Pinned.
        #expect(sectionRows(f) == [0, 4])
        #expect(f.outline.level(forRow: 2) == 1)
        #expect(f.outline.isExpandable(f.outline.item(atRow: 2)))
    }

    @Test func topLevelFoldersStartAtTheEndOfPinned() async throws {
        let f = try await make()
        defer { finish(f) }
        #expect(f.space.folder(f.folder)?.place == nil) // as a file written before places
        #expect(f.state.classicEntries(in: .pinned, space: f.space) == [.item(.tab(f.pinned)), .folder(f.folder)])
        // Drawn there: row 2, under Pinned (row 0), with its tab inside it.
        #expect(f.outline.parent(forItem: f.outline.item(atRow: 2)) as AnyObject === f.outline.item(atRow: 0) as AnyObject)
        #expect(f.outline.parent(forItem: f.outline.item(atRow: 3)) as AnyObject === f.outline.item(atRow: 2) as AnyObject)
    }

    @Test func aFolderMovesFromPinnedToTabs() async throws {
        let f = try await make()
        defer { finish(f) }
        // F's header dropped at the end of Tabs (row 4 "Tabs": Open, Open 2, then here).
        #expect(try await drag(f, payload: .folder(f.folder), toRow: 4, childIndex: 2))
        #expect(f.space.folder(f.folder)?.place?.section == .open)
        #expect(f.state.classicEntries(in: .pinned, space: f.space) == [.item(.tab(f.pinned))])
        let open2 = f.space.sidebarItems(in: .open)[1].tabIDs[0]
        #expect(f.state.classicEntries(in: .open, space: f.space)
                == [.item(.tab(f.open)), .item(.tab(open2)), .folder(f.folder)])
        // Its tab goes along, still in it (and still not pinned by that).
        #expect(f.space.tab(f.inFolder)?.section == .folder(f.folder))
        // Rows: 0 "Pinned", 1 the pinned tab, 2 "Tabs", 3 Open, 4 Open 2, 5 F, 6 its tab.
        try await waitFor { sectionRows(f) == [0, 2] }
        #expect(sectionRows(f) == [0, 2])
        #expect(f.outline.isExpandable(f.outline.item(atRow: 5)))
    }

    @Test func aFolderSitsBetweenTwoTabs() async throws {
        let f = try await make()
        defer { finish(f) }
        // Between Open and Open 2.
        #expect(try await drag(f, payload: .folder(f.folder), toRow: 4, childIndex: 1))
        let open2 = f.space.sidebarItems(in: .open)[1].tabIDs[0]
        #expect(f.state.classicEntries(in: .open, space: f.space)
                == [.item(.tab(f.open)), .folder(f.folder), .item(.tab(open2))])
        // Rows: 2 "Tabs", 3 Open, 4 F, 5 its tab, 6 Open 2.
        try await waitFor { sectionRows(f) == [0, 2] }
        #expect(f.outline.isExpandable(f.outline.item(atRow: 4)))
        #expect(f.outline.parent(forItem: f.outline.item(atRow: 6)) as AnyObject === f.outline.item(atRow: 2) as AnyObject)

        // And back up within Tabs, in front of Open (row 0 of the section).
        #expect(try await drag(f, payload: .folder(f.folder), toRow: 2, childIndex: 0))
        #expect(f.state.classicEntries(in: .open, space: f.space)
                == [.folder(f.folder), .item(.tab(f.open)), .item(.tab(open2))])
    }

    @Test func aFolderDropsOnAnotherFoldersHeader() async throws {
        let f = try await make()
        defer { finish(f) }
        let other = try #require(f.state.createFolder(named: "G"))
        let inner = try #require(f.state.createFolder(named: "Inner", inside: other.id))
        // Rows: 0 "Pinned", 1 the pinned tab, 2 F, 3 its tab, 4 G, 5 Inner, 6 "Tabs", 7, 8.
        try await waitFor { f.outline.numberOfRows == 9 }
        #expect(f.outline.numberOfRows == 9)

        // On G's header: the drop would happen; it puts F inside G, last.
        #expect(try await drag(f, payload: .folder(f.folder), toRow: 4, childIndex: NSOutlineViewDropOnItemIndex,
                               perform: false))
        f.state.moveDropped(.folder(f.folder), to: .folder(other.id), atRow: .max)
        #expect(f.space.folder(f.folder)?.parentID == other.id)
        #expect(f.space.childFolders(of: other.id).map(\.id) == [inner.id, f.folder])
        #expect(f.space.folder(f.folder)?.place == nil)

        // Between G's rows, in front of Inner (G's child 0): a folder's drop counts G's folders.
        // Rows now: 0 "Pinned", 1 the pinned tab, 2 G, 3 Inner, 4 F, 5 F's tab, 6 "Tabs", …
        try await waitFor { f.outline.level(forRow: 4) == 2 }
        #expect(try await drag(f, payload: .folder(f.folder), toRow: 2, childIndex: 0))
        #expect(f.space.childFolders(of: other.id).map(\.id) == [f.folder, inner.id])

        // Never into itself: refused, nothing changes.
        f.state.moveDropped(.folder(other.id), to: .folder(f.folder), atRow: .max)
        #expect(f.space.folder(other.id)?.parentID == nil)
    }

    /// Task 4's leftover: a drop's row in Pinned or Tabs counts drawn entries, folders included.
    @Test func aTabDropsBetweenAFolderAndATab() async throws {
        let f = try await make()
        defer { finish(f) }
        f.state.moveFolder(f.folder, to: .open, atRow: 1) // between Open and Open 2
        let open2 = f.space.sidebarItems(in: .open)[1].tabIDs[0]
        // Rows: 0 "Pinned", 1 the pinned tab, 2 "Tabs", 3 Open, 4 F, 5 its tab, 6 Open 2.
        try await waitFor { sectionRows(f) == [0, 2] && f.outline.isExpandable(f.outline.item(atRow: 4)) }
        #expect(f.outline.isExpandable(f.outline.item(atRow: 4)))
        // The pinned tab dropped right below the open folder: Tabs' child 2 (Open, F, here).
        #expect(try await drag(f, fromRow: 1, toRow: 2, childIndex: 2))
        #expect(f.state.classicEntries(in: .open, space: f.space)
                == [.item(.tab(f.open)), .folder(f.folder), .item(.tab(f.pinned)), .item(.tab(open2))])
        #expect(f.space.tab(f.pinned)?.section == .open)
    }

    /// The header is dragged and clicked through a `SidebarDragHandle`, as a split's chips are:
    /// `.onTapGesture` would take the mouse-down and the List would never see a drag.
    @Test func aFoldersHeaderTakesTheClickAndTheDrag() async throws {
        let f = try await make()
        defer { finish(f) }
        var handle: SidebarDragHandleView?
        for _ in 0..<30 {
            handle = SidebarDragHandleProbe.handles(in: f.window.contentView!).first { $0.payload == .folder(f.folder) }
            if handle != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let header = try #require(handle)
        #expect(SidebarDragHandleProbe.hitView(at: header) === header)
        #expect(SidebarDragHandleProbe.drag(header) == .folder(f.folder))
        #expect(f.space.folder(f.folder)?.isExpanded == true) // a drag is not a click
        SidebarDragHandleProbe.click(header)
        #expect(f.space.folder(f.folder)?.isExpanded == false)
        SidebarDragHandleProbe.click(header)
        #expect(f.space.folder(f.folder)?.isExpanded == true)
        #expect(f.space.selectedTabID == f.open) // the selection stays
    }
}
}

/// A window that can't take the keyboard.
final class NeverKeyWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The parts of a drag that the outline view's data source reads.
@MainActor
final class StubDrag: NSObject, @preconcurrency NSDraggingInfo {
    let pasteboard: NSPasteboard
    let source: Any?
    let window: NSWindow
    let mask: NSDragOperation
    init(pasteboard: NSPasteboard, source: Any?, window: NSWindow, mask: NSDragOperation) {
        self.pasteboard = pasteboard
        self.source = source
        self.window = window
        self.mask = mask
    }
    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { mask }
    var draggingLocation: NSPoint { NSPoint(x: 50, y: 50) }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pasteboard }
    var draggingSource: Any? { source }
    var draggingSequenceNumber: Int { 4242 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}
