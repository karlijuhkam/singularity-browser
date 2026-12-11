import AppKit
import Foundation
import Testing
@testable import Singularity
import SingularityCore
import SwiftUI

extension AppTests {
/// The Now line (`TodayNowLine`): what it says for the day's current item, Done, the click on the
/// name, the empty state, and where it is drawn (the sidebar in classic, the topic header in
/// focus). A real `AppState` on a temporary root, windows off screen and never key.
@MainActor
@Suite(.serialized) struct TodayViewTests {
    static let clock = Date(timeIntervalSince1970: 1_800_000_000)

    struct Fixture {
        let topics: TopicViewTests.Fixture
        let topicID: UUID
        var state: AppState { topics.state }
    }

    let host = TopicViewTests()

    func make() async throws -> Fixture {
        let f = try host.make()
        let topicID = try await host.enterTopic(f)
        f.state.setWindowMode(.classic, in: nil)
        f.state.todayClock = { Self.clock }
        f.state.secondsSinceInput = { 1 }
        return Fixture(topics: f, topicID: topicID)
    }

    func finish(_ f: Fixture) { host.finish(f.topics) }

    @Test func nowLineShowsCurrent() async throws {
        let f = try await make()
        defer { finish(f) }
        f.state.todayStart(plan: [TodayItem(kind: .topic(f.topicID), title: "Backlog pilot v2"),
                                  TodayItem(kind: .line, title: "Invoice"),
                                  TodayItem(kind: .line, title: "Mail")], current: 0)
        f.state.today?.activeSeconds = 100 * 60
        let content = try #require(TodayNowLine.Content.make(f.state))
        #expect(content.title == "Backlog pilot v2")
        #expect(!content.closed)
        #expect(content.detail == "1 / 3 · 1 h 40 min")
        #expect(content.isEmpty == false)
    }

    @Test func nowLineShowsClosedTopic() async throws {
        let f = try await make()
        defer { finish(f) }
        f.state.todayStart(plan: [TodayItem(kind: .topic(UUID()), title: "Gone topic")], current: 0)
        let content = try #require(TodayNowLine.Content.make(f.state))
        #expect(content.title == "Gone topic")
        #expect(content.closed)
    }

    @Test func doneAdvances() async throws {
        let f = try await make()
        defer { finish(f) }
        f.state.todayStart(plan: [TodayItem(kind: .line, title: "A"), TodayItem(kind: .line, title: "B")], current: 0)
        TodayNowLine.done(f.state)
        #expect(f.state.todayCurrentItem?.title == "B")
        #expect(f.state.today?.items[0].doneAt != nil)
        TodayNowLine.done(f.state)
        // Nothing next: the day runs on and the line says so.
        let content = try #require(TodayNowLine.Content.make(f.state))
        #expect(content.isEmpty)
        #expect(content.title == "Nothing next. Ask Today.")
    }

    /// I-4: the owner ends the day without the model: End Day on the Now line's menu and in the
    /// palette (only while a day runs). The end waits for a plugin as any other.
    @Test func ownerEndsTheDay() async throws {
        let f = try await make()
        defer { finish(f) }
        var ended: [JSONValue] = []
        f.state.plugins.todayEventSink = { kind, payload in if kind == "dayEnded" { ended.append(payload) } }
        #expect(!PaletteResults.items(for: "", mode: .newTab, state: f.state).contains { $0.id == "cmd-today-end-day" })
        f.state.todayStart(plan: [TodayItem(kind: .line, title: "A")], current: 0)
        let item = try #require(PaletteResults.items(for: "", mode: .newTab, state: f.state).first { $0.id == "cmd-today-end-day" })
        #expect(item.title == "End Day")
        TodayNowLine.endDay(f.state)
        #expect(f.state.today == nil)
        #expect(ended.count == 1)
        if case .object(let o)? = ended.first { #expect(o["reason"] == .string("owner")) } else { Issue.record("no dayEnded") }
        // Through the palette's item too.
        f.state.todayStart(plan: [TodayItem(kind: .line, title: "B")], current: 0)
        let again = try #require(PaletteResults.items(for: "", mode: .newTab, state: f.state).first { $0.id == "cmd-today-end-day" })
        PaletteResults.perform(again, mode: .newTab, state: f.state)
        #expect(f.state.today == nil)
    }

    @Test func clickingTitleGoes() async throws {
        let f = try await make()
        defer { finish(f) }
        f.state.todayStart(plan: [TodayItem(kind: .topic(f.topicID), title: "Backlog pilot v2")], current: 0)
        f.state.selectTab(f.topics.loose)
        #expect(!f.state.showsTopicView(in: nil))
        TodayNowLine.go(f.state)
        #expect(f.state.showsTopicView(in: nil))
        #expect(f.state.selectedTopic(in: nil)?.id == f.topicID)
    }

    /// With no plugin that leads the day installed, the empty line's click opens Settings → Plugins
    /// and never points the panel at a plugin that draws nothing. (With one: `TopicPageTests`.)
    @Test func emptyClickWithoutTodayPluginOpensPluginSettings() async throws {
        let f = try await make()
        defer { finish(f) }
        f.state.todayStart(plan: [], current: nil)
        f.state.settingsTab = .general
        TodayNowLine.go(f.state)
        #expect(f.state.settings.pluginPanel == nil)
        #expect(f.state.settingsTab == .plugins)
    }

    @Test func hiddenWithoutDay() async throws {
        let f = try await make()
        defer { finish(f) }
        #expect(f.state.today == nil)
        #expect(TodayNowLine.Content.make(f.state) == nil)
        #expect(!TodayNowLine.showsInSidebar(f.state))
        f.state.todayStart(plan: [TodayItem(kind: .line, title: "A")], current: 0)
        #expect(TodayNowLine.showsInSidebar(f.state))
    }

    @Test func headerShowsLineInFocusOnly() async throws {
        let f = try await make()
        defer { finish(f) }
        #expect(!TodayNowLine.showsInHeader(f.state, windowID: nil))
        f.state.todayStart(plan: [TodayItem(kind: .line, title: "A")], current: 0)
        // Classic: the sidebar has it, the header does not.
        #expect(!TodayNowLine.showsInHeader(f.state, windowID: nil))
        f.state.setWindowMode(.topics, in: nil)
        #expect(TodayNowLine.showsInHeader(f.state, windowID: nil))
    }

    /// Not a check: with SG_TODAY_SNAPSHOT=<file.png> it writes the line in light to that file and
    /// in dark to `<file>-dark.png`, with a topic, a closed topic and the empty state.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SG_TODAY_SNAPSHOT"] != nil))
    func snapshot() async throws {
        let target = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SG_TODAY_SNAPSHOT"]!)
        let f = try await make()
        defer { finish(f) }
        f.state.todayStart(plan: [TodayItem(kind: .topic(f.topicID), title: "Backlog pilot v2"),
                                  TodayItem(kind: .topic(UUID()), title: "A topic that was closed and has a long name"),
                                  TodayItem(kind: .line, title: "Mail")], current: 0)
        f.state.today?.activeSeconds = 100 * 60
        func named(_ suffix: String) -> URL {
            target.deletingLastPathComponent().appending(path: target.deletingPathExtension().lastPathComponent + suffix + ".png")
        }
        func picture(_ appearance: NSAppearance.Name, _ file: URL) async throws {
            let stack = VStack(alignment: .leading, spacing: 12) {
                TodayNowLine()
                Divider()
                TodayNowLine()
            }.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .windowBackgroundColor))
            let (window, view) = try await host.render(f.topics, AnyView(stack), appearance: appearance, size: NSSize(width: 260, height: 160))
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            host.close(window)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: file)
        }
        try await picture(.aqua, target)
        try await picture(.darkAqua, named("-dark"))
        // Empty state and a closed topic.
        f.state.todayStart(plan: [TodayItem(kind: .topic(UUID()), title: "A topic that was closed and has a long name")], current: 0)
        try await picture(.aqua, named("-closed"))
        f.state.todayAdvance(by: .owner)
        try await picture(.aqua, named("-empty"))
    }
}
}
