import AppKit
import SingularityCore
import SwiftTerm
import WebKit

/// Topics as a focus mode entered from classic (spec 2026-12-07-topic-workspace-design.md, "Owner
/// correction: topics are a focus mode entered from classic"). Classic is home: a topic's folder
/// there has a Focus button, ⌃⌘T focuses the topic of the selected tab's folder (else the window's
/// last topic), and New Chat makes an untitled topic and focuses it. Every way in goes through
/// `enterFocus`, every way out (Back to Classic, ⌃⌘T, Topics off) through `leaveFocus`. The window's
/// mode is still `WindowMode.topics`; `setWindowMode` hides and restores the sidebar.
extension AppState {
    // MARK: - Classic: which folders are topics

    /// What a classic folder row shows for a topic on it: the chat glyph, the state dot, Focus.
    struct TopicFolderMark: Equatable {
        let topicID: UUID
        let kind: TopicGroupKind
    }

    /// The open topics of `space` by their folder, with the topic sidebar's group (who it waits on).
    func topicFolderMarks(in space: Space) -> [UUID: TopicFolderMark] {
        guard space.topicsEnabled else { return [:] }
        let groups = TopicRules.groups(TopicRules.topics(in: space, threads: threads.threads), space: space, facts: threadFacts)
        var marks: [UUID: TopicFolderMark] = [:]
        for group in groups {
            for topic in group.topics {
                guard case .resolved(_, let folderID) = topic.pointer else { continue }
                marks[folderID] = TopicFolderMark(topicID: topic.id, kind: group.kind)
            }
        }
        return marks
    }

    /// The open topic on `folderID` in `space`, if there is one.
    func topic(onFolder folderID: UUID, in space: Space) -> ThreadSummary? {
        TopicRules.topics(in: space, threads: threads.threads).first {
            $0.pointer == .resolved(spaceID: space.id, folderID: folderID)
        }
    }

    // MARK: - Going in

    /// The topic ⌃⌘T focuses from classic: the topic of the selected tab's folder, else the topic
    /// this window showed last in its Space, else none (⌃⌘T then does nothing). Nil in focus and
    /// in a Space with Topics off.
    func focusTarget(in windowID: UUID?) -> ThreadSummary.ID? {
        guard windowMode(in: windowID) == .classic, topicsAvailable(in: windowID),
              let space = shownSpace(in: windowID) else { return nil }
        if let tab = shownTab(in: windowID), let folder = topicFolder(holding: tab.id, in: space),
           let topic = topic(onFolder: folder, in: space) {
            return topic.id
        }
        return selectedTopic(in: windowID)?.id
    }

    /// The window shows `topicID` in focus: the topic is entered (its stage becomes the window's
    /// selected tab) and the window goes into topics, which hides the sidebar. `stage`: a tab of
    /// the topic to put on the stage (the classic tab the owner had selected in its folder).
    /// Only an open topic on a folder that exists, in a Space with Topics on.
    @discardableResult
    func enterFocus(_ topicID: UUID, in windowID: UUID?, stage: UUID? = nil) -> EnterTopicResult {
        guard topicProgramContext(topicID) != nil else { return .notATopic }
        if let stage {
            topicMemory.places[topicID, default: TopicPlace()].stageTabID = stage
            topicMemory.places[topicID]?.stageOpen = true
        }
        let result = enterTopic(topicID, in: windowID)
        guard result == .entered else { return result }
        setWindowMode(.topics, in: windowID)
        return result
    }

    /// A classic folder's Focus button (and ⌃⌘T on a tab of that folder): the folder's topic, with
    /// the selected tab on the stage when it is in that folder.
    func focusTopic(onFolder folderID: UUID, in windowID: UUID?) {
        guard let space = shownSpace(in: windowID), let topic = topic(onFolder: folderID, in: space) else { return }
        let selected = shownTab(in: windowID).flatMap { tab in
            topicFolder(holding: tab.id, in: space) == folderID ? tab.id : nil
        }
        enterFocus(topic.id, in: windowID, stage: selected)
    }

    // MARK: - Going out

    /// Back to Classic (the header's button, the stage note's, ⌃⌘T): the window is classic
    /// again with its sidebar as it was before focus, the topic's folder (and the folders around
    /// it) expanded, and the stage item selected. A tab in no topic the window was naming
    /// ("Not in this topic") stays selected instead: that is the tab the owner wants to look at.
    /// A stage item live in another window is not taken from it.
    func leaveFocus(in windowID: UUID?) {
        guard let id = windowID ?? frontWindowID, let index = windows.firstIndex(where: { $0.id == id }),
              windows[index].mode == .topics else { return }
        let topic = windowMode(in: id) == .topics ? selectedTopic(in: id) : nil
        let outside = outsideTab(in: id)
        let stage = stageTabID(in: id)
        // A chat box that hasn't taken the keyboard yet doesn't take it in classic.
        chatFocusTopic = nil
        setWindowMode(.classic, in: id)
        guard let topic, case .resolved(let spaceID, let folderID) = topic.pointer else { return }
        mutateSpace(spaceID) { space in
            var next: UUID? = folderID
            var seen = Set<UUID>()
            while let current = next, seen.insert(current).inserted,
                  let at = space.folders.firstIndex(where: { $0.id == current }) {
                space.folders[at].isExpanded = true
                next = space.folders[at].parentID
            }
        }
        guard outside == nil, let stage, space(spaceID)?.tab(stage) != nil else { return }
        if let shower = windowIDShowing(stage), shower != id { return }
        if isFront(id) {
            if selectedSpaceID == spaceID, space(spaceID)?.selectedTabID != stage { selectTab(stage) }
        } else {
            selectInBackground(stage, spaceID: spaceID, windowID: id)
        }
    }

    /// Focus ends in every window whose record is in topics but whose Space has Topics off (a Space
    /// switch, Topics switched off in Edit Space, a deleted Space): the record goes back to classic
    /// and the sidebar comes back as it was, as with Back to Classic. Without this the window would
    /// look classic but keep a hidden sidebar and come back in focus later. From `reconcileWindows`,
    /// which ends every change of Spaces and windows.
    func leaveFocusWhereTopicsOff() {
        let stuck = windows.filter { $0.mode == .topics && shownSpace(in: $0.id)?.topicsEnabled != true }.map(\.id)
        for id in stuck { leaveFocus(in: id) }
    }

    /// False while the keyboard is in a web view (a stage page, the stream page with its chat box),
    /// a terminal or a text field or view (its field editor), or anything inside one of those: the
    /// owner is typing there, and New Chat's late chat box must not take it (`takeChatFocus`).
    static func keyboardIsFree(firstResponder: NSResponder?) -> Bool {
        guard let responder = firstResponder else { return true }
        if responder is NSText { return false }
        var view = responder as? NSView
        while let current = view {
            if current is WKWebView || current is TerminalView || current is NSTextField { return false }
            view = current.superview
        }
        return true
    }

    // MARK: - ⌃⌘T

    /// The View menu's title for ⌃⌘T.
    func windowModeToggleTitle(in windowID: UUID?) -> String {
        windowMode(in: windowID) == .topics ? "Back to Classic" : "Focus on Topic"
    }

    /// ⌃⌘T is on in focus, and in classic when there is a topic to focus (`focusTarget`).
    func windowModeToggleEnabled(in windowID: UUID?) -> Bool {
        windowMode(in: windowID) == .topics || focusTarget(in: windowID) != nil
    }

    /// ⌃⌘T: out of focus, or into the topic `focusTarget` names (nothing without one).
    func toggleWindowMode(in windowID: UUID?) {
        if windowMode(in: windowID) == .topics {
            leaveFocus(in: windowID)
            return
        }
        guard let target = focusTarget(in: windowID), let space = shownSpace(in: windowID) else { return }
        if case .resolved(_, let folderID) = threads.threads.first(where: { $0.id == target })?.pointer,
           let tab = shownTab(in: windowID), topicFolder(holding: tab.id, in: space) == folderID {
            enterFocus(target, in: windowID, stage: tab.id)
        } else {
            enterFocus(target, in: windowID)
        }
    }

    // MARK: - New Chat

    /// New Chat is on while the window's Space has Topics on.
    func newChatAvailable(in windowID: UUID?) -> Bool {
        topicsAvailable(in: windowID)
    }

    /// The untitled topic's name: "New chat" and the time, e.g. "New chat 14:05". The agent
    /// renames it from the owner's first message (`topic_update`'s `title`).
    func newChatTitle(at date: Date) -> String {
        TopicToolRules.newChatTitle(at: date)
    }

    /// New Chat (sidebar, palette, ⇧⌥⌘N): an untitled topic in the window's Space at once (a
    /// folder and its file), then focus on it once the threads folder's scan lists it, with the
    /// keyboard in its chat box (`chatFocusTopic`). Nil when the Space has Topics off or the file
    /// couldn't be written (the folder made for it is removed again).
    @discardableResult
    func newChat(in windowID: UUID?) -> ThreadSummary.ID? {
        guard newChatAvailable(in: windowID) else { return nil }
        closeWelcome()
        return makeTopic(line: newChatTitle(at: threads.now()), in: windowID, entersFocus: true)
    }

    /// The stream column of `topicID` is in a window with its page: the chat box takes the keyboard
    /// when New Chat asked for it. The web view becomes the window's first responder (the window is
    /// not made key), and the page is asked to focus its box (it also does so by itself on load).
    /// True once done (or when there is nothing to do for this topic); false while the page's web
    /// view is not in a window yet (the caller tries again for a moment).
    @discardableResult
    func takeChatFocus(_ topicID: UUID, host: PluginPageHost) -> Bool {
        guard chatFocusTopic == topicID else { return true }
        guard let window = host.webView.window else { return false }
        chatFocusTopic = nil
        // Only while nobody has the keyboard yet (nothing, the window, the topic view): never from a
        // terminal, a page or a text field the owner clicked into while the page was on its way.
        let responder = window.firstResponder
        let inChatPage = (responder as? NSView).map { $0 === host.webView || $0.isDescendant(of: host.webView) } ?? false
        guard inChatPage || responder === window || Self.keyboardIsFree(firstResponder: responder) else { return true }
        window.makeFirstResponder(host.webView)
        host.post(.object(["type": .string("focus")]))
        return true
    }
}
