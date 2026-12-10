import SingularityCore
import SwiftUI

/// Shown next to a tab's title: the accent "working" dot while an agent is working on the tab,
/// else a quiet pointer glyph if an agent opened it.
struct AgentBadge: View {
    @Environment(AppState.self) private var state
    let tab: BrowserTab

    var body: some View {
        let busy = state.isAgentBusy(tab.id)
        if busy || tab.openedByAgent {
            Group {
                if busy {
                    StateDot(kind: .working)
                } else {
                    Image(systemName: "cursorarrow.rays")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 12, height: 12)
            .help(busy ? "An agent is working on this tab" : "Opened by an agent")
        }
    }
}

/// A soft accent background behind a tab row/chip/header while an agent works on it.
struct AgentBusyBackground: ViewModifier {
    @Environment(AppState.self) private var state
    let tabID: UUID
    var cornerRadius: CGFloat = 6

    func body(content: Content) -> some View {
        content.background {
            if state.isAgentBusy(tabID) {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.accentColor.opacity(0.10))
                    .padding(.horizontal, -4)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: state.isAgentBusy(tabID))
    }
}

extension View {
    func agentBusyBackground(_ tabID: UUID, cornerRadius: CGFloat = 6) -> some View {
        modifier(AgentBusyBackground(tabID: tabID, cornerRadius: cornerRadius))
    }
}

/// A Space's recent agent actions (Settings → Agents → "Activity…"): the last 40, newest first,
/// updating while it is open. It used to be a section of the sidebar.
struct AgentActivitySheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let space: Space

    var body: some View {
        let entries = Array((state.agentLogs[space.id] ?? []).suffix(40).reversed())
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text("Agent activity in \(space.name)")
                    .font(.headline)
                Spacer()
                Text(space.agentPolicy.title)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if entries.isEmpty {
                Text("Nothing yet. Agent actions in this Space appear here.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(entries) { entry in
                            AgentLogRow(entry: entry, space: space)
                        }
                    }
                }
                .frame(height: 320)
            }
            HStack {
                Text("Every action is also in the Space's agent-log.jsonl.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear { state.loadAgentLog(spaceID: space.id) }
    }
}

private struct AgentLogRow: View {
    @Environment(AppState.self) private var state
    let entry: AgentLogEntry
    let space: Space

    private static let timeFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    var body: some View {
        // Not a button: the sheet belongs to the Settings window, so there is no tab to jump to.
        Group {
            HStack(spacing: 6) {
                icon
                    .font(.system(size: 10))
                    .frame(width: 12)
                VStack(alignment: .leading, spacing: 0) {
                    Text(action)
                        .font(.system(size: 11))
                        .lineLimit(1)
                    if !target.isEmpty {
                        Text(target)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 4)
                Text(Self.timeFormat.string(from: entry.date))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 2)
        }
        .help("\(entry.client) · \(entry.decision)\n\(entry.result)")
    }

    /// "click" from "work.click"; "prompt" for artifact pages.
    private var action: String {
        let name = entry.tool.split(separator: ".").last.map(String.init) ?? entry.tool
        let decision = entry.decision == "auto" ? "" : " · \(entry.decision.replacingOccurrences(of: "_", with: " "))"
        return name.replacingOccurrences(of: "_", with: " ") + decision
    }

    private var target: String {
        if let url = entry.args["url"] { return url }
        if let ref = entry.args["ref"] { return "[\(ref)]" + (entry.args["text"].map { " “\($0)”" } ?? "") }
        if let query = entry.args["query"] { return "“\(query)”" }
        if let text = entry.args["text"] { return "“\(text)”" }
        if let tabID = entry.tabID, let tab = space.tab(tabID) { return tab.displayTitle }
        return ""
    }

    @ViewBuilder
    private var icon: some View {
        switch entry.decision {
        case "denied", "timeout": Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
        case "readonly": Image(systemName: "lock.fill").foregroundStyle(.secondary)
        default:
            if entry.ok {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
        }
    }
}
