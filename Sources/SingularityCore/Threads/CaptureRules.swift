import Foundation

/// Where a captured line was typed: the Space in front and, if the selected tab is in one, its folder.
public struct CapturePlace: Equatable, Sendable {
    public var spaceID: UUID
    public var spaceName: String
    public var folderID: UUID?
    public var folderName: String?
    public init(spaceID: UUID, spaceName: String, folderID: UUID? = nil, folderName: String? = nil) {
        self.spaceID = spaceID
        self.spaceName = spaceName
        self.folderID = folderID
        self.folderName = folderName
    }
}

/// What is saved when the owner captures a line (spec "Capture": "What is saved, before anything else runs").
/// Pure text; the app writes the file.
public enum CaptureRules {
    /// The folder under the data root where a capture waits when the threads folder can't be written.
    public static let pendingFolderName = "threads-pending"
    public static let lineLimit = 1000

    /// The line as saved: newlines become spaces, control and invisible characters go
    /// (`InboxText.clean`), trimmed. nil when nothing is left.
    public static func clean(_ line: String) -> String? {
        let oneLine = line.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        let cleaned = InboxText.clean(oneLine, limit: lineLimit).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// The whole new file: frontmatter (id, status, holder, place, created, moved, captured), then `# <line>`.
    /// nil when the line is empty after cleaning. Dates are ISO 8601 with the zone's offset.
    /// With `topic: true` the file gets `topic: true` and no `captured` (a topic is placed, not a
    /// captured line), and needs a place with a folder: nil otherwise.
    public static func contents(line: String, place: CapturePlace?, id: UUID, now: Date, timeZone: TimeZone = .current,
                                topic: Bool = false) -> String? {
        guard let line = clean(line) else { return nil }
        if topic, place?.folderID == nil || place?.folderName == nil { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = timeZone
        let stamp = formatter.string(from: now)

        var set: [ThreadKey: String] = [
            .id: id.uuidString,
            .status: "open",
            .holder: "me",
            .created: stamp,
            .moved: stamp,
        ]
        if topic { set[.topic] = "true" } else { set[.captured] = line }
        if let place {
            set[.space] = place.spaceName
            set[.spaceID] = place.spaceID.uuidString
            if let folderID = place.folderID, let name = place.folderName {
                set[.folder] = name
                set[.folderID] = folderID.uuidString
            }
        }
        // The shared writer quotes values the same way every other write does.
        guard let framed = ThreadFile.apply(ThreadPatch(set: set), to: "") else { return nil }
        return framed + "\n# \(line)\n"
    }
}
