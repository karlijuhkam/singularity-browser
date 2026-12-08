import Foundation
import Observation
import SingularityCore

/// What became of a captured line (spec, "Capture" → "What is saved").
enum CaptureOutcome: Equatable {
    /// In the threads folder, at this path (relative to it).
    case saved(String)
    /// The threads folder couldn't be written: the file waits in `<root>/threads-pending/` and
    /// moves in when the folder is back ("Saved to Singularity; will move to <folder> when it's back").
    case pending
    /// Nothing was left of the line after cleaning: nothing saved.
    case nothing
    /// Neither folder could be written. The caller keeps the line (the panel's draft).
    case failed
}

/// The threads folder, live: every thread file read and kept up to date while other programs
/// (Obsidian, the phone, a sync service, an agent) write it, plus the app's own writes to it.
///
/// - Reading: one FSEvents watcher on the folder (`ArtifactWatcher` in folder mode); any event
///   means "look again". A look lists the top level and `Closed/`, keeps only thread files
///   (`ThreadFolder`), and re-reads (coordinated, off the main actor) only files whose date or
///   size changed. Summaries are built with Core (`ThreadSummary`, `ThreadIdentity`).
/// - A file in `Closed/` is closed by its place: its summary says `status: closed` even when the
///   file doesn't (in memory only; nothing is written for that).
/// - A file over `ThreadFolder.maxBytes` is listed by name, not read: its id is in `tooLarge`, so
///   the overview can say "too large to read". Its summary has no fields (title = file name).
/// - Writing: `capture` (the only way a thread file is made), `apply` (patches through
///   `ThreadWriter`; every write stamps `moved`), `close` / `reopen` (the only moves: into and
///   out of `Closed/`). Nothing here deletes or renames a thread.
/// - A folder that isn't there (not made yet, an unplugged drive, a renamed vault): `folderMissing`
///   is set and threads already read stay listed. It is looked for again every `missingFolderPoll`
///   (FSEvents can't watch a folder that doesn't exist, and watching the parent could mean a whole
///   vault); when it is back the watcher starts and the pending captures move in.
/// - Pointers (a thread's Space and folder) are resolved against `spaces()` at every look.
///   `refreshPointers()` resolves them again without reading the disk; the overview calls it when
///   Spaces change (not wired to every Space mutation here: those happen on every tab title).
@MainActor
@Observable
final class ThreadCenter {
    /// Every thread, sorted by path (open ones at the top level, closed ones under "Closed/").
    private(set) var threads: [ThreadSummary] = []
    /// The first look at the folder has been applied (or found it missing). Until then `threads`
    /// is empty only because nothing was read yet, so no one may conclude "no topic" from it
    /// (`followSelectionInClassic` at launch would drop the classic topic view the window saved).
    @ObservationIgnored private(set) var hasScanned = false
    /// Threads listed by name only: the file is larger than `ThreadFolder.maxBytes`.
    private(set) var tooLarge: Set<ThreadSummary.ID> = []
    /// The threads folder while it isn't there or can't be read; nil when it is fine.
    private(set) var folderMissing: URL?
    /// The last thing that went wrong with a close or reopen, for the overview to show; nil when none.
    var problem: String?

    /// The threads folder as configured (links in it are resolved at each use).
    let folder: URL
    @ObservationIgnored let pendingFolder: URL
    /// True for the default folder (`<root>/threads`), which the first capture makes. A folder the
    /// owner chose is never made by the app: if it is missing, captures wait in the pending folder.
    @ObservationIgnored let createsFolderOnCapture: Bool
    @ObservationIgnored let writer: ThreadWriter

    /// The Spaces pointers resolve against (AppState's).
    @ObservationIgnored var spaces: () -> [Space] = { [] }
    /// Called after the list changed (a scan, or places resolved again). `AppState` ends the agents
    /// and stream pages of topics that are no longer open topics through it.
    @ObservationIgnored var onChange: (() -> Void)?
    /// Runs before every write to an existing thread file, with the file: AppState has open note
    /// editors of that file save what they haven't saved yet (`NoteRegistry.flushNotes(showing:)`).
    @ObservationIgnored var beforeWrite: (URL) async -> Void = { _ in }
    /// The clock (tests fix it).
    @ObservationIgnored var now: () -> Date = Date.init
    /// How often a missing folder is looked for.
    @ObservationIgnored var missingFolderPoll: Duration = .seconds(5)
    /// The owner is changing the threads folder away from this one (`AppState.changeThreadsFolder`):
    /// nothing more is written here. Captures go to the pending folder (the next center moves them
    /// in), every other write is refused (overview keys, leave notes), and close / reopen say why.
    @ObservationIgnored var isRetired = false
    /// The folder the owner is changing to while `isRetired` (nil when not known): what a capture
    /// that waits in the pending folder is said to move to.
    @ObservationIgnored var retiredTarget: URL?

    /// What was read of each file, by path, so a look re-reads only what changed.
    @ObservationIgnored private var records: [String: FileRecord] = [:]
    /// Paths whose file carries its own id (not missing, not a copy that lost the tie). A first
    /// write to any other file gives it its id (`apply`).
    @ObservationIgnored private var ownsID: Set<String> = []
    @ObservationIgnored private var watcher: ArtifactWatcher?
    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private var running = false
    /// Looks run one after another (each waits for the one before).
    @ObservationIgnored private var lastScan: Task<Void, Never>?
    @ObservationIgnored private var scanQueued = false

    init(folder: URL, pendingFolder: URL, createsFolderOnCapture: Bool) {
        self.folder = folder
        self.pendingFolder = pendingFolder
        self.createsFolderOnCapture = createsFolderOnCapture
        self.writer = ThreadWriter(root: folder)
    }

    // MARK: Starting and stopping

    /// Moves waiting captures in, starts watching and reads the folder. Creates no folder.
    func start() {
        guard !running else { return }
        running = true
        movePending()
        startWatching()
        scheduleRescan()
    }

    /// Stops the watcher and the missing-folder check; a look that is under way applies nothing.
    func stop() {
        running = false
        watcher?.stop()
        watcher = nil
        poll?.cancel()
        poll = nil
    }

    // MARK: Reading

    /// Reads the folder again now (only changed files are re-read) and waits until it is applied.
    func rescan() async {
        let previous = lastScan
        let scan = Task { @MainActor [weak self] in
            await previous?.value
            await self?.scanNow()
        }
        lastScan = scan
        await scan.value
    }

    /// Resolves every thread's place again against `spaces()`, without reading the disk.
    func refreshPointers() {
        rebuild()
    }

    private func scheduleRescan() {
        guard !scanQueued else { return }
        scanQueued = true
        Task { [weak self] in await self?.rescan() }
    }

    private func scanNow() async {
        scanQueued = false
        guard running else { return }
        let root = folder
        let cache = records
        // Off the main actor: coordinated reads can wait (iCloud, another app's coordinated write).
        let result = await Task.detached(priority: .utility) { Self.read(root: root, cache: cache) }.value
        guard running else { return }
        guard let result else {
            hasScanned = true
            markMissing()
            return
        }
        folderMissing = nil
        startWatching()
        records = result
        // Set before `rebuild`, so its `onChange` already counts as after the first look.
        hasScanned = true
        rebuild()
    }

    /// One file as last read. `text` is nil for a file over the size limit.
    struct FileRecord: Sendable {
        let path: String
        let text: String?
        let modified: Date
        let created: Date
        let size: Int
    }

    /// Reads the thread files of `root`; nil when the folder isn't there or can't be listed.
    /// Files whose date and size match `cache` are not read again. A listed file that can't be
    /// read now (an iCloud file while offline, a coordinated read that failed) keeps its last-read
    /// record: it is still there, and dropping it would look like a closed topic and end its agent.
    /// A file that is no longer listed is gone.
    nonisolated static func read(root: URL, cache: [String: FileRecord]) -> [String: FileRecord]? {
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue,
              let top = try? manager.contentsOfDirectory(atPath: root.path) else { return nil }
        let closed = (try? manager.contentsOfDirectory(atPath: root.appending(path: ThreadFolder.closedFolder).path)) ?? []
        let paths = top + closed.map { ThreadFolder.closedFolder + "/" + $0 }

        var result: [String: FileRecord] = [:]
        for path in paths where ThreadFolder.isThreadFile(relativePath: path) {
            // Containment: no "..", no link that leaves the folder (`NoteFiles`' rules).
            guard let file = ThreadFolder.file(path, root: root) else { continue }
            guard let attributes = try? manager.attributesOfItem(atPath: file.path) else {
                if let known = cache[path] { result[path] = known }
                continue
            }
            guard attributes[.type] as? FileAttributeType == .typeRegular else { continue }
            let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
            let modified = attributes[.modificationDate] as? Date ?? .distantPast
            let created = attributes[.creationDate] as? Date ?? modified
            if let known = cache[path], known.modified == modified, known.size == size {
                result[path] = known
                continue
            }
            if size > ThreadFolder.maxBytes {
                result[path] = FileRecord(path: path, text: nil, modified: modified, created: created, size: size)
                continue
            }
            guard let data = coordinatedRead(file) else {
                if let known = cache[path] { result[path] = known }
                continue
            }
            // Not UTF-8: read what can be read (the writer refuses to write such a file).
            let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            result[path] = FileRecord(path: path, text: text, modified: modified, created: created, size: size)
        }
        return result
    }

    /// The file's bytes, read inside a coordinated read (so iCloud and File Provider see it).
    nonisolated private static func coordinatedRead(_ file: URL) -> Data? {
        var data: Data?
        var error: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: file, options: [], error: &error) { url in
            data = try? Data(contentsOf: url)
        }
        return data
    }

    /// Builds the summaries from `records`, with identities and pointers.
    private func rebuild() {
        let spaces = self.spaces()
        var summaries: [ThreadSummary] = []
        var large = Set<ThreadSummary.ID>()
        for record in records.values.sorted(by: { $0.path < $1.path }) {
            if let text = record.text {
                var summary = ThreadSummary(path: record.path, text: text, modified: record.modified,
                                            created: record.created, spaces: spaces)
                if record.path.hasPrefix(ThreadFolder.closedFolder + "/") { summary.fields[.status] = "closed" }
                summaries.append(summary)
            } else {
                let name = ((record.path as NSString).lastPathComponent as NSString).deletingPathExtension
                let id = ThreadSummary.derivedID(path: record.path)
                summaries.append(ThreadSummary(id: id, path: record.path, fields: ThreadFields(), title: name,
                                               leftOff: nil, unreadable: [], pointer: .noPlace(namedSpace: nil),
                                               modified: record.modified, created: record.created))
                large.insert(id)
            }
        }
        // Two files with one id (a copy): the older keeps it; the other is known by its path
        // until the app next writes it (and gives it its own id then).
        let kept = ThreadIdentity.resolve(summaries.map { summary in
            let fileID = large.contains(summary.id) ? nil : summary.fields[.id].flatMap(UUID.init(uuidString:))
            return (path: summary.path, id: fileID, created: summary.created)
        })
        var owners = Set<String>()
        var used = Set<UUID>()
        for index in summaries.indices {
            if case .some(.some(let id)) = kept[summaries[index].path] {
                summaries[index].id = id
                owners.insert(summaries[index].path)
                used.insert(id)
            }
        }
        // A derived id must not be one another file already carries: the app writes derived ids
        // into files, so after an outside rename a new file of the old name would derive the same
        // id ("Untitled.md"), and a write meant for one would land on the other. Salted until free.
        for index in summaries.indices where !owners.contains(summaries[index].path) {
            let path = summaries[index].path
            var id = ThreadSummary.derivedID(path: path)
            var salt = 1
            while used.contains(id) {
                id = ThreadSummary.derivedID(path: path + "\u{0}\(salt)")
                salt += 1
            }
            if large.remove(summaries[index].id) != nil { large.insert(id) }
            summaries[index].id = id
            used.insert(id)
        }
        ownsID = owners
        if summaries != threads {
            threads = summaries
            onChange?()
        }
        if large != tooLarge { tooLarge = large }
    }

    // MARK: The folder missing

    private func markMissing() {
        if folderMissing == nil { folderMissing = folder }
        watcher?.stop()
        watcher = nil
        guard poll == nil else { return }
        poll = Task { [weak self] in
            while !Task.isCancelled {
                guard let interval = self?.missingFolderPoll else { return }
                try? await Task.sleep(for: interval)
                guard let self, self.running, !Task.isCancelled else { return }
                if Self.isDirectory(self.folder) {
                    self.poll = nil
                    self.folderReturned()
                    return
                }
            }
        }
    }

    private func folderReturned() {
        startWatching()
        movePending()
        scheduleRescan()
    }

    private func startWatching() {
        guard running, watcher == nil, Self.isDirectory(folder) else { return }
        // Folder mode: folder events and dropped events arrive too (an empty list = "look at
        // everything"); every event is a reason to look again, so the mode only adds coverage.
        let watcher = ArtifactWatcher(root: folder.resolvingSymlinksInPath(), includeFoldersAndHiddenFiles: true) { [weak self] _ in
            self?.scheduleRescan()
        }
        watcher.start()
        self.watcher = watcher
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    // MARK: Capture

    /// Saves a captured line as a new thread file, synchronously, before returning (the panel
    /// closes only after). Falls back to the pending folder when the threads folder can't take it.
    func capture(line: String, place: CapturePlace?) -> CaptureOutcome {
        guard let clean = CaptureRules.clean(line),
              let text = CaptureRules.contents(line: line, place: place, id: UUID(), now: now()) else { return .nothing }
        let data = Data(text.utf8)

        // The folder is being changed: the line waits in the pending folder for the next center.
        if isRetired { return capturePending(data, clean: clean) }

        if let used = writeIntoThreadsFolder(data, clean: clean) { return .saved(used) }
        return capturePending(data, clean: clean)
    }

    /// Makes a topic's thread file in the threads folder, synchronously, and gives back its id (the
    /// caller enters the topic once the scan lists it). Same file naming as `capture`, but never the
    /// pending folder: `.nothing` only for an empty line; `.failed` for a place with no folder (a
    /// topic needs one) or when the threads folder can't be written (the caller keeps the line).
    func createTopic(line: String, place: CapturePlace) -> (outcome: CaptureOutcome, id: UUID?) {
        guard let clean = CaptureRules.clean(line) else { return (.nothing, nil) }
        let id = UUID()
        guard let text = CaptureRules.contents(line: line, place: place, id: id, now: now(), topic: true) else {
            return (.failed, nil)
        }
        guard !isRetired else { return (.failed, nil) }
        guard let used = writeIntoThreadsFolder(Data(text.utf8), clean: clean) else { return (.failed, nil) }
        return (.saved(used), id)
    }

    /// A new file in the threads folder (made if it is the default one and missing); the name it
    /// got, or nil when the folder can't take it. On success the folder counts as back: captures
    /// that waited meanwhile move in now, not at the next launch (the poll that would have moved
    /// them is cancelled here), and the watcher runs.
    private func writeIntoThreadsFolder(_ data: Data, clean: String) -> String? {
        // The default folder is made by the first capture (only its last part: a missing parent
        // means something else is wrong).
        if createsFolderOnCapture, !FileManager.default.fileExists(atPath: folder.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        guard Self.isDirectory(folder) else { return nil }
        let root = folder.resolvingSymlinksInPath()
        let taken = ThreadWriter.names(in: root)
            .union(ThreadWriter.names(in: root.appending(path: ThreadFolder.closedFolder)))
        let name = ThreadFolder.captureFileName(line: clean, taken: taken)
        guard let used = Self.writeNew(data, into: root, name: name) else { return nil }
        let wasMissing = folderMissing != nil || poll != nil
        folderMissing = nil
        poll?.cancel()
        poll = nil
        startWatching()
        if wasMissing { movePending() }
        scheduleRescan()
        return used
    }

    /// The captured file into `<root>/threads-pending/` (moved in when a threads folder takes it).
    private func capturePending(_ data: Data, clean: String) -> CaptureOutcome {
        try? FileManager.default.createDirectory(at: pendingFolder, withIntermediateDirectories: true)
        let name = ThreadFolder.captureFileName(line: clean, taken: ThreadWriter.names(in: pendingFolder))
        return Self.writeNew(data, into: pendingFolder, name: name) == nil ? .failed : .pending
    }

    /// A new file in `folder`, written as a temp file and renamed into place without replacing
    /// anything (" 2" when the name was taken meanwhile), inside a coordinated write.
    private static func writeNew(_ data: Data, into folder: URL, name: String) -> String? {
        var used: String?
        var error: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(
            writingItemAt: folder.appending(path: name), options: .forReplacing, error: &error
        ) { _ in
            guard let temp = ThreadWriter.writeTemp(data, in: folder) else { return }
            used = ThreadWriter.moveExclusively(temp, into: folder, name: name)
            if used == nil { try? FileManager.default.removeItem(at: temp) }
        }
        return used
    }

    /// Moves captures that waited in the pending folder into the threads folder, when it is there.
    /// Never over a file of the same name (" 2"). Creates neither folder.
    func movePending() {
        guard Self.isDirectory(folder),
              let names = try? FileManager.default.contentsOfDirectory(atPath: pendingFolder.path) else { return }
        let root = folder.resolvingSymlinksInPath()
        var moved = false
        for name in names.sorted() where !name.hasPrefix(".") && name.lowercased().hasSuffix(".md") {
            let taken = ThreadWriter.names(in: root)
                .union(ThreadWriter.names(in: root.appending(path: ThreadFolder.closedFolder)))
            let target = ThreadWriter.freeName(name, taken: taken)
            if ThreadWriter.coordinatedMove(pendingFolder.appending(path: name), into: root, name: target) != nil {
                moved = true
            }
        }
        if moved { scheduleRescan() }
    }

    // MARK: Writing

    /// Applies `patch` to the thread's file (as it is on disk now) and stamps `moved` (unless
    /// `stampsMoved` is false: a snooze is not a move). A file that has no id of its own gets the
    /// one the overview knows it by, and `created` if it has none.
    @discardableResult
    func apply(_ patch: ThreadPatch, to id: ThreadSummary.ID, stampsMoved: Bool = true) async -> ThreadWriter.Outcome {
        guard !isRetired else { return .refused }
        // Looked up now: an outside rename may have moved the file since the caller saw it.
        guard let summary = threads.first(where: { $0.id == id }) else { return .gone }
        guard !tooLarge.contains(id) else { return .refused }
        let patch = prepared(patch, for: summary, stampsMoved: stampsMoved)

        if let file = ThreadFolder.file(summary.path, root: folder) { await beforeWrite(file) }
        let writer = self.writer
        let path = summary.path
        let outcome = await Task.detached(priority: .userInitiated) { writer.write(patch: patch, path: path) }.value
        await rescan()
        return outcome
    }

    /// `apply` written on this thread, before returning, for the quit's leave notes: a task started
    /// while the app terminates never runs. No `beforeWrite` (open note editors already wrote in
    /// `applicationShouldTerminate`, before the app's quit notification) and no rescan (the app is
    /// going away). Same rules and stamps as `apply`.
    @discardableResult
    func applyNow(_ patch: ThreadPatch, to id: ThreadSummary.ID) -> ThreadWriter.Outcome {
        guard !isRetired else { return .refused }
        guard let summary = threads.first(where: { $0.id == id }) else { return .gone }
        guard !tooLarge.contains(id) else { return .refused }
        return writer.write(patch: prepared(patch, for: summary, stampsMoved: true), path: summary.path)
    }

    /// What every write adds: `moved` (unless not a move), the overview's id for a file without
    /// one of its own, and `created` when missing.
    private func prepared(_ patch: ThreadPatch, for summary: ThreadSummary, stampsMoved: Bool) -> ThreadPatch {
        var patch = patch
        if stampsMoved { patch.set[.moved] = stamp(now()) }
        if !ownsID.contains(summary.path) { patch.set[.id] = summary.id.uuidString }
        if summary.fields[.created] == nil { patch.set[.created] = stamp(summary.created) }
        return patch
    }

    /// Closes a thread: `status: closed`, `closed` and `moved` now, then the file moves into
    /// `Closed/` (made if missing; never over a file there: " 2").
    func close(_ id: ThreadSummary.ID) async {
        guard !isRetired else {
            problem = Self.changingFolder
            return
        }
        guard let summary = threads.first(where: { $0.id == id }) else {
            problem = "Couldn't close: the file is gone."
            return
        }
        guard !summary.path.hasPrefix(ThreadFolder.closedFolder + "/") else { return }
        // A `Closed` that leads out of the threads folder (a link elsewhere): nothing is changed.
        guard ThreadFolder.closedFolder(in: folder) != nil else {
            problem = Self.closedOutside
            return
        }
        let patch = ThreadPatch(set: [.status: "closed", .closed: stamp(now())])
        var outcome = await apply(patch, to: id)
        if outcome == .gone, threads.contains(where: { $0.id == id }) {
            // The file was renamed elsewhere; the look in `apply` found it by its id.
            outcome = await apply(patch, to: id)
        }
        guard outcome == .written || outcome == .unchanged else {
            problem = outcome == .gone ? "Couldn't close: the file is gone." : "Couldn't close the thread's file."
            return
        }
        guard let now = threads.first(where: { $0.id == id }), !now.path.hasPrefix(ThreadFolder.closedFolder + "/"),
              ThreadFolder.file(now.path, root: folder) != nil else { return }
        let root = folder.resolvingSymlinksInPath()
        // Checked again right before the move: `Closed` may have changed while the file was written.
        guard let closedFolder = ThreadFolder.closedFolder(in: root) else {
            problem = Self.closedOutside
            await rescan()
            return
        }
        if !FileManager.default.fileExists(atPath: closedFolder.path) {
            try? FileManager.default.createDirectory(at: closedFolder, withIntermediateDirectories: false)
        }
        // The folder entry itself is moved (a link stays a link).
        let entry = root.appending(path: now.path)
        let moved = await Task.detached(priority: .userInitiated) {
            ThreadWriter.coordinatedMove(entry, into: closedFolder, name: entry.lastPathComponent)
        }.value
        if moved == nil {
            problem = "Couldn't move the thread into Closed."
        }
        await rescan()
    }

    /// Reopens a thread: `status: open`, `closed` removed, `moved` now, and back to the top level
    /// if it was in `Closed/` (never over a file there: " 2").
    func reopen(_ id: ThreadSummary.ID) async {
        guard !isRetired else {
            problem = Self.changingFolder
            return
        }
        guard threads.contains(where: { $0.id == id }) else {
            problem = "Couldn't reopen: the file is gone."
            return
        }
        let outcome = await apply(ThreadPatch(set: [.status: "open"], remove: [.closed]), to: id)
        guard outcome == .written || outcome == .unchanged else {
            problem = outcome == .gone ? "Couldn't reopen: the file is gone." : "Couldn't reopen the thread's file."
            return
        }
        guard let now = threads.first(where: { $0.id == id }), now.path.hasPrefix(ThreadFolder.closedFolder + "/"),
              ThreadFolder.file(now.path, root: folder) != nil else { return }
        let root = folder.resolvingSymlinksInPath()
        let entry = root.appending(path: now.path)
        let moved = await Task.detached(priority: .userInitiated) {
            ThreadWriter.coordinatedMove(entry, into: root, name: entry.lastPathComponent)
        }.value
        if moved == nil {
            problem = "Couldn't move the thread out of Closed."
        }
        await rescan()
    }

    static let changingFolder = "The threads folder is being changed; try again in a moment."
    static let closedOutside = "Couldn't move the thread into Closed: that folder leads outside the threads folder."

    /// ISO 8601 with the zone's offset, as every app write stamps it.
    private func stamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = .current
        return formatter.string(from: date)
    }
}
