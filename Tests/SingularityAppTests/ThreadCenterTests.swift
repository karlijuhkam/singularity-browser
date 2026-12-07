import Foundation
import Testing
@testable import Singularity
import SingularityCore

extension AppTests {
/// `ThreadCenter` and `ThreadWriter` against a threads folder under a temporary test root (never
/// `~/Singularity`, never a vault). Outside programs are played by the test writing, renaming and
/// creating files itself; the folder watcher (FSEvents) is waited for with a bounded poll.
@MainActor
@Suite(.serialized) struct ThreadCenterTests {
    /// A fixed clock, so `moved` and `closed` can be compared exactly.
    static let clock = Date(timeIntervalSince1970: 1_796_032_800) // 2026-12-01T10:00:00Z

    struct Fixture {
        let root: URL
        let folder: URL
        let pending: URL
        let center: ThreadCenter
        @MainActor func cleanUp() {
            center.stop()
            try? FileManager.default.removeItem(at: root)
        }
    }

    /// `makeFolder`: whether the threads folder exists before the center starts.
    func make(makeFolder: Bool = true, createsFolderOnCapture: Bool = false,
              folderName: String = "threads") throws -> Fixture {
        MainRunLoopGuard.start
        let root = TestAppState.makeRoot()
        let folder = root.appending(path: folderName, directoryHint: .isDirectory)
        let pending = root.appending(path: CaptureRules.pendingFolderName, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if makeFolder { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let center = ThreadCenter(folder: folder, pendingFolder: pending, createsFolderOnCapture: createsFolderOnCapture)
        center.now = { Self.clock }
        center.missingFolderPoll = .milliseconds(100)
        return Fixture(root: root, folder: folder, pending: pending, center: center)
    }

    func write(_ text: String, _ relative: String, in folder: URL) throws {
        let url = folder.appending(path: relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func read(_ relative: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appending(path: relative), encoding: .utf8)
    }

    /// Every `.md` file under `folder`, relative, sorted.
    func mdFiles(_ folder: URL) -> [String] {
        let manager = FileManager.default
        guard let walker = manager.enumerator(at: folder, includingPropertiesForKeys: nil) else { return [] }
        let base = folder.resolvingSymlinksInPath().path + "/"
        return walker.compactMap { item -> String? in
            guard let url = item as? URL, url.pathExtension == "md" else { return nil }
            return String(url.resolvingSymlinksInPath().path.dropFirst(base.count))
        }.sorted()
    }

    static var stamp: String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = .current
        return f.string(from: clock)
    }

    // MARK: Reading

    @Test func readsTopLevelAndClosed() async throws {
        let f = try make()
        defer { f.cleanUp() }
        let id = UUID()
        try write("---\nid: \(id.uuidString)\nholder: other\n---\n# Invoice export\n", "Invoice.md", in: f.folder)
        try write("# Done thing\n", "Closed/Old.md", in: f.folder)
        try write("# Too deep\n", "Closed/Deeper/x.md", in: f.folder)
        try write("# Elsewhere\n", "Sub/y.md", in: f.folder)
        try write("# Hidden\n", ".hidden.md", in: f.folder)
        try write("not a thread", "notes.txt", in: f.folder)
        try write(String(repeating: "a", count: ThreadFolder.maxBytes + 10), "Huge.md", in: f.folder)

        f.center.start()
        try await waitUntil("three threads listed") { f.center.threads.count == 3 }

        let paths = Set(f.center.threads.map(\.path))
        #expect(paths == ["Invoice.md", "Closed/Old.md", "Huge.md"])
        let invoice = try #require(f.center.threads.first { $0.path == "Invoice.md" })
        #expect(invoice.id == id)
        #expect(invoice.title == "Invoice export")
        #expect(invoice.fields[.holder] == "other")
        // A file in Closed/ is closed by its place, though its text says nothing.
        let old = try #require(f.center.threads.first { $0.path == "Closed/Old.md" })
        #expect(old.fields[.status] == "closed")
        #expect(read("Closed/Old.md", in: f.folder) == "# Done thing\n")
        // Over 1 MB: listed by name, not read.
        let huge = try #require(f.center.threads.first { $0.path == "Huge.md" })
        #expect(huge.title == "Huge")
        #expect(f.center.tooLarge.contains(huge.id))
        #expect(!f.center.tooLarge.contains(invoice.id))
        #expect(f.center.folderMissing == nil)

        // The app's own center, on a fresh data folder, creates no threads folder by starting.
        let root = TestAppState.makeRoot()
        let state = TestAppState.make(root: root)
        defer { TestAppState.shutDown(state); try? FileManager.default.removeItem(at: root) }
        #expect(state.threads.folder.standardizedFileURL == Paths(root: root).threadsDefaultDirectory.standardizedFileURL)
        try await Task.sleep(for: .milliseconds(300))
        #expect(!FileManager.default.fileExists(atPath: Paths(root: root).threadsDefaultDirectory.path))
        #expect(!FileManager.default.fileExists(atPath: Paths(root: root).threadsPendingDirectory.path))
        #expect(state.threads.folderMissing != nil)
    }

    @Test func outsideRewriteIsSeen() async throws {
        let f = try make()
        defer { f.cleanUp() }
        try write("# First title\n", "Plan.md", in: f.folder)
        f.center.start()
        try await waitUntil("the thread is read") { f.center.threads.first?.title == "First title" }

        // Another program rewrites the file (the size changes too).
        try write("---\nnext: Call Anna\n---\n# A second, longer title\n", "Plan.md", in: f.folder)
        try await waitUntil("the rewrite is seen") { f.center.threads.first?.title == "A second, longer title" }
        #expect(f.center.threads.first?.fields[.next] == "Call Anna")
        #expect(f.center.threads.count == 1)
    }

    @Test func outsideRenameKeepsIdentity() async throws {
        let f = try make()
        defer { f.cleanUp() }
        let id = UUID()
        try write("---\nid: \(id.uuidString)\n---\n# Renamed elsewhere\n", "Before.md", in: f.folder)
        f.center.start()
        try await waitUntil("the thread is read") { f.center.threads.first?.id == id }

        try FileManager.default.moveItem(at: f.folder.appending(path: "Before.md"), to: f.folder.appending(path: "After.md"))
        try await waitUntil("the rename is seen") { f.center.threads.map(\.path) == ["After.md"] }
        #expect(f.center.threads.first?.id == id)
    }

    // MARK: Writing

    @Test func writerRereadsOnRace() async throws {
        let f = try make()
        defer { f.cleanUp() }
        let id = UUID()
        try write("---\nid: \(id.uuidString)\nstatus: open\n---\n# Race\n\nThe owner's text.\n", "Race.md", in: f.folder)
        f.center.start()
        try await waitUntil("the thread is read") { f.center.threads.first?.id == id }

        // Between the writer's read and its rename, another program appends a line (the size
        // changes). The first attempt must be thrown away and the patch applied to the new text.
        let file = f.folder.appending(path: "Race.md")
        // The file's mode is kept through the temp file and rename.
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: file.path)
        var flushed: [URL] = []
        f.center.beforeWrite = { flushed.append($0) }
        let calls = Counter()
        f.center.writer.beforeRename = { _ in
            if calls.next() == 1 {
                let handle = try? FileHandle(forWritingTo: file)
                handle?.seekToEndOfFile()
                handle?.write(Data("Written from the phone.\n".utf8))
                try? handle?.close()
            }
        }
        let outcome = await f.center.apply(ThreadPatch(set: [.next: "Call Anna"]), to: id)
        #expect(outcome == .written)
        #expect(calls.value == 2)
        let text = try #require(read("Race.md", in: f.folder))
        #expect(text.contains("Written from the phone.\n"))
        #expect(text.contains("The owner's text.\n"))
        #expect(text.contains("next: Call Anna"))
        #expect(text.contains("moved: \"\(Self.stamp)\"") || text.contains("moved: \(Self.stamp)"))
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o666)
        // Open note editors of the file were asked to save first, with the file itself.
        #expect(flushed.map { $0.resolvingSymlinksInPath().path } == [file.resolvingSymlinksInPath().path])

        // A patch that can't be applied (the frontmatter is never closed) writes nothing.
        let broken = "---\nid: \(UUID().uuidString)\n# Never closed\n"
        try write(broken, "Broken.md", in: f.folder)
        try await waitUntil("the broken file is listed") { f.center.threads.count == 2 }
        let brokenID = try #require(f.center.threads.first { $0.path == "Broken.md" }?.id)
        f.center.writer.beforeRename = nil
        let refused = await f.center.apply(ThreadPatch(set: [.next: "x"]), to: brokenID)
        #expect(refused == .refused)
        #expect(read("Broken.md", in: f.folder) == broken)
    }

    @Test func captureFallsBackToPending() async throws {
        // A threads folder that was set by the owner and isn't there (an unplugged drive).
        let f = try make(makeFolder: false, createsFolderOnCapture: false, folderName: "Vault/Threads")
        defer { f.cleanUp() }
        f.center.start()
        try await waitUntil("the folder is missing") { f.center.folderMissing != nil }

        let place = CapturePlace(spaceID: UUID(), spaceName: "Work")
        let outcome = f.center.capture(line: "Buy milk\nand bread", place: place)
        #expect(outcome == .pending)
        // Saved before `capture` returned, in the pending folder; the threads folder not made.
        #expect(mdFiles(f.pending) == ["Buy milk and bread.md"])
        let text = try #require(read("Buy milk and bread.md", in: f.pending))
        #expect(text.contains("captured: Buy milk and bread") || text.contains("captured: \"Buy milk and bread\""))
        #expect(text.contains("# Buy milk and bread\n"))
        #expect(!FileManager.default.fileExists(atPath: f.folder.path))

        // An empty line saves nothing.
        #expect(f.center.capture(line: "  \n ", place: nil) == .nothing)
        #expect(mdFiles(f.pending).count == 1)

        // The default folder is made by the first capture.
        let g = try make(makeFolder: false, createsFolderOnCapture: true)
        defer { g.cleanUp() }
        g.center.start()
        #expect(g.center.capture(line: "First thought", place: nil) == .saved("First thought.md"))
        #expect(read("First thought.md", in: g.folder)?.contains("# First thought\n") == true)
        #expect(!FileManager.default.fileExists(atPath: g.pending.path))
        try await waitUntil("the captured thread is listed") { g.center.threads.map(\.path) == ["First thought.md"] }
    }

    @Test func createTopicWritesFileInThreadsFolder() async throws {
        let f = try make()
        defer { f.cleanUp() }
        f.center.start()
        let place = CapturePlace(spaceID: UUID(), spaceName: "Work", folderID: UUID(), folderName: "Offer")
        let made = f.center.createTopic(line: "Plan the launch", place: place)
        #expect(made.outcome == .saved("Plan the launch.md"))
        let id = try #require(made.id)
        let text = try #require(read("Plan the launch.md", in: f.folder))
        #expect(text.contains(id.uuidString))
        #expect(!text.contains("captured:"))
        try await waitUntil("the topic is listed") { f.center.threads.count == 1 }
        let listed = try #require(f.center.threads.first)
        #expect(listed.id == id)
        #expect(TopicRules.isTopic(listed))

        // Empty line: nothing. No folder in the place: failed, and nothing is written (a topic needs one).
        let empty = f.center.createTopic(line: " \n ", place: place)
        #expect(empty.outcome == .nothing && empty.id == nil)
        let noFolder = f.center.createTopic(line: "Loose", place: CapturePlace(spaceID: UUID(), spaceName: "Work"))
        #expect(noFolder.outcome == .failed && noFolder.id == nil)
        #expect(mdFiles(f.folder) == ["Plan the launch.md"])
    }

    @Test func createTopicFailsWithoutPendingFallback() async throws {
        let f = try make(makeFolder: false, createsFolderOnCapture: false)
        defer { f.cleanUp() }
        f.center.start()
        try await waitUntil("the folder is missing") { f.center.folderMissing != nil }
        let place = CapturePlace(spaceID: UUID(), spaceName: "Work", folderID: UUID(), folderName: "Offer")
        let made = f.center.createTopic(line: "Plan the launch", place: place)
        #expect(made.outcome == .failed && made.id == nil)
        #expect(mdFiles(f.pending).isEmpty)
    }

    @Test func pendingMovesWhenFolderReturns() async throws {
        let f = try make(makeFolder: false, createsFolderOnCapture: false)
        defer { f.cleanUp() }
        f.center.start()
        try await waitUntil("the folder is missing") { f.center.folderMissing != nil }
        #expect(f.center.capture(line: "Buy milk", place: nil) == .pending)
        #expect(mdFiles(f.pending) == ["Buy milk.md"])

        // The folder comes back, already holding a thread of the same name: never overwritten.
        try FileManager.default.createDirectory(at: f.folder, withIntermediateDirectories: true)
        try write("# Someone else's milk\n", "Buy milk.md", in: f.folder)
        try await waitUntil("the pending file moved in") { mdFiles(f.pending).isEmpty }
        #expect(mdFiles(f.folder) == ["Buy milk 2.md", "Buy milk.md"])
        #expect(read("Buy milk.md", in: f.folder) == "# Someone else's milk\n")
        #expect(read("Buy milk 2.md", in: f.folder)?.contains("# Buy milk\n") == true)
        try await waitUntil("both are listed and the folder is back") {
            f.center.threads.count == 2 && f.center.folderMissing == nil
        }
    }

    @Test func pendingMovesAfterLaterCaptureSucceeds() async throws {
        let f = try make(makeFolder: false, createsFolderOnCapture: false)
        defer { f.cleanUp() }
        // A slow poll, so only the second capture can find the folder back.
        f.center.missingFolderPoll = .seconds(60)
        f.center.start()
        try await waitUntil("the folder is missing") { f.center.folderMissing != nil }
        #expect(f.center.capture(line: "Waited first", place: nil) == .pending)

        try FileManager.default.createDirectory(at: f.folder, withIntermediateDirectories: true)
        #expect(f.center.capture(line: "Came second", place: nil) == .saved("Came second.md"))
        // The earlier capture moved in with it, not stranded until the next launch.
        #expect(mdFiles(f.pending).isEmpty)
        #expect(mdFiles(f.folder) == ["Came second.md", "Waited first.md"])
        try await waitUntil("both are listed") { f.center.threads.count == 2 && f.center.folderMissing == nil }
    }

    @Test func closeMovesIntoClosedAndReopenBack() async throws {
        let f = try make()
        defer { f.cleanUp() }
        f.center.start()
        guard case .saved(let path) = f.center.capture(line: "Ship the invoice", place: nil) else {
            Issue.record("not saved"); return
        }
        #expect(path == "Ship the invoice.md")
        try await waitUntil("the thread is listed") { f.center.threads.count == 1 }
        let id = try #require(f.center.threads.first?.id)
        // A closed thread of the same name already in Closed/: never overwritten.
        try write("# An older one\n", "Closed/Ship the invoice.md", in: f.folder)

        await f.center.close(id)
        #expect(mdFiles(f.folder) == ["Closed/Ship the invoice 2.md", "Closed/Ship the invoice.md"])
        let closed = try #require(read("Closed/Ship the invoice 2.md", in: f.folder))
        #expect(closed.contains("status: closed"))
        #expect(closed.contains("closed: \"\(Self.stamp)\"") || closed.contains("closed: \(Self.stamp)"))
        #expect(closed.contains("moved: \"\(Self.stamp)\"") || closed.contains("moved: \(Self.stamp)"))
        #expect(f.center.threads.first { $0.id == id }?.path == "Closed/Ship the invoice 2.md")

        // Back to the top level under the name it has now (the app never renames otherwise).
        await f.center.reopen(id)
        #expect(mdFiles(f.folder) == ["Closed/Ship the invoice.md", "Ship the invoice 2.md"])
        let open = try #require(read("Ship the invoice 2.md", in: f.folder))
        #expect(open.contains("status: open"))
        #expect(!open.contains("closed:"))
        #expect(f.center.threads.first { $0.id == id }?.path == "Ship the invoice 2.md")
        #expect(f.center.threads.first { $0.id == id }?.fields[.status] == "open")
    }

    @Test func closedLinkOutsideIsRefused() async throws {
        let f = try make()
        defer { f.cleanUp() }
        // `Closed` is a link to a folder outside the threads folder.
        let outside = f.root.appending(path: "elsewhere", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: f.folder.appending(path: "Closed").path,
                                                   withDestinationPath: outside.path)
        let id = UUID()
        let text = "---\nid: \(id.uuidString)\nstatus: open\n---\n# Stay here\n"
        try write(text, "Stay here.md", in: f.folder)
        f.center.start()
        try await waitUntil("the thread is read") { f.center.threads.contains { $0.id == id } }

        await f.center.close(id)
        #expect(f.center.problem == ThreadCenter.closedOutside)
        // Nothing changed: the file is where it was, as it was, and nothing went outside.
        #expect(read("Stay here.md", in: f.folder) == text)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: outside.path)) ?? ["?"] == [])
        #expect(ThreadFolder.closedFolder(in: f.folder) == nil)
        // A link to a folder inside the threads folder is fine.
        let inside = f.folder.appending(path: "Archive", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: f.folder.appending(path: "Closed"))
        try FileManager.default.createSymbolicLink(atPath: f.folder.appending(path: "Closed").path,
                                                   withDestinationPath: inside.path)
        #expect(ThreadFolder.closedFolder(in: f.folder)?.path == inside.resolvingSymlinksInPath().standardizedFileURL.path)
    }

    @Test func patchKeepsExtendedAttributes() async throws {
        let f = try make()
        defer { f.cleanUp() }
        let id = UUID()
        try write("---\nid: \(id.uuidString)\nstatus: open\n---\n# Tagged\n", "Tagged.md", in: f.folder)
        let file = f.folder.appending(path: "Tagged.md")
        // A Finder tag, as Finder stores it (a binary plist; the bytes don't matter here).
        let name = "com.apple.metadata:_kMDItemUserTags"
        let value = Array("bplist00-red-tag".utf8)
        #expect(setxattr(file.path, name, value, value.count, 0, 0) == 0)
        f.center.start()
        try await waitUntil("the thread is read") { f.center.threads.first?.id == id }

        #expect(await f.center.apply(ThreadPatch(set: [.next: "Call Anna"]), to: id) == .written)
        #expect(read("Tagged.md", in: f.folder)?.contains("next: Call Anna") == true)
        var buffer = [UInt8](repeating: 0, count: 64)
        let size = getxattr(file.path, name, &buffer, buffer.count, 0, 0)
        #expect(size == value.count)
        #expect(Array(buffer.prefix(max(size, 0))) == value)
    }

    @Test func derivedIDsNeverCollide() async throws {
        let f = try make()
        defer { f.cleanUp() }
        // "Untitled.md" got its derived id written by the app, was renamed elsewhere to "A.md", and a
        // new bare "Untitled.md" appeared: it must not share the id, or a write could hit "A.md".
        let carried = ThreadSummary.derivedID(path: "Untitled.md")
        try write("---\nid: \(carried.uuidString)\n---\n# Renamed one\n", "A.md", in: f.folder)
        try write("# A new untitled\n", "Untitled.md", in: f.folder)
        f.center.start()
        try await waitUntil("both are listed") { f.center.threads.count == 2 }
        let ids = f.center.threads.map(\.id)
        #expect(Set(ids).count == 2)
        #expect(f.center.threads.first { $0.path == "A.md" }?.id == carried)
        let fresh = try #require(f.center.threads.first { $0.path == "Untitled.md" }?.id)
        #expect(await f.center.apply(ThreadPatch(set: [.next: "Sort it"]), to: fresh) == .written)
        #expect(read("Untitled.md", in: f.folder)?.contains("next: Sort it") == true)
        #expect(read("A.md", in: f.folder)?.contains("next:") == false)
        // After the write it keeps that id (now its own).
        #expect(f.center.threads.first { $0.path == "Untitled.md" }?.id == fresh)
    }

    @Test func neverDeletes() async throws {
        let f = try make()
        defer { f.cleanUp() }
        // Files the app doesn't own as threads, a file without frontmatter, a hidden file.
        try write("# Plain line from the phone\n", "Phone.md", in: f.folder)
        try write("---\nstatus: closed\n---\n# Closed at the top\n", "Top closed.md", in: f.folder)
        try write("keep me", "notes.txt", in: f.folder)
        try write("# Deep\n", "Sub/Deep.md", in: f.folder)
        try write("# Hidden\n", ".hidden.md", in: f.folder)
        f.center.start()
        try await waitUntil("both threads are listed") { f.center.threads.count == 2 }
        let phone = try #require(f.center.threads.first { $0.path == "Phone.md" }?.id)
        let topClosed = try #require(f.center.threads.first { $0.path == "Top closed.md" }?.id)

        _ = f.center.capture(line: "Something new", place: nil)
        await f.center.apply(ThreadPatch(set: [.next: "Answer"]), to: phone)
        await f.center.close(phone)
        await f.center.reopen(phone)
        await f.center.reopen(topClosed)
        f.center.movePending()
        await f.center.rescan()

        let manager = FileManager.default
        #expect(mdFiles(f.folder) == [".hidden.md", "Phone.md", "Something new.md", "Sub/Deep.md", "Top closed.md"])
        #expect(read("notes.txt", in: f.folder) == "keep me")
        // The phone's file got an id and created on its first write, and kept its own line.
        let text = try #require(read("Phone.md", in: f.folder))
        #expect(text.contains("id: "))
        #expect(text.contains("created: "))
        #expect(text.contains("# Plain line from the phone\n"))
        // No temp files are left behind.
        let leftovers = try manager.contentsOfDirectory(atPath: f.folder.path).filter { $0.hasPrefix(".sg-") }
        #expect(leftovers.isEmpty)
        // The phone file's id is the one the center showed, so the thread kept its identity.
        #expect(f.center.threads.first { $0.path == "Phone.md" }?.id == phone)
    }
}
}

/// A counter a `@Sendable` closure can bump (the writer's seam runs off the main actor).
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func next() -> Int { lock.withLock { count += 1; return count } }
}
