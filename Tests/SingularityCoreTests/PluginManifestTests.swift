import Foundation
import Testing
@testable import SingularityCore

/// The `topics` permission (plan 2 of the topic workspace): one program per topic, under the
/// topic's Space account. It needs a program, the browser and a panel.
@Suite struct PluginManifestTests {
    private func manifest(_ perms: String, panel: Bool = true) throws -> PluginManifest {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "sing-topics-\(UUID().uuidString)", directoryHint: .isDirectory)
            .appending(path: "x", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        try Data("// stub".utf8).write(to: dir.appending(path: "background.ts"))
        try Data("<!doctype html>".utf8).write(to: dir.appending(path: "panel.html"))
        let panelJSON = panel ? #","panel":{"page":"panel.html","title":"X"}"# : ""
        let json = #"{"id":"x","name":"X","version":"1","description":"d","author":"a","background":"background.ts"\#(panelJSON),"permissions":{\#(perms)}}"#
        try Data(json.utf8).write(to: dir.appending(path: "plugin.json"))
        return try PluginManifest.load(from: dir)
    }

    @Test func topicsNeedsProgramsBrowserPanel() throws {
        let full = try manifest(#""topics":true,"browser":true,"programs":["claude"]"#)
        #expect(full.permissions.topics)
        #expect(try !manifest("").permissions.topics)

        #expect(throws: PluginError.topicsNeedProgram) { _ = try manifest(#""topics":true"#) }
        #expect(throws: PluginError.topicsNeedBrowser) { _ = try manifest(#""topics":true,"programs":["claude"]"#) }
        #expect(throws: PluginError.topicsNeedPanel) {
            _ = try manifest(#""topics":true,"browser":true,"programs":["claude"]"#, panel: false)
        }
        #expect(PluginError.topicsNeedProgram.userMessage == "it asks for topics but has no program")
        #expect(PluginError.topicsNeedBrowser.userMessage == "it asks for topics but doesn't use the browser")
        #expect(PluginError.topicsNeedPanel.userMessage == "it asks for topics but has no panel")
    }

    @Test func topicsIsAWidening() {
        let old = PluginManifest.Permissions(programs: ["claude"], browser: true)
        let new = PluginManifest.Permissions(programs: ["claude"], browser: true, topics: true)
        #expect(new.widens(old))
        #expect(!new.widens(new))
        #expect(!old.widens(new))
    }

    @Test func todayNeedsTopics() throws {
        #expect(throws: PluginError.todayNeedsTopics) {
            _ = try manifest(#""today":true,"browser":true,"programs":["claude"]"#)
        }
        #expect(PluginError.todayNeedsTopics.userMessage == "it asks for today but not for topics")
    }

    @Test func todayDecodes() throws {
        let m = try manifest(#""today":true,"topics":true,"browser":true,"programs":["claude"]"#)
        #expect(m.permissions.today)
        #expect(try !manifest("").permissions.today)
    }

    @Test func todayIsAWidening() {
        let old = PluginManifest.Permissions(programs: ["claude"], browser: true, topics: true)
        let new = PluginManifest.Permissions(programs: ["claude"], browser: true, topics: true, today: true)
        #expect(new.widens(old))
        #expect(!new.widens(new))
        #expect(!old.widens(new))
    }

    @Test func todayHasASheetLine() {
        let line = "Leads your day as Today: reads the facts of every topic in every Space with Topics on, "
            + "on your default Claude account, and writes its diary to your vault"
        let with = PermissionDescriptions.lines(for: .init(programs: ["claude"], browser: true, topics: true, today: true), commandPaths: [:])
        #expect(with.contains(line))
        #expect(!PermissionDescriptions.lines(for: .init(programs: ["claude"], browser: true, topics: true), commandPaths: [:]).contains(line))
    }

    @Test func topicsHasASheetLine() {
        let line = "Runs an agent for each topic in Spaces with Topics on, under that Space's Claude account; "
            + "it acts in the topic's terminals without asking"
        let with = PermissionDescriptions.lines(for: .init(programs: ["claude"], browser: true, topics: true), commandPaths: [:])
        #expect(with.contains(line))
        #expect(!PermissionDescriptions.lines(for: .init(programs: ["claude"], browser: true), commandPaths: [:]).contains(line))
    }

    @Test func wireCarriesTheTopicOnlyWhenGiven() throws {
        let topic = UUID().uuidString
        let tagged = PluginWire.startProgram(programID: 3, program: "claude", arguments: [], environment: [:], topic: topic)
        let back = try JSONDecoder().decode(PluginWire.self, from: JSONEncoder().encode(tagged))
        #expect(back == tagged)
        // Untagged: the line has no "topic" key at all (old plugins' lines are unchanged).
        let plain = String(decoding: try JSONEncoder().encode(
            PluginWire.startProgram(programID: 3, program: "claude", arguments: [], environment: [:])), as: UTF8.self)
        #expect(!plain.contains("topic"))
        #expect(try JSONDecoder().decode(PluginWire.self, from: Data(
            #"{"kind":"startProgram","programID":4,"program":"x","arguments":[],"topic":"\#(topic)"}"#.utf8))
                == .startProgram(programID: 4, program: "x", arguments: [], environment: [:], topic: topic))
    }

    @Test func topicPagesTravelOnTheWire() throws {
        let topic = UUID().uuidString
        for message in [PluginWire.panelMessage(requestID: 2, payload: .string("x"), topic: topic),
                        .topicPost(topic: topic, payload: .object(["a": .number(1)]))] {
            #expect(try JSONDecoder().decode(PluginWire.self, from: JSONEncoder().encode(message)) == message)
        }
        // The plugin's own page: no "topic" key (old lines are unchanged).
        let plain = String(decoding: try JSONEncoder().encode(PluginWire.panelMessage(requestID: 2, payload: .null)), as: UTF8.self)
        #expect(!plain.contains("topic"))
        #expect(try JSONDecoder().decode(PluginWire.self, from: Data(
            #"{"kind":"topicPost","topic":"\#(topic)","payload":"hi"}"#.utf8)) == .topicPost(topic: topic, payload: .string("hi")))
        // host.ts learns whether it may post to a topic.
        #expect(PluginProcess.permissionFlags(.init(topics: true)).contains(#""topics":true"#))
        #expect(PluginProcess.permissionFlags(.init()).contains(#""topics":false"#))
    }
}
