import Foundation
import Testing
@testable import Singularity
import SingularityCore

extension AppTests {
/// Topic commands: the toggle's rule, walking the sidebar, the palette's entries and Edit Space's
/// fields. Reuses `TopicStateTests`' fixture (a real AppState, no shell, no key window).
@MainActor
@Suite(.serialized) struct TopicCommandsTests {
    let base = TopicStateTests()

    @Test func toggleNeedsSpaceSwitch() throws {
        let f = try base.make(topicsEnabled: false)
        defer { base.finish(f) }
        #expect(!f.state.topicsAvailable(in: nil))
        f.state.toggleWindowMode(in: nil)
        #expect(f.state.windowMode(in: nil) == .classic)
        #expect(!f.state.topicCommandsAvailable(in: nil))
        f.state.mutateSpace(f.workID) { $0.topicsEnabled = true }
        #expect(f.state.windowModeToggleTitle(in: nil) == "Topics")
        f.state.toggleWindowMode(in: nil)
        #expect(f.state.windowMode(in: nil) == .topics)
        #expect(f.state.windowModeToggleTitle(in: nil) == "Classic")
        f.state.toggleWindowMode(in: nil)
        #expect(f.state.windowMode(in: nil) == .classic)
    }

    @Test func nextTopicFollowsSidebarOrder() async throws {
        let f = try base.make()
        defer { base.finish(f) }
        let ids = try await base.writeTopics(f)
        // Outside topic mode the commands are off.
        #expect(f.state.adjacentTopic(1, in: nil) == nil)
        f.state.setWindowMode(.topics, in: nil)
        let order = f.state.topicGroups(in: nil).flatMap(\.topics).map(\.id)
        #expect(Set(order) == [ids.alpha, ids.beta])
        // Nothing selected: below gives the first, above the last.
        #expect(f.state.adjacentTopic(1, in: nil) == order.first)
        #expect(f.state.adjacentTopic(-1, in: nil) == order.last)
        f.state.enterTopic(order[0], in: nil)
        #expect(f.state.adjacentTopic(-1, in: nil) == nil)
        f.state.selectAdjacentTopic(1, in: nil)
        #expect(f.state.selectedTopic(in: nil)?.id == order[1])
        #expect(f.state.adjacentTopic(1, in: nil) == nil)
        // Back and forward go through the visits.
        #expect(f.state.canTopicBack(in: nil))
        f.state.topicBack(in: nil)
        #expect(f.state.selectedTopic(in: nil)?.id == order[0])
        #expect(f.state.canTopicForward(in: nil))
    }

    @Test func paletteListsTopicsOnlyInTopicsMode() async throws {
        let f = try base.make()
        defer { base.finish(f) }
        let topics = try await base.writeTopics(f)
        func commandIDs() -> [String] {
            PaletteResults.items(for: "", mode: .newTab, state: f.state).map(\.id)
        }
        let classic = commandIDs()
        #expect(!classic.contains { $0.hasPrefix("cmd-go-topic-") })
        #expect(classic.contains("cmd-new-topic"))
        f.state.setWindowMode(.topics, in: nil)
        let inTopics = commandIDs()
        #expect(inTopics.contains("cmd-go-topic-\(topics.alpha)"))
        #expect(inTopics.contains("cmd-go-topic-\(topics.beta)"))
        #expect(!inTopics.contains("cmd-close-topic"))
        f.state.enterTopic(topics.alpha, in: nil)
        let titles = PaletteResults.items(for: "", mode: .newTab, state: f.state).map(\.title)
        #expect(titles.contains("Go to Topic: Alpha topic"))
        #expect(titles.contains("Close Topic: Alpha topic"))
        // Topics off for the Space: no topic entries at all.
        f.state.mutateSpace(f.workID) { $0.topicsEnabled = false }
        #expect(!commandIDs().contains { $0.hasSuffix("-topic") || $0.contains("-topic-") || $0 == "cmd-new-topic" })
    }

    @Test func newTopicRequestWaitsForAFieldThatAppearsLater() throws {
        let f = try base.make()
        defer { base.finish(f) }
        // From classic mode: the request is made together with the mode switch, before any field exists.
        #expect(f.state.windowMode(in: nil) == .classic)
        f.state.startNewTopic(in: nil)
        #expect(f.state.windowMode(in: nil) == .topics)
        #expect(f.state.newTopicFocusPending)
        #expect(f.state.takeNewTopicFocus())
        #expect(!f.state.takeNewTopicFocus()) // taken once
        // Topics off: no request.
        f.state.mutateSpace(f.workID) { $0.topicsEnabled = false }
        f.state.startNewTopic(in: nil)
        #expect(!f.state.newTopicFocusPending)
    }

    @Test func pageCommandsAreOffWhileStageIsClosed() async throws {
        let f = try base.make()
        defer { base.finish(f) }
        let topics = try await base.writeTopics(f)
        #expect(f.state.pageCommandsAvailable(in: nil)) // classic
        f.state.setWindowMode(.topics, in: nil)
        f.state.enterTopic(topics.alpha, in: nil)
        f.state.putOnStage(f.a1, in: nil)
        #expect(f.state.pageCommandsAvailable(in: nil))
        f.state.closeStage(in: nil)
        #expect(!f.state.pageCommandsAvailable(in: nil))
    }

    @Test func editSpaceStoresAccountFolderTrimmedOrNil() throws {
        let f = try base.make(topicsEnabled: false)
        defer { base.finish(f) }
        f.state.setTopicSettings(spaceID: f.workID, enabled: true, claudeFolder: "  ~/.claude-work \n",
                                 connectors: " https://mcp.slack.com/* \n\n  \nhttps://x.example/mcp\n")
        #expect(f.work.topicsEnabled)
        #expect(f.work.claudeConfigFolder == "~/.claude-work")
        #expect(f.work.topicConnectors == ["https://mcp.slack.com/*", "https://x.example/mcp"])
        f.state.setTopicSettings(spaceID: f.workID, enabled: true, claudeFolder: "   ", connectors: "")
        #expect(f.work.claudeConfigFolder == nil)
        #expect(f.work.topicConnectors.isEmpty)
    }
}
}
