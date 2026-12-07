import Foundation

/// What text the Assistant may ask to have pasted into a terminal. The card shows exactly the
/// text this returns, and that same text is what gets sent.
public enum TerminalSendRules {
    public static let maxLength = 4000

    public enum Refusal: Error, Equatable { case empty, tooLong, hiddenCharacters, needsOneLine }

    /// Trims, then refuses: empty; > 4000 characters; any control character except "\n" and "\t"
    /// (this also catches ESC, so the paste-end sequence can't be smuggled in); anything
    /// `InboxText.cleanBlock(_, limit: .max)` would change (invisible and direction characters), so
    /// the card shows exactly this; a newline or a tab when `bracketedPaste` is false (without
    /// bracketed paste a newline would press Return in the middle of the text, and a tab would make
    /// a shell run its completion).
    public static func check(_ text: String, bracketedPaste: Bool) -> Result<String, Refusal> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .failure(.empty) }
        // Scalars, not Characters: one grapheme can carry any number of combining marks.
        if trimmed.unicodeScalars.count > maxLength { return .failure(.tooLong) }
        for scalar in trimmed.unicodeScalars where scalar != "\n" && scalar != "\t" && isHidden(scalar) {
            return .failure(.hiddenCharacters)
        }
        if InboxText.cleanBlock(trimmed, limit: .max) != trimmed { return .failure(.hiddenCharacters) }
        if !bracketedPaste && trimmed.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\t" }) {
            return .failure(.needsOneLine)
        }
        return .success(trimmed)
    }

    /// Characters that are invisible or that a card would draw differently from what is sent:
    /// controls, format characters (zero-width, direction, tags, soft hyphen), line and paragraph
    /// separators, unassigned/private-use/surrogate code points, and the blank "filler" letters.
    private static func isHidden(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .unassigned, .privateUse, .surrogate:
            return true
        default: break
        }
        switch s.value {
        case 0x034F, 0x115F, 0x1160, 0x3164, 0xFFA0, 0x2800: return true
        default: return false
        }
    }

    /// A terminal's title or program name as a card names it: the quote marks “ ” " become ', so
    /// a title can't close the card's own quotes and go on in the card's voice; then cleaned
    /// (`InboxText.clean`: one line, no invisible characters) and cut to `limit` characters with
    /// "…". The title and program name are untrusted (the program in front sets the title).
    public static func cardName(_ text: String, limit: Int) -> String {
        var replaced = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\u{201C}", "\u{201D}", "\"": replaced.append("'")
            default: replaced.append(scalar)
            }
        }
        return InboxText.clean(String(replaced), limit: limit)
    }

    /// The send card's detail: the program first (cut to 40), then the terminal's title (cut to
    /// 60), so a long or hostile title can't push the program out of sight or name another one.
    public static func sendDetail(title: String, program: String?) -> String {
        // nil: the shell sits at its prompt. A name that cleans to nothing still names something.
        let program = program.map { cardName($0, limit: 40) }.map { $0.isEmpty ? "a program" : $0 } ?? "the shell"
        return "Goes to \(program) in “\(cardName(title, limit: 60))”. It will be pasted and Return will be pressed."
    }

    public static func message(_ refusal: Refusal) -> String {
        switch refusal {
        case .empty: "There is no text to send."
        case .tooLong: "The text is longer than \(maxLength) characters."
        case .hiddenCharacters: "The text has control or invisible characters, which can't be sent."
        case .needsOneLine: "This terminal takes one line at a time."
        }
    }
}

/// The two keys a topic's agent may press in its topic's terminals (topic workspace spec): Esc
/// and Ctrl-C, each written as one byte. No other key exists for any agent.
public enum TerminalKey: String, Sendable, CaseIterable {
    case escape
    case ctrlC

    /// What the terminal is sent: ESC (0x1B) or ETX (0x03, what Ctrl-C types).
    public var byte: UInt8 {
        switch self {
        case .escape: 0x1B
        case .ctrlC: 0x03
        }
    }
}

/// The part of a terminal's screen an agent may read.
public enum TerminalScreenText {
    public static let defaultLines = 100, maxLines = 500, maxCharacters = 32_000

    /// The last `lines` rows (clamped 1…500, default 100), trailing blank rows dropped, joined with
    /// "\n", cut from the front to 32 000 characters (the newest text stays).
    public static func tail(_ rows: [String], lines: Int?) -> String {
        let wanted = min(max(lines ?? defaultLines, 1), maxLines)
        var kept = rows[...]
        while let last = kept.last, last.trimmingCharacters(in: .whitespaces).isEmpty { kept = kept.dropLast() }
        let text = kept.suffix(wanted).joined(separator: "\n")
        return text.count > maxCharacters ? String(text.suffix(maxCharacters)) : text
    }
}

/// Answers to a held question (Claude Code's AskUserQuestion), as a model gives them.
public enum QuestionAnswerRules {
    public struct Answer: Equatable, Sendable {
        public var question: String
        public var answer: [String]
        public init(question: String, answer: [String]) {
            self.question = question
            self.answer = answer
        }
    }

    private static func key(_ text: String) -> String {
        // The same cleaning `ClaudeHook.answerReply` uses to find a question or label again.
        InboxText.clean(text, limit: InboxText.messageLimit)
    }

    /// Every held question answered exactly once, every label one of its options, one label unless
    /// multiSelect (then at least one, none twice). Returns what `InboxCenter.answerQuestion`
    /// takes (cleaned question → cleaned labels), or nil.
    public static func check(_ answers: [Answer], questions: [InboxQuestion]) -> [String: [String]]? {
        guard !questions.isEmpty, answers.count == questions.count else { return nil }
        var given: [String: [String]] = [:]
        for item in answers {
            let k = key(item.question)
            if given[k] != nil { return nil }
            given[k] = item.answer.map(key)
        }
        var result: [String: [String]] = [:]
        for question in questions {
            let k = key(question.question)
            guard result[k] == nil, let labels = given[k] else { return nil }
            let options = Set(question.options.map(key))
            guard labels.allSatisfy(options.contains), Set(labels).count == labels.count else { return nil }
            if question.multiSelect ? labels.isEmpty : labels.count != 1 { return nil }
            result[k] = labels
        }
        return result.count == given.count ? result : nil
    }

    /// One line per question for the card: "<question> → <label>, <label>".
    public static func cardText(_ answers: [String: [String]], questions: [InboxQuestion]) -> String {
        questions.compactMap { q in
            let k = key(q.question)
            guard let labels = answers[k] else { return nil }
            return "\(k) → \(labels.joined(separator: ", "))"
        }.joined(separator: "\n")
    }
}
