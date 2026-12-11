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
        /// Work's tabs: in Alpha, in Alpha's subfolder Inner, in Beta, and a classic one (no folder).
        let alphaTab: UUID
        let innerTab: UUID
        let betaTab: UUID
        let classicTab: UUID
        /// Alpha's folder.
        let alphaFolder: UUID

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
        let inner = Folder(name: "Inner", parentID: alpha.id)
        let beta = Folder(name: "Beta")
        work.folders = [alpha, inner, beta]
        let blank = URL(string: "about:blank")!
        let classicTab = BrowserTab(kind: .web(url: blank), title: "w1")
        let alphaTab = BrowserTab(kind: .web(url: blank), title: "a1", folderID: alpha.id)
        let innerTab = BrowserTab(kind: .web(url: blank), title: "i1", folderID: inner.id)
        let betaTab = BrowserTab(kind: .web(url: blank), title: "secret-beta-title", folderID: beta.id)
        for tab in [classicTab, alphaTab, innerTab, betaTab] { work.append(tab) }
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
                   workID: work.id, otherID: other.id, alpha: alphaTopic, beta: betaTopic,
                   alphaTab: alphaTab.id, innerTab: innerTab.id, betaTab: betaTab.id, classicTab: classicTab.id,
                   alphaFolder: alpha.id)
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
        // The plugin's own (untagged) program, alongside: a plugin with `topics` has no own caller
        // (it is Today's `claude`, which has no door): an outside agent.
        _ = try await rig.session("own")
        #expect(Set(rig.callers.map(\.topicID)) == [rig.alpha, nil])
        #expect(rig.callers.contains(.outside))
        #expect(!rig.callers.contains(rig.caller(nil)))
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
        // Its own topic_* tools (Task 5) besides Work's: nothing of Other's.
        #expect(switched.filter { $0 != AgentToolName.listSpaces && !AgentToolName.topicTools.contains($0) }
                    .allSatisfy { $0.hasPrefix("work.") }, "got \(switched)")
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
        let logged = rig.logCount("work")
        let result = await toolbox.call("work.list_tabs", arguments: [:], client: "x", caller: rig.caller(rig.alpha), program: alphaPID)
        #expect(result.isError == true)
        #expect(Self.text(result) == "Unknown tool work.list_tabs. Call list_spaces to see what is available.", "got \(Self.text(result))")
        #expect(rig.logCount("work") == logged)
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
        // The plugin's own program's connection is an outside agent's, not a topic's: it stays.
        #expect(rig.callers == [.outside])
        #expect(try await own.toolNames() == [AgentToolName.listSpaces])
    }

    /// I-3: the no-door rule is the app's. The untagged program of a plugin with `topics` (Today's
    /// `claude`) is never the plugin's own browser caller, though the plugin is approved with
    /// `browser` and switched on for Other (with Terminals): what it starts is an outside agent,
    /// which sees only Spaces with "agents" on, under their policy.
    @Test(.timeLimit(.minutes(1))) func topicsPluginOwnProgramIsAnOutsideAgent() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let own = try await rig.session("own")
        #expect(rig.callers == [.outside])
        let names = try await own.toolNames()
        #expect(names == [AgentToolName.listSpaces], "got \(names)")
        // The outside agents' answer for a Space with "agents" off, not a plugin's "Unknown tool".
        let refused = try await own.call("other.list_tabs")
        #expect(refused.isError && refused.text == "Agents are not allowed in the “Other” Space.", "got \(refused)")
        // Only the outside agents' switch opens a Space to it.
        rig.state.setAgentsEnabled(true, spaceID: rig.otherID)
        let opened = try await own.toolNames()
        #expect(opened.contains("other.list_tabs") && !opened.contains(AgentToolName.terminals), "got \(opened)")
    }

    /// R-14: a connection ends with its own program only.
    @Test(.timeLimit(.minutes(1))) func endingOneProgramClosesOnlyItsConnections() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        _ = try await rig.session(rig.alpha.uuidString)
        let beta = try await rig.session(rig.beta.uuidString)
        try await waitUntil("two connections") { rig.callers.count == 2 }

        try await rig.kill(rig.alpha.uuidString)
        try await waitUntil("alpha's connection to close") { !rig.callers.contains(rig.caller(rig.alpha)) }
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
        #expect(rig.callers == [.outside])
    }

    // MARK: - The topic's tabs (Task 4)

    static func text(_ result: CallTool.Result) -> String {
        result.content.compactMap { if case .text(let text, _, _) = $0 { return text } else { return nil } }.joined(separator: "\n")
    }

    private static let notInTopic = "That tab is not in this topic."

    /// Calls a Work tool straight through the toolbox as Alpha's caller.
    @MainActor private struct AlphaCalls {
        let rig: Rig
        let program: pid_t
        let toolbox: AgentToolbox
        func call(_ tool: String, _ arguments: [String: Value] = [:]) async -> CallTool.Result {
            await toolbox.call("work." + tool, arguments: arguments, client: "claude-code", caller: rig.caller(rig.alpha), program: program)
        }
    }

    private func alphaCalls(_ rig: Rig) async throws -> AlphaCalls {
        let program = try await rig.start(rig.alpha.uuidString)
        return AlphaCalls(rig: rig, program: program, toolbox: AgentToolbox(state: rig.state))
    }

    private func id(_ tab: UUID) -> Value { .string(tab.uuidString.lowercased()) }

    @Test(.timeLimit(.minutes(1))) func topicCallerCannotReachOtherTabs() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let alpha = try await alphaCalls(rig)
        rig.state.approvals.presenter = { _ in Issue.record("asked unexpectedly"); return .denied }
        let before = AgentLogStore(file: rig.state.paths.agentLogFile("work")).loadRecent().count
        // Classic, another topic's, and a tab that doesn't exist: the same plain answer, for every tab tool.
        for tab in [rig.classicTab, rig.betaTab, UUID()] {
            let calls: [(String, [String: Value])] = [
                ("read_page", ["tab_id": id(tab)]), ("find", ["tab_id": id(tab), "query": "x"]),
                ("screenshot", ["tab_id": id(tab)]), ("close", ["tab_id": id(tab)]),
                ("navigate", ["tab_id": id(tab), "url": "https://example.com/"]),
                ("click", ["tab_id": id(tab), "ref": 1]), ("type", ["tab_id": id(tab), "ref": 1, "text": "x"]),
                ("press_key", ["tab_id": id(tab), "key": "Escape"]), ("hover", ["tab_id": id(tab), "ref": 1]),
                ("drag", ["tab_id": id(tab), "start_ref": 1, "end_ref": 2]), ("wait_for", ["tab_id": id(tab), "seconds": 1]),
                ("handle_dialog", ["tab_id": id(tab), "accept": true]), ("file_upload", ["tab_id": id(tab), "paths": []]),
                ("read_console", ["tab_id": id(tab)]), ("read_network", ["tab_id": id(tab)]),
            ]
            for (tool, arguments) in calls {
                let result = await alpha.call(tool, arguments)
                #expect(result.isError == true && Self.text(result) == Self.notInTopic, "\(tool): got \(Self.text(result))")
            }
        }
        // Nothing of the other tabs reached the log, and they are all still there.
        let entries = AgentLogStore(file: rig.state.paths.agentLogFile("work")).loadRecent().dropFirst(before)
        #expect(!entries.isEmpty)
        #expect(entries.allSatisfy { $0.result == Self.notInTopic && $0.tabID == nil }, "got \(entries.map(\.result))")
        #expect(rig.state.space(rig.workID)?.tabs.count == 4)
        #expect(rig.state.inbox.inbox.entries.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func listTabsShowsOnlyTopicTabs() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let alpha = try await alphaCalls(rig)
        let tabs = Self.text(await alpha.call("list_tabs"))
        #expect(tabs.contains(rig.alphaTab.uuidString.lowercased()) && tabs.contains(rig.innerTab.uuidString.lowercased()), "got \(tabs)")
        #expect(!tabs.contains(rig.betaTab.uuidString.lowercased()) && !tabs.contains(rig.classicTab.uuidString.lowercased()))
        #expect(!tabs.contains("secret-beta-title") && !tabs.contains("w1"))
        let spaces = Self.text(await alpha.toolbox.call(AgentToolName.listSpaces, arguments: [:], client: "x",
                                                        caller: rig.caller(rig.alpha), program: alpha.program))
        #expect(spaces.contains("\"tabs\" : 2"), "got \(spaces)")
        // Its own tabs are reachable (a read).
        let read = await alpha.call("wait_for", ["tab_id": id(rig.innerTab), "seconds": 0.25])
        #expect(read.isError != true, "got \(Self.text(read))")
    }

    @Test(.timeLimit(.minutes(1))) func openInTopicDoesNotAsk() async throws {
        let bench = try BenchServer.start()
        defer { bench.stop() }
        let rig = try await makeRig()
        defer { finish(rig) }
        #expect(rig.state.space(rig.workID)?.agentPolicy == .ask)
        let alpha = try await alphaCalls(rig)
        rig.state.approvals.presenter = { _ in Issue.record("asked unexpectedly"); return .denied }
        let opened = Self.text(await alpha.call("open", ["url": .string(bench.url("done.html").absoluteString)]))
        let newID = try #require(opened.firstMatch(of: /tab_id ([0-9a-f-]{36})/).map { UUID(uuidString: String($0.1))! }, "got \(opened)")
        // In the topic's folder (TopicScope.placeForNewTab), kept, not pinned, and the agent can see it.
        let tab = try #require(rig.state.space(rig.workID)?.tab(newID))
        let place = TopicScope.placeForNewTab(topicFolder: rig.alphaFolder)
        #expect(tab.folderID == place.folderID && tab.isPinned == place.isPinned && !tab.isOneOff && tab.openedByAgent)
        #expect(Self.text(await alpha.call("list_tabs")).contains(newID.uuidString.lowercased()))
        // Closing a topic tab doesn't ask either.
        let closed = await alpha.call("close", ["tab_id": id(newID)])
        #expect(closed.isError != true, "got \(Self.text(closed))")
        #expect(rig.state.space(rig.workID)?.tab(newID) == nil)
        #expect(rig.state.inbox.inbox.entries.isEmpty)
        // A read-only Space still refuses both.
        rig.state.mutateSpace(rig.workID) { $0.agentPolicy = .readOnly }
        let refused = await alpha.call("open", ["url": .string(bench.url("done.html").absoluteString)])
        #expect(refused.isError == true && Self.text(refused) == AgentApprovalRules.readOnlyReason, "got \(Self.text(refused))")
        let closeRefused = await alpha.call("close", ["tab_id": id(rig.alphaTab)])
        #expect(closeRefused.isError == true && Self.text(closeRefused) == AgentApprovalRules.readOnlyReason)
        #expect(rig.state.space(rig.workID)?.tabs.count == 4)
    }

    /// Starts a click on Alpha's first page and returns the call and its waiting inbox approval.
    private func clickWaitingForApproval(_ rig: Rig, _ alpha: AlphaCalls, bench: BenchServer)
        async throws -> (call: Task<CallTool.Result, Never>, entry: InboxEntry) {
        let opened = Self.text(await alpha.call("open", ["url": .string(bench.url("form.html").absoluteString)]))
        let tabID = try #require(opened.firstMatch(of: /tab_id ([0-9a-f-]{36})/).map { String($0.1) }, "got \(opened)")
        let page = Self.text(await alpha.call("read_page", ["tab_id": .string(tabID)]))
        let ref = try #require(page.firstMatch(of: /\[(\d+)\] (textbox|button|link)/).map { Int($0.1)! }, "got \(page)")
        let call = Task { await alpha.call("click", ["tab_id": .string(tabID), "ref": .int(ref)]) }
        try await waitUntil("the click's approval", limit: .seconds(10)) { !rig.state.inbox.approvals(forPlugin: TopicDoorWorkspace.id, topic: rig.alpha).isEmpty }
        let entry = try #require(rig.state.inbox.approvals(forPlugin: TopicDoorWorkspace.id, topic: rig.alpha).first)
        return (call, entry)
    }

    @Test(.timeLimit(.minutes(1))) func clickStillFollowsPolicy() async throws {
        let bench = try BenchServer.start()
        defer { bench.stop() }
        let rig = try await makeRig()
        defer { finish(rig) }
        let alpha = try await alphaCalls(rig)
        let (call, entry) = try await clickWaitingForApproval(rig, alpha, bench: bench)
        #expect(entry.spaceID == rig.workID)
        try await Task.sleep(for: .milliseconds(600)) // past the inbox's answer lock
        rig.state.inbox.decideApproval(entry.id, .denied)
        let result = await call.value
        #expect(result.isError == true && Self.text(result).contains("The user declined this action."), "got \(Self.text(result))")
    }

    /// The Assistant's Space switch going off denies the plugin's own waiting approvals there, not
    /// its topics' (they are governed by Topics and the topic being open).
    @Test(.timeLimit(.minutes(1))) func assistantSwitchOffKeepsTopicApprovals() async throws {
        let bench = try BenchServer.start()
        defer { bench.stop() }
        let rig = try await makeRig()
        defer { finish(rig) }
        let alpha = try await alphaCalls(rig)
        let (call, entry) = try await clickWaitingForApproval(rig, alpha, bench: bench)
        rig.manager.setEnabled(TopicDoorWorkspace.id, space: rig.workID, true)
        rig.manager.setTerminalsEnabled(TopicDoorWorkspace.id, space: rig.workID, false)
        rig.manager.setEnabled(TopicDoorWorkspace.id, space: rig.workID, false)
        try await Task.sleep(for: .milliseconds(300))
        #expect(rig.state.inbox.approvals(forPlugin: TopicDoorWorkspace.id, topic: rig.alpha).map(\.id) == [entry.id])
        try await Task.sleep(for: .milliseconds(400))
        rig.state.inbox.decideApproval(entry.id, .denied)
        _ = await call.value
    }

    @Test(.timeLimit(.minutes(1))) func assistantLosesGwbWhenAccountsDiffer() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let plugin = TopicDoorWorkspace.id
        // The fixture stands in for the bundled Assistant here.
        rig.manager.assistantID = plugin
        func approval() -> PluginApproval? { rig.manager.plugin(plugin)?.approval }
        rig.manager.setEnabled(plugin, space: rig.workID, true)
        #expect(approval()?.enabledSpaces == [rig.workID, rig.otherID])
        #expect(approval()?.terminalSpaces == [rig.workID, rig.otherID])
        // The default account spelled out: the same account, nothing changes.
        rig.state.setTopicSettings(spaceID: rig.workID, enabled: true, claudeFolder: "~/.claude", connectors: "")
        #expect(approval()?.enabledSpaces == [rig.workID, rig.otherID])
        // Another account: Work goes from both switches; Other (Topics off) stays.
        rig.state.setTopicSettings(spaceID: rig.workID, enabled: true, claudeFolder: "~/.claude-gwb", connectors: "")
        #expect(approval()?.enabledSpaces == [rig.otherID])
        #expect(approval()?.terminalSpaces == [rig.otherID])
        // The stored approval says so too.
        let stored = PluginStateStore(file: rig.ws.paths.pluginStateFile).load()[plugin]
        #expect(stored?.enabledSpaces == [rig.otherID] && stored?.terminalSpaces == [rig.otherID])
    }

    /// At launch: a Space with Topics on under another account, switched on for the Assistant (by
    /// an older version, or by hand), is switched off before anything runs. No program, no Bun run.
    @Test func assistantSwitchedOffAtLaunch() async throws {
        MainRunLoopGuard.start
        let ws = try TopicDoorWorkspace()
        defer { ws.remove() }
        let appRoot = TestAppState.makeRoot()
        defer { try? FileManager.default.removeItem(at: appRoot) }
        let store = SpaceStore(paths: Paths(root: appRoot))
        var gwb = Space(name: "Gwb", slug: "gwb", colorHex: "#5E81F4", workingDirectory: "~")
        gwb.topicsEnabled = true
        gwb.claudeConfigFolder = "~/.claude-gwb"
        try store.save(gwb)
        var home = Space(name: "Home", slug: "home", colorHex: "#E5534B", workingDirectory: "~")
        home.topicsEnabled = true
        try store.save(home)
        try store.save(AppStateFile(spaceOrder: [gwb.id, home.id], selectedSpaceID: gwb.id))
        try ws.approve(spaces: [gwb.id, home.id], terminalSpaces: [gwb.id, home.id])

        let manager = PluginManager(paths: ws.paths, runtime: bunPath, host: hostScript,
                                    programs: .live(environment: [:], loginPath: { "/usr/bin:/bin" }))
        manager.assistantID = TopicDoorWorkspace.id // the fixture stands in for the bundled Assistant
        let state = TestAppState.make(root: appRoot, plugins: manager)
        defer { TestAppState.shutDown(state) }
        let stored = PluginStateStore(file: ws.paths.pluginStateFile).load()[TopicDoorWorkspace.id]
        #expect(stored?.enabledSpaces == [home.id], "got \(String(describing: stored?.enabledSpaces))")
        #expect(stored?.terminalSpaces == [home.id])
        manager.terminateAll()
    }

    /// Carried from Task 3's review: a descendant of a topic's program never gets an outside
    /// agent's view, even when the plugin's manifest or approval can't be read at that moment.
    @Test func topicProgramDescendantFailsClosed() {
        let topic = UUID()
        let parents: [pid_t: pid_t] = [501: 500, 502: 501, 601: 600]
        func descends(_ pid: pid_t, _ ancestor: pid_t) -> Bool {
            var current: pid_t? = pid
            while let p = current { if p == ancestor { return true }; current = parents[p] }
            return false
        }
        // Not approved with `browser` now (no title): its own program's child is an outside agent,
        // as before; its topic program's child is still that topic's caller.
        let unreadable = PluginManager.ConnectionCandidate(id: "topicdoor", title: nil, program: 600, topicPrograms: [topic: 500])
        let owner = PluginManager.ownerOfConnection(pid: 502, candidates: [unreadable], isDescendant: descends)
        #expect(owner?.id == "topicdoor" && owner?.topic == topic && owner?.program == 500)
        #expect(PluginManager.ownerOfConnection(pid: 601, candidates: [unreadable], isDescendant: descends) == nil)
        // A plugin with `topics`, approved with `browser`: its own (untagged) program's child is
        // still an outside agent (I-3: Today's `claude` has no door), its topic's child the topic's.
        let topics = PluginManager.ConnectionCandidate(id: "topicdoor", title: "Topic Door", program: 600,
                                                       topicPrograms: [topic: 500], ownProgramIsCaller: false)
        #expect(PluginManager.ownerOfConnection(pid: 601, candidates: [topics], isDescendant: descends) == nil)
        #expect(PluginManager.ownerOfConnection(pid: 502, candidates: [topics], isDescendant: descends)?.topic == topic)
        // A plugin without `topics` (the Assistant), approved: the own program's child is its caller with no topic.
        let approved = PluginManager.ConnectionCandidate(id: "assistant", title: "Assistant", program: 600, topicPrograms: [:])
        let own = PluginManager.ownerOfConnection(pid: 601, candidates: [approved], isDescendant: descends)
        #expect(own?.title == "Assistant" && own?.topic == nil && own?.program == 600)
        // A process descending from no program has no owner (an outside agent).
        #expect(PluginManager.ownerOfConnection(pid: 777, candidates: [approved], isDescendant: descends) == nil)
    }

    /// A pop-up from a topic agent's click opens in the topic's folder, so the agent is told of it
    /// and can use it (and it doesn't land among the classic tabs).
    @Test(.timeLimit(.minutes(1))) func popupFromTopicTabStaysInTopic() async throws {
        let bench = try BenchServer.start()
        defer { bench.stop() }
        let rig = try await makeRig()
        defer { finish(rig) }
        rig.state.mutateSpace(rig.workID) { $0.agentPolicy = .allowAll }
        let alpha = try await alphaCalls(rig)
        let opened = Self.text(await alpha.call("open", ["url": .string(bench.url("newtab.html").absoluteString)]))
        let tabID = try #require(opened.firstMatch(of: /tab_id ([0-9a-f-]{36})/).map { String($0.1) }, "got \(opened)")
        let page = Self.text(await alpha.call("read_page", ["tab_id": .string(tabID)]))
        let ref = try #require(page.firstMatch(of: /\[(\d+)\] link "Open report/).map { Int($0.1)! }, "got \(page)")
        let clicked = Self.text(await alpha.call("click", ["tab_id": .string(tabID), "ref": .int(ref)]))
        let popupID = try #require(clicked.firstMatch(of: /Opened a new tab tab_id ([0-9a-f-]{36})/).map { UUID(uuidString: String($0.1))! },
                                   "got \(clicked)")
        #expect(rig.state.space(rig.workID)?.tab(popupID)?.folderID == rig.alphaFolder)
    }

    /// A tab the owner moves out of the topic while the agent's card waits: after the Allow the
    /// call is refused with the plain answer, and nothing is clicked.
    @Test(.timeLimit(.minutes(1))) func tabMovedOutWhileCardWaitsIsRefused() async throws {
        let bench = try BenchServer.start()
        defer { bench.stop() }
        let rig = try await makeRig()
        defer { finish(rig) }
        let alpha = try await alphaCalls(rig)
        let opened = Self.text(await alpha.call("open", ["url": .string(bench.url("form.html").absoluteString)]))
        let tabText = try #require(opened.firstMatch(of: /tab_id ([0-9a-f-]{36})/).map { String($0.1) }, "got \(opened)")
        let tabID = try #require(UUID(uuidString: tabText))
        let page = Self.text(await alpha.call("read_page", ["tab_id": .string(tabText)]))
        let ref = try #require(page.firstMatch(of: /\[(\d+)\] checkbox/).map { Int($0.1)! }, "got \(page)")
        let call = Task { await alpha.call("click", ["tab_id": .string(tabText), "ref": .int(ref)]) }
        try await waitUntil("the click's approval", limit: .seconds(10)) { !rig.state.inbox.approvals(forPlugin: TopicDoorWorkspace.id, topic: rig.alpha).isEmpty }
        let entry = try #require(rig.state.inbox.approvals(forPlugin: TopicDoorWorkspace.id, topic: rig.alpha).first)
        rig.state.mutateSpace(rig.workID) { $0.moveTab(tabID, to: .open) }
        try await Task.sleep(for: .milliseconds(600))
        rig.state.inbox.decideApproval(entry.id, .approved)
        let result = await call.value
        #expect(result.isError == true && Self.text(result) == Self.notInTopic, "got \(Self.text(result))")
        let controller = try #require(rig.state.web.existingController(tabID))
        let checked = try await controller.webView.evaluateJavaScript("document.querySelector('[name=news]').checked") as? Bool
        #expect(checked == false)
    }

    /// Carry (a), the toolbox side: a topic caller whose plugin has no approval (the lookup failed,
    /// so `pluginOwning` still named the topic) gets no Space and no tool. No Bun, no program.
    @Test func unapprovedTopicCallerGetsNothing() async throws {
        MainRunLoopGuard.start
        let appRoot = TestAppState.makeRoot()
        defer { try? FileManager.default.removeItem(at: appRoot) }
        let store = SpaceStore(paths: Paths(root: appRoot))
        var work = Space(name: "Work", slug: "work", colorHex: "#5E81F4", workingDirectory: "~")
        work.topicsEnabled = true
        try store.save(work)
        try store.save(AppStateFile(spaceOrder: [work.id], selectedSpaceID: work.id))
        let state = TestAppState.make(root: appRoot)
        defer { TestAppState.shutDown(state) }
        let topic = UUID()
        state.plugins.topicProgramPIDOverride = ["ghost": [topic: 4242]]
        let caller = AgentCaller.plugin(id: "ghost", title: "ghost", topic: topic)
        let toolbox = AgentToolbox(state: state)
        #expect(toolbox.listTools(for: caller, program: 4242).map(\.name) == [AgentToolName.listSpaces])
        let result = await toolbox.call("work.list_tabs", arguments: [:], client: "x", caller: caller, program: 4242)
        #expect(Self.text(result) == "Unknown tool work.list_tabs. Call list_spaces to see what is available.")
        let opened = await toolbox.call("work.open", arguments: ["url": "https://example.com/"], client: "x", caller: caller, program: 4242)
        #expect(Self.text(opened) == "Unknown tool work.open. Call list_spaces to see what is available.")
        #expect(state.space(work.id)?.tabs.isEmpty == true)
    }

    // MARK: - Fix round 1: topics never nest; only the Assistant loses switches

    /// Writes a topic (or a plain thread) file on `folder` of Work, as the owner's phone would.
    private func writeThread(_ rig: Rig, _ name: String, folder: UUID, topic: Bool) throws -> UUID {
        let space = try #require(rig.state.space(rig.workID))
        let folderName = try #require(space.folder(folder)).name
        let id = UUID()
        var fields: [ThreadKey: String] = [.id: id.uuidString, .status: "open", .space: space.name,
                                           .spaceID: space.id.uuidString, .folder: folderName, .folderID: folder.uuidString,
                                           .moved: OverviewModel.stamp(Self.clock), .created: OverviewModel.stamp(Self.clock)]
        if topic { fields[.topic] = "true" }
        let text = try #require(ThreadFile.apply(ThreadPatch(set: fields), to: ""))
        let threads = rig.appRoot.appending(path: "threads", directoryHint: .isDirectory)
        try Data((text + "\n# \(name)\n").utf8).write(to: threads.appending(path: "\(name).md"))
        return id
    }

    private func innerFolder(_ rig: Rig) throws -> UUID {
        try #require(rig.state.space(rig.workID)?.tab(rig.innerTab)?.folderID)
    }

    @Test(.timeLimit(.minutes(1))) func outerTopicCannotReachInnerTopic() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        // A topic on Inner (inside Alpha), written outside the app.
        _ = try writeThread(rig, "inner", folder: try innerFolder(rig), topic: true)
        await rig.state.threads.rescan()
        let alpha = try await alphaCalls(rig)
        let read = await alpha.call("read_page", ["tab_id": id(rig.innerTab)])
        #expect(read.isError == true && Self.text(read) == Self.notInTopic, "got \(Self.text(read))")
        let close = await alpha.call("close", ["tab_id": id(rig.innerTab)])
        #expect(close.isError == true && Self.text(close) == Self.notInTopic)
        let tabs = Self.text(await alpha.call("list_tabs"))
        #expect(tabs.contains(rig.alphaTab.uuidString.lowercased()) && !tabs.contains(rig.innerTab.uuidString.lowercased()), "got \(tabs)")
        #expect(rig.state.space(rig.workID)?.tab(rig.innerTab) != nil)
    }

    @Test(.timeLimit(.minutes(1))) func makingANestedTopicIsRefused() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let inner = try innerFolder(rig)
        let files = { (try? FileManager.default.contentsOfDirectory(atPath: rig.appRoot.appending(path: "threads").path).count) ?? -1 }
        let before = files()
        // From Folder: Inner lies inside Alpha's topic.
        #expect(rig.state.makeTopic(fromFolder: inner, in: rig.workID) == nil)
        #expect(files() == before)
        // From Thread: a plain thread on Inner stays plain.
        let plain = try writeThread(rig, "plain", folder: inner, topic: false)
        await rig.state.threads.rescan()
        #expect(rig.state.makeTopic(fromThread: plain) == nil)
        await rig.state.threads.rescan()
        #expect(rig.state.threads.threads.first { $0.id == plain }.map(TopicRules.isTopic) == false)
        // Containing a topic: a new folder Outer around Beta can't become one.
        let outer = Folder(name: "Outer")
        rig.state.mutateSpace(rig.workID) { space in
            space.folders.append(outer)
            if let index = space.folders.firstIndex(where: { $0.name == "Beta" }) { space.folders[index].parentID = outer.id }
        }
        let count = files()
        #expect(rig.state.makeTopic(fromFolder: outer.id, in: rig.workID) == nil)
        #expect(files() == count)
        // Alpha's own topic: still fine (no nesting with itself).
        let again = rig.state.makeTopic(fromFolder: rig.alphaFolder, in: rig.workID)
        #expect(await again?.value == rig.alpha)
    }

    /// Only the bundled Assistant ("assistant") loses its switches; another plugin with `browser`
    /// (here the fixture, under its own id) keeps them.
    @Test(.timeLimit(.minutes(1))) func otherBrowserPluginKeepsSwitches() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        #expect(rig.manager.assistantID == "assistant")
        rig.manager.setEnabled(TopicDoorWorkspace.id, space: rig.workID, true)
        rig.state.setTopicSettings(spaceID: rig.workID, enabled: true, claudeFolder: "~/.claude-gwb", connectors: "")
        let approval = rig.manager.plugin(TopicDoorWorkspace.id)?.approval
        #expect(approval?.enabledSpaces == [rig.workID, rig.otherID])
        #expect(approval?.terminalSpaces == [rig.workID, rig.otherID])
    }
}
}
