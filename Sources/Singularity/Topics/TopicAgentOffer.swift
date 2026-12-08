import SingularityCore
import SwiftUI

extension AppState {
    /// The topic agent shipped with the app still needs the owner: no plugin with `topics` is
    /// installed, or the shipped one is copied but not approved yet (its row then says Review…).
    /// Stays true until the approval sheet is answered, so the sheet isn't torn down by the copy.
    /// False in a bare debug binary (nothing shipped) and for a plugin of the owner's own.
    var topicAgentNeedsSetup: Bool {
        let shipped = bundledPlugins.filter(\.topics).map(\.id)
        // Before the first scan nothing is known to be installed: no offer (and no Add over a copy).
        guard !shipped.isEmpty, plugins.firstScanDone else { return false }
        guard let id = plugins.topicPagePlugin() else { return true }
        return shipped.contains(id) && plugins.plugin(id)?.needsReview == true
    }
}

/// "Add" for the topic agent shipped with the app, where the owner meets its absence: the topic
/// view's stream column and Edit Space's Topics switch. The same row as Settings → Plugins: Add
/// copies the folder, then the normal approval sheet asks for its permissions. Nothing here approves.
struct TopicAgentOffer: View {
    @Environment(AppState.self) private var state
    /// The stream column: a heading and a sentence above the row; Edit Space: the row alone.
    var explains = true

    private struct PluginRef: Identifiable { let id: String }
    @State private var reviewing: PluginRef?
    @State private var adding: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if explains {
                Text("Add the topic agent")
                    .font(.headline)
                Text("The chat with the topic's agent lives here. It ships with Singularity; add it and approve its permissions.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(state.bundledPlugins.filter(\.topics)) { plugin in
                BundledPluginRow(plugin: plugin, adding: $adding, review: { reviewing = PluginRef(id: $0) },
                                 nameFont: explains ? .headline : .body)
            }
        }
        .sheet(item: $reviewing) { ref in
            PluginApprovalSheet(pluginID: ref.id, currentSpaceID: state.selectedSpaceID)
                .environment(state)
        }
    }
}
