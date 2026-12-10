import Foundation

/// What `singularity.topic.projectFiles(topicID)` hands the topic plugin (Task 9F, the owner's
/// approved widening; spike result route F): the text of the topic's project's `CLAUDE.md` and
/// `.claude/CLAUDE.md`, and the `.md` files of that project's memory folder in the Space's account
/// (`<account>/projects/<slug>/memory`, the folder `TopicReadRoots.memoryRoot` makes a read root;
/// the same key, never a second one). Nothing for the work folder. The topic agent runs with
/// `settingSources: ["user"]`, under which the project's `CLAUDE.md` does not load by itself (spike
/// Q7); the plugin appends it to the system prompt as untrusted text.
///
/// Reading rules (the disk is touched: call it off the main actor):
/// - every path is resolved (symlinks followed) and must stay inside its own folder (the resolved
///   cwd, or the resolved memory folder) and inside the topic's read roots (`TopicReadRoots.contains`:
///   never in the data, threads or account folder unless a root inside it holds it), so a link out
///   of the folder (a linked `.claude` too) is left out;
/// - only a regular file: `lstat` before `open` (a FIFO would block the read for ever), opened with
///   `O_NOFOLLOW | O_NONBLOCK`, `fstat` checked again;
/// - at most `maxFileBytes` a file and `maxTotalBytes` in all, in order (instructions first, then
///   `MEMORY.md`, then the rest by name); a file over either is left out, not cut;
/// - only valid UTF-8 without a NUL.
public enum TopicProjectFiles {
    public static let maxFileBytes = 64 * 1024
    public static let maxTotalBytes = 512 * 1024
    public static let maxMemoryFiles = 200
    /// The project's instruction files, relative to its folder (the cwd).
    public static let projectNames = ["CLAUDE.md", ".claude/CLAUDE.md"]
    /// The memory folder's index: Claude Code loads it by itself under `["user"]` (spike Q8).
    public static let memoryIndex = "MEMORY.md"

    public struct File: Equatable, Sendable {
        /// `CLAUDE.md`, `.claude/CLAUDE.md` or `memory/<name>`.
        public var name: String
        public var text: String

        public init(name: String, text: String) {
            self.name = name
            self.text = text
        }
    }

    /// The memory folder's entries that are read: `.md` names only, no "/", no leading ".", sorted,
    /// `MEMORY.md` first, at most `maxMemoryFiles`.
    public static func memoryNames(_ entries: [String]) -> [String] {
        let names = entries.filter { $0.hasSuffix(".md") && !$0.contains("/") && !$0.hasPrefix(".") && !$0.contains("\0") }
        let rest = names.filter { $0 != memoryIndex }.sorted()
        return Array(((names.contains(memoryIndex) ? [memoryIndex] : []) + rest).prefix(maxMemoryFiles))
    }

    /// The files for a topic whose read roots are made of `inputs` (as `topicReadRootInputs`
    /// gives them; the project's memory is filled in here). Empty for the work folder.
    public static func read(_ inputs: TopicReadRoots.Inputs) -> [File] {
        guard inputs.workInData == nil, let cwd = TopicCards.resolvedPath(inputs.cwd) else { return [] }
        let full = inputs.withProjectMemory()
        let roots = TopicReadRoots.make(full)
        var files: [File] = []
        var total = 0
        func add(_ name: String, path: String, folder: String) {
            guard let text = readText(path, inside: folder, roots: roots, budget: maxTotalBytes - total) else { return }
            total += text.utf8.count
            files.append(File(name: name, text: text))
        }
        for name in projectNames { add(name, path: cwd + "/" + name, folder: cwd) }
        if let memory = TopicReadRoots.memoryRoot(full),
           let entries = try? FileManager.default.contentsOfDirectory(atPath: memory) {
            for name in memoryNames(entries) { add("memory/" + name, path: memory + "/" + name, folder: memory) }
        }
        return files
    }

    /// The text of `path` when it is a regular UTF-8 file without a NUL, of at most `maxFileBytes`
    /// and `budget` bytes, that resolves inside `folder` (resolved) and the topic's roots. nil otherwise.
    static func readText(_ path: String, inside folder: String, roots: TopicReadRoots, budget: Int) -> String? {
        let limit = min(maxFileBytes, budget)
        guard limit > 0, let resolved = TopicCards.resolvedPath(path), resolved != folder,
              TopicReadRoots.isInside(resolved, folder), roots.contains(resolved) else { return nil }
        // lstat on the resolved path: the file itself, never opened unless regular.
        var info = stat()
        guard lstat(resolved, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= off_t(limit) else { return nil }
        let fd = open(resolved, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        // Checked again on what was opened: it may have been swapped since the lstat.
        var opened = stat()
        guard fstat(fd, &opened) == 0, (opened.st_mode & S_IFMT) == S_IFREG, opened.st_size <= off_t(limit),
              let data = try? handle.read(upToCount: limit + 1) ?? Data(), data.count <= limit,
              let text = String(data: data, encoding: .utf8), !text.contains("\0") else { return nil }
        return text
    }
}
