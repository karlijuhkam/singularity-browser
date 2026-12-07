import SingularityCore
import SwiftUI

/// The pane at the right of the overview for the selected thread (Space shows and hides it): its
/// fields, "Where I left off" in full, the owner's own text as plain text (never rendered as
/// Markdown: the file is untrusted, and the note editor is a tab), the open tabs and terminals of
/// its folder by name, and a button for each key. No button here is a default button or takes the
/// keyboard, so Return in the list stays Go.
struct OverviewDetail: View {
    @Environment(AppState.self) private var state
    let thread: ThreadSummary

    /// The file's text after its frontmatter, read off the main actor; nil until read.
    @State private var body_: String?

    var body: some View {
        let model = state.overview
        let tooLarge = state.threads.tooLarge.contains(thread.id)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(verbatim: OverviewModel.clean(thread.title, limit: 300))
                    .font(.system(size: 15, weight: .semibold))
                    .padding(.top, 36) // below the window's title-bar strip
                    .textSelection(.enabled)

                buttons(model: model, tooLarge: tooLarge)

                if tooLarge {
                    Text("This file is too large to read.")
                        .foregroundStyle(.secondary)
                } else {
                    fields
                    if let leftOff = thread.leftOff, !leftOff.isEmpty {
                        block("Where I left off", OverviewDetail.cleanBlock(leftOff))
                    }
                    if let body_, !body_.isEmpty {
                        block("Notes", body_)
                    }
                }
                tabs
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: "\(thread.id)|\(thread.path)|\(thread.modified.timeIntervalSince1970)") {
            body_ = nil
            guard !tooLarge, let file = ThreadFolder.file(thread.path, root: state.threads.folder) else { return }
            body_ = await Task.detached(priority: .userInitiated) { OverviewDetail.readBody(file) }.value
        }
    }

    // MARK: - Parts

    private func buttons(model: OverviewModel, tooLarge: Bool) -> some View {
        let editing = model.editing != nil
        // Each button does what its key does (the keys are in the titles' help).
        return FlowRow {
            detailButton("Go", "Return") { model.press(.go) }
            detailButton("Close", "X") { model.press(.close) }
                .disabled(tooLarge)
            detailButton("Next…", "N") { model.press(.next) }
                .disabled(tooLarge)
            detailButton("Waiting on…", "W") { model.press(.waitingOn) }
                .disabled(tooLarge)
            detailButton("Mine", "M") { model.press(.mine) }
                .disabled(tooLarge)
            detailButton("Attach to…", "P") { model.press(.place) }
                .disabled(tooLarge)
            detailButton("Not now", "S") { model.press(.snooze) }
                .disabled(tooLarge)
            detailButton("Open as Note", "E") { model.press(.openNote) }
            // A thread that has a Space and is not a topic yet (the folder is made if it has none).
            if hasSpace, thread.fields[.topic] != "true" {
                detailButton("Make Topic", "Make this thread a topic") { state.makeTopic(fromThread: thread.id) }
                    .disabled(tooLarge)
            }
        }
        .disabled(editing)
    }

    private var hasSpace: Bool {
        switch thread.pointer {
        case .resolved, .spaceOnly: true
        case .noPlace: false
        }
    }

    private func detailButton(_ title: String, _ key: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .controlSize(.small)
            .focusable(false)
            .help(key)
    }

    @ViewBuilder
    private var fields: some View {
        let place = OverviewModel.placeText(thread, spaces: state.spaces)
        VStack(alignment: .leading, spacing: 3) {
            field("Place", [place.place, place.note].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
            field("Holder", thread.fields[.holder] ?? "me")
            field("Waiting on", thread.fields[.waitingOn])
            field("Next", thread.fields[.next])
            field("Status", thread.fields[.status] ?? "open")
            field("Created", thread.fields[.created])
            field("Moved", thread.fields[.moved])
            field("Not now until", thread.fields[.snoozedUntil])
            field("Closed", thread.fields[.closed])
            field("File", thread.path)
        }
        .font(.system(size: 12))
    }

    @ViewBuilder
    private func field(_ name: String, _ value: String?) -> some View {
        if let value, !OverviewModel.clean(value, limit: 300).isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(name)
                    .foregroundStyle(.secondary)
                    .frame(width: 92, alignment: .leading)
                Text(verbatim: OverviewModel.clean(value, limit: 300))
                    .textSelection(.enabled)
            }
        }
    }

    private func block(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(verbatim: text)
                .font(.system(size: 12))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var tabs: some View {
        let ids = state.threadTabIDs(thread)
        if case .resolved(let spaceID, _) = thread.pointer, let space = state.space(spaceID), !ids.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text("Open in its folder")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                ForEach(ids, id: \.self) { id in
                    if let tab = space.tab(id) {
                        HStack(spacing: 6) {
                            Image(systemName: tab.isTerminal ? "terminal" : tab.isNote ? "note.text" : "doc")
                                .foregroundStyle(.secondary)
                                .frame(width: 14)
                            // Titles come from pages and programs: untrusted.
                            Text(verbatim: InboxText.clean(tab.displayTitle, limit: 80))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .font(.system(size: 12))
                    }
                }
            }
        }
    }

    // MARK: - Reading

    /// The file's text after its frontmatter, as plain text (control characters out).
    nonisolated static func readBody(_ file: URL) -> String? {
        guard let data = try? Data(contentsOf: file), data.count <= ThreadFolder.maxBytes else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        // The heading is the title, already at the top of the pane.
        var lines = stripFrontmatter(text).trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        if lines.first?.hasPrefix("# ") == true { lines.removeFirst() }
        return cleanBlock(lines.joined(separator: "\n")).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Everything after a leading `---` … `---` block; the whole text when there is none.
    nonisolated static func stripFrontmatter(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return text }
        lines.removeFirst()
        guard let end = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return text }
        return lines[(end + 1)...].joined(separator: "\n")
    }

    nonisolated static func cleanBlock(_ text: String) -> String {
        InboxText.cleanBlock(text, limit: 20_000)
    }
}

/// Buttons that wrap onto further lines when the pane is narrow.
private struct FlowRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { y += line + spacing; x = 0; line = 0 }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { y += line + spacing; x = bounds.minX; line = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}
