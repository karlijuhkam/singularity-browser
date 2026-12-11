import Foundation
import Testing
@testable import SingularityCore

/// The repo's topic-agent plugin (the build scripts ship this folder inside the app). Its logic is
/// tested in Tests/plugins/topic-agent.test.ts; this checks the manifest and packages pass the app.
private let topicAgentFolder = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "Plugins/topic-agent", directoryHint: .isDirectory)

@Suite struct TopicAgentPluginTests {
    @Test func manifestLoads() throws {
        let manifest = try PluginManifest.load(from: topicAgentFolder)
        #expect(manifest.id == "topic-agent")
        #expect(manifest.background == "background.ts")
        #expect(manifest.panel == .init(page: "stream.tsx", title: "Today"))
        #expect(manifest.permissions.programs == ["claude"])
        // No CLAUDE_CONFIG_DIR: the app sets each topic program's account itself.
        #expect(manifest.permissions.programEnv == ["CLAUDE_AGENT_SDK_VERSION", "CLAUDE_CODE_ENTRYPOINT",
                                                    "CLAUDE_CODE_SDK_READS_SESSION_STATE"])
        #expect(manifest.permissions.browser && manifest.permissions.topics && manifest.permissions.today)
        #expect(!manifest.permissions.frontTab && !manifest.permissions.terminals && !manifest.permissions.ask)
        #expect(manifest.permissions.commands.isEmpty && manifest.permissions.network.isEmpty)
    }

    /// The same packages and lock as the Assistant's.
    @Test func packagesPassTheCheck() throws {
        let summary = try PluginPackages.check(folder: topicAgentFolder)
        #expect(summary.packages == [PluginPackage(name: "@anthropic-ai/claude-agent-sdk", version: "0.3.323"),
                                     PluginPackage(name: "preact", version: "11.2.0"),
                                     PluginPackage(name: "zod", version: "4.6.7")])
        #expect(summary.lockedCount == 105)
    }

    @Test func isListedButNeverOfferedAsThePanel() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "sg-topic-agent-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: topicAgentFolder, to: root.appending(path: "topic-agent"))
        let plugins = BundledPlugins.list(in: root)
        #expect(plugins.map(\.id) == ["topic-agent"])
        #expect(plugins.first?.topics == true)
        #expect(BundledPlugins.offeredPanelTitle(plugins) == nil)
    }
}
