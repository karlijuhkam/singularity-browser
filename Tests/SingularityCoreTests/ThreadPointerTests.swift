import Foundation
import Testing
@testable import SingularityCore

@Suite struct ThreadPointerTests {
    private func world() -> (work: Space, home: Space, deep: Folder, other: Folder) {
        let deep = Folder(name: "Deep Work"), other = Folder(name: "Other")
        let work = Space(name: "Work", slug: "work", colorHex: "#000000", folders: [deep, other])
        let home = Space(name: "Home", slug: "home", colorHex: "#111111")
        return (work, home, deep, other)
    }

    @Test func idBeatsName() {
        let w = world()
        var f = ThreadFields()
        f[.spaceID] = w.work.id.uuidString; f[.space] = "Home"
        f[.folderID] = w.deep.id.uuidString; f[.folder] = "Other"
        #expect(ThreadPointer.resolve(fields: f, spaces: [w.home, w.work]) == .resolved(spaceID: w.work.id, folderID: w.deep.id))
    }

    @Test func uniqueNameFallback() {
        let w = world()
        var f = ThreadFields()
        f[.space] = "work"; f[.folder] = "deep work"
        #expect(ThreadPointer.resolve(fields: f, spaces: [w.home, w.work]) == .resolved(spaceID: w.work.id, folderID: w.deep.id))
        // an id that doesn't parse counts as absent
        f[.spaceID] = "nonsense"
        #expect(ThreadPointer.resolve(fields: f, spaces: [w.home, w.work]) == .resolved(spaceID: w.work.id, folderID: w.deep.id))
    }

    @Test func ambiguousNameIsNoPlace() {
        let w = world()
        let twin = Space(name: "WORK", slug: "work2", colorHex: "#222222")
        var f = ThreadFields()
        f[.space] = "Work"
        #expect(ThreadPointer.resolve(fields: f, spaces: [w.work, twin]) == .noPlace(namedSpace: "Work"))
        // ambiguous folder name: Space known, folder not
        let dup = Space(name: "Dup", slug: "dup", colorHex: "#333333", folders: [Folder(name: "A"), Folder(name: "a")])
        var g = ThreadFields()
        g[.space] = "Dup"; g[.folder] = "A"
        #expect(ThreadPointer.resolve(fields: g, spaces: [dup]) == .spaceOnly(spaceID: dup.id, folderGone: true))
    }

    @Test func deletedFolderFallsBackToSpace() {
        let w = world()
        var f = ThreadFields()
        f[.spaceID] = w.work.id.uuidString; f[.folderID] = UUID().uuidString; f[.folder] = "Gone"
        #expect(ThreadPointer.resolve(fields: f, spaces: [w.work]) == .spaceOnly(spaceID: w.work.id, folderGone: true))
        var g = ThreadFields()
        g[.spaceID] = w.work.id.uuidString
        #expect(ThreadPointer.resolve(fields: g, spaces: [w.work]) == .spaceOnly(spaceID: w.work.id, folderGone: false))
    }

    @Test func deletedSpaceKeepsName() {
        let w = world()
        var f = ThreadFields()
        f[.spaceID] = UUID().uuidString; f[.space] = "Old Space"
        #expect(ThreadPointer.resolve(fields: f, spaces: [w.work]) == .noPlace(namedSpace: "Old Space"))
        #expect(ThreadPointer.resolve(fields: ThreadFields(), spaces: [w.work]) == .noPlace(namedSpace: nil))
    }
}
