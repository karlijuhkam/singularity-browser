# Topic terminal events Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When a terminal inside an open topic finishes or needs the owner, the app tells that topic's agent (a third topic event, `terminal`), the agent reads the terminal in a quiet turn and leaves one line of news, and the "done" no longer pings the owner.

**Architecture:** `InboxCenter` reports every `TerminalBoard` row change; `AppState` maps it to a topic (only topics that `mayRunBetweenMessages`), holds it in a pure Core gate (30 s quiet, 12 an hour per topic) and sends `PluginWire.topicEvent` with kind `terminal` through `PluginManager.sendTopicEvent`. `host.ts` hands it to `singularity.topic.onEvent`; the topic-agent plugin runs (or queues) a quiet turn with `TERMINAL_PROMPT`, whose reply is the news line. The inbox's banner and Dock badge skip "done" entries of terminals a topic agent hears.

**Tech Stack:** Swift 6 / SwiftUI / Swift Testing (Core and app tests), TypeScript on Bun (`host.ts`, `Plugins/topic-agent`, `bun test`).

**Spec:** `docs/superpowers/specs/2026-12-10-topic-terminal-events-design.md` (read it first; the topic workspace spec's "As built (plan 2/3)" sections describe the quiet turns this extends).

## Global Constraints

- Gate = `AppState.mayRunBetweenMessages(topic)` (open topic, Topics on, `space.topicAgentBetweenMessages`, not read-only, a `topics` plugin running), checked at offer **and** again at send.
- Only tabs in `AppState.topicTabIDs(topic, spaceID:)`. No herdr child terminals, no terminals outside topics.
- Events only on transitions **into** `done` or `needs_you` (board `.waiting`, any reason).
- Quiet: one event per terminal, sent 30 s after its latest offer (latest state wins); a board change to `.working` withdraws a pending one.
- Cap: 12 sent per topic per rolling hour; the rest are dropped and logged as a count only.
- Quiet turns stay read-only: `quietMayUse` is not changed. The agent never sends to a terminal from an event.
- In the plugin a pending terminal event waits (latest state per terminal), it is never dropped for being busy; it is dropped only when the topic has no stored session or on New Chat.
- Inbox: only `InboxKind.done` of a heard terminal loses its banner and Dock count; its sidebar mark and inbox entry stay. Questions, permissions and waiting entries are unchanged.
- Nothing new is saved; logs carry kinds and counts, never terminal text. Terminal text is untrusted (existing rules).
- Wire values: event `"terminal"`, keys `"terminal"` (tab id, lowercased UUID) and `"state"` (`"done"` | `"needs_you"`).

## Review Focus

- A Claude Code tab that flips done → working → done within seconds (subagents): only one event, 30 s after the last done; `idle` after `done` must not cancel it. (Task 1 tests)
- A tab moved out of the topic, closed, or its topic closed / switch turned off between offer and send: nothing is sent. (Task 3 test `offerIsRecheckedAtSend`)
- `waiting(question)` → `waiting(permission)` is a new `needs_you`; a repeated waiting record with only a new message is not. (Task 1 test)
- A burst (15 terminals done in a minute in one topic): 12 sent, 3 dropped and counted; another topic's budget untouched. (Task 1 test)
- Switch turned off: banners for that Space's topic terminals come back at once (the silencing follows the same gate). (Task 3 test)

---

### Task 1: Core rules and the wire

**Files:**
- Create: `Sources/SingularityCore/Topics/TopicTerminalEvents.swift`
- Modify: `Sources/SingularityCore/Topics/TopicRefreshGate.swift` (`TopicEventKind` gains `terminal`; its doc comment says so)
- Modify: `Sources/SingularityCore/Plugins/PluginWire.swift` (`.topicEvent` gets `terminal: TopicTerminalNote? = nil`; encode/decode; update the case's doc comment)
- Modify: `Sources/SingularityCore/Plugins/PluginProcess.swift:444` only if the pattern needs it
- Test: `Tests/SingularityCoreTests/TopicTerminalEventsTests.swift` (new), `Tests/SingularityCoreTests/TopicCardsTests.swift` (wire)

**Interfaces:**
- Produces:
  - `public enum TopicTerminalState: String, Codable, Sendable { case done; case needsYou = "needs_you" }`
  - `public struct TopicTerminalNote: Codable, Equatable, Sendable { public var tabID: String; public var state: TopicTerminalState; public init(tabID:state:) }`
  - `public enum TopicTerminalEvents { static let quiet: TimeInterval = 30; static let perHour = 12; static func state(before: TerminalBoard.Row?, after: TerminalBoard.Row?) -> TopicTerminalState?; static func announces(_ kind: InboxKind, heardByTopicAgent: Bool) -> Bool }`
  - `public struct TopicTerminalEventGate: Sendable { struct Due: Equatable, Sendable { topic: UUID; tabID: UUID; state: TopicTerminalState }; mutating func offer(topic: UUID, tabID: UUID, state: TopicTerminalState, now: Date); mutating func withdraw(tabID: UUID); mutating func due(now: Date) -> (send: [Due], dropped: Int); var nextDeadline: Date? { get } }`
  - `PluginWire.topicEvent(topic: String, kind: TopicEventKind, lastLook: Date?, terminal: TopicTerminalNote? = nil)`

- [ ] **Step 1: Write the failing tests** in `TopicTerminalEventsTests.swift`:
  - `stateOnlyOnTransitions`: nil→done = `.done`; done→done (new message) = nil; working→waiting(.question) = `.needsYou`; waiting(.question)→waiting(.permission) = `.needsYou`; waiting(.question)→waiting(.question) = nil; done→idle = nil; anything→working = nil.
  - `gateWaitsThirtySecondsAfterLatestOffer`: offer done at t0, offer done again at t+10 → `due(t+39)` empty, `due(t+40)` = one `Due` with `.done`; `nextDeadline` = t+40 before it.
  - `latestStateWins`: offer needsYou t0, done t+5 → one `Due` with `.done` at t+35.
  - `withdrawCancels`: offer t0, `withdraw` t+5 → `due(t+60)` empty, `nextDeadline` nil.
  - `capTwelvePerTopicPerHour`: 15 different tabs of topic A offered at t0 → `due(t+30)` = 12 sent, `dropped == 3`; a tab of topic B at t+31 → sent at t+61; topic A again at t+3631 → sent (window rolled).
  - `announcesOnlyHidesHeardDone`: `.done` + heard → false; `.done` + not heard → true; `.waiting(.question)` + heard → true; `.question([])` + heard → true.
  - In `TopicCardsTests`, `topicTerminalEventTravelsOnTheWire`: encode `.topicEvent(topic: t, kind: .terminal, lastLook: nil, terminal: TopicTerminalNote(tabID: "abc", state: .needsYou))` → JSON has `"event":"terminal"`, `"terminal":"abc"`, `"state":"needs_you"`, `"lastLook":null`; decodes back equal. The existing `left`/`entered` test keeps passing and carries no `terminal`/`state` keys.

- [ ] **Step 2: Run to see them fail**

Run: `source scripts/env.sh && swift test --filter "TopicTerminalEventsTests|TopicCardsTests"`
Expected: build errors (types not defined).

- [ ] **Step 3: Implement** `TopicTerminalEvents.swift` (pure, no clock of its own; the doc comment names the spec), the `TopicEventKind.terminal` case and the wire change. `due` drops over-cap entries (removes them) and counts them; the hour window counts sends per topic with their dates.

- [ ] **Step 4: Run to see them pass**

Run: `source scripts/env.sh && swift test --filter "TopicTerminalEventsTests|TopicCardsTests|TopicRefreshGateTests"`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/SingularityCore Tests/SingularityCoreTests
git commit -m "Topics: terminal event rules and the wire's terminal event"
```

### Task 2: PluginManager and host.ts carry it to the plugin

**Files:**
- Modify: `Sources/Singularity/Plugins/PluginManager.swift:639-655` (`topicEventSink`, `sendTopicEvent`)
- Modify: `Resources/plugin-host/host.ts:39` (header line), `:651` (`TopicEvent` type), `:906-918` (accept `terminal`)
- Test: `Tests/SingularityAppTests/TopicProgramTests.swift` (`EventLog`, `recordEvents`, `topicEventReachesTheHost`)

**Interfaces:**
- Consumes: Task 1's `TopicTerminalNote`, `TopicEventKind.terminal`, wire case.
- Produces: `func sendTopicEvent(_ kind: TopicEventKind, topic: UUID, lastLook: Date?, terminal: TopicTerminalNote? = nil)`; `topicEventSink: ((TopicEventKind, UUID, Date?, TopicTerminalNote?) -> Void)?`; in the plugin, `singularity.topic.onEvent` gets `{ topicID, kind: "terminal", lastLook, terminal: { tabID, state } }` (`left`/`entered` unchanged, no `terminal` key).

- [ ] **Step 1: Extend the test.** `EventLog.events` gains `terminal: TopicTerminalNote?`; `recordEvents` passes it. In `topicEventReachesTheHost` add a third send, `.terminal` for alpha with `TopicTerminalNote(tabID: "11111111-1111-1111-1111-111111111111", state: .done)`, wait for 3, and expect `heard[2] == .object(["topicID": alpha, "kind": "terminal", "lastLook": .null, "terminal": .object(["tabID": "11111111-1111-1111-1111-111111111111", "state": "done"])])`. Add `hostDropsAMalformedTerminalEvent`: a raw `topicEvent` line with `event: "terminal"` and `state: "bogus"` (send through the supervisor as the test file already does for raw lines, or via a `PluginWire` whose note the host rejects) never reaches the handler.

- [ ] **Step 2: Run to see it fail**

Run: `source scripts/env.sh && swift test --filter TopicProgramTests`
Expected: build error on the sink, then the host test fails.

- [ ] **Step 3: Implement.** The manager passes `terminal` into the wire case and the sink. `host.ts` accepts `event === "terminal"` only with a string `terminal` and `state` in `"done" | "needs_you"`, else drops it silently.

- [ ] **Step 4: Run to see it pass**

Run: `source scripts/env.sh && swift test --filter TopicProgramTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/Singularity/Plugins/PluginManager.swift Resources/plugin-host/host.ts Tests/SingularityAppTests/TopicProgramTests.swift
git commit -m "Topics: the terminal event reaches a topic plugin"
```

### Task 3: The app sends it, and the inbox stops pinging for heard "done"

**Files:**
- Modify: `Sources/Singularity/Inbox/InboxCenter.swift:164-168` (call a new hook after the board changed)
- Create: `Sources/Singularity/App/AppState+TopicTerminalEvents.swift`
- Modify: `Sources/Singularity/App/AppState.swift` (stored `topicTerminalGate`, `topicTerminalCheck: Task<Void, Never>?`; wire `inbox.onBoardChange` in init; `installNotifier` at :541-556)
- Modify: `Sources/Singularity/Sidebar/SpaceEditorSheet.swift:47`, the doc comments at `Sources/SingularityCore/Model/Space.swift:53` and `Sources/Singularity/App/AppState+TopicCommands.swift:120`
- Test: `Tests/SingularityAppTests/TopicTerminalEventTests.swift` (new, nested in `AppTests`, starts `MainRunLoopGuard`; reuse `TopicProgramTests`' rig shape: a real `AppState` from `TestAppState`, topics alpha/beta with folders, `terminalHandleOverride = { _ in nil }`, `manager.topicEventSink` recording, `threads.now` from a test clock)

**Interfaces:**
- Consumes: Task 1 (`TopicTerminalEvents`, `TopicTerminalEventGate`), Task 2 (`sendTopicEvent(…, terminal:)`).
- Produces:
  - `InboxCenter.onBoardChange: (_ tabID: UUID, _ before: TerminalBoard.Row?, _ after: TerminalBoard.Row?) -> Void` (`@ObservationIgnored`, default no-op), called only when the row changed.
  - `AppState.topicHearing(tabID: UUID) -> UUID?`: the open topic whose `topicTabIDs` holds the tab and that `mayRunBetweenMessages`; nil otherwise.
  - `AppState.terminalBoardChanged(tabID:before:after:)`: `.working` → `withdraw`; else `TopicTerminalEvents.state` + `topicHearing` → `offer` and (re)schedule one check task for `nextDeadline` + 0.2 s.
  - `AppState.checkTopicTerminalEvents()`: `due(now: threads.now())`; each `Due` is sent only if `topicHearing(tabID) == topic` still, as `plugins.sendTopicEvent(.terminal, topic:, lastLook: topicRefreshGate.lastLook(topic), terminal: TopicTerminalNote(tabID: tabID.uuidString.lowercased(), state:))`; `dropped > 0` is logged as a count; reschedules for the next deadline.

- [ ] **Step 1: Write the failing tests** (status records built the way `ApprovalInboxTests` builds `blocked(...)`; signals go through `state.inbox.terminalSignal(…, foregroundProgram: "claude")`; time moves via the test clock, then `state.checkTopicTerminalEvents()` is called directly):
  - `doneInTopicTerminalIsSentAfterThirtySeconds`: terminal tab in alpha's folder; working then done at t0 → no event at t+29; at t+30 exactly one `(.terminal, alpha, _, TopicTerminalNote(tabID: tab, state: .done))`.
  - `workingAgainWithdraws`: done t0, working t+10 → nothing at t+60.
  - `needsYouIsSent`: blocked/permission record → `.needsYou` after 30 s.
  - `terminalOutsideTopicSendsNothing`: a terminal in no topic folder → no event.
  - `switchOffSendsNothing`: `space.topicAgentBetweenMessages = false` → no event.
  - `offerIsRecheckedAtSend`: done t0, then the tab is moved out of alpha's folder (or alpha closed) at t+10 → nothing at t+30.
  - `heardDoneHasNoBanner`: with `installNotifier` and the fake notification backend: done in alpha's terminal → no `post`, Dock badge count excludes it; a blocked record in the same tab → posted. Switch off, done again in a fresh tab of alpha → posted (banner back).

- [ ] **Step 2: Run to see them fail**

Run: `source scripts/env.sh && swift test --filter TopicTerminalEventTests`
Expected: build errors (new API missing).

- [ ] **Step 3: Implement** the hook in `terminalSignal`, the new extension file, the stored properties, and in `installNotifier`: `onArrival` returns early when `!TopicTerminalEvents.announces(entry.kind, heardByTopicAgent: entry's tab is heard)`; the badge count counts only visible entries that announce. Toggle text: `"Let topic agents work between your messages: leave notes, check for news when you come back, and read a terminal that finishes or needs you"`; update the two doc comments to match.

- [ ] **Step 4: Run to see them pass, plus the neighbours**

Run: `source scripts/env.sh && swift test --filter "TopicTerminalEventTests|TopicProgramTests|ApprovalInboxTests|TopicCommandsTests"`
Expected: PASS (fix any test that matched the old toggle text).

- [ ] **Step 5: Commit**

```bash
git add Sources/Singularity Sources/SingularityCore/Model/Space.swift Tests/SingularityAppTests/TopicTerminalEventTests.swift
git commit -m "Topics: a topic terminal that finishes or needs you tells its agent; heard done stops pinging"
```

### Task 4: The topic agent reads the terminal and leaves news

**Files:**
- Modify: `Plugins/topic-agent/provider-topic.ts:166-172` (add `TERMINAL_PROMPT`)
- Modify: `Plugins/topic-agent/background.ts` (header comment :54-63, `Topic` state, `quietTurn` :879, `topicEvent` :920, `endQuiet` :698, owner-turn `done` path, `stopRun`, New Chat)
- Modify: `Plugins/topic-agent/plugin.json` (bump `version`, so installed copies get Settings → Plugins' Update; no new permission)
- Modify: `CLAUDE.md` (topic agent → "Between the owner's messages": two things → three, the `terminal` event, the 30 s / 12-an-hour rules, the inbox change) and the spec: add an "As built" section listing anything that differs
- Test: `Tests/plugins/topic-agent.test.ts` (the fake's `onEvent` type gains `kind: "terminal"` and `terminal`)

**Interfaces:**
- Consumes: Task 2's event shape `{ topicID, kind: "terminal", lastLook, terminal: { tabID, state } }`.
- Produces: `export function TERMINAL_PROMPT(events: Array<{ tabID: string; state: "done" | "needs_you" }>): string`; in background, `topic.terminalEvents: Map<string, "done" | "needs_you">` and `drainTerminalEvents(topic)`.

`TERMINAL_PROMPT` text (exact; one line per event, `finished` for done, `is waiting for the owner` for needs_you):

```
[Singularity: terminals in this topic changed:
- <tabID> finished
- <tabID> is waiting for the owner
Read each with topic_read_terminal. With topic_update set next (the one next step) and a badge of 1 on each of those tabs; change left_off only if where things stand changed. Do not send anything to any terminal. Then reply with one short line for the owner, in their language: what happened and the next step. If nothing is worth telling, reply with exactly -]
```

- [ ] **Step 1: Write the failing tests:**
  - `terminalEventRunsQuietTurn`: a topic with a stored session, idle → event → its run resumes the session and is sent exactly `TERMINAL_PROMPT([{ tabID, state: "done" }])`; the reply posts `{ type: "news", text }`; nothing goes into the messages; a reply of `-` posts nothing.
  - `terminalEventWaitsWhileAnswering`: owner turn answering → event, then a second event for the same tab with `needs_you` → nothing sent yet; the turn's `done` → one quiet turn with `TERMINAL_PROMPT([{ tabID, state: "needs_you" }])`.
  - `terminalEventsCombine`: two tabs pending behind a quiet `entered` turn → after it ends, one prompt listing both, in arrival order.
  - `terminalEventWithoutSessionIsDropped`: no stored session → nothing runs, nothing kept.
  - `newChatClearsPendingTerminalEvents`.
  - `aMalformedTerminalEventIsIgnored`: missing `terminal`, bad state, or a `tabID` that is not a UUID → nothing.
  - `terminalQuietTurnIsReadOnly`: its `topic_send` is denied (reuses `quietMayUse`; assert as the existing quiet `topic_send` test does).

- [ ] **Step 2: Run to see them fail**

Run: `Vendor/bun/bun test Tests/plugins/topic-agent.test.ts`
Expected: the new tests FAIL.

- [ ] **Step 3: Implement.** `topicEvent` accepts `terminal` (no `left` side effects: no `setLastLook`, no news clear), records into `terminalEvents` (latest state per tab, insertion order kept), then calls `drainTerminalEvents`. `drainTerminalEvents` runs only under the same conditions `topicEvent` uses today for a quiet turn (session, not answering, no quiet turn, no cards, not discovering/starting, a free slot without stopping a busy run); it takes all pending events into one `quietTurn(topic, "terminal", TERMINAL_PROMPT(list))`. Call it after `endQuiet`, after an owner turn's `done` (once nothing else goes), and for every topic after any `stopRun` frees a slot. `endQuiet` posts the news line for `"terminal"` as for `"entered"`. New Chat and a dropped session clear `terminalEvents`. Update the header comment ("Quiet turns": three events).

- [ ] **Step 4: Run the plugin tests and the whole gate**

Run: `Vendor/bun/bun test Tests/plugins/topic-agent.test.ts && scripts/test.sh`
Expected: PASS (run unlocked: see the WebKit-wedge note in memory).

- [ ] **Step 5: Commit**

```bash
git add Plugins/topic-agent Tests/plugins/topic-agent.test.ts CLAUDE.md docs/superpowers/specs/2026-12-10-topic-terminal-events-design.md
git commit -m "Topic agent: a quiet turn reads a terminal that finished or needs you"
```
