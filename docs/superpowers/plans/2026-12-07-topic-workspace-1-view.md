# Topic workspace, plan 1 of 3: topics and the topic view (no agent) — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A window can switch from classic to **topics mode**: the sidebar lists the Space's topics (threads with `topic: true`) grouped by who holds them, and entering one shows the topic view — header, strip of the topic's items, a stream column and a stage that shows one item live — with instant switching that keeps each topic's place.

**Architecture:** A topic is a thread file plus its sidebar folder (spec "Topic"). Pure rules go in `SingularityCore/Topics/` (which threads are topics, groups, the strip, per-topic view memory); the window's mode and selected topic go in `BrowserWindowState`; the view is a new per-window layout in `MainView`, like the overview. The stage hosts the selected item's existing tab view (`WebViewRegistry` / `TerminalRegistry`), so the live view moves, nothing is duplicated. The stream column is a slot (`TopicStreamSlot`) that plan 2 fills with the topic agent's plugin page; plans 1 and 2 ship together, so the owner never sees the topic view without the agent.

**Tech Stack:** Swift 6, SwiftUI + AppKit, Swift Testing; no new dependencies.

**Spec:** `docs/superpowers/specs/2026-12-07-topic-workspace-design.md` (approved 2026-12-07). Plans 2 (topic agent) and 3 (assembly, leave and refresh, one-off pages, herdr-core, inbox hook per account) follow.

## Global Constraints

- Read `CLAUDE.md` first; its rules hold (boring Swift, comments on non-obvious AppKit/WebKit, Core has no AppKit).
- Topic view is "a per-window mode (like the overview); not a tab type".
- "Classic mode is fully kept; nothing a classic user relies on changes." A window defaults to classic.
- "Topic mode is its own per-Space switch ("Topics", off by default, in Edit Space)."
- "A live web or terminal view can be in only one place (`HostedView`)"; the live view is always on the stage.
- Thread files: only our keys are written; every other line kept byte for byte; `sources` is a `## Sources` body section, never a frontmatter list.
- Smooth movement: "the new topic is drawn within one frame budget of ~100 ms, no blank or reload flash", and keeps "each topic's stage item, stream scroll position and draft".
- Tests: no shell, no `TerminalSession`, no `claude`, never make a window key; app suites nested in `AppTests` with `MainRunLoopGuard`; `TestAppState.make(root:)` / `shutDown`.
- Build/test: `source scripts/env.sh` then `scripts/test.sh` (or `swift test --filter <Suite>`).

## Review Focus

1. **A topic's thread file changes on disk while it is open** (phone, Obsidian, `## Sources` edited by hand): the view follows the new title/holder without losing the stage or draft — test in Task 6 (`topicFollowsOutsideEdit`).
2. **A topic's folder is deleted or moved in classic mode**: the topic shows in no group and entering it is refused with a line, not a crash or an empty stage — test in Task 3 (`topicWithMissingFolderIsNotListed`) and Task 6 (`enterTopicWithoutFolderRefuses`).
3. **The same topic entered in two windows**: the stage item obeys "one place per tab" — the front window has it live, the other shows the item's card/snapshot placeholder — test in Task 6 (`stageInTwoWindowsFollowsFront`).
4. **Topics mode on a Space with Topics off or no topics**: the window shows the Space's classic layout (switch off) or the empty state with the "New topic" field (no topics) — test in Task 7 (`modeFallsBackToClassicWhenSpaceIsOff`, `emptySpaceShowsNewTopicField`).
5. **Closing a topic whose folder has a running terminal**: asks first, like closing a tab with a running program — test in Task 6 (`closeTopicAsksForRunningTerminal`).

---

### Task 1: Thread file — `topic`, `stage` keys and the `## Sources` section

**Files:**
- Modify: `Sources/SingularityCore/Threads/ThreadFile.swift` (ThreadKey, ThreadFile, ThreadPatch, Doc)
- Test: `Tests/SingularityCoreTests/ThreadFileTests.swift`

**Interfaces:**
- Produces: `ThreadKey.topic` (`"topic"`), `ThreadKey.stage` (`"stage"`), appended after `.captured`; `ThreadFile.sources: [String]` (lines of the `## Sources` section, each trimmed, a leading `- ` removed, empty lines dropped); `ThreadFile.sourcesHeading = "## Sources"`; `ThreadPatch.sources: [String]?` (nil = leave as is; written as `- <line>` lines; the section is created before `## Where I left off` when missing, or at the end).

- [ ] **Step 1: Write the failing tests**

```swift
@Test func readsTopicAndStage() {
    let f = ThreadFile(text: "---\nid: x\ntopic: true\nstage: 6F9619FF-8B86-D011-B42D-00C04FC964FF\n---\n# PLAT-451\n")
    #expect(f.fields[.topic] == "true")
    #expect(f.fields[.stage] == "6F9619FF-8B86-D011-B42D-00C04FC964FF")
}
@Test func readsSourcesSection() {
    let f = ThreadFile(text: "---\nid: x\n---\n# T\n\n## Sources\n- PLAT-451\n-   https://bitbucket.org/x/pr/3004 \n\n## Where I left off\nnote\n")
    #expect(f.sources == ["PLAT-451", "https://bitbucket.org/x/pr/3004"])
    #expect(f.leftOff == "note")
}
@Test func patchWritesSourcesBeforeLeftOffAndKeepsOtherLines() {
    let text = "---\nid: x\n---\n# T\nmy own line\n\n## Where I left off\nnote\n"
    let out = ThreadFile.apply(ThreadPatch(sources: ["PLAT-451", "slack link"]), to: text)!
    #expect(out == "---\nid: x\n---\n# T\nmy own line\n\n## Sources\n- PLAT-451\n- slack link\n\n## Where I left off\nnote\n")
}
@Test func patchReplacesExistingSources() {
    let text = "---\nid: x\n---\n# T\n\n## Sources\n- old\n"
    #expect(ThreadFile.apply(ThreadPatch(sources: ["new"]), to: text) == "---\nid: x\n---\n# T\n\n## Sources\n- new\n")
}
@Test func emptyPatchStillLeavesTextUnchanged() {
    let text = "---\nid: x\ntopic: true\n---\n# T\n\n## Sources\n- a\n"
    #expect(ThreadFile.apply(ThreadPatch(), to: text) == text)
}
```

- [ ] **Step 2: Run** `swift test --filter ThreadFileTests` — Expected: FAIL (`topic`, `sources` not defined).
- [ ] **Step 3: Implement** the keys, `sources` parsing and patching in `ThreadFile.swift`, reusing how `leftOffRange` finds a `## ` section (a section ends at the next `## ` heading or end of file). Keep `apply`'s "unchanged on empty patch" rule.
- [ ] **Step 4: Run** `swift test --filter ThreadFileTests` — Expected: PASS (all old tests too).
- [ ] **Step 5: Commit** `git commit -m "Threads: topic and stage keys, the Sources section"`

### Task 2: Space and window settings for topics

**Files:**
- Modify: `Sources/SingularityCore/Model/Space.swift`, `Sources/SingularityCore/Model/BrowserWindow.swift`, `Sources/SingularityCore/Model/BrowserTab.swift`
- Test: `Tests/SingularityCoreTests/BrowserWindowTests.swift`, `Tests/SingularityCoreTests/SpaceTopicsTests.swift` (new)

**Interfaces:**
- Produces:
  - `Space.topicsEnabled: Bool` (default false), `Space.claudeConfigFolder: String?` (nil = default account), `Space.topicConnectors: [String]` (MCP server names; default `[]`; used by plan 2) — decoded with `decodeIfPresent` like `projects`.
  - `public enum WindowMode: String, Codable, Sendable { case classic, topics }`; `BrowserWindowState.mode: WindowMode` (default `.classic`), `BrowserWindowState.selectedTopicIDs: [UUID: UUID]` (Space id → thread id; written as `{"<space id>": "<thread id>"}` like `selectedTabIDs`).
  - `BrowserTab.isOneOff: Bool` (default false; plan 3 drops them; here only shown dashed and "Keep" clears it).

- [ ] **Step 1: Write the failing tests**

```swift
@Test func oldSpaceJSONDecodesWithTopicsOff() throws {
    let s = try JSONDecoder().decode(Space.self, from: Data(#"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"W","slug":"w","colorHex":"#000000"}"#.utf8))
    #expect(s.topicsEnabled == false && s.claudeConfigFolder == nil && s.topicConnectors.isEmpty)
}
@Test func spaceTopicSettingsRoundTrip() throws {
    var s = Space(name: "gwb", slug: "gwb", colorHex: "#000000")
    s.topicsEnabled = true; s.claudeConfigFolder = "~/.claude-gwb"; s.topicConnectors = ["claude.ai Slack"]
    let back = try JSONDecoder().decode(Space.self, from: JSONEncoder().encode(s))
    #expect(back.topicsEnabled && back.claudeConfigFolder == "~/.claude-gwb" && back.topicConnectors == ["claude.ai Slack"])
}
@Test func windowModeDefaultsToClassicAndRoundTrips() throws {
    let old = try JSONDecoder().decode(BrowserWindowState.self, from: Data(#"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","selectedTabIDs":{},"sidebarHidden":false,"showsOverview":false}"#.utf8))
    #expect(old.mode == .classic && old.selectedTopicIDs.isEmpty)
    let space = UUID(), topic = UUID()
    var w = BrowserWindowState(); w.mode = .topics; w.selectedTopicIDs = [space: topic]
    let back = try JSONDecoder().decode(BrowserWindowState.self, from: JSONEncoder().encode(w))
    #expect(back.mode == .topics && back.selectedTopicIDs[space] == topic)
}
@Test func oneOffDefaultsFalse() throws { /* decode a BrowserTab JSON without the key → isOneOff == false */ }
```

- [ ] **Step 2: Run** `swift test --filter "BrowserWindowTests|SpaceTopicsTests"` — Expected: FAIL.
- [ ] **Step 3: Implement** the fields, init parameters with defaults, `CodingKeys` and tolerant decoding.
- [ ] **Step 4: Run** the same filter, then the whole Core suite — Expected: PASS.
- [ ] **Step 5: Commit** `git commit -m "Topics: Space, window and tab settings"`

### Task 3: TopicRules — which threads are topics, their groups and the strip

**Files:**
- Create: `Sources/SingularityCore/Topics/TopicRules.swift`
- Test: `Tests/SingularityCoreTests/TopicRulesTests.swift`

**Interfaces:**
- Consumes: `ThreadSummary`, `ThreadRules.state`, `ThreadFacts`, `TerminalBoard.Row`, `Space`, Task 1–2 fields.
- Produces:
  - `public enum TopicGroupKind: CaseIterable, Sendable { case waitingOnYou, agentWorking, waitingOnOthers }` (this order in the sidebar).
  - `public struct TopicGroup: Equatable, Sendable { kind: TopicGroupKind; topics: [ThreadSummary] }`.
  - `TopicRules.isTopic(_ t: ThreadSummary) -> Bool` — `fields[.topic]` trimmed, lowercased == `"true"` and status not closed.
  - `TopicRules.topics(in space: Space, threads: [ThreadSummary]) -> [ThreadSummary]` — topics whose pointer is `.resolved(space.id, folderID)` with a folder that exists in `space.folders`.
  - `TopicRules.groups(_ topics: [ThreadSummary], space: Space, facts: ThreadFacts) -> [TopicGroup]` — state via `ThreadRules.state`: `.needsYou`, `.mine` → waitingOnYou; `.agentWorking`, `.agent` → agentWorking; `.waitingOn` → waitingOnOthers. Within a group: waitingOnYou needs-you first then oldest move first; others newest move first (`ThreadRules.lastMove`). Empty groups omitted.
  - `public struct TopicItem: Equatable, Sendable { tabID: UUID; kind: TabKind; title: String; isOneOff: Bool; board: TerminalBoard.Row? }`
  - `TopicRules.strip(folderID: UUID, space: Space, board: [UUID: TerminalBoard.Row]) -> [TopicItem]` — tabs of the folder and its subfolders (`ThreadRules.tabs(inFolder:of:)`) in sidebar order, kept items first, one-off items last; `.home` tabs left out.
  - `TopicRules.firstStage(stage: UUID?, items: [TopicItem]) -> UUID?` — `stage` if it is an item, else the first non-one-off item, else nil.

- [ ] **Step 1: Write the failing tests** — at least: `topicWithMissingFolderIsNotListed`, `closedTopicIsNotListed`, `plainThreadIsNotATopic`, `groupsByHolder` (holder me → waitingOnYou, other → waitingOnOthers, agent with a working terminal → agentWorking), `needsYouLeadsWaitingOnYou`, `stripPutsOneOffLastAndSkipsHome`, `firstStageFallsBackToFirstKeptItem`. Build Spaces/threads like `ThreadRulesTests.world()`.
- [ ] **Step 2: Run** `swift test --filter TopicRulesTests` — Expected: FAIL.
- [ ] **Step 3: Implement** `TopicRules` as a caseless `public enum` of pure functions.
- [ ] **Step 4: Run** — Expected: PASS.
- [ ] **Step 5: Commit** `git commit -m "Topics: rules for topics, groups and the strip"`

### Task 4: TopicMemory — each topic's place and back/forward

**Files:**
- Create: `Sources/SingularityCore/Topics/TopicMemory.swift`
- Test: `Tests/SingularityCoreTests/TopicMemoryTests.swift`

**Interfaces:**
- Produces:
  - `public struct TopicPlace: Equatable, Sendable { stageTabID: UUID?; stageOpen: Bool; draft: String; scrollAnchor: String? }` (`scrollAnchor` is an opaque id the stream page gives; plan 2 fills it).
  - `public struct TopicMemory: Sendable` with `places: [UUID: TopicPlace]` and per-window history: `mutating func visit(_ topicID: UUID, window: UUID)`, `func canGoBack(window:) / canGoForward(window:) -> Bool`, `mutating func back(window:) -> UUID?`, `mutating func forward(window:) -> UUID?`, `mutating func forget(_ topicID: UUID)` (closed topic: out of places and every history). History is capped at 50, visiting the current topic again adds nothing, visiting after going back drops the forward part (browser rule).
- In memory only (spec: nothing new on disk beyond the thread's `stage`).

- [ ] **Step 1: Write the failing tests** — `backAndForwardLikeABrowser`, `visitingSameTopicTwiceAddsNothing`, `historyIsCappedAt50`, `forgetRemovesFromEveryWindow`, `placeKeepsDraftAndStage`.
- [ ] **Step 2: Run** `swift test --filter TopicMemoryTests` — Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** — Expected: PASS.
- [ ] **Step 5: Commit** `git commit -m "Topics: per-topic place and back/forward"`

### Task 5: Making a topic file

**Files:**
- Modify: `Sources/SingularityCore/Threads/CaptureRules.swift` (or create `Sources/SingularityCore/Topics/TopicFile.swift` if `contents` can't take the extra key cleanly)
- Modify: `Sources/Singularity/Threads/ThreadCenter.swift`
- Test: `Tests/SingularityCoreTests/CaptureRulesTests.swift`, `Tests/SingularityAppTests/ThreadCenterTests.swift`

**Interfaces:**
- Produces:
  - `CaptureRules.contents(line:place:id:now:timeZone:topic: Bool = false)` — with `topic: true` adds `topic: true` to the frontmatter and leaves out `captured` (a topic is placed, not a captured line). Requires a place with a folder; returns nil otherwise.
  - `ThreadCenter.createTopic(line: String, place: CapturePlace) -> CaptureOutcome` — like `capture`, same file naming, never the pending folder for a topic (returns `.nothing` when the folder can't be written; the caller shows the line).

- [ ] **Step 1: Write the failing tests** — Core: `topicContentsHasTopicKeyAndNoCaptured`, `topicContentsNeedsAFolder`. App: `createTopicWritesFileInThreadsFolder` (temp root; the scan lists it and `TopicRules.isTopic` is true).
- [ ] **Step 2: Run** `swift test --filter "CaptureRulesTests|ThreadCenterTests"` — Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** — Expected: PASS.
- [ ] **Step 5: Commit** `git commit -m "Topics: make a topic's thread file"`

### Task 6: AppState+Topics — mode, entering, making, closing, the stage

**Files:**
- Create: `Sources/Singularity/App/AppState+Topics.swift`
- Modify: `Sources/Singularity/App/AppState.swift` (a `topicMemory: TopicMemory` property; `WindowLayout.reconcile` callers unchanged), `Sources/Singularity/App/AppState+Windows.swift`
- Test: `Tests/SingularityAppTests/TopicStateTests.swift` (new, nested in `AppTests`)

**Interfaces:**
- Consumes: Tasks 1–5; `createFolder(named:inside:)`, `mutateSpace`, `showTab(_:in:)`, `ThreadCenter.close`, `ThreadCenter.apply`, the existing tab-close question for running programs.
- Produces (all `@MainActor` on `AppState`):
  - `func windowMode(in windowID: UUID?) -> WindowMode` — `.topics` only when the record says so **and** the shown Space has `topicsEnabled`; else `.classic`.
  - `func setWindowMode(_ mode: WindowMode, in windowID: UUID?)`
  - `func topicGroups(in windowID: UUID?) -> [TopicGroup]`
  - `func selectedTopic(in windowID: UUID?) -> ThreadSummary?`
  - `func enterTopic(_ id: ThreadSummary.ID, in windowID: UUID?) -> EnterTopicResult` (`enum EnterTopicResult { case entered, noFolder, notATopic }`) — saves the place of the topic being left, records `visit`, selects the stage tab (`TopicRules.firstStage(stage: place?.stageTabID ?? fields[.stage], …)`) as the window's selected tab so the existing one-place rules apply, stamps `moved` like `goToThread`.
  - `func topicBack(in:)`, `func topicForward(in:)`
  - `func putOnStage(_ tabID: UUID, in windowID: UUID?)`, `func closeStage(in:)` — stage open/closed lives in `TopicPlace.stageOpen`; the selected tab stays the stage item.
  - `func makeTopic(line: String, in windowID: UUID?) -> ThreadSummary.ID?` — creates a folder named after the cleaned line (`CaptureRules.clean`, cut to 60) in the shown Space, then `createTopic` with that place; enters it when the scan lists it.
  - `func makeTopic(fromFolder folderID: UUID, in spaceID: UUID)` and `func makeTopic(fromThread id: ThreadSummary.ID)` (adds `topic: true`; a thread without a folder gets one named after its title).
  - `func closeTopic(_ id: ThreadSummary.ID) -> Task<Void, Never>?` — asks first when a terminal in the folder has a program in front (reuse the close-tab question), then `ThreadCenter.close`, closes the folder's tabs, `topicMemory.forget`.
  - `func keepOneOff(_ tabID: UUID)` — clears `isOneOff`.

- [ ] **Step 1: Write the failing tests** — `modeIsClassicByDefault`, `modeNeedsSpaceSwitch`, `enterTopicSelectsStageAndRecordsVisit`, `enterTopicWithoutFolderRefuses`, `switchingKeepsEachTopicsStageAndDraft`, `backForwardBetweenTopics`, `makeTopicCreatesFolderAndFile`, `makeTopicFromFolderAddsKey`, `closeTopicAsksForRunningTerminal` (fake terminal handle with a program in front), `closeTopicClosesFolderTabsAndForgets`, `topicFollowsOutsideEdit` (rewrite the file's heading on disk, rescan, title changes, place kept), `stageInTwoWindowsFollowsFront` (two window records, same topic; after `WindowLayout.reconcile` only the front window has the stage tab selected).
- [ ] **Step 2: Run** `swift test --filter TopicStateTests` — Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** — Expected: PASS; then `scripts/test.sh` — Expected: PASS.
- [ ] **Step 5: Commit** `git commit -m "Topics: app state for entering, making and closing topics"`

### Task 7: The topic view and topic sidebar

**Files:**
- Create: `Sources/Singularity/Topics/TopicView.swift` (header + strip + stream column + stage), `Sources/Singularity/Topics/TopicStrip.swift`, `Sources/Singularity/Topics/TopicSidebar.swift`, `Sources/Singularity/Topics/TopicStreamSlot.swift`
- Modify: `Sources/Singularity/App/MainView.swift` (`browser(windowWidth:)`: overview, else topics layout when `windowMode == .topics`, else `sidebarAndPage`)
- Test: `Tests/SingularityAppTests/TopicViewTests.swift`

**Interfaces:**
- Consumes: Task 6.
- Layout (spec "Topic view", mockup `teema-hybriid-v2.html` option A):
  - Header row: `<Space> › <title>`, right side "waiting on: you / <name> / agent" from holder/waiting-on.
  - Strip under the header: one pill per `TopicItem`; page pill = favicon + title (cut to 40); terminal pill = state dot (accent working, orange waiting, grey otherwise) + title; one-off = dashed border with a "Keep" button on hover; a pill click calls `putOnStage`. A "+" at the end opens the palette in the topic (new tabs from it land in the topic folder; mark `isOneOff` only for pages opened from a link elsewhere — plan 3; here every new tab is kept).
  - Body: stage closed → stream column full width; stage open → stream column 40% (min 320 pt) | stage. The stage hosts the selected tab exactly as `ContentArea` hosts a lone tab (reuse its pane view; no new hosting code). A close button on the stage calls `closeStage`.
  - Stream column: `TopicStreamSlot(topicID:)`, a view plan 2 Task 5 fills with the topic agent's page. Until then it draws only the topic's "Where I left off" (`Text(verbatim:)`, cleaned) so the view is testable; it is never released on its own (plans 1 and 2 ship together).
  - Sidebar: Space rail unchanged; the tab list's place shows `TopicSidebar`: a "New topic" field at the top (Return → `makeTopic`), then groups "Waiting on you · n", "Agent working · n", "Waiting on others · n", each collapsible; only "Waiting on you" is open by default. Collapsed state per group lives in `AppSettings` (`collapsedTopicGroups: [String]`), so it is the same in every window.
  - Animations: entering a topic and stage open/close use one `.easeInOut(duration: 0.18)`; no animation when Reduce Motion is on.
  - Empty state (Space with Topics on and no topics): the New topic field centred with one line "Write a ticket, a PR link or a few words."
- [ ] **Step 1: Write the failing tests** — `modeFallsBackToClassicWhenSpaceIsOff`, `emptySpaceShowsNewTopicField`, `stripListsItemsAndOneOffLast`, `pillClickPutsOnStage`, `stageCloseShowsFullWidthStream`, `collapsedGroupsPersistInSettings`. Use the off-screen render pattern of `OverviewTests`; add `SG_TOPIC_SNAPSHOT=<file.png>` writing light and dark pictures of a topic with three pills and the stage open.
- [ ] **Step 2: Run** `swift test --filter TopicViewTests` — Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** — Expected: PASS. Then `SG_TOPIC_SNAPSHOT=/private/tmp/topic.png swift test --filter TopicViewTests/snapshot` and look at the picture.
- [ ] **Step 5: Commit** `git commit -m "Topics: the topic view and sidebar"`

### Task 8: Commands, keys, palette and Edit Space

**Files:**
- Modify: `Sources/Singularity/App/Commands.swift`, `Sources/Singularity/Palette/PaletteItem.swift`, the Edit Space editor (`Sources/Singularity/Sidebar/` — `SpaceFields` / the editor that shows Projects), `Sources/Singularity/Sidebar/` folder context menu, `Sources/Singularity/Threads/OverviewDetail.swift`
- Test: `Tests/SingularityAppTests/TopicCommandsTests.swift`

**Interfaces:**
- View menu: "Topics" / "Classic" toggle, **⌃⌘T** (free today: ⌘T, ⌥⌘T, ⇧⌥⌘T are taken); disabled when the shown Space has Topics off.
- Go menu while in topics mode: "Previous Topic" ⌃⌘[ and "Next Topic" ⌃⌘] (`topicBack` / `topicForward`); "Topic Above" / "Topic Below" ⌃⌘↑ / ⌃⌘↓ move through the sidebar's visible topics and enter them. ⌘[ / ⌘] stay the page's Back/Forward.
- Palette: "New Topic…", "Go to Topic: <title>" for each topic of the shown Space (in topics mode), "Make Topic from Folder" (folder context menu too), "Close Topic" (⌘⇧W is taken — palette and the header's menu only).
- Overview detail: "Make Topic" for a thread with a Space.
- Edit Space: a "Topics" switch, a "Claude account folder" text field (placeholder "Default (~/.claude)"; stored trimmed, empty → nil), and "Connectors for topics" as a list of names (plan 2 offers the account's list; here free text, one per line).
- [ ] **Step 1: Write the failing tests** — `toggleNeedsSpaceSwitch`, `nextTopicFollowsSidebarOrder`, `paletteListsTopicsOnlyInTopicsMode`, `editSpaceStoresAccountFolderTrimmedOrNil`.
- [ ] **Step 2: Run** `swift test --filter TopicCommandsTests` — Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** — Expected: PASS; then `scripts/test.sh` — Expected: PASS.
- [ ] **Step 5: Commit** `git commit -m "Topics: commands, keys, palette and Edit Space"`

### Task 9: CLAUDE.md, IDEAS.md and the spec's "As built"

**Files:**
- Modify: `CLAUDE.md` (a "Scope change (owner decision, 2026-12-07)" paragraph for the topic view and the per-Space settings, naming plans 2 and 3 as not built; Architecture lines for `SingularityCore/Topics/` and `Singularity/Topics/`; tests list), `docs/superpowers/specs/2026-12-07-topic-workspace-design.md` (an "As built (plan 1)" section: what differs, what was not tried by hand — real switching speed, animations, the snapshot only)
- [ ] **Step 1:** Write the three edits; keep CLAUDE.md's wording style (facts, "Things to keep").
- [ ] **Step 2: Run** `scripts/test.sh` — Expected: PASS.
- [ ] **Step 3: Commit** `git commit -m "Topics plan 1: CLAUDE.md and As built"`

Left for the owner's hands after plan 1: switching speed and the animations in the running app, the stage with a real terminal, ⌃⌘T and the Go keys, the sidebar's look.
