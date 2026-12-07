import AppKit
import Foundation
import Testing
import WebKit
@testable import Singularity
import SingularityCore

private let repoRoot = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let bunPath = repoRoot.appending(path: "Vendor/bun/bun")
private let hostScript = repoRoot.appending(path: "Resources/plugin-host/host.ts")
private let hasBun = FileManager.default.isExecutableFile(atPath: bunPath.path)
private let echoProgram = repoRoot.appending(path: "Tests/SingularityCoreTests/Fixtures/echo-program.sh")

/// A plugins folder with "topicpage" (`topics`, `browser`, `ask`, a panel page, the program
/// `fixture` = `echo-program.sh`). Its page says hello when it loads (the background counts the
/// loads per tab id) and keeps every message it is sent in `window.__got`. Its background answers:
/// `{loads: tabID}` with that count, `{postTo: topic, message}` with `singularity.topic.post`,
/// `{panelPost: message}` with `singularity.panel.post`, `{start: topic}` by starting the fixture for
/// that topic, and anything else with the tab id it came from.
private struct TopicPageWorkspace {
    static let id = "topicpage"
    let root: URL
    let program: URL
    var paths: Paths { Paths(root: root) }
    var plugin: URL { paths.pluginsDirectory.appending(path: Self.id, directoryHint: .isDirectory) }

    init() throws {
        let fm = FileManager.default
        root = URL(filePath: "/private/tmp/sg-tpg-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        program = root.appending(path: "fixture-program")
        let plugin = Paths(root: root).pluginsDirectory.appending(path: Self.id, directoryHint: .isDirectory)
        try fm.createDirectory(at: plugin, withIntermediateDirectories: true)
        func write(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: plugin.appending(path: path)) }
        try write("plugin.json", """
            {"id": "topicpage", "name": "Topic Page Fixture", "version": "1.0.0", "description": "A test plugin.",
             "author": "Tests", "background": "background.ts",
             "panel": {"page": "panel.html", "title": "Topic Agent"},
             "permissions": {"programs": ["fixture"], "browser": true, "topics": true, "ask": true}}
            """)
        try write("panel.html", """
            <!doctype html>
            <html><head><title>loading</title><script type="module" src="./panel.js"></script></head><body></body></html>
            """)
        try write("panel.js", """
            window.__got = [];
            window.singularity.onMessage((message) => { window.__got.push(message); });
            window.singularity.send({ loaded: true }).then(
              (reply) => { window.__hello = reply; },
              (error) => { window.__hello = { error: String(error) }; });
            """)
        try write("background.ts", """
            import { singularity } from "singularity";
            const loads = new Map<string, number>();
            singularity.onPageMessage(async ({ tabID, payload }) => {
              const p = payload as any;
              if (p && p.loaded) { loads.set(tabID, (loads.get(tabID) ?? 0) + 1); return { tabID }; }
              if (p && typeof p.loads === "string") return { count: loads.get(p.loads) ?? 0 };
              if (p && typeof p.postTo === "string") { singularity.topic.post(p.postTo, p.message); return { posted: true }; }
              if (p && typeof p === "object" && "panelPost" in p) { singularity.panel.post(p.panelPost); return { posted: true }; }
              if (p && typeof p.start === "string") {
                const program = singularity.spawn("fixture", ["echo"], { topic: p.start });
                program.on("error", () => {});
                return { started: true };
              }
              return { tabID, echo: payload };
            });
            """)
        try fm.copyItem(at: echoProgram, to: program)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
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
/// One page per topic in the topic view's stream column (plan 2, Task 6): a plugin with `topics`
/// gets a page host per entered topic (at most six kept), its pages' messages carry
/// `topic:<uuid>`, `singularity.topic.post` reaches one topic's page, a topic closed by any path
/// takes its program and its page, and such a plugin is never a panel, a tab or an Ask target
/// (R-23). Under the real Bun host with the fixture program; never `claude`.
@MainActor
@Suite(.serialized, .enabled(if: hasBun, "Vendor/bun/bun is missing (run scripts/fetch-bun.sh)"))
struct TopicPageTests {
    static let clock = Date(timeIntervalSince1970: 1_800_000_000)
    private let id = TopicPageWorkspace.id

    fileprivate struct Rig {
        let ws: TopicPageWorkspace
        let appRoot: URL
        let manager: PluginManager
        let state: AppState
        let workID: UUID
        let otherID: UUID
        /// Topics in Work, in order (`topics[0]` is "t0"), and one in Other (also Topics on).
        let topics: [UUID]
        let otherTopic: UUID
        let window: NSWindow
        var threads: URL { appRoot.appending(path: "threads", directoryHint: .isDirectory) }
    }

    private func makeRig(topicCount: Int = 2) async throws -> Rig {
        MainRunLoopGuard.start
        let ws = try TopicPageWorkspace()
        try ws.approve()
        let appRoot = TestAppState.makeRoot()
        let fm = FileManager.default
        let store = SpaceStore(paths: Paths(root: appRoot))
        var work = Space(name: "Work", slug: "work", colorHex: "#5E81F4", workingDirectory: "~")
        work.topicsEnabled = true
        work.agentPolicy = .ask
        let folders = (0..<topicCount).map { Folder(name: "F\($0)") }
        work.folders = folders
        work.append(.web(URL(string: "about:blank")!, title: "loose"))
        try store.save(work)
        var other = Space(name: "Other", slug: "other", colorHex: "#E5534B", workingDirectory: "~")
        other.topicsEnabled = true
        let otherFolder = Folder(name: "Elsewhere")
        other.folders = [otherFolder]
        other.append(.web(URL(string: "about:blank")!, title: "o1"))
        try store.save(other)
        try store.save(AppStateFile(spaceOrder: [work.id, other.id], selectedSpaceID: work.id))

        let threads = appRoot.appending(path: "threads", directoryHint: .isDirectory)
        try fm.createDirectory(at: threads, withIntermediateDirectories: true)
        func thread(_ name: String, space: Space, folder: Folder) throws -> UUID {
            let id = UUID()
            let fields: [ThreadKey: String] = [.id: id.uuidString, .status: "open", .topic: "true", .space: space.name,
                                               .spaceID: space.id.uuidString, .folder: folder.name,
                                               .folderID: folder.id.uuidString,
                                               .moved: OverviewModel.stamp(Self.clock), .created: OverviewModel.stamp(Self.clock)]
            let text = try #require(ThreadFile.apply(ThreadPatch(set: fields), to: ""))
            try Data((text + "\n# \(name)\n").utf8).write(to: threads.appending(path: "\(name).md"))
            return id
        }
        let topics = try folders.enumerated().map { try thread("t\($0.offset)", space: work, folder: $0.element) }
        let otherTopic = try thread("other", space: other, folder: otherFolder)

        let manager = PluginManager(paths: ws.paths, runtime: bunPath, host: hostScript,
                                    programs: .live(environment: [:], loginPath: { "/usr/bin:/bin" }))
        let state = TestAppState.make(root: appRoot, plugins: manager)
        state.closeWelcome()
        state.terminalHandleOverride = { _ in nil }
        state.threads.now = { Self.clock }
        state.askToCloseTerminals = { _, _ in Issue.record("asked unexpectedly"); return false }
        state.inbox.appIsActive = { false }
        state.inbox.windowIsKey = { false }
        await state.threads.rescan()
        #expect(state.threads.threads.count == topicCount + 1)
        manager.start()
        try await waitUntil("the plugin to run", limit: .seconds(20)) { manager.plugin(id)?.runState == .running }
        state.setWindowMode(.topics, in: nil)

        // The pages' web views go in an off-screen window that is never made key.
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 500, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        return Rig(ws: ws, appRoot: appRoot, manager: manager, state: state, workID: work.id, otherID: other.id,
                   topics: topics, otherTopic: otherTopic, window: window)
    }

    private func finish(_ rig: Rig) {
        #expect(!rig.window.isKeyWindow)
        rig.window.orderOut(nil)
        rig.window.close()
        rig.manager.terminateAll()
        TestAppState.shutDown(rig.state)
        try? FileManager.default.removeItem(at: rig.appRoot)
        rig.ws.remove()
    }

    /// Enters `topic` in the front window and returns its stream page (shown in the rig's window,
    /// where `HostedView` would put it).
    @discardableResult
    private func enter(_ rig: Rig, _ topic: UUID) throws -> PluginPageHost {
        #expect(rig.state.enterTopic(topic, in: nil) == .entered)
        guard case .page(let host, let pluginID) = rig.state.topicStreamContent(topic, in: nil) else {
            Issue.record("no page for the topic: \(rig.state.topicStreamContent(topic, in: nil))")
            throw CancellationError()
        }
        #expect(pluginID == id)
        host.webView.frame = NSRect(x: 0, y: 0, width: 500, height: 400)
        rig.window.contentView!.addSubview(host.webView)
        return host
    }

    private func tabID(_ topic: UUID) -> String { "topic:" + topic.uuidString }

    private func waitUntilPage<T: Equatable>(_ host: PluginPageHost, _ what: String, _ script: String,
                                             equals expected: T) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            if let value = try? await host.webView.evaluateJavaScript(script) as? T, value == expected { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("timed out waiting for \(what)")
        throw CancellationError()
    }

    /// The page has loaded and its hello was answered.
    private func waitForHello(_ host: PluginPageHost, _ topic: UUID) async throws {
        try await waitUntilPage(host, "the page's hello", "window.__hello && window.__hello.tabID", equals: tabID(topic))
    }

    private func got(_ host: PluginPageHost) async throws -> String {
        try await host.webView.evaluateJavaScript("JSON.stringify(window.__got)") as? String ?? ""
    }

    private func loads(_ rig: Rig, _ topic: UUID) async -> Int {
        let reply = await rig.manager.sendFromPanel(pluginID: id, payload: .object(["loads": .string(tabID(topic))]))
        if case .object(let fields)? = reply, case .number(let n)? = fields["count"] { return Int(n) }
        return -1
    }

    private func isTornDown(_ host: PluginPageHost) -> Bool {
        host.webView.configuration.userContentController.userScripts.isEmpty
    }

    private func startProgram(_ rig: Rig, _ topic: UUID) async throws {
        _ = await rig.manager.sendFromPanel(pluginID: id, payload: .object(["start": .string(topic.uuidString)]))
        try await waitUntil("the topic's program to run", limit: .seconds(10)) {
            rig.manager.topicPrograms(of: id)[topic] != nil
        }
    }

    // MARK: - Tests

    @Test(.timeLimit(.minutes(2))) func eachTopicGetsItsOwnPage() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let (a, b) = (rig.topics[0], rig.topics[1])
        let pageA = try enter(rig, a)
        let pageB = try enter(rig, b)
        #expect(pageA !== pageB)
        #expect(pageA.webView !== pageB.webView)
        #expect(pageA.topic == a && pageB.topic == b)
        #expect(rig.manager.pageHost(for: id, topic: a) === pageA)
        #expect(Set(rig.manager.topicPageHosts(of: id).keys) == [a, b])
        // No page of its own outside topics (R-23).
        #expect(rig.manager.pageHost(for: id) == nil)
        // Not an open topic in a Space with Topics on: no page.
        #expect(rig.manager.pageHost(for: id, topic: UUID()) == nil)
        try await waitForHello(pageA, a)
        try await waitForHello(pageB, b)
    }

    @Test(.timeLimit(.minutes(2))) func messagesCarryTopicTabID() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let a = rig.topics[0]
        let page = try enter(rig, a)
        try await waitForHello(page, a)
        let reply = try await page.webView.callAsyncJavaScript(
            "return await window.singularity.send({ say: 'hi' });", contentWorld: .page) as? [String: Any]
        #expect(reply?["tabID"] as? String == tabID(a))
        // The plugin's own channel is still "panel".
        let own = await rig.manager.sendFromPanel(pluginID: id, payload: .string("x"))
        #expect(own == .object(["tabID": .string("panel"), "echo": .string("x")]))
    }

    @Test(.timeLimit(.minutes(2))) func postReachesOnlyThatTopicsPage() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let (a, b) = (rig.topics[0], rig.topics[1])
        let pageA = try enter(rig, a)
        let pageB = try enter(rig, b)
        try await waitForHello(pageA, a)
        try await waitForHello(pageB, b)
        // panel.post is the plugin's own page's: no topic page gets it.
        _ = await rig.manager.sendFromPanel(pluginID: id, payload: .object(["panelPost": .string("P")]))
        _ = await rig.manager.sendFromPanel(pluginID: id, payload: .object(["postTo": .string(a.uuidString), "message": .string("A")]))
        // A topic without a page, and something that isn't a topic: dropped.
        _ = await rig.manager.sendFromPanel(pluginID: id, payload: .object(["postTo": .string(UUID().uuidString), "message": .string("X")]))
        _ = await rig.manager.sendFromPanel(pluginID: id, payload: .object(["postTo": .string("nope"), "message": .string("X")]))
        _ = await rig.manager.sendFromPanel(pluginID: id, payload: .object(["postTo": .string(b.uuidString), "message": .string("B")]))
        try await waitUntilPage(pageB, "B to reach beta's page", "JSON.stringify(window.__got)", equals: #"["B"]"#)
        try await waitUntilPage(pageA, "A to reach alpha's page", "JSON.stringify(window.__got)", equals: #"["A"]"#)
        #expect(try await got(pageA) == #"["A"]"#)
        #expect(try await got(pageB) == #"["B"]"#)
    }

    @Test(.timeLimit(.minutes(2))) func switchingKeptTopicsDoesNotReload() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let (a, b) = (rig.topics[0], rig.topics[1])
        let pageA = try enter(rig, a)
        try await waitForHello(pageA, a)
        let pageB = try enter(rig, b)
        try await waitForHello(pageB, b)
        for _ in 0..<3 {
            #expect(try enter(rig, a) === pageA)
            #expect(try enter(rig, b) === pageB)
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(await loads(rig, a) == 1)
        #expect(await loads(rig, b) == 1)
        #expect(!isTornDown(pageA) && !isTornDown(pageB))
    }

    @Test(.timeLimit(.minutes(2))) func closingTopicStopsAgentAndPage() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let (a, b) = (rig.topics[0], rig.topics[1])
        let pageA = try enter(rig, a)
        let pageB = try enter(rig, b)
        try await startProgram(rig, a)
        try await startProgram(rig, b)
        await rig.state.closeTopic(a)?.value
        try await waitUntil("alpha's program to end") { rig.manager.topicPrograms(of: id)[a] == nil }
        #expect(isTornDown(pageA))
        #expect(rig.manager.topicPageHosts(of: id)[a] == nil)
        #expect(rig.manager.pageHost(for: id, topic: a) == nil)
        // Beta keeps both.
        #expect(rig.manager.topicPrograms(of: id)[b] != nil)
        #expect(rig.manager.topicPageHosts(of: id)[b] === pageB)
        #expect(!isTornDown(pageB))
    }

    @Test(.timeLimit(.minutes(2))) func topicClosedOutsideAppStopsAgentAndPage() async throws {
        let rig = try await makeRig(topicCount: 3)
        defer { finish(rig) }
        let (a, b, c) = (rig.topics[0], rig.topics[1], rig.topics[2])
        let pageA = try enter(rig, a)
        let pageB = try enter(rig, b)
        let pageC = try enter(rig, c)
        #expect(rig.state.enterTopic(rig.otherTopic, in: nil) == .entered)
        guard case .page(let pageOther, _) = rig.state.topicStreamContent(rig.otherTopic, in: nil) else {
            Issue.record("no page for Other's topic")
            return
        }
        for topic in [a, b, c, rig.otherTopic] { try await startProgram(rig, topic) }

        // t0's file moved to Closed/ by someone else: the threads list changes.
        let closed = rig.threads.appending(path: "Closed", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: closed, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: rig.threads.appending(path: "t0.md"), to: closed.appending(path: "t0.md"))
        await rig.state.threads.rescan()
        try await waitUntil("t0's program to end") { rig.manager.topicPrograms(of: id)[a] == nil }
        #expect(isTornDown(pageA))
        #expect(rig.manager.topicPageHosts(of: id)[a] == nil)
        #expect(!isTornDown(pageB))

        // t1's file deleted.
        try FileManager.default.removeItem(at: rig.threads.appending(path: "t1.md"))
        await rig.state.threads.rescan()
        try await waitUntil("t1's program to end") { rig.manager.topicPrograms(of: id)[b] == nil }
        #expect(isTornDown(pageB))
        #expect(!isTornDown(pageC))

        // Topics switched off for Work by another path than Edit Space.
        rig.state.mutateSpace(rig.workID) { $0.topicsEnabled = false }
        try await waitUntil("t2's program to end") { rig.manager.topicPrograms(of: id)[c] == nil }
        #expect(isTornDown(pageC))
        #expect(!isTornDown(pageOther))

        // Other deleted: its topic's agent and page go with it.
        rig.state.deleteSpace(rig.otherID)
        try await waitUntil("Other's program to end") { rig.manager.topicPrograms(of: id)[rig.otherTopic] == nil }
        #expect(isTornDown(pageOther))
        #expect(rig.manager.topicPageHosts(of: id).isEmpty)
    }

    /// A topic file that fails to read in one scan (an iCloud file while offline) is not a closed
    /// topic: its program and page stay. A file closed in the same scan still ends.
    @Test(.timeLimit(.minutes(2))) func unreadableTopicFileKeepsAgent() async throws {
        let rig = try await makeRig(topicCount: 2)
        defer { finish(rig) }
        let (a, b) = (rig.topics[0], rig.topics[1])
        let pageA = try enter(rig, a)
        let pageB = try enter(rig, b)
        for topic in [a, b] { try await startProgram(rig, topic) }

        // t0 changed elsewhere (new size and date, so it must be read again), then can't be read.
        let fm = FileManager.default
        let t0 = rig.threads.appending(path: "t0.md")
        let handle = try FileHandle(forWritingTo: t0)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("More.\n".utf8))
        try handle.close()
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: t0.path)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: t0.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: t0.path) }
        #expect((try? Data(contentsOf: t0)) == nil)
        // t1 closed in the same scan: the list does change, so the check runs.
        let closed = rig.threads.appending(path: "Closed", directoryHint: .isDirectory)
        try fm.createDirectory(at: closed, withIntermediateDirectories: true)
        try fm.moveItem(at: rig.threads.appending(path: "t1.md"), to: closed.appending(path: "t1.md"))

        await rig.state.threads.rescan()
        try await waitUntil("t1's program to end") { rig.manager.topicPrograms(of: id)[b] == nil }
        #expect(isTornDown(pageB))
        #expect(rig.state.threads.threads.contains { $0.id == a })
        #expect(rig.manager.topicPrograms(of: id)[a] != nil)
        #expect(rig.manager.topicPageHosts(of: id)[a] === pageA)
        #expect(!isTornDown(pageA))
    }

    /// Moving the threads folder (with its files) keeps every topic's program and page.
    @Test(.timeLimit(.minutes(2))) func movingThreadsFolderKeepsTopicAgents() async throws {
        let rig = try await makeRig(topicCount: 2)
        defer { finish(rig) }
        let a = rig.topics[0]
        let pageA = try enter(rig, a)
        try await startProgram(rig, a)
        try await startProgram(rig, rig.topics[1])

        let newFolder = rig.appRoot.appending(path: "vault", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: newFolder, withIntermediateDirectories: true)
        rig.state.askThreadsFolderMove = { _, _ in .move }
        let change = try #require(rig.state.changeThreadsFolder(to: newFolder.path))
        // Right after the swap, before the new folder is read, nothing has ended.
        #expect(rig.manager.topicPrograms(of: id)[a] != nil)
        await change.value

        #expect(rig.state.threads.threads.contains { $0.id == a })
        #expect(rig.manager.topicPrograms(of: id)[a] != nil)
        #expect(rig.manager.topicPrograms(of: id)[rig.topics[1]] != nil)
        #expect(rig.manager.topicPageHosts(of: id)[a] === pageA)
        #expect(!isTornDown(pageA))

        // A topic closed in the new folder still ends.
        let closed = newFolder.appending(path: "Closed", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: closed, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: newFolder.appending(path: "t0.md"), to: closed.appending(path: "t0.md"))
        await rig.state.threads.rescan()
        try await waitUntil("t0's program to end") { rig.manager.topicPrograms(of: id)[a] == nil }
        #expect(isTornDown(pageA))
    }

    @Test(.timeLimit(.minutes(3))) func pagesCappedAtSix() async throws {
        let rig = try await makeRig(topicCount: 7)
        defer { finish(rig) }
        #expect(PluginManager.maxTopicPages == 6)
        let first = try enter(rig, rig.topics[0])
        try await startProgram(rig, rig.topics[0])
        var pages = [first]
        for topic in rig.topics[1..<6] { pages.append(try enter(rig, topic)) }
        #expect(rig.manager.topicPageHosts(of: id).count == 6)
        // Re-entering t1 makes it the most recent: t0 is the least recently entered.
        #expect(try enter(rig, rig.topics[1]) === pages[1])
        _ = try enter(rig, rig.topics[6])
        #expect(rig.manager.topicPageHosts(of: id).count == 6)
        #expect(isTornDown(first))
        #expect(rig.manager.topicPageHosts(of: id)[rig.topics[0]] == nil)
        #expect(!pages[1...].contains(where: isTornDown))
        // Its program runs on (the program cap is separate).
        #expect(rig.manager.topicPrograms(of: id)[rig.topics[0]] != nil)
        // Re-entering it builds a new page, which loads; now t2 goes.
        let again = try enter(rig, rig.topics[0])
        #expect(again !== first)
        try await waitForHello(again, rig.topics[0])
        #expect(isTornDown(pages[2]))
        #expect(rig.manager.topicPageHosts(of: id).count == 6)
    }

    @Test(.timeLimit(.minutes(2))) func shownTopicsAreNeverEvicted() async throws {
        let rig = try await makeRig(topicCount: 7)
        defer { finish(rig) }
        // A second window keeps showing t0 while the front window goes through six others.
        let front = try #require(rig.state.frontWindowID)
        let first = try enter(rig, rig.topics[0])
        let second = rig.state.addWindow()
        rig.state.activateWindow(second)
        rig.state.setWindowMode(.topics, in: second)
        #expect(rig.state.enterTopic(rig.topics[0], in: second) == .entered)
        rig.state.activateWindow(front)
        for topic in rig.topics[1...] { _ = try enter(rig, topic) }
        #expect(!isTornDown(first))
        #expect(rig.manager.topicPageHosts(of: id)[rig.topics[0]] === first)
        #expect(rig.manager.topicPageHosts(of: id).count == 6)
    }

    @Test(.timeLimit(.minutes(2))) func topicPageLivesInOneWindow() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let a = rig.topics[0]
        let front = try #require(rig.state.frontWindowID)
        _ = try enter(rig, a)
        let second = rig.state.addWindow()
        rig.state.activateWindow(second)
        rig.state.setWindowMode(.topics, in: second)
        #expect(rig.state.enterTopic(a, in: second) == .entered)
        rig.state.activateWindow(front)
        // The front window has it live; the other draws a placeholder.
        if case .page = rig.state.topicStreamContent(a, in: front) {} else { Issue.record("not live in front") }
        if case .shownElsewhere = rig.state.topicStreamContent(a, in: second) {} else { Issue.record("no placeholder") }
        // The second window comes forward: the page is live there and the first draws the placeholder.
        rig.state.activateWindow(second)
        if case .page = rig.state.topicStreamContent(a, in: second) {} else { Issue.record("not live in second") }
        if case .shownElsewhere = rig.state.topicStreamContent(a, in: front) {} else { Issue.record("no placeholder in first") }
    }

    @Test(.timeLimit(.minutes(2))) func topicsPluginIsNeverAPanelTabOrAskTarget() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let state = rig.state
        #expect(rig.manager.plugin(id)?.validManifest?.permissions.ask == true)
        #expect(rig.manager.panelPlugins().isEmpty)
        #expect(state.pluginPanelTarget == nil)
        #expect(state.askTarget == nil)
        #expect(!state.askAssistant("hello"))
        // Shipped with the app, it isn't offered either.
        state.bundledPlugins = [BundledPlugin(id: id, name: "T", summary: "", folder: rig.ws.plugin,
                                              panelTitle: "Topic Agent", topics: true)]
        #expect(state.bundledPanelOffer == nil)
        #expect(!state.pluginPanelButtonVisible)
        #expect(BundledPlugins.offeredPanelTitle([BundledPlugin(id: "t", name: "T", summary: "", folder: rig.ws.plugin,
                                                                panelTitle: "Topic Agent", topics: true),
                                                  BundledPlugin(id: "a", name: "A", summary: "", folder: rig.ws.plugin,
                                                                panelTitle: "Assistant")]) == "Assistant")

        // Asked for anyway (a saved setting, a stale menu): no panel, no tab.
        let tabs = state.selectedSpace?.tabs.count
        state.showPluginPanel(id)
        #expect(state.settings.pluginPanel == nil)
        #expect(state.shownPanelPlugin == nil)
        state.openPluginPageAsTab(id)
        #expect(state.selectedSpace?.tabs.count == tabs)
        state.movePluginPageToPanel(id)
        #expect(state.settings.pluginPanel == nil)
        state.updateSettings { $0.pluginPanel = id }
        #expect(state.shownPanelPlugin == nil)
        state.updateSettings { $0.pluginPanel = nil }
        // A plugin tab saved earlier shows no page, and says where the page is.
        guard case .notRunning(let title, let reason) = state.pluginPageContent(id) else {
            Issue.record("a page outside topics")
            return
        }
        #expect(title == "Topic Agent is in your topics")
        #expect(reason == "Its page shows in each topic's stream, in a Space with Topics on.")
        // The palette offers no command for it.
        let palette = PaletteResults.items(for: "", mode: .newTab, state: state)
        #expect(!palette.contains { $0.id.hasPrefix("plugin-") && $0.id.hasSuffix("-\(id)") })
    }

    @Test(.timeLimit(.minutes(2))) func topicApprovalCardReachesTopicPage() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let (a, b) = (rig.topics[0], rig.topics[1])
        let state = rig.state
        var arrivals: [InboxEntry] = []
        state.inbox.onArrival = { arrivals.append($0) }
        state.inbox.requestAttention = {}
        state.inbox.topicPageOnScreen = { plugin, topic in plugin == id && topic == a }
        let space = try #require(state.space(rig.workID))

        func check(_ topic: UUID) -> Task<AgentApprovals.Outcome, Never> {
            var request = AgentApprovals.Request(actor: "Topic Agent", action: "click", detail: "[2] button \"Buy\"",
                                                 url: "https://example.com/", spaceName: space.name, tabTitle: "Shop", text: nil)
            request.pluginID = id
            request.topicID = topic
            let context = AgentActionContext(kind: .click, pageOrigin: "https://example.com")
            return Task { @MainActor in await state.approvals.check(context, space: space, request: request) }
        }
        let answerA = check(a)
        try await waitUntil("alpha's approval") { state.inbox.approvals(forPlugin: id, topic: a).count == 1 }
        let entry = try #require(state.inbox.approvals(forPlugin: id, topic: a).first)
        #expect(entry.topicID == a)
        // Drawn under alpha's stream page only; no banner while that page is on screen.
        #expect(arrivals.isEmpty)
        #expect(state.pluginPageCards(id, topic: a).cards.map(\.id) == [entry.id])
        #expect(state.pluginPageCards(id, topic: b).cards.isEmpty)
        #expect(state.pluginPageCards(id).cards.isEmpty)
        #expect(state.inbox.approvals(forPlugin: id).isEmpty)

        // Beta's page isn't on screen: announced as always.
        let answerB = check(b)
        try await waitUntil("beta's approval") { state.inbox.approvals(forPlugin: id, topic: b).count == 1 }
        #expect(arrivals.map(\.topicID) == [b])
        #expect(state.pluginPageCards(id, topic: b).cards.count == 1)

        state.inbox.decideApproval(entry.id, .denied)
        #expect(await answerA.value.logValue == "denied")
        state.inbox.denyAllApprovals()
        _ = await answerB.value

        // What "on screen" means, without the app being active: the front window shows the topic
        // in topic mode with the topic plugin's page.
        _ = try enter(rig, a)
        #expect(state.topicPageIsShown(pluginID: id, topic: a))
        #expect(!state.topicPageIsShown(pluginID: id, topic: b))
        #expect(!state.topicPageIsShown(pluginID: "other", topic: a))
        state.setWindowMode(.classic, in: nil)
        #expect(!state.topicPageIsShown(pluginID: id, topic: a))
    }
}
}
