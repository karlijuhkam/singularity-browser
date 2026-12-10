# Sidebar and topics polish: design

Date: 2026-12-10. Owner's request, in Estonian, after 0.27.1, with six problems. The owner
confirmed each one as described below. "Owner's call" marks what the owner decided. "Builder's
call" marks what the builder proposed and the owner hasn't specifically confirmed.

## Why

The owner uses Singularity every day for gwb work: topics in the gwb Space, with goworkabit-web
as the main project. Six things get in the way:

1. A topic can't be started from a tab or terminal that's already open. First the owner has to
   make a folder, move the tab into it, and then use "Make Topic" on the folder.
2. Folders can't be dragged: not into each other, and not up or down in the list.
3. The topic agent doesn't know how to work with gwb things. That knowledge already exists in the
   gwb account's Claude Code memory and in the repository's own `CLAUDE.md`, but the topic agent
   loads neither.
4. A topic's tabs can't be closed. They're hidden from the classic tab list, and the topic strip's
   pills have no close.
5. Nothing can be sent to the topic agent while it is answering: the Send button becomes Stop.
   There's no queue and no "send now".
6. Folders are a separate "Folders" section between Pinned and Tabs. The owner wants a folder to
   be able to sit in either Pinned or Tabs, like a tab.

Success: the owner starts a topic from what is already on screen, arranges the sidebar by
dragging, gets a topic agent that knows gwb's ways, closes topic tabs, and talks to the agent
while it works.

## Non-goals and anti-goals

- No new rights for the topic agent. It still writes no files and reaches nothing new except
  reading its project's memory (item 3). Owner's call: option A, read-only. Letting the agent
  write memory (option B) and a per-Space instructions field (option C) were set aside.
- Nothing in the existing topic rules (CLAUDE.md "topic agent", "topic view") loosens. In
  particular, topics never nest, and a topic's folder and tabs stay out of the classic tab list.
- No change to how the Assistant (`provider-claude.ts`) loads settings.
- Anti-goal: project settings from a repository must not widen what the topic agent may do
  without a card (see item 3, the spike).

## 1. Make Topic from a tab or terminal

- In the classic sidebar, the right-click menu of a tab row (web, terminal, artifact or note) gets
  **"Make Topic"**. It's shown only when the Space has Topics on, the tab is not a favorite, and
  the tab is not inside a topic's folder. It is also not shown when the tab's folder or any folder
  above it is a topic's (`folderNestsWithTopic`).
- What it does, in one step:
  1. It makes a folder named after the tab's title. The name is cleaned like a topic line
     (`CaptureRules.clean`) and cut to 60 characters. For an empty title it uses "Topic".
  2. It puts the folder where the tab was: in the same section (Pinned or Tabs, see item 6),
     inside the same parent folder if the tab had one, at the tab's position.
  3. It moves the tab into the folder.
  4. It makes the folder a topic (`makeTopic(fromFolder:)`).
  5. It shows the topic in the classic topic view with that tab on the stage.
- **A tab in a split** (builder's call): the menu item is on the split's row, and the whole split
  goes into the folder.
- **Project** (builder's call): when the tab is a terminal whose own project (`BrowserTab.projectID`)
  differs from the one the new folder would use (the parent folder's, as today), the new folder gets
  the terminal's project, so the agent works where the terminal does. Otherwise the folder gets none
  of its own. Item 3's rule decides when no folder above it has one either.
- The topic's title is the folder's name. It is not "New chat HH:mm", so the agent can't rename
  it (the existing rule). The owner renames it as they would any topic.
- A failure leaves nothing behind. If the topic file can't be written, the folder is removed and
  the tab is put back where it was.

## 2 and 6. Folders: no separate section, dragged like tabs

- **No "Folders" section.** A top-level folder lives in **Pinned** or **Tabs**. Folders and tabs
  share one order within a section, so a folder can sit between two tabs.
- **Storing it** is the builder's call, with these limits:
  - Old `space.json` files must still decode.
  - Old builds that read a new file must not crash. Losing the new order in an old build is
    acceptable.
- **Moving existing data** (builder's call): existing top-level folders go to the **end of
  Pinned**, in their current order. That is the closest to where they are drawn today (Pinned's
  tabs, then folders). The owner can drag them to Tabs.
- **Tabs inside a folder** follow the folder. A folder's place decides where its tabs are drawn,
  as `folderID` already does ("shown inside that folder regardless of `isPinned`"). Moving a
  folder between Pinned and Tabs doesn't rewrite its tabs' `isPinned`.
- **Dragging a folder** (its header row):
  - Dropped between rows of Pinned or Tabs, it becomes a top-level folder of that section at that
    position. This includes moving it within the same section.
  - Dropped on another folder's header, it goes inside that folder, at the end.
  - It is refused, with no change, when dropped into itself or into a folder inside it, or when
    it would nest with a topic's folder. The `Space.moveFolder` and `folderNestsWithTopic` checks
    apply.
  - Dropped between rows inside a folder, it goes inside that folder at that position (folders
    first, then tabs, as today).
- The drag uses the same machinery as tabs (`TabDrop`, `onInsert`, `ListDragOperations`, a new
  payload case for a folder). The rules in CLAUDE.md "the tab list" still hold: no `onMove`, and
  no `.onTapGesture` on a List row.
- The folder menu's "Move to" keeps "Top Level" and other folders, and gets "Pinned" and "Tabs"
  for the top level.
- Topics' folders are still not listed in the classic list. Dragging never shows or reaches them.
- A hidden folder keeps its place (builder's call). When a topic is closed and its folder comes
  back into the classic list, it reappears where it last sat: same section, same place among its
  neighbours, or at the end of the section when those are gone.

## 3. The topic agent knows its project (option A, read-only)

Today the topic agent's `claude` uses `settingSources: ["user"]`, with these effects:

- It loads the account's `CLAUDE.md` and skills, but not the project's `CLAUDE.md`, the project's
  `.claude/skills`, or the account's per-project memory.
- Its read roots leave out `<account>/projects/`.

The account's per-project memory is `<account>/projects/<path slug>/memory/`. For gwb that is
`~/.claude-gwb/projects/-Users-karlijuhkam-Developer-goworkabit-web/memory/`, which holds 63 files.

Wanted: when a topic's agent works in a project, it knows what Claude Code in a terminal in that
project knows.

- **Where it starts.** The rule today: the topic folder's project, else an empty
  `<plugin data>/topics/<id>/work`. The new rule: the topic folder's project (its own or the
  nearest enclosing folder's), **else the Space's first project**, else the empty work folder as
  before. Owner's call: a topic with no project, like "SUP-654", uses gwb's first project,
  goworkabit-web. Builder's call: the same fallback applies to the topic's terminals:
  `topic_start_terminal` and New Terminal inside the topic. It does not apply to classic folders, so
  `effectiveProject` stays as it is and the fallback is a topic-only rule. A consequence the owner
  accepted with this: such a topic's agent can read the whole project without a card, as a topic
  on a project folder already can.
- **What it loads, when it starts in a project** (not the empty work folder):
  - the project's `CLAUDE.md`, and its `.claude/CLAUDE.md` if present;
  - the project's skills (`.claude/skills`, `.claude/commands`, `.claude/agents`);
  - the account's memory for that project, as Claude Code loads it for a session in that folder:
    its `MEMORY.md` index in context, the memory files readable on demand.
  - Not loaded (builder's call): `CLAUDE.md` files in folders above the project, such as
    `~/Developer/CLAUDE.md`, and `@`-imports of files outside the read roots. If Claude Code loads
    them by itself, a read outside the read roots still goes through `canUseTool` as today.
- **Read roots** gain `<account>/projects/<slug of the cwd>/memory/`. Only that folder, read-only,
  and only for the cwd's own slug. The rest of `<account>/projects/` (other projects'
  transcripts) stays closed. The slug is computed by the app the way Claude Code computes it (the
  path with `/` and `.` turned into `-`; verify against the folders on disk). It is resolved like
  every other read root (`TopicReadRoots`, R-36…R-42).
- **The spike comes first.** Using `settingSources: ["user", "project"]` would also load the
  project's `.claude/settings.json`. That file may hold `permissions.allow` rules, hooks, MCP
  servers, `env` and other settings.
  - The spike must show that none of these widens the agent. Specifically:
    - **Allow rules:** do they let a Read, Grep or Glob outside the read roots skip `canUseTool`?
    - **MCP servers:** does a project MCP server get past `allowedMcpServers`?
    - **Hooks:** does a hook run despite `disableAllHooks`?
    - **Env and other settings:** does any of them change how tools behave?
  - It must also show:
    - whether the per-project auto memory loads under `settingSources` at all;
    - whether it needs `"project"` or something else.
  - If project settings could widen anything, don't use `"project"`. Load the same content another
    way, for example by having the plugin read `CLAUDE.md` and `MEMORY.md` through the app and
    append them to the system prompt, with skills from the project folder passed explicitly if the
    SDK allows it.
  - If the per-project memory already loads under `settingSources: ["user"]`, only the new read
    root is needed. Go ahead without stopping.
  - The spike's findings and the way chosen go into this spec's "As built". Stop and ask the owner
    if every way would widen the agent.
  - **The fallback route** needs a new `singularity.topic.*` call that returns file text to the
    plugin. Owner's call (2026-12-10): allowed, as a narrow widening of `topics`. It returns only the
    topic's project's `CLAUDE.md` (and `.claude/CLAUDE.md`) and the files of the account's memory
    folder for that project, for an open topic in a Space with Topics on. The app resolves and
    contains every path, as for read roots. The text is not logged. The plugin's sandbox can't read the project or the
    account folder, and today no plugin API returns file contents (`resolvePath` answers only
    `{ inside }`, R-41).
- **Untrusted?** The project's `CLAUDE.md` and memory are the owner's own instructions, like the
  account's `CLAUDE.md` that already loads. They are not treated as untrusted content.
- An agent started before the change gets the new context when its next run starts. A resumed
  session reloads settings.

## 4. Closing a topic's tabs

- Each pill on the topic strip shows a **✕** while the pointer is over it, and has a right-click
  menu with **Close** (and "Keep" for a one-off, as now). Both close the tab the normal way
  (`closeTab`: terminals ask as usual; the app has no tab undo).
- **⌘W** with a topic tab on the stage closes that tab. The builder checks what it does today and
  makes it so.
- Closing the tab on the stage puts the next pill on the stage. Builder's call: the next to the
  right, else the left. Closing the last tab leaves the topic open with an empty stage, which is
  already supported ("a topic with no tab yet").
- An agent's `close` is unchanged.

## 5. Queue and "Send now" in the topic chat

- While the agent is answering, the chat box stays usable.
  - **Return** puts the message in a queue. It shows in the stream under the current turn as a
    dimmed bubble marked "Queued", with a ✕ to take it back.
  - When the turn ends, everything queued is sent as one message, in order, joined by blank lines.
    Builder's call: at the end of the turn, not fed in between tool calls as Claude Code's own UI
    does. That would need input streamed into the running query, a different design. "Send now"
    covers the urgent case.
- **"Send now"** (a button beside Stop while answering): stops the current turn (the existing
  Stop), then sends the draft together with anything queued as one message.
- **Stop keeps the queue** (builder's call): nothing is sent by itself after Stop. The next message (or "Send now") goes together with the queue.
- The queue is in memory only. New Chat clears it, and so does the topic's program ending.
- **During a quiet turn**: the existing rule (a message interrupts the quiet turn and is sent when
  it ends, after at most 5 s) still holds. Builder's call: the message shows as an ordinary sent
  message, not a "Queued" bubble, because the owner's turn starts as soon as the quiet turn is
  stopped.
- **While a card waits** (connector or file read): the queue still fills. It is sent once the turn
  ends. "Send now" stops the turn, which denies the card. That is the same as Stop today.

## Approaches considered

- **Memory:**
  - **A**, chosen: read the project's existing memory and `CLAUDE.md`, read-only.
  - **B**: let the agent write memory too. Set aside for now because it needs a write right.
  - **C**: a per-Space instructions field. Set aside because it doesn't reuse the memory the owner
    already grows in gwb.
- **Folders:**
  - Chosen: folders live inside Pinned or Tabs, with a shared order.
  - Considered: a folder takes its tabs' pinned state. Rejected because a folder can be empty, and
    a mixed folder would have no answer.
- **Queue:**
  - Chosen: queue plus "Send now", the way Claude Code's terminal UI works.
  - Considered: only "send interrupts". Rejected because it throws away the running turn every
    time.

## Left to the builder

- How folder placement and order are stored, and what an old build does with it (see item 6's
  limits).
- How the queued bubble looks, and where exactly "Send now" sits.
- Splitting this into tasks. The memory spike should go first, because its answer may change item
  3's build.
- Tests: like the existing suites (Core rules in `SingularityCoreTests`, app behaviour in
  `SingularityAppTests`, the plugin in `Tests/plugins/topic-agent*.test.ts` with the fake Claude
  program). Never start a real `claude` in a test. The spike runs by hand with the owner's gwb
  account, as the plan 2 spike did.

## Not tried by hand (to list after the build)

- Dragging folders in the real app.
- Make Topic from a real terminal running Claude Code.
- A topic agent answering a gwb question from memory.
- Queue and Send now with a real `claude`.

## As built

This section overrides the design above where they differ. The plan is
`docs/superpowers/plans/2026-12-10-sidebar-topics-polish.md`; the spike's result is
`docs/superpowers/specs/2026-12-10-sidebar-topics-polish-spike-result.md`.

### Folders (items 2 and 6)

- **Storage.** `Folder.place` (`FolderPlace`: a section, `pinned` or `open`, and `after`, the tab or
  folder it follows) in `space.json`. A nil `place` draws at the end of Pinned. There is no decode
  migration and no file is rewritten. An older build ignores the key and draws the folder with the
  tabs, in `folders` order. An unreadable `place` reads as nil instead of failing the whole file.
- **Folders migrate to the end of Pinned**, not the top (owner's ruling; the spec's own reason, "closest
  to where they are drawn today", points there). The cost is that the owner drags them.
- **One order.** `SidebarEntry` (`.item`, `.folder`) merges a section's rows and top-level folders.
  `tabsInSidebarOrder` follows the drawn order, so a split's tabs now sit together at its row in ⌃Tab,
  a closed tab's neighbour, the topic strip and `list_tabs` (they were apart before).
- **Moves name drawn rows.** `moveTab`, `moveSplit` and `moveFolder(_:to:atRow:hiding:)` count drawn
  entries, with the topics' folders hidden in classic. Dropping a row on its own gap moves nothing.
- **Folders in the sidebar.** The header's `SidebarDragHandle` takes the click and the drag. Folders move
  by drop (Pinned, Tabs, between rows, into another folder: before a child folder, or last) and by the
  menu (Move Folder to: "Top Level" Pinned / Tabs, then folders). A topic's folder, or a folder
  inside one, never moves, and no folder moves into a topic's folder or a folder inside one. A folder
  that holds a topic's may move and be moved into: the topic goes along and still nests in no topic
  (`TopicRules.folderMoveAllowed`). This holds with Topics off too, where a topic's folder is drawn as
  an ordinary one: it keeps its place, and its menu's Pinned and Tabs are disabled (`mayMoveFolder`).
- **Pin and Move to Folder.** Pin lands at the end of Pinned, after its folders. Remove from Folder
  and "Top Level" land at the end of Tabs. The brief was silent; a pinned tab may sit below folders and
  the owner can drag it.

### Make Topic from a tab (item 1)

- On a tab's context menu (also a split's chip, which moves the whole split) after Remove from Folder.
  The folder is named from the title as the owner sees it, so an untitled terminal is "Terminal".
- It goes at the tab's row when the row order supports it. **Inside a folder it lands last among that
  folder's child folders**, because folders draw before tabs there (accepted, cosmetic).
- A split's project comes from the right-clicked tab. When the topic can't be made, the Space is put
  back as it was.

### Closing a topic's tabs (item 4)

- A pill's ✕ shows on hover, and its context menu has Close and, for a one-off, Keep. The stage moves
  to the pill at the right, else the left (`TopicRules.stageAfterClosing`). The agent's own close
  keeps the old rule. There is no tab undo in the app, so the spec's "undo works as for any tab" had
  nothing to build.

### The topic agent's project (item 3)

- **The spike's answers** (the result file has every run): project settings widen the agent. Allow
  rules and `additionalDirectories` skip `canUseTool`; the project's `env` reaches the door and every
  program, and nothing removes it. `permissionMode`, MCP, hooks and local settings held. Memory
  `MEMORY.md` loads under `["user"]` alone, keyed by the git root's path (a linked worktree uses its
  main checkout). A session resumes across folders. Skills through a `plugins` entry bring
  `allowed-tools`, which widens reads.
- **The ruling, route F:** no project settings. The plugin keeps `settingSources: ["user"]`. The
  project's `CLAUDE.md` comes through the new `singularity.topic.projectFiles`, and only the
  instructions are appended to the system prompt, each wrapped as untrusted text. Memory: `MEMORY.md`
  loads by itself, and the other memory files are read on demand through a new read root,
  `<account>/projects/<key>/memory`. Nothing is appended for them.
- **Known limits (tell the owner).** Project skills are left out. A linked `.claude` folder is left out
  (for example goworkabit-web's), so its `.claude/CLAUDE.md` is missing; the root `CLAUDE.md` loads.
- **Where a topic starts.** The folder's project, else the Space's first project, else the work folder.
  **Topics that had no folder project now resume in the Space's first project**, not their work
  folder. A terminal started inside a topic without a project goes to that project without asking.
- **The spike's side effects.** It left 11 empty `memory/` folders under `~/.claude-gwb/projects` (listed
  in the result file) and no change to any setting or repository.

### Queue and Send now (item 5)

- Messages sent while the agent answers are queued (shown as "Queued" bubbles with a ✕) and go as one
  message when the turn ends. **Stop keeps the queue**, also through its 5 s fallback, and the next send
  carries it. A start the app refused keeps it too. Only New Chat, an idle stop, an error that ends the
  program and making room clear it. (Owner's ruling: cost, a stale queue after a crash-stop, which the
  owner can clear with ✕.)
- **Send now** stops the turn and sends the queue and the draft as one message. Until it goes, it shows
  as a "Sending…" bubble. A Stop in between puts the text back first in the queue.
- A queue that survives a quiet turn's error or a failed resume is re-sent with its message.
- The plugin is at version 0.4.0, so an installed copy is offered the update
  (`BundledPlugins.updateOffer` compares the version).

### Deviations from the spec and plan

- Folders to the end of Pinned, not the top (above).
- No decode migration (above).
- The topic agent loads no project settings and no project skills; it appends only the project's
  `CLAUDE.md` (route F; see the spike result).
- Memory is not appended. Claude Code loads `MEMORY.md` and the rest is read on demand.
- Project text is wrapped as untrusted and `<` `>` become `‹` `›`, so code samples in a `CLAUDE.md` show
  those marks.
- `tabsInSidebarOrder` now calls `sidebarItems` (through `itemsInDrawnOrder`); the plan forbade only a
  cycle, and there is none.
- Stop keeps the queue (the plan said Stop clears it).

### Parked minors

- Folders: a hidden folder move returns true; a no-op drop may shuffle tab slots; `deleteFolder` on a
  folder with no place gives its children fixed anchors; a rare cross-section split dissolve sends a
  folder to the section's end.
- Topics: worktree detection is by path shape, not `commondir` (it fails closed); the `.git` symlink is
  not followed; the memory read root has a stat/open race (documented); main-actor disk reads in
  `resolvePath`; the app sends up to 512 KB of memory text that the plugin drops.
- Queue: a Send now text can be dropped on a failed resume though the queue is kept; a restored joined
  entry plus a later draft can exceed the length limit; the quiet-turn page test is vacuous.
- Pills grow on hover, and the ✕ is hover-only.

### Not tried by hand

- Dragging folders in the real app (a real header drag and click, not the tests' drop calls).
- Make Topic from a real terminal running Claude Code, and the menu item in the running app (the
  SwiftUI context menu inherits the row's environment).
- The pill's ✕ and Keep on hover, and its Close menu.
- A real `claude` honouring the appended system prompt.
- A topic agent answering a gwb question from memory: the gwb topic actually seeing its `CLAUDE.md`
  and memory.
- Queue and Send now with a real `claude`: the queued and "Sending…" bubbles and Send now in the running
  app.
