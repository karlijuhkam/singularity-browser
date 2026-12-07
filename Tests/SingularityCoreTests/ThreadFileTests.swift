import Testing
@testable import SingularityCore

@Suite struct ThreadFileTests {
    static let sample = """
    ---
    id: 7f3c9a2e-0d41-4b1a-9a57-1c2e3f4a5b6c
    status: open
    tags:
      - firma
      - invoices
    holder: other
    waiting-on: "Mari: the March numbers"
    created: 2026-11-27T09:14:00+02:00
    ---
    Intro the owner wrote.

    # Invoice export for Firma

    ## Where I left off
    *30 Nov, 14:40*

    - Tabs: one

    ## Links
    - https://example.com
    """

    @Test func parsesOwnKeys() {
        let file = ThreadFile(text: Self.sample)
        #expect(file.fields[.id] == "7f3c9a2e-0d41-4b1a-9a57-1c2e3f4a5b6c")
        #expect(file.fields[.status] == "open")
        #expect(file.fields[.holder] == "other")
        #expect(file.fields[.waitingOn] == "Mari: the March numbers")
        #expect(file.fields[.created] == "2026-11-27T09:14:00+02:00")
        #expect(file.fields[.next] == nil)
        #expect(file.unreadable.isEmpty)
        #expect(file.title == "Invoice export for Firma")
        #expect(file.leftOff == "*30 Nov, 14:40*\n\n- Tabs: one")
    }

    @Test func noFrontmatterIsDefaults() {
        let file = ThreadFile(text: "# Just a note\n\nhello\n")
        #expect(file.fields.values.isEmpty)
        #expect(file.unreadable.isEmpty)
        #expect(file.title == "Just a note")
        #expect(file.leftOff == nil)
        // A "---" later in the file is not frontmatter.
        #expect(ThreadFile(text: "# T\n---\nid: x\n---\n").fields.values.isEmpty)
    }

    @Test func patchKeepsUnknownLinesInPlace() throws {
        var patch = ThreadPatch()
        patch.set[.status] = "closed"
        patch.set[.next] = "Call Mari"
        patch.remove = [.holder]
        let out = try #require(ThreadFile.apply(patch, to: Self.sample))
        let expected = Self.sample
            .replacingOccurrences(of: "status: open", with: "status: closed")
            .replacingOccurrences(of: "holder: other\n", with: "")
            .replacingOccurrences(of: "created: 2026-11-27T09:14:00+02:00\n", with: "created: 2026-11-27T09:14:00+02:00\nnext: Call Mari\n")
        #expect(out == expected)
        #expect(out.contains("tags:\n  - firma\n  - invoices\n"))
    }

    @Test func unreadableOwnKeyBlocksWrites() {
        let text = "---\nwaiting-on:\n  - Mari\n  - Jaan\nstatus: open\nnext: [a, b]\n---\n# T\n"
        let file = ThreadFile(text: text)
        #expect(file.unreadable == [.waitingOn, .next])
        #expect(file.fields[.status] == "open")
        var patch = ThreadPatch()
        patch.set[.waitingOn] = "x"
        #expect(ThreadFile.apply(patch, to: text) == nil)
        var remove = ThreadPatch()
        remove.remove = [.next]
        #expect(ThreadFile.apply(remove, to: text) == nil)
        var other = ThreadPatch()
        other.set[.status] = "closed"
        #expect(ThreadFile.apply(other, to: text) != nil)
        // An unknown key with a list is fine.
        let ok = ThreadFile(text: "---\ntags:\n  - a\nstatus: open\n---\n")
        #expect(ok.unreadable.isEmpty)
    }

    @Test func replacesOnlyLeftOffSection() throws {
        var patch = ThreadPatch()
        patch.leftOff = "*1 Dec*\n\n- new"
        let out = try #require(ThreadFile.apply(patch, to: Self.sample))
        let expected = Self.sample.replacingOccurrences(of: "*30 Nov, 14:40*\n\n- Tabs: one\n", with: "*1 Dec*\n\n- new\n")
        #expect(out == expected)
        #expect(ThreadFile(text: out).leftOff == "*1 Dec*\n\n- new")
    }

    @Test func insertsLeftOffAfterTitle() throws {
        let text = "---\nstatus: open\n---\n# Title\n\nOwner text\n"
        var patch = ThreadPatch()
        patch.leftOff = "- here"
        let out = try #require(ThreadFile.apply(patch, to: text))
        #expect(out == "---\nstatus: open\n---\n# Title\n\n## Where I left off\n- here\n\nOwner text\n")
        // Title is the last line, no trailing newline.
        let out2 = try #require(ThreadFile.apply(patch, to: "# Title"))
        #expect(out2 == "# Title\n\n## Where I left off\n- here\n")
        #expect(ThreadFile(text: out2).leftOff == "- here")
    }

    @Test func quotesWhenNeeded() throws {
        var patch = ThreadPatch()
        patch.set[.next] = "Ask: now"
        patch.set[.waitingOn] = "- dash"
        patch.set[.captured] = "see # this"
        patch.set[.folder] = "Firma invoices"
        patch.set[.space] = "say \"hi\""
        patch.set[.created] = "2026-11-27T09:14:00+02:00"
        let out = try #require(ThreadFile.apply(patch, to: "# T\n"))
        #expect(out.contains("next: \"Ask: now\"\n"))
        #expect(out.contains("waiting-on: \"- dash\"\n"))
        #expect(out.contains("captured: \"see # this\"\n"))
        #expect(out.contains("folder: Firma invoices\n"))
        #expect(out.contains("space: \"say \\\"hi\\\"\"\n"))
        #expect(out.contains("created: 2026-11-27T09:14:00+02:00\n"))
        // New block in ThreadKey order, and it reads back.
        let lines = out.split(separator: "\n").map(String.init)
        #expect(lines.first == "---")
        #expect(lines[1].hasPrefix("waiting-on:")) // the table's order: waiting-on, next, space, folder, created, captured
        #expect(lines[2].hasPrefix("next:"))
        let back = ThreadFile(text: out)
        #expect(back.fields[.next] == "Ask: now")
        #expect(back.fields[.waitingOn] == "- dash")
        #expect(back.fields[.captured] == "see # this")
        #expect(back.fields[.space] == "say \"hi\"")
        #expect(back.title == "T")
    }

    @Test func keepsCRLFAndBOM() throws {
        let text = "\u{FEFF}---\r\nstatus: open\r\n---\r\n# T\r\n\r\n## Where I left off\r\nold\r\n"
        var patch = ThreadPatch()
        patch.set[.holder] = "agent"
        patch.set[.status] = "closed"
        patch.leftOff = "a\nb"
        let out = try #require(ThreadFile.apply(patch, to: text))
        #expect(out == "\u{FEFF}---\r\nstatus: closed\r\nholder: agent\r\n---\r\n# T\r\n\r\n## Where I left off\r\na\r\nb\r\n")
        #expect(ThreadFile(text: text).fields[.status] == "open")
        #expect(ThreadFile(text: text).title == "T")
    }

    @Test func roundTripWithoutPatchIsIdentical() {
        for text in [Self.sample, "", "no frontmatter", "\u{FEFF}---\r\nid: a\r\n---\r\n", "---\nid: a\n", "a\r\nb\nc\r"] {
            #expect(ThreadFile.apply(ThreadPatch(), to: text) == text)
        }
    }

    @Test func readsTopicAndStage() {
        let f = ThreadFile(text: "---\nid: x\ntopic: true\nstage: 6F9619FF-8B86-D011-B42D-00C04FC964FF\n---\n# PLAT-451\n")
        #expect(f.fields[.topic] == "true")
        #expect(f.fields[.stage] == "6F9619FF-8B86-D011-B42D-00C04FC964FF")
    }
    @Test func readsSourcesSection() {
        let f = ThreadFile(text: "---\nid: x\n---\n# T\n\n## Sources\n- PLAT-451\n-   https://bitbucket.org/x/pr/3004 \n\n## Where I left off\nnote\n")
        #expect(f.sources == ["PLAT-451", "https://bitbucket.org/x/pr/3004"])
        #expect(f.leftOff == "note")
    }
    @Test func patchWritesSourcesBeforeLeftOffAndKeepsOtherLines() {
        let text = "---\nid: x\n---\n# T\nmy own line\n\n## Where I left off\nnote\n"
        let out = ThreadFile.apply(ThreadPatch(sources: ["PLAT-451", "slack link"]), to: text)!
        #expect(out == "---\nid: x\n---\n# T\nmy own line\n\n## Sources\n- PLAT-451\n- slack link\n\n## Where I left off\nnote\n")
    }
    @Test func patchReplacesExistingSources() {
        let text = "---\nid: x\n---\n# T\n\n## Sources\n- old\n"
        #expect(ThreadFile.apply(ThreadPatch(sources: ["new"]), to: text) == "---\nid: x\n---\n# T\n\n## Sources\n- new\n")
    }
    @Test func emptyPatchStillLeavesTextUnchanged() {
        let text = "---\nid: x\ntopic: true\n---\n# T\n\n## Sources\n- a\n"
        #expect(ThreadFile.apply(ThreadPatch(), to: text) == text)
    }
}
