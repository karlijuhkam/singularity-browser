import Foundation

// A thread's place: the Space and folder it points at (spec, "Pointers: a thread's place").
// Ids win; a name is used only when the id is missing or no longer exists, and only when it is
// unique. Nothing here writes anything.

public enum PointerResult: Equatable, Sendable {
    case resolved(spaceID: UUID, folderID: UUID)
    /// The Space is known; the folder was never named (`folderGone` false) or can't be found (true).
    case spaceOnly(spaceID: UUID, folderGone: Bool)
    /// No Space found. `namedSpace` is the name the file carries, if any, so a row can still say it.
    case noPlace(namedSpace: String?)
}

public enum ThreadPointer {
    public static func resolve(fields: ThreadFields, spaces: [Space]) -> PointerResult {
        let spaceName = clean(fields[.space])
        guard let space = findSpace(fields, name: spaceName, in: spaces) else {
            return .noPlace(namedSpace: spaceName)
        }
        let folderName = clean(fields[.folder])
        let folderIDText = clean(fields[.folderID])
        if let id = folderIDText.flatMap(UUID.init(uuidString:)), space.folder(id) != nil {
            return .resolved(spaceID: space.id, folderID: id)
        }
        if let folderName {
            let matches = space.folders.filter { $0.name.caseInsensitiveCompare(folderName) == .orderedSame }
            if matches.count == 1 { return .resolved(spaceID: space.id, folderID: matches[0].id) }
        }
        return .spaceOnly(spaceID: space.id, folderGone: folderName != nil || folderIDText != nil)
    }

    private static func findSpace(_ fields: ThreadFields, name: String?, in spaces: [Space]) -> Space? {
        if let id = clean(fields[.spaceID]).flatMap(UUID.init(uuidString:)),
           let space = spaces.first(where: { $0.id == id }) {
            return space
        }
        guard let name else { return nil }
        let matches = spaces.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        return matches.count == 1 ? matches[0] : nil
    }

    private static func clean(_ text: String?) -> String? {
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}
