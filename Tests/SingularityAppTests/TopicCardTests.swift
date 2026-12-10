import AppKit
import Foundation
import ImageIO
import Testing
@testable import Singularity
import SingularityCore

private let repoRoot = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let bunPath = repoRoot.appending(path: "Vendor/bun/bun")
private let hostScript = repoRoot.appending(path: "Resources/plugin-host/host.ts")
private let hasBun = FileManager.default.isExecutableFile(atPath: bunPath.path)
private let echoProgram = repoRoot.appending(path: "Tests/SingularityCoreTests/Fixtures/echo-program.sh")

/// A plugins folder with "topiccards" (`topics`, a panel page, the program `fixture` =
/// `echo-program.sh`, never started). Its background keeps every
/// `singularity.topic.onChange` event and answers page messages by calling the topic API:
/// `{items: topic}`, `{card: tab}`, `{stage: [topic, tab]}`, `{context: topic}`,
/// `{report: topic, list}` and `{changes: true}` (the events so far).
private struct TopicCardWorkspace {
    static let id = "topiccards"
    let root: URL
    let program: URL
    var paths: Paths { Paths(root: root) }
    var plugin: URL { paths.pluginsDirectory.appending(path: Self.id, directoryHint: .isDirectory) }

    init() throws {
        root = URL(filePath: "/private/tmp/sg-tcd-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        program = root.appending(path: "fixture-program")
        let plugin = Paths(root: root).pluginsDirectory.appending(path: Self.id, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)
        func write(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: plugin.appending(path: path)) }
        try write("plugin.json", """
            {"id": "topiccards", "name": "Topic Cards Fixture", "version": "1.0.0", "description": "A test plugin.",
             "author": "Tests", "background": "background.ts",
             "panel": {"page": "panel.html", "title": "Topic Agent"},
             "permissions": {"programs": ["fixture"], "browser": true, "topics": true}}
            """)
        try write("panel.html", "<!doctype html><html><head><title>t</title></head><body></body></html>")
        try write("background.ts", """
            import { singularity } from "singularity";
            const changes: unknown[] = [];
            singularity.topic.onChange((change) => { changes.push(change); });
            singularity.onPageMessage(async ({ payload }) => {
              const p = payload as any;
              if (typeof p.items === "string") return await singularity.topic.items(p.items);
              if (typeof p.card === "string") return await singularity.topic.card(p.card);
              if (Array.isArray(p.stage)) return await singularity.topic.stage(p.stage[0], p.stage[1]);
              if (typeof p.context === "string") return await singularity.topic.context(p.context);
              if (Array.isArray(p.resolve)) return await singularity.topic.resolvePath(p.resolve[0], p.resolve[1]);
              if (typeof p.projectFiles === "string") return await singularity.topic.projectFiles(p.projectFiles);
              if (typeof p.report === "string") return await singularity.topic.reportConnectors(p.report, p.list);
              if (p.changes) return { changes };
              return { unknown: true };
            });
            """)
        try FileManager.default.copyItem(at: echoProgram, to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
    }

    private struct NotReady: Error, CustomStringConvertible { let description: String }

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
/// The topic plugin's card data (plan 2, Task 7): `singularity.topic.items`, `.card`, `.stage`,
/// `.context`, `.reportConnectors` and `.onChange`, under the real Bun host. Terminals are
/// `FakeTerminal`s, pictures come from a fake snapshot provider, and no window is ever made key.
@MainActor
@Suite(.serialized, .enabled(if: hasBun, "Vendor/bun/bun is missing (run scripts/fetch-bun.sh)"))
struct TopicCardTests {
    static let clock = Date(timeIntervalSince1970: 1_800_000_000)
    private let id = TopicCardWorkspace.id

    /// A clock the test moves (the card limit reads the manager's `now`).
    final class Clock: @unchecked Sendable { var now = Date() }

    @MainActor fileprivate struct Rig {
        let ws: TopicCardWorkspace
        let appRoot: URL
        let manager: PluginManager
        let state: AppState
        let workID: UUID
        /// t0 (alpha) and t1 (beta), in Work.
        let alpha: UUID, beta: UUID
        let alphaWeb: UUID, alphaTerm: UUID, alphaNote: UUID, betaWeb: UUID, looseWeb: UUID
        let fake: FakeTerminal
        let clock: Clock
        var work: Space { state.space(workID)! }
    }

    private func makeRig(policy: AgentPolicy = .ask) async throws -> Rig {
        MainRunLoopGuard.start
        let ws = try TopicCardWorkspace()
        try ws.approve()
        let appRoot = TestAppState.makeRoot()
        let fm = FileManager.default
        let store = SpaceStore(paths: Paths(root: appRoot))
        var work = Space(name: "Work", slug: "work", colorHex: "#5E81F4", workingDirectory: "~")
        work.topicsEnabled = true
        work.agentPolicy = policy
        work.topicConnectors = ["https://mcp.linear.app/*"]
        let alphaFolder = Folder(name: "Alpha"), betaFolder = Folder(name: "Beta")
        work.folders = [alphaFolder, betaFolder]
        work.append(.web(URL(string: "about:blank")!, title: "loose"))
        let looseWeb = work.tabs.last!.id
        var alphaWeb = BrowserTab.web(URL(string: "https://pr.test/3004")!, title: "PR 3004 \u{202E}review")
        alphaWeb.folderID = alphaFolder.id
        var alphaTerm = BrowserTab.terminal(workingDirectory: "~")
        alphaTerm.title = "claude"
        alphaTerm.folderID = alphaFolder.id
        var alphaNote = BrowserTab.note(path: "Alpha.md")
        alphaNote.folderID = alphaFolder.id
        var betaWeb = BrowserTab.web(URL(string: "https://beta.test/")!, title: "beta page")
        betaWeb.folderID = betaFolder.id
        for tab in [alphaWeb, alphaTerm, alphaNote, betaWeb] { work.append(tab) }
        work.selectedTabID = looseWeb
        try store.save(work)
        try store.save(AppStateFile(spaceOrder: [work.id], selectedSpaceID: work.id))

        let threads = appRoot.appending(path: "threads", directoryHint: .isDirectory)
        try fm.createDirectory(at: threads, withIntermediateDirectories: true)
        func thread(_ name: String, folder: Folder) throws -> UUID {
            let id = UUID()
            let fields: [ThreadKey: String] = [.id: id.uuidString, .status: "open", .topic: "true", .space: work.name,
                                               .spaceID: work.id.uuidString, .folder: folder.name,
                                               .folderID: folder.id.uuidString,
                                               .moved: OverviewModel.stamp(Self.clock), .created: OverviewModel.stamp(Self.clock)]
            let text = try #require(ThreadFile.apply(ThreadPatch(set: fields), to: ""))
            try Data((text + "\n# \(name)\n").utf8).write(to: threads.appending(path: "\(name).md"))
            return id
        }
        let alpha = try thread("alpha", folder: alphaFolder)
        let beta = try thread("beta", folder: betaFolder)

        let clock = Clock()
        let manager = PluginManager(paths: ws.paths, runtime: bunPath, host: hostScript,
                                    programs: .live(environment: [:], loginPath: { "/usr/bin:/bin" }))
        manager.now = { clock.now }
        let state = TestAppState.make(root: appRoot, plugins: manager)
        state.closeWelcome()
        let fake = FakeTerminal()
        state.terminalHandleOverride = { tab in tab == alphaTerm.id ? fake : nil }
        state.threads.now = { Self.clock }
        state.inbox.appIsActive = { false }
        state.inbox.windowIsKey = { false }
        state.inbox.pluginPageOnScreen = { _ in false }
        state.inbox.onArrival = { _ in }
        state.inbox.onChange = {}
        state.inbox.requestAttention = {}
        // A hook request counts as coming from the tab's shell.
        state.inbox.tabShellPID = { _ in getpid() }
        await state.threads.rescan()
        manager.start()
        try await waitUntil("the plugin to run", limit: .seconds(20)) { manager.plugin(id)?.runState == .running }
        state.setWindowMode(.topics, in: nil)
        return Rig(ws: ws, appRoot: appRoot, manager: manager, state: state, workID: work.id, alpha: alpha, beta: beta,
                   alphaWeb: alphaWeb.id, alphaTerm: alphaTerm.id, alphaNote: alphaNote.id, betaWeb: betaWeb.id,
                   looseWeb: looseWeb, fake: fake, clock: clock)
    }

    private func finish(_ rig: Rig) {
        rig.state.inbox.handBackAllHeld()
        rig.manager.terminateAll()
        TestAppState.shutDown(rig.state)
        try? FileManager.default.removeItem(at: rig.appRoot)
        rig.ws.remove()
    }

    /// Enters `topic` in the front window, so the plugin has its page (the stream column makes it).
    private func enter(_ rig: Rig, _ topic: UUID) {
        #expect(rig.state.enterTopic(topic, in: nil) == .entered)
        guard case .page = rig.state.topicStreamContent(topic, in: nil) else {
            Issue.record("no page for the topic: \(rig.state.topicStreamContent(topic, in: nil))")
            return
        }
        #expect(rig.manager.showsTopicPage(id, topic: topic))
    }

    /// Asks the background, which calls `singularity.topic.*` and answers with what it got.
    private func ask(_ rig: Rig, _ payload: [String: JSONValue]) async -> [String: JSONValue] {
        let reply = await rig.manager.sendFromPanel(pluginID: id, payload: .object(payload))
        guard case .object(let fields)? = reply else {
            Issue.record("no answer: \(String(describing: reply))")
            return [:]
        }
        return fields
    }

    private func s(_ id: UUID) -> JSONValue { .string(id.uuidString.lowercased()) }
    private func refusal(_ why: String) -> [String: JSONValue] { ["ok": .bool(false), "error": .string(why)] }

    private func card(_ rig: Rig, _ tab: UUID) async -> [String: JSONValue] {
        let answer = await ask(rig, ["card": s(tab)])
        if case .object(let card)? = answer["card"] { return card }
        return answer
    }

    /// A plain 1280 × 800 picture, as a page's snapshot.
    private static func picture() -> CGImage {
        let context = CGContext(data: nil, width: 1280, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.1, green: 0.5, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1280, height: 800))
        return context.makeImage()!
    }

    // MARK: - Items

    @Test(.timeLimit(.minutes(2))) func itemsAreTheTopicsStripForAShownPage() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        // No page for alpha yet.
        #expect(await ask(rig, ["items": s(rig.alpha)]) == refusal("no page for this topic"))
        enter(rig, rig.alpha)
        let answer = await ask(rig, ["items": s(rig.alpha)])
        #expect(answer["ok"] == .bool(true))
        // The note is left out (agents never see notes); titles cleaned; a terminal has its state.
        #expect(answer["items"] == .array([
            .object(["tabID": s(rig.alphaWeb), "kind": .string("web"), "title": .string("PR 3004 review")]),
            .object(["tabID": s(rig.alphaTerm), "kind": .string("terminal"), "title": .string("claude"),
                     "state": .string("unknown")]),
        ]))
        #expect(await ask(rig, ["items": s(rig.beta)]) == refusal("no page for this topic"))
        #expect(await ask(rig, ["items": s(UUID())]) == refusal("not a topic"))
        #expect(await ask(rig, ["items": .string("nonsense")]) == refusal("not a topic"))
    }

    // MARK: - Cards

    @Test(.timeLimit(.minutes(2))) func terminalCardHasLast12CleanRows() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        enter(rig, rig.alpha)
        rig.fake.rows = (1...30).map { "line \($0)" } + ["\u{1B}[1mbold\u{1B}[0m \u{202E}x\u{0007}", "", ""]
        let card = await self.card(rig, rig.alphaTerm)
        #expect(card["kind"] == .string("terminal"))
        #expect(card["title"] == .string("claude"))
        #expect(card["state"] == .string("unknown"))
        let rows: [JSONValue] = (20...30).map { .string("line \($0)") } + [.string("bold x")]
        #expect(card["rows"] == .array(rows))
        // A terminal that isn't running shows no rows.
        rig.clock.now += 2
        rig.fake.isRunning = false
        #expect(await self.card(rig, rig.alphaTerm)["rows"] == .array([]))
    }

    @Test(.timeLimit(.minutes(2))) func pageCardHasAFittedPicture() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        enter(rig, rig.alpha)
        var asked: [UUID] = []
        rig.state.topicCards.snapshotOverride = { tab in asked.append(tab); return Self.picture() }
        let card = await self.card(rig, rig.alphaWeb)
        #expect(asked == [rig.alphaWeb])
        #expect(card["kind"] == .string("page"))
        #expect(card["title"] == .string("PR 3004 review"))
        #expect(card["host"] == .string("pr.test"))
        guard case .string(let base64)? = card["jpeg"], let jpeg = Data(base64Encoded: base64),
              let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            Issue.record("no picture: \(card)")
            return
        }
        #expect(jpeg.count <= 60_000)
        #expect(image.width == 480 && image.height == 300)
        // No picture to be had: the card still comes, without one.
        rig.clock.now += 2
        rig.state.topicCards.snapshotOverride = { _ in nil }
        let bare = await self.card(rig, rig.alphaWeb)
        #expect(bare["kind"] == .string("page") && bare["jpeg"] == nil)
    }

    @Test(.timeLimit(.minutes(2))) func cardRefusedForTabOutsideShownTopics() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        rig.state.topicCards.snapshotOverride = { _ in Self.picture() }
        // Before any page is shown: nothing.
        #expect(await ask(rig, ["card": s(rig.alphaWeb)]) == refusal("That tab is not in this topic."))
        enter(rig, rig.alpha)
        #expect(await card(rig, rig.alphaWeb)["kind"] == .string("page"))
        // Beta's page isn't shown; a tab in no topic, a note, a tab that doesn't exist, nonsense.
        for tab in [rig.betaWeb, rig.looseWeb, rig.alphaNote, UUID()] {
            #expect(await ask(rig, ["card": s(tab)]) == refusal("That tab is not in this topic."))
        }
        #expect(await ask(rig, ["card": .string("x")]) == refusal("That tab is not in this topic."))
        // A page on a site the owner switched the plugin off for.
        rig.clock.now += 2
        rig.state.mutateSpace(rig.workID) { space in
            let site = SiteInfo.site(of: URL(string: "https://pr.test/3004"))!
            var settings = space.settings(forSite: site)
            settings.disabledPlugins.insert(TopicCardWorkspace.id)
            space.setSettings(settings, forSite: site)
        }
        #expect(await ask(rig, ["card": s(rig.alphaWeb)]) == refusal("That tab is not in this topic."))
        // Beta shown too: its tab now has a card.
        enter(rig, rig.beta)
        #expect(await card(rig, rig.betaWeb)["title"] == .string("beta page"))
        // A tab moved out of the topic within the second: refused, not the kept answer.
        rig.state.mutateSpace(rig.workID) { $0.moveTab(rig.betaWeb, to: .open, atRow: .max) }
        #expect(await ask(rig, ["card": s(rig.betaWeb)]) == refusal("That tab is not in this topic."))
    }

    @Test(.timeLimit(.minutes(2))) func cardRateLimited() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        enter(rig, rig.alpha)
        var shots = 0
        rig.state.topicCards.snapshotOverride = { _ in shots += 1; return Self.picture() }
        let first = await ask(rig, ["card": s(rig.alphaWeb)])
        rig.clock.now += 0.5
        rig.state.mutateSpace(rig.workID) { space in
            if let i = space.tabs.firstIndex(where: { $0.id == rig.alphaWeb }) { space.tabs[i].title = "renamed" }
        }
        let second = await ask(rig, ["card": s(rig.alphaWeb)])
        #expect(shots == 1)
        #expect(second == first)
        // Another tab has its own second.
        rig.fake.rows = ["a"]
        #expect(await card(rig, rig.alphaTerm)["rows"] == .array([.string("a")]))
        // A second later: a new card.
        rig.clock.now += 0.6
        let third = await card(rig, rig.alphaWeb)
        #expect(shots == 2)
        #expect(third["title"] == .string("renamed"))
    }

    // MARK: - The stage

    @Test(.timeLimit(.minutes(2))) func stageFromCard() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        enter(rig, rig.alpha)
        rig.state.closeStage(in: nil)
        #expect(await ask(rig, ["stage": .array([s(rig.alpha), s(rig.alphaWeb)])]) == ["ok": .bool(true), "shown": .bool(true)])
        #expect(rig.work.selectedTabID == rig.alphaWeb)
        #expect(rig.state.stageIsOpen(in: nil))
        // The plugin's selection, not the owner's: no keyboard.
        #expect(rig.state.agentSelectedTabID == rig.alphaWeb)
        // Logged as topic_show is.
        let entry = try #require(AgentLogStore(file: rig.state.paths.agentLogFile("work")).loadRecent().last)
        #expect(entry.tool == "topic.stage" && entry.decision == "auto" && entry.ok && entry.tabID == rig.alphaWeb)
        #expect(entry.client.contains("Topic Cards Fixture"))
        // Only the topic's own tabs.
        for tab in [rig.betaWeb, rig.looseWeb, rig.alphaNote, UUID()] {
            #expect(await ask(rig, ["stage": .array([s(rig.alpha), s(tab)])]) == refusal("That tab is not in this topic."))
        }
        #expect(await ask(rig, ["stage": .array([s(rig.beta), s(rig.alphaWeb)])]) == refusal("That tab is not in this topic."))
        #expect(await ask(rig, ["stage": .array([s(UUID()), s(rig.alphaWeb)])]) == refusal("not a topic"))
        #expect(rig.work.selectedTabID == rig.alphaWeb)
        // A topic no window shows: remembered for when it is entered (no page needed).
        #expect(await ask(rig, ["stage": .array([s(rig.beta), s(rig.betaWeb)])]) == ["ok": .bool(true), "shown": .bool(false)])
        #expect(rig.work.selectedTabID == rig.alphaWeb)
        #expect(rig.state.topicMemory.places[rig.beta]?.stageTabID == rig.betaWeb)
    }

    @Test(.timeLimit(.minutes(2))) func stageFromCardKeepsHeldPermission() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        enter(rig, rig.alpha)
        rig.state.putOnStage(rig.alphaWeb, in: nil)
        let connection = HeldRequestTests.FakeConnection()
        rig.state.inbox.hookArrived(tabID: rig.alphaTerm, hookInput: Data(HeldRequestTests.permissionJSON().utf8),
                                    connection: connection)
        #expect(rig.state.inbox.waitsOnPermission(tabID: rig.alphaTerm))
        // The page puts the waiting terminal on the stage: it is shown, but the owner didn't go
        // there, so the held permission stays held (R-24).
        #expect(await ask(rig, ["stage": .array([s(rig.alpha), s(rig.alphaTerm)])])["ok"] == .bool(true))
        #expect(rig.work.selectedTabID == rig.alphaTerm)
        #expect(rig.state.agentSelectedTabID == rig.alphaTerm)
        #expect(rig.state.inbox.waitsOnPermission(tabID: rig.alphaTerm))
        _ = connection
    }

    @Test(.timeLimit(.minutes(2))) func concurrentCardsShareOneSnapshot() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        enter(rig, rig.alpha)
        var shots = 0
        rig.state.topicCards.snapshotOverride = { _ in
            shots += 1
            // Slow, so the other asks arrive while this one is out.
            try? await Task.sleep(for: .milliseconds(200))
            return Self.picture()
        }
        // Five asks at once from the plugin: one snapshot, one answer for all.
        let answers = await withTaskGroup(of: [String: JSONValue].self) { group in
            for _ in 0..<5 { group.addTask { await self.ask(rig, ["card": self.s(rig.alphaWeb)]) } }
            var all: [[String: JSONValue]] = []
            for await answer in group { all.append(answer) }
            return all
        }
        #expect(shots == 1)
        #expect(answers.count == 5)
        #expect(answers.allSatisfy { $0["ok"] == .bool(true) })
        #expect(answers.allSatisfy { $0 == answers[0] })
    }

    @Test(.timeLimit(.minutes(2))) func stageRefusedInReadOnlySpace() async throws {
        let rig = try await makeRig(policy: .readOnly)
        defer { finish(rig) }
        enter(rig, rig.alpha)
        let selected = rig.work.selectedTabID
        // The same answer as topic_show's.
        #expect(await ask(rig, ["stage": .array([s(rig.alpha), s(rig.alphaTerm)])])
                == refusal(AgentApprovalRules.readOnlyReason))
        #expect(rig.work.selectedTabID == selected)
        #expect(rig.state.agentSelectedTabID == nil)
        let log = AgentLogStore(file: rig.state.paths.agentLogFile("work")).loadRecent()
        let entry = try #require(log.last)
        #expect(entry.tool == "topic.stage" && entry.decision == "readonly" && !entry.ok)
        #expect(entry.tabID == rig.alphaTerm)
    }

    // MARK: - Context and connectors (R-2)

    @Test(.timeLimit(.minutes(2))) func contextAndReportedConnectors() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        // No page needed.
        let answer = await ask(rig, ["context": s(rig.alpha)])
        #expect(answer["ok"] == .bool(true))
        guard case .object(let context)? = answer["context"] else {
            Issue.record("no context: \(answer)")
            return
        }
        #expect(context["title"] == .string("alpha"))
        #expect(context["spaceSlug"] == .string("work"))
        #expect(context["connectors"] == .array([.string("https://mcp.linear.app/*")]))
        // No project on the folder: the topic's own work folder (R-39), as its program starts there.
        let data = try PluginProcess.realPath(rig.ws.paths.pluginsDataDirectory(id))
        #expect(context["cwd"] == .string(data + "/topics/" + rig.alpha.uuidString.lowercased() + "/work"))
        // R-41: no roots are handed out; the app answers inside or not (`resolvePath`).
        #expect(context["threadsFolder"] == nil)
        #expect(context["configFolder"] == nil)
        #expect(await ask(rig, ["context": s(UUID())]) == refusal("not a topic"))

        let list: JSONValue = .array([
            .object(["name": .string("Linear"), "url": .string("https://mcp.linear.app/sse")]),
            .object(["name": .string("Linear 2"), "url": .string("https://mcp.linear.app/sse")]),
            .object(["name": .string("Bad"), "url": .string("javascript:alert(1)")]),
            .object(["name": .string("Two\nlines"), "url": .string("http://localhost:3000/mcp")]),
        ])
        #expect(await ask(rig, ["report": s(rig.alpha), "list": list]) == ["ok": .bool(true), "kept": .number(2)])
        let kept = rig.state.reportedConnectors(spaceID: rig.workID)
        #expect(kept.map(\.name) == ["Linear", "Two lines"])
        #expect(kept.map(\.url) == ["https://mcp.linear.app/sse", "http://localhost:3000/mcp"])
        #expect(await ask(rig, ["report": s(UUID()), "list": list]) == refusal("not a topic"))
        #expect(rig.state.reportedConnectors(spaceID: UUID()).isEmpty)
        // Without the topics permission nothing is answered.
        #expect(await rig.manager.answerTopicRequest(pluginID: "nobody", name: "topic.context",
                                                     payload: .object(["topicID": s(rig.alpha)])) == .object(refusal("not allowed")))
    }

    /// R-39: a topic with no project works in its own empty folder, made by the app, inside the
    /// plugin's data folder but beside (not over) the topics' conversations.
    @Test(.timeLimit(.minutes(2))) func noProjectCwdIsTopicsOwnFolder() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let data = try PluginProcess.realPath(rig.ws.paths.pluginsDataDirectory(id))
        let answer = await ask(rig, ["context": s(rig.beta)])
        guard case .object(let context)? = answer["context"], case .string(let cwd)? = context["cwd"] else {
            Issue.record("no context: \(answer)")
            return
        }
        #expect(cwd == data + "/topics/" + rig.beta.uuidString.lowercased() + "/work")
        #expect(cwd != data)
        #expect(try FileManager.default.contentsOfDirectory(atPath: cwd).isEmpty)
        // Its cwd is inside; the data folder and the topic's own conversation are not.
        #expect(await inside(rig, rig.beta, cwd + "/notes.md") == true)
        #expect(await inside(rig, rig.beta, data) == false)
        #expect(await inside(rig, rig.beta, data + "/topics/" + rig.beta.uuidString.lowercased() + "/conversation.json") == false)
    }

    /// `topic.resolvePath` through the real host: `{inside}` and nothing else.
    private func inside(_ rig: Rig, _ topic: UUID, _ path: String) async -> Bool? {
        let answer = await ask(rig, ["resolve": .array([s(topic), .string(path)])])
        #expect(answer.keys.sorted() == ["inside"], "\(answer)")
        if case .bool(let value)? = answer["inside"] { return value }
        return nil
    }

    /// R-39, R-40: another topic's conversation, another topic's or Space's thread file, the
    /// account's transcripts are outside; the topic's own thread file and the account's skills inside.
    @Test(.timeLimit(.minutes(2))) func readRootsAreTheTopicsOwn() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let fm = FileManager.default
        let data = try PluginProcess.realPath(rig.ws.paths.pluginsDataDirectory(id))
        // The other topic's conversation, as the plugin keeps it.
        let other = data + "/topics/" + rig.beta.uuidString.lowercased()
        try fm.createDirectory(atPath: other, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: URL(filePath: other + "/conversation.json"))
        #expect(await inside(rig, rig.alpha, other + "/conversation.json") == false)
        // Thread files: its own inside; another topic's and another Space's not; nor the folder.
        let threads = try #require(TopicCards.resolvedPath(rig.state.threads.folder.path))
        try Data("x".utf8).write(to: URL(filePath: threads + "/elsewhere.md"))
        #expect(await inside(rig, rig.alpha, threads + "/alpha.md") == true)
        #expect(await inside(rig, rig.alpha, threads + "/beta.md") == false)
        #expect(await inside(rig, rig.alpha, threads + "/elsewhere.md") == false)
        #expect(await inside(rig, rig.alpha, threads) == false)
        // The Space's account folder: only CLAUDE.md, skills, commands, agents, plugins.
        let account = try #require(TopicCards.resolvedPath(rig.appRoot.path)) + "/account"
        for folder in ["skills/a", "projects", "commands"] {
            try fm.createDirectory(atPath: account + "/" + folder, withIntermediateDirectories: true)
        }
        rig.state.setTopicSettings(spaceID: rig.workID, enabled: true, claudeFolder: account, connectors: "https://mcp.linear.app/*")
        #expect(await inside(rig, rig.alpha, account + "/skills/a/SKILL.md") == true)
        #expect(await inside(rig, rig.alpha, account + "/CLAUDE.md") == true)
        #expect(await inside(rig, rig.alpha, account + "/projects/x.jsonl") == false)
        #expect(await inside(rig, rig.alpha, account + "/history.jsonl") == false)
        #expect(await inside(rig, rig.alpha, account + "/settings.json") == false)
        #expect(await inside(rig, rig.alpha, account) == false)
    }

    /// Spec 2026-12-10 item 3: a project (here the Space's first, the topic's folder has none) and
    /// a temp account folder; returns the resolved account folder and the project's memory folder.
    private func projectAndAccount(_ rig: Rig) throws -> (account: String, memory: String) {
        let fm = FileManager.default
        let base = try #require(TopicCards.resolvedPath(rig.appRoot.path))
        try fm.createDirectory(atPath: base + "/proj", withIntermediateDirectories: true)
        let account = base + "/account"
        let memory = account + "/projects/" + TopicReadRoots.projectSlug(base + "/proj") + "/memory"
        for folder in [memory, account + "/projects/-other/memory"] {
            try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
        rig.state.mutateSpace(rig.workID) { $0.projects = [Project(name: "proj", path: base + "/proj")] }
        rig.state.setTopicSettings(spaceID: rig.workID, enabled: true, claudeFolder: account, connectors: "https://mcp.linear.app/*")
        return (account, memory)
    }

    @Test(.timeLimit(.minutes(2))) func resolvePathAllowsTheProjectsMemory() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let (account, memory) = try projectAndAccount(rig)
        #expect(await inside(rig, rig.alpha, memory + "/MEMORY.md") == true)
        #expect(await inside(rig, rig.alpha, memory + "/topic.md") == true)
        // Its transcripts and the projects folder stay closed.
        #expect(await inside(rig, rig.alpha, memory.replacingOccurrences(of: "/memory", with: "/abc.jsonl")) == false)
        #expect(await inside(rig, rig.alpha, account + "/projects") == false)
        // An account folder that doesn't exist: no memory root.
        let missing = account + "-missing"
        let missingMemory = missing + "/projects/" + TopicReadRoots.projectSlug(rig.appRoot.path) + "/memory/MEMORY.md"
        rig.state.setTopicSettings(spaceID: rig.workID, enabled: true, claudeFolder: missing, connectors: "https://mcp.linear.app/*")
        #expect(await inside(rig, rig.alpha, missingMemory) == false)
        // A Space without projects: the work folder, so no memory root either.
        rig.state.setTopicSettings(spaceID: rig.workID, enabled: true, claudeFolder: account, connectors: "https://mcp.linear.app/*")
        rig.state.mutateSpace(rig.workID) { $0.setProjects([]) }
        #expect(await inside(rig, rig.alpha, memory + "/MEMORY.md") == false)
    }

    @Test(.timeLimit(.minutes(2))) func resolvePathRefusesAnotherProjectsMemory() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let (account, _) = try projectAndAccount(rig)
        #expect(await inside(rig, rig.alpha, account + "/projects/-other/memory/MEMORY.md") == false)
        #expect(await inside(rig, rig.alpha, account + "/projects/-other/memory") == false)
    }

    /// R-41: `topic.resolvePath` answers only `{inside}`: a link out of the cwd, a relative path,
    /// "..", a non-topic and a plugin without `topics` are all `false`; no path ever comes back.
    @Test(.timeLimit(.minutes(2))) func resolvePathAnswersOnlyInside() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let data = try PluginProcess.realPath(rig.ws.paths.pluginsDataDirectory(id))
        let cwd = data + "/topics/" + rig.alpha.uuidString.lowercased() + "/work"
        _ = await ask(rig, ["context": s(rig.alpha)])   // makes the work folder
        let outside = try #require(TopicCards.resolvedPath(rig.appRoot.path)) + "/outside"
        try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: cwd + "/leak", withDestinationPath: outside)
        #expect(await inside(rig, rig.alpha, cwd + "/a.md") == true)
        #expect(await inside(rig, rig.alpha, cwd + "/leak/hosts") == false)
        #expect(await inside(rig, rig.alpha, "work/a.md") == false)
        #expect(await inside(rig, rig.alpha, cwd + "/../work/a.md") == false)
        #expect(await inside(rig, UUID(), cwd + "/a.md") == false)
        #expect(await rig.manager.answerTopicRequest(pluginID: "nobody", name: "topic.resolvePath",
                                                     payload: .object(["topicID": s(rig.alpha), "path": .string(cwd)])) == .object(refusal("not allowed")))
    }

    // MARK: - The project's files (Task 9F)

    /// `topic.projectFiles` through the real host: the `files` list as (name, text) pairs.
    private func projectFiles(_ rig: Rig, _ topic: UUID) async -> [(String, String)]? {
        let answer = await ask(rig, ["projectFiles": s(topic)])
        guard answer["ok"] == .bool(true), case .array(let list)? = answer["files"] else { return nil }
        return list.compactMap { entry in
            guard case .object(let file) = entry, case .string(let name)? = file["name"],
                  case .string(let text)? = file["text"] else { return nil }
            return (name, text)
        }
    }

    @Test(.timeLimit(.minutes(2))) func projectFilesReturnsClaudeMdAndMemoryOnly() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let (account, memory) = try projectAndAccount(rig)
        let proj = try #require(TopicCards.resolvedPath(rig.appRoot.path)) + "/proj"
        func write(_ path: String, _ text: String) throws {
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: URL(filePath: path))
        }
        try write(proj + "/CLAUDE.md", "project rules")
        try write(proj + "/.claude/CLAUDE.md", "dot rules")
        try write(proj + "/secret.txt", "secret")
        try write(memory + "/MEMORY.md", "- [a](a.md)")
        try write(memory + "/a.md", "fact a")
        try write(account + "/projects/-other/memory/MEMORY.md", "other")
        try write(account + "/CLAUDE.md", "account")
        let files = try #require(await projectFiles(rig, rig.alpha))
        #expect(files.map(\.0) == ["CLAUDE.md", ".claude/CLAUDE.md", "memory/MEMORY.md", "memory/a.md"])
        #expect(files.map(\.1) == ["project rules", "dot rules", "- [a](a.md)", "fact a"])
    }

    @Test(.timeLimit(.minutes(2))) func projectFilesRefusedForAClosedTopicOrTopicsOff() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        _ = try projectAndAccount(rig)
        #expect(await ask(rig, ["projectFiles": s(UUID())]) == refusal(AppState.topicCardNotATopic))
        await rig.state.closeTopic(rig.beta)?.value
        #expect(await ask(rig, ["projectFiles": s(rig.beta)]) == refusal(AppState.topicCardNotATopic))
        rig.state.mutateSpace(rig.workID) { $0.topicsEnabled = false }
        #expect(await ask(rig, ["projectFiles": s(rig.alpha)]) == refusal(AppState.topicCardNotATopic))
    }

    @Test(.timeLimit(.minutes(2))) func projectFilesSkipALinkOutOfTheFolder() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let (_, memory) = try projectAndAccount(rig)
        let base = try #require(TopicCards.resolvedPath(rig.appRoot.path))
        let fm = FileManager.default
        try fm.createDirectory(atPath: base + "/outside/dot", withIntermediateDirectories: true)
        try Data("outside".utf8).write(to: URL(filePath: base + "/outside/CLAUDE.md"))
        try Data("outside dot".utf8).write(to: URL(filePath: base + "/outside/dot/CLAUDE.md"))
        try fm.createSymbolicLink(atPath: base + "/proj/CLAUDE.md", withDestinationPath: base + "/outside/CLAUDE.md")
        try fm.createSymbolicLink(atPath: base + "/proj/.claude", withDestinationPath: base + "/outside/dot")
        try fm.createSymbolicLink(atPath: memory + "/x.md", withDestinationPath: base + "/outside/CLAUDE.md")
        try Data("kept".utf8).write(to: URL(filePath: memory + "/y.md"))
        let files = try #require(await projectFiles(rig, rig.alpha))
        #expect(files.map(\.0) == ["memory/y.md"])
    }

    @Test(.timeLimit(.minutes(2))) func projectFilesEmptyForTheWorkFolder() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let data = try PluginProcess.realPath(rig.ws.paths.pluginsDataDirectory(id))
        _ = await ask(rig, ["context": s(rig.alpha)])   // makes the work folder
        let work = data + "/topics/" + rig.alpha.uuidString.lowercased() + "/work"
        try Data("planted".utf8).write(to: URL(filePath: work + "/CLAUDE.md"))
        let files = try #require(await projectFiles(rig, rig.alpha))
        #expect(files.isEmpty)
    }

    @Test(.timeLimit(.minutes(2))) func projectFilesNeedsTheTopicsPermission() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        _ = try projectAndAccount(rig)
        #expect(await rig.manager.answerTopicRequest(pluginID: "nobody", name: "topic.projectFiles",
                                                     payload: .object(["topicID": s(rig.alpha)])) == .object(refusal("not allowed")))
        // With `topics` the same request answers.
        #expect(await rig.manager.answerTopicRequest(pluginID: id, name: "topic.projectFiles",
                                                     payload: .object(["topicID": s(rig.alpha)])) == .object(["ok": .bool(true), "files": .array([])]))
    }

    // MARK: - Change events

    private func changes(_ rig: Rig) async -> [JSONValue] {
        if case .array(let list)? = await ask(rig, ["changes": .bool(true)])["changes"] { return list }
        return []
    }

    private func titles(_ change: JSONValue) -> [String] {
        guard case .object(let fields) = change, case .array(let items)? = fields["items"] else { return [] }
        return items.compactMap { item in
            if case .object(let f) = item, case .string(let title)? = f["title"] { return title }
            return nil
        }
    }

    /// Waits until the background has an event whose items satisfy `done`; returns all events.
    private func waitForChange(_ rig: Rig, _ what: String, _ done: ([JSONValue]) -> Bool) async throws -> [JSONValue] {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            rig.clock.now = Date()
            let list = await changes(rig)
            if done(list) { return list }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("timed out waiting for \(what)")
        throw CancellationError()
    }

    private func topicOf(_ change: JSONValue) -> JSONValue? {
        if case .object(let f) = change { return f["topicID"] }
        return nil
    }

    private func states(_ change: JSONValue) -> [String] {
        guard case .object(let fields) = change, case .array(let items)? = fields["items"] else { return [] }
        return items.compactMap { item in
            if case .object(let f) = item, case .string(let state)? = f["state"] { return state }
            return nil
        }
    }

    @Test(.timeLimit(.minutes(2))) func changeEventsThrottled() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        rig.clock.now = Date()
        enter(rig, rig.alpha)
        // A change to the Space: the page's strip goes out once, as it is.
        rig.state.mutateSpace(rig.workID) { $0.name = "Work" }
        let before = try await waitForChange(rig, "the first event") { !$0.isEmpty }
        #expect(before.count == 1)
        #expect(topicOf(before[0]) == .string(rig.alpha.uuidString.lowercased()))
        #expect(titles(before[0]) == ["PR 3004 review", "claude"])

        // Ten renames within about 100 ms: at most 4 a second, and the newest title comes last.
        for n in 1...10 {
            rig.clock.now = Date()
            rig.state.mutateSpace(rig.workID) { space in
                if let i = space.tabs.firstIndex(where: { $0.id == rig.alphaWeb }) { space.tabs[i].title = "title \(n)" }
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let renamed = try await waitForChange(rig, "the newest title") { titles($0.last ?? .null).first == "title 10" }
        try await Task.sleep(for: .milliseconds(400))
        let settled = await changes(rig)
        #expect(settled.count == renamed.count, "no event after the newest state")
        #expect((1...3).contains(settled.count - before.count), "\(settled.count - before.count) events for ten renames")

        // A terminal's state: an event.
        rig.state.inbox.terminalSignal(.status([StatusRecord(id: "main", state: .working, kind: nil, app: "claude-code",
                                                             message: nil)]),
                                       tabID: rig.alphaTerm, spaceID: rig.workID, foregroundProgram: "claude")
        let working = try await waitForChange(rig, "the terminal's state") { states($0.last ?? .null) == ["working"] }
        // A tab added to the topic, then closed: an event each.
        var added = BrowserTab.web(URL(string: "https://new.test/")!, title: "new page")
        added.folderID = rig.work.tab(rig.alphaWeb)?.folderID
        rig.state.mutateSpace(rig.workID) { $0.append(added) }
        let withNew = try await waitForChange(rig, "the added tab") { titles($0.last ?? .null).contains("new page") }
        #expect(withNew.count > working.count)
        rig.state.mutateSpace(rig.workID) { space in space.tabs.removeAll { $0.id == added.id } }
        _ = try await waitForChange(rig, "the closed tab") { titles($0.last ?? .null) == ["title 10", "claude"] }

        // A topic whose page isn't shown sends nothing about itself.
        rig.state.mutateSpace(rig.workID) { space in
            if let i = space.tabs.firstIndex(where: { $0.id == rig.betaWeb }) { space.tabs[i].title = "beta renamed" }
        }
        try await Task.sleep(for: .milliseconds(400))
        #expect(!(await changes(rig)).contains { topicOf($0) == .string(rig.beta.uuidString.lowercased()) })
    }
}
}
