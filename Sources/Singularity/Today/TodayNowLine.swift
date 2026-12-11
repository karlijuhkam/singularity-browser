import SingularityCore
import SwiftUI

/// Where Today's panel is: the panel of the plugin that leads the day (approved with `today`, a
/// panel page; the bundled topic-agent, title "Today"), not whatever ⌃⌘J shows (that may be the
/// Assistant).
enum TodayPanel {
    static let pluginID = "topic-agent"
}

extension AppState {
    /// The plugin whose panel page is Today's: `TodayPanel.pluginID` when it is approved with
    /// `today`, else the first other such plugin (by id); nil when none is installed and approved.
    var todayPanelPlugin: String? {
        let ids = plugins.panelPlugins().map(\.id).filter { plugins.hasTopics($0) && plugins.todayApproved($0) }
        return ids.contains(TodayPanel.pluginID) ? TodayPanel.pluginID : ids.sorted().first
    }

    /// The Now line's empty-state click: shows Today's panel in the window the owner is in, whatever
    /// ⌃⌘J would open, through `showPluginPanel` (so ⌃⌘J then toggles it, and a tab of its page is
    /// selected instead). With no plugin that leads the day: Settings → Plugins, where it is offered
    /// (the panel is never pointed at a plugin that draws nothing).
    func showTodayPanel() {
        guard !welcomeCoversWindow else { return }
        if let id = todayPanelPlugin {
            showPluginPanel(id)
        } else {
            showPluginSettings()
        }
    }
}

/// The Now line (spec `2026-12-11-today-design.md`): one line while a Today day runs, with the
/// current item's name (a click goes to its topic), "n / m · h min" below it and a Done button.
/// With nothing next it says so, and a click opens Today's panel. It is in the classic sidebar
/// above the favorites, and in the topic header in focus. Titles are untrusted: `Text(verbatim:)`.
/// Done is an ordinary button, never a default one. Its context menu has End Day (also a palette
/// command): the owner ends the day without Today's model (`todayEnd(reason: "owner")`).
struct TodayNowLine: View {
    @Environment(AppState.self) private var state

    /// What the line says, as plain values (tested).
    struct Content: Equatable {
        var title: String
        var closed: Bool
        var detail: String
        var isEmpty: Bool

        /// nil without a day.
        @MainActor static func make(_ state: AppState) -> Content? {
            guard let day = state.today else { return nil }
            let minutes = Int(day.activeSeconds / 60)
            let time = "\(minutes / 60) h \(minutes % 60) min"
            guard let item = state.todayCurrentItem, let current = day.current else {
                return Content(title: "Nothing next. Ask Today.", closed: false,
                               detail: "\(day.items.count) / \(day.items.count) · \(time)", isEmpty: true)
            }
            return Content(title: item.title, closed: state.todayCurrentClosed,
                           detail: "\(current + 1) / \(day.items.count) · \(time)", isEmpty: false)
        }
    }

    @MainActor static func showsInSidebar(_ state: AppState) -> Bool { state.today != nil }

    @MainActor static func showsInHeader(_ state: AppState, windowID: UUID?) -> Bool {
        state.today != nil && state.windowMode(in: windowID) == .topics
    }

    @MainActor static func done(_ state: AppState) { state.todayAdvance(by: .owner) }

    /// End Day: the owner's own end of the day, with no plugin or model involved.
    @MainActor static func endDay(_ state: AppState) { state.todayEnd(reason: "owner") }

    /// The click on the name: the current topic, or Today's panel when nothing is next.
    @MainActor static func go(_ state: AppState) {
        if state.todayCurrentItem == nil { state.showTodayPanel() } else { state.todayGo() }
    }

    var body: some View {
        if let content = Content.make(state) {
            HStack(spacing: 8) {
                Button { Self.go(state) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(verbatim: content.title)
                                .font(.system(size: 13, weight: content.isEmpty ? .regular : .medium))
                                .foregroundStyle(content.isEmpty ? .secondary : .primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            if content.closed {
                                Text(verbatim: "closed")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                        }
                        Text(verbatim: content.detail)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if !content.isEmpty {
                    Button("Done") { Self.done(state) }
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(minHeight: 40)
            .background(RoundedRectangle(cornerRadius: Chrome.rowRadius).fill(Color.primary.opacity(Chrome.hoverOpacity)))
            .contextMenu {
                Button("End Day") { Self.endDay(state) }
            }
        }
    }
}
