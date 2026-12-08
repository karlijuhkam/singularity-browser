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
  ⌃⌘↑/↓ do not jump. Leave notes are the agent's, in plan 3 (built, see As built (plan 3)).
- **One place per tab.** A topic stage whose tab is live in another window draws a native
  "Shown in another window" placeholder (with a button to bring it here); a window in topic mode never
  shows a tab outside its topic on the stage. The snapshot card is plan 2's.
- **Selecting in a topic-mode window:** a selection in the current topic goes onto the stage; a tab in
  another topic enters that topic. **Owner correction (2026-12-08, 0.23.1): classic and topics are two
  ways to use the browser; only the owner switches** (the sidebar's Classic | Topics switch, or ⌃⌘T).
  A tab in no topic (the inbox's Go to, the palette) keeps the window in topics: the stage names it
  ("Not in this topic") with Show in Classic and Move to This Topic. In topic mode ⌘T makes (or
  reuses) a home inside the topic, an address from the palette opens in the topic, and a link or
  pop-up opened from a topic's page stays in that topic; a home in a topic folder is a strip item.
  One-off pages inside a topic are plan 3 (built, see As built (plan 3)).
- **The shipped topic agent is offered where it is missing** (0.23.1): while no plugin with `topics`
  is installed (or the shipped one waits for approval), the stream column shows "Add the topic agent"
  (the same Add / Review… row as Settings → Plugins) above "Where I left off", and Edit Space shows the
  row under the Topics switch.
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

## As built (plan 2)

Plan 2 built the topic agent: the `topics` plugin permission, one program per topic, the topic caller
at the door with its `topic_*` tools, one stream page per topic with its card data, and the bundled
plugin `Plugins/topic-agent/` ("Topic Agent"). It overrides the design where they differ.

**What the spike found** (Task 1, by hand, claude 2.1.337 on the gwb account; checked again with
2.1.339 before the plugin's review):

- `strictMcpConfig` (`--strict-mcp-config`) drops **every** claude.ai connector, even with
  `ENABLE_CLAUDEAI_MCP_SERVERS=1`. So it is not used. `settings.allowedMcpServers` is used instead:
  claude.ai connectors match **only by `serverUrl`** (wildcards work, e.g. `https://mcp.atlassian.com/*`),
  never by `serverName`; the door matches by `serverName: "singularity"`. With that list the
  account's own stdio servers and plugin MCPs are all blocked.
- Connector addresses come from the SDK's `query.mcpServerStatus()` (`scope: "claudeai"`, `config.url`).
  `claude mcp list` prints them too but health-checks every server, so it is never run.
- Tool names are `mcp__claude_ai_<Name>__<tool>` (any character outside `[A-Za-z0-9_-]` becomes `_`).
- `settingSources: ["user"]` loads the account's CLAUDE.md and skills (154 on gwb) and also runs its
  hooks; `settings.disableAllHooks: true` stops every hook.
- `tools: ["Read", "Grep", "Glob"]` gives exactly those (no Bash); skills are listed but need the
  `Skill` tool named to be used.
- With the final options the init line shows only `singularity` and the ticked connectors; their
  tools are listed directly (51 on gwb, no ToolSearch needed); CLAUDE.md is present with the
  appended system prompt.
- **CLI quirk:** without any stdio server in the MCP config, a `serverUrl` allow-list lets
  **nothing** through. The door is a stdio server and is always passed (a test pins it), so a run
  never starts without it.

**The final SDK option object** (`provider-topic.ts`, `sdkOptions`), plus `canUseTool` and
`spawnClaudeCodeProcess` (which hands the start to `singularity.spawn("claude", args, { env, topic })`):

```ts
{
  pathToClaudeCodeExecutable: "claude",
  settingSources: ["user"],
  tools: ["Read", "Grep", "Glob", "Skill"],
  mcpServers: { singularity: { type: "stdio", command, args, env, timeout: 3_600_000 } }, // the door
  settings: {
    disableAllHooks: true,
    allowedMcpServers: [{ serverName: "singularity" }, ...space.topicConnectors.map((u) => ({ serverUrl: u }))],
  },
  permissionMode: "default",   // else the account's defaultMode (or auto) could run a connector write
  includePartialMessages: true,
  systemPrompt: { type: "preset", preset: "claude_code", append: TOPIC_SYSTEM_PROMPT },
  cwd,                          // the topic folder's project, else <data>/topics/<id>/work (R-39), as the app resolved it
  resume,                       // the topic's stored session id, when there is one
}
```

No `strictMcpConfig` and **nothing in `allowedTools`** (an entry there answers before `canUseTool`),
so every call that asks reaches the one `canUseTool`. `CLAUDE_CONFIG_DIR` is not the plugin's to
set: the app sets it from the Space (removed for the default account). Connector discovery
(R-32) is a separate query per Space account, at most once per plugin start, before that Space's
first run: `tools: []`, `allowedMcpServers` `[{ serverName: "singularity" }, { serverUrl: "https://*" }]`,
every call denied, no prompt turn, closed once `mcpServerStatus()` answered (30 s at most); its list
goes to `singularity.topic.reportConnectors`.

**The working folder** (R-39). A topic whose folder has a project starts there. One without (or with a
project that isn't a folder) starts in its own `<plugin data>/topics/<topic id>/work`, which the app
makes empty when missing and never empties; never the plugin's data folder, where every topic's
`conversation.json` is kept. `topic.context` reports it as `cwd`.

**The connector card rule** (R-27, R-34, R-35). A tool of the door and `Skill` pass (the door does its
own checks). Any other MCP tool is a connector call. It runs **without a card** only when all hold:

- its server (the part between `mcp__` and the next `__`) is among the connectors the owner ticked,
  matched by name through the discovery report's name ↔ URL (R-35); an unknown server → card;
- the rest of the name, split into lower-case words on `_`, `-` and camelCase, has a read verb
  (`get`, `search`, `read`, `list`, `fetch`, `lookup`, `describe`, `view`) as word 0 or word 1 (R-27, R-30);
- no write verb appears anywhere in the lower-cased name, as a substring (`send`, `post`, `create`,
  `update`, `delete`, `remove`, `merge`, `approve`, `decline`, `write`, `edit`, `transition`, `add`,
  `schedule`, `trigger`, `execute`, `set`, `publish`, `reply`, `comment`, `upload`, `move`, `invite`,
  `archive`, `forward`, `trash`, `mark`, `label`, `apply`, `assign`, `cancel`, `close`, `share`,
  `rename`, `replace`, `submit`, `run`, `start`, `stop`, `restore`, `import`, `link`, `accept`,
  `reject`) (R-34);
- the name is plain ASCII (any other character → card).

Anything that is not an MCP call, `Skill` or a door tool (a stray `Bash`, `Write` or `Edit`, which
`tools` doesn't offer anyway) is **denied**, not carded. Every other connector call is a **card in the topic's stream page**: Allow once / Deny, answerable only by that
topic's page, once; unanswered after 300 s it is denied, and stopping the run (Stop, idle, New Chat,
making room, the app ending the program) denies its open cards. The card shows a 300-character
summary and the whole raw input, every invisible, format, bidi, tag or control character made visible
as `\u{XXXX}`; Allow sends exactly the raw input the shown text encodes (R-33). An input whose shown
text is over 20 000 characters is denied without a card ("too large to show", R-29).

**The file-read rule** (R-36, R-37, R-40, R-41). Read, Grep and Glob run without a card only inside the
topic's **read roots**, and the app decides (`TopicReadRoots`): its working folder (above), its own
thread file (not the threads folder: that holds every Space's thread and topic files), and from the
Space account's folder only `CLAUDE.md`, `skills/`, `commands/`, `agents/`, `plugins/cache/` and
`plugins/marketplaces/` (not `projects/` with its transcripts, history files, settings or the rest
of `plugins/`). The plugin's data folder, the threads folder and the account folder are **closed**: a
path in one of them counts only when a root strictly inside that folder holds it, and a path that
holds one of them is never inside (R-42), so a Grep or Glob over a project that holds them (the home
folder, a vault with the threads folder), or with no path in such a project, asks. A work folder made
into a link is no root. Anywhere else → card.
The plugin's sandbox can't follow the owner's symlinks and never gets a root or a resolved path:
`singularity.topic.resolvePath(topicID, path)` answers only `{ inside }`, after the app resolved the
path (nearest existing ancestor with symlinks followed, then the rest); every failure (not a topic,
relative, `.` or `..`, a dangling link) is `false`, and the plugin asks on anything but a plain `true`.
A Grep or Glob without a `path` searches the cwd and is judged as the cwd. Glob's `pattern` and Grep's
`glob` containing `{` or `..`, or starting with `/` or `~`, → card (Grep's regex `pattern` is not a
path and is not checked).

**The agent select** (R-24). Every selection an agent causes (`work.close`'s neighbour pick,
`topic_show`, `singularity.topic.stage`, any agent tool that moves a window's selection) goes through
an "agent select": no first responder, and no inbox hand-back (a held permission or question is
handed back to its terminal only when the *owner* selects it). So the agent can't release a held
permission by showing its terminal and then send. One place per tab still wins: `topic_show` and
`stage` put the tab on the stage of the front window when it shows the topic, else of the most
recently front window that does; other windows showing the topic get the "Shown in another window"
placeholder.

**Read-only Spaces.** The five acting `topic_*` tools (`topic_send`, `topic_key`,
`topic_start_terminal`, `topic_show`, `topic_update`) are refused, and so is
`singularity.topic.stage` (R-26: the plugin is the agent and its call can't be told apart from a
click; the owner still has the native strip). `open` and `close` in the topic are refused as usual.
The three reading tools work. A send or key is also refused while a question is held for the owner.

**Edit Space** (R-38). "Connectors for topics" lists what the plugin reported for the Space's account
as checkboxes (name, URL in secondary text); checking one stores its exact URL in
`Space.topicConnectors`. Free-text URL patterns stay for anything not reported. With nothing
reported yet the sheet says "Open a topic in this Space once to list its connectors." The app
neither runs `claude mcp list` nor asks the plugin to discover.

**Bundling.** `build-app.sh` and `release.sh` copy every `Plugins/*` except `template`, without
`node_modules` (packages are installed at approval, `--omit=optional`, as for the Assistant), so
`topic-agent` ships with no script change. Welcome step 4 and Settings → Plugins → "Included with
Singularity" offer it with Add, then the normal approval sheet. It is never the plugin ⌃⌘J, "Show
Assistant" or the home's Ask row offers.

**Known limits** (recorded, not fixed):

- **The cards are not a sandbox (C-1, accepted as designed).** As the owner decided ("Topic agent"
  above), the agent starts topic terminals with any command line and reads their output, without a
  card. So through a terminal it can do what the cards stop its own tools from doing: write through
  any connector of the Space's account (a `claude -p` started there), read any file the owner can,
  reach the door as an outside agent (a `claude` in that terminal is not a child of the topic
  program), and send data out (`curl`, `open`). The connector card, the file-read card and the topic
  tab scope guard the agent's own tools; they are a convenience against mistakes, not a boundary
  against a prompt-injected agent. The terminal shows as a pill in the strip, but nothing makes the
  owner look at it before it runs. The release notes must say so.
- **A topic can lose its agent on a new threads folder's first scan** (T6). After the threads folder
  setting changes, the new `ThreadCenter` starts with an empty cache, so a topic file it can't read
  on that first scan (an iCloud file not downloaded yet) looks gone and its agent is ended. The next
  message starts it again and resumes the session. Code fix left for later.
- **No-project topics moved to their own work folder** (R-39). A stored session made in the old
  folder (the plugin's data folder) may not be found from the new one (Claude Code keeps sessions per
  folder; not tried). If it isn't, the first message after the update starts a new conversation and
  greys out the old messages (the plugin's resume-failed path), as for any lost session.
- **The account's own `permissions.allow` rules** still apply (`settingSources: ["user"]`, R-4): a
  rule there can let a connector write run without our card.
- **A skill's `allowed-tools`** (the owner's own SKILL.md frontmatter) can pre-approve tools while
  that skill runs, past `canUseTool` (I-2); same class as the one above.
- **R-25's three:** an owner-handed-back permission relies on Claude Code's status record (as in
  Assistant part 3); a topic terminal's `CLAUDE_CONFIG_DIR` is in memory per tab, so a built-in shell
  restarted after a relaunch runs under the app's own environment (a herdr-core shell keeps its
  own); a merged `topic_update` flush re-checks open, program and read-only, but not a full approval.
- **TOCTOU symlink swap:** a path is resolved, then read by `claude`; a link swapped between the two
  can point the read elsewhere.
- **More than 6 pages:** the stream keeps the last six topics' pages, but when more than six windows
  each show a topic, each keeps its page, so more than six page hosts can be live.
- **A site switched off** for the plugin stays off for its topic agents too (cards, `items` and the
  door all leave it out).
- **The CLI quirk** above: a URL allow-list with no stdio server lets nothing through (harmless while
  the door is always passed).
- Reported connectors are kept in memory, one list per Space (a second plugin with `topics` would
  overwrite it), and are gone after a relaunch until a topic in that Space runs again. After the
  Space's account folder changes, Edit Space still lists the old account's connectors until the
  plugin restarts (discovery runs once per Space per plugin start).
- A connector the owner allows by a free-text pattern (e.g. `https://mcp.slack.com/*`, as plan 1
  asked for) shows unchecked in the list, because a box is checked only for its exact URL;
  unchecking it does not turn it off while the pattern stays.
- The R-27/R-34 verb lists are word lists: a write tool named with none of the listed verbs, and a
  read verb in its first two words, would run without a card; the server must still be ticked.
- Connector tools were seen listed directly (51 tools on gwb, no ToolSearch); not checked for
  accounts with many more, where Claude Code might defer them behind ToolSearch (the plugin doesn't
  name ToolSearch).
- Plan 3: leave notes and the on-entry refresh (the lift of "the Assistant does nothing between
  the owner's messages"), one-off pages, the offer to switch herdr-core terminals on, and the inbox
  hook per account folder (built, see As built (plan 3)).

**Left for the owner's hands** (only fakes, fixtures and off-screen tests ran; the real `claude` ran
only in the spike and the R-31 check):

- a real topic in gwb (account `~/.claude-gwb`, connectors Atlassian, Slack and Tooling): the
  discovery report, ticking the connectors in Edit Space, a connector read without a card and a
  write with one;
- a real Claude Code in a topic terminal that asks a permission: the agent must not answer it, and
  its sends must be refused while it waits;
- switching between topics with agents running (pages kept, cards answered in the right topic);
- the approval sheet for `topics` (its line, and Add from welcome step 4 and Settings).

## Owner correction: topics are a focus mode entered from classic (2026-12-08, after 0.23.1)

**owner:** "every chat is its own topic"; "topics can be brought into the classic view; topics is a
focus mode, entered from there". The 0.23.1 Classic | Topics switch treated them as two parallel
browsing modes; this replaces it. Owner's choices: each chat is its own topic (thread + folder);
in focus the sidebar is hidden by default and can be brought back as the topic list (B by default,
A on demand).

- **Classic is home.** A topic's folder in classic shows that it is a topic (a chat glyph and the
  topic's state dot: agent working / waiting on you / waiting on others) and a **Focus** button in
  its header; Return on the folder row (or ⌃⌘T with a tab of that folder selected) does the same.
- **Entering focus**: the window shows that topic's view (stream, strip, stage), **sidebar hidden**.
  The existing sidebar key (and its menu item) shows the sidebar in focus as the Space's topic list
  (the 0.23.0 topic sidebar), so ⌃⌘↑/↓ and clicks move between topics without leaving focus.
- **Leaving focus**: Esc (when no text field, page or terminal holds the keyboard for it — the header
  button always works), a **Back to Classic** button in the topic header, or ⌃⌘T. The window is
  classic again with the sidebar as it was before focus, the topic's folder expanded and the stage
  item selected.
- **New Chat** (sidebar bottom row, palette, ⌥⌘N): makes an untitled topic at once ("New chat"
  plus a short time stamp as its title and folder name, in the selected Space, which needs Topics
  on), enters focus on it, and puts the keyboard in the chat box. The agent names the topic from the
  first message: `topic_update` gains `title`, which renames the thread's `# heading` and the
  topic's folder (cleaned, max 80 chars, logged like the other fields).
- The 0.23.1 sidebar switch is removed. Kept from 0.23.1: in focus, new tabs / ⌘T / links stay in
  the topic; a tab in no topic shows "Not in this topic" on the stage (its classic button now says
  Back to Classic); the agent offer in the stream column.

### As built (focus mode)

The correction above is built (`AppState+Focus`). It overrides the design where they differ:

- **⌥⌘N is Today's Note**, so New Chat is **⇧⌥⌘N** (File menu, next to Today's Note). The palette
  has "New Chat" next to "New Topic…"; the sidebar's bottom row has a chat button after New
  Terminal while the window's Space has Topics on. Off (menu, button, palette) without Topics.
- **New Chat's title** is "New chat HH:mm" (24-hour, from the threads clock), as the topic's
  `# heading` and its folder's name. Two in the same minute get the same name (the thread file
  gets " 2" as captures do; folders may share a name).
- **The chat box** gets the keyboard natively: once the topic's stream page is in the window, its
  web view becomes the window's first responder (the window is never made key by this) and the app
  posts `{type: "focus"}` through the page's existing bridge (`PluginPageHost.post`, the same path
  as the background's messages); `stream.tsx` focuses its textarea on it, and still focuses it by
  itself on load. Only New Chat asks for it (`AppState.chatFocusTopic`), once; the stream column
  tries for up to 1 s while the web view isn't in the window yet, and leaving focus or entering
  another topic drops the request. It is taken only while nobody has the keyboard (the window's
  first responder is nothing, the window, or a view outside every web view, terminal and text
  field: `AppState.keyboardIsFree`): a terminal, page or text field the owner clicked into while
  the page was on its way keeps it, and the request is dropped. New Chat takes its window when it
  is asked (not when the scan is done), a second New Chat before the first one's scan cancels the
  first entry, and a New Chat whose focus isn't entered (Topics went off) drops its request.
- **The sidebar before focus** is kept in the window's record (`sidebarHiddenBeforeFocus`, saved
  with the window), so a relaunch in focus still restores it. A window that went into topics before
  this change has none remembered and gets its sidebar shown when it leaves focus. While in focus the
  sidebar key (⌘S) shows and hides the topic list without touching that value.
- **Leaving focus** selects the stage item, except when the stage was naming a tab in no topic
  ("Not in this topic"): Back to Classic then selects that tab (it is what the owner went to look
  at). A stage item live in another window is not taken from it. The topic's folder and every
  folder around it are expanded.
- **No Esc (owner's ruling, after review).** Esc doesn't leave focus: the ways out are Back to
  Classic (the header's button, the stage note's, the no-topic view's) and ⌃⌘T. The topic view
  has no exit command and no focusable wrapper.
- **Topics off ends focus.** A window whose record is in topics and that shows a Space with Topics
  off (a Space switch, Topics switched off in Edit Space, a deleted Space) leaves focus as Back to
  Classic does: the record goes to classic, the sidebar comes back as it was and
  `sidebarHiddenBeforeFocus` is cleared (`leaveFocusWhereTopicsOff`, from `reconcileWindows`, which
  ends every change of Spaces and windows, also with one window). Switching Topics on again, or
  going back to the Space, leaves the window classic; `setWindowMode(.topics)` in a Space with
  Topics off doesn't hold.
- **Return on a folder row is not built**: folder rows in the classic list are not selectable
  (CLAUDE.md, Sidebar), so there is no selected folder row to press Return on. The Focus button and
  ⌃⌘T (with a tab of that folder selected, which then goes on the stage) do it.
- **⌃⌘T in classic** focuses the topic of the selected tab's folder, else the topic the window
  showed last in its Space, else nothing (the menu item is then off; its title is "Focus on Topic"
  in classic and "Back to Classic" in focus).
- **Focus with no topic** (the topic was closed while focused, "New Topic…", a Space switch) shows
  the "New topic" line with a Back to Classic button under it.
- **Folder names can now come from the agent** (cleaned, one line, 60 characters): they reach the
  classic sidebar (drawn verbatim), menus and `list_tabs` (whose whole answer is wrapped as
  untrusted), as folder names typed by the owner always did.
- **"New Topic…"** (palette) still exists: it goes into focus and shows the topic list, whose
  "New topic" line takes the keyboard.
- **The classic folder mark** is the topic sidebar's group: orange dot waiting on you, accent agent
  working, grey waiting on others.
- **`topic_update`'s `title`**: `TopicToolRules.cleanTitle` (`InboxText.clean`: newlines, tabs,
  control, format and invisible characters gone, spaces collapsed, trimmed; at most 60 characters
  with the ellipsis, as `makeTopic`'s folder names), empty → ignored ("Nothing to update." when it
  was the only field). **Only an untitled chat may be named** (owner's ruling, after review): the
  topic's heading must still be New Chat's "New chat HH:mm" (`TopicToolRules.isUntitledChat`).
  Otherwise the **whole call is refused** and nothing is written ("This topic already has a name.
  …"); the check is made again when a merged write lands 10 s later (a title no longer allowed is
  then dropped and the other fields written). The topic's folder id is read **before** the write
  and written with the new name in the same patch (`folder-id` next to `folder`), and only that
  folder is renamed (after a successful write, also for a merged one): a topic whose file had only
  a folder name (`makeTopic(fromThread:)`) could otherwise be re-pointed, with its agent's scope,
  at another folder that already had the new name. Logged by field name only.
  The tool's description, the door's instructions for a topic connection and the plugin's system
  prompt tell the agent to name an untitled "New chat …" topic from the owner's first message and
  to open the pages (`<space>.open`) and terminals (`topic_start_terminal`) the work needs. The
  Topic Agent's version is 0.1.1, so installed copies are offered the update.

**Not tried by hand** (only off-screen tests ran): clicking Back to Classic in the title-bar strip,
the Focus button inside a folder row (a List row that also folds on click), the chat box taking
the keyboard after New Chat, and how the classic folder marks look.

## Owner correction 2: topics are topics in classic too (2026-12-08, after 0.24.0)

**owner:** "topics should behave as topics in classic as well, not ordinary folders anymore; focus is
separate: a mode where all the open tabs are out of the way". Shown two prototypes; the owner chose
**A**:

- **Classic sidebar:** a **Topics** section at the top lists the Space's open topics, one row each
  (chat glyph, title, state dot), never expanded. A topic's folder and its tabs are **not** listed in
  the classic tab list any more (they are the topic's items, on its strip). Other folders and tabs
  are unchanged.
- **Selecting a topic row in classic** shows the topic view in the main area, with the classic
  sidebar still there: header (title, waiting-on, **Focus** button), strip, stream and stage, exactly
  as in focus. Selecting an ordinary tab in the sidebar leaves the topic view and shows that tab.
- **Focus** is the same topic view with the sidebar and everything else hidden (0.24.0 focus). Back to
  Classic returns to classic **with the topic still shown** (its row selected), not to an expanded
  folder.
- In the classic topic view, new tabs / ⌘T / links from its pages stay in the topic and go on its
  stage, as in focus.
- **New Chat** makes the topic and shows it where the owner is: in classic it is selected in the
  classic topic view (chat box focused); in focus it is entered in focus. (Builder's call, approved
  with A: the owner asked for chat first, focus as a separate step.)
- "Make Topic" on an ordinary folder still exists; from then on that folder shows as a topic row.

### As built (topics in classic)

The correction above is built. It overrides the design where they differ:

- **The model: one per-Space set in the window record, no third mode.** `BrowserWindowState`
  gains `classicTopicSpaces` (Space ids; saved as a sorted array of strings, absent in older
  files = none): in those Spaces this window, in classic, shows its selected topic
  (`selectedTopicIDs`) in the topic view. `WindowMode` stays `classic | topics` (focus), because
  `.topics` carries focus's sidebar hide/restore and the Topics-off rules; a third case would have
  dragged them along. It can't be derived from the selected tab: a New Chat topic has no tab, and
  `selectedTopicIDs` already means "the window's last topic" for ⌃⌘T. Per Space like
  `selectedTabIDs`, so going to another Space and back shows the topic again. `enterTopic` sets
  it (every way of showing a topic: a row, ⌃⌘↑↓, back/forward, the palette, a Go to), so it stays
  set through focus and Back to Classic shows the topic again with nothing more to do.
- **One predicate.** `showsTopicView(in:)` = focus, or `showsClassicTopic(in:)` (classic, the
  Space has Topics on, the set names the Space, the topic is still open on a folder). The stage
  rules, the stream page's one place, `frontTopicFolder` (⌘T, palette addresses), `isTabOnScreen`
  (stage closed: only the stream is on screen, so the inbox's looked-at rule and agent selects,
  R-24, treat it as focus does), `pageCommandsAvailable`, `keepFrontOffOtherWindows`,
  `topicStages` (other windows pinned to their stage) and `browserLayout` read it. Only the sidebar
  (`windowMode == .topics`: the topic list; else the classic list with the Topics section) and the
  header's button (Focus in classic, Back to Classic in focus) tell the two apart.
- **The selection decides in classic** (`followSelectionInClassic`, from `loadSelectedTab`, also
  when the thread list changes and when a Space's Topics go on): a tab of the topic shown goes on
  its stage (the stage opens; the stage tab itself changes nothing, so a closed stage stays
  closed when a topic is entered); a tab of a topic not shown shows that topic with it on the
  stage (the palette, the inbox's Go to, a pop-up, and a classic window that had a topic's tab
  selected from 0.24's leave rule or "Make Topic" on the selected tab's folder); a tab in no topic
  clears the set for the Space and is shown (and drops a pending New Chat keyboard request). Unlike
  focus this has no "changed since it last looked" guard: the answer depends on the tab only.
  `outsideTab` ("Not in this topic") stays focus-only: in classic a tab in no topic just shows.
- **The classic list.** The Topics section is a plain `VStack` of buttons above the `List`, not
  List rows, so the outline view's rows, its selection binding and the drag tests are unchanged.
  Rows: chat glyph, `InboxText.clean`ed title drawn verbatim, the state dot (the topic list's
  group); the topic list's order (its groups one after the other), no group headers; shown only
  with Topics on and at least one topic. The row of the topic shown is highlighted. Its context
  menu: Focus on Topic, Close Topic. The rows scroll in at most 216 pt (about eight rows; every
  chat is a topic, so there can be many) and the tab list keeps the rest. The "Folders" section lists `TopicRules.classicFolders`
  (all but open topics' folders, at every level: a topic's folder inside an ordinary folder is
  left out there too, and the list never descends into a topic's folder, so its subfolders and
  tabs are gone with it). With Topics off every folder is ordinary again.
- **Pinned tabs**: a tab with a folder is always in that folder's section (`BrowserTab.section`),
  so a pinned tab is never inside a topic's folder; nothing to decide.
- **Hidden tabs stay hidden**: ⌃Tab / ⌃⇧Tab in classic go through the rows the list shows only
  (in focus, as before), and a closed tab's neighbour in classic without a topic shown is the
  nearest listed, free tab, never a topic's item (`keepClassicSelectionOffTopics`); after an
  agent's close that listed tab is the one marked as the agent's selection (R-24).
- **The 0.24.0 folder marks and the folder's Focus button are gone** (`topicFolderMarks`,
  `focusTopic(onFolder:)` removed): topic folders are not listed any more.
- **Back to Classic** puts the topic's Space in the set before the mode changes (classic then
  re-pins the window to the stage) and no longer expands the topic's folder; the stage stays as
  it was (open or closed). With a tab in no topic named on the stage, the set is cleared instead
  and that tab is shown, as in 0.24.0.
- **⌃⌘T** in classic: the topic shown, entered in focus as it is (a closed stage stays closed);
  else 0.24.0's rule (the selected tab's folder's topic, else the window's last topic). In focus:
  Back to Classic.
- **New Chat** (`makeTopic(line:in:focusChat:)`): the topic is shown with `enterTopic` once the
  scan lists it, which shows it in the classic topic view in classic and in focus in focus; only
  an open topic in a Space with Topics on (`topicProgramContext`, as `enterFocus` checks), else the
  keyboard request is dropped. Leaving focus no longer drops the chat box's request (classic shows
  the chat too); selecting a tab in no topic does.
- **Topic commands** (Previous/Next Topic, Topic Above/Below, the palette's Go to Topic) are on
  wherever the Space has Topics on, classic included (builder's call: the classic sidebar lists
  the topics). Above/Below step from the topic on screen; in classic showing a tab (where
  `selectedTopic` is only the window's last topic) ⌃⌘↓ gives the first topic and ⌃⌘↑ the last.
  The palette's "Close Topic: …" is offered only for the topic on screen (focus or the classic
  topic view), never for classic's last topic.
- **Topics off clears the set** for that Space in every window (`leaveFocusWhereTopicsOff`), so
  switching Topics on again shows the tab, unless the front window's tab is a topic's item, in
  which case classic shows that topic (the list can't show the tab).
- **Known limits.** A background classic window whose record names a topic's tab (picked by
  `WindowLayout.freeTab`, which knows nothing of topics) draws that tab until the window comes
  forward, when it shows the topic. A split with one tab in a topic's folder and one outside is
  listed by the section of its first tab, as before. While the classic topic view's stage is
  closed, the sidebar's address row and Back/Forward/Reload still act on the stage tab (the
  menu's page commands are off).
- **New Terminal, New Terminal in…, a launcher and New Note** in the topic view (focus or
  classic) land in the shown topic's folder (`AppState.folderForNewTerminal`,
  `openNote(intoShownTopic: true)`: `frontTopicFolder`), also when the topic has no
  tab yet, and go on its stage, which opens. (In 0.24.0 they followed the selected tab's folder,
  so an empty topic's terminal landed in Tabs.) The "a selection goes on the stage" rule now
  compares with the stage the topic remembers (`TopicPlace.stageTabID`), not `stageTabID`: in an
  empty topic a new tab is already its first item and still has to open the stage.
- **Moving the selected tab into a topic's folder** in classic (the tab menu's Move to Folder, a
  drag of a tab or a split's row) shows that topic with the tab on its stage
  (`followClassicTopics` after `moveTab` / `moveSplit`).
- **Only the owner's own new tabs land in the shown topic** (owner's ruling after review). In
  the topic: ⌘T, a palette address (`openInNewTab(…, intoShownTopic: true)`, also
  `navigateSelectedTab`'s new tab), New Terminal / New Terminal in… / launchers / New Note while
  the topic view is shown, and links, pop-ups and ⌘-clicks from the topic's own pages and notes.
  Not in the topic, opt-in at the call sites (`intoShownTopic` defaults to false): Open in Space
  from a little window, a Markdown file from Finder or the Open panel (`openMarkdownFile`),
  `openThreadAsNote`, Today's Note (⌥⌘N), the palette's and the home's rows for an existing note,
  extensions' options pages and new tabs, an artifact's `singularity.open`. Those tabs go to the
  Tabs section; in classic the topic view gives way to them (a tab in no topic shows itself), in
  focus they are the outside tab, as before.
- **Links stay next to their source** (builder's call). `topicFolder(holding:)` matches a tab
  anywhere under an open topic's folder (its subfolders too) and returns the topic's folder (⌃⌘T
  uses that). A link, ⌘-click or the owner's pop-up from a topic's page, and a ⌘-clicked link in a
  topic's note (`openLinkFromNote`), go to the source's own folder (`linkFolder(from:)`: a
  subfolder of the topic when the source is in one), so they are the topic's items and sit beside
  their source. The owner's pop-up now also goes on the stage (`openPopup` runs the selection
  rule: it is selected without `loadSelectedTab`).
- **Launch keeps the saved classic topic view.** The window's selection is loaded on appear,
  before the threads folder is read, when the thread list is empty only because it wasn't read
  yet. `ThreadCenter.hasScanned` (set when the first look is applied, or found the folder
  missing; a replaced center starts unset) keeps `followSelectionInClassic` from acting until
  then, and a thread-list change (`followClassicTopics`) never moves or opens the stage of the
  topic already shown. So the topic view comes back as saved, its stage closed (stage state is in
  memory only, so after a relaunch it is always closed), and no visit is recorded.
- **What the inbox counts as gone to** (`inboxNoteVisibleTabs`) is `isTabOnScreen`: entering a
  topic whose stage is closed, or selecting under the overview or an outside tab in focus, takes
  no question or entry of the stage tab away.
- **Small rules.** Closing the topic a window shows clears that window's flag for the Space (also
  with no tab selected). ⌃⇧⇥ from the classic topic view (its stage tab is no row) goes to the
  last row, ⌃⇥ to the first. ⌘W in the topic view (classic or focus) with the stage closed closes
  nothing (builder's call: the stage tab can't be seen; Close Topic and the strip's pills close
  tabs there); with the stage open it closes the stage tab, as before.

Seen in an off-screen picture (`SG_TOPIC_SNAPSHOT=<file.png>` also writes `<file>-classic.png`):
the classic topic view beside the classic sidebar with twelve topics, the Topics section
scrolling after eight rows, and the tab list below it.

**Not tried by hand** (only off-screen tests ran): clicking a Topics row, the header's Focus
button in the title-bar strip, the classic topic view's look beside the sidebar, the chat box
taking the keyboard in classic after New Chat.

## As built (plan 3)

Plan 3 built "Ready on open": one-off pages, the app telling the topic plugin when the owner leaves
and comes back, the agent's leave notes and on-entry refresh as quiet turns, badges on the strip,
the herdr-core offer with warm terminals, and the inbox hook for each Space's Claude account. It
overrides the design where they differ.

**The writer's calls, as built:**

- **The app's own note stays.** On leave the app still writes its "Where I left off"
  (`LeaveRules.text`) first. Then, for a topic that may run between messages, it sends the plugin a
  `left` event, and the agent's quiet turn writes a better note with `topic_update`. With no agent,
  offline, or the switch off, the topic still has the app's note.
- **Quiet turns only for topics with a stored session.** "Stored session" is the session id the
  plugin keeps in its storage (`session:<id>`, as in plan 2). A topic never chatted in starts
  nothing.
- **The owner first.** A message the owner sends during a quiet turn shows at once. The plugin
  denies the quiet turn's cards, interrupts it, and sends the owner's text when the turn ends. If
  it has not ended after 5 s, the run is stopped and the message goes in a new run that resumes the
  session. A message sent while the quiet run is still starting cancels the quiet prompt; it is
  never sent. Nothing of the quiet prompt, its text or its tool lines shows in the stream.
- **Entering counts after 5 s, at most once per 10 minutes** (`TopicRefreshGate`, Core: `dwell` 5,
  `spacing` 600). At most one `entered` per visit: a topic that stays shown is not refreshed again.
  A visit that began inside the spacing gets its event once the spacing has passed, if it is still
  shown. A refresh refused by `mayRunBetweenMessages` uses none of the spacing. The app checks the
  gate every 30 s tick and once 5.2 s after a topic is shown.
- **The news line** is a banner at the top of the stream page: "Since you last looked: …", with ✕,
  replaced by the next one, cleared on `left` and by New Chat. Not a chat message. It is the quiet
  turn's last text (after its last tool call), cut to one line of 300 characters; `-` or empty
  shows nothing.
- **Badges are in memory only** (`TopicMemory.badges`), set by the agent with `topic_update`, and
  cleared when the owner puts that tab on the stage.
- **What is one-off:** a web tab opened by a link, ⌘-click or the owner's pop-up from a topic's own
  page or note (the `linkFolder(from:)` paths), marked `isOneOff`. Everything else is kept: ⌘T,
  palette addresses, New Terminal, notes, the agent's `open`, and an agent's pop-up. The agent keeps
  one-offs with `topic_update`'s `keep`; the owner with the pill's Keep.
- **One switch per Space:** "Let topic agents write leave notes and check for news when you come
  back" (`Space.topicAgentBetweenMessages`, on by default), under Topics in Edit Space. Off: no
  `topicEvent` for that Space. The app's own note and dropping one-offs still happen.
- **herdr-core:** a row in Edit Space under Topics, and a one-line note in the topic view. Entering
  a topic attaches its herdr-core terminals that are still alive. Nothing is restarted.

**How it is built:**

- **One-off pages** (`TopicRules.oneOffsToDrop`, `AppState.dropOneOffs(ofTopic:)`). On a leave, the
  topic's one-off web tabs (in its folder and subfolders, not in topics nested inside) are closed,
  unless one is on screen in any window or selected in any window. Leaving never moves a window's
  selection; a selected one-off is dropped at a later leave. Quit is a leave, so quitting drops them
  too (ruling: quit is a leave per `LeaveMachine`). The topic view counts as being in the topic
  (`threadsOwnerIsIn()`), also for a New Chat topic with no tabs.
- **`topicEvent`** (`PluginWire`, app → plugin, one way; the plugin can't send it). The wire line is
  `{"kind":"topicEvent","topic":"<id>","event":"left"|"entered","lastLook":"<ISO-8601>"|null}`
  (ruling: `kind` already names every wire message, so the event's kind is `event`). host.ts hands
  the plugin `singularity.topic.onEvent({ topicID, kind, lastLook })`, after its code has loaded.
  `lastLook` is UTC, whole seconds. `PluginManager.sendTopicEvent` goes to every running plugin with
  `topics`. `AppState.mayRunBetweenMessages`: an open topic, Topics on, the switch on, not read-only,
  a plugin with `topics` running. `left` is checked again after the note is written.
- **Coming back to the app counts as coming back to the topic** (ruling). The gate counts a topic as
  shown only while the front window's topic view shows it and the owner is in it: the app active,
  not idle, not in the overview. Another app or going idle ends the visit; coming back starts a new
  one, with the same 5 s and 10 minutes.
- **Quiet turns** (`Plugins/topic-agent/background.ts`, version 0.2.0). The prompts are the plan's
  `LEAVE_PROMPT` and `REFRESH_PROMPT(lastLook)`; the system prompt says that messages in square
  brackets starting with "Singularity:" come from the app and never grant anything. A quiet turn runs
  only when: the topic has a stored session, no owner turn is being answered, no other quiet turn
  runs, no card waits, no start or discovery is under way, and a slot is free or an idle run can be
  stopped. It never stops a busy run. It goes through the same `canUseTool`, cards and scope as any
  turn, so a connector write in a quiet turn still asks on a card, with one narrowing (final
  review, ruling): during a quiet turn `canUseTool` refuses the door's `topic_send`, `topic_key`,
  `topic_start_terminal`, `topic_show` and the browser's acting tools (`open`, `navigate`, `close`,
  `click`, `type`, `press_key`, `hover`, `drag`, `handle_dialog`, `file_upload`). It keeps
  `topic_info`, `topic_terminals`, `topic_read_terminal`, `topic_update`, `list_spaces` and the
  browser's reads (`list_tabs`, `read_page`, `find`, `screenshot`, `wait_for`, `read_console`,
  `read_network`), plus the file reads and connector reads as in any turn (`quietMayUse`, an
  allow-list: a new door tool is refused in a quiet turn until named there). So a refresh can only
  report, never act, and untrusted content it reads can't drive an uncarded terminal tool while
  nobody watches.
- **`LEAVE_PROMPT` doesn't ask to keep one-offs** (final review, ruling; a change from the plan's
  prompt): one-offs are dropped before `left` is sent, so by the leave turn only the ones still on
  screen or selected are left, and those survive anyway. It asks for `left_off`, `next` and `stage`.
  `keep` stays in `topic_update` for turns where the owner talks about pages.
- **The agent's `stage` applies on return** (final review, ruling). `topic_update`'s `stage` is
  also put into the topic's memory place (which beats the file's `stage` on entry) while no window
  shows the topic, as `topic_show` already did. While a window still shows it, the owner's live
  view wins: the stage is only written to the file, and the memory place keeps the owner's.
- **No `left` at quit** (final review). Quit still writes the app's own notes synchronously and
  drops one-offs, but sends no `left` event: a quiet turn started then would be killed with the app. An owner's message may take a
  quiet run's slot. On `left` the plugin stores `lastLook` (its own clock) in `conversation.json`;
  the refresh uses the app's `lastLook`, else the stored one, else "unknown". An error in a quiet
  turn only logs. A quiet turn whose resume fails does not grey out the messages or forget the
  session.
- **`topic_update` gains `badges` and `keep`** (`TopicToolRules`). `badges` is tab id → count,
  clamped to 0…99 (`badgeLimit`), 0 clears; `keep` is a list of tab ids. Ids that aren't UUIDs are
  dropped, at most 50 of each. Neither goes into the thread file or the 10 s merge: they apply at
  once. Ids outside the topic, or of closed tabs, are ignored and the rest of the call applies. A call
  with only these is an update; a call where nothing is left after cleaning is "Nothing to update.".
  Read-only refuses it, as before. `topic_info` and the plugin's `items` show each item's `badge`
  (and `one_off`). Rulings: entering a topic with its stage closed keeps the badges (nothing is on
  screen); the owner's selections clear them (a pill, back and forward, a click in classic); an
  agent's `topic_show` doesn't.
- **The pill** draws the count after the title (white on an accent capsule, `Text(verbatim:)`); its
  accessibility label is "<title>, <n> new".
- **The herdr-core offer** (`TopicTerminalOffer`). In Edit Space under Topics: herdr-core off and
  `hc` found: "Topic terminals end when Singularity quits." with "Keep Them with herdr-core" (turns
  on the app-wide `terminalUsesHerdrCore`, for terminals opened after it); `hc` not found: "Topic
  terminals end when Singularity quits. Install herdr-core (hc) to keep them."; herdr-core on: no
  row. The topic view says "These terminals end when Singularity quits." with "Keep Them…" (opens
  Edit Space) while herdr-core is off and the topic has a terminal (`topicTerminalsEndOnQuit`).
- **Warm terminals** (`warmTopicTerminals`, after entering, in a `Task`: entering never waits). Only
  terminals with no session whose own herdr terminal `sg-<tab id>` is alive are attached (fix after
  review: going through `loadTab` alone would run `hc run` for a shell that is gone). The listener's
  picture decides when it has one; otherwise one read-only `hc get` (`herdrLookup`). A terminal
  whose shell is gone stays cold and gets a shell only when the owner shows it. `hc` is now looked
  up through one seam, `AppState.herdrLocator`, also in `TerminalRegistry` and `HerdrWatcher`; tests
  set it to nil and `herdrLookup` to "not alive", so no test starts `hc`.
- **The inbox hook per account** (`ClaudeHookSettings.accountFolders`, `file(configFolder:…)`).
  Settings → Agents has one more "Show questions in the inbox (<folder>)" row per Claude account
  folder of a Space with Topics on, the default `~/.claude` left out. Same rules as the first row. It
  writes `<folder>/settings.json` and never creates the folder: a missing one says "This folder
  doesn't exist." with no button. A folder that is not absolute after `~` is expanded is left out
  (fix after review: the installer would have written relative to the app's working folder; the
  same rule as the topic agent's `CLAUDE_CONFIG_DIR`, `ProgramTopicContext.absoluteFolder`). A test
  copy writes `<SINGULARITY_HOME>/claude-settings-<folder name slug>.json`.

**Known limits** (recorded, not fixed):

- **The news line lives only in the page.** It is not kept by the plugin's background, so a page
  that is torn down (more than six topics, a restart) loses it.
- **Badges are in memory only.** They are gone after a relaunch. A badge on a tab that closed stays
  as a dead entry until the topic is forgotten (never drawn). If `topic_update`'s file write fails,
  the badges and keeps of that call were already applied, though the answer is an error.
- **A stale herdr picture can restart a just-ended shell.** If the listener's picture still says
  alive for a terminal that ended seconds ago, warming reaches the session start, which runs
  `hc run` for it. This is what showing the tab would do; it is off the main actor. A strict
  attach-only start is left for later.
- **The quiet-turn interrupt is untested with the real SDK.** If the real one doesn't end the turn,
  the 5 s fallback stops the run and resends; that fallback, a quiet-turn error with a queued owner
  message, and Stop with a queued message are tested with the fake Claude program only.
- **Stop with a waiting owner message:** the message stays in the stream and on disk but never
  reaches Claude's session. If the resend after a quiet turn is refused, the message also stays
  shown and unsent, the draft is not restored, and the refusal shows as the topic's error status.
- **A quiet turn that never ends** has no timeout: it holds a slot until an owner message takes it.
- **A quick leave and return gets no refresh** when the `entered` event arrives while the same
  topic's leave note still runs (it is dropped, not queued).
- **The agent's stage after an app-switch or idle leave:** the window still shows the topic, so
  the agent's `stage` from that leave turn goes only into the file and the owner's stage stays in
  memory; it applies after a relaunch or a later leave inside the app that writes it again.
- **Coming back from idle** is noticed at the next 30 s tick unless a selection or activation comes
  first, so a visit can start up to about 30 s late.
- **A herdr picture that doesn't list a live terminal yet** (the listener just started) leaves that
  terminal cold on entry. It attaches when the owner shows it.
- **Installed copies need Update.** The Topic Agent went from 0.1.1 to 0.2.0: a copy added before
  does no quiet turns until the owner presses Update in Settings → Plugins and approves it again.
- **herdr-core on but `hc` missing:** topic terminals fall back to built-in ones that end on quit,
  and the topic says nothing. Settings already keeps the switch off without `hc`.
- **A one-off that is the hidden partner of a split** in a window whose topic stage is closed is
  dropped at a leave (it is not drawn), which takes it out of that split.
- A `left` event for a topic with no conversation still writes a `conversation.json` holding only
  `lastLook`. A quiet turn whose session is gone tries the resume again at each event, quietly.
- **The account hook row:** a `settings.json` that is a link to a file whose folder is missing still
  gets that folder made when written through the link (as for `~/.claude` before). In a test copy the
  "folder exists" check still reads the real account folder (read only), and two account folders
  with the same last name share one test file.

**Not tried by hand** (only fakes, fixtures and off-screen tests ran):

- a real leave note and a real refresh on gwb (`~/.claude-gwb`): the quiet turn's `topic_update`,
  the news line, badges set from a real connector read, and the owner typing during a quiet turn;
- a real herdr-core terminal surviving a relaunch inside a topic and being attached on entry;
- the hook installed in `~/.claude-gwb` and a question from a gwb Claude Code reaching the inbox;
- the Edit Space switch and the herdr-core row, the topic view's note, and the badge on a real pill.
