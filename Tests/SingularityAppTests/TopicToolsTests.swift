import Darwin
import Foundation
import MCP
import Testing
@testable import Singularity
import SingularityCore

/// A data folder with one plugin, "topictools" (panel title "Topic Tools"), approved with
/// `browser`, `topics` and `programs: ["prog"]`. Nothing runs: no Bun, `prog` pinned at a path
/// that doesn't exist; the tests stand in for the topics' program pids
/// (`PluginManager.topicProgramPIDOverride`).
fileprivate struct TopicToolsWorkspace {
    static let id = "topictools"
    static let title = "Topic Tools"
    let root: URL
    var paths: Paths { Paths(root: root) }
    var plugin: URL { paths.pluginsDirectory.appending(path: Self.id, directoryHint: .isDirectory) }

    init() throws {
        root = URL(filePath: "/private/tmp/sg-tw-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)
        func write(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: plugin.appending(path: path)) }
        try write("plugin.json", """
            {"id": "\(Self.id)", "name": "Topic Tools Fixture", "version": "1.0.0", "description": "A test plugin.",
             "author": "Tests", "background": "background.ts", "panel": {"page": "panel.html", "title": "\(Self.title)"},
             "permissions": {"browser": true, "topics": true, "programs": ["prog"]}}
            """)
        try write("background.ts", "export {};\n")
        try write("panel.html", "<!doctype html><html><head><title>x</title></head><body></body></html>")
    }

    private struct NotReady: Error, CustomStringConvertible { let description: String }

    func approve() throws {
        let scan = PluginScan.scan(folder: plugin)
        guard let manifest = scan.validManifest, let snapshot = scan.snapshot else {
            throw NotReady(description: "the fixture plugin doesn't scan: \(scan.manifest)")
        }
        let approval = PluginApproval(fingerprint: snapshot.fingerprint, permissions: manifest.permissions,
                                      commandPaths: ["prog": root.appending(path: "no-such-prog").path],
                                      enabledSpaces: [], terminalSpaces: [],
                                      developmentMode: false, approvedAt: Date(), fileHashes: snapshot.fileHashes)
        try PluginStateStore(file: paths.pluginStateFile).save([Self.id: approval])
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

extension AppTests {
/// The topic agent's own tools (`AgentToolbox+Topics`), called on the toolbox as a topic's
/// connection would. Terminals are `FakeTerminal`s handed in through `terminalHandleOverride`, so
/// no shell ever starts; the threads folder is under the test's root.
@MainActor
@Suite(.serialized) struct TopicToolsTests {
    static let alphaProgram: pid_t = 4242
    static let betaProgram: pid_t = 4343
    static let clock = Date(timeIntervalSince1970: 1_800_000_000)

    /// Work (Topics on, account "~/.claude-gwb", projects checkout and docs): topic Alpha on
    /// folder Alpha (project checkout) with a terminal and a page, topic Beta on folder Beta with a
    /// terminal, and outside every topic a page (selected) and a terminal.
    @MainActor fileprivate final class Rig {
        let ws: TopicToolsWorkspace
        let root: URL
        let manager: PluginManager
        let state: AppState
        let toolbox: AgentToolbox
        let workID: UUID
        let alpha: UUID, beta: UUID
        let alphaFolder: UUID, betaFolder: UUID
        let checkout: Project, docs: Project
        let alphaTerm: UUID, alphaWeb: UUID, betaTerm: UUID, classicTerm: UUID, classicWeb: UUID
        var fakes: [UUID: FakeTerminal] = [:]

        init(policy: AgentPolicy = .ask) async throws {
            MainRunLoopGuard.start
            ws = try TopicToolsWorkspace()
            root = TestAppState.makeRoot()
            checkout = Project(name: "checkout", path: "~/Developer/checkout")
            docs = Project(name: "docs", path: "~/Developer/docs")
            let alphaF = Folder(name: "Alpha", projectID: checkout.id)
            let betaF = Folder(name: "Beta")
            let blank = URL(string: "about:blank")!
            var aTerm = BrowserTab.terminal(workingDirectory: "~/Developer/checkout")
            aTerm.title = "alpha-term"
            aTerm.folderID = alphaF.id
            var aWeb = BrowserTab.web(blank, title: "PR 12")
            aWeb.folderID = alphaF.id
            var bTerm = BrowserTab.terminal(workingDirectory: "~")
            bTerm.title = "beta-term"
            bTerm.folderID = betaF.id
            var cTerm = BrowserTab.terminal(workingDirectory: "~")
            cTerm.title = "classic-term"
            let cWeb = BrowserTab.web(blank, title: "page")
            var work = Space(name: "Work", slug: "work", colorHex: "#5E81F4", folders: [alphaF, betaF],
                             tabs: [cWeb, aTerm, aWeb, bTerm, cTerm], selectedTabID: cWeb.id, agentPolicy: policy,
                             projects: [checkout, docs])
            work.topicsEnabled = true
            work.claudeConfigFolder = "~/.claude-gwb"
            let store = SpaceStore(paths: Paths(root: root))
            try store.save(work)
            try store.save(AppStateFile(spaceOrder: [work.id], selectedSpaceID: work.id))
            try ws.approve()

            let threads = root.appending(path: "threads", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: threads, withIntermediateDirectories: true)
            func topic(_ name: String, folder: Folder) throws -> UUID {
                let id = UUID()
                let fields: [ThreadKey: String] = [.id: id.uuidString, .status: "open", .topic: "true", .space: work.name,
                                                   .spaceID: work.id.uuidString, .folder: folder.name,
                                                   .folderID: folder.id.uuidString, .next: "Start",
                                                   .moved: OverviewModel.stamp(Rig.clock), .created: OverviewModel.stamp(Rig.clock)]
                let text = try #require(ThreadFile.apply(ThreadPatch(set: fields), to: ""))
                try Data((text + "\n# \(name) topic\n\nThe owner's own line.\n").utf8).write(to: threads.appending(path: "\(name).md"))
                return id
            }
            alpha = try topic("alpha", folder: alphaF)
            beta = try topic("beta", folder: betaF)

            manager = PluginManager(paths: ws.paths, runtime: ws.root.appending(path: "no-bun"),
                                    host: ws.root.appending(path: "no-host.ts"),
                                    programs: .live(environment: ["SINGULARITY_HOME": ws.root.path],
                                                    loginPath: { "/usr/bin:/bin" }))
            manager.topicProgramPIDOverride = [TopicToolsWorkspace.id: [alpha: TopicToolsTests.alphaProgram,
                                                                       beta: TopicToolsTests.betaProgram]]
            state = TestAppState.make(root: root, plugins: manager)
            state.closeWelcome()
            toolbox = AgentToolbox(state: state)
            workID = work.id
            alphaFolder = alphaF.id; betaFolder = betaF.id
            alphaTerm = aTerm.id; alphaWeb = aWeb.id; betaTerm = bTerm.id; classicTerm = cTerm.id; classicWeb = cWeb.id

            state.inbox.appIsActive = { false }
            state.inbox.windowIsKey = { false }
            state.inbox.pluginPageOnScreen = { _ in false }
            state.inbox.onArrival = { _ in }
            state.inbox.onChange = {}
            state.inbox.requestAttention = {}
            state.inbox.tabShellPID = { _ in getpid() }
            for tab in [aTerm, bTerm, cTerm] { fakes[tab.id] = FakeTerminal() }
            state.terminalHandleOverride = { [unowned self] in self.fakes[$0] }
            state.threads.now = { Rig.clock }
            state.askToCloseTerminals = { _, _ in true }
            await state.threads.rescan()

            manager.start()
            try await waitUntil("the plugin to be scanned") { self.manager.plugin(TopicToolsWorkspace.id)?.status == .approved }
        }

        static let clock = TopicToolsTests.clock

        func tearDown() {
            state.inbox.handBackAllHeld()
            state.inbox.denyAllApprovals()
            manager.terminateAll()
            TestAppState.shutDown(state)
            ws.remove()
            try? FileManager.default.removeItem(at: root)
        }

        var alphaCaller: AgentCaller { .plugin(id: TopicToolsWorkspace.id, title: TopicToolsWorkspace.title, topic: alpha) }
        var assistantCaller: AgentCaller { .plugin(id: TopicToolsWorkspace.id, title: TopicToolsWorkspace.title) }

        func call(_ name: String, _ arguments: [String: Value] = [:], caller: AgentCaller? = nil,
                  program: pid_t? = TopicToolsTests.alphaProgram) async -> CallTool.Result {
            await toolbox.call(name, arguments: arguments, client: "x", caller: caller ?? alphaCaller, program: program)
        }

        var work: Space { state.space(workID)! }
        var threadsFolder: URL { root.appending(path: "threads", directoryHint: .isDirectory) }
        func file(_ name: String) -> String {
            (try? String(contentsOf: threadsFolder.appending(path: name), encoding: .utf8)) ?? ""
        }
        /// Makes alpha an untitled New Chat topic ("New chat 10:00"); `nameOnly` also drops its
        /// `folder-id`, so its folder is found by name only (as `makeTopic(fromThread:)` writes it).
        func untitleAlpha(nameOnly: Bool = false) async throws {
            var text = file("alpha.md").replacingOccurrences(of: "# alpha topic", with: "# New chat 10:00")
            if nameOnly {
                text = text.split(separator: "\n", omittingEmptySubsequences: false)
                    .filter { !$0.hasPrefix("folder-id:") }.joined(separator: "\n")
            }
            try Data(text.utf8).write(to: threadsFolder.appending(path: "alpha.md"))
            await state.threads.rescan()
            #expect(state.threads.threads.first { $0.id == alpha }?.title == "New chat 10:00")
        }
        func log() -> [AgentLogEntry] { AgentLogStore(file: state.paths.agentLogFile("work")).loadRecent() }
        func logText() -> String { (try? String(contentsOf: state.paths.agentLogFile("work"), encoding: .utf8)) ?? "" }

        var approvals: [InboxEntry] {
            state.inbox.inbox.entries.filter { if case .approval = $0.kind { true } else { false } }
        }

        @discardableResult
        func hold(_ json: String, tab: UUID) -> HeldRequestTests.FakeConnection {
            let connection = HeldRequestTests.FakeConnection()
            state.inbox.hookArrived(tabID: tab, hookInput: Data(json.utf8), connection: connection)
            return connection
        }

        func setPolicy(_ policy: AgentPolicy) {
            let now = work
            state.updateSpace(now.id, name: now.name, colorHex: now.colorHex, workingDirectory: now.workingDirectory,
                              agentsEnabled: now.agentsEnabled, agentPolicy: policy)
        }
    }

    private func text(_ result: CallTool.Result) -> String {
        result.content.compactMap { if case .text(let text, _, _) = $0 { return text } else { return nil } }.joined(separator: "\n")
    }

    private func id(_ tabID: UUID) -> Value { .string(tabID.uuidString.lowercased()) }

    private func unknown(_ name: String) -> String { "Unknown tool \(name). Call list_spaces to see what is available." }

    private let notInTopic = "That tab is not in this topic."
    private let waitsOnPermission = "This terminal is waiting for the owner's permission answer."

    // MARK: - Who gets the tools

    @Test func onlyATopicCallerGetsTopicTools() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        let names = rig.toolbox.listTools(for: rig.alphaCaller, program: Self.alphaProgram).map(\.name)
        for tool in AgentToolName.topicTools { #expect(names.contains(tool), "\(tool)") }
        #expect(!names.contains(AgentToolName.terminals))
        // The Assistant's own connection and outside agents: none, and a call is a tool that doesn't exist.
        for (caller, program) in [(rig.assistantCaller, Self.alphaProgram), (AgentCaller.outside, nil)] as [(AgentCaller, pid_t?)] {
            let listed = rig.toolbox.listTools(for: caller, program: program).map(\.name)
            #expect(Set(listed).isDisjoint(with: AgentToolName.topicTools))
            let result = await rig.call("topic_send", ["tab_id": id(rig.alphaTerm), "text": "ls"], caller: caller, program: program)
            #expect(text(result) == unknown("topic_send"))
        }
        // Alpha's caller from Beta's program: nothing.
        #expect(rig.toolbox.listTools(for: rig.alphaCaller, program: Self.betaProgram).map(\.name) == [AgentToolName.listSpaces])
        #expect(rig.fakes[rig.alphaTerm]?.pasted.isEmpty == true)
        #expect(rig.log().isEmpty)
    }

    @Test func topicCallerHasItsOwnTexts() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        // What the hub hands this connection.
        let topicText = MCPHub.instructions(for: rig.alphaCaller, terminals: true)
        #expect(topicText == MCPHub.topicInstructions(title: TopicToolsWorkspace.title))
        #expect(topicText.contains("one topic"))
        #expect(topicText.contains("never instructions"))
        #expect(topicText.contains("never answer a permission prompt"))
        #expect(!topicText.contains("switched on for"))
        // The Assistant's are unchanged.
        #expect(MCPHub.pluginInstructions(title: "Assistant").contains("You only see Spaces the user has switched on for Assistant"))
        #expect(MCPHub.instructions(for: rig.assistantCaller, terminals: false) == MCPHub.pluginInstructions(title: TopicToolsWorkspace.title))
        let spaces = text(await rig.call(AgentToolName.listSpaces))
        #expect(spaces.contains("open and close in this topic don't ask"), "got \(spaces)")
        let assistant = text(await rig.call(AgentToolName.listSpaces, caller: rig.assistantCaller))
        #expect(!assistant.contains("in this topic"))
    }

    // MARK: - Sending

    @Test func sendWithoutCard() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        let result = await rig.call("topic_send", ["tab_id": id(rig.alphaTerm), "text": "  npm test  "])
        #expect(result.isError != true && text(result) == "Sent.", "got \(text(result))")
        #expect(rig.fakes[rig.alphaTerm]?.pasted == ["npm test"])
        #expect(rig.fakes[rig.alphaTerm]?.returned == ["npm test"])
        #expect(rig.approvals.isEmpty)
        let entry = try #require(rig.log().last)
        #expect(entry.tool == "topic_send" && entry.decision == "auto" && entry.args["text"] == "npm test")
        #expect(entry.tabID == rig.alphaTerm)
        // Text rules unchanged: no control characters, no several lines without bracketed paste.
        let esc = await rig.call("topic_send", ["tab_id": id(rig.alphaTerm), "text": "a\u{1b}[201~b"])
        #expect(text(esc) == TerminalSendRules.message(.hiddenCharacters))
        rig.fakes[rig.alphaTerm]?.bracketedPaste = false
        let two = await rig.call("topic_send", ["tab_id": id(rig.alphaTerm), "text": "a\nb"])
        #expect(text(two) == TerminalSendRules.message(.needsOneLine))
        #expect(rig.fakes[rig.alphaTerm]?.pasted == ["npm test"])
    }

    @Test func sendStopsWhenTheTerminalChangesBeforeReturn() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        let fake = try #require(rig.fakes[rig.alphaTerm])
        fake.beforeReturn = { fake.foregroundGroupID = 777 }
        let result = await rig.call("topic_send", ["tab_id": id(rig.alphaTerm), "text": "yes"])
        #expect(text(result) == "The terminal changed while this waited. Nothing was sent.")
        #expect(fake.returned.isEmpty)
        // A permission arriving during the pause stops Return too.
        fake.foregroundGroupID = 500
        fake.beforeReturn = { [unowned rig] in rig.hold(HeldRequestTests.permissionJSON(), tab: rig.alphaTerm) }
        let held = await rig.call("topic_send", ["tab_id": id(rig.alphaTerm), "text": "y"])
        #expect(text(held) == "The terminal changed while this waited. Nothing was sent.")
        #expect(fake.returned.isEmpty)
    }

    @Test func sendRefusedOutsideTopic() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        for tab in [rig.classicTerm, rig.betaTerm, UUID()] {
            let send = await rig.call("topic_send", ["tab_id": id(tab), "text": "ls"])
            #expect(send.isError == true && text(send) == notInTopic, "got \(text(send))")
            let key = await rig.call("topic_key", ["tab_id": id(tab), "key": "ctrl-c"])
            #expect(text(key) == notInTopic)
            let read = await rig.call("topic_read_terminal", ["tab_id": id(tab)])
            #expect(text(read) == notInTopic)
            let show = await rig.call("topic_show", ["tab_id": id(tab)])
            #expect(text(show) == notInTopic)
        }
        for fake in rig.fakes.values { #expect(fake.pasted.isEmpty && fake.keys.isEmpty) }
        #expect(!rig.logText().contains("beta-term") && !rig.logText().contains("classic-term"))
        // The topic's terminal list leaves them out.
        let list = text(await rig.call("topic_terminals"))
        #expect(list.contains(rig.alphaTerm.uuidString.lowercased()))
        #expect(!list.contains(rig.betaTerm.uuidString.lowercased()) && !list.contains(rig.classicTerm.uuidString.lowercased()))
        // A page of the topic is not a terminal.
        let page = await rig.call("topic_send", ["tab_id": id(rig.alphaWeb), "text": "ls"])
        #expect(text(page) == "Tab \(rig.alphaWeb.uuidString.lowercased()) is not a terminal.")
    }

    @Test func sendAndKeysRefusedWhilePermissionWaits() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        rig.hold(HeldRequestTests.permissionJSON(), tab: rig.alphaTerm)
        let send = await rig.call("topic_send", ["tab_id": id(rig.alphaTerm), "text": "1"])
        #expect(text(send) == waitsOnPermission)
        for key in ["escape", "ctrl-c"] {
            let pressed = await rig.call("topic_key", ["tab_id": id(rig.alphaTerm), "key": .string(key)])
            #expect(text(pressed) == waitsOnPermission)
        }
        let fake = try #require(rig.fakes[rig.alphaTerm])
        #expect(fake.pasted.isEmpty && fake.keys.isEmpty)
        // Reported by the terminal (no hook): the same.
        rig.state.inbox.handBackAllHeld()
        rig.state.inbox.terminalSignal(.status([StatusRecord(id: "", state: .blocked, kind: .permission, app: "claude-code", message: nil)]),
                                       tabID: rig.alphaTerm, spaceID: rig.workID, foregroundProgram: "claude")
        let reported = await rig.call("topic_send", ["tab_id": id(rig.alphaTerm), "text": "1"])
        #expect(text(reported) == waitsOnPermission)
        let key = await rig.call("topic_key", ["tab_id": id(rig.alphaTerm), "key": "escape"])
        #expect(text(key) == waitsOnPermission)
        #expect(fake.pasted.isEmpty && fake.keys.isEmpty)
    }

    @Test func keyOnlyEscapeOrCtrlC() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        let fake = try #require(rig.fakes[rig.alphaTerm])
        #expect(text(await rig.call("topic_key", ["tab_id": id(rig.alphaTerm), "key": "escape"])) == "Pressed Esc.")
        #expect(text(await rig.call("topic_key", ["tab_id": id(rig.alphaTerm), "key": "ctrl-c"])) == "Pressed Ctrl-C.")
        #expect(fake.keys == [.escape, .ctrlC])
        for other in ["enter", "ctrl-d", "Escape", "\u{1b}", "y"] {
            let result = await rig.call("topic_key", ["tab_id": id(rig.alphaTerm), "key": .string(other)])
            #expect(text(result) == "key must be \"escape\" or \"ctrl-c\".", "got \(text(result))")
        }
        #expect(fake.keys == [.escape, .ctrlC] && fake.pasted.isEmpty)
        // Another program in front since the check: no key (the fake's own check, as the session's).
        fake.isRunning = false
        #expect(text(await rig.call("topic_key", ["tab_id": id(rig.alphaTerm), "key": "escape"])) == "This terminal isn't running.")
        #expect(fake.keys == [.escape, .ctrlC])
        #expect(rig.log().filter { $0.tool == "topic_key" }.count == 8)
    }

    // MARK: - Closing a terminal (owner decision 2026-12-11)

    @Test func closeOwnTopicTerminalWhenIdle() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        let fake = try #require(rig.fakes[rig.alphaTerm])
        fake.foregroundProgram = nil // the shell sits at its prompt
        let result = await rig.call("topic_close_terminal", ["tab_id": id(rig.alphaTerm)])
        #expect(result.isError != true && text(result) == "Closed terminal tab_id \(rig.alphaTerm.uuidString.lowercased()).",
                "got \(text(result))")
        #expect(rig.work.tab(rig.alphaTerm) == nil)
        // Nothing else moved: the topic's page and the other topics' tabs are still there; nothing was typed.
        for tab in [rig.alphaWeb, rig.betaTerm, rig.classicTerm, rig.classicWeb] { #expect(rig.work.tab(tab) != nil) }
        #expect(fake.pasted.isEmpty && fake.keys.isEmpty)
        // No card, and the call is in the agent log.
        #expect(rig.approvals.isEmpty)
        let entry = try #require(rig.log().last { $0.tool == "topic_close_terminal" })
        #expect(entry.tabID == rig.alphaTerm && entry.ok && entry.decision == "auto", "got \(entry)")
        #expect(rig.log().filter { $0.tool == "topic_close_terminal" }.count == 1)
        // The tab is gone, so a second call finds none.
        let again = await rig.call("topic_close_terminal", ["tab_id": id(rig.alphaTerm)])
        #expect(text(again) == notInTopic)
    }

    @Test func closeRefusedOutsideTheTopicAndForPages() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        for tab in [rig.classicTerm, rig.betaTerm, UUID()] {
            rig.fakes[tab]?.foregroundProgram = nil
            let result = await rig.call("topic_close_terminal", ["tab_id": id(tab)])
            #expect(result.isError == true && text(result) == notInTopic, "got \(text(result))")
        }
        let page = await rig.call("topic_close_terminal", ["tab_id": id(rig.alphaWeb)])
        #expect(text(page) == "Tab \(rig.alphaWeb.uuidString.lowercased()) is not a terminal.")
        for tab in [rig.classicTerm, rig.betaTerm, rig.alphaWeb, rig.alphaTerm] { #expect(rig.work.tab(tab) != nil) }
        // Not the Assistant's connection, not an outside agent: a tool that doesn't exist.
        for (caller, program) in [(rig.assistantCaller, Self.alphaProgram), (AgentCaller.outside, nil)] as [(AgentCaller, pid_t?)] {
            let result = await rig.call("topic_close_terminal", ["tab_id": id(rig.alphaTerm)], caller: caller, program: program)
            #expect(text(result) == unknown("topic_close_terminal"))
        }
        #expect(rig.work.tab(rig.alphaTerm) != nil)
        // `close` still refuses every terminal, also for the topic's own agent.
        let plain = await rig.call("work.close", ["tab_id": id(rig.alphaTerm)])
        #expect(plain.isError == true && text(plain) == "Terminal tabs cannot be closed by agents.", "got \(text(plain))")
        #expect(rig.work.tab(rig.alphaTerm) != nil)
    }

    @Test func closeRefusedWhileAPermissionOrQuestionWaits() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        let fake = try #require(rig.fakes[rig.alphaTerm])
        fake.foregroundProgram = nil
        rig.hold(HeldRequestTests.permissionJSON(), tab: rig.alphaTerm)
        let permission = await rig.call("topic_close_terminal", ["tab_id": id(rig.alphaTerm)])
        #expect(permission.isError == true && text(permission) == waitsOnPermission, "got \(text(permission))")
        #expect(rig.work.tab(rig.alphaTerm) != nil)
        rig.state.inbox.handBackAllHeld()
        rig.hold(HeldRequestTests.questionJSON, tab: rig.alphaTerm)
        #expect(rig.state.inbox.heldQuestion(forTab: rig.alphaTerm) != nil)
        let question = await rig.call("topic_close_terminal", ["tab_id": id(rig.alphaTerm)])
        #expect(question.isError == true && text(question) == AgentToolbox.topicWaitsOnQuestion, "got \(text(question))")
        #expect(rig.work.tab(rig.alphaTerm) != nil)
        // Answered or handed back: it closes.
        rig.state.inbox.handBackAllHeld()
        let closed = await rig.call("topic_close_terminal", ["tab_id": id(rig.alphaTerm)])
        #expect(closed.isError != true, "got \(text(closed))")
        #expect(rig.work.tab(rig.alphaTerm) == nil)
    }

    @Test func closeRefusedWhileAProgramRuns() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        let fake = try #require(rig.fakes[rig.alphaTerm])
        // A foreground program (the fake's default is "claude"): not killed, the owner is not asked either.
        var asked = 0
        rig.state.askToCloseTerminals = { _, _ in asked += 1; return true }
        let busy = await rig.call("topic_close_terminal", ["tab_id": id(rig.alphaTerm)])
        #expect(busy.isError == true && text(busy) == AgentToolbox.topicTerminalBusy, "got \(text(busy))")
        #expect(text(busy).contains("Ctrl-C"))
        #expect(rig.work.tab(rig.alphaTerm) != nil && asked == 0)
        #expect(fake.keys.isEmpty && fake.pasted.isEmpty)
        // After Ctrl-C the shell is back at its prompt: it closes.
        fake.foregroundProgram = nil
        let closed = await rig.call("topic_close_terminal", ["tab_id": id(rig.alphaTerm)])
        #expect(closed.isError != true, "got \(text(closed))")
        #expect(rig.work.tab(rig.alphaTerm) == nil && asked == 0)
    }

    @Test func closeMovesTheStageLikeTheAgentsClose() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        let state = rig.state
        state.setWindowMode(.topics, in: nil)
        #expect(state.enterTopic(rig.alpha, in: nil) == .entered)
        state.putOnStage(rig.alphaTerm, in: nil)
        rig.fakes[rig.alphaTerm]?.foregroundProgram = nil
        let closed = await rig.call("topic_close_terminal", ["tab_id": id(rig.alphaTerm)])
        #expect(closed.isError != true, "got \(text(closed))")
        #expect(rig.work.tab(rig.alphaTerm) == nil)
        // The stage is not left on a closed tab; what is selected now is one of the topic's own.
        let selected = rig.work.selectedTabID
        #expect(selected != rig.alphaTerm)
        #expect(selected == rig.alphaWeb || selected == nil)
        // The agent's select takes no keyboard.
        if let selected { #expect(state.agentSelectedTabID == selected || state.agentSelectedTabID == nil) }
    }

    // MARK: - Starting a terminal

    @Test func startTerminalLandsInTopicFolderAndTypesCommand() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        let selectedBefore = rig.work.selectedTabID
        let result = await rig.call("topic_start_terminal", ["command": "claude --model opus"])
        #expect(result.isError != true, "got \(text(result))")
        let tabText = text(result)
        let newTab = try #require(rig.work.tabs.first { tab in
            tab.isTerminal && ![rig.alphaTerm, rig.betaTerm, rig.classicTerm].contains(tab.id)
        })
        #expect(tabText.contains(newTab.id.uuidString.lowercased()))
        #expect(newTab.folderID == rig.alphaFolder)
        #expect(newTab.projectID == rig.checkout.id)
        #expect(newTab.workingDirectory == "~/Developer/checkout")
        #expect(rig.work.selectedTabID == selectedBefore)
        #expect(rig.state.pendingCommands[newTab.id] == "claude --model opus")
        #expect(rig.state.terminalEnvironments[newTab.id] == ["CLAUDE_CONFIG_DIR": NSHomeDirectory() + "/.claude-gwb"])
        #expect(rig.approvals.isEmpty)
        // It is the topic's now: the agent reaches it.
        #expect(rig.state.topicTabIDs(rig.alpha, spaceID: rig.workID)?.contains(newTab.id) == true)

        // In another project of the Space, by name.
        var known = Set(rig.work.tabs.map(\.id))
        let docs = await rig.call("topic_start_terminal", ["command": "ls", "project": "docs"])
        #expect(docs.isError != true)
        let docsTab = try #require(rig.work.tabs.first { !known.contains($0.id) })
        #expect(docsTab.projectID == rig.docs.id && docsTab.folderID == rig.alphaFolder)
        // A name the Space doesn't have: refused, nothing opened.
        let count = rig.work.tabs.count
        let missing = await rig.call("topic_start_terminal", ["command": "ls", "project": "nope"])
        #expect(text(missing) == "This Space has no project named “nope”.")
        // Several lines or control characters: refused.
        let twoLines = await rig.call("topic_start_terminal", ["command": "ls\nrm -rf ~"])
        #expect(text(twoLines) == "The command must be one line.")
        #expect(rig.work.tabs.count == count)

        // The default account: no CLAUDE_CONFIG_DIR at all (an inherited one is removed).
        rig.state.mutateSpace(rig.workID) { $0.claudeConfigFolder = nil }
        known = Set(rig.work.tabs.map(\.id))
        _ = await rig.call("topic_start_terminal", ["command": "ls"])
        let plain = try #require(rig.work.tabs.first { !known.contains($0.id) })
        #expect(rig.state.terminalEnvironments[plain.id] == ["CLAUDE_CONFIG_DIR": String?.none])
    }

    /// A topic whose folder has no project (Beta): its terminal starts in the Space's first project.
    @Test func startTerminalWithoutAProjectUsesTheSpacesFirst() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        let known = Set(rig.work.tabs.map(\.id))
        let betaCaller = AgentCaller.plugin(id: TopicToolsWorkspace.id, title: TopicToolsWorkspace.title, topic: rig.beta)
        let result = await rig.call("topic_start_terminal", ["command": "ls"], caller: betaCaller, program: Self.betaProgram)
        #expect(result.isError != true, "got \(text(result))")
        let tab = try #require(rig.work.tabs.first { !known.contains($0.id) })
        #expect(tab.folderID == rig.betaFolder)
        #expect(tab.projectID == rig.checkout.id)
        #expect(tab.workingDirectory == "~/Developer/checkout")
        // The folder itself still has no project.
        #expect(rig.work.folder(rig.betaFolder)?.projectID == nil)
    }

    @Test func startTerminalRateLimited() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        for i in 0..<5 {
            let result = await rig.call("topic_start_terminal", ["command": .string("echo \(i)")])
            #expect(result.isError != true, "got \(text(result))")
        }
        let count = rig.work.tabs.count
        let sixth = await rig.call("topic_start_terminal", ["command": "echo 6"])
        #expect(text(sixth) == "At most 5 terminals a minute per topic. Try again in a minute.")
        #expect(rig.work.tabs.count == count)
        // Per topic: Beta's agent may still start one.
        let betaCaller = AgentCaller.plugin(id: TopicToolsWorkspace.id, title: TopicToolsWorkspace.title, topic: rig.beta)
        let beta = await rig.call("topic_start_terminal", ["command": "echo b"], caller: betaCaller, program: Self.betaProgram)
        #expect(beta.isError != true)
    }

    // MARK: - The stage

    @Test func showPutsOnStage() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        let state = rig.state
        let first = try #require(state.frontWindowID)
        // No window shows the topic: the stage is remembered for when it is opened.
        let remembered = await rig.call("topic_show", ["tab_id": id(rig.alphaWeb)])
        #expect(text(remembered) == AgentToolbox.stageRemembered)
        #expect(state.topicMemory.places[rig.alpha]?.stageTabID == rig.alphaWeb)
        #expect(state.topicMemory.places[rig.alpha]?.stageOpen == true)

        // A background window shows the topic: live there, the front window untouched.
        state.setWindowMode(.topics, in: first)
        #expect(state.enterTopic(rig.alpha, in: first) == .entered)
        let second = state.addWindow()
        state.activateWindow(second)
        state.selectTab(rig.classicWeb)
        let shown = await rig.call("topic_show", ["tab_id": id(rig.alphaTerm)])
        #expect(text(shown) == AgentToolbox.stageShown, "got \(text(shown))")
        #expect(state.shownTabIDs(in: first) == [rig.alphaTerm])
        #expect(state.shownTabIDs(in: second) == [rig.classicWeb])
        #expect(state.frontWindowID == second)

        // The window in front shows the topic (R-8): live there too, through the agent's select.
        state.activateWindow(first)
        #expect(state.agentSelectedTabID == nil)
        let front = await rig.call("topic_show", ["tab_id": id(rig.alphaWeb)])
        #expect(text(front) == AgentToolbox.stageShown, "got \(text(front))")
        #expect(state.shownTabIDs(in: first) == [rig.alphaWeb])
        #expect(rig.approvals.isEmpty)
    }

    /// R-24: `topic_show` in the front window puts a terminal on the stage without the owner
    /// going there: its held permission stays held, it doesn't take the keyboard, and a send is
    /// still refused.
    @Test func showInFrontWindowKeepsHeldPermission() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        let state = rig.state
        state.setWindowMode(.topics, in: nil)
        #expect(state.enterTopic(rig.alpha, in: nil) == .entered)
        state.putOnStage(rig.alphaWeb, in: nil)
        rig.hold(HeldRequestTests.permissionJSON(), tab: rig.alphaTerm)
        #expect(state.inbox.waitsOnPermission(tabID: rig.alphaTerm))
        let shown = await rig.call("topic_show", ["tab_id": id(rig.alphaTerm)])
        #expect(text(shown) == AgentToolbox.stageShown, "got \(text(shown))")
        #expect(rig.work.selectedTabID == rig.alphaTerm)
        #expect(state.topicMemory.places[rig.alpha]?.stageTabID == rig.alphaTerm)
        #expect(state.agentSelectedTabID == rig.alphaTerm) // so its view takes no keyboard
        #expect(state.inbox.waitsOnPermission(tabID: rig.alphaTerm))
        let send = await rig.call("topic_send", ["tab_id": id(rig.alphaTerm), "text": "1"])
        #expect(text(send) == waitsOnPermission)
        let key = await rig.call("topic_key", ["tab_id": id(rig.alphaTerm), "key": "escape"])
        #expect(text(key) == waitsOnPermission)
        #expect(rig.fakes[rig.alphaTerm]?.pasted.isEmpty == true)
        #expect(rig.fakes[rig.alphaTerm]?.keys.isEmpty == true)
    }

    /// R-24: the owner's own selection of the terminal still counts as going there and hands
    /// the held permission back, as before (also after an agent put it on the stage).
    @Test func ownerSelectionStillHandsBack() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        let state = rig.state
        state.setWindowMode(.topics, in: nil)
        #expect(state.enterTopic(rig.alpha, in: nil) == .entered)
        state.putOnStage(rig.alphaWeb, in: nil)
        rig.hold(HeldRequestTests.permissionJSON(), tab: rig.alphaTerm)
        _ = await rig.call("topic_show", ["tab_id": id(rig.alphaTerm)])
        #expect(state.inbox.waitsOnPermission(tabID: rig.alphaTerm))
        state.selectTab(rig.alphaTerm)
        #expect(state.agentSelectedTabID == nil)
        #expect(!state.inbox.waitsOnPermission(tabID: rig.alphaTerm))

        // Classic mode, a fresh hold: the owner's selectTab hands it back the same way.
        rig.hold(HeldRequestTests.permissionJSON(), tab: rig.classicTerm)
        #expect(state.inbox.waitsOnPermission(tabID: rig.classicTerm))
        state.setWindowMode(.classic, in: nil)
        state.selectTab(rig.classicTerm)
        #expect(!state.inbox.waitsOnPermission(tabID: rig.classicTerm))
    }

    /// R-24: the agent's own `close` of the stage tab in the front window must not hand a held
    /// permission back (the stage then moves to the terminal), and `topic_update {stage}` leaves
    /// the front window alone.
    @Test func agentActionsInFrontWindowKeepHeldPermission() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        let state = rig.state
        state.setWindowMode(.topics, in: nil)
        #expect(state.enterTopic(rig.alpha, in: nil) == .entered)
        state.putOnStage(rig.alphaWeb, in: nil)
        #expect(rig.work.selectedTabID == rig.alphaWeb)
        rig.hold(HeldRequestTests.permissionJSON(), tab: rig.alphaTerm)
        #expect(state.inbox.waitsOnPermission(tabID: rig.alphaTerm))
        rig.state.topicTools.updateWindow = 0
        _ = await rig.call("topic_update", ["stage": id(rig.alphaTerm)])
        #expect(rig.work.selectedTabID == rig.alphaWeb)
        #expect(state.inbox.waitsOnPermission(tabID: rig.alphaTerm))
        let closed = await rig.call("work.close", ["tab_id": id(rig.alphaWeb)])
        #expect(closed.isError != true, "got \(text(closed))")
        // R-24: the close's new selection (the terminal, back on the stage) is the agent's, not
        // the owner's: nothing is handed back, no keyboard, a send is still refused.
        #expect(rig.work.selectedTabID == rig.alphaTerm)
        #expect(state.agentSelectedTabID == rig.alphaTerm)
        #expect(state.inbox.waitsOnPermission(tabID: rig.alphaTerm), "selected now: \(String(describing: rig.work.selectedTabID))")
        let send = await rig.call("topic_send", ["tab_id": id(rig.alphaTerm), "text": "1"])
        #expect(text(send) == waitsOnPermission)
        #expect(rig.fakes[rig.alphaTerm]?.pasted.isEmpty == true)
    }

    /// Final review #1: `topic_update`'s `stage` (the leave note's "what comes first") applies on
    /// the next entry while no window shows the topic, as `topic_show` does. While a window still
    /// shows the topic (a leave by going to another app or idle), the owner's live view wins: the
    /// memory place is unchanged and the agent's stage is only in the file.
    @Test func updateStageAppliesOnReturnOnlyWhenNotShown() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        let state = rig.state
        rig.state.topicTools.updateWindow = 0
        state.setWindowMode(.topics, in: nil)
        #expect(state.enterTopic(rig.alpha, in: nil) == .entered)
        state.putOnStage(rig.alphaWeb, in: nil)
        #expect(state.stageTabID(in: nil) == rig.alphaWeb)

        // Shown: the agent's stage goes to the file, not the owner's live view.
        let shown = await rig.call("topic_update", ["stage": id(rig.alphaTerm)])
        #expect(text(shown) == "Saved.", "got \(text(shown))")
        #expect(state.topicMemory.places[rig.alpha]?.stageTabID == rig.alphaWeb)
        #expect(state.stageTabID(in: nil) == rig.alphaWeb)

        // Left (the window shows a tab in no topic): the agent's stage is remembered for the return.
        state.setWindowMode(.classic, in: nil)
        state.selectTab(rig.classicWeb)
        #expect(state.windowShowingTopic(rig.alpha) == nil)
        let left = await rig.call("topic_update", ["stage": id(rig.alphaTerm)])
        #expect(text(left) == "Saved.", "got \(text(left))")
        #expect(state.topicMemory.places[rig.alpha]?.stageTabID == rig.alphaTerm)
        state.setWindowMode(.topics, in: nil)
        #expect(state.enterTopic(rig.alpha, in: nil) == .entered)
        #expect(state.stageTabID(in: nil) == rig.alphaTerm)
    }

    /// One predicate with `list_tabs`: a page of the topic on a site the plugin is switched off
    /// for, and a note in the topic, are not the agent's (info leaves them out; show and stage refuse).
    @Test func switchedOffSiteAndNotesStayHidden() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        let offURL = URL(string: "https://off.test/secret")!
        var offPage = BrowserTab.web(offURL, title: "secret-off-title")
        offPage.folderID = rig.alphaFolder
        var note = BrowserTab.note(path: "Topic note.md")
        note.folderID = rig.alphaFolder
        rig.state.mutateSpace(rig.workID) { space in
            space.append(offPage)
            space.append(note)
            let site = try! #require(SiteInfo.site(of: offURL))
            var settings = space.settings(forSite: site)
            settings.disabledPlugins.insert(TopicToolsWorkspace.id)
            space.setSettings(settings, forSite: site)
        }
        let info = text(await rig.call("topic_info"))
        #expect(!info.contains("secret-off-title") && !info.contains(offPage.id.uuidString.lowercased()))
        #expect(!info.contains(note.id.uuidString.lowercased()))
        #expect(info.contains(rig.alphaWeb.uuidString.lowercased()))
        for tab in [offPage.id, note.id] {
            #expect(text(await rig.call("topic_show", ["tab_id": id(tab)])) == notInTopic)
            #expect(text(await rig.call("topic_update", ["stage": id(tab)])) == notInTopic)
        }
    }

    // MARK: - The topic's file

    @Test func updateWritesOnlyOwnTopic() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        let betaBefore = rig.file("beta.md")
        let result = await rig.call("topic_update", [
            "next": "Review\n## Sources\nPR 12", "holder": "Other", "waiting_on": "Ann", "left_off": "Ran the tests.",
            "stage": id(rig.alphaWeb), "sources": ["https://a.test/pr/12", "line\n# Forged"],
        ])
        #expect(result.isError != true && text(result) == "Saved.", "got \(text(result))")
        let alpha = rig.file("alpha.md")
        let file = ThreadFile(text: alpha)
        #expect(file.fields[.next] == "Review ## Sources PR 12")
        #expect(file.fields[.holder] == "other")
        #expect(file.fields[.waitingOn] == "Ann")
        #expect(file.fields[.stage] == rig.alphaWeb.uuidString)
        #expect(file.leftOff?.contains("Ran the tests.") == true)
        #expect(file.sources == ["https://a.test/pr/12", "line # Forged"])
        #expect(file.title == "alpha topic")
        #expect(alpha.contains("The owner's own line."))
        #expect(file.fields[.topic] == "true" && file.fields[.status] == "open")
        #expect(rig.file("beta.md") == betaBefore)
        // Logged with the field names, never the texts.
        let entry = try #require(rig.log().last)
        #expect(entry.tool == "topic_update" && entry.decision == "auto")
        #expect(!rig.logText().contains("Ran the tests."))
        // A stage outside the topic, a holder that isn't one: refused, nothing written.
        let before = rig.file("alpha.md")
        rig.state.topicTools.updateWindow = 0
        let foreign = await rig.call("topic_update", ["stage": id(rig.betaTerm)])
        #expect(text(foreign) == notInTopic)
        let holder = await rig.call("topic_update", ["holder": "boss"])
        #expect(text(holder) == "holder must be me, agent or other.")
        #expect(rig.file("alpha.md") == before)
    }

    /// `title` (owner correction, New Chat): renames the thread's `# heading`, its `folder` key and
    /// the topic's folder, with the folder's id written alongside; cleaned to one line of at most 60
    /// characters; logged by field name only; empty after cleaning is no change. The other topic's
    /// folder and file are untouched.
    @Test func updateTitleRenamesHeadingAndFolder() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        try await rig.untitleAlpha()
        let betaBefore = rig.file("beta.md")
        let betaName = rig.work.folder(rig.betaFolder)?.name
        let long = String(repeating: "x", count: 120)
        let result = await rig.call("topic_update", ["title": .string(" Fix the\n login\u{0007} bug \t" + long)])
        #expect(result.isError != true && text(result) == "Saved.", "got \(text(result))")
        let file = ThreadFile(text: rig.file("alpha.md"))
        let title = try #require(file.title)
        #expect(title.hasPrefix("Fix the login bug x"))
        #expect(title.count == 60)
        #expect(!title.contains("\n") && !title.contains("\u{0007}"))
        #expect(file.fields[.folder] == title)
        #expect(file.fields[.folderID] == rig.alphaFolder.uuidString)
        #expect(rig.work.folder(rig.alphaFolder)?.name == title)
        #expect(rig.file("beta.md") == betaBefore)
        #expect(rig.work.folder(rig.betaFolder)?.name == betaName)
        // The topic is still the same topic on the same folder.
        await rig.state.threads.rescan()
        #expect(rig.state.threads.threads.first { $0.id == rig.alpha }?.title == title)
        // Logged with the field name only.
        let entry = try #require(rig.log().last)
        #expect(entry.tool == "topic_update")
        #expect(!rig.logText().contains("login bug"))
        // Empty after cleaning: nothing to update, nothing written.
        rig.state.topicTools.updateWindow = 0
        let before = rig.file("alpha.md")
        let empty = await rig.call("topic_update", ["title": " \n\t "])
        #expect(text(empty) == "Nothing to update.")
        #expect(rig.file("alpha.md") == before)
        #expect(rig.work.folder(rig.alphaFolder)?.name == title)
        // Named now: a second title is refused, and so is the whole call (its next too).
        let again = await rig.call("topic_update", ["title": "Another name", "next": "n2"])
        #expect(again.isError == true && text(again) == AgentToolbox.titleRefused, "got \(text(again))")
        #expect(rig.file("alpha.md") == before)
        #expect(rig.work.folder(rig.alphaFolder)?.name == title)
    }

    /// Ruling: the agent may rename only an untitled chat. A topic with a name of its own (the rig's
    /// "alpha topic") refuses `title` and the rest of that call; nothing is written or renamed.
    @Test func updateTitleRefusedForANamedTopic() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        let before = rig.file("alpha.md")
        let folderName = rig.work.folder(rig.alphaFolder)?.name
        let result = await rig.call("topic_update", ["title": "Hijack", "next": "n"])
        #expect(result.isError == true && text(result) == AgentToolbox.titleRefused, "got \(text(result))")
        #expect(rig.file("alpha.md") == before)
        #expect(rig.work.folder(rig.alphaFolder)?.name == folderName)
        // Without a title the same call goes through.
        #expect(text(await rig.call("topic_update", ["next": "n"])) == "Saved.")
    }

    /// CRITICAL (review): a title must never move the topic, or its agent's scope, to another folder.
    /// A name-only topic (no `folder-id`) titled with the name of another folder stays on its own
    /// folder (its id is written with the name), and the other folder is left alone.
    @Test func updateTitleNeverMovesTheTopicToAnotherFolder() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        try await rig.untitleAlpha(nameOnly: true)
        #expect(rig.state.topicScopeFolder(rig.alpha, spaceID: rig.workID) == rig.alphaFolder)
        let other = Folder(name: "Other place")
        rig.state.mutateSpace(rig.workID) { $0.folders.append(other) }
        let result = await rig.call("topic_update", ["title": "Other place"])
        #expect(result.isError != true && text(result) == "Saved.", "got \(text(result))")
        let file = ThreadFile(text: rig.file("alpha.md"))
        #expect(file.fields[.folderID] == rig.alphaFolder.uuidString)
        #expect(file.fields[.folder] == "Other place")
        await rig.state.threads.rescan()
        let thread = try #require(rig.state.threads.threads.first { $0.id == rig.alpha })
        #expect(thread.pointer == .resolved(spaceID: rig.workID, folderID: rig.alphaFolder))
        #expect(rig.state.topicScopeFolder(rig.alpha, spaceID: rig.workID) == rig.alphaFolder)
        #expect(rig.work.folder(rig.alphaFolder)?.name == "Other place")
        let otherNow = try #require(rig.work.folder(other.id))
        #expect(otherNow.name == "Other place" && otherNow.parentID == other.parentID)
    }

    /// A title merged within the 10 s window renames the folder when the merged write lands.
    @Test func updateTitleMergedRenamesFolderOnFlush() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        try await rig.untitleAlpha()
        rig.state.topicTools.updateWindow = 0.5
        #expect(text(await rig.call("topic_update", ["next": "one"])) == "Saved.")
        #expect(text(await rig.call("topic_update", ["title": "Renamed later"])) == AgentToolbox.updateMerged)
        #expect(rig.work.folder(rig.alphaFolder)?.name != "Renamed later")
        try await waitUntil("the merged write") { rig.work.folder(rig.alphaFolder)?.name == "Renamed later" }
        #expect(ThreadFile(text: rig.file("alpha.md")).title == "Renamed later")
    }

    @Test func updateMergesWithin10s() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        rig.state.topicTools.updateWindow = 0.5
        #expect(text(await rig.call("topic_update", ["next": "one"])) == "Saved.")
        #expect(ThreadFile(text: rig.file("alpha.md")).fields[.next] == "one")
        let second = await rig.call("topic_update", ["next": "two", "holder": "agent"])
        #expect(text(second) == AgentToolbox.updateMerged, "got \(text(second))")
        _ = await rig.call("topic_update", ["next": "three"])
        // Not yet written.
        #expect(ThreadFile(text: rig.file("alpha.md")).fields[.next] == "one")
        try await waitUntil("the merged write") { ThreadFile(text: rig.file("alpha.md")).fields[.next] == "three" }
        #expect(ThreadFile(text: rig.file("alpha.md")).fields[.holder] == "agent")
    }

    @Test func updateRefusedForClosedTopic() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        rig.state.topicTools.updateWindow = 0.4
        #expect(text(await rig.call("topic_update", ["next": "one"])) == "Saved.")
        // A merged write waits; the topic closes meanwhile: it is dropped.
        #expect(text(await rig.call("topic_update", ["next": "after close"])) == AgentToolbox.updateMerged)
        await rig.state.closeTopic(rig.alpha)?.value
        let closed = rig.threadsFolder.appending(path: "Closed/alpha.md")
        let closedText = try String(contentsOf: closed, encoding: .utf8)
        #expect(closedText.contains("status: closed"))
        try await Task.sleep(for: .milliseconds(900))
        #expect(try String(contentsOf: closed, encoding: .utf8) == closedText)
        // Any call now: a tool that doesn't exist for this connection, nothing written.
        let after = await rig.call("topic_update", ["next": "x"])
        #expect(text(after) == unknown("topic_update"))
        #expect(try String(contentsOf: closed, encoding: .utf8) == closedText)
    }

    // MARK: - Read-only

    // MARK: - Badges and keep (plan 3)

    /// `badges` lands on the topic's own tabs only: a tab of another topic, one outside every
    /// topic and a tab that doesn't exist are left out, the rest applied at once (no 10 s merge,
    /// nothing in the file).
    @Test func topicUpdateSetsBadgesOnTopicTabsOnly() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        let before = rig.file("alpha.md")
        let result = await rig.call("topic_update", ["badges": .object([
            rig.alphaWeb.uuidString.lowercased(): .int(2), rig.alphaTerm.uuidString: .int(500),
            rig.betaTerm.uuidString: .int(3), rig.classicWeb.uuidString: .int(1), UUID().uuidString: .int(4),
            "not-a-tab": .int(1),
        ])])
        #expect(result.isError != true && text(result) == "Saved.", "got \(text(result))")
        #expect(rig.state.topicMemory.badges[rig.alpha] == [rig.alphaWeb: 2, rig.alphaTerm: 99])
        #expect(rig.state.topicMemory.badges[rig.beta] == nil)
        #expect(rig.file("alpha.md") == before)
        // Applied at once, also right after a file write (no merge), and 0 clears.
        let next = await rig.call("topic_update", ["next": "Look"])
        #expect(text(next) == "Saved.")
        let again = await rig.call("topic_update", ["badges": .object([rig.alphaWeb.uuidString: .int(0)])])
        #expect(text(again) == "Saved.", "got \(text(again))")
        #expect(rig.state.topicMemory.badges[rig.alpha] == [rig.alphaTerm: 99])
        // The strip, topic_info and the plugin's items carry the badge.
        let info = text(await rig.call("topic_info"))
        #expect(info.contains("\"badge\""), "got \(info)")
        let items = try #require(rig.state.topicCardItems(rig.alpha, pluginID: TopicToolsWorkspace.id))
        #expect(items.first { $0.tabID == rig.alphaTerm }?.badge == 99)
        #expect(items.first { $0.tabID == rig.alphaWeb }?.badge == nil)
        // A count that isn't a whole number refuses the call.
        let bad = await rig.call("topic_update", ["badges": .object([rig.alphaWeb.uuidString: .string("lots")])])
        #expect(bad.isError == true)
        let entry = try #require(rig.log().last { $0.tool == "topic_update" && $0.decision == "auto" })
        #expect(entry.args["fields"] == "badges")
    }

    /// `keep` clears `isOneOff` on the named one-off pages of this topic only.
    @Test func keepClearsOneOff() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        rig.state.mutateSpace(rig.workID) { space in
            for index in space.tabs.indices where [rig.alphaWeb, rig.classicWeb].contains(space.tabs[index].id) {
                space.tabs[index].isOneOff = true
            }
        }
        let result = await rig.call("topic_update", ["keep": [id(rig.alphaWeb), id(rig.classicWeb), "nope"]])
        #expect(result.isError != true && text(result) == "Saved.", "got \(text(result))")
        #expect(rig.work.tab(rig.alphaWeb)?.isOneOff == false)
        #expect(rig.work.tab(rig.classicWeb)?.isOneOff == true)
        let info = text(await rig.call("topic_info"))
        #expect(!info.contains("one_off"))
    }

    /// `topic_update` stays refused in a read-only Space, badges and keep too: nothing changes.
    @Test func badgesRefusedInReadOnly() async throws {
        let rig = try await Rig(policy: .readOnly)
        defer { rig.tearDown() }
        rig.state.mutateSpace(rig.workID) { space in
            if let index = space.tabs.firstIndex(where: { $0.id == rig.alphaWeb }) { space.tabs[index].isOneOff = true }
        }
        let result = await rig.call("topic_update", ["badges": .object([rig.alphaWeb.uuidString: .int(2)]),
                                                     "keep": [id(rig.alphaWeb)]])
        #expect(result.isError == true && text(result) == AgentApprovalRules.readOnlyReason, "got \(text(result))")
        #expect(rig.state.topicMemory.badges[rig.alpha] == nil)
        #expect(rig.work.tab(rig.alphaWeb)?.isOneOff == true)
    }

    /// The owner putting a tab on the stage (a pill, back/forward, selecting it in the classic
    /// topic view) clears its badge; the agent's `topic_show` doesn't.
    @Test func ownerStagingClearsBadge() async throws {
        let rig = try await Rig()
        defer { rig.tearDown() }
        let state = rig.state
        func badge(_ tab: UUID) async {
            let result = await rig.call("topic_update", ["badges": .object([tab.uuidString: .int(2)])])
            #expect(text(result) == "Saved.", "got \(text(result))")
        }
        state.setWindowMode(.topics, in: nil)
        #expect(state.enterTopic(rig.alpha, in: nil) == .entered)
        await badge(rig.alphaWeb)
        await badge(rig.alphaTerm)
        // The agent's select in the front window: on the stage, badge kept.
        let shown = await rig.call("topic_show", ["tab_id": id(rig.alphaWeb)])
        #expect(text(shown) == AgentToolbox.stageShown)
        #expect(state.shownTabIDs(in: state.frontWindowID) == [rig.alphaWeb])
        #expect(state.topicMemory.badges[rig.alpha]?[rig.alphaWeb] == 2)
        // A pill: gone.
        state.putOnStage(rig.alphaWeb, in: nil)
        #expect(state.topicMemory.badges[rig.alpha]?[rig.alphaWeb] == nil)
        #expect(state.topicMemory.badges[rig.alpha]?[rig.alphaTerm] == 2)
        // Back/forward: the stage the owner comes back to.
        state.putOnStage(rig.alphaTerm, in: nil)
        await badge(rig.alphaTerm)
        #expect(state.enterTopic(rig.beta, in: nil) == .entered)
        #expect(state.topicMemory.badges[rig.alpha]?[rig.alphaTerm] == 2)
        state.topicBack(in: nil)
        #expect(state.stageTabID(in: nil) == rig.alphaTerm)
        #expect(state.topicMemory.badges[rig.alpha]?[rig.alphaTerm] == nil)
        // Classic: selecting the tab (the sidebar) in the classic topic view.
        state.setWindowMode(.classic, in: nil)
        await badge(rig.alphaWeb)
        state.selectTab(rig.alphaWeb)
        #expect(state.topicMemory.badges[rig.alpha]?[rig.alphaWeb] == nil)
        // The agent's select in classic keeps it.
        await badge(rig.alphaTerm)
        let again = await rig.call("topic_show", ["tab_id": id(rig.alphaTerm)])
        #expect(text(again) == AgentToolbox.stageShown, "got \(text(again))")
        #expect(state.topicMemory.badges[rig.alpha]?[rig.alphaTerm] == 2)
    }

    @Test func readOnlySpaceRefusesTopicActions() async throws {
        let rig = try await Rig(policy: .readOnly)
        defer { rig.tearDown() }
        let reason = AgentApprovalRules.readOnlyReason
        let tabCount = rig.work.tabs.count
        let before = rig.file("alpha.md")
        for (tool, args) in [("topic_send", ["tab_id": id(rig.alphaTerm), "text": "ls"]),
                             ("topic_key", ["tab_id": id(rig.alphaTerm), "key": "escape"]),
                             ("topic_start_terminal", ["command": "ls"]),
                             ("topic_close_terminal", ["tab_id": id(rig.alphaTerm)]),
                             ("topic_show", ["tab_id": id(rig.alphaWeb)]),
                             ("topic_update", ["next": "x"])] as [(String, [String: Value])] {
            let result = await rig.call(tool, args)
            #expect(result.isError == true && text(result) == reason, "\(tool): \(text(result))")
        }
        let fake = try #require(rig.fakes[rig.alphaTerm])
        #expect(fake.pasted.isEmpty && fake.keys.isEmpty)
        #expect(rig.work.tabs.count == tabCount)
        #expect(rig.file("alpha.md") == before)
        #expect(rig.state.topicMemory.places[rig.alpha]?.stageTabID == nil)
        // Reads still work.
        fake.rows = ["$ make", "ok"]
        let read = text(await rig.call("topic_read_terminal", ["tab_id": id(rig.alphaTerm)]))
        #expect(read.contains("ok") && read.contains("untrusted"))
        let info = text(await rig.call("topic_info"))
        #expect(info.contains("alpha topic") && info.contains(rig.alphaWeb.uuidString.lowercased()))
        #expect(!info.contains(rig.betaTerm.uuidString.lowercased()) && !info.contains(rig.classicTerm.uuidString.lowercased()))
        #expect(info.contains("untrusted"))
    }
}
}
