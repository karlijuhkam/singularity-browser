import AppKit
import Foundation
import Testing
@testable import Singularity
import SingularityCore

extension AppTests {
/// Folders moved by drop and by the folder menu (spec 2026-12-10-sidebar-topics-polish, items 2
/// and 6): where a dropped folder lands, the refusals into and out of a topic's folder, the menu's
/// targets, a drop counted in drawn rows around a hidden topic folder, and ⌃Tab in drawn order. A
/// real `AppState` on a temporary root; no window is made and none is made key, no shell starts.
@MainActor
@Suite(.serialized) struct FolderMoveTests {
    static let clock = Date(timeIntervalSince1970: 1_800_000_000)

    struct Fixture {
        let root: URL
        let state: AppState
        let spaceID: UUID
        var threads: URL { root.appending(path: "threads", directoryHint: .isDirectory) }
        @MainActor var space: Space { state.space(spaceID)! }
    }

    func page(_ title: String) -> BrowserTab { .web(URL(string: "about:blank")!, title: title) }

    /// A Space "Work" (Topics on) built by `build`, saved, then loaded by a real `AppState`.
    func make(_ build: (inout Space) -> Void) throws -> Fixture {
        MainRunLoopGuard.start
        let root = TestAppState.makeRoot()
        let store = SpaceStore(paths: Paths(root: root))
        var work = Space(name: "Work", slug: "work", colorHex: "#5E81F4", workingDirectory: "~")
        work.topicsEnabled = true
        build(&work)
        try store.save(work)
        try FileManager.default.createDirectory(at: root.appending(path: "threads"), withIntermediateDirectories: true)
        let state = TestAppState.make(root: root)
        state.terminalHandleOverride = { _ in nil }
        state.inbox.appIsActive = { false }
        state.inbox.windowIsKey = { false }
        state.threads.now = { Self.clock }
        state.selectSpace(work.id)
        return Fixture(root: root, state: state, spaceID: work.id)
    }

    func finish(_ f: Fixture) {
        TestAppState.shutDown(f.state)
        try? FileManager.default.removeItem(at: f.root)
    }

    /// Makes folder `folderID` (named `name`) an open topic's folder: a topic thread file, read.
    func makeTopic(_ f: Fixture, on folderID: UUID, name: String) async throws {
        var fields: [ThreadKey: String] = [.topic: "true", .space: "Work", .spaceID: f.spaceID.uuidString,
                                           .folder: name, .folderID: folderID.uuidString]
        fields[.id] = UUID().uuidString
        fields[.status] = "open"
        fields[.moved] = OverviewModel.stamp(Self.clock)
        fields[.created] = OverviewModel.stamp(Self.clock)
        let framed = try #require(ThreadFile.apply(ThreadPatch(set: fields), to: ""))
        try Data((framed + "\n# \(name) topic\n").utf8).write(to: f.threads.appending(path: "\(name).md"))
        await f.state.threads.rescan()
        #expect(f.state.topicFolderIDs(in: f.space).contains(folderID))
    }

    // MARK: - Drops

    @Test func aDroppedFolderLandsBetweenPinnedRows() throws {
        let p1 = page("P1"), p2 = page("P2"), loose = page("Loose")
        let folder = Folder(name: "F", place: FolderPlace(section: .open, after: nil))
        let f = try make { s in
            for tab in [p1, p2, loose] { s.append(tab) }
            s.moveTab(p1.id, to: .pinned)
            s.moveTab(p2.id, to: .pinned)
            s.folders = [folder]
            s.selectedTabID = loose.id
        }
        defer { finish(f) }
        f.state.moveDropped(.folder(folder.id), to: .pinned, atRow: 1)
        #expect(f.space.sidebarEntries(in: .pinned) == [.item(.tab(p1.id)), .folder(folder.id), .item(.tab(p2.id))])
        #expect(f.space.sidebarEntries(in: .open) == [.item(.tab(loose.id))])
    }

    @Test func aFolderDroppedOnAFoldersHeaderGoesInside() throws {
        let inner = Folder(name: "Inner")
        let target = Folder(name: "Target")
        let child = Folder(name: "Child", parentID: target.id)
        let f = try make { s in
            s.append(page("Loose"))
            s.folders = [inner, target, child]
        }
        defer { finish(f) }
        f.state.moveDropped(.folder(inner.id), to: .folder(target.id), atRow: .max)
        #expect(f.space.folder(inner.id)?.parentID == target.id)
        #expect(f.space.childFolders(of: target.id).map(\.id) == [child.id, inner.id])
    }

    @Test func aFolderIsRefusedIntoItsOwnChild() throws {
        let outer = Folder(name: "Outer")
        let child = Folder(name: "Child", parentID: outer.id)
        let f = try make { s in
            s.append(page("Loose"))
            s.folders = [outer, child]
        }
        defer { finish(f) }
        let before = f.space.folders
        f.state.moveDropped(.folder(outer.id), to: .folder(child.id), atRow: .max)
        f.state.moveDropped(.folder(outer.id), to: .folder(outer.id), atRow: .max)
        #expect(f.space.folders == before)
    }

    @Test func aFolderIsRefusedIntoATopicsFolder() async throws {
        let topicFolder = Folder(name: "T")
        let other = Folder(name: "Other")
        let f = try make { s in
            s.append(page("Loose"))
            s.folders = [topicFolder, other]
        }
        defer { finish(f) }
        try await makeTopic(f, on: topicFolder.id, name: "T")
        let before = f.space.folders
        f.state.moveDropped(.folder(other.id), to: .folder(topicFolder.id), atRow: .max)
        #expect(f.space.folders == before)
        // The menu's path too (`moveFolder(_:into:)`).
        f.state.moveFolder(other.id, into: topicFolder.id)
        #expect(f.space.folders == before)
    }

    @Test func aFolderIsRefusedOutOfATopicsFolder() async throws {
        let topicFolder = Folder(name: "T")
        let sub = Folder(name: "Sub", parentID: topicFolder.id)
        let f = try make { s in
            s.append(page("Loose"))
            s.folders = [topicFolder, sub]
        }
        defer { finish(f) }
        try await makeTopic(f, on: topicFolder.id, name: "T")
        let before = f.space.folders
        f.state.moveFolder(sub.id, into: nil)
        f.state.moveDropped(.folder(sub.id), to: .pinned, atRow: 0)
        f.state.moveFolder(topicFolder.id, to: .open, atRow: .max)
        #expect(f.space.folders == before)
    }

    @Test func topicFoldersAreNotMoveTargets() async throws {
        let topicFolder = Folder(name: "T")
        let sub = Folder(name: "Sub", parentID: topicFolder.id)
        let moving = Folder(name: "Moving")
        let movingChild = Folder(name: "MovingChild", parentID: moving.id)
        let other = Folder(name: "Other")
        let f = try make { s in
            s.append(page("Loose"))
            s.folders = [topicFolder, sub, moving, movingChild, other]
        }
        defer { finish(f) }
        try await makeTopic(f, on: topicFolder.id, name: "T")
        let targets = f.state.folderMoveTargets(for: moving.id, in: f.space).map(\.folder.id)
        #expect(!targets.contains(topicFolder.id))
        #expect(!targets.contains(sub.id))
        #expect(!targets.contains(moving.id))
        #expect(!targets.contains(movingChild.id))
        #expect(targets == [other.id])
    }

    /// Final review, Minor 2: with Topics off a topic's folder is drawn as an ordinary folder, but
    /// topics still never nest (the rule holds for when Topics comes back on), so its moves stay
    /// refused; the menu's items say so by being disabled (`mayMoveFolder`) instead of doing nothing.
    @Test func aTopicsFolderWithTopicsOffKeepsItsPlaceAndItsMenuItemsAreOff() async throws {
        let topicFolder = Folder(name: "T")
        let other = Folder(name: "Other")
        let f = try make { s in
            s.append(page("Loose"))
            s.folders = [topicFolder, other]
        }
        defer { finish(f) }
        try await makeTopic(f, on: topicFolder.id, name: "T")
        f.state.mutateSpace(f.spaceID) { $0.topicsEnabled = false }
        #expect(f.state.mayMoveFolder(topicFolder.id, to: .pinned, in: f.space) == false)
        #expect(f.state.mayMoveFolder(topicFolder.id, to: .open, in: f.space) == false)
        #expect(f.state.mayMoveFolder(topicFolder.id, to: .folder(other.id), in: f.space) == false)
        #expect(f.state.folderMoveTargets(for: topicFolder.id, in: f.space).isEmpty)
        let before = f.space.folders
        f.state.moveFolder(topicFolder.id, to: .open, atRow: .max)
        f.state.moveFolder(topicFolder.id, into: other.id)
        #expect(f.space.folders == before)
        // An ordinary folder still moves.
        #expect(f.state.mayMoveFolder(other.id, to: .open, in: f.space))
        f.state.moveFolder(other.id, to: .open, atRow: .max)
        #expect(f.space.folders.first { $0.id == other.id }?.place?.section == .open)
    }

    @Test func aFolderIsNoFavorite() throws {
        let folder = Folder(name: "F")
        let f = try make { s in
            s.append(page("Loose"))
            s.folders = [folder]
        }
        defer { finish(f) }
        #expect(f.state.dropOnFavorites(.folder(folder.id), at: 0) == false)
        #expect(f.space.favorites.isEmpty)
    }

    @Test func aTabDropCountsDrawnRowsAroundAHiddenTopicFolder() async throws {
        let a = page("A"), b = page("B"), c = page("C"), inTopic = page("InTopic")
        let hidden = Folder(name: "H", place: FolderPlace(section: .open, after: a.id))
        let f = try make { s in
            for tab in [a, b, c, inTopic] { s.append(tab) }
            s.moveTab(c.id, to: .pinned)
            s.folders = [hidden]
            s.moveTab(inTopic.id, to: .folder(hidden.id))
            s.selectedTabID = a.id
        }
        defer { finish(f) }
        try await makeTopic(f, on: hidden.id, name: "H")
        #expect(f.state.classicHiddenFolderIDs(in: f.space) == [hidden.id])
        #expect(f.state.classicEntries(in: .open, space: f.space) == [.item(.tab(a.id)), .item(.tab(b.id))])
        // Drawn: A, B. Row 1 is in front of B, so after the hidden H.
        f.state.moveDropped(.tab(c.id), to: .open, atRow: 1)
        #expect(f.space.sidebarEntries(in: .open) == [.item(.tab(a.id)), .folder(hidden.id), .item(.tab(c.id)), .item(.tab(b.id))])
    }

    // MARK: - ⌃Tab

    @Test func controlTabFollowsTheDrawnRows() throws {
        let p1 = page("P1"), p2 = page("P2"), x = page("X")
        let folder = Folder(name: "F", place: FolderPlace(section: .pinned, after: p1.id))
        let f = try make { s in
            for tab in [p1, p2, x] { s.append(tab) }
            s.moveTab(p1.id, to: .pinned)
            s.moveTab(p2.id, to: .pinned)
            s.folders = [folder]
            s.moveTab(x.id, to: .folder(folder.id))
            s.selectedTabID = p1.id
        }
        defer { finish(f) }
        #expect(f.space.selectedTabID == p1.id)
        f.state.selectAdjacentTab(1)
        #expect(f.space.selectedTabID == x.id)
        f.state.selectAdjacentTab(1)
        #expect(f.space.selectedTabID == p2.id)
        f.state.selectAdjacentTab(-1)
        #expect(f.space.selectedTabID == x.id)
    }
}
}
