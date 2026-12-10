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

    /// The strip as a plugin gets it: `[{tabID, kind, title, oneOff?, state?, badge?}]`, titles
    /// cleaned to one line, `state` only for a terminal (its board row, else "unknown"), `badge`
    /// only when the topic's agent set one.
    public static func itemsJSON(_ items: [TopicItem]) -> JSONValue {
        .array(items.map { item in
            var entry: [String: JSONValue] = [
                "tabID": .string(item.tabID.uuidString.lowercased()),
                "kind": .string(kindName(item.kind)),
                "title": .string(InboxText.clean(item.title, limit: titleLimit)),
            ]
            if item.isOneOff { entry["oneOff"] = .bool(true) }
            if let badge = item.badge { entry["badge"] = .number(Double(badge)) }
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
    /// is a folder, else the topic's own folder `<dataFolder>/topics/<topic id>/work` (R-39), made
    /// here (empty, 0700) when missing and never emptied. Never the data folder itself: every
    /// topic's conversation lives under it. `PluginProcess` starts programs here, and
    /// `singularity.topic.context` reports it.
    public func directory(home: String, dataFolder: String, topicID: UUID) -> String {
        if let project = workingDirectory.map({ Self.expand($0, home: home) }) {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: project, isDirectory: &isDirectory), isDirectory.boolValue {
                return project
            }
        }
        let work = Self.workFolder(dataFolder: dataFolder, topicID: topicID)
        try? FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return work
    }

    /// `<dataFolder>/topics/<topic id, lower case>/work`: beside the plugin's `topics/<id>/`
    /// conversation folder (the plugin names it in lower case), not inside what it keeps there.
    public static func workFolder(dataFolder: String, topicID: UUID) -> String {
        (dataFolder.hasSuffix("/") ? String(dataFolder.dropLast()) : dataFolder)
            + "/topics/" + topicID.uuidString.lowercased() + "/work"
    }
}

/// Where a topic agent's Read, Grep and Glob run without a card (R-36, R-39, R-40), decided by the
/// app (`singularity.topic.resolvePath` answers only inside or not): the topic's working folder,
/// its own thread file, and from the Space account's folder only `CLAUDE.md`, `skills/`,
/// `commands/`, `agents/`, `plugins/cache/` and `plugins/marketplaces/`. The plugin's data folder
/// (every topic's conversation), the threads folder (every Space's thread files) and the account
/// folder (transcripts, history, settings) are closed: a path in one of them counts only when a
/// root strictly inside that folder holds it, and a path that holds one of them (a search over a
/// project around them, the home folder say) never counts (R-42). Every path is resolved
/// (`TopicCards.resolvedPath`); a root that can't be resolved is left out.
public struct TopicReadRoots: Equatable, Sendable {
    /// The account folder's entries a topic agent reads (the account's own instructions and tools).
    public static let accountEntries = ["CLAUDE.md", "skills", "commands", "agents", "plugins/cache", "plugins/marketplaces"]

    /// What the app knows, unresolved.
    public struct Inputs: Equatable, Sendable {
        public var cwd: String
        /// For a topic without a project: where the work folder must resolve, relative to the
        /// resolved data folder (`topics/<id>/work`). One that resolves elsewhere (a part of it
        /// made a link, from a terminal say) is no root.
        public var workInData: String?
        public var threadFile: String?
        /// The Space account's folder (`~/.claude` for the default account); nil when unusable.
        public var accountFolder: String?
        public var dataFolder: String
        public var threadsFolder: String
        /// The cwd's per-project Claude memory, `<account>/projects/<slug>/memory` (`projectMemory`),
        /// unresolved; nil for the work folder or an unusable account folder. A root only when it
        /// resolves to exactly that place inside the resolved account folder.
        public var projectMemory: String?

        public init(cwd: String, workInData: String?, threadFile: String?, accountFolder: String?,
                    dataFolder: String, threadsFolder: String, projectMemory: String? = nil) {
            self.cwd = cwd
            self.workInData = workInData
            self.threadFile = threadFile
            self.accountFolder = accountFolder
            self.dataFolder = dataFolder
            self.threadsFolder = threadsFolder
            self.projectMemory = projectMemory
        }

        /// These inputs with `projectMemory` filled in for the cwd (`TopicReadRoots.projectMemory`):
        /// only for a project (never the work folder) and an account folder that exists as a
        /// folder. Touches the disk (the cwd's git root): off the main actor.
        public func withProjectMemory() -> Inputs {
            var copy = self
            copy.projectMemory = nil
            var isDirectory: ObjCBool = false
            guard workInData == nil, let account = accountFolder,
                  FileManager.default.fileExists(atPath: account, isDirectory: &isDirectory), isDirectory.boolValue
            else { return copy }
            copy.projectMemory = TopicReadRoots.projectMemory(account: account, cwd: cwd)
            return copy
        }
    }

    /// Resolved roots a path may be in.
    public var allowed: [String]
    /// Resolved folders a path in which needs a root strictly inside them.
    public var closed: [String]

    public init(allowed: [String], closed: [String]) {
        self.allowed = allowed
        self.closed = closed
    }

    /// Resolves `inputs` (touches the disk: off the main actor).
    public static func make(_ inputs: Inputs, resolve: (String) -> String? = TopicCards.resolvedPath) -> TopicReadRoots {
        var allowed: [String] = []
        let data = resolve(inputs.dataFolder)
        if let cwd = resolve(inputs.cwd) {
            if let work = inputs.workInData {
                if let data, cwd == (data == "/" ? "" : data) + "/" + work { allowed.append(cwd) }
            } else {
                allowed.append(cwd)
            }
        }
        if let file = inputs.threadFile.flatMap(resolve) { allowed.append(file) }
        if let account = inputs.accountFolder {
            let base = account.hasSuffix("/") ? String(account.dropLast()) : account
            allowed += accountEntries.compactMap { resolve(base + "/" + $0) }
            if let memory = memoryRoot(inputs, resolve: resolve) { allowed.append(memory) }
        }
        let closed = [data, resolve(inputs.threadsFolder), inputs.accountFolder.flatMap(resolve)].compactMap { $0 }
        return TopicReadRoots(allowed: allowed, closed: closed)
    }

    /// The cwd's memory folder, resolved, when it is a root (never the work folder's): only
    /// `<account>/projects/<one name>/memory`, and only when it resolves to exactly that place, so a
    /// link there (to another project's memory, to the threads folder) is none. Other projects,
    /// transcripts and `projects` stay closed. Shared by `make` and `TopicProjectFiles`.
    public static func memoryRoot(_ inputs: Inputs, resolve: (String) -> String? = TopicCards.resolvedPath) -> String? {
        guard inputs.workInData == nil, let account = inputs.accountFolder, let memory = inputs.projectMemory else { return nil }
        let base = account.hasSuffix("/") ? String(account.dropLast()) : account
        guard memory.hasPrefix(base + "/projects/"), let resolvedAccount = resolve(base) else { return nil }
        let rest = memory.dropFirst(base.count + "/projects/".count)
        let parts = rest.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1] == "memory", !parts[0].isEmpty, parts[0] != ".", parts[0] != "..",
              let resolved = resolve(memory),
              resolved == (resolvedAccount == "/" ? "" : resolvedAccount) + "/projects/" + rest else { return nil }
        return resolved
    }

    // MARK: - The cwd's project memory (spec 2026-12-10 item 3; spike Q9, Q10)

    /// Claude Code's folder name for a path under `<account>/projects/` (spike Q10): every UTF-16
    /// code unit outside [A-Za-z0-9] becomes "-" (so "ä" one, an emoji two; never normalised).
    /// Longer than 200: its first 200, then "-" and the base-36 of the absolute Java-style hash of
    /// the path itself (`h = (h << 5) - h + unit | 0`).
    public static func projectSlug(_ path: String) -> String {
        let units = path.utf16
        let slug = String(String.UnicodeScalarView(units.map { unit -> Unicode.Scalar in
            let ascii = (0x30...0x39).contains(unit) || (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit)
            return ascii ? Unicode.Scalar(UInt8(unit)) : "-"
        }))
        guard units.count > 200 else { return slug }
        var hash: Int32 = 0
        for unit in units { hash = (hash &<< 5) &- hash &+ Int32(unit) }
        return String(slug.prefix(200)) + "-" + base36Magnitude(hash)
    }

    /// `Math.abs(h).toString(36)`: the magnitude, so Int32.min is 2147483648 (abs would trap).
    public static func base36Magnitude(_ value: Int32) -> String {
        String(value.magnitude, radix: 36)
    }

    /// The folder Claude Code keys a cwd's memory by (spike Q9): the canonical git root of
    /// `resolvedCwd` (already symlink-free), else `resolvedCwd` itself. Read from files only, no
    /// `git`: walking up, the first folder with a `.git`. A `.git` folder: that folder. A `.git`
    /// file naming `<main>/.git/worktrees/<name>` (a linked worktree) whose `gitdir` file points
    /// back at this `.git`: `<main>`, the main worktree's root. Any other `.git` file (a planted
    /// one, a submodule): the folder that holds it.
    public static func memoryKeyFolder(resolvedCwd: String) -> String {
        let fm = FileManager.default
        var folder = resolvedCwd
        while true {
            let dotGit = (folder == "/" ? "" : folder) + "/.git"
            var isDirectory: ObjCBool = false
            if fm.fileExists(atPath: dotGit, isDirectory: &isDirectory) {
                if isDirectory.boolValue { return folder }
                // Only a regular file is read (a FIFO would block the read for ever); anything
                // else (a FIFO, a socket, a device, a link to one): the cwd's own key.
                guard isRegularFile(dotGit) else { return resolvedCwd }
                return linkedWorktreeMain(dotGit: dotGit, folder: folder) ?? folder
            }
            guard folder != "/", !folder.isEmpty else { return resolvedCwd }
            let parent = (folder as NSString).deletingLastPathComponent
            folder = parent.isEmpty ? "/" : parent
        }
    }

    /// `<main>` for a linked worktree's `.git` file, nil for anything else.
    private static func linkedWorktreeMain(dotGit: String, folder: String) -> String? {
        guard let gitdir = pointer(in: dotGit, prefix: "gitdir:", relativeTo: folder) else { return nil }
        let parts = gitdir.split(separator: "/")
        guard parts.count >= 4, parts[parts.count - 3] == ".git", parts[parts.count - 2] == "worktrees" else { return nil }
        let main = "/" + parts.dropLast(3).joined(separator: "/")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: (main == "/" ? "" : main) + "/.git", isDirectory: &isDirectory),
              isDirectory.boolValue,
              // The worktree's own record must name this `.git`: anyone can write a `.git` file.
              let back = pointer(in: gitdir + "/gitdir", prefix: nil, relativeTo: gitdir),
              back == TopicCards.resolvedPath(dotGit) else { return nil }
        return main
    }

    /// The path a small git pointer file holds (`gitdir: <path>`, or the whole first line), made
    /// absolute against `relativeTo`, tidied and resolved; nil when unreadable or odd.
    private static func pointer(in file: String, prefix: String?, relativeTo base: String) -> String? {
        guard isRegularFile(file), let handle = FileHandle(forReadingAtPath: file) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4096), let text = String(data: data, encoding: .utf8),
              var line = text.split(whereSeparator: \.isNewline).first.map(String.init) else { return nil }
        if let prefix {
            guard line.hasPrefix(prefix) else { return nil }
            line = String(line.dropFirst(prefix.count))
        }
        line = line.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty, !line.contains("\0") else { return nil }
        let absolute = line.hasPrefix("/") ? line : (base == "/" ? "" : base) + "/" + line
        return TopicCards.resolvedPath(URL(filePath: absolute).standardized.path)
    }

    /// A git pointer file is at most this big; a bigger one isn't read.
    static let pointerFileLimit: off_t = 64 * 1024

    /// `path` itself (not where a link points: lstat) is a regular file of at most
    /// `pointerFileLimit` bytes. Checked before opening, so a FIFO is never opened.
    private static func isRegularFile(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFREG && info.st_size <= pointerFileLimit
    }

    /// `<account>/projects/<slug>/memory` for a topic agent started in `cwd` (as given; resolved
    /// here, symlinks followed): the slug of `memoryKeyFolder`. Nil when `cwd` can't be resolved.
    /// Touches the disk.
    public static func projectMemory(account: String, cwd: String) -> String? {
        guard let resolved = TopicCards.resolvedPath(cwd) else { return nil }
        let base = account.hasSuffix("/") ? String(account.dropLast()) : account
        return base + "/projects/" + projectSlug(memoryKeyFolder(resolvedCwd: resolved)) + "/memory"
    }

    /// Whether `path`, already resolved, is inside a root and, for every closed folder it is in,
    /// inside a root strictly inside that folder; and holds no closed folder itself (R-42: a Grep or
    /// Glob over a project that holds the threads or data folder would search them all).
    public func contains(_ path: String) -> Bool {
        guard !closed.contains(where: { Self.isInside($0, path) }) else { return false }
        let holders = allowed.filter { Self.isInside(path, $0) }
        guard !holders.isEmpty else { return false }
        return closed.allSatisfy { folder in
            !Self.isInside(path, folder) || holders.contains { $0 != folder && Self.isInside($0, folder) }
        }
    }

    /// `target` is `root` or inside it (both absolute): a separator-aware prefix check.
    public static func isInside(_ target: String, _ root: String) -> Bool {
        guard target.hasPrefix("/"), root.hasPrefix("/") else { return false }
        let folder = root.hasSuffix("/") ? root : root + "/"
        return target == root || target + "/" == folder || target.hasPrefix(folder)
    }
}

// MARK: - Paths a topic agent reads (R-37)

extension TopicCards {
    /// Where an absolute `path` really points, as the app (outside the plugin sandbox, which can't
    /// look at the owner's folders) sees it, for `singularity.topic.resolvePath`'s inside-or-not
    /// answer (`TopicReadRoots`; the path itself never goes back to the plugin): the nearest existing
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
