import SingularityCore
import SwiftUI

/// The strip under the topic's header: one pill per item (`AppState.topicStrip(in:)`: kept items in
/// sidebar order, one-off pages last), then "+". A pill puts its item on the stage; "+" opens the
/// palette, whose new tabs land in the topic's folder (`showTopicPalette`).
struct TopicStrip: View {
    @Environment(AppState.self) private var state
    @Environment(\.browserWindowID) private var windowID
    let space: Space

    /// A pill's title is cut to this many characters.
    static let titleLimit = 40

    var body: some View {
        let items = state.topicStrip(in: windowID)
        let onStage = state.stageIsOpen(in: windowID) ? state.stageTabID(in: windowID) : nil
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(items, id: \.tabID) { item in
                    TopicPill(item: item, space: space, isOnStage: item.tabID == onStage)
                }
                Button {
                    state.showTopicPalette(in: windowID)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }

    /// Untrusted (a page sets its own title): cleaned and cut to `titleLimit`.
    static func pillTitle(_ title: String) -> String {
        let clean = InboxText.clean(title, limit: titleLimit + 1)
        return clean.count > titleLimit ? String(clean.prefix(titleLimit - 1)) + "…" : clean
    }

    /// A pill's accessibility label: the (cleaned) title, and ", <n> new" with a badge.
    static func pillLabel(title: String, badge: Int?) -> String {
        let title = pillTitle(title)
        guard let badge else { return title }
        return "\(title), \(badge) new"
    }

    /// A pill's context menu: Close, and Keep for a one-off page.
    static func pillMenuTitles(isOneOff: Bool) -> [String] {
        isOneOff ? ["Close", "Keep"] : ["Close"]
    }

    /// The terminal's state dot (as in the inbox's Running list): accent while working, orange
    /// while it waits for the owner, green when done, grey otherwise.
    static func dotKind(_ state: TerminalBoard.State?) -> StateDot.Kind {
        switch state {
        case .working: .working
        case .waiting: .needsYou
        case .done: .done
        default: .idle
        }
    }

    static func dotColor(_ state: TerminalBoard.State?) -> Color {
        StateDot(kind: dotKind(state)).color
    }
}

/// One pill. A page: its favicon and title. A terminal: its state dot and title. Then the badge
/// its topic's agent set, if any (a small accent capsule with the count). A one-off page has a
/// dashed border and, while the pointer is over it, a "Keep" button.
private struct TopicPill: View {
    @Environment(AppState.self) private var state
    @Environment(\.browserWindowID) private var windowID
    let item: TopicItem
    let space: Space
    let isOnStage: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Button {
                state.putOnStage(item.tabID, in: windowID)
            } label: {
                HStack(spacing: 4) {
                    if case .terminal = item.kind {
                        StateDot(kind: TopicStrip.dotKind(item.board?.state))
                    } else if let tab = space.tab(item.tabID) {
                        TabIcon(tab: tab, space: space)
                            .frame(width: 16, height: 16)
                    }
                    Text(verbatim: TopicStrip.pillTitle(item.title))
                        .lineLimit(1)
                    if let badge = item.badge {
                        // At most 99 (`TopicToolRules.badgeLimit`), so no "99+".
                        Text(verbatim: String(badge))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(Color.accentColor, in: Capsule())
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: TopicStrip.pillLabel(title: item.title, badge: item.badge)))
            if item.isOneOff && hovering {
                Button("Keep") { state.keepOneOff(item.tabID) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
            }
            if hovering {
                Button {
                    state.closeTab(item.tabID, in: space.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel(Text("Close"))
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(isOnStage ? AnyShapeStyle(Color.accentColor.opacity(0.16)) : AnyShapeStyle(.quaternary.opacity(0.5)),
                    in: Capsule())
        .overlay {
            if item.isOneOff {
                Capsule().strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Close") { state.closeTab(item.tabID, in: space.id) }
            if item.isOneOff { Button("Keep") { state.keepOneOff(item.tabID) } }
        }
    }
}
