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

    /// ⌃⌘T needs the Space's Topics and, in classic, a topic to focus (owner correction: it no
    /// longer switches an empty classic window into topics).
    @Test func toggleNeedsSpaceSwitch() async throws {
        let f = try base.make(topicsEnabled: false)
        defer { base.finish(f) }
        #expect(!f.state.topicsAvailable(in: nil))
        f.state.toggleWindowMode(in: nil)
        #expect(f.state.windowMode(in: nil) == .classic)
        #expect(!f.state.topicCommandsAvailable(in: nil))
        _ = try await base.writeTopics(f)
        f.state.selectTab(f.a1)
        // Topics off: a tab in a topic's folder still focuses nothing.
        #expect(!f.state.windowModeToggleEnabled(in: nil))
        f.state.toggleWindowMode(in: nil)
        #expect(f.state.windowMode(in: nil) == .classic)
        f.state.mutateSpace(f.workID) { $0.topicsEnabled = true }
        #expect(f.state.windowModeToggleTitle(in: nil) == "Focus on Topic")
        #expect(f.state.windowModeToggleEnabled(in: nil))
        f.state.toggleWindowMode(in: nil)
        #expect(f.state.windowMode(in: nil) == .topics)
        #expect(f.state.windowModeToggleTitle(in: nil) == "Back to Classic")
        f.state.toggleWindowMode(in: nil)
        #expect(f.state.windowMode(in: nil) == .classic)
    }

    @Test func nextTopicFollowsSidebarOrder() async throws {
        let f = try base.make()
        defer { base.finish(f) }
        let ids = try await base.writeTopics(f)
        // Classic lists the topics too (owner correction 2): the commands are on there, and off
        // only without Topics (`toggleNeedsSpaceSwitch`).
        #expect(f.state.topicCommandsAvailable(in: nil))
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
        // Classic showing a tab in no topic: below starts from the top again, not from the
        // window's last topic.
        f.state.setWindowMode(.classic, in: nil)
        f.state.selectTab(f.loose)
        #expect(!f.state.showsClassicTopic(in: nil))
        #expect(f.state.adjacentTopic(1, in: nil) == order.first)
        #expect(f.state.adjacentTopic(-1, in: nil) == order.last)
    }

    /// The palette's "Go to Topic" entries are there wherever the Space has Topics on: in focus,
    /// and in classic, whose sidebar lists the topics (owner correction 2).
    @Test func paletteListsTopicsWhereverTopicsAreOn() async throws {
        let f = try base.make()
        defer { base.finish(f) }
        let topics = try await base.writeTopics(f)
        func commandIDs() -> [String] {
            PaletteResults.items(for: "", mode: .newTab, state: f.state).map(\.id)
        }
        let classic = commandIDs()
        #expect(classic.contains("cmd-go-topic-\(topics.alpha)"))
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
        // Classic showing a tab in no topic: no "Close Topic" for the window's last topic.
        f.state.setWindowMode(.classic, in: nil)
        f.state.selectTab(f.loose)
        #expect(!commandIDs().contains("cmd-close-topic"))
        f.state.showTopic(topics.alpha, in: nil)
        #expect(commandIDs().contains("cmd-close-topic"))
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

    @Test func editSpaceSavesBetweenMessagesSwitch() throws {
        let f = try base.make(topicsEnabled: true)
        defer { base.finish(f) }
        #expect(f.work.topicAgentBetweenMessages)
        f.state.setTopicAgentBetweenMessages(false, spaceID: f.workID)
        #expect(f.work.topicAgentBetweenMessages == false)
        // The other Topics fields are untouched.
        #expect(f.work.topicsEnabled)
        f.state.setTopicAgentBetweenMessages(true, spaceID: f.workID)
        #expect(f.work.topicAgentBetweenMessages)
    }

    /// Edit Space's herdr-core row under Topics: herdr-core off and `hc` found offers Keep Them;
    /// `hc` not found says to install it; herdr-core on shows no row. `herdrLocator` is a fake:
    /// the real `hc` is never looked for.
    @Test func herdrOfferShowsOnlyWhenOffAndFound() throws {
        let f = try base.make()
        defer { base.finish(f) }
        f.state.herdrLocator = { "/private/tmp/sg-no-hc/hc" }
        #expect(f.state.topicTerminalOffer == .keep)
        f.state.herdrLocator = { nil }
        #expect(f.state.topicTerminalOffer == .install)
        f.state.herdrLocator = { "/private/tmp/sg-no-hc/hc" }
        f.state.updateSettings { $0.terminalUsesHerdrCore = true }
        #expect(f.state.topicTerminalOffer == nil)
        f.state.herdrLocator = { nil }
        #expect(f.state.topicTerminalOffer == nil)
    }

    /// "Keep Them with herdr-core" switches the Settings switch on, as Settings → Terminal does.
    @Test func keepThemSwitchesHerdrOn() throws {
        let f = try base.make()
        defer { base.finish(f) }
        f.state.herdrLocator = { "/private/tmp/sg-no-hc/hc" }
        #expect(!f.state.settings.terminalUsesHerdrCore)
        f.state.keepTopicTerminalsWithHerdrCore()
        #expect(f.state.settings.terminalUsesHerdrCore)
        #expect(f.state.topicTerminalOffer == nil)
    }

    /// R-38: Edit Space's connector list is built from what a topic plugin reported for the Space's
    /// account (name + URL), checked where the Space already stores that URL; every other stored
    /// pattern stays in the free text. Nothing reported: no rows, and the hint shows.
    @Test func editSpaceListsReportedConnectors() throws {
        let f = try base.make()
        defer { base.finish(f) }
        let empty = f.state.topicConnectorChecklist(spaceID: f.workID)
        #expect(empty.rows.isEmpty)
        #expect(empty.showsHint)
        #expect(TopicConnectorChecklist.hint == "Open a topic in this Space once to list its connectors.")

        f.state.mutateSpace(f.workID) { $0.topicConnectors = ["https://mcp.slack.com/mcp", "https://x.example/*"] }
        f.state.topicCards.reportedConnectors[f.workID] = [
            ReportedConnector(name: "claude.ai Atlassian", url: "https://mcp.atlassian.com/v2/mcp"),
            ReportedConnector(name: "claude.ai Slack", url: "https://mcp.slack.com/mcp"),
        ]
        let list = f.state.topicConnectorChecklist(spaceID: f.workID)
        #expect(!list.showsHint)
        #expect(list.rows.map(\.name) == ["claude.ai Atlassian", "claude.ai Slack"])
        #expect(list.rows.map(\.url) == ["https://mcp.atlassian.com/v2/mcp", "https://mcp.slack.com/mcp"])
        #expect(list.rows.map(\.checked) == [false, true])
        #expect(list.freeText == "https://x.example/*")
        // Another Space's report is not this one's; a new Space (no id yet) has none.
        #expect(f.state.topicConnectorChecklist(spaceID: UUID()).rows.isEmpty)
        #expect(f.state.topicConnectorChecklist(spaceID: nil).rows.isEmpty)
    }

    /// R-38: checking a reported connector stores its exact URL in `Space.topicConnectors` (the
    /// address R-35 matches names by); unchecking removes it; free text patterns are kept after it.
    @Test func checkingConnectorStoresURL() throws {
        let f = try base.make()
        defer { base.finish(f) }
        f.state.topicCards.reportedConnectors[f.workID] = [
            ReportedConnector(name: "claude.ai Atlassian", url: "https://mcp.atlassian.com/v2/mcp"),
            ReportedConnector(name: "claude.ai Slack", url: "https://mcp.slack.com/mcp"),
        ]
        var list = f.state.topicConnectorChecklist(spaceID: f.workID)
        list.setChecked("https://mcp.slack.com/mcp", true)
        list.freeText = " https://tooling.example/* \n\nhttps://mcp.slack.com/mcp\n"
        f.state.setTopicSettings(spaceID: f.workID, enabled: true, claudeFolder: "", connectors: list)
        // Checked first, then the free text; the same address once.
        #expect(f.work.topicConnectors == ["https://mcp.slack.com/mcp", "https://tooling.example/*"])

        var again = f.state.topicConnectorChecklist(spaceID: f.workID)
        #expect(again.rows.map(\.checked) == [false, true])
        #expect(again.freeText == "https://tooling.example/*")
        again.setChecked("https://mcp.atlassian.com/v2/mcp", true)
        again.setChecked("https://mcp.slack.com/mcp", false)
        f.state.setTopicSettings(spaceID: f.workID, enabled: true, claudeFolder: "", connectors: again)
        #expect(f.work.topicConnectors == ["https://mcp.atlassian.com/v2/mcp", "https://tooling.example/*"])
    }
}
}
