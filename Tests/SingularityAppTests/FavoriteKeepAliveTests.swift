import AppKit
import Foundation
import Testing
import WebKit
@testable import Singularity

extension AppTests {
/// Spike (favorites plan, Task 1): does a favorite's page keep running while no window shows it?
/// A favorite must get its socket messages and run its timers while it is not on screen, or it
/// can't notify. Each test loads `SocketFixtureServer`'s `/ticker` (a 1 s `setInterval` and a
/// WebSocket that gets a message a second), waits for the first message, then measures for 12 s.
/// The largest gap counts, not only the number: throttling that starts late shows as a gap.
///
/// Results (2026-12-08, macOS 27 SDK, run from `swift test`; the chosen path is the first):
/// - Windowless, `inactiveSchedulingPolicy = .none` (`windowlessWithSchedulingNoneKeepsRunning`),
///   12 s, six runs alike: ticks 9, messages 12, largest gap between messages ~1090-1180 ms, between
///   ticks ~2000-2110 ms. Socket messages arrive on time; the 1 s timer is held back to ~2 s after a few
///   seconds (deltas e.g. 1001, 1098, 1097, 1040, 1096, 1464, 2000, 1999). "Ticks ≥ 9" was met
///   with no room to spare, so the test judges timers by their largest gap (≤ 3000 ms) instead.
/// - The same for 600 s (`keepsRunningForTenMinutes`, `SG_LONG_KEEPALIVE=1`), two runs: the
///   window really lasted 639 s (the test's own sleep overran); messages 636 / 637, largest gap
///   between messages 1234 / 1141 ms, ticks 322 / 323, largest gap between ticks 2103 / 2100 ms.
///   Last 60 s: messages 60 / 59, gap 1010 / 1086 ms, ticks 30, tick gap ~2010 ms. The timer stays
///   at ~2 s and does not slow further the longer the page is hidden.
/// - Windowless, default policy (`windowlessDefaultPolicy`, records only): ticks 3, messages 4,
///   largest gap between messages ~8850 ms, between ticks ~9770 ms.
///
/// The off-screen window path (a default-policy web view in a borderless `NeverKeyWindow` at
/// (-10000, -10000), `orderBack`, never key) was measured once and its test then deleted, as the
/// plan says once the windowless path passes: ticks 6, messages 7, largest gap between messages
/// 5747 ms, between ticks 6374 ms (12 s window). It did not keep the page running.
@MainActor
@Suite(.serialized) struct FavoriteKeepAliveTests {
    struct Sample: CustomStringConvertible {
        let ticks: Int
        let messages: Int
        /// The largest gap between consecutive messages, counting the start and the end of the
        /// window as well (a page stopped near the end shows as a gap too), in ms.
        let largestMessageGap: Double
        let largestTickGap: Double
        /// The gaps between consecutive ticks, in ms, to see whether timers keep a pattern.
        let tickDeltas: [Int]
        /// How long the measured window really was, in ms (a sleep can overrun).
        let windowLength: Double
        var description: String {
            "over \(Int(windowLength / 1000)) s: ticks \(ticks), messages \(messages), largest gap between messages \(Int(largestMessageGap)) ms, between ticks \(Int(largestTickGap)) ms"
        }
    }

    struct SpikeError: Error, CustomStringConvertible { let description: String }

    static let window: Duration = .seconds(12)

    /// Reads a page value, giving up after `limit`: a suspended page might never answer.
    func evaluate(_ webView: WKWebView, _ script: String, limit: Duration = .seconds(5)) async throws -> Any? {
        final class Box { var answer: Result<Any?, Error>? }
        let box = Box()
        Task { @MainActor in
            do { box.answer = .success(try await webView.evaluateJavaScript(script)) } catch { box.answer = .failure(error) }
        }
        try await waitUntil("the page to answer \(script)", limit: limit) { box.answer != nil }
        return try box.answer!.get()
    }

    static func gaps(_ times: [Double], from start: Double, to end: Double) -> Double {
        let points = [start] + times.filter { $0 >= start && $0 <= end } + [end]
        return zip(points, points.dropFirst()).map { $1 - $0 }.max() ?? (end - start)
    }

    /// Loads the ticker, waits for its first socket message, then measures for `duration`.
    func measure(_ webView: WKWebView, _ server: SocketFixtureServer, for duration: Duration = window,
                 afterFirstMessage: (() async throws -> Void)? = nil) async throws -> Sample {
        try await measureRaw(webView, server, for: duration, afterFirstMessage: afterFirstMessage).sample
    }

    /// `measure`, plus both arrays and the window's start and end, for the long run's own cuts.
    func measureRaw(_ webView: WKWebView, _ server: SocketFixtureServer, for duration: Duration,
                    afterFirstMessage: (() async throws -> Void)? = nil)
        async throws -> (sample: Sample, ticks: [Double], messages: [Double], start: Double, end: Double) {
        webView.load(URLRequest(url: server.url("/ticker")))
        let deadline = ContinuousClock.now + .seconds(10)
        while true {
            let count = try await evaluate(webView, "window.messages ? window.messages.length : 0") as? Int ?? 0
            if count >= 1 { break }
            guard ContinuousClock.now < deadline else {
                let state = try? await evaluate(webView, "window.socketState || 'no page'")
                throw SpikeError(description: "no socket message within 10 s (socket \(String(describing: state)))")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        try await afterFirstMessage?()
        let start = Date().timeIntervalSince1970 * 1000
        try await Task.sleep(for: duration)
        let end = Date().timeIntervalSince1970 * 1000
        let arrays = try await evaluate(webView, "JSON.stringify([window.ticks, window.messages])") as? String ?? "[[],[]]"
        let decoded = try JSONDecoder().decode([[Double]].self, from: Data(arrays.utf8))
        return (Self.sample(ticks: decoded[0], messages: decoded[1], from: start, to: end), decoded[0], decoded[1], start, end)
    }

    static func sample(ticks allTicks: [Double], messages allMessages: [Double], from start: Double, to end: Double) -> Sample {
        let ticks = allTicks.filter { $0 >= start && $0 <= end }
        let messages = allMessages.filter { $0 >= start && $0 <= end }
        return Sample(ticks: ticks.count, messages: messages.count,
                      largestMessageGap: gaps(messages, from: start, to: end),
                      largestTickGap: gaps(ticks, from: start, to: end),
                      tickDeltas: zip(ticks, ticks.dropFirst()).map { Int($1 - $0) },
                      windowLength: end - start)
    }

    static func configuration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        return configuration
    }

    func expectRunning(_ sample: Sample) {
        // Timers are judged by their largest gap, not their count: under `.none` a 1 s timer is
        // held back to ~2 s, which gives exactly 9 ticks in 12 s, so a count would flake at 8.
        #expect(sample.largestTickGap <= 3000, "\(sample)")
        #expect(sample.messages >= 9, "\(sample)")
        #expect(sample.largestMessageGap <= 3000, "\(sample)")
    }

    /// A favorite's web view as the app makes it: the configuration through
    /// `FavoriteKeepAlive.prepare`, and the view in no window (`detached` leaves it there).
    func favoriteWebView() -> WKWebView {
        let configuration = Self.configuration()
        FavoriteKeepAlive.prepare(configuration)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800), configuration: configuration)
        FavoriteKeepAlive.detached(webView)
        return webView
    }

    /// A web view that is in no window, made with `inactiveSchedulingPolicy = .none`
    /// (what `FavoriteKeepAlive.prepare` sets).
    @Test(.timeLimit(.minutes(1))) func windowlessWithSchedulingNoneKeepsRunning() async throws {
        MainRunLoopGuard.start
        let server = try SocketFixtureServer.start()
        defer { server.stop() }
        let webView = favoriteWebView()
        #expect(webView.configuration.preferences.inactiveSchedulingPolicy == .none)
        #expect(webView.window == nil)
        let sample = try await measure(webView, server)
        print("FavoriteKeepAlive windowless, scheduling none: \(sample); tick deltas \(sample.tickDeltas)")
        expectRunning(sample)
    }

    /// A favorite's web view that was shown in a pane (an off-screen window that is never key) and
    /// then taken out of it (the view removed, the window closed) keeps running, as one that never
    /// was in a window does. Judged like the others: the largest gap, not the count.
    @Test(.timeLimit(.minutes(1))) func aFavoriteShownThenDetachedKeepsRunning() async throws {
        MainRunLoopGuard.start
        let server = try SocketFixtureServer.start()
        defer { server.stop() }
        let configuration = Self.configuration()
        FavoriteKeepAlive.prepare(configuration)
        let frame = NSRect(x: 0, y: 0, width: 1280, height: 800)
        let webView = WKWebView(frame: frame, configuration: configuration)
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 1280, height: 800),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        window.orderBack(nil)
        #expect(webView.window === window)
        #expect(!window.isKeyWindow)
        let sample = try await measure(webView, server) {
            // Shown for a while, then taken out of the pane and the window.
            try await Task.sleep(for: .seconds(2))
            webView.removeFromSuperview()
            window.orderOut(nil)
            window.contentView = nil
            window.close()
            FavoriteKeepAlive.detached(webView)
            #expect(webView.window == nil)
        }
        print("FavoriteKeepAlive shown then detached: \(sample); tick deltas \(sample.tickDeltas)")
        expectRunning(sample)
    }

    /// Records only: a windowless web view with the default policy (for the plan's As built note).
    @Test(.timeLimit(.minutes(1))) func windowlessDefaultPolicy() async throws {
        MainRunLoopGuard.start
        let server = try SocketFixtureServer.start()
        defer { server.stop() }
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800), configuration: Self.configuration())
        do {
            let sample = try await measure(webView, server)
            print("FavoriteKeepAlive windowless, default policy: \(sample); tick deltas \(sample.tickDeltas)")
        } catch {
            print("FavoriteKeepAlive windowless, default policy: \(error)")
        }
    }

    /// Opt-in (`SG_LONG_KEEPALIVE=1`; `scripts/test.sh` skips it): the chosen setup for 600 s.
    /// WebKit may hold a hidden page back more the longer it is hidden; 12 s can't show that.
    /// Asserts the message gap only; the timers' numbers (whole run, last 60 s) are printed.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SG_LONG_KEEPALIVE"] != nil), .timeLimit(.minutes(12)))
    func keepsRunningForTenMinutes() async throws {
        MainRunLoopGuard.start
        let server = try SocketFixtureServer.start()
        defer { server.stop() }
        let webView = favoriteWebView()
        let run = try await measureRaw(webView, server, for: .seconds(600))
        let last = Self.sample(ticks: run.ticks, messages: run.messages, from: run.end - 60_000, to: run.end)
        print("FavoriteKeepAlive 600 s, whole run: \(run.sample)")
        print("FavoriteKeepAlive 600 s, last 60 s: \(last)")
        #expect(run.sample.largestMessageGap <= 3000, "\(run.sample)")
    }
}
}
