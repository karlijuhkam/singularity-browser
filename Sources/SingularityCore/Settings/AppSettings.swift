import Foundation

/// Where the palette sends searches.
public enum SearchEngine: String, Codable, CaseIterable, Sendable {
    case duckDuckGo, google, kagi, bing, ecosia, custom

    public var title: String {
        switch self {
        case .duckDuckGo: return "DuckDuckGo"
        case .google: return "Google"
        case .kagi: return "Kagi"
        case .bing: return "Bing"
        case .ecosia: return "Ecosia"
        case .custom: return "Custom"
        }
    }

    /// Search URL with `%s` where the (escaped) query goes; nil for `.custom`.
    public var template: String? {
        switch self {
        case .duckDuckGo: return "https://duckduckgo.com/?q=%s"
        case .google: return "https://www.google.com/search?q=%s"
        case .kagi: return "https://kagi.com/search?q=%s"
        case .bing: return "https://www.bing.com/search?q=%s"
        case .ecosia: return "https://www.ecosia.org/search?q=%s"
        case .custom: return nil
        }
    }
}

/// What the Option key does in a terminal tab. Every macOS terminal (Terminal.app, iTerm2,
/// Ghostty, kitty, Alacritty, Warp) lets Option type what the keyboard layout puts behind it by
/// default, and offers Meta as a choice; iTerm2, Ghostty and kitty also per side.
public enum TerminalOptionKey: String, Codable, CaseIterable, Sendable {
    /// Option types the layout's characters (@ is Option+2 on the Estonian layout).
    case typesCharacters
    /// Option is Meta (Option+x sends Esc x): Claude Code's Option+P / Option+T, the shell's
    /// Option+B / Option+F. Characters behind Option can't be typed.
    case meta
    /// The left Option is Meta, the right one types characters.
    case leftMeta

    public var title: String {
        switch self {
        case .typesCharacters: return "Types characters (@, {, |…)"
        case .meta: return "Meta key"
        case .leftMeta: return "Left is Meta, right types characters"
        }
    }

    /// Whether Option acts as Meta for a key pressed with the given Option keys held. Keys that
    /// type nothing (arrows, Backspace, Return, Esc, Tab) keep Option as Meta in every mode: the
    /// terminal view does that by itself.
    public func isMeta(leftOptionDown: Bool, rightOptionDown: Bool) -> Bool {
        switch self {
        case .typesCharacters: return false
        case .meta: return true
        case .leftMeta: return leftOptionDown
        }
    }
}

/// App-wide preferences, stored in `~/Singularity/settings.json`.
/// Every field has a default, and a file missing a field (older or hand-edited) still loads.
public struct AppSettings: Codable, Equatable, Sendable {
    public var searchEngine: SearchEngine = .duckDuckGo
    /// Used when `searchEngine` is `.custom`: a URL containing `%s`, e.g. "https://example.com/?q=%s".
    public var customSearchTemplate: String = ""
    /// Font family for terminal tabs; nil = the system's monospaced font.
    public var terminalFontName: String?
    public var terminalFontSize: Double = 13
    /// `exit` (or Ctrl-D) at the prompt closes the terminal tab.
    public var closeTerminalOnExit: Bool = true
    /// What Option does in a terminal tab (Settings → Terminal).
    public var terminalOptionKey: TerminalOptionKey = .typesCharacters
    /// Run terminal tabs through the owner's installed herdr-core (`hc`), so shells outlive the
    /// app (see `HerdrCore`). Off by default; falls back to the built-in terminal when `hc` is missing.
    public var terminalUsesHerdrCore: Bool = false
    /// How long an agent approval waits in the inbox before counting as "Deny".
    public var agentApprovalTimeoutSeconds: Int = 120
    /// Check for updates by itself (only copies that `UpdatePolicy` allows to update).
    public var checksForUpdates: Bool = true
    /// The launcher buttons in the sidebar's bottom row (Settings → Terminal → Launchers). A file
    /// without this key gets Claude Code and Codex; an empty list stays empty.
    public var launchers: [Launcher] = Launcher.defaults
    /// The sidebar's width in points, one for all Spaces (see `SidebarLayout`).
    public var sidebarWidth: Double = SidebarLayout.defaultWidth
    /// View → Hide Sidebar. Hidden, it slides out at the window's left edge (`SidebarPeek`).
    public var sidebarHidden: Bool = false

    /// The plugin whose page the panel beside the page shows; nil = the panel is closed.
    public var pluginPanel: String?
    /// The panel's width in points (see `PluginPanelLayout`).
    public var pluginPanelWidth: Double = PluginPanelLayout.defaultWidth

    /// Where threads live (Settings → Threads); nil = `<root>/threads` (`Paths.threadsDefaultDirectory`).
    public var threadsFolder: String?
    /// The global capture hotkey, as `KeyChord` text ("Control+Option+Space"); empty = off.
    public var captureHotKey: String? = "Control+Option+Space"
    /// The topic sidebar's folded groups (`TopicGroupKind` raw values), the same in every window.
    /// Only "waiting on you" is open by default; an empty list stays empty (all open).
    public var collapsedTopicGroups: [String] = [TopicGroupKind.waitingOnOthers.rawValue, TopicGroupKind.agentWorking.rawValue]
    /// Today's hour limit: active hours a day before its one notice (and one more 30 minutes later).
    public var todayHourLimit: Double = 4
    /// The connector URLs (or URL patterns) Today may use, chosen in Settings.
    public var todayConnectors: [String] = []
    /// The limits of `todayHourLimit` (Settings' stepper uses the same).
    public static let todayHourLimitRange: ClosedRange<Double> = 1...12

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings()
        searchEngine = (try? container.decodeIfPresent(SearchEngine.self, forKey: .searchEngine)) ?? defaults.searchEngine
        // `try?` everywhere: one field of the wrong type falls back to its default instead of
        // resetting every setting.
        customSearchTemplate = (try? container.decodeIfPresent(String.self, forKey: .customSearchTemplate)) ?? defaults.customSearchTemplate
        terminalFontName = (try? container.decodeIfPresent(String.self, forKey: .terminalFontName)) ?? nil
        terminalFontSize = (try? container.decodeIfPresent(Double.self, forKey: .terminalFontSize)) ?? defaults.terminalFontSize
        closeTerminalOnExit = (try? container.decodeIfPresent(Bool.self, forKey: .closeTerminalOnExit)) ?? defaults.closeTerminalOnExit
        terminalOptionKey = (try? container.decodeIfPresent(TerminalOptionKey.self, forKey: .terminalOptionKey)) ?? defaults.terminalOptionKey
        terminalUsesHerdrCore = (try? container.decodeIfPresent(Bool.self, forKey: .terminalUsesHerdrCore)) ?? defaults.terminalUsesHerdrCore
        agentApprovalTimeoutSeconds = (try? container.decodeIfPresent(Int.self, forKey: .agentApprovalTimeoutSeconds))
            ?? defaults.agentApprovalTimeoutSeconds
        checksForUpdates = (try? container.decodeIfPresent(Bool.self, forKey: .checksForUpdates)) ?? defaults.checksForUpdates
        launchers = Launcher.decodeList(from: container, forKey: .launchers) ?? defaults.launchers
        sidebarWidth = SidebarLayout.clamp((try? container.decodeIfPresent(Double.self, forKey: .sidebarWidth)) ?? defaults.sidebarWidth)
        sidebarHidden = (try? container.decodeIfPresent(Bool.self, forKey: .sidebarHidden)) ?? defaults.sidebarHidden
        pluginPanel = (try? container.decodeIfPresent(String.self, forKey: .pluginPanel)) ?? nil
        pluginPanelWidth = PluginPanelLayout.clamp((try? container.decodeIfPresent(Double.self, forKey: .pluginPanelWidth)) ?? defaults.pluginPanelWidth)
        threadsFolder = (try? container.decodeIfPresent(String.self, forKey: .threadsFolder)) ?? nil
        captureHotKey = (try? container.decodeIfPresent(String.self, forKey: .captureHotKey)) ?? defaults.captureHotKey
        collapsedTopicGroups = (try? container.decodeIfPresent([String].self, forKey: .collapsedTopicGroups)) ?? defaults.collapsedTopicGroups
        let hours = (try? container.decodeIfPresent(Double.self, forKey: .todayHourLimit)) ?? defaults.todayHourLimit
        todayHourLimit = hours.isFinite ? min(max(hours, Self.todayHourLimitRange.lowerBound), Self.todayHourLimitRange.upperBound)
            : defaults.todayHourLimit
        todayConnectors = (try? container.decodeIfPresent([String].self, forKey: .todayConnectors)) ?? defaults.todayConnectors
    }

    /// The search template in effect. A custom template that isn't an http(s) URL containing `%s`
    /// falls back to DuckDuckGo, so a typo never breaks searching.
    public var searchTemplate: String {
        if let template = searchEngine.template { return template }
        return Self.isValidSearchTemplate(customSearchTemplate) ? customSearchTemplate : SearchEngine.duckDuckGo.template!
    }

    /// Name shown in the palette ("Search Google"); "DuckDuckGo" when a custom template is invalid.
    public var searchEngineName: String {
        if searchEngine != .custom { return searchEngine.title }
        guard Self.isValidSearchTemplate(customSearchTemplate),
              let host = URL(string: customSearchTemplate.replacingOccurrences(of: "%s", with: "x"))?.host() else {
            return SearchEngine.duckDuckGo.title
        }
        return host
    }

    public static func isValidSearchTemplate(_ template: String) -> Bool {
        guard template.contains("%s"),
              let url = URL(string: template.replacingOccurrences(of: "%s", with: "test")),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host() != nil else { return false }
        return true
    }
}
