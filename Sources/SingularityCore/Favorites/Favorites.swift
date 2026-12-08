import Foundation

/// What a favorite's tile shows: a number or a plain dot.
public enum FavoriteBadge: Equatable, Sendable {
    case count(Int)
    case dot

    /// "99+" above 99; nil for the dot.
    public var text: String? {
        switch self {
        case .count(let n): return n > 99 ? "99+" : String(n)
        case .dot: return nil
        }
    }
}

/// A web notification a favorite's page raised, already cleaned and cut.
public struct FavoriteNotice: Equatable, Sendable {
    public let title: String
    public let body: String
    public let tag: String?
    public let pageID: Int?

    /// Parses the relay's JSON. Nil for anything that isn't an object, is over 16 000 bytes (UTF-8),
    /// or has neither a title nor a body once cleaned.
    public init?(json: String) {
        guard json.utf8.count <= 16_000,
              let data = json.data(using: .utf8),
              let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let title = InboxText.clean(dict["title"] as? String ?? "", limit: Favorites.titleLimit)
        let body = InboxText.clean(dict["body"] as? String ?? "", limit: Favorites.bodyLimit)
        guard !title.isEmpty || !body.isEmpty else { return nil }
        let tag = InboxText.clean(dict["tag"] as? String ?? "", limit: Favorites.titleLimit)
        var id: Int?
        if let n = dict["id"] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
           let i = dict["id"] as? Int, i >= 0 { id = i }
        self.title = title
        self.body = body
        self.tag = tag.isEmpty ? nil : tag
        self.pageID = id
    }
}

/// One banner per 5 s and 30 an hour, per favorite.
public struct FavoriteBannerLimiter: Sendable {
    private var recent: [UUID: [Date]] = [:]

    public init() {}

    /// True (and recorded) when a banner for `tabID` may be shown at `now`.
    public mutating func allows(_ tabID: UUID, now: Date) -> Bool {
        var times = (recent[tabID] ?? []).filter { now.timeIntervalSince($0) < 3600 }
        defer { recent[tabID] = times }
        if let last = times.last, now.timeIntervalSince(last) < Favorites.bannerGap { return false }
        if times.count >= Favorites.bannersPerHour { return false }
        times.append(now)
        return true
    }
}

public enum Favorites {
    public static let maxPerSpace = 12
    public static let titleLimit = 120
    public static let bodyLimit = 500
    public static let bannerGap: TimeInterval = 5
    public static let bannersPerHour = 30
    public static let crashReloadGap: TimeInterval = 60
    public static let loadRetryFirst: TimeInterval = 30
    public static let loadRetryMax: TimeInterval = 300

    /// Hand-kept (no suffix-list dependency, plan ruling 1): hosts under these take three labels.
    private static let multiLabelSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk", "me.uk", "com.au", "net.au", "org.au", "co.nz", "co.jp",
        "ne.jp", "or.jp", "com.br", "com.cn", "com.hk", "com.sg", "com.tw", "co.in", "co.za", "co.kr",
        "com.mx", "com.tr", "com.ar", "github.io", "gitlab.io", "herokuapp.com", "vercel.app",
        "netlify.app", "pages.dev", "workers.dev", "web.app", "firebaseapp.com", "appspot.com",
        "blogspot.com", "azurewebsites.net", "cloudfront.net", "ngrok.io", "ngrok-free.app",
    ]
    private static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1"]

    private static func normalized(_ host: String) -> String {
        var h = host.lowercased()
        if h.count > 1, h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }  // `[::1]` and `::1` agree
        if h.hasSuffix(".") { h.removeLast() }
        return h
    }

    private static func isIPLiteral(_ h: String) -> Bool {
        h.contains(":") || (!h.isEmpty && h.allSatisfy { $0.isNumber || $0 == "." })
    }

    /// The registrable domain of an http(s) URL; nil for other schemes, no host, or a bare suffix.
    public static func site(of url: URL?) -> String? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let raw = url.host else { return nil }
        let host = normalized(raw)
        guard !host.isEmpty else { return nil }
        if isIPLiteral(host) || !host.contains(".") { return host }
        if multiLabelSuffixes.contains(host) { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard labels.count >= 2, !labels.contains("") else { return nil }
        let lastTwo = labels.suffix(2).joined(separator: ".")
        let take = multiLabelSuffixes.contains(lastTwo) ? 3 : 2
        return labels.suffix(take).joined(separator: ".")
    }

    /// True when a page at `scheme://host` belongs to `site` and may notify: https, or http on loopback.
    public static func isOnSite(scheme: String, host: String, site: String) -> Bool {
        let h = normalized(host), s = normalized(site)
        guard h == s || h.hasSuffix("." + s) else { return false }
        switch scheme.lowercased() {
        case "https": return true
        case "http": return loopbackHosts.contains(h)
        default: return false
        }
    }

    /// The host as shown in banners: `www.` dropped, cleaned like any untrusted text.
    public static func siteName(host: String?) -> String {
        guard var h = host else { return "" }
        if h.lowercased().hasPrefix("www.") { h.removeFirst(4) }
        return InboxText.clean(h, limit: titleLimit)
    }

    private static let leadingCount = try! NSRegularExpression(pattern: #"^\((\d{1,3})\+?\)\s+\S"#)
    private static let trailingCount = try! NSRegularExpression(pattern: #"\S\s+\((\d{1,3})\+?\)$"#)
    private static let leadingDot = try! NSRegularExpression(pattern: #"^[*•]\s+\S"#)

    /// A count the page itself put in its title: "(3) Slack", "Slack (12)", or "* Slack" for a dot.
    public static func titleCount(_ title: String) -> FavoriteBadge? {
        let range = NSRange(title.startIndex..., in: title)
        for re in [leadingCount, trailingCount] {
            if let m = re.firstMatch(in: title, range: range), let r = Range(m.range(at: 1), in: title),
               let n = Int(title[r]) {
                return n > 0 ? .count(n) : nil
            }
        }
        return leadingDot.firstMatch(in: title, range: range) != nil ? .dot : nil
    }

    /// The title's own number wins; else the unseen count; nil when there is nothing.
    public static func badge(title: String, unseen: Int) -> FavoriteBadge? {
        titleCount(title) ?? (unseen > 0 ? .count(unseen) : nil)
    }

    /// How long to wait before reloading a crashed favorite: none, or what is left of the minute.
    public static func crashReloadDelay(lastReload: Date?, now: Date) -> TimeInterval {
        guard let last = lastReload else { return 0 }
        return max(0, crashReloadGap - now.timeIntervalSince(last))
    }

    /// How long a favorite whose load failed (offline at launch) waits before it loads its stored
    /// address again: 30 s, doubling each time, at most 5 minutes. `attempt` counts the retries
    /// since the last page that loaded.
    public static func loadRetryDelay(attempt: Int) -> TimeInterval {
        min(loadRetryFirst * Double(1 << min(max(attempt, 0), 10)), loadRetryMax)
    }

    /// Favorites load at launch unless a test home is set and loading is not asked for.
    public static func loadsAtLaunch(environment: [String: String]) -> Bool {
        environment["SINGULARITY_HOME"] == nil || environment["SINGULARITY_LOAD_FAVORITES"] == "1"
    }
}
