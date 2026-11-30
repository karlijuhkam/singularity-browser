import Foundation
import Testing
@testable import SingularityCore

@Suite struct ThreadFolderTests {
    @Test func onlyTopLevelAndClosed() {
        #expect(ThreadFolder.isThreadFile(relativePath: "Call Anna.md"))
        #expect(ThreadFolder.isThreadFile(relativePath: "Closed/Old.md"))
        #expect(!ThreadFolder.isThreadFile(relativePath: "Other/Old.md"))
        #expect(!ThreadFolder.isThreadFile(relativePath: "Closed/Deep/Old.md"))
        #expect(!ThreadFolder.isThreadFile(relativePath: "notes.txt"))
    }

    @Test func hiddenAndLargeRefused() throws {
        #expect(!ThreadFolder.isThreadFile(relativePath: ".hidden.md"))
        #expect(!ThreadFolder.isThreadFile(relativePath: "Closed/.hidden.md"))
        #expect(ThreadFolder.maxBytes == 1_048_576)
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "sg-tf-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(ThreadFolder.file("../x.md", root: root) == nil)
        #expect(ThreadFolder.file("Closed/../../x.md", root: root) == nil)
        #expect(ThreadFolder.file("A.md", root: root) != nil)
    }

    @Test func captureNamesAreUnique() {
        #expect(ThreadFolder.captureFileName(line: "Call Anna about the invoice", taken: []) == "Call Anna about the invoice.md")
        #expect(ThreadFolder.captureFileName(line: "one two three four five six seven eight nine ten", taken: []) == "one two three four five six seven eight.md")
        #expect(ThreadFolder.captureFileName(line: "Call Anna", taken: ["call anna.md"]) == "Call Anna 2.md")
        #expect(ThreadFolder.captureFileName(line: "Call Anna", taken: ["Call Anna.md", "Call Anna 2.md"]) == "Call Anna 3.md")
        #expect(ThreadFolder.captureFileName(line: "   ", taken: []) == "Thread.md")
        let long = String(repeating: "x", count: 100)
        #expect(ThreadFolder.captureFileName(line: long, taken: []).count == 63)
    }

    @Test func duplicateIDOlderKeeps() {
        let id = UUID(), other = UUID()
        let old = Date(timeIntervalSince1970: 100), new = Date(timeIntervalSince1970: 200)
        let r = ThreadIdentity.resolve([
            (path: "b.md", id: id, created: new),
            (path: "a.md", id: id, created: old),
            (path: "c.md", id: other, created: nil),
            (path: "d.md", id: nil, created: nil),
        ])
        #expect(r["a.md"] == .some(id))
        #expect(r["b.md"] == .some(nil))
        #expect(r["c.md"] == .some(other))
        #expect(r["d.md"] == .some(nil))
        // nil created counts as latest; a tie goes to the path that sorts first
        let r2 = ThreadIdentity.resolve([(path: "a.md", id: id, created: nil), (path: "b.md", id: id, created: old)])
        #expect(r2["b.md"] == .some(id) && r2["a.md"] == .some(nil))
        let r3 = ThreadIdentity.resolve([(path: "z.md", id: id, created: old), (path: "m.md", id: id, created: old)])
        #expect(r3["m.md"] == .some(id) && r3["z.md"] == .some(nil))
    }
}
