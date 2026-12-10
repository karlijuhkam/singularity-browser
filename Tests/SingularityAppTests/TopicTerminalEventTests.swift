import Foundation
import Testing
@testable import Singularity
import SingularityCore

private let repoRoot = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let bunPath = repoRoot.appending(path: "Vendor/bun/bun")
private let hostScript = repoRoot.appending(path: "Resources/plugin-host/host.ts")
private let hasBun = FileManager.default.isExecutableFile(atPath: bunPath.path)
private let echoProgram = repoRoot.appending(path: "Tests/SingularityCoreTests/Fixtures/echo-program.sh")

/// A plugins folder with "termfix" (`topics`, `browser`, a panel, the program `fixture` =
/// `echo-program.sh`), approved: so `mayRunBetweenMessages` sees a running topic plugin. Its
/// background does nothing; the tests read what `sendTopicEvent` was given through its sink.
private struct TerminalEventPluginWorkspace {
    static let id = "termfix"
    let root: URL
    var paths: Paths { Paths(root: root) }

    init() throws {
        let fm = FileManager.default
        root = URL(filePath: "/private/tmp/sg-te-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        let program = root.appending(path: "fixture-program")
        let plugin = Paths(root: root).pluginsDirectory.appending(path: Self.id, directoryHint: .isDirectory)
        try fm.createDirectory(at: plugin, withIntermediateDirectories: true)
        func write(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: plugin.appending(path: path)) }
        try write("plugin.json", """
            {"id": "termfix", "name": "Terminal Fixture", "version": "1.0.0", "description": "A test plugin.",
             "author": "Tests", "background": "background.ts",
             "panel": {"page": "panel.html", "title": "Terminal Fixture"},
             "permissions": {"programs": ["fixture"], "browser": true, "topics": true}}
            """)
        try write("panel.html", "<!doctype html><html><head><title>x</title></head><body></body></html>")
        try write("background.ts", """
            import { singularity } from "singularity";
            singularity.topic.onEvent(() => {});
            """)
        try fm.copyItem(at: echoProgram, to: program)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)

        let scan = PluginScan.scan(folder: plugin)
        let manifest = try #require(scan.validManifest)
        let snapshot = try #require(scan.snapshot)
        let approval = PluginApproval(fingerprint: snapshot.fingerprint, permissions: manifest.permissions,
                                      commandPaths: ["fixture": program.path], enabledSpaces: [],
                                      developmentMode: false, approvedAt: Date(), fileHashes: snapshot.fileHashes)
        try PluginStateStore(file: paths.pluginStateFile).save([Self.id: approval])
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

extension AppTests {
/// A topic's terminal that finishes or needs the owner tells its topic agent (`terminal` topic
/// event, after 30 quiet seconds), and a "done" the agent hears is no banner and no Dock badge.
/// Spec `2026-12-10-topic-terminal-events-design.md`. Never a shell, `claude` or a key window.
@MainActor
@Suite(.serialized, .enabled(if: hasBun, "Vendor/bun/bun is missing (run scripts/fetch-bun.sh)"))
struct TopicTerminalEventTests {
    static let clock = Date(timeIntervalSince1970: 1_800_000_000)

    @MainActor final class Log {
        var now = TopicTerminalEventTests.clock
        var events: [(kind: TopicEventKind, topic: UUID, terminal: TopicTerminalNote?)] = []
        func move(to seconds: TimeInterval) { now = TopicTerminalEventTests.clock.addingTimeInterval(seconds) }
    }

    fileprivate struct Rig {
        let ws: TerminalEventPluginWorkspace
        let appRoot: URL
        let manager: PluginManager
        let state: AppState
        let log: Log
        let workID: UUID
        let alpha: UUID
        let alphaFolder: UUID
        /// A terminal tab in Alpha's folder, and one in no topic.
        let alphaTerm: UUID
        let looseTerm: UUID
    }

    private func makeRig() async throws -> Rig {
        MainRunLoopGuard.start
        let ws = try TerminalEventPluginWorkspace()
        let appRoot = TestAppState.makeRoot()
        let fm = FileManager.default
        let store = SpaceStore(paths: Paths(root: appRoot))
        var work = Space(name: "Work", slug: "work", colorHex: "#5E81F4", workingDirectory: "~")
        work.topicsEnabled = true
        let alpha = Folder(name: "Alpha")
        let beta = Folder(name: "Beta")
        work.folders = [alpha, beta]
        work.append(.web(URL(string: "about:blank")!, title: "loose"))
        var alphaTerm = BrowserTab.terminal(workingDirectory: "~")
        alphaTerm.folderID = alpha.id
        let looseTerm = BrowserTab.terminal(workingDirectory: "~")
        work.append(alphaTerm)
        work.append(looseTerm)
        try store.save(work)
        try store.save(AppStateFile(spaceOrder: [work.id], selectedSpaceID: work.id))

        let threads = appRoot.appending(path: "threads", directoryHint: .isDirectory)
        try fm.createDirectory(at: threads, withIntermediateDirectories: true)
        func topic(_ name: String, folder: Folder) throws -> UUID {
            let id = UUID()
            let fields: [ThreadKey: String] = [.id: id.uuidString, .status: "open", .space: work.name,
                                               .spaceID: work.id.uuidString, .folder: folder.name,
                                               .folderID: folder.id.uuidString, .topic: "true",
                                               .moved: OverviewModel.stamp(Self.clock), .created: OverviewModel.stamp(Self.clock)]
            let text = try #require(ThreadFile.apply(ThreadPatch(set: fields), to: ""))
            try Data((text + "\n# \(name)\n").utf8).write(to: threads.appending(path: "\(name).md"))
            return id
        }
        let alphaTopic = try topic("alpha", folder: alpha)
        _ = try topic("beta", folder: beta)

        let manager = PluginManager(paths: ws.paths, runtime: bunPath, host: hostScript,
                                    programs: .live(environment: [:], loginPath: { "/usr/bin:/bin" }))
        let state = TestAppState.make(root: appRoot, plugins: manager)
        state.closeWelcome()
        state.terminalHandleOverride = { _ in nil }
        let log = Log()
        state.threads.now = { log.now }
        state.inbox.now = { log.now }
        state.inbox.appIsActive = { false }
        state.inbox.windowIsKey = { false }
        state.askToCloseTerminals = { _, _ in Issue.record("asked unexpectedly"); return false }
        manager.topicEventSink = { kind, topic, _, terminal in log.events.append((kind, topic, terminal)) }
        await state.threads.rescan()
        #expect(state.threads.threads.count == 2)
        manager.start()
        try await waitUntil("the plugin to run", limit: .seconds(20)) {
            manager.plugin(TerminalEventPluginWorkspace.id)?.runState == .running
        }
        return Rig(ws: ws, appRoot: appRoot, manager: manager, state: state, log: log, workID: work.id,
                   alpha: alphaTopic, alphaFolder: alpha.id, alphaTerm: alphaTerm.id, looseTerm: looseTerm.id)
    }

    private func finish(_ rig: Rig) {
        rig.manager.terminateAll()
        TestAppState.shutDown(rig.state)
        try? FileManager.default.removeItem(at: rig.appRoot)
        rig.ws.remove()
    }

    private func record(_ state: ProgramState, _ reason: InboxWaitingReason? = nil) -> TerminalSignal {
        .status([StatusRecord(id: "", state: state, kind: reason, app: "claude-code", message: "m")])
    }

    private func signal(_ rig: Rig, _ s: TerminalSignal, tab: UUID) {
        rig.state.inbox.terminalSignal(s, tabID: tab, spaceID: rig.workID, foregroundProgram: "claude")
    }

    /// Moves the clock to `seconds` after the start and runs the check, as the scheduled task would.
    private func check(_ rig: Rig, at seconds: TimeInterval) {
        rig.log.move(to: seconds)
        rig.state.checkTopicTerminalEvents()
    }

    private func terminalEvents(_ rig: Rig) -> [(topic: UUID, note: TopicTerminalNote?)] {
        rig.log.events.filter { $0.kind == .terminal }.map { ($0.topic, $0.terminal) }
    }

    private func note(_ tab: UUID, _ state: TopicTerminalState) -> TopicTerminalNote {
        TopicTerminalNote(tabID: tab.uuidString.lowercased(), state: state)
    }

    // MARK: - Tests

    @Test func doneInTopicTerminalIsSentAfterThirtySeconds() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        signal(rig, record(.working), tab: rig.alphaTerm)
        signal(rig, record(.done), tab: rig.alphaTerm)
        #expect(rig.state.topicTerminalCheck != nil)   // the production trigger is scheduled
        check(rig, at: 29)
        #expect(terminalEvents(rig).isEmpty)
        check(rig, at: 30)
        let events = terminalEvents(rig)
        #expect(events.count == 1)
        #expect(events.first?.topic == rig.alpha)
        #expect(events.first?.note == note(rig.alphaTerm, .done))
        check(rig, at: 120)
        #expect(terminalEvents(rig).count == 1)
    }

    @Test func workingAgainWithdraws() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        signal(rig, record(.done), tab: rig.alphaTerm)
        rig.log.move(to: 10)
        signal(rig, record(.working), tab: rig.alphaTerm)
        check(rig, at: 60)
        #expect(terminalEvents(rig).isEmpty)
    }

    /// Only working withdraws: a done that then goes idle is still told.
    @Test func idleAfterDoneDoesNotCancel() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        signal(rig, record(.done), tab: rig.alphaTerm)
        rig.log.move(to: 5)
        signal(rig, record(.idle), tab: rig.alphaTerm)
        #expect(rig.state.inbox.board.row(rig.alphaTerm)?.state == .idle)
        check(rig, at: 30)
        #expect(terminalEvents(rig).map(\.note) == [note(rig.alphaTerm, .done)])
    }

    @Test func needsYouIsSent() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        signal(rig, record(.working), tab: rig.alphaTerm)
        signal(rig, record(.blocked, .permission), tab: rig.alphaTerm)
        check(rig, at: 29)
        #expect(terminalEvents(rig).isEmpty)
        check(rig, at: 30)
        #expect(terminalEvents(rig).map(\.note) == [note(rig.alphaTerm, .needsYou)])
        #expect(terminalEvents(rig).first?.topic == rig.alpha)
    }

    @Test func terminalOutsideTopicSendsNothing() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        signal(rig, record(.done), tab: rig.looseTerm)
        check(rig, at: 60)
        #expect(terminalEvents(rig).isEmpty)
    }

    @Test func switchOffSendsNothing() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        rig.state.setTopicAgentBetweenMessages(false, spaceID: rig.workID)
        signal(rig, record(.done), tab: rig.alphaTerm)
        check(rig, at: 60)
        #expect(terminalEvents(rig).isEmpty)
    }

    /// The tab left the topic while the change waited: nothing is sent.
    @Test func offerIsRecheckedAtSend() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        signal(rig, record(.done), tab: rig.alphaTerm)
        rig.log.move(to: 10)
        rig.state.moveTab(rig.alphaTerm, to: .open)
        #expect(rig.state.topicHearing(tabID: rig.alphaTerm) == nil)
        check(rig, at: 30)
        #expect(terminalEvents(rig).isEmpty)
    }

    /// The owner is looking at the terminal when it finishes: the agent isn't told, and (the inbox's
    /// own rule) no entry is made, so there is no banner to miss either.
    @Test func lookedAtTerminalSendsNothing() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        rig.state.selectTab(rig.alphaTerm)
        rig.state.inbox.appIsActive = { true }
        rig.state.inbox.windowIsKey = { true }
        #expect(rig.state.isTabOnScreen(rig.alphaTerm))
        signal(rig, record(.working), tab: rig.alphaTerm)
        signal(rig, record(.done), tab: rig.alphaTerm)
        #expect(!rig.state.inbox.inbox.entries.contains { $0.tabID == rig.alphaTerm })
        check(rig, at: 60)
        #expect(terminalEvents(rig).isEmpty)
        // The same terminal while nobody looks: told.
        rig.state.inbox.appIsActive = { false }
        signal(rig, record(.working), tab: rig.alphaTerm)
        signal(rig, record(.blocked, .permission), tab: rig.alphaTerm)
        check(rig, at: 120)
        #expect(terminalEvents(rig).map(\.note) == [note(rig.alphaTerm, .needsYou)])
    }

    /// A change waits its 30 s; the owner goes to the terminal meanwhile: nothing is sent.
    @Test func goingToTheTerminalWithdraws() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        signal(rig, record(.done), tab: rig.alphaTerm)
        rig.log.move(to: 10)
        rig.state.inbox.wentToTerminal(rig.alphaTerm)
        check(rig, at: 60)
        #expect(terminalEvents(rig).isEmpty)
        #expect(rig.state.topicTerminalGate.nextDeadline == nil)
    }

    /// Quitting cancels the scheduled check, as it does the refresh's: nothing runs after the quit.
    @Test func quitCancelsTheCheck() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        signal(rig, record(.done), tab: rig.alphaTerm)
        let scheduled = try #require(rig.state.topicTerminalCheck)
        rig.state.threadsWillQuit()
        #expect(scheduled.isCancelled)
        #expect(rig.state.topicTerminalCheck == nil)
    }

    @Test func heardDoneHasNoBanner() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let backend = InboxNotifierTests.FakeBackend()
        backend.status = .allowed
        let notifier = InboxNotifier(onOpen: { _ in }, backend: backend)
        rig.state.installNotifier(notifier)

        // Done in alpha's terminal: the agent hears it, so no banner and no Dock badge.
        signal(rig, record(.done), tab: rig.alphaTerm)
        await notifier.settle()
        #expect(rig.state.inbox.inbox.visible.contains { $0.tabID == rig.alphaTerm && $0.kind == .done })
        #expect(backend.posted.isEmpty)
        #expect((backend.badges.last ?? nil) == nil)

        // The same tab needs the owner: announced.
        signal(rig, record(.blocked, .permission), tab: rig.alphaTerm)
        await notifier.settle()
        #expect(backend.posted.count == 1)
        #expect(backend.badges.last == "1")

        // The switch off: a done in a fresh tab of alpha is announced again.
        rig.state.setTopicAgentBetweenMessages(false, spaceID: rig.workID)
        var fresh = BrowserTab.terminal(workingDirectory: "~")
        fresh.folderID = rig.alphaFolder
        rig.state.mutateSpace(rig.workID) { $0.append(fresh) }
        signal(rig, record(.done), tab: fresh.id)
        await notifier.settle()
        #expect(backend.posted.count == 2)
        #expect(backend.badges.last == "2")
    }
}
}
