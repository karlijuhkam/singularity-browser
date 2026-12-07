import Foundation

/// What a topic's agent may reach (plan 2): the tabs of its topic's folder and the folders inside
/// it, nothing else in the Space; and which Spaces the Assistant must lose because their topic
/// agents run under another Claude account.
public enum TopicScope {
    /// The topic's tabs: those in its folder or a folder inside it (a split's pane counts as its
    /// row's folder). The same walk as the overview's (`ThreadRules.tabs(inFolder:of:)`).
    public static func tabIDs(topicFolder: UUID, space: Space) -> Set<UUID> {
        Set(ThreadRules.tabs(inFolder: topicFolder, of: space))
    }

    /// A topic's agent may see and use `tabID`: it is one of the topic's tabs now.
    public static func allows(tabID: UUID, topicFolder: UUID, space: Space) -> Bool {
        tabIDs(topicFolder: topicFolder, space: space).contains(tabID)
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
