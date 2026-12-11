import AppKit
import Observation
import SingularityCore
import WebKit

/// The single source of truth for the UI. Views read from it and call its methods;
/// they never change `spaces` directly.
///
/// `@Observable` (Swift's Observation framework, macOS 14+) makes SwiftUI re-render any view
/// that read a property when that property changes. `@MainActor` keeps all access on the UI thread.
@MainActor
@Observable
final class AppState {
    enum SettingsTab: Hashable { case general, terminal, agents, plugins, extensions, data }

    /// Opens Settings → Plugins (the palette's "Plugins: N need your review").
    func showPluginSettings() {
        settingsTab = .plugins
        openSettingsWindow?()
    }

    private(set) var spaces: [Space] = []
    private(set) var selectedSpaceID: UUID?

    /// nil = palette hidden.
    var palette: PaletteMode?
    /// Non-nil while the "New Space" / "Edit Space" sheet is shown.
    var spaceEditor: SpaceEditorRequest?
    /// Non-nil while a small "enter a name" sheet is shown (folders).
    var nameRequest: NameRequest?
    /// File → Import from Arc… is showing.
    var isImportingFromArc = false
    /// Problems found while loading files from disk, shown once in the sidebar.
    var loadErrors: [String] = []
    /// Non-nil while the welcome flow covers the window.
    private(set) var onboarding: OnboardingFlow?
    /// The welcome flow covers the window (sidebar and tab hidden). Menu commands that act on the
    /// hidden tab or page are off meanwhile, and ⌘W closes the flow (`closeTabCommand`).
    var welcomeCoversWindow: Bool { welcomeCovers(frontWindowID) }
    /// The plugin whose approval sheet step 4 of the welcome flow shows (its id), nil when none.
    /// Kept here rather than in the step's view so that ⌘W can see the sheet (`welcomeSheetIsOpen`).
    /// Set it with `reviewWelcomePlugin` (only on step 4); the sheet's binding clears it.
    var welcomePluginReview: String?
    /// A sheet is open over the welcome flow: the Arc import, or a plugin's approval from step 4.
    var welcomeSheetIsOpen: Bool { welcomeCoversWindow && (isImportingFromArc || welcomePluginReview != nil) }
    /// The Space made at a brand-new install's first launch, until the flow ends or it gets a tab.
    /// Only this Space may still take a new slug (`applyWelcomeSpace`).
    private(set) var firstRunPlaceholderID: UUID?
    /// Step 2's Continue was applied to the placeholder: the user named it, so it is theirs now and
    /// an Arc import keeps it. (The id stays set, so Back and Continue again can still re-slug it.)
    @ObservationIgnored private var placeholderCustomised = false
    /// Receives a favorite's notices (`FavoriteNotificationScript`); Task 7 sets its `onNotice`.
    @ObservationIgnored lazy var favoriteBridge = FavoriteBridge(state: self)
    /// The Settings window's selected tab (so a palette command can open it on Plugins).
    var settingsTab: SettingsTab = .general
    /// Opens the Settings window. SwiftUI only hands this out as a view environment value
    /// (`\.openSettings`, macOS 14+), so `MainView` stores it here on appear.
    @ObservationIgnored var openSettingsWindow: (() -> Void)?

    let web: WebViewRegistry
    let terminals: TerminalRegistry
    /// The editors of open note tabs (see Notes/).
    let notes = NoteRegistry()
    /// Threads: the Markdown files of the threads folder, watched (see Threads/ThreadCenter.swift).
    /// Replaced by a new center when the owner picks another folder (`changeThreadsFolder`): a view
    /// must read `state.threads` each time and never keep the center.
    private(set) var threads: ThreadCenter
    /// Why the last change of the threads folder was refused or didn't fully work, for Settings.
    var threadsFolderProblem: String?
    /// A change of the threads folder under way (the move and the new center); another change
    /// waits for it to end.
    @ObservationIgnored var threadsFolderChange: Task<Void, Never>?
    /// Asks "Move N threads to <folder>?" (Move / Leave). Tests replace it: no real alert.
    @ObservationIgnored var askThreadsFolderMove: @MainActor (_ count: Int, _ folder: URL) -> ThreadsFolderMoveAnswer
        = AppState.threadsFolderMoveAlert
    /// Where each topic was left (its stage) and each window's back/forward through topics (in memory).
    var topicMemory = TopicMemory()
    /// The entry into a topic just made (`makeTopic(line:in:)`), which waits for the threads scan.
    @ObservationIgnored var topicEntry: Task<Void, Never>?
    /// Browser windows, the front one first, then the ones that were front before it (in memory).
    @ObservationIgnored var recentFronts: [UUID] = []
    /// Per window: the Space and selected tab `followSelectionOntoStage` saw last, so it acts only
    /// on a change of tab within one Space.
    @ObservationIgnored var topicSelectionSeen: [UUID: (space: UUID, tab: UUID?)] = [:]
    /// While set (a palette choice from the topic strip's "+"), `followSelectionOntoStage` waits:
    /// `intoTopicFolder` moves the new tab into the topic and puts it on the stage itself.
    @ObservationIgnored var topicFollowPaused = false
    /// Favorites were loaded for this run (`loadFavoritesAtLaunch` loads once).
    @ObservationIgnored var favoritesLoadedAtLaunch = false
    /// How long a favorite whose load failed waits before loading its stored address again, by
    /// retry number (`Favorites.loadRetryDelay`). Tests shorten it.
    @ObservationIgnored var favoriteLoadRetryDelay: (Int) -> TimeInterval = Favorites.loadRetryDelay(attempt:)
    /// Asks before closing terminals with a program in front (a tab, a topic): title, warning.
    /// Tests replace it: no real alert.
    @ObservationIgnored var askToCloseTerminals: @MainActor (_ title: String, _ warning: String) -> Bool
        = AppState.closeTerminalsAlert
    /// Lets the owner pick a folder (an Open panel). Tests replace it: no real panel.
    @ObservationIgnored var chooseFolderPanel: @MainActor (_ startingAt: URL?) -> URL? = AppState.threadsFolderPanel
    /// The global capture hotkey (Carbon; registered only where `HotKeyPolicy` allows it).
    let captureHotKey: CaptureHotKey
    /// The capture field the hotkey opens (Threads/CapturePanel.swift).
    let capturePanel = CapturePanelController()
    /// The overview's own state: selection, filter, inline edits, undo (Threads/OverviewModel.swift).
    let overview = OverviewModel()
    /// The Spaces' ids, names and folders as last seen, so thread pointers are resolved again only
    /// when one of those changed (not on every tab title): `threadPlacesMayHaveChanged`.
    @ObservationIgnored var threadPlacesSignature = ""
    /// When this copy started (or, in a test that skips the launch rule, the last start read from
    /// `state.json`): written back with `state.json`, for "first launch of the day".
    @ObservationIgnored var lastLaunch: Date?
    /// Being in a thread and leaving it (Core's `LeaveMachine`; AppState+Threads.swift feeds it).
    @ObservationIgnored var leaveMachine = LeaveMachine()
    /// The owner is idle (15 minutes without input while Singularity is in front): in no thread
    /// until input comes back.
    @ObservationIgnored var leaveIdle = false
    /// Every 30 s: the machine's away timers and the idle check. Tests stop it and call
    /// `threadLeaveTick` by hand.
    @ObservationIgnored var leaveTimer: Timer?
    /// The on-entry refresh's clock (Core's `TopicRefreshGate`): which topic the front window's
    /// topic view shows and since when, and when each topic's last `entered` event went out.
    @ObservationIgnored var topicRefreshGate = TopicRefreshGate()
    /// The one check 5 s after a topic is entered (the 30 s tick is too coarse for the dwell);
    /// replaced by the next entry. Tests call `checkTopicRefresh` by hand instead.
    @ObservationIgnored var topicRefreshCheck: Task<Void, Never>?
    /// The running Today day (AppState+Today.swift), kept in `<root>/today.json`: every change is
    /// saved with the other files (`flushSaves`); nil = no day runs, and the file goes.
    var today: TodayDay? {
        didSet {
            todayFileDirty = true
            scheduleSave()
        }
    }
    /// `today` changed since `today.json` was last written.
    @ObservationIgnored var todayFileDirty = false
    /// Today's clock and calendar (the 04:00 boundary, the day's key). Tests replace them.
    @ObservationIgnored var todayClock: () -> Date = Date.init
    @ObservationIgnored var todayCalendar = Calendar.current
    /// When `todayTick` last ran (its elapsed time is counted up to one interval).
    @ObservationIgnored var todayLastTick: Date?
    /// Ended days whose `dayEnded` waits until a plugin with `today` acknowledged it
    /// (`today.endsReceived`); also in `today-ended.json` until then.
    @ObservationIgnored var todayPendingEnds: [TodayEndedDay] = []
    /// When each waiting ended day's `dayEnded` was last sent (by "<day key> <start time>"), in memory: one not
    /// acknowledged is sent again only after `todayEndResendSeconds`.
    @ObservationIgnored var todayEndSentAt: [String: Date] = [:]
    /// The current topic's facts as last seen, and a change waiting to be told (`currentChanged`).
    @ObservationIgnored var todayWatch = TodayCurrentWatch()
    /// The one check 30 s after the current topic's facts changed. Tests call `checkTodayCurrent`.
    @ObservationIgnored var todayCurrentCheck: Task<Void, Never>?
    /// The connectors the plugin reported for Today's (default) account, for Settings (in memory).
    var todayReportedConnectors: [ReportedConnector] = []
    /// Topic terminals that finished or need the owner, held 30 s before their topic agent hears
    /// (Core's `TopicTerminalEventGate`; AppState+TopicTerminalEvents.swift feeds it).
    @ObservationIgnored var topicTerminalGate = TopicTerminalEventGate()
    /// The one check at the gate's next deadline; replaced whenever it changes. Tests call
    /// `checkTopicTerminalEvents` by hand instead.
    @ObservationIgnored var topicTerminalCheck: Task<Void, Never>?
    /// The leave notes written last (tests await it).
    @ObservationIgnored var leaveWrite: Task<Void, Never>?
    /// Seconds since the last key press, click or mouse move anywhere in this login session
    /// (CoreGraphics' own count; no event monitor). Tests replace it.
    @ObservationIgnored var secondsSinceInput: () -> TimeInterval = {
        // kCGAnyInputEventType is ~0 in CGEventTypes.h.
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }
    /// Why the capture shortcut in the settings isn't registered, for Settings; nil when it is (or is off).
    var captureHotKeyProblem: String? { captureHotKey.problem }
    let artifacts: ArtifactHosts
    let favicons: FaviconStore
    /// Approval policy checks for agent actions; the questions wait as inbox entries.
    let approvals = AgentApprovals()
    /// Apps: artifact folders with a Worker (what the owner allowed each, their keys, their
    /// Workers' outside requests). See `AppCenter`.
    let apps: AppCenter
    /// Downloads of this run, for the sidebar's Downloads list.
    let downloads = DownloadCenter()
    /// Browser extensions, per Space (WebKit's WKWebExtension; see ExtensionCenter).
    let extensions: ExtensionCenter
    /// The agent inbox: what agents in terminal tabs are waiting for.
    let inbox = InboxCenter()
    /// herdr-core's terminals under each terminal tab (a Bot's workers), for the sidebar.
    let herdr = HerdrWatcher()
    /// Terminal tabs whose pane shows one of their child terminals instead of their own: tab id →
    /// the child's herdr address. In memory only; change it with `showChild` / `showOwnTerminal`.
    /// Only the owner clears an entry (a click, ⌘W, a card's Go to terminal). When the child ends
    /// the entry stays and the pane says so: if the tab's own terminal took the pane and the
    /// keyboard by itself, the rest of what the owner was typing to a worker would go to the Bot.
    private(set) var shownChild: [UUID: String] = [:]
    /// The sidebar's width while dragged, and the slide-out of a hidden sidebar.
    let sidebarPeek = SidebarPeekController()
    /// macOS notifications and the Dock badge for the inbox (wired in `init`).
    @ObservationIgnored private(set) var inboxNotifier: InboxNotifier?
    /// Little windows: links from other apps, each in its own throwaway window.
    let little = LittleWindows()
    /// Private windows: pages with an in-memory data store that leave nothing behind.
    let privateWindows = PrivateWindows()
    /// The browser windows (see AppState+Windows.swift). While a window is the front one, the live
    /// fields (`selectedSpaceID`, each `Space.selectedTabID`) are its truth, not its record here.
    var windows: [BrowserWindowState] = []
    /// The browser window in front (the last one that was key); its selection is the live one.
    var frontWindowID: UUID?
    /// The window the plugin's right-hand panel is in (one page view, one place); nil = the front one.
    var panelWindowID: UUID?
    /// The window the welcome flow covers; nil = the front one.
    var onboardingWindowID: UUID?
    /// Records a SwiftUI scene is showing now (`claimWindow`).
    @ObservationIgnored var claimedWindowIDs: Set<UUID> = []
    /// Each window's NSWindow, held weakly (`registerWindow`).
    @ObservationIgnored var nsWindows: [UUID: WeakWindow] = [:]
    /// Set while `reconcileWindows` runs (it calls code that mutates Spaces, which calls it again).
    @ObservationIgnored var reconcilingWindows = false
    /// `init` has wired everything (web views, extensions, terminals); before that nothing loads.
    @ObservationIgnored var initFinished = false
    /// Which window shows the sheets and the palette while one is open (pinned when it opens).
    var modalWindowID: UUID?
    /// The app is quitting: windows closing now keep their records.
    @ObservationIgnored var isTerminating = false
    /// False only during launch, until a browser window exists.
    @ObservationIgnored var mainWindowWasShown = false
    /// Opens a browser window for a record (SwiftUI's `openWindow(id:value:)`; set by `MainView`).
    @ObservationIgnored var openBrowserWindow: ((UUID) -> Void)?
    /// Installed plugins: approvals, background processes, Settings → Plugins.
    let plugins: PluginManager
    /// Self-updating (Sparkle), only in a copy that may update itself (`UpdatePolicy`).
    let updates: AppUpdates
    /// Plugins' page scripts in each Space's web views.
    @ObservationIgnored let pluginScripts: PluginScripts
    /// Preferences from the Settings window (`~/Singularity/settings.json`). Change via `updateSettings`.
    private(set) var settings = AppSettings()
    @ObservationIgnored private var settingsDirty = false
    /// The plugin whose page was shown last (panel or tab), for the toggle. In memory only: the
    /// open panel itself is saved (`settings.pluginPanel`).
    private(set) var lastPanelPlugin: String?
    /// The panel's width while its left edge is dragged; nil otherwise (see `pluginPanelWidth`).
    var pluginPanelLiveWidth: Double?
    /// Tabs an agent is working on right now (count, since calls can overlap). Drives the badges.
    private(set) var agentBusyTabs: [UUID: Int] = [:]
    /// Recent agent log entries per Space (oldest first), loaded from agent-log.jsonl on demand.
    private(set) var agentLogs: [UUID: [AgentLogEntry]] = [:]
    /// Launcher commands waiting for their tab's first shell (see `takePendingCommand`).
    @ObservationIgnored private(set) var pendingCommands: [UUID: String] = [:]
    /// Environment changes for a terminal tab's shell, set by `openTopicTerminal` (the Space's
    /// `CLAUDE_CONFIG_DIR`; nil = removed). Kept while the tab is open, so a restarted shell gets
    /// them too; in memory only (after a relaunch the tab's new shell has none).
    /// The front window's selected tab when an agent's call put it there (`selectTabForAgent`):
    /// its view takes no keyboard. Cleared by the owner's `selectTab` and `selectSpace`.
    var agentSelectedTabID: UUID?
    @ObservationIgnored private(set) var terminalEnvironments: [UUID: [String: String?]] = [:]
    /// What a topic's agent's tools remember per topic: the start limit and `topic_update`'s merge.
    @ObservationIgnored let topicTools = TopicToolMemory()
    /// The topic plugin's card data: change events sent, their limit, reported connectors, the
    /// snapshot seam (`AppState+TopicCards`).
    @ObservationIgnored let topicCards = TopicCardMemory()
    /// The MCP server agents connect to (set at the end of init, since it needs `self`).
    @ObservationIgnored private(set) var mcp: MCPHub?
    /// The socket Claude Code's hook (`singularity-hook`) talks to: questions and permission
    /// requests for the inbox.
    @ObservationIgnored private(set) var hookSocket: HookSocket?

    @ObservationIgnored let paths: Paths
    @ObservationIgnored private let store: SpaceStore
    @ObservationIgnored private var historyCache: [UUID: [HistoryEntry]] = [:]
    /// Per Space: the terminal tab that was selected most recently (target of `singularity.prompt`).
    @ObservationIgnored private var activeTerminalBySpace: [UUID: UUID] = [:]
    /// Per Space: the tab selected before the current one (⌘\ splits the current tab with it).
    @ObservationIgnored private var previousTabBySpace: [UUID: UUID] = [:]
    /// Per Space: when its home was last on screen and then left (the home's "new" marks compare
    /// against it). In memory only: lost on quit, never written to disk.
    private(set) var homeLeftAt: [UUID: Date] = [:]
    /// The Space whose home is on screen now (its home tab, or the empty Space's tab-less home);
    /// nil when none is. `loadSelectedTab` keeps it, and stamps `homeLeftAt` when it changes.
    @ObservationIgnored private var homeOnScreenSpaceID: UUID?
    /// A home whose action opened the "New terminal in" picker: the picker's choice takes its
    /// place (`PaletteResults.perform`); cancelling the picker forgets it. In memory only.
    @ObservationIgnored private var homeAwaitingPicker: UUID?
    /// The topic folder the open palette's new tabs land in (the topic strip's "+"); nil for every
    /// other palette. Set by `showPalette(_:intoFolder:)`, taken once by `PaletteItem.perform`
    /// (`takePaletteTargetFolder`), cleared by any other `showPalette` and by `closePalette`.
    @ObservationIgnored var paletteTargetFolder: UUID?
    /// The palette's "New Topic…" asked for the "New topic" line to take the keyboard. A line that
    /// appears after the request (the mode was just switched) sees it too; the first line to
    /// `takeNewTopicFocus()` clears it.
    var newTopicFocusPending = false
    /// New Chat asked for this topic's chat box to take the keyboard: the stream column takes it
    /// (`takeChatFocus`) once the topic's page is in a window. In memory only.
    var chatFocusTopic: UUID?
    /// Moves on whenever a Space's notes or artifact files may have changed, so a shown home reads
    /// its Recent list again. In memory only.
    private(set) var homeFilesRevision = 0
    /// Per split (`SplitGroup.id`): the pane the owner focused last that is not a plugin tab. A
    /// plugin tab in a split reaches this pane as "the tab in front" (`pluginFront`).
    @ObservationIgnored private var lastOtherPaneByGroup: [UUID: UUID] = [:]
    /// Artifact tabs whose file is gone (deleted, renamed, moved). The sidebar marks them; the tab
    /// itself shows the server's "file is missing" page and comes back when the file does.
    private(set) var missingArtifactTabs: Set<UUID> = []
    /// The selected Space's notes without a tab, for the palette (`refreshPaletteNotes`).
    var paletteNotes: [String] = []
    /// How a note's file is discarded: into the Trash. A property so tests never reach the real Trash.
    @ObservationIgnored var trashFile: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    /// Per Space: artifact pages we already know about, so only genuinely new files open a tab.
    @ObservationIgnored private var knownArtifactPages: [UUID: Set<String>] = [:]

    // Saving: changes mark things dirty; a short debounce then writes them all at once.
    @ObservationIgnored private var dirtySpaceIDs: Set<UUID> = []
    @ObservationIgnored var stateFileDirty = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    /// `discardFolder`: what `deleteSpace` does with the Space's folder. The app keeps the default
    /// (the Trash); tests remove it inside their temporary folder instead (`TestAppState`).
    /// `updateAvailability`: whether this copy updates itself; Sparkle starts only for `.available`.
    /// `pluginManager`: the app makes its own; tests pass one that runs the repository's Bun.
    /// `appRuntime`: the Bun and host folder that run apps' Workers; the app uses its bundle's,
    /// tests pass the repository's. `appKeyStore`: where apps' key values live; the app uses the
    /// keychain (a file in a copy with its own data folder), tests pass one in memory.
    init(paths: Paths, discardFolder: @escaping SpaceStore.DiscardFolder = SpaceStore.moveToTrash,
         updateAvailability: UpdateAvailability = AppUpdates.currentAvailability(), pluginManager: PluginManager? = nil,
         appRuntime: (runtime: URL, hostFolder: URL)? = nil, appKeyStore: AppKeyStore? = nil,
         hotKeyRegistrar: HotKeyRegistrar? = CaptureHotKey.defaultRegistrar(), launchedAt: Date? = Date()) {
        self.paths = paths
        self.captureHotKey = CaptureHotKey(registrar: hotKeyRegistrar)
        self.store = SpaceStore(paths: paths, discardFolder: discardFolder)
        self.web = WebViewRegistry()
        self.terminals = TerminalRegistry()
        self.artifacts = ArtifactHosts()
        self.favicons = FaviconStore(paths: paths)
        self.extensions = ExtensionCenter(paths: paths)
        // Bun and the plugin host ship inside the app bundle (see scripts/build-app.sh).
        let bundle = Bundle.main.bundleURL
        self.plugins = pluginManager ?? PluginManager(paths: paths, runtime: bundle.appending(path: "Contents/Helpers/bun"),
                                                host: bundle.appending(path: "Contents/Resources/plugin-host/host.ts"))
        self.pluginScripts = PluginScripts(manager: plugins, runtime: bundle.appending(path: "Contents/Helpers/bun"),
                                           hostFolder: bundle.appending(path: "Contents/Resources/plugin-host",
                                                                        directoryHint: .isDirectory))

        artifacts.scripts = ArtifactScriptService(
            runtime: bundle.appending(path: "Contents/Helpers/bun"),
            hostFolder: bundle.appending(path: "Contents/Resources/plugin-host", directoryHint: .isDirectory))

        // Apps. Key values go to the keychain, except in a copy started with its own data folder
        // (SINGULARITY_HOME: a test or development copy), which must never touch the keychain.
        let ownDataFolder = ProcessInfo.processInfo.environment["SINGULARITY_HOME"] != nil
        let keyStore: AppKeyStore = appKeyStore
            ?? (ownDataFolder ? FileAppKeyStore(file: paths.root.appending(path: "app-keys.json")) : KeychainAppKeyStore())
        self.apps = AppCenter(
            keyStore: keyStore,
            runtime: appRuntime?.runtime ?? bundle.appending(path: "Contents/Helpers/bun"),
            hostFolder: appRuntime?.hostFolder ?? bundle.appending(path: "Contents/Resources/plugin-host", directoryHint: .isDirectory),
            discardFolder: discardFolder)

        let loadedSettings = store.loadSettings()
        settings = loadedSettings
        self.threads = ThreadCenter(folder: AppState.threadsFolder(loadedSettings, paths: paths),
                                    pendingFolder: paths.threadsPendingDirectory,
                                    createsFolderOnCapture: loadedSettings.threadsFolder == nil)
        SingularityTerminalView.optionKey = loadedSettings.terminalOptionKey
        self.updates = AppUpdates(availability: updateAvailability, checksAutomatically: loadedSettings.checksForUpdates)
        let loaded = store.load()
        spaces = loaded.spaces
        loadErrors = loaded.errors
        selectedSpaceID = loaded.state.selectedSpaceID.flatMap { id in spaces.contains { $0.id == id } ? id : nil }
            ?? spaces.first?.id
        restoreWindows(from: loaded.state)

        if spaces.isEmpty {
            let first = createSpace(name: "Personal", colorHex: SpaceColors.presets[0], workingDirectory: "~")
            // No flag is stored: after this launch a Space exists on disk, so the next one isn't brand-new.
            if FirstRun.isBrandNew(loadedSpaceCount: loaded.spaces.count, loadErrorCount: loaded.errors.count) {
                firstRunPlaceholderID = first.id
                onboarding = OnboardingFlow()
            }
        }

        web.state = self
        little.state = self
        privateWindows.state = self
        extensions.state = self
        // Before any web view is made: restored pages wait for the approved extensions to load.
        extensions.start()
        // The inbox belongs to the browser window, also while a little window is in front: its panel
        // opens there, and a terminal counts as "looked at" only while the *browser* window is key
        // (with a little window in front, the owner is reading a link, not the terminal behind it).
        let browserWindow: () -> NSWindow? = { [weak self] in
            if let window = self?.mainWindow, window.isVisible { return window }
            let littleWindows = self?.little.windows.map(\.window) ?? []
            let privateWindows = self?.privateWindows.windows.map(\.window) ?? []
            return NSApp.windows.first { window in
                window.isVisible && window.canBecomeMain && !littleWindows.contains { $0 === window }
                    && !privateWindows.contains { $0 === window }
            }
        }
        inbox.panelController.parentWindow = browserWindow
        inbox.windowIsKey = { browserWindow()?.isKeyWindow ?? false }
        web.pluginScripts = pluginScripts
        pluginScripts.tabID = { [weak web] webView in web?.tabID(for: webView) }
        plugins.onChange = { [weak pluginScripts] in pluginScripts?.scheduleRefresh() }
        plugins.frontProvider = { [weak self] id in self?.pluginFront(id) ?? .hidden(.nothing) }
        plugins.browserServerProvider = { [weak self] in self?.browserServerDescription() ?? .null }
        plugins.terminalOpener = { [weak self] line in self?.openTerminal(typing: line) }
        plugins.topicContextProvider = { [weak self] topic in self?.topicProgramContext(topic) }
        plugins.terminalIsOpen = { [weak self] tabID in self?.spaces.contains { $0.tab(tabID) != nil } ?? false }
        plugins.noticePoster = { [weak self] title, body in self?.inboxNotifier?.post(title: title, body: body) }
        // A plugin's Space switches change only what its own connection sees, never an outside agent's.
        plugins.onSpacesChanged = { [weak self] in self?.mcp?.toolsChanged(pluginsOnly: true) }
        plugins.onProgramEnded = { [weak self] id, topic in self?.mcp?.closeStaleConnections(ofPlugin: id, topic: topic) }
        plugins.onSpaceSwitchedOff = { [weak self] id, space in self?.inbox.denyApprovals(ofPlugin: id, inSpace: space) }
        // A Space's Terminals switch going off denies that plugin's waiting terminal requests there.
        plugins.onTerminalsSwitchedOff = { [weak self] id, space in
            self?.inbox.denyTerminalApprovals(ofPlugin: id, inSpace: space)
        }
        // Site settings: the console/network collector for switched-on sites, and plugins switched off per site.
        let captureBridge = CaptureBridge(state: self)
        pluginScripts.onAttach = { controller in captureBridge.install(in: controller) }
        pluginScripts.spaceScripts = { [weak self] spaceID in
            let sites = self?.space(spaceID).map(InspectionRules.capturedSites) ?? []
            return (sites.joined(separator: " "), PageCaptureScript.scripts(sites: sites))
        }
        pluginScripts.offSites = { [weak self] spaceID, pluginID in
            self?.space(spaceID)?.sitesWherePluginIsOff(pluginID) ?? []
        }
        terminals.state = self
        notes.state = self
        artifacts.state = self
        apps.state = self
        artifacts.appEnvironment = { [weak self] space in self?.apps.environment(for: space) }
        inbox.state = self
        inbox.trayIsOnScreen = { [weak self] in self?.sidebarIsOffScreen != true }
        inbox.pluginPageOnScreen = { [weak self] id in self?.pluginPageOnScreen(id) ?? false }
        inbox.topicPageOnScreen = { [weak self] id, topic in self?.topicPageOnScreen(pluginID: id, topic: topic) ?? false }
        inbox.onBoardChange = { [weak self] tabID, before, after in
            self?.terminalBoardChanged(tabID: tabID, before: before, after: after)
        }
        inbox.onWentToTerminal = { [weak self] tabID in self?.wentToTopicTerminal(tabID) }
        plugins.topicIsShown = { [weak self] topic in self?.topicIsShownInAnyWindow(topic) ?? false }
        plugins.topicRequestHandler = { [weak self] id, name, fields in
            await self?.answerTopicRequest(pluginID: id, name: name, fields: fields)
                ?? .object(["ok": .bool(false), "error": .string("not available")])
        }
        plugins.todayRequestHandler = { [weak self] id, name, fields in
            await self?.answerTodayRequest(pluginID: id, name: name, fields: fields)
                ?? .object(["ok": .bool(false), "error": .string("Today is not available")])
        }
        watchTopicStrips()
        threads.onChange = { [weak self] in
            self?.endGoneTopicAgents()
            // A folder that became a topic (or a topic that closed) may be what classic shows.
            self?.followClassicTopics()
        }
        sidebarPeek.state = self
        // The notifier sets itself as the notification centre's delegate here, in init, so a click
        // on a banner that launched the app is delivered. It does nothing without a bundle id.
        installNotifier(InboxNotifier(onOpen: { [weak self] identifier in self?.inbox.bannerClicked(identifier: identifier) }))
        favoriteBridge.onNotice = { [weak self] tabID, spaceID, notice, host in
            self?.favoriteNotified(tabID: tabID, spaceID: spaceID, notice: notice, host: host)
        }

        approvals.timeoutSeconds = { [weak self] in self?.settings.agentApprovalTimeoutSeconds ?? 120 }
        // Approvals wait in the inbox. No inbox (the app going away) = "no".
        approvals.presenter = { [weak self] pending in
            guard let self else { return .denied }
            return await self.inbox.requestApproval(pending)
        }
        approvals.currentSpace = { [weak self] id in self?.space(id) }

        let mcp = MCPHub(state: self)
        mcp.start(socketPath: paths.mcpSocket.path)
        self.mcp = mcp

        // Claude Code's hook: each connection's request goes to the inbox on the main actor.
        let hookSocketPath = paths.hookSocket.path
        let hookSocket = HookSocket(path: hookSocketPath) { [weak self] tabID, hookInput, connection in
            Task { @MainActor in
                guard let self else { return connection.reply(ClaudeHook.noDecision) }
                self.inbox.hookArrived(tabID: tabID, hookInput: hookInput, connection: connection)
            }
        }
        do {
            try hookSocket.start()
            self.hookSocket = hookSocket
        } catch {
            terminalLog.error("Could not open the hook socket at \(hookSocketPath, privacy: .public): \(error)")
        }

        // Before any plugin runs: no Space under another account stays switched on for the Assistant.
        switchOffAssistantForOtherAccounts()
        plugins.start()

        herdr.state = self
        herdr.updateRunning()

        // Threads: read the folder now that the Spaces are loaded (pointers resolve against them).
        wireThreads(threads)
        threads.start()
        overview.state = self
        // Today: the day saved by an earlier run (ended now if it belongs to an earlier day).
        loadToday()
        watchTodayCurrent()
        threadPlacesSignature = threadPlacesSignatureNow()

        // The capture hotkey: a press opens the capture field over whatever app is in front.
        capturePanel.state = self
        captureHotKey.onPress = { [weak self] in self?.capturePanel.hotKeyPressed() }
        captureHotKey.apply(loadedSettings.captureHotKey)

        // When the app quits: deny waiting approvals, hand held hook requests back to their
        // terminals, write pending changes, hang up all shells, kill plugin processes.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // First: the leave notes read the inbox and the terminals, which the next lines empty.
                self?.threadsWillQuit()
                self?.inbox.denyAllApprovals()
                self?.inbox.handBackAllHeld()
                self?.hookSocket?.stop()
                self?.web.answerHeldModals()
                self?.flushSaves()
                self?.artifacts.stopAll()
                self?.terminals.tearDownAll()
                self?.herdr.stop()
                self?.notes.stopAll()
                self?.threads.stop()
                self?.captureHotKey.stop()
                self?.mcp?.stop()
                self?.plugins.terminateAll()
            }
        }
        // The first launch of the day opens every window in the overview (nil: a test that skips it).
        applyLaunchRule(lastLaunch: loaded.state.lastLaunch, launchedAt: launchedAt)
        startThreadLeaves()
        // Agents' key presses that a page hands back never reach the owner's views or menus.
        AgentInput.installSwallower()
        // Everything is wired: tabs other windows show may load now (`loadBackgroundWindows`).
        initFinished = true
    }

    /// Puts a new threads center in place of the old one, which must already be stopped
    /// (`changeThreadsFolder`; `threads` can only be set here). Ends no topic agent: the new
    /// center's list is empty until its first scan, and threads moved with the folder keep their
    /// ids. `changeThreadsFolder` checks once the new folder has been read.
    func replaceThreadCenter(with center: ThreadCenter) {
        threads = center
        center.onChange = { [weak self] in
            self?.endGoneTopicAgents()
            self?.followClassicTopics()
        }
    }

    /// Where a line captured now attaches: the front browser window's Space and the folder its
    /// selected tab (or that tab's split) is in. nil when there is no Space.
    func capturePlace() -> CapturePlace? {
        guard let space = selectedSpace else { return nil }
        let folder = selectedTab.flatMap { space.folderShowing($0) }.flatMap { space.folder($0) }
        return CapturePlace(spaceID: space.id, spaceName: space.name, folderID: folder?.id, folderName: folder?.name)
    }

    /// Opens the overview in the front browser window, on the thread at `path` (relative to the
    /// threads folder; nil = no thread to focus). A path, not an id: a just-captured thread has no
    /// summary until the folder is read again, so the selection waits for that look.
    func showOverview(focus path: String?) {
        closeWelcome()
        showMainWindow()
        openOverview(in: frontWindowID)
        if let path { overview.focus(path: path) }
    }

    /// The threads folder the settings name (`~` expanded), else `<root>/threads`.
    static func threadsFolder(_ settings: AppSettings, paths: Paths) -> URL {
        guard let text = settings.threadsFolder?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return paths.threadsDefaultDirectory
        }
        return URL(filePath: (text as NSString).expandingTildeInPath, directoryHint: .isDirectory)
    }

    // MARK: - Reading

    var selectedSpace: Space? {
        selectedSpaceID.flatMap { space($0) }
    }

    var selectedTab: BrowserTab? {
        selectedSpace?.selectedTab
    }

    /// The tab is on screen in the window: the selected tab of the selected Space, or in its split.
    /// Hands the inbox its notifier (init does it; a test hands in one with a fake backend).
    func installNotifier(_ notifier: InboxNotifier) {
        inboxNotifier = notifier
        inbox.onArrival = { [weak self, weak notifier] entry in
            guard let self, let notifier else { return }
            // A terminal's "done" its topic agent hears is told to the agent, not announced.
            guard self.inboxEntryAnnounces(entry) else {
                // Held by a running Today day (not by a topic agent): the day's end posts it.
                if self.today != nil { self.holdForToday(entry) }
                return
            }
            let spaceName = self.space(entry.spaceID)?.name ?? ""
            // A favorite's banner never brings up macOS's permission question.
            if case .site = entry.kind {
                notifier.post(entry, spaceName: spaceName, mayAsk: false)
            } else {
                notifier.post(entry, spaceName: spaceName)
            }
        }
        inbox.onChange = { [weak self, weak notifier] in
            guard let self, let notifier else { return }
            // Banners follow everything the panel lists; the Dock badge only the agent entries.
            // A heard "done" counts for neither.
            let badgeCount = self.inbox.inbox.visible.filter { self.inboxEntryAnnounces($0) }.count
            notifier.sync(with: self.inbox.inbox.panelEntries, badgeCount: badgeCount)
        }
    }

    func isTabOnScreen(_ tabID: UUID) -> Bool {
        // A terminal tab whose pane shows one of its child terminals is not itself on screen:
        // what its own program asks must still reach the inbox.
        guard shownChild[tabID] == nil else { return false }
        // The overview covers the front window's page: its tab is not on screen, so what its
        // program asks still makes an inbox entry (and shows as "needs you" in the overview).
        guard !showsOverview(in: frontWindowID) else { return false }
        // In the topic view (focus, or classic showing a topic) with the stage closed only the
        // stream is on screen.
        if showsTopicView(in: frontWindowID), !stageIsOpen(in: frontWindowID) { return false }
        // A tab in no topic is only named on the stage ("Not in this topic"), never drawn.
        if outsideTab(in: frontWindowID) != nil { return false }
        return selectedSpace?.visibleTabIDs.contains(tabID) ?? false
    }

    func space(_ id: UUID) -> Space? {
        spaces.first { $0.id == id }
    }

    /// History of a Space, newest first. Loaded from disk on first use.
    func history(for spaceID: UUID) -> [HistoryEntry] {
        if let cached = historyCache[spaceID] { return cached }
        guard let space = space(spaceID) else { return [] }
        let entries = HistoryStore(file: paths.historyFile(space.slug)).load()
        historyCache[spaceID] = entries
        return entries
    }

    // MARK: - Spaces

    @discardableResult
    func createSpace(name: String, colorHex: String, workingDirectory: String, agentsEnabled: Bool = false,
                     agentPolicy: AgentPolicy = .ask) -> Space {
        let slug = Slug.unique(from: name, existing: Set(spaces.map(\.slug)) .union(slugsOnDisk()))
        let space = Space(name: name, slug: slug, colorHex: colorHex, workingDirectory: workingDirectory,
                          agentsEnabled: agentsEnabled, agentPolicy: agentPolicy)
        spaces.append(space)
        threadPlacesMayHaveChanged()
        markDirty(space.id)
        stateFileDirty = true
        selectSpace(space.id)
        if agentsEnabled { mcp?.toolsChanged() }
        return space
    }

    /// Adds the chosen Arc Spaces as new Spaces (agents off, nothing loaded until a tab is shown)
    /// and selects the first of them.
    func importArcSpaces(_ arcSpaces: [ArcImport.ArcSpace], options: ArcImport.Options) {
        var taken = Set(spaces.map(\.slug)).union(slugsOnDisk())
        var first: UUID?
        for arc in arcSpaces {
            let slug = Slug.unique(from: arc.name, existing: taken)
            taken.insert(slug)
            let used = Set(spaces.map(\.colorHex))
            let fallback = SpaceColors.presets.first { !used.contains($0) } ?? SpaceColors.presets[0]
            let space = ArcImport.makeSpace(from: arc, slug: slug, fallbackColorHex: fallback, options: options)
            spaces.append(space)
            threadPlacesMayHaveChanged()
            markDirty(space.id)
            first = first ?? space.id
        }
        stateFileDirty = true
        if let first { selectSpace(first) } else { scheduleSave() }

        // In the welcome flow the imported Spaces replace the untouched one made at launch, and
        // the flow goes on without its Space step. A placeholder the user already named in step 2
        // (then went Back, or used the File menu) is theirs: it stays.
        guard onboarding != nil, !arcSpaces.isEmpty else { return }
        if let placeholder = firstRunPlaceholderID.flatMap(space), placeholder.tabs.isEmpty, !placeholderCustomised {
            deleteSpace(placeholder.id)
        }
        firstRunPlaceholderID = nil
        onboarding?.arcImportFinished()
    }

    func updateSpace(_ id: UUID, name: String, colorHex: String, workingDirectory: String, agentsEnabled: Bool,
                     agentPolicy: AgentPolicy) {
        let wasEnabled = space(id)?.agentsEnabled
        mutateSpace(id) {
            $0.name = name
            $0.colorHex = colorHex
            $0.workingDirectory = workingDirectory
            $0.agentsEnabled = agentsEnabled
            $0.agentPolicy = agentPolicy
        }
        // Tool descriptions mention the Space's name, so a rename also counts as a change.
        if wasEnabled != agentsEnabled || agentsEnabled {
            mcp?.toolsChanged()
        } else {
            mcp?.toolsChanged(pluginsOnly: true) // a plugin may have it switched on
        }
        if wasEnabled != agentsEnabled { siteSettingsDidChange(id) } // agents off also ends console/network capture
    }

    /// Edit Space's icon: one emoji for the Space's circle in the rail, or nothing (nil, "" or
    /// anything that is not an emoji) for the first letter of its name.
    func setSpaceIcon(_ icon: String?, spaceID: UUID) {
        let emoji = icon.flatMap(Emoji.single)
        guard let space = space(spaceID), space.icon != emoji else { return }
        mutateSpace(spaceID) { $0.icon = emoji }
    }

    /// Sets only `agentsEnabled` (the policy is left as it is), with the same effects as `updateSpace`.
    func setAgentsEnabled(_ on: Bool, spaceID: UUID) {
        guard let space = space(spaceID), space.agentsEnabled != on else { return }
        mutateSpace(spaceID) { $0.agentsEnabled = on }
        mcp?.toolsChanged()
        siteSettingsDidChange(spaceID)
    }

    /// The user picked a Space (Space rail, Spaces menu, ⌘1…⌘9, palette). Unlike `selectSpace`,
    /// which `createSpace` and the Arc import also call while the welcome flow must stay open,
    /// this leaves the flow first.
    func userSelectSpace(_ id: UUID) {
        closeWelcome()
        leaveOverview()
        selectSpace(id)
    }

    /// Shows the New Space (nil) or Edit Space sheet, leaving the welcome flow first.
    func showSpaceEditor(spaceID: UUID?) {
        closeWelcome()
        spaceEditor = SpaceEditorRequest(spaceID: spaceID)
    }

    // MARK: - Welcome flow

    /// Opens the welcome flow at step 1 (menu and palette: "Welcome to Singularity…").
    func showWelcome() {
        onboarding = OnboardingFlow()
        onboardingWindowID = frontWindowID // it covers the window it was opened in
        palette = nil
        welcomePluginReview = nil
        plugins.frontDidChange() // nothing is in front while the flow covers the window
    }

    /// Step 4's Review…, or a finished Add: shows the plugin's approval sheet, but only while the
    /// flow is on step 4. An Add that finishes after the user left the flow (Skip setup, Esc) or
    /// the step must not leave a sheet waiting for the next time the flow opens.
    func reviewWelcomePlugin(_ id: String) {
        guard onboarding?.step == .plugins else { return }
        welcomePluginReview = id
    }

    /// Skip setup, Esc, or finishing the last step. Also called by every command that takes the
    /// user somewhere else (New Tab, New Terminal, picking a Space, …).
    func closeWelcome() {
        onboarding = nil
        onboardingWindowID = nil
        firstRunPlaceholderID = nil
        welcomePluginReview = nil
        plugins.frontDidChange()
    }

    /// File → Close Tab (⌘W). On the welcome flow it closes the flow, never the tab hidden behind
    /// it, and does nothing while a sheet is open over the flow: the menu's shortcut still reaches
    /// us then, and closing the flow would leave the Arc import over the sidebar, or take a
    /// plugin's approval sheet away together with step 4.
    func closeTabCommand() {
        // A little window in front: ⌘W closes it, never a tab of the main window behind it.
        if let front = little.frontWindow {
            // Not while a sheet is open on it (a page's dialog, a login, printing): answer that first.
            if front.window.attachedSheet == nil { little.close(front) }
        } else if let front = privateWindows.frontWindow {
            if front.window.attachedSheet == nil { privateWindows.close(front) }
        } else if welcomeCoversWindow {
            if !welcomeSheetIsOpen { closeWelcome() }
        } else if showsOverview(in: frontWindowID) {
            // The overview covers the tab: ⌘W goes back to it, never closes it unseen.
            leaveOverview()
        } else if selectedTab != nil, showsTopicView(in: frontWindowID), !stageIsOpen(in: frontWindowID) {
            // The topic view (classic or focus) with its stage closed: the selected tab is the
            // hidden stage tab. ⌘W closes nothing rather than a tab the owner can't see.
        } else if commandWClosesWindow {
            mainWindow?.performClose(nil)
        } else {
            closeSelectedTab()
        }
    }

    /// ⌘W in a browser window that shows no tab closes that window, as in other browsers, while
    /// another browser window is open (the last one stays: closing it would quit the app).
    var commandWClosesWindow: Bool {
        selectedTab == nil && openBrowserWindowCount > 1 && mainWindow != nil
    }

    /// File → Close Window (⇧⌘W): the window in front. A little or private window closes as with
    /// ⌘W; over the welcome flow it closes the flow, as ⌘W does.
    func closeWindowCommand() {
        if little.frontWindow != nil || privateWindows.frontWindow != nil {
            closeTabCommand()
        } else if welcomeCoversWindow {
            if !welcomeSheetIsOpen { closeWelcome() }
        } else {
            mainWindow?.performClose(nil)
        }
    }

    func advanceWelcome() {
        guard var flow = onboarding else { return }
        if flow.advance() == nil {
            closeWelcome()
        } else {
            onboarding = flow
        }
    }

    func welcomeBack() {
        onboarding?.back()
    }

    /// The Space step 2 edits: the placeholder on a brand-new install, else the selected Space.
    var welcomeSpace: Space? {
        firstRunPlaceholderID.flatMap(space) ?? selectedSpace
    }

    /// Step 2's Continue. Saves the three fields; the placeholder Space of a brand-new install
    /// (while it has no tabs) also takes a slug made from the new name, folder and all.
    func applyWelcomeSpace(name: String, colorHex: String, workingDirectory: String) {
        guard let target = welcomeSpace else { return }
        if target.id == firstRunPlaceholderID { placeholderCustomised = true }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        mutateSpace(target.id) {
            if !trimmed.isEmpty { $0.name = trimmed }
            $0.colorHex = colorHex
            $0.workingDirectory = workingDirectory
        }
        if FirstRun.mayReslug(isFirstRunPlaceholder: target.id == firstRunPlaceholderID, tabCount: target.tabs.count) {
            reslugPlaceholder(target.id)
        }
        // Once, after both changes: tool descriptions mention the Space's name (as in
        // `updateSpace`), and tool names are <slug>.<tool>.
        if target.agentsEnabled { mcp?.toolsChanged() } else { mcp?.toolsChanged(pluginsOnly: true) }
    }

    /// The one exception to "a slug is fixed at creation" (spec, step 2). Everything on disk for a
    /// Space lives under `spaces/<slug>/` (space.json, history, agent log, favicons, artifacts), so
    /// the folder moves with it. In-memory caches are keyed by the Space's id, except the favicon
    /// cache (slug|host), which the placeholder can't have entries in: it has no tabs. WebKit's
    /// data store is keyed by the id too, so logins are unaffected. The caller tells agents.
    private func reslugPlaceholder(_ id: UUID) {
        guard let space = space(id) else { return }
        let taken = Set(spaces.filter { $0.id != id }.map(\.slug)).union(slugsOnDisk()).subtracting([space.slug])
        let newSlug = Slug.unique(from: space.name, existing: taken)
        guard newSlug != space.slug else { return }

        // Write what is pending (the new name and colour included) into the old folder, so the
        // move carries everything and no later save recreates the old folder.
        flushSaves()
        // The artifact server serves (and its watcher watches) the old folder: stop it before the
        // move; `loadSelectedTab` below starts it again on the new path.
        artifacts.stop(id)
        knownArtifactPages[id] = nil
        do {
            try store.moveSpaceFolder(fromSlug: space.slug, toSlug: newSlug)
        } catch {
            NSLog("Singularity: could not rename the folder of \(space.slug) to \(newSlug): \(error)")
            if selectedSpaceID == id { loadSelectedTab() }
            return // keeps the old slug; the other fields were saved above
        }
        mutateSpace(id) { $0.slug = newSlug }
        flushSaves()
        if selectedSpaceID == id { loadSelectedTab() }
    }

    // MARK: - Site settings

    /// The Space's "Let agents see console and network" switch.
    func setAgentInspection(_ on: Bool, spaceID: UUID) {
        guard let space = space(spaceID), space.agentInspection != on else { return }
        mutateSpace(spaceID) { $0.agentInspection = on }
        mcp?.toolsChanged() // read_console and read_network appear or go
        siteSettingsDidChange(spaceID)
    }

    /// Changes the owner's choices for one site ("https://example.com") in a Space.
    func updateSiteSettings(spaceID: UUID, site: String, _ change: (inout SiteSettings) -> Void) {
        guard let space = space(spaceID) else { return }
        var settings = space.settings(forSite: site)
        change(&settings)
        guard settings != space.settings(forSite: site) else { return }
        mutateSpace(spaceID) { $0.setSettings(settings, forSite: site) }
        siteSettingsDidChange(spaceID)
    }

    /// Settings → Data & privacy: forgets every per-site choice of a Space.
    func resetSiteSettings(spaceID: UUID) {
        mutateSpace(spaceID) { $0.siteSettings = [:] }
        siteSettingsDidChange(spaceID)
    }

    /// Scripts follow the settings from each page's next load; what was captured for a site that
    /// is no longer switched on is dropped right away.
    private func siteSettingsDidChange(_ spaceID: UUID) {
        pluginScripts.scheduleRefresh()
        plugins.frontDidChange()
        extensions.applySiteSwitches(spaceID)
        guard let space = space(spaceID) else { return }
        for controller in web.controllers(in: spaceID)
        where !InspectionRules.isAllowed(space, site: SiteInfo.site(of: controller.webView.url)) {
            controller.clearCapture()
        }
    }

    /// ⌃⇥ / ⌃⇧⇥: the next or previous tab in sidebar order, wrapping around. A split counts once
    /// (its whole row), so stepping through the sidebar feels like stepping through rows.
    func selectAdjacentTab(_ step: Int) {
        guard let space = selectedSpace else { return }
        // Classic goes through the rows its tab list shows: never a topic's hidden item.
        let classic = windowMode(in: frontWindowID) == .classic
        let hidden = classic ? classicHiddenTabIDs(in: space) : []
        // The rows as drawn: a folder's rows where the folder sits among Pinned's or Tabs' rows.
        let items = space.itemsInDrawnOrder(hiding: classic ? classicHiddenFolderIDs(in: space) : [])
            .filter { !$0.tabIDs.contains(where: hidden.contains) }
        guard !items.isEmpty else { return }
        let current = space.selectedTabID.flatMap { id in items.firstIndex { $0.tabIDs.contains(id) } }
        // No row selected (the classic topic view's stage tab is no row): ⌃⇥ goes to the first
        // row, ⌃⇧⇥ to the last.
        let next = current.map { ($0 + step + items.count) % items.count } ?? (step < 0 ? items.count - 1 : 0)
        guard let tabID = items[next].tabIDs.first else { return }
        leaveOverview() // the owner's ⌃⇥: the tab is to be seen
        selectTab(tabID)
    }

    func selectSpace(_ id: UUID) {
        guard spaces.contains(where: { $0.id == id }) else { return }
        selectedSpaceID = id
        agentSelectedTabID = nil
        // Switching Space never takes a tab away from another window: if the Space's last tab is
        // on screen there, this window shows a free one (or the Space's home).
        keepFrontOffOtherWindows()
        // In topic mode the window shows the new Space's topic's stage, not its last classic tab.
        repinFrontStage()
        reconcileWindows()
        stateFileDirty = true
        scheduleSave()
        loadSelectedTab()
        inboxNoteVisibleTabs()
        plugins.frontDidChange()
    }

    /// The owner chose what is on screen (a tab, a split, a Space): for the inbox, he went to each
    /// tab now showing. Called from `selectSpace` and `selectTab` (so `showTab` and `focusPane` too),
    /// never on app activation: coming back to the app must leave the entries there to read.
    private func inboxNoteVisibleTabs() {
        // The same rule as for "looked at" (`isTabOnScreen`): not a tab whose pane shows a child
        // terminal (the owner went to the child), nothing under the overview, and in the topic
        // view with the stage closed nothing (only the stream is on screen) nor an outside tab.
        for tabID in selectedSpace?.visibleTabIDs ?? [] where isTabOnScreen(tabID) {
            inbox.wentToTerminal(tabID)
        }
    }

    /// Deletes a Space: closes its web views, removes its website data (cookies etc.)
    /// and moves its folder to the Trash. The last remaining Space cannot be deleted.
    func deleteSpace(_ id: UUID) {
        guard spaces.count > 1, let space = space(id) else { return }
        // Its little windows first: their pages are in no tab list, and the Space's WebKit data
        // store (removed below) can't be deleted while a web view still uses it.
        little.spaceWillBeDeleted(id)
        for tab in space.tabs { shownChild[tab.id] = nil }
        web.removeControllers(for: space.tabs.map(\.id))
        terminals.removeSessions(for: space.tabs.map(\.id))
        for tab in space.tabs { terminalEnvironments[tab.id] = nil }
        notes.removeHosts(for: space.tabs.map(\.id))
        for tab in space.tabs { inbox.tabClosed(tab.id) }
        inbox.spaceDeleted(id) // approvals without a tab (artifact prompts) are denied too
        artifacts.stop(id)
        apps.spaceWillBeDeleted(id) // its apps' keys leave the keychain
        plugins.spaceRemoved(id)
        // Its topics' agents end with it (their connections close when the programs exit).
        plugins.stopTopicPrograms(spaceID: id)
        knownArtifactPages[id] = nil
        activeTerminalBySpace[id] = nil
        spaces.removeAll { $0.id == id }
        threadPlacesMayHaveChanged()
        // ...and so do their stream pages.
        endGoneTopicAgents()
        dirtySpaceIDs.remove(id) // don't recreate the folder with a pending save
        historyCache[id] = nil
        if selectedSpaceID == id {
            selectedSpaceID = spaces.first?.id
            keepFrontOffOtherWindows()
            loadSelectedTab()
        }
        reconcileWindows()
        herdr.updateRunning() // its terminal tabs may have been the last ones
        stateFileDirty = true
        scheduleSave()
        // A plugin's connection may have had it too (`plugins.spaceRemoved` took it out of its switches).
        if space.agentsEnabled { mcp?.toolsChanged() } else { mcp?.toolsChanged(pluginsOnly: true) }

        do {
            try store.trashSpaceFolder(slug: space.slug)
        } catch {
            NSLog("Singularity: could not trash folder for \(space.slug): \(error)")
        }
        // WebKit refuses to delete a data store that is still in use, so wait a moment
        // for the web views we just closed to be torn down.
        //
        // WebKit only sets itself up when the first web view (or configuration) is made. Until
        // then `remove(forIdentifier:)` crashes inside WebKit (it sends its answer to a main run
        // loop it hasn't created yet): deleting a Space right after launch, before any page was
        // shown, took the app down. Making a configuration is enough to set WebKit up.
        _ = WKWebViewConfiguration()
        Task {
            // The Space's extension controller holds its data store too: its data goes, then it does.
            await extensions.spaceWillBeDeleted(id)
            try? await Task.sleep(for: .seconds(1))
            do {
                try await WKWebsiteDataStore.remove(forIdentifier: id)
            } catch {
                NSLog("Singularity: could not remove website data for \(space.slug): \(error)")
            }
        }
    }

    // MARK: - Tabs

    /// The owner's selection: the tab is shown, takes the keyboard, and counts as the owner going
    /// to each tab now on screen (`inboxNoteVisibleTabs`: held questions and permissions go back
    /// to their terminals). An agent's call uses `selectTabForAgent` instead.
    func selectTab(_ tabID: UUID) {
        guard let spaceID = selectedSpaceID else { return }
        if let current = space(spaceID)?.selectedTabID, current != tabID {
            previousTabBySpace[spaceID] = current
        }
        agentSelectedTabID = nil
        mutateSpace(spaceID) { $0.selectedTabID = tabID }
        loadSelectedTab()
        inboxNoteVisibleTabs()
        plugins.frontDidChange()
    }

    /// A selection an agent's call caused in the front window (`topic_show`, the neighbour after
    /// an agent's `close`): the tab is shown, but it doesn't take the keyboard (`TabContentView`
    /// reads `agentSelectedTabID`) and the owner hasn't gone there, so nothing held is handed
    /// back to a terminal. Only the owner's own selection does that (R-24).
    func selectTabForAgent(_ tabID: UUID) {
        guard let spaceID = selectedSpaceID else { return }
        if let current = space(spaceID)?.selectedTabID, current != tabID {
            previousTabBySpace[spaceID] = current
        }
        agentSelectedTabID = tabID
        mutateSpace(spaceID) { $0.selectedTabID = tabID }
        loadSelectedTab()
        plugins.frontDidChange()
    }

    // MARK: - The tab in front, for plugins

    /// The tab in front of the main window as plugin `pluginID` may know it (`PluginReach.front`).
    /// Little windows are never in front: only the main window's selected Space and tab count.
    func pluginFront(_ pluginID: String) -> PluginReach.Front {
        let space = selectedSpace
        var open = false
        if let space, let plugin = plugins.plugin(pluginID) {
            open = PluginReach.spaceIsOpen(space, approval: plugin.approval, status: plugin.status)
        }
        // For a plugin tab in a split: the pane focused last that is not a plugin tab, else the
        // first such pane.
        var other: UUID?
        if let space, let selected = space.selectedTabID, space.tab(selected)?.isPlugin == true,
           let group = space.splitGroup(containing: selected) {
            let panes = group.root.tabIDs.filter { space.tab($0)?.isPlugin == false }
            other = lastOtherPaneByGroup[group.id].flatMap { panes.contains($0) ? $0 : nil } ?? panes.first
        }
        // The live page's address counts (a redirect, or an artifact tab that left its server).
        return PluginReach.front(pluginID: pluginID, space: space, spaceIsOpen: open,
                                 welcomeCoversWindow: welcomeCoversWindow, lastOtherPane: other,
                                 liveURL: { [web] id in web.existingController(id)?.webView.url },
                                 artifactOrigin: space.flatMap { artifacts.host($0.id)?.origin },
                                 titleIsCurrent: { [web] id in web.existingController(id)?.titleIsCurrent ?? true })
    }

    /// How a plugin with the `browser` permission starts this copy's browser server: the
    /// `singularity-mcp` launcher beside the app's executable, with this copy's socket when the
    /// data folder isn't the default. Null for a bare binary with no launcher beside it.
    /// `executable` and `environment` are parameters so tests need no bundle.
    func browserServerDescription(executable: URL? = Bundle.main.executableURL,
                                  environment: [String: String] = ProcessInfo.processInfo.environment) -> JSONValue {
        guard let launcher = executable?.deletingLastPathComponent().appending(path: "singularity-mcp"),
              FileManager.default.isExecutableFile(atPath: launcher.path) else { return .null }
        var env: [String: JSONValue] = [:]
        if environment["SINGULARITY_HOME"] != nil { env["SINGULARITY_MCP_SOCKET"] = .string(paths.mcpSocket.path) }
        return .object(["command": .string(launcher.path), "args": .array([]), "env": .object(env)])
    }

    /// Switches to the tab's Space (if needed) and selects the tab.
    func showTab(_ tabID: UUID, in spaceID: UUID) {
        guard space(spaceID)?.tab(tabID) != nil else { return }
        closeWelcome() // the user asked to see the tab (an approval's "Show Tab")
        leaveOverview() // the owner's Show Tab / Go to terminal: the overview steps aside
        // The tab itself, not a child terminal its pane may be showing.
        shownChild[tabID] = nil
        if selectedSpaceID != spaceID { selectSpace(spaceID) }
        selectTab(tabID)
    }

    // MARK: - Terminals under a tab (herdr-core children)

    /// A click on a child row: the tab's pane shows that herdr terminal. The tab's own terminal
    /// keeps running behind it.
    func showChild(_ address: String, under tabID: UUID) {
        guard let spaceID = selectedSpaceID, space(spaceID)?.tab(tabID)?.isTerminal == true,
              herdr.children(of: tabID).rows.contains(where: { $0.address == address }) else { return }
        _ = terminals.childSession(address: address)
        shownChild[tabID] = address
        selectTab(tabID)
    }

    /// Back to the tab's own terminal (a click on the tab's row or on its chip in a split's row,
    /// the strip under a child, ⌘W). A click inside a pane (`focusPane`) does not come here.
    func showOwnTerminal(_ tabID: UUID) {
        shownChild = HerdrShown.afterOwnClick(shownChild, tabID: tabID)
        selectTab(tabID)
    }

    /// herdr-core's picture changed: the views of terminals that ended are let go. A pane that
    /// showed one then says it has ended (`shownChild` stays, see there).
    func herdrFactsChanged() {
        // No picture at all means the listener is down, not that every terminal ended: the
        // views stay (each notices by itself when its terminal is gone, `herdrChildGone`).
        guard !herdr.facts.terminals.isEmpty else { return }
        let live = Set(herdr.facts.terminals.values.filter(\.isLive).map(\.address))
        terminals.removeChildSessions(keeping: live)
    }

    /// A child's `hc attach` ended and herdr-core says the terminal is gone.
    func herdrChildGone(_ address: String) {
        terminals.removeChildSession(address)
    }

    /// Opens a URL in a new tab and selects it (in the current Space unless one is given).
    /// Leaves the welcome flow alone: an artifact page's `singularity.open` calls this without the
    /// user doing anything, so the user-driven callers (the palette) close the flow themselves.
    /// `intoShownTopic`: the owner's own address in the window (the palette), owner's ruling: while
    /// the window shows the topic view the tab is one of the topic's items, on its stage. Every other
    /// caller (Open in Space from a little window, extensions, an artifact's `singularity.open`)
    /// leaves it false: the tab goes to the Tabs section, and in classic the topic view gives way.
    func openInNewTab(_ url: URL, spaceID: UUID? = nil, target: TabTarget = .front, intoShownTopic: Bool = false) {
        guard let spaceID = spaceID ?? selectedSpaceID else { return }
        var tab = BrowserTab.web(url)
        switch resolve(target) {
        case .front:
            // The owner's own new tab in the topic view: into the window's topic, on its stage.
            if intoShownTopic { tab.folderID = frontTopicFolder(for: spaceID) }
            mutateSpace(spaceID) {
                $0.append(tab)
                $0.selectedTabID = tab.id
            }
            loadSelectedTab()
        case .window(let windowID):
            mutateSpace(spaceID) { $0.append(tab) }
            selectInBackground(tab.id, spaceID: spaceID, windowID: windowID)
        case .nowhere:
            mutateSpace(spaceID) { $0.append(tab) }
        }
    }

    // MARK: - The Space's home (the rules are in Core: HomeRules.swift)

    /// New Tab (⌘T, the sidebar's New Tab): the selected Space's home. Its existing home tab is
    /// selected if it has one (one home per Space, so ⌘T twice makes one); otherwise a new home
    /// tab lands where New Tab puts a tab (at the end of Tabs) and is selected.
    func openHome() {
        closeWelcome()
        leaveOverview()
        guard let spaceID = selectedSpaceID, let space = space(spaceID) else { return }
        // Topic mode: the home is made in (or reused from) the window's topic, never among the
        // classic tabs, so the window stays in topics and the home goes on the stage.
        let topicFolder = frontTopicFolder(for: spaceID)
        let reusable = topicFolder == nil
            ? HomeRules.reusableHome(in: space, excludedFolders: topicFolderIDs(in: space))
            : space.tabs.first { $0.isHome && $0.folderID == topicFolder }?.id
        if let homeID = reusable {
            selectTab(homeID)
            return
        }
        var tab = BrowserTab.home()
        tab.folderID = topicFolder
        if let current = space.selectedTabID { previousTabBySpace[spaceID] = current }
        mutateSpace(spaceID) {
            $0.append(tab)
            $0.selectedTabID = tab.id
        }
        loadSelectedTab()
    }

    /// The home's row chose an address or a search: the home tab itself (same id, same row, same
    /// pane) becomes that web page and loads it. Does nothing when `homeID` is no longer a home.
    func homeNavigate(_ homeID: UUID, to url: URL) {
        guard let spaceID = spaces.first(where: { $0.tab(homeID)?.isHome == true })?.id else { return }
        closeWelcome()
        let page = BrowserTab.web(url)
        mutateSpace(spaceID) {
            $0.updateTab(homeID) { tab in
                tab.kind = page.kind
                tab.title = page.title // "Home" must not travel with the address
            }
            $0.selectedTabID = homeID
        }
        if spaceID == selectedSpaceID { loadSelectedTab() }
    }

    /// Runs `action`, started from the home `homeID` (nil: no home, just run it). When it made a
    /// new tab and selected it in the home's Space, that tab takes the home's place
    /// (`HomeRules.tabToReplaceHome`, `Space.replaceHome`). When it opened the project picker
    /// instead, the picker's choice will (`homeAwaitingPicker`); going to an existing tab, or
    /// cancelling, leaves the home as it was.
    func replacingHome(_ homeID: UUID?, _ action: () -> Void) {
        guard let homeID, let spaceID = spaces.first(where: { $0.tab(homeID)?.isHome == true })?.id,
              let before = space(spaceID).map({ Set($0.tabs.map(\.id)) }) else {
            action()
            return
        }
        action()
        if case .newTerminalIn = palette, selectedSpaceID == spaceID {
            homeAwaitingPicker = homeID
            return
        }
        guard let after = space(spaceID), after.tab(homeID)?.isHome == true,
              let newTabID = HomeRules.tabToReplaceHome(before: before, after: after) else { return }
        mutateSpace(spaceID) { $0.replaceHome(homeID, with: newTabID) }
        if spaceID == selectedSpaceID { loadSelectedTab() }
    }

    /// The home the picker's choice replaces, if the picker was opened from one. Taken once.
    func takeHomeAwaitingPicker() -> UUID? {
        defer { homeAwaitingPicker = nil }
        return homeAwaitingPicker
    }

    /// A project's "+ terminal" (and its launcher menu) on the home: a new terminal in that
    /// project, by the picker's own path, taking the home's place. `homeID` nil: the empty
    /// Space's home, which has no tab to replace.
    func homeNewTerminal(homeID: UUID?, projectID: UUID?, launcherID: UUID?) {
        let folderID = homeID.flatMap { selectedSpace?.tab($0)?.folderID }
        replacingHome(homeID) {
            startTerminal(choice: projectID, inFolder: folderID, adoptForFolder: false, launcherID: launcherID)
        }
    }

    /// A note or an artifact file changed: a shown home reads its Recent list again.
    func homeFilesDidChange() {
        homeFilesRevision &+= 1
    }

    /// Notes when a home leaves the screen (`homeLeftAt`). Called from `loadSelectedTab`, which
    /// every change of the selected tab or Space passes through.
    private func noteHomeOnScreen(_ space: Space) {
        let shows = space.selectedTab == nil || space.visibleTabIDs.contains { space.tab($0)?.isHome == true }
        let now: UUID? = shows ? space.id : nil
        guard now != homeOnScreenSpaceID else { return }
        if let left = homeOnScreenSpaceID { homeLeftAt[left] = Date() }
        homeOnScreenSpaceID = now
    }

    // MARK: - Little windows

    /// A link from another app: it opens in its own little window (see `LittleWindows`).
    func openLink(_ url: URL) {
        // A link that started the app arrives while the browser window is still being put on
        // screen; opened right away, the little window would end up behind it. So wait until the
        // browser window is there (it reports itself through `MainView`), at most a second.
        guard !mainWindowWasShown, !little.staysOffScreen else { little.open(url); return }
        Task { @MainActor in
            for _ in 0..<20 where mainWindow?.isVisible != true {
                try? await Task.sleep(for: .milliseconds(50))
            }
            little.open(url)
        }
    }

    /// Brings the browser window forward, opening it again if it was closed.
    func showMainWindow() {
        if let mainWindow, mainWindow.isVisible {
            mainWindow.makeKeyAndOrderFront(nil)
        } else if let id = frontWindowID ?? windows.first?.id, let openBrowserWindow {
            openBrowserWindow(id)
        } else {
            mainWindow?.makeKeyAndOrderFront(nil)
        }
    }

    /// File → New Private Window (⇧⌘N) and the palette.
    func openPrivateWindow() {
        privateWindows.open()
    }

    /// "Open in <home Space>" in a little window: the live page becomes a tab of its Space. The
    /// controller is already in the registry under `tabID`, so adding a tab with that id is all
    /// it takes; the pane then shows the same web view, with everything on the page as it was.
    func adoptLittlePage(_ controller: WebTabController, fallbackURL: URL) {
        let spaceID = controller.spaceID
        guard space(spaceID) != nil else { return }
        let url = controller.failedAddress ?? controller.webView.url ?? fallbackURL
        let tab = BrowserTab(id: controller.tabID, kind: .web(url: url), title: controller.pageTitle)
        mutateSpace(spaceID) { $0.append(tab) }
        controller.joinSpace()
        showTab(tab.id, in: spaceID)
    }

    /// The page the menu's page commands (Find, Reload, Back, Zoom, Print, …) act on: the little
    /// window's when one has the keyboard, otherwise the selected tab's (nil while the welcome
    /// flow hides it).
    var frontController: WebTabController? {
        if let front = little.frontWindow { return front.controller }
        if let front = privateWindows.frontWindow { return front.controller }
        // The welcome flow or the overview covers the page: page commands have nothing to act on.
        guard !welcomeCoversWindow, !showsOverview(in: frontWindowID) else { return nil }
        return selectedTab.flatMap { web.existingController($0.id) }
    }

    /// Opens a URL in a background tab right after `sourceTabID` (Cmd+click on a link).
    func openInBackgroundTab(_ url: URL, spaceID: UUID, after sourceTabID: UUID) {
        var tab = BrowserTab.web(url)
        // A link from a topic's page stays in that topic, in its source's folder (also a subfolder
        // of the topic's); classic folders keep the Tabs section.
        tab.folderID = space(spaceID).flatMap { linkFolder(from: sourceTabID, in: $0) }
        // There it is a one-off page: dropped when the owner leaves the topic unless kept.
        tab.isOneOff = tab.folderID != nil
        mutateSpace(spaceID) { $0.insert(tab, after: sourceTabID) }
    }

    /// Loads a URL in the selected web tab, or in a new tab if no web tab is selected. A selected
    /// home becomes that page itself (`homeNavigate`), so no home is left behind.
    func navigateSelectedTab(to url: URL) {
        if let home = selectedSpace?.selectedTab, home.isHome {
            homeNavigate(home.id, to: url)
            return
        }
        guard let space = selectedSpace, let tab = space.selectedTab, case .web = tab.kind else {
            openInNewTab(url, intoShownTopic: true)
            return
        }
        web.controller(for: tab, in: space).load(url)
    }

    // MARK: - Terminals and projects (the rules are in Core: Project.swift)

    /// New Terminal (⌥⌘T, the sidebar button, the palette). The terminal lands in the selected
    /// tab's folder. It starts in that folder's project; without one, in a Space that has
    /// projects, the picker asks first.
    func openTerminal() {
        newTerminal(inFolder: folderForNewTerminal, alwaysAsk: false)
    }

    /// Where New Terminal (and New Terminal in…, a launcher) puts its tab: the shown topic's folder
    /// while the front window shows the topic view (focus or classic), also when the topic has no
    /// tab yet, so it is one of the topic's items and goes on its stage; else the selected tab's
    /// folder, as before.
    var folderForNewTerminal: UUID? {
        guard let spaceID = selectedSpaceID else { return nil }
        return frontTopicFolder(for: spaceID) ?? selectedSpace?.folderForNewTerminal
    }

    /// A launcher button (sidebar bottom row, palette): New Terminal by exactly the same rules,
    /// with the launcher's command typed into the new shell.
    func openTerminal(launcher: Launcher) {
        newTerminal(inFolder: folderForNewTerminal, alwaysAsk: false, launcher: launcher)
    }

    /// A terminal tab for a plugin with `openTerminals`: a new tab in the Space in front, in the
    /// Space's own folder, with `line` typed into its first shell exactly as a launcher's command
    /// is (once, never after a restart). `PluginManager` built the line from the plugin's pinned
    /// program and checked arguments. No project picker: nobody is there to answer it.
    ///
    /// The tab is **not selected**: it appears in the sidebar and starts running, and the owner
    /// goes to it when they choose. A plugin decides when it opens, so if it took the page and
    /// the keyboard, whatever the owner was typing (a password, a line for another terminal) would
    /// land in it. For the same reason it does not become the terminal an artifact's `prompt()`
    /// pastes into. Returns the tab's id, or nil when there is nowhere to open it (no Space, or
    /// the welcome flow covers the window).
    func openTerminal(typing line: String) -> UUID? {
        guard let space = selectedSpace, !welcomeCoversWindow, !line.isEmpty else { return nil }
        var tabID: UUID?
        mutateSpace(space.id) {
            tabID = $0.addTerminal(directory: space.workingDirectory, projectID: nil, inFolder: nil, select: false)
        }
        guard let tabID, let tab = self.space(space.id)?.tab(tabID) else { return nil }
        pendingCommands[tabID] = line
        // Not on screen, so nothing would start its shell: start it now. (Tests hand in fake
        // terminals and must never start a shell: see `loadTab`.)
        if terminalHandleOverride == nil, let current = self.space(space.id) {
            _ = terminals.session(for: tab, in: current)
        }
        return tabID
    }

    /// `topic_start_terminal`: a terminal tab in the topic's folder `folderID` of `spaceID`, in
    /// `projectID`'s folder (nil: the Space's own), **not selected** (as `openTerminal(typing:)`:
    /// the agent picks the moment, and a tab that took the page and the keyboard would take what
    /// the owner was typing), with `command` typed once into its first shell (`pendingCommands`)
    /// and the Space's Claude account in its environment (`topicTerminalEnvironment`). Returns
    /// the tab's id; nil when the Space or folder is gone or the account folder can't be used.
    func openTopicTerminal(spaceID: UUID, folderID: UUID, projectID: UUID?, command: String) -> UUID? {
        guard let space = space(spaceID), space.folder(folderID) != nil, !command.isEmpty,
              let environment = topicTerminalEnvironment(space) else { return nil }
        let directory = space.project(projectID)?.path ?? space.workingDirectory
        var tabID: UUID?
        mutateSpace(spaceID) {
            tabID = $0.addTerminal(directory: directory, projectID: projectID, inFolder: folderID, select: false)
        }
        guard let tabID, let tab = self.space(spaceID)?.tab(tabID) else { return nil }
        // Both before the session is made: it takes them when it starts its shell.
        pendingCommands[tabID] = command
        terminalEnvironments[tabID] = environment
        // Not on screen, so nothing would start its shell: start it now. (Tests hand in fake
        // terminals and must never start a shell: see `loadTab`.)
        if terminalHandleOverride == nil, let current = self.space(spaceID) {
            _ = terminals.session(for: tab, in: current)
        }
        return tabID
    }

    /// The environment of a topic's terminal in `space`: `CLAUDE_CONFIG_DIR` set to the Space's
    /// Claude account folder (`~` expanded), or removed for the default account. Nil when the
    /// folder can't be used (not absolute after expanding): then no terminal is started rather
    /// than one on the default account (`ProgramTopicContext.configDirectory`, as for the agent).
    func topicTerminalEnvironment(_ space: Space) -> [String: String?]? {
        let context = ProgramTopicContext(spaceID: space.id, configFolder: space.claudeConfigFolder, workingDirectory: nil)
        guard let directory = context.configDirectory(home: NSHomeDirectory()) else { return nil }
        return ["CLAUDE_CONFIG_DIR": directory]
    }

    /// The launchers as they are used (Settings holds them as typed: `Launcher.clean`).
    var launchers: [Launcher] { Launcher.clean(settings.launchers) }

    /// Terminals with a coding agent in front, Spaces in order (`RunningAgents`). Only sessions that
    /// already exist are asked (`terminalHandle`), so this never starts a shell. The board is not
    /// observed itself, so `boardRevision` is read first: the rail redraws when a state changes.
    var runningAgents: [RunningAgents.Row] {
        _ = inbox.boardRevision
        return RunningAgents.rows(
            spaces: spaces,
            names: RunningAgents.agentNames(launcherCommands: launchers.map(\.command)),
            program: { self.terminalHandle($0)?.foregroundProgram },
            state: { self.inbox.board.row($0)?.state })
    }

    /// The numbers on the Space rail's circles.
    var runningAgentCounts: [UUID: RunningAgents.SpaceCount] { RunningAgents.counts(runningAgents) }

    /// The command a launcher wants typed into a tab's first shell. Taken (and forgotten) by the
    /// terminal session when it starts that shell, so it is typed once: never after a restart of
    /// the app or the shell, and never when a herdr-core tab finds its shell again. In memory only.
    func takePendingCommand(_ tabID: UUID) -> String? {
        pendingCommands.removeValue(forKey: tabID)
    }

    /// "New Terminal" in a folder header's menu: the same, in that folder.
    func openTerminal(inFolder folderID: UUID) {
        newTerminal(inFolder: folderID, alwaysAsk: false)
    }

    /// "New Terminal in…" (⇧⌥⌘T): always shows the picker (when the Space has projects), for the
    /// occasional terminal in another project. It never changes the folder's project.
    func openTerminalChoosingProject() {
        newTerminal(inFolder: folderForNewTerminal, alwaysAsk: true)
    }

    private func newTerminal(inFolder folderID: UUID?, alwaysAsk: Bool, launcher: Launcher? = nil) {
        guard let space = selectedSpace else { return }
        closeWelcome()
        // Inside an open topic's folder that has no project, the topic's project: the Space's first
        // (where its agent works), instead of the picker.
        let inTopic = folderID.map { id in
            space.topicsEnabled && topicFolderIDs(in: space).contains { space.isFolder(id, inside: $0) }
        } ?? false
        switch space.terminalStart(inFolder: folderID, alwaysAsk: alwaysAsk, fallback: inTopic ? space.projects.first : nil) {
        case .start(let directory, let projectID):
            var tabID: UUID?
            mutateSpace(space.id) {
                tabID = $0.addTerminal(directory: directory, projectID: projectID, inFolder: folderID, select: true)
            }
            setPendingCommand(launcher, for: tabID)
            loadSelectedTab()
        case .ask:
            // The picker is a mode of the command palette. A plain New Terminal inside a folder
            // that has no project yet also gives the folder the chosen project.
            // The picker carries the launcher along, so the choice starts it and not a plain terminal.
            showPalette(.newTerminalIn(folderID: folderID, adoptForFolder: !alwaysAsk && folderID != nil,
                                       launcherID: launcher?.id))
        }
    }

    /// The picker's choice: a project of the Space, or nil for the Space's own folder.
    /// `launcherID`: the launcher that asked (a launcher removed in the meantime starts a plain terminal).
    func startTerminal(choice projectID: UUID?, inFolder folderID: UUID?, adoptForFolder: Bool, launcherID: UUID? = nil) {
        guard let space = selectedSpace else { return }
        closeWelcome()
        let directory = space.project(projectID)?.path ?? space.workingDirectory
        var tabID: UUID?
        mutateSpace(space.id) {
            $0.recordPickerChoice(projectID, adoptForFolder: adoptForFolder ? folderID : nil)
            tabID = $0.addTerminal(directory: directory, projectID: projectID, inFolder: folderID, select: true)
        }
        setPendingCommand(launchers.first { $0.id == launcherID }, for: tabID)
        loadSelectedTab()
    }

    /// Internal (not private) so a test can check "typed once" without starting a shell.
    func setPendingCommand(_ launcher: Launcher?, for tabID: UUID?) {
        guard let tabID, let command = launcher.map({ Launcher.cleanCommand($0.command) }), !command.isEmpty else { return }
        pendingCommands[tabID] = command
    }

    /// The folder header's Project menu (nil = None).
    func setFolderProject(_ folderID: UUID, _ projectID: UUID?) {
        guard let spaceID = selectedSpaceID else { return }
        mutateSpace(spaceID) { $0.setFolderProject(folderID, projectID) }
    }

    /// Edit Space's project list. Folders and terminals of a removed project lose it.
    func setProjects(_ projects: [Project], spaceID: UUID) {
        guard space(spaceID)?.projects != projects else { return }
        mutateSpace(spaceID) { $0.setProjects(projects) }
    }

    /// Closes a tab. When a terminal is running a program (an agent, an editor, a server),
    /// asks first, so Cmd+W can't kill it by accident.
    /// `byAgent`: an agent's call closes it (`work.close`); the neighbour that takes its place in
    /// the front window is then the agent's selection (`selectTabForAgent`), not the owner's.
    func closeTab(_ tabID: UUID, in spaceID: UUID? = nil, confirmIfBusy: Bool = true, byAgent: Bool = false) {
        guard let spaceID = spaceID ?? selectedSpaceID else { return }
        // Ruling 3: a favorite is never closed (not by ⌘W, a page's window.close(), an agent or an
        // extension); "Remove from Favorites" first.
        if space(spaceID)?.tab(tabID)?.isFavorite == true { return }
        terminalLog.notice("closeTab \(tabID, privacy: .public): confirmIfBusy=\(confirmIfBusy) program=\(self.terminals.existingSession(tabID)?.foregroundProgram ?? "<none>", privacy: .public)")
        // Also with the shell at its prompt when herdr terminals hang under the tab (a dev server
        // started with `hc run --bg`, a Bot's workers): most of them end with it.
        if confirmIfBusy, let warning = herdr.children(of: tabID).closeWarning(
            program: terminals.existingSession(tabID)?.foregroundProgram) {
            guard askToCloseTerminals("Close this terminal?", warning) else { return }
        }
        // In a topic, the next pill takes the stage when this one was on it (the owner's close only).
        if !byAgent { stepStageAside(closing: tabID, spaceID: spaceID) }
        shownChild[tabID] = nil
        web.removeControllers(for: [tabID])
        terminals.removeSessions(for: [tabID])
        terminalEnvironments[tabID] = nil
        notes.removeHosts(for: [tabID])
        inbox.tabClosed(tabID)
        // The neighbour picked for the front window must not be a tab another window shows.
        let selectedBefore = space(spaceID)?.selectedTabID
        withoutTakingTabs { mutateSpace(spaceID) { $0.closeTab(tabID) } }
        // In classic without the topic view, the neighbour may be a topic's item the tab list
        // doesn't show: the nearest listed tab instead. Before the agent's mark below, so the tab
        // that ends up selected is the one marked (R-24).
        keepClassicSelectionOffTopics(spaceID: spaceID)
        if byAgent, spaceID == selectedSpaceID, let now = space(spaceID)?.selectedTabID, now != selectedBefore {
            agentSelectedTabID = now
        }
        missingArtifactTabs.remove(tabID)
        herdr.updateRunning() // the last terminal tab may be gone: nothing left to listen for
        // In the topic view the neighbour picked above may be outside the topic: back to its stage.
        if spaceID == selectedSpaceID { repinFrontStage(byAgent: byAgent) }
        if spaceID == selectedSpaceID { loadSelectedTab() }
    }

    func closeSelectedTab() {
        guard let id = selectedTab?.id else { return }
        // ⌘W while the pane shows a child terminal goes back to the tab's own terminal: there is
        // nothing of the child to close, and the tab must not close by surprise.
        if shownChild[id] != nil {
            showOwnTerminal(id)
        } else {
            closeTab(id)
        }
    }

    /// Pins or unpins a tab, as the last row of its new section. A tab of a split takes its
    /// whole split along (the split's tabs stay in one section).
    func togglePin(_ tabID: UUID) {
        guard let spaceID = selectedSpaceID, let space = space(spaceID), let tab = space.tab(tabID) else { return }
        let hidden = classicHiddenFolderIDs(in: space)
        // `.max`: the section's end, after its folders (Pinned's included).
        mutateSpace(spaceID) { $0.moveTab(tabID, to: tab.isPinned && tab.folderID == nil ? .open : .pinned, atRow: .max, hiding: hidden) }
    }

    /// Moves a tab to the end of a section (the context menu's Move to Folder). A tab of a split
    /// takes its whole split along.
    func moveTab(_ tabID: UUID, to section: SidebarSection) {
        moveTab(tabID, to: section, atRow: .max)
    }

    /// A tab dropped between two rows of a section (possibly coming from another section). A tab
    /// of a split (a pane header's drag) stands for its split: the whole split moves. In Pinned and
    /// Tabs `row` counts the entries the classic list draws (topics' folders left out).
    func moveTab(_ tabID: UUID, to section: SidebarSection, atRow row: Int) {
        guard let spaceID = selectedSpaceID, let space = space(spaceID) else { return }
        let hidden = classicHiddenFolderIDs(in: space)
        mutateSpace(spaceID) { $0.moveTab(tabID, to: section, atRow: row, hiding: hidden) }
        // Classic: the selected tab moved into a topic's folder is now that topic's item, which
        // the tab list doesn't show: the window shows the topic with it on the stage.
        followClassicTopics()
    }

    /// A split's row dropped between two rows of a section: all its tabs go there.
    func moveSplit(_ groupID: UUID, to section: SidebarSection, atRow row: Int) {
        guard let spaceID = selectedSpaceID, let space = space(spaceID) else { return }
        let hidden = classicHiddenFolderIDs(in: space)
        mutateSpace(spaceID) { $0.moveSplit(groupID, to: section, atRow: row, hiding: hidden) }
        followClassicTopics()
    }

    /// Whatever a sidebar drop carried: a tab, a split's row or a folder's header.
    func moveDropped(_ dragged: TabDragPayload, to section: SidebarSection, atRow row: Int) {
        switch dragged {
        case .tab(let id): moveTab(id, to: section, atRow: row)
        case .split(let groupID): moveSplit(groupID, to: section, atRow: row)
        case .favorite: break // only the favorites grid reorders favorites (a later task)
        case .folder(let id): moveFolder(id, to: section, atRow: row)
        }
    }

    // MARK: - Folders

    @discardableResult
    func createFolder(named name: String, inside parentID: UUID? = nil) -> Folder? {
        guard let spaceID = selectedSpaceID else { return nil }
        let folder = Folder(name: name, parentID: parentID)
        mutateSpace(spaceID) { space in
            space.folders.append(folder)
            // Open the folder it went into, so the new one is on screen.
            if let index = space.folders.firstIndex(where: { $0.id == parentID }) {
                space.folders[index].isExpanded = true
            }
        }
        return folder
    }

    /// Puts a folder inside another one, as the last folder there, or (nil) at the end of Tabs.
    /// The same checks as a drop (`moveFolder(_:to:atRow:)`).
    func moveFolder(_ folderID: UUID, into parentID: UUID?) {
        moveFolder(folderID, to: parentID.map { .folder($0) } ?? .open, atRow: .max)
    }

    /// A folder dropped between rows of Pinned or Tabs (`row` counts the entries the classic list
    /// draws), between rows of a folder, or on a folder's header (`.max`: inside it, last), or the
    /// menu's Move Folder to. Refused, with nothing changed, unless `TopicRules.folderMoveAllowed`:
    /// never into itself or a folder inside it, never into, out of or with a topic's folder.
    func moveFolder(_ folderID: UUID, to section: SidebarSection, atRow row: Int) {
        guard let spaceID = selectedSpaceID, let space = space(spaceID),
              mayMoveFolder(folderID, to: section, in: space)
        else { return }
        let hidden = classicHiddenFolderIDs(in: space)
        mutateSpace(spaceID) { $0.moveFolder(folderID, to: section, atRow: row, hiding: hidden) }
        followClassicTopics()
    }

    func renameFolder(_ folderID: UUID, to name: String) {
        guard let spaceID = selectedSpaceID else { return }
        mutateSpace(spaceID) { space in
            if let index = space.folders.firstIndex(where: { $0.id == folderID }) {
                space.folders[index].name = name
            }
        }
    }

    /// Gives a tab the owner's name; an empty `name` restores the page's own title. Page loads write
    /// `title` only, so the name stays.
    func renameTab(_ tabID: UUID, in spaceID: UUID, to name: String) {
        mutateSpace(spaceID) { $0.updateTab(tabID) { $0.rename(to: name) } }
    }

    /// The tab menu's "Rename…": asks for a name, the tab's shown title to start with. Empty = back
    /// to the page's title.
    func promptRenameTab(_ tabID: UUID, in spaceID: UUID) {
        guard let tab = space(spaceID)?.tab(tabID) else { return }
        let alert = NSAlert()
        alert.messageText = "Rename Tab"
        alert.informativeText = "Leave it empty to use the page's own title again."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = tab.customTitle ?? tab.displayTitle
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        renameTab(tabID, in: spaceID, to: field.stringValue)
    }

    /// A click on a folder's row in the sidebar: folds it, or unfolds it.
    func toggleFolder(_ folderID: UUID) {
        guard let folder = selectedSpace?.folders.first(where: { $0.id == folderID }) else { return }
        setFolderExpanded(folderID, !folder.isExpanded)
    }

    func setFolderExpanded(_ folderID: UUID, _ expanded: Bool) {
        guard let spaceID = selectedSpaceID else { return }
        mutateSpace(spaceID) { space in
            if let index = space.folders.firstIndex(where: { $0.id == folderID }) {
                space.folders[index].isExpanded = expanded
            }
        }
    }

    func deleteFolder(_ folderID: UUID) {
        guard let spaceID = selectedSpaceID else { return }
        mutateSpace(spaceID) { $0.deleteFolder(folderID) }
    }

    /// Asks for a folder name, creates the folder, and optionally moves a tab into it.
    /// `parentID` makes it a folder inside that folder.
    func promptNewFolder(moving tabID: UUID? = nil, inside parentID: UUID? = nil) {
        nameRequest = NameRequest(title: "New Folder", initialValue: "") { [weak self] name in
            guard let self, let folder = self.createFolder(named: name, inside: parentID) else { return }
            if let tabID { self.moveTab(tabID, to: .folder(folder.id)) }
        }
    }

    // MARK: - Palette

    /// `intoFolder`: the topic strip's "+": what the palette makes (a page, a terminal, a note)
    /// lands in that folder and goes on the topic's stage (`intoTopicFolder`).
    func showPalette(_ mode: PaletteMode, intoFolder folderID: UUID? = nil) {
        closeWelcome()
        refreshPaletteNotes()
        homeAwaitingPicker = nil // a new palette is no home's picker (until `replacingHome` says so)
        paletteTargetFolder = folderID
        palette = mode
    }

    /// The palette closed without a choice (Esc, a click outside it): a home that waited for the
    /// picker stays as it was.
    func closePalette() {
        palette = nil
        homeAwaitingPicker = nil
        paletteTargetFolder = nil
    }

    /// The selected tab's full address, for web tabs only: what the address row's copy button and
    /// "Copy Link" (⇧⌘C) copy, and what the palette starts with after a click on the address.
    var selectedAddress: String? {
        selectedTab?.url?.absoluteString
    }

    /// Puts the selected web tab's address on the pasteboard; false when there is none.
    /// Tests pass a private named pasteboard, never the user's.
    @discardableResult
    func copySelectedAddress(to pasteboard: NSPasteboard = .general) -> Bool {
        guard let address = selectedAddress else { return false }
        CopyText.copy(address, to: pasteboard)
        return true
    }

    // MARK: - A plugin's page: right-hand panel or tab (the rules are in Core: PluginSurface.swift)

    /// The plugin whose page the right-hand panel shows now; nil when the panel is closed, while
    /// the welcome flow covers the window, and while that plugin's page is a tab (one page, one place).
    var shownPanelPlugin: String? {
        // A plugin with `topics` is a panel only while approved with `today` (a setting saved
        // before it asked for topics, or after `today` was taken away, shows nothing).
        guard !welcomeCoversWindow, let id = settings.pluginPanel, plugins.hasOwnPage(id) else { return nil }
        if case .tab = PluginSurface.place(of: id, panel: id, spaces: spaces) { return nil }
        return id
    }

    /// The plugin the toggle (⌃⌘J) opens: the one shown last, while it still has a panel, else the
    /// first panel plugin. Nil when no installed plugin has a panel.
    var pluginPanelTarget: String? {
        let ids = plugins.panelPlugins().map(\.id)
        if let last = lastPanelPlugin, ids.contains(last) { return last }
        return ids.first
    }

    /// The plugins shipped inside the app (`BundledPlugins.inApp`; empty for a bare debug binary).
    /// A `var` so tests can give a list of their own.
    @ObservationIgnored var bundledPlugins: [BundledPlugin] = BundledPlugins.inApp

    /// With no installed plugin that has a panel: the page title of one shipped with the app
    /// ("Assistant"). The toggle then says "Show Assistant" and opens Settings → Plugins, where it
    /// can be added (someone who updated never saw the welcome flow's step 4). nil otherwise.
    var bundledPanelOffer: String? {
        pluginPanelTarget == nil ? BundledPlugins.offeredPanelTitle(bundledPlugins) : nil
    }

    /// View → "Hide <Title>" while the panel is open, else "Show <Title>" for the plugin the toggle
    /// opens, or for the shipped one it offers; "Show Plugin Panel" (off) when there is neither.
    var pluginPanelCommandTitle: String {
        if let shown = shownPanelPlugin { return "Hide \(pluginTitle(shown))" }
        if let target = pluginPanelTarget { return "Show \(pluginTitle(target))" }
        if let offer = bundledPanelOffer { return "Show \(offer)" }
        return "Show Plugin Panel"
    }

    /// Whether View → Show/Hide (⌃⌘J) can do anything now.
    var pluginPanelCommandEnabled: Bool {
        !welcomeCoversWindow && (shownPanelPlugin != nil || pluginPanelTarget != nil || bundledPanelOffer != nil)
    }

    /// The sidebar's panel button: there when the menu item has something to do (an installed panel
    /// plugin, or the shipped one it offers), whatever the welcome flow does (the sidebar is covered then).
    var pluginPanelButtonVisible: Bool {
        shownPanelPlugin != nil || pluginPanelTarget != nil || bundledPanelOffer != nil
    }

    /// Lit while the panel shows a plugin's page.
    var pluginPanelButtonLit: Bool { shownPanelPlugin != nil }

    /// The button's tooltip: the menu item's current title and its shortcut.
    var pluginPanelButtonHelp: String { "\(pluginPanelCommandTitle) (⌃⌘J)" }

    /// The name of a plugin's page: the manifest's panel title, else `fallback` (a tab's stored
    /// title), else the id.
    func pluginTitle(_ id: String, fallback: String = "") -> String {
        plugins.panelTitle(id) ?? (fallback.isEmpty ? id : fallback)
    }

    /// View → Show / Hide (⌃⌘J) and the palette. Closed: opens the panel for `pluginPanelTarget`, or
    /// selects its tab when its page is a tab. Open: closes it. With no panel plugin installed but
    /// one shipped with the app (`bundledPanelOffer`): opens Settings → Plugins, where it is offered.
    /// Nothing while the welcome flow covers the window.
    func togglePluginPanel() {
        guard !welcomeCoversWindow else { return }
        // Open in another window: ⌃⌘J brings it here rather than closing it out of sight.
        if let shown = shownPanelPlugin, !panelIsIn(frontWindowID) {
            showPluginPanel(shown)
        } else if shownPanelPlugin != nil {
            closePluginPanel()
        } else if let id = pluginPanelTarget {
            showPluginPanel(id)
        } else if bundledPanelOffer != nil {
            showPluginSettings()
        }
    }

    /// Shows the plugin's page in the panel; when its page is a tab, selects that tab instead
    /// (through `showTab`, which also leaves the welcome flow and switches Space).
    func showPluginPanel(_ id: String) {
        guard plugins.hasOwnPage(id) else { return }   // a `topics` plugin without `today`: its page is in topics only
        lastPanelPlugin = id
        if case .tab(let spaceID, let tabID) = PluginSurface.place(of: id, panel: settings.pluginPanel, spaces: spaces) {
            showTab(tabID, in: spaceID)
            return
        }
        // One page view, one place: the panel moves to the window the owner is in.
        panelWindowID = frontWindowID
        updateSettings { $0.pluginPanel = id }
    }

    func closePluginPanel() {
        updateSettings { $0.pluginPanel = nil }
    }

    /// "Open as Tab": the page moves into a new tab of the selected Space. Any other tab of the
    /// plugin, in any Space, goes first, so there is never more than one.
    func openPluginPageAsTab(_ id: String) {
        guard let spaceID = selectedSpaceID, plugins.hasOwnPage(id) else { return }
        closeWelcome()
        lastPanelPlugin = id
        removePluginTabs(id)
        // The manifest's title, or the id while the plugin hasn't been read yet (`loadTab` corrects it).
        let tab = BrowserTab.plugin(pluginID: id, title: pluginTitle(id))
        mutateSpace(spaceID) {
            $0.append(tab)
            $0.selectedTabID = tab.id
        }
        if settings.pluginPanel == id { closePluginPanel() }
        loadSelectedTab()
    }

    /// "Move to Side Panel": the plugin's tab goes and the panel opens with its page.
    func movePluginPageToPanel(_ id: String) {
        guard plugins.hasOwnPage(id) else { return }
        closeWelcome()
        lastPanelPlugin = id
        removePluginTabs(id)
        updateSettings { $0.pluginPanel = id }
    }

    // MARK: - The home's Ask row

    /// The plugin the home's "Ask <Title>" row would hand text to: the one ⌃⌘J opens when it has
    /// `ask`, else the first approved plugin with `ask`; nil means no Ask row.
    var askTarget: String? {
        plugins.askTarget(toggle: pluginPanelTarget)
    }

    /// "Ask <Title>": hands `text` to `askTarget`'s background, with the selected Space named only
    /// where it is switched on for that plugin, then shows its panel (its page leaves a tab for the
    /// panel, as Move to Side Panel does). The selected tab (the home) stays selected. False, with
    /// nothing sent and the panel untouched, when there is no target, it isn't running, or the text
    /// is blank or longer than `AskRules.maxLength`. The text is never logged.
    @discardableResult
    func askAssistant(_ text: String) -> Bool {
        guard !welcomeCoversWindow, let space = selectedSpace, let id = askTarget,
              plugins.sendAsk(text, to: id, space: space) else { return false }
        movePluginPageToPanel(id)
        return true
    }

    /// Closing a plugin's tab only hides its page: the page and the plugin's background go on.
    private func removePluginTabs(_ id: String) {
        for space in spaces {
            for tabID in PluginSurface.tabsToRemove(for: id, in: space) {
                closeTab(tabID, in: space.id, confirmIfBusy: false)
            }
        }
    }

    // MARK: - Callbacks from web views

    /// Called by WebTabController when the page title or URL changes.
    /// `title`: nil keeps the stored one; "" clears it (the page changed and came without one).
    func webTabDidChange(tabID: UUID, spaceID: UUID, title: String?, url: URL?) {
        let host = artifacts.host(spaceID)
        // The front tab's title or address may be what changed: only a pane on screen can be.
        defer {
            if spaceID == selectedSpaceID, selectedSpace?.visibleTabIDs.contains(tabID) == true { plugins.frontDidChange() }
        }
        mutateSpace(spaceID) { space in
            space.updateTab(tabID) { tab in
                if let title { tab.title = title }
                guard let url else { return }
                if tab.isArtifact {
                    // Stays an artifact tab; follow links between artifact pages. If the page
                    // navigates elsewhere, the tab still reopens its artifact next time.
                    if let path = host?.artifactPath(for: url) { tab.kind = .artifact(path: path) }
                } else {
                    tab.kind = .web(url: url)
                }
            }
        }
        if url != nil, space(spaceID)?.tab(tabID)?.isArtifact == true { refreshMissingArtifacts(spaceID: spaceID) }
        extensions.tabChanged(tabID, spaceID: spaceID)
    }

    /// Called by TerminalSession about once a second; only writes when something changed.
    func terminalDidChange(tabID: UUID, spaceID: UUID, title: String, workingDirectory: String?) {
        guard let tab = space(spaceID)?.tab(tabID) else { return }
        let directory = workingDirectory ?? tab.workingDirectory ?? "~"
        guard tab.title != title || tab.workingDirectory != directory else { return }
        mutateSpace(spaceID) { space in
            space.updateTab(tabID) { tab in
                tab.title = title
                tab.kind = .terminal(workingDirectory: directory)
            }
        }
    }

    /// Starts a new shell in a terminal tab whose previous shell has exited.
    func restartTerminal(_ tabID: UUID, in spaceID: UUID) {
        guard let space = space(spaceID), let tab = space.tab(tabID) else { return }
        terminals.restart(tab, in: space)
    }

    /// Asked by the app delegate before quitting. Returns false if the user cancels.
    func confirmQuit() -> Bool {
        let busy = terminals.busySessions.compactMap(\.foregroundProgram)
        terminalLog.notice("confirmQuit: busy programs = \(busy, privacy: .public)")
        guard !busy.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = "Quit Singularity?"
        alert.informativeText = "These programs are still running in terminal tabs and will be stopped: "
            + busy.sorted().joined(separator: ", ") + "."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Called when a page finishes loading: records it in the Space's history.
    func recordVisit(spaceID: UUID, url: URL, title: String) {
        guard let space = space(spaceID), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        // Artifact URLs contain this launch's port, so they'd be dead links in history.
        if artifacts.host(spaceID)?.artifactPath(for: url) != nil { return }
        let entry = HistoryEntry(url: url, title: title)
        do {
            try HistoryStore(file: paths.historyFile(space.slug)).append(entry)
        } catch {
            NSLog("Singularity: could not write history: \(error)")
        }
        if var cached = historyCache[spaceID] {
            cached.removeAll { $0.url == url }
            cached.insert(entry, at: 0)
            historyCache[spaceID] = cached
        }
    }

    /// A page called `window.open` or followed a `target=_blank` link. WebKit requires us to
    /// return a new web view built from the configuration it hands us (that keeps the
    /// `window.opener` link working, which OAuth pop-ups rely on). We show it as a new tab.
    ///
    /// A pop-up an agent's action caused (a click or key press is running on the source tab) opens in the
    /// background, marked as the agent's, like `agentOpenTab`: the owner's view doesn't jump. Its
    /// first load goes through the same navigation check as the agent's action.
    func openPopup(from sourceTabID: UUID, spaceID: UUID, configuration: WKWebViewConfiguration, url: URL?) -> WKWebView {
        let fromAgent = (web.existingController(sourceTabID)?.agentActions ?? 0) > 0
        var tab = BrowserTab.web(url ?? URL(string: "about:blank")!)
        tab.openedByAgent = fromAgent
        // In a Space with Topics on, an agent's pop-up stays in the folder its page is in: a topic's
        // agent may use only its topic's tabs (`TopicScope`), so one landing among the classic tabs
        // would be out of its reach. This holds for every agent's pop-up there (outside agents and
        // the Assistant too). Spaces with Topics off keep classic's place (the Tabs section).
        if fromAgent, let space = space(spaceID), space.topicsEnabled, let source = space.tab(sourceTabID) {
            tab.folderID = space.folderShowing(source)
        } else if let space = space(spaceID) {
            // The owner's pop-up from a topic's page (also one in a subfolder of it) stays in that
            // topic, in its source's folder: the window shows it on the topic's stage. Classic
            // folders keep classic's place.
            tab.folderID = linkFolder(from: sourceTabID, in: space)
            // A one-off page there: dropped when the owner leaves the topic unless kept.
            tab.isOneOff = tab.folderID != nil
        }
        mutateSpace(spaceID) {
            $0.insert(tab, after: sourceTabID)
            if !fromAgent { $0.selectedTabID = tab.id }
        }
        let controller = web.adoptPopup(tabID: tab.id, spaceID: spaceID, configuration: configuration)
        if fromAgent, let check = web.existingController(sourceTabID)?.agentNavigationGuard {
            controller.guardFirstLoad(with: check)
        }
        // The owner's pop-up is selected without `loadSelectedTab` (its web view is WebKit's): in
        // the topic view it goes on the stage like any other selection.
        if !fromAgent, spaceID == selectedSpaceID { followSelectionOntoStage() }
        return controller.webView
    }

    // MARK: - Internals

    /// Makes sure the selected tab of the selected Space is live (a web view or a running shell),
    /// and that the Space's artifact server runs. All of these start lazily, so restored tabs and
    /// Spaces cost nothing until first shown.
    func loadSelectedTab() {
        // Other windows' tabs are on screen too (and after a launch nothing has loaded them).
        loadBackgroundWindows()
        guard let space = selectedSpace else { return }
        if artifacts.host(space.id) == nil {
            Task { _ = await ensureArtifactHost(space) }
        }
        // In a split, every pane is on screen, so every pane's tab must be live.
        for tabID in space.visibleTabIDs {
            if let tab = space.tab(tabID) { loadTab(tab, in: space) }
        }
        if let selected = space.selectedTab, selected.isTerminal {
            activeTerminalBySpace[space.id] = selected.id
        }
        // Every path that changes the selected tab or Space ends here (select, new tab, close,
        // split, drop, delete Space), so this is the one place that notes the last focused
        // non-plugin pane of a split and tells plugins what is in front. Repeats cost nothing:
        // the manager only sends a changed answer.
        if let selected = space.selectedTab, !selected.isPlugin, let group = space.splitGroup(containing: selected.id) {
            lastOtherPaneByGroup[group.id] = selected.id
        }
        noteHomeOnScreen(space)
        noteThreadTab()
        feedThreadLeaves()
        plugins.frontDidChange()
        extensions.selectionChanged(in: space.id)        // In topic mode the newly selected tab goes on the stage (or the window follows it).
        followSelectionOntoStage()
    }

    func loadTab(_ tab: BrowserTab, in space: Space) {
        switch tab.kind {
        case .web:
            _ = web.controller(for: tab, in: space)
        case .terminal:
            // Tests hand in fake terminals (`terminalHandleOverride`) and must never start the
            // owner's login shell, so with fakes in place a terminal tab on screen starts nothing.
            if terminalHandleOverride == nil {
                _ = terminals.session(for: tab, in: space)
            } else {
                terminalLoadedForTest?(tab.id)
            }
        case .plugin(let pluginID):
            // Nothing to start: the page belongs to the plugin (`PluginManager.pageHost`), shown by
            // `PluginPageArea`. Only keep the tab's stored title in step with the manifest.
            if let title = plugins.panelTitle(pluginID), title != tab.title {
                mutateSpace(space.id) { $0.updateTab(tab.id) { $0.title = title } }
            }
        case .note:
            // The editor is made here (it reads its file by itself). nil for a bare debug binary,
            // which has no editor beside it: `TabContentView` then says so.
            _ = notes.host(for: tab, in: space)
        case .home:
            break // nothing to load: the home is a native view
        case .artifact(let path):
            guard web.existingController(tab.id) == nil else { return }
            // The page can only load once the Space's server runs.
            Task {
                guard let host = await ensureArtifactHost(space),
                      web.existingController(tab.id) == nil,
                      let request = host.request(for: path)
                else { return }
                _ = web.artifactController(for: tab, in: space, host: host, request: request)
            }
        }
    }

    // MARK: - Split view

    /// Shows `tabID` next to `target` (and focuses it). Beeps if the split is full.
    func splitTab(_ tabID: UUID, beside target: UUID, edge: SplitEdge) {
        guard let spaceID = selectedSpaceID else { return }
        var didSplit = false
        mutateSpace(spaceID) { space in
            didSplit = space.split(tabID, beside: target, edge: edge)
            if didSplit { space.selectedTabID = tabID }
        }
        guard didSplit else {
            NSSound.beep()
            return
        }
        previousTabBySpace[spaceID] = target
        loadSelectedTab()
    }

    /// Takes a tab out of its split; the tab stays open in the sidebar. If it was the focused
    /// pane, focus moves to another pane so the rest of the split stays on screen.
    func removeFromSplit(_ tabID: UUID) {
        guard let space = selectedSpace, let group = space.splitGroup(containing: tabID) else { return }
        let neighbour = group.root.tabIDs.first { $0 != tabID }
        mutateSpace(space.id) { space in
            space.removeFromSplit(tabID)
            if space.selectedTabID == tabID, let neighbour { space.selectedTabID = neighbour }
        }
        loadSelectedTab()
    }

    /// A tab from the sidebar was dropped on a pane (or on the single visible tab).
    func handleTabDrop(_ dropped: UUID, onto paneTab: UUID, zone: PaneDropZone) {
        // Dragging tabs between windows is not a feature: a drop on another window's pane does nothing.
        guard dropped != paneTab, let space = selectedSpace, space.tab(dropped) != nil,
              windowIDShowing(paneTab) == frontWindowID else { return }
        switch zone {
        case .edge(let edge):
            splitTab(dropped, beside: paneTab, edge: edge)
        case .center:
            if space.splitGroup(containing: paneTab) != nil {
                mutateSpace(space.id) { space in
                    space.replaceInSplit(paneTab, with: dropped)
                    space.selectedTabID = dropped
                }
                loadSelectedTab()
            } else {
                selectTab(dropped)
            }
        }
    }

    /// A click landed in a pane: make it the focused (selected) tab.
    func focusPane(_ tabID: UUID) {
        // A click in another window's pane makes that window the front one first, so the click
        // selects there and never pulls the tab into the window that was in front.
        if let windowID = windowIDShowing(tabID), windowID != frontWindowID { activateWindow(windowID) }
        guard selectedSpace?.selectedTabID != tabID else {
            // A click in a favorite that is already selected counts as going there: its entry and
            // number clear (notices that came while the app was in the background made them).
            if selectedSpace?.tab(tabID)?.isFavorite == true { inbox.wentToTerminal(tabID) }
            return
        }
        selectTab(tabID)
    }

    /// ⌥⌘ + arrow: focus the neighbouring pane and give it the keyboard.
    func moveFocus(_ direction: PaneDirection) {
        guard let space = selectedSpace, let current = space.selectedTabID,
              let next = space.splitGroup(containing: current)?.root.neighbour(of: current, direction) else {
            NSSound.beep()
            return
        }
        selectTab(next)
        let view: NSView? = web.existingController(next)?.webView ?? terminals.existingSession(next)?.view
        view?.window?.makeFirstResponder(view)
    }

    /// ⌘\: split the current tab with the previously selected one; without one, ask which tab.
    func splitWithPrevious() {
        guard let space = selectedSpace, let current = space.selectedTabID else { return }
        let sameGroup = space.splitGroup(containing: current)?.root.tabIDs ?? [current]
        if let previous = previousTabBySpace[space.id], space.tab(previous) != nil, !sameGroup.contains(previous) {
            splitTab(previous, beside: current, edge: .right)
        } else {
            showSplitPalette(.right, beside: current)
        }
    }

    func showSplitPalette(_ edge: SplitEdge, beside tabID: UUID) {
        paletteTargetFolder = nil
        palette = .splitWith(edge: edge, beside: tabID)
    }

    /// Opens a URL as a new tab and shows it in a split next to `target`.
    func openInSplit(_ url: URL, edge: SplitEdge, beside target: UUID) {
        addInSplit(BrowserTab.web(url), edge: edge, beside: target)
    }

    /// Opens a new terminal and shows it in a split next to `target`.
    func openTerminalInSplit(edge: SplitEdge, beside target: UUID) {
        newInSplit(.terminal(nil), edge: edge, beside: target)
    }

    /// What right-click → Split Right / Split Down (and the split palette) can make.
    enum NewPane {
        /// A new home (the Space's start page), never the Space's existing one: pulling that in
        /// could move the split's row to the home's place or take it out of another split.
        case tab
        /// A terminal, started like any terminal opened in a split (`splitTerminalStart`: never
        /// asks for a project), with a launcher's command typed in when one is given.
        case terminal(Launcher?)
        /// A new empty note ("Untitled").
        case note
    }

    /// Makes a new tab of `kind` and shows it straight away beside `target`, focused (rather than
    /// at the end of Tabs). Beeps when the split is full or `target` isn't a tab of the front
    /// window's Space; then nothing is made (no tab, no note file).
    func newInSplit(_ kind: NewPane, edge: SplitEdge, beside target: UUID) {
        guard let space = selectedSpace, space.hasRoomInSplit(beside: target) else {
            NSSound.beep()
            return
        }
        let tab: BrowserTab
        var launcher: Launcher?
        switch kind {
        case .tab:
            tab = BrowserTab.home()
        case .terminal(let chosen):
            let start = space.splitTerminalStart(beside: target)
            var terminal = BrowserTab.terminal(workingDirectory: start.directory)
            terminal.projectID = start.projectID
            tab = terminal
            launcher = chosen
        case .note:
            tab = BrowserTab.note(path: makeNewNoteFile(in: space))
        }
        // The command must wait before the tab goes on screen: `addInSplit` loads it, which makes
        // the terminal's session, and the session takes its command right then. Set afterwards,
        // it would miss the first shell and be typed into a restarted one instead.
        setPendingCommand(launcher, for: tab.id)
        guard addInSplit(tab, edge: edge, beside: target) else {
            pendingCommands[tab.id] = nil
            return
        }
        focusNewPane(tab.id)
    }

    /// Adds `tab` to the selected Space beside `target`, in a split, selected (`Space.addInSplit`:
    /// in the split's folder, next to its other tabs). Beeps and returns false when it didn't fit.
    @discardableResult
    private func addInSplit(_ tab: BrowserTab, edge: SplitEdge, beside target: UUID) -> Bool {
        guard let spaceID = selectedSpaceID else { return false }
        closeWelcome()
        var added = false
        mutateSpace(spaceID) { added = $0.addInSplit(tab, beside: target, edge: edge) }
        guard added else {
            NSSound.beep()
            return false
        }
        previousTabBySpace[spaceID] = target
        loadSelectedTab()
        return true
    }

    /// Gives the keyboard to a pane that was just made, as ⌥⌘ + arrow does. A new pane's view
    /// takes it by itself when it is first put on screen (`HostedView.focusOnShow`; a home's search
    /// field when its pane is focused); this is for when the view was already in the window (a
    /// note's or terminal's view made earlier). Waits one turn: the pane is laid out after this.
    private func focusNewPane(_ tabID: UUID) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.selectedSpace?.selectedTabID == tabID else { return }
            let view: NSView? = self.web.existingController(tabID)?.webView
                ?? self.terminals.existingSession(tabID)?.view
                ?? self.notes.existingHost(tabID)?.webView
            view?.window?.makeFirstResponder(view)
        }
    }

    func setSplitFractions(groupID: UUID, path: [Int], fractions: [Double]) {
        guard let spaceID = selectedSpaceID else { return }
        mutateSpace(spaceID) { $0.setSplitFractions(groupID: groupID, path: path, fractions: fractions) }
    }

    // MARK: - For agents (MCP)

    /// Opens a URL in a new tab of a Space *without* selecting it, so the user's view doesn't
    /// jump around while an agent works. The web view loads in the background.
    /// - Parameter place: where the tab goes (a topic's agent: its topic's folder,
    ///   `TopicScope.placeForNewTab`); nil = the Space's Tabs section, as before.
    func agentOpenTab(url: URL, spaceID: UUID, place: (folderID: UUID, isPinned: Bool)? = nil) -> (BrowserTab, WebTabController)? {
        var tab = BrowserTab.web(url)
        tab.openedByAgent = true
        if let place {
            tab.folderID = place.folderID
            tab.isPinned = place.isPinned
        }
        mutateSpace(spaceID) { $0.append(tab) }
        guard let space = space(spaceID) else { return nil }
        return (tab, web.controller(for: tab, in: space))
    }

    func beginAgentWork(on tabID: UUID) {
        agentBusyTabs[tabID, default: 0] += 1
    }

    func endAgentWork(on tabID: UUID) {
        guard let count = agentBusyTabs[tabID] else { return }
        agentBusyTabs[tabID] = count > 1 ? count - 1 : nil
    }

    func isAgentBusy(_ tabID: UUID) -> Bool {
        agentBusyTabs[tabID] != nil
    }

    /// Appends to `<space>/agent-log.jsonl` and to the in-memory list the sidebar shows.
    func appendAgentLog(_ entry: AgentLogEntry, spaceID: UUID) {
        guard let space = space(spaceID) else { return }
        do {
            try AgentLogStore(file: paths.agentLogFile(space.slug)).append(entry)
        } catch {
            NSLog("Singularity: could not write the agent log: \(error)")
        }
        if agentLogs[spaceID] != nil {
            agentLogs[spaceID]!.append(entry)
            if agentLogs[spaceID]!.count > 200 { agentLogs[spaceID]!.removeFirst() }
        }
    }

    /// Loads a Space's recent log entries (call from onAppear, not while rendering).
    func loadAgentLog(spaceID: UUID) {
        guard agentLogs[spaceID] == nil, let space = space(spaceID) else { return }
        agentLogs[spaceID] = AgentLogStore(file: paths.agentLogFile(space.slug)).loadRecent()
    }

    func revealAgentLog() {
        guard let space = selectedSpace else { return }
        let file = paths.agentLogFile(space.slug)
        if FileManager.default.fileExists(atPath: file.path) {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        } else {
            NSWorkspace.shared.open(paths.spaceDirectory(space.slug))
        }
    }

    /// A live web view for a web or artifact tab, creating (and loading) it if the tab hasn't
    /// been shown since launch. Nil for terminal and plugin tabs.
    func liveWebController(tabID: UUID, spaceID: UUID) async -> WebTabController? {
        if let existing = web.existingController(tabID) { return existing }
        guard let space = space(spaceID), let tab = space.tab(tabID) else { return nil }
        switch tab.kind {
        case .web:
            return web.controller(for: tab, in: space)
        case .artifact(let path):
            guard let host = await ensureArtifactHost(space), let request = host.request(for: path) else { return nil }
            return web.existingController(tabID) ?? web.artifactController(for: tab, in: space, host: host, request: request)
        case .terminal, .plugin, .note, .home:
            return nil
        }
    }

    func ensureArtifactHost(_ space: Space) async -> ArtifactHost? {
        // Callers may hold an older copy of the Space; the welcome flow can change its slug (and
        // folder) in between, so take the folder from the current one.
        guard let space = self.space(space.id) else { return nil }
        let host = await artifacts.ensureStarted(space, root: paths.artifactsDirectory(space.slug))
        if let host, knownArtifactPages[space.id] == nil {
            knownArtifactPages[space.id] = Set(host.pages)
            refreshMissingArtifacts(spaceID: space.id)
        }
        return host
    }

    /// Re-checks which of the Space's artifact tabs still have their file.
    private func refreshMissingArtifacts(spaceID: UUID) {
        guard let space = space(spaceID), let root = artifacts.host(spaceID)?.root else { return }
        var missing = missingArtifactTabs.subtracting(space.tabs.map(\.id))
        for tab in space.tabs {
            if let path = tab.artifactPath, !ArtifactFiles.exists(relativePath: path, root: root) {
                missing.insert(tab.id)
            }
        }
        if missing != missingArtifactTabs { missingArtifactTabs = missing }
    }

    // MARK: - Artifacts

    /// Called by a Space's folder watcher. New HTML pages get a tab (without taking focus);
    /// changed files reload the artifact tabs that show them.
    func artifactsDidChange(spaceID: UUID, changes: [ArtifactWatcher.Change]) {
        guard let space = space(spaceID) else { return }
        var known = knownArtifactPages[spaceID] ?? []
        let root = artifacts.host(spaceID)?.root
        var reloadAll = false
        var pagesToReload = Set<String>()

        for change in changes {
            let path = change.relativePath
            // HTML pages, and a script that is "the app" (app.tsx, …) of a folder without one.
            let isPage = root.map { ArtifactFiles.isArtifactPage(path, root: $0) } ?? ArtifactFiles.isArtifactPage(path)
            switch change.kind {
            case .removed:
                known.remove(path)
                pagesToReload.insert(path) // the tab shows "file is missing" until it comes back
            case .changed where isPage:
                pagesToReload.insert(path)
                // A script that is a page is also a module other pages may import.
                if ArtifactScripts.isEntryScript(path) { reloadAll = true }
                if known.insert(path).inserted, !space.tabs.contains(where: { $0.artifactPath == path }) {
                    mutateSpace(spaceID) { $0.append(.artifact(path: path)) }
                }
            case .changed:
                reloadAll = true // a script, stylesheet or image changed; any page may use it
            }
        }
        knownArtifactPages[spaceID] = known
        homeFilesDidChange()

        for tab in space.tabs {
            guard let path = tab.artifactPath, reloadAll || pagesToReload.contains(path) else { continue }
            web.existingController(tab.id)?.reload()
        }
        refreshMissingArtifacts(spaceID: spaceID)
    }

    /// Opens an artifact page (or selects its tab if one is already open).
    func openArtifact(_ path: String) {
        guard let space = selectedSpace else { return }
        closeWelcome()
        if let existing = space.tabs.first(where: { $0.artifactPath == path }) {
            selectTab(existing.id)
            return
        }
        let tab = BrowserTab.artifact(path: path)
        mutateSpace(space.id) {
            $0.append(tab)
            $0.selectedTabID = tab.id
        }
        loadSelectedTab()
        refreshMissingArtifacts(spaceID: space.id)
    }

    func revealArtifactsFolder() {
        guard let space = selectedSpace else { return }
        let folder = paths.artifactsDirectory(space.slug)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }

    /// `singularity.prompt(text)` from an artifact page: after the user confirms, paste the text
    /// into the Space's active terminal and press Return. (Phase 5 replaces "always ask" with the
    /// Space's approval policy.)
    func sendPromptFromArtifact(_ text: String, spaceID: UUID) async -> PromptResult {
        guard let space = space(spaceID), let (tab, session) = activeTerminal(in: space) else { return .noTerminal }
        let started = Date()

        // Same policy as agents: read-only refuses, allow-all sends, ask always asks (an inbox
        // entry showing the text). The request has no tab (`tabID` nil, no Show Tab): the page
        // asking is not where the text goes, and the terminal is named in `detail`.
        let outcome = await approvals.check(
            AgentActionContext(kind: .artifactPrompt, pageOrigin: artifacts.host(spaceID)?.origin.flatMap(AgentApprovalRules.origin(of:))),
            space: space,
            request: AgentApprovals.Request(
                actor: "An artifact page", action: "send text to a terminal",
                detail: "It will be pasted into “\(tab.displayTitle)” and Return will be pressed.",
                url: nil, spaceName: space.name, tabTitle: nil, text: text))

        func log(_ ok: Bool, _ result: String) {
            appendAgentLog(AgentLogEntry(client: "artifact page", tool: "artifact.prompt", tabID: tab.id,
                                         args: ["text": AgentLogStore.clip(text)], decision: outcome.logValue, ok: ok,
                                         result: result, milliseconds: Int(Date().timeIntervalSince(started) * 1000)),
                           spaceID: spaceID)
        }

        if case .refused(let reason) = outcome {
            log(false, reason)
            return .refused(reason)
        }
        guard outcome.isAllowed else {
            log(false, outcome.refusal ?? "declined")
            return .declined
        }
        guard session.isRunning else {
            log(false, "no running terminal")
            return .noTerminal
        }
        // Waits for a shell started just now, pastes, and presses Return (`TerminalHandle.paste`).
        _ = await session.paste(text, onlyIf: nil)
        log(true, "sent to \(tab.displayTitle)")
        return .sent
    }

    /// The terminal of tab `tabID` for the Assistant's terminal tools: only a session that already
    /// exists (the tab was opened since launch). Never starts a shell; nil for anything else.
    func terminalHandle(_ tabID: UUID) -> (any TerminalHandle)? {
        if let terminalHandleOverride { return terminalHandleOverride(tabID) }
        return terminals.existingSession(tabID)
    }

    /// Tests only: replaces `terminalHandle` with fakes, so no test starts a shell.
    @ObservationIgnored var terminalHandleOverride: ((UUID) -> (any TerminalHandle)?)?
    /// Where the owner's installed `hc` is, or nil (`HerdrCore.locate`). Tests replace it, so no
    /// test looks for or runs the real `hc`: terminals, the child-terminal listener and the
    /// topic offer (`topicTerminalOffer`) all ask here.
    @ObservationIgnored var herdrLocator: () -> String? = { HerdrCore.locate() }
    /// Is herdr terminal `name` alive? One read-only `hc get <name> --json` (path `hc`); anything
    /// unexpected counts as not alive. Tests replace it, so no test runs `hc`.
    @ObservationIgnored var herdrLookup: (_ hc: String, _ name: String) async -> Bool = { hc, name in
        let result = await CommandBroker.run(path: hc, arguments: ["get", name, "--json"], timeout: .seconds(5))
        guard !result.timedOut else { return false }
        guard case .found(let terminal) = HerdrCore.parseGet(result.stdout.isEmpty ? result.stderr : result.stdout) else { return false }
        return terminal.state == .live
    }
    /// Tests only: called where a terminal tab put on screen would make its session (and take its
    /// launcher command), while `terminalHandleOverride` keeps that session from being made.
    @ObservationIgnored var terminalLoadedForTest: ((UUID) -> Void)?

    /// The terminal that `singularity.prompt` types into: the most recently selected terminal tab
    /// with a running shell, else any terminal tab with a running shell. If the Space's terminal
    /// tabs haven't been opened yet since launch (shells start lazily), starts the shell of the
    /// preferred one. Nil only when the Space has no terminal tab at all.
    private func activeTerminal(in space: Space) -> (BrowserTab, TerminalSession)? {
        var candidates = space.tabsInSidebarOrder.filter(\.isTerminal)
        if let preferred = activeTerminalBySpace[space.id], let index = candidates.firstIndex(where: { $0.id == preferred }) {
            candidates.insert(candidates.remove(at: index), at: 0)
        }
        for tab in candidates {
            if let session = terminals.existingSession(tab.id), session.isRunning { return (tab, session) }
        }
        guard let tab = candidates.first(where: { terminals.existingSession($0.id) == nil }) else { return nil }
        activeTerminalBySpace[space.id] = tab.id
        return (tab, terminals.session(for: tab, in: space))
    }

    /// Changes what the owner allowed the Space's apps (`Space.apps`); only `AppCenter` calls it.
    func changeApps(_ id: UUID, _ change: (inout Space) -> Void) {
        mutateSpace(id, change)
    }

    func mutateSpace(_ id: UUID, _ change: (inout Space) -> Void) {
        guard let index = spaces.firstIndex(where: { $0.id == id }) else { return }
        let selectedBefore = spaces[index].selectedTabID
        let topicsBefore = spaces[index].topicsEnabled
        change(&spaces[index])
        markDirty(id)
        // The front window's record in state.json carries the selection too.
        if spaces[index].selectedTabID != selectedBefore { stateFileDirty = true }
        // Once the launch Space has a tab it is no longer an untouched placeholder.
        if id == firstRunPlaceholderID, !spaces[index].tabs.isEmpty { firstRunPlaceholderID = nil }
        // Same turn as the change: a tab this window took must leave the others before SwiftUI draws.
        reconcileWindows()
        threadPlacesMayHaveChanged()
        // Topics switched on (or off) for the front window's Space: its mode may have changed.
        if space(id)?.topicsEnabled != topicsBefore, id == selectedSpaceID {
            repinFrontStage()
            // In classic a selected tab of a topic's folder now means that topic.
            followClassicTopics()
        }
        // Topics switched off by any path: the Space's topic agents and stream pages end.
        if space(id)?.topicsEnabled != topicsBefore { endGoneTopicAgents() }
    }

    func markSpaceDirty(_ id: UUID) { markDirty(id) }

    /// A browser window came forward: its Space becomes the live one (AppState+Windows.swift).
    func setLiveSpace(_ id: UUID?) { selectedSpaceID = id }

    private func markDirty(_ id: UUID) {
        dirtySpaceIDs.insert(id)
        scheduleSave()
    }

    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.flushSaves()
        }
    }

    func flushSaves() {
        saveTask?.cancel()
        for id in dirtySpaceIDs {
            guard let space = space(id) else { continue }
            do {
                try store.save(space)
            } catch {
                NSLog("Singularity: could not save space \(space.slug): \(error)")
            }
        }
        dirtySpaceIDs.removeAll()
        if stateFileDirty {
            do {
                try store.save(AppStateFile(spaceOrder: spaces.map(\.id), selectedSpaceID: selectedSpaceID,
                                            windows: windowsForSaving(), frontWindowID: frontWindowID,
                                            lastLaunch: lastLaunch))
            } catch {
                NSLog("Singularity: could not save state.json: \(error)")
            }
            stateFileDirty = false
        }
        if todayFileDirty {
            do {
                if let today { try TodayStore.save(today, root: paths.root) } else { try TodayStore.remove(root: paths.root) }
            } catch {
                NSLog("Singularity: could not save today.json: \(error)")
            }
            todayFileDirty = false
        }
        if settingsDirty {
            do {
                try store.save(settings)
            } catch {
                NSLog("Singularity: could not save settings.json: \(error)")
            }
            settingsDirty = false
        }
    }

    // MARK: - Settings

    /// Changes preferences, saves them (debounced) and applies what affects open tabs.
    func updateSettings(_ change: (inout AppSettings) -> Void) {
        let before = settings
        change(&settings)
        guard settings != before else { return }
        settingsDirty = true
        scheduleSave()
        if settings.terminalFontName != before.terminalFontName || settings.terminalFontSize != before.terminalFontSize {
            terminals.applyFont(terminalFont)
        }
        if settings.terminalOptionKey != before.terminalOptionKey {
            SingularityTerminalView.optionKey = settings.terminalOptionKey
        }
        if settings.checksForUpdates != before.checksForUpdates {
            updates.setChecksAutomatically(settings.checksForUpdates)
        }
        if settings.terminalUsesHerdrCore != before.terminalUsesHerdrCore {
            herdr.updateRunning()
        }
        if settings.captureHotKey != before.captureHotKey {
            captureHotKey.apply(settings.captureHotKey)
        }
    }

    // MARK: - Sidebar width and hiding

    /// The sidebar's width right now: the one being dragged, else the setting.
    var sidebarWidth: Double {
        SidebarLayout.clamp(sidebarPeek.liveWidth ?? settings.sidebarWidth)
    }

    /// The right-hand panel's width right now: the one being dragged, else the setting.
    var pluginPanelWidth: Double {
        PluginPanelLayout.clamp(pluginPanelLiveWidth ?? settings.pluginPanelWidth)
    }

    /// Hidden and not slid out: nothing of the sidebar is on screen. (Never while the welcome
    /// flow covers the window: the sidebar isn't shown then anyway, and the window keeps its buttons.)
    var sidebarIsOffScreen: Bool {
        sidebarIsOffScreen(in: frontWindowID)
    }

    /// The same for one window: only the front window's sidebar ever slides out.
    func sidebarIsOffScreen(in windowID: UUID?) -> Bool {
        let isFront = windowID == nil || windowID == frontWindowID
        // The overview always shows the rail (with the inbox tray), also with the sidebar hidden.
        return sidebarHidden(in: windowID) && !(isFront && sidebarPeek.isPeeking) && !welcomeCovers(windowID)
            && !showsOverview(in: windowID)
    }

    /// View → Hide Sidebar / Show Sidebar (⌘S), and the palette: the front window's sidebar.
    func toggleSidebar() {
        sidebarPeek.close()
        setFrontSidebarHidden(!sidebarHidden(in: frontWindowID))
    }

    /// The window's close, minimise and zoom buttons go away with a hidden sidebar and come back
    /// with the slide-out (as in Arc); otherwise they would sit on the page's corner. Each window
    /// by its own sidebar.
    func applyWindowButtons() {
        for (id, holder) in nsWindows {
            guard let window = holder.window else { continue }
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                window.standardWindowButton(kind)?.isHidden = sidebarIsOffScreen(in: id)
            }
        }
    }

    /// The terminal font from Settings (falls back to the system's monospaced font).
    var terminalFont: NSFont {
        let size = CGFloat(settings.terminalFontSize)
        if let family = settings.terminalFontName,
           let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size) {
            return font
        }
        return .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// Settings → Data: empties a Space's browsing history (the palette's suggestions).
    func clearHistory(spaceID: UUID) {
        guard let space = space(spaceID) else { return }
        try? FileManager.default.removeItem(at: paths.historyFile(space.slug))
        historyCache[spaceID] = []
    }

    /// Settings → Data: deletes a Space's cookies, logins, local storage and cache (WebKit store).
    func clearSiteData(spaceID: UUID) async {
        let store = WKWebsiteDataStore(forIdentifier: spaceID)
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        extensions.clearData(in: spaceID) // the extensions' own storage in this Space
    }

    /// Settings → Data: empties a Space's agent log.
    func clearAgentLog(spaceID: UUID) {
        guard let space = space(spaceID) else { return }
        try? FileManager.default.removeItem(at: paths.agentLogFile(space.slug))
        if agentLogs[spaceID] != nil { agentLogs[spaceID] = [] }
    }

    /// Folder names already on disk (including ones that failed to load), so a new
    /// Space never reuses an existing folder.
    private func slugsOnDisk() -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: paths.spacesDirectory.path)) ?? []
        return Set(names)
    }
}

// MARK: - Small UI request types

enum PaletteMode: Hashable {
    /// Cmd+T / Cmd+K: results open in a new tab.
    case newTab
    /// Clicking the address row: URLs load in the selected tab.
    case navigateCurrent
    /// "Split with…": the chosen tab (or a new one) is shown next to `beside`.
    case splitWith(edge: SplitEdge, beside: UUID)
    /// The "New terminal in" picker: the Space's projects. The terminal lands in `folderID`
    /// (nil = Tabs); with `adoptForFolder` the chosen project also becomes that folder's.
    /// `launcherID`: the launcher button that asked; its command is typed into the new terminal.
    case newTerminalIn(folderID: UUID?, adoptForFolder: Bool, launcherID: UUID? = nil)
    /// The home's own row (`HomeSearchField`): an address or search turns the home tab `tabID`
    /// itself into that page; anything that makes a new tab takes the home's place.
    case home(tabID: UUID)
    /// The overview's P ("Attach to…"): every Space and its folders, plus "No place"; the choice
    /// becomes the thread's place and the overview stays.
    case threadPlace(threadID: UUID)
}

struct SpaceEditorRequest: Identifiable {
    let id = UUID()
    /// nil = creating a new Space.
    let spaceID: UUID?
}

struct NameRequest: Identifiable {
    let id = UUID()
    let title: String
    let initialValue: String
    let onCommit: (String) -> Void
}
