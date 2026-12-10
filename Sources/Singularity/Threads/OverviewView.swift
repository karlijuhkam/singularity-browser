import SingularityCore
import SwiftUI

/// The overview: every open loop across the Spaces, in one list (spec 2026-11-30, "The overview").
/// It fills the window beside the Space rail while the window's `showsOverview` is set; no web
/// view, no tab, nothing an agent can reach. Rows come from `OverviewModel` (plain text, cleaned);
/// every key goes through `OverviewModel.press`, and only while the list itself has the keyboard.
/// There are no answer buttons here: inbox entries are shown and lead to the inbox panel.
struct OverviewView: View {
    @Environment(AppState.self) private var state
    /// The window's undo manager: Edit → Undo (⌘Z) reopens a thread closed here.
    @Environment(\.undoManager) private var undoManager

    private enum Field: Hashable { case list, filter, edit }
    @FocusState private var focus: Field?

    var body: some View {
        @Bindable var model = state.overview
        let sections = model.sections()
        let outside = state.entriesOutsideThreads
        let selected = model.selectedID.flatMap { id in state.threads.threads.first { $0.id == id } }

        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                header(model: model)
                banners
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            // Needs you first (its threads), then the inbox entries in no thread's
                            // folder, then the other sections (spec, "Sections").
                            let needsYou = sections.filter { $0.section == .needsYou }
                            ForEach(needsYou) { section in sectionView(section, model: model) }
                            if !outside.isEmpty {
                                OverviewSectionHeader(title: "Not in a thread", count: outside.count)
                                ForEach(outside) { row in OverviewEntryRow(row: row) }
                            }
                            ForEach(sections.filter { $0.section != .needsYou }) { section in
                                sectionView(section, model: model)
                            }
                            if sections.isEmpty && outside.isEmpty {
                                Text(verbatim: model.filter.isEmpty ? OverviewModel.captureHint(state.settings.captureHotKey)
                                                                    : "No thread matches.")
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 24)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)
                    }
                    .onChange(of: model.selectedID) {
                        if let id = model.selectedID { proxy.scrollTo(id) }
                    }
                }
            }
            // The list takes the keyboard (a focusable container, so plain letters reach
            // `onKeyPress`). While a text field inside has it, the field gets the letters.
            .focusable()
            .focused($focus, equals: .list)
            .focusEffectDisabled()
            .onKeyPress(phases: .down) { press in handle(press) }

            if model.detailShown, let selected {
                Divider()
                OverviewDetail(thread: selected)
                    .frame(width: 340)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear {
            model.undoManager = undoManager
            focusSoon(.list)
        }
        .onDisappear { undoManager?.removeAllActions(withTarget: model) }
        .onChange(of: focus) { model.textFieldHasFocus = focus == .filter || focus == .edit }
        .onChange(of: model.filterShown) { focusSoon(model.filterShown ? .filter : .list) }
        .onChange(of: model.editing) { focusSoon(model.editing != nil ? .edit : .list) }
        // The palette opened over the overview (⌘K, P's picker) took the keyboard: give it back.
        .onChange(of: state.palette == nil) { if state.palette == nil, model.editing == nil { focusSoon(model.filterShown ? .filter : .list) } }
    }

    /// One turn of the run loop later: the view must be in the window before it can take the focus.
    private func focusSoon(_ field: Field) {
        DispatchQueue.main.async { focus = field }
    }

    // MARK: - Parts

    @ViewBuilder
    private func header(model: OverviewModel) -> some View {
        @Bindable var model = model
        HStack(spacing: 8) {
            Text("Overview")
                .font(Chrome.titleFont)
            Spacer()
            if model.filterShown || !model.filter.isEmpty {
                TextField("Filter", text: $model.filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                    .focused($focus, equals: .filter)
                    // Return keeps the filter and gives the keyboard back to the list.
                    .onSubmit { focusSoon(.list) }
                    .onExitCommand { model.escape() }
            }
        }
        // The window's title bar is an invisible strip at the top, where a click moves the window:
        // nothing to click is placed in it.
        .padding(.top, 36)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var banners: some View {
        // The default folder is made by the first capture: until then it is not a problem.
        if let missing = state.threads.folderMissing,
           missing.standardizedFileURL.path != state.paths.threadsDefaultDirectory.standardizedFileURL.path {
            OverviewBanner(text: "The threads folder isn't there: \(missing.path)",
                           action: ("Choose Folder…", { state.chooseThreadsFolder() }))
        }
        if let problem = state.threads.problem {
            OverviewBanner(text: problem) { state.threads.problem = nil }
        }
    }

    @ViewBuilder
    private func sectionView(_ section: OverviewSectionRows, model: OverviewModel) -> some View {
        if section.section == .closed {
            Button {
                model.closedFolded.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: model.closedFolded ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                    OverviewSectionHeader(title: section.title, count: section.rows.count)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            if !model.closedFolded {
                ForEach(section.rows) { row in rowView(row, model: model) }
            }
        } else {
            OverviewSectionHeader(title: section.title, count: section.rows.count + section.hidden)
            ForEach(section.rows) { row in rowView(row, model: model) }
            if section.hidden > 0 {
                Text(verbatim: "and \(section.hidden) more")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 16)
                    .padding(.vertical, 2)
            }
        }
    }

    private func rowView(_ row: OverviewRow, model: OverviewModel) -> some View {
        OverviewRowView(row: row, isSelected: row.id == model.selectedID,
                        editField: model.editing?.threadID == row.id ? editField(model: model) : nil)
            .id(row.id)
            .onTapGesture(count: 2) {
                model.selectedID = row.id
                model.press(.go)
            }
            .onTapGesture {
                model.selectedID = row.id
                focusSoon(.list)
            }
            .transition(.opacity)
    }

    /// The one-line field N and W open on the row.
    private func editField(model: OverviewModel) -> AnyView {
        @Bindable var model = model
        let prompt = if case .waitingOn = model.editing { "Waiting on (who or what)" } else { "Next step" }
        return AnyView(
            TextField(prompt, text: $model.editText)
                .textFieldStyle(.roundedBorder)
                .focused($focus, equals: .edit)
                .onSubmit { model.commitEdit() }
                .onExitCommand { model.cancelEdit() }
        )
    }

    // MARK: - Keys

    /// Plain keys only: anything with ⌘, ⌃ or ⌥ is the menus' (⌃⌘O, ⌃⌘⌫, ⌘Z).
    private func handle(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        let key: OverviewKey?
        switch press.key {
        case .upArrow: key = .up
        case .downArrow: key = .down
        case .return: key = .go
        case .space: key = .detail
        case .escape: key = .escape
        default:
            switch press.characters.lowercased() {
            case "k": key = .up
            case "j": key = .down
            case "x": key = .close
            case "n": key = .next
            case "w": key = .waitingOn
            case "m": key = .mine
            case "p": key = .place
            case "s": key = .snooze
            case "e": key = .openNote
            case "/": key = .filter
            default: key = nil
            }
        }
        guard let key else { return .ignored }
        return withAnimation(.easeOut(duration: 0.2)) { state.overview.press(key) } ? .handled : .ignored
    }
}

// MARK: - Rows

private struct OverviewSectionHeader: View {
    let title: String
    let count: Int

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(Chrome.sectionFont)
                .foregroundStyle(.secondary)
            Text(verbatim: String(count))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .padding(.top, 16)
        .padding(.bottom, 4)
    }
}

struct OverviewRowView: View {
    let row: OverviewRow
    let isSelected: Bool
    /// The N or W field, when this row is being edited.
    let editField: AnyView?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Circle()
                    .fill(row.colorHex.map { Color(hex: $0) } ?? Color.secondary.opacity(0.4))
                    .frame(width: 8, height: 8)
                // Untrusted: a thread's title is drawn as it is, never as Markdown.
                Text(verbatim: row.title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    if !row.place.isEmpty {
                        Text(verbatim: row.place)
                            .foregroundStyle(.secondary)
                    }
                    if let note = row.placeNote {
                        Text(verbatim: note)
                            .foregroundStyle(.tertiary)
                    }
                }
                .font(.system(size: 11))
                .lineLimit(1)
                .truncationMode(.middle)
                ForEach(Array(row.marks.enumerated()), id: \.offset) { _, mark in
                    TabAttentionMark(attention: mark)
                }
                // The row's state as plain words; only a state that means something gets a dot,
                // and none when the row's attention mark already says it.
                HStack(spacing: 4) {
                    if let dot = chipDot, row.marks.isEmpty {
                        StateDot(kind: dot)
                    }
                    Text(verbatim: row.chip)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(verbatim: row.age)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 34, alignment: .trailing)
            }
            if let editField {
                editField
                    .padding(.leading, 16)
            } else if let line = row.secondLine {
                Text(verbatim: line)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.leading, 16)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(isSelected ? Color.accentColor.opacity(0.16) : .clear,
                    in: RoundedRectangle(cornerRadius: Chrome.rowRadius, style: .continuous))
        .contentShape(Rectangle())
    }

    /// The dot before the chip's words: orange while the thread needs the owner, accent while
    /// something works on it; every other state is words only.
    private var chipDot: StateDot.Kind? {
        switch row.chipKind {
        case .needsYou: .needsYou
        case .working: .working
        case .agent, .mine, .waiting, .captured, .closed: nil
        }
    }
}

/// An inbox entry whose tab is in no thread's folder. Show opens the inbox panel, where it is
/// answered (as the Space home's Show does); nothing is answered here.
private struct OverviewEntryRow: View {
    @Environment(AppState.self) private var state
    let row: HomeOverview.WaitingRow

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(state.space(row.entry.spaceID).map { Color(hex: $0.colorHex) } ?? .secondary)
                .frame(width: 8, height: 8)
            Text(verbatim: row.title.isEmpty ? row.source : "\(row.source) · \(row.title)")
                .lineLimit(1)
                .truncationMode(.tail)
            Text(verbatim: row.line)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            // Not a default button, and it takes no keyboard focus: Return in the list is Go.
            Button("Show") { state.inbox.showPanel(takingFocus: true) }
                .controlSize(.small)
                .focusable(false)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }
}

/// A line across the top of the list: the folder missing, a close that failed.
private struct OverviewBanner: View {
    let text: String
    /// A button before OK: its title and what it does (the missing folder's Choose Folder…).
    var action: (title: String, run: () -> Void)?
    var dismiss: (() -> Void)?

    init(text: String, action: (title: String, run: () -> Void)? = nil, dismiss: (() -> Void)? = nil) {
        self.text = text
        self.action = action
        self.dismiss = dismiss
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.orange)
            Text(verbatim: text)
                .font(.system(size: 12))
                .lineLimit(2)
            Spacer()
            if let action {
                Button(action.title, action: action.run)
                    .controlSize(.small)
                    .focusable(false)
            }
            if let dismiss {
                Button("OK", action: dismiss)
                    .controlSize(.small)
                    .focusable(false)
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: Chrome.cardRadius, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }
}

/// The strip ⌃⌘⌫ leaves at the bottom of the window for a few seconds: "Closed “…” Undo".
struct ClosedThreadStrip: View {
    @Environment(AppState.self) private var state
    let strip: ClosedStrip

    var body: some View {
        HStack(spacing: 10) {
            Text(verbatim: "Closed “\(strip.title)”")
                .lineLimit(1)
                .truncationMode(.middle)
            Button("Undo") { state.overview.undoStrip() }
                .controlSize(.small)
                .focusable(false)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
        .padding(.bottom, 16)
    }
}
