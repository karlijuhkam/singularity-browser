import CoreGraphics
import Foundation
import ImageIO

// The data a topic plugin's stream page draws its cards from (plan 2, Task 7):
// `singularity.topic.items`, `.card`, `.onChange` and `.reportConnectors`. Pure: the app hands in
// the snapshot, the terminal's rows, the strip and the clock. Everything here comes from pages,
// terminals and the account's connector list, so all of it is untrusted text and is cleaned.

/// A claude.ai connector a topic plugin reported for a Space's account (`reportConnectors`).
public struct ReportedConnector: Equatable, Sendable {
    public var name: String
    public var url: String

    public init(name: String, url: String) {
        self.name = name
        self.url = url
    }
}

public enum TopicCards {
    /// A page card's picture: at most this wide (never scaled up) …
    public static let pictureWidth = 480
    /// … and at most this many bytes of JPEG (not of its base64).
    public static let maxJPEGBytes = 60_000
    /// Tried in this order until the picture fits; none fits: no picture.
    public static let qualities: [Double] = [0.8, 0.65, 0.5, 0.35, 0.2, 0.1]
    /// A terminal card's rows: the last 12, each at most 200 characters.
    public static let terminalRows = 12
    public static let rowLimit = 200
    /// A card's or item's title, a page's host.
    public static let titleLimit = 200
    public static let hostLimit = 253
    /// One card per tab per second; a faster ask gets the last answer.
    public static let cardInterval: TimeInterval = 1
    /// At most 4 change events a second per topic.
    public static let changeInterval: TimeInterval = 0.25
    /// Reported connectors: at most 50 per Space, names of one line and 100 characters, addresses
    /// of 2000 characters at most (a longer one is left out, never cut).
    public static let maxConnectors = 50
    public static let connectorNameLimit = 100
    public static let connectorURLLimit = 2000

    // MARK: - The picture

    /// `image` scaled to `width` wide (kept when narrower), as JPEG: the first of `qualities` that
    /// gives at most `maxBytes`; nil when none does (the card then has no picture) or the image
    /// can't be drawn.
    public static func fitJPEG(_ image: CGImage, width: Int = pictureWidth, maxBytes: Int = maxJPEGBytes) -> Data? {
        guard width > 0, image.width > 0, image.height > 0 else { return nil }
        let targetWidth = min(width, image.width)
        let targetHeight = max(1, Int((Double(image.height) * Double(targetWidth) / Double(image.width)).rounded()))
        // Drawn into an opaque RGB bitmap: JPEG has no alpha, and this also scales.
        guard let context = CGContext(data: nil, width: targetWidth, height: targetHeight, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        guard let scaled = context.makeImage() else { return nil }
        for quality in qualities {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(destination, scaled,
                                       [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return nil }
            if data.length <= maxBytes { return data as Data }
        }
        return nil
    }

    // MARK: - Terminal rows

    /// The last 12 rows of a terminal's screen (blank rows under the last written one don't
    /// count, judged after cleaning), each cleaned: escape sequences and strings, control
    /// characters, format characters (Cf: invisible formatting, direction marks, soft hyphens,
    /// tags), line and paragraph separators removed, a tab as four spaces, trailing spaces dropped,
    /// cut to 200. Indents and spacing inside a row stay (a screen is laid out with spaces).
    public static func cleanRows(_ rows: [String]) -> [String] {
        var kept = rows.map(cleanRow)[...]
        while let last = kept.last, last.isEmpty { kept = kept.dropLast() }
        return Array(kept.suffix(terminalRows))
    }

    static func cleanRow(_ row: String) -> String {
        var out = String.UnicodeScalarView()
        var scalars = row.unicodeScalars.makeIterator()
        while let scalar = scalars.next() {
            if scalar == "\u{1B}" {
                skipEscape(&scalars)
            } else if scalar == "\u{9B}" {
                skipCSI(&scalars)           // the one-character (C1) form of Esc [
            } else if scalar == "\t" {
                out.append(contentsOf: "    ".unicodeScalars)
            } else if !isHidden(scalar) {
                out.append(scalar)
            }
        }
        var text = String(out)
        while text.last?.isWhitespace == true { text.removeLast() }
        guard text.count > rowLimit else { return text }
        return String(text.prefix(rowLimit - 1)) + "…"
    }

    /// Never shown in a row: what `InboxText` forbids, any format character (Cf), and line or
    /// paragraph separators (a hidden line break).
    private static func isHidden(_ s: Unicode.Scalar) -> Bool {
        if InboxText.isForbidden(s) { return true }
        switch s.properties.generalCategory {
        case .format, .lineSeparator, .paragraphSeparator: return true
        default: return false
        }
    }

    /// After an Esc: skips a CSI sequence (`[` … a final byte @ to ~), a string (OSC `]`, DCS `P`,
    /// SOS `X`, PM `^`, APC `_`: its whole contents up to ST, Esc \, or BEL), or the one character
    /// of a two-character sequence.
    private static func skipEscape(_ scalars: inout String.UnicodeScalarView.Iterator) {
        guard let next = scalars.next() else { return }
        switch next {
        case "[":
            skipCSI(&scalars)
        case "]", "P", "X", "^", "_":
            while let s = scalars.next() {
                if s == "\u{07}" || s == "\u{9C}" { return }
                if s == "\u{1B}" { _ = scalars.next(); return }
            }
        default:
            return
        }
    }

    private static func skipCSI(_ scalars: inout String.UnicodeScalarView.Iterator) {
        while let s = scalars.next(), !(0x40...0x7E).contains(s.value) {}
    }

    // MARK: - Items

    public static func kindName(_ kind: TabKind) -> String {
        switch kind {
        case .web: "web"
        case .terminal: "terminal"
        case .artifact: "artifact"
        case .plugin: "plugin"
        case .note: "note"
        case .home: "home"
        }
    }

    /// The strip as a plugin gets it: `[{tabID, kind, title, oneOff?, state?}]`, titles cleaned
    /// to one line, `state` only for a terminal (its board row, else "unknown").
    public static func itemsJSON(_ items: [TopicItem]) -> JSONValue {
        .array(items.map { item in
            var entry: [String: JSONValue] = [
                "tabID": .string(item.tabID.uuidString.lowercased()),
                "kind": .string(kindName(item.kind)),
                "title": .string(InboxText.clean(item.title, limit: titleLimit)),
            ]
            if item.isOneOff { entry["oneOff"] = .bool(true) }
            if case .terminal = item.kind { entry["state"] = .string((item.board?.state ?? .unknown).rawValue) }
            return .object(entry)
        })
    }

    // MARK: - Rate limits

    /// One card per tab per second: a faster ask gets the answer kept here. The caller checks its
    /// gates before asking this (a tab that left the topic gets no kept answer).
    public struct CardMemo: Sendable {
        private var answers: [UUID: (at: Date, answer: JSONValue)] = [:]

        public init() {}

        /// The answer given for `tab` less than a second ago, else nil.
        public func recent(_ tab: UUID, now: Date) -> JSONValue? {
            guard let kept = answers[tab], now.timeIntervalSince(kept.at) < TopicCards.cardInterval else { return nil }
            return kept.answer
        }

        public mutating func store(_ tab: UUID, answer: JSONValue, now: Date) {
            answers[tab] = (now, answer)
            // Old answers are of no use: drop them so the memo doesn't grow with every tab.
            answers = answers.filter { now.timeIntervalSince($0.value.at) < TopicCards.cardInterval }
        }
    }

    /// At most one change event per topic per 250 ms. A change inside the 250 ms waits until they
    /// are over, and then the newest state goes (the caller sends what the strip is then).
    public struct ChangeGate: Sendable {
        public enum Offer: Equatable, Sendable {
            /// Send now (counted as sent now).
            case sendNow
            /// Send what the strip is at this time, then call `sent`.
            case later(Date)
            /// A send is already waiting; it will carry this change.
            case alreadyWaiting
        }

        private var lastSent: [UUID: Date] = [:]
        private var waiting: Set<UUID> = []

        public init() {}

        public mutating func offer(_ topic: UUID, now: Date) -> Offer {
            if waiting.contains(topic) { return .alreadyWaiting }
            if let last = lastSent[topic], now.timeIntervalSince(last) < TopicCards.changeInterval {
                waiting.insert(topic)
                return .later(last.addingTimeInterval(TopicCards.changeInterval))
            }
            lastSent[topic] = now
            return .sendNow
        }

        /// The waiting send went out (or had nothing new to say) at `now`.
        public mutating func sent(_ topic: UUID, now: Date) {
            lastSent[topic] = now
            waiting.remove(topic)
        }

        public mutating func forget(_ topic: UUID) {
            lastSent[topic] = nil
            waiting.remove(topic)
        }
    }

    // MARK: - Reported connectors

    /// What a topic plugin reported for a Space's account, kept: http(s) addresses with a host
    /// only, the first of each address, at most 50, names cleaned to one line of 100 characters.
    public static func cleanConnectors(_ reported: [(name: String, url: String)]) -> [ReportedConnector] {
        var kept: [ReportedConnector] = []
        var seen = Set<String>()
        for item in reported {
            guard kept.count < maxConnectors else { break }
            let address = item.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard address.count <= connectorURLLimit, let url = URL(string: address),
                  let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
                  let host = url.host, !host.isEmpty, !seen.contains(address) else { continue }
            seen.insert(address)
            kept.append(ReportedConnector(name: InboxText.clean(item.name, limit: connectorNameLimit), url: address))
        }
        return kept
    }
}

extension ProgramTopicContext {
    /// The folder a topic's program starts in: the topic folder's project (`~` expanded) while it
    /// is a folder, else the plugin's data folder. `PluginProcess` starts programs here, and
    /// `singularity.topic.context` reports it.
    public func directory(home: String, dataFolder: String) -> String {
        if let project = workingDirectory.map({ Self.expand($0, home: home) }) {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: project, isDirectory: &isDirectory), isDirectory.boolValue {
                return project
            }
        }
        return dataFolder
    }
}

// MARK: - Paths a topic agent reads (R-37)

extension TopicCards {
    /// `singularity.topic.resolvePath`: where an absolute `path` really points, as the app (outside
    /// the plugin sandbox, which can't look at the owner's folders) sees it: the nearest existing
    /// ancestor with every symlink followed (`realpath`), then the rest, which doesn't exist yet.
    /// nil (the topic agent then asks on a card) for a path that isn't absolute, holds a NUL or a
    /// "." or ".." part (the tool might resolve those differently), or can't be read all the way:
    /// a part that exists but can't be resolved (a dangling link, no permission) is never skipped.
    public static func resolvedPath(_ path: String) -> String? {
        guard path.hasPrefix("/"), !path.contains("\0"), path.utf8.count <= 4096 else { return nil }
        let parts = path.split(separator: "/").map(String.init)
        if parts.contains(where: { $0 == "." || $0 == ".." }) { return nil }
        var cut = parts.count
        while cut >= 0 {
            let prefix = "/" + parts[0..<cut].joined(separator: "/")
            if let real = realpath(prefix, nil) {
                let base = String(cString: real)
                free(real)
                let rest = parts[cut...]
                if rest.isEmpty { return base }
                return (base == "/" ? "" : base) + "/" + rest.joined(separator: "/")
            }
            guard errno == ENOENT || errno == ENOTDIR else { return nil }
            // Only a part that isn't there at all is passed over: lstat sees a dangling link.
            var info = stat()
            if lstat(prefix, &info) == 0 { return nil }
            guard errno == ENOENT || errno == ENOTDIR else { return nil }
            cut -= 1
        }
        return nil
    }
}
