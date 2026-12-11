import Foundation
import Observation
import SingularityCore

/// One folder in `~/Singularity/plugins/`, as Settings → Plugins shows it.
struct InstalledPlugin: Identifiable {
    /// The folder name (a valid manifest's id equals it).
    let id: String
    var folder: URL
    var manifest: Result<PluginManifest, PluginError>
    var status: PluginStatus
    var approval: PluginApproval?
    /// The last 200 log lines, oldest first ("10:42:07 info: started").
    var logs: [String] = []
    /// Whether it should be running now, and if not, why.
    var decision: PluginLaunch.Decision = .notApproved
    /// The background process's state (`.stopped` when there is none).
    var runState: PluginSupervisor.State = .stopped
    /// The latest scan's fingerprint and per-file hashes (nil when the files couldn't be read).
    /// Page scripts are prepared from exactly these files (`PluginScripts`).
    var snapshot: PluginFingerprint.Snapshot?
    /// Why the page script isn't in pages (it couldn't be prepared), for Settings → Plugins.
    var pageProblem: String?

    var validManifest: PluginManifest? {
        if case .success(let m) = manifest { return m }
        return nil
    }

    /// The status line ("On", "Waiting for your approval", "Problem: …").
    var statusLine: (text: String, tone: PluginStatusText.Tone) {
        PluginStatusText.describe(status: status, decision: decision, run: runState)
    }

    var needsReview: Bool {
        PluginStatusText.needsReview(status: status, decision: decision, run: runState, hasPageProblem: pageProblem != nil)
    }
}

/// Problems `PluginManager` reports to the UI, as plain sentences.
enum PluginManagerError: LocalizedError, Equatable {
    case changedWhileReviewing
    case notInstalled(String)
    case commandsNotFound([String])
    case commandMoved(name: String, path: String)
    case couldNotSave(String)
    case addFailed(PluginInstaller.AddError)
    case removeFailed(String)
    /// `bun install` failed; the text is one plain sentence (Bun's output is in the plugin's log).
    case installFailed(String)

    var errorDescription: String? {
        switch self {
        case .changedWhileReviewing: return "The plugin changed while you were reviewing it. This is the current version."
        case .notInstalled(let id): return "There is no plugin “\(id)” any more."
        case .commandsNotFound(let names): return "Can't find \(names.joined(separator: ", ")) on this Mac. Install it, then review again."
        case let .commandMoved(name, path): return "\(name) isn't at \(path) any more. Review again."
        case .couldNotSave(let why): return "Couldn't save the approval: \(why)"
        case .addFailed(let error): return error.userMessage
        case .removeFailed(let why): return "Couldn't move the plugin to the Trash: \(why)"
        case .installFailed(let why): return "Not approved. \(why)"
        }
    }
}

/// Finds the plugins in `~/Singularity/plugins/`, keeps their approvals (`plugins-state.json`),
/// runs the approved ones (one `PluginSupervisor` each), watches their files, and routes page
/// messages to them (`send`, used by page scripts in Task 8).
///
/// Threading: everything here lives on the main actor. Slow work (reading every file for the
/// fingerprint, finding command paths through the login shell, copying, trashing) runs in
/// detached tasks, and the supervisors' callbacks hop back to the main thread.
/// Operations on one plugin (refresh, approve, remove) run one after another through `enqueue`,
/// and file-change events are debounced per plugin, so a burst of edits can't cause overlapping
/// restarts.
///
/// When a plugin runs: its status is `.approved`, it is on in at least one Space or has a panel
/// (a panel belongs to no Space), and every command path pinned at approval is still an executable
/// file and not a refused program (`PluginLaunch.decide`). That is
/// checked again, with a fresh fingerprint, right before every launch, crash restarts included
/// (inside the supervisor's `makeProcess`). A file can still change between that scan and Bun
/// reading it; that gap can't be closed from outside, and the file watcher catches the change
/// and pauses (or, in development mode, restarts) the plugin right after.
///
/// A plugin's own page (`panel.page`, see `pageHost(for:)`) exists only while its background runs,
/// so only the files of an approved, unchanged plugin (or one in development mode) are ever served.
@MainActor
@Observable
final class PluginManager {
    /// Sorted by id.
    private(set) var plugins: [InstalledPlugin] = [] {
        didSet { onChange?() }
    }
    /// Called after any change to `plugins` (status, approval, Spaces, files, logs, …). The page
    /// scripts (`PluginScripts`) follow the plugins through this.
    @ObservationIgnored var onChange: (() -> Void)?
    /// Shown at the top of Settings → Plugins when the saved approvals couldn't be read.
    private(set) var stateWarning: String?
    /// The first look at every plugin folder (`start`) has finished. Until then a plugin without
    /// a row may just not have been read yet (its page area says "starting", not "isn't installed").
    private(set) var firstScanDone = false

    /// How long `send` waits for a plugin's answer. Longer than a command's 60 s limit, because a
    /// page action may run `op`, which can wait for Touch ID.
    static let requestTimeout: Duration = .seconds(75)
    static let keptLogLines = 200

    @ObservationIgnored let paths: Paths
    @ObservationIgnored private let runtime: URL
    @ObservationIgnored private let host: URL
    @ObservationIgnored private let store: PluginStateStore
    /// Plugin id -> approval, as saved in plugins-state.json. Change it through `setApproval`.
    @ObservationIgnored private var approvals: [String: PluginApproval]
    /// The same approvals, readable from the supervisors' background threads.
    @ObservationIgnored private let launchApprovals = LockedApprovals()
    @ObservationIgnored private var supervisors: [String: PluginSupervisor] = [:]
    /// The latest scan of each plugin folder (manifest + file hashes).
    @ObservationIgnored private var scans: [String: PluginScan] = [:]
    /// What the approval sheet currently shows, per plugin (see `prepareReview` / `approve`).
    @ObservationIgnored private var reviews: [String: PluginReview] = [:]
    @ObservationIgnored private var queues: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var debounces: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var watcher: ArtifactWatcher?
    @ObservationIgnored private var pendingRequests: [Int: PendingRequest] = [:]
    @ObservationIgnored private var nextRequestID = 1
    /// Set when the app quits: nothing is launched after that.
    @ObservationIgnored private var terminated = false
    /// Whether plugins may start their programs, and the environment those get.
    @ObservationIgnored private let programs: ProgramLaunchSettings
    /// Which page a host is: a plugin's own page (`topic` nil), or one topic's stream page of a
    /// plugin with `topics`.
    struct PageKey: Hashable {
        let pluginID: String
        let topic: UUID?
    }
    /// Each panel plugin's page, and each kept topic's stream page, while the plugin's background
    /// runs (`pageHost(for:topic:)`). Ignored by Observation: a view that shows a page also reads
    /// the plugin's row (through `pageHost`), and the row changes whenever a page is torn down
    /// because the plugin stopped.
    @ObservationIgnored private var pageHosts: [PageKey: PluginPageHost] = [:]
    /// The topic pages, least recently entered first (`topicEntered`, or made by a view).
    @ObservationIgnored private var topicPageOrder: [PageKey] = []
    /// At most this many topic pages are kept per plugin (the same number as topic programs, a
    /// separate cap): the least recently entered one that no window shows goes first.
    static let maxTopicPages = PluginProcess.maxTopicPrograms
    /// Whether some browser window shows this topic now (set by `AppState`): such a page is never
    /// evicted, or that window would keep a dead web view.
    @ObservationIgnored var topicIsShown: ((UUID) -> Bool)?

    /// What the app knows of the tab in front, for a plugin with `frontTab` (set by `AppState`).
    @ObservationIgnored var frontProvider: ((String) -> PluginReach.Front)?
    /// How to start the browser server, as `{command, args, env}` JSON or null (set by `AppState`).
    @ObservationIgnored var browserServerProvider: (() -> JSONValue)?
    /// Opens a terminal tab with this line typed in and returns its id; nil when it couldn't (no
    /// Space, the welcome flow is open). Set by `AppState`. For a plugin with `openTerminals`.
    @ObservationIgnored var terminalOpener: ((String) -> UUID?)?
    /// What the app knows of a topic a plugin with `topics` starts a program for (its Space, the
    /// Space's Claude account folder, the topic folder's project); nil when it isn't an open topic
    /// in a Space with Topics on. Set by `AppState`.
    @ObservationIgnored var topicContextProvider: ((UUID) -> ProgramTopicContext?)?
    /// Answers a `topic.*` request once the plugin's `topics` was checked (plugin id, name, the
    /// request's fields). Set by `AppState`.
    @ObservationIgnored var topicRequestHandler: ((String, String, [String: JSONValue]) async -> JSONValue)?
    /// Answers a `today.*` request once the plugin's `today` was checked (plugin id, name, the
    /// request's fields). Set by `AppState`; with none set the answer is "Today is not available".
    @ObservationIgnored var todayRequestHandler: ((String, String, [String: JSONValue]) async -> JSONValue)?
    /// Tests: receives what `sendTodayEvent` would send, instead of the plugins, when set.
    @ObservationIgnored var todayEventSink: ((String, JSONValue) -> Void)?
    /// The last card per tab, per plugin: one a second (`singularity.topic.card`). Dropped when the
    /// plugin stops.
    @ObservationIgnored private var topicCardMemos: [String: TopicCards.CardMemo] = [:]
    /// Is that tab still open? Set by `AppState`.
    @ObservationIgnored var terminalIsOpen: ((UUID) -> Bool)?
    /// The terminal tabs each plugin opened in this run, to cap how many are open at once.
    @ObservationIgnored private var openedTerminals: [String: [UUID]] = [:]
    /// Shows a macOS notification (title, body). Set by `AppState`. For a plugin with `notifications`.
    @ObservationIgnored var noticePoster: ((String, String) -> Void)?
    @ObservationIgnored private var terminalLimits: [String: PluginRateLimit] = [:]
    @ObservationIgnored private var noticeLimits: [String: PluginRateLimit] = [:]
    /// The clock for those limits (tests pass their own).
    @ObservationIgnored var now: () -> Date = { Date() }
    /// Called after a plugin was switched on or off in a Space (`AppState` tells the MCP hub).
    @ObservationIgnored var onSpacesChanged: (() -> Void)?
    /// The owner switched a Space off for a plugin (`setEnabled`): what the plugin's connection is
    /// waiting for there is denied (the inbox).
    @ObservationIgnored var onSpaceSwitchedOff: ((_ pluginID: String, _ space: UUID) -> Void)?
    /// A Space's terminals stopped being open to a plugin: its Terminals switch went off
    /// (`setTerminalsEnabled`), or the Space itself was switched off while that switch was on
    /// (`setEnabled`). What the plugin's connection is waiting for there in terminals is denied.
    @ObservationIgnored var onTerminalsSwitchedOff: ((_ pluginID: String, _ space: UUID) -> Void)?
    /// A plugin's program ended (with its topic; nil for the plugin's own program) or its
    /// background stopped (nil): the agent door closes the connections that came from a program
    /// that isn't the running one of their (plugin, topic) any more.
    @ObservationIgnored var onProgramEnded: ((_ pluginID: String, _ topic: UUID?) -> Void)?
    /// At most one `frontChanged` this often per plugin; a change inside the window is sent when it ends.
    static let frontChangeInterval: Duration = .milliseconds(500)
    /// What each running plugin was last told (by a reply or a `frontChanged`), and when.
    @ObservationIgnored private var frontSent: [String: (value: JSONValue, at: ContinuousClock.Instant)] = [:]
    @ObservationIgnored private var frontTimers: [String: Task<Void, Never>] = [:]

    private struct PendingRequest {
        let pluginID: String
        let continuation: CheckedContinuation<JSONValue?, Never>
        /// Answers nil after `requestTimeout`; cancelled when the request finishes first.
        let timeout: Task<Void, Never>
    }

    /// - Parameters:
    ///   - paths: where `plugins/`, `plugins-data/` and `plugins-state.json` live (tests: a temp folder).
    ///   - runtime: the Bun executable (`Contents/Helpers/bun` in the app).
    ///   - host: `plugin-host/host.ts` (in the app's Resources).
    ///   - programs: what plugins' programs get (`ProgramLaunchSettings.live()` in the app).
    init(paths: Paths, runtime: URL, host: URL, programs: ProgramLaunchSettings = .live()) {
        self.paths = paths
        self.runtime = runtime
        self.host = host
        self.programs = programs
        self.store = PluginStateStore(file: paths.pluginStateFile)
        let loaded = store.loadSettingAsideCorrupt()
        self.approvals = loaded.approvals
        if loaded.wasCorrupt {
            stateWarning = "Saved approvals couldn't be read and were set aside; plugins need approving again."
        }
        launchApprovals.set(approvals)
    }

    func plugin(_ id: String) -> InstalledPlugin? {
        plugins.first { $0.id == id }
    }

    // MARK: - Discovery and watching

    /// Looks at every plugin folder (starting the approved ones) and watches the plugins folder.
    func start() {
        try? FileManager.default.createDirectory(at: paths.pluginsDirectory, withIntermediateDirectories: true)
        // Staging folders of installs that never finished (the app quit or crashed meanwhile).
        PluginPackages.removeLeftoverStaging(in: paths.pluginInstallDirectory)
        if watcher == nil {
            let watcher = ArtifactWatcher(root: paths.pluginsDirectory, includeFoldersAndHiddenFiles: true) { [weak self] changes in
                self?.filesChanged(changes.map(\.relativePath))
            }
            watcher.start()
            self.watcher = watcher
        }
        let refreshes = Set(folderIDs()).union(plugins.map(\.id)).sorted().map { id in
            enqueue(id) { [weak self] in await self?.refresh(id, filesChanged: false) }
        }
        if !firstScanDone {
            Task { @MainActor [weak self] in
                for refresh in refreshes { _ = await refresh.result }
                self?.firstScanDone = true
            }
        }
    }

    /// For app termination: kills every plugin process at once.
    func terminateAll() {
        terminated = true
        watcher?.stop()
        watcher = nil
        for supervisor in supervisors.values { supervisor.terminateNow() }
        supervisors = [:]
        for key in Array(pageHosts.keys) { tearDownPage(key) }
    }

    /// Folder names in the plugins folder that could be plugins (folders, and links so they can
    /// be shown as refused). Names starting with "." are ignored.
    private func folderIDs() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: paths.pluginsDirectory.path)) ?? []
        return names.filter { !$0.hasPrefix(".") && isPluginFolder(paths.pluginsDirectory.appending(path: $0)) }
    }

    private func isPluginFolder(_ url: URL) -> Bool {
        // attributesOfItem doesn't follow links: a link reports itself.
        let type = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
        return type == .typeDirectory || type == .typeSymbolicLink
    }

    /// FSEvents reported these paths (relative to the plugins folder; the first component is the
    /// plugin id). An empty list means events were dropped or couldn't be mapped: every plugin is
    /// looked at again (`PluginRefreshPlan`). Each affected plugin is refreshed 300 ms after its
    /// last event.
    private func filesChanged(_ relativePaths: [String]) {
        let ids = PluginRefreshPlan.ids(changedPaths: relativePaths, onDisk: Set(folderIDs()),
                                        known: Set(plugins.map(\.id)))
        for id in ids {
            debounces[id]?.cancel()
            debounces[id] = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let self else { return }
                self.debounces[id] = nil
                self.enqueue(id) { [weak self] in await self?.refresh(id, filesChanged: true) }
            }
        }
    }

    /// Runs `operation` after every operation already queued for this plugin has finished.
    @discardableResult
    private func enqueue<T: Sendable>(_ id: String,
                                      _ operation: @escaping @MainActor @Sendable () async throws -> T) -> Task<T, Error> {
        let previous = queues[id]
        let task = Task { @MainActor () async throws -> T in
            await previous?.value
            return try await operation()
        }
        queues[id] = Task { @MainActor in _ = await task.result }
        return task
    }

    /// Re-reads one plugin folder and starts, keeps or stops its process to match.
    /// `filesChanged`: called because files changed; a running plugin whose files really changed
    /// is restarted (only possible while approved, i.e. in development mode).
    private func refresh(_ id: String, filesChanged: Bool) async {
        let folder = paths.pluginsDirectory.appending(path: id, directoryHint: .isDirectory)
        guard isPluginFolder(folder) else {
            // Gone (deleted or moved away): forget it, but keep its approval in case it comes back.
            stopSupervisor(id, reason: "its folder is gone")
            plugins.removeAll { $0.id == id }
            scans[id] = nil
            return
        }
        let scan = await Task.detached { PluginScan.scan(folder: folder) }.value
        let previous = scans[id]?.fingerprint
        await apply(scan, to: id, restart: filesChanged && scan.fingerprint != previous)
    }

    /// Records `scan`, works out the status, and starts or stops the plugin to match.
    private func apply(_ scan: PluginScan, to id: String, restart: Bool) async {
        scans[id] = scan
        let approval = approvals[id]
        let status = scan.status(approval: approval)
        let decision = PluginLaunch.decide(status: status, approval: approval, manifest: scan.validManifest)
        update(id) { plugin in
            plugin.folder = scan.folder
            plugin.manifest = scan.manifest
            plugin.status = status
            plugin.approval = approval
            plugin.decision = decision
            plugin.snapshot = scan.snapshot
        }
        guard decision == .launch else {
            stopSupervisor(id, reason: Self.stopReason(status: status, decision: decision))
            return
        }
        if restart, supervisors[id] != nil {
            appendLog(id, "info", "files changed; restarting")
            stopSupervisor(id, reason: nil)
        }
        if supervisors[id] == nil { await launch(id) }
    }

    private static func stopReason(status: PluginStatus, decision: PluginLaunch.Decision) -> String {
        switch decision {
        case .switchedOff: return "switched off in every Space"
        case .blocked(let why): return why
        default: return PluginStatusText.describe(status: status, decision: decision, run: .stopped).text.lowercased()
        }
    }

    /// Queues a refresh of one plugin (from outside an operation on it).
    private func refreshLater(_ id: String) {
        enqueue(id) { [weak self] in await self?.refresh(id, filesChanged: false) }
    }

    /// Re-applies the latest scan after an approval change (Spaces, development mode).
    private func reapply(_ id: String) {
        guard let scan = scans[id] else { return }
        // Update the row at once; starting or stopping happens in the plugin's queue.
        let approval = approvals[id]
        let status = scan.status(approval: approval)
        update(id) {
            $0.approval = approval
            $0.status = status
            $0.decision = PluginLaunch.decide(status: status, approval: approval, manifest: scan.validManifest)
            $0.snapshot = scan.snapshot
        }
        enqueue(id) { [weak self] in
            guard let self, let latest = self.scans[id] else { return }
            await self.apply(latest, to: id, restart: false)
        }
    }

    // MARK: - Running

    /// The supervisor's `makeProcess` refused to launch (see `launch`).
    private struct LaunchRefused: Error, CustomStringConvertible {
        let description: String
    }

    private func launch(_ id: String) async {
        guard !terminated else { return }
        let folder = paths.pluginsDirectory.appending(path: id, directoryHint: .isDirectory)
        let dataFolder = paths.pluginsDataDirectory(id)
        let runtime = runtime, host = host, approvals = launchApprovals, programs = programs
        // Asked by the plugin's process on its reader thread when a topic program starts; the
        // answer comes from the app's state, on the main thread (the process holds no lock then).
        let topicContext: @Sendable (UUID) -> ProgramTopicContext? = { [weak self] topic in
            let ask = { MainActor.assumeIsolated { self?.topicContextProvider?(topic) } }
            return Thread.isMainThread ? ask() : DispatchQueue.main.sync(execute: ask)
        }
        // Asking the login shell for its PATH takes seconds: start now, so the plugin's first
        // program start doesn't wait for it (once a shell answered, it is kept for the app run).
        if programs.allowed, scans[id]?.validManifest?.permissions.programs.isEmpty == false {
            Task.detached(priority: .utility) { _ = programs.loginPath() }
        }
        // The supervisor, for the callbacks below, which can only be set up once it exists.
        let ref = SupervisorRef()
        // Called for every launch, crash restarts included, on a background thread: re-checks the
        // plugin with a fresh scan and the current approval, and builds the process from that scan.
        let supervisor = PluginSupervisor { [weak self] in
            let scan = PluginScan.scan(folder: folder)
            let approval = approvals.get(id)
            let status = scan.status(approval: approval)
            let decision = PluginLaunch.decide(status: status, approval: approval, manifest: scan.validManifest)
            guard decision == .launch, let manifest = scan.validManifest, let approval else {
                // Let the row catch up with whatever changed.
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.refreshLater(id) } }
                throw LaunchRefused(description: "it changed or lost its approval just before starting")
            }
            try PluginInstaller.makeDataFolder(dataFolder)
            // The real policy and environment: PluginProcess's defaults refuse every program.
            let process = PluginProcess(manifest: manifest, folder: folder, dataFolder: dataFolder, runtime: runtime,
                                        host: host, commandPaths: approval.commandPaths,
                                        programsAllowed: programs.allowed,
                                        programEnvironment: programs.environment(allowed: manifest.permissions.programEnv),
                                        topicContext: manifest.permissions.topics ? topicContext : nil)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.processLaunching(id, ref) } }
            return process
        }
        ref.supervisor = supervisor
        // The callbacks come from background threads. DispatchQueue.main keeps them in order
        // (log lines must not be shuffled); `MainActor.assumeIsolated` tells the compiler we are
        // on the main thread now.
        supervisor.onLog = { [weak self] level, message in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.appendLog(id, level, message) } }
        }
        supervisor.onReply = { [weak self] requestID, payload in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.finishRequest(requestID, pluginID: id, payload) } }
        }
        supervisor.onFrontRequest = { [weak self, weak supervisor] requestID in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let supervisor, self.supervisors[id] === supervisor else { return }
                    let answer = self.frontPayload(id)
                    self.frontSent[id] = (answer, .now) // the plugin now knows this one
                    supervisor.send(.reply(requestID: requestID, payload: answer))
                }
            }
        }
        supervisor.onBrowserServerRequest = { [weak self, weak supervisor] requestID in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let supervisor, self.supervisors[id] === supervisor else { return }
                    let allowed = self.plugin(id)?.validManifest?.permissions.browser == true
                    supervisor.send(.reply(requestID: requestID, payload: allowed ? self.browserServerProvider?() ?? .null : .null))
                }
            }
        }
        supervisor.onAppRequest = { [weak self, weak supervisor] requestID, name, payload in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let supervisor, self.supervisors[id] === supervisor else { return }
                    guard name.hasPrefix("topic.") || name.hasPrefix("today.") else {
                        supervisor.send(.reply(requestID: requestID, payload: self.answerAppRequest(pluginID: id, name: name, payload: payload)))
                        return
                    }
                    // A topic's card waits for a page's snapshot (Today's facts for the app's
                    // answer): answered when that is done, and only to the background that asked.
                    Task { @MainActor [weak self, weak supervisor] in
                        guard let self else { return }
                        let answer = name.hasPrefix("today.")
                            ? await self.answerTodayRequest(pluginID: id, name: name, payload: payload)
                            : await self.answerTopicRequest(pluginID: id, name: name, payload: payload)
                        guard let supervisor, self.supervisors[id] === supervisor else { return }
                        supervisor.send(.reply(requestID: requestID, payload: answer))
                    }
                }
            }
        }
        supervisor.onPanelPost = { [weak self, weak supervisor] payload in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let supervisor, self.supervisors[id] === supervisor else { return }
                    // Dropped when no page is open: the page asks for what it needs when it loads.
                    self.pageHosts[PageKey(pluginID: id, topic: nil)]?.post(payload)
                }
            }
        }
        supervisor.onTopicPost = { [weak self, weak supervisor] topic, payload in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let supervisor, self.supervisors[id] === supervisor,
                          self.topicsApproved(id), let topic = UUID(uuidString: topic) else { return }
                    // Only an existing page: a post never makes one, and a topic without a page drops it.
                    self.pageHosts[PageKey(pluginID: id, topic: topic)]?.post(payload)
                }
            }
        }
        supervisor.onProgramExit = { [weak self] topic in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.onProgramEnded?(id, topic) } }
        }
        supervisor.onStateChange = { [weak self, weak supervisor] state in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let supervisor, self.supervisors[id] === supervisor else { return }
                    self.update(id) { $0.runState = state }
                    if state == .running { self.appendLog(id, "info", "started") }
                    if state != .running {
                        self.onProgramEnded?(id, nil)
                        self.failRequests(of: id)
                        // Crashed for good or couldn't start: no background, so no page.
                        self.tearDownPage(id)
                    }
                }
            }
        }
        supervisors[id] = supervisor
        // start() runs makeProcess (which reads every file) synchronously: keep it off the main
        // thread, and wait for it so the next queued operation sees a started supervisor.
        await Task.detached { supervisor.start() }.value
    }

    /// A background process of the current supervisor is about to start (`makeProcess`). On a
    /// restart after a crash, the old process's requests can't be answered any more, and the page
    /// is loaded again so it starts over with the new process.
    private func processLaunching(_ id: String, _ ref: SupervisorRef) {
        guard let supervisor = ref.supervisor, supervisors[id] === supervisor else { return }
        ref.launches += 1
        guard ref.launches > 1 else { return }
        failRequests(of: id)
        for (key, host) in pageHosts where key.pluginID == id { host.reload() }
    }

    /// Stops the plugin's background (for any reason: paused, changed, removed, re-approved,
    /// restarted in development mode) and tears its page down with it.
    private func stopSupervisor(_ id: String, reason: String?) {
        tearDownPage(id)
        guard let supervisor = supervisors.removeValue(forKey: id) else { return }
        supervisor.stop()
        frontSent[id] = nil
        topicCardMemos[id] = nil
        frontTimers.removeValue(forKey: id)?.cancel()
        update(id) { $0.runState = .stopped }
        failRequests(of: id)
        onProgramEnded?(id, nil)
        appendLog(id, "info", reason.map { "stopped: \($0)" } ?? "stopped")
    }

    // MARK: - Messages from pages (Task 8)

    // MARK: - Terminals and notifications a plugin asks for

    /// Answers `singularity.terminal.open` and `singularity.notify` for the running plugin `id`:
    /// `{"ok": true}` or `{"ok": false, "error": …}`. The permission is read from the approved
    /// manifest here, whatever host.ts thought; every rule is in Core (`PluginActions.swift`).
    func answerAppRequest(pluginID id: String, name: String, payload: JSONValue) -> JSONValue {
        func refuse(_ why: String) -> JSONValue { .object(["ok": .bool(false), "error": .string(why)]) }
        guard let plugin = plugin(id), plugin.status == .approved, let manifest = plugin.validManifest,
              case .object(let fields) = payload else { return refuse("not allowed") }
        switch name {
        case "openTerminal":
            guard case .string(let program)? = fields["program"], manifest.permissions.openTerminals.contains(program),
                  let path = plugin.approval?.commandPaths[program] else { return refuse("not allowed by the manifest") }
            // A test or development copy starts none of a plugin's programs on the owner's account.
            guard programs.allowed else { return refuse("programs are off in a test copy") }
            var arguments: [String] = []
            if case .array(let values)? = fields["args"] {
                for value in values {
                    guard case .string(let text) = value else { return refuse("arguments must be plain words") }
                    arguments.append(text)
                }
            }
            guard let line = PluginTerminalRules.commandLine(path: path, arguments: arguments) else {
                return refuse("arguments must be plain words (letters, digits and - . _ / : = @ + ,)")
            }
            // The cheap limits first: a plugin asking in a loop costs no file-system work.
            guard terminalLimits[id, default: .terminals].allow(now: now()) else { return refuse("too many terminals at once") }
            let stillOpen = (openedTerminals[id] ?? []).filter { terminalIsOpen?($0) == true }
            openedTerminals[id] = stillOpen
            guard stillOpen.count < PluginRateLimit.maxOpenTerminals else {
                return refuse("it already has \(PluginRateLimit.maxOpenTerminals) terminals open: close one first")
            }
            // Checked again now: the file at the pinned path may have been replaced since approval.
            guard PluginLaunch.isAllowedProgram(path) else { return refuse("the program is missing or changed") }
            guard let tabID = terminalOpener?(line) else { return refuse("no Space to open a terminal in") }
            openedTerminals[id, default: []].append(tabID)
            return .object(["ok": .bool(true)])
        case "notify":
            guard manifest.permissions.notifications else { return refuse("not allowed by the manifest") }
            var title = "", body = ""
            if case .string(let text)? = fields["title"] { title = text }
            if case .string(let text)? = fields["body"] { body = text }
            guard let text = PluginNotice.text(pluginName: manifest.name, title: title, body: body) else {
                return refuse("nothing to show")
            }
            guard noticeLimits[id, default: .notifications].allow(now: now()) else { return refuse("too many notifications") }
            noticePoster?(text.title, text.body)
            return .object(["ok": .bool(true)])
        default:
            return refuse("unknown request")
        }
    }

    // MARK: - A topic's card data (`singularity.topic.*`)

    /// Answers `singularity.topic.items`, `.card`, `.stage`, `.context`, `.resolvePath`, `.projectFiles`
    /// (the text of the topic project's CLAUDE.md files and its account memory folder, Task 9F) and
    /// `.reportConnectors` (`name` "topic.items" …) for the running plugin `id`. Refused unless the plugin is approved
    /// with `topics` (its manifest and its approval, read here whatever host.ts thought); the rest
    /// (an open topic in a Space with Topics on, the topic's own tabs, a page the plugin shows) is
    /// the app's (`topicRequestHandler`, `AppState.answerTopicRequest`).
    func answerTopicRequest(pluginID id: String, name: String, payload: JSONValue) async -> JSONValue {
        func refuse(_ why: String) -> JSONValue { .object(["ok": .bool(false), "error": .string(why)]) }
        guard let plugin = plugin(id), plugin.status == .approved, plugin.validManifest != nil,
              case .object(let fields) = payload else { return refuse("not allowed") }
        guard topicsApproved(id) else { return refuse("needs the topics permission") }
        guard let handler = topicRequestHandler else { return refuse("not available") }
        let answer = await handler(id, name, fields)
        // Checked again after any wait: a plugin that stopped or lost `topics` meanwhile gets nothing.
        guard self.plugin(id)?.status == .approved, topicsApproved(id) else { return refuse("needs the topics permission") }
        return answer
    }

    /// Answers `singularity.today.*` (`name` "today.facts", "today.state", "today.setPlan",
    /// "today.advance", "today.endDay", "today.reportConnectors", "today.closeTopic",
    /// "today.endsReceived") for the running
    /// plugin `id`. Refused unless the plugin is approved with `today` (manifest and approval, read
    /// here whatever host.ts thought); the rest is the app's (`todayRequestHandler`).
    func answerTodayRequest(pluginID id: String, name: String, payload: JSONValue) async -> JSONValue {
        func refuse(_ why: String) -> JSONValue { .object(["ok": .bool(false), "error": .string(why)]) }
        guard let plugin = plugin(id), plugin.status == .approved, plugin.validManifest != nil,
              case .object(let fields) = payload else { return refuse("not allowed") }
        guard todayApproved(id) else { return refuse("needs the today permission") }
        guard let handler = todayRequestHandler else { return refuse("Today is not available") }
        let answer = await handler(id, name, fields)
        // Checked again after any wait: a plugin that stopped or lost `today` meanwhile gets nothing.
        guard self.plugin(id)?.status == .approved, todayApproved(id) else { return refuse("needs the today permission") }
        return answer
    }

    /// Plugins that get Today's events: approved with `today` and running.
    func pluginsWithToday() -> [String] {
        plugins.map(\.id).filter { todayApproved($0) && plugin($0)?.status == .approved && supervisors[$0]?.state == .running }
    }

    /// `singularity.today.onEvent`: to every running, approved plugin with `today`; one-way.
    func sendTodayEvent(kind: String, payload: JSONValue) {
        if let todayEventSink {
            todayEventSink(kind, payload)
            return
        }
        let message = PluginWire.todayEvent(kind: kind, payload: payload)
        for id in pluginsWithToday() {
            supervisors[id]?.send(message)
        }
    }

    /// The page the plugin shows for `topic` (`onTopicPost`'s rule: an existing host only; this
    /// never makes one, so it never evicts another).
    func showsTopicPage(_ id: String, topic: UUID) -> Bool {
        pageHosts[PageKey(pluginID: id, topic: topic)] != nil
    }

    /// The topics whose page plugin `id` shows now.
    func shownTopicPages(_ id: String) -> [UUID] {
        pageHosts.keys.compactMap { $0.pluginID == id ? $0.topic : nil }
    }

    /// Plugins whose topic card data and change events count now: approved with `topics` and running.
    func pluginsWithTopicCards() -> [String] {
        plugins.map(\.id).filter { topicsApproved($0) && plugin($0)?.status == .approved && supervisors[$0]?.state == .running }
    }

    /// `singularity.topic.onChange`: the topic's strip as `topic.items` would answer it now.
    func sendTopicChange(_ id: String, topic: UUID, items: JSONValue) {
        guard topicsApproved(id), let supervisor = supervisors[id], supervisor.state == .running else { return }
        supervisor.send(.topicChanged(topic: topic.uuidString.lowercased(), items: items))
    }

    /// Tests: receives what `sendTopicEvent` would send, instead of the plugins, when set.
    @ObservationIgnored var topicEventSink: ((TopicEventKind, UUID, Date?, TopicTerminalNote?) -> Void)?

    /// `singularity.topic.onEvent`: the owner left `topic` or came back to it. To every running,
    /// approved plugin with `topics` (`pluginsWithTopicCards`); one-way, nothing waits for it. The
    /// callers (`AppState.sendLeftEvents`, `AppState.checkTopicRefresh`) have checked the topic and
    /// the Space with `AppState.mayRunBetweenMessages`.
    /// `terminal` is set only for `.terminal` (a topic's terminal finished or needs the owner).
    func sendTopicEvent(_ kind: TopicEventKind, topic: UUID, lastLook: Date?,
                        terminal: TopicTerminalNote? = nil) {
        if let topicEventSink {
            topicEventSink(kind, topic, lastLook, terminal)
            return
        }
        let message = PluginWire.topicEvent(topic: topic.uuidString.lowercased(), kind: kind, lastLook: lastLook,
                                          terminal: terminal)
        for id in pluginsWithTopicCards() {
            supervisors[id]?.send(message)
        }
    }

    /// A card given less than a second ago for this plugin and tab (`TopicCards.CardMemo`).
    func recentTopicCard(_ id: String, tab: UUID) -> JSONValue? {
        topicCardMemos[id]?.recent(tab, now: now())
    }

    func storeTopicCard(_ id: String, tab: UUID, answer: JSONValue) {
        topicCardMemos[id, default: TopicCards.CardMemo()].store(tab, answer: answer, now: now())
    }

    /// Sends a page script's message to the plugin's background program and waits for its reply.
    /// nil at once when the plugin isn't running or isn't on in `space` (the Space of the tab the
    /// message came from; the caller knows it, so it is passed in rather than looked up here);
    /// nil after 75 s without a reply, or when the plugin stops meanwhile. Request ids increase
    /// per manager; replies with unknown or stale ids are ignored.
    func send(pluginID: String, tabID: UUID, space: UUID, frameHost: String, payload: JSONValue) async -> JSONValue? {
        guard let plugin = plugin(pluginID), plugin.status == .approved,
              plugin.approval?.enabledSpaces.contains(space) == true,
              let supervisor = supervisors[pluginID], supervisor.state == .running else { return nil }
        return await request(pluginID, supervisor) { requestID in
            .pageMessage(requestID: requestID, tabID: tabID, frameHost: frameHost, payload: payload)
        }
    }

    /// Sends a message from the plugin's own page (its panel or tab) to its background and waits
    /// for the reply, as `send` does for page scripts. No Space check: the page belongs to no
    /// Space, and it only exists while the plugin runs. The background sees it with tabID "panel",
    /// or, from a topic's stream page (`topic`), "topic:<uuid>": the topic is the page's own (its
    /// host's key), never something the page said, and must still be an open topic.
    func sendFromPanel(pluginID: String, topic: UUID? = nil, payload: JSONValue) async -> JSONValue? {
        guard let plugin = plugin(pluginID), plugin.status == .approved,
              let supervisor = supervisors[pluginID], supervisor.state == .running else { return nil }
        if let topic, !topicsApproved(pluginID) || topicContextProvider?(topic) == nil { return nil }
        return await request(pluginID, supervisor) { requestID in
            .panelMessage(requestID: requestID, payload: payload, topic: topic?.uuidString)
        }
    }

    // MARK: - Asks from the home's Ask row (`ask`)

    /// The plugin the home's Ask row hands text to (`AskRules.target`): `toggle` (the panel plugin
    /// ⌃⌘J would open) when it may receive asks, else the first approved plugin with `ask`.
    func askTarget(toggle: String?) -> String? {
        AskRules.target(toggle: toggle, candidates: plugins.map {
            // A plugin with `topics` is never an Ask target: its page is in topics only.
            (id: $0.id, hasAsk: $0.validManifest?.permissions.ask == true && $0.validManifest?.permissions.topics != true,
             approved: $0.status == .approved)
        })
    }

    /// Hands `text` to the plugin's running background as an `ask`. The Space is named only when it
    /// is switched on for the plugin (`AskRules.spaceRef`) and its Space switches are shown, else
    /// `space` is null. False, and nothing
    /// sent, when the plugin isn't approved with `ask` or isn't running, or the text is blank or too
    /// long. The text is the owner's own words to their plugin: never logged here.
    func sendAsk(_ text: String, to id: String, space: Space) -> Bool {
        guard let plugin = plugin(id), plugin.status == .approved, plugin.validManifest?.permissions.ask == true,
              plugin.validManifest?.permissions.topics != true,
              let supervisor = supervisors[id], supervisor.state == .running else { return false }
        // A plugin whose Space switches aren't shown (a panel with only `ask`) can't have a Space
        // switched on that the owner could see or switch off: it is told no Space at all.
        let switchesShown = plugin.validManifest?.showsSpaceSwitches == true
        let ref = switchesShown ? AskRules.spaceRef(space, enabledSpaces: plugin.approval?.enabledSpaces ?? []) : nil
        guard let message = AskRules.wireMessage(text: text, space: ref) else { return false }
        supervisor.send(message)
        return true
    }

    // MARK: - The tab in front

    /// The tab in front as a plugin may know it: a `FrontTab` as JSON, or null (no permission, no
    /// provider, or nothing to show).
    private func frontPayload(_ id: String) -> JSONValue {
        guard plugin(id)?.validManifest?.permissions.frontTab == true,
              case .tab(let front)? = frontProvider?(id),
              let data = try? JSONEncoder().encode(front),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return .null }
        return value
    }

    /// Something that decides what is in front changed (tab, Space, title, address, a switch).
    /// Tells every running plugin with `frontTab` whose answer is now different, at most once per
    /// 0.5 s each; a change inside that time is sent when it is over, with what is true then.
    func frontDidChange() {
        for (id, supervisor) in supervisors where plugin(id)?.validManifest?.permissions.frontTab == true
            && supervisor.state == .running {
            guard frontTimers[id] == nil else { continue } // one is already waiting; it reads the latest
            let wait = frontSent[id].map { Self.frontChangeInterval - ($0.at.duration(to: .now)) } ?? .zero
            if wait <= .zero {
                sendFrontChange(id)
            } else {
                frontTimers[id] = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: wait)
                    guard !Task.isCancelled, let self else { return }
                    self.frontTimers[id] = nil
                    self.sendFrontChange(id)
                }
            }
        }
    }

    private func sendFrontChange(_ id: String) {
        guard let supervisor = supervisors[id], supervisor.state == .running else { return }
        let answer = frontPayload(id)
        guard answer != frontSent[id]?.value else { return }
        frontSent[id] = (answer, .now)
        supervisor.send(.frontChanged(payload: answer))
    }

    /// Sends `message(requestID)` to the plugin and waits for the `.reply` with that id; nil after
    /// `requestTimeout`, or when the plugin stops meanwhile.
    private func request(_ pluginID: String, _ supervisor: PluginSupervisor,
                         _ message: (Int) -> PluginWire) async -> JSONValue? {
        let requestID = nextRequestID
        nextRequestID += 1
        return await withCheckedContinuation { continuation in
            let timeout = Task { @MainActor [weak self] in
                // A cancelled sleep throws: then the request was already answered.
                guard (try? await Task.sleep(for: Self.requestTimeout)) != nil else { return }
                self?.finishRequest(requestID, pluginID: pluginID, nil)
            }
            pendingRequests[requestID] = PendingRequest(pluginID: pluginID, continuation: continuation, timeout: timeout)
            supervisor.send(message(requestID))
        }
    }

    /// Resumes the waiting `send` once; anything for an unknown id or another plugin is ignored.
    private func finishRequest(_ requestID: Int, pluginID: String, _ value: JSONValue?) {
        guard let request = pendingRequests[requestID], request.pluginID == pluginID else { return }
        pendingRequests[requestID] = nil
        request.timeout.cancel()
        request.continuation.resume(returning: value)
    }

    private func failRequests(of pluginID: String) {
        for (requestID, request) in pendingRequests where request.pluginID == pluginID {
            finishRequest(requestID, pluginID: pluginID, nil)
        }
    }

    // MARK: - A plugin's own page (panel or tab)

    /// Plugins with a valid manifest that has a `panel`, sorted by the panel's title. A plugin with
    /// `topics` is not one (its page lives only in topics' stream columns), unless its approval has
    /// `today`: then its own page is Today's (`hasOwnPage`).
    func panelPlugins() -> [InstalledPlugin] {
        plugins.filter { $0.validManifest?.panel != nil && hasOwnPage($0.id) }.sorted {
            let (a, b) = ($0.validManifest?.panel?.title ?? "", $1.validManifest?.panel?.title ?? "")
            return a == b ? $0.id < $1.id : a.localizedStandardCompare(b) == .orderedAscending
        }
    }

    /// The plugin's manifest asks for `topics`: its page is a topic's stream page, never a panel or a
    /// tab, unless the plugin also leads the day (`hasOwnPage`).
    func hasTopics(_ id: String) -> Bool {
        plugin(id)?.validManifest?.permissions.topics == true
    }

    /// Whether plugin `id` has a page of its own (tabID "panel"), shown as the right-hand panel or a
    /// plugin tab: every plugin but one with `topics` (R-23), and such a plugin too while it is
    /// approved with `today` (`todayApproved`, the same gate as `pageHost(for:)`): that page is
    /// Today's. Its topics' stream pages are unchanged. The panel, the tab, ⌃⌘J and the page host
    /// all ask this one question.
    func hasOwnPage(_ id: String) -> Bool {
        !hasTopics(id) || todayApproved(id)
    }

    /// The plugin whose page fills a topic's stream column: the first one (approved first, then by
    /// id) whose manifest has `topics` and a panel. nil while none is installed (the column then
    /// shows the topic's "Where I left off").
    func topicPagePlugin() -> String? {
        let candidates = plugins.filter { hasTopics($0.id) && $0.validManifest?.panel != nil }
        return (candidates.first { $0.status == .approved } ?? candidates.first)?.id
    }

    /// The panel's title from the plugin's manifest; nil when it has none (or isn't installed).
    func panelTitle(_ id: String) -> String? {
        plugin(id)?.validManifest?.panel?.title
    }

    // MARK: - The agent door (a plugin with `browser`)

    /// The pid of the plugin's running program (`singularity.spawn`) for `topic`, or its own
    /// untagged one for nil; nil when none runs.
    func programPID(of id: String, topic: UUID? = nil) -> pid_t? {
        if let topic {
            if let topicProgramPIDOverride { return topicProgramPIDOverride[id]?[topic] }
            return supervisors[id]?.programPID(topic: topic)
        }
        if let programPIDOverride { return programPIDOverride(id) }
        return supervisors[id]?.programPID
    }

    /// The plugin's running topic programs (a plugin with `topics`), by topic.
    func topicPrograms(of id: String) -> [UUID: pid_t] {
        if let topicProgramPIDOverride { return topicProgramPIDOverride[id] ?? [:] }
        return supervisors[id]?.topicProgramPIDs ?? [:]
    }

    /// Ends the program of `topic` in every plugin that runs one (the topic was closed).
    func stopTopicProgram(topic: UUID) {
        for supervisor in supervisors.values { supervisor.stopTopicProgram(topic: topic) }
    }

    /// Ends every plugin's topic programs started under `spaceID` (its Claude account folder
    /// changed, or Topics went off there). The next one starts under the Space's new settings.
    func stopTopicPrograms(spaceID: UUID) {
        for supervisor in supervisors.values { supervisor.stopTopicPrograms(spaceID: spaceID) }
    }

    /// Tests only (nil otherwise): stands in for the running program's pid, so a test can call the
    /// agent door's tools as a plugin's connection without Bun or a real program.
    @ObservationIgnored var programPIDOverride: ((String) -> pid_t?)?
    /// Tests only (nil otherwise): plugin id → topic → its program's pid, standing in for
    /// `programPID(of:topic:)` with a topic and for `topicPrograms(of:)`.
    @ObservationIgnored var topicProgramPIDOverride: [String: [UUID: pid_t]]?
    /// The bundled Assistant's id (`Plugins/assistant/plugin.json`): the one plugin whose Space
    /// switches `switchOffSpaces` takes away. A variable only so a test's fixture can stand in.
    @ObservationIgnored var assistantID = "assistant"

    /// The plugin whose own connection this is: `pid` (the agent socket's peer) is the running
    /// program of an approved plugin with the `browser` permission, or descends from it. Nil for
    /// everyone else, who is then an outside agent. Called once per connection, when it is accepted.
    ///
    /// The program is one the app itself started at the path pinned at approval (`PluginProcess`);
    /// a process can't choose its parent, so nothing outside that program's tree can pass. Its pid
    /// is only reported while the program hasn't been reaped (`RunningProgram.livePID`), so it
    /// can't be a recycled pid.
    /// `program` is the program's pid: the connection is the plugin's only while that program is
    /// still the plugin's running one (`programPID(of:)`), checked at every call.
    ///
    /// A plugin with `topics` (in its manifest or its approval) never has an own-program caller:
    /// its untagged program is Today's `claude` (or the connector discovery), which has no door, so
    /// a descendant of it is an outside agent (only Spaces with `agentsEnabled`, under their
    /// policy), never the plugin's own browser connection. The no-door rule is the app's, not
    /// only the plugin's.
    ///
    /// A plugin with `topics` (approved) runs one program per topic too: a descendant of one of
    /// those is that topic's caller (`topic` set, `program` that topic's program), checked against
    /// `programPID(of:topic:)` at every call. The plugin's own program comes first; programs are
    /// started by the app as siblings, so a process descends from one of them at most.
    ///
    /// Fail closed: a descendant of a topic's program is that topic's caller even when the
    /// plugin's manifest or approval can't be read right now (a pause, a rescan): `AgentToolbox.isOpen`
    /// then gives it no Space. It never gets an outside agent's view (`ownerOfConnection`).
    func pluginOwning(pid: pid_t) -> (id: String, title: String, program: pid_t, topic: UUID?)? {
        let candidates = supervisors.sorted(by: { $0.key < $1.key }).map { id, supervisor in
            let manifest = browserManifest(id)
            // Fail closed: `topics` anywhere (the folder's manifest or the approval) keeps the own program out.
            let hasTopics = plugin(id)?.validManifest?.permissions.topics == true
                || plugin(id)?.approval?.permissions.topics == true
            return ConnectionCandidate(id: id, title: manifest.map(AgentCaller.title(of:)), program: supervisor.programPID,
                                       topicPrograms: supervisor.topicProgramPIDs, ownProgramIsCaller: !hasTopics)
        }
        return Self.ownerOfConnection(pid: pid, candidates: candidates) { ProcessInspector.isDescendant($0, of: $1) }
    }

    /// One running plugin as `ownerOfConnection` sees it. `title` is nil when the plugin isn't
    /// approved with `browser` now (its own program's descendants are then outside agents, as before).
    struct ConnectionCandidate {
        let id: String
        let title: String?
        let program: pid_t?
        let topicPrograms: [UUID: pid_t]
        /// False for a plugin with `topics`: its untagged program (Today's) is never a caller.
        var ownProgramIsCaller = true
    }

    /// The rule `pluginOwning` applies, kept pure for its tests. A descendant of a plugin's own
    /// program is that plugin's caller only while it is approved with `browser` and has no
    /// `topics` (`ownProgramIsCaller`); a descendant of
    /// a topic's program is always that topic's caller (titled with the plugin's id when its
    /// manifest can't be read), whatever its approval says now.
    static func ownerOfConnection(pid: pid_t, candidates: [ConnectionCandidate],
                                  isDescendant: (pid_t, pid_t) -> Bool) -> (id: String, title: String, program: pid_t, topic: UUID?)? {
        for candidate in candidates {
            if candidate.ownProgramIsCaller, let title = candidate.title, let program = candidate.program,
               isDescendant(pid, program) {
                return (candidate.id, title, program, nil)
            }
            for (topic, program) in candidate.topicPrograms.sorted(by: { $0.value < $1.value }) where isDescendant(pid, program) {
                return (candidate.id, candidate.title ?? candidate.id, program, topic)
            }
        }
        return nil
    }

    /// Whether a topic's connection of plugin `id` may use the door at all: approved with `browser`
    /// and `topics`, in its manifest and its approval. Which Space: the topic's own (`AgentToolbox.isOpen`).
    func topicsApproved(_ id: String) -> Bool {
        guard let manifest = browserManifest(id), manifest.permissions.topics else { return false }
        return plugin(id)?.approval?.permissions.topics == true
    }

    /// Whether plugin `id` may lead the owner's day: `topics` approved (see `topicsApproved`) and
    /// `today` in both its manifest and its approval.
    func todayApproved(_ id: String) -> Bool {
        guard topicsApproved(id), let manifest = browserManifest(id), manifest.permissions.today else { return false }
        return plugin(id)?.approval?.permissions.today == true
    }

    /// Whether a plugin's connection may use `space` now: the plugin is approved with `browser`
    /// (in its manifest and its approval) and the Space is switched on for it. Checked when its
    /// tools are listed and again at every call.
    func browserSpaceIsOpen(_ id: String, space: Space) -> Bool {
        guard let plugin = plugin(id), browserManifest(id) != nil else { return false }
        return PluginReach.spaceIsOpen(space, approval: plugin.approval, status: plugin.status)
    }

    /// Whether a plugin's connection may see the terminals of `space` now: everything
    /// `browserSpaceIsOpen` asks, plus `terminals` in the manifest and the approval and the
    /// Space's Terminals switch on (`PluginReach.terminalsAreOpen`). Checked when its tools are
    /// listed and again at every call.
    func terminalsAreOpen(_ id: String, space: Space) -> Bool {
        guard let plugin = plugin(id), let manifest = browserManifest(id), manifest.permissions.terminals else { return false }
        return PluginReach.terminalsAreOpen(space, approval: plugin.approval, status: plugin.status)
    }

    /// Whether a plugin's connection gets the terminal tools at all: approved with `browser` and
    /// `terminals`, in its manifest and its approval. Which Spaces: `terminalsAreOpen`.
    func terminalsApproved(_ id: String) -> Bool {
        guard let manifest = browserManifest(id), manifest.permissions.terminals else { return false }
        return plugin(id)?.approval?.permissions.terminals == true
    }

    /// The titles of the plugins that may use `space` through the door (Settings → Agents).
    func browserPluginTitles(openFor space: Space) -> [String] {
        plugins.filter { browserSpaceIsOpen($0.id, space: space) }
            .compactMap { $0.validManifest.map(AgentCaller.title(of:)) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The manifest of an approved plugin whose manifest and approval both have `browser`.
    private func browserManifest(_ id: String) -> PluginManifest? {
        guard let plugin = plugin(id), plugin.status == .approved,
              let manifest = plugin.validManifest, manifest.permissions.browser,
              plugin.approval?.permissions.browser == true else { return nil }
        return manifest
    }

    /// Why there is no page for the plugin: its status line (`PluginStatusText.describe`), or
    /// "This plugin isn't installed." for an id with no folder.
    func notRunningReason(_ id: String) -> String {
        plugin(id)?.statusLine.text ?? "This plugin isn't installed."
    }

    /// No page yet, but it is on its way (`PluginSurface.pageIsStarting`): the first scan hasn't
    /// finished, or the plugin is approved and its background is about to run.
    func pageIsStarting(_ id: String) -> Bool {
        PluginSurface.pageIsStarting(firstScanDone: firstScanDone,
                                     plugin: plugin(id).map { ($0.decision, $0.runState) })
    }

    /// The plugin's own page (`topic` nil), or one topic's stream page, while its background
    /// runs; nil otherwise (then show `notRunningReason`). Made on first use and kept: one page per
    /// plugin, and one per topic, wherever it is shown. It is torn down the moment the background
    /// stops for any reason, so the next call after a restart makes a new one; after a crash
    /// restart the same page is loaded again.
    ///
    /// A plugin with `topics` has no page of its own (R-23) unless it is approved with `today` (its own
    /// page is then Today's, messages with tabID "panel"); its topic pages are only for an open
    /// topic in a Space with Topics on (`topicContextProvider`) while the approval has `topics` and
    /// `browser`. At most `maxTopicPages` topic pages are kept per plugin: making one more tears
    /// down the least recently entered one that no window shows (its program runs on; entering it
    /// again makes a new page).
    ///
    /// The page server serves any file of the plugin's folder: tying the page to the running
    /// background is what keeps unapproved files from being served.
    func pageHost(for id: String, topic: UUID? = nil) -> PluginPageHost? {
        // Reading the row (observed) lets a view that shows the page follow it.
        guard let plugin = plugin(id), plugin.status == .approved, plugin.runState == .running,
              let manifest = plugin.validManifest, manifest.panel != nil,
              let supervisor = supervisors[id], supervisor.state == .running else { return nil }
        if let topic {
            guard topicsApproved(id), topicContextProvider?(topic) != nil else { return nil }
        } else if manifest.permissions.topics, !todayApproved(id) {
            // A `topics` plugin's own page is Today's, only while approved with `today`.
            return nil
        }
        let key = PageKey(pluginID: id, topic: topic)
        if let host = pageHosts[key] { return host }
        let host = PluginPageHost(pluginID: id, topic: topic, folder: plugin.folder, manifest: manifest) { [weak self] payload in
            await self?.sendFromPanel(pluginID: id, topic: topic, payload: payload)
        }
        pageHosts[key] = host
        if topic != nil {
            topicPageOrder.removeAll { $0 == key }
            topicPageOrder.append(key)
            evictTopicPages(of: id, keeping: key)
        }
        return host
    }

    /// The topic pages of plugin `id` that exist now, by topic.
    func topicPageHosts(of id: String) -> [UUID: PluginPageHost] {
        var hosts: [UUID: PluginPageHost] = [:]
        for (key, host) in pageHosts where key.pluginID == id {
            if let topic = key.topic { hosts[topic] = host }
        }
        return hosts
    }

    /// The owner entered `topic` (`AppState.enterTopic`): its pages become the most recently entered.
    func topicEntered(_ topic: UUID) {
        let keys = topicPageOrder.filter { $0.topic == topic }
        topicPageOrder.removeAll { $0.topic == topic }
        topicPageOrder.append(contentsOf: keys)
    }

    /// Ends what every plugin runs for the topics `isGone` names: their programs are stopped and
    /// their stream pages torn down. `AppState.endGoneTopicAgents` calls it whenever a topic may
    /// have stopped being an open topic in a Space with Topics on (the thread list changed, a
    /// Space's Topics switch, a Space deleted, a topic closed).
    func endTopics(where isGone: (UUID) -> Bool) {
        for key in Array(pageHosts.keys) {
            if let topic = key.topic, isGone(topic) { tearDownPage(key) }
        }
        for supervisor in supervisors.values {
            for topic in supervisor.topicProgramPIDs.keys where isGone(topic) {
                supervisor.stopTopicProgram(topic: topic)
            }
        }
    }

    private func evictTopicPages(of id: String, keeping: PageKey) {
        var kept = topicPageOrder.filter { $0.pluginID == id && pageHosts[$0] != nil }
        while kept.count > Self.maxTopicPages {
            guard let victim = kept.first(where: { key in
                key != keeping && !(key.topic.map { topicIsShown?($0) ?? false } ?? false)
            }) else { return }
            tearDownPage(victim)
            kept.removeAll { $0 == victim }
        }
    }

    /// Tears down plugin `id`'s pages: its own and every topic's.
    private func tearDownPage(_ id: String) {
        for key in Array(pageHosts.keys) where key.pluginID == id { tearDownPage(key) }
    }

    private func tearDownPage(_ key: PageKey) {
        pageHosts.removeValue(forKey: key)?.tearDown()
        topicPageOrder.removeAll { $0 == key }
    }

    // MARK: - Approval

    /// Scans the plugin and finds its programs' paths (off the main thread) and remembers the
    /// result as what the approval sheet shows. `approve` only accepts exactly this.
    /// `resolve` finds a program's path; nil (the app) asks the login shell. Tests pass their own,
    /// so no login shell is ever started in a test.
    func prepareReview(_ id: String, resolve: (@Sendable (String) -> String?)? = nil) async -> Result<PluginReview, PluginError> {
        let folder = paths.pluginsDirectory.appending(path: id, directoryHint: .isDirectory)
        let result = await Task.detached {
            let scan = PluginScan.scan(folder: folder)
            if let resolve { return PluginReview.prepare(scan: scan) { resolve($0) } }
            let shell = LoginShell.path()
            // resolve() asks the login shell; it can take a few seconds per program.
            return PluginReview.prepare(scan: scan) { CommandBroker.resolve($0, loginShell: shell) }
        }.value
        switch result {
        case .success(let review): reviews[id] = review
        case .failure: reviews[id] = nil
        }
        return result
    }

    /// Approves what the sheet showed (`prepareReview`), if it is still exactly that: the files are
    /// scanned again, and a different fingerprint or different permissions throw
    /// `.changedWhileReviewing` (the sheet then loads the current version). Pins the command paths
    /// the sheet showed, creates the data folder (0700), installs the plugin's npm packages
    /// (`installPackages`), records the fingerprint and per-file hashes *after* the install,
    /// saves, and starts the plugin.
    ///
    /// The install writes node_modules, so the file watcher reports the plugin as changed while it
    /// runs. Those events queue a refresh in this plugin's queue (`enqueue`), so it can only run
    /// after this approval has finished; by then the recorded fingerprint is the post-install one,
    /// the refresh's fresh scan matches it (status `.approved`), and as `scans[id]` already holds
    /// that same fingerprint it doesn't restart the plugin either.
    ///
    /// `enabledSpaces` and `terminalSpaces` replace what was stored: a re-approval keeps nothing
    /// by itself (the sheet passes both, starting from the stored ones). `terminalSpaces` is
    /// stored only for a plugin whose manifest has `terminals`.
    func approve(_ id: String, expectedFingerprint: String, enabledSpaces: Set<UUID>,
                 terminalSpaces: Set<UUID> = [], developmentMode: Bool) async throws {
        try await enqueue(id) { [weak self] in
            try await self?.performApprove(id, expectedFingerprint: expectedFingerprint, enabledSpaces: enabledSpaces,
                                           terminalSpaces: terminalSpaces, developmentMode: developmentMode)
        }.value
    }

    private func performApprove(_ id: String, expectedFingerprint: String, enabledSpaces: Set<UUID>,
                                terminalSpaces: Set<UUID>, developmentMode: Bool) async throws {
        guard let review = reviews[id], review.fingerprint == expectedFingerprint else {
            throw PluginManagerError.changedWhileReviewing
        }
        let folder = paths.pluginsDirectory.appending(path: id, directoryHint: .isDirectory)
        guard isPluginFolder(folder) else { throw PluginManagerError.notInstalled(id) }
        guard review.missingCommands.isEmpty else { throw PluginManagerError.commandsNotFound(review.missingCommands) }
        let scan = await Task.detached { PluginScan.scan(folder: folder) }.value
        guard review.matches(scan), let manifest = scan.validManifest, case .success(let snapshot) = scan.files else {
            reviews[id] = nil
            await apply(scan, to: id, restart: false)
            throw PluginManagerError.changedWhileReviewing
        }
        for (name, path) in review.commandPaths.sorted(by: { $0.key < $1.key })
        where !PluginLaunch.isExecutableRegularFile(path) {
            throw PluginManagerError.commandMoved(name: name, path: path)
        }

        let dataFolder = paths.pluginsDataDirectory(id)
        try await Task.detached { try PluginInstaller.makeDataFolder(dataFolder) }.value

        // node_modules is part of the fingerprint, so the approval records the folder as it is
        // after installing (the check above compared the folder the sheet showed: before it).
        let (installed, installedSnapshot) = try await installPackages(id, folder: folder, review: review, before: scan,
                                                                       snapshot: snapshot)

        let approval = PluginApproval(
            fingerprint: installedSnapshot.fingerprint, permissions: manifest.permissions,
            commandPaths: review.commandPaths, enabledSpaces: enabledSpaces,
            terminalSpaces: manifest.permissions.terminals ? terminalSpaces : [], developmentMode: developmentMode,
            approvedAt: Date(), fileHashes: installedSnapshot.fileHashes)
        try setApproval(id, approval)
        reviews[id] = nil
        appendLog(id, "info", "approved")
        // A process of an earlier approval (re-review while running) gives way to a fresh one.
        stopSupervisor(id, reason: nil)
        await apply(installed, to: id, restart: false)
    }

    /// Part of `performApprove` (so it runs inside the plugin's queue). Deletes any node_modules
    /// the plugin shipped and installs its declared packages with the bundled Bun, outside the
    /// sandbox (`PluginPackages.install`: exactly the package.json and bun.lock the sheet showed,
    /// in a staging folder; frozen lockfile, no install scripts, npm registry only, minimal
    /// environment, 180 s limit). Returns the scan of the folder afterwards.
    ///
    /// Nothing to do (no packages, no node_modules): returns `before` as it is. Otherwise the
    /// running process (if any) is stopped first, since its packages are about to be replaced.
    /// Throws `.installFailed` when the install fails (node_modules is then gone, nothing is
    /// recorded, and the plugin shows as changed until it is approved again), and
    /// `.changedWhileReviewing` when anything outside node_modules differs from what the sheet
    /// showed once the install is done (e.g. edited while it ran).
    private func installPackages(_ id: String, folder: URL, review: PluginReview, before: PluginScan,
                                 snapshot: PluginFingerprint.Snapshot) async throws -> (PluginScan, PluginFingerprint.Snapshot) {
        let shipsNodeModules = snapshot.fileHashes.keys.contains(where: PluginPackages.isInTopLevelNodeModules)
            || (try? FileManager.default.attributesOfItem(atPath: folder.appending(path: "node_modules").path)) != nil
        guard !review.packages.packages.isEmpty || shipsNodeModules else { return (before, snapshot) }

        stopSupervisor(id, reason: "installing its packages")
        let count = review.packages.packages.count
        if count > 0 { appendLog(id, "info", "installing \(count) \(count == 1 ? "package" : "packages") with bun install") }
        let runtime = runtime
        let hostFolder = host.deletingLastPathComponent()
        let stagingRoot = paths.pluginInstallDirectory
        // install() deletes node_modules first, then runs Bun in a staging folder and moves the
        // result in; all of it off the main thread.
        // Only installs the package.json and bun.lock the sheet showed (same hashes).
        let expected = snapshot.fileHashes
        let result = await Task.detached {
            await PluginPackages.install(folder: folder, expectedFileHashes: expected, runtime: runtime,
                                         hostFolder: hostFolder, stagingRoot: stagingRoot)
        }.value
        // Bun's output, line by line, at most the last 100 lines.
        for line in result.output.split(whereSeparator: \.isNewline).suffix(100) {
            appendLog(id, result.succeeded ? "info" : "error", "bun install: " + line)
        }

        /// Leaves no unapproved packages behind, shows the plugin as it now is, and throws.
        func giveUp(_ error: PluginManagerError) async throws -> Never {
            _ = await Task.detached { PluginPackages.removeNodeModules(in: folder) }.value
            reviews[id] = nil
            await apply(await Task.detached { PluginScan.scan(folder: folder) }.value, to: id, restart: false)
            throw error
        }
        switch result.outcome {
        case .installed, .nothingToInstall: break
        case .filesChanged:
            appendLog(id, "warn", "not approved: its package.json or bun.lock changed during the review")
            try await giveUp(.changedWhileReviewing)
        case .failed:
            appendLog(id, "error", "not approved: \(result.message)")
            try await giveUp(.installFailed(result.message))
        }
        let after = await Task.detached { PluginScan.scan(folder: folder) }.value
        let installedSnapshot: PluginFingerprint.Snapshot
        switch after.files {
        case .success(let s): installedSnapshot = s
        case .failure(let error):
            // E.g. a package that contains a symbolic link.
            let message = "The installed packages can't be used: \(error.userMessage)."
            appendLog(id, "error", "not approved: \(message)")
            try await giveUp(.installFailed(message))
        }
        guard let manifest = after.validManifest, manifest.permissions == review.manifest.permissions,
              PluginPackages.sameOutsideNodeModules(snapshot.fileHashes, installedSnapshot.fileHashes) else {
            appendLog(id, "warn", "not approved: its files changed while its packages were installed")
            try await giveUp(.changedWhileReviewing)
        }
        if count > 0 { appendLog(id, "info", result.message.lowercased()) }
        return (after, installedSnapshot)
    }

    /// Switches a plugin on or off in one Space. Writes the approval; no new review needed.
    func setEnabled(_ id: String, space: UUID, _ on: Bool) {
        guard var approval = approvals[id] else { return }
        if on { approval.enabledSpaces.insert(space) } else { approval.enabledSpaces.remove(space) }
        saveQuietly(id, approval)
        reapply(id)
        frontDidChange()
        onSpacesChanged?()
        if !on { onSpaceSwitchedOff?(id, space) }
        // Its Terminals switch stops counting with it, but is kept: it counts again when the
        // Space is switched back on.
        if !on, approval.permissions.terminals, approval.terminalSpaces.contains(space) {
            onTerminalsSwitchedOff?(id, space)
        }
    }

    /// Switches a plugin's Terminals switch on or off in one Space (`PluginApproval.terminalSpaces`).
    /// Only for a plugin whose approval has `terminals`; anything else is ignored. It counts only
    /// while the Space itself is switched on (`terminalsAreOpen`); the stored value stays either way.
    func setTerminalsEnabled(_ id: String, space: UUID, _ on: Bool) {
        guard var approval = approvals[id], approval.permissions.terminals else { return }
        if on { approval.terminalSpaces.insert(space) } else { approval.terminalSpaces.remove(space) }
        saveQuietly(id, approval)
        reapply(id)
        onSpacesChanged?()
        if !on { onTerminalsSwitchedOff?(id, space) }
    }

    /// Development mode: while on, edited files restart the plugin instead of pausing it.
    /// Switching it on happens in the plugin's queue after a fresh scan, and only if the plugin is
    /// approved exactly as it is now (same fingerprint): otherwise it would run unreviewed changes.
    /// Switching it off pauses the plugin if its files differ from the approved ones.
    func setDevelopmentMode(_ id: String, _ on: Bool) {
        enqueue(id) { [weak self] in await self?.performSetDevelopmentMode(id, on) }
    }

    private func performSetDevelopmentMode(_ id: String, _ on: Bool) async {
        guard var approval = approvals[id], approval.developmentMode != on else { return }
        if on {
            let folder = paths.pluginsDirectory.appending(path: id, directoryHint: .isDirectory)
            let scan = await Task.detached { PluginScan.scan(folder: folder) }.value
            guard let current = approvals[id], scan.status(approval: current) == .approved,
                  scan.fingerprint == current.fingerprint else {
                appendLog(id, "warn", "development mode not switched on: the plugin changed since you approved it")
                await apply(scan, to: id, restart: false)
                return
            }
            scans[id] = scan
            approval = current
        }
        approval.developmentMode = on
        saveQuietly(id, approval)
        if let scan = scans[id] { await apply(scan, to: id, restart: false) }
    }

    /// Topics on in Spaces under another Claude account (`TopicScope.assistantSpacesToSwitchOff`):
    /// the bundled Assistant (`assistantID`) loses those Spaces' switches, Space and Terminals,
    /// exactly as if the owner had switched them off (its waiting approvals there are denied, its
    /// connection is told). Other plugins keep theirs (the spec names the Assistant only). Writes
    /// nothing when nothing changes. Not a lock: the owner may switch a Space on again by hand.
    func switchOffSpaces(_ spaces: Set<UUID>) {
        guard !spaces.isEmpty else { return }
        for (id, var approval) in approvals.sorted(by: { $0.key < $1.key }) where id == assistantID {
            let spacesOff = approval.enabledSpaces.intersection(spaces)
            let terminalsOff = approval.terminalSpaces.intersection(spaces)
            guard !spacesOff.isEmpty || !terminalsOff.isEmpty else { continue }
            approval.enabledSpaces.subtract(spaces)
            approval.terminalSpaces.subtract(spaces)
            saveQuietly(id, approval)
            appendLog(id, "info", "switched off in \(spacesOff.union(terminalsOff).count) Space(s) whose topics use another Claude account")
            reapply(id)
            frontDidChange()
            onSpacesChanged?()
            for space in spacesOff { onSpaceSwitchedOff?(id, space) }
            if approval.permissions.terminals {
                for space in terminalsOff.union(spacesOff) { onTerminalsSwitchedOff?(id, space) }
            }
        }
    }

    /// A Space was deleted: it can't be in any plugin's lists (Spaces, Terminals) any more.
    func spaceRemoved(_ space: UUID) {
        for (id, var approval) in approvals
        where approval.enabledSpaces.contains(space) || approval.terminalSpaces.contains(space) {
            approval.enabledSpaces.remove(space)
            approval.terminalSpaces.remove(space)
            saveQuietly(id, approval)
            reapply(id)
        }
    }

    /// Saves the state file with `approval` for `id` (nil removes it); the in-memory copy only
    /// changes when saving worked.
    private func setApproval(_ id: String, _ approval: PluginApproval?) throws {
        var next = approvals
        next[id] = approval
        do { try store.save(next) } catch { throw PluginManagerError.couldNotSave(error.localizedDescription) }
        approvals = next
        launchApprovals.set(next)
        update(id) { $0.approval = approval }
    }

    /// For switches in Settings: on a save error the change still applies for this session, and
    /// the error goes to the plugin's log.
    private func saveQuietly(_ id: String, _ approval: PluginApproval) {
        do {
            try setApproval(id, approval)
        } catch {
            approvals[id] = approval
            launchApprovals.set(approvals)
            appendLog(id, "error", error.localizedDescription)
        }
    }

    // MARK: - Adding and removing

    /// Copies a plugin folder into the plugins folder (see `PluginInstaller.add`) and returns its
    /// id. Async because copying (node_modules) can take a while; it runs off the main thread.
    func addPlugin(from folder: URL) async throws -> String {
        let pluginsDirectory = paths.pluginsDirectory
        let result = await Task.detached {
            Result { () throws(PluginInstaller.AddError) -> String in
                try PluginInstaller.add(from: folder, pluginsDirectory: pluginsDirectory)
            }
        }.value
        let id: String
        switch result {
        case .success(let value): id = value
        case .failure(let error): throw PluginManagerError.addFailed(error)
        }
        // Show it right away rather than waiting for the file watcher.
        try? await enqueue(id) { [weak self] in await self?.refresh(id, filesChanged: false) }.value
        return id
    }

    /// Replaces an installed plugin's folder with the shipped one (`PluginInstaller.update`) and
    /// rescans it; the scan then reports it as changed and the approval sheet asks again.
    func updatePlugin(_ id: String, from folder: URL) async throws {
        let pluginsDirectory = paths.pluginsDirectory
        let result = await Task.detached {
            Result { () throws(PluginInstaller.AddError) in
                try PluginInstaller.update(id: id, from: folder, pluginsDirectory: pluginsDirectory)
            }
        }.value
        if case .failure(let error) = result { throw PluginManagerError.addFailed(error) }
        try? await enqueue(id) { [weak self] in await self?.refresh(id, filesChanged: true) }.value
    }

    /// Stops the plugin, moves its folder and its data folder to the Trash, and forgets its
    /// approval. (The UI asks for confirmation first.)
    func remove(_ id: String) async throws {
        try await enqueue(id) { [weak self] in try await self?.performRemove(id) }.value
    }

    private func performRemove(_ id: String) async throws {
        debounces.removeValue(forKey: id)?.cancel()
        stopSupervisor(id, reason: "removed")
        let folder = paths.pluginsDirectory.appending(path: id, directoryHint: .isDirectory)
        let dataFolder = paths.pluginsDataDirectory(id)
        // trashItem moves a link itself, never what it points to.
        func trash(_ url: URL) async throws {
            try await Task.detached {
                guard (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil else { return }
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            }.value
        }
        // Forget the approval first: if trashing fails half-way, nothing is left approved.
        try setApproval(id, nil)
        reviews[id] = nil
        do { try await trash(folder) } catch {
            // Still there, now unapproved: show it that way.
            if let scan = scans[id] { await apply(scan, to: id, restart: false) }
            throw PluginManagerError.removeFailed(error.localizedDescription)
        }
        plugins.removeAll { $0.id == id }
        scans[id] = nil
        do { try await trash(dataFolder) } catch {
            throw PluginManagerError.removeFailed("the plugin is gone, but its data folder could not be moved: \(error.localizedDescription)")
        }
    }

    // MARK: - Rows and logs

    /// Changes the row for `id`, creating it if needed (rows stay sorted by id).
    private func update(_ id: String, _ change: (inout InstalledPlugin) -> Void) {
        if let index = plugins.firstIndex(where: { $0.id == id }) {
            change(&plugins[index])
            return
        }
        guard let scan = scans[id] else { return }
        var plugin = InstalledPlugin(id: id, folder: scan.folder, manifest: scan.manifest,
                                     status: scan.status(approval: approvals[id]), approval: approvals[id],
                                     snapshot: scan.snapshot)
        change(&plugin)
        plugins.append(plugin)
        plugins.sort { $0.id < $1.id }
    }

    private static let timeFormat = Date.FormatStyle(date: .omitted, time: .standard)

    /// A line in a plugin's log from elsewhere in the app (page scripts, the fill guard).
    /// Never pass page data or credentials.
    func log(_ id: String, _ level: String, _ message: String) {
        appendLog(id, level, message)
    }

    /// Records (or clears, with nil) why the plugin's page script isn't in pages. A new problem is
    /// also written to the log.
    func setPageProblem(_ id: String, _ problem: String?) {
        guard let plugin = plugin(id), plugin.pageProblem != problem else { return }
        update(id) { $0.pageProblem = problem }
        if let problem { appendLog(id, "error", "page script: \(problem)") }
    }

    private func appendLog(_ id: String, _ level: String, _ message: String) {
        guard let index = plugins.firstIndex(where: { $0.id == id }) else { return }
        let text = PluginText.block(message, max: 1000)
        plugins[index].logs.append("\(Date().formatted(Self.timeFormat)) \(level): \(text)")
        let extra = plugins[index].logs.count - Self.keptLogLines
        if extra > 0 { plugins[index].logs.removeFirst(extra) }
    }
}

/// One supervisor, for its own `makeProcess` closure (which has to exist before the supervisor
/// does), and how many processes it has launched. `@unchecked Sendable`: only touched on the main
/// thread (set right after the supervisor is made; read in blocks queued on the main queue).
private final class SupervisorRef: @unchecked Sendable {
    weak var supervisor: PluginSupervisor?
    var launches = 0
}

/// What plugins' programs (`permissions.programs`) get: whether they may start at all, and the
/// environment the app builds for them (`ProgramEnvironment`). Nothing comes from the app's own
/// environment except through these fields.
struct ProgramLaunchSettings: Sendable {
    /// False in a test or development copy (`ProgramPolicy.spawnAllowed`).
    let allowed: Bool
    let home: String
    let user: String
    let tmpdir: String
    /// Singularity's version, for `CLAUDE_AGENT_SDK_CLIENT_APP`.
    let appVersion: String
    /// The login shell's PATH. May block for seconds the first time: never call on the main actor.
    let loginPath: @Sendable () -> String

    /// The real values: the user's home folder and name, the login shell's PATH (`LoginShellPATH`:
    /// kept once found), the bundle's short version. `environment` is the app's own (it decides `allowed`).
    static func live(environment: [String: String] = ProcessInfo.processInfo.environment,
                     loginPath: @escaping @Sendable () -> String = { LoginShellPATH.value }) -> ProgramLaunchSettings {
        ProgramLaunchSettings(
            allowed: ProgramPolicy.spawnAllowed(environment: environment),
            home: FileManager.default.homeDirectoryForCurrentUser.path,
            user: NSUserName(),
            tmpdir: NSTemporaryDirectory(),
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            loginPath: loginPath)
    }

    /// `PluginProcess`'s `programEnvironment` for a plugin whose manifest lists `names` in
    /// `programEnv`. Called on a background thread when a program starts.
    func environment(allowed names: [String]) -> @Sendable ([String: String]) -> [String: String] {
        { [self] requested in
            ProgramEnvironment.make(home: home, user: user, loginPath: loginPath(), tmpdir: tmpdir,
                                    appVersion: appVersion, requested: requested, allowed: names)
        }
    }
}

/// The PATH the user's login shell sets up, as a terminal tab would have it (a Dock-started app
/// gets a minimal one): the plain login shell's entries, then those its interactive files add
/// (`CommandBroker.programPath`), so a program found only through `.zshrc` runs with it too.
/// Kept for the rest of the app run once a shell answered; while none has, every read asks again
/// (a slow shell at login must not leave the minimal PATH until relaunch) and gets the minimal one.
/// Blocks up to ~10 s: never read on the main actor.
enum LoginShellPATH {
    static let minimal = "/usr/bin:/bin:/usr/sbin:/sbin"

    static var value: String {
        if let known = cache.get() { return known }
        guard let found = CommandBroker.programPath(loginPath: { interactive in
            CommandBroker.loginPath(loginShell: LoginShell.path(), interactive: interactive)
        }) else { return minimal }
        cache.set(found)
        return found
    }

    private static let cache = LockedPATH()
}

/// The one PATH `LoginShellPATH` found, behind a lock (read from several background threads).
/// `@unchecked Sendable`: `value` is only touched while holding `lock`.
private final class LockedPATH: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    func get() -> String? { lock.withLock { value } }
    func set(_ path: String) { lock.withLock { value = path } }
}

/// Plugin id -> approval behind a lock, for the supervisors' background threads.
/// `@unchecked Sendable`: `value` is only touched while holding `lock`.
private final class LockedApprovals: @unchecked Sendable {
    private let lock = NSLock()
    private var value: [String: PluginApproval] = [:]
    func set(_ approvals: [String: PluginApproval]) { lock.withLock { value = approvals } }
    func get(_ id: String) -> PluginApproval? { lock.withLock { value[id] } }
}
