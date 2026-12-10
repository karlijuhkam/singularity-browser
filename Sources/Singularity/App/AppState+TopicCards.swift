import AppKit
import SingularityCore

/// In memory, per run: what the topic plugin's card data remembers (`AppState+TopicCards`).
@MainActor
final class TopicCardMemory {
    /// What each (plugin, topic) was last sent by `onChange`, and the 4-a-second limit per plugin.
    var lastSent: [String: [UUID: JSONValue]] = [:]
    var gates: [String: TopicCards.ChangeGate] = [:]
    var waits: [String: [UUID: Task<Void, Never>]] = [:]
    /// The claude.ai connectors a topic plugin reported for each Space's account (R-2).
    var reportedConnectors: [UUID: [ReportedConnector]] = [:]
    /// The card being made per plugin and tab: asks meanwhile wait for it (one snapshot).
    var inFlight: [String: [UUID: Task<JSONValue?, Never>]] = [:]
    /// Tests only: a page's picture without a live web view (never renders a window).
    var snapshotOverride: ((UUID) async -> CGImage?)?
}

/// The data a plugin with `topics` draws its stream page's cards from (plan 2, Task 7):
/// `singularity.topic.items(topicID)`, `.card(tabID)`, `.stage(topicID, tabID)`,
/// `.context(topicID)`, `.resolvePath(topicID, path)` (inside the topic's read roots or not, R-41),
/// `.projectFiles(topicID)` (the project's CLAUDE.md files and its memory folder's text, Task 9F),
/// `.reportConnectors(topicID, list)` and `.onChange(cb)`.
///
/// Every request needs `topics` approved (`PluginManager.answerTopicRequest`) and an open topic in
/// a Space with Topics on (`topicProgramContext`, else "not a topic"). The tabs it reaches are the
/// ones its topic agent reaches (`topicTabIDs`, `TopicScope`), less what agents never see: notes,
/// homes, plugin pages and pages on a site the owner switched the plugin off for (as `topic_info`).
/// `items` and `card` also need a page of that topic the plugin shows (an existing page host;
/// never made here). Everything from a page or a terminal is untrusted and is cleaned
/// (`TopicCards`); the plugin's page must still draw it as text.
extension AppState {
    static let topicCardNotATopic = "not a topic"
    static let topicCardNoPage = "no page for this topic"
    /// `AgentToolbox.notInTopic`'s words: nothing about the tab, the same for every tab.
    static let topicCardNotInTopic = "That tab is not in this topic."

    func answerTopicRequest(pluginID: String, name: String, fields: [String: JSONValue]) async -> JSONValue {
        func refuse(_ why: String) -> JSONValue { .object(["ok": .bool(false), "error": .string(why)]) }
        func uuid(_ key: String) -> UUID? {
            guard case .string(let text)? = fields[key] else { return nil }
            return UUID(uuidString: text)
        }
        switch name {
        case "topic.items":
            guard let topic = uuid("topicID"), topicProgramContext(topic) != nil else { return refuse(Self.topicCardNotATopic) }
            guard plugins.showsTopicPage(pluginID, topic: topic) else { return refuse(Self.topicCardNoPage) }
            guard let items = topicCardItems(topic, pluginID: pluginID) else { return refuse(Self.topicCardNotATopic) }
            return .object(["ok": .bool(true), "items": TopicCards.itemsJSON(items)])
        case "topic.card":
            guard let tab = uuid("tabID"), let topic = shownTopic(of: tab, pluginID: pluginID) else {
                return refuse(Self.topicCardNotInTopic)
            }
            // The gates first, then the last answer: a tab that left the topic gets nothing kept.
            if let recent = plugins.recentTopicCard(pluginID, tab: tab) { return recent }
            // One card at a time per plugin and tab: asks that come while it is being made wait
            // for it (one snapshot), then pass the gates again as things are then.
            if let running = topicCards.inFlight[pluginID]?[tab] {
                let answer = await running.value
                guard shownTopic(of: tab, pluginID: pluginID) != nil, let answer else { return refuse(Self.topicCardNotInTopic) }
                return answer
            }
            let making = Task { @MainActor [weak self] () -> JSONValue? in
                guard let self, let card = await self.topicCard(tab, topic: topic, pluginID: pluginID) else { return nil }
                let answer: JSONValue = .object(["ok": .bool(true), "card": card])
                self.plugins.storeTopicCard(pluginID, tab: tab, answer: answer)
                return answer
            }
            topicCards.inFlight[pluginID, default: [:]][tab] = making
            let answer = await making.value
            topicCards.inFlight[pluginID]?[tab] = nil
            return answer ?? refuse(Self.topicCardNotInTopic)
        case "topic.stage":
            guard let topic = uuid("topicID"), topicProgramContext(topic) != nil else { return refuse(Self.topicCardNotATopic) }
            guard let tab = uuid("tabID"), topicCardItems(topic, pluginID: pluginID)?.contains(where: { $0.tabID == tab }) == true else {
                return refuse(Self.topicCardNotInTopic)
            }
            // A click on a card, but the plugin (which runs the topic's agent) may call this at any
            // time and the two can't be told apart: held to the Space policy and logged as
            // `topic_show` is (R-26), and an agent's selection (R-24), never the owner's: no
            // keyboard, nothing held handed back. The owner still has the native strip.
            guard let space = space(topicProgramContext(topic)?.spaceID ?? UUID()) else { return refuse(Self.topicCardNotATopic) }
            let started = Date()
            let client = "plugin " + (plugins.plugin(pluginID)?.validManifest?.name ?? pluginID)
            var request = AgentApprovals.Request(actor: client, action: "act in its topic", detail: "", url: nil,
                                                 spaceName: space.name, tabTitle: nil, text: nil)
            request.pluginID = pluginID
            request.topicID = topic
            let outcome = await approvals.check(AgentActionContext(kind: .topicTerminal, inOwnTopic: true),
                                                space: self.space(space.id) ?? space, request: request)
            func log(ok: Bool, result: String) {
                appendAgentLog(AgentLogEntry(client: client, tool: "topic.stage", tabID: tab, args: [:],
                                             decision: outcome.logValue, ok: ok, result: result,
                                             milliseconds: Int(Date().timeIntervalSince(started) * 1000)), spaceID: space.id)
            }
            if let refusal = outcome.refusal {
                log(ok: false, result: refusal)
                return refuse(refusal)
            }
            // As it is after the check: still this topic's tab.
            guard topicCardItems(topic, pluginID: pluginID)?.contains(where: { $0.tabID == tab }) == true else {
                log(ok: false, result: Self.topicCardNotInTopic)
                return refuse(Self.topicCardNotInTopic)
            }
            let shown = showTopicTab(tab, topic: topic) == .shown
            log(ok: true, result: shown ? "shown" : "remembered")
            return .object(["ok": .bool(true), "shown": .bool(shown)])
        case "topic.context":
            guard let topic = uuid("topicID"), let context = topicProgramContext(topic),
                  let space = space(context.spaceID),
                  let thread = threads.threads.first(where: { $0.id == topic }) else { return refuse(Self.topicCardNotATopic) }
            let cwd = topicWorkingFolder(topic, context: context, pluginID: pluginID)
            let fields: [String: JSONValue] = [
                "title": .string(InboxText.clean(thread.title, limit: TopicCards.titleLimit)),
                "spaceSlug": .string(space.slug),
                "connectors": .array(space.topicConnectors.map(JSONValue.string)),
                // Resolved by the app (R-37): the plugin's sandbox can't follow the owner's links.
                // Where the agent reads without a card is the app's to say (`topic.resolvePath`).
                "cwd": .string(TopicCards.resolvedPath(cwd) ?? cwd),
            ]
            return .object(["ok": .bool(true), "context": .object(fields)])
        case "topic.resolvePath":
            // R-41: only whether `path`, resolved by the app (symlinks followed), is inside one of
            // the topic's read roots (`TopicReadRoots`). Never a path: any failure is `false`.
            // Reads nothing in the file. Not logged.
            func inside(_ yes: Bool) -> JSONValue { .object(["ok": .bool(true), "inside": .bool(yes)]) }
            guard let topic = uuid("topicID"), let inputs = topicReadRootInputs(topic, pluginID: pluginID),
                  case .string(let path)? = fields["path"] else { return inside(false) }
            let answer = await Task.detached { () -> Bool in
                guard let resolved = TopicCards.resolvedPath(path) else { return false }
                return TopicReadRoots.make(inputs.withProjectMemory()).contains(resolved)
            }.value
            // As things are after the wait: still an open topic.
            guard topicProgramContext(topic) != nil else { return inside(false) }
            return inside(answer)
        case "topic.projectFiles":
            // Task 9F (the owner's approved widening): the text of the topic's project's CLAUDE.md
            // and .claude/CLAUDE.md and of its memory folder in the Space's account, read by the
            // app off the main actor under `TopicProjectFiles`' rules (regular files only, lstat
            // before open, the size caps, never through a link out of the folder). Empty for the
            // work folder. The text is untrusted, for the plugin to wrap, and is never logged.
            guard let topic = uuid("topicID"), let inputs = topicReadRootInputs(topic, pluginID: pluginID) else {
                return refuse(Self.topicCardNotATopic)
            }
            let files = await Task.detached { TopicProjectFiles.read(inputs) }.value
            // As things are after the wait: still an open topic.
            guard topicProgramContext(topic) != nil else { return refuse(Self.topicCardNotATopic) }
            return .object(["ok": .bool(true), "files": .array(files.map { file in
                .object(["name": .string(file.name), "text": .string(file.text)])
            })])
        case "topic.reportConnectors":
            guard let topic = uuid("topicID"), let context = topicProgramContext(topic) else { return refuse(Self.topicCardNotATopic) }
            guard case .array(let list)? = fields["connectors"] else { return refuse("connectors must be a list of {name, url}") }
            // Only well-formed entries, and no more than a few hundred are looked at.
            let given: [(name: String, url: String)] = list.prefix(500).compactMap { entry in
                guard case .object(let item) = entry, case .string(let url)? = item["url"] else { return nil }
                if case .string(let name)? = item["name"] { return (name, url) }
                return ("", url)
            }
            let kept = TopicCards.cleanConnectors(given)
            topicCards.reportedConnectors[context.spaceID] = kept
            return .object(["ok": .bool(true), "kept": .number(Double(kept.count))])
        default:
            return refuse("unknown request")
        }
    }

    /// The folder the topic's program starts in (`PluginProcess` names it the same way): the
    /// topic folder's project, else the topic's own work folder in the plugin's data folder,
    /// made when missing (R-39).
    func topicWorkingFolder(_ topic: UUID, context: ProgramTopicContext, pluginID: String) -> String {
        let dataURL = plugins.paths.pluginsDataDirectory(pluginID)
        let dataFolder = (try? PluginProcess.realPath(dataURL)) ?? dataURL.path
        return context.directory(home: NSHomeDirectory(), dataFolder: dataFolder, topicID: topic)
    }

    /// What `TopicReadRoots` is made of for `topic` as plugin `pluginID` runs it (R-39, R-40):
    /// its working folder, its own thread file, the Space account's folder, and the folders that
    /// stay closed (the plugin's data folder, the threads folder). nil when it isn't an open topic.
    func topicReadRootInputs(_ topic: UUID, pluginID: String) -> TopicReadRoots.Inputs? {
        guard let context = topicProgramContext(topic),
              let thread = threads.threads.first(where: { $0.id == topic }) else { return nil }
        let dataURL = plugins.paths.pluginsDataDirectory(pluginID)
        let dataFolder = (try? PluginProcess.realPath(dataURL)) ?? dataURL.path
        let cwd = topicWorkingFolder(topic, context: context, pluginID: pluginID)
        // Only with no project (or none that is a folder) does it start in the work folder.
        let usesWork = cwd == ProgramTopicContext.workFolder(dataFolder: dataFolder, topicID: topic)
        let account: String?
        switch context.configDirectory(home: NSHomeDirectory()) {
        case .some(.some(let folder)): account = folder
        case .some(.none): account = NSHomeDirectory() + "/.claude"
        case .none: account = nil
        }
        // The project's own Claude memory (spec 2026-12-10 item 3) is added by the caller off the
        // main actor (`Inputs.withProjectMemory`): finding it reads the disk (the cwd's git root).
        return TopicReadRoots.Inputs(
            cwd: cwd, workInData: usesWork ? "topics/" + topic.uuidString.lowercased() + "/work" : nil,
            threadFile: threads.folder.appending(path: thread.path).path, accountFolder: account,
            dataFolder: dataFolder, threadsFolder: threads.folder.path)
    }

    /// Read-only: the connectors a topic plugin last reported for the Space's account (names next
    /// to the Edit Space list's addresses). Empty until one reported.
    func reportedConnectors(spaceID: UUID) -> [(name: String, url: String)] {
        (topicCards.reportedConnectors[spaceID] ?? []).map { ($0.name, $0.url) }
    }

    // MARK: - The topic's items

    /// The topic's strip as plugin `pluginID` may know it: its topic agent's tabs (`topicTabIDs`),
    /// less what agents never see. nil when it isn't an open topic in a Space with Topics on.
    func topicCardItems(_ topic: UUID, pluginID: String) -> [TopicItem]? {
        guard let context = topicProgramContext(topic), let space = space(context.spaceID),
              let thread = threads.threads.first(where: { $0.id == topic }),
              case .resolved(_, let folderID) = thread.pointer,
              let allowed = topicTabIDs(topic, spaceID: space.id) else { return nil }
        return TopicRules.strip(folderID: folderID, space: space, board: threadFacts.board,
                                badges: topicMemory.badges[topic] ?? [:]).filter { item in
            guard allowed.contains(item.tabID), let tab = space.tab(item.tabID) else { return false }
            return topicCardMayShow(tab, in: space, pluginID: pluginID)
        }
    }

    /// Not hidden from agents (a note, a home, a plugin's page), and not on a site the owner
    /// switched the plugin off for (by the live address and the stored one, as the door does).
    private func topicCardMayShow(_ tab: BrowserTab, in space: Space, pluginID: String) -> Bool {
        guard !tab.isHiddenFromAgents else { return false }
        let addresses: [URL]
        switch tab.kind {
        case .web, .artifact: addresses = [web.existingController(tab.id)?.webView.url, tab.url].compactMap { $0 }
        case .terminal, .plugin, .note, .home: addresses = []
        }
        return !addresses.contains { PluginReach.siteIsOff(space, pluginID: pluginID, url: $0) }
    }

    /// The topic whose page the plugin shows and whose items hold `tab`, else nil.
    private func shownTopic(of tab: UUID, pluginID: String) -> UUID? {
        plugins.shownTopicPages(pluginID).first { topic in
            topicCardItems(topic, pluginID: pluginID)?.contains(where: { $0.tabID == tab }) == true
        }
    }

    // MARK: - A card

    /// A page: `{kind: "page", title, host, jpeg?}`; a terminal: `{kind: "terminal", title, state,
    /// rows}`. nil when the tab left the topic (or its page) while the picture was taken.
    private func topicCard(_ tabID: UUID, topic: UUID, pluginID: String) async -> JSONValue? {
        guard let item = topicCardItems(topic, pluginID: pluginID)?.first(where: { $0.tabID == tabID }),
              let tab = space(topicProgramContext(topic)?.spaceID ?? UUID())?.tab(tabID) else { return nil }
        let title = JSONValue.string(InboxText.clean(item.title, limit: TopicCards.titleLimit))
        switch tab.kind {
        case .terminal:
            let rows = terminalHandle(tabID).map { $0.isRunning ? $0.lastRows(TopicCards.terminalRows * 3) : [] } ?? []
            return .object([
                "kind": .string("terminal"), "title": title,
                "state": .string((item.board?.state ?? .unknown).rawValue),
                "rows": .array(TopicCards.cleanRows(rows).map(JSONValue.string)),
            ])
        case .web, .artifact:
            let image = await topicSnapshot(tabID)
            // As things are now, after the wait: still this topic's, still on its shown page.
            guard plugins.showsTopicPage(pluginID, topic: topic),
                  let now = topicCardItems(topic, pluginID: pluginID)?.first(where: { $0.tabID == tabID }),
                  let current = space(topicProgramContext(topic)?.spaceID ?? UUID())?.tab(tabID) else { return nil }
            let address = web.existingController(tabID)?.webView.url ?? current.url
            var card: [String: JSONValue] = [
                "kind": .string("page"),
                "title": .string(InboxText.clean(now.title, limit: TopicCards.titleLimit)),
                "host": .string(InboxText.clean(address?.host ?? "", limit: TopicCards.hostLimit)),
            ]
            if let image, let jpeg = await Self.fitJPEGOffMain(image) {
                card["jpeg"] = .string(jpeg.base64EncodedString())
            }
            return .object(card)
        case .plugin, .note, .home:
            return nil
        }
    }

    /// The page's picture as it is drawn now. Only a web view that already exists: a card never
    /// makes or loads a page. nil when there is none or WebKit can't draw it.
    private func topicSnapshot(_ tabID: UUID) async -> CGImage? {
        if let override = topicCards.snapshotOverride { return await override(tabID) }
        guard let controller = web.existingController(tabID),
              let image = try? await controller.webView.takeSnapshot(configuration: nil) else { return nil }
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    private nonisolated static func fitJPEGOffMain(_ image: CGImage) async -> Data? {
        await Task.detached(priority: .userInitiated) { TopicCards.fitJPEG(image) }.value
    }

    // MARK: - Change events

    /// Watches what the strips of the topics whose page a plugin shows are made of (the Spaces'
    /// tabs, the threads, the terminal board) and sends `topicChanged` when one changes, at most
    /// 4 a second per topic, the newest state last. Re-arms itself: `withObservationTracking`
    /// fires once per registration.
    func watchTopicStrips() {
        let strips = withObservationTracking {
            currentTopicStrips()
        } onChange: { [weak self] in
            Task { @MainActor in self?.watchTopicStrips() }
        }
        deliverTopicStrips(strips)
    }

    /// Per plugin with `topics`, per topic whose page it shows: the items JSON now.
    private func currentTopicStrips() -> [String: [UUID: JSONValue]] {
        // Read whatever happens, so a later change is seen even while no page is open now.
        _ = spaces
        _ = threads.threads
        _ = inbox.boardRevision
        var strips: [String: [UUID: JSONValue]] = [:]
        for pluginID in plugins.pluginsWithTopicCards() {
            for topic in plugins.shownTopicPages(pluginID) {
                guard let items = topicCardItems(topic, pluginID: pluginID) else { continue }
                strips[pluginID, default: [:]][topic] = TopicCards.itemsJSON(items)
            }
        }
        return strips
    }

    private func deliverTopicStrips(_ strips: [String: [UUID: JSONValue]]) {
        // Gone pages and stopped plugins: forget them (a page made again starts over).
        for (pluginID, sent) in topicCards.lastSent {
            for topic in sent.keys where strips[pluginID]?[topic] == nil {
                topicCards.lastSent[pluginID]?[topic] = nil
                topicCards.gates[pluginID]?.forget(topic)
                topicCards.waits[pluginID]?.removeValue(forKey: topic)?.cancel()
            }
        }
        for (pluginID, topics) in strips {
            for (topic, items) in topics where topicCards.lastSent[pluginID]?[topic] != items {
                offerTopicChange(pluginID, topic: topic, items: items)
            }
        }
    }

    private func offerTopicChange(_ pluginID: String, topic: UUID, items: JSONValue) {
        var gate = topicCards.gates[pluginID] ?? TopicCards.ChangeGate()
        let offer = gate.offer(topic, now: plugins.now())
        topicCards.gates[pluginID] = gate
        switch offer {
        case .sendNow:
            topicCards.lastSent[pluginID, default: [:]][topic] = items
            plugins.sendTopicChange(pluginID, topic: topic, items: items)
        case .later(let due):
            topicCards.waits[pluginID, default: [:]][topic] = Task { @MainActor [weak self] in
                let wait = max(0, due.timeIntervalSince(self?.plugins.now() ?? due))
                try? await Task.sleep(for: .milliseconds(Int(wait * 1000) + 5))
                guard !Task.isCancelled, let self else { return }
                self.topicCards.waits[pluginID]?[topic] = nil
                self.topicCards.gates[pluginID]?.sent(topic, now: self.plugins.now())
                // What the strip is now, if the page is still there and it differs from the last sent.
                guard self.plugins.pluginsWithTopicCards().contains(pluginID),
                      self.plugins.showsTopicPage(pluginID, topic: topic),
                      let items = self.topicCardItems(topic, pluginID: pluginID).map(TopicCards.itemsJSON),
                      self.topicCards.lastSent[pluginID]?[topic] != items else { return }
                self.topicCards.lastSent[pluginID, default: [:]][topic] = items
                self.plugins.sendTopicChange(pluginID, topic: topic, items: items)
            }
        case .alreadyWaiting:
            break
        }
    }
}
