import SingularityCore
import SwiftUI

/// The topic view (spec 2026-12-07-topic-workspace-design.md, "Topic view"; since the owner's
/// correction a focus mode entered from classic, `AppState+Focus`): a per-window layout in the
/// page's place, like the overview; not a tab type. From the top:
/// - the header, `<Space> › <title>`, who it waits on, and Back to Classic (in focus) or Focus (in
///   classic, which shows the same view beside its sidebar since owner correction 2);
/// - the strip, one pill per item of the topic (`TopicStrip`);
/// - the body: the stream column (`TopicStreamSlot`) and, while the stage is open, the stage
///   beside it with the one live page or terminal.
///
/// **The stage and one place per tab.** The live view is the stage tab's existing pane
/// (`TabContentView`, as `ContentArea` hosts a lone tab), and it is mounted only while it is this
/// window's shown tab: the window's selected tab is the stage (`AppState+Topics`), so the one-place
/// rule and `HostedView` keep a web or terminal view in one window. When another window shows it,
/// this window draws a placeholder with a button that brings it here (`bringStageHere`).
///
/// No `.help()` anywhere here: the header sits in the window's title-bar strip (CLAUDE.md, Split
/// view), and the rest stays the same for consistency.
struct TopicView: View {
    @Environment(AppState.self) private var state
    @Environment(\.browserWindowID) private var windowID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Entering a topic and opening or closing the stage: one short movement, none under Reduce Motion.
    static let motion = Animation.easeInOut(duration: 0.18)

    var body: some View {
        if let topic = state.selectedTopic(in: windowID), let space = state.shownSpace(in: windowID) {
            let stageOpen = state.stageIsOpen(in: windowID)
            VStack(spacing: 0) {
                TopicHeader(topic: topic, space: space)
                TopicStrip(space: space)
                if state.topicTerminalsEndOnQuit(topic) {
                    TopicTerminalsEndNote(spaceID: space.id)
                }
                Divider()
                GeometryReader { body in
                    HStack(spacing: 0) {
                        TopicStreamSlot(topicID: topic.id)
                            .frame(width: TopicLayout.streamWidth(total: body.size.width, stageOpen: stageOpen))
                        if stageOpen {
                            Divider()
                            TopicStage(space: space)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                // Inserted inside an animated change, SwiftUI would fade it in by
                                // default; the live page appears at once and only the stream's
                                // width moves.
                                .transition(.identity)
                        }
                    }
                }
            }
            .background(.background)
            // The column's width moves, the live view is not rebuilt: no `.id` on the stage and no
            // fade (that would reload the page or flash blank).
            .animation(reduceMotion ? nil : Self.motion, value: stageOpen)
            .animation(reduceMotion ? nil : Self.motion, value: topic.id)
            // No Esc out of focus (owner's ruling): the ways out are Back to Classic and ⌃⌘T.
        } else {
            // Topics on and no topic picked (or none made yet): the one line that makes one.
            VStack(spacing: 12) {
                NewTopicField()
                    .frame(maxWidth: 420)
                Text(verbatim: "Write a ticket, a PR link or a few words.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let outside = state.outsideTab(in: windowID) {
                    // A tab in no topic was asked for with no topic open (⌘T, a Go to): never drawn
                    // nowhere without a word; the owner can look at it in classic.
                    Divider().frame(maxWidth: 420).padding(.vertical, 8)
                    Text(verbatim: InboxText.clean(outside.displayTitle, limit: 120) + " is not in a topic")
                        .foregroundStyle(.secondary)
                }
                // Focus with no topic (it was closed, "New Topic…", a Space switch): the way out
                // is always here, as the header's button is with a topic.
                Button("Back to Classic") { state.leaveFocus(in: windowID) }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.background)
        }
    }
}

/// The body's split, as numbers (tested): the stream fills the width while the stage is closed,
/// else takes 40 % of it, at least 320 pt (never more than the whole width).
enum TopicLayout {
    static let streamShare: CGFloat = 0.4
    static let streamMinimum: CGFloat = 320

    static func streamWidth(total: CGFloat, stageOpen: Bool) -> CGFloat {
        guard stageOpen else { return max(0, total) }
        return min(max(0, total), max(streamMinimum, (total * streamShare).rounded()))
    }
}

/// `<Space> › <title>` at the left, `waiting on: you / <name> / agent` and Back to Classic (focus)
/// or Focus (classic) at the right, from the thread file's holder and waiting-on. It is in the title-bar strip, where a click
/// on text drags the window; the button takes its click as the sidebar's navigation buttons do
/// there (no `.help()`: its overlay would eat the click).
private struct TopicHeader: View {
    @Environment(AppState.self) private var state
    @Environment(\.browserWindowID) private var windowID
    let topic: ThreadSummary
    let space: Space

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: InboxText.clean(space.name, limit: 60))
                .foregroundStyle(.secondary)
            Text(verbatim: "›")
                .foregroundStyle(.tertiary)
            Text(verbatim: InboxText.clean(topic.title, limit: 200))
                .fontWeight(.semibold)
                .lineLimit(1)
                .truncationMode(.tail)
 
            Spacer(minLength: 12)
            // The day's current item, in focus only (classic has it in the sidebar).
            if TodayNowLine.showsInHeader(state, windowID: windowID) {
                TodayNowLine()
                    .frame(maxWidth: 320)
            }
            Text(verbatim: "waiting on: " + Self.waitingOn(topic.fields))
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            // In focus: back to classic, the sidebar as it was, this topic still shown (also ⌃⌘T).
            // In classic's topic view: into focus on it (also ⌃⌘T).
            if state.windowMode(in: windowID) == .topics {
                Button("Back to Classic") { state.leaveFocus(in: windowID) }
                    .controlSize(.small)
            } else {
                Button("Focus") { state.enterFocus(topic.id, in: windowID) }
                    .controlSize(.small)
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 16)
        .frame(height: 34)
    }

    /// `you` for the owner (no holder, or `me`), the waiting-on name for `other` (else `others`),
    /// `agent` for an agent. Untrusted (the file can be written by anyone): cleaned, cut.
    static func waitingOn(_ fields: ThreadFields) -> String {
        switch (fields[.holder] ?? "me").trimmingCharacters(in: .whitespaces).lowercased() {
        case "agent": return "agent"
        case "other":
            let name = InboxText.clean(fields[.waitingOn] ?? "", limit: 40)
            return name.isEmpty ? "others" : name
        default: return "you"
        }
    }
}

/// The stage: the live page or terminal, or the placeholder when another window shows it.
private struct TopicStage: View {
    @Environment(AppState.self) private var state
    @Environment(\.browserWindowID) private var windowID
    let space: Space

    var body: some View {
        let stageID = state.stageTabID(in: windowID)
        ZStack(alignment: .topTrailing) {
            if let visitor = state.outsideTab(in: windowID) {
                // A tab in no topic was asked for (the inbox's Go to, the palette): the window stays
                // in topics; the owner chooses to look at it in classic or bring it into this topic.
                StageNote(title: visitor.displayTitle, line: "Not in this topic",
                          button: visitor.isFavorite ? nil : "Move to This Topic",
                          action: { state.moveOutsideTabIntoTopic(in: windowID) },
                          secondButton: "Back to Classic",
                          secondAction: { state.leaveFocus(in: windowID) })
            } else if let stageID, let tab = space.tab(stageID) {
                if state.stageShownElsewhere(in: windowID) {
                    ShownElsewhere(tab: tab)
                } else if state.shownTab(in: windowID)?.id == stageID {
                    // The same pane a lone tab gets in classic mode: no new hosting code.
                    TabContentView(tab: tab)
                } else {
                    // Not expected (a selection in topic mode goes on the stage:
                    // `followSelectionOntoStage`), but never a blank stage: name it and offer it.
                    StageNote(title: tab.displayTitle, line: "Not on the stage", button: "Show") {
                        state.putOnStage(stageID, in: windowID)
                    }
                }
            } else {
                StageNote(title: nil, line: "Nothing on the stage", button: nil) {}
            }
            Button {
                state.closeStage(in: windowID)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .background(.regularMaterial, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .padding(8)
        }
    }
}

/// R-8: the stage item is live in another window. Never another tab in its place.
private struct ShownElsewhere: View {
    @Environment(AppState.self) private var state
    @Environment(\.browserWindowID) private var windowID
    let tab: BrowserTab

    var body: some View {
        StageNote(title: tab.displayTitle, line: "Shown in another window", button: "Show Here") {
            state.bringStageHere(in: windowID)
        }
    }
}

/// A native note in the stage's place: the item's title (untrusted: cleaned), one line, a button.
private struct StageNote: View {
    let title: String?
    let line: String
    let button: String?
    let action: () -> Void
    var secondButton: String? = nil
    var secondAction: () -> Void = {}

    var body: some View {
        VStack(spacing: 12) {
            if let title {
                Text(verbatim: InboxText.clean(title, limit: 120))
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            Text(verbatim: line)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                if let secondButton { Button(secondButton, action: secondAction) }
                if let button { Button(button, action: action) }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The one line that makes a topic: Return calls `makeTopic(line:in:)` and empties the field once
/// the topic was made (a line that made nothing stays, so nothing typed is lost).
struct NewTopicField: View {
    @Environment(AppState.self) private var state
    @Environment(\.browserWindowID) private var windowID
    @State private var line = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("New topic", text: $line)
            .textFieldStyle(.roundedBorder)
            .focused($focused)
            // The palette's "New Topic…": at once when the line is there, else when it appears
            // (the request may be what switched the window into topic mode).
            .onChange(of: state.newTopicFocusPending) { takeFocusIfAsked() }
            .onAppear { takeFocusIfAsked() }
            .onSubmit {
                if state.makeTopic(line: line, in: windowID) != nil { line = "" }
            }
    }

    private func takeFocusIfAsked() {
        guard state.newTopicFocusPending else { return }
        // Next turn: the field must be in the window before it can take focus.
        DispatchQueue.main.async { if state.takeNewTopicFocus() { focused = true } }
    }
}
