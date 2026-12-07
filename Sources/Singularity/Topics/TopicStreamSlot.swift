import SingularityCore
import SwiftUI

/// The topic view's stream column. Plan 2 (the topic agent) fills it with the agent's page; until
/// then it shows only the topic's "Where I left off", so the view can be drawn and tested. Plans 1
/// and 2 ship together: the owner never sees this stand-in. It keeps nothing (no draft, no scroll
/// position): that belongs to the agent's page.
struct TopicStreamSlot: View {
    @Environment(AppState.self) private var state
    let topicID: UUID

    var body: some View {
        let topic = state.threads.threads.first { $0.id == topicID }
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: "Where I left off")
                    .font(.headline)
                // Written by anyone who can write the file: shown as text, never parsed.
                Text(verbatim: Self.leftOff(topic))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
    }

    static func leftOff(_ topic: ThreadSummary?) -> String {
        // Without the "*<date> · written by Singularity*" stamp line, as the overview's second line.
        let lines = (topic?.leftOff ?? "").split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !OverviewModel.isStampLine($0.trimmingCharacters(in: .whitespaces)) }
        let text = InboxText.cleanBlock(lines.joined(separator: "\n"), limit: 4000).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "Nothing written yet." : text
    }
}
