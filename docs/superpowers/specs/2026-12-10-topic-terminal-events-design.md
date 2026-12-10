# Topic terminal events: design (short)

Date: 2026-12-10. Status: **approved by the owner 2026-12-10.** Lines marked **owner** are the
owner's; the rest are the writer's calls, approved with the design. Read with the topic workspace
spec (`2026-12-07-topic-workspace-design.md`, its "As built" sections first).

## Why
- **owner:** focus breaks when a terminal signals "done" and the owner jumps elsewhere. Today the
  owner is the router: terminal → owner (banner, sidebar mark, Dock) → owner retells it to the topic
  agent. Signals should go to the agents first, and reach the owner digested, at the right moment.
- This is the first piece of the global agent ("Today", approach A: a special conversation inside
  the topic-agent plugin, on the personal account; own design later). It needs topic agents that
  already know what their terminals did.
- **owner (accounts):** the personal account may see everything, gwb included; a gwb account must
  never get the owner's own things (cost to the employer). Topic agents stay on their Space's
  account, so a gwb terminal's event is paid by gwb.

## Goals
- When a terminal tab inside an open topic changes on `TerminalBoard` to **done** (Claude Code's
  `Stop`, a status record *done*) or **needs you** (held question, permission, *blocked*), the app
  sends the topic's plugin a third topic event, `terminal`, through `PluginManager.sendTopicEvent`
  (`PluginWire.topicEvent`), with the topic, the terminal's tab id and the new state.
- The plugin runs a **quiet turn** (`TERMINAL_PROMPT`): read that terminal
  (`topic_read_terminal`), update the topic file with `topic_update` (`next`, "Where I left off"),
  set a badge on the terminal's pill, and answer one line ("tests finished: 3 failed; next: X",
  or `-`). The line is the stream page's news banner: seen at once when the owner is in the topic,
  waiting there otherwise.
- **Inbox:** a topic terminal's **done** no longer makes a banner or a Dock badge (it goes to the
  agent); the sidebar's green check and the inbox entry stay. **Needs you** is unchanged (only the
  owner can answer it).

## Non-goals
- No acting: quiet turns stay read-only (`quietMayUse` unchanged); sending to a terminal stays an
  answer to the owner's own message. Proposals the owner confirms ("A looks done, take B?") come
  with "Today".
- Not for herdr child terminals, terminals in no topic, or topics in Spaces with Topics off.
- No new watching: the event comes from signals the board already gets; nothing polls screens.

## Anti-goals
- A new ping that pulls the owner away (the opposite of the why).
- A lost "done": if it can't run now it waits, it is not dropped.

## Rules (writer's calls)
- Same gate as `left`/`entered`: `mayRunBetweenMessages` (open topic, Topics on, the Space's
  `topicAgentBetweenMessages` switch, not read-only, a `topics` plugin running). The switch's text
  widens to say terminals too ("…and read their terminals when one finishes or needs you").
- Only terminals in the topic's scope (`topicTabIDs`). Only transitions *into* done / needs you.
- Debounce per terminal: one event per 30 s (the latest state wins). Per topic at most 12 an hour;
  past that, events are dropped and logged by kind and count only.
- In the plugin: when a turn, quiet turn, card or start is under way, keep the **latest event per
  terminal** and run it when the topic is free (never stop a busy run for it). The owner still
  comes first (an owner message interrupts a quiet turn as today). A stored session is needed, as
  for the other quiet turns.
- Nothing saved beyond what `topic_update` writes; the app logs kind and counts, never screen text.
- Everything read from the terminal stays untrusted (as for every topic card and tool).

## Approaches (picked: A)
- A, events through the existing topic-event path into a quiet turn (picked: reuses the gate,
  queue, prompts and news banner that plan 3 built).
- B, a skill/hook inside each terminal that tells the topic agent (owner's first idea): rejected,
  the app already has the signal for every agent the inbox sees, with no setup per terminal.
- C, the topic agent polls `topic_terminals`: rejected, costs turns while nothing happens.

## Left to the builder
Prompt wording, the badge count, where the debounce lives (Core rule + test), the exact inbox
change (`InboxNotifier` / `Inbox` rule for "done in a topic terminal"), CLAUDE.md's topic-agent
lift updated to name the third event.

## As built (2026-12-10; overrides the above where they differ)
- **App.** Core `TopicTerminalEvents` (`state(before:after:)`: into done, or into waiting / a new
  reason for waiting; `announces`) and `TopicTerminalEventGate` (one entry per tab, 30 s after the
  latest offer, 12 a rolling hour per topic); `AppState+TopicTerminalEvents` feeds it from
  `InboxCenter.onBoardChange`, withdraws a waiting change when the terminal works again, its row
  goes, or the owner looks at or goes to the tab, and sends (`PluginManager.sendTopicEvent(.terminal, …)`, the tab id as a lower-case UUID)
  only if the same topic still hears the tab at send time. The switch's text is "Let topic agents
  work between your messages: leave notes, check for news when you come back, and read a terminal
  that finishes or needs you".
- **Plugin** (Topic Agent 0.5.0). `TERMINAL_PROMPT` as in the plan, one line per terminal. A
  `terminal` event with no `terminal`, a state other than `done` / `needs_you`, or a tab id that
  isn't a UUID is ignored (the id goes into the prompt as it is). It has none of `left`'s side
  effects (no last look written, the news line not cleared). Events wait in `terminalEvents` (latest
  state per tab, first-arrival order) and leave it only as their prompt is sent, so a terminal turn
  that gives way to the owner's message before it was sent keeps them for after the owner's turn.
  They are drained after any topic's quiet or owner turn ends (this topic's first; another topic's
  may then take the least recently used idle run's slot, the existing rule) and (one microtask later)
  for every topic whenever a run is stopped. A terminal turn the owner interrupts, or whose run is
  stopped to make room for the owner's, puts the events it took back in front (a tab with a newer
  state keeps the newer one); one that ends with an error does not (that would retry a signed-out
  account forever). A topic without a stored session keeps none; New Chat and a forgotten session
  (resume failed) clear them. The reply is the news line, as for `entered`.
- **The news line is kept** (controller ruling): the latest `{ text, at }` in the plugin's storage
  (`news:<topic id>`), posted with every hello, so a page opened later (or after a restart) shows a
  line a terminal turn left while the topic had no page. A `left` event and New Chat clear it; a
  refresh answering `-` leaves it. The page's ✕ sends `dismissNews`, which clears it for that page's
  own topic (taken from the page's tab id, never from the payload), so no later hello shows it.
- **Known behaviours.**
  - The hourly cap counts an event when it falls due, before the send-time re-check: one dropped
    there (topic closed, switch off, tab moved) still uses a slot of that hour.
  - A heard "done" made no banner; if the Space's switch is turned off afterwards, the entry counts
    on the Dock badge again (no late banner is sent).
  - Closing a terminal tab withdraws its waiting event (its board row goes).
  - Events taken into a terminal turn are lost only when that turn ends with an error.
  - An owner turn's end drains every topic at once, so that topic's warm run, now the least recently
    used idle one, may be stopped at once to serve another topic's waiting terminal event; the
    owner's next message there then resumes the session in a new (cold) run.
  - A terminal turn whose start is refused because another start took the slot meanwhile keeps its
    events (they were not taken); they wait until the next event, turn end or stopped run.
  - **Looked at is not told.** A change is not offered while the owner looks at the terminal (the
    inbox's own `InboxRules.isLookedAt`: app active, window key, tab on screen); one still waiting
    is withdrawn then, and when the owner goes to the tab (`InboxCenter.wentToTerminal`, through
    `onWentToTerminal`). Such a "done" makes no inbox entry either (the inbox's rule on arrival), so
    no banner is missed.
  - **A done no turn reports leaves a fixed news line** instead of being lost: a `terminal` event
    for a topic with no stored session runs no turn and sets "A terminal finished." (done) or
    "A terminal is waiting for you." (needs_you; it wins, also over a "finished" line already
    shown); a terminal turn that ends with an error does the same for the events it took.
  - **A heard done can still go unannounced and untold (rare):** one dropped by the 12-an-hour cap,
    or by the send-time re-check (topic closed, switch off, tab moved), made no banner and reaches
    no agent; its inbox entry and the sidebar's check stay.
  - An `entered` refresh's reply (other than `-`) replaces a terminal turn's news line.
  - A `left` arriving while a terminal turn runs gets no quiet turn (as any quiet turn while
    another runs); the app's own "Where I left off" is still written and the news line cleared.
  - A tab that reports only bells or notifications (no status records) shows on the board as
    waiting, so the agent is told it "is waiting for the owner".
  - **The gate is checked when the app sends, not when a waiting event runs.** The plugin may hold an
    event until the topic is free; the turn then runs even if the Space's switch went off or the
    Space went read-only meanwhile (the door then refuses `topic_update`; reads still run).
