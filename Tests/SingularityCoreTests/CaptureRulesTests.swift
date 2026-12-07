import Foundation
import Testing
@testable import SingularityCore

@Suite struct CaptureRulesTests {
    @Test func cleansAndTrims() {
        #expect(CaptureRules.clean("  call\nthe  bank\u{200B}\t ") == "call the bank")
        #expect(CaptureRules.clean(String(repeating: "a", count: 1500))!.count <= 1000)
    }

    @Test func emptyIsNil() {
        #expect(CaptureRules.clean("  \n\t") == nil)
        #expect(CaptureRules.clean("\u{200B}") == nil)
        #expect(CaptureRules.contents(line: " ", place: nil, id: UUID(), now: Date()) == nil)
    }

    @Test func topicContentsHasTopicKeyAndNoCaptured() throws {
        let id = UUID(), space = UUID(), folder = UUID()
        let place = CapturePlace(spaceID: space, spaceName: "Work", folderID: folder, folderName: "Offer")
        let text = try #require(CaptureRules.contents(line: "Plan the launch", place: place, id: id,
                                                      now: Date(timeIntervalSince1970: 0), topic: true))
        let file = ThreadFile(text: text)
        #expect(file.unreadable.isEmpty)
        #expect(file.fields[.topic] == "true")
        #expect(file.fields[.captured] == nil)
        #expect(file.fields[.id] == id.uuidString)
        #expect(file.fields[.folderID] == folder.uuidString)
        #expect(text.contains("# Plan the launch\n"))
        // A plain capture still has `captured` and no `topic`.
        let plain = ThreadFile(text: try #require(CaptureRules.contents(line: "x", place: place, id: id, now: Date())))
        #expect(plain.fields[.captured] == "x")
        #expect(plain.fields[.topic] == nil)
    }

    @Test func topicContentsNeedsAFolder() {
        let noFolder = CapturePlace(spaceID: UUID(), spaceName: "Work")
        #expect(CaptureRules.contents(line: "x", place: noFolder, id: UUID(), now: Date(), topic: true) == nil)
        #expect(CaptureRules.contents(line: "x", place: nil, id: UUID(), now: Date(), topic: true) == nil)
    }

    @Test func contentsParseBack() throws {
        let id = UUID(), space = UUID(), folder = UUID()
        let place = CapturePlace(spaceID: space, spaceName: "Work: main", folderID: folder, folderName: "Offer")
        let text = try #require(CaptureRules.contents(line: "Ask Anna: price? # now", place: place, id: id,
                                                      now: Date(timeIntervalSince1970: 0), timeZone: TimeZone(secondsFromGMT: 7200)!))
        let file = ThreadFile(text: text)
        #expect(file.unreadable.isEmpty)
        #expect(file.fields[.id] == id.uuidString)
        #expect(file.fields[.status] == "open")
        #expect(file.fields[.holder] == "me")
        #expect(file.fields[.space] == "Work: main")
        #expect(file.fields[.spaceID] == space.uuidString)
        #expect(file.fields[.folder] == "Offer")
        #expect(file.fields[.folderID] == folder.uuidString)
        #expect(file.fields[.created] == "1970-01-01T02:00:00+02:00")
        #expect(file.fields[.moved] == file.fields[.created])
        #expect(file.fields[.captured] == "Ask Anna: price? # now")
        #expect(file.title == "Ask Anna: price? # now")
    }

    @Test func noPlaceWritesNoSpaceKeys() throws {
        let text = try #require(CaptureRules.contents(line: "x", place: nil, id: UUID(), now: Date()))
        let file = ThreadFile(text: text)
        for key in [ThreadKey.space, .spaceID, .folder, .folderID] { #expect(file.fields[key] == nil) }
        #expect(CaptureRules.pendingFolderName == "threads-pending")
    }
}
