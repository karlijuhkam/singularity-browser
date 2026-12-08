import Foundation
import Testing
@testable import SingularityCore

@Suite struct SpaceTopicsTests {
    @Test func oldSpaceJSONDecodesWithTopicsOff() throws {
        let s = try JSONDecoder().decode(Space.self, from: Data(##"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"W","slug":"w","colorHex":"#000000"}"##.utf8))
        #expect(s.topicsEnabled == false && s.claudeConfigFolder == nil && s.topicConnectors.isEmpty)
        // Leave notes and the on-entry refresh are on by default, also for an old file.
        #expect(s.topicAgentBetweenMessages)
    }

    @Test func betweenMessagesSwitchRoundTrips() throws {
        var s = Space(name: "gwb", slug: "gwb", colorHex: "#000000")
        #expect(s.topicAgentBetweenMessages)
        s.topicAgentBetweenMessages = false
        let back = try JSONDecoder().decode(Space.self, from: JSONEncoder().encode(s))
        #expect(back.topicAgentBetweenMessages == false)
        // An unreadable value reads as the default.
        let odd = try JSONDecoder().decode(Space.self, from: Data(##"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"W","slug":"w","colorHex":"#000000","topicAgentBetweenMessages":"no"}"##.utf8))
        #expect(odd.topicAgentBetweenMessages)
    }

    @Test func spaceTopicSettingsRoundTrip() throws {
        var s = Space(name: "gwb", slug: "gwb", colorHex: "#000000")
        s.topicsEnabled = true
        s.claudeConfigFolder = "~/.claude-gwb"
        s.topicConnectors = ["https://mcp.slack.com/*"]
        let back = try JSONDecoder().decode(Space.self, from: JSONEncoder().encode(s))
        #expect(back.topicsEnabled && back.claudeConfigFolder == "~/.claude-gwb" && back.topicConnectors == ["https://mcp.slack.com/*"])
    }

    @Test func oneOffDefaultsFalse() throws {
        #expect(BrowserTab.home().isOneOff == false)
        let id = "6F9619FF-8B86-D011-B42D-00C04FC964FF"
        let json = #"{"id":"\#(id)","kind":{"home":{}},"title":"Home"}"#
        let old = try JSONDecoder().decode(BrowserTab.self, from: Data(json.utf8))
        #expect(old.isOneOff == false)
        var tab = BrowserTab.home()
        tab.isOneOff = true
        let back = try JSONDecoder().decode(BrowserTab.self, from: JSONEncoder().encode(tab))
        #expect(back.isOneOff)
    }
}
