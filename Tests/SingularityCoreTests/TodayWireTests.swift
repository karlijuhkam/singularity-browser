import Foundation
import Testing
@testable import SingularityCore

/// `PluginWire.todayEvent`: Today's one-way events to the plugin (`singularity.today.onEvent`).
@Suite struct TodayWireTests {
    @Test func todayEventTravelsOnTheWire() throws {
        let message = PluginWire.todayEvent(kind: "advanced",
                                            payload: .object(["itemID": .string("a"), "by": .string("owner")]))
        let data = try JSONEncoder().encode(message)
        let o = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(o["kind"] as? String == "todayEvent")
        #expect(o["event"] as? String == "advanced")
        let payload = try #require(o["payload"] as? [String: Any])
        #expect(payload["by"] as? String == "owner")
        #expect(try JSONDecoder().decode(PluginWire.self, from: data) == message)
    }

    @Test func todayEventWithoutKindIsNotAMessage() {
        let bare = Data(#"{"kind":"todayEvent","payload":{}}"#.utf8)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(PluginWire.self, from: bare) }
    }
}
