import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SingularityCore

/// The card data a topic plugin's page gets (plan 2, Task 7): the picture, terminal rows, the
/// items' JSON, the two rate limits and the reported connectors. Pure.
@Suite struct TopicCardsTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// A picture that compresses badly: random noise, `width` × `height`, RGBA.
    private func noise(width: Int, height: Int, seed: UInt64 = 7) -> CGImage {
        var state = seed
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            for c in 0..<3 {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                bytes[i + c] = UInt8(truncatingIfNeeded: state >> 33)
            }
        }
        let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return context.makeImage()!
    }

    /// A plain picture: two coloured halves.
    private func plain(width: Int, height: Int) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0.9, green: 0.9, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        return context.makeImage()!
    }

    private func size(of jpeg: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        #expect(CGImageSourceGetType(source) as String? == "public.jpeg")
        return (image.width, image.height)
    }

    @Test func snapshotFitsUnder60KB() throws {
        // A 1280 × 800 page of noise: the first quality is far over 60 KB, a lower one fits.
        let page = noise(width: 1280, height: 800)
        let jpeg = try #require(TopicCards.fitJPEG(page))
        #expect(jpeg.count <= TopicCards.maxJPEGBytes)
        #expect(TopicCards.maxJPEGBytes == 60_000)
        let fitted = try #require(size(of: jpeg))
        #expect(fitted.width == 480 && fitted.height == 300)

        // A plain picture fits at the first quality, also scaled to 480 wide.
        let small = try #require(TopicCards.fitJPEG(plain(width: 960, height: 600)))
        #expect(small.count <= TopicCards.maxJPEGBytes)
        #expect(size(of: small).map { $0.width == 480 && $0.height == 300 } == true)

        // Narrower than 480: kept as it is, never scaled up.
        let narrow = try #require(TopicCards.fitJPEG(plain(width: 200, height: 100)))
        #expect(size(of: narrow).map { $0.width == 200 && $0.height == 100 } == true)

        // Nothing fits even at the lowest quality: no picture.
        #expect(TopicCards.fitJPEG(page, maxBytes: 500) == nil)
        // A picture with no size: none.
        #expect(TopicCards.fitJPEG(page, width: 0) == nil)
    }

    @Test func terminalRowsAreTheLast12Cleaned() {
        var rows = (1...20).map { "row \($0)" }
        rows[15] = "\u{1B}[31mred\u{1B}[0m \u{202E}evil\u{0007} done"
        rows[16] = "\tindented"
        rows[17] = String(repeating: "x", count: 500)
        rows += ["   ", ""]                           // blank rows under the last one don't count
        let cleaned = TopicCards.cleanRows(rows)
        #expect(cleaned.count == 12)
        #expect(cleaned.first == "row 9")
        #expect(cleaned.last == "row 20")
        #expect(cleaned[7] == "red evil done")      // row 16: the colour sequences, the override and the bell gone
        #expect(cleaned[8] == "    indented")                // a tab becomes spaces, the indent stays
        #expect(cleaned[9].count == TopicCards.rowLimit && cleaned[9].hasSuffix("…"))
        #expect(cleaned.allSatisfy { row in !row.unicodeScalars.contains { $0.properties.generalCategory == .control } })
        #expect(TopicCards.cleanRows(["a", "b"]) == ["a", "b"])
        #expect(TopicCards.cleanRows([]) == [])
    }

    @Test func terminalRowsDropHiddenBreaksAndStrings() {
        let rows = [
            "a\u{2028}b\u{2029}c",                         // line and paragraph separators
            "soft\u{00AD}hy\u{061C}phen\u{E0041}tag",      // format characters (Cf)
            "x\u{1B}Pdevice control\u{1B}\\y",             // DCS … ST
            "x\u{1B}Xsos\u{1B}\\y\u{1B}^pm\u{1B}\\z\u{1B}_apc\u{1B}\\w",
            "c1\u{9B}31mred",                               // a C1 CSI and its parameters
            "\u{1B}[K",                                    // only an erase: a blank row
        ]
        #expect(TopicCards.cleanRows(rows) == ["abc", "softhyphentag", "xy", "xyzw", "c1red"])
    }

    @Test func itemsJSONIsCleaned() {
        let term = UUID(), page = UUID()
        let items = [
            TopicItem(tabID: page, kind: .web(url: URL(string: "https://a.test")!), title: "PR \u{202E}3004\n<b>", isOneOff: true, board: nil),
            TopicItem(tabID: term, kind: .terminal(workingDirectory: "~"), title: "claude", isOneOff: false,
                      board: TerminalBoard.Row(state: .waiting, since: now)),
        ]
        let json = TopicCards.itemsJSON(items)
        #expect(json == .array([
            .object(["tabID": .string(page.uuidString.lowercased()), "kind": .string("web"),
                     "title": .string("PR 3004 <b>"), "oneOff": .bool(true)]),
            .object(["tabID": .string(term.uuidString.lowercased()), "kind": .string("terminal"),
                     "title": .string("claude"), "state": .string("waiting")]),
        ]))
    }

    @Test func itemsCarryBadge() {
        let page = UUID(), term = UUID()
        let items = [
            TopicItem(tabID: page, kind: .web(url: URL(string: "https://a.test")!), title: "PR", isOneOff: false, board: nil, badge: 2),
            TopicItem(tabID: term, kind: .terminal(workingDirectory: "~"), title: "claude", isOneOff: false, board: nil),
        ]
        #expect(TopicCards.itemsJSON(items) == .array([
            .object(["tabID": .string(page.uuidString.lowercased()), "kind": .string("web"), "title": .string("PR"),
                     "badge": .number(2)]),
            .object(["tabID": .string(term.uuidString.lowercased()), "kind": .string("terminal"), "title": .string("claude"),
                     "state": .string("unknown")]),
        ]))
        // The strip carries the topic's badges.
        var space = Space(name: "W", slug: "w", colorHex: "#000000")
        let folder = Folder(name: "F")
        space.folders = [folder]
        var tab = BrowserTab.web(URL(string: "https://a.test")!, title: "PR")
        tab.folderID = folder.id
        space.tabs = [tab]
        let strip = TopicRules.strip(folderID: folder.id, space: space, board: [:], badges: [tab.id: 3])
        #expect(strip.map(\.badge) == [3])
        #expect(TopicRules.strip(folderID: folder.id, space: space, board: [:]).map(\.badge) == [nil])
    }

    @Test func cardMemoAnswersOncePerSecond() {
        var memo = TopicCards.CardMemo()
        let tab = UUID()
        #expect(memo.recent(tab, now: now) == nil)
        memo.store(tab, answer: .string("first"), now: now)
        #expect(memo.recent(tab, now: now.addingTimeInterval(0.5)) == .string("first"))
        #expect(memo.recent(UUID(), now: now.addingTimeInterval(0.5)) == nil)
        #expect(memo.recent(tab, now: now.addingTimeInterval(1.0)) == nil)
    }

    @Test func changeGateSendsAtMost4ASecondAndTheLastState() {
        var gate = TopicCards.ChangeGate()
        let topic = UUID(), other = UUID()
        #expect(gate.offer(topic, now: now) == .sendNow)
        // Within 250 ms: wait until the 250 ms are over, then the newest state goes.
        #expect(gate.offer(topic, now: now.addingTimeInterval(0.1)) == .later(now.addingTimeInterval(0.25)))
        #expect(gate.offer(topic, now: now.addingTimeInterval(0.2)) == .alreadyWaiting)
        // Another topic has its own clock.
        #expect(gate.offer(other, now: now.addingTimeInterval(0.2)) == .sendNow)
        // The waiting send goes out: counted as sent then.
        gate.sent(topic, now: now.addingTimeInterval(0.25))
        #expect(gate.offer(topic, now: now.addingTimeInterval(0.3)) == .later(now.addingTimeInterval(0.5)))
        gate.sent(topic, now: now.addingTimeInterval(0.5))
        #expect(gate.offer(topic, now: now.addingTimeInterval(0.8)) == .sendNow)
        gate.forget(topic)
        #expect(gate.offer(topic, now: now.addingTimeInterval(0.81)) == .sendNow)
    }

    @Test func reportedConnectorsAreCleaned() {
        let given: [(name: String, url: String)] = [
            ("Linear", "https://mcp.linear.app/sse"),
            ("Linear again", "https://mcp.linear.app/sse"),     // same address: the first stays
            ("Local", "http://localhost:3000/mcp"),
            ("Bad", "javascript:alert(1)"),
            ("Files", "file:///etc/passwd"),
            ("No host", "https://"),
            ("Two\nlines \u{202E}and an override " + String(repeating: "n", count: 200), "https://n.test/mcp"),
            ("", "https://empty-name.test/"),
        ]
        let kept = TopicCards.cleanConnectors(given)
        #expect(kept.map(\.url) == ["https://mcp.linear.app/sse", "http://localhost:3000/mcp", "https://n.test/mcp",
                                     "https://empty-name.test/"])
        #expect(kept[0].name == "Linear")
        #expect(kept[2].name.count == 100 && kept[2].name.hasPrefix("Two lines and an override n") && kept[2].name.hasSuffix("…"))
        #expect(kept[3].name == "")
        // At most 50.
        let many = (0..<80).map { (name: "c\($0)", url: "https://c\($0).test/") }
        #expect(TopicCards.cleanConnectors(many).count == 50)
        #expect(TopicCards.cleanConnectors(many).last?.name == "c49")
        // A very long address is left out rather than cut.
        #expect(TopicCards.cleanConnectors([("x", "https://x.test/" + String(repeating: "a", count: 3000))]).isEmpty)
    }

    @Test func topicChangedTravelsOnTheWire() throws {
        let topic = UUID().uuidString
        let message = PluginWire.topicChanged(topic: topic, items: .array([.object(["tabID": .string("x")])]))
        let line = try JSONEncoder().encode(message)
        let object = try #require(JSONSerialization.jsonObject(with: line) as? [String: Any])
        #expect(object["kind"] as? String == "topicChanged")
        #expect(object["topic"] as? String == topic)
        #expect(try JSONDecoder().decode(PluginWire.self, from: line) == message)
    }

    @Test func topicEventTravelsOnTheWire() throws {
        let topic = UUID().uuidString.lowercased()
        func line(_ m: PluginWire) throws -> String { String(decoding: try JSONEncoder().encode(m), as: UTF8.self) }
        func object(_ m: PluginWire) throws -> [String: Any] {
            try #require(JSONSerialization.jsonObject(with: try JSONEncoder().encode(m)) as? [String: Any])
        }
        let left = PluginWire.topicEvent(topic: topic, kind: .left, lastLook: nil)
        let o1 = try object(left)
        #expect(o1.count == 4)
        #expect(o1["kind"] as? String == "topicEvent")
        #expect(o1["topic"] as? String == topic)
        #expect(o1["event"] as? String == "left")
        #expect(o1["lastLook"] is NSNull)
        #expect(try line(left).contains(#""lastLook":null"#))
        #expect(try JSONDecoder().decode(PluginWire.self, from: JSONEncoder().encode(left)) == left)

        let look = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15T08:00:00Z
        let entered = PluginWire.topicEvent(topic: topic, kind: .entered, lastLook: look)
        let o2 = try object(entered)
        #expect(o2["event"] as? String == "entered")
        #expect(o2["lastLook"] as? String == "2027-01-15T08:00:00Z")
        #expect(try JSONDecoder().decode(PluginWire.self, from: JSONEncoder().encode(entered)) == entered)
    }

    @Test func topicTerminalEventTravelsOnTheWire() throws {
        let topic = UUID().uuidString.lowercased()
        let message = PluginWire.topicEvent(topic: topic, kind: .terminal, lastLook: nil,
                                            terminal: TopicTerminalNote(tabID: "abc", state: .needsYou))
        let data = try JSONEncoder().encode(message)
        let o = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(o["event"] as? String == "terminal")
        #expect(o["terminal"] as? String == "abc")
        #expect(o["state"] as? String == "needs_you")
        #expect(o["lastLook"] is NSNull)
        #expect(try JSONDecoder().decode(PluginWire.self, from: data) == message)

        // A terminal event without a valid terminal and state is not a message.
        let bare = Data(#"{"kind":"topicEvent","topic":"x","event":"terminal","lastLook":null}"#.utf8)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(PluginWire.self, from: bare) }
        let bogus = Data(#"{"kind":"topicEvent","topic":"x","event":"terminal","terminal":"abc","state":"bogus","lastLook":null}"#.utf8)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(PluginWire.self, from: bogus) }
    }

    @Test func topicProgramDirectory() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appending(path: "sg-tc-\(UUID().uuidString.prefix(8))").path
        try fm.createDirectory(atPath: home + "/proj", withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: home) }
        let id = UUID()
        func dir(_ wd: String?) -> String {
            ProgramTopicContext(spaceID: id, configFolder: nil, workingDirectory: wd)
                .directory(home: home, dataFolder: home + "/data", topicID: id)
        }
        #expect(dir("~/proj") == home + "/proj")
        #expect(dir(home + "/proj") == home + "/proj")
        // R-39: no project (or one that isn't a folder) → the topic's own empty folder, never
        // the data folder (other topics' conversations live there).
        let work = home + "/data/topics/" + id.uuidString.lowercased() + "/work"
        #expect(dir("~/missing") == work)
        #expect(dir(nil) == work)
        var isDirectory: ObjCBool = false
        #expect(fm.fileExists(atPath: work, isDirectory: &isDirectory) && isDirectory.boolValue)
        #expect(try fm.contentsOfDirectory(atPath: work).isEmpty)
        // Made again it is kept as it is, never emptied.
        try Data("x".utf8).write(to: URL(filePath: work + "/kept.md"))
        #expect(dir(nil) == work)
        #expect(try fm.contentsOfDirectory(atPath: work) == ["kept.md"])
    }

    // MARK: - R-37: paths the topic agent reads, resolved by the app

    private func tempFolder() throws -> String {
        let base = FileManager.default.temporaryDirectory.appending(path: "sg-resolve-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        // /var → /private/var: the folder as realpath names it.
        return TopicCards.resolvedPath(base.path)!
    }

    @Test func resolvePathFollowsSymlinks() throws {
        let base = try tempFolder()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let fm = FileManager.default
        let cwd = base + "/proj", outside = base + "/outside"
        try fm.createDirectory(atPath: cwd, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: outside, withIntermediateDirectories: true)
        try Data("s".utf8).write(to: URL(filePath: outside + "/secret"))
        try fm.createSymbolicLink(atPath: cwd + "/leak", withDestinationPath: outside)
        try fm.createSymbolicLink(atPath: cwd + "/etc", withDestinationPath: "/etc")
        try fm.createSymbolicLink(atPath: cwd + "/dangling", withDestinationPath: base + "/nowhere/x")
        // A symlink inside cwd that points outside resolves outside, also for a file not there yet.
        #expect(TopicCards.resolvedPath(cwd + "/leak/secret") == outside + "/secret")
        #expect(TopicCards.resolvedPath(cwd + "/leak/new/file.md") == outside + "/new/file.md")
        #expect(TopicCards.resolvedPath(cwd + "/etc/hosts") == "/private/etc/hosts")
        // A plain file, a missing one, the folder itself, and "//".
        #expect(TopicCards.resolvedPath(cwd + "/a.md") == cwd + "/a.md")
        #expect(TopicCards.resolvedPath(cwd) == cwd)
        #expect(TopicCards.resolvedPath(base + "//proj/") == cwd)
        // A dangling link is never passed over (it could be made to point anywhere later).
        #expect(TopicCards.resolvedPath(cwd + "/dangling") == nil)
        #expect(TopicCards.resolvedPath(cwd + "/dangling/y") == nil)
        #expect(TopicCards.resolvedPath("/") == "/")
    }

    @Test func resolvePathRefusesRelative() {
        for path in ["", "a.md", "./a.md", "~/x", "proj/../etc", "/a/../etc", "/a/./b", "/a/b\u{0}c"] {
            #expect(TopicCards.resolvedPath(path) == nil, "\(path)")
        }
        #expect(TopicCards.resolvedPath("/" + String(repeating: "a", count: 5000)) == nil)
    }

    // MARK: - R-39, R-40: where a topic agent reads without a card

    @Test func insideIsSeparatorAware() {
        #expect(TopicReadRoots.isInside("/work/plat", "/work/plat"))
        #expect(TopicReadRoots.isInside("/work/plat/a.md", "/work/plat"))
        #expect(TopicReadRoots.isInside("/work/plat/a.md", "/work/plat/"))
        #expect(!TopicReadRoots.isInside("/work/plat-7/a.md", "/work/plat"))
        #expect(!TopicReadRoots.isInside("/work", "/work/plat"))
        #expect(TopicReadRoots.isInside("/t/alpha.md", "/t/alpha.md"))
        #expect(!TopicReadRoots.isInside("/t/alpha.md.bak", "/t/alpha.md"))
        #expect(TopicReadRoots.isInside("/x", "/"))
        #expect(!TopicReadRoots.isInside("relative", "/"))
        #expect(!TopicReadRoots.isInside("/x", ""))
    }

    /// Resolved folders: data, threads, account (config), a project.
    private func readRootsWorld() throws -> (base: String, roots: (String?) -> TopicReadRoots, topic: UUID) {
        let base = try tempFolder()
        let fm = FileManager.default
        let topic = UUID()
        for folder in ["data/topics/\(topic.uuidString.lowercased())/work", "data/topics/other", "threads/Closed",
                       "config/skills/a", "config/projects", "config/commands", "proj"] {
            try fm.createDirectory(atPath: base + "/" + folder, withIntermediateDirectories: true)
        }
        let roots: (String?) -> TopicReadRoots = { project in
            let cwd = project ?? base + "/data/topics/\(topic.uuidString.lowercased())/work"
            return TopicReadRoots.make(TopicReadRoots.Inputs(
                cwd: cwd, workInData: project == nil ? "topics/\(topic.uuidString.lowercased())/work" : nil, threadFile: base + "/threads/alpha.md",
                accountFolder: base + "/config", dataFolder: base + "/data", threadsFolder: base + "/threads"))
        }
        return (base, roots, topic)
    }

    @Test func readRootsAreNarrow() throws {
        let (base, roots, topic) = try readRootsWorld()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let own = base + "/data/topics/\(topic.uuidString.lowercased())"
        let r = roots(nil)
        // The topic's own work folder, its own thread file, and five entries of the account folder.
        #expect(r.contains(own + "/work"))
        #expect(r.contains(own + "/work/notes.md"))
        #expect(r.contains(base + "/threads/alpha.md"))
        #expect(r.contains(base + "/config/CLAUDE.md"))
        #expect(r.contains(base + "/config/skills/a/SKILL.md"))
        #expect(r.contains(base + "/config/commands/x.md"))
        #expect(r.contains(base + "/config/agents/x.md"))
        #expect(r.contains(base + "/config/plugins/cache/p/plugin.json"))
        #expect(r.contains(base + "/config/plugins/marketplaces/m/marketplace.json"))
        // R-42: of plugins/ only the cache and the marketplaces, not its own records.
        #expect(!r.contains(base + "/config/plugins"))
        #expect(!r.contains(base + "/config/plugins/installed_plugins.json"))
        #expect(!r.contains(base + "/config/plugins/data/p/state.json"))
        // Never: the data folder, this topic's own conversation, another topic's, other thread
        // files (other topics, other Spaces), transcripts, history and settings.
        #expect(!r.contains(base + "/data"))
        #expect(!r.contains(own + "/conversation.json"))
        #expect(!r.contains(base + "/data/topics/other/conversation.json"))
        #expect(!r.contains(base + "/threads"))
        #expect(!r.contains(base + "/threads/beta.md"))
        #expect(!r.contains(base + "/threads/Closed/old.md"))
        #expect(!r.contains(base + "/config"))
        #expect(!r.contains(base + "/config/projects/x.jsonl"))
        #expect(!r.contains(base + "/config/history.jsonl"))
        #expect(!r.contains(base + "/config/settings.json"))
        #expect(!r.contains(base + "/config/CLAUDE.md.bak"))
        #expect(!r.contains("/etc/hosts"))
        #expect(!r.contains(base + "/proj/a.md"))
        // A project: its folder, not the work folder.
        let p = roots(base + "/proj")
        #expect(p.contains(base + "/proj/a.md"))
        #expect(!p.contains(own + "/work/a.md"))
    }

    /// A project that holds the data, threads or account folder (the home folder, say) still never
    /// reaches into them, past the narrow entries.
    @Test func projectAroundClosedFoldersStaysOut() throws {
        let (base, roots, topic) = try readRootsWorld()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let r = roots(base)
        #expect(r.contains(base + "/proj/a.md"))
        // R-42: a search over a folder that holds a closed folder asks: Grep with no path (the
        // cwd, here the project, a parent of the threads folder) and Glob on the project.
        #expect(!r.contains(base))
        #expect(!r.contains(base + "/data"))
        #expect(!r.contains(base + "/data/topics"))
        // A subfolder of the project that holds no closed folder runs.
        #expect(r.contains(base + "/proj"))
        #expect(!r.contains(base + "/data/topics/other/conversation.json"))
        #expect(!r.contains(base + "/data/topics/\(topic.uuidString.lowercased())/work/a.md"))
        #expect(!r.contains(base + "/threads/beta.md"))
        #expect(r.contains(base + "/threads/alpha.md"))
        #expect(!r.contains(base + "/config/projects/x.jsonl"))
        #expect(r.contains(base + "/config/skills/a/SKILL.md"))
        // The project is the threads folder itself: other thread files still ask.
        let t = roots(base + "/threads")
        #expect(!t.contains(base + "/threads/beta.md"))
        #expect(t.contains(base + "/threads/alpha.md"))
    }

    /// A work folder the agent turned into a link (from a terminal) is no root.
    @Test func linkedWorkFolderIsNoRoot() throws {
        let (base, roots, topic) = try readRootsWorld()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let work = base + "/data/topics/\(topic.uuidString.lowercased())/work"
        try FileManager.default.removeItem(atPath: work)
        try FileManager.default.createSymbolicLink(atPath: work, withDestinationPath: base + "/proj")
        let r = roots(nil)
        #expect(!r.contains(base + "/proj/a.md"))
        #expect(!r.contains(work + "/a.md"))
        #expect(r.contains(base + "/threads/alpha.md"))
    }

    // MARK: - The cwd's project memory (spec 2026-12-10 item 3; spike Q9, Q10)

    /// The rule as the spike found it, written out again here: every UTF-16 code unit outside
    /// [A-Za-z0-9] is "-".
    private func plainSlug(_ path: String) -> String {
        String(path.utf16.map { u -> Character in
            let ascii = (0x30...0x39).contains(u) || (0x41...0x5A).contains(u) || (0x61...0x7A).contains(u)
            return ascii ? Character(UnicodeScalar(u)!) : "-"
        })
    }

    @Test func projectSlugMatchesClaudeCode() {
        #expect(TopicReadRoots.projectSlug("/Users/karlijuhkam/Developer/goworkabit-web") == "-Users-karlijuhkam-Developer-goworkabit-web")
        #expect(TopicReadRoots.projectSlug("/Users/karlijuhkam/.herdr/worktrees/x") == "-Users-karlijuhkam--herdr-worktrees-x")
        // The spike's listing: "_" and "." and the temp folder.
        #expect(TopicReadRoots.projectSlug("/private/var/folders/42/n7jsxy9d1_l4bm7xqvpg44z80000gn/T/cctest")
                == "-private-var-folders-42-n7jsxy9d1-l4bm7xqvpg44z80000gn-T-cctest")
        // "_", space, ".", "-", "ä" (one code unit), "😀" (two: a surrogate pair). Built from
        // scalars so the source file's normalisation can't change the count.
        let odd = "/slug/a_b c.d-\u{E4}\u{1F600}"
        #expect(TopicReadRoots.projectSlug(odd) == "-slug-a-b-c-d----")
        #expect(TopicReadRoots.projectSlug(odd) == plainSlug(odd))
        // Taken as given, never normalised: precomposed "ä" is one "-"; decomposed "a" + combining
        // diaeresis keeps the "a" and makes the mark one "-".
        #expect(TopicReadRoots.projectSlug("/x\u{E4}") == "-x-")
        #expect(TopicReadRoots.projectSlug("/x\u{61}\u{308}") == "-xa-")
    }

    @Test func projectSlugOfALongPathEndsInItsHash() {
        // 200 characters stay as they are; 201 get cut to 200, "-" and the hash.
        let p200 = "/" + String(repeating: "a", count: 199)
        #expect(TopicReadRoots.projectSlug(p200) == plainSlug(p200))
        let p201 = "/" + String(repeating: "b", count: 200)
        // Hand-computed with Bun: Math.abs(javaHash(p201)).toString(36) == "86ms41".
        #expect(TopicReadRoots.projectSlug(p201) == String(plainSlug(p201).prefix(200)) + "-86ms41")
        // The spike's real folder (Q10): Claude Code named it "…-component3-abcd-v7wpkx".
        let part = "_abcdefghijklmnopqrstuvwxyz0123456789abcdefgh"
        let long = "/private/tmp/claude-501/s/149709307930/scratchpad/sg-spike-mem/slug/long"
            + (1...6).map { "/component\($0)" + part }.joined()
        #expect(long.utf16.count == 408)
        let slug = TopicReadRoots.projectSlug(long)
        #expect(slug == String(plainSlug(long).prefix(200)) + "-v7wpkx")
        #expect(slug.hasSuffix("-component3-abcd-v7wpkx"))
        // A negative hash: its absolute value (Bun: "5hvcwf"); the hash is over the path, not the slug.
        let accented = "/" + String(repeating: "\u{E9}", count: 250)
        #expect(TopicReadRoots.projectSlug(accented) == String(repeating: "-", count: 200) + "-5hvcwf")
        // Int32.min has no positive Int32: Math.abs gives 2147483648.
        #expect(TopicReadRoots.base36Magnitude(Int32.min) == String(2_147_483_648, radix: 36))
    }

    /// A folder with a `.git` folder, one inside it, a plain folder, a linked worktree of `main`
    /// (absolute and relative `gitdir:`), and a `.git` file planted to name `main`'s worktree.
    private func gitWorld() throws -> String {
        let base = try tempFolder()
        let fm = FileManager.default
        func dir(_ path: String) throws { try fm.createDirectory(atPath: base + "/" + path, withIntermediateDirectories: true) }
        func file(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: URL(filePath: base + "/" + path)) }
        for d in ["repo/.git", "repo/app/src", "plain/sub", "main/.git/worktrees/wt", "main/.git/worktrees/rel",
                  "wt/sub", "rel", "evil", "half/.git/worktrees/h", "half-wt"] { try dir(d) }
        try file("main/.git/worktrees/wt/gitdir", base + "/wt/.git\n")
        try file("wt/.git", "gitdir: " + base + "/main/.git/worktrees/wt\n")
        try file("main/.git/worktrees/rel/gitdir", "../../../../rel/.git\n")
        try file("rel/.git", "gitdir: ../main/.git/worktrees/rel\n")
        // Planted: names wt's worktree, whose back-pointer names wt, not evil.
        try file("evil/.git", "gitdir: " + base + "/main/.git/worktrees/wt\n")
        // Not a worktree's place: no back-pointer at all.
        try file("half-wt/.git", "gitdir: " + base + "/half/.git/worktrees/h\n")
        return base
    }

    @Test func memoryKeyIsTheCanonicalGitRoot() throws {
        let base = try gitWorld()
        defer { try? FileManager.default.removeItem(atPath: base) }
        #expect(TopicReadRoots.memoryKeyFolder(resolvedCwd: base + "/repo") == base + "/repo")
        #expect(TopicReadRoots.memoryKeyFolder(resolvedCwd: base + "/repo/app/src") == base + "/repo")
        #expect(TopicReadRoots.memoryKeyFolder(resolvedCwd: base + "/plain/sub") == base + "/plain/sub")
        // A linked worktree: the main worktree's root.
        #expect(TopicReadRoots.memoryKeyFolder(resolvedCwd: base + "/wt") == base + "/main")
        #expect(TopicReadRoots.memoryKeyFolder(resolvedCwd: base + "/wt/sub") == base + "/main")
        #expect(TopicReadRoots.memoryKeyFolder(resolvedCwd: base + "/rel") == base + "/main")
        // A `.git` file whose worktree doesn't point back stays its own root.
        #expect(TopicReadRoots.memoryKeyFolder(resolvedCwd: base + "/evil") == base + "/evil")
        #expect(TopicReadRoots.memoryKeyFolder(resolvedCwd: base + "/half-wt") == base + "/half-wt")
    }

    /// A `.git` that is a FIFO (or a pointer to a FIFO) is never opened: the walk returns at once
    /// with the cwd's own key. Opening a FIFO for reading blocks until a writer comes.
    @Test(.timeLimit(.minutes(1))) func aFIFOGitIsNeverRead() throws {
        let base = try tempFolder()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let fm = FileManager.default
        try fm.createDirectory(atPath: base + "/fifo/sub", withIntermediateDirectories: true)
        #expect(mkfifo(base + "/fifo/.git", 0o600) == 0)
        let start = Date()
        #expect(TopicReadRoots.memoryKeyFolder(resolvedCwd: base + "/fifo") == base + "/fifo")
        #expect(TopicReadRoots.memoryKeyFolder(resolvedCwd: base + "/fifo/sub") == base + "/fifo/sub")
        // A link to the FIFO is no regular file either.
        try fm.createDirectory(atPath: base + "/linked", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: base + "/linked/.git", withDestinationPath: base + "/fifo/.git")
        #expect(TopicReadRoots.memoryKeyFolder(resolvedCwd: base + "/linked") == base + "/linked")
        // A worktree whose back-pointer `gitdir` is a FIFO: its own folder, unread.
        try fm.createDirectory(atPath: base + "/main/.git/worktrees/wt", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: base + "/wt", withIntermediateDirectories: true)
        #expect(mkfifo(base + "/main/.git/worktrees/wt/gitdir", 0o600) == 0)
        try Data(("gitdir: " + base + "/main/.git/worktrees/wt\n").utf8).write(to: URL(filePath: base + "/wt/.git"))
        #expect(TopicReadRoots.memoryKeyFolder(resolvedCwd: base + "/wt") == base + "/wt")
        // A pointer file over the size cap is not read.
        try fm.createDirectory(atPath: base + "/big", withIntermediateDirectories: true)
        try Data(repeating: 0x61, count: 70_000).write(to: URL(filePath: base + "/big/.git"))
        #expect(TopicReadRoots.memoryKeyFolder(resolvedCwd: base + "/big") == base + "/big")
        #expect(Date().timeIntervalSince(start) < 5)
    }

    /// `withProjectMemory`: a project with an existing account folder gets its memory; the work
    /// folder and a missing account folder get none.
    @Test func inputsWithProjectMemory() throws {
        let base = try tempFolder()
        defer { try? FileManager.default.removeItem(atPath: base) }
        try FileManager.default.createDirectory(atPath: base + "/acc", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: base + "/proj", withIntermediateDirectories: true)
        func inputs(work: Bool, account: String?) -> TopicReadRoots.Inputs {
            TopicReadRoots.Inputs(cwd: base + "/proj", workInData: work ? "topics/x/work" : nil, threadFile: nil,
                                  accountFolder: account, dataFolder: base + "/data", threadsFolder: base + "/threads",
                                  projectMemory: "/stale")
        }
        #expect(inputs(work: false, account: base + "/acc").withProjectMemory().projectMemory
                == base + "/acc/projects/" + TopicReadRoots.projectSlug(base + "/proj") + "/memory")
        #expect(inputs(work: true, account: base + "/acc").withProjectMemory().projectMemory == nil)
        #expect(inputs(work: false, account: base + "/missing").withProjectMemory().projectMemory == nil)
        #expect(inputs(work: false, account: nil).withProjectMemory().projectMemory == nil)
    }

    @Test func projectMemoryFolderUsesTheResolvedGitRoot() throws {
        let base = try gitWorld()
        defer { try? FileManager.default.removeItem(atPath: base) }
        try FileManager.default.createSymbolicLink(atPath: base + "/link", withDestinationPath: base + "/repo/app")
        let account = "/acc/"
        #expect(TopicReadRoots.projectMemory(account: account, cwd: base + "/link")
                == "/acc/projects/" + TopicReadRoots.projectSlug(base + "/repo") + "/memory")
        #expect(TopicReadRoots.projectMemory(account: "/acc", cwd: base + "/wt/sub")
                == "/acc/projects/" + TopicReadRoots.projectSlug(base + "/main") + "/memory")
        #expect(TopicReadRoots.projectMemory(account: "/acc", cwd: "relative") == nil)
    }

    /// Account folder `config` with two projects' folders; the cwd is `proj` (a project).
    private func memoryWorld() throws -> (base: String, slug: String, roots: (_ work: Bool, _ memory: String?) -> TopicReadRoots) {
        let (base, _, topic) = try readRootsWorld()
        let slug = TopicReadRoots.projectSlug(base + "/proj")
        for folder in ["config/projects/\(slug)/memory", "config/projects/-other/memory"] {
            try FileManager.default.createDirectory(atPath: base + "/" + folder, withIntermediateDirectories: true)
        }
        let roots: (Bool, String?) -> TopicReadRoots = { work, memory in
            let cwd = work ? base + "/data/topics/\(topic.uuidString.lowercased())/work" : base + "/proj"
            return TopicReadRoots.make(TopicReadRoots.Inputs(
                cwd: cwd, workInData: work ? "topics/\(topic.uuidString.lowercased())/work" : nil, threadFile: base + "/threads/alpha.md",
                accountFolder: base + "/config", dataFolder: base + "/data", threadsFolder: base + "/threads",
                projectMemory: memory))
        }
        return (base, slug, roots)
    }

    @Test func theCwdsMemoryIsARoot() throws {
        let (base, slug, roots) = try memoryWorld()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let memory = base + "/config/projects/\(slug)/memory"
        let r = roots(false, memory)
        #expect(r.contains(memory))
        #expect(r.contains(memory + "/MEMORY.md"))
        #expect(r.contains(memory + "/notes/x.md"))
        // Without it: closed, as before.
        #expect(!roots(false, nil).contains(memory + "/MEMORY.md"))
    }

    @Test func otherProjectsAndTranscriptsStayClosed() throws {
        let (base, slug, roots) = try memoryWorld()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let r = roots(false, base + "/config/projects/\(slug)/memory")
        #expect(!r.contains(base + "/config/projects/\(slug)/abc.jsonl"))
        #expect(!r.contains(base + "/config/projects/\(slug)"))
        #expect(!r.contains(base + "/config/projects/-other/memory/x.md"))
        #expect(!r.contains(base + "/config/projects"))
        #expect(!r.contains(base + "/config"))
        #expect(!r.contains(base + "/config/history.jsonl"))
        // A memory path that is not `<account>/projects/<one name>/memory` is no root.
        for odd in [base + "/config/projects", base + "/config/projects/\(slug)", base + "/config",
                    base + "/config/projects/a/b/memory", base + "/elsewhere/projects/\(slug)/memory"] {
            let o = roots(false, odd)
            #expect(!o.contains(odd + "/MEMORY.md"), "\(odd)")
        }
    }

    @Test func noMemoryRootForTheWorkFolder() throws {
        let (base, slug, roots) = try memoryWorld()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let memory = base + "/config/projects/\(slug)/memory"
        #expect(!roots(true, memory).contains(memory + "/MEMORY.md"))
    }

    /// A memory folder (or its project's folder) that is a link leads nowhere: no root.
    @Test func linkedMemoryFolderIsNoRoot() throws {
        let (base, slug, roots) = try memoryWorld()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let fm = FileManager.default
        let memory = base + "/config/projects/\(slug)/memory"
        try fm.removeItem(atPath: memory)
        try fm.createSymbolicLink(atPath: memory, withDestinationPath: base + "/config/projects/-other/memory")
        #expect(!roots(false, memory).contains(memory + "/x.md"))
        #expect(!roots(false, memory).contains(base + "/config/projects/-other/memory/x.md"))
        try fm.removeItem(atPath: memory)
        try fm.createSymbolicLink(atPath: memory, withDestinationPath: base + "/threads")
        #expect(!roots(false, memory).contains(base + "/threads/beta.md"))
    }
}

/// Task 9F: `singularity.topic.projectFiles`' reading rules (`TopicProjectFiles`): the project's
/// `CLAUDE.md` and `.claude/CLAUDE.md` and the cwd's memory folder's `.md` files, regular files
/// only (lstat before open), within the caps, never through a link out of their folder. Temp
/// folders only, never the real account.
@Suite struct TopicProjectFilesTests {
    private func tempFolder() throws -> String {
        let base = FileManager.default.temporaryDirectory.appending(path: "sg-pf-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return TopicCards.resolvedPath(base.path)!
    }

    private func write(_ path: String, _ text: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(filePath: path))
    }

    /// `proj` (a project) and the account folder `acc` holding its memory folder.
    private func world() throws -> (base: String, memory: String, inputs: (_ work: Bool) -> TopicReadRoots.Inputs) {
        let base = try tempFolder()
        let fm = FileManager.default
        for folder in ["proj", "data/topics/t/work", "threads", "acc/projects/-other/memory"] {
            try fm.createDirectory(atPath: base + "/" + folder, withIntermediateDirectories: true)
        }
        let memory = base + "/acc/projects/" + TopicReadRoots.projectSlug(base + "/proj") + "/memory"
        try fm.createDirectory(atPath: memory, withIntermediateDirectories: true)
        let inputs: (Bool) -> TopicReadRoots.Inputs = { work in
            TopicReadRoots.Inputs(cwd: work ? base + "/data/topics/t/work" : base + "/proj",
                                  workInData: work ? "topics/t/work" : nil, threadFile: base + "/threads/a.md",
                                  accountFolder: base + "/acc", dataFolder: base + "/data", threadsFolder: base + "/threads")
        }
        return (base, memory, inputs)
    }

    private func names(_ files: [TopicProjectFiles.File]) -> [String] { files.map(\.name) }

    @Test func memoryNamesOrderAndLimits() {
        #expect(TopicProjectFiles.memoryNames(["b.md", "MEMORY.md", "a.md", ".hidden.md", "x.txt", "sub/c.md", "Z.md", ".md", "noext"])
                == ["MEMORY.md", "Z.md", "a.md", "b.md"])
        #expect(TopicProjectFiles.memoryNames(["a.md"]) == ["a.md"])
        let many = (0..<300).map { String(format: "n%03d.md", $0) } + ["MEMORY.md"]
        let kept = TopicProjectFiles.memoryNames(many)
        #expect(kept.count == TopicProjectFiles.maxMemoryFiles)
        #expect(kept.first == "MEMORY.md")
        #expect(kept[1] == "n000.md")
        #expect(TopicProjectFiles.maxFileBytes == 64 * 1024)
        #expect(TopicProjectFiles.maxTotalBytes == 512 * 1024)
        #expect(TopicProjectFiles.maxMemoryFiles == 200)
        #expect(TopicProjectFiles.projectNames == ["CLAUDE.md", ".claude/CLAUDE.md"])
    }

    @Test func readsTheProjectsInstructionsAndMemoryOnly() throws {
        let (base, memory, inputs) = try world()
        defer { try? FileManager.default.removeItem(atPath: base) }
        try write(base + "/proj/CLAUDE.md", "root rules")
        try write(base + "/proj/.claude/CLAUDE.md", "dot rules")
        try write(base + "/proj/secret.txt", "no")
        try write(base + "/proj/.claude/settings.json", "{}")
        try write(memory + "/MEMORY.md", "- [a](a.md)")
        try write(memory + "/a.md", "fact a")
        try write(memory + "/notes.txt", "no")
        try write(base + "/acc/projects/-other/memory/MEMORY.md", "other")
        try write(base + "/acc/CLAUDE.md", "account")
        let files = TopicProjectFiles.read(inputs(false))
        #expect(names(files) == ["CLAUDE.md", ".claude/CLAUDE.md", "memory/MEMORY.md", "memory/a.md"])
        #expect(files.map(\.text) == ["root rules", "dot rules", "- [a](a.md)", "fact a"])
    }

    @Test func emptyForTheWorkFolderAndWithoutAnAccount() throws {
        let (base, _, inputs) = try world()
        defer { try? FileManager.default.removeItem(atPath: base) }
        try write(base + "/data/topics/t/work/CLAUDE.md", "planted")
        #expect(TopicProjectFiles.read(inputs(true)).isEmpty)
        // No account folder: the project's instructions still come, no memory.
        try write(base + "/proj/CLAUDE.md", "root")
        var noAccount = inputs(false)
        noAccount.accountFolder = nil
        #expect(names(TopicProjectFiles.read(noAccount)) == ["CLAUDE.md"])
    }

    /// A leaf link out of the folder, a linked `.claude` folder (goworkabit-web's kind), and a
    /// linked memory file are all left out. A link that stays inside its folder is read.
    @Test func linksOutOfTheFolderAreLeftOut() throws {
        let (base, memory, inputs) = try world()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let fm = FileManager.default
        try write(base + "/outside/CLAUDE.md", "outside")
        try write(base + "/outside/dot/CLAUDE.md", "outside dot")
        try fm.createSymbolicLink(atPath: base + "/proj/CLAUDE.md", withDestinationPath: base + "/outside/CLAUDE.md")
        try fm.createSymbolicLink(atPath: base + "/proj/.claude", withDestinationPath: base + "/outside/dot")
        try write(base + "/acc/projects/-other/memory/b.md", "other project")
        try fm.createSymbolicLink(atPath: memory + "/b.md", withDestinationPath: base + "/acc/projects/-other/memory/b.md")
        try write(memory + "/real.md", "real")
        try fm.createSymbolicLink(atPath: memory + "/same.md", withDestinationPath: memory + "/real.md")
        #expect(names(TopicProjectFiles.read(inputs(false))) == ["memory/real.md", "memory/same.md"])
        // A link inside the project is fine.
        try fm.removeItem(atPath: base + "/proj/CLAUDE.md")
        try write(base + "/proj/docs/rules.md", "inside")
        try fm.createSymbolicLink(atPath: base + "/proj/CLAUDE.md", withDestinationPath: base + "/proj/docs/rules.md")
        #expect(TopicProjectFiles.read(inputs(false)).first == TopicProjectFiles.File(name: "CLAUDE.md", text: "inside"))
    }

    /// A linked memory folder (to another project's) is no memory at all.
    @Test func aLinkedMemoryFolderIsNotRead() throws {
        let (base, memory, inputs) = try world()
        defer { try? FileManager.default.removeItem(atPath: base) }
        try FileManager.default.removeItem(atPath: memory)
        try write(base + "/acc/projects/-other/memory/MEMORY.md", "other")
        try FileManager.default.createSymbolicLink(atPath: memory, withDestinationPath: base + "/acc/projects/-other/memory")
        #expect(TopicProjectFiles.read(inputs(false)).isEmpty)
    }

    /// A FIFO is never opened (it would block); a folder named like a file is skipped.
    @Test(.timeLimit(.minutes(1))) func onlyRegularFilesAreRead() throws {
        let (base, memory, inputs) = try world()
        defer { try? FileManager.default.removeItem(atPath: base) }
        #expect(mkfifo(base + "/proj/CLAUDE.md", 0o600) == 0)
        #expect(mkfifo(memory + "/MEMORY.md", 0o600) == 0)
        try FileManager.default.createDirectory(atPath: memory + "/dir.md", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: memory + "/fifo-link.md", withDestinationPath: memory + "/MEMORY.md")
        try write(memory + "/ok.md", "ok")
        let start = Date()
        #expect(names(TopicProjectFiles.read(inputs(false))) == ["memory/ok.md"])
        #expect(Date().timeIntervalSince(start) < 5)
    }

    /// Over 64 KB, not UTF-8 or holding a NUL: left out. The total stops at 512 KB, in order.
    @Test func capsAndTextRules() throws {
        let (base, memory, inputs) = try world()
        defer { try? FileManager.default.removeItem(atPath: base) }
        let fm = FileManager.default
        try write(base + "/proj/CLAUDE.md", String(repeating: "a", count: TopicProjectFiles.maxFileBytes))
        try write(base + "/proj/.claude/CLAUDE.md", String(repeating: "b", count: TopicProjectFiles.maxFileBytes + 1))
        try Data([0x66, 0xFF, 0xFE]).write(to: URL(filePath: memory + "/bad.md"))
        try write(memory + "/nul.md", "a\u{0}b")
        try fm.createDirectory(atPath: memory, withIntermediateDirectories: true)
        // Nine more full files: 1 + 9 = 10 × 64 KB > 512 KB, so the last two don't fit.
        for i in 0..<9 { try write(memory + "/m\(i).md", String(repeating: "m", count: TopicProjectFiles.maxFileBytes)) }
        let files = TopicProjectFiles.read(inputs(false))
        #expect(names(files) == ["CLAUDE.md"] + (0..<7).map { "memory/m\($0).md" })
        #expect(files.reduce(0) { $0 + $1.text.utf8.count } <= TopicProjectFiles.maxTotalBytes)
    }

    /// A project that is (or holds) the account folder: its CLAUDE.md is the account's, which
    /// loads by itself, and a closed folder's files are never handed out.
    @Test func aProjectInsideAClosedFolderGetsNothingFromIt() throws {
        let (base, _, inputs) = try world()
        defer { try? FileManager.default.removeItem(atPath: base) }
        try write(base + "/threads/CLAUDE.md", "threads")
        var odd = inputs(false)
        odd.cwd = base + "/threads"
        #expect(TopicProjectFiles.read(odd).isEmpty)
    }
}
