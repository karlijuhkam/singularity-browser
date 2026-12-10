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

/// A plugins folder with "topicfix" (`topics`, `browser`, a panel, the program `fixture` =
/// `echo-program.sh`). Its background starts the fixture for a topic when its page asks
/// (`{start: {mode, topic}}`, always asking for `CLAUDE_CONFIG_DIR=/plugin/chose/this`) and keeps
/// what each program printed, its error and its exit for `{read: id}`; `{events: true}` answers
/// the `singularity.topic.onEvent` events it heard.
private struct TopicPluginWorkspace {
    static let id = "topicfix"
    let root: URL
    let program: URL
    var paths: Paths { Paths(root: root) }
    var plugin: URL { paths.pluginsDirectory.appending(path: Self.id, directoryHint: .isDirectory) }

    init() throws {
        let fm = FileManager.default
        root = URL(filePath: "/private/tmp/sg-tp-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        program = root.appending(path: "fixture-program")
        let plugin = Paths(root: root).pluginsDirectory.appending(path: Self.id, directoryHint: .isDirectory)
        try fm.createDirectory(at: plugin, withIntermediateDirectories: true)
        func write(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: plugin.appending(path: path)) }
        try write("plugin.json", """
            {"id": "topicfix", "name": "Topic Fixture", "version": "1.0.0", "description": "A test plugin.",
             "author": "Tests", "background": "background.ts",
             "panel": {"page": "panel.html", "title": "Topic Fixture"},
             "permissions": {"programs": ["fixture"], "programEnv": ["CLAUDE_CONFIG_DIR"], "browser": true, "topics": true}}
            """)
        try write("panel.html", "<!doctype html><html><head><title>x</title></head><body></body></html>")
        try write("background.ts", """
            import { singularity } from "singularity";
            let next = 1;
            const runs = new Map<number, { text: string; error: string | null; exit: unknown }>();
            const events: unknown[] = [];
            singularity.topic.onEvent((e) => { events.push(e); });
            singularity.onPageMessage(async ({ payload }) => {
              const p = payload as any;
              if (p && p.start) {
                const id = next++;
                const run = { text: "", error: null as string | null, exit: null as unknown };
                runs.set(id, run);
                const options: any = { env: { CLAUDE_CONFIG_DIR: "/plugin/chose/this" } };
                if (p.start.topic) options.topic = p.start.topic;
                const program = singularity.spawn("fixture", [p.start.mode], options);
                program.on("error", (e: Error) => { run.error = e.message; });
                program.on("exit", (code: number | null, signal: string | null) => { run.exit = { code, signal }; });
                program.stdout.on("data", (chunk: Buffer) => { run.text += chunk.toString(); });
                return { id };
              }
              if (p && p.events) return events;
              if (p && typeof p.read === "number") {
                const run = runs.get(p.read);
                return run ? { text: run.text, error: run.error, exit: run.exit } : null;
              }
              return null;
            });
            """)
        try fm.copyItem(at: echoProgram, to: program)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
    }

    private struct NotReady: Error, CustomStringConvertible { let description: String }

    /// Approved as it is now, on in no Space, with the fixture pinned as `fixture`.
    func approve() throws {
        let scan = PluginScan.scan(folder: plugin)
        guard let manifest = scan.validManifest, let snapshot = scan.snapshot else {
            throw NotReady(description: "the fixture plugin doesn't scan: \(scan.manifest)")
        }
        let approval = PluginApproval(fingerprint: snapshot.fingerprint, permissions: manifest.permissions,
                                      commandPaths: ["fixture": program.path], enabledSpaces: [],
                                      developmentMode: false, approvedAt: Date(), fileHashes: snapshot.fileHashes)
        try PluginStateStore(file: paths.pluginStateFile).save([Self.id: approval])
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

extension AppTests {
/// One program per topic (plan 2, Task 2): a plugin with `topics` starts the fixture program for a
/// topic through the real Bun host; the app decides the account folder and working folder from the
/// topic's Space, refuses what isn't a topic, and stops a topic's program when the topic closes or
/// its Space's account or Topics switch changes. Never `claude`.
@MainActor
@Suite(.serialized, .enabled(if: hasBun, "Vendor/bun/bun is missing (run scripts/fetch-bun.sh)"))
struct TopicProgramTests {
    static let clock = Date(timeIntervalSince1970: 1_800_000_000)
    private let id = TopicPluginWorkspace.id

    fileprivate struct Rig {
        let ws: TopicPluginWorkspace
        let appRoot: URL
        let manager: PluginManager
        let state: AppState
        let workID: UUID
        let otherID: UUID
        /// Topic on Alpha (whose folder has a project) and on Beta (no project).
        let alpha: UUID
        let beta: UUID
        /// A thread on Alpha that is not a topic, and a topic in "Other" (Topics off).
        let plain: UUID
        let otherTopic: UUID
        let project: URL
    }

    private func makeRig() async throws -> Rig {
        MainRunLoopGuard.start
        let ws = try TopicPluginWorkspace()
        try ws.approve()
        let appRoot = TestAppState.makeRoot()
        let fm = FileManager.default
        let project = appRoot.appending(path: "alpha-project", directoryHint: .isDirectory)
        try fm.createDirectory(at: project, withIntermediateDirectories: true)

        let store = SpaceStore(paths: Paths(root: appRoot))
        let alphaProject = Project(name: "alpha", path: project.path)
        var work = Space(name: "Work", slug: "work", colorHex: "#5E81F4", workingDirectory: "~", projects: [alphaProject])
        work.topicsEnabled = true
        work.claudeConfigFolder = "~/claude-work"
        var alpha = Folder(name: "Alpha")
        alpha.projectID = alphaProject.id
        let beta = Folder(name: "Beta")
        work.folders = [alpha, beta]
        work.append(.web(URL(string: "about:blank")!, title: "loose"))
        try store.save(work)
        let otherFolder = Folder(name: "Elsewhere")
        var other = Space(name: "Other", slug: "other", colorHex: "#E5534B", workingDirectory: "~")
        other.folders = [otherFolder]
        other.append(.web(URL(string: "about:blank")!, title: "o1"))
        try store.save(other)
        try store.save(AppStateFile(spaceOrder: [work.id, other.id], selectedSpaceID: work.id))

        let threads = appRoot.appending(path: "threads", directoryHint: .isDirectory)
        try fm.createDirectory(at: threads, withIntermediateDirectories: true)
        func thread(_ name: String, topic: Bool, space: Space, folder: Folder) throws -> UUID {
            let id = UUID()
            var fields: [ThreadKey: String] = [.id: id.uuidString, .status: "open", .space: space.name,
                                               .spaceID: space.id.uuidString, .folder: folder.name,
                                               .folderID: folder.id.uuidString,
                                               .moved: OverviewModel.stamp(Self.clock), .created: OverviewModel.stamp(Self.clock)]
            if topic { fields[.topic] = "true" }
            let text = try #require(ThreadFile.apply(ThreadPatch(set: fields), to: ""))
            try Data((text + "\n# \(name)\n").utf8).write(to: threads.appending(path: "\(name).md"))
            return id
        }
        let alphaTopic = try thread("alpha", topic: true, space: work, folder: alpha)
        let betaTopic = try thread("beta", topic: true, space: work, folder: beta)
        let plain = try thread("plain", topic: false, space: work, folder: alpha)
        let otherTopic = try thread("other", topic: true, space: other, folder: otherFolder)

        // Programs allowed: a plain environment (no SINGULARITY_HOME), as the real app has it.
        let manager = PluginManager(paths: ws.paths, runtime: bunPath, host: hostScript,
                                    programs: .live(environment: [:], loginPath: { "/usr/bin:/bin" }))
        let state = TestAppState.make(root: appRoot, plugins: manager)
        state.closeWelcome()
        state.terminalHandleOverride = { _ in nil }
        state.threads.now = { Self.clock }
        state.askToCloseTerminals = { _, _ in Issue.record("asked unexpectedly"); return false }
        await state.threads.rescan()
        #expect(state.threads.threads.count == 4)
        manager.start()
        try await waitUntil("the plugin to run", limit: .seconds(20)) { manager.plugin(id)?.runState == .running }
        return Rig(ws: ws, appRoot: appRoot, manager: manager, state: state, workID: work.id, otherID: other.id,
                   alpha: alphaTopic, beta: betaTopic, plain: plain, otherTopic: otherTopic, project: project)
    }

    private func finish(_ rig: Rig) {
        rig.manager.terminateAll()
        TestAppState.shutDown(rig.state)
        try? FileManager.default.removeItem(at: rig.appRoot)
        rig.ws.remove()
    }

    /// Starts the fixture in `mode` for `topic` (nil: the plugin's own program); the run's id.
    private func start(_ rig: Rig, _ mode: String, topic: UUID?) async throws -> Int {
        var start: [String: JSONValue] = ["mode": .string(mode)]
        if let topic { start["topic"] = .string(topic.uuidString) }
        let reply = await rig.manager.sendFromPanel(pluginID: id, payload: .object(["start": .object(start)]))
        guard case .object(let fields)? = reply, case .number(let run)? = fields["id"] else {
            Issue.record("no run id: \(String(describing: reply))")
            throw CancellationError()
        }
        return Int(run)
    }

    private struct Run { var text: String; var error: String?; var exited: Bool }

    private func read(_ rig: Rig, _ run: Int) async -> Run {
        let reply = await rig.manager.sendFromPanel(pluginID: id, payload: .object(["read": .number(Double(run))]))
        guard case .object(let fields)? = reply else { return Run(text: "", error: nil, exited: false) }
        var text = ""
        if case .string(let t)? = fields["text"] { text = t }
        var error: String?
        if case .string(let e)? = fields["error"] { error = e }
        let exited: Bool = if case .object? = fields["exit"] { true } else { false }
        return Run(text: text, error: error, exited: exited)
    }

    /// Waits until the run has exited (or was refused) and returns it.
    private func finished(_ rig: Rig, _ run: Int) async throws -> Run {
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            let result = await read(rig, run)
            if result.exited { return result }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("run \(run) never ended")
        throw CancellationError()
    }

    private func environment(_ text: String) -> (pwd: String, env: [String: String]) {
        var lines = text.split(separator: "\n").map(String.init)
        let pwd = lines.isEmpty ? "" : lines.removeFirst()
        var env: [String: String] = [:]
        for line in lines {
            guard let eq = line.firstIndex(of: "=") else { continue }
            env[String(line[..<eq])] = String(line[line.index(after: eq)...])
        }
        return (pwd, env)
    }

    private var home: String { FileManager.default.homeDirectoryForCurrentUser.path }

    // MARK: - Tests

    @Test func topicEnvUsesSpaceAccountFolder() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        // Alpha: the Space's account folder (~ expanded), whatever the plugin asked; in Alpha's project.
        let alpha = environment(try await finished(rig, try await start(rig, "env", topic: rig.alpha)).text)
        #expect(alpha.env["CLAUDE_CONFIG_DIR"] == home + "/claude-work")
        #expect(alpha.pwd == rig.project.path)
        // Beta: same account; its folder has no project, so the Space's first one (alpha's).
        let beta = environment(try await finished(rig, try await start(rig, "env", topic: rig.beta)).text)
        #expect(beta.env["CLAUDE_CONFIG_DIR"] == home + "/claude-work")
        #expect(beta.pwd == rig.project.path)
        // The plugin's own program keeps what it asked for (the Assistant's way is unchanged).
        let own = environment(try await finished(rig, try await start(rig, "env", topic: nil)).text)
        #expect(own.env["CLAUDE_CONFIG_DIR"] == "/plugin/chose/this")

        // The default account: no CLAUDE_CONFIG_DIR at all.
        rig.state.setTopicSettings(spaceID: rig.workID, enabled: true, claudeFolder: "", connectors: "")
        let plain = environment(try await finished(rig, try await start(rig, "env", topic: rig.alpha)).text)
        #expect(plain.env["CLAUDE_CONFIG_DIR"] == nil)

        // A Space without projects: the topic's own empty work folder, never the data folder that
        // holds every topic's conversation (R-39).
        rig.state.mutateSpace(rig.workID) { $0.setProjects([]) }
        let bare = environment(try await finished(rig, try await start(rig, "env", topic: rig.beta)).text)
        #expect(bare.pwd == rig.ws.paths.pluginsDataDirectory(id).path + "/topics/" + rig.beta.uuidString.lowercased() + "/work")
    }

    /// Spec 2026-12-10 item 3: a topic whose folder has no project starts in the Space's first.
    @Test func aTopicWithNoProjectStartsInTheSpacesFirstProject() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        #expect(rig.state.topicProgramContext(rig.beta)?.workingDirectory == rig.project.path)
        #expect(rig.state.topicProgramContext(rig.alpha)?.workingDirectory == rig.project.path)
        rig.state.mutateSpace(rig.workID) { $0.setProjects([]) }
        #expect(rig.state.topicProgramContext(rig.beta) != nil)
        #expect(rig.state.topicProgramContext(rig.beta)?.workingDirectory == nil)
    }

    @Test func notATopicRefused() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        for topic in [UUID(), rig.plain, rig.otherTopic] {
            let run = try await finished(rig, try await start(rig, "echo", topic: topic))
            #expect(run.error == "not a topic")
        }
        #expect(rig.manager.topicPrograms(of: id).isEmpty)
        // Topics switched off in Work: its topics are no topics for a program either.
        rig.state.setTopicSettings(spaceID: rig.workID, enabled: false, claudeFolder: "~/claude-work", connectors: "")
        #expect(try await finished(rig, try await start(rig, "echo", topic: rig.alpha)).error == "not a topic")
    }

    @Test func accountChangeRestartsTopicPrograms() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let a = try await start(rig, "echo", topic: rig.alpha)
        let b = try await start(rig, "echo", topic: rig.beta)
        try await waitUntil("both topic programs to run", limit: .seconds(10)) { rig.manager.topicPrograms(of: id).count == 2 }
        let pids = rig.manager.topicPrograms(of: id)
        #expect(rig.manager.programPID(of: id, topic: rig.alpha) == pids[rig.alpha])
        #expect(rig.manager.programPID(of: id) == nil)   // no untagged program runs

        // Only the connectors changed: nothing stops.
        rig.state.setTopicSettings(spaceID: rig.workID, enabled: true, claudeFolder: "~/claude-work",
                                   connectors: "https://mcp.example.com/*")
        try await Task.sleep(for: .milliseconds(300))
        #expect(rig.manager.topicPrograms(of: id) == pids)

        // Another account: both end (the plugin hears the exit) and the slots are free again...
        rig.state.setTopicSettings(spaceID: rig.workID, enabled: true, claudeFolder: "~/claude-other",
                                   connectors: "https://mcp.example.com/*")
        #expect(try await finished(rig, a).error == nil)
        #expect(try await finished(rig, b).error == nil)
        try await waitUntil("the topic programs to be gone") { rig.manager.topicPrograms(of: id).isEmpty }
        // ...and the next start runs under the new account.
        let again = environment(try await finished(rig, try await start(rig, "env", topic: rig.alpha)).text)
        #expect(again.env["CLAUDE_CONFIG_DIR"] == home + "/claude-other")
    }

    @Test func topicsOffStopsTopicPrograms() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let a = try await start(rig, "echo", topic: rig.alpha)
        let own = try await start(rig, "echo", topic: nil)
        try await waitUntil("the programs to run", limit: .seconds(10)) {
            rig.manager.topicPrograms(of: id).count == 1 && rig.manager.programPID(of: id) != nil
        }
        rig.state.setTopicSettings(spaceID: rig.workID, enabled: false, claudeFolder: "~/claude-work", connectors: "")
        #expect(try await finished(rig, a).exited)
        try await waitUntil("the topic program to be gone") { rig.manager.topicPrograms(of: id).isEmpty }
        // The plugin's own program is not a topic's: it keeps running.
        #expect(rig.manager.programPID(of: id) != nil)
        #expect(await read(rig, own).exited == false)
    }

    @Test func closingATopicStopsItsProgram() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let a = try await start(rig, "echo", topic: rig.alpha)
        let b = try await start(rig, "echo", topic: rig.beta)
        try await waitUntil("both topic programs to run", limit: .seconds(10)) { rig.manager.topicPrograms(of: id).count == 2 }
        await rig.state.closeTopic(rig.alpha)?.value
        #expect(try await finished(rig, a).exited)
        try await waitUntil("alpha's program to be gone") { rig.manager.topicPrograms(of: id)[rig.alpha] == nil }
        #expect(rig.manager.topicPrograms(of: id)[rig.beta] != nil)
        #expect(await read(rig, b).exited == false)
        // A closed topic is no topic: a new start is refused.
        #expect(try await finished(rig, try await start(rig, "echo", topic: rig.alpha)).error == "not a topic")
    }

    // MARK: - The topic plugin hears when the owner leaves and comes back (plan 3, Task 2)

    /// A clock the app's closures read, and what `sendTopicEvent` was given.
    @MainActor final class EventLog {
        var now = TopicProgramTests.clock
        var events: [(kind: TopicEventKind, topic: UUID, lastLook: Date?, terminal: SingularityCore.TopicTerminalNote?)] = []
        func at(_ seconds: TimeInterval) -> Date { TopicProgramTests.clock.addingTimeInterval(seconds) }
        func move(to seconds: TimeInterval) { now = at(seconds) }
    }

    private func recordEvents(_ rig: Rig) -> EventLog {
        let log = EventLog()
        rig.state.threads.now = { log.now }
        rig.state.secondsSinceInput = { 1 }
        rig.state.inbox.appIsActive = { true }
        rig.manager.topicEventSink = { kind, topic, look, terminal in log.events.append((kind, topic, look, terminal)) }
        return log
    }

    /// The leave note due for a topic: one `left` for it, after the note, with the look before the
    /// visit that just ended.
    @Test func leaveSendsLeftEvent() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let log = recordEvents(rig)
        #expect(rig.state.enterTopic(rig.alpha, in: nil) == .entered)
        log.move(to: 10)
        rig.state.enterTopic(rig.beta, in: nil)          // alpha left at +10
        log.move(to: 20)
        rig.state.enterTopic(rig.alpha, in: nil)
        log.move(to: 30)
        rig.state.enterTopic(rig.beta, in: nil)          // alpha left again at +30
        rig.state.writeLeaveNotes([rig.alpha], synchronously: false)
        await rig.state.leaveWrite?.value
        #expect(log.events.count == 1)
        #expect(log.events.first?.kind == .left)
        #expect(log.events.first?.topic == rig.alpha)
        #expect(log.events.first?.lastLook == log.at(10))
        // The app's own note was written first.
        let text = try String(contentsOf: rig.appRoot.appending(path: "threads/alpha.md"), encoding: .utf8)
        #expect(text.lowercased().contains("left off"))
        // A thread that is not a topic sends nothing.
        rig.state.writeLeaveNotes([rig.plain], synchronously: false)
        await rig.state.leaveWrite?.value
        #expect(log.events.count == 1)
    }

    /// Final review #3: quit (the only synchronous leave, `threadsWillQuit`) writes the app's own
    /// note but sends no `left`: a quiet turn started then would be killed with the app.
    @Test func quitSendsNoLeftEvent() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let log = recordEvents(rig)
        #expect(rig.state.enterTopic(rig.alpha, in: nil) == .entered)
        log.move(to: 10)
        rig.state.enterTopic(rig.beta, in: nil)          // alpha left at +10
        let note = rig.appRoot.appending(path: "threads/alpha.md")
        let before = try String(contentsOf: note, encoding: .utf8)
        // `threadsWillQuit`'s write, called directly (the leave machine's dwell isn't driven here).
        rig.state.writeLeaveNotes([rig.alpha], synchronously: true)
        // Written before the call returned: no await.
        let text = try String(contentsOf: note, encoding: .utf8)
        #expect(text != before)
        #expect(text.lowercased().contains("left off"))
        #expect(log.events.isEmpty)
    }

    /// Entering sends `entered` only after the topic was shown 5 s, never for topics stepped
    /// through, and not again within 10 minutes.
    @Test func enterSendsEnteredAfterDwell() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let log = recordEvents(rig)
        rig.state.enterTopic(rig.alpha, in: nil)
        log.move(to: 1)
        rig.state.enterTopic(rig.beta, in: nil)
        log.move(to: 2)
        rig.state.enterTopic(rig.alpha, in: nil)
        log.move(to: 4)
        rig.state.threadLeaveTick()
        #expect(log.events.isEmpty)
        log.move(to: 7)
        rig.state.threadLeaveTick()
        #expect(log.events.count == 1)
        #expect(log.events.first?.kind == .entered)
        #expect(log.events.first?.topic == rig.alpha)
        #expect(log.events.first?.lastLook == log.at(1))
        log.move(to: 60)
        rig.state.checkTopicRefresh()
        #expect(log.events.count == 1)
        // Alpha stays shown and is never left: no second event, also past the 10 minutes.
        log.move(to: 700)
        rig.state.threadLeaveTick()
        #expect(log.events.count == 1)
        // Beta was never shown 5 s: nothing for it.
        #expect(!log.events.contains { $0.topic == rig.beta })
    }

    /// Nothing with the Space's switch off, in a read-only Space, or with no plugin running.
    @Test func noEventWhenOffReadOnlyOrNoPlugin() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let log = recordEvents(rig)
        rig.state.setTopicAgentBetweenMessages(false, spaceID: rig.workID)
        rig.state.enterTopic(rig.alpha, in: nil)
        log.move(to: 6)
        rig.state.threadLeaveTick()
        rig.state.writeLeaveNotes([rig.alpha], synchronously: false)
        await rig.state.leaveWrite?.value
        #expect(log.events.isEmpty)

        rig.state.setTopicAgentBetweenMessages(true, spaceID: rig.workID)
        rig.state.mutateSpace(rig.workID) { $0.agentPolicy = .readOnly }
        rig.state.threadLeaveTick()
        rig.state.writeLeaveNotes([rig.alpha], synchronously: false)
        await rig.state.leaveWrite?.value
        #expect(log.events.isEmpty)

        // Allowed again: the refresh refused before used none of its spacing.
        rig.state.mutateSpace(rig.workID) { $0.agentPolicy = .ask }
        rig.state.threadLeaveTick()
        #expect(log.events.count == 1)

        rig.manager.terminateAll()
        log.move(to: 700)
        rig.state.enterTopic(rig.beta, in: nil)
        log.move(to: 710)
        rig.state.threadLeaveTick()
        rig.state.writeLeaveNotes([rig.alpha], synchronously: false)
        await rig.state.leaveWrite?.value
        #expect(log.events.count == 1)
    }

    /// Another app (or idleness) ends the visit; coming back to the app is a new visit: 5 s, then one
    /// `entered` once the spacing allows. Leaving the app within the first 5 s sends nothing.
    @Test func returningToTheAppCountsAsComingBack() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let log = recordEvents(rig)
        rig.state.enterTopic(rig.alpha, in: nil)
        log.move(to: 2)
        rig.state.inbox.appIsActive = { false }
        rig.state.threadAppBecameInactive()           // within the first 5 s
        log.move(to: 10)
        rig.state.threadLeaveTick()
        #expect(log.events.isEmpty)

        // Back after a while: a new visit, its event after 5 s.
        log.move(to: 700)
        rig.state.inbox.appIsActive = { true }
        rig.state.feedThreadLeaves()                  // the app became active
        log.move(to: 702)
        rig.state.threadLeaveTick()
        #expect(log.events.isEmpty)
        log.move(to: 705)
        rig.state.threadLeaveTick()
        #expect(log.events.count == 1)
        #expect(log.events.first?.kind == .entered)
        #expect(log.events.first?.topic == rig.alpha)
        #expect(log.events.first?.lastLook == log.at(2))

        // Away past the spacing and back: one more.
        rig.state.inbox.appIsActive = { false }
        rig.state.threadAppBecameInactive()
        log.move(to: 1400)
        rig.state.threadLeaveTick()
        #expect(log.events.count == 1)
        rig.state.inbox.appIsActive = { true }
        rig.state.feedThreadLeaves()
        log.move(to: 1405)
        rig.state.threadLeaveTick()
        #expect(log.events.count == 2)
        #expect(log.events.last?.kind == .entered)
    }

    /// The real host hands the event to `singularity.topic.onEvent` as `{ topicID, kind, lastLook }`.
    @Test func topicEventReachesTheHost() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        rig.manager.sendTopicEvent(.entered, topic: rig.alpha, lastLook: Self.clock)
        rig.manager.sendTopicEvent(.left, topic: rig.beta, lastLook: nil)
        let tab = "11111111-1111-1111-1111-111111111111"
        rig.manager.sendTopicEvent(.terminal, topic: rig.alpha, lastLook: nil,
                                   terminal: SingularityCore.TopicTerminalNote(tabID: tab, state: .done))
        var heard: [JSONValue] = []
        let deadline = ContinuousClock.now + .seconds(10)
        while heard.count < 3, ContinuousClock.now < deadline {
            if case .array(let list)? = await rig.manager.sendFromPanel(pluginID: id, payload: .object(["events": .bool(true)])) {
                heard = list
            }
            if heard.count < 3 { try await Task.sleep(for: .milliseconds(50)) }
        }
        try #require(heard.count == 3)
        #expect(heard[0] == .object(["topicID": .string(rig.alpha.uuidString.lowercased()), "kind": .string("entered"),
                                     "lastLook": .string("2027-01-15T08:00:00Z")]))
        #expect(heard[1] == .object(["topicID": .string(rig.beta.uuidString.lowercased()), "kind": .string("left"),
                                     "lastLook": .null]))
        #expect(heard[2] == .object(["topicID": .string(rig.alpha.uuidString.lowercased()), "kind": .string("terminal"),
                                     "lastLook": .null,
                                     "terminal": .object(["tabID": .string(tab), "state": .string("done")])]))
    }

    @Test func topicPIDOverrideStandsInForPrograms() {
        MainRunLoopGuard.start
        let manager = PluginManager(paths: Paths(root: TestAppState.makeRoot()), runtime: bunPath, host: hostScript,
                                    programs: .live(environment: ["SINGULARITY_HOME": "/x"], loginPath: { "/usr/bin:/bin" }))
        let topic = UUID()
        manager.topicProgramPIDOverride = [id: [topic: 4242]]
        #expect(manager.programPID(of: id, topic: topic) == 4242)
        #expect(manager.programPID(of: id, topic: UUID()) == nil)
        #expect(manager.topicPrograms(of: id) == [topic: 4242])
        #expect(manager.programPID(of: id) == nil)
    }
}
}
