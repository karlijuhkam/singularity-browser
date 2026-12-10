import SingularityCore
import SwiftUI

/// What a topic view's stream column draws (`AppState.topicStreamContent`).
enum TopicStreamContent {
    /// The topic plugin's page for this topic, live in this window.
    case page(PluginPageHost, pluginID: String)
    /// No page yet, but it is coming (at launch, or just approved).
    case starting(title: String, pluginID: String)
    case notRunning(title: String, reason: String, pluginID: String)
    /// The page is live in another window that shows the same topic (one place per page).
    case shownElsewhere
    /// No plugin with `topics` is installed: the topic's "Where I left off".
    case leftOff
}

/// The topic view's stream column: the topic plugin's page for this topic (one page per topic,
/// `PluginManager.pageHost(for:topic:)`), with the cards of the approvals its agent caused below
/// it, as `PluginPageArea` does for a plugin's own page. Switching between kept topics swaps the
/// hosted web view; nothing reloads. While no plugin with `topics` is installed it shows the
/// topic's "Where I left off". It keeps nothing itself: the draft and scroll position are the page's.
struct TopicStreamSlot: View {
    @Environment(AppState.self) private var state
    @Environment(\.browserWindowID) private var windowID
    let topicID: UUID

    var body: some View {
        if state.topicAgentNeedsSetup {
            setupView
        } else {
            content
        }
    }

    @ViewBuilder
    private var content: some View {
        switch state.topicStreamContent(topicID, in: windowID) {
        case .page(let host, let pluginID):
            PluginPageAreaLayout(pluginID: pluginID, topicID: topicID, showsStrip: false) {
                HostedView(view: host.webView)
                    // Another topic's page (or this topic's page made again) is another web view:
                    // a container of its own, as for a restarted plugin.
                    .id(ObjectIdentifier(host))
                    // New Chat: the chat box takes the keyboard once the page's web view is in
                    // the window (`HostedView` puts it there during the update, so tried for a
                    // moment, at most 1 s).
                    .task(id: state.chatFocusTopic) {
                        for _ in 0..<20 {
                            if state.takeChatFocus(topicID, host: host) { return }
                            try? await Task.sleep(for: .milliseconds(50))
                        }
                    }
            }
        case .starting(let title, let pluginID):
            PluginPageAreaLayout(pluginID: pluginID, topicID: topicID, showsStrip: false) {
                PluginStartingView(title: title)
            }
        case .notRunning(let title, let reason, let pluginID):
            PluginPageAreaLayout(pluginID: pluginID, topicID: topicID, showsStrip: false) {
                PluginNotRunningView(title: title, reason: reason)
            }
        case .shownElsewhere:
            VStack(spacing: 12) {
                Text(verbatim: "Shown in another window")
                    .foregroundStyle(.secondary)
                Button("Show Here") { state.bringTopicStreamHere(in: windowID) }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .leftOff:
            leftOffView
        }
    }

    /// The shipped topic agent isn't added (or approved) yet: offered here, where its chat would be,
    /// with the topic's "Where I left off" below it.
    private var setupView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                TopicAgentOffer()
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: Chrome.cardRadius).fill(.quaternary.opacity(0.5)))
                leftOffSection
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var leftOffSection: some View {
        let topic = state.threads.threads.first { $0.id == topicID }
        return VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "Where I left off")
                .font(.headline)
            Text(verbatim: Self.leftOff(topic))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var leftOffView: some View {
        let topic = state.threads.threads.first { $0.id == topicID }
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: "Where I left off")
                    .font(.headline)
                // Written by anyone who can write the file: shown as plain text, never rendered.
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
        // Markdown markers (`*…*`, `**`, `#`) dropped: drawn as plain text, never parsed.
        let plain = TopicRules.plainMarkdown(lines.joined(separator: "\n"))
        let text = InboxText.cleanBlock(plain, limit: 4000).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "Nothing written yet." : text
    }
}
