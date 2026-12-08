import AppKit
import Observation
import SingularityCore
import UniformTypeIdentifiers
import WebKit

/// Wraps one WKWebView and acts as its delegate.
///
/// WebKit talks to the app through delegates:
/// - `WKNavigationDelegate`: page loading (allow/cancel a navigation, finished loading, downloads)
/// - `WKUIDelegate`: things a page asks the browser UI for (new windows, JS alert(), file pickers)
/// - `WKDownloadDelegate`: where to save a download
///
/// Page state such as title and URL is read with KVO (key-value observing), the Objective-C
/// change-notification mechanism WKWebView exposes for those properties.
@MainActor
@Observable
final class WebTabController: NSObject {
    let tabID: UUID
    let spaceID: UUID
    /// Artifact pages are not recorded in history and have no favicon.
    let isArtifact: Bool
    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored private weak var state: AppState?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    /// True while the page lives in a little window (a link from another app; see `LittleWindows`).
    /// No tab with `tabID` exists in the Space then, so the page leaves nothing behind: no history
    /// entry, no favicon file, no change to the Space. Links that ask for a new tab load right here.
    /// `joinSpace()` switches it off when the page is opened in its Space.
    @ObservationIgnored private(set) var isLittle = false
    /// Closes the little window (the page called `window.close()`, or the link was a download).
    @ObservationIgnored var onLittleClose: (() -> Void)?

    /// True for a private window's page (see `PrivateWindows`). Its web view uses the private
    /// windows' in-memory data store; it is in no Space and not in `WebViewRegistry`, so it never
    /// reports to a Space, records no history, fetches no favicon, and no agent, plugin or
    /// extension reaches it. Pop-ups and ⌘-clicks go to `onPrivatePopup` (a new private window).
    let isPrivate: Bool
    /// A private page's pop-up: returns the web view of the new private window, made with
    /// `configuration` (nil to refuse). ⌘-clicks come here too, with `configuration` nil.
    @ObservationIgnored var onPrivatePopup: ((WKWebViewConfiguration?, URLRequest) -> WKWebView?)?
    /// Closes the private window (`window.close()`, or a pop-up that was only a download).
    @ObservationIgnored var onPrivateClose: (() -> Void)?
    /// A private pop-up's window closes when its first response turns out to be a download.
    @ObservationIgnored var closesWhenOnlyADownload = false
    /// True once any page has started arriving. A link that turns out to be a download never gets here.
    @ObservationIgnored private(set) var hasCommittedPage = false
    /// Title and address of the page, mirrored for the little window's title bar.
    private(set) var pageTitle = ""
    private(set) var pageURL: URL?
    /// The page (address without its fragment) of the document on screen: set when a load
    /// commits or finishes, and when the address moves without a load (`pushState`, a fragment).
    /// Nil before the first commit. While a load of another page is under way, `webView.url` is
    /// already the new address but `webView.title` is still the old page's.
    @ObservationIgnored private var committedPage: URL?
    /// False from the commit of another page until that page's title arrives: the stored title is
    /// still the previous page's. If the load finishes without one, it is cleared (`pageFinished`).
    @ObservationIgnored private var titleBelongsToPage = true
    /// Clears a title left behind by the previous page, shortly after a load finished without one.
    @ObservationIgnored private var staleTitleClear: Task<Void, Never>?
    /// How long after the load finished a page's title may still arrive (WebKit can report it just
    /// after `didFinish`); only then is the old title cleared, so a normal load never flashes the
    /// address in the sidebar.
    static let untitledGrace: Duration = .milliseconds(500)

    /// Set while an agent's click or type runs on this tab. Every main-frame navigation during
    /// that time is checked: it gets the URL and whether it is a form submission, and returns
    /// whether it may go ahead (it may ask the user first). Catches JavaScript-driven submits and
    /// redirects that couldn't be predicted before the click.
    @ObservationIgnored var agentNavigationGuard: (@MainActor (URL, Bool) async -> Bool)?
    /// Agent actions (click, type, press_key, …) running on this tab now: while one runs, a dialog
    /// or file chooser the page opens is the agent's (`shouldHoldForAgent`), and so is a pop-up.
    @ObservationIgnored var agentActions = 0
    /// A dialog or file chooser an agent caused, waiting for the agent's answer (`PendingModal`).
    @ObservationIgnored private(set) var pendingModal: PendingModal?
    /// How long an agent's dialog or file chooser waits before it gets the off-screen answer.
    nonisolated(unsafe) static var modalHoldLimit: Duration = .seconds(120)
    /// The frames agents have seen in this tab's page (refs `f<N>:`); see `AgentFrames`.
    @ObservationIgnored let agentFrames = AgentFrames()
    /// Set by `guardFirstLoad`: `agentNavigationGuard` is dropped when the first load ends.
    @ObservationIgnored private var guardsFirstLoadOnly = false
    /// Navigations currently waiting for the user's answer (the agent's call waits for these).
    @ObservationIgnored private(set) var pendingNavigationApprovals = 0

    // Mirrored from the web view so SwiftUI can observe them (toolbar buttons, progress bar).
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var isLoading = false
    private(set) var estimatedProgress = 0.0

    // Find in page (⌘F). WKWebView on macOS has no find bar of its own; `FindBar` draws ours.
    var isFindBarVisible = false
    var findText = ""
    /// False after a search that found nothing (the bar turns the field red).
    private(set) var findFailed = false

    /// The URL whose load failed, while the error page for it is showing (so Reload retries it).
    @ObservationIgnored private(set) var failedURL: URL?
    /// The load of the error page itself, from asking for it until it finishes or fails.
    @ObservationIgnored private var errorNavigation: WKNavigation?
    @ObservationIgnored private var errorNavigationURL: URL?
    /// Host of the page this tab is going to (set for every main-frame navigation, redirects
    /// included). Only that host, or the page already shown, may ask for a name and password.
    @ObservationIgnored private var mainFrameHost: String?
    @ObservationIgnored private var lastCrashReload: Date?
    @ObservationIgnored private var lastFavoriteReload: Date?
    @ObservationIgnored private var favoriteReloadPending = false
    /// A favorite whose load failed loads its stored address again later (`scheduleFavoriteRetry`).
    @ObservationIgnored private var favoriteRetry: Task<Void, Never>?
    /// Retries since the last page that loaded: picks the next delay.
    @ObservationIgnored private var favoriteRetryAttempt = 0
    /// Every retry that loaded, for tests.
    @ObservationIgnored private(set) var favoriteRetryLoads = 0
    /// Console problems and failed requests of the page, for agents (`read_console`,
    /// `read_network`). Only filled for sites the owner switched on; see `PageCaptureScript`.
    @ObservationIgnored private var capture = PageCapture()
    /// The site `capture` belongs to. Entries of one site are never shown for another.
    @ObservationIgnored private var captureSite: String?
    /// Bumped by ⌘F so an already open find bar takes the keyboard again.
    private(set) var findFocusToken = 0

    init(tabID: UUID, spaceID: UUID, configuration: WKWebViewConfiguration, state: AppState?, isArtifact: Bool = false,
         isPrivate: Bool = false) {
        self.tabID = tabID
        self.spaceID = spaceID
        self.isArtifact = isArtifact
        self.isPrivate = isPrivate
        self.state = state
        // A realistic size even before the tab is shown: tabs that agents open in the background
        // are laid out (and screenshotted) at this size until the user looks at them.
        self.webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800), configuration: configuration)
        super.init()

        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true // two-finger swipe
        webView.allowsMagnification = true                  // pinch to zoom
        webView.isInspectable = true                         // right-click → Inspect Element

        observeWebView()
        AgentFrameRelay.shared.attach(agentFrames, to: webView)
    }

    func load(_ url: URL) {
        // A local file needs `loadFileURL`: a plain request for a file:// address loads nothing.
        // The page may read the files in its own folder (its CSS, scripts and images), no more.
        if url.isFileURL {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            webView.load(URLRequest(url: url))
        }
    }

    // MARK: - Little windows

    /// Marks the page as a little window's page. Called once, before the first load.
    func makeLittle() {
        isLittle = true
    }

    /// The address whose load failed, also while its error page is still being put up.
    var failedAddress: URL? {
        failedURL ?? (errorNavigation != nil ? errorNavigationURL : nil)
    }

    /// The page was opened in its Space: a tab with `tabID` exists now. From here on it is an
    /// ordinary tab, and the page it shows gets the history entry and favicon it skipped.
    func joinSpace() {
        guard isLittle else { return }
        isLittle = false
        onLittleClose = nil
        titleOrURLChanged()
        // A page that is still loading is recorded when it finishes (`didFinish`), as in any tab.
        guard failedAddress == nil, !webView.isLoading, let url = webView.url else { return }
        state?.recordVisit(spaceID: spaceID, url: url, title: webView.title ?? "")
        Task { await fetchFavicon() }
    }

    // MARK: - Console and network capture

    func recordCapture(json: String, site: String) {
        if captureSite != site {
            capture.clear()
            captureSite = site
        }
        capture.record(json: json)
    }

    /// What was captured for `site` (empty when the tab's capture belongs to another site).
    func capture(forSite site: String) -> PageCapture {
        captureSite == site ? capture : PageCapture()
    }

    /// Forgets what was captured (the site was switched off, or the tab left the site).
    func clearCapture() {
        capture.clear()
        captureSite = nil
    }

    /// Waits until the page has finished loading (or `timeout` passes). Returns at once when the
    /// calling task is cancelled (an agent stopped its call, or its connection closed): a
    /// cancelled `Task.sleep` returns immediately, so waiting on would spin the main actor.
    func waitUntilLoaded(timeout: Duration = .seconds(20)) async {
        let deadline = ContinuousClock.now + timeout
        /// False once the task is cancelled.
        func pause() async -> Bool {
            (try? await Task.sleep(for: .milliseconds(100))) != nil
        }
        // A load requested a moment ago may not have flipped `isLoading` yet.
        guard await pause() else { return }
        while webView.isLoading, ContinuousClock.now < deadline {
            guard await pause() else { return }
        }
        // A navigation held for the user's approval doesn't count as loading yet; wait for the
        // answer (approvals time out on their own), then for the load it may start.
        if pendingNavigationApprovals > 0 {
            while pendingNavigationApprovals > 0 {
                guard await pause() else { return }
            }
            guard await pause() else { return }
            while webView.isLoading, ContinuousClock.now < deadline {
                guard await pause() else { return }
            }
        }
    }

    /// A pop-up an agent's action opened: its first load is checked like the action's own
    /// navigations (`AgentToolbox.installNavigationGuard`), then the tab is the owner's as usual.
    func guardFirstLoad(with check: @escaping @MainActor (URL, Bool) async -> Bool) {
        agentNavigationGuard = check
        guardsFirstLoadOnly = true
    }

    private func firstLoadEnded() {
        guard guardsFirstLoadOnly else { return }
        guardsFirstLoadOnly = false
        agentNavigationGuard = nil
    }

    /// Answers the dialog or file chooser waiting for an agent, if there is one.
    func answerPendingModal(_ answer: PendingModal.Answer) {
        pendingModal?.answer(answer)
    }

    /// `callPageAgent`, but gives up (nil) when a dialog or file chooser appears first: while one
    /// waits the page's JavaScript is blocked, so the call would only end once it is answered.
    func callPageAgentUnlessModal(_ call: String, arguments: [String: Any], frame: WKFrameInfo? = nil,
                                  key: String? = nil) async throws -> String? {
        do {
            return try await callPageAgent(call, arguments: arguments, frame: frame, key: key)
        } catch is PageBlocked {
            return nil
        }
    }

    /// What acting on an element would do (for approvals); see `inspect` in PageAgentScript.
    struct ElementInfo: Decodable {
        let description: String
        let submits: Bool
        let href: String?
        let isPassword: Bool
    }

    func inspect(ref: Int, frame: WKFrameInfo? = nil, key: String? = nil) async throws -> ElementInfo {
        let json = try await callPageAgent("inspect(ref)", arguments: ["ref": ref], frame: frame, key: key)
        return try JSONDecoder().decode(ElementInfo.self, from: Data(json.utf8))
    }

    /// Calls a function of the page agent (PageAgentScript) in its isolated world, e.g.
    /// `callPageAgent("click(ref)", arguments: ["ref": 12])`. Returns its string result.
    /// `frame` and `key`: in that frame (`AgentFrames`), and only while it still shows the document
    /// with that key (else the refs belong to a page that is gone).
    ///
    /// While a dialog waits the page's scripts are blocked, so a call would only end when it is
    /// answered: it fails with `PageBlocked` as soon as one is waiting.
    func callPageAgent(_ call: String, arguments: [String: Any], frame: WKFrameInfo? = nil, key: String? = nil) async throws -> String {
        if pendingModal?.kind.isDialog == true { throw PageBlocked() }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            var done = false
            Task { @MainActor in
                do {
                    let result = try await self.rawPageAgentCall(call, arguments: arguments, frame: frame, key: key)
                    if !done { done = true; continuation.resume(returning: result) }
                } catch {
                    if !done { done = true; continuation.resume(throwing: error) }
                }
            }
            Task { @MainActor in
                while !done, self.pendingModal?.kind.isDialog != true { try? await Task.sleep(for: .milliseconds(30)) }
                if !done { done = true; continuation.resume(throwing: PageBlocked()) }
            }
        }
    }

    /// A dialog opened on the page (its scripts wait until it is answered).
    struct PageBlocked: LocalizedError {
        var errorDescription: String? { "A dialog opened on this tab; the page waits for it to be answered." }
    }

    private func rawPageAgentCall(_ call: String, arguments: [String: Any], frame: WKFrameInfo?, key: String?) async throws -> String {
        let body = """
        if (!window.__singularityAgent) throw new Error("This page can't be read (it is not an HTML document, or is still loading).");
        if (expectedKey !== null && window.__singularityAgent.key !== expectedKey) throw new Error("That frame shows another page now. Call read_page again.");
        return window.__singularityAgent.\(call);
        """
        var arguments = arguments
        arguments["expectedKey"] = key ?? NSNull()
        let result = try await webView.callAsyncJavaScript(body, arguments: arguments, in: frame, contentWorld: PageAgentScript.world)
        return result as? String ?? ""
    }

    func reload() {
        // On the error page, "reload" means trying the failed address again.
        if let failedURL { load(failedURL) } else { webView.reload() }
    }

    // MARK: Find, zoom, print

    func showFindBar() {
        isFindBarVisible = true
        findFocusToken += 1
    }

    func hideFindBar() {
        isFindBarVisible = false
        findFailed = false
        webView.window?.makeFirstResponder(webView)
    }

    /// Selects and scrolls to the next (or previous) match of `findText`, wrapping around.
    func find(backwards: Bool = false) {
        guard !findText.isEmpty else { findFailed = false; return }
        let configuration = WKFindConfiguration()
        configuration.backwards = backwards
        configuration.caseSensitive = false
        configuration.wraps = true
        let text = findText
        Task {
            let result = try? await webView.find(text, configuration: configuration)
            // Ignore the answer if the text changed while WebKit was searching.
            if text == findText { findFailed = !(result?.matchFound ?? false) }
        }
    }

    func zoom(larger: Bool) { webView.pageZoom = PageZoom.next(from: webView.pageZoom, larger: larger) }
    func resetZoom() { webView.pageZoom = 1.0 }

    func printPage() {
        guard let window = webView.window else { return }
        let operation = webView.printOperation(with: NSPrintInfo.shared)
        // WebKit's print view starts with an empty frame, and AppKit refuses to print that.
        operation.view?.frame = webView.bounds
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    /// Replaces the blank page left by a failed load with an explanation. The address stays the
    /// failed one, so the sidebar, ⌘L and Reload keep working on it.
    private func showLoadError(_ error: Error) {
        let nsError = error as NSError
        // Artifact pages need the app's token on their first request; a plain retry would be
        // refused, so they keep WebKit's own behaviour.
        guard !isArtifact, LoadErrorPage.shouldShow(domain: nsError.domain, code: nsError.code) else { return }
        let url = (nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
            ?? (nsError.userInfo[NSURLErrorFailingURLStringErrorKey] as? String).flatMap(URL.init(string:))
            ?? webView.url
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        let html = LoadErrorPage.html(url: url.absoluteString, message: nsError.localizedDescription)
        errorNavigationURL = url
        errorNavigation = webView.loadSimulatedRequest(URLRequest(url: url), responseHTML: html)
        scheduleFavoriteRetry()
    }
    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }

    /// Called when the tab is closed.
    func tearDown() {
        favoriteRetry?.cancel()
        favoriteRetry = nil
        answerPendingModal(.dismiss)
        observations.forEach { $0.invalidate() }
        observations.removeAll()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
    }

    private func observeWebView() {
        // KVO callbacks for WKWebView arrive on the main thread, but Swift can't prove that,
        // so `MainActor.assumeIsolated` tells the compiler (and checks at runtime).
        observations = [
            webView.observe(\.title, options: [.new]) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.titleOrURLChanged() }
            },
            webView.observe(\.url, options: [.new]) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.titleOrURLChanged() }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.canGoBack = webView.canGoBack }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.canGoForward = webView.canGoForward }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.isLoading = webView.isLoading }
            },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.estimatedProgress = webView.estimatedProgress }
            },
        ]
    }

    /// Whether the tab's title still belongs to its address: false while a load of another page is
    /// under way (the address is already the new page's, the title still the old one's). Agents and
    /// plugins are then told the address without that title (`PluginReach.front`, `list_tabs`).
    var titleIsCurrent: Bool {
        guard titleBelongsToPage else { return false }
        guard let committedPage, let page = Self.page(webView.url) else { return true }
        return page == committedPage
    }

    /// `url` without its fragment: moving within a page is not another page.
    static func page(_ url: URL?) -> URL? {
        guard let url else { return nil }
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.fragment = nil
        return parts.url ?? url
    }

    private func titleOrURLChanged() {
        // Not loading: the address moved within the document on screen (`pushState`, a fragment).
        if !webView.isLoading, committedPage != nil, let page = Self.page(webView.url) { committedPage = page }
        // The error page's title is not the page's name: keep the saved one (pinned tabs offline).
        let showingError = failedURL != nil || errorNavigation != nil
        let title = showingError ? nil : webView.title.flatMap { $0.isEmpty ? nil : $0 }
        if !showingError { pageTitle = title ?? "" } // an untitled page (a PDF, an image) has none
        // The committed page's own title arrived (`webView.title` is reset when a page commits).
        if title != nil, !webView.isLoading || committedPage == Self.page(webView.url) { titleBelongsToPage = true }
        if let url = webView.url { pageURL = url }
        // A little window's page is no tab: telling the Space would find nothing to update and
        // still mark it changed, rewriting space.json for a page that should leave no trace.
        guard !isLittle, !isPrivate else { return }
        // `url` is briefly nil during some navigations; keep the last known URL then.
        state?.webTabDidChange(tabID: tabID, spaceID: spaceID, title: title, url: webView.url)
    }

    /// Finds the page's declared icon (<link rel="icon">), falling back to /favicon.ico.
    private func fetchFavicon() async {
        guard !isPrivate, let pageURL = webView.url, let host = pageURL.host(), let slug = state?.space(spaceID)?.slug else { return }
        guard let favicons = state?.favicons, !favicons.hasIcon(slug: slug, host: host) else { return }

        let script = """
        (() => {
          const link = document.querySelector('link[rel~="icon"]') || document.querySelector('link[rel="apple-touch-icon"]');
          return link ? link.href : null;
        })()
        """
        var iconURL: URL?
        if let href = try? await webView.evaluateJavaScript(script) as? String {
            iconURL = URL(string: href)
        }
        if iconURL == nil || iconURL?.scheme == "data" {
            iconURL = URL(string: "/favicon.ico", relativeTo: pageURL)?.absoluteURL
        }
        guard let iconURL else { return }
        await favicons.fetch(iconURL, slug: slug, host: host)
    }
}

// MARK: - WKNavigationDelegate

extension WebTabController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        if navigationAction.shouldPerformDownload { return .download }
        // The page moves on: a dialog or file chooser held for an agent belongs to the old one.
        if navigationAction.targetFrame?.isMainFrame ?? true { answerPendingModal(.dismiss) }

        guard let url = navigationAction.request.url else { return .allow }
        if navigationAction.targetFrame?.isMainFrame ?? false { mainFrameHost = url.host() }

        // Links like mailto:, tel:, zoommtg: are handed to the system (Mail, FaceTime, …).
        // `webkit-extension` is a browser extension's own pages (its options page, a tab it opens).
        let webSchemes: Set<String> = ["http", "https", "about", "data", "blob", "file", "javascript", "webkit-extension"]
        if let scheme = url.scheme?.lowercased(), !webSchemes.contains(scheme) {
            NSWorkspace.shared.open(url)
            return .cancel
        }

        // During an agent's click/type, navigations of the page itself are checked first.
        if let guardCheck = agentNavigationGuard, navigationAction.targetFrame?.isMainFrame ?? true,
           ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            let isForm = navigationAction.navigationType == .formSubmitted || navigationAction.navigationType == .formResubmitted
            pendingNavigationApprovals += 1
            let allowed = await guardCheck(url, isForm)
            pendingNavigationApprovals -= 1
            if !allowed { return .cancel }
        }

        // Cmd+click on a link opens it in a background tab, like every other browser.
        if navigationAction.navigationType == .linkActivated,
           navigationAction.modifierFlags.contains(.command) {
            if isPrivate {
                _ = onPrivatePopup?(nil, URLRequest(url: url))
            } else {
                state?.openInBackgroundTab(url, spaceID: spaceID, after: tabID)
            }
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        // Content the web view can't display (zip, dmg, …) or that the server marks as an
        // attachment is downloaded instead.
        let disposition = (navigationResponse.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        if !navigationResponse.canShowMIMEType || disposition.lowercased().hasPrefix("attachment") {
            return .download
        }
        return .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        downloadStarted(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        downloadStarted(download)
    }

    private func downloadStarted(_ download: WKDownload) {
        download.delegate = self
        // WKDownload holds its delegate weakly, and a download outlives its tab or little window.
        // Stay alive until it ends, or it would stop without a place to save to.
        Self.downloading[ObjectIdentifier(download)] = self
        // A link from another app that is a file, not a page: the little window would stay
        // empty, so it closes. The download goes on and shows in the main window's list.
        if isLittle, !hasCommittedPage { onLittleClose?() }
        if isPrivate, closesWhenOnlyADownload, !hasCommittedPage { onPrivateClose?() }
    }

    /// Controllers with a running download, by download (see `downloadStarted`).
    private static var downloading: [ObjectIdentifier: WebTabController] = [:]

    /// A download is over, however it ended. `DownloadCenter` calls this for a cancelled one,
    /// which WebKit reports to neither delegate method.
    static func downloadEnded(_ download: WKDownload) {
        downloading[ObjectIdentifier(download)] = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        firstLoadEnded()
        if let page = Self.page(webView.url) { committedPage = page }
        pageFinished()
        // The error page finishing is not a visit: keep it out of history.
        if navigation === errorNavigation, errorNavigation != nil {
            errorNavigation = nil
            failedURL = errorNavigationURL
            return
        }
        guard !isArtifact, !isLittle, !isPrivate else { return } // little and private pages are not recorded
        if let url = webView.url {
            state?.recordVisit(spaceID: spaceID, url: url, title: webView.title ?? "")
        }
        Task { await fetchFavicon() }
    }

    /// The load failed before any content arrived (no connection, unknown host, bad certificate…).
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        firstLoadEnded()
        if navigation === errorNavigation { errorNavigation = nil; return } // never loop on our own page
        showLoadError(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        firstLoadEnded()
        if navigation === errorNavigation { errorNavigation = nil }
    }

    /// Content of a new page started arriving: the error page (if any) is gone.
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if navigation !== errorNavigation {
            failedURL = nil
            // A page loaded: a favorite's retries (if any) stop and start over from 30 s.
            favoriteRetry?.cancel()
            favoriteRetry = nil
            favoriteRetryAttempt = 0
        }
        hasCommittedPage = true
        agentFrames.reset() // a new main-frame page: frame refs from before mean nothing
        pageCommitted()
        // The tab left the site its console and network entries belong to: they go.
        if captureSite != nil, SiteInfo.site(of: webView.url) != captureSite { clearCapture() }
    }

    /// A document committed. When it is another page than the one on screen before, the stored
    /// title is the previous page's until this page's title arrives: agents and plugins are not
    /// given it meanwhile (`titleIsCurrent`), and the sidebar keeps it for that moment rather than
    /// flashing the address. The first commit of a tab doesn't count: a restored tab's saved
    /// title belongs to the address it loads.
    private func pageCommitted() {
        let page = Self.page(webView.url)
        defer { committedPage = page ?? committedPage }
        staleTitleClear?.cancel()
        guard let previous = committedPage, let page, page != previous else { return }
        titleBelongsToPage = !(webView.title ?? "").isEmpty && failedAddress == nil
    }

    /// The load finished. A page that came without a title of its own (a PDF, an image, a failed
    /// load's error page) leaves the previous page's title behind: unless its own arrives within
    /// `untitledGrace`, the old one is cleared, so the tab shows its address.
    private func pageFinished() {
        guard !titleBelongsToPage else { return }
        let page = committedPage
        staleTitleClear?.cancel()
        staleTitleClear = Task { @MainActor [weak self] in
            guard (try? await Task.sleep(for: Self.untitledGrace)) != nil else { return }
            guard let self, !self.titleBelongsToPage, self.committedPage == page else { return }
            self.titleBelongsToPage = true
            self.pageTitle = ""
            guard !self.isLittle, !self.isPrivate else { return }
            self.state?.webTabDidChange(tabID: self.tabID, spaceID: self.spaceID, title: "", url: self.webView.url)
        }
    }

    /// Sites behind a username and password (HTTP Basic/Digest, common on staging servers).
    /// Everything else (certificates, client certificates) keeps WebKit's default handling.
    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        let passwordMethods = [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM]
        guard passwordMethods.contains(space.authenticationMethod) else { return (.performDefaultHandling, nil) }
        // Only the page itself may ask, and only while you can see it. An image or frame from
        // another site could otherwise show a password dialog under its own name, over and over;
        // and a tab in the background (e.g. one an agent opened) would ask out of nowhere.
        let isPageItself = space.host == mainFrameHost || space.host == webView.url?.host()
        // "Use no credential" lets the server's own "401 Unauthorized" page show, instead of
        // leaving the tab silently on the previous page.
        guard webView.window != nil, isPageItself || space.isProxy() else { return (.useCredential, nil) }
        // A credential from earlier in this session is tried first; after three wrong answers, give up.
        if challenge.previousFailureCount == 0, challenge.proposedCredential?.hasPassword == true {
            return (.performDefaultHandling, nil)
        }
        guard challenge.previousFailureCount < 3 else { return (.useCredential, nil) }

        let alert = NSAlert()
        alert.messageText = space.isProxy() ? "Log in to the proxy \(space.host)" : "Log in to \(space.host)"
        // The realm is text chosen by the server: keep it short and clearly quoted.
        var info = space.realm.flatMap { $0.isEmpty ? nil : "The site says: “\(String($0.prefix(80)))”." } ?? ""
        if space.protocol != "https", !space.isProxy() {
            info += (info.isEmpty ? "" : "\n") + "This connection is not encrypted: the password can be read on the way."
        }
        if challenge.previousFailureCount > 0 { info += (info.isEmpty ? "" : "\n") + "That name or password was not accepted." }
        alert.informativeText = info
        let user = NSTextField(frame: NSRect(x: 0, y: 30, width: 260, height: 24))
        user.placeholderString = "Name"
        user.stringValue = challenge.proposedCredential?.user ?? ""
        let password = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        password.placeholderString = "Password"
        let fields = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 54))
        fields.addSubview(user)
        fields.addSubview(password)
        user.nextKeyView = password
        alert.accessoryView = fields
        alert.addButton(withTitle: "Log In")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = user
        guard await present(alert) == .alertFirstButtonReturn else { return (.useCredential, nil) }
        // `.forSession`: remembered until the app quits, never written to the keychain.
        return (.useCredential, URLCredential(user: user.stringValue, password: password.stringValue, persistence: .forSession))
    }

    /// The page's web content process crashed (or was killed for memory). Reload it.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // A favorite must stay running to notify: it reloads (never the error page), at most once
        // a minute, so a page that crashes every time doesn't loop.
        if state?.space(spaceID)?.tab(tabID)?.isFavorite == true {
            reloadFavoriteAfterCrash()
            return
        }
        // A page that crashes every time would otherwise reload forever: one retry per 10 seconds.
        let now = Date()
        defer { lastCrashReload = now }
        if let last = lastCrashReload, now.timeIntervalSince(last) < 10, let url = webView.url,
           ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            let html = LoadErrorPage.html(url: url.absoluteString, message: "This page keeps crashing, so Singularity stopped reloading it.")
            errorNavigationURL = url
            errorNavigation = webView.loadSimulatedRequest(URLRequest(url: url), responseHTML: html)
            return
        }
        webView.reload()
    }
}

extension WebTabController {
    /// A favorite's load failed (offline at launch, say) and the error page is going up: load the
    /// stored address again after `Favorites.loadRetryDelay` (30 s, doubling, at most 5 minutes),
    /// but only if then it is still a favorite and still on the error page. A page that loads
    /// stops the retries (`didCommit`), and so do a rebuild or a close (`tearDown`). One waits at a time.
    fileprivate func scheduleFavoriteRetry() {
        guard favoriteRetry == nil, let state, state.space(spaceID)?.tab(tabID)?.isFavorite == true else { return }
        let delay = state.favoriteLoadRetryDelay(favoriteRetryAttempt)
        favoriteRetry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            self.favoriteRetry = nil
            // `failedURL` is set when the error page finished; `errorNavigation` while it loads.
            guard self.failedURL != nil || self.errorNavigation != nil,
                  let tab = self.state?.space(self.spaceID)?.tab(self.tabID), tab.isFavorite,
                  let url = tab.url else { return }
            self.favoriteRetryAttempt += 1
            self.favoriteRetryLoads += 1
            self.webView.load(URLRequest(url: url))
        }
    }

    /// Reloads a crashed favorite after `Favorites.crashReloadDelay`; one reload waits at a time.
    fileprivate func reloadFavoriteAfterCrash() {
        guard !favoriteReloadPending else { return }
        favoriteReloadPending = true
        let delay = Favorites.crashReloadDelay(lastReload: lastFavoriteReload, now: Date())
        Task { @MainActor [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard let self else { return }
            self.favoriteReloadPending = false
            // Still a favorite (it may have been removed, or closed with its Space, while waiting).
            guard self.state?.space(self.spaceID)?.tab(self.tabID)?.isFavorite == true else { return }
            self.lastFavoriteReload = Date()
            // A crash before the first commit leaves the web view with no address: load the stored one.
            if self.webView.url == nil, let url = self.state?.space(self.spaceID)?.tab(self.tabID)?.url {
                self.webView.load(URLRequest(url: url))
            } else {
                self.webView.reload()
            }
        }
    }
}

// MARK: - WKUIDelegate

extension WebTabController: WKUIDelegate {
    /// `window.open(...)` and `target="_blank"` links. See `AppState.openPopup`.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        // In a little window there is no tab list to add a pop-up to: the address loads in the
        // same window. (A sign-in that needs a pop-up talking back to its opener won't complete
        // here; open the page in a Space for that.)
        // A private page's pop-up gets a private window of its own, hosting the web view WebKit
        // asks for (made from this configuration, so it shares the in-memory store and the
        // pop-up's `window.opener` works, which sign-in pop-ups need).
        if isPrivate {
            guard PrivateWindowRules.opensPopup(navigationAction.request.url) else { return nil }
            return onPrivatePopup?(configuration, navigationAction.request)
        }
        if isLittle {
            // Only real addresses: `window.open('')` and about:blank pop-ups (filled in by script
            // afterwards) would replace the page with an empty one.
            if let url = navigationAction.request.url, LittleWindowRules.accepts(url) { webView.load(navigationAction.request) }
            return nil
        }
        return state?.openPopup(from: tabID, spaceID: spaceID, configuration: configuration, url: navigationAction.request.url)
    }

    /// The page called `window.close()`.
    func webViewDidClose(_ webView: WKWebView) {
        if isLittle { onLittleClose?(); return }
        if isPrivate { onPrivateClose?(); return }
        state?.closeTab(tabID, in: spaceID)
    }

    // alert() / confirm() / prompt(). One an agent caused is held for the agent (`holdForAgent`).
    // Otherwise a tab that isn't on screen gets the "cancelled" answer at once: a dialog from a page
    // you can't see would block the whole app, and a page could repeat it.
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        if shouldHoldForAgent { _ = await holdForAgent(.alert(message: message), from: frame); return }
        guard webView.window != nil else { return }
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host() ?? "This page says"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        _ = await present(alert)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        if shouldHoldForAgent {
            if case .accept = await holdForAgent(.confirm(message: message), from: frame) { return true }
            return false
        }
        guard webView.window != nil else { return false }
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host() ?? "This page says"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        return await present(alert) == .alertFirstButtonReturn
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo
    ) async -> String? {
        if shouldHoldForAgent {
            if case .accept(let text) = await holdForAgent(.prompt(message: prompt, defaultText: defaultText), from: frame) { return text ?? defaultText ?? "" }
            return nil
        }
        guard webView.window != nil else { return nil }
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host() ?? "This page says"
        alert.informativeText = prompt
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = defaultText ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        return await present(alert) == .alertFirstButtonReturn ? field.stringValue : nil
    }

    /// A page asks for the camera or the microphone. The owner's choice for the site (site
    /// settings: Ask / Allow / Block) decides; "Ask" is WebKit's own question, as before.
    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        guard let space = state?.space(spaceID), let pageSite = SiteInfo.site(of: webView.url) else { return .prompt }
        var components = URLComponents()
        components.scheme = origin.protocol
        components.host = origin.host
        if origin.port != 0 { components.port = origin.port }
        let kind: MediaRules.Kind
        switch type {
        case .camera: kind = .camera
        case .microphone: kind = .microphone
        case .cameraAndMicrophone: kind = .cameraAndMicrophone
        @unknown default: return .prompt
        }
        switch MediaRules.decide(kind, settings: space.settings(forSite: pageSite),
                                 requestingSite: SiteInfo.site(of: components.url), pageSite: pageSite) {
        case .grant: return .grant
        case .deny: return .deny
        case .prompt: return .prompt
        }
    }

    /// `<input type="file">`.
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        if shouldHoldForAgent {
            let kind = PendingModal.Kind.fileChooser(multiple: parameters.allowsMultipleSelection, directories: parameters.allowsDirectories)
            if case .files(let urls) = await holdForAgent(kind, from: frame), !urls.isEmpty { return urls }
            return nil
        }
        // A tab that isn't on screen never puts a panel in front of the owner.
        guard webView.window != nil else { return nil }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.canChooseFiles = true
        let response: NSApplication.ModalResponse
        if let window = webView.window {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = panel.runModal()
        }
        return response == .OK ? panel.urls : nil
    }

    /// An agent caused it: a call is running on this tab, or the tab is one an agent opened and
    /// it isn't on screen. Then the dialog or chooser waits for the agent, not the owner.
    fileprivate var shouldHoldForAgent: Bool {
        guard let state, !isPrivate, !isLittle else { return false }
        // An agent's action runs (a read doesn't count: the owner's own dialog stays the owner's).
        if agentActions > 0 { return true }
        return webView.window == nil && state.space(spaceID)?.tab(tabID)?.openedByAgent == true
    }

    /// Holds the dialog or chooser until the agent answers, the tab closes or navigates, or
    /// `modalHoldLimit` passes (then: the off-screen answer). One at a time: the page is blocked
    /// while one waits, so a second can only come from another frame; it is dismissed at once.
    fileprivate func holdForAgent(_ kind: PendingModal.Kind, from frame: WKFrameInfo) async -> PendingModal.Answer {
        guard pendingModal == nil else { return .dismiss }
        return await withCheckedContinuation { continuation in
            let modal = PendingModal(kind: kind, origin: AgentFrames.origin(of: frame)) { [weak self] answer in
                self?.pendingModal = nil
                continuation.resume(returning: answer)
            }
            pendingModal = modal
            let limit = Self.modalHoldLimit
            Task { @MainActor [weak modal] in
                try? await Task.sleep(for: limit)
                modal?.answer(.dismiss)
            }
        }
    }

    /// Shows an alert as a sheet on the browser window (or as a free-standing dialog if the
    /// tab isn't on screen) and waits for the user to answer.
    fileprivate func present(_ alert: NSAlert) async -> NSApplication.ModalResponse {
        guard let window = webView.window else { return alert.runModal() }
        return await alert.beginSheetModal(for: window)
    }
}

// MARK: - WKDownloadDelegate

extension WebTabController: WKDownloadDelegate {
    /// Saves straight into ~/Downloads, adding " (2)", " (3)", … if the name is taken, and lists
    /// the download in the sidebar (`DownloadCenter`).
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        if let state {
            return state.downloads.begin(download, suggestedFilename: suggestedFilename,
                                         expectedBytes: response.expectedContentLength)
        }
        // No app state (tests): just pick the file.
        let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        return DownloadNaming.destination(suggestedFilename: suggestedFilename, folder: folder) {
            FileManager.default.fileExists(atPath: $0.path)
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        Self.downloading[ObjectIdentifier(download)] = nil
        state?.downloads.finished(download)
        // A browser extension (a .crx, or Firefox Add-ons' .xpi): offer it for installing. The
        // file stays in Downloads; nothing is installed without the owner's Install.
        if !isPrivate, let state, let file = state.downloads.destination(of: download), ExtensionRules.isExtensionFile(file) {
            state.extensions.add(file: file, fromSpace: spaceID)
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        Self.downloading[ObjectIdentifier(download)] = nil
        NSLog("Singularity: download failed: \(error.localizedDescription)")
        state?.downloads.failed(download, error: error)
    }
}
