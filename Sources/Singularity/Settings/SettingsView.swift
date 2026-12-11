import AppKit
import SingularityCore
import SwiftUI

/// The Settings window (⌘,). SwiftUI's `Settings` scene provides the window and the menu item;
/// every change goes through `AppState.updateSettings` (saved to ~/Singularity/settings.json).
struct SettingsView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        TabView(selection: $state.settingsTab) {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(AppState.SettingsTab.general)
            TerminalSettings()
                .tabItem { Label("Terminal", systemImage: "terminal") }
                .tag(AppState.SettingsTab.terminal)
            AgentSettings()
                .tabItem { Label("Agents", systemImage: "cursorarrow.rays") }
                .tag(AppState.SettingsTab.agents)
            PluginSettings()
                .tabItem { Label("Plugins", systemImage: "puzzlepiece.extension") }
                .tag(AppState.SettingsTab.plugins)
            ExtensionSettings()
                .tabItem { Label("Extensions", systemImage: "puzzlepiece") }
                .tag(AppState.SettingsTab.extensions)
            DataSettings()
                .tabItem { Label("Data & Privacy", systemImage: "hand.raised") }
                .tag(AppState.SettingsTab.data)
        }
        .frame(width: 600)
    }
}

/// A binding into one settings field, writing through `updateSettings`.
@MainActor
private func settingBinding<Value>(_ state: AppState, _ keyPath: WritableKeyPath<AppSettings, Value> & Sendable) -> Binding<Value> {
    Binding(
        get: { state.settings[keyPath: keyPath] },
        set: { value in state.updateSettings { $0[keyPath: keyPath] = value } }
    )
}

// MARK: - General

private struct GeneralSettings: View {
    @Environment(AppState.self) private var state
    @State private var defaultBrowser = DefaultBrowser()

    var body: some View {
        Form {
            Picker("Search engine", selection: settingBinding(state, \.searchEngine)) {
                ForEach(SearchEngine.allCases, id: \.self) { engine in
                    Text(engine.title).tag(engine)
                }
            }
            if state.settings.searchEngine == .custom {
                TextField("Search URL", text: settingBinding(state, \.customSearchTemplate),
                          prompt: Text("https://example.com/search?q=%s"))
                if !AppSettings.isValidSearchTemplate(state.settings.customSearchTemplate) {
                    Text("Enter an http(s) URL with %s where the search text goes. Until then, DuckDuckGo is used.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            LabeledContent("Example") {
                Text(URLInput.classify("swift actors", searchTemplate: state.settings.searchTemplate)?.url.absoluteString ?? "")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            // Links clicked in other apps open in a little window (see `LittleWindows`) when
            // Singularity is the default browser. Only the installed release can be.
            Section("Default browser") {
                Text(defaultBrowser.status.text)
                    .font(defaultBrowser.status == .isDefault ? .body : .caption)
                    .foregroundStyle(defaultBrowser.status == .isDefault ? .primary : .secondary)
                    .textSelection(.enabled)
                if defaultBrowser.status.canMakeDefault {
                    Button("Make Default…") { defaultBrowser.makeDefault() }
                }
            }
            .onAppear { defaultBrowser.refresh() }
            // The answer comes from a macOS dialog or from System Settings: look again on return.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                defaultBrowser.refresh()
            }
            ThreadsSettingsSection()
            TodaySettingsSection()
            CaptureShortcutSection()
            Section("Updates") {
                let canUpdate = state.updates.hasUpdater
                Toggle("Check for updates automatically", isOn: settingBinding(state, \.checksForUpdates))
                    .disabled(!canUpdate)
                LabeledContent("Version") {
                    Text(Self.versionText)
                        .textSelection(.enabled)
                }
                Button("Check Now") { state.updates.checkNow() }
                    .disabled(!state.updates.canCheck)
                if case .unavailable(let reason) = state.updates.availability {
                    Text(reason.text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    /// "0.1.0 (1)": the version people see, then the build number.
    private static var versionText: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}

// MARK: - Threads

/// Settings → General → "Threads": where the thread files are (spec, "The threads folder").
/// The path can be typed (Return applies it) or chosen; the change itself, and the one question
/// it may ask, is `AppState.changeThreadsFolder`.
private struct ThreadsSettingsSection: View {
    @Environment(AppState.self) private var state
    @State private var draft = ""

    var body: some View {
        let folder = state.threads.folder
        Section("Threads") {
            TextField("Threads folder", text: $draft, prompt: Text(verbatim: state.paths.threadsDefaultDirectory.path))
                .onSubmit { state.changeThreadsFolder(to: draft) }
            HStack {
                Button("Choose…") { state.chooseThreadsFolder() }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                    .disabled(!FileManager.default.fileExists(atPath: folder.path))
                if state.settings.threadsFolder != nil {
                    Button("Use Default") { state.changeThreadsFolder(to: "") }
                }
            }
            if let problem = state.threadsFolderProblem {
                Text(verbatim: problem)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Each thread is a Markdown file in this folder; finished ones are in its Closed folder. It may be a folder another app also writes, such as a notes vault. Empty means the default.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { draft = state.settings.threadsFolder ?? "" }
        .onChange(of: state.settings.threadsFolder) { _, value in draft = value ?? "" }
    }
}

/// Settings → General → "Today": the hours a day it holds you to, and which connectors of the
/// default Claude account it may read without asking. Names and addresses come from the account:
/// drawn as plain text.
private struct TodaySettingsSection: View {
    @Environment(AppState.self) private var state
    @State private var connectors = TodayConnectorChecklist(base: TopicConnectorChecklist(reported: [], stored: []))
    /// The free-text field has the keyboard; losing it commits the draft.
    @FocusState private var editingPatterns: Bool

    var body: some View {
        Section("Today") {
            Stepper(value: Binding(get: { state.settings.todayHourLimit },
                                   set: { state.setTodayHourLimit($0) }),
                    in: AppSettings.todayHourLimitRange, step: 0.5) {
                Text("Hours a day: \(state.settings.todayHourLimit.formatted())")
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Connectors")
                if connectors.showsHint {
                    Text(TodayConnectorChecklist.hint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach($connectors.base.rows) { $row in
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
                TextEditor(text: $connectors.base.freeText)
                    .font(.system(.body, design: .monospaced))
                    .frame(height: 48)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
                    .focused($editingPatterns)
                Text("Others: one connector server URL pattern per line, for example https://mcp.slack.com/*")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear { connectors = state.todayConnectorChecklist() }
        .onChange(of: state.todayReportedConnectors) { _, _ in connectors = state.todayConnectorChecklist(keepingDraftOf: connectors) }
        // A checkbox saves at once; the free text only once committed (never per keystroke).
        .onChange(of: connectors.rows) { _, _ in state.setTodayConnectors(connectors) }
        .onChange(of: connectors.committedFreeText) { _, _ in state.setTodayConnectors(connectors) }
        .onChange(of: editingPatterns) { _, editing in if !editing { connectors.commitFreeText() } }
        .onDisappear {
            connectors.commitFreeText()
            state.setTodayConnectors(connectors)
        }
    }
}

/// Settings → General → "Capture a thread": the global shortcut that opens the capture field.
/// A text field in the key names `press_key` uses ("Control+Option+Space"), not a recorder: a
/// recorder would have to read raw key events, and while the shortcut is registered Carbon
/// swallows that very chord before any window sees it. Return applies; what `KeyChord.hotKey`
/// refuses is not saved and the reason is shown.
private struct CaptureShortcutSection: View {
    @Environment(AppState.self) private var state
    @State private var draft = ""
    @State private var refusal: String?

    var body: some View {
        Section("Capture a thread") {
            TextField("Shortcut", text: $draft, prompt: Text("Off"))
                .onSubmit { refusal = state.setCaptureHotKey(draft) }
            HStack {
                Button("Off") { refusal = state.setCaptureHotKey("") }
                    .disabled((state.settings.captureHotKey ?? "").isEmpty)
                Button("Use Default") { refusal = state.setCaptureHotKey(Self.defaultChord) }
                    .disabled(state.settings.captureHotKey == Self.defaultChord)
            }
            if let refusal {
                Text(verbatim: refusal)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let problem = state.captureHotKeyProblem {
                Text(verbatim: problem)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !state.captureHotKey.isAvailable {
                Text("This copy registers no shortcut: it is a test or development copy, or runs outside its app bundle.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("Opens a small field over any app to note a thread in one line. Modifiers and a key joined with +: Control, Option, Shift, Command; a letter, a digit, Space, Enter, F1…F12 or an arrow.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { draft = state.settings.captureHotKey ?? "" }
        .onChange(of: state.settings.captureHotKey) { _, value in draft = value ?? "" }
    }

    private static let defaultChord = AppSettings().captureHotKey ?? "Control+Option+Space"
}

// MARK: - Terminal

private struct TerminalSettings: View {
    @Environment(AppState.self) private var state
    @State private var hcPath: String?
    @State private var hcVersion: String?
    @State private var hcChecked = false

    private var herdrStatus: String {
        let what = "Shells then belong to herdr-core, your own installed copy: they keep running when Singularity quits, and a terminal tab shows its shell again, as it was, at the next launch. Closing a tab still ends its shell. Applies to terminals opened from now on."
        guard hcChecked else { return what }
        guard let hcPath else {
            return "hc wasn’t found (looked in ~/.local/bin, /opt/homebrew/bin, /usr/local/bin and your PATH). Install herdr-core to use this. " + what
        }
        let found = "Found " + hcPath.replacingOccurrences(of: NSHomeDirectory(), with: "~") + (hcVersion.map { " (version \($0))" } ?? "") + ". "
        return found + what + " herdr-core’s interface is a preview; if anything goes wrong a tab falls back to the built-in terminal."
    }

    /// Installed font families whose fonts are monospaced (checked once).
    private static let monospacedFamilies: [String] = {
        let manager = NSFontManager.shared
        return manager.availableFontFamilies.filter { family in
            guard let first = manager.availableMembers(ofFontFamily: family)?.first,
                  let name = first.first as? String,
                  let font = NSFont(name: name, size: 12) else { return false }
            return font.isFixedPitch
        }
    }()

    var body: some View {
        let font = Binding<String>(
            get: { state.settings.terminalFontName ?? "" },
            set: { name in state.updateSettings { $0.terminalFontName = name.isEmpty ? nil : name } }
        )
        Form {
            Picker("Font", selection: font) {
                Text("System monospaced (SF Mono)").tag("")
                Divider()
                ForEach(Self.monospacedFamilies, id: \.self) { family in
                    Text(family).tag(family)
                }
            }
            Stepper(value: settingBinding(state, \.terminalFontSize), in: 10...24, step: 1) {
                LabeledContent("Size", value: "\(Int(state.settings.terminalFontSize)) pt")
            }
            LabeledContent("Preview") {
                Text("~/Developer › claude")
                    .font(Font(state.terminalFont))
            }
            Picker("Option key", selection: settingBinding(state, \.terminalOptionKey)) {
                ForEach(TerminalOptionKey.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            Text("Meta is what Option shortcuts in terminal programs need, such as Claude Code's Option+P and Option+T or the shell's Option+B and Option+F. As Meta, Option can't type the characters your keyboard layout puts behind it, such as @. Option+arrows and Option+Backspace move and delete by word in every mode.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Close the tab when the shell exits normally", isOn: settingBinding(state, \.closeTerminalOnExit))
            Text("Off: the tab stays open and Return starts a new shell. Terminals always use your login shell.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Section("Launchers") {
                LaunchersEditor()
                Text("Each launcher is a button at the bottom of the sidebar, next to New Terminal, and a command in the palette. It opens a new terminal like New Terminal does and types the command into your shell, so your PATH, aliases and shell functions apply. The first four are shown as buttons, the rest in a menu.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("herdr-core") {
                Toggle("Run terminals through herdr-core (hc)", isOn: settingBinding(state, \.terminalUsesHerdrCore))
                    .disabled(hcPath == nil && !state.settings.terminalUsesHerdrCore)
                Text(herdrStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .task {
                // Looking for hc and asking its version, once per visit to this pane.
                hcPath = HerdrCore.locate()
                if let hcPath {
                    let result = await CommandBroker.run(path: hcPath, arguments: ["--version"], timeout: .seconds(5))
                    hcVersion = HerdrCore.parseVersion(result.stdout)
                }
                hcChecked = true
            }
        }
        .formStyle(.grouped)
        .padding()
    }
}

// MARK: - Agents

private struct AgentSettings: View {
    @Environment(AppState.self) private var state
    /// Checks and connects Claude Code and Codex; points them at *this* copy of the app.
    @State private var connector = AgentConnector(launcher: AgentConnector.thisAppLauncher)
    /// Claude Code's settings file and this copy's hook helper (a test copy gets a file of its own).
    @State private var hookInstaller = HookInstaller()
    /// The Space whose agent activity is shown in a sheet.
    @State private var activitySpace: Space?

    var body: some View {
        Form {
            Section("Spaces") {
                ForEach(state.spaces) { space in
                    // Plugins with `browser` switched on for this Space use it through the agent door
                    // under the same policy, so the policy can be set for them too.
                    let usedBy = state.plugins.browserPluginTitles(openFor: space)
                    HStack {
                        Circle().fill(Color(hex: space.colorHex)).frame(width: 10, height: 10)
                        Text(space.name)
                        Spacer()
                        Button("Activity…") { activitySpace = space }
                            .controlSize(.small)
                            .help("What agents did in this Space")
                        Picker("", selection: policyBinding(space)) {
                            ForEach(AgentPolicy.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .disabled(!space.agentsEnabled && usedBy.isEmpty)
                        Toggle("", isOn: enabledBinding(space))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .help("Allow agents in this Space")
                    }
                    if !usedBy.isEmpty {
                        Text(verbatim: "Also used by " + usedBy.joined(separator: ", "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.leading, 16)
                    }
                    if space.agentsEnabled {
                        Toggle("Let agents see console and network", isOn: Binding(
                            get: { state.space(space.id)?.agentInspection ?? false },
                            set: { state.setAgentInspection($0, spaceID: space.id) }
                        ))
                        .font(.callout)
                        .padding(.leading, 16)
                    }
                }
                Text("Agents only see Spaces that are switched on. Read only: look, never act. Ask before acting: you confirm each action. Allow everything: no questions, still logged. Console and network: only on sites you also switch on in the site settings, next to the address; what agents read there can contain passwords and tokens.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Approvals") {
                Picker("Unanswered requests are denied after", selection: settingBinding(state, \.agentApprovalTimeoutSeconds)) {
                    Text("30 seconds").tag(30)
                    Text("1 minute").tag(60)
                    Text("2 minutes").tag(120)
                    Text("5 minutes").tag(300)
                }
                Button("Show Agent Log of Current Space") { state.revealAgentLog() }
            }

            Section("Connect agents") {
                Text("Gives these agents the Singularity tools in every project.")
                    .font(.callout)
                AgentConnectRows(connector: connector, hookInstaller: hookInstaller, accountInstallers: accountInstallers)
                if !connector.launcher.hasPrefix("/Applications/") {
                    Text("This copy of Singularity isn't in /Applications. If you move it, register again with the new path.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .padding()
        .sheet(item: $activitySpace) { space in AgentActivitySheet(space: space) }
        // Runs each time the Agents pane appears, so a change made in a terminal shows up here.
        .task { await connector.refresh() }
    }

    /// One installer per Claude account folder of the Spaces that have Topics on.
    private var accountInstallers: [(folder: String, installer: HookInstaller)] {
        ClaudeHookSettings.accountFolders(state.spaces, home: FileManager.default.homeDirectoryForCurrentUser)
            .compactMap { folder in HookInstaller.account(folder: folder).map { (folder: folder, installer: $0) } }
    }

    private func enabledBinding(_ space: Space) -> Binding<Bool> {
        Binding(
            get: { state.space(space.id)?.agentsEnabled ?? false },
            set: { enabled in update(space.id) { $0.agentsEnabled = enabled } }
        )
    }

    private func policyBinding(_ space: Space) -> Binding<AgentPolicy> {
        Binding(
            get: { state.space(space.id)?.agentPolicy ?? .ask },
            set: { policy in update(space.id) { $0.agentPolicy = policy } }
        )
    }

    /// Writes through the same path as Edit Space, so connected agents get tools/list_changed.
    private func update(_ id: UUID, _ change: (inout Space) -> Void) {
        guard var space = state.space(id) else { return }
        change(&space)
        state.updateSpace(id, name: space.name, colorHex: space.colorHex, workingDirectory: space.workingDirectory,
                          agentsEnabled: space.agentsEnabled, agentPolicy: space.agentPolicy)
    }
}

// MARK: - Data & privacy

private struct DataSettings: View {
    @Environment(AppState.self) private var state

    private enum ClearKind: String {
        case history = "Clear History"
        case siteData = "Clear Cookies & Site Data"
        case agentLog = "Clear Agent Log"
        case siteSettings = "Reset Site Settings"

        func explanation(_ space: String) -> String {
            switch self {
            case .history: return "Forgets the pages visited in “\(space)” (the palette's suggestions). Open tabs stay."
            case .siteData: return "Deletes all cookies, logins, local storage and cached files of “\(space)”. You'll be signed out of every site in this Space."
            case .agentLog: return "Deletes the record of everything agents did in “\(space)”."
            case .siteSettings: return "Forgets every per-site choice in “\(space)”: camera and microphone, which sites agents may see console and network of, and plugins switched off for a site."
            }
        }
    }

    private struct PendingClear: Identifiable {
        let id = UUID()
        let space: Space
        let kind: ClearKind
    }

    @State private var pending: PendingClear?
    @State private var done: String?

    /// What can be removed of an app (an artifact folder with a Worker, see `AppCenter`).
    private enum AppClearKind: String {
        case forget = "Forget Hosts and Keys"
        case data = "Delete Data"

        func explanation(_ app: String) -> String {
            switch self {
            case .forget: return "Forgets the hosts “\(app)” may connect to and deletes its keys from your keychain."
            case .data: return "Moves the database and log of “\(app)” to the Trash."
            }
        }
    }

    private struct PendingAppClear: Identifiable {
        let id = UUID()
        let space: Space
        let app: String
        let kind: AppClearKind
    }

    @State private var pendingApp: PendingAppClear?

    var body: some View {
        Form {
            Section("Where your data lives") {
                pathRow("Spaces, tabs, history, artifacts, agent logs", url: state.paths.root)
                pathRow("Cookies and logins (WebKit's store, one folder per Space)", url: Self.webKitStore)
                Text("Copying ~/Singularity doesn't move your logins; they stay in WebKit's store, tied to Singularity's bundle ID.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Clear data per Space") {
                ForEach(state.spaces) { space in
                    HStack {
                        Circle().fill(Color(hex: space.colorHex)).frame(width: 10, height: 10)
                        Text(space.name)
                        Spacer()
                        Menu("Clear…") {
                            Button(ClearKind.history.rawValue) { pending = PendingClear(space: space, kind: .history) }
                            Button(ClearKind.siteData.rawValue) { pending = PendingClear(space: space, kind: .siteData) }
                            Button(ClearKind.agentLog.rawValue) { pending = PendingClear(space: space, kind: .agentLog) }
                            Button(ClearKind.siteSettings.rawValue) { pending = PendingClear(space: space, kind: .siteSettings) }
                        }
                        .fixedSize()
                    }
                }
                if let done {
                    Text(done)
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }

            appsSection
        }
        .formStyle(.grouped)
        .padding()
        .confirmationDialog(
            pendingApp.map { "\($0.kind.rawValue) of “\($0.app)”?" } ?? "",
            isPresented: Binding(get: { pendingApp != nil }, set: { if !$0 { pendingApp = nil } }),
            presenting: pendingApp
        ) { request in
            Button(request.kind.rawValue, role: .destructive) {
                switch request.kind {
                case .forget: state.apps.forget(space: request.space.id, app: request.app)
                case .data: state.apps.deleteData(space: request.space.id, app: request.app)
                }
                done = "\(request.kind.rawValue): done for “\(request.app)”."
            }
        } message: { request in
            Text(request.kind.explanation(request.app))
        }
        .confirmationDialog(
            pending.map { "\($0.kind.rawValue) in “\($0.space.name)”?" } ?? "",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending
        ) { request in
            Button(request.kind.rawValue, role: .destructive) { perform(request) }
        } message: { request in
            Text(request.kind.explanation(request.space.name) + " This can't be undone.")
        }
    }

    /// Every app that has allowed hosts, keys or data, per Space: also one whose folder is gone,
    /// since nothing of an app is removed by itself when its folder disappears.
    @ViewBuilder
    private var appsSection: some View {
        let rows = DataSettings.appRows(state)
        if !rows.isEmpty {
            Section("Apps") {
                ForEach(rows, id: \.id) { row in
                    HStack {
                        Circle().fill(Color(hex: row.space.colorHex)).frame(width: 10, height: 10)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "\(row.space.name) / \(row.app.path)")
                            Text(DataSettings.appSummary(row.app))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Menu("Remove…") {
                            Button(AppClearKind.forget.rawValue) {
                                pendingApp = PendingAppClear(space: row.space, app: row.app.path, kind: .forget)
                            }
                            .disabled(!row.app.hasRecord)
                            Button(AppClearKind.data.rawValue) {
                                pendingApp = PendingAppClear(space: row.space, app: row.app.path, kind: .data)
                            }
                            .disabled(!row.app.hasData)
                        }
                        .fixedSize()
                    }
                }
                Text("An app is a folder in a Space's artifacts with a Worker. Its keys are in your keychain; its database is in the Space's app-data folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    struct AppRow {
        let space: Space
        let app: KnownApp
        var id: String { space.id.uuidString + "/" + app.path }
    }

    /// The apps worth listing: those with something to remove.
    static func appRows(_ state: AppState) -> [AppRow] {
        state.spaces.flatMap { space in
            state.apps.knownApps(space: space.id)
                .filter { $0.hasRecord || $0.hasData }
                .map { AppRow(space: space, app: $0) }
        }
    }

    static func appSummary(_ app: KnownApp) -> String {
        var parts: [String] = []
        if app.hasRecord { parts.append("hosts or keys") }
        if app.hasData { parts.append("data") }
        let has = parts.joined(separator: " and ")
        return app.folderExists ? "Has \(has)." : "Its folder is gone. Still has \(has)."
    }

    private func perform(_ request: PendingClear) {
        let message = "\(request.kind.rawValue): done for “\(request.space.name)”."
        switch request.kind {
        case .history:
            state.clearHistory(spaceID: request.space.id)
            done = message
        case .agentLog:
            state.clearAgentLog(spaceID: request.space.id)
            done = message
        case .siteSettings:
            state.resetSiteSettings(spaceID: request.space.id)
            done = message
        case .siteData:
            Task {
                await state.clearSiteData(spaceID: request.space.id)
                done = message
            }
        }
    }

    private func pathRow(_ title: String, url: URL) -> some View {
        LabeledContent {
            Button("Show in Finder") {
                try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                NSWorkspace.shared.open(url)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private static let webKitStore = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/WebKit/\(Bundle.main.bundleIdentifier ?? "dev.roosa.Singularity")/WebsiteDataStore")
}
