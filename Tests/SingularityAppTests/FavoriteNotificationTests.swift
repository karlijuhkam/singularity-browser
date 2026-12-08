import AppKit
import Foundation
import Testing
import WebKit
@testable import Singularity
import SingularityCore

extension AppTests {
/// A favorite's `Notification` stand-in, relay and bridge (favorites plan, Task 6) in a real
/// `AppState` against `TitleFixtureServer`. The favorite is on 127.0.0.1; `localhost` is another site.
@MainActor
@Suite(.serialized) struct FavoriteNotificationTests {
    struct Notice { let tabID: UUID; let spaceID: UUID; let notice: FavoriteNotice; let host: String }

    final class Sink {
        var notices: [Notice] = []
    }

    struct Fixture {
        let root: URL
        let server: TitleFixtureServer
        let state: AppState
        let spaceID: UUID
        let favoriteID: UUID
        let plainID: UUID
        let sink: Sink
    }

    func make() throws -> Fixture {
        MainRunLoopGuard.start
        let server = try TitleFixtureServer.start()
        let root = TestAppState.makeRoot()
        let store = SpaceStore(paths: Paths(root: root))
        var space = Space(name: "Work", slug: "work", colorHex: "#5E81F4", workingDirectory: "~")
        let fav = BrowserTab.web(server.url("/titled?t=Fav"), title: "Fav")
        let plain = BrowserTab.web(server.url("/titled?t=Plain"), title: "Plain")
        space.append(fav)
        space.append(plain)
        space.selectedTabID = plain.id
        try store.save(space)
        try FileManager.default.createDirectory(at: root.appending(path: "threads"), withIntermediateDirectories: true)
        let state = TestAppState.make(root: root)
        state.terminalHandleOverride = { _ in nil }
        state.selectSpace(space.id)
        #expect(state.addFavorite(fav.id))
        let sink = Sink()
        state.favoriteBridge.onNotice = { tab, space, notice, host in
            sink.notices.append(Notice(tabID: tab, spaceID: space, notice: notice, host: host))
        }
        state.loadFavorites()
        return Fixture(root: root, server: server, state: state, spaceID: space.id, favoriteID: fav.id,
                       plainID: plain.id, sink: sink)
    }

    func finish(_ f: Fixture) {
        TestAppState.shutDown(f.state)
        f.server.stop()
        try? FileManager.default.removeItem(at: f.root)
    }

    func webView(_ f: Fixture, _ id: UUID) throws -> WKWebView {
        try #require(f.state.web.existingController(id)).webView
    }

    /// Waits for the page at `path` (on `host`) to have loaded.
    func loaded(_ webView: WKWebView, host: String = "127.0.0.1", titled title: String) async throws {
        try await waitUntil("the page \(title) on \(host)", limit: .seconds(10)) { webView.title == title && webView.url?.host == host && !webView.isLoading }
    }

    func js(_ webView: WKWebView, _ script: String) async throws -> Any? {
        try await webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
    }

    @Test func aNotificationReachesTheApp() async throws {
        let f = try make()
        defer { finish(f) }
        let wv = try webView(f, f.favoriteID)
        try await loaded(wv, titled: "Fav")
        _ = try await js(wv, #"new Notification("Hi", {body: "there", tag: "t"}); return 1"#)
        try await waitUntil("the notice") { !f.sink.notices.isEmpty }
        let n = try #require(f.sink.notices.first)
        #expect(n.notice.title == "Hi" && n.notice.body == "there" && n.notice.tag == "t")
        #expect(n.notice.pageID != nil && n.host == "127.0.0.1")
        #expect(n.tabID == f.favoriteID && n.spaceID == f.spaceID)
    }

    @Test func permissionIsGrantedOnTheSite() async throws {
        let f = try make()
        defer { finish(f) }
        let wv = try webView(f, f.favoriteID)
        try await loaded(wv, titled: "Fav")
        #expect(try await js(wv, "return Notification.permission") as? String == "granted")
        #expect(try await js(wv, "return await Notification.requestPermission()") as? String == "granted")
        #expect(try await js(wv, "return await new Promise(r => Notification.requestPermission(r))") as? String == "granted")
        #expect(try await js(wv, "return Notification.maxActions") as? Int == 0)
        // The Permissions API answers "granted" for notifications, with a status apps can listen on.
        #expect(try await js(wv, "return typeof navigator.permissions") as? String == "object")
        #expect(try await js(wv, #"return (await navigator.permissions.query({name: "notifications"})).state"#) as? String == "granted")
        #expect(try await js(wv, #"const s = await navigator.permissions.query({name: "notifications"}); s.addEventListener("change", () => {}); return s.name + " " + (s.onchange === null)"#) as? String == "notifications true")
        // Other names still go to WebKit's own answer.
        let geo = try await js(wv, #"try { return (await navigator.permissions.query({name: "geolocation"})).state } catch (e) { return "threw" }"#) as? String
        #expect(geo != nil && geo != "granted")
    }

    @Test func permissionsQueryIsUntouchedOffTheSite() async throws {
        let f = try make()
        defer { finish(f) }
        let plain = try webView(f, f.plainID)
        try await loaded(plain, titled: "Plain")
        let state = try await js(plain, #"try { return (await navigator.permissions.query({name: "notifications"})).state } catch (e) { return "threw" }"#) as? String
        #expect(state != nil && state != "granted")
    }

    /// Ids start at a random point per document, and at most 100 notices stay clickable.
    @Test func pageIDsStartRandomAndLiveNoticesAreCapped() async throws {
        let f = try make()
        defer { finish(f) }
        let wv = try webView(f, f.favoriteID)
        try await loaded(wv, titled: "Fav")
        _ = try await js(wv, #"new Notification("a"); return 1"#)
        try await waitUntil("the first notice") { f.sink.notices.count == 1 }
        let first = try #require(f.sink.notices[0].notice.pageID)
        wv.reload()
        try await loaded(wv, titled: "Fav")
        _ = try await js(wv, #"new Notification("b"); return 1"#)
        try await waitUntil("the second notice") { f.sink.notices.count == 2 }
        let second = try #require(f.sink.notices[1].notice.pageID)
        #expect(first != 1 && second != 1 && first != second)

        // 101 more notices: the oldest no longer fires its onclick, the newest still does.
        _ = try await js(wv, #"window.notes = []; for (let i = 0; i < 101; i++) { const n = new Notification("n" + i); n.onclick = () => { document.title = "clicked " + i }; window.notes.push(n) } return 1"#)
        try await waitUntil("the 101 notices") { f.sink.notices.count == 103 }
        let oldest = try #require(f.sink.notices[2].notice.pageID)
        let newest = try #require(f.sink.notices[102].notice.pageID)
        await FavoriteNotificationScript.fireClick(pageID: oldest, in: wv)
        try await Task.sleep(for: .milliseconds(300))
        #expect(wv.title == "Fav")
        await FavoriteNotificationScript.fireClick(pageID: newest, in: wv)
        try await waitUntil("the newest onclick") { wv.title == "clicked 100" }
    }

    @Test func signInDetourAndBack() async throws {
        let f = try make()
        defer { finish(f) }
        let wv = try webView(f, f.favoriteID)
        try await loaded(wv, titled: "Fav")
        wv.load(URLRequest(url: f.server.url("/titled?t=Away", host: "localhost")))
        try await loaded(wv, host: "localhost", titled: "Away")
        let away = try await js(wv, #"return typeof Notification === "undefined" || Notification.permission !== "granted""#) as? Bool
        #expect(away == true)
        _ = try? await js(wv, #"try { new Notification("Nope", {body: "x"}) } catch (e) {} return 1"#)
        try await Task.sleep(for: .seconds(1))
        #expect(f.sink.notices.isEmpty)
        wv.load(URLRequest(url: f.server.url("/titled?t=Back")))
        try await loaded(wv, titled: "Back")
        _ = try await js(wv, #"new Notification("Again"); return 1"#)
        try await waitUntil("the notice after the detour") { !f.sink.notices.isEmpty }
        #expect(f.sink.notices.first?.notice.title == "Again")
    }

    @Test func ordinaryTabsAndPopupsDontNotify() async throws {
        let f = try make()
        defer { finish(f) }
        let plain = try webView(f, f.plainID)
        try await loaded(plain, titled: "Plain")
        let granted = try await js(plain, #"return typeof Notification !== "undefined" && Notification.permission === "granted""#) as? Bool
        #expect(granted == false)

        let wv = try webView(f, f.favoriteID)
        try await loaded(wv, titled: "Fav")
        _ = try await js(wv, #"window.open("/titled?t=P"); return 1"#)
        try await waitUntil("the pop-up's tab", limit: .seconds(10)) {
            f.state.web.controllers(in: f.spaceID).contains { $0.tabID != f.favoriteID && $0.tabID != f.plainID }
        }
        let popup = try #require(f.state.web.controllers(in: f.spaceID).first { $0.tabID != f.favoriteID && $0.tabID != f.plainID }).webView
        try await loaded(popup, titled: "P")
        // The known limit, pinned so a change shows: the pop-up shares the favorite's controller.
        #expect(try await js(popup, "return Notification.permission") as? String == "granted")
        _ = try await js(popup, #"new Notification("From popup"); return 1"#)
        try await Task.sleep(for: .seconds(1))
        #expect(f.sink.notices.isEmpty)
    }

    @Test func removedFavoriteLosesTheStandIn() async throws {
        let f = try make()
        defer { finish(f) }
        f.state.removeFavorite(f.favoriteID)
        let wv = try webView(f, f.favoriteID)
        try await loaded(wv, titled: "Fav")
        let granted = try await js(wv, #"return typeof Notification !== "undefined" && Notification.permission === "granted""#) as? Bool
        #expect(granted == false)
    }

    @Test func clickFiresOnclick() async throws {
        let f = try make()
        defer { finish(f) }
        let wv = try webView(f, f.favoriteID)
        try await loaded(wv, titled: "Fav")
        _ = try await js(wv, #"window.n = new Notification("x"); window.n.onclick = () => { document.title = "clicked" }; return 1"#)
        try await waitUntil("the notice") { !f.sink.notices.isEmpty }
        let pageID = try #require(f.sink.notices.first?.notice.pageID)
        await FavoriteNotificationScript.fireClick(pageID: pageID, in: wv)
        try await waitUntil("onclick to run") { wv.title == "clicked" }
    }

    /// The relay's event is posted from the page by hand, to reach the bridge with text the stand-in
    /// itself would have cut.
    @Test func sizeIsCountedInBytes() async throws {
        let f = try make()
        defer { finish(f) }
        let wv = try webView(f, f.favoriteID)
        try await loaded(wv, titled: "Fav")
        let event = FavoriteNotificationScript.noticeEvent
        func post(_ body: String) async throws {
            _ = try await wv.callAsyncJavaScript(
                "window.dispatchEvent(new CustomEvent(name, { detail: JSON.stringify({ title: 'x', body: body, id: 1 }) })); return 1",
                arguments: ["name": event, "body": body], in: nil, contentWorld: .page)
        }
        // 6 000 characters, 18 000 bytes: over the limit in bytes only.
        try await post(String(repeating: "\u{0E01}", count: 6000))
        try await Task.sleep(for: .seconds(1))
        #expect(f.sink.notices.isEmpty)
        // 15 000 bytes of ASCII still passes (a control: the way in works).
        try await post(String(repeating: "a", count: 15_000))
        try await waitUntil("the control notice") { !f.sink.notices.isEmpty }
        #expect(f.sink.notices.count == 1)
    }
}
}
