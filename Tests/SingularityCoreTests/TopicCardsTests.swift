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
}
