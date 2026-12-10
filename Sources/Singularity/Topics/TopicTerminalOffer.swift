import SingularityCore
import SwiftUI

/// What Edit Space offers under Topics about the topics' terminals.
enum TopicTerminalOfferKind: Equatable {
    /// herdr-core terminals are off and `hc` is installed: one button switches them on.
    case keep
    /// herdr-core terminals are off and `hc` is not installed: a sentence, no button.
    case install
}

extension AppState {
    /// Edit Space's herdr-core row; nil (no row) while herdr-core terminals are on.
    var topicTerminalOffer: TopicTerminalOfferKind? {
        guard !settings.terminalUsesHerdrCore else { return nil }
        return herdrLocator() == nil ? .install : .keep
    }

    /// "Keep Them with herdr-core": the Settings → Terminal switch, on. As there, it applies to
    /// terminals opened after it; a shell already running stays the built-in one.
    func keepTopicTerminalsWithHerdrCore() {
        updateSettings { $0.terminalUsesHerdrCore = true }
    }
}

/// Edit Space's row under Topics, after `TopicAgentOffer`: topic terminals end when Singularity
/// quits unless they run through herdr-core.
struct TopicTerminalOffer: View {
    @Environment(AppState.self) private var state
    let kind: TopicTerminalOfferKind

    var body: some View {
        switch kind {
        case .keep:
            HStack {
                Text("Topic terminals end when Singularity quits.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Keep Them with herdr-core") { state.keepTopicTerminalsWithHerdrCore() }
            }
        case .install:
            Text("Topic terminals end when Singularity quits. Install herdr-core (hc) to keep them.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The topic view's one line under the strip, while `topicTerminalsEndOnQuit`: Keep Them… opens
/// Edit Space for the Space, where the herdr-core row is. No `.help()` (see `TopicView`).
struct TopicTerminalsEndNote: View {
    @Environment(AppState.self) private var state
    let spaceID: UUID

    var body: some View {
        HStack(spacing: 8) {
            Text("These terminals end when Singularity quits.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Button("Keep Them…") { state.showSpaceEditor(spaceID: spaceID) }
                .buttonStyle(.link)
                .font(.callout)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }
}
