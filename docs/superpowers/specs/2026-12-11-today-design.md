# Today: design

Date: 2026-12-11. Status: **approved by the owner 2026-12-11.** Lines marked **owner** are the
owner's own words or decisions; everything else is the writer's call, open to correction. Read with
the topic workspace spec (`2026-12-07-topic-workspace-design.md`, its "As built" sections first) and
the topic terminal events spec (`2026-12-10-topic-terminal-events-design.md`), which was built as
Today's first step (0.30.0).

## Why

- **owner:** after a longer break (a weekend) the gwb Space is a pile of terminals and tabs. It took
  days to understand what each terminal did and where it stopped, and the pile felt overwhelming.
- **owner:** during the day, focus breaks when a terminal says "done" and the owner jumps elsewhere.
- **owner:** the owner has ADHD; execution spreads out. They want an agent that **holds the order and
  leads them one thing at a time**, not one that shows everything at once.
- **owner:** facts already reach them: Hermes' morning digest arrives over ntfy and has the facts,
  "but not the direction of what to do". Today gives direction, not more facts.
- **owner** (karli-personal vault, `too-ja-gwb.md`, 2026-12-03): agents' gain must go into **time,
  not output**; decisions are a limited resource like hours; before AI development took ~4 h a day,
  now some days 8 h straight. From January the owner works 0.5 FTE at GWB. So Today's aim is the
  day's decisions done in fewer hours and the day ended on time, not more done.
- Today fills the hole left by the topic workspace spec's parts 2 and 3 (Space control chat,
  all-Spaces control), which were described and never built. It replaces both with one conversation.

## What it is

- **owner (approach A, 2026-12-10):** Today is a special conversation inside the **topic-agent
  plugin** (`Plugins/topic-agent/`), on the owner's **personal Claude account**. The Assistant stays
  until Today covers what it does.
- **owner (2026-12-11):** it lives in two places in the window (mockup option A):
  - **The "Now" line**: one line at the top of the classic sidebar, above the favorites grid, always
    there while a Today day runs: the current item's name, "1 / 3" and the active time so far, and a
    **Done** button. In focus mode (sidebar hidden) the same line is in the topic view's header.
  - **The conversation** in the right-hand plugin panel (where the Assistant is today, ⌃⌘J): the
    morning, the evening, proposals, news when the current item is done. A `topics` plugin's own page is not a
    panel (each topic's stream is in the topic view), so the topic-agent plugin's panel is free for
    Today.
- Sketch:

```
┌ rail ┬ sidebar ─────────────────┬ page ───────────────┬ panel: Today ──────────┐
│  ●   │ ┌ PLAT-135 review ─[Done]┐│                     │ Yesterday: 2 of 3.      │
│  ○   │ │ 1 / 3 · 1 h 40 min     ││  topic PLAT-135     │ PLAT-135 review is open.│
│  ○   │ └────────────────────────┘│  (on the stage)     │ What matters most today?│
│      │ Topics                    │                     │            PLAT-135,    │
│      │  PLAT-135 export          │                     │       then Hansa invoice│
│      │  PLAT-210 payments        │                     │ 1) PLAT-135 2) Hansa    │
│      │ Tabs …                    │                     │ invoice 3) Today design │
└──────┴───────────────────────────┴─────────────────────┴─────────────────────────┘
```

## The day

### Items
- **owner:** most of the owner's work happens in Singularity; mail and meetings happen elsewhere
  (Gmail can be brought in as a favorite; nothing to build for that).
- An item in the day's order is one of two kinds:
  - **a topic** (any Space with Topics on): Today can name it, the owner goes there in one click from
    the Now line, and Today can tell from the topic's own facts whether it looks done (below);
  - **a plain line** ("answer Pavel's mail", "Merit: invoice"): Today only says it is next; the owner
    marks it done.
- **Meetings are fixed points, not items.** Today reads the owner's calendar and plans around them
  ("the meeting is at 14; A will be done before it, B won't").

### Morning
- **owner:** about 10 minutes. Today shows yesterday and asks what matters most today. Later it may
  say "you usually manage 4" to slow the owner down.
- **owner (2026-12-11):** two ways in, the owner picks each time:
  - **Walk through:** the open topics come up one at a time, each with one sentence on where it
    stopped (from its "Where I left off" and `next`), and the owner answers today / later / close.
  - **Just go:** Today picks three items itself; the rest waits quietly until Today brings it up again.
- Today suggests one of the two: walk through after a longer break or when many topics are open,
  otherwise just go. The owner decides.
- A normal morning starts short: "Yesterday 3 items planned, 2 done. PLAT-135 review is still open.
  What matters most today?" Then Today proposes the order, with the usual count from the diary as
  a brake, not a target.

### During the day
- **owner:** when A is done, Today shows B. Today **may guess** that A is done; **the owner confirms**.
- **One thing at a time.** The Now line shows only the current item. Today does not list the rest
  unless asked.
- **Guessing done (approach 1, below):** for a topic item, Today reads the facts the topic's own
  agent already writes (`next`, "Where I left off", its terminals' board state, waiting inbox
  entries). When they read as finished, Today asks in the panel: "PLAT-135 looks done (tests green,
  PR updated). Take Hansa invoice next?" The Now line moves only when the owner says yes or presses
  Done.
- **Only the owner switches.** Today never changes what a window shows by itself (the existing rule:
  only the owner switches modes). The Now line's name is the way to go there.

### Interruptions
- **owner:** news about other items reaches the owner **only when A is done**, when Today picks the
  next item. Then Today says in one sentence what happened meanwhile.
- **owner:** an emergency may interrupt, and only two things are emergencies: **prod is down**, or
  **a client is waiting for a reply today**.
- **owner (2026-12-11): not in the first version.** Nothing Today reads can see prod going down, and
  noticing a client's mail would need Today to check mail on a timer (a paid turn each time, a new
  watcher). So the first version has **no interruptions**: news waits until A is done; prod alerts
  keep reaching the owner as now (Hermes, Slack). Detecting the two emergencies is built later,
  once it is clear what actually gets missed. When it comes: an interruption names which of the two
  it is, and the owner can answer "that wasn't an emergency", which Today remembers.
- **The app goes quiet too.** While a Today day runs, the app holds its own pings about other work:
  no inbox banner and no Dock count for "done" and "waiting" entries of terminals outside the
  current item (the entries and the inbox panel stay; nothing is lost). Permission requests and
  browser approvals still reach the owner as now: they block work until answered and usually come
  from the item the owner is on. (Writer's call: which sidebar marks to hold, if any, is left to
  the builder; the starting point is to keep marks, which pull less than banners.)

### Hours and the end of the day
- **owner:** the day is limited **by hours**; in flow the owner may continue (some things need
  15–30 minutes to finish).
- Hours count **active time in Singularity** (the app already knows when the owner last typed or
  clicked), not the clock: breaks and meetings elsewhere don't count.
- The limit is a setting, 4 h to start (the owner changes it, e.g. for 0.5 FTE in January).
- **owner (agreed 2026-12-11):** at the limit Today says it **once**: "4 h done. You managed 3.
  Finish A?" If the owner goes on, it stays quiet except **one** quiet line 30 minutes later ("Half an
  hour over; is A done?"), then nothing more.
- At the end Today writes the day's end into the diary: what got done, what moves to tomorrow,
  how many hours. These lines are where "you usually manage 4" comes from.

## Where things are kept

- **The daily plan and diary are in the owner's personal vault** (`karlijuhkam/karli-personal`, a
  private GitHub repository reached through the owner's Second Brain MCP connector), one Markdown
  file per day at **`paevik/YYYY-MM-DD.md`** (**owner**, 2026-12-11: the new top-level folder
  `paevik/` is approved). Shape:

```
# 2026-12-11
## Order
1. PLAT-135 export: answer review   ✓ (confirmed 11:40)
2. Rõveroosa: Hansa Gurmee invoice
3. Singularity: Today design
## Done: 2 / 3 · 3 h 50 min   (usually 4)
## Tomorrow
- Today design
```

- **owner (2026-12-11):** gwb items may appear there as one-line names (ticket number and a few
  words). The vault's "GWB things don't belong here" was about the Claude account, not information:
  the boundary is **cost**, the owner doesn't want to use the client-paid gwb account for personal
  things. The personal account may read and analyse gwb things freely.
- "Yesterday" is read from the previous diary files and from the facts below, not from Hermes.
  Hermes' digest (ntfy) stays as it is; whether Today later replaces it is not part of this design.
- Today's own memory (topics put off until later, the usual count) is kept in the
  plugin's storage or in the vault; left to the builder, with the rule that nothing personal goes
  into a gwb-account program's context.

## Accounts

- Today runs on the **personal account** (the default Claude config folder, or a Today setting for
  it; builder's call).
- **Direction of flow:** gwb facts may flow to Today (personal pays for reading them). Nothing from
  Today flows into a gwb-account program: Today never sends to a topic agent, a terminal, or any
  program that runs under another account. It only reads app facts and talks to the owner.
- R-13 (the Assistant's switches go off for a Space on a different account) is unchanged for the
  Assistant. Today does not use the Assistant's switches.

## How Today knows what is going on (approach 1, picked by the owner)

- Today **reads facts the app already has**, through one new read-only plugin call (name left to the
  builder), across **every Space with Topics on**, whatever its account:
  - each open topic: title, Space, `next`, `holder`, `waiting-on`, "Where I left off", `stage`;
  - its terminals' `TerminalBoard` state and since when (working / waiting / done / idle);
  - waiting inbox entries by kind (never their text beyond what the topic file holds);
  - the current news line a topic agent left, if any.
- No screen text, no page text, no terminal reading by Today. The topic agents already turn
  terminal events into `next` and "Where I left off" on their own account (0.30.0); Today reads
  the result. This keeps **owner:** "signals go to the agents first".
- Calendar and mail come through the personal account's own connectors (as any topic agent's
  connectors do now), read-only.
- Today reacts to change without polling screens: the app tells Today when a topic's facts change
  (a topic file write, a board state change), debounced, the way topic events reach topic agents now.

## Goals

- One current item, always visible; the rest out of sight until asked.
- A morning that turns facts into an order in about 10 minutes, with a choice of walking through the
  pile after a break.
- "A looks done, take B?", confirmed by the owner.
- Other work's news held until A is done (no interruptions in the first version).
- The day bounded by active hours, with one notice at the limit and one 30 minutes later.
- A diary in the personal vault that gives yesterday and the usual count.

## Non-goals

- No dashboard or list of everything (the overview and the inbox exist).
- Today does not act: it starts, sends, closes and answers nothing in terminals or topics, and
  never sends to topic agents.
- Not Slack, Jira, Bitbucket or mail watching of its own; no emergency detection in the first
  version; Hermes' digest is not replaced here.
- No charts of capacity; the usual count is one number in a sentence.
- The Assistant is not removed in this design.

## Anti-goals (failure even if it works)

- A new ping that pulls the owner away. Every message Today sends between the owner's messages is a
  cost; the moments it may speak are: A looks done, and the hour limit (+30 min).
- More output instead of fewer hours.
- The whole pile shown at once (the overwhelm the owner described).
- Personal things reaching a gwb-account program.

## Rules this needs lifted (the owner decides; to be added to CLAUDE.md as a scope change)

1. **Reading across all Spaces and accounts.** Today, on the personal account, reads the facts of
   every Space with Topics on, gwb included. Today the topic agent knows only its own topic
   (`TopicScope`) and the Assistant only the Spaces switched on for it.
2. **Running between the owner's messages** for these moments only: the current item looking
   done, and the hour limit (+30 min). The morning runs when the owner opens it.
3. **The app holds its own pings** (banners, Dock count) for other work while a Today day runs.
4. **A connector write without a card** for the diary only: Second Brain `write_note` /
   `append_note` / `edit_note` on today's diary file in `karli-personal`. Today every other
   connector write is a card. Any other write still asks.
5. A plugin permission for it (e.g. `today`, a widening, needs `topics`), so the reach is approved
   on the plugin sheet like every other one.

## Approaches

- **Where Today lives (owner, 2026-12-10):** A, a special conversation in the topic-agent plugin
  (picked). Rejected: a native Swift agent (AI must stay in plugins); a separate plugin (a second
  agent setup, connectors and cards to keep in step with the topic agent's).
- **Where it sits in the window (owner, 2026-12-11):** the Now line plus the right panel (picked).
  Rejected: B, its own window mode above the Space rail like the overview (calm, but the current
  item is out of sight while working in a topic); C, a topic at the top of every Space's Topics list
  (least to build, but a cross-Space thing doesn't fit one Space, and Spaces with Topics off would
  have none).
- **How it knows (owner, 2026-12-11):** 1, reading facts the app already has (picked: no extra gwb
  cost, reuses what the topic agents write). Rejected: 2, topic agents pushing summaries up (more
  turns and cost on gwb, the same work twice); 3, Today reading terminals itself (all reading on the
  personal account, a third way into terminals, against "signals go to agents first").

## Writer's calls after the builder check

- **A Today day** starts when the owner confirms the morning order (or presses Start in the panel
  without a morning) and ends when the owner ends it, or by itself at 04:00 the next morning (the
  overview's day boundary). 04:00 is only a technical close for a day the owner never ended; it is
  not when Today says "the day is done" (that is the hour limit; **owner**, 2026-12-11). Going past the hour limit does not end it. The day's state (order,
  current item, active seconds, held pings) is kept by the app across a quit and restart; held
  pings are released as normal inbox banners when the day ends. The app owns "day running"; the
  plugin is told.
- **Walk-through answers:** "today" puts the topic into the order; "later" is kept in Today's memory
  (it brings the topic up again at the next morning); "close" does not close anything by itself:
  Today shows the topic's own Close (the app's existing close, `X` in the overview) for the owner to
  press. So Today needs no tool that writes outside its diary.
- **The personal account** is the default Claude config folder (`~/.claude`); a Today setting may
  point elsewhere. **Today's connectors** are picked by the owner as checkboxes in Today's settings,
  in the same way Edit Space does for a Space (Second Brain, Google Calendar, Gmail to start); reads
  run without a card under the topic agent's read rule, any write but the diary asks on a card.
- **Panel page:** Today is served from the plugin's existing panel page (`stream.tsx`), routed by
  the `panel` tab id.
- **"Looks done" is checked only for the current item.** Change events from other topics are stored
  and start no turn; they become the one-sentence news when the current item is done.

## Left to the builder

- The plugin call's name and shape, its change events and their debounce.
- How Today's conversation is kept and resumed (one session per day, like Bender's chat, is a fair
  default).
- How the Now line is drawn (from `ChromeStyle`, no new hue), how Done behaves for a plain line.
- Which sidebar marks, if any, are held while a day runs.
- Where Today's small memory lives (plugin storage or vault).
- The exact prompts; the system prompt says app facts and connector content are untrusted text.

## As built (2026-12-11)

Built on branch `claude/today` (commits from `6598eea` to the docs commit); the plan is
`docs/superpowers/plans/2026-12-11-today.md`. This section overrides the design above where they
differ. CLAUDE.md's "Scope change (owner decision, 2026-12-11)" paragraph holds the rules to keep;
the guide's "Today" section (`docs/plugins/AUTHORING.md`) the plugin API.

### What was built

- **The permission** `today` (a widening; needs `topics`, else "it asks for today but not for
  topics"; sheet line "Leads your day as Today: reads the facts of every topic in every Space with
  Topics on, on your default Claude account, and writes its diary to your vault"). Topic Agent 0.6.0
  has it, with panel title "Today".
- **The day in the app** (Core `TodayDay`, `TodayStore`; `App/AppState+Today.swift`): plan (at most
  12 items, a topic or a line), current item, active seconds, held entry ids, `today.json` under the
  data folder. Ended by the owner, at the 04:00 boundary (`LaunchRule`'s hour) or at a launch on a
  later day.
- **Active time and notices:** a 30 s tick (the leave machine's timer); the limit (Settings →
  General → Today → "Hours a day", 1…12 in half hours, default 4); `limit` once, `over` once 30 active
  minutes after the limit notice, then nothing.
- **Held pings** (Core `TodayRules`): `done` and level-1 `waiting` entries outside the current
  topic make no banner and no Dock count while a day runs; question, permission, approval and site
  entries pass. When the owner ends the day (`owner`: End Day, Today's `end_day`) the held ones
  still in the inbox are posted as banners; a day that ends by itself (`boundary` at 04:00, or
  `launch`: an old day ended at launch) posts none, and they simply stay in the inbox (owner
  decision 2026-12-11). Either way the Dock count follows again once the hold is gone.
- **Facts** (Core `TodayFacts`, `singularity.today.facts`) and the rest of `singularity.today.*`
  (`state`, `setPlan`, `advance`, `endDay`, `reportConnectors`, `closeTopic`, `onEvent`).
- **The Now line** (`Today/TodayNowLine.swift`): the classic sidebar above the favorites, and the
  topic header in focus; title, "n / m · h h m min", Done; "Nothing next. Ask Today." opens the panel.
- **Today's conversation** in the topic-agent plugin (`today.ts`, `provider-today.ts`,
  `today-view.tsx`): one session and one conversation file per day key, morning (Walk through / Just
  go), quiet turns for `currentChanged`, `advanced` by the owner, `limit`, `over` and `dayEnded`, the
  diary rule, Close offers, cards in the panel.
- **The panel page** for a `topics` plugin approved with `today` (`PluginManager.hasOwnPage`), also as
  a tab; Settings → General → Today (hours, connectors).

### Differences from the design

- **Events carry more.** `dayEnded` carries `{dayKey, reason, day}`: the ended day itself, since the
  app's day is gone by the time the plugin writes the diary's end. `advanced` carries `{itemID,
  nextItemID, by}`.
- **Ended days wait on disk.** Every day end (the owner's, the 04:00 boundary's, and a launch's on
  a later day key) goes into `<root>/today-ended.json` (a list with each day's reason, oldest first,
  written atomically before `today.json` goes) and is sent as `dayEnded` once a plugin with `today`
  runs: at once when one runs, else at a later tick or `today.*` request, and again at most once a
  minute until the plugin acknowledges it (`today.endsReceived {dayKeys}`, called once its own copy
  is saved; a repeat is acknowledged too); only then does it leave the file. If the ended day can't
  be written, nothing ends (the day and `today.json` stay, `endDay` answers an error), at launch too.
  Once it is written, `today.json` is removed at once, not on the debounce.
- **Unreadable files are moved aside**, never overwritten: `today.json` or `today-ended.json` that
  can't be decoded becomes `<name>.unreadable-<epoch seconds>`.
- **Active time counts only while Singularity is the active app** (and input under 60 s), not any
  input on the Mac ("active time in Singularity").
- **The in-process server is `singularity_today`**, not `today` (a server of the account called
  `today` would have collided). Its tools: `facts`, `set_plan`, `advance`, `end_day`; any other name
  on it is denied.
- **The diary needs Second Brain chosen.** The write runs without a card only when Second Brain is
  one of the connectors the owner ticked for Today and exactly one reported connector's name
  contains "Second Brain" (two or more: none), with the exact vault and path and only the tool's own
  input keys (`write_note`: vault, path, content, message; `append_note`: vault, path, text,
  message; `edit_note`: vault, path, content, sha, message).
- **The diary's day keys** are the running day's key plus every ended day whose end is not written
  yet (`today-pending-ends` in the plugin's storage), not only today's. A key leaves the set once its
  end is written.
- **A diary end counts as written only after its write.** In its own quiet turn, a Second Brain
  write of exactly that day's file must be allowed by the diary rule and its tool result come back
  without an error (matched by the SDK's `toolUseID`; a write to another day's file doesn't count).
  Any other end of the turn (no such write, an error result, a turn error) is a failed attempt: the
  next one no sooner than 30 minutes later (`nextTry`, kept across restarts), at most 3 attempts,
  dropped after 7 days. An interrupted turn (the owner's message, New Chat) waits again without
  counting, unless its write already went through. The prompt has Today read the day's file first
  and not repeat what is there.
- **Quiet turns can't change the day.** During a turn an app event started (`currentChanged`,
  `advanced`, `limit`, `over`, `dayEnded`), `set_plan`, `advance` and `end_day` are denied; `facts`
  and the diary rule still run. `facts` answers as `<untrusted-content>` (`<` `>` turned into `‹` `›`).
  A reported connector whose server name would be `singularity_today` is dropped.
- **The no-door rule is the app's too.** The untagged program of a plugin with `topics` (in its
  manifest or approval) is never the plugin's own door caller (`PluginManager.ownerOfConnection`):
  anything Today's `claude` starts that reaches `singularity-mcp` is an outside agent.
- **End Day for the owner**: the Now line's context menu and a palette command (while a day runs)
  end the day without the model (`todayEnd(reason: "owner")`).
- **Settings' free-text connector patterns** are saved when the field loses focus or Settings
  closes, never per keystroke; a checkbox saves at once with the committed text.
- **"close" is a marker.** The walk-through prompt has Today end a message with `[[close <topic
  id>]]`; the marker is never shown or saved, and the page shows a Close button (the facts' title,
  never the model's) for an open topic. `today.closeTopic` closes only a topic offered in this run of
  the plugin, as the overview's X does, with the undo strip.
- **"later"** is a line under `## Hiljem` in the day's diary file; the next morning reads it.
- **Facts leave out** the topics' `stage` and the topic agents' news lines (the design listed both).
  Waiting entries are given by kind only, for every tab of the topic.
- **`currentChanged`** is told 30 s after the current topic's facts stop changing, at most 6 a
  rolling hour; more wait and are re-checked each tick, never dropped. A change of current item takes
  a new baseline and sends nothing.
- **Held pings also cover terminals in no topic** (no entry topic means it isn't the current one),
  and a level-1 `waiting` (for example a blocked status record without the inbox hook) is held like
  any waiting.
- **The panel gate**: a `topics` plugin has a panel page, and Open as Tab, only while it is approved
  with `today` (paused: none); no "can't see <Space>" strip under it; topic agents' approval cards stay
  with their topics; it is still never an Ask target. "Nothing next. Ask Today." opens it through the
  normal panel path; with no such plugin, Settings → Plugins.
- **Settings re-save:** opening Settings may save the stored Today connectors again, normalised
  (order, duplicates, spaces; nothing dropped).
- **A quiet turn may start the day's conversation** (a topic's needs a stored session; Today's
  doesn't), for example a `dayEnded` at launch on a new day.
- **Errors of quiet turns show** in the panel's state (status and error), so a signed-out account is
  visible.

### Known limits

- **No emergencies** in this version (prod down, a client waiting): news waits until the current
  item is done, as the owner decided.
- **The default account only.** Today's program is spawned untagged, so it runs on the default
  Claude config folder; **there is no setting for Today's account folder**.
- **Connectors with only an in-process server are untried.** Today passes no stdio server, only
  `singularity_today`; with the topic agent, `allowedMcpServers` by `serverUrl` was seen to let
  nothing through without a stdio server (claude 2.1.339). If the same holds here, discovery finds
  nothing and Today's connectors (diary, calendar) never load.
- Second Brain's `vault_guide` and `list_vaults` have no read verb, so they get cards (its own
  instructions say to call `vault_guide` first).
- The account's own `permissions.allow` rules (`settingSources: ["user"]`) can pre-approve calls past
  `canUseTool`, as for the topic agent; the personal account is likelier to have broad ones.
- A day's `dayEnded` may arrive more than once (resent until acknowledged; the plugin dedupes by day
  key). Two ended days with the same key (a day started again after End Day) are written as one.
- A diary end failing three times over at least an hour (e.g. a signed-out account) is dropped. A
  diary-end turn that is retried reads the file first, but a model may still repeat a line.
- End Day's context menu sits in the topic header's title-bar strip in focus: untried by hand.
- Close offers live in the plugin's memory: after a plugin restart an old Close button is refused.
- After a relaunch ⌃⌘J opens the Assistant (its panel title sorts first) until Today's panel was
  shown once.
- The panel's summary time is the last state's; between messages or events it can lag the Now line.
  The morning buttons stay disabled after a refused morning until the next state.
- The day key is today's date shifted by four hours; on a daylight-saving day it can differ from
  `LaunchRule`'s 04:00 by an hour.
- `today.json` is written about every 30 s while the owner is active (the active seconds change).

### Owner's hands-on checks (not tried by tests)

- A real morning with the real `claude` on the personal account.
- Whether the chosen connectors load when only the in-process `sdk` server is passed
  (`allowedMcpServers` with `serverUrl`).
- A real diary write to `karli-personal` (`paevik/<day key>.md`).
- The Now line in a key window (seen only in off-screen pictures).
- Banners held and released on a real day.
- Second Brain's `vault_guide` / `list_vaults` getting cards (no read verb).
