import Foundation

/// What a topic's agent may reach (plan 2): the tabs of its topic's folder and the folders inside
/// it, nothing else in the Space; and which Spaces the Assistant must lose because their topic
/// agents run under another Claude account.
public enum TopicScope {
    /// The topic's tabs: those in its folder or a folder inside it (a split's pane counts as its
    /// row's folder), the same walk as the overview's (`ThreadRules.tabs(inFolder:of:)`), less the
    /// tabs of any other topic's folder inside it (`otherTopicFolders`: the Space's open topics'
    /// folders; the topic's own may be among them). One topic's agent never reaches another's tabs.
    public static func tabIDs(topicFolder: UUID, space: Space, otherTopicFolders: Set<UUID> = []) -> Set<UUID> {
        let inner = otherTopicFolders.filter { $0 != topicFolder && space.isFolder($0, inside: topicFolder) }
        return inner.reduce(Set(ThreadRules.tabs(inFolder: topicFolder, of: space))) {
            $0.subtracting(ThreadRules.tabs(inFolder: $1, of: space))
        }
    }

    /// A topic's agent may see and use `tabID`: it is one of the topic's tabs now.
    public static func allows(tabID: UUID, topicFolder: UUID, space: Space, otherTopicFolders: Set<UUID> = []) -> Bool {
        tabIDs(topicFolder: topicFolder, space: space, otherTopicFolders: otherTopicFolders).contains(tabID)
    }

    /// Making `folderID` a topic would nest it with a topic: it lies inside one of `topicFolders`
    /// or contains one (its own folder doesn't count). Such a topic is refused: topics never nest.
    public static func nestsWithTopic(folderID: UUID, topicFolders: Set<UUID>, space: Space) -> Bool {
        topicFolders.contains { other in
            other != folderID && (space.isFolder(folderID, inside: other) || space.isFolder(other, inside: folderID))
        }
    }

    /// Where a page a topic's agent opens goes: the topic's folder, kept (not pinned).
    public static func placeForNewTab(topicFolder: UUID) -> (folderID: UUID, isPinned: Bool) {
        (topicFolder, false)
    }

    /// The same Claude account folder. nil, "" (also only spaces) and "~/.claude" (with or without a
    /// trailing "/") are the default account; any other text counts only when spelled the same
    /// (trimmed). So a different spelling of the default (a full path) counts as another account:
    /// the safe side, since being taken for another account only switches the Assistant off.
    public static func sameAccount(_ a: String?, _ b: String?) -> Bool {
        normalisedAccount(a) == normalisedAccount(b)
    }

    /// nil for the default account, else the folder as typed, trimmed, without a trailing "/".
    static func normalisedAccount(_ folder: String?) -> String? {
        var text = (folder ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        while text.count > 1, text.hasSuffix("/") { text.removeLast() }
        return text.isEmpty || text == "~/.claude" ? nil : text
    }

    /// The Spaces the Assistant must not reach: Topics on, with a Claude account other than the
    /// Assistant's (`assistantConfigFolder`, nil = the default account). A topic's work there must
    /// not reach the Assistant's account through its Space switches.
    public static func assistantSpacesToSwitchOff(spaces: [Space], assistantConfigFolder: String?) -> Set<UUID> {
        Set(spaces.filter { $0.topicsEnabled && !sameAccount($0.claudeConfigFolder, assistantConfigFolder) }.map(\.id))
    }
}
