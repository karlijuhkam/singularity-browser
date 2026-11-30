import Foundation

// Which files in the threads folder are threads, and the names the app gives a captured one
// (spec 2026-11-30-overview-threads-design.md, "The threads folder" and "Capture").

public enum ThreadFolder {
    /// A file larger than this is not read as a thread (it is shown as unreadable).
    public static let maxBytes = 1_048_576
    /// Finished threads move here; it is the only subfolder the app looks into.
    public static let closedFolder = "Closed"

    /// A thread is a `.md` file at the top level of the folder or directly inside `Closed/`,
    /// and no part of its path is hidden (a leading dot).
    public static func isThreadFile(relativePath: String) -> Bool {
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }) else { return false }
        switch parts.count {
        case 1: break
        case 2: guard parts[0] == closedFolder else { return false }
        default: return false
        }
        let name = parts[parts.count - 1]
        return name.lowercased().hasSuffix(".md") && name.count > 3
    }

    /// The file for a relative path, kept inside `root` (no "..", no links that leave it).
    /// Shares the notes' containment check rather than copying it.
    public static func file(_ relativePath: String, root: URL) -> URL? {
        guard isThreadFile(relativePath: relativePath) else { return nil }
        return NoteFiles.contained(relativePath, root: root)
    }

    /// The `Closed/` folder of `root`, where a thread may be moved: nil when something is there that
    /// leaves the threads folder (a link to a folder outside it) or is not a folder. When nothing is
    /// there yet, the address it would have (the caller makes it).
    public static func closedFolder(in root: URL) -> URL? {
        let rootPath = root.resolvingSymlinksInPath().standardizedFileURL.path
        let candidate = URL(fileURLWithPath: rootPath, isDirectory: true)
            .appending(path: closedFolder, directoryHint: .isDirectory)
        let manager = FileManager.default
        // `attributesOfItem` doesn't follow a link, so a dangling link counts as "something is here".
        guard (try? manager.attributesOfItem(atPath: candidate.path)) != nil else { return candidate }
        let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.path.hasPrefix(rootPath + "/") else { return nil }
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: resolved.path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        return resolved
    }

    /// The file name (with `.md`) for a thread captured from one line: the first 8 words, cut at
    /// 60 characters, then " 2", " 3"… while the name is in `taken` (compared ignoring case).
    public static func captureFileName(line: String, taken: Set<String>) -> String {
        let words = line.split(whereSeparator: { $0.isWhitespace }).prefix(8).joined(separator: " ")
        var base = NoteFiles.fileName(forTitle: words) ?? "Thread"
        if base.count > 60 {
            base = String(base.prefix(60)).trimmingCharacters(in: .whitespaces)
            if base.isEmpty { base = "Thread" }
        }
        let used = Set(taken.map { $0.lowercased() })
        var candidate = base + ".md"
        var n = 2
        while used.contains(candidate.lowercased()) {
            candidate = "\(base) \(n).md"
            n += 1
        }
        return candidate
    }
}

public enum ThreadIdentity {
    /// Which files keep the `id` they carry. Two files with one id (a copied file): the one with the
    /// earlier `created` keeps it (no `created` counts as latest; a tie goes to the path that sorts
    /// first); the others map to nil and get a new id when the app next writes them. Files with no
    /// id map to nil. The input order doesn't matter.
    public static func resolve(_ threads: [(path: String, id: UUID?, created: Date?)]) -> [String: UUID?] {
        var result: [String: UUID?] = [:]
        var groups: [UUID: [(path: String, created: Date?)]] = [:]
        for t in threads {
            result[t.path] = .some(nil)
            if let id = t.id { groups[id, default: []].append((t.path, t.created)) }
        }
        for (id, members) in groups {
            let keeper = members.min { a, b in
                let da = a.created ?? .distantFuture, db = b.created ?? .distantFuture
                return da != db ? da < db : a.path < b.path
            }!
            result[keeper.path] = .some(id)
        }
        return result
    }
}
