import Foundation

// A thread is one Markdown file (spec 2026-11-30-overview-threads-design.md, "The file").
// This file is the pure text layer: read our frontmatter keys and two body facts, and
// write changes back as a *patch* to the text, so everything we don't know stays as found.

/// Our frontmatter keys, in the order the spec's table lists them (new keys are appended in this order).
public enum ThreadKey: String, CaseIterable, Sendable {
    case id, status, holder
    case waitingOn = "waiting-on"
    case next, space
    case spaceID = "space-id"
    case folder
    case folderID = "folder-id"
    case created, moved, closed
    case snoozedUntil = "snoozed-until"
    case captured
    case topic, stage
}

/// The values found for our keys, as strings after unquoting. Missing key = not in `values`.
public struct ThreadFields: Equatable, Sendable {
    public var values: [ThreadKey: String] = [:]
    public init(values: [ThreadKey: String] = [:]) { self.values = values }
    public subscript(key: ThreadKey) -> String? {
        get { values[key] }
        set { values[key] = newValue }
    }
}

/// A change to a file: keys to set or remove, the "Where I left off" section's text, the title.
public struct ThreadPatch: Equatable, Sendable {
    public var set: [ThreadKey: String] = [:]
    public var remove: Set<ThreadKey> = []
    /// The section's content (without its `## Where I left off` heading line).
    public var leftOff: String?
    /// The text of the first `# ` heading (phase 2's tidy); inserted at the top of the body when missing.
    public var heading: String?
    /// The lines of the `## Sources` section, written as `- <line>`; nil leaves the section as found.
    public var sources: [String]?
    public init(set: [ThreadKey: String] = [:], remove: Set<ThreadKey> = [], leftOff: String? = nil, heading: String? = nil,
                sources: [String]? = nil) {
        self.set = set
        self.remove = remove
        self.leftOff = leftOff
        self.heading = heading
        self.sources = sources
    }
}

public struct ThreadFile: Sendable {
    public var fields: ThreadFields
    /// Our keys whose value the strict subset can't read (a list, a block, a flow value, a broken quote).
    public var unreadable: Set<ThreadKey>
    public var title: String?
    public var leftOff: String?
    /// The `## Sources` section's lines: each trimmed, a leading `- ` removed, empty lines dropped.
    public var sources: [String]

    public static let leftOffHeading = "## Where I left off"
    public static let sourcesHeading = "## Sources"

    public init(text: String) {
        let doc = Doc(text)
        var fields = ThreadFields()
        var unreadable = Set<ThreadKey>()
        if let close = doc.frontmatterClose {
            var i = 1
            while i < close {
                if let (name, raw) = Doc.keyValue(doc.lines[i].text), let key = ThreadKey(rawValue: name) {
                    let continues = i + 1 < close && Doc.isContinuation(doc.lines[i + 1].text)
                    switch Doc.readValue(raw, continues: continues) {
                    case .value(let v): if fields[key] == nil && !unreadable.contains(key) { fields[key] = v }
                    case .empty: break
                    case .unreadable: unreadable.insert(key)
                    }
                }
                i += 1
            }
        }
        self.fields = fields
        self.unreadable = unreadable
        self.title = doc.titleIndex.map { String(doc.lines[$0].text.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
        if let h = doc.leftOffRange {
            let body = doc.lines[(h.lowerBound + 1)..<h.upperBound].map(\.text)
            let joined = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            self.leftOff = joined
        } else {
            self.leftOff = nil
        }
        if let h = doc.sectionRange(ThreadFile.sourcesHeading) {
            self.sources = doc.lines[(h.lowerBound + 1)..<h.upperBound].compactMap { line in
                var t = line.text.trimmingCharacters(in: .whitespaces)
                if t == "-" { return nil }
                if t.hasPrefix("- ") { t = String(t.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
                return t.isEmpty ? nil : t
            }
        } else {
            self.sources = []
        }
    }

    /// Applies `patch` to `text`. nil when the patch touches an unreadable key of ours, or when the
    /// frontmatter is opened but never closed (writing would guess). With an empty patch the text
    /// comes back unchanged.
    public static func apply(_ patch: ThreadPatch, to text: String) -> String? {
        let parsed = ThreadFile(text: text)
        let touched = Set(patch.set.keys).union(patch.remove)
        if !touched.isDisjoint(with: parsed.unreadable) { return nil }

        var doc = Doc(text)
        if doc.frontmatterIsUnterminated && !touched.isEmpty { return nil }

        // 1. Frontmatter keys.
        if !touched.isEmpty {
            if let close = doc.frontmatterClose {
                var closeIndex = close
                // Existing keys change in place; removed keys lose only their own line.
                var seen = Set<ThreadKey>()
                var i = 1
                while i < closeIndex {
                    if let (name, _) = Doc.keyValue(doc.lines[i].text), let key = ThreadKey(rawValue: name) {
                        if patch.remove.contains(key) {
                            doc.lines.remove(at: i)
                            closeIndex -= 1
                            continue
                        }
                        if let value = patch.set[key], !seen.contains(key) {
                            doc.lines[i].text = "\(key.rawValue): \(Doc.quoted(value))"
                        }
                        seen.insert(key)
                    }
                    i += 1
                }
                // New keys at the end of the block, in ThreadKey order.
                let fresh = ThreadKey.allCases.filter { patch.set[$0] != nil && !seen.contains($0) }
                if !fresh.isEmpty {
                    // The line before the insertion point must end its line first (rare: no final newline
                    // can only happen on the closing line, which stays after the new ones).
                    let new = fresh.map { Doc.Line(text: "\($0.rawValue): \(Doc.quoted(patch.set[$0]!))", eol: doc.eol) }
                    doc.lines.insert(contentsOf: new, at: closeIndex)
                }
            } else if !patch.set.isEmpty {
                // No frontmatter: create the block at the top.
                let keys = ThreadKey.allCases.filter { patch.set[$0] != nil }
                var block = [Doc.Line(text: "---", eol: doc.eol)]
                block += keys.map { Doc.Line(text: "\($0.rawValue): \(Doc.quoted(patch.set[$0]!))", eol: doc.eol) }
                block.append(Doc.Line(text: "---", eol: doc.eol))
                doc.lines.insert(contentsOf: block, at: 0)
            }
        }

        // 2. Heading.
        if let heading = patch.heading {
            if let t = doc.titleIndex {
                doc.lines[t].text = "# \(heading)"
            } else {
                let at = doc.bodyStart
                doc.insert([Doc.Line(text: "# \(heading)", eol: doc.eol), Doc.Line(text: "", eol: doc.eol)], at: at)
            }
        }

        // 3. The one section the app owns.
        if let content = patch.leftOff {
            let contentLines = content.replacingOccurrences(of: "\r\n", with: "\n")
                .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let body = contentLines.map { Doc.Line(text: $0, eol: doc.eol) }
            let head = Doc.Line(text: leftOffHeading, eol: doc.eol)
            if let range = doc.leftOffRange {
                // Keep the heading line as found; replace what follows up to the next `## `.
                let hasNext = range.upperBound < doc.lines.count
                var replacement = body
                if hasNext && contentLines.last.map({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? true {
                    replacement.append(Doc.Line(text: "", eol: doc.eol))
                }
                doc.lines.replaceSubrange((range.lowerBound + 1)..<range.upperBound, with: [])
                doc.insert(replacement, at: range.lowerBound + 1)
            } else {
                let start = doc.titleIndex.map { $0 + 1 } ?? doc.bodyStart
                let blank = Doc.Line(text: "", eol: doc.eol)
                if start < doc.lines.count, doc.lines[start].text.trimmingCharacters(in: .whitespaces).isEmpty {
                    // Title followed by a blank line: the section goes after it, with a blank line behind it.
                    let rest = start + 1 < doc.lines.count
                    doc.insert([head] + body + (rest ? [blank] : []), at: start + 1)
                } else {
                    let rest = start < doc.lines.count
                    doc.insert([blank, head] + body + (rest ? [blank] : []), at: start)
                }
            }
        }

        // 4. The Sources section: replaced in place, else created before "Where I left off" (or at the end).
        if let items = patch.sources {
            let body = items.map { Doc.Line(text: "- \($0)", eol: doc.eol) }
            let blank = Doc.Line(text: "", eol: doc.eol)
            if let range = doc.sectionRange(sourcesHeading) {
                // Keep the heading line as found; replace what follows up to the next `## `.
                let hasNext = range.upperBound < doc.lines.count
                doc.lines.replaceSubrange((range.lowerBound + 1)..<range.upperBound, with: [])
                doc.insert(body + (hasNext ? [blank] : []), at: range.lowerBound + 1)
            } else if !items.isEmpty {
                let head = Doc.Line(text: sourcesHeading, eol: doc.eol)
                let at = doc.leftOffRange?.lowerBound ?? doc.lines.count
                let needsBlankBefore = at > doc.bodyStart && !doc.lines[at - 1].text.trimmingCharacters(in: .whitespaces).isEmpty
                let section = (needsBlankBefore ? [blank] : []) + [head] + body + (at < doc.lines.count ? [blank] : [])
                doc.insert(section, at: at)
            }
        }

        return doc.text
    }
}

// MARK: - Line-preserving document

/// The file as lines that each keep their own line ending (so a file with mixed endings only
/// changes where we touch it), plus a BOM if there was one.
private struct Doc {
    struct Line {
        var text: String
        var eol: String   // "", "\n" or "\r\n"
    }

    var lines: [Line] = []
    var bom: Bool = false
    /// The ending new lines get: the first one found in the file, else "\n".
    var eol: String = "\n"

    init(_ text: String) {
        var rest = text
        if text.unicodeScalars.first == "\u{FEFF}" {
            bom = true
            rest = String(text.unicodeScalars.dropFirst())
        }
        var current = ""
        // Swift treats "\r\n" as one Character, so this splits on both endings.
        for ch in rest {
            if ch == "\n" || ch == "\r\n" {
                lines.append(Line(text: current, eol: String(ch)))
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { lines.append(Line(text: current, eol: "")) }
        eol = lines.first(where: { !$0.eol.isEmpty })?.eol ?? "\n"
    }

    var text: String {
        // An inserted line after a last line with no ending needs that ending first.
        var out = bom ? "\u{FEFF}" : ""
        for (i, l) in lines.enumerated() {
            out += l.text
            out += (l.eol.isEmpty && i < lines.count - 1) ? eol : l.eol
        }
        return out
    }

    /// Inserts lines at an index; an unfinished last line before the insertion gets its ending.
    mutating func insert(_ new: [Line], at index: Int) {
        if index > 0, index <= lines.count, lines[index - 1].eol.isEmpty { lines[index - 1].eol = eol }
        lines.insert(contentsOf: new, at: index)
    }

    // MARK: structure

    static func isFence(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("```") || t.hasPrefix("~~~")
    }

    /// Index of the closing `---` when the file starts with a frontmatter block.
    var frontmatterClose: Int? {
        guard let first = lines.first, first.text.trimmingCharacters(in: .whitespaces) == "---" else { return nil }
        var i = 1
        while i < lines.count {
            let t = lines[i].text.trimmingCharacters(in: .whitespaces)
            if t == "---" || t == "..." { return i }
            i += 1
        }
        return nil
    }

    /// A `---` first line that never closes.
    var frontmatterIsUnterminated: Bool {
        guard let first = lines.first, first.text.trimmingCharacters(in: .whitespaces) == "---" else { return false }
        return frontmatterClose == nil
    }

    var bodyStart: Int { frontmatterClose.map { $0 + 1 } ?? 0 }

    /// First `# ` heading of the body (outside code fences).
    var titleIndex: Int? {
        var fenced = false
        for i in bodyStart..<lines.count {
            let t = lines[i].text
            if Doc.isFence(t) { fenced.toggle(); continue }
            if !fenced && t.hasPrefix("# ") { return i }
        }
        return nil
    }

    /// The `## Where I left off` heading's index up to (not including) the next `## ` heading or the end.
    var leftOffRange: Range<Int>? { sectionRange(ThreadFile.leftOffHeading) }

    /// A `## ` section: its heading's index up to (not including) the next `## ` heading or the end.
    func sectionRange(_ heading: String) -> Range<Int>? {
        var fenced = false
        var start: Int?
        for i in bodyStart..<lines.count {
            let t = lines[i].text
            if Doc.isFence(t) { fenced.toggle(); continue }
            if fenced { continue }
            if let s = start {
                if t.hasPrefix("## ") { return s..<i }
            } else if t.trimmingCharacters(in: .whitespaces) == heading {
                start = i
            }
        }
        return start.map { $0..<lines.count }
    }

    // MARK: frontmatter lines

    /// `key: value` at column 0. The colon must be followed by a space, a tab or the end.
    static func keyValue(_ line: String) -> (String, String)? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let name = line[..<colon]
        guard !name.isEmpty, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }) else { return nil }
        let after = line[line.index(after: colon)...]
        guard after.isEmpty || after.first == " " || after.first == "\t" else { return nil }
        return (String(name), after.trimmingCharacters(in: .whitespaces))
    }

    /// An indented line, or a `- ` list item, after a key: that key's value goes on past its line.
    static func isContinuation(_ line: String) -> Bool {
        if line.hasPrefix(" ") || line.hasPrefix("\t") { return !line.trimmingCharacters(in: .whitespaces).isEmpty }
        return line.hasPrefix("- ") || line == "-"
    }

    enum Value { case value(String), empty, unreadable }

    static func readValue(_ raw: String, continues: Bool) -> Value {
        if continues { return .unreadable }
        if raw.isEmpty { return .empty }
        switch raw.first! {
        case "|", ">", "[", "{": return .unreadable
        case "\"": return unquoteDouble(raw).map(Value.value) ?? .unreadable
        case "'": return unquoteSingle(raw).map(Value.value) ?? .unreadable
        default:
            // A plain scalar ends at " #" (a YAML comment).
            if let r = raw.range(of: " #") { return .value(String(raw[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)) }
            return .value(raw)
        }
    }

    static func unquoteDouble(_ raw: String) -> String? {
        var out = ""
        var it = raw.dropFirst().makeIterator()
        while let c = it.next() {
            if c == "\"" {
                // Only a trailing comment may follow the closing quote.
                let tail = String(it).trimmingCharacters(in: .whitespaces)
                return (tail.isEmpty || tail.hasPrefix("#")) ? out : nil
            }
            if c == "\\" {
                guard let n = it.next() else { return nil }
                switch n {
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "r": out.append("\r")
                case "\"": out.append("\"")
                case "\\": out.append("\\")
                case "/": out.append("/")
                default: return nil   // \x, \u and the rest: not in our subset
                }
            } else {
                out.append(c)
            }
        }
        return nil   // never closed
    }

    static func unquoteSingle(_ raw: String) -> String? {
        var out = ""
        var chars = Array(raw.dropFirst())
        var i = 0
        while i < chars.count {
            if chars[i] == "'" {
                if i + 1 < chars.count, chars[i + 1] == "'" { out.append("'"); i += 2; continue }
                let tail = String(chars[(i + 1)...]).trimmingCharacters(in: .whitespaces)
                return (tail.isEmpty || tail.hasPrefix("#")) ? out : nil
            }
            out.append(chars[i])
            i += 1
        }
        chars.removeAll()
        return nil
    }

    /// Plain when safe, else double-quoted: a leading YAML indicator, ": " or " #" inside,
    /// a trailing colon, outer spaces, an empty value, or anything that isn't one plain line.
    static func quoted(_ value: String) -> String {
        let indicators: Set<Character> = ["-", "?", ":", ",", "[", "]", "{", "}", "#", "&", "*", "!", "|", ">", "'", "\"", "%", "@", "`"]
        let needs = value.isEmpty
            || indicators.contains(value.first!)
            || value.contains(": ") || value.contains(" #")
            || value.hasSuffix(":")
            || value != value.trimmingCharacters(in: .whitespaces)
            || value.contains(where: { $0.isNewline || $0 == "\t" || $0 == "\\" || $0 == "\"" })
        guard needs else { return value }
        var out = "\""
        for c in value {
            switch c {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n", "\r\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default: out.append(c)
            }
        }
        return out + "\""
    }
}
