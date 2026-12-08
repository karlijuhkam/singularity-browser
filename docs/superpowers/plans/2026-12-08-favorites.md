# Favorites and web-app notifications — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An Arc-like grid of favorite tabs at the top of each Space's classic sidebar; favorites stay loaded, and a favorite's web notifications reach the owner as a macOS banner, a `site` inbox entry and a number on its tile.

**Architecture:** A favorite is a web tab with a stored site (`BrowserTab.favoriteSite`, section `.favorites`). Every rule (site, limit, title count, cleaning, rate limit, `site` inbox entries) is pure in Core (`Favorites`, `Inbox`). The app keeps each favorite's web view alive without a window (Task 1 decides how), injects a page-world `Notification` stand-in plus a relay in our own content world (the `PageCaptureScript` pattern) only into favorites, and a `FavoriteBridge` checks every message's sender against the favorite's site before `InboxCenter` files it.

**Tech Stack:** Swift 6, SwiftUI/AppKit, WebKit (`WKUserScript`, `WKContentWorld`, `WKPreferences.inactiveSchedulingPolicy`), UserNotifications; Swift Testing; the Python fixture servers of the app tests.

**Spec:** `docs/superpowers/specs/2026-12-08-favorites-design.md` (approved; its "owner:" lines and "Owner's answers" are binding, "Builder's calls" stand). Read it with this plan.

## Global Constraints

- Swift + SwiftUI, WKWebView only, macOS 15.4+. No new dependency, no private WebKit API (approach B is rejected).
- Copy, verbatim: menu items **"Add to Favorites"** / **"Remove from Favorites"**; agent refusal **"Favorites can't be closed by an agent."**; banner title **"<site name> · <Space name>"**; card button **"Go"**; card chip **"<n> new"** (only when n > 1).
- At most **12** favorites per Space. Only web tabs (http/https) can be favorites. A favorite is never a one-off, never in a folder, never in a split.
- Only a favorite's page on its own site gets the stand-in and "granted"; ordinary tabs and other sites are untouched. Known limit: a pop-up a favorite opens shares its content controller, so a pop-up on the same site also reads "granted", but the bridge drops everything it sends (it is no favorite). The relay and the bridge check the sender at every message.
- Untrusted text: title cut at **120**, body at **500** (`InboxText.clean`), drawn with `Text(verbatim:)`, never logged (log lines carry kinds, tab ids and counts only).
- Rate limit per favorite: **1 banner per 5 s and 30 an hour**; past it the entry and the number still update, no banner.
- The `site` entry counts in the tray and the inbox panel only: not in "needs you" (rail circles, topic dots, overview), not on the Space home, not on the Dock badge.
- Looked-at rule: a notice from the favorite on screen in the key window of the active app makes no banner, no entry and no number.
- Tests: no test starts a shell; never make a window key; app suites are nested in `AppTests` and start `MainRunLoopGuard`; app state from `TestAppState.make(root: TestAppState.makeRoot())`, stopped with `TestAppState.shutDown`. Every command starts with `source scripts/env.sh`. Commits name their files (never `git add -A`); never stage `docs/research/` or `.superpowers/`.
- The agent tool the spec calls `close_tab` is `<slug>.close` in the code (`AgentToolbox.close`).

## Rulings this plan makes (the spec left them open or the code forced them)

1. **Registrable domain without a suffix list.** `Favorites.site(of:)`: http/https only; an IP literal or a one-label host (`localhost`) is the host itself (port ignored); a host under one of a short built-in list of multi-label suffixes (country `co.uk`-style and shared hosts like `github.io`) takes three labels; else the last two. A host that *is* such a suffix has no site (can't be a favorite). Notifications additionally need https, or http on a loopback site (secure-context rule).
2. **Site name = host only** (`app.slack.com`, `www.` dropped). The spec's "or the page title's last part" is dropped: a page could title itself "Claude Code" and pose as an agent (anti-goal).
3. **Closing:** `AppState.closeTab` refuses a favorite outright, so ⌘W, the palette's Close, a page's `window.close()`, an extension and an agent all close nothing. The way out is "Remove from Favorites" (back to Pinned), then close. The palette offers no Close, Pin or Split for a favorite.
4. **Moves:** a tile is dragged only within the grid (payload `favorite:<id>`, ignored by the List and the panes). Pin, Move to Folder, split and every Core move refuse a favorite or the `.favorites` section; making one takes the tab out of its split, folder (and so its topic) and one-off state. A `split:` row, a terminal, note, artifact, home or a 13th tab dropped on the grid is refused.
5. **Focus mode:** a favorite reached there (palette, Go, banner) is named on the stage like any tab in no topic, with only "Back to Classic" (no "Move to This Topic"). Go and a banner click clear its entry and number anyway (as Go does for terminals).
6. **Order:** `site` entries come after every agent entry, newest first (so a new notice "moves it up"). A notice with the same non-empty `tag` as the entry's replaces its text without a new count or banner (the browser default without `renotify`).
7. **Remove from Favorites** drops the favorite's entry and number (it can't notify any more). A decoded `space.json` with more than 12 favorites keeps the first 12; the rest become pinned.
8. **Crash reload:** a favorite's crashed page reloads at most once a minute and never stops at the error page (`Favorites.crashReloadDelay`).
9. **Test seam:** nothing loads favorites in `AppState.init`; the first browser window's `onAppear` calls `loadFavoritesAtLaunch(environment:)`, which loads unless `SINGULARITY_HOME` is set and `SINGULARITY_LOAD_FAVORITES` isn't `1`. App tests never get there; they call `loadFavorites()`.
10. **onclick:** both a banner click and the card's Go fire the page's `onclick` for the notice the entry shows (if the page is still on its site).
11. **Add and Remove reload the page.** Making or removing a favorite rebuilds its web view (`WebViewRegistry.rebuild`): the scheduling policy and the tab's own scripts are fixed when a web view is made (WebKit copies the configuration; a live change isn't documented), so at that moment the page reloads and its back/forward list and unsaved form input are lost. Everything else a tab has stays.
12. **Site banners never ask macOS.** They are posted only when macOS already allows Singularity's notifications (as plugin notices are): a page, loaded at launch, must not pick the moment the permission question appears. Agent entries keep asking on their first banner as before.
13. **Answer lock.** The inbox's 0.5 s answer lock keeps following agent cards only: site cards sit below every answer card, so a page notifying in a loop can't keep Allow/Deny locked.

## Review Focus

1. **A favorite leaves its site for sign-in and comes back** (SSO on `accounts.google.com`, then `app.slack.com`): off-site it has no stand-in and the bridge drops anything; back on `slack.com` it notifies again — test `signInDetourAndBack` in Task 6.
2. **Two noisy favorites** (two Slack workspaces, a notice a second): banners held to the limit per favorite, entries replaced in place, one entry each, the newest on top — tests `limiterHoldsOneEvery5sAnd30AnHour` (Task 2) and `twoFavoritesKeepOneEntryEachNewestFirst` (Task 7).
3. **Titles that only look like counts:** `Report (2024)`, `Inbox (3) - me@x.com`, `(0) Slack` give no title number (the unseen count is used) — test `titleCountPatterns` in Task 2.
4. **A 13th favorite** by the menu, a drop or a hand-edited file: menu off, drop refused, extras pinned on load — tests `canAddFavoriteStopsAt12` and `decodingKeepsTwelve` (Task 4), `dropOnFullGridIsRefused` (Task 8).
5. **The favorite goes away while its entry and banner exist** (Remove from Favorites, Space deleted): entry gone, banner withdrawn, a late banner click opens the panel instead of a missing tab — test `removingAFavoriteDropsItsEntryAndBanner` in Task 7.

---

### Task 1: Spike — does a windowless favorite keep running?

Decides the spec's "Loading" builder's call. Test-only plus one small file both outcomes implement.

**Files:**
- Create: `Tests/SingularityAppTests/FavoriteKeepAliveTests.swift`, `Tests/SingularityAppTests/SocketFixtureServer.swift`
- Create: `Sources/Singularity/Favorites/FavoriteKeepAlive.swift`

**Interfaces:**
- Produces: `@MainActor enum FavoriteKeepAlive { static func prepare(_ configuration: WKWebViewConfiguration); static func detached(_ webView: WKWebView) }` — `prepare` is called on every favorite's configuration before its web view is made (Task 5), `detached` whenever a favorite's web view leaves a pane (Task 5). `SocketFixtureServer` (`start()`, `url(_ path:host:)`, `stop()`).

- [ ] **Step 1: The fixture.** `SocketFixtureServer`: system `python3 -c` like `TitleFixtureServer` (parent watch, prints its port), `protocol_version = "HTTP/1.1"`. `GET /ticker` serves a page whose script pushes `Date.now()` into `window.ticks` from `setInterval(…, 1000)` and opens `new WebSocket("ws://" + location.host + "/ws")`, pushing `Date.now()` into `window.messages` on each message. `GET /ws` answers the upgrade by hand (`Sec-WebSocket-Accept` = base64(SHA-1(key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11")), status 101) and then writes an unmasked text frame (`0x81`, length, `b"m"`) every second until the socket closes.
- [ ] **Step 2: The tests** (nested in `AppTests`, `.serialized`, `MainRunLoopGuard.start`; non-persistent data store; 15 s each):
  - `windowlessWithSchedulingNoneKeepsRunning`: a `WKWebView` made from a configuration with `preferences.inactiveSchedulingPolicy = .none`, never put in a window; load `/ticker`; wait until `messages.length >= 1`, then 12 s. Read both arrays with `evaluateJavaScript`. Expect ≥ 9 ticks and ≥ 9 messages in that window, and the largest gap between consecutive messages ≤ 3000 ms (gap, not count: throttling that starts late shows as a gap).
  - `offscreenNeverKeyWindowKeepsRunning`: the same page in a default-policy web view inside a borderless window at (-10000, -10000), `orderBack`, never key; same expectations.
  - `windowlessDefaultPolicy` (records, asserts nothing): prints both counts and the largest gap, for the As built note.
  - `keepsRunningForTenMinutes` (opt-in, `.enabled(if: ProcessInfo.processInfo.environment["SG_LONG_KEEPALIVE"] != nil)`, so `scripts/test.sh` skips it): the chosen setup for 600 s; the largest gap between messages ≤ 3000 ms. WebKit may throttle a hidden page more the longer it is hidden; 12 s can't show that.
- [ ] **Step 3: Run:** `source scripts/env.sh && swift test --filter FavoriteKeepAliveTests`, then once `source scripts/env.sh && SG_LONG_KEEPALIVE=1 swift test --filter FavoriteKeepAliveTests/keepsRunningForTenMinutes`. Write the results (counts, largest gaps) into the test file's header comment.
- [ ] **Step 4: Decide and implement `FavoriteKeepAlive`.**
  - If `windowlessWithSchedulingNoneKeepsRunning` passes: `prepare` sets `configuration.preferences.inactiveSchedulingPolicy = .none`; `detached` does nothing. Delete `offscreenNeverKeyWindowKeepsRunning`.
  - Else, if the off-screen test passes: `prepare` does nothing; `detached` adds the web view to the content view of one shared `FavoriteParkingWindow` (an `NSWindow` subclass with `canBecomeKey`/`canBecomeMain` false, borderless, `ignoresMouseEvents`, frame at (-10000, -10000), `orderBack(nil)` once), sized 1280×800. Delete the windowless test.
  - If neither passes: stop and bring the numbers to the owner ("always loaded" can't be kept).
- [ ] **Step 5: Commit** the two test files and `FavoriteKeepAlive.swift`: `git commit -m "Favorites: spike, a favorite's page keeps running without a window"`.

### Task 2: Core rules — `Favorites`

**Files:**
- Create: `Sources/SingularityCore/Favorites/Favorites.swift`
- Test: `Tests/SingularityCoreTests/FavoritesTests.swift`

**Interfaces:**
- Produces:
  - `public enum Favorites` with `maxPerSpace = 12`, `titleLimit = 120`, `bodyLimit = 500`, `bannerGap: TimeInterval = 5`, `bannersPerHour = 30`, `crashReloadGap: TimeInterval = 60`;
  - `static func site(of url: URL?) -> String?`, `static func isOnSite(scheme: String, host: String, site: String) -> Bool`, `static func siteName(host: String?) -> String`, `static func titleCount(_ title: String) -> FavoriteBadge?`, `static func badge(title: String, unseen: Int) -> FavoriteBadge?`, `static func crashReloadDelay(lastReload: Date?, now: Date) -> TimeInterval`, `static func loadsAtLaunch(environment: [String: String]) -> Bool`;
  - `public enum FavoriteBadge: Equatable, Sendable { case count(Int), dot; public var text: String? }` (`"99+"` above 99, nil for `.dot`);
  - `public struct FavoriteNotice: Equatable, Sendable { title, body: String; tag: String?; pageID: Int?; public init?(json: String) }`;
  - `public struct FavoriteBannerLimiter: Sendable { public mutating func allows(_ tabID: UUID, now: Date) -> Bool }`.

- [ ] **Step 1: Write the failing tests** (`@Suite struct FavoritesTests`):
  - `siteRules`: `https://app.slack.com/client/T1` → `slack.com`; `https://WWW.Slack.com.` → `slack.com`; `https://news.bbc.co.uk` → `bbc.co.uk`; `https://me.github.io/x` → `me.github.io`; `https://github.io` → nil; `http://127.0.0.1:8123/` → `127.0.0.1`; `http://localhost:3000` → `localhost`; `https://[::1]/` → `::1`; `file:///tmp/a.html`, `about:blank`, `singularity-note://x` → nil.
  - `onSiteRules`: (`https`, `app.slack.com`, `slack.com`) true; (`https`, `slack.com`, `slack.com`) true; (`https`, `evilslack.com`, `slack.com`) false; (`https`, `slack.com.evil.io`, `slack.com`) false; (`http`, `app.slack.com`, `slack.com`) false; (`http`, `127.0.0.1`, `127.0.0.1`) true; (`http`, `localhost`, `localhost`) true.
  - `siteNameIsTheHost`: `www.slack.com` → `slack.com`; `app.slack.com` → `app.slack.com`; nil → `""`; a host with U+202E is cleaned.
  - `titleCountPatterns`: `(3) Slack` → `.count(3)`; `Slack (12)` → `.count(12)`; `(99+) Slack` → `.count(99)`; `* Slack` and `• Slack` → `.dot`; `Slack`, `Report (2024)`, `Inbox (3) - me@x.com`, `(0) Slack`, `(3)` alone → nil.
  - `badgePrefersTheTitle`: (`(3) Slack`, unseen 5) → `.count(3)`; (`Slack`, 5) → `.count(5)`; (`Slack`, 0) → nil; (`* Slack`, 2) → `.dot`; `.count(140).text == "99+"`.
  - `noticeParsingCleansAndCuts`: `{"title":"Hi","body":"there","tag":"t","id":4}` → title "Hi", body "there", tag "t", pageID 4; a 300-character title → 120 characters ending in "…"; a 900-character body → 500; `"\u{202E}x"` → "x"; `{"title":"","body":""}`, `[]`, `"x"`, non-JSON, and any string over 16 000 characters → nil; `"id": -1` or `"id": "4"` → pageID nil.
  - `limiterHoldsOneEvery5sAnd30AnHour`: one tab: allowed at 0, not at 4.9, allowed at 5; 30 allowed at 5 s steps, the 31st (t = 150) not; allowed again at t = 3600 (the first left the hour); a second tab is independent of the first.
  - `crashReloadDelayRules`: nil → 0; last 61 s ago → 0; last 10 s ago → 50.
  - `loadsAtLaunchRules`: `[:]` → true; `["SINGULARITY_HOME": "/tmp/x"]` → false; plus `"SINGULARITY_LOAD_FAVORITES": "1"` → true.
- [ ] **Step 2: Run** `source scripts/env.sh && swift test --filter FavoritesTests` — FAIL (no `Favorites`).
- [ ] **Step 3: Implement** in `Favorites.swift`. Site: lowercase host, drop a trailing dot; IP literal (IPv4 dotted digits, or contains `:`) or no dot → the host; the multi-label list is one `Set<String>`: `co.uk, org.uk, ac.uk, gov.uk, me.uk, com.au, net.au, org.au, co.nz, co.jp, ne.jp, or.jp, com.br, com.cn, com.hk, com.sg, com.tw, co.in, co.za, co.kr, com.mx, com.tr, com.ar, github.io, gitlab.io, herokuapp.com, vercel.app, netlify.app, pages.dev, workers.dev, web.app, firebaseapp.com, appspot.com, blogspot.com, azurewebsites.net, cloudfront.net, ngrok.io, ngrok-free.app` (comment: hand-kept, no suffix-list dependency, ruling 1). Loopback for `isOnSite`'s http case: `localhost`, `127.0.0.1`, `::1`. Title count: leading `^\((\d{1,3})\+?\)\s+\S`, trailing `\S\s+\((\d{1,3})\+?\)$`, dot `^[*•]\s+\S`; zero is nil. Notice JSON with `JSONSerialization`, cleaned with `InboxText.clean(_, limit:)`; empty title and body → nil.
- [ ] **Step 4: Run** the same command — PASS.
- [ ] **Step 5: Commit** both files: `git commit -m "Favorites: Core rules (site, title count, notice, rate limit)"`.

### Task 3: Core inbox — the `site` entry

**Files:**
- Modify: `Sources/SingularityCore/Inbox/InboxEntry.swift`, `Inbox.swift`, `InboxSignals.swift` (`InboxNotificationText`)
- Modify (exhaustive switches only, every one the compiler names; expected: `Sources/Singularity/App/AppState+Threads.swift:414` `.site: continue`, `Sources/Singularity/Home/HomeSections.swift:47` (never reached: home reads `visible`), `Sources/Singularity/Inbox/InboxViews.swift` `cardBody` and `InboxStateChip`: `EmptyView()` for now)
- Test: `Tests/SingularityCoreTests/InboxSiteTests.swift`

**Interfaces:**
- Consumes: `FavoriteNotice` (Task 2).
- Produces: `InboxKind.site(SiteNotice)`; `public struct SiteNotice: Equatable, Sendable { title, body: String; count: Int; tag: String?; pageID: Int? }`; `Inbox.noteSite(_ notice: FavoriteNotice, siteName: String, tab: TabFacts, now: Date) -> Change`; `Inbox.siteEntries: [InboxEntry]` (newest first); `Inbox.panelEntries: [InboxEntry]` (`visible + siteEntries`); `Inbox.count` now `panelEntries.count`; `Inbox.removeSite(tabID: UUID)`. `visible` keeps its meaning: agent entries only, `.site` left out (so `needsYouCount`, `tabAttention`, home, overview and the Dock stay as they are).

- [ ] **Step 1: Write the failing tests:**
  - `firstNoticeMakesOneEntry`: `noteSite` → `.added(e)`, `e.kind == .site(SiteNotice(title: "Hi", body: "there", count: 1, tag: nil, pageID: 4))`, `e.agent == "slack.com"`, `e.tabID` the favorite, `count == 1`, `visible.isEmpty`.
  - `aSecondNoticeReplacesAndCounts`: second notice 10 s later → `.added` with the **same id**, text replaced, `count == 2`, `arrived` = the later time; `siteEntries.count == 1`.
  - `sameTagReplacesWithoutCounting`: both with tag "t" → second returns `.changed`, count stays 1, text replaced, `arrived` unchanged.
  - `lookedAtMakesNothing`: `TabFacts(isLookedAt: true)` → `.none`, no entry.
  - `siteEntriesComeLastNewestFirst`: a done entry, site A at t=1, site B at t=2 → `panelEntries` = [done, B, A]; A notified again at t=3 → [done, A, B].
  - `siteCountsInTheTrayOnly`: with one site and one waiting entry in the same Space: `count == 2`, `needsYouCount(spaceID:) == 1`, `tabAttention[favoriteID] == nil`.
  - `goingToTheFavoriteRemovesIt`: `wentToTerminal(favoriteID)` removes the site entry and returns `[]`; `removeSite(tabID:)` and `tabClosed` remove it too.
  - `bannerTextForASite`: `InboxNotificationText.make(siteEntry, spaceName: "Work")` → title `"slack.com · Work"`, body `"Hi: there"`; with an empty body → `"Hi"`; with an empty title → `"there"`.
- [ ] **Step 2: Run** `source scripts/env.sh && swift test --filter InboxSiteTests` — FAIL.
- [ ] **Step 3: Implement.** `ordered` gives `.site` rank 4; within rank 4 sort by `arrived` descending. `noteSite` finds the tab's `.site` entry: same non-empty tag → replace title/body only, `.changed`; otherwise replace text, `count += 1`, `arrived = now`, `agent = siteName`, move it to the end of storage, `.added(updated)`; none → append with count 1. `wentToTerminal` also removes the tab's `.site` entries. Add the `.site` cases the compiler asks for so the build stays green.
- [ ] **Step 4: Run** the filter, then `source scripts/env.sh && swift build` — PASS.
- [ ] **Step 5: Commit** the Core files, the test and the app files touched: `git commit -m "Inbox: site entries for favorites' notifications"`.

### Task 4: Model — favorites in a Space

**Files:**
- Modify: `Sources/SingularityCore/Model/BrowserTab.swift`, `Space.swift`, `SplitLayout.swift`, `BrowserWindow.swift` (`WindowLayout.freeTab`), `TabDragPayload.swift`
- Modify (build stays green): `Sources/Singularity/MCP/AgentToolbox.swift:376` (`case .favorites: entry["section"] = "favorites"`), `Sources/Singularity/App/AppState.swift` (`moveDropped`: `.favorite` does nothing; `selectAdjacentTab`: items from `sidebarSections` without `.favorites`)
- Test: `Tests/SingularityCoreTests/FavoriteModelTests.swift`

**Interfaces:**
- Consumes: `Favorites.site(of:)`, `Favorites.maxPerSpace`.
- Produces: `BrowserTab.favoriteSite: String?` (stored; decoded, empty or non-web → nil), `BrowserTab.isFavorite: Bool`; `SidebarSection.favorites` (`section` returns it first); `Space.sidebarSections` starts with `.favorites`; `Space.favorites: [BrowserTab]`; `Space.tabsInListOrder: [BrowserTab]` (sidebar order without favorites); `Space.canAddFavorite(_ id: UUID) -> Bool`; `@discardableResult Space.makeFavorite(_ id: UUID, at index: Int = .max) -> Bool`; `Space.removeFavorite(_ id: UUID)`; `Space.moveFavorite(_ id: UUID, to index: Int)`; `TabDragPayload.favorite(UUID)` (`"favorite:<id>"`).

- [ ] **Step 1: Write the failing tests:**
  - `makingAFavorite`: a web tab on `https://app.slack.com/x` in a folder, in a split, one-off → `makeFavorite` true; `favoriteSite == "slack.com"`, `section == .favorites`, `folderID == nil`, `!isPinned`, `!isOneOff`, `splitGroup(containing:) == nil` (a two-pane split dissolved).
  - `onlyWebTabsOnASite`: terminal, note, home, artifact, `about:blank` → `canAddFavorite` false, `makeFavorite` false, nothing changes.
  - `canAddFavoriteStopsAt12`: 12 favorites → `canAddFavorite` false for a 13th web tab; `makeFavorite` false.
  - `orderAndMoving`: `makeFavorite(c, at: 0)` puts c first; `moveFavorite(a, to: 2)` reorders only the favorites; other sections keep their order.
  - `removingGoesToPinned`: `removeFavorite` → `favoriteSite == nil`, `isPinned`, last row of `.pinned`.
  - `movesRefuseFavorites`: `moveTab(fav, to: .open)`, `moveTab(fav, to: .folder(f), atRow: 0)`, `moveTab(tab, to: .favorites)`, `split(fav, beside: x, edge: .right)`, `split(x, beside: fav, edge: .right)`, `addInSplit(new, beside: fav, edge: .right)` → no change / false.
  - `decodingKeepsTwelve`: a `space.json` with 14 favorites decodes with the first 12 favorites; the other two pinned, `favoriteSite == nil`. A file without the key decodes as before (`favoriteSite == nil`).
  - `neighboursSkipFavorites`: closing the selected pinned tab with favorites before it selects the next listed tab, never a favorite; with only favorites left, `selectedTabID == nil`. `WindowLayout.freeTab` without a preference returns the first listed tab, not a favorite.
  - `freeTabKeepsAPreferredFavorite`: `freeTab(preferring: fav, taken: [])` → `fav`; with `fav` taken → the nearest free *listed* tab.
  - `dragPayloadRoundTrip`: `TabDragPayload(string: "favorite:<id>") == .favorite(id)`; `.favorite(id).string` round-trips.
- [ ] **Step 2: Run** `source scripts/env.sh && swift test --filter FavoriteModelTests` — FAIL.
- [ ] **Step 3: Implement.** `place(in: .favorites)` sets `isPinned = false`, `folderID = nil` (only `makeFavorite` reaches it). Guards at the top of `moveTab(_:to:)`, `moveTab(_:to:atRow:)`, `moveSplit`, `split`, `addInSplit`, `replaceInSplit`. `closeTab`'s neighbour order uses `tabsInListOrder`; `freeTab` still finds `preferring` in `tabsInSidebarOrder` (a free preferred favorite is kept: windows remember favorites as their selection) and only its replacement search walks `tabsInListOrder`. `Space.init(from:)` demotes favorites past the 12th (array order) to pinned. Then `swift build` and fix every exhaustive `switch` on `SidebarSection` / `TabDragPayload` the compiler names (only the two app lines above are expected).
- [ ] **Step 4: Run** the filter and `source scripts/env.sh && swift test --filter SingularityCoreTests` — PASS.
- [ ] **Step 5: Commit** the Core files, the test and the two app files: `git commit -m "Favorites: a favorite is a tab with a site, in its own section"`.

### Task 5: Making, removing, closing and loading favorites

**Files:**
- Create: `Sources/Singularity/Favorites/AppState+Favorites.swift`
- Modify: `Sources/Singularity/Web/WebViewRegistry.swift`, `Sources/Singularity/Web/WebTabController.swift` (`webViewWebContentProcessDidTerminate`), `Sources/Singularity/App/AppState.swift` (`closeTab`), `Sources/Singularity/App/SingularityApp.swift` (window `onAppear`), `Sources/Singularity/App/HostedView.swift` (only if Task 1 chose the parking window), `Sources/Singularity/Topics/TopicView.swift` (stage note), `Sources/Singularity/Palette/PaletteItem.swift`
- Test: `Tests/SingularityAppTests/FavoriteStateTests.swift`

**Interfaces:**
- Consumes: Task 1 `FavoriteKeepAlive`; Task 4 `Space.makeFavorite/removeFavorite/moveFavorite/canAddFavorite`, `TabDragPayload.favorite`.
- Produces (on `AppState`, front window's Space): `addFavorite(_ tabID: UUID, at index: Int = .max)`, `removeFavorite(_ tabID: UUID)`, `moveFavorite(_ tabID: UUID, to index: Int)`, `dropOnFavorites(_ payload: TabDragPayload, at index: Int) -> Bool`, `loadFavorites()`, `loadFavoritesAtLaunch(environment: [String: String] = ProcessInfo.processInfo.environment)`; `WebViewRegistry.rebuild(_ tabID: UUID)` (drops the controller and makes a new one from the tab as stored, loading its address).

- [ ] **Step 1: Write the failing tests** (nested in `AppTests`; a Space with web tabs on `TitleFixtureServer` pages):
  - `addingRebuildsTheWebView`: a loaded tab → `addFavorite`; `web.existingController(id)` is a new instance; with Task 1's windowless outcome its `webView.configuration.preferences.inactiveSchedulingPolicy == .none`.
  - `removingPinsAndRebuilds`: `removeFavorite` → tab pinned, new controller, policy back to the default.
  - `favoritesCantBeClosed`: `closeTab(fav)`, `closeTabCommand()` with the favorite selected, and `webViewDidClose` on its web view → the tab and its controller remain.
  - `loadFavoritesLoadsEverySpace`: favorites in two Spaces, none selected → after `TestAppState.make` no controller exists; after `loadFavorites()` each has one; the selection is unchanged.
  - `dropOnFavoritesRules`: a web tab → true and added at the index; a `.favorite` payload → reordered; a terminal, a `split:` payload, a 13th → false, nothing changes.
  - `makingAFavoriteLeavesItsTopic`: a tab in a topic's folder (Topics on) → after `addFavorite` it is in no folder and the classic topic view isn't shown for it.
  - `focusNamesAFavoriteWithoutMoveToTopic`: in focus, `showTab(fav)` → `outsideTab(in:)` is the favorite; `moveOutsideTabIntoTopic(in:)` leaves it a favorite in no folder.
  - `paletteListsFavoritesAndControlTabSkipsThem`: the palette's tab items include the favorite; `selectAdjacentTab(1)` from the last listed tab wraps to the first listed tab, never the favorite.
- [ ] **Step 2: Run** `source scripts/env.sh && swift test --filter FavoriteStateTests` — FAIL.
- [ ] **Step 3: Implement.**
  - `WebViewRegistry.controller(for:in:)`: for `tab.isFavorite` call `FavoriteKeepAlive.prepare(configuration)` before `pluginScripts.attach` (Task 6 adds the script install at the same spot, so the scripts become the controller's base scripts and survive `PluginScripts.rebuild`).
  - `addFavorite`/`removeFavorite`: `mutateSpace` with the Core call; when it changed, `web.rebuild(tabID)`, then `followClassicTopics()`. `removeFavorite` also calls `inbox.removeSite(tabID:)` (Task 7 fills it in; add an empty `InboxCenter.removeSite(tabID:)` now).
  - `AppState.closeTab`: return at once for a favorite (comment: ruling 3).
  - `loadFavoritesAtLaunch`: once per run (a flag), `Favorites.loadsAtLaunch(environment:)` then `loadFavorites()`; called from the browser window's `.onAppear` in `SingularityApp`, after `appDelegate.state = state`.
  - Crash: for a favorite, reload after `Favorites.crashReloadDelay(lastReload:now:)` (a `Task.sleep`, re-checking the tab is still a favorite), never the error page.
  - `TopicView`: the outside-tab `StageNote` passes `button: nil` for a favorite.
  - Palette: no "Pin/Unpin Current Tab", "Close Current Tab", "Split Right with…", "Split Down with…" for a favorite.
  - Parking outcome only: in `HostedView.dismantleNSView` and where `updateNSView` removes old subviews, call `FavoriteKeepAlive.detached(view)` for a favorite's web view; `loadFavorites` parks each new one.
- [ ] **Step 4: Run** the filter, then `--filter SidebarListTests` and `--filter TopicStateTests` (unchanged behaviour) — PASS.
- [ ] **Step 5: Commit** the listed files: `git commit -m "Favorites: make, remove, never close, load at launch"`.

### Task 6: The notification stand-in, relay and bridge

**Files:**
- Create: `Sources/Singularity/Favorites/FavoriteNotificationScript.swift` (scripts + `FavoriteBridge`)
- Modify: `Sources/Singularity/Web/WebViewRegistry.swift`, `Sources/Singularity/App/AppState.swift` (owns `favoriteBridge`)
- Test: `Tests/SingularityAppTests/FavoriteNotificationTests.swift`

**Interfaces:**
- Consumes: `Favorites.isOnSite`, `FavoriteNotice(json:)`, `BrowserTab.favoriteSite`.
- Produces: `@MainActor enum FavoriteNotificationScript { static let world = WKContentWorld.world(name: "singularity-favorite"); static let handlerName = "singularityFavorite"; static func scripts(site: String) -> [WKUserScript]; static func install(in configuration: WKWebViewConfiguration, site: String, bridge: FavoriteBridge); static func fireClick(pageID: Int, in webView: WKWebView) async }`; `@MainActor final class FavoriteBridge: NSObject, WKScriptMessageHandler { var onNotice: (_ tabID: UUID, _ spaceID: UUID, _ notice: FavoriteNotice, _ host: String) -> Void }`.

The stand-in's contract (page world, document start, main frame only; both scripts first check `location` with the same rule as `Favorites.isOnSite` and do nothing elsewhere):
- `window.Notification` becomes a class extending `EventTarget`: `Notification.permission` is `"granted"`; `Notification.requestPermission(cb?)` returns a Promise of `"granted"` and calls `cb("granted")` when given; `maxActions` is 0.
- `new Notification(title, options)` sends `{"title", "body", "tag", "id"}` as a JSON string (each string cut to 2000 characters in the page, `tag` to 200; `id` a counter) by dispatching a `CustomEvent` named `noticeEvent` (random per launch, as `PageCaptureScript.eventName`) with the stand-in's own saved `dispatchEvent`/`CustomEvent`; the instance keeps `title`, `body`, `tag` and `onclick/onclose/onshow/onerror = null`; `close()` only forgets it.
- A `CustomEvent` named `clickEvent` (random per launch) with `detail: id`, dispatched from our world by `fireClick`, makes that instance fire `click` and call its `onclick`.
- The relay (our world) forwards each `noticeEvent` detail string to the handler, as `PageCaptureScript.relay` does.

- [ ] **Step 1: Write the failing tests** (`TitleFixtureServer`; a Space with a favorite on `127.0.0.1`'s `/titled?t=Fav`; `state.loadFavorites()`; `state.favoriteBridge.onNotice` replaced by a sink; page JS run with `evaluateJavaScript` in the page world):
  - `aNotificationReachesTheApp`: `new Notification("Hi", {body: "there", tag: "t"})` → the sink gets title "Hi", body "there", tag "t", pageID 1, host "127.0.0.1", the favorite's tab and Space ids.
  - `permissionIsGrantedOnTheSite`: `Notification.permission` → `"granted"`; `await Notification.requestPermission()` → `"granted"`; the callback form calls back with `"granted"`.
  - `signInDetourAndBack`: navigate the favorite to `localhost` (another site): `typeof Notification === "undefined" || Notification.permission !== "granted"`, and a `new Notification` there brings nothing within 1 s; back on `127.0.0.1` it notifies again.
  - `ordinaryTabsAndPopupsDontNotify`: a non-favorite tab on the same page → not "granted"; a pop-up opened by the favorite (`window.open("/titled?t=P")`, which shares its content controller) → its `Notification.permission` is `"granted"` (the known limit, pinned so a change shows) yet its `new Notification` reaches no sink (the bridge finds no favorite for that web view).
  - `removedFavoriteLosesTheStandIn`: after `removeFavorite`, the rebuilt page's permission is not "granted".
  - `clickFiresOnclick`: `n = new Notification("x"); n.onclick = () => document.title = "clicked"`; `fireClick(pageID: 1, in:)` → the title becomes "clicked".
- [ ] **Step 2: Run** `source scripts/env.sh && swift test --filter FavoriteNotificationTests` — FAIL.
- [ ] **Step 3: Implement.** Scripts as above (relay first, then the stand-in). `install` adds both scripts and registers the bridge in `world` (once per configuration: only `controller(for:in:)` of a favorite calls it, before `pluginScripts.attach`). The bridge's gate for every message: `frameInfo.isMainFrame`; body a `String` of at most 16 000 characters; `state.web.tabID(for: message.webView)` → a tab that is a favorite in its Space (pop-ups fail here); the controller isn't little or private; the frame's `securityOrigin` passes `Favorites.isOnSite(scheme:host:site:)`; `FavoriteNotice(json:)` non-nil. Then `onNotice(tabID, spaceID, notice, host)`. Nothing is logged but the tab id. `fireClick` uses `webView.callAsyncJavaScript(_:arguments:in:contentWorld:)` in `world`.
- [ ] **Step 4: Run** the filter and `--filter PageCaptureScriptTests` — PASS.
- [ ] **Step 5: Commit** the listed files: `git commit -m "Favorites: Notification stand-in, relay and bridge, on the favorite's site only"`.

### Task 7: Inbox entry, banner and number

**Files:**
- Modify: `Sources/Singularity/Inbox/InboxCenter.swift`, `InboxNotifier.swift`, `InboxViews.swift`, `Sources/Singularity/App/AppState.swift` (wiring at `inbox.onArrival`/`onChange`, `favoriteBridge.onNotice`), `Sources/Singularity/Favorites/AppState+Favorites.swift`; for the new notifier signatures `Tests/SingularityAppTests/InboxNotifierTests.swift` and `PluginActionsStateTests.swift` (`onOpen: { _ in }`)
- Test: `Tests/SingularityAppTests/FavoriteInboxTests.swift`

**Interfaces:**
- Consumes: Task 3 inbox API; Task 6 `FavoriteBridge.onNotice`, `FavoriteNotificationScript.fireClick`; `FavoriteBannerLimiter`.
- Produces: `InboxCenter.siteNotice(_ notice: FavoriteNotice, tabID: UUID, spaceID: UUID, siteName: String)`; `InboxCenter.favoriteUnseen: [UUID: Int]` (observed; reset in `wentToTerminal(_:)` before its early return, written only when the key is there: `wentToTerminal` runs on every terminal keystroke, and a write would redraw the grid each time); `InboxCenter.removeSite(tabID:)`; `InboxCenter.bannerClicked(identifier: String)`; `InboxNotifier(onOpen: @escaping @MainActor (String) -> Void, …)`, `InboxNotifier.opened(identifier: String)` (internal; what `didReceive` calls), `InboxNotifier.post(_ entry: InboxEntry, spaceName: String, mayAsk: Bool = true)` (site entries pass false: ruling 12) and `InboxNotifier.sync(with entries: [InboxEntry], badgeCount: Int)`; `AppState.favoriteNotified(tabID:spaceID:notice:host:)`; `AppState.favoriteBadge(_ tabID: UUID) -> FavoriteBadge?` (`Favorites.badge(title: tab.title, unseen: inbox.favoriteUnseen[tabID] ?? 0)`); `AppState.installNotifier(_ notifier: InboxNotifier)` (the wiring now in `init` moved here, so a test can hand in a notifier with a fake backend).

- [ ] **Step 1: Write the failing tests** (fake notifier backend as in `InboxNotifierTests`; `appIsActive`/`windowIsKey` closures set per test; notices fed through `favoriteNotified(…host: "app.slack.com")` in a Space named "Work"):
  - `aNoticeMakesEntryBannerAndNumber`: one entry (`panelEntries`), banner title `"app.slack.com · Work"`, body `"Hi: there"`, `favoriteUnseen[fav] == 1`, Dock badge nil, rail `needsYouCount == 0`, tray `count == 1`.
  - `bannersFollowTheLimit`: two notices 1 s apart (the test's `now`) → one post, entry count 2 (card chip `"2 new"`), unseen 2; a third at +6 s → a second post with the same identifier.
  - `siteBannersNeverAsk`: macOS permission undetermined → a notice makes the entry but no authorisation request and no post; allowed → posted.
  - `lookedAtMakesNothing`: favorite selected, app active, window key → no entry, no post, unseen 0.
  - `selectingClearsEntryAndNumber`: `selectTab(fav)` → entry gone, banner withdrawn, unseen 0.
  - `goAndBannerClickShowTheFavorite`: Go on the card (`goTo(entry)`) and, separately, `notifier` `opened(identifier: entry.id.uuidString)` → the front window's Space and selected tab are the favorite's; entry and unseen cleared; the page's `onclick` fired (title "clicked", as in Task 6).
  - `twoFavoritesKeepOneEntryEachNewestFirst`: A, B, A → two site entries, A first.
  - `siteNoticesDontLockAnswers`: with an approval waiting, `answersUnlockAt` is the same before and after three site notices.
  - `favoriteBadgeFollowsTitleAndUnseen`: after one notice `favoriteBadge(fav) == .count(1)`; after selecting it nil; with the tab titled `(3) Slack`, `.count(3)` whatever the unseen count.
  - `removingAFavoriteDropsItsEntryAndBanner`: `removeFavorite` → entry gone, banner withdrawn; a later `opened(identifier:)` for it opens the panel and selects nothing. Deleting the Space does the same.
- [ ] **Step 2: Run** `source scripts/env.sh && swift test --filter FavoriteInboxTests` — FAIL.
- [ ] **Step 3: Implement.**
  - `siteNotice`: `facts(tabID:spaceID:foregroundProgram: nil)`; looked at → return. Else `noteSite`; unseen += 1 unless the result was `.changed` (same tag); `listDidChange()`; for `.added(entry)` call `onArrival(entry)` only when `limiter.allows(tabID, now())`, and remember `entry.id.uuidString → (tabID, spaceID)` for clicks.
  - `goTo` for `.site`: `goToTerminal(tabID:spaceID:)`, then `fireClick` with the entry's `pageID`. `bannerClicked`: a remembered target whose tab is still a favorite → the same as Go; else `showPanel(takingFocus: true)`.
  - `InboxNotifier`: `didReceive` hands `response.notification.request.identifier` to an internal `opened(identifier:)` (the test seam), which activates the app and calls `onOpen(identifier)`. `sync` sets the badge from `badgeCount` and withdraws by `entries`. AppState passes `inbox.inbox.panelEntries` and `inbox.inbox.visible.count`. `listDidChange`'s answer lock stays on `visible` on purpose: site cards sit below every answer card, so a page notifying in a loop can't keep Allow/Deny locked (comment it).
  - Card (`InboxViews`): the list reads `panelEntries`; for `.site` the first line shows the tab's favicon (`TabIcon`, 12 pt) instead of the colour dot, then the site name and the Space name; the body is the title (semibold) and the body (secondary), both `Text(verbatim:)`; `InboxStateChip` shows `"\(count) new"` when count > 1; the buttons are `Button("Go")` (link style, `.goTo(entry)`) and an `xmark` button (`.dismiss(id)`, accessibility label "Dismiss"). No default button.
  - `favoriteBridge.onNotice = favoriteNotified`, which calls `siteNotice` with `Favorites.siteName(host:)`.
- [ ] **Step 4: Run** the filter, then `--filter InboxNotifierTests`, `--filter InboxCenterTests`, `--filter InboxPanelTests`, `--filter HomeTests`, `--filter OverviewTests` — PASS.
- [ ] **Step 5: Commit** the listed files: `git commit -m "Favorites: site entries, banners and unseen counts"`.

### Task 8: The sidebar grid

**Files:**
- Create: `Sources/Singularity/Sidebar/FavoritesGrid.swift`
- Modify: `Sources/Singularity/Sidebar/SidebarView.swift` (grid above `ClassicTopicsSection`, classic only), `TabRow.swift` (`TabContextMenu`), `SidebarDragHandle.swift` (a `.favorite` drag keeps the panes down)
- Test: `Tests/SingularityAppTests/FavoritesGridTests.swift`

**Interfaces:**
- Consumes: `Space.favorites`, `canAddFavorite`; `AppState.addFavorite/removeFavorite/dropOnFavorites`; `InboxCenter.favoriteUnseen`; `Favorites.badge(title:unseen:)`.
- Consumes also: `AppState.favoriteBadge(_:)` (Task 7).
- Produces: `struct FavoritesGrid: View` (environment `AppState`, `browserWindowID`) with `static func columnCount(width: CGFloat) -> Int` (`max(1, Int((width + 6) / 50))`: 44 pt tiles, 6 pt gaps), `struct FavoriteTile: View`.

- [ ] **Step 1: Write the failing tests:**
  - `gridIsFourAcrossAtTheDefaultWidth`: `columnCount(width: 216)` (the default sidebar's list column: 270 − 48 rail − 6) == 4; 166 → 3; 426 → 8.
  - `tileClickSelectsAndDragKeepsPanesDown`: a tile's `SidebarDragHandleView` `onClick` selects the favorite; with `startDragForTest` set, a drag posts `TabDragSession.didBegin` with `raisesPanes == false` and payload `.favorite(id)`.
  - `dropOnFullGridIsRefused`: 12 favorites, `dropOnFavorites(.tab(web), at: 0)` → false.
  - `theGridRenders`: the sidebar with five favorites, one selected and one with a badge, renders in a window that is never key (as `SidebarTests.theViewsRender`).
- [ ] **Step 2: Run** `source scripts/env.sh && swift test --filter FavoritesGridTests` — FAIL.
- [ ] **Step 3: Implement.** A `GeometryReader`-measured width → `LazyVGrid(columns: Array(repeating: GridItem(.fixed(44), spacing: 6), count: columnCount(width:)), alignment: .leading, spacing: 6)` over `space.favorites` (the shown Space, `shownSpace(in:)`). Tile: 44 pt rounded square, `TabIcon` at 28 pt, background `Color.primary.opacity(0.12)` when it is the window's selected tab, `.help(tab.displayTitle)` (the grid is below the title-bar strip), badge at top trailing from `state.favoriteBadge(id)` (red capsule with `FavoriteBadge.text`, or an 8 pt dot). Click and drag through `SidebarDragHandle(payload: .favorite(id), title:, onClick: { state.selectTab(id) })`. Drops (`.onDrop(of: TabDrop.types)`) on a tile insert before it; on the grid's trailing space append; while a tab is dragged and there are no favorites, one dashed row "Drop here to add to Favorites" (styled like `EmptySectionDropRow`); with no favorites and no drag the grid draws nothing. Tile menu: "Remove from Favorites", "Copy Link", "Reload". `TabContextMenu`: "Add to Favorites" for `tab.url != nil`, `.disabled(!space.canAddFavorite(tab.id))`.
- [ ] **Step 4: Run** the filter, `--filter SidebarTests`, `--filter SidebarListTests` — PASS.
- [ ] **Step 4b: By hand** (no test can drag a List row to a SwiftUI `.onDrop` outside the List: the List's move-only mask is the trap in CLAUDE.md's drag notes): in a development copy (`scripts/run.sh`), drag a web tab row and a pinned row onto the grid (added), a split's row and a terminal (refused), a tile within the grid (reordered), a tile onto the tab list and a pane (nothing happens). If a row drag never reaches the grid, add copy to the outline view's mask as `ListDragOperations` does.
- [ ] **Step 5: Commit** the listed files: `git commit -m "Favorites: the sidebar grid"`.

### Task 9: Agents

**Files:**
- Modify: `Sources/Singularity/MCP/AgentToolbox.swift` (`close`, the `close` tool's description)
- Test: `Tests/SingularityAppTests/FavoriteAgentTests.swift`

**Interfaces:**
- Consumes: `BrowserTab.isFavorite`; `list_tabs` already says `favorites` (Task 4).

- [ ] **Step 1: Write the failing tests** (`AgentToolbox(state:)` called directly, as `HomeTests.listTabsLeavesHomeOut`; agents on, policy allow-all):
  - `listTabsNamesTheFavoritesSection`: the favorite's entry has `"section": "favorites"`, listed first.
  - `closeRefusesAFavoriteWithoutAsking`: policy ask → `work.close` on the favorite is an error whose text is exactly `Favorites can't be closed by an agent.`, no inbox entry was made, the tab remains.
  - `agentsUseAFavoriteLikeAnyTab`: `read_page` and `navigate` on the favorite work.
  - `openMakesAnOrdinaryTab`: `work.open` on the favorite's address makes a tab with `isFavorite == false`.
- [ ] **Step 2: Run** `source scripts/env.sh && swift test --filter FavoriteAgentTests` — FAIL on the close message.
- [ ] **Step 3: Implement.** In `close`, after `refuseOutsideTopic`, the tab lookup, the terminal and hidden checks and `refuseOffSite`, and before `authorize`: `guard !tab.isFavorite else { throw ToolError("Favorites can't be closed by an agent.") }`. Description: "close a web or artifact tab. Terminal tabs and favorites cannot be closed by agents."
- [ ] **Step 4: Run** the filter and `--filter AgentParityTests` — PASS.
- [ ] **Step 5: Commit** both files: `git commit -m "Favorites: agents can't close a favorite"`.

### Task 10: Docs

**Files:**
- Modify: `CLAUDE.md`, `docs/superpowers/specs/2026-12-08-favorites-design.md`

- [ ] **Step 1: Scope change.** After the 2026-12-07 topic-agent paragraph in `CLAUDE.md`, add: "**Scope change (owner decision, 2026-12-08):** favorites and their notifications are in (spec `docs/superpowers/specs/2026-12-08-favorites-design.md`, its "As built" section overrides the design). A favorite is a web tab in a grid above the classic sidebar's Topics section, per Space, at most 12, always loaded; it can't be closed (only Remove from Favorites). Its page's `Notification` is a stand-in only on the site it was made on, and its notifications are a banner, a `site` inbox entry and a number on its tile. This widens the agent inbox's scope (2026-11-12) to hold favorites' notifications, a new kind of entry that counts in the tray only (never in "needs you", the Dock, the home or the overview). Not a tab type; still out: Web Push, service-worker notifications, notification actions and sounds, favorites shared between Spaces."
- [ ] **Step 2: Architecture lines.** Core tree: `Favorites/  Favorites (a favorite's site, the title count, the notice's cleaning, the banner limit, the crash delay, launch loading)`; app tree: `Favorites/  FavoriteKeepAlive (<Task 1's outcome>), FavoriteNotificationScript (the stand-in, relay and FavoriteBridge), AppState+Favorites`; `Sidebar/` gains `FavoritesGrid`; `Inbox/` line gains "`site` entries (favorites)". Add a "**Favorites**" key-decision bullet listing rulings 1–13 of this plan, one line each, and `SINGULARITY_LOAD_FAVORITES=1` under Build / run / test.
- [ ] **Step 3: As built.** Append "## As built (2026-12-08)" to the spec: Task 1's numbers and outcome; rulings 1–13 and the pop-up limit; the tool is `<slug>.close`; anything changed during the build.
- [ ] **Step 4: Run** `scripts/test.sh` — PASS (all Core, launcher, release and plugin tests), then `source scripts/env.sh && swift test --filter AppTests` — PASS.
- [ ] **Step 4b: Hand the owner one check** in the As built note: a real Slack favorite left in a background Space overnight still banners in the morning (long-run throttling and App Nap can't be tested here).
- [ ] **Step 5: Commit** both files: `git commit -m "Favorites: CLAUDE.md scope change and the spec's As built"`.
