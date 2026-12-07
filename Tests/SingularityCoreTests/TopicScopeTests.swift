import Foundation
import Testing
@testable import SingularityCore

@Suite struct TopicScopeTests {
    private let url = URL(string: "https://a.test")!

    /// Work: Alpha (with Inner inside), Beta, and a classic tab, a pinned tab, one in each folder.
    private func world() -> (space: Space, alpha: Folder, inner: Folder, beta: Folder,
                             inAlpha: UUID, inInner: UUID, inBeta: UUID, classic: UUID, pinned: UUID) {
        let alpha = Folder(name: "Alpha")
        let inner = Folder(name: "Inner", parentID: alpha.id)
        let beta = Folder(name: "Beta")
        var space = Space(name: "Work", slug: "work", colorHex: "#000000", folders: [alpha, inner, beta])
        let a = BrowserTab(kind: .web(url: url), folderID: alpha.id)
        let i = BrowserTab(kind: .terminal(workingDirectory: "~"), folderID: inner.id)
        let b = BrowserTab(kind: .web(url: url), folderID: beta.id)
        let c = BrowserTab(kind: .web(url: url))
        let p = BrowserTab(kind: .web(url: url), isPinned: true)
        for tab in [a, i, b, c, p] { space.append(tab) }
        return (space, alpha, inner, beta, a.id, i.id, b.id, c.id, p.id)
    }

    @Test func allowsOnlyTopicFolderTree() {
        let w = world()
        #expect(TopicScope.tabIDs(topicFolder: w.alpha.id, space: w.space) == [w.inAlpha, w.inInner])
        #expect(TopicScope.allows(tabID: w.inAlpha, topicFolder: w.alpha.id, space: w.space))
        #expect(TopicScope.allows(tabID: w.inInner, topicFolder: w.alpha.id, space: w.space))
        #expect(!TopicScope.allows(tabID: w.inBeta, topicFolder: w.alpha.id, space: w.space))
        #expect(!TopicScope.allows(tabID: w.classic, topicFolder: w.alpha.id, space: w.space))
        #expect(!TopicScope.allows(tabID: w.pinned, topicFolder: w.alpha.id, space: w.space))
        #expect(!TopicScope.allows(tabID: UUID(), topicFolder: w.alpha.id, space: w.space))
        // The inner folder's topic does not reach up to its parent.
        #expect(TopicScope.tabIDs(topicFolder: w.inner.id, space: w.space) == [w.inInner])
        // A folder the Space doesn't have: nothing.
        #expect(TopicScope.tabIDs(topicFolder: UUID(), space: w.space).isEmpty)
    }

    @Test func accountsCompareNormalised() {
        #expect(TopicScope.sameAccount(nil, nil))
        #expect(TopicScope.sameAccount(nil, ""))
        #expect(TopicScope.sameAccount("  ", nil))
        #expect(TopicScope.sameAccount("~/.claude", nil))
        #expect(TopicScope.sameAccount("~/.claude/", ""))
        #expect(TopicScope.sameAccount("~/.claude-gwb", " ~/.claude-gwb "))
        #expect(!TopicScope.sameAccount("~/.claude-gwb", nil))
        #expect(!TopicScope.sameAccount("~/.claude-gwb", "~/.claude"))
        // Unknown spellings count as another account (switching off is the safe side).
        #expect(!TopicScope.sameAccount("/Users/someone/.claude", nil))
    }

    @Test func switchOffOnlyDifferentAccounts() {
        func space(_ name: String, topics: Bool, folder: String?) -> Space {
            var s = Space(name: name, slug: name.lowercased(), colorHex: "#000000")
            s.topicsEnabled = topics
            s.claudeConfigFolder = folder
            return s
        }
        let gwb = space("Gwb", topics: true, folder: "~/.claude-gwb")
        let gwbOff = space("GwbOff", topics: false, folder: "~/.claude-gwb")
        let personal = space("Personal", topics: true, folder: nil)
        let spelled = space("Spelled", topics: true, folder: "~/.claude")
        let all = [gwb, gwbOff, personal, spelled]
        #expect(TopicScope.assistantSpacesToSwitchOff(spaces: all, assistantConfigFolder: nil) == [gwb.id])
        #expect(TopicScope.assistantSpacesToSwitchOff(spaces: all, assistantConfigFolder: "~/.claude-gwb") == [personal.id, spelled.id])
    }

    @Test func ownTopicOpenAndCloseDoNotAsk() {
        for kind in [AgentActionKind.open, .close] {
            var context = AgentActionContext(kind: kind, pageOrigin: "https://a.test", targetOrigin: "https://b.test")
            #expect(AgentApprovalRules.decide(context, policy: .ask, allowedOrigins: []) != .allow)
            context.inOwnTopic = true
            #expect(AgentApprovalRules.decide(context, policy: .ask, allowedOrigins: []) == .allow)
            #expect(AgentApprovalRules.decide(context, policy: .allowAll, allowedOrigins: []) == .allow)
            // Read-only still refuses.
            #expect(AgentApprovalRules.decide(context, policy: .readOnly, allowedOrigins: []) == .deny(AgentApprovalRules.readOnlyReason))
        }
        // Every other action is under the policy as before, in a topic too.
        for kind in [AgentActionKind.navigate, .click, .type, .pressKey, .dialog, .drag] {
            var context = AgentActionContext(kind: kind, pageOrigin: "https://a.test")
            context.inOwnTopic = true
            #expect(AgentApprovalRules.decide(context, policy: .ask, allowedOrigins: []) == .ask(siteOrigin: "https://a.test"))
        }
        var upload = AgentActionContext(kind: .fileUpload, pageOrigin: "https://a.test")
        upload.inOwnTopic = true
        #expect(AgentApprovalRules.decide(upload, policy: .allowAll, allowedOrigins: []) == .ask(siteOrigin: nil))
    }

    /// A topic inside another topic's folder (made outside the app, or a folder moved in): the
    /// outer topic's agent doesn't reach the inner topic's tabs, nor its subfolders'.
    @Test func innerTopicIsLeftOut() {
        let w = world()
        // Inner (inside Alpha) is a topic of its own.
        #expect(TopicScope.tabIDs(topicFolder: w.alpha.id, space: w.space, otherTopicFolders: [w.inner.id, w.beta.id]) == [w.inAlpha])
        #expect(!TopicScope.allows(tabID: w.inInner, topicFolder: w.alpha.id, space: w.space, otherTopicFolders: [w.inner.id]))
        #expect(TopicScope.allows(tabID: w.inAlpha, topicFolder: w.alpha.id, space: w.space, otherTopicFolders: [w.inner.id]))
        // The inner topic itself keeps its tabs; its own folder in the list changes nothing.
        #expect(TopicScope.tabIDs(topicFolder: w.inner.id, space: w.space, otherTopicFolders: [w.inner.id, w.alpha.id]) == [w.inInner])
    }

    @Test func nestingWithATopicIsRefused() {
        let w = world()
        // Alpha is a topic: Inner (inside it) can't become one.
        #expect(TopicScope.nestsWithTopic(folderID: w.inner.id, topicFolders: [w.alpha.id], space: w.space))
        // Inner is a topic: Alpha (containing it) can't become one.
        #expect(TopicScope.nestsWithTopic(folderID: w.alpha.id, topicFolders: [w.inner.id], space: w.space))
        // Beta sits apart; a folder that is already the topic's own is no nesting.
        #expect(!TopicScope.nestsWithTopic(folderID: w.beta.id, topicFolders: [w.alpha.id, w.inner.id], space: w.space))
        #expect(!TopicScope.nestsWithTopic(folderID: w.alpha.id, topicFolders: [w.alpha.id], space: w.space))
    }
}
