import Foundation

/// Who is on the other end of an agent-door connection. Decided once, when the connection is
/// accepted, and never changed after.
///
/// - `outside`: any agent (Claude Code or Codex in a terminal, anything else that runs
///   `singularity-mcp`). It sees the Spaces with "agents" switched on, exactly as before plugins
///   could connect.
/// - `plugin`: the connection's process descends from the running program of an approved plugin
///   with the `browser` permission (checked by process ancestry from the program the app itself
///   started at its pinned path; what a client calls itself counts for nothing). It sees only the
///   Spaces switched on for that plugin, whatever their "agents" switch says, and nothing on sites
///   the owner switched the plugin off for.
///   With a `topic`, the connection descends from the program the plugin runs for that topic
///   (a plugin with `topics`): it sees exactly the topic's Space, while that Space has Topics on and
///   the topic is still open, whatever the plugin's Space switches say.
public enum AgentCaller: Hashable, Sendable {
    case outside
    /// `title`: the manifest's panel title, else its name (`title(of:)`). `topic`: the topic whose
    /// program the connection came from; nil for the plugin's own program (the Assistant's).
    case plugin(id: String, title: String, topic: UUID? = nil)

    /// Which Spaces this caller gets tools for, in the order given.
    /// - Parameter isOpenForPlugin: for a plugin caller, whether the Space is open to it now (its
    ///   Space switch, or for a topic's caller its topic's Space). Unused for `outside`.
    public static func spaces(_ all: [Space], caller: AgentCaller, isOpenForPlugin: (Space) -> Bool) -> [Space] {
        switch caller {
        case .outside: return all.filter(\.agentsEnabled)
        case .plugin: return all.filter(isOpenForPlugin)
        }
    }

    /// The client name written to the agent log and shown on approval cards: the plugin's title,
    /// or for an outside agent the name it introduced itself with.
    public func clientName(introducedAs: String) -> String {
        switch self {
        case .outside: return introducedAs
        case .plugin(_, let title, _): return title
        }
    }

    public var pluginID: String? {
        if case .plugin(let id, _, _) = self { return id }
        return nil
    }

    /// The topic whose program this connection came from; nil for an outside agent and for a
    /// plugin's own program.
    public var topicID: UUID? {
        if case .plugin(_, _, let topic) = self { return topic }
        return nil
    }

    /// How a plugin is named to the owner and in the log: its panel's title, else its name.
    public static func title(of manifest: PluginManifest) -> String {
        manifest.panel?.title ?? manifest.name
    }

    // MARK: What a plugin's connection is told

    /// A call in a Space that isn't (or is no longer) switched on for the plugin.
    public static func spaceOff(title: String, space: String) -> String {
        "\(title) is switched off in the “\(space)” Space."
    }

    /// A call about a tab, or an address, on a site the owner switched the plugin off for.
    public static func siteOff(title: String) -> String {
        "\(title) is switched off for this site."
    }

    /// The `terminals` tool when no Space lets the plugin see its terminals.
    public static func noTerminalSpaces(title: String) -> String {
        "No Space lets \(title) see its terminals. The owner can switch that on in Settings → Plugins."
    }

    /// `list_spaces` for a topic's agent whose topic is no longer open (closed, or Topics off).
    public static let noTopicSpace = "Your topic is not open any more, so there is nothing to use."

    /// `list_spaces` when no Space is switched on for the plugin.
    public static func noSpaces(title: String) -> String {
        "No Spaces are open to \(title). The user can switch it on for a Space with the button under the chat, or in Settings → Plugins."
    }
}
