import SingularityCore
import SwiftUI

/// The tab list's place in topic mode (spec "Topic sidebar"): the "New topic" line, then the
/// Space's topics grouped by who holds them, in the order waiting on you, waiting on others, agent
/// working. Each group folds; which ones are folded is a setting (`collapsedTopicGroups`), so it is
/// the same in every window. Only "waiting on you" is open by default.
///
/// A ScrollView, not a `List`: the classic tab list is a `List` (an `NSOutlineView`), and nothing
/// here needs its selection or drag machinery.
struct TopicSidebar: View {
    @Environment(AppState.self) private var state
    @Environment(\.browserWindowID) private var windowID

    var body: some View {
        let groups = state.topicGroups(in: windowID)
        let selected = state.selectedTopic(in: windowID)?.id
        VStack(alignment: .leading, spacing: 8) {
            NewTopicField()
                .padding(.horizontal, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(groups, id: \.kind) { group in
                        let open = state.topicGroupIsOpen(group.kind)
                        Button {
                            state.toggleTopicGroup(group.kind)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: open ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .frame(width: 10)
                                Text(verbatim: "\(Self.label(group.kind)) · \(group.topics.count)")
                                Spacer(minLength: 0)
                            }
                            .font(Chrome.sectionFont)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.top, 8)
                            .padding(.bottom, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if open {
                            ForEach(group.topics) { topic in
                                TopicRow(topic: topic, isSelected: topic.id == selected)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    static func label(_ kind: TopicGroupKind) -> String {
        switch kind {
        case .waitingOnYou: "Waiting on you"
        case .waitingOnOthers: "Waiting on others"
        case .agentWorking: "Agent working"
        }
    }
}

/// One topic: its title and, under it, `next` or the first line of where it was left. A click enters it.
private struct TopicRow: View {
    @Environment(AppState.self) private var state
    @Environment(\.browserWindowID) private var windowID
    let topic: ThreadSummary
    let isSelected: Bool

    var body: some View {
        Button {
            state.enterTopic(topic.id, in: windowID)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: InboxText.clean(topic.title, limit: 200))
                    .font(.system(size: 13))
                    .lineLimit(1)
                if let second = OverviewModel.secondLine(topic) {
                    Text(verbatim: second)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(isSelected ? AnyShapeStyle(Color.primary.opacity(Chrome.selectedOpacity)) : AnyShapeStyle(Color.clear),
                        in: RoundedRectangle(cornerRadius: Chrome.rowRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
