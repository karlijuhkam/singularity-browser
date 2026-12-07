# Topic workspace: design

Date: 2026-12-07. Status: **approved by the owner 2026-12-07** (design, scope changes and the writer's calls).
Lines marked **owner** are the owner's decisions of 2026-12-07; everything else is the writer's
proposal and open to change. Read with: overview and threads (2026-11-30), Assistant parts 1–3
(2026-11-13/14), Space home (2026-11-17), agent inbox (2026-11-11); their "As built" sections first.
Mockups from the brainstorm: `~/Developer/fookus-brainstorm/.superpowers/brainstorm/*/content/`
(`teema-hybriid.html`, `teema-hybriid-v2.html` option A, `kontroll-chat.html` option A).

This is **part 1 of 3**. Part 2 is the Space control chat with watching and heads-ups; part 3 is the
control chat above all Spaces. Each gets its own design. Part 1 must not block them (see "Later parts").

## Why

Agents made the owner's work faster and also wider: in the gwb Space there were 19 terminals and
29 tabs at once, each an open loop. The state of each loop lives in the owner's head and in ~6
places (Jira, Bitbucket, Slack, terminals, tabs, notes). After a weekend it is gone, and Monday
feels like "a massive amount of work thrown on at once". More tools that each show one slice made
it worse (Hermes dashboards, workboard, work-tracker, the Singularity gwb Space itself).

- **owner:** a browser where every **topic** (a ticket, a ticket + PR, a PR alone, a Slack thread)
  has its own workspace you **enter**, like a focus mode. Inside, the **chat comes first**; pages
  and terminals live **inside the chat**, not as ordinary tabs.
- **owner:** the whole experience must feel like **magic**: when I open a topic, **everything I
  need is already open and ready**; moving between topics and Spaces is **smooth**.

Threads (2026-11-30) answered "where is each loop". A thread *points at* the work. A topic *is the
place where the work happens*: it owns its pages and terminals and has its own agent. Threads phase
1 was built but hardly used (the threads folder holds one closed test file); the topic grows out of
the thread rather than replacing it.

## What it is

### Topic
- A topic **is a thread** (one Markdown file, same format and folder) **plus a sidebar folder** in its
  Space, which already holds its tabs (the pointer `space-id` / `folder-id` exists). One data model:
  the topic view and classic mode show the same tabs.
- New frontmatter keys, all optional, unknown keys kept byte for byte as today:
  - `topic: true`: the thread has a workspace (a plain thread stays a plain thread).
  - `stage`: the tab id the topic opens with on the stage (written by the topic agent on leave).
  - `sources`: one line per outside thing the topic is about (Jira key, PR URL, Slack thread URL,
    worktree path). Used by the agent to assemble and refresh; shown nowhere as a form.
- A topic belongs to exactly one Space. Its agent runs under that Space's Claude account (below).

### Topic view (a per-window mode, like the overview; not a tab type)
```
┌ GWB › PLAT-451 · Backlog-pilot v2                         ootab: sind ┐
│ [▣ PLAT-451] [▣ PR 3004 ②] [● claude · plat-451] [💬 #gwb-dev] ┆ [spec]┆ │  ← strip
├───────────────────────────────┬───────────────────────────────────────┤
│ stream (the topic's chat)     │ stage (one live page or terminal)     │
│  agent: Allan left 2 comments │   bitbucket.org · PR 3004             │
│  [card: PR 3004 · snapshot]   │   …                                   │
│  me: reply to the first one   │                                       │
│  [card: claude ● working]     │                                       │
│ [ Write to PLAT-451…        ] │                               [✕]     │
└───────────────────────────────┴───────────────────────────────────────┘
```
- **owner:** layout is the **hybrid**: by default the stream fills the width; opening a card (by the
  owner, or by the agent: "I put the diff on the stage") opens the **stage** on the right and the
  stream narrows to the left. Closing the stage returns to the pure stream.
- **owner:** a **strip at the top**, under the topic's name, lists every item of the topic as a small
  pill, so nothing is lost when the stream scrolls. A pill opens its item on the stage.
  - Page pill: title. Terminal pill: a state dot from `TerminalBoard` (working / needs you / done).
  - A badge counts new things since the owner last looked (e.g. 2 new PR comments), when the agent
    knows them.
  - A **dashed** pill is a **one-off page**: opened in passing, dropped when the owner leaves the
    topic unless kept (one click). Proposal: if the owner comes back to the same one-off page or
    starts talking about it, the agent offers to keep it.
- **Cards in the stream**: a page card shows a snapshot (`WKWebView.takeSnapshot`, refreshed when the
  page changes and the card is on screen) and its title/host; a terminal card shows its last rows
  and state. A live web or terminal view can be in only one place (`HostedView`), so the live view is
  always on the stage and cards are pictures of it. Clicking a card puts it on the stage.
- Header: title, holder / waiting-on from the thread file.

### Classic mode
- **owner:** the current tab-sidebar browser stays, as **classic mode**.
- Proposal: a per-window switch (like the overview), so one window can be in topics and another
  classic. In classic, a topic is just its folder with its tabs. Tabs that belong to no topic stay
  in classic only (e.g. the Music Space). Anything added in one mode shows in the other.

### Topic sidebar (topic mode)
- Proposal: the Space rail stays; the sidebar lists the Space's topics instead of tabs, grouped by
  who holds them (**waiting on you / waiting on others / agent working**), each group collapsible,
  "waiting on you" open by default; the whole sidebar hides with the existing key. This is the
  list the part 2 control chat will sit beside (owner chose option A, collapsible).

### Topic agent
- One conversation per topic, persisted across quits (like the Assistant's single conversation
  today, one per topic instead).
- **owner:** inside its own topic the agent acts **freely** in the topic's terminals, **without a
  card**:
  - it may start a terminal in the topic with **any command line**, in the topic's worktree or
    project folder;
  - it may send text and Return, and also **Esc and Ctrl-C** (`TerminalSendRules` gets a topic-agent
    variant that allows these two keys; everything else it refuses stays refused);
  - it **never answers a permission prompt** of a program in the terminal (e.g. Claude Code asking to
    edit a file or run a command). Those still go to the owner through the inbox, and sends stay
    refused while one waits, as in part 3. Reason: untrusted text (a Slack message, a PR comment)
    must not be able to grant itself permission through the topic agent.
  - It cannot see or touch terminals of other topics, of classic, or of other Spaces.
- Proposal: browser actions (open, navigate, click, type…) stay under the Space's agent policy
  (`ask` / `allowAll`) as today; opening and closing pages *in its own topic* does not ask.

### What the topic agent may load
- **owner:** unlike the Assistant (which starts `claude` with no tools, no settings and only
  Singularity's door), the topic agent gets:
  - **the Space account's MCP connectors that the owner picked for the Space** (a list in Edit
    Space; gwb: Atlassian, Slack, GoWorkaBit Tooling Assistant), plus Singularity's door. Nothing
    else from the account's MCP list;
  - **read-only file tools** (Read, Grep, Glob) to understand the repo and worktree;
  - **no Bash**: shell work happens in the topic's terminals, where the owner can see it;
  - **the account's CLAUDE.md and skills** (gwb rules live there); **no hooks**.
- Everything from connectors, pages and terminals stays untrusted text; the system prompt says so.
- It writes the topic's state (next, holder, waiting-on, where I left off, `stage`) itself: this is
  threads phase 2's `update_thread`, without a card, logged, for its own topic only.
- Runs under the Space's Claude account (new Space setting, below), with that account's MCP
  connectors (gwb: Atlassian, Slack, GoWorkaBit Tooling/Bitbucket), so it can read the ticket, PR
  and Slack thread it is about.

### Making a topic
- From the topic sidebar or the palette: one line ("PLAT-460", a PR URL, a Slack link, or words).
  The topic exists immediately (file + folder) and the agent **assembles** it: finds the ticket, the
  PR(s), the Slack thread, the worktree; opens them as items; starts a terminal if there is work to
  do in code; writes `sources`, `next` and the first stage item.
- From classic: "Make topic" on a folder or on an existing thread.
- (Part 2: the control agent proposes new topics from Jira/Slack/Bitbucket; the owner accepts.)

### Ready on open (the first half of the magic)
1. **Leaving** a topic: the agent writes "where I left off", `next`, and picks `stage` (what the owner
   will need first on return). One-off pages are dropped.
2. **Kept warm**: the topic's web views stay alive as today (`WebViewRegistry`); its terminals run in
   herdr-core (`hc run`), so they survive an app restart and are re-attached, not restarted.
3. **Entering**: the view appears at once from local state: strip, stream at its last position, the
   `stage` item open, the draft text kept. Nothing waits on the agent or the network.
4. **Then refresh**, in the background: the agent checks its `sources` (new PR comments, CI, ticket
   status, Slack replies) and posts one short line at the top of the stream if something changed,
   with badges on the pills. If nothing changed, it says nothing.

### Smooth movement (the second half)
- Switching topics or Spaces is instant (target: the new topic is drawn within one frame budget of
  ~100 ms, no blank or reload flash), keeps each topic's stage item, stream scroll position and
  draft, and has keys: a quick switcher in the palette, back/forward between recently visited topics,
  and up/down in the topic sidebar.
- Entering and leaving a topic, and opening/closing the stage, are short animations, not jumps.

### Closing a topic
- One key (as threads): the file moves to `Closed/`, the folder's tabs close, terminals end after a
  confirmation if a process is still running. Proposal: when the agent sees the PR merged or the
  ticket done, it offers closing in the stream.

## Per-Space Claude account
- New Space setting: the Claude config folder (`CLAUDE_CONFIG_DIR`) its agents run under
  (gwb → `~/.claude-gwb`, others → default). Today only the Assistant has one, global setting, and
  `claude-gwb` exists only as a shell alias. Terminals the topic agent starts get the same variable.
- Part 3 depends on this boundary: the all-Spaces control will only receive short summaries from
  each Space's control agent, never content.

## Goals, non-goals, anti-goals

Goals:
- Entering a topic shows everything needed, at once, with the next step on the stage.
- Switching topics/Spaces feels instant and keeps each topic's place.
- Making a topic is one line; the agent assembles the rest.
- Classic mode is fully kept; nothing a classic user relies on changes.
- After a weekend, each topic tells what changed and what is next, in one line.

Non-goals (this part): the Space control chat, watching sources between visits, heads-ups and urgent
interruptions (part 2); the all-Spaces control (part 3); topics shared between Spaces; sub-topics;
phones; other agent providers.

Anti-goals (a failure even if it works):
- **Waiting on entry**: a spinner, an empty stage, or the agent "getting ready" when the owner enters.
- **Busywork**: any form, field or triage the owner must fill before a topic works.
- **The new pile**: topics multiplying like tabs did. Topics are made on purpose (one line) or offered,
  never created silently; the agent offers closing when a topic is done.
- **Leaking**: a topic's agent seeing or touching another topic, classic tabs, or another Space;
  gwb content reaching another account.
- **Losing classic**: topic mode changing how classic looks or behaves.
- **Clobbering files** the phone, Obsidian or another agent wrote (threads' rule holds).

## Constraints and scope changes this needs

From `CLAUDE.md` and the specs (the owner's decision is needed on each):
- **A new per-window mode** (topic view), not a tab type, like the overview.
- **Chat UI**: "no built-in AI or chat UI; AI lives in plugins". Proposal: keep it — the stream is a
  plugin page (the Assistant grown into the topic agent), the frame, strip and stage are native. Needs
  a new plugin permission to receive card data (snapshots, terminal rows) and to put an item on the
  stage. One page per topic, or one page that swaps conversation without a reload: builder's call,
  bounded by the smooth-movement target.
- **"No agent orchestration"**: lifted for the topic agent, inside its topic only: start terminals,
  send text, Esc and Ctrl-C without a card; never answering a program's permission prompt.
- **The Assistant's locked `claude`**: the topic agent's `claude` loads the Space account's chosen
  connectors, read-only file tools, CLAUDE.md and skills (see "What the topic agent may load").
- **"Every write through the door asks or follows policy"**: lifted for `update_thread` (own topic
  only) and for opening/closing pages in its own topic.
- **"The Assistant does nothing between the owner's messages"**: lifted for leave notes and the
  on-entry refresh, both for the topic being left/entered only.
- **Threads**: new optional frontmatter keys (`topic`, `stage`, `sources`).
- **Space**: new setting for the Claude config folder.
- Everything from pages, terminals and connectors stays untrusted text (`UntrustedContent.wrap`).

## Approaches

- **A. Native topic view in Singularity (chosen, owner).** Frame, strip, stage and switching are
  native Swift on the existing tab, folder, thread, terminal and MCP machinery; the agent and its
  stream come from the Assistant plugin. Real pages and terminals, real logins, one agent door.
  Largest work; changes "everything is a tab".
- B. Plugin-only: the Assistant grows topic chats in plugin tabs; pages shown as screenshots; the
  stage is an ordinary split tab. Less native work, but tabs keep floating next to the chat — close
  to what exists today. Rejected: it keeps the pile.
- Rejected early: a new app from scratch (redoes browser, logins, Spaces, MCP); Hermes Desktop
  (chat-first, but no real browser or logins; the owner said Hermes is not the answer).

## Later parts (must not be blocked)
- Part 2, Space control chat: a chat at the top of the topic sidebar; summary on arrival ("since
  Friday…, start with…"), watching the Space's sources, offering new topics, urgent things may
  interrupt a topic (owner: by urgency), the rest waits in the control chat.
- Part 3, all-Spaces control: above the Space rail (where the overview is), getting only summaries
  from each Space's control agent; drill down Space → topic.

## Writer's calls after the builder check
These settle questions a reviewer raised; each is open to the owner's change.
- **One program per topic agent.** The "one running program per plugin" rule is lifted for the topic
  agent: one `claude` per open topic conversation (idle ones may be stopped and resumed by session
  id), each with its Space's `CLAUDE_CONFIG_DIR`. The door identifies the caller per program
  (`PluginManager.pluginOwning(pid:)` extended to return the topic), which is what keeps an agent to
  its own topic's tabs and terminals.
- **Only a topic-scoped `update_thread`** is built here (the agent writes its own topic's file: next,
  holder, waiting-on, where I left off, `stage`, sources). Threads phase 2 as designed (tidying
  captured lines, other threads, its rate limits) stays a separate later piece.
- **Topic mode is its own per-Space switch** ("Topics", off by default, in Edit Space). It does not
  use the Assistant's Space or Terminals switches. The Assistant keeps its one global account and is
  unchanged; with Topics on for a Space whose account differs from the Assistant's, the Assistant's
  switches for that Space are turned off, so gwb content can't reach the personal account.
- **The inbox hook for other accounts:** Settings → Agents' Install/Update/Remove also covers each
  Space's config folder (e.g. `~/.claude-gwb/settings.json`), same rules as today. This widens "the
  one config file Singularity writes" to one per account folder the owner set.
- **Where topic data goes:** the thread file, as today (the threads folder is the owner's setting).
  `sources` is **not** a frontmatter list (the parser treats lists as unreadable): it is a
  `## Sources` section in the body, one line per source, owned by the app like "Where I left off".
- **Terminals need herdr-core.** Turning Topics on for a Space offers to switch herdr-core terminals
  on (needs `hc`); without it, topic terminals are built-in ones that end on quit, and the topic says
  so instead of promising they are kept.
- **When "leaving" happens.** The view's own state (stage item, scroll, draft) is saved at once on
  every switch. The agent's leave note, `stage` choice and dropping one-off pages follow the threads
  leave rule (`LeaveMachine`: dwell and away), so a quick look elsewhere costs no agent run and loses
  nothing.

## Left to the builder
- How the stream page and the native stage talk (permission names, message shapes) within the
  256 KB message limit; snapshot size and refresh rate.
- One plugin page per topic vs. one swapping page; how topic conversations are stored (one SDK
  session per topic, kept in plugin data).
- The exact keys, animations and the switcher's look (the owner will look at them in the running app).
- How the agent matches a one-line request to sources; what it does when it finds nothing (it still
  makes the topic, with only the line).
- Migration: none needed; existing threads and folders keep working, a topic is opt-in per thread.

## As built (plan 1)

Plan 1 built the topic view (no agent). It overrides the design where they differ:

- **Connectors are stored as server URL patterns, not names** (`Space.topicConnectors`, one pattern per
  line in Edit Space, for example `https://mcp.slack.com/*`). The spike found Claude Code matches
  claude.ai connectors only by URL.
- **`TopicPlace` holds only the stage** (`stageTabID`, `stageOpen`). Draft and scroll live in the
  agent's page (plan 2), so plan 1 does not keep them.
- **Entering a topic does not stamp `moved`.** Entering is not a move; the sidebar order stays put, so
  ⌃⌘↑/↓ do not jump. Leave notes are the agent's, in plan 3.
- **One place per tab.** A topic stage whose tab is live in another window draws a native
  "Shown in another window" placeholder (with a button to bring it here); a window in topic mode never
  shows a tab outside its topic on the stage. The snapshot card is plan 2's.
- **Selecting in a topic-mode window:** a selection in the current topic goes onto the stage; a tab in
  another topic enters that topic; a tab in no topic (including a ⌘T home) switches the window to
  classic. One-off pages inside a topic are plan 3.
- **Sidebar groups** are ordered waiting on you / waiting on others / agent working (only "waiting on
  you" is open by default; collapsed groups are stored as `AppSettings.collapsedTopicGroups`). The
  terminal pill is accent while working, orange when it needs you, green when done, grey otherwise.
- **`ThreadSummary.sources`** is filled from the `## Sources` section, next to "Where I left off".
- **`createTopic`** returns `.failed` when the threads folder can't be written or the place has no
  folder (a topic needs a folder); `.nothing` only for an empty line. It never uses the pending folder,
  and returns the new id so the app can enter the topic once the scan lists it.
- **Topic mode needs the Space's Topics switch**; with it off the window draws the classic layout.
  Page commands (Find, Reload, Zoom, Print, Back/Forward) are off while the stage is closed.

**Not tried by hand** (only off-screen tests and snapshots ran): switching speed, the animations, the
stage with a real terminal, ⌃⌘T and the Go keys, real clicks and hover, and how the sidebar looks (only
off-screen snapshots).
