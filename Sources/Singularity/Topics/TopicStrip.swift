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

    /// The terminal's state dot (as in the inbox's Running list): accent while working, orange
    /// while it waits for the owner, green when done, grey otherwise.
    static func dotColor(_ state: TerminalBoard.State?) -> Color {
        switch state {
        case .working: .accentColor
        case .waiting: .orange
        case .done: .green
        default: .gray
        }
    }
}

/// One pill. A page: its favicon and title. A terminal: its state dot and title. A one-off page has
/// a dashed border and, while the pointer is over it, a "Keep" button.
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
                HStack(spacing: 5) {
                    if case .terminal = item.kind {
                        Circle()
                            .fill(TopicStrip.dotColor(item.board?.state))
                            .frame(width: 7, height: 7)
                    } else if let tab = space.tab(item.tabID) {
                        TabIcon(tab: tab, space: space)
                            .frame(width: 14, height: 14)
                    }
                    Text(verbatim: TopicStrip.pillTitle(item.title))
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if item.isOneOff && hovering {
                Button("Keep") { state.keepOneOff(item.tabID) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(isOnStage ? AnyShapeStyle(Color.accentColor.opacity(0.16)) : AnyShapeStyle(.quaternary.opacity(0.5)),
                    in: Capsule())
        .overlay {
            if item.isOneOff {
                Capsule().strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            }
        }
        .onHover { hovering = $0 }
    }
}
