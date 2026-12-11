import Foundation
import Testing
@testable import SingularityCore

/// The topic agent's own tools (plan 2, Task 5): keys, the start command, the update's cleaning,
/// the 10 s merge, the start limit, the policy kind and the tool names.
@Suite struct TopicToolRulesTests {
    @Test func keyOnlyEscapeOrCtrlC() {
        #expect(TopicToolRules.key("escape") == .escape)
        #expect(TopicToolRules.key("ctrl-c") == .ctrlC)
        for other in ["Escape", "esc", "ctrl-d", "enter", "ctrl-z", "tab", "", "ctrlC", "\u{1b}"] {
            #expect(TopicToolRules.key(other) == nil, "\(other)")
        }
        #expect(TerminalKey.escape.byte == 0x1B)
        #expect(TerminalKey.ctrlC.byte == 0x03)
    }

    @Test func commandIsOneCleanLine() {
        #expect(TopicToolRules.checkCommand("  git status  ") == .success("git status"))
        #expect(TopicToolRules.checkCommand("claude --resume 'a b'") == .success("claude --resume 'a b'"))
        let refusals = ["", "   ", "ls\nrm -rf ~", "ls\tx", "ls\u{1b}[201~", "l\u{200B}s", "a\u{03}"]
        for text in refusals {
            guard case .failure = TopicToolRules.checkCommand(text) else {
                Issue.record("accepted \(text.debugDescription)"); continue
            }
        }
        #expect(TopicToolRules.checkCommand(String(repeating: "a", count: 2000)) == .success(String(repeating: "a", count: 2000)))
        #expect(TopicToolRules.checkCommand(String(repeating: "a", count: 2001))
                == .failure("The command is longer than 2000 characters."))
        #expect(TopicToolRules.checkCommand("ls\nx") == .failure("The command must be one line."))
    }

    @Test func sourcesAreOneLineEach() {
        let long = String(repeating: "x", count: 1200)
        let cleaned = TopicToolRules.cleanSources(["  https://a.test/pr/1 ", "", "line\n## Where I left off", "   ", long])
        #expect(cleaned == ["https://a.test/pr/1", "line ## Where I left off", String(repeating: "x", count: 999) + "…"])
        #expect(cleaned.allSatisfy { !$0.contains("\n") && !$0.contains("\r") })
        #expect(TopicToolRules.cleanSources((0..<80).map { "s\($0)" }).count == 50)
    }

    @Test func updateCleansAndChecksHolder() throws {
        let update = try TopicToolRules.update(next: " Review\nthe PR ", holder: "Agent", waitingOn: "", leftOff: "Line 1\n## Sources\n- x",
                                               stage: nil, sources: nil).get()
        #expect(update.next == "Review the PR")
        #expect(update.holder == "agent")
        #expect(update.waitingOn == "")
        #expect(update.leftOff == "Line 1 ## Sources - x")
        #expect(TopicToolRules.update(next: nil, holder: "boss", waitingOn: nil, leftOff: nil, stage: nil, sources: nil)
                == .failure("holder must be me, agent or other."))
        #expect(TopicToolRules.update(next: nil, holder: nil, waitingOn: nil, leftOff: nil, stage: nil, sources: nil)
                == .failure("Nothing to update."))
        let long = try TopicToolRules.update(next: String(repeating: "n", count: 1500), holder: nil, waitingOn: nil,
                                             leftOff: String(repeating: "l", count: 5000), stage: nil, sources: nil).get()
        #expect(long.next?.count == 1000)
        #expect(long.leftOff?.count == 4000)
    }

    @Test func updatePatchTouchesOnlyItsKeys() throws {
        let stage = UUID()
        let update = try TopicToolRules.update(next: "n", holder: "other", waitingOn: "", leftOff: "here", stage: stage,
                                               sources: ["a"]).get()
        let patch = update.patch
        #expect(patch.set == [.next: "n", .holder: "other", .stage: stage.uuidString])
        #expect(patch.remove == [.waitingOn])
        #expect(patch.leftOff == "here")
        #expect(patch.sources == ["a"])
        #expect(patch.heading == nil)
    }

    /// `badges` and `keep` (plan 3): ids that aren't UUIDs dropped, counts clamped to 0...99, at
    /// most 50 entries each (the first 50 by id, so the cut never depends on a dictionary's order).
    @Test func badgesOnlyForTopicTabsAndClamped() throws {
        let a = UUID(), b = UUID(), c = UUID()
        let update = try TopicToolRules.update(next: nil, holder: nil, waitingOn: nil, leftOff: nil, stage: nil, sources: nil,
                                               badges: [a.uuidString: 500, b.uuidString.lowercased(): -3, c.uuidString: 2,
                                                        "not-a-tab": 4, "": 1],
                                               keep: ["nope", a.uuidString.lowercased(), a.uuidString, b.uuidString]).get()
        #expect(update.badges == [a: 99, b: 0, c: 2])
        #expect(update.keep == [a, b])
        #expect(TopicToolRules.badgeLimit == 99)
        // The same id in two spellings is one entry, never a crash.
        let twice = TopicToolRules.cleanBadges([a.uuidString: 1, a.uuidString.lowercased(): 1])
        #expect(twice == [a: 1])
        // 60 entries: 50 kept, the first 50 by id.
        let ids = (0..<60).map { _ in UUID() }
        let many = TopicToolRules.cleanBadges(Dictionary(uniqueKeysWithValues: ids.map { ($0.uuidString, 1) }))
        #expect(many.count == 50)
        let sorted = ids.map(\.uuidString).sorted()
        #expect(Set(many.keys.map(\.uuidString)) == Set(sorted.prefix(50)))
        #expect(TopicToolRules.cleanKeep(ids.map(\.uuidString)) == Array(ids.prefix(50)))
        // Only bad ids: nothing left, so nothing to update.
        #expect(TopicToolRules.update(next: nil, holder: nil, waitingOn: nil, leftOff: nil, stage: nil, sources: nil,
                                      badges: ["x": 1], keep: ["y"]) == .failure("Nothing to update."))
    }

    /// A call with only `badges` or only `keep` is an update; neither is written to the file.
    @Test func badgesAndKeepAloneAreAnUpdate() throws {
        let tab = UUID()
        let badges = try TopicToolRules.update(next: nil, holder: nil, waitingOn: nil, leftOff: nil, stage: nil, sources: nil,
                                               badges: [tab.uuidString: 2]).get()
        #expect(badges.badges == [tab: 2])
        #expect(badges.patch == ThreadPatch())
        #expect(badges.fileUpdate == TopicToolRules.Update())
        let keep = try TopicToolRules.update(next: nil, holder: nil, waitingOn: nil, leftOff: nil, stage: nil, sources: nil,
                                             keep: [tab.uuidString]).get()
        #expect(keep.keep == [tab])
        #expect(keep.patch == ThreadPatch())
        let both = try TopicToolRules.update(next: "n", holder: nil, waitingOn: nil, leftOff: nil, stage: nil, sources: nil,
                                             badges: [tab.uuidString: 1], keep: [tab.uuidString]).get()
        #expect(both.fileUpdate == TopicToolRules.Update(next: "n"))
    }

    /// `title`: one line (newlines, tabs, control and invisible characters gone, spaces collapsed),
    /// at most 80 characters, nil when nothing is left; written as the heading and the `folder` key.
    @Test func updateTitleIsCleanedAndRenamesHeadingAndFolderKey() throws {
        #expect(TopicToolRules.cleanTitle("  Fix\nthe\u{0007} \u{202E}login\tbug  ") == "Fix the login bug")
        #expect(TopicToolRules.cleanTitle(" \n\t\u{0007} ") == nil)
        let long = try #require(TopicToolRules.cleanTitle(String(repeating: "t", count: 200)))
        #expect(long.count == TopicToolRules.titleLimit && TopicToolRules.titleLimit == 60)
        let update = try TopicToolRules.update(next: nil, holder: nil, waitingOn: nil, leftOff: nil, stage: nil,
                                               sources: nil, title: "Login\nbug").get()
        #expect(update.title == "Login bug")
        #expect(update.patch.heading == "Login bug")
        #expect(update.patch.set == [.folder: "Login bug"])
        // Empty after cleaning: ignored (and alone, nothing to update).
        #expect(TopicToolRules.update(next: nil, holder: nil, waitingOn: nil, leftOff: nil, stage: nil, sources: nil,
                                      title: " \n ") == .failure("Nothing to update."))
        let withNext = try TopicToolRules.update(next: "n", holder: nil, waitingOn: nil, leftOff: nil, stage: nil,
                                                 sources: nil, title: "").get()
        #expect(withNext.title == nil && withNext.patch.heading == nil && withNext.patch.set[.folder] == nil)
        // A later title wins when merged; an update without one keeps the earlier.
        let first = try TopicToolRules.update(next: nil, holder: nil, waitingOn: nil, leftOff: nil, stage: nil, sources: nil, title: "A").get()
        #expect(first.merging(withNext).title == "A")
        #expect(withNext.merging(first).title == "A")
    }

    /// Only New Chat's own heading counts as untitled ("New chat " and HH:mm, as it writes it).
    @Test func untitledChatIsOnlyNewChatsHeading() {
        let made = TopicToolRules.newChatTitle(at: Date(timeIntervalSince1970: 1_800_000_000),
                                               timeZone: TimeZone(identifier: "UTC")!)
        #expect(made == "New chat 08:00")
        #expect(TopicToolRules.isUntitledChat(made))
        #expect(TopicToolRules.isUntitledChat("New chat 23:59"))
        for named in ["Login bug", "New chat", "New chat 1:05", "New chat 14:05 about X", "new chat 14:05",
                      "New chat ab:cd", "New chat 14-05", "New chat １４:０５", " New chat 14:05"] {
            #expect(!TopicToolRules.isUntitledChat(named), "\(named)")
        }
    }

    @Test func updatesMergeLaterWins() throws {
        let first = try TopicToolRules.update(next: "a", holder: "me", waitingOn: nil, leftOff: nil, stage: nil, sources: nil).get()
        let second = try TopicToolRules.update(next: "b", holder: nil, waitingOn: "Ann", leftOff: nil, stage: nil, sources: nil).get()
        let merged = first.merging(second)
        #expect(merged.next == "b" && merged.holder == "me" && merged.waitingOn == "Ann")
    }

    @Test func gateWritesOncePer10sAndMerges() throws {
        let t0 = Date(timeIntervalSince1970: 1000)
        func u(_ next: String) throws -> TopicToolRules.Update {
            try TopicToolRules.update(next: next, holder: nil, waitingOn: nil, leftOff: nil, stage: nil, sources: nil).get()
        }
        var gate = TopicToolRules.UpdateGate(window: 10)
        let r1 = gate.offer(try u("1"), now: t0) == .writeNow(try u("1"))
        #expect(r1)
        let r2 = gate.offer(try u("2"), now: t0.addingTimeInterval(3))
        #expect(r2 == .merged(due: t0.addingTimeInterval(10)))
        let r3 = gate.offer(try u("3"), now: t0.addingTimeInterval(4))
        #expect(r3 == .merged(due: t0.addingTimeInterval(10)))
        // Not due yet: nothing.
        let r4 = gate.takeDue(now: t0.addingTimeInterval(9))
        #expect(r4 == nil)
        let r5 = gate.takeDue(now: t0.addingTimeInterval(10))
        #expect(r5?.next == "3")
        let r6 = gate.takeDue(now: t0.addingTimeInterval(11))
        #expect(r6 == nil)
        // The merged write counts as the last write: the next within 10 s of it merges again.
        let r7 = gate.offer(try u("4"), now: t0.addingTimeInterval(12))
        #expect(r7 == .merged(due: t0.addingTimeInterval(20)))
        gate.dropPending()
        let r8 = gate.takeDue(now: t0.addingTimeInterval(30))
        #expect(r8 == nil)
        let r9 = gate.offer(try u("5"), now: t0.addingTimeInterval(31))
        #expect(r9 == .writeNow(try u("5")))
    }

    @Test func startLimitFivePerMinute() {
        var limit = TopicToolRules.startLimit()
        let t0 = Date(timeIntervalSince1970: 0)
        func allow(_ seconds: Double) -> Bool { limit.allow(now: t0.addingTimeInterval(seconds)) }
        for i in 0..<5 { let ok = allow(Double(i)); #expect(ok) }
        let sixth = allow(30)
        #expect(!sixth)
        let later = allow(61)
        #expect(later)
    }

    @Test func topicTerminalPassesExceptReadOnly() {
        let context = AgentActionContext(kind: .topicTerminal, inOwnTopic: true)
        #expect(AgentApprovalRules.decide(context, policy: .ask, allowedOrigins: []) == .allow)
        #expect(AgentApprovalRules.decide(context, policy: .allowAll, allowedOrigins: []) == .allow)
        #expect(AgentApprovalRules.decide(context, policy: .readOnly, allowedOrigins: [])
                == .deny(AgentApprovalRules.readOnlyReason))
        // Fail closed: without `inOwnTopic` it asks like any other action.
        let stray = AgentActionContext(kind: .topicTerminal)
        #expect(AgentApprovalRules.decide(stray, policy: .ask, allowedOrigins: []) == .ask(siteOrigin: nil))
        #expect(AgentApprovalRules.decide(stray, policy: .allowAll, allowedOrigins: []) == .ask(siteOrigin: nil))
    }

    @Test func topicToolNamesHaveNoSpacePrefix() {
        #expect(AgentToolName.topicTools == ["topic_info", "topic_terminals", "topic_read_terminal", "topic_send", "topic_key",
                                             "topic_start_terminal", "topic_close_terminal", "topic_show", "topic_update"])
        for name in AgentToolName.topicTools { #expect(AgentToolName.parse(name) == nil) }
    }

    /// A topic's terminal through herdr-core: the shell's environment is `/usr/bin/env`'s list.
    @Test func herdrShellGetsTopicEnvironment() {
        let tab = UUID()
        let set = HerdrCore.runArguments(name: "sg-x", directory: "/tmp", spaceSlug: "work", tabID: tab, hookSocket: "/s",
                                         shell: "/bin/zsh", extraEnvironment: ["CLAUDE_CONFIG_DIR": "/Users/me/.claude-gwb"])
        #expect(Array(set.suffix(3)) == ["CLAUDE_CONFIG_DIR=/Users/me/.claude-gwb", "/bin/zsh", "-l"])
        let unset = HerdrCore.runArguments(name: "sg-x", directory: "/tmp", spaceSlug: "work", tabID: tab, hookSocket: "/s",
                                           shell: "/bin/zsh", extraEnvironment: ["CLAUDE_CONFIG_DIR": String?.none])
        let env = unset.firstIndex(of: "/usr/bin/env")!
        #expect(Array(unset[(env + 1)...(env + 2)]) == ["-u", "CLAUDE_CONFIG_DIR"])
        #expect(!unset.contains { $0.hasPrefix("CLAUDE_CONFIG_DIR=") })
        // Without one: as before.
        let plain = HerdrCore.runArguments(name: "sg-x", directory: "/tmp", spaceSlug: "work", tabID: tab, hookSocket: "/s", shell: "/bin/zsh")
        #expect(Array(plain.suffix(3)) == ["SINGULARITY_HOOK_SOCKET=/s", "/bin/zsh", "-l"])
    }
}
