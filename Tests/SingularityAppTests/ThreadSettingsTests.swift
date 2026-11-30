import Foundation
import Testing
@testable import Singularity
import SingularityCore

extension AppTests {
/// Settings → General's threads rows: changing the threads folder (the one Move / Leave question,
/// answered through `askThreadsFolderMove`, never a real alert) and the capture shortcut (a
/// `RecordingHotKeyRegistrar`, never Carbon). Two folders under a temporary root; nothing else.
@MainActor
@Suite(.serialized) struct ThreadSettingsTests {
    struct Fixture {
        let root: URL
        let state: AppState
        var oldFolder: URL { root.appending(path: "threads", directoryHint: .isDirectory) }
        var newFolder: URL { root.appending(path: "vault-threads", directoryHint: .isDirectory) }
        @MainActor func cleanUp() {
            TestAppState.shutDown(state)
            try? FileManager.default.removeItem(at: root)
        }
    }

    func make() throws -> Fixture {
        MainRunLoopGuard.start
        let root = TestAppState.makeRoot()
        let state = TestAppState.make(root: root)
        let f = Fixture(root: root, state: state)
        try FileManager.default.createDirectory(at: f.newFolder, withIntermediateDirectories: true)
        return f
    }

    func write(_ text: String, _ path: String, in folder: URL) throws {
        let file = folder.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    func read(_ path: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appending(path: path), encoding: .utf8)
    }

    @Test func folderMoveAsksOnce() async throws {
        let f = try make()
        defer { f.cleanUp() }
        try write("# One\n", "One.md", in: f.oldFolder)
        try write("# Two\n", "Two.md", in: f.oldFolder)
        try write("# Done\n", "Closed/Done.md", in: f.oldFolder)
        try write("not a thread", "notes.txt", in: f.oldFolder)
        var asked: [(Int, String)] = []
        f.state.askThreadsFolderMove = { count, folder in
            asked.append((count, folder.path))
            return .move
        }

        let change = f.state.changeThreadsFolder(to: f.newFolder.path)
        // A second change while the first is under way does nothing, asks nothing and says so.
        #expect(f.state.changeThreadsFolder(to: f.root.appending(path: "other").path) == nil)
        #expect(f.state.threadsFolderProblem == AppState.changeUnderWay)
        await change?.value

        #expect(asked.count == 1)
        #expect(asked.first?.0 == 3)
        #expect(asked.first?.1 == f.newFolder.path)
        #expect(f.state.settings.threadsFolder == f.newFolder.path)
        #expect(read("One.md", in: f.newFolder) == "# One\n")
        #expect(read("Two.md", in: f.newFolder) == "# Two\n")
        #expect(read("Closed/Done.md", in: f.newFolder) == "# Done\n")
        #expect(read("One.md", in: f.oldFolder) == nil)
        #expect(read("Closed/Done.md", in: f.oldFolder) == nil)
        // Not a thread: not counted, not moved.
        #expect(read("notes.txt", in: f.oldFolder) == "not a thread")
        // The center now reads the new folder.
        #expect(ThreadsFolderPath.same(f.state.threads.folder, f.newFolder))
        #expect(Set(f.state.threads.threads.map(\.path)) == ["Closed/Done.md", "One.md", "Two.md"])
        #expect(f.state.threadsFolderProblem == nil)

        // Back to a folder with no threads in the old place: nothing to ask.
        let empty = f.root.appending(path: "empty", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: f.newFolder.appending(path: "One.md"))
        try FileManager.default.removeItem(at: f.newFolder.appending(path: "Two.md"))
        try FileManager.default.removeItem(at: f.newFolder.appending(path: "Closed/Done.md"))
        await f.state.changeThreadsFolder(to: empty.path)?.value
        #expect(asked.count == 1)
        #expect(f.state.settings.threadsFolder == empty.path)
    }

    @Test func folderMoveNeverOverwrites() async throws {
        let f = try make()
        defer { f.cleanUp() }
        try write("# Old one\n", "One.md", in: f.oldFolder)
        try write("# Old done\n", "Closed/Done.md", in: f.oldFolder)
        try write("# Vault one\n", "One.md", in: f.newFolder)
        try write("# Vault done\n", "Closed/Done.md", in: f.newFolder)
        f.state.askThreadsFolderMove = { _, _ in .move }

        await f.state.changeThreadsFolder(to: f.newFolder.path)?.value

        #expect(read("One.md", in: f.newFolder) == "# Vault one\n")
        #expect(read("One 2.md", in: f.newFolder) == "# Old one\n")
        #expect(read("Closed/Done.md", in: f.newFolder) == "# Vault done\n")
        #expect(read("Closed/Done 2.md", in: f.newFolder) == "# Old done\n")
        #expect(f.state.threadsFolderProblem == nil)
    }

    @Test func folderMoveRefusesClosedLinkOutside() async throws {
        let f = try make()
        defer { f.cleanUp() }
        try write("# One\n", "One.md", in: f.oldFolder)
        try write("# Done\n", "Closed/Done.md", in: f.oldFolder)
        // The new folder's `Closed` is a link to a folder outside it.
        let outside = f.root.appending(path: "elsewhere", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: f.newFolder.appending(path: "Closed").path,
                                                   withDestinationPath: outside.path)
        f.state.askThreadsFolderMove = { _, _ in .move }

        await f.state.changeThreadsFolder(to: f.newFolder.path)?.value

        #expect(read("One.md", in: f.newFolder) == "# One\n")
        // The closed one stays in the old folder and is reported; nothing went outside.
        #expect(read("Closed/Done.md", in: f.oldFolder) == "# Done\n")
        #expect((try? FileManager.default.contentsOfDirectory(atPath: outside.path)) ?? ["?"] == [])
        let problem = try #require(f.state.threadsFolderProblem)
        #expect(problem.contains("1 thread couldn't be moved"))
    }

    @Test func leaveKeepsOldFolderUnread() async throws {
        let f = try make()
        defer { f.cleanUp() }
        try write("# Old one\n", "One.md", in: f.oldFolder)
        try write("# Vault\n", "Vault.md", in: f.newFolder)
        await f.state.threads.rescan()
        #expect(f.state.threads.threads.map(\.path) == ["One.md"])
        var asked = 0
        f.state.askThreadsFolderMove = { _, _ in
            asked += 1
            return .leave
        }

        await f.state.changeThreadsFolder(to: f.newFolder.path)?.value

        #expect(asked == 1)
        #expect(read("One.md", in: f.oldFolder) == "# Old one\n")
        #expect(read("One.md", in: f.newFolder) == nil)
        #expect(f.state.threads.threads.map(\.path) == ["Vault.md"])
        // A file written to the old folder now is not read.
        try write("# Later\n", "Later.md", in: f.oldFolder)
        await f.state.threads.rescan()
        #expect(f.state.threads.threads.map(\.path) == ["Vault.md"])
        // A capture goes to the new folder.
        #expect(f.state.threads.capture(line: "New line", place: nil) == .saved("New line.md"))
        #expect(read("New line.md", in: f.newFolder) != nil)
        #expect(read("New line.md", in: f.oldFolder) == nil)
    }

    @Test func relativeFolderIsRefused() async throws {
        let f = try make()
        defer { f.cleanUp() }
        try write("# Old one\n", "One.md", in: f.oldFolder)
        var asked = 0
        f.state.askThreadsFolderMove = { _, _ in
            asked += 1
            return .move
        }
        let before = f.state.threads

        #expect(f.state.changeThreadsFolder(to: "Vault/Threads") == nil)

        #expect(asked == 0)
        #expect(f.state.settings.threadsFolder == nil)
        #expect(f.state.threads === before)
        #expect(f.state.threadsFolderProblem == ThreadsFolderRefusal.notAbsolute.text)
        #expect(read("One.md", in: f.oldFolder) == "# Old one\n")
        // `~` counts as a full path.
        #expect(AppState.threadsFolderSetting("~/Vault/Threads") == .success("~/Vault/Threads"))
        #expect(AppState.threadsFolderSetting("  ") == .success(nil))
    }

    @Test func chooseUsesThePanelSeam() async throws {
        let f = try make()
        defer { f.cleanUp() }
        var startedAt: URL?
        f.state.chooseFolderPanel = { folder in
            startedAt = folder
            return f.newFolder
        }
        await f.state.chooseThreadsFolder()?.value
        #expect(startedAt.map { ThreadsFolderPath.same($0, f.oldFolder) } == true)
        #expect(f.state.settings.threadsFolder == f.newFolder.path)
        // Cancelled: nothing changes.
        f.state.chooseFolderPanel = { _ in nil }
        await f.state.chooseThreadsFolder()?.value
        #expect(f.state.settings.threadsFolder == f.newFolder.path)
    }

    @Test func captureDuringChangeIsNotLost() async throws {
        let f = try make()
        defer { f.cleanUp() }
        try write("# One\n", "One.md", in: f.oldFolder)
        await f.state.threads.rescan()
        let oneID = try #require(f.state.threads.threads.first?.id)
        var duringQuestion: CaptureOutcome?
        f.state.askThreadsFolderMove = { _, _ in
            // The hotkey works while the question is up.
            duringQuestion = f.state.threads.capture(line: "While asking", place: nil)
            return .move
        }

        let change = try #require(f.state.changeThreadsFolder(to: f.newFolder.path))
        #expect(duringQuestion == .pending)
        // Between the answer and the end of the move: still the old center, which writes nothing there.
        let old = f.state.threads
        #expect(old.capture(line: "While moving", place: nil) == .pending)
        #expect(await old.apply(ThreadPatch(set: [.holder: "someone"]), to: oneID) == .refused)
        await old.close(oneID)
        #expect(old.problem == ThreadCenter.changingFolder)
        await change.value

        #expect(read("While asking.md", in: f.oldFolder) == nil)
        #expect(read("While moving.md", in: f.oldFolder) == nil)
        #expect(read("While asking.md", in: f.newFolder) != nil)
        #expect(read("While moving.md", in: f.newFolder) != nil)
        #expect(read("One.md", in: f.newFolder) == "# One\n")
        #expect(Set(f.state.threads.threads.map(\.path)) == ["One.md", "While asking.md", "While moving.md"])
        #expect((try? FileManager.default.contentsOfDirectory(atPath: f.state.paths.threadsPendingDirectory.path)) ?? [] == [])
    }

    @Test func linksAreCountedAndReported() async throws {
        let f = try make()
        defer { f.cleanUp() }
        try write("# Real\n", "Real.md", in: f.oldFolder)
        try FileManager.default.createSymbolicLink(atPath: f.oldFolder.appending(path: "Link.md").path,
                                                   withDestinationPath: "Real.md")
        var count = 0
        f.state.askThreadsFolderMove = { n, _ in
            count = n
            return .move
        }
        await f.state.changeThreadsFolder(to: f.newFolder.path)?.value
        #expect(count == 2)
        #expect(read("Real.md", in: f.newFolder) == "# Real\n")
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: f.oldFolder.appending(path: "Link.md").path)) == "Real.md")
        let problem = try #require(f.state.threadsFolderProblem)
        #expect(problem.contains("1 thread is a link to a file and wasn't moved"))
        #expect(problem.contains(f.oldFolder.path))
    }

    @Test func noteTabFollowsMovedFile() async throws {
        let f = try make()
        defer { f.cleanUp() }
        try write("# One\n", "One.md", in: f.oldFolder)
        f.state.openMarkdownFile(f.oldFolder.appending(path: "One.md"))
        let space = try #require(f.state.selectedSpace)
        let tab = try #require(space.tabs.first { $0.isNote })
        f.state.askThreadsFolderMove = { _, _ in .move }

        await f.state.changeThreadsFolder(to: f.newFolder.path)?.value

        let path = try #require(f.state.space(space.id)?.tab(tab.id)?.notePath)
        #expect(ThreadsFolderPath.same(URL(filePath: path).deletingLastPathComponent(), f.newFolder))
        #expect(URL(filePath: path).lastPathComponent == "One.md")
        #expect(f.state.notes.existingHost(tab.id) == nil)
        #expect(read("One.md", in: f.oldFolder) == nil)
    }

    @Test func nestedClosedFolderIsRefused() async throws {
        let f = try make()
        defer { f.cleanUp() }
        let outer = f.root.appending(path: "outer", directoryHint: .isDirectory)
        let inner = outer.appending(path: "Closed", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        await f.state.changeThreadsFolder(to: inner.path)?.value
        #expect(f.state.settings.threadsFolder == inner.path)
        // The new folder's Closed/ would be the old folder.
        #expect(f.state.changeThreadsFolder(to: outer.path) == nil)
        #expect(f.state.settings.threadsFolder == inner.path)
        #expect(f.state.threadsFolderProblem == "The threads folder can't be inside the other's Closed folder.")
        // And the other way round.
        await f.state.changeThreadsFolder(to: "")?.value
        let defaultClosed = f.oldFolder.appending(path: "Closed", directoryHint: .isDirectory)
        #expect(f.state.changeThreadsFolder(to: defaultClosed.path) == nil)
        #expect(f.state.settings.threadsFolder == nil)
    }

    @Test func hotKeyChangeReregisters() throws {
        let f = try make()
        defer { f.cleanUp() }
        let registrar = try #require(f.state.captureHotKey.registrar as? RecordingHotKeyRegistrar)
        #expect(registrar.current == KeyChord.hotKey("Control+Option+Space"))

        #expect(f.state.setCaptureHotKey("Control+Shift+K") == nil)
        #expect(f.state.settings.captureHotKey == "Control+Shift+K")
        #expect(registrar.current == KeyChord.hotKey("Control+Shift+K"))
        #expect(registrar.registrations.last == KeyChord.hotKey("Control+Shift+K"))

        // Refused: no modifier, or not a key. The old shortcut stays registered.
        let count = registrar.registrations.count
        #expect(f.state.setCaptureHotKey("K") != nil)
        #expect(f.state.setCaptureHotKey("Control+Banana") != nil)
        #expect(f.state.settings.captureHotKey == "Control+Shift+K")
        #expect(registrar.registrations.count == count)
        #expect(registrar.current == KeyChord.hotKey("Control+Shift+K"))

        // Off.
        #expect(f.state.setCaptureHotKey("") == nil)
        #expect(f.state.settings.captureHotKey == "")
        #expect(registrar.current == nil)
        #expect(f.state.captureHotKey.registered == nil)

        // A registration that fails is shown.
        registrar.failure = "Another app uses this shortcut."
        #expect(f.state.setCaptureHotKey("Control+Option+Space") == nil)
        #expect(f.state.captureHotKeyProblem == "Another app uses this shortcut.")
    }
}
}

/// Folder comparison for the tests (the temp root may be spelled with or without "/private").
enum ThreadsFolderPath {
    static func same(_ a: URL, _ b: URL) -> Bool { AppState.sameFolder(a, b) }
}
