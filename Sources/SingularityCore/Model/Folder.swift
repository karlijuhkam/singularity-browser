import Foundation

/// A folder in the sidebar. Folders hold no tabs themselves: a tab points at its folder through
/// `BrowserTab.folderID`, and a folder inside another folder points at it through `parentID`.
/// `Space.folders` is one flat list; folders with the same parent appear in that list's order.
public struct Folder: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var isExpanded: Bool
    /// The folder this one is inside; nil at the top level. (Missing in space.json files written
    /// before folders could be nested, which decodes as nil.)
    public var parentID: UUID?
    /// The project terminals opened in this folder start in (see Project.swift); nil = none of
    /// its own. Optional, so files written before projects existed decode as nil.
    public var projectID: UUID?
    /// Where a top-level folder is drawn: in Pinned or Tabs, after which row (see `FolderPlace`,
    /// `Space.sidebarEntries`). Only read for top-level folders. Nil = the end of Pinned, which is
    /// where folders were drawn before they had a place (files written then decode as nil, and an
    /// old build reading a newer file ignores the key).
    public var place: FolderPlace?

    public init(id: UUID = UUID(), name: String, isExpanded: Bool = true, parentID: UUID? = nil, projectID: UUID? = nil,
                place: FolderPlace? = nil) {
        self.id = id
        self.name = name
        self.isExpanded = isExpanded
        self.parentID = parentID
        self.projectID = projectID
        self.place = place
    }

    /// Decoding by hand only so that an unreadable `place` reads as nil instead of failing the
    /// whole space.json. Encoding stays the synthesized one.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        isExpanded = try container.decode(Bool.self, forKey: .isExpanded)
        parentID = try container.decodeIfPresent(UUID.self, forKey: .parentID)
        projectID = try container.decodeIfPresent(UUID.self, forKey: .projectID)
        place = (try? container.decodeIfPresent(FolderPlace.self, forKey: .place)) ?? nil
    }
}

/// The two sidebar sections a top-level folder can be drawn in.
public enum FolderSection: String, Codable, Hashable, Sendable {
    case pinned, open

    /// Pinned or Tabs for `.pinned` or `.open`; nil for favorites and folders.
    public init?(_ section: SidebarSection) {
        switch section {
        case .pinned: self = .pinned
        case .open: self = .open
        default: return nil
        }
    }

    /// The tab section with the same rows.
    public var sidebarSection: SidebarSection {
        switch self {
        case .pinned: return .pinned
        case .open: return .open
        }
    }
}

/// A top-level folder's place: its section and the row drawn directly above it. `after` is a tab
/// id (for a split's row, one of its tabs: `SidebarEntry.anchorID`) or a top-level folder's id;
/// nil means first in the section. An `after` that names nothing in the section puts the folder
/// at the section's end.
public struct FolderPlace: Codable, Hashable, Sendable {
    public var section: FolderSection
    public var after: UUID?

    public init(section: FolderSection, after: UUID?) {
        self.section = section
        self.after = after
    }
}
