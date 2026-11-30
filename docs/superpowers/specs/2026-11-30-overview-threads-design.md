
# Overview and threads: design

Date: 2026-11-30. Status: **approved by the owner 2026-11-30** (design and scope change). Phase 1
built 2026-11-30 (plan `docs/superpowers/plans/2026-11-30-threads-phase1.md`); the "As built" section at
the end overrides the design. Phases 2 and 3 not built; each needs its own plan.
Lines marked **owner** are the owner's decisions of 2026-11-30; everything else is the writer's
proposal and open to change. Read with: the agent inbox (2026-11-11), notes (2026-11-16), Space
home (2026-11-17) and Assistant part 3 (2026-11-14) specs, their "As built" sections first.

## Why

The owner works on many things at once across all Spaces. Spaces separate *areas*, not *open
loops*, so the state of each loop lives in the owner's head. What goes wrong, most often first:

- **a) Forgotten.** A thing drops out of mind entirely until someone asks about it.
- **b) Lost place.** It is remembered, but on coming back the owner doesn't know where they left off.
- **c) No pick.** Everything is in mind, but nothing says what to take next.

Today the inbox answers "which agent needs me now", the Space home answers "what is going on in
this Space". Nothing holds a loop that has no terminal, nothing outlives a quit, and nothing
spans Spaces except the inbox, which forgets an entry once it is handled.

## What it is

- **owner:** a **thread** is one open loop: what it is, the next step, who holds it (me / an agent
  / waiting on someone), and a pointer to where the work is (Space + folder). Sidebar folders
  already double as task groups.
- **owner:** a thread is **one Markdown file**. All threads live in **one folder outside any
  Space**. The folder is a setting and may point outside `~/Singularity` (the owner's vault), so
  threads can also be written from the phone. Singularity reads and writes that folder and syncs
  nothing.
- **owner:** an **overview** sits above the Space rail. It is not a Space: no tabs, no cookies. It
  lists every thread across all Spaces, grown out of the inbox.
- **owner:** **capture** is one line from anywhere on the Mac (a global hotkey, also when
  Singularity is not in front). It works without the Assistant and never waits for it: the raw line
  is saved first.
- **owner:** when the owner leaves a thread, a short **"where I left off"** is written for them.
  The owner never maintains thread state by hand.
- **owner:** **closing** a thread is one key.
- **owner:** a thread that has **not moved for some days rises** to the top.

How it answers the three failures: (a) capture makes the loop exist outside the head, and the
stale rule brings back what went quiet; (b) "where I left off" and Go put the owner back in the
Space and folder with a note of what was there; (c) the overview's order, and in phase 3 the
Assistant's suggestion, say what to take next.

## Goals, non-goals, anti-goals

Goals:
- Capture costs one hotkey, one line, Return, from any app, in under two seconds, and never loses
  the line (app busy, folder missing, Assistant absent).
- One look at the overview shows every open loop, which ones need the owner, which went quiet.
- Going back to a thread is one key and lands in its Space and folder, with "where I left off"
  readable on the way.
- The thread files stay plain Markdown that the phone, Obsidian, an agent or a text editor can
  read and write, and the app copes with them changing under it.
- Phase 1 has no AI at all; removing the Assistant leaves everything of phase 1 working.

Non-goals (this design): starting, assigning or watching agents (herdr-bot stays as it is); mail
and calendar signals; per-Space shapes (a "kanban Space", custom fields); sync, a second machine;
due dates, priorities, tags, projects of threads, sub-threads, recurring threads; a history of
"where I left off" notes (only the latest is kept); outside agents reading or writing threads.

Anti-goals (a failure even if it works):
- **The overview becoming a store.** It holds pointers and state, never content: documents, pages
  and terminals stay in their Spaces. No database, no index file, no entity store. Delete the app's
  memory and the files say everything.
- **Busywork.** Any screen that asks the owner to fill in fields, groom, or triage before they can
  use it.
- **A leak across the Space boundary.** The overview showing, or the Assistant learning, anything
  about a Space it couldn't before.
- **Nagging.** Banners, Dock badges or sounds for threads or suggestions.
- **Losing or clobbering a file** someone else (the phone, Obsidian Sync, an agent) wrote.

## Constraints

- `CLAUDE.md`'s scope rule ("not a tab type, not in v1") and the out-of-scope list: this design
  lifts several rules, each named in "Scope change" below.
- A Space stays the security boundary. The overview shows only facts the app already has. The
  Assistant still sees only the Spaces switched on for it and acts only through `singularity-mcp`
  under each Space's policy, approvals and agent log.
- **owner:** suggestions appear only in the overview and the inbox; no notifications for them.
- Everything a terminal, page or agent reports is untrusted (`InboxText.clean`, `Text(verbatim:)`).
  Thread files are untrusted too: anyone with the folder (the phone, a sync service, an agent) can
  write them.
- Tests never touch the owner's real threads folder or vault, never register a real global
  hotkey, never make a window key, never start a shell, never run `claude`.
- No new dependency (no YAML library, no hotkey package).

## Approaches

1. **Native overview, threads as Markdown files with a small frontmatter, read and written by the
   app (recommended).** A Core module parses and patches the files (a strict subset of YAML
   frontmatter, unknown lines kept verbatim); the app watches the folder with FSEvents, as
   `NoteRegistry` already does, and draws the overview in SwiftUI from the files plus live facts it
   already has (inbox, `TerminalBoard`, Spaces and folders). Capture is a small native panel behind
   a Carbon hotkey. The Assistant joins in phase 2 through new door tools.
   *For:* every phase-1 piece works with no plugin; the overview can show live inbox and terminal
   state next to each thread without opening any new door; the file stays the only copy.
   *Against:* the most app code of the three; the look is changed in Swift.
2. *The overview as an HTML page on the note editor's locked scheme, fed through a bridge.*
   Easier to restyle and could reuse the note editor for the body. But the page would need inbox
   entries and terminal states (a door no page has today, the reason the Space home rejected the
   same idea), and a web view for a list adds a crash and focus surface for nothing.
3. *A bundled "Threads" plugin (like the Assistant), with new permissions.* Removable and
   self-contained, but a plugin's sandbox writes only its data folder (not the vault), it can't
   see the inbox or other Spaces' folders, can't own a global hotkey, and its page has one place.
   It would need several wide new permissions, and the owner's "works without the Assistant" would
   then hang on a second plugin. Rejected.

A variant of 1 was considered and dropped: one `threads.md` with a list item per thread. Fewer
files, but the owner decided one file per thread, and the phone and the app writing the same
file at once would conflict far more often.

## The design

### The threads folder

- Setting **`threadsFolder`** in `settings.json` (`AppSettings`, Settings → General → "Threads
  folder", Choose… / Show in Finder). Default `<root>/threads/` (`~/Singularity/threads/`), made
  on first capture. It may point anywhere the owner can write, e.g. `~/Vault/Threads/`.
- **A test copy** (`SINGULARITY_HOME` set) defaults to `<root>/threads/` and never to the real
  setting: its `settings.json` is its own, as today.
- **What counts as a thread:** every regular `*.md` file directly in the folder (open threads) and
  directly in its `Closed/` subfolder (closed ones). Nothing deeper, no hidden files, no symlinks
  that leave the folder, no file over 1 MB (listed as "too large to read"). These are the same
  containment rules as `NoteFiles.file` and reuse them. A file with no frontmatter is a thread too
  (a line typed on the phone): open, held by me, no place, created = the file's creation date.
- The app adds frontmatter to a file only when it has a reason to write it (below); it never
  rewrites a file just to normalise it.
- **Synced folders.** The folder may be in iCloud Drive or synced by Obsidian Sync or Dropbox.
  Reads and writes go through `NSFileCoordinator` (so iCloud and File Provider see them); a file
  that isn't downloaded (`.icloud` placeholder) is listed by name as "not on this Mac yet" and
  downloaded when the owner opens the overview. A sync service's conflict copy
  (`… (conflicted copy).md`) is simply another thread; the owner closes one.

### The file

```markdown
---
id: 7f3c9a2e-0d41-4b1a-9a57-1c2e3f4a5b6c
status: open
holder: other
waiting-on: Mari, the March invoice numbers
next: Ask Mari again on Wednesday, then run the export
space: Work
space-id: 2B6F0C1E-8C55-4F3A-9E2D-0A7C1B5E9F11
folder: Firma invoices
folder-id: 9D0E4B7A-3C21-4E6F-8A90-5B1C2D3E4F60
created: 2026-11-27T09:14:00+02:00
moved: 2026-11-30T14:40:00+02:00
captured: firma invoice export broken for march, ask mari
---
# Invoice export for Firma

## Where I left off
*30 Nov, 14:40 · written by Singularity*

- Tabs: "Merit Aktiva — Arved" (merit.ee), note "Firma export"
- Terminal in ~/Developer/firma: claude, done 25 min ago
- Waiting for you: none

Anything below is the owner's own: notes, links, a checklist. The app never touches it.
```

- **Frontmatter** is a strict subset of YAML: `key: value` lines between `---` lines at the very
  top. Values are plain scalars or a double-quoted string; the app writes quotes when a value
  starts with a YAML special character or contains `: ` or `#`. **Lines it doesn't know are kept
  verbatim and in place** (Obsidian's `tags:` list, aliases, anything the phone app adds). If one
  of *our* keys has a value the parser can't read (a list, a block), the thread is shown with that
  field "unreadable" and the app writes nothing to that file until the owner fixes it (the row
  says so and offers Edit).
- **Our keys** (all optional; missing = the default):

  | key | values | default | written by |
  |---|---|---|---|
  | `id` | UUID | none (identity = path) | the app, on its first write |
  | `status` | `open`, `closed` | `open` | close / reopen |
  | `holder` | `me`, `agent`, `other` | `me` | keys, the leave rule, phase 2 |
  | `waiting-on` | one line | none | W key, phase 2 |
  | `next` | one line | none | N key, phase 2 |
  | `space`, `space-id` | name, UUID | no place | capture, P key, phase 2 (suggested) |
  | `folder`, `folder-id` | name, UUID | the Space itself | as above |
  | `created` | ISO 8601 with offset | file creation date | capture, first write |
  | `moved` | ISO 8601 with offset | file modification date | every app write |
  | `closed` | ISO 8601 with offset | none | close |
  | `snoozed-until` | ISO 8601 with offset | none | S key |
  | `captured` | the raw line, verbatim | none | capture; never changed after |

- **Title:** the first `# ` heading of the body; else the file name without `.md`. The app never
  renames a file (the phone app and the owner's links would break). Phase 2's tidy may change the
  heading, never the file name.
- **Body:** the app owns exactly one section, `## Where I left off` up to the next `## ` heading
  (or the end). It replaces that section and nothing else; if the section is missing it inserts it
  right after the title. Everything else in the body is the owner's.
- **Identity.** A thread is its path while it has no `id`, and its `id` once the app wrote one.
  A file renamed or moved by another program keeps its `id`, so the app's in-memory facts (dwell
  timers, the last tab of a thread) follow it. Two files with the same `id` (a copy): the older
  `created` keeps the id, the other is treated as having none and gets a new one on its next write.

### Pointers: a thread's place

- A thread points at a **Space** and optionally a **sidebar folder** in it (`Folder.id`). The
  app writes both ids and both names; the names are for people and for the phone (a line typed
  there can say `space: Work`).
- **Resolving** (Core, `ThreadPointer.resolve`): by `space-id` if it names a Space; else by
  `space` if exactly one Space has that name (case-insensitive). Then by `folder-id` inside that
  Space; else by `folder` if exactly one folder there has that name. The result is one of:
  *resolved* (Space and folder), *Space only* (no folder named, or the folder is gone: says
  "folder gone"), or *no place* (no Space named, or it is gone or ambiguous: the row says
  "Work — not found" for a named one).
- **Renamed Space or folder:** the id still matches; the stored name is brought up to date the
  next time the app writes that file for another reason (no write just for this).
- **Deleted folder:** the thread falls back to its Space and says "folder gone"; P re-points it.
  **Deleted Space:** the thread stays, shown under "No place" with the old name. The app never
  closes or deletes a thread because its place went.
- **Where a pointer comes from:** capture (the front window's Space and the selected tab's folder,
  when Singularity was in front; else none), the P key ("Attach to…", a palette mode listing
  Spaces and their folders, like the project picker), and phase 2 suggestions the owner accepts.

### States

What the overview shows (`ThreadRules.state`, Core, pure) is **derived**, from the file plus live
facts, in this order:

1. `closed` when `status: closed`.
2. **Needs you** when the inbox has an entry that needs the owner (`Inbox.needsYouCount`'s kinds)
   for a terminal tab in the thread's folder, or an approval from a tab in it. Live, never saved.
3. **Agent working** when a terminal tab in the folder is `working` on the `TerminalBoard`. Live.
4. Otherwise the stored `holder`: **mine**, **agent** (held by an agent that isn't working now:
   shown as "agent · done 2 h ago" / "idle" from the board), **waiting on someone** (`other`, with
   `waiting-on`).
5. **Captured** is a mark, not a state: a thread with `captured` and no place, whose heading still
   equals the captured line (not yet sorted).

"In the folder" means: tabs whose sidebar folder is the thread's folder or a folder inside it
(`Folder.parentID`), and the panes of a split whose row is there (`Space.folderShowing`). A
thread with a Space and no folder gets no live state (a whole Space is too wide to mean one loop).

The stored `holder` changes without the owner's hand in one case: **at leave** (below), if a
terminal in the folder is working, the app writes `holder: agent`; if `holder` was `agent` and
none is working or waiting, it writes `holder: me`. `other` is never changed by the app; only W,
M, and phase 2 change it.

### What "moved" means, and the stale rule

- **Moved** = the thread's file was changed with intent: every app write stamps `moved` (capture,
  a key in the overview, a leave note, phase 2's writes), and a change made **outside** the app
  counts too: when the file's modification date is more than 60 s after its `moved`, the
  modification date is taken as the move (the app does not write the stamp back).
- **Rises** (`ThreadRules.isQuiet`) when open, not snoozed, not live (no "needs you", no agent
  working), and the last move is at least:
  - **3 days** for *mine* (one weekend plus a day, so Friday's loop rises on Tuesday morning);
  - **5 days** for *waiting on someone* (time to chase);
  - **1 day** for *agent* that isn't working (an agent that finished or stopped and nobody went
    back is the owner's again);
  - **2 days** for *captured* lines never sorted.
  Days are counted as 24-hour periods from the move. The numbers are constants in Core, not
  settings (**owner**, 2026-11-30: these numbers, fixed).
- Risen threads form the **Gone quiet** section: oldest first, at most 5 rows, then "and N more".
  **S** ("not now") snoozes one for 7 days (`snoozed-until`), which is not a move. Going to the
  thread (Go) is a move, so going back once clears it.

### The overview

**Where.** A button at the very top of the Space rail, above the inbox tray: the overview's
symbol with a small count of threads that need the owner or went quiet. Clicking it (or **⌃⌘O**,
View → Overview, the palette's "Show Overview") turns *the current window* into the overview: the
rail stays, the sidebar's tab list and the page are replaced by the overview, full height. It is a
per-window mode (`BrowserWindowState.showsOverview`, saved with the window), not a Space and not a
tab: no web view, no data store, no tabs, never reachable by an agent tool. Clicking a Space,
⌘1…9, Go on a thread, or ⌃⌘O again leaves it; Esc goes back to the Space the window showed.

**The inbox.** The overview is grown out of the inbox and links to it, it doesn't replace it.
The tray button and its panel stay exactly as they are (the non-activating panel, its 0.5 s lock,
its no-default-button rule, all its answers). In the overview, inbox entries appear **on their
thread's row** as the "needs you" state with a count; entries whose terminal is in no thread's
folder are listed in a "Not in a thread" section at the top, each with Show (opens the inbox panel
at the card, as the Space home's Show does). No answers in the overview: answering stays in the
inbox panel and under a plugin's page.

**Should the app open there? Proposal:** yes, on the **first launch of the day** (no launch since
04:00 local time) every window opens in the overview; later launches restore each window as it
was. Rationale: (a) and (c) are morning problems; during the day the owner already knows where
they are going. Kept in memory and `state.json`'s window records only (**owner**, 2026-11-30: first launch of the day).

**Sections, top to bottom** (`ThreadRules.sections`, Core):

1. **Needs you**: threads with live inbox entries, oldest entry first; then "Not in a thread"
   entries (above).
2. **Gone quiet**: the stale rule, oldest first, at most 5.
3. **Captured**: unsorted captured lines, newest first (they need a place or a close).
4. **Mine**: by `moved`, newest first (the loop touched last is most likely the one to pick up).
5. **With agents**: working first, then agent-held ones not working, by board "since".
6. **Waiting on others**: by `moved`, oldest first (the longest wait on top).
7. **No place**: threads whose pointer doesn't resolve and that aren't captured lines.
8. **Closed** (folded by default): closed in the last 7 days, newest first. Older closed threads
   are only in the folder.

A thread is in exactly one section (the first that takes it). Empty sections are hidden. An empty
overview says "No open threads. ⌃⌥Space captures one from anywhere."

**A row** (one line, a second line when there is text for it):

```
● Invoice export for Firma                      Work › Firma invoices   waiting on Mari · 3 d
  next: Ask Mari again on Wednesday, then run the export
```

- The Space's colour dot, the title (untrusted: `Text(verbatim:)`, cut with an ellipsis), the
  place (Space emoji or colour, `Space › folder`; "folder gone"/"not found" in grey), the state
  chip (`needs you 2`, `agent working`, `agent · done 2 h`, `mine`, `waiting on <who>`,
  `captured`), and the age of the last move ("3 d", "5 h", "now").
- Second line: `next:` when set, else the first line of "Where I left off", else nothing.
- A thread with a live terminal shows its board dots (the same marks as the sidebar's
  `TabAttentionMark`).
- Selecting a row shows a **detail pane** at the right: the fields, "Where I left off" in full,
  the owner's body as plain text (read-only, not rendered Markdown: it is untrusted and the note
  editor is a tab), the folder's open tabs and terminals by name, and buttons for the keys below.

**Keyboard** (the list has the focus when the overview opens; plain letters act only while the
list has it, never in a text field):

| key | does |
|---|---|
| ↑ ↓ (also j k) | move |
| Return | **Go**: leave the overview, select the thread's Space, unfold its folder, select the tab in it the owner was on last (in memory), else its first tab, else a home tab placed in that folder. A move. |
| Space | show or hide the detail pane |
| **X** | **close** (the one key): `status: closed`, `closed:` stamped, the file moved to `Closed/`. The row fades out; ⌘Z within the overview reopens it (moved back, `closed` removed). |
| N | edit `next` (one line, inline; Return saves, Esc cancels) |
| W | waiting on someone: one line for who/what; `holder: other` |
| M | mine: `holder: me`, `waiting-on` removed |
| P | attach to a place: the palette's picker of Spaces and folders |
| S | not now: snooze 7 days |
| E | open the file as a note tab (absolute path) in the thread's Space, or the front Space when it has none |
| / | filter by title, `next`, place (the palette's `FuzzyMatcher`) |
| Esc | clear the filter, else leave the overview |

Also in the menu bar while the overview is shown (Thread menu), and in the palette. Outside the
overview, **⌃⌘⌫ "Close Thread"** closes the thread the owner is in (below) after a one-line
confirmation strip at the bottom of the window ("Closed “Invoice export for Firma”. Undo"), so the
same one key works from inside the work.

### Capture

**The hotkey.** Default **⌃⌥Space**, changeable in Settings → General ("Capture a thread", a
shortcut recorder; off is allowed). Registered with Carbon's `RegisterEventHotKey`, which works
for an unsandboxed app with no Accessibility permission and swallows the key (an `NSEvent` global
monitor would need Accessibility and can't). To verify against the current SDK before building, as
`CLAUDE.md` asks. If registration fails (another app holds the chord) Settings says so.
- Registered only while the setting is on, in a release or `build/` bundle; **a copy with
  `SINGULARITY_HOME` never registers it** unless `SINGULARITY_REAL_HOTKEY=1` (set by hand only):
  two copies would fight over one chord. Tests go through a seam that never registers.
- It works while Singularity runs (in front or not). It does nothing when Singularity isn't
  running (**owner**, 2026-11-30: accepted as a limit; no login item).

**The field.** A small floating panel, centred in the upper third of the screen with the mouse
pointer, above other apps' windows: an `NSPanel` (`.nonactivatingPanel`, becomes key without
activating Singularity, so the owner's app stays in front and gets the keyboard back after).
- One text field, one line (pasted newlines become spaces), at most 1000 characters.
- Under it, the place it will attach to: `→ Work › Firma invoices` when Singularity was the active
  app (the front window's Space and its selected tab's folder), else `→ no place`. **Tab** toggles
  between that place and no place. Nothing else to fill in.
- **Return** saves and closes. **⌘Return** saves, brings Singularity forward and opens the
  overview on the new thread. **Esc** closes without saving; the typed text is kept as a draft
  (in memory, 10 minutes) and comes back on the next ⌃⌥Space.
- The panel never answers anything, never has a default button other than its own Save, and
  takes no input from pages or agents.

**What is saved, before anything else runs** (`CaptureRules`, Core):
1. The line is cleaned only of control and invisible characters (`InboxText.clean`, no cut below
   1000) and trimmed. Empty: nothing is saved.
2. File name: the first 8 words through `NoteFiles.fileName` (so `/` and `:` become `-`), at most
   60 characters, `.md`; " 2", " 3"… when taken. Never renamed later.
3. Contents: frontmatter `id`, `status: open`, `holder: me`, the place (if any: ids and names),
   `created` and `moved` = now, `captured:` the line; body `# <line>`.
4. Written synchronously on the main actor (a few hundred bytes) with `NSFileCoordinator`, a temp
   file and a rename, **before the panel closes**. If it fails (folder missing, not writable,
   iCloud not reachable), the same file goes to `<root>/threads-pending/` and the panel says
   "Saved to Singularity; will move to <folder> when it's back". Pending files are moved into the
   threads folder at launch and whenever the watcher sees the folder again. The owner never loses
   the line.
5. Only then: the overview updates (through the folder watcher), and in phase 2 the Assistant is
   told a line was captured (it may tidy it later; nothing waits for it).

### Being in a thread, and leaving it

- The owner is **in** a thread while the front browser window's selected tab (or the focused pane
  of its split) is in the thread's folder (as defined in States), Singularity is the active app,
  and the overview isn't shown. Several threads can point at the same folder; then the one the
  owner last went to with Go is the one they are in, else all of them.
- **Dwell:** being in it for **3 minutes** in total (summed, in memory) since the last leave note
  makes the next leave count. Passing through doesn't.
- **Leaving** is: the window's selection goes to a tab outside the folder, another Space, the
  overview, or another app — and stays away for **2 minutes** (so a quick look elsewhere isn't a
  leave). Quitting Singularity is a leave at once. The app becoming idle (no input for 15 minutes
  while in front) is a leave.
- On a counted leave the app writes "where I left off" (below), stamps `moved` and applies the
  holder rule (States). At most one leave note per thread per 10 minutes.

### "Where I left off"

**What it may read (phase 1, no AI):** only facts the app already has, from **the thread's own
folder** in its own Space:
- the folder's tabs: kind; title (untrusted, cleaned, cut at 80); for web tabs the host only (not
  the full address); for notes and artifacts the file name; which tab was selected at the leave;
- its terminals: working directory (shortened with `HomePath`), program in front, `TerminalBoard`
  state and how long; the done message is **not** copied (it is an agent's text and may be long or
  carry secrets; the board state is enough);
- inbox entries waiting for that folder: kind and agent name only, never their text.
Never page contents, screen text, history, cookies, or anything from another folder or Space.

**What is written:** the `## Where I left off` section replaced by a dated line and at most 8
bullets (as in the example), plus the stamp line `*<date, time> · written by Singularity*`. Only
the latest note is kept (no history in the file). Written with the save rule below.

**Phase 2:** the Assistant may add a short prose summary above the bullets (see Phases). When the
Assistant is absent, disabled, not running, or doesn't answer within 60 s, the plain facts are
what stays; they are always written first.

### Writing safely while others write

All writes go through one path (`ThreadWriter`, app; the decision rules in Core
`ThreadFiles.saveDecision`, the same idea as `NoteFiles.saveDecision`):
1. Read the file fresh (coordinated). Apply the change as a **patch** to that fresh text: set or
   remove our keys (kept in place; new keys appended at the end of the frontmatter, in the table's
   order), replace the one section. Never write from an old copy.
2. Write to a temp file in the same folder and rename over it; keep the file's mode; write
   through a symlink only if its target stays in the folder.
3. If the file changed between the read and the rename (modification date or size differ), start
   again; after 3 tries give up for now and try at the next event.
4. If the file is gone (deleted or renamed elsewhere): the change is dropped, except a close, which
   is applied to the file with the same `id` if the watcher finds it, else dropped with a line in
   the overview ("couldn't close: the file is gone").
5. Never create a file except at capture. Never delete one. Closing moves it into `Closed/`
   (reopening moves it back), the only file moves the app makes.
- **Outside edits while the app runs:** the FSEvents watcher (latency 0.5 s) re-reads changed
  files; the overview follows. A note tab showing the same file uses its own rule (Keep Mine / Load
  That Version) as today; the overview's keys never write a file that a note tab has unsaved
  changes for (they wait for its save).
- **The folder itself gone or replaced** (unplugged drive, renamed vault): the overview shows
  "The threads folder isn't there: <path>" with Choose Folder…; threads already read stay listed,
  greyed, until it returns; capture goes to the pending folder.
- **The setting changed** to another folder (**owner**, 2026-11-30): if the old folder holds
  threads, the app asks once, "Move N threads to <new folder>?" with Move and Leave (no default
  button). Move moves each file (and `Closed/`) with the save rules above, never overwriting a file
  of the same name in the new folder (those get " 2"); Leave leaves them, and the old folder is
  simply no longer read. Nothing moves without that click.

### Who sees threads

- **Outside agents:** nothing. No tool lists or reads threads, `list_spaces` doesn't name the
  folder, a thread opened as a note tab is a note (`isHiddenFromAgents`). An agent the owner points
  at the folder uses its own file tools, as with notes.
- **Plugins:** nothing in phase 1. Phase 2 adds one permission (below).
- **The overview across Spaces:** it shows thread files (the owner's own) plus, per thread, facts
  the inbox and the board already show across Spaces today (the rail counts, the inbox panel's
  Running section). No new fact about any Space reaches any page, plugin or agent.

## Phases

### Phase 1: no AI

Files, folder setting and watcher, the overview (sections, rows, detail, keys), capture (hotkey,
panel, pending folder), close/reopen with undo, the stale rule and snooze, pointers and P, Go,
dwell/leave and the plain-facts "where I left off", the launch rule. No plugin permission, no
change to the Assistant, no change to the door.

### Phase 2: the Assistant writes "where I left off" and tidies captured lines

- New plugin permission **`threads`** (a widening; needs `browser`, as `terminals` does: its
  tools come through the door). Sheet line: "Writes “where I left off” for threads and tidies
  lines you capture, without asking each time". Settings → Plugins shows it with one switch,
  **"Tidy captured lines with no place"** (off by default), because those threads belong to no
  Space.
- **Which threads it may know:** a thread whose resolved Space is switched on for the plugin
  (`enabledSpaces`); with the switch above, also captured threads with no place. Any other thread
  is unknown to it: the plain "Unknown tool …", as for a closed Space.
- **Two events pushed to the plugin's background** (`PluginWire`, `singularity.onThreadEvent` in
  `host.ts`), only for threads it may know: `left` (thread id, title, the plain facts just written)
  and `captured` (thread id, the raw line). Nothing else is pushed.
- **Door tools, on the plugin's own connection only** (`AgentToolbox+Threads`):
  `threads` (open threads it may know: id, title, place, state, `next`, age; never the owner's
  body), `read_thread` (adds "where I left off" and the owner's body, wrapped as untrusted), and
  `update_thread` `{ id, left_off?, next?, holder?, waiting_on?, title?, suggest_place? }`.
  `update_thread` writes **without a card** (the lift below), under these limits:
  - it can't close, reopen, snooze, delete, rename the file, change `captured`, `created`, or touch
    the owner's body; `title` only while the thread is an unsorted captured line;
  - `left_off` is at most 600 characters and lands as the first paragraph of the section, above
    the app's bullets, marked `*· summary by <plugin title>*`;
  - `suggest_place` never moves the pointer: it becomes a **suggestion** on the row ("Put in Work
    › Firma invoices?") that the owner accepts with **A** or ignores, and it may only name a Space
    switched on for the plugin;
  - every call is logged in that Space's `agent-log.jsonl` (a thread with no place: in
    `<root>/threads-log.jsonl`) with the fields changed, never their text;
  - at most 1 write per thread per minute, 60 per hour per plugin.
  The Space's agent policy applies as for any tool: read-only refuses `update_thread`.
- To build the summary the Assistant may use what it already can: the door's tools in Spaces
  switched on for it, terminals only where its Terminals switch counts. It gets **no new reach**:
  the thread's facts come from the app's own bullets, which it would see anyway.
- **The Assistant acts between the owner's messages** for the first time: on `left` and `captured`
  it runs a short, separate Claude session (not the chat; its tool lines are not in
  `conversation.json`), at most one at a time, on the owner's own `claude`. A Settings switch in
  the Assistant's page turns this off. This is a lift, below.

### Phase 3: what to take next

- When the overview opens (at most once per 30 minutes) or the owner presses **R** ("suggest"),
  the app pushes `suggest` to the plugin with the threads it may know (the `threads` tool's
  fields). The plugin answers with up to 3 thread ids, each with one line of why (at most 140
  characters, untrusted).
- Shown at the top of the overview as a **"Take next"** strip and as **one** inbox entry of a new
  kind, *suggestion*: no banner, no Dock badge, not counted on the tray or the rail, no sound
  (owner: no notifications for suggestions). It goes when the overview is opened or after 4 hours.
- Threads the plugin may not know are never in its suggestion; the strip says "Suggestions cover
  the Spaces switched on for <Title>."
- Never acts: no Go, close or change from a suggestion; Go is the owner's key.

### Without the Assistant

Removing or disabling the Assistant (or any phase-2 plugin) leaves threads, capture, the overview,
Go, closing, snoozing, the stale rule and the plain "where I left off" exactly as in phase 1.
Text it already wrote stays in the files. No phase-1 code path waits for, or checks, a plugin.

## Scope change (in `CLAUDE.md`)

> **Scope change (owner decision, 2026-11-30):** threads and the overview are in (spec
> `docs/superpowers/specs/2026-11-30-overview-threads-design.md`). A thread is one open loop, one
> Markdown file in one threads folder outside every Space; the overview, above the Space rail,
> lists them across all Spaces with live facts the inbox and the terminal board already have.
> Neither is a tab type. This lifts, for threads only: **"All data lives under `~/Singularity/`"**
> (the threads folder is a setting and may be the owner's vault: a sixth known exception;
> Singularity writes there only thread files, and only as the spec says); **the app reaching
> outside its own windows** with a **global hotkey** for capture (Carbon `RegisterEventHotKey`,
> no Accessibility permission, never in a test copy unless set by hand); **"notes integration"**
> as far as reading and writing Markdown files in a folder another app (Obsidian, the phone)
> also writes; and, in phase 2, **"every write through the door asks or follows the Space policy
> on a card"** for one tool: the Assistant's `update_thread` writes "where I left off", `next`,
> the holder and a captured line's title **without a card**, logged, rate-limited, never closing,
> deleting, renaming or touching the owner's own text, and only for threads in Spaces switched on
> for it; and **"the Assistant does nothing between the owner's messages"** (part 3's non-goal):
> it may run on a thread's leave or capture, in a separate session, switchable off. Still out:
> starting, assigning or watching agents (holder "agent" is shown, never acted on), mail and
> calendar, per-Space shapes, sync (a folder some other program syncs is that program's
> business), a second machine, a database or index of threads, outside agents reading threads,
> notifications for threads or suggestions.

Other rules this touches without lifting them, named so nobody stretches them:
- **"No entity store, no database"** holds: no index file, the in-memory state is rebuilt from the
  files at launch.
- **"No agent orchestration"** holds: "agent" as a holder and the board dots are display; the
  overview starts, assigns and watches nothing new.
- **The inbox's "nothing is saved"** holds: a thread's "needs you" is computed, never written.
  Phase 3 adds an inbox entry kind (*suggestion*) that is neither announced nor counted.
- **"No agent sees a note"** extends to threads for outside agents.
- **`state.json`** gains `showsOverview` per window record (an older version ignores it).

## Where the code goes

**`SingularityCore/Threads/`** (pure, unit-tested):
- `ThreadFile`: parse (frontmatter subset, unknown lines kept with their positions, title, the
  "Where I left off" section) and `patch` (set/remove keys, replace the section) as text in, text
  out; round-trip tests on Obsidian-style files with tags, CRLF, BOM, no frontmatter, broken
  frontmatter.
- `ThreadFolder`: which files are threads (top level and `Closed/`, containment through
  `NoteFiles`' rules, size cap), file names for capture and the "2, 3" rule, the pending folder.
- `ThreadPointer`: resolving ids and names against `[Space]`; the "found / Space only / no place"
  result and the texts.
- `ThreadRules`: the derived state from file + facts (`ThreadFacts`: inbox needs per tab, board
  rows, tabs per folder), "moved" (including the outside-edit rule), `isQuiet` and the constants,
  snooze, sections and order, the overview count.
- `CaptureRules`: cleaning the line, the file's contents, where it goes when the folder fails.
- `LeaveRules`: dwell and away timers as a pure state machine over events (selection changed, app
  active/inactive, idle, quit) with an injected clock; which threads a leave touches; the plain
  facts text; the holder-at-leave rule.
- `ThreadFiles.saveDecision`: when a patch may be written.
- `HotKeyChord`: the setting's text form ↔ key code and modifiers (alongside `KeyChord`).
- Phase 2: `ThreadToolRules` (what `update_thread` may change, limits, rate), `AskRules`-style
  wire messages. Phase 3: the suggestion's shape and cuts.

**`Singularity/Threads/`** (app):
- `ThreadCenter` (`state.threads`, `@Observable`): the folder watcher (FSEvents, as
  `NoteRegistry`), coordinated reads off the main actor, the list of threads, `ThreadWriter`, the
  pending-folder mover, the leave machine's clock and timers, the in-memory last-tab-per-thread.
- `OverviewView` (sections, rows, detail pane, keys), `OverviewButton` (top of `SpaceRail`), the
  window mode in `MainView` / `BrowserWindowState`.
- `CaptureHotKey` (the one file that talks to Carbon), `CapturePanel` (`NSPanel` +
  SwiftUI field), the Settings rows (folder, shortcut).
- `AppState+Threads`: Go, close/reopen/undo, P's palette mode (`PaletteMode.threadPlace`), the
  launch rule, ⌃⌘O and ⌃⌘⌫.
- Phase 2: `AgentToolbox+Threads`, `PluginManifest` (`threads`), `PluginWire` events, `host.ts`
  `onThreadEvent`, the approval sheet line, `docs/plugins/AUTHORING.md`; the Assistant's
  background (a separate session for thread events, its switch). Phase 3: the suggestion entry in
  `Inbox`/`InboxViews`, the strip.

**Tests:** Core tests for every rule; app tests with a temp threads folder under the test root
(never the vault), the hotkey seam (no Carbon registration), off-screen windows that never become
key, fake terminals through `terminalHandleOverride`, a fake clock for dwell and stale rules, and
an outside writer (a test that rewrites a file while the overview is open, and one that renames
it). Phase 2: a fixture plugin under the real Bun host, never `claude`.

## Left to the builder

Exact look, symbols and spacing (a visual pass with the owner before merge); the detail pane's
layout; the shortcut recorder's look; names of Swift types; how `PaletteMode.threadPlace` lists
nested folders.

## Known limits (accepted unless the owner says otherwise)

- Capture needs Singularity running. A thread written on the phone appears when the app next
  reads the folder (the sync service's delay applies).
- "Where I left off" in phase 1 is facts, not meaning: it says which tabs and terminals were
  there, not what the owner was thinking.
- Tab titles and hosts are written into the threads folder, which may sync to other devices and
  services the owner uses (**owner**, 2026-11-30: titles and hosts are fine).
- A thread with a Space but no folder has no live state and no leave notes (a Space is too wide).
- A folder shared by several threads gives each of them the same facts.
- Time spent in a little or private window doesn't count as being in a thread.

## Decided by the owner (2026-11-30)

The open questions of the first draft, answered:

1. **Hotkey:** ⌃⌥Space by default, changeable in Settings.
2. **Opening there:** the overview on the first launch of the day only.
3. **Changing the folder:** the app offers once to move existing threads (Move / Leave).
4. **Stale numbers:** 3 days mine, 5 waiting on someone, 1 agent stopped, 2 captured; constants.
5. **Leave notes:** may write tab titles and web hosts (not full addresses).
6. **Capture while Singularity isn't running:** accepted as a limit; no login item.
7. **Closing:** the file moves into `Closed/`.
8. **Phase 2 without a card:** as proposed, including `waiting on someone`; the place only as a
   suggestion the owner accepts.

## As built (phase 1, 2026-11-30)

Plan: `docs/superpowers/plans/2026-11-30-threads-phase1.md`. Where this differs from the design above,
this section is right.

- **Core** (`SingularityCore/Threads/`): `ThreadFile` (`ThreadKey`, `ThreadFields`, `ThreadPatch`,
  `apply`), `ThreadFolder` (+ `ThreadIdentity`), `ThreadPointer` (`PointerResult`), `ThreadRules`
  (`ThreadSummary`, `ThreadFacts`, `ThreadState`, `OverviewSection`, sections, rail count, holder at a
  leave), `CaptureRules` (`CapturePlace`), `LeaveRules` (`LeaveMachine`, `LeaveFacts`, and
  `LaunchRule`), `HotKeyPolicy`. There is no `ThreadFiles.saveDecision` and no `HotKeyChord`: the
  writer's date-and-size check does the first's job, and `KeyChord.hotKey` / `carbonModifiers` the
  second's.
- **App** (`Singularity/Threads/`): `ThreadCenter`, `ThreadWriter`, `CaptureHotKey`, `CapturePanel`,
  `OverviewModel`, `OverviewView`, `OverviewDetail`, `OverviewButton`; `App/AppState+Threads.swift`.
  The leave machine, its timer and the idle check live in `AppState` (not `ThreadCenter`); the last
  tab per thread lives in `OverviewModel`.
- **Sections:** No place is decided before Mine / With agents / Waiting (listed seventh above, but
  "the first that takes it" would leave it always empty), so a thread with no place that waits on
  someone shows under No place. "Needs you" is ordered by last move, oldest first (the facts carry no
  entry ages), and is drawn first, then "Not in a thread", then the rest.
- **A file under `Closed/` counts as closed** even without `status: closed` (a file the phone moved
  there is what the owner meant). A file over 1 MB is listed by name ("too large to read"), never
  written; X does nothing on it.
- **`lastLaunch`** (the launch rule's date) is an optional field of `state.json` (`AppStateFile`), not
  of a window record. `showsOverview` is in each window's record (`BrowserWindowState`), with no live
  field to swap. One `OverviewModel` serves every window: two windows showing the overview share the
  selection and the filter.
- **Unsaved notes:** before a write the app flushes the open note editors of that file
  (`NoteRegistry.flushNotes(showing:)`) instead of waiting while one is dirty (the dirty flag lives in
  the page). A write may land while the owner types; the editor then shows Keep Mine / Load.
- **Snooze is not a move:** `ThreadCenter.apply(_:to:stampsMoved:)`; S passes `false`.
- **Folder creation:** only the default folder (`<root>/threads`) is made at a capture, and only its
  last path component; a folder the owner chose that is missing sends captures to
  `threads-pending/`. Move (folder change) makes the new folder.
- **The folder change** retires the old center before the question (captures go to pending, writes are
  refused, close/reopen say the folder is being changed), counts links but doesn't move them (Settings
  says so), retargets open note tabs to the new path, and refuses one folder being the other's
  `Closed/` and a relative path.
- **Settings:** the shortcut is a text field in the `press_key` spelling ("Control+Option+Space"), not
  a recorder: while the chord is registered Carbon takes it before any window sees it. Both rows have
  a "Use Default" button; the missing-folder banner in the overview has "Choose Folder…".
- **Only the owner leaves the overview:** the rail, ⌘1…9, ⌘T, ⌘W, Go, palette choices, Show Tab, ⌃⇥.
  A tab selected by an extension or a program keeps it. "Show" in "Not in a thread" takes the keyboard,
  as the home's Show does.
- **Capture panel:** every ⌘-key but A, C, X, V, Z and ⇧Z is swallowed (also in
  `performKeyEquivalent`, which AppKit asks before the menu); ⌘Q while typing does nothing (Esc
  first). Fixed size 560×112, a quarter down the screen with the pointer.
- **The capture panel closes when it loses the keyboard** (a click into another app or window), as
  Esc does: the line is kept as a 10-minute draft and the keyboard isn't handed back
  (`CapturePanelController.panelResignedKey`, from `NSWindow.didResignKeyNotification`); not while a
  saved line's pending note is showing.
- **A `Closed/` that leads outside the threads folder** (a link elsewhere) is refused
  (`ThreadFolder.closedFolder(in:)`): close changes nothing and says so, and a folder move leaves such
  files in the old folder and reports them as not moved.
- **A patch keeps the file's extended attributes** (Finder tags, other apps' xattrs): they are copied
  onto the temp file before the rename (`ThreadWriter.copyExtendedAttributes`). Hard links, the inode
  and the creation date are still not kept.
- **Leave notes:** dwell 3 min summed over visits, 2 min away, at most one per 10 min per thread, idle
  after 15 min (CoreGraphics' session-wide count, checked only while Singularity is active), a
  synchronous write at quit. A terminal with no board row is written "unknown under a minute ago".

### Known limits

- **iCloud placeholders** (`.icloud`) are skipped, not listed as "not on this Mac yet" and not
  downloaded; a folder move doesn't count or move them.
- **⌃⌥Space may already be macOS's** "Select next source in Input menu" when several input sources are
  on; then it never fires and Carbon reports nothing. A non-exclusive claim by another app isn't
  detectable either (both get the press); only an exclusive one shows as a problem.
- **Idle minutes count as dwell** until the idle check (15 min) fires.
- **Derived ids change on an outside rename** of a file with no `id`: the overview loses its selection
  for it, nothing else.
- A write that was already under way when the folder change began may still land in the old folder
  (never overwriting); a P or Go stamp refused during the change is silent; typing in a note between
  its flush and the move (milliseconds) is lost.
- The empty overview's hint and the detail pane are a first look, not the visual pass with the owner.
- Plugins aren't told when the overview opens or closes.

### Not tried by hand

In the running app: the real hotkey from another app; the panel over a full-screen app and not
bringing Singularity forward; the keyboard going back to the other app; real ⌘W and ⌘Q in the panel;
an input method composing in it; key routing in the overview (`onKeyPress`, Esc, Space, Return) and
⌘Z through the window's undo manager; the ⌃⌘⌫ strip on screen; the overview and the launch rule with a
hidden sidebar (its window buttons); the real Move / Leave alert and Open panel; Show in Finder; a
phone edit and an iCloud Drive folder while the app runs; the visual pass with the owner. Seen: the
overview in off-screen test pictures (light; the dark one written, not looked at).
