import Darwin
import Foundation
import MCP
import Testing
@testable import Singularity
import SingularityCore

private let repoRoot = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let bunPath = repoRoot.appending(path: "Vendor/bun/bun")
private let hostScript = repoRoot.appending(path: "Resources/plugin-host/host.ts")
private let hasBun = FileManager.default.isExecutableFile(atPath: bunPath.path)
private let doorClient = repoRoot.appending(path: "Tests/SingularityAppTests/Fixtures/door-client.sh")

/// A plugins folder with "topicdoor" (panel title "Topic Door"; `browser`, `terminals`, `topics`,
/// the program `door` = `door-client.sh`). Its background runs one program per key ("own" for the
/// plugin's own program, else a topic's id, which it passes as the program's topic) and relays
/// lines: `{start, key}`, `{send, key}`, `{read: key}`, `{kill: key}`. So the test speaks MCP
/// through the real launcher, started by the real `PluginProcess` as a topic's program.
private struct TopicDoorWorkspace {
    static let id = "topicdoor"
    static let title = "Topic Door"
    let root: URL
    let program: URL
    var paths: Paths { Paths(root: root) }
    var plugin: URL { paths.pluginsDirectory.appending(path: Self.id, directoryHint: .isDirectory) }

    init() throws {
        let fm = FileManager.default
        root = URL(filePath: "/private/tmp/sg-td-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        program = root.appending(path: "door-client")
        let plugin = Paths(root: root).pluginsDirectory.appending(path: Self.id, directoryHint: .isDirectory)
        try fm.createDirectory(at: plugin, withIntermediateDirectories: true)
        func write(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: plugin.appending(path: path)) }
        try write("plugin.json", """
            {"id": "\(Self.id)", "name": "Topic Door Fixture", "version": "1.0.0", "description": "A test plugin.",
             "author": "Tests", "background": "background.ts",
             "panel": {"page": "panel.html", "title": "\(Self.title)"},
             "permissions": {"programs": ["door"], "browser": true, "terminals": true, "topics": true}}
            """)
        try write("panel.html", "<!doctype html><html><head><title>x</title></head><body></body></html>")
        try write("background.ts", """
            import { singularity } from "singularity";
            type Run = { program: any; buffer: string; lines: string[]; exit: unknown; error: string | null };
            const runs = new Map<string, Run>();
            singularity.onPageMessage(async ({ payload }) => {
              const p = payload as any;
              if (p && Array.isArray(p.start) && typeof p.key === "string") {
                const run: Run = { program: null, buffer: "", lines: [], exit: null, error: null };
                runs.set(p.key, run);
                const options: any = {};
                if (p.key !== "own") options.topic = p.key;
                const started = singularity.spawn("door", p.start, options);
                run.program = started;
                started.on("error", (e: Error) => { run.error = e.message; });
                started.on("exit", (code: number | null, signal: string | null) => { run.exit = { code, signal }; });
                started.stdout.on("data", (chunk: Buffer) => {
                  run.buffer += chunk.toString();
                  let i: number;
                  while ((i = run.buffer.indexOf("\\n")) >= 0) { run.lines.push(run.buffer.slice(0, i)); run.buffer = run.buffer.slice(i + 1); }
                });
                return { started: true };
              }
              const run = p && typeof p.key === "string" ? runs.get(p.key) : undefined;
              if (!run) return null;
              if (typeof p.send === "string") { run.program.stdin.write(p.send + "\\n"); return { sent: true }; }
              if (p.kill) { run.program.kill("SIGKILL"); return { killed: true }; }
              if (p.read) return { lines: run.lines.splice(0), error: run.error, exit: run.exit };
              return null;
            });
            """)
        try fm.copyItem(at: doorClient, to: program)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
    }

    private struct NotReady: Error, CustomStringConvertible { let description: String }

    /// Approved as it is now, switched on in `spaces` (with Terminals in `terminalSpaces`).
    func approve(spaces: Set<UUID>, terminalSpaces: Set<UUID>) throws {
        let scan = PluginScan.scan(folder: plugin)
        guard let manifest = scan.validManifest, let snapshot = scan.snapshot else {
            throw NotReady(description: "the fixture plugin doesn't scan: \(scan.manifest)")
        }
        var approval = PluginApproval(fingerprint: snapshot.fingerprint, permissions: manifest.permissions,
                                      commandPaths: ["door": program.path], enabledSpaces: spaces,
                                      developmentMode: false, approvedAt: Date(), fileHashes: snapshot.fileHashes)
        approval.terminalSpaces = terminalSpaces
        try PluginStateStore(file: paths.pluginStateFile).save([Self.id: approval])
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

/// One of the fixture's programs, reached through its background's relay.
@MainActor
private final class KeyedSession: MCPSession {
    let manager: PluginManager
    let key: String
    var received: [[String: Any]] = []
    var nextID = 0
    init(manager: PluginManager, key: String) { self.manager = manager; self.key = key }

    func send(_ line: String) async throws {
        let reply = await manager.sendFromPanel(pluginID: TopicDoorWorkspace.id,
                                                payload: .object(["send": .string(line), "key": .string(key)]))
        guard reply == .object(["sent": .bool(true)]) else { throw SessionError(description: "relay refused: \(String(describing: reply))") }
    }

    func take() async throws -> [String] {
        guard case .object(let fields)? = await manager.sendFromPanel(pluginID: TopicDoorWorkspace.id,
                                                                      payload: .object(["read": .bool(true), "key": .string(key)])) else {
            throw SessionError(description: "the plugin didn't answer")
        }
        if case .string(let error)? = fields["error"] { throw SessionError(description: "the program failed: \(error)") }
        if let exit = fields["exit"], exit != .null { throw SessionError(description: "the program ended: \(exit)") }
        guard case .array(let lines)? = fields["lines"] else { return [] }
        return lines.compactMap { if case .string(let line) = $0 { return line } else { return nil } }
    }
}

extension AppTests {
/// A topic agent's connection through the door (plan 2, Task 3): the launcher started by a topic's
/// program is that topic's caller, sees exactly its topic's Space while the topic is open there and
/// the Space has Topics on, whatever the Assistant's switches say; the plugin's own program is the
/// Assistant's caller as before. Never `claude`: `door-client.sh` runs the built `singularity-mcp`.
@MainActor
@Suite(.serialized, .enabled(if: hasBun, "Vendor/bun/bun is missing (run scripts/fetch-bun.sh)"))
struct TopicDoorTests {
    static let clock = Date(timeIntervalSince1970: 1_800_000_000)
    private let id = TopicDoorWorkspace.id

    @MainActor fileprivate struct Rig {
        let ws: TopicDoorWorkspace
        let appRoot: URL
        let manager: PluginManager
        let state: AppState
        let launcher: URL
        /// Work: Topics on, NOT switched on for the plugin (Terminals on). Other: Topics off, switched on.
        let workID: UUID
        let otherID: UUID
        /// Topics on Work's folders Alpha and Beta.
        let alpha: UUID
        let beta: UUID

        func caller(_ topic: UUID?) -> AgentCaller {
            .plugin(id: TopicDoorWorkspace.id, title: TopicDoorWorkspace.title, topic: topic)
        }

        /// Starts the program for `key` ("own" or a topic id) as the launcher's parent; its pid.
        func start(_ key: String) async throws -> pid_t {
            let socket = state.paths.mcpSocket.path
            let reply = await manager.sendFromPanel(pluginID: TopicDoorWorkspace.id, payload: .object([
                "start": .array(["child", launcher.path, socket].map { .string($0) }), "key": .string(key),
            ]))
            #expect(reply == .object(["started": .bool(true)]))
            let topic = UUID(uuidString: key)
            try await waitUntil("the program for \(key) to run", limit: .seconds(10)) {
                manager.programPID(of: TopicDoorWorkspace.id, topic: topic) != nil
            }
            return try #require(manager.programPID(of: TopicDoorWorkspace.id, topic: topic))
        }

        /// A started, initialized session for `key`.
        func session(_ key: String) async throws -> KeyedSession {
            _ = try await start(key)
            let session = KeyedSession(manager: manager, key: key)
            try await session.initialize(as: "claude-code")
            return session
        }

        func kill(_ key: String) async throws {
            _ = await manager.sendFromPanel(pluginID: TopicDoorWorkspace.id, payload: .object(["kill": .bool(true), "key": .string(key)]))
            let topic = UUID(uuidString: key)
            try await waitUntil("the program for \(key) to end") { manager.programPID(of: TopicDoorWorkspace.id, topic: topic) == nil }
        }

        var callers: [AgentCaller] { state.mcp?.connectedCallers ?? [] }

        func logCount(_ slug: String) -> Int {
            AgentLogStore(file: state.paths.agentLogFile(slug)).loadRecent().count
        }
    }

    /// The launcher, built next to this test bundle (as in `PluginDoorTests`).
    private static func launcher() throws -> URL {
        var folders = Bundle.allBundles.filter { $0.bundlePath.hasSuffix(".xctest") }
            .map { $0.bundleURL.deletingLastPathComponent() }
        folders.append(repoRoot.appending(path: ".build/debug"))
        for folder in folders {
            let url = folder.appending(path: "singularity-mcp")
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        Issue.record("singularity-mcp is not built. Build it with `source scripts/env.sh && swift build --product singularity-mcp`, then run these tests again.")
        throw CancellationError()
    }

    private func makeRig() async throws -> Rig {
        MainRunLoopGuard.start
        let launcher = try Self.launcher()
        let ws = try TopicDoorWorkspace()
        let appRoot = TestAppState.makeRoot()
        let fm = FileManager.default

        let store = SpaceStore(paths: Paths(root: appRoot))
        var work = Space(name: "Work", slug: "work", colorHex: "#5E81F4", workingDirectory: "~")
        work.topicsEnabled = true
        let alpha = Folder(name: "Alpha")
        let beta = Folder(name: "Beta")
        work.folders = [alpha, beta]
        work.append(.web(URL(string: "about:blank")!, title: "w1"))
        try store.save(work)
        let elsewhere = Folder(name: "Elsewhere")
        var other = Space(name: "Other", slug: "other", colorHex: "#E5534B", workingDirectory: "~")
        other.folders = [elsewhere]
        other.append(.web(URL(string: "about:blank")!, title: "o1"))
        try store.save(other)
        try store.save(AppStateFile(spaceOrder: [work.id, other.id], selectedSpaceID: work.id))
        try ws.approve(spaces: [other.id], terminalSpaces: [work.id, other.id])

        let threads = appRoot.appending(path: "threads", directoryHint: .isDirectory)
        try fm.createDirectory(at: threads, withIntermediateDirectories: true)
        func topic(_ name: String, folder: Folder) throws -> UUID {
            let id = UUID()
            let fields: [ThreadKey: String] = [.id: id.uuidString, .status: "open", .topic: "true", .space: work.name,
                                               .spaceID: work.id.uuidString, .folder: folder.name,
                                               .folderID: folder.id.uuidString,
                                               .moved: OverviewModel.stamp(Self.clock), .created: OverviewModel.stamp(Self.clock)]
            let text = try #require(ThreadFile.apply(ThreadPatch(set: fields), to: ""))
            try Data((text + "\n# \(name)\n").utf8).write(to: threads.appending(path: "\(name).md"))
            return id
        }
        let alphaTopic = try topic("alpha", folder: alpha)
        let betaTopic = try topic("beta", folder: beta)

        // Programs allowed: a plain environment (no SINGULARITY_HOME), as the real app has it.
        let manager = PluginManager(paths: ws.paths, runtime: bunPath, host: hostScript,
                                    programs: .live(environment: [:], loginPath: { "/usr/bin:/bin" }))
        let state = TestAppState.make(root: appRoot, plugins: manager)
        state.closeWelcome()
        state.terminalHandleOverride = { _ in nil }
        state.threads.now = { Self.clock }
        state.askToCloseTerminals = { _, _ in Issue.record("asked unexpectedly"); return false }
        await state.threads.rescan()
        #expect(state.threads.threads.count == 2)
        manager.start()
        try await waitUntil("the plugin to run", limit: .seconds(20)) { manager.plugin(TopicDoorWorkspace.id)?.runState == .running }
        return Rig(ws: ws, appRoot: appRoot, manager: manager, state: state, launcher: launcher,
                   workID: work.id, otherID: other.id, alpha: alphaTopic, beta: betaTopic)
    }

    private func finish(_ rig: Rig) {
        rig.manager.terminateAll()
        TestAppState.shutDown(rig.state)
        try? FileManager.default.removeItem(at: rig.appRoot)
        rig.ws.remove()
    }

    private let unknownOther = "Unknown tool other.list_tabs. Call list_spaces to see what is available."

    // MARK: - Tests

    @Test(.timeLimit(.minutes(1))) func topicProgramChildIsTopicCaller() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        _ = try await rig.session(rig.alpha.uuidString)
        #expect(rig.callers == [rig.caller(rig.alpha)])
        #expect(rig.caller(rig.alpha).topicID == rig.alpha)
        #expect(rig.caller(rig.alpha).pluginID == id)
        // The plugin's own program, alongside: the Assistant's caller, with no topic.
        _ = try await rig.session("own")
        #expect(Set(rig.callers.map(\.topicID)) == [rig.alpha, nil])
        #expect(rig.callers.contains(rig.caller(nil)))
        #expect(rig.caller(nil) == .plugin(id: id, title: TopicDoorWorkspace.title))
    }

    @Test(.timeLimit(.minutes(1))) func topicCallerSeesOnlyItsSpace() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let session = try await rig.session(rig.alpha.uuidString)
        let names = try await session.toolNames()
        #expect(names.contains("work.list_tabs"), "got \(names)")
        #expect(!names.contains { $0.hasPrefix("other.") }, "got \(names)")
        // No terminal tools in this task, though Work's Terminals switch is on for the plugin.
        #expect(!names.contains(AgentToolName.terminals) && !names.contains("work.read_terminal"), "got \(names)")

        let spaces = try await session.call(AgentToolName.listSpaces)
        #expect(!spaces.isError && spaces.text.contains("\"slug\" : \"work\""), "got \(spaces.text)")
        #expect(!spaces.text.contains("\"other\""), "got \(spaces.text)")

        let tabs = try await session.call("work.list_tabs")
        #expect(!tabs.isError, "got \(tabs.text)")
        let logged = rig.logCount("other")
        let refused = try await session.call("other.list_tabs")
        #expect(refused.isError && refused.text == unknownOther, "got \(refused)")
        let terminal = try await session.call("work.read_terminal")
        #expect(terminal.isError && terminal.text == "Unknown tool work.read_terminal. Call list_spaces to see what is available.")
        #expect(rig.logCount("other") == logged)
    }

    @Test(.timeLimit(.minutes(1))) func topicCallerIgnoresAssistantSwitches() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let session = try await rig.session(rig.alpha.uuidString)
        // The Assistant's switches the other way round: Work on, Other off. The topic still sees Work only.
        rig.manager.setEnabled(id, space: rig.workID, true)
        rig.manager.setEnabled(id, space: rig.otherID, false)
        let switched = try await session.toolNames()
        #expect(switched.filter { $0 != AgentToolName.listSpaces }.allSatisfy { $0.hasPrefix("work.") }, "got \(switched)")
        // Work's Terminals switch now counts for the Assistant: still no terminal tool for a topic.
        #expect(!switched.contains(AgentToolName.terminals) && !switched.contains("work.read_terminal"), "got \(switched)")
        let terminal = try await session.call("work.read_terminal")
        #expect(terminal.isError && terminal.text == "Unknown tool work.read_terminal. Call list_spaces to see what is available.",
                "got \(terminal)")
        rig.manager.setEnabled(id, space: rig.workID, false)
        rig.manager.setEnabled(id, space: rig.otherID, true)
        let names = try await session.toolNames()
        #expect(names.contains("work.list_tabs") && !names.contains("other.list_tabs"), "got \(names)")
        // Agents switched on for Other (the outside agents' switch) changes nothing for it either.
        rig.state.setAgentsEnabled(true, spaceID: rig.otherID)
        let refused = try await session.call("other.list_tabs")
        #expect(refused.isError && refused.text == unknownOther, "got \(refused)")
    }

    @Test(.timeLimit(.minutes(1))) func closedTopicClosesConnection() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let alphaPID = try await rig.start(rig.alpha.uuidString)
        _ = try await rig.session(rig.beta.uuidString)
        try await waitUntil("both connections") { Set(rig.callers) == [rig.caller(rig.alpha), rig.caller(rig.beta)] }

        await rig.state.closeTopic(rig.alpha)?.value
        // A closed topic is no topic: its caller gets nothing at once, whatever its program does.
        let toolbox = AgentToolbox(state: rig.state)
        #expect(toolbox.listTools(for: rig.caller(rig.alpha), program: alphaPID).map(\.name) == [AgentToolName.listSpaces])
        let result = await toolbox.call("work.list_tabs", arguments: [:], client: "x", caller: rig.caller(rig.alpha), program: alphaPID)
        #expect(result.isError == true)
        // Its program stops and its connection closes; Beta's stays.
        try await waitUntil("alpha's connection to close") { !rig.callers.contains(rig.caller(rig.alpha)) }
        #expect(rig.callers == [rig.caller(rig.beta)])
    }

    @Test(.timeLimit(.minutes(1))) func spaceTopicsOffClosesConnection() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        _ = try await rig.session(rig.alpha.uuidString)
        let own = try await rig.session("own")
        try await waitUntil("both connections") { rig.callers.count == 2 }
        rig.state.setTopicSettings(spaceID: rig.workID, enabled: false, claudeFolder: "", connectors: "")
        try await waitUntil("the topic's connection to close") { !rig.callers.contains(rig.caller(rig.alpha)) }
        // The plugin's own connection is not a topic's: it stays and still sees Other.
        #expect(rig.callers == [rig.caller(nil)])
        #expect(try await own.toolNames().contains("other.list_tabs"))
    }

    @Test(.timeLimit(.minutes(1))) func assistantCallerUnchanged() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let own = try await rig.session("own")
        let names = try await own.toolNames()
        #expect(names.contains("other.list_tabs") && !names.contains("work.list_tabs"), "got \(names)")
        #expect(names.contains(AgentToolName.terminals))
        let refused = try await own.call("work.list_tabs")
        #expect(refused.isError && refused.text == "Unknown tool work.list_tabs. Call list_spaces to see what is available.")
        let spaces = try await own.call(AgentToolName.listSpaces)
        #expect(spaces.text.contains("\"slug\" : \"other\"") && !spaces.text.contains("\"work\""), "got \(spaces.text)")
    }

    /// R-14: a connection ends with its own program only.
    @Test(.timeLimit(.minutes(1))) func endingOneProgramClosesOnlyItsConnections() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        _ = try await rig.session(rig.alpha.uuidString)
        let beta = try await rig.session(rig.beta.uuidString)
        _ = try await rig.session("own")
        try await waitUntil("three connections") { rig.callers.count == 3 }

        try await rig.kill(rig.alpha.uuidString)
        try await waitUntil("alpha's connection to close") { !rig.callers.contains(rig.caller(rig.alpha)) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(Set(rig.callers) == [rig.caller(rig.beta), rig.caller(nil)])

        try await rig.kill("own")
        try await waitUntil("the own connection to close") { !rig.callers.contains(rig.caller(nil)) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(rig.callers == [rig.caller(rig.beta)])
        #expect(try await beta.toolNames().contains("work.list_tabs"))
    }

    @Test(.timeLimit(.minutes(1))) func deletedSpaceStopsTopicProgramsAndClosesConnections() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        _ = try await rig.session(rig.alpha.uuidString)
        _ = try await rig.session("own")
        try await waitUntil("both connections") { rig.callers.count == 2 }
        rig.state.deleteSpace(rig.workID)
        try await waitUntil("the topic programs to stop") { rig.manager.topicPrograms(of: id).isEmpty }
        try await waitUntil("the topic's connection to close") { !rig.callers.contains(rig.caller(rig.alpha)) }
        #expect(rig.callers == [rig.caller(nil)])
    }
}
}
