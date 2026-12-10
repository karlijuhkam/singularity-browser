import SingularityCore
import SwiftUI

/// The button at the very top of the Space rail, above the inbox tray: turns this window into the
/// overview and back (⌃⌘O does the same for the front window). Its count is the threads that need
/// the owner or went quiet (`ThreadRules.railCount`).
struct OverviewButton: View {
    @Environment(AppState.self) private var state
    @Environment(\.browserWindowID) private var windowID

    var body: some View {
        let shown = state.showsOverview(in: windowID)
        let count = state.overviewRailCount
        Button {
            state.toggleOverview(in: windowID)
        } label: {
            Image(systemName: "list.bullet.rectangle")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 28)
                .background(.quaternary.opacity(shown ? 1 : 0.6),
                            in: RoundedRectangle(cornerRadius: Chrome.rowRadius, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: Chrome.rowRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .foregroundStyle(shown || count > 0 ? HierarchicalShapeStyle.primary : .secondary)
        .overlay(alignment: .topTrailing) {
            InboxCountBadge(count: count)
                .offset(x: 5, y: -4)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        // Below the window's title-bar strip, like the inbox button, so `.help` is safe here.
        .help("Overview (⌃⌘O)")
        .accessibilityLabel(shown ? "Leave the overview" : "Overview, \(count) need you or went quiet")
    }
}
