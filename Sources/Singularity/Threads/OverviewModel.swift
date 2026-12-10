import Foundation
import Observation
import SingularityCore

/// A key the overview's list acts on (spec, "Keyboard"). The view turns key presses into these;
/// tests call `OverviewModel.press` with them directly, never with real key events.
enum OverviewKey: Equatable {
    case up, down, go, detail, close, next, waitingOn, mine, place, snooze, openNote, filter, escape
}

/// The one-line inline edit a row shows: N (`next`) or W (who or what it waits on).
enum OverviewEdit: Equatable {
    case next(UUID)
    case waitingOn(UUID)

    var threadID: UUID {
        switch self {
        case .next(let id), .waitingOn(let id): return id
        }
    }
}

/// What the state chip says, and whether it has a state dot.
enum OverviewChip: Equatable {
    case needsYou, working, agent, mine, waiting, captured, closed
}

/// One row of the overview, as plain text. Everything in it that came from a thread file (title,
/// `next`, "where I left off", the names a file carries) is untrusted: cleaned of control and
/// direction characters here and drawn with `Text(verbatim:)`, never as Markdown.
struct OverviewRow: Identifiable, Equatable {
    let id: UUID
    let title: String
    /// The Space's colour; nil when the thread has no Space.
    let colorHex: String?
    /// "🧾 Work › Firma invoices", "Work"; empty when there is no Space.
    let place: String
    /// Grey after the place: "folder gone", "Work — not found", "no place". nil when none.
    let placeNote: String?
    let chip: String
    let chipKind: OverviewChip
    /// The age of the last move: "now", "12 min", "5 h", "3 d".
    let age: String
    /// `next: …`, else the first line of "where I left off", else nil.
    let secondLine: String?
    /// The sidebar's marks of the folder's terminals that have one.
    let marks: [TabAttention]
    /// The file is over the size limit: listed by name only.
    let tooLarge: Bool
}

/// One visible section with its rows. `hidden` is Gone quiet's "and N more".
struct OverviewSectionRows: Identifiable, Equatable {
    let section: OverviewSection
    var id: OverviewSection { section }
    let title: String
    let rows: [OverviewRow]
    let hidden: Int
}

/// The strip ⌃⌘⌫ shows at the bottom of the window: "Closed “…” Undo".
struct ClosedStrip: Equatable {
    let id: UUID
    let title: String
}

/// The overview's own state: which row is selected, the detail pane, the filter, the inline edit,
/// and the closes ⌘Z can take back. One for the app (the overview has the keyboard in one window
/// at a time). In memory only; `lastTab` (the tab the owner was on last in each thread's folder)
/// too. Actions go to `AppState` (Go, E, P) or through `ThreadCenter` (every write).
@MainActor
@Observable
final class OverviewModel {
    @ObservationIgnored weak var state: AppState?
    /// The clock (tests fix it).
    @ObservationIgnored var now: () -> Date = Date.init

    var selectedID: UUID?
    /// The detail pane at the right (Space toggles it).
    var detailShown = false
    var filter = ""
    /// The filter field is shown (/ opens it; Esc with nothing typed closes it).
    var filterShown = false
    /// A text field (the filter, an N or W edit) has the keyboard: plain letters are its, not the list's.
    var textFieldHasFocus = false
    var editing: OverviewEdit?
    var editText = ""
    /// The Closed section is folded by default.
    var closedFolded = true
    /// Threads closed in this overview, the last one last: ⌘Z reopens it. Emptied when the overview is left.
    private(set) var undoStack: [UUID] = []
    private(set) var closedStrip: ClosedStrip?

    /// Per thread: the tab the owner was on last in its folder (`AppState.noteThreadTab`).
    @ObservationIgnored var lastTab: [UUID: UUID] = [:]
    /// The thread last gone to with Go (⌃⌘⌫ prefers it when several share a folder).
    @ObservationIgnored var lastGo: UUID?
    /// The last write a key started; tests await it.
    @ObservationIgnored var lastAction: Task<Void, Never>?
    /// The window's undo manager, set by the view, so Edit → Undo (⌘Z) reopens a closed thread.
    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored private var stripTimer: Task<Void, Never>?
    @ObservationIgnored private var focusTask: Task<Void, Never>?

    /// How long the ⌃⌘⌫ strip stays.
    static let stripSeconds: Double = 8
    static let snoozeDays = 7

    // MARK: - Opening and leaving

    /// The overview came on screen: no filter, no edit, and the top row selected (so the first
    /// key acts on a row the owner can see highlighted).
    func opened() {
        filter = ""
        filterShown = false
        editing = nil
        textFieldHasFocus = false
        let ids = orderedIDs(sections())
        if selectedID == nil || !ids.contains(selectedID!) { selectedID = ids.first }
    }

    func left() {
        editing = nil
        filter = ""
        filterShown = false
        textFieldHasFocus = false
        undoStack.removeAll()
        undoManager?.removeAllActions(withTarget: self)
        focusTask?.cancel()
    }

    /// Selects the thread at `path` once the folder has been read with it in (a just-captured
    /// thread is not listed until the next look).
    func focus(path: String) {
        focusTask?.cancel()
        focusTask = Task { [weak self] in
            for _ in 0..<50 {
                guard let self, let threads = self.state?.threads else { return }
                if let thread = threads.threads.first(where: { $0.path == path }) {
                    self.selectedID = thread.id
                    return
                }
                await threads.rescan()
                if Task.isCancelled { return }
                if threads.threads.contains(where: { $0.path == path }) { continue }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    // MARK: - What is shown

    /// The threads the filter lets through (all without one): fuzzy on title, `next` and place.
    func filtered(_ threads: [ThreadSummary]) -> [ThreadSummary] {
        let query = filter.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, let state else { return threads }
        let threshold = query.count * 200 - 100
        return threads.filter { thread in
            let place = Self.placeText(thread, spaces: state.spaces)
            let candidates = [thread.title, thread.fields[.next] ?? "", place.place, place.note ?? ""]
            guard let score = FuzzyMatcher.bestScore(query, in: candidates) else { return false }
            return score >= threshold
        }
    }

    /// The sections with their rows, for the current filter.
    func sections() -> [OverviewSectionRows] {
        guard let state else { return [] }
        let now = now()
        let facts = state.threadFacts
        let groups = ThreadRules.sections(filtered(state.threads.threads), spaces: state.spaces, facts: facts, now: now)
        let attention = state.inbox.inbox.tabAttention
        return groups.map { group in
            OverviewSectionRows(section: group.section, title: Self.title(group.section),
                                rows: group.threads.map { row($0, state: state, facts: facts, attention: attention, now: now) },
                                hidden: group.hidden)
        }
    }

    /// The rows in keyboard order (the Closed section only while unfolded).
    func orderedIDs(_ sections: [OverviewSectionRows]) -> [UUID] {
        sections.filter { $0.section != .closed || !closedFolded }.flatMap { $0.rows.map(\.id) }
    }

    func row(_ thread: ThreadSummary, state: AppState, facts: ThreadFacts, attention: [UUID: TabAttention], now: Date) -> OverviewRow {
        let space: Space? = state.threadSpaceID(thread).flatMap { state.space($0) }
        let threadState = ThreadRules.state(fields: thread.fields, pointer: thread.pointer, space: space, facts: facts)
        let captured = ThreadRules.isCapturedUnsorted(fields: thread.fields, pointer: thread.pointer, title: thread.title)
        let chip = Self.chip(threadState, captured: captured, now: now)
        let place = Self.placeText(thread, spaces: state.spaces)
        let tabIDs = state.threadTabIDs(thread)
        let marks = space.map { space in
            tabIDs.filter { space.tab($0)?.isTerminal == true }.compactMap { attention[$0] }
        } ?? []
        let tooLarge = state.threads.tooLarge.contains(thread.id)
        return OverviewRow(
            id: thread.id, title: Self.clean(thread.title, limit: 300), colorHex: space?.colorHex,
            place: place.place, placeNote: place.note, chip: chip.text, chipKind: chip.kind,
            age: Self.age(ThreadRules.lastMove(fields: thread.fields, modified: thread.modified), now: now),
            secondLine: tooLarge ? "too large to read" : Self.secondLine(thread),
            marks: Array(marks.prefix(6)), tooLarge: tooLarge)
    }

    // MARK: - Text (pure, tested)

    static func title(_ section: OverviewSection) -> String {
        switch section {
        case .needsYou: return "Needs you"
        case .goneQuiet: return "Gone quiet"
        case .captured: return "Captured"
        case .mine: return "Mine"
        case .withAgents: return "With agents"
        case .waitingOnOthers: return "Waiting on others"
        case .noPlace: return "No place"
        case .closed: return "Closed"
        }
    }

    /// Untrusted text on one line: control, format and direction characters out, cut at `limit`.
    static func clean(_ text: String, limit: Int) -> String {
        InboxText.clean(text, limit: limit)
    }

    /// The state chip: `needs you 2`, `agent working`, `agent · done 2 h`, `mine`,
    /// `waiting on Mari`, `captured`.
    static func chip(_ state: ThreadState, captured: Bool, now: Date) -> (text: String, kind: OverviewChip) {
        if captured, state != .closed { return ("captured", .captured) }
        switch state {
        case .closed: return ("closed", .closed)
        case .needsYou(let count): return ("needs you \(count)", .needsYou)
        case .agentWorking: return ("agent working", .working)
        case .mine: return ("mine", .mine)
        case .agent(let row):
            switch row?.state {
            case .done?: return ("agent · done \(age(row!.since, now: now))", .agent)
            case .idle?: return ("agent · idle", .agent)
            case .waiting?: return ("agent · waiting", .agent)
            default: return ("agent", .agent)
            }
        case .waitingOn(let who):
            guard let who, !clean(who, limit: 60).isEmpty else { return ("waiting", .waiting) }
            return ("waiting on \(clean(who, limit: 60))", .waiting)
        }
    }

    /// The empty overview's hint: the capture chord as the menus write it ("⌃⌥Space"), or
    /// "the capture shortcut" when it is off or can't be read.
    static func captureHint(_ setting: String?) -> String {
        guard let text = setting?.trimmingCharacters(in: .whitespaces), !text.isEmpty,
              KeyChord.hotKey(text) != nil else { return "No open threads. The capture shortcut captures one from anywhere." }
        let symbols = ["control": "⌃", "ctrl": "⌃", "option": "⌥", "alt": "⌥", "opt": "⌥",
                       "shift": "⇧", "command": "⌘", "cmd": "⌘"]
        let parts = text.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        let chord = parts.map { symbols[$0.lowercased()] ?? $0 }.joined()
        return "No open threads. \(chord) captures one from anywhere."
    }

    /// "now" (under a minute), "12 min", "5 h", "3 d".
    static func age(_ date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        switch seconds {
        case ..<60: return "now"
        case ..<3600: return "\(seconds / 60) min"
        case ..<86_400: return "\(seconds / 3600) h"
        default: return "\(seconds / 86_400) d"
        }
    }

    /// The place: "<emoji> <Space> › <folder>" when the pointer resolves; the Space with a grey
    /// "folder gone"; a grey "<name> — not found" or "no place".
    static func placeText(_ thread: ThreadSummary, spaces: [Space]) -> (place: String, note: String?) {
        func spaceName(_ space: Space) -> String {
            clean((space.icon.map { $0 + " " } ?? "") + space.name, limit: 80)
        }
        switch thread.pointer {
        case .resolved(let spaceID, let folderID):
            guard let space = spaces.first(where: { $0.id == spaceID }) else { return ("", "no place") }
            let folder = space.folder(folderID).map { clean($0.name, limit: 80) } ?? ""
            return ("\(spaceName(space)) › \(folder)", nil)
        case .spaceOnly(let spaceID, let folderGone):
            guard let space = spaces.first(where: { $0.id == spaceID }) else { return ("", "no place") }
            return (spaceName(space), folderGone ? "folder gone" : nil)
        case .noPlace(let named):
            if let named, !clean(named, limit: 80).isEmpty { return ("", "\(clean(named, limit: 80)) — not found") }
            return ("", "no place")
        }
    }

    /// `next: …` when set; else the first line of "where I left off" that isn't its stamp line.
    static func secondLine(_ thread: ThreadSummary) -> String? {
        if let next = thread.fields[.next], !clean(next, limit: 300).isEmpty {
            return "next: " + clean(next, limit: 300)
        }
        guard let leftOff = thread.leftOff else { return nil }
        for line in leftOff.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.isEmpty || isStampLine(text) { continue }
            let cleaned = clean(text, limit: 300)
            if !cleaned.isEmpty { return cleaned }
        }
        return nil
    }

    /// `*<date, time> · written by Singularity*`.
    static func isStampLine(_ line: String) -> Bool {
        line.hasPrefix("*") && line.hasSuffix("*") && line.contains("written by Singularity")
    }

    // MARK: - Keys

    /// A key pressed while the list has the keyboard. false: not the list's (a text field has
    /// the keyboard, or an edit is open), and nothing happened.
    @discardableResult
    func press(_ key: OverviewKey) -> Bool {
        guard editing == nil, !textFieldHasFocus else { return false }
        if key == .escape { escape(); return true }
        if key == .filter { filterShown = true; return true }
        let ids = orderedIDs(sections())
        if selectedID == nil || !ids.contains(selectedID!) {
            // No row highlighted (the list changed under it): highlight the top one, and let only
            // moving keys go on. X, M, S or Go never act on a row the owner didn't see selected.
            selectedID = ids.first
            guard key == .up || key == .down || key == .detail else { return true }
        }
        switch key {
        case .up, .down:
            guard !ids.isEmpty else { return true }
            let index = selectedID.flatMap { ids.firstIndex(of: $0) } ?? 0
            let next = key == .up ? max(0, index - 1) : min(ids.count - 1, index + 1)
            selectedID = ids[next]
            return true
        case .detail:
            detailShown.toggle()
            return true
        default:
            break
        }
        guard let id = selectedID, let state, let thread = state.threads.threads.first(where: { $0.id == id }) else { return true }
        switch key {
        case .go: lastAction = state.goToThread(id)
        case .close: close(id, ids: ids)
        case .next: beginEdit(.next(id), text: thread.fields[.next] ?? "")
        case .waitingOn: beginEdit(.waitingOn(id), text: thread.fields[.waitingOn] ?? "")
        case .mine: write(ThreadPatch(set: [.holder: "me"], remove: [.waitingOn]), to: id)
        case .place: state.chooseThreadPlace(id)
        case .snooze:
            let until = now().addingTimeInterval(Double(Self.snoozeDays) * 86_400)
            // Not a move (spec, the stale rule): `moved` stays as it was.
            write(ThreadPatch(set: [.snoozedUntil: Self.stamp(until)]), to: id, stampsMoved: false)
        case .openNote: state.openThreadAsNote(id)
        case .up, .down, .detail, .filter, .escape: break
        }
        return true
    }

    /// Esc: an open edit is cancelled; else the filter is cleared (and closed); else the overview
    /// goes back to the window's Space.
    func escape() {
        if editing != nil {
            cancelEdit()
        } else if filterShown || !filter.isEmpty {
            filter = ""
            filterShown = false
            textFieldHasFocus = false
        } else {
            state?.leaveOverview()
        }
    }

    // MARK: - Inline edits (N, W)

    private func beginEdit(_ edit: OverviewEdit, text: String) {
        editing = edit
        editText = Self.clean(text, limit: 300)
    }

    func cancelEdit() {
        editing = nil
        editText = ""
        textFieldHasFocus = false
    }

    /// Return in the inline field: saves the one line. An empty `next` removes it; W always makes
    /// the holder `other` (with the line as who or what, when there is one).
    func commitEdit() {
        guard let edit = editing else { return }
        let line = Self.clean(editText, limit: 300)
        editing = nil
        editText = ""
        textFieldHasFocus = false
        switch edit {
        case .next(let id):
            write(line.isEmpty ? ThreadPatch(remove: [.next]) : ThreadPatch(set: [.next: line]), to: id)
        case .waitingOn(let id):
            write(line.isEmpty ? ThreadPatch(set: [.holder: "other"], remove: [.waitingOn])
                               : ThreadPatch(set: [.holder: "other", .waitingOn: line]), to: id)
        }
    }

    // MARK: - Writing

    private func write(_ patch: ThreadPatch, to id: UUID, stampsMoved: Bool = true) {
        guard let threads = state?.threads else { return }
        lastAction = Task { await threads.apply(patch, to: id, stampsMoved: stampsMoved) }
    }

    // MARK: - Close and undo

    /// X: closes the thread (into `Closed/`). The selection moves to the next row; ⌘Z reopens it.
    private func close(_ id: UUID, ids: [UUID]) {
        guard let state, let thread = state.threads.threads.first(where: { $0.id == id }),
              (thread.fields[.status] ?? "open").lowercased() != "closed",
              !state.threads.tooLarge.contains(id) else { return } // a file too large to read is never written
        let threads = state.threads
        lastAction = Task { [weak self] in
            await threads.close(id)
            // Only a close that happened (the file is in Closed/ now) moves the selection on and
            // can be taken back; a failed one says so in `threads.problem`.
            guard let self, threads.threads.first(where: { $0.id == id })?.path
                .hasPrefix(ThreadFolder.closedFolder + "/") == true else { return }
            if self.selectedID == id, let index = ids.firstIndex(of: id) {
                let rest = ids.filter { $0 != id }
                self.selectedID = rest.isEmpty ? nil : rest[min(index, rest.count - 1)]
            }
            self.undoStack.append(id)
            if let undoManager = self.undoManager {
                undoManager.registerUndo(withTarget: self) { model in
                    MainActor.assumeIsolated { model.undoClose() }
                }
                undoManager.setActionName("Close Thread")
            }
        }
    }

    /// ⌘Z in the overview: reopens the thread closed last (moved back out of `Closed/`).
    func undoClose() {
        guard let id = undoStack.popLast(), let threads = state?.threads else { return }
        selectedID = id
        let previous = lastAction
        lastAction = Task {
            await previous?.value // the close must be done before it is taken back
            await threads.reopen(id)
        }
    }

    // MARK: - The ⌃⌘⌫ strip

    func showClosedStrip(id: UUID, title: String) {
        closedStrip = ClosedStrip(id: id, title: Self.clean(title, limit: 120))
        stripTimer?.cancel()
        stripTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.stripSeconds))
            guard !Task.isCancelled else { return }
            self?.closedStrip = nil
        }
    }

    /// The strip's Undo: reopens that thread and takes the strip away.
    func undoStrip() {
        guard let strip = closedStrip, let threads = state?.threads else { return }
        closedStrip = nil
        stripTimer?.cancel()
        let previous = lastAction
        lastAction = Task {
            await previous?.value
            await threads.reopen(strip.id)
        }
    }

    /// ISO 8601 with the zone's offset, as every app write stamps it.
    static func stamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = .current
        return formatter.string(from: date)
    }
}
