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

    /// `today`: the manifest also asks for `today` (its own page is then Today's panel page).
    init(today: Bool = false) throws {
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
             "permissions": {"programs": ["fixture"], "browser": true, "topics": true, "ask": true\(today ? ", \"today\": true" : "")}}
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

    /// `withoutToday`: the approval lacks `today` (a copy approved before the plugin asked for it).
    func approve(withoutToday: Bool = false) throws {
        let scan = PluginScan.scan(folder: plugin)
        guard let manifest = scan.validManifest, let snapshot = scan.snapshot else {
            throw NotReady(description: "the fixture plugin doesn't scan: \(scan.manifest)")
        }
        var permissions = manifest.permissions
        if withoutToday { permissions.today = false }
        let approval = PluginApproval(fingerprint: snapshot.fingerprint, permissions: permissions,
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
/// (R-23), unless approved with `today`: then its own page is Today's panel (never an Ask target). Under the real Bun host with the fixture program; never `claude`.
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

    /// `approvedToday` false: `today` is in the manifest but not the approval; the plugin then waits
    /// for approval and the rig doesn't wait for it to run.
    private func makeRig(topicCount: Int = 2, today: Bool = false, approvedToday: Bool = true) async throws -> Rig {
        MainRunLoopGuard.start
        let ws = try TopicPageWorkspace(today: today)
        try ws.approve(withoutToday: !approvedToday)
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
        if approvedToday {
            try await waitUntil("the plugin to run", limit: .seconds(20)) { manager.plugin(id)?.runState == .running }
        } else {
            try await waitUntil("the plugin to be scanned", limit: .seconds(20)) { manager.firstScanDone && manager.plugin(id) != nil }
        }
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

    /// New Chat's keyboard request: once its topic's page is in a window, the page's web view
    /// becomes the window's first responder (the window is not made key) and the page is posted
    /// `{type: "focus"}`; taken once, and only by that topic's page.
    @Test(.timeLimit(.minutes(2))) func chatFocusGoesToTheTopicsPage() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let (a, b) = (rig.topics[0], rig.topics[1])
        let pageA = try enter(rig, a)
        try await waitForHello(pageA, a)
        rig.state.chatFocusTopic = b
        // Another topic's page: nothing taken.
        #expect(rig.state.takeChatFocus(a, host: pageA))
        #expect(rig.window.firstResponder !== pageA.webView)
        #expect(rig.state.chatFocusTopic == b)
        // Its own page, but not in a window yet: not taken, tried again later.
        rig.state.chatFocusTopic = a
        pageA.webView.removeFromSuperview()
        #expect(!rig.state.takeChatFocus(a, host: pageA))
        #expect(rig.state.chatFocusTopic == a)
        rig.window.contentView!.addSubview(pageA.webView)
        #expect(rig.state.takeChatFocus(a, host: pageA))
        #expect(rig.window.firstResponder === pageA.webView)
        #expect(rig.state.chatFocusTopic == nil)
        try await waitUntilPage(pageA, "the focus message", "JSON.stringify(window.__got)", equals: #"[{"type":"focus"}]"#)
        // Entering another topic drops a request for this one.
        rig.state.chatFocusTopic = a
        try enter(rig, b)
        #expect(rig.state.chatFocusTopic == nil)
    }

    /// A late chat box never takes the keyboard from what the owner clicked into meanwhile (a text
    /// field, a terminal, another page): the request is dropped and the first responder stays.
    @Test(.timeLimit(.minutes(2))) func chatFocusNeverTakesTheKeyboardFromTheOwner() async throws {
        let rig = try await makeRig()
        defer { finish(rig) }
        let a = rig.topics[0]
        let pageA = try enter(rig, a)
        try await waitForHello(pageA, a)
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        let terminal = SingularityTerminalView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let page = WKWebView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        for owner in [field, terminal, page] as [NSView] {
            rig.window.contentView!.addSubview(owner)
            #expect(rig.window.makeFirstResponder(owner))
            let before = rig.window.firstResponder
            rig.state.chatFocusTopic = a
            #expect(rig.state.takeChatFocus(a, host: pageA))
            #expect(rig.window.firstResponder === before)
            #expect(rig.window.firstResponder !== pageA.webView)
            #expect(rig.state.chatFocusTopic == nil)
            owner.removeFromSuperview()
        }
        // Nobody has it (the window): taken.
        rig.window.makeFirstResponder(nil)
        rig.state.chatFocusTopic = a
        #expect(rig.state.takeChatFocus(a, host: pageA))
        #expect(rig.window.firstResponder === pageA.webView)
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

    /// Approved with `today`, the plugin's own page is Today's: a panel (and ⌃⌘J's target), its
    /// messages carry "panel", `panel.post` reaches it, and the topics' pages are as before.
    @Test(.timeLimit(.minutes(2))) func todayPluginHasAPanelPage() async throws {
        let rig = try await makeRig(today: true)
        defer { finish(rig) }
        let state = rig.state
        #expect(rig.manager.todayApproved(id))
        #expect(rig.manager.panelPlugins().map(\.id) == [id])
        #expect(state.pluginPanelTarget == id)
        #expect(state.todayPanelPlugin == id)
        // Still never an Ask target.
        #expect(state.askTarget == nil)

        // The Now line's click goes the normal way: the panel shows it and ⌃⌘J then closes it.
        state.showTodayPanel()
        #expect(state.settings.pluginPanel == id)
        #expect(state.shownPanelPlugin == id)
        #expect(state.pluginPanelButtonLit)
        state.togglePluginPanel()
        #expect(state.settings.pluginPanel == nil)
        state.togglePluginPanel()
        #expect(state.shownPanelPlugin == id)
        // No "can't see <Space>" strip under Today's page.
        #expect(state.pluginPageCards(id).strip == nil)

        guard case .page(let host) = state.pluginPageContent(id) else {
            Issue.record("no panel page: \(state.pluginPageContent(id))")
            return
        }
        #expect(host.topic == nil)
        #expect(rig.manager.pageHost(for: id) === host)
        host.webView.frame = NSRect(x: 0, y: 0, width: 500, height: 400)
        rig.window.contentView!.addSubview(host.webView)
        try await waitUntilPage(host, "the panel's hello", "window.__hello && window.__hello.tabID", equals: "panel")
        _ = await rig.manager.sendFromPanel(pluginID: id, payload: .object(["panelPost": .string("P")]))
        try await waitUntilPage(host, "the panel post", "JSON.stringify(window.__got)", equals: "[\"P\"]")

        // A topic's page is unchanged: its own tab id, and no panel post.
        let a = rig.topics[0]
        let page = try enter(rig, a)
        #expect(page !== host)
        try await waitForHello(page, a)
        #expect(try await got(page) == "[]")

        // Open as Tab and back: one page, one place.
        state.openPluginPageAsTab(id)
        #expect(state.selectedSpace?.tabs.contains { $0.pluginID == id } == true)
        #expect(state.shownPanelPlugin == nil)
        state.movePluginPageToPanel(id)
        #expect(state.shownPanelPlugin == id)
        #expect(state.selectedSpace?.tabs.contains { $0.pluginID == id } == false)
    }

    /// `today` in the manifest but not in the approval (an installed copy updated to a version that
    /// asks for it): no panel, no page of its own, and the Now line's click goes to Settings.
    @Test(.timeLimit(.minutes(2))) func todayNotApprovedHasNoPanel() async throws {
        let rig = try await makeRig(today: true, approvedToday: false)
        defer { finish(rig) }
        let state = rig.state
        #expect(rig.manager.plugin(id)?.validManifest?.permissions.today == true)
        #expect(!rig.manager.todayApproved(id))
        #expect(!rig.manager.hasOwnPage(id))
        #expect(rig.manager.panelPlugins().isEmpty)
        #expect(rig.manager.pageHost(for: id) == nil)
        #expect(state.todayPanelPlugin == nil)
        state.settingsTab = .general
        state.showTodayPanel()
        #expect(state.settings.pluginPanel == nil)
        #expect(state.settingsTab == .plugins)
        state.showPluginPanel(id)
        #expect(state.settings.pluginPanel == nil)
        state.updateSettings { $0.pluginPanel = id }
        #expect(state.shownPanelPlugin == nil)
        // A tab saved earlier says why it isn't running, not "is in your topics".
        guard case .notRunning(let title, let reason) = state.pluginPageContent(id) else {
            Issue.record("a page without the today approval")
            return
        }
        #expect(title == "Topic Agent isn't running")
        #expect(reason == rig.manager.notRunningReason(id))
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
        // Classic showing the topic (owner correction 2) shows its page too; classic showing a
        // tab in no topic doesn't.
        state.setWindowMode(.classic, in: nil)
        #expect(state.topicPageIsShown(pluginID: id, topic: a))
        state.setClassicTopicShown(false, spaceID: try #require(state.selectedSpaceID), in: nil)
        #expect(!state.topicPageIsShown(pluginID: id, topic: a))
    }
}
}

// MARK: - The topic agent's real stream page (opt-in)

/// Opt-in, never part of `scripts/test.sh`: the bundled topic agent's own stream page
/// (`Plugins/topic-agent/stream.tsx`) with the REAL Preact, in a real `PluginPageHost` (WKWebView),
/// against a fake background. Like `RealAssistantPageTests` it needs the network (npm) and starts
/// no program: no `claude`, no plugin background.
///
///     source scripts/env.sh && SINGULARITY_REAL_TOPIC_PAGE=1 swift test --filter RealTopicPageTests
///
/// It copies `Plugins/topic-agent` to `/private/tmp/sg-rtp-<8 hex>/topic-agent`, installs its
/// packages there as approval does (`PluginPackages.install`), shows the page in an off-screen window
/// that never becomes key, and checks: the placeholder and the stylesheet; a page card and a terminal
/// card for items the agent named, with hostile titles drawn as text and the one picture only as a
/// `data:image/jpeg;base64,` address; a click that asks for the stage and a refusal shown; the draft
/// sent after typing; a permission card whose hostile input is text, and Allow once. The temporary
/// folder is removed afterwards.
private let realTopicPageRequested = ProcessInfo.processInfo.environment["SINGULARITY_REAL_TOPIC_PAGE"] == "1"
private let pluginHostFolder = repoRoot.appending(path: "Resources/plugin-host", directoryHint: .isDirectory)

extension AppTests {
    @MainActor
    @Suite(.serialized, .enabled(if: realTopicPageRequested, "opt-in: set SINGULARITY_REAL_TOPIC_PAGE=1 (installs the topic agent's packages from npm)"))
    struct RealTopicPageTests {
        static let pageTab = "aaaaaaaa-1111-4111-8111-111111111111"
        static let terminalTab = "bbbbbbbb-2222-4222-8222-222222222222"
        static let hostile = #"<img src=x onerror="document.title='pwned'">"#

        @Test(.timeLimit(.minutes(5)))
        func theRealStreamPageRendersWithRealPreact() async throws {
            guard hasBun else {
                Issue.record("Vendor/bun/bun is missing (run scripts/fetch-bun.sh)")
                return
            }
            MainRunLoopGuard.start
            let files = FileManager.default
            let root = URL(filePath: "/private/tmp/sg-rtp-\(UUID().uuidString.prefix(8).lowercased())", directoryHint: .isDirectory)
            try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? files.removeItem(at: root) }
            let folder = root.appending(path: "topic-agent", directoryHint: .isDirectory)
            try files.copyItem(at: repoRoot.appending(path: "Plugins/topic-agent", directoryHint: .isDirectory), to: folder)
            try? files.removeItem(at: folder.appending(path: "node_modules"))

            let install = await PluginPackages.install(folder: folder, runtime: bunPath, hostFolder: pluginHostFolder,
                                                       stagingRoot: root.appending(path: "staging", directoryHint: .isDirectory))
            print("real-topic-page: \(install.message)")
            guard install.outcome == .installed else {
                Issue.record("installing the packages failed: \(install.message)\n\(install.output)")
                return
            }

            // The fake background: hello gets a stopped topic whose last answer named both items.
            let manifest = try PluginManifest.load(from: folder)
            var received: [JSONValue] = []
            let scripts = ArtifactScriptService(runtime: bunPath, hostFolder: pluginHostFolder)
            var permissions: [JSONValue] = []
            let host = PluginPageHost(pluginID: "topic-agent", folder: folder, manifest: manifest,
                                      compile: { await scripts.javascript(for: $0) }) { payload in
                received.append(payload)
                guard case .object(let fields) = payload, case .string(let type)? = fields["type"] else {
                    return .object(["error": .string("unknown request")])
                }
                switch type {
                case "hello": return Self.state(version: 1, permissions: permissions)
                case "draft": return .object(["ok": .bool(true)])
                case "stage": return .object(["ok": .bool(false), "error": .string("This Space is read-only for agents.")])
                case "permit":
                    permissions = []
                    return Self.state(version: 3, permissions: [])
                default: return .object(["error": .string("unknown request")])
                }
            }
            let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 480, height: 700),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            host.webView.frame = NSRect(x: 0, y: 0, width: 480, height: 700)
            window.contentView!.addSubview(host.webView)
            window.orderFront(nil)
            defer {
                host.tearDown()
                window.close()
            }

            let placeholder = await wait("the input") {
                await evaluate(host, "document.querySelector('textarea')?.placeholder ?? ''") as? String == "Message PLAT-1"
            }
            if !placeholder {
                let html = try? await host.webView.evaluateJavaScript("document.documentElement.outerHTML") as? String
                print("real-topic-page: page HTML: \(html?.prefix(2000) ?? "none")")
                Issue.record("the real page didn't render")
                return
            }
            #expect(received.first == .object(["type": .string("hello")]))
            #expect(await wait("the stylesheet") {
                await evaluate(host, "getComputedStyle(document.querySelector('.app')).display") as? String == "flex"
            })

            // The strip and its cards, as the background posts them.
            let jpeg = try #require(Self.tinyJPEG()).base64EncodedString()
            host.post(.object(["type": .string("cards"), "items": .array([
                .object(["tabID": .string(Self.pageTab), "kind": .string("page"), "title": .string(Self.hostile)]),
                .object(["tabID": .string(Self.terminalTab), "kind": .string("terminal"), "title": .string("claude"), "state": .string("working")]),
            ])]))
            host.post(.object(["type": .string("card"), "tabID": .string(Self.pageTab), "data": .object([
                "kind": .string("page"), "title": .string(Self.hostile), "host": .string(Self.hostile), "jpeg": .string(jpeg)])]))
            host.post(.object(["type": .string("card"), "tabID": .string(Self.terminalTab), "data": .object([
                "kind": .string("terminal"), "title": .string(Self.hostile), "state": .string("working"),
                "rows": .array([.string("✻ Drafting…"), .string("<b>not bold</b>")])])]))
            #expect(await wait("both cards") {
                await evaluate(host, "document.querySelectorAll('.card').length") as? Int == 2
            })
            #expect(await text(host, ".card.page .card-title") == Self.hostile)
            #expect(await text(host, ".card.page .card-host") == Self.hostile)
            #expect(await text(host, ".card.terminal pre.rows") == "✻ Drafting…\n<b>not bold</b>")
            #expect(await evaluate(host, "document.querySelectorAll('img').length") as? Int == 1)
            #expect(await evaluate(host, "document.querySelectorAll('b').length") as? Int == 0)
            let src = await evaluate(host, "document.querySelector('.card.page img').getAttribute('src')") as? String ?? ""
            #expect(src == "data:image/jpeg;base64," + jpeg)
            // The picture is a real JPEG the page could decode.
            #expect(await wait("the picture to load") {
                await evaluate(host, "document.querySelector('.card.page img').naturalWidth > 0") as? Bool == true
            })
            #expect(await evaluate(host, "document.title") as? String != "pwned")

            // A click asks for the stage; the refusal is shown.
            _ = await evaluate(host, "document.querySelector('.card.page').click(), 1")
            #expect(await wait("the refusal") {
                await text(host, ".problem") == "Couldn't show it on the stage: This Space is read-only for agents."
            })
            #expect(received.contains(.object(["type": .string("stage"), "tabID": .string(Self.pageTab)])))

            // Typing: the draft goes to the background after 300 ms.
            _ = await evaluate(host, """
                (() => { const t = document.querySelector('textarea'); t.value = 'half a thought';
                         t.dispatchEvent(new Event('input', { bubbles: true })); return 1; })()
                """)
            #expect(await wait("the draft") {
                received.contains(.object(["type": .string("draft"), "text": .string("half a thought")]))
            })

            // A permission card: the whole input as text, then Allow once.
            let input = "{\n  \"text\": \"\(Self.hostile.replacingOccurrences(of: "\"", with: "\\\""))\"\n}"
            let card: [String: JSONValue] = ["id": .string("card-1"), "tool": .string("slack_send_message"), "server": .string("claude_ai_Slack"),
                                             "summary": .string(Self.hostile), "input": .string(input)]
            permissions = [.object(card)]
            var posted = card
            posted["type"] = .string("permission")
            host.post(.object(posted))
            #expect(await wait("the permission card") { await text(host, ".permission pre.input") == input })
            #expect(await text(host, ".permission .permission-summary") == Self.hostile)
            #expect(await evaluate(host, "document.querySelectorAll('img').length") as? Int == 1)
            try? await Task.sleep(for: .milliseconds(600))
            _ = await evaluate(host, "[...document.querySelectorAll('.permission button')].find((b) => b.textContent === 'Allow Once').click(), 1")
            #expect(await wait("the decision") { await text(host, ".permission .outcome") == "Allowed once" })
            #expect(received.contains(.object(["type": .string("permit"), "id": .string("card-1"), "allow": .bool(true)])))
            #expect(await evaluate(host, "document.title") as? String != "pwned")
        }

        /// What background.ts answers `hello` with (its `state()`): an answer that named both items.
        private static func state(version: Int, permissions: [JSONValue]) -> JSONValue {
            .object([
                "topicID": .string("11111111-1111-4111-8111-111111111111"), "title": .string("PLAT-1"),
                "messages": .array([
                    .object(["role": .string("user"), "text": .string("What's new?")]),
                    .object(["role": .string("assistant"), "text": .string(""), "tools": .array([
                        .object(["text": .string("topic_show"), "status": .string("done"), "tabID": .string(pageTab)])])]),
                    .object(["role": .string("assistant"), "text": .string("The agent:\n[[tab:\(terminalTab)]]")]),
                ]),
                "status": .string("stopped"), "error": .null, "draft": .string(""), "scroll": .null,
                "permissions": .array(permissions), "discovering": .bool(false),
                "version": .number(Double(version)), "sdkVersion": .string("0.3.323"),
            ])
        }

        /// A 16×10 JPEG made the way `topic.card` makes them.
        private static func tinyJPEG() -> Data? {
            guard let context = CGContext(data: nil, width: 16, height: 10, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 10))
            return context.makeImage().flatMap { TopicCards.fitJPEG($0) }
        }

        private func text(_ host: PluginPageHost, _ selector: String) async -> String {
            let result = try? await host.webView.callAsyncJavaScript(
                "return document.querySelector(selector)?.textContent ?? ''", arguments: ["selector": selector],
                in: nil, contentWorld: .page)
            return result as? String ?? ""
        }

        private func evaluate(_ host: PluginPageHost, _ script: String) async -> Any? {
            try? await host.webView.evaluateJavaScript(script)
        }

        private func wait(_ what: String, seconds: Double = 30, until condition: () async -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                if await condition() { return true }
                try? await Task.sleep(for: .milliseconds(100))
            }
            print("real-topic-page: timed out waiting for \(what)")
            return false
        }
    }
}
