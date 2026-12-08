# Favorites and web-app notifications: design

Date: 2026-12-08. Status: **design approved by the owner in conversation 2026-12-08** ("sobib hetkel");
this document writes it down. Lines marked **owner** are the owner's decisions; everything else is
the writer's proposal and open to change.

## Why

**owner:** "to be more connected to things I'd also use web apps. In Arc there were icons at the
top, I'd like to use those too. E.g. Slack I'd like there, and to get its notifications from
somewhere." Today Slack in Singularity is an ordinary tab: it can't notify (a page asking for
notification permission is told "denied"), so the owner misses messages unless the tab is in front.

## What it is

### Favorites
- **owner:** an icon grid at the top of the sidebar, like Arc's favorites, **per Space** (each Space
  has its own; a favorite uses that Space's logins).
- A favorite **is a tab** (`BrowserTab.isFavorite`, a new section `.favorites` before `.pinned`).
  Only web tabs can be favorites. It keeps everything a tab has (history, agents' view as for any
  web tab, splits are not offered for it).
- Drawn as a grid of square tiles (the site's favicon, 28 pt icon in a 44 pt tile, at most 4 per row
  at the default sidebar width, more rows as needed), above the Topics section and Pinned. The
  selected favorite's tile is highlighted. Hover shows the title as a tooltip (not in the title-bar
  strip).
- Making one: the tab's context menu "Add to Favorites" / "Remove from Favorites", and dragging a
  tab onto the grid. Removing puts it back into Pinned. Order: drag within the grid.
- **Always loaded.** Each Space's favorites get their web view at launch (and when added), so they
  can notify while not shown. They count against nothing else; there is no limit beyond the grid
  (writer's proposal: at most 12 favorites per Space, the menu item is off past that).
- A favorite is never a one-off and never in a topic folder (adding one moves it out of its folder).
- Writer's proposal: ⌘W on a favorite closes nothing (like Arc, a favorite stays); "Remove from
  Favorites" is the way out.

### Notifications
- **owner:** a favorite's notifications reach the owner **as a macOS banner, an inbox entry and a
  number on its icon**.
- **Only favorites may notify.** A favorite's `Notification.requestPermission()` is granted at once
  without asking the owner; every other page still gets "denied". No permission prompts.
- **How (approach A, chosen):** a script in the page's world (at document start, only in favorite
  tabs) replaces `window.Notification` with a stand-in that reports `{title, body, tag}` to a relay
  in Singularity's own content world, which checks the sender (main frame, the tab is still a
  favorite, its origin unchanged since load) and hands it to the app — the same pattern as
  `PageCaptureScript`. `Notification.permission` reads "granted" there. Approach B (WebKit's private
  `_WKWebsiteDataStoreDelegate` / `_webView:requestNotificationPermission…`) was rejected: private,
  undocumented, may break with any macOS.
- **The banner:** title `"<site name> · <Space name>"` (site name = the tab's host without `www.`,
  or the page title's last part), body = the notification's title and body. A click shows the
  favorite in the window the owner is in. Same rules as every banner (`InboxNotifier`: only when
  macOS allows, never asks at launch).
- **The inbox entry:** a new kind, `site` (not an agent): the favorite's icon, the notification's
  title and body, "Go". Leaves when the owner goes to the favorite (selects it) or by its ✕. At
  most one entry per favorite: a new notification replaces the text and moves it up ("3 new" when
  more than one arrived since the owner last looked). Counts in the tray, not in "needs you" on the
  Space circle (writer's proposal: a chat message is not an agent waiting).
- **The number on the icon:** from the page's title when it carries one (`(3) Slack`, `Slack (3)`,
  `* Slack` → a dot), else the count of notifications since the owner last selected the favorite.
  Cleared when selected (the title's number follows the page).
- **Untrusted.** Title and body are the page's: `InboxText.clean`, cut (title 120, body 500),
  drawn with `Text(verbatim:)`, never logged. Rate limit per favorite: 1 banner per 5 s and 30 an
  hour; more still update the entry and the number, without a banner.
- **Not shown when looked at:** a notification from the favorite on screen in the key window of an
  active app makes no banner and no entry (the inbox's looked-at rule).

## Goals, non-goals, anti-goals
Goals: Slack (and any web app) in the sidebar as one click; its messages reach the owner even when
it isn't in front.
Non-goals: notifications from pages that aren't loaded, Web Push and service-worker notifications
(`ServiceWorkerRegistration.showNotification`), notification actions and replies, sounds, Arc's
favorites import (**owner:** not important), favorites shared between Spaces.
Anti-goals: permission prompts; any page other than a favorite notifying; a page's text that can
pose as Singularity or an agent (the banner always leads with the site and the Space).

## Constraints and scope changes this needs (owner's decision)
- **Agent inbox scope:** "One list … of agents waiting for the owner or done, plus browser
  approvals" widens to also hold **favorites' notifications** (a new entry kind). **owner:** wanted
  in the inbox.
- "Bookmarks beyond pinned tabs and folders" stays out: a favorite is a tab, not a bookmark.
- No private WebKit API (as with device choice and screen sharing).

## Approaches
- **A. Page-world stand-in + title count (chosen).** Public API only, an existing pattern in the
  app; works while the favorite is loaded, which "always loaded" ensures. Misses service-worker
  notifications.
- B. WebKit's private notification SPI: would cover service workers and the permission prompt, but
  undocumented and fragile. Rejected.
- C. Title/favicon count only: no banner text. Kept as the number's source, not enough alone.

## Owner's answers after the builder check (2026-12-08)
- **owner: a favorite keeps its site (1a).** When made, a favorite remembers its site: the
  registrable domain of its address then (e.g. `slack.com`), which covers that domain and its
  subdomains (`app.slack.com`), because sign-in moves between them. Only a page on that site gets
  the stand-in script and "granted", and the relay checks the sender's origin against it at every
  message. Anywhere else (a link, a typed address, a redirect) the favorite is an ordinary page
  that can't notify. "Remove from Favorites" then "Add to Favorites" re-takes the site.
- **owner: agents treat a favorite like any tab, but can't close or make one (2a).** Agents see
  and use a favorite under the Space's agent switch and policy, as any web tab (in `list_tabs`
  its section is `favorites`). No tool closes a favorite (`close_tab` answers "Favorites can't be
  closed by an agent.") or makes or removes one; a favorite's page an agent opens elsewhere is an
  ordinary tab.

## Builder's calls after the builder check (open to the owner's correction)
- **Windows.** Selecting the favorite in any window clears its number and its inbox entry (as
  "went to" for a terminal). A banner click works like an inbox Go (`showTab`): the front window
  switches to the favorite's Space and shows it; a favorite on screen in another window moves to
  the front one, as a click on any tab does today.
- **Loading.** Favorites get their web view at launch with no window. Task 1 of the plan checks
  that a windowless page keeps running timers and gets its socket messages. If it doesn't, the
  favorites are kept in one invisible window that is off screen and never key. A crashed web
  content process reloads the favorite, at most once a minute. A test copy (`SINGULARITY_HOME`)
  loads favorites only when a test asks for it.
- **The `site` entry** shows in the inbox panel and the tray count, with a banner. It doesn't show
  on the Space home, in the overview, in the rail's "needs you", on topic dots or on the Dock
  badge.
- **The writer's proposals stand:** at most 12 favorites per Space, ⌘W closes nothing on a
  favorite, and a `site` entry doesn't count in "needs you".
- **Topic view and hidden sidebar:** the grid lives in the classic sidebar only. In focus mode
  there's no grid, and a favorite is reached through the palette (favorites are listed as tabs
  there). ⌃Tab skips favorites, as it skips topic tabs.

## Left to the builder
- Tile drawing and drag details in SwiftUI (the List's drag rules in CLAUDE.md hold for the tab list;
  the grid is outside the List, like the Topics section).
- How the stand-in answers `Notification.requestPermission` (Promise and callback forms), `onclick`
  (clicking the banner fires the page's `onclick` where it can), `close()`.
- The exact title-count patterns.
