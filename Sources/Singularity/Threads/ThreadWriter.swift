import Darwin
import Foundation
import SingularityCore

/// The one way the app changes a thread file that exists (spec, "Writing safely while others
/// write"). The folder may be the owner's vault, written at the same time by Obsidian, a sync
/// service or the phone, so a write is a *patch* to the file as it is on disk right now:
///
/// 1. Read the file fresh, inside an `NSFileCoordinator` read-and-write (so iCloud and File
///    Provider see the access and don't swap the file underneath).
/// 2. `ThreadFile.apply` the patch to that text. nil = the patch can't be applied safely
///    (it touches a key we can't read, or the frontmatter is never closed): nothing is written.
/// 3. Write the result to a hidden temp file in the same folder, with the file's mode.
/// 4. Look at the file again: if its modification date or size changed since step 1, another
///    program wrote it meanwhile. Throw the temp away and start again (at most 3 tries).
/// 5. Rename the temp over the file (atomic on one volume).
///
/// A symlinked thread is written at its target (`ThreadFolder.file` resolves it and refuses a
/// target outside the folder), so the link stays a link.
///
/// Synchronous and blocking: callers run it off the main actor (`ThreadCenter.apply`).
final class ThreadWriter: @unchecked Sendable {
    enum Outcome: Equatable, Sendable {
        case written
        /// The patch changed nothing in the text.
        case unchanged
        /// Not written: the patch can't be applied to this text, or the file is too large or not UTF-8.
        case refused
        /// No file at that path (deleted or renamed by another program).
        case gone
        /// The file kept changing under us; try again at the next event.
        case busy
        /// The disk said no (permissions, a full disk, an unplugged drive).
        case failed
    }

    static let maxTries = 3

    /// The threads folder (as configured; links in it are resolved per call).
    let root: URL

    private let lock = NSLock()
    private var _beforeRename: (@Sendable (URL) -> Void)?
    /// Test seam: runs after the temp file is written and before the "did it change?" check, with
    /// the file's URL. A test changes the file here to play another program writing at that moment.
    var beforeRename: (@Sendable (URL) -> Void)? {
        get { lock.withLock { _beforeRename } }
        set { lock.withLock { _beforeRename = newValue } }
    }

    init(root: URL) {
        self.root = root
    }

    /// Applies `patch` to the thread at `path` (relative to the folder).
    func write(patch: ThreadPatch, path: String) -> Outcome {
        for _ in 0..<Self.maxTries {
            let outcome = attempt(patch: patch, path: path)
            if outcome != .busy { return outcome }
        }
        return .busy
    }

    /// The facts compared before the rename. Modification date and size, as the spec says.
    private struct Stamp: Equatable {
        let modified: Date?
        let size: Int?
    }

    private static func stamp(_ url: URL) -> (Stamp, mode: Int)? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
        let stamp = Stamp(modified: attributes[.modificationDate] as? Date, size: (attributes[.size] as? NSNumber)?.intValue)
        return (stamp, (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o644)
    }

    private func attempt(patch: ThreadPatch, path: String) -> Outcome {
        guard let file = ThreadFolder.file(path, root: root) else { return .gone }
        guard Self.stamp(file) != nil else { return .gone }

        var outcome = Outcome.failed
        var coordinationError: NSError?
        // One coordinated read-and-write of the same file: other coordinated writers wait until
        // the block returns. (Programs that don't coordinate don't wait; step 4 catches those.)
        NSFileCoordinator(filePresenter: nil).coordinate(
            readingItemAt: file, options: [], writingItemAt: file, options: .forReplacing, error: &coordinationError
        ) { readURL, writeURL in
            outcome = self.patchFile(patch, read: readURL, write: writeURL)
        }
        if coordinationError != nil { return .failed }
        return outcome
    }

    private func patchFile(_ patch: ThreadPatch, read readURL: URL, write writeURL: URL) -> Outcome {
        guard let (before, mode) = Self.stamp(readURL) else { return .gone }
        guard let size = before.size, size <= ThreadFolder.maxBytes else { return .refused }
        guard let data = try? Data(contentsOf: readURL) else { return .failed }
        guard let text = String(data: data, encoding: .utf8) else { return .refused }
        guard let patched = ThreadFile.apply(patch, to: text) else { return .refused }
        if patched == text { return .unchanged }

        let folder = writeURL.deletingLastPathComponent()
        guard let temp = Self.writeTemp(Data(patched.utf8), in: folder, mode: mode) else { return .failed }
        // The rename replaces the file, so the new one would lose what macOS keeps beside the text:
        // Finder tags and other apps' extended attributes. They are copied onto the temp file
        // first (all of them; a failure only loses them, the text is still written).
        Self.copyExtendedAttributes(from: readURL, to: temp)
        beforeRename?(writeURL)
        // Did another program write the file since we read it?
        guard let (after, _) = Self.stamp(writeURL), after == before else {
            try? FileManager.default.removeItem(at: temp)
            return Self.stamp(writeURL) == nil ? .gone : .busy
        }
        // rename(2) replaces the file in one step: readers see the old text or the new, never half.
        guard Darwin.rename(temp.path, writeURL.path) == 0 else {
            try? FileManager.default.removeItem(at: temp)
            return .failed
        }
        return .written
    }

    /// Copies every extended attribute of `source` onto `destination` (`copyfile` with
    /// `COPYFILE_XATTR` copies only those, not the data or the mode). Failures are ignored.
    static func copyExtendedAttributes(from source: URL, to destination: URL) {
        _ = copyfile(source.path, destination.path, nil, copyfile_flags_t(COPYFILE_XATTR))
    }

    // MARK: File helpers shared with ThreadCenter (capture, the pending folder, Closed/)

    /// Writes `data` to a new hidden temp file in `folder` (a leading dot, so no scan ever lists
    /// it as a thread) with `mode`. nil when the folder can't be written.
    static func writeTemp(_ data: Data, in folder: URL, mode: Int = 0o644) -> URL? {
        let temp = folder.appending(path: ".sg-\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temp.path, contents: data) else { return nil }
        // Set after creating: a mode given at creation is cut by the process's umask.
        guard chmod(temp.path, mode_t(mode & 0o7777)) == 0 else {
            try? FileManager.default.removeItem(at: temp)
            return nil
        }
        return temp
    }

    /// The first of `name`, "<base> 2.md", "<base> 3.md"… not in `taken` (compared ignoring case,
    /// as the usual macOS disk does). The same rule as `ThreadFolder.captureFileName`'s.
    static func freeName(_ name: String, taken: Set<String>) -> String {
        let used = Set(taken.map { $0.lowercased() })
        guard used.contains(name.lowercased()) else { return name }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var n = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            if !used.contains(candidate.lowercased()) { return candidate }
            n += 1
        }
    }

    /// The names in a folder (none when it can't be listed).
    static func names(in folder: URL) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
    }

    /// Puts `source` (a temp file or a thread) into `folder` under `name`, or "<name> 2"… when
    /// that is taken: never over an existing file (`renamex_np` with `RENAME_EXCL` refuses to
    /// replace, so a file another program made a moment ago is safe too). Across volumes (an
    /// external drive) the file is copied to a hidden temp there, renamed the same way, and only
    /// then is the source removed. Returns the name used, nil when nothing moved.
    static func moveExclusively(_ source: URL, into folder: URL, name: String) -> String? {
        var taken = names(in: folder)
        for _ in 0..<1000 {
            let candidate = freeName(name, taken: taken)
            let destination = folder.appending(path: candidate)
            if renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return candidate }
            switch errno {
            case EEXIST:
                taken.insert(candidate)
                continue
            case EXDEV:
                return copyAcrossVolumes(source, into: folder, name: candidate)
            case ENOTSUP, EINVAL:
                // A volume without exclusive rename (exFAT, some network shares): check, then rename.
                // A file made in the instant between the two would be replaced; accepted there.
                if FileManager.default.fileExists(atPath: destination.path) {
                    taken.insert(candidate)
                    continue
                }
                return Darwin.rename(source.path, destination.path) == 0 ? candidate : nil
            default:
                return nil
            }
        }
        return nil
    }

    private static func copyAcrossVolumes(_ source: URL, into folder: URL, name: String) -> String? {
        guard let data = try? Data(contentsOf: source) else { return nil }
        let mode = stamp(source)?.mode ?? 0o644
        guard let temp = writeTemp(data, in: folder, mode: mode) else { return nil }
        guard let used = moveExclusively(temp, into: folder, name: name) else {
            try? FileManager.default.removeItem(at: temp)
            return nil
        }
        // The copy is in place under its own name; the source is the same file's other copy.
        try? FileManager.default.removeItem(at: source)
        return used
    }

    /// A coordinated move of a thread file (`.forMoving` on the source, `.forReplacing` on the
    /// destination, as Apple's documentation recommends), never over an existing file. Returns the
    /// name used in `folder`.
    static func coordinatedMove(_ source: URL, into folder: URL, name: String) -> String? {
        let destination = folder.appending(path: name)
        var used: String?
        var coordinationError: NSError?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: source, options: .forMoving,
                               writingItemAt: destination, options: .forReplacing,
                               error: &coordinationError) { from, _ in
            coordinator.item(at: from, willMoveTo: destination)
            used = moveExclusively(from, into: folder, name: name)
            if let used {
                // Tells file presenters (other apps watching this file) where it went.
                coordinator.item(at: from, didMoveTo: folder.appending(path: used))
            }
        }
        return used
    }
}
