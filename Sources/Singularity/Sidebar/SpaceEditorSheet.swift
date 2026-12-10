import AppKit
import SingularityCore
import SwiftUI

/// Sheet for creating or editing a Space: name, colour, terminal working directory, projects.
struct SpaceEditorSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let request: SpaceEditorRequest

    @State private var name = ""
    @State private var icon = ""
    @State private var colorHex = SpaceColors.presets[0]
    @State private var workingDirectory = "~"
    @State private var agentsEnabled = false
    @State private var agentPolicy: AgentPolicy = .ask
    @State private var agentInspection = false
    @State private var projects: [Project] = []
    @State private var topicsEnabled = false
    @State private var topicAgentBetweenMessages = true
    @State private var claudeFolder = ""
    @State private var connectors = TopicConnectorChecklist(reported: [], stored: [])

    private var existing: Space? { request.spaceID.flatMap { state.space($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(existing == nil ? "New Space" : "Edit Space")
                .font(.headline)

            Form {
                SpaceFields(name: $name, icon: $icon, colorHex: $colorHex, workingDirectory: $workingDirectory)

                LabeledContent("Projects") {
                    ProjectsEditor(projects: $projects)
                }

                Toggle(isOn: $topicsEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Topics")
                        Text("Lets a window show this Space as topics (⌃⌘T), one per folder.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if topicsEnabled {
                    Toggle("Let topic agents work between your messages: leave notes, check for news when you come back, and read a terminal that finishes or needs you",
                           isOn: $topicAgentBetweenMessages)
                    if state.topicAgentNeedsSetup {
                        // Without it a topic has no chat: offered where Topics is switched on.
                        TopicAgentOffer(explains: false)
                    }
                    if let offer = state.topicTerminalOffer {
                        // Topic terminals outlive the app only through herdr-core.
                        TopicTerminalOffer(kind: offer)
                    }
                    TextField("Claude account folder", text: $claudeFolder, prompt: Text("Default (~/.claude)"))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Connectors for topics")
                        // R-38: the connectors a topic plugin reported for this Space's account.
                        // Names and addresses come from the account: drawn as plain text.
                        if connectors.showsHint {
                            Text(TopicConnectorChecklist.hint)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            // Up to 50 rows can be reported: they scroll, so Save stays on screen.
                            ScrollView {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach($connectors.rows) { $row in
                                        Toggle(isOn: $row.checked) {
                                            VStack(alignment: .leading, spacing: 0) {
                                                Text(verbatim: row.name.isEmpty ? row.url : row.name)
                                                Text(verbatim: row.url)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        .toggleStyle(.checkbox)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(height: min(CGFloat(connectors.rows.count) * 36, 150))
                        }
                        TextEditor(text: $connectors.freeText)
                            .font(.system(.body, design: .monospaced))
                            .frame(height: 48)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
                        Text("Others: one connector server URL pattern per line, for example https://mcp.slack.com/*")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: $agentsEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Allow agents")
                        Text(agentsHint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if agentsEnabled {
                    Picker("Agents may", selection: $agentPolicy) {
                        ForEach(AgentPolicy.allCases, id: \.self) { policy in
                            Text(policy.title).tag(policy)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text(policyHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if agentsEnabled {
                    Toggle(isOn: $agentInspection) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Let agents see console and network")
                            Text("Agents can then read console errors and failed requests, only on sites you also switch on in the site settings (the button next to the address). Requests and responses can contain passwords and tokens.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                if let existing {
                    LabeledContent("Folder on disk") {
                        Text("~/Singularity/spaces/\(existing.slug)")
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(existing == nil ? "Create" : "Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            if let existing {
                name = existing.name
                icon = existing.icon ?? ""
                colorHex = existing.colorHex
                workingDirectory = existing.workingDirectory
                agentsEnabled = existing.agentsEnabled
                agentPolicy = existing.agentPolicy
                agentInspection = existing.agentInspection
                projects = existing.projects
                topicsEnabled = existing.topicsEnabled
                topicAgentBetweenMessages = existing.topicAgentBetweenMessages
                claudeFolder = existing.claudeConfigFolder ?? ""
                connectors = state.topicConnectorChecklist(spaceID: existing.id)
            } else {
                // Pick the first colour no other Space uses yet.
                let used = Set(state.spaces.map(\.colorHex))
                colorHex = SpaceColors.presets.first { !used.contains($0) } ?? SpaceColors.presets[0]
            }
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        // A project whose name was cleared gets its folder's name back.
        let projects = projects.map { Project(id: $0.id, name: $0.displayName, path: $0.path) }
        if let existing {
            state.updateSpace(existing.id, name: trimmed, colorHex: colorHex, workingDirectory: workingDirectory,
                              agentsEnabled: agentsEnabled, agentPolicy: agentPolicy)
            state.setSpaceIcon(icon, spaceID: existing.id)
            state.setAgentInspection(agentInspection, spaceID: existing.id)
            state.setProjects(projects, spaceID: existing.id)
            state.setTopicSettings(spaceID: existing.id, enabled: topicsEnabled, claudeFolder: claudeFolder, connectors: connectors)
            state.setTopicAgentBetweenMessages(topicAgentBetweenMessages, spaceID: existing.id)
        } else {
            let space = state.createSpace(name: trimmed, colorHex: colorHex, workingDirectory: workingDirectory,
                                          agentsEnabled: agentsEnabled, agentPolicy: agentPolicy)
            state.setSpaceIcon(icon, spaceID: space.id)
            state.setAgentInspection(agentInspection, spaceID: space.id)
            state.setProjects(projects, spaceID: space.id)
            state.setTopicSettings(spaceID: space.id, enabled: topicsEnabled, claudeFolder: claudeFolder, connectors: connectors)
            state.setTopicAgentBetweenMessages(topicAgentBetweenMessages, spaceID: space.id)
        }
        dismiss()
    }

    private var agentsHint: String {
        let slug = existing?.slug ?? Slug.make(from: name.isEmpty ? "space" : name)
        return "Agents connected over MCP can read and operate this Space's tabs (tools named \(slug).…)."
    }

    private var policyHint: String {
        switch agentPolicy {
        case .readOnly: return "Agents can list tabs, read pages and take screenshots, but can't click, type, open or close anything."
        case .ask: return "You confirm each click, typing, page opened or tab closed. Form submissions and going to another site always ask."
        case .allowAll: return "Agents act without asking. Everything they do is still recorded in the agent log."
        }
    }
}

/// A tiny sheet that asks for one name (used for folders).
struct NameSheet: View {
    @Environment(\.dismiss) private var dismiss
    let request: NameRequest
    @State private var value = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(request.title).font(.headline)
            TextField("Name", text: $value)
                .onSubmit(commit)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("OK", action: commit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(value.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 320)
        .onAppear { value = request.initialValue }
    }

    private func commit() {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        request.onCommit(trimmed)
        dismiss()
    }
}
