import Foundation
import Testing
@testable import Singularity
@testable import SingularityCore

private let repoRoot = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let bunPath = repoRoot.appending(path: "Vendor/bun/bun")
private let hostScript = repoRoot.appending(path: "Resources/plugin-host/host.ts")
private let hasBun = FileManager.default.isExecutableFile(atPath: bunPath.path)
private let echoProgram = repoRoot.appending(path: "Tests/SingularityCoreTests/Fixtures/echo-program.sh")

/// Two fixture plugins ("todayplug" has `topics` + `today`, "topicsonly" only `topics`), both with a
/// background that calls `singularity.today.*` for a page message and keeps `onEvent` events.
private struct TodayWorkspace {
    let root: URL
    let program: URL
    var paths: Paths { Paths(root: root) }

    init() throws {
        root = URL(filePath: "/private/tmp/sg-tdy-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        program = root.appending(path: "fixture-program")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: echoProgram, to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        try make("todayplug", today: true)
        try make("topicsonly", today: false)
    }

    private func make(_ id: String, today: Bool) throws {
        let plugin = paths.pluginsDirectory.appending(path: id, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)
        func write(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: plugin.appending(path: path)) }
        try write("plugin.json", """
            {"id": "\(id)", "name": "Fixture \(id)", "version": "1.0.0", "description": "A test plugin.",
             "author": "Tests", "background": "background.ts",
             "panel": {"page": "panel.html", "title": "Today"},
             "permissions": {"programs": ["fixture"], "browser": true, "topics": true\(today ? ", \"today\": true" : "")}}
            """)
        try write("panel.html", "<!doctype html><html><head><title>t</title></head><body></body></html>")
        try write("background.ts", """
            import { singularity } from "singularity";
            const events: unknown[] = [];
            if (singularity.today) singularity.today.onEvent((e) => { events.push(e); });
            singularity.onPageMessage(async ({ payload }) => {
              const p = payload as any;
              if (p.events) return { events };
              if (!singularity.today) return { noToday: true };
              if (p.call === "facts") return await singularity.today.facts();
              if (p.call === "state") return await singularity.today.state();
              if (p.call === "setPlan") return await singularity.today.setPlan(p.items, p.current);
              if (p.call === "advance") return await singularity.today.advance();
              if (p.call === "endDay") return await singularity.today.endDay();
              if (p.call === "reportConnectors") return await singularity.today.reportConnectors(p.connectors);
              if (p.call === "closeTopic") return await singularity.today.closeTopic(p.topicID);
              if (p.call === "endsReceived") return await singularity.today.endsReceived(p.dayKeys);
              return { unknown: true };
            });
            """)
    }

    func approve(_ id: String) throws -> PluginApproval {
        let scan = PluginScan.scan(folder: paths.pluginsDirectory.appending(path: id, directoryHint: .isDirectory))
        guard let manifest = scan.validManifest, let snapshot = scan.snapshot else {
            struct NotReady: Error {}
            throw NotReady()
        }
        return PluginApproval(fingerprint: snapshot.fingerprint, permissions: manifest.permissions,
                              commandPaths: ["fixture": program.path], enabledSpaces: [],
                              developmentMode: false, approvedAt: Date(), fileHashes: snapshot.fileHashes)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

extension AppTests {
/// `singularity.today.*` under the real Bun host: requests reach `PluginManager.todayRequestHandler`
/// only for a plugin approved with `today`, and `sendTodayEvent` reaches `singularity.today.onEvent`.
@MainActor
@Suite(.serialized, .enabled(if: hasBun, "Vendor/bun/bun is missing (run scripts/fetch-bun.sh)"))
struct TodayPluginTests {
    private func makeRig() async throws -> (TodayWorkspace, PluginManager) {
        MainRunLoopGuard.start
        let ws = try TodayWorkspace()
        try PluginStateStore(file: ws.paths.pluginStateFile)
            .save(["todayplug": try ws.approve("todayplug"), "topicsonly": try ws.approve("topicsonly")])
        let manager = PluginManager(paths: ws.paths, runtime: bunPath, host: hostScript,
                                    programs: .live(environment: [:], loginPath: { "/usr/bin:/bin" }))
        manager.start()
        try await waitUntil("the plugins to run", limit: .seconds(20)) {
            manager.plugin("todayplug")?.runState == .running && manager.plugin("topicsonly")?.runState == .running
        }
        return (ws, manager)
    }

    private func finish(_ ws: TodayWorkspace, _ manager: PluginManager) {
        manager.terminateAll()
        ws.remove()
    }

    private func ask(_ manager: PluginManager, _ id: String, _ payload: [String: JSONValue]) async -> [String: JSONValue] {
        guard case .object(let fields)? = await manager.sendFromPanel(pluginID: id, payload: .object(payload)) else {
            Issue.record("no answer")
            return [:]
        }
        return fields
    }

    @Test(.timeLimit(.minutes(2))) func todayRequestsNeedThePermission() async throws {
        let (ws, manager) = try await makeRig()
        defer { finish(ws, manager) }
        manager.todayRequestHandler = { _, _, _ in .object(["ok": .bool(true)]) }
        // A plugin with `topics` only: the API isn't there for the background, and the app refuses too.
        #expect(await ask(manager, "topicsonly", ["call": .string("facts")]) == ["noToday": .bool(true)])
        let answer = await manager.answerTodayRequest(pluginID: "topicsonly", name: "today.facts", payload: .object([:]))
        #expect(answer == .object(["ok": .bool(false), "error": .string("needs the today permission")]))
    }

    @Test(.timeLimit(.minutes(2))) func withoutAHandlerTodayIsNotAvailable() async throws {
        let (ws, manager) = try await makeRig()
        defer { finish(ws, manager) }
        let a = await ask(manager, "todayplug", ["call": .string("facts")])
        #expect(a["ok"] == .bool(false))
        #expect(a["error"] == .string("Today is not available"))
    }

    @Test(.timeLimit(.minutes(2))) func requestsReachTheHandlerWithTheirName() async throws {
        let (ws, manager) = try await makeRig()
        defer { finish(ws, manager) }
        var seen: [(String, String, [String: JSONValue])] = []
        manager.todayRequestHandler = { id, name, fields in
            seen.append((id, name, fields))
            return .object(["ok": .bool(true), "name": .string(name)])
        }
        let facts = await ask(manager, "todayplug", ["call": .string("facts")])
        #expect(facts["ok"] == .bool(true) && facts["name"] == .string("today.facts"))
        _ = await ask(manager, "todayplug", ["call": .string("state")])
        let items: JSONValue = .array([.object(["kind": .string("topic"), "topicID": .string("t1")]),
                                       .object(["kind": .string("line"), "title": .string("Call")])])
        _ = await ask(manager, "todayplug", ["call": .string("setPlan"), "items": items, "current": .string("t1")])
        _ = await ask(manager, "todayplug", ["call": .string("advance")])
        _ = await ask(manager, "todayplug", ["call": .string("endDay")])
        let list: JSONValue = .array([.object(["name": .string("Linear"), "url": .string("https://x.test/mcp")])])
        _ = await ask(manager, "todayplug", ["call": .string("reportConnectors"), "connectors": list])
        _ = await ask(manager, "todayplug", ["call": .string("closeTopic"), "topicID": .string("t1")])
        _ = await ask(manager, "todayplug", ["call": .string("endsReceived"), "dayKeys": .array([.string("2027-01-14")])])
        #expect(seen.map(\.1) == ["today.facts", "today.state", "today.setPlan", "today.advance", "today.endDay",
                                  "today.reportConnectors", "today.closeTopic", "today.endsReceived"])
        #expect(seen[7].2["dayKeys"] == .array([.string("2027-01-14")]))
        #expect(seen.allSatisfy { $0.0 == "todayplug" })
        #expect(seen[2].2["items"] == items && seen[2].2["current"] == .string("t1"))
        #expect(seen[5].2["connectors"] == list)
        #expect(seen[6].2["topicID"] == .string("t1"))
    }

    @Test(.timeLimit(.minutes(2))) func onEventReceivesATodayEvent() async throws {
        let (ws, manager) = try await makeRig()
        defer { finish(ws, manager) }
        manager.sendTodayEvent(kind: "limit", payload: .object(["activeMinutes": .number(240)]))
        var count = 0
        for _ in 0..<100 where count == 0 {
            let a = await ask(manager, "todayplug", ["events": .bool(true)])
            if case .array(let e)? = a["events"] { count = e.count }
            if count == 0 { try await Task.sleep(for: .milliseconds(100)) }
        }
        let a = await ask(manager, "todayplug", ["events": .bool(true)])
        #expect(a["events"] == .array([.object(["kind": .string("limit"), "activeMinutes": .number(240)])]))
        // A plugin without `today` is sent nothing (its background has no handler anyway).
        let other = await ask(manager, "topicsonly", ["events": .bool(true)])
        #expect(other["events"] == .array([]))
    }

    @Test func todayEventSinkReceivesInsteadOfThePlugins() {
        let manager = PluginManager(paths: Paths(root: URL(filePath: "/private/tmp/sg-tdy-none")), runtime: bunPath,
                                    host: hostScript, programs: .live(environment: [:], loginPath: { "/usr/bin:/bin" }))
        var got: [(String, JSONValue)] = []
        manager.todayEventSink = { kind, payload in got.append((kind, payload)) }
        manager.sendTodayEvent(kind: "dayStarted", payload: .object([:]))
        #expect(got.count == 1 && got[0].0 == "dayStarted")
    }
}
}
