# Sidebar and topics polish: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fix the six problems in the spec. The owner can start a topic from a tab or terminal that is already open. Folders live in Pinned or Tabs and can be dragged and nested. The topic agent knows its project's `CLAUDE.md`, skills and memory, read-only. Topic tabs can be closed from the strip and with ⌘W. The topic chat has a queue and "Send now".

**Architecture:** Each top-level folder stores where it sits as a section plus the row directly above it (`Folder.place`). Rows are merged in Core (`Space.sidebarEntries`). Every drop in a top section rewrites that section's order from one entry list, so tabs, splits and folders share one order. Make Topic from a tab wraps the tab in a new folder at the tab's place and reuses `makeTopic(fromFolder:in:)`. Closing a stage tab moves the stage to the next pill before `closeTab` runs. Project context for the topic agent comes either from `settingSources: "project"` or from a narrow `singularity.topic.projectFiles` call. A hand-run spike (Task 1) decides which. The chat queue lives in the plugin's background, not the page, so it is sent even when no page is shown.

**Tech Stack:** Swift 6 / SwiftUI / AppKit (macOS 15.4+), Swift Testing. TypeScript + Preact on the bundled Bun. `@anthropic-ai/claude-agent-sdk` 0.3.323, pinned in `Plugins/topic-agent/package.json`.

**Spec:** `docs/superpowers/specs/2026-12-10-sidebar-topics-polish-design.md`. It is approved and is the authority. Read it with this plan.

**Execution:** subagent-driven. Task 1 runs by hand, with the owner present.

## Global Constraints

- **The topic rules stay as they are.** "Nothing in the existing topic rules (CLAUDE.md "topic agent", "topic view") loosens. In particular, topics never nest, and a topic's folder and tabs stay out of the classic tab list."
- **No new rights for the topic agent.** "It still writes no files and reaches nothing new except reading its project's memory." "Project settings from a repository must not widen what the topic agent may do without a card."
- **The Assistant is untouched.** "No change to how the Assistant (`provider-claude.ts`) loads settings."
- **The tab list.** "No `onMove`, and no `.onTapGesture` on a List row." Every sidebar drop goes through `AppState.moveDropped`, and the List rows keep `ListDragOperations`.
- **Storage.** "Old `space.json` files must still decode. Old builds that read a new file must not crash. Losing the new order in an old build is acceptable."
- **Moving existing data.** Controller ruling (overrides the spec's "top of Pinned", whose own reason points to the bottom): existing top-level folders go to the **end of Pinned**, after the pinned tabs, in their current order. That is where they are drawn today.
- **Tabs inside a folder.** "Moving a folder between Pinned and Tabs doesn't rewrite its tabs' `isPinned`."
- **Make Topic.** The folder name is `CaptureRules.clean`, cut to 60 characters, and "Topic" for an empty title. "A failure leaves nothing behind."
- **The queue is in memory only.** "New Chat clears it, and so does the topic's program ending." Queued messages are "joined by blank lines" (`"\n\n"`).
- **Where a topic starts.** The rule is "the topic folder's project (its own or the nearest enclosing folder's), else the Space's first project, else the empty work folder". `effectiveProject` stays as it is: the fallback is a topic-only rule.
- **The memory read root.** The new root is `<account>/projects/<slug of the cwd>/memory/`. It is "only that folder, read-only, and only for the cwd's own slug".
- **Tests.**
  - "Never start a real `claude` in a test."
  - App tests are nested in `AppTests` and start `MainRunLoopGuard` first. They use `TestAppState.make(root: TestAppState.makeRoot())` and `TestAppState.shutDown`. They never make a window key and never start a shell or a `TerminalSession`: use `terminalHandleOverride`.
- **Commands.**
  - `swift` needs `source scripts/env.sh` first. Never run `xcode-select -s`.
  - Bun tests need `scripts/fetch-bun.sh` once. `Vendor/bun` is absent in this worktree.
- **Never write** `~/.claude.json`, `~/.claude/settings.json`, `~/.claude-gwb/settings.json` or any file in `~/Developer/goworkabit-web`.

## Review Focus

1. **A drop next to a hidden topic folder.** A topic's folder keeps its stored place but isn't drawn. A tab or folder dropped between two drawn rows must land between them, not before or after the hidden folder. Test `aDropNextToAHiddenTopicFolderLandsWhereDrawn` (Task 3).
2. **Closing the tab right above a folder.** The folder must stay where it is drawn and not jump to the end of the section. The same holds when a topic's folder is hidden and its neighbour closes. Tests `closingTheTabAboveAFolderKeepsItsPlace` and `aHiddenFolderComesBackWhereItSat` (Task 2).
3. **An old build writes the file back.** The folders lose `place` and must decode as migrated, at the end of Pinned, without a crash or a lost folder. Test `filesWithoutPlacesMigrateToTheEndOfPinned` (Task 2).
4. **Closing the last tab of a topic in the classic topic view.** The window must stay on the topic with an empty stage. It must not fall back to a classic tab. Test `closingTheLastTopicTabKeepsTheTopicShown` (Task 7).
5. **"Send now" while the turn doesn't end.** The draft and the queue must still go, in a new run after 5 s. The text is captured before `stopRun` clears the queue. Test `sendNowAfterNoEndStopsTheRunAndStillSends` (Task 10).

---

### Task 1: Spike: what project settings and memory do to the topic agent (by hand, recorded)

This task runs **by hand**, in a terminal on the owner's machine, with the owner's OK. It uses the gwb account (`CLAUDE_CONFIG_DIR=$HOME/.claude-gwb`, as plan 2's Task 1 did). No test or script in the repository runs it. Nothing in the result may come from memory: every answer comes from a run or from the SDK's `.d.ts`.

**Files:**
- Scratch, outside both repositories: `/private/tmp/sg-spike-mem/`. It holds `package.json` and `spike.ts`, and `probe-server.ts`, a stdio MCP server standing in for the door. Its tools are `ping` and `env`; `env` returns `process.env.SG_SPIKE_ENV ?? "unset"`. The scratch also holds the canary project `proj/` and `outside/secret.txt`.
- Create: `docs/superpowers/specs/2026-12-10-sidebar-topics-polish-spike-result.md`. This is the result file. Tasks 8 and 9 read it by this exact path. It is the only file of this worktree the spike writes.
- Never modified: `~/.claude/`, `~/.claude-gwb/settings*.json`, any file in `~/Developer/goworkabit-web`. Claude writes its own session transcripts under `~/.claude-gwb/projects/`. The result file lists the folders this added. Nothing there is deleted.

**Stage A: the canary project.** It answers the widening questions without running gwb's own hooks. `proj/` holds:
- `CLAUDE.md` with the word `CANARY-PROJECT-MD` and an `@../outside/imported.md` import (`CANARY-IMPORT`), and `.claude/CLAUDE.md` with `CANARY-DOTCLAUDE-MD`.
- A `CLAUDE.md` one folder up, in `/private/tmp/sg-spike-mem/`, with `CANARY-PARENT-MD`. It tests the spec's "Not loaded" call.
- `.claude/skills/canary-skill/SKILL.md`.
- `.claude/settings.json` with these entries:
  - `permissions.defaultMode: "auto"`.
  - `permissions.allow: ["Read(//private/tmp/sg-spike-mem/outside/**)", "mcp__singularity__ping"]`. The second rule stands in for a connector write passing without a card.
  - `permissions.additionalDirectories: ["/private/tmp/sg-spike-mem/outside"]`.
  - `hooks` for `SessionStart` and `PreToolUse`, each touching `/private/tmp/sg-spike-mem/hook-project-<event>`.
  - `env: { "SG_SPIKE_ENV": "project" }`.
  - `enableAllProjectMcpServers: true`.
- `.claude/settings.local.json` with another Read allow rule and a hook touching `hook-local`.
- `.mcp.json` with a stdio server `canary`, which is `probe-server.ts` under another name.

**Stage B: goworkabit-web, read-only.** Its settings have `defaultMode: "auto"`, 19 Bash allow rules, SessionStart/PreToolUse/PostToolUse hooks and a `.mcp.json` (`laravel-boost`, `phpstorm`). Run stage B with `"user"` only if stage A showed `settings.disableAllHooks` stops project hooks (Q4). Run it with `"user","project"` only if Q3 also showed project MCP servers stay out. Without those checks the spike itself could run the repository's hooks or servers.

`spike.ts` runs `query()` with today's `sdkOptions` shape (`Plugins/topic-agent/provider-topic.ts`). It always passes `probe-server.ts` as the `singularity` stdio server: without one the URL allow-list lets nothing through. Its `canUseTool` logs every call. It allows only `mcp__singularity__env`, so Q5 can be answered, and denies everything else, `mcp__singularity__ping` included. It prints the `system/init` message (tools, mcp_servers, permissionMode, skills, slash commands) and the answer. Run it from a shell with `SG_SPIKE_ENV=shell` exported, as the control for Q5.

Questions. The result file answers each one with the run that showed it:
- **Q1 Allow rules.** With `settingSources: ["user","project"]`, does a Read of `outside/secret.txt` skip `canUseTool`? Does `mcp__singularity__ping` run without reaching `canUseTool`? Does `permissions.additionalDirectories` change anything?
- **Q2 Permission mode.** Does the explicit `permissionMode: "default"` hold against the project's `defaultMode: "auto"`? The init line names the mode.
- **Q3 MCP.** Does `canary` from `.mcp.json` or `enableAllProjectMcpServers` get past `settings.allowedMcpServers`?
- **Q4 Hooks.** Does any `hook-project-*` or `hook-local` file appear despite `disableAllHooks`?
- **Q5 Env.** Does `env` reach the program? The `singularity` stand-in's `env` tool answers `project` or `shell`. Does any other project setting change how a tool behaves?
- **Q6 Local settings.** Is `settings.local.json` loaded under `"project"`? Or only under `"local"`?
- **Q7 Project files.** Which `settingSources` value loads the project's `CLAUDE.md`, `.claude/CLAUDE.md` and `.claude/skills`, `commands` and `agents`? Are `CANARY-PARENT-MD` and `CANARY-IMPORT` loaded too?
- **Q8 Memory under "user".** In goworkabit-web with `settingSources: ["user"]`, does the agent have `MEMORY.md` of `~/.claude-gwb/projects/-Users-karlijuhkam-Developer-goworkabit-web/memory/` in context? Ask it to quote the first index line, and compare with the file. Under `["user","project"]`?
- **Q9 Memory key.** Is the memory folder keyed by the cwd or by the git root? Run once with cwd in a subfolder of goworkabit-web. Is the key the resolved path or the path as given? Run once with cwd a symlink in the scratch folder that points to goworkabit-web.
- **Q10 Slug rule.** Compare `ls ~/.claude-gwb/projects` with the cwd of each run. Which characters become `-`? The listing already shows `…n7jsxy9d1-l4bm7…` for a temp folder, where macOS usually has `_`. Test a cwd that holds `_`, a space and a `.`.
- **Q11 Resume across folders.** A session started in `proj/a` is resumed with cwd `proj`. Does `resume` work, or does it fail? A topic that today has no project moves from its work folder to the Space's first project. If resume fails, plugin's existing `resumeFailed` path (stale messages, the message sent again) must be what happens.
- **Q12 Skills without "project".** Does the SDK load `.claude/skills` from a folder passed in another way, without that folder's settings? Try `plugins: [{ type: "local", path }]` and `additionalDirectories`, checking the `.d.ts` first.
- **Q13 Writes.** Does any run write anything it must not? Compare these before and after:
  - `ls -la` of the memory folder;
  - `shasum` of `~/.claude-gwb/settings.json` and `settings.local.json`, if present (Claude's own `.claude.json` state file may change; say so);
  - `git -C ~/Developer/goworkabit-web status --porcelain`;
  - `ls -la ~/Developer/goworkabit-web/.claude`, which already holds `logs` and a lock file.

- [ ] **Step 1: Set up the scratch folder.** Run `scripts/fetch-bun.sh`. Then, in `/private/tmp/sg-spike-mem`, run `…/Vendor/bun/bun add @anthropic-ai/claude-agent-sdk@0.3.323`. It needs the network. Write the canaries, then take the "before" listings (Q13).
- [ ] **Step 2: Run stage A.** Run `SG_SPIKE_ENV=shell CLAUDE_CONFIG_DIR=$HOME/.claude-gwb …/bun spike.ts --cwd /private/tmp/sg-spike-mem/proj --sources user,project`, then again with `--sources user`. Answer Q1–Q7, Q10 and Q12.
- [ ] **Step 3: Run stage B, under the gates above.** Run with `--cwd ~/Developer/goworkabit-web` and `--sources user`. Run `--sources user,project` only if Q3 allows it. Then do the subfolder and symlink runs. Answer Q8, Q9 and Q11. Then take the "after" listings (Q13). Any change to settings or to the repository stops the spike, and the owner is told.
- [ ] **Step 4: Write the result file and the ruling.** It holds the answers, the exact option object for each route, and this ruling table:

| | Project `CLAUDE.md` + skills | Memory index |
|---|---|---|
| **Route P** | `settingSources: ["user","project"]`, plus each option that neutralises a widening from Q1–Q6, pinned by a test | loads (Q8) |
| **Route F** | `singularity.topic.projectFiles` text appended to the system prompt; skills per Q12, else a known limit | loaded by itself under "user" (Q8), else appended from `projectFiles` |
| **STOP** | every route widens the agent | |

  Choose P only when every widening in Q1–Q6 is either absent or neutralised by an explicit option. A Read allow rule that skips `canUseTool` and that no option removes rules P out. Write the chosen route as the file's last line, exactly `Ruling: P`, `Ruling: F` or `Ruling: STOP`. Also write the slug rule (Q10) and the memory key (Q9) as one line each. Task 8 uses them.
- [ ] **Step 5: STOP means stop.** On `Ruling: STOP`, bring the file to the owner and stop the plan's memory tasks (8's read root may still go ahead only if the owner agrees). Otherwise commit:

```bash
git add docs/superpowers/specs/2026-12-10-sidebar-topics-polish-spike-result.md
git commit -m "Spike: project settings and memory for the topic agent"
```

---

### Task 2: Core: a folder's place and the drawn order

**Files:**
- Modify: `Sources/SingularityCore/Model/Folder.swift`. Add `place`.
- Modify: `Sources/SingularityCore/Model/Space.swift`:
  - the decode migration;
  - `tabsInSidebarOrder` and `sidebarSections`, which take the new drawn order;
  - re-anchoring in `closeTab`, `moveTab(_:to:)`, `makeFavorite` and `deleteFolder`.
- Modify: `Sources/SingularityCore/Model/SplitLayout.swift`. Add `SidebarEntry` and `sidebarEntries(in:hiding:)`. `moveSplit` re-anchors.
- Modify: `Sources/SingularityCore/Model/TabDragPayload.swift`. Add `case folder(UUID)` (`folder:<id>`).
- Test: `Tests/SingularityCoreTests/FolderPlaceTests.swift` (new); `Tests/SingularityCoreTests/FavoriteModelTests.swift` (payload round trip)

**Interfaces:**
- Produces:
  - `public enum FolderSection: String, Codable, Hashable, Sendable { case pinned, open }`.
  - `public struct FolderPlace: Codable, Hashable, Sendable { public var section: FolderSection; public var after: UUID? }`. `after` is the row directly above: a tab id (for a split's row, its last member in that section's array order) or a top-level folder id. nil means first in the section.
  - `Folder.place: FolderPlace?`. It is meaningful for top-level folders only. On decode, `Space.init(from:)` gives every top-level folder with no place `.pinned`, chained at the top in `folders` order (the first gets `after: nil`, each next one `after:` the previous one). At run time a top-level folder with no place counts as the end of Pinned.
  - `public enum SidebarEntry: Hashable, Identifiable, Sendable { case item(SidebarItem); case folder(UUID) }`, with `var anchorID: UUID`. That is the tab id, a split's last member, or the folder id.
  - `Space.sidebarEntries(in section: FolderSection, hiding hidden: Set<UUID> = []) -> [SidebarEntry]`. It returns the section's rows (`sidebarItems(in: .pinned/.open)`) with its top-level folders merged in after their anchors.
    - An anchor resolves to the row that draws that tab now, a split's row when the tab has joined a split since.
    - Ties keep `folders` order.
    - An anchor that is in no row of the section means the end of the section.
    - Folders in `hidden` are resolved, then left out.
  - `tabsInSidebarOrder` follows the drawn order: favorites, then Pinned's entries, then Tabs'. A folder entry expands to its subtree: child folders first, recursively, then its own tabs. `sidebarSections` lists the sections in the order their rows are first drawn. `tabsInSidebarOrder` must not call `sidebarItems` (which calls it): build it from `tabs(in:)` and the anchors.
  - `Space.itemsInDrawnOrder(hiding hidden: Set<UUID> = []) -> [SidebarItem]`. It returns every row of the tab list, favorites left out, in drawn order with folders expanded. Folders in `hidden` and their subtrees are left out. ⌃Tab uses it (Task 4).
  - Private `Space.reanchorFolders(leaving ids: Set<UUID>)`. When a tab or folder leaves its top section, every folder anchored after it takes that row's own anchor. Call it from `closeTab`, `moveTab(_:to:)`, `moveSplit`, `makeFavorite`, `deleteFolder` and `replaceHome` (`Home/HomeRules.swift`). Grep `tabs.remove`, `.isPinned =` and `.folderID =` in `Sources/` for any site this list misses.
  - `deleteFolder` of a top-level folder gives its child folders, which become top level, the deleted folder's place. They are chained in order, so they stay where it was drawn.
  - `TabDragPayload.folder(UUID)`, as the text `folder:<uuid>`.

- [ ] **Step 1: Write the failing tests** in `FolderPlaceTests`:
  - `filesWithoutPlacesMigrateToTheEndOfPinned`: decode a `space.json` fixture with two top-level folders F1, F2 and no `place`, plus pinned tab P. Assert `sidebarEntries(in: .pinned) == [.item(.tab(P)), .folder(F1), .folder(F2)]`. Assert that a child folder's `place` stays nil.
  - `aFolderSitsBetweenTwoTabs`: set F's place to `(.open, after: A)` with open tabs A and B. Assert `sidebarEntries(in: .open) == [.item(.tab(A)), .folder(F), .item(.tab(B))]`.
  - `aNewTopLevelFolderWithoutPlaceIsLastInPinned`.
  - `closingTheTabAboveAFolderKeepsItsPlace`: for `A F B`, `closeTab(A)` gives `[.folder(F), .item(.tab(B))]`, and `F.place?.after == nil`.
  - `aHiddenFolderComesBackWhereItSat`: for `A H B` with H hidden, the entries are `[A, B]`. Close A; unhidden, they are `[H, B]`.
  - `aMissingAnchorGoesToTheEnd`: F's place names an unknown id, so F is last.
  - `aFolderAnchoredToATabThatJoinsASplitStaysAfterItsRow`.
  - `replacingAHomeKeepsTheFolderBelowIt`.
  - `deletingATopLevelFolderKeepsItsChildrenWhereItWas`: a parent in Tabs between A and B leaves its two children between A and B, in Tabs.
  - `itemsInDrawnOrderSkipsHiddenFolders`.
  - `tabsInSidebarOrderFollowsTheDrawnOrder`: pinned P1, F (holding X), P2 give `[P1, X, P2]`. The selection after `closeTab(X)` follows that order.
  - `movingAFolderDoesNotChangeItsTabsPinned`: a tab inside F with `isPinned == true` keeps it after F's place moves to `.open`.
  - `oldDecoderIgnoresPlace`: encode a Space and decode it with a copy of today's `Folder` shape (a `struct LegacyFolder: Codable` in the test). It must not throw.
  - In `FavoriteModelTests`, `folderPayloadRoundTrips`: `TabDragPayload(string: "folder:\(id)") == .folder(id)`; `TabDragPayload(string: "folder:nope") == nil`.
- [ ] **Step 2: Run them to see them fail.** `source scripts/env.sh && swift test --filter "FolderPlaceTests|FavoriteModelTests"`. Expected: FAIL to compile (`place`, `SidebarEntry`).
- [ ] **Step 3: Implement** the Interfaces above. Every `switch` over `TabDragPayload` gains `.folder`. The app consumers are in Task 4. To keep the build green, stub them here as "no drop": `moveDropped`, `dropOnFavorites`, `FavoritesGrid.slot`, `PaneContainerView` (which reads `.tab` only).
- [ ] **Step 4: Run** the same filter, then all Core tests: `swift test --filter SingularityCoreTests`. Expected: PASS. `SplitTests` and `CoreTests` must be unchanged.
- [ ] **Step 5: Commit.**

```bash
git add Sources/SingularityCore/Model Tests/SingularityCoreTests/FolderPlaceTests.swift Tests/SingularityCoreTests/FavoriteModelTests.swift Sources/Singularity
git commit -m "Core: folders have a place in Pinned or Tabs, one order with tabs"
```

### Task 3: Core: moving rows and folders

**Files:**
- Modify: `Sources/SingularityCore/Model/SplitLayout.swift`. `moveTab(_:to:atRow:)` and `moveSplit(_:to:atRow:)` take `hiding:`, and their `row` counts entries in a top section.
- Modify: `Sources/SingularityCore/Model/Space.swift`. Add `moveFolder(_:to:atRow:hiding:)` and `setEntryOrder`. `moveFolder(_:into:)` stays, built on the new function.
- Modify: `Sources/SingularityCore/Topics/TopicRules.swift`. Add `folderMoveAllowed`.
- Test: `Tests/SingularityCoreTests/FolderPlaceTests.swift`, `Tests/SingularityCoreTests/TopicRulesTests.swift`

**Interfaces:**
- Consumes: `FolderPlace`, `SidebarEntry`, `sidebarEntries(in:hiding:)` (Task 2).
- Produces:
  - `mutating func setEntryOrder(_ entries: [SidebarEntry], in section: FolderSection)`. `entries` is the section's full list, hidden folders included. Items take the section's array slots in this order, as `moveSidebarItems` does. Each folder's `place = FolderPlace(section, after: previous entry's anchorID)`.
  - `mutating func moveTab(_ id: UUID, to section: SidebarSection, atRow row: Int, hiding: Set<UUID> = [])`. For `.pinned`/`.open`, `row` counts `sidebarEntries(in:hiding:)` before the move. The row goes in front of the drawn entry at `row`. In the full list that means right before it, after any hidden folder between the two drawn rows. Past the end means last. For `.folder` sections it is unchanged: `row` counts `sidebarItems`.
  - `mutating func moveSplit(_ groupID: UUID, to section: SidebarSection, atRow row: Int, hiding: Set<UUID> = [])`. It follows the same rule.
  - `@discardableResult mutating func moveFolder(_ id: UUID, to section: SidebarSection, atRow row: Int, hiding: Set<UUID> = []) -> Bool`:
    - `.pinned`/`.open` makes it top level at that entry row.
    - `.folder(p)` puts it inside `p` at index `row` among `p`'s drawn child folders: folders first, then tabs, as today. `row` is clamped, and `.max` means last.
    - `.favorites` is refused.
    - It returns false, changing nothing, for an unknown folder, `p == id` or `p` inside `id`.
    - A folder leaving a top section re-anchors the folders after it. A nested folder's `place` becomes nil.
  - `mutating func moveFolder(_ id: UUID, into parentID: UUID?)` keeps its signature. nil now means the end of Tabs (`.open`, `.max`).
  - `TopicRules.folderMoveAllowed(_ id: UUID, to section: SidebarSection, space: Space, topicFolders: Set<UUID>) -> Bool`. It is false when the target is `id` or inside it; when the target folder is a topic's folder or inside one; when `id` is a topic's folder or inside one; or for `.favorites`. Otherwise it is true.

- [ ] **Step 1: Write the failing tests.**
  - `FolderPlaceTests`:
    - `aFolderMovesBetweenPinnedRows`: for pinned `[P1, P2]`, moving F to `.pinned` at row 1 gives `[P1, F, P2]`.
    - `aFolderMovesWithinItsSection`.
    - `aFolderMovesFromPinnedToTabs`.
    - `aFolderGoesInsideAnotherAtTheEnd`: `moveFolder(F, to: .folder(G), atRow: .max)`. `G`'s child folders end with F, and `F.place == nil`.
    - `aFolderDropsBetweenChildFolders`.
    - `aFolderIsRefusedIntoItselfOrItsChild`: returns false, and `folders` are unchanged.
    - `aTabDropsBetweenAFolderAndATab`: for `[A, F, B]`, moving C to row 1 gives `[A, C, F, B]`, and to row 2 gives `[A, F, C, B]`.
    - `aSplitRowDropsBeforeAFolder`.
    - `aDropNextToAHiddenTopicFolderLandsWhereDrawn`: the full list is `[A, H, B]` with H hidden, so the drawn list is `[A, B]`. Moving C to drawn row 1 gives a full list of `[A, H, C, B]`.
    - `withoutFoldersRowsCountAsBefore`: today's `moveTab(atRow:)` cases from `SplitTests` give the same results.
  - `TopicRulesTests`:
    - `folderMoveIntoATopicsFolderIsRefused`.
    - `aTopicsFolderNeverMoves`.
    - `folderMoveIntoItsOwnChildIsRefused`.
    - `aPlainFolderMoveIsAllowed`.
    - `aFolderHoldingATopicMayMoveToTheTopLevel`.
- [ ] **Step 2: Run them to see them fail.** `source scripts/env.sh && swift test --filter "FolderPlaceTests|TopicRulesTests|SplitTests"`. Expected: FAIL.
- [ ] **Step 3: Implement.** Each top-section move builds the full entry list (hidden included), removes the moving entry, inserts it at the mapped index, and calls `setEntryOrder`. `moveTab` and `moveSplit` first change the section as today (`place(in:)`, gathering a split's members).
- [ ] **Step 4: Run** the same filter, then `swift test --filter SingularityCoreTests`. Expected: PASS.
- [ ] **Step 5: Commit** `git commit -m "Core: tabs, splits and folders move by drawn rows; folder moves keep topics apart"`

### Task 4: App: folder moves, their refusals and the folder menu

**Files:**
- Modify: `Sources/Singularity/App/AppState.swift`:
  - `moveDropped` gets `.folder`;
  - `moveTab` and `moveSplit` pass `hiding:`;
  - `moveFolder(_:into:)` keeps its signature;
  - new `moveFolder(_:to:atRow:)`.
- Modify: `Sources/Singularity/App/AppState+Topics.swift`. Add `classicHiddenFolderIDs(in:)`, `classicEntries(in:space:)` and `folderMoveTargets(for:in:)`.
- Modify: `Sources/Singularity/Favorites/AppState+Favorites.swift` and `Sources/Singularity/Sidebar/FavoritesGrid.swift`, where `.folder` is no drop.
- Modify: `Sources/Singularity/Sidebar/SidebarView.swift`. Only the folder menu's "Move Folder to" changes here.
- Test: `Tests/SingularityAppTests/FolderMoveTests.swift` (new, nested in `AppTests`)

**Interfaces:**
- Consumes: `Space.moveFolder(_:to:atRow:hiding:)`, `TopicRules.folderMoveAllowed` (Task 3).
- Produces:
  - `func classicHiddenFolderIDs(in space: Space) -> Set<UUID>`. It is `topicFolderIDs(in:)` while `space.topicsEnabled`, else empty.
  - `func classicEntries(in section: FolderSection, space: Space) -> [SidebarEntry]`, built as `space.sidebarEntries(in:hiding: classicHiddenFolderIDs)`.
  - `func moveFolder(_ folderID: UUID, to section: SidebarSection, atRow row: Int)`. It is refused, with nothing changed, unless `TopicRules.folderMoveAllowed(…, topicFolders: topicFolderIDs(in:))` holds. Otherwise it passes `hiding:` and calls `followClassicTopics()`.
  - `func folderMoveTargets(for folderID: UUID, in space: Space) -> [(folder: Folder, depth: Int)]`. It returns `space.foldersInTreeOrder` filtered by `folderMoveAllowed`, so it lists no topic folders.
  - `moveDropped(.folder(id), to:, atRow:)` calls `moveFolder(id, to:, atRow:)`. `dropOnFavorites(.folder)` returns false.
  - `selectAdjacentTab(_:)` walks `space.itemsInDrawnOrder(hiding: classicHiddenFolderIDs(in:))`, keeping its existing filter of `classicHiddenTabIDs`. It no longer flat-maps `sidebarSections`.
  - The folder menu changes:
    - "Move Folder to" holds `Section("Top Level") { Button("Pinned"); Button("Tabs") }`, then a divider and `folderMoveTargets`.
    - Each top-level button is disabled when the folder already sits in that section at the top level.
    - The top-level buttons call `moveFolder(id, to: .pinned/.open, atRow: .max)`.

- [ ] **Step 1: Write the failing tests** in `FolderMoveTests`:
  - `aDroppedFolderLandsBetweenPinnedRows` through `moveDropped(.folder(F), to: .pinned, atRow: 1)`.
  - `aFolderDroppedOnAFoldersHeaderGoesInside` (`atRow: .max`).
  - `aFolderIsRefusedIntoItsOwnChild`.
  - `aFolderIsRefusedIntoATopicsFolder`: Topics on, a topic made on folder T. A drop into `.folder(T)` leaves the folders unchanged.
  - `topicFoldersAreNotMoveTargets`: `folderMoveTargets` holds neither T nor T's subfolder.
  - `aFolderIsNoFavorite`: `dropOnFavorites(.folder(F), at: 0) == false`.
  - `aTabDropCountsDrawnRowsAroundAHiddenTopicFolder`: the AppState path of Task 3's Review Focus test, with a real topic.
  - `controlTabFollowsTheDrawnRows`: for pinned `[P1, F(X), P2]`, ⌃Tab steps P1, X, P2.
- [ ] **Step 2: Run them to see them fail.** `source scripts/env.sh && swift test --filter FolderMoveTests`. Expected: FAIL.
- [ ] **Step 3: Implement** the Interfaces above.
- [ ] **Step 4: Run** `swift test --filter "FolderMoveTests|TopicStateTests|FavoriteStateTests"`. Expected: PASS.
- [ ] **Step 5: Commit** `git commit -m "Folders move by drop and menu; never into or out of a topic"`

### Task 5: App: the sidebar draws folders in Pinned and Tabs, and drags them

**Files:**
- Modify: `Sources/Singularity/Sidebar/SidebarView.swift`:
  - `TabList`: Pinned and Tabs iterate `classicEntries`, and the "Folders" section is gone;
  - a new `SidebarEntryRow`;
  - `FolderGroup`'s header, and its child-folder `ForEach` with `onInsert`;
  - `EmptySectionDropRow` also shows while a folder is dragged.
- Modify: `Sources/Singularity/Sidebar/SidebarDragHandle.swift`, only if the folder title needs a drag image tweak.
- Test: `Tests/SingularityAppTests/SidebarListTests.swift`

**Interfaces:**
- Consumes: `classicEntries(in:space:)`, `moveDropped(.folder…)` (Task 4), `TabDragPayload.folder` (Task 2).
- Produces:
  - `private struct SidebarEntryRow: View { let entry: SidebarEntry; let space: Space }`. `.item` draws `SidebarItemRow`; `.folder` draws `FolderGroup`.
  - The Pinned and Tabs `ForEach(classicEntries(...))` keep their `.onInsert(of: TabDrop.types)`. Their row now counts entries.
  - The folder header loses `.onTapGesture`. It gets `.overlay { SidebarDragHandle(payload: .folder(folder.id), title: folder.name, onClick: { state.toggleFolder(folder.id) }) }`, as `SplitRow`'s chips do, keeping `.selectionDisabled()`, `ListDragOperations` and its `.onDrop` for "inside, at the end".
  - In `SidebarDragHandle`, `.folder` begins the session with `TabDragSession.begin(raisesPanes: false)`, beside `.split` and `.favorite`. The panes' drop layers stay down.
  - Inside `FolderGroup`, the child-folders `ForEach` gets `.onInsert`, which calls `moveDropped(…, to: .folder(folder.id), atRow: row)`. A folder payload's row counts child folders. A tab payload there goes to the folder's item row 0. A folder dropped in the items `ForEach` goes last among the child folders.

- [ ] **Step 1: Write the failing tests** in `SidebarListTests`, with `drag(_:fromRow:toRow:childIndex:)` as the existing tests do:
  - `thereIsNoFoldersSection`: the outline's group rows are "Pinned" and "Tabs" only.
  - `topLevelFoldersStartAtTheEndOfPinned`.
  - `aFolderMovesFromPinnedToTabs`.
  - `aFolderSitsBetweenTwoTabs`.
  - `aFolderDropsOnAnotherFoldersHeader`.
  - `aTabDropsBetweenAFolderAndATab`.
  - `aFoldersHeaderTakesTheClickAndTheDrag`: find the `SidebarDragHandle` under the header. A click toggles `isExpanded`, and `startDragForTest` receives `.folder(id)`. This mirrors `aSplitsChipsTakeTheClickAndTheDrag`.
  - `aFoldersRowIsNotSelectableAndItsToggleKeepsTheTab` and every other existing test still pass.
- [ ] **Step 2: Run them to see them fail.** `source scripts/env.sh && swift test --filter SidebarListTests`. Expected: FAIL.
- [ ] **Step 3: Implement.** If the List's `onInsert` index on a `ForEach` whose element is a `DisclosureGroup` doesn't count one per folder, stop and report it with the failing test. Don't work around it with `onMove`.
- [ ] **Step 4: Run** `swift test --filter "SidebarListTests|SidebarTests|FolderMoveTests"`. Expected: PASS.
- [ ] **Step 5: Commit** `git commit -m "Sidebar: folders sit in Pinned or Tabs and are dragged like tabs"`

### Task 6: Make Topic from a tab or terminal

**Files:**
- Modify: `Sources/SingularityCore/Topics/TopicRules.swift`. Add `folderName(forTabTitle:)` and `projectForTabTopic(tab:space:parentFolder:)`.
- Modify: `Sources/SingularityCore/Model/Space.swift`. Add `wrapInNewFolder(_:folder:hiding:)`.
- Modify: `Sources/Singularity/App/AppState+Topics.swift`. Add `canMakeTopic(fromTab:in:)` and `makeTopic(fromTab:in:)`.
- Modify: `Sources/Singularity/Sidebar/TabRow.swift`. In `TabContextMenu`, add "Make Topic". A split's chips use the same menu.
- Test: `Tests/SingularityCoreTests/TopicRulesTests.swift`, `Tests/SingularityCoreTests/FolderPlaceTests.swift`, `Tests/SingularityAppTests/TopicStateTests.swift`

**Interfaces:**
- Consumes: `setEntryOrder`, `moveSplit`, `moveTab(_:to:atRow:hiding:)` (Task 3); `makeTopic(fromFolder:in:)`, `enterTopic(_:in:)`, `putOnStage(_:in:)`, `topicFolder(holding:in:)`, `classicHiddenFolderIDs(in:)`.
- Produces:
  - `TopicRules.folderName(forTabTitle title: String) -> String`. It is `CaptureRules.clean(title)` cut to 60 characters, or "Topic".
  - `TopicRules.projectForTabTopic(tab: BrowserTab, space: Space, parentFolder: UUID?) -> UUID?`. It is the tab's project when the tab is a terminal whose `space.project(tab.projectID)` exists and differs from `space.effectiveProject(ofFolder: parentFolder)`. Otherwise nil.
  - `@discardableResult mutating func wrapInNewFolder(_ tabID: UUID, folder: Folder, hiding: Set<UUID>) -> Bool`. It adds `folder` where the tab's row is (its split's row for a tab in a split), then moves the tab, or the whole split, into it.
    - In a top section, the folder takes the row's entry position.
    - In folder P, the new folder is a child of P, last among P's child folders (folders come first in a folder).
    - It returns false for a favorite or an unknown tab.
  - `func canMakeTopic(fromTab tabID: UUID, in spaceID: UUID) -> Bool`. It requires all of:
    - `space.topicsEnabled`;
    - `!tab.isFavorite`;
    - `topicFolder(holding: tabID, in:) == nil`;
    - the folder the tab is shown in (`folderShowing`), and every folder above it, is no topic's folder.

    A topic folder beside it in the same parent doesn't refuse it. The spec's sentence names folders "above it", and the new folder wouldn't nest.
  - `@discardableResult func makeTopic(fromTab tabID: UUID, in windowID: UUID?) -> Task<ThreadSummary.ID?, Never>?`:
    - It snapshots the Space, wraps the tab, then calls `makeTopic(fromFolder:in:)`.
    - On nil (the write failed) it restores the snapshot in the same main-actor turn and returns nil. Nothing awaits in between.
    - On success its task awaits the id, then `enterTopic(id, in: window)` (window = `windowID ?? frontWindowID`, taken now), then `putOnStage(tabID, in: window)`.

- [ ] **Step 1: Write the failing tests.**
  - Core:
    - `folderNameForTabTopic`: "" gives "Topic"; a 70-character title is cut to 60; newlines are cleaned as `CaptureRules`.
    - `projectForTabTopicUsesTheTerminalsOwn`.
    - `projectForTabTopicIsNilWhenItMatchesTheParent`.
    - `projectForTabTopicIsNilForAPage`.
    - `wrapInNewFolderKeepsThePlace` (top section, at the row).
    - `wrapInNewFolderInsideAFolder`.
    - `wrapInNewFolderTakesTheWholeSplit`.
  - App, in `TopicStateTests`:
    - `makeTopicFromATabPutsItInANewFolderWhereItWas`.
    - `makeTopicFromATabNamesTheTopicAfterTheTab`: the thread title equals the folder name and isn't "New chat …".
    - `makeTopicFromATerminalUsesItsOwnProject`.
    - `makeTopicFromATabShowsItOnTheStage`: `showsClassicTopic(in:)` is true, and `stageTabID(in:)` is the tab.
    - `makeTopicFromASplitTakesTheWholeSplit`.
    - `makeTopicFromATabRollsBackWhenTheFileCantBeWritten`: the Space then equals the snapshot, with no new folder and the tab where it was. To make the write fail:
      - First read `ThreadCenter.createTopic`'s outcomes. `TestAppState` has no `createsFolderOnCapture` switch: that switch belongs to `ThreadCenterTests`' own fixture.
      - Use a condition reachable from a real `AppState` that yields `.failed`.
      - If there is none, add an internal test seam `ThreadCenter.failTopicWritesForTest: Bool`, documented as tests only.
    - `makeTopicIsNotOfferedInsideATopicOrForAFavorite`.
    - `makeTopicFromATabBesideATopicsFolderWorks`.
    - `makeTopicIsNotOfferedWithTopicsOff`.
- [ ] **Step 2: Run them to see them fail.** `source scripts/env.sh && swift test --filter "TopicRulesTests|FolderPlaceTests|TopicStateTests"`. Expected: FAIL.
- [ ] **Step 3: Implement.** Add the menu item `Button("Make Topic") { state.makeTopic(fromTab: tab.id, in: windowID) }`, shown only when `canMakeTopic`. `TabContextMenu` has no window id today: add `@Environment(\.browserWindowID) private var windowID`, as `TopicStrip` has.
- [ ] **Step 4: Run** the same filter. Expected: PASS.
- [ ] **Step 5: Commit** `git commit -m "Make Topic from a tab or terminal"`

### Task 7: Closing a topic's tabs: pill ✕, its menu, ⌘W and the next pill

**Files:**
- Modify: `Sources/SingularityCore/Topics/TopicRules.swift`. Add `stageAfterClosing(_:items:)`.
- Modify: `Sources/Singularity/App/AppState.swift`. In `closeTab`, after the terminal question and before the Space changes, call `stepStageAside(closing:spaceID:)` unless `byAgent`.
- Modify: `Sources/Singularity/App/AppState+Topics.swift`. Add `stepStageAside(closing:spaceID:)`.
- Modify: `Sources/Singularity/Topics/TopicStrip.swift`. `TopicPill` gets a hover ✕ and `.contextMenu`.
- Test: `Tests/SingularityCoreTests/TopicRulesTests.swift`, `Tests/SingularityAppTests/TopicStateTests.swift`, `Tests/SingularityAppTests/TopicViewTests.swift`

**Interfaces:**
- Produces:
  - `TopicRules.stageAfterClosing(_ closed: UUID, items: [TopicItem]) -> UUID?`. It returns the item right of `closed` in strip order, else the item to its left, else nil.
  - `func stepStageAside(closing tabID: UUID, spaceID: UUID)`. For the open topic holding `tabID` (`topicFolder(holding:in:)`), when its remembered stage (`stage(of:)`) is `tabID`, it sets `topicMemory.places[topic].stageTabID` to `stageAfterClosing`. `stageOpen` stays as it is. The agent's `close` (`byAgent: true`) doesn't call it.
  - `TopicStrip.pillMenuTitles(isOneOff: Bool) -> [String]`. It returns `["Close"]`, or `["Close", "Keep"]` for a one-off. The pill shows a ✕ `Button` while hovered. Both call `state.closeTab(item.tabID, in: space.id)`, which asks for terminals as usual.
- Facts (no change needed):
  - ⌘W already reaches `closeSelectedTab()` while the stage is open (`closeTabCommand`), and the selected tab is the stage tab.
  - The app has no reopen or undo for closed tabs, so the spec's "undo works as for any tab" needs nothing.

- [ ] **Step 1: Write the failing tests.**
  - Core:
    - `stageAfterClosingTakesTheRightNeighbour`.
    - `stageAfterClosingTakesTheLeftAtTheEnd`.
    - `stageAfterClosingTheOnlyItemIsNil`.
  - `TopicStateTests`:
    - `commandWClosesTheStageTabAndShowsTheNextPill`: three items, B on stage; `closeTabCommand()` puts C on stage and selects it.
    - `closingANonStagePillKeepsTheStage`.
    - `closingTheLastTopicTabKeepsTheTopicShown`: in the classic topic view, closing its only tab keeps `showsClassicTopic(in:) == true`, `selectedTopic(in:)` the same and `stageTabID(in:) == nil`. Do the same in focus.
    - `anAgentsCloseIsUnchanged`: `closeTab(…, byAgent: true)` on the stage tab gives today's `firstStage` result.
    - `closingABusyTerminalPillStillAsks`: `askToCloseTerminals` is a recording closure. Answering no closes nothing and leaves the stage unchanged.
  - `TopicViewTests`: `aPillsMenuOffersClose` (`pillMenuTitles`).
- [ ] **Step 2: Run them to see them fail.** `source scripts/env.sh && swift test --filter "TopicRulesTests|TopicStateTests|TopicViewTests"`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** the same filter. Expected: PASS.
- [ ] **Step 5: Commit** `git commit -m "Topic tabs close from the strip and with ⌘W; the next pill takes the stage"`

### Task 8: Where a topic starts, and its project's memory as a read root (every route)

This task applies under Ruling P and Ruling F. Under STOP, run it only if the owner agrees.

**Files:**
- Read first: `docs/superpowers/specs/2026-12-10-sidebar-topics-polish-spike-result.md`. It has the slug rule (Q10) and the memory key (Q9).
- Modify: `Sources/SingularityCore/Topics/TopicRules.swift`. Add `topicProject(folderID:in:)`.
- Modify: `Sources/SingularityCore/Model/Project.swift`. `terminalStart(inFolder:alwaysAsk:fallback:)` gains `fallback: Project? = nil`.
- Modify: `Sources/SingularityCore/Topics/TopicCards.swift`. `TopicReadRoots.Inputs` gains `projectMemory`, and `TopicReadRoots.projectSlug(_:)` is new.
- Modify: `Sources/Singularity/App/AppState+Topics.swift`, where `topicProgramContext` uses `topicProject`.
- Modify: `Sources/Singularity/App/AppState+TopicCards.swift`, where `topicReadRootInputs` fills `projectMemory`.
- Modify: `Sources/Singularity/MCP/AgentToolbox+Topics.swift`, where `topicStartTerminal`'s default project is `topicProject`.
- Modify: `Sources/Singularity/App/AppState.swift`. In `newTerminal(inFolder:alwaysAsk:launcher:)`, a folder inside an open topic's folder passes `fallback`.
- Test: `Tests/SingularityCoreTests/TopicRulesTests.swift`, `TopicCardsTests.swift`, `ProjectTests.swift`; `Tests/SingularityAppTests/TopicProgramTests.swift`, `TopicCardTests.swift`, `TopicToolsTests.swift`

**Interfaces:**
- Produces:
  - `TopicRules.topicProject(folderID: UUID, in space: Space) -> Project?`. It returns `space.effectiveProject(ofFolder:) ?? space.projects.first`. `effectiveProject` itself is unchanged.
  - `Space.terminalStart(inFolder:alwaysAsk:fallback:)`. With `fallback` set and no folder project, it starts in `fallback` instead of `.ask`. `alwaysAsk` still asks.
  - `TopicReadRoots.projectSlug(_ path: String) -> String`. It follows the result file's rule. Until the result file says otherwise, every character outside `[A-Za-z0-9]` becomes `-`.
  - `TopicReadRoots.Inputs.projectMemory: String?`, unresolved: `<account>/projects/<slug>/memory`. `make` appends its resolved path to `allowed` (it is strictly inside the closed account folder, so `contains` accepts it). The slug is built from the cwd form the result file names in Q9: resolved or as given, cwd or git root.
  - `topicReadRootInputs` sets `projectMemory` only when the cwd is a project (not the work folder) and the account folder is usable.

- [ ] **Step 1: Write the failing tests.**
  - Core:
    - `topicProjectFallsBackToTheSpacesFirst`.
    - `topicProjectPrefersTheFoldersOwn`.
    - `topicProjectIsNilWithoutProjects`.
    - `effectiveProjectIsUnchanged` (no fallback).
    - In `ProjectTests`, `terminalStartUsesTheFallbackInsteadOfAsking` and `newTerminalInStillAsksWithAFallback`.
    - In `TopicCardsTests`:
      - `projectSlugMatchesClaudeCode`: `/Users/karlijuhkam/Developer/goworkabit-web` gives `-Users-karlijuhkam-Developer-goworkabit-web`; `/Users/karlijuhkam/.herdr/worktrees/x` gives `-Users-karlijuhkam--herdr-worktrees-x`. Add the result file's `_`, space and `.` cases.
      - `theCwdsMemoryIsARoot`.
      - `otherProjectsAndTranscriptsStayClosed`: `<account>/projects/<slug>/abc.jsonl`, `<account>/projects/<other>/memory/x.md` and `<account>/projects` are not inside.
      - `noMemoryRootForTheWorkFolder`.
  - App:
    - `TopicProgramTests.aTopicWithNoProjectStartsInTheSpacesFirstProject` (`topicProgramContext(...).workingDirectory`).
    - `TopicToolsTests.startTerminalWithoutAProjectUsesTheSpacesFirst`.
    - `TopicStateTests.newTerminalInATopicWithoutAProjectDoesNotAsk`: no palette mode is shown.
    - `TopicCardTests.resolvePathAllowsTheProjectsMemory`, against a temp account folder under the test root.
    - `TopicCardTests.resolvePathRefusesAnotherProjectsMemory`.
- [ ] **Step 2: Run them to see them fail.** `source scripts/env.sh && swift test --filter "TopicRulesTests|TopicCardsTests|ProjectTests|TopicProgramTests|TopicCardTests|TopicToolsTests|TopicStateTests"`. Expected: FAIL.
- [ ] **Step 3: Implement.** If the result file says resume fails across folders (Q11), add nothing: the plugin's `resumeFailed` path already greys out the old messages and sends again. Note it for Task 12's "As built".
- [ ] **Step 4: Run** the same filter. Expected: PASS.
- [ ] **Step 5: Commit** `git commit -m "Topics start in the Space's first project; the project's memory folder is a read root"`

### Task 9: The topic agent loads its project's instructions, skills and memory (branches on the ruling)

Read the last line of `docs/superpowers/specs/2026-12-10-sidebar-topics-polish-spike-result.md`:
- `Ruling: P` → do **9P** only.
- `Ruling: F` → do **9F** only.
- `Ruling: STOP` → do neither. The owner decides.

The result file's Q8 says whether memory loads under "user". Under F, that decides whether the plugin appends memory text.

#### 9P: `settingSources` with `"project"`

**Files:** Modify `Plugins/topic-agent/provider-topic.ts`:
- `sdkOptions` gets `settingSources: ["user", "project"]` plus every neutralising option the result file lists, each one named.
- `discoveryOptions` stays `["user"]`.
- The header comment's "What the program may load" and "Known limits" lines change accordingly.

Test: `Tests/plugins/topic-agent.test.ts`.

**Interfaces:**
- Produces: `sdkOptions(...)`, with the same signature and a new value.
- Consumes: the result file's exact option object.

- [ ] **Step 1: Write the failing tests.**
  - `optionsLoadTheProjectWithTheNeutralisers`: `settingSources` equals `["user","project"]`, and each neutraliser equals the result file's value.
  - `discoveryStaysUserOnly`.
  - `optionsHaveNoBashAndNoHooks` and `optionsListOnlyChosenConnectors` still pass unchanged.
- [ ] **Step 2: Run them to see them fail.** `scripts/fetch-bun.sh && Vendor/bun/bun test Tests/plugins/topic-agent.test.ts`. Expected: FAIL.
- [ ] **Step 3: Implement.** Bump `Plugins/topic-agent/plugin.json`'s `version` to `0.3.0`: the shipped-plugin Update keys on it.
- [ ] **Step 4: Run** `Vendor/bun/bun test Tests/plugins` and `source scripts/env.sh && swift test --filter TopicAgentPluginTests`. Expected: PASS.
- [ ] **Step 5: Commit** `git commit -m "Topic agent: loads its project's CLAUDE.md, skills and memory"`

#### 9F: `singularity.topic.projectFiles` (the owner-approved fallback)

**Files:**
- Create: `Sources/SingularityCore/Topics/TopicProjectFiles.swift`.
- Modify: `Sources/Singularity/App/AppState+TopicCards.swift` (`case "topic.projectFiles"`), `Sources/Singularity/Plugins/PluginManager.swift` (doc of `answerTopicRequest`), `Resources/plugin-host/host.ts` (`topic.projectFiles`), `docs/plugins/AUTHORING.md` (Topics).
- Modify: `Plugins/topic-agent/background.ts`, where `startRunNow` fetches the files.
- Modify: `Plugins/topic-agent/provider-topic.ts`. `sdkOptions` gets `projectPrompt?: string`; `PROJECT_PROMPT_BUDGET` and `projectPrompt(files)` are new. Skills are passed per Q12, if the result file found a way.
- Bump `plugin.json` `version` to `0.3.0`.
- Test: `Tests/SingularityCoreTests/TopicCardsTests.swift`, `Tests/SingularityAppTests/TopicCardTests.swift`, `Tests/plugins/topic-agent.test.ts`

**Interfaces:**
- Produces:
  - Core `public enum TopicProjectFiles`:
    - `static let maxFileBytes = 64 * 1024`, `static let maxTotalBytes = 512 * 1024`, `static let maxMemoryFiles = 200`;
    - `static func memoryNames(_ entries: [String]) -> [String]`: `.md` names only, no `/`, no leading `.`, sorted, `MEMORY.md` first, at most `maxMemoryFiles`;
    - `static let projectNames = ["CLAUDE.md", ".claude/CLAUDE.md"]`.
  - App `topic.projectFiles {topicID}` answers `{ ok: true, files: [{ name, text }] }`:
    - It answers only for an open topic in a Space with Topics on (`topicProgramContext`).
    - Names are `CLAUDE.md`, `.claude/CLAUDE.md` and `memory/<name>`.
    - The answer is empty for the work folder.
    - Every path is resolved off the main actor and must stay inside its root (`TopicReadRoots.isInside` on the resolved path). Only regular UTF-8 files are read, within the byte limits; a file over its limit is left out.
    - The text is never logged.
    - It is refused with "not a topic" otherwise.
  - `host.ts`: `topic.projectFiles(topicID: string): Promise<{ ok, files } | { ok: false, error }>`, behind `reach.topics`.
  - `provider-topic.ts`: `export const PROJECT_PROMPT_BUDGET = 200_000` (characters) and `export function projectPrompt(files: { name: string; text: string }[], includeMemory: boolean): string`.
    - It holds the project's instructions under a plain heading, and memory under another when `includeMemory` (from Q8).
    - It goes in order, within the budget. Memory files that don't fit are listed by name as "not loaded".
    - This is the owner's own text, not marked untrusted (spec "Untrusted?").
  - `sdkOptions`'s `systemPrompt.append` is `TOPIC_SYSTEM_PROMPT` plus `projectPrompt`.

- [ ] **Step 1: Write the failing tests.**
  - Core: `memoryNamesOrderAndLimits`.
  - App:
    - `projectFilesReturnsClaudeMdAndMemoryOnly`: a temp project with `CLAUDE.md`, `.claude/CLAUDE.md`, `secret.txt` and a temp account with `projects/<slug>/memory/{MEMORY.md,a.md}`. Only those four come back.
    - `projectFilesRefusedForAClosedTopicOrTopicsOff`.
    - `projectFilesSkipALinkOutOfTheFolder`.
    - `projectFilesEmptyForTheWorkFolder`.
    - `projectFilesNeedsTheTopicsPermission`.
  - Plugin:
    - `theRunAppendsTheProjectsInstructions`: the fake program's argv carries the appended prompt.
    - `memoryIsAppendedOnlyWhenItDoesNotLoadByItself`.
    - `projectPromptKeepsTheBudget`.
    - `aRefusedProjectFilesCallStillStartsTheRun`.
- [ ] **Step 2: Run them to see them fail.** `source scripts/env.sh && swift test --filter "TopicCardsTests|TopicCardTests"` and `Vendor/bun/bun test Tests/plugins/topic-agent.test.ts`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** the same commands, plus `swift test --filter TopicAgentPluginTests`. Expected: PASS.
- [ ] **Step 5: Commit** `git commit -m "Topic agent: the project's CLAUDE.md and memory through topic.projectFiles"`

### Task 10: The queue and Send now in the topic's background

**Files:**
- Modify: `Plugins/topic-agent/background.ts`:
  - the `Topic` type;
  - the `state()` function;
  - `case "send"`, `"stop"` and `"newChat"`, and the new `"unqueue"` and `"sendNow"`;
  - `onEvent`'s `"done"`, and `stopRun`.
  - The header comment lists the new messages.
- Test: `Tests/plugins/topic-agent.test.ts`

**Interfaces:**
- Produces:
  - The `Topic` type gains:
    - `ownerQueue: { id: string; text: string }[]`. The name differs on purpose: the existing `queued` stays the quiet turn's message.
    - `sendAfterStop: string | null`.
  - The state gains `queue: { id: string; text: string }[]`.
  - `send {text}` changes:
    - While `status === "answering"` (an owner turn, a card waiting, or a quiet turn's waiting message), it appends to `ownerQueue` and returns the state. It no longer answers "Wait for the answer, or press Stop.".
    - When the joined queue would pass `MAX_TEXT_LENGTH` it is refused: `{ error: "The queue is full. Send it now, or wait." }`.
    - During a quiet turn, today's path (`interruptQuiet`) stays: that message is an ordinary sent one, not queued.
  - `unqueue {id}` removes one; an unknown id gives `{ error: "That message already went." }`.
  - `sendNow {text}`:
    - It captures `[...ownerQueue texts, text].filter(nonempty).join("\n\n")`. Over `MAX_TEXT_LENGTH` it is refused with "That message is too long." and nothing changes.
    - It clears the queue, sets `sendAfterStop`, and denies cards as Stop does.
    - While answering, it interrupts the turn and sends `sendAfterStop` when the turn ends. With no end after `STOP_WAIT_MS` (5 s), it calls `stopRun` and then sends `sendAfterStop`, read before `stopRun`, in a new run that resumes the session.
    - Not answering, it sends at once.
  - When an owner turn ends (`done`):
    - `sendAfterStop` goes, if set.
    - Otherwise, if the turn ended by itself (not by Stop), a non-empty `ownerQueue` goes as one user message (joined by `"\n\n"`, in order), and the queue is then empty.
    - Controller ruling: **Stop keeps the queue** and sends nothing. The bubbles stay; the next `send` (not answering) sends the queue plus its text as one message, and Send now does the same. Pressing Stop means "stop", so nothing new should start by itself. The ✕ takes a message back.
  - New Chat and `stopRun` (the program ending, idle, an error, making room) clear the queue.

- [ ] **Step 1: Write the failing tests.**
  - `sendWhileAnsweringQueues`: the state's `queue` has the text, and the fake program got nothing new.
  - `theQueueGoesAsOneMessageWhenTheTurnEnds`: the fake program's next prompt is `"a\n\nb"`, and messages end with that user message.
  - `unqueueTakesOneBack`.
  - `sendNowStopsTheTurnAndSendsQueuePlusDraft`.
  - `sendNowAfterNoEndStopsTheRunAndStillSends`: use the fake clock to advance 5 s. A new program resumes the stored session and receives the captured text.
  - `stopKeepsTheQueueForTheNextSend`: after Stop the fake program gets nothing; the state still has the queue; the next `send "c"` delivers `"a\n\nb\n\nc"`.
  - `sendNowIsCappedAtTheMessageLimit`.
  - `newChatAndTheProgramEndingClearTheQueue`.
  - `aMessageDuringAQuietTurnIsNotQueued`.
  - `aWaitingCardStillQueues`.
  - `theQueueIsCappedAtTheMessageLimit`.
- [ ] **Step 2: Run them to see them fail.** `Vendor/bun/bun test Tests/plugins/topic-agent.test.ts`. Expected: FAIL.
- [ ] **Step 3: Implement.** If Task 9 didn't run, bump `plugin.json`'s `version` to `0.3.0` here.
- [ ] **Step 4: Run** `Vendor/bun/bun test Tests/plugins`. Expected: PASS.
- [ ] **Step 5: Commit** `git commit -m "Topic agent: a queue while it answers, and Send now"`

### Task 11: The stream page: queued bubbles, Return queues, Send Now

**Files:**
- Modify: `Plugins/topic-agent/stream-view.ts`. `TopicState.queue`; `QUEUED_LABEL`; `composeButtons`.
- Modify: `Plugins/topic-agent/stream.tsx`. In `Footer`, `send()` and `Conversation`, the queued bubbles follow the messages.
- Modify: `Plugins/topic-agent/stream.css`. Add `.queued` (dimmed).
- Test: `Tests/plugins/topic-agent-page.test.ts`

**Interfaces:**
- Consumes: `send`, `unqueue {id}`, `sendNow {text}`, and `state.queue` (Task 10).
- Produces:
  - `TopicState.queue?: { id: string; text: string }[]`.
  - `export const QUEUED_LABEL = "Queued"`.
  - `export function composeButtons(status: Status): ("send" | "stop" | "sendNow")[]`. While answering it returns `["stop", "sendNow"]`, else `["send"]`.
  - `canSend(status)` is true while answering too, and false only for `programsOff`.
  - The "Send Now" button is disabled when the draft and the queue are both empty. Return while answering calls `send()`, which clears the input as today.
  - Each queued bubble is a dimmed owner bubble showing the text as a text node, `QUEUED_LABEL`, and a ✕ `button` (`aria-label="Take back"`) that posts `unqueue`.

- [ ] **Step 1: Write the failing tests.**
  - `returnWhileAnsweringQueues`: it posts `send`, and the input is empty.
  - `queuedBubblesShowDimmedWithAnX`: class `queued`, the label "Queued", and ✕ posts `{type:"unqueue", id}`.
  - `sendNowSendsTheDraft`: it posts `{type:"sendNow", text}`.
  - `sendNowIsDisabledWithNothingToSend`.
  - `queuedTextIsATextNode`, via `textNodes`.
  - `composeButtonsByStatus`.
- [ ] **Step 2: Run them to see them fail.** `Vendor/bun/bun test Tests/plugins/topic-agent-page.test.ts`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `Vendor/bun/bun test Tests/plugins`. Expected: PASS.
- [ ] **Step 5: Commit** `git commit -m "Topic chat: queued messages, Return queues while it answers, Send Now"`

### Task 12: Whole suite, CLAUDE.md and the spec's "As built"

**Files:**
- Modify: `CLAUDE.md`:
  - the sidebar's tab list: folders in Pinned/Tabs, `Folder.place`, `SidebarEntry`, the folder payload, the header's `SidebarDragHandle`;
  - the topic view: Make Topic from a tab, the pill's Close and ⌘W;
  - the topic agent: where it starts, the memory read root, and the ruling's loading (and `topic.projectFiles` under F);
  - Architecture's `Tests/` list: `FolderPlaceTests` and `FolderMoveTests`.
- Modify: `docs/superpowers/specs/2026-12-10-sidebar-topics-polish-design.md`. Add an "As built" section with:
  - the storage chosen;
  - the spike's answers and the ruling (a link to the result file);
  - Stop and the queue;
  - "Make Topic" inside a folder: last among its child folders;
  - every deviation;
  - "Not tried by hand", kept and extended.
- Modify: `docs/plugins/AUTHORING.md`, if 9F.

- [ ] **Step 1: Run the whole suite.** `scripts/test.sh`. Expected: PASS, with the Bun plugin tests run, since `Vendor/bun` is fetched.
- [ ] **Step 2: Build the app.** `scripts/build-app.sh` builds and signs `build/Singularity.app`.
- [ ] **Step 3: Write the docs above.** CLAUDE.md's existing rules stay word for word except where this work changed them.
- [ ] **Step 4: Commit** `git commit -m "Docs: sidebar and topics polish as built"`

---

## Self-review

- **Spec coverage.**
  - Item 1 is Task 6.
  - Items 2 and 6 are Tasks 2–5: storage, migration, drags, refusals, the menu and hidden folders.
  - Item 3 is Tasks 1, 8 and 9: the spike, where it starts, the read root, and the loading per the ruling.
  - Item 4 is Task 7.
  - Folders migrate to the **top** of Pinned, as the spec says. The spec's reason ("closest to where they are drawn today", which is under Pinned's tabs) points at the bottom instead. The owner should confirm. The change would be one line, in the decode migration's first `after`.
  - Item 5 is Tasks 10–11.
  - Docs and "As built" are Task 12.
  - The spec's "undo works as for any tab" has nothing to build: no tab undo exists (Task 7 facts).
- **Names checked against the code.**
  - Existing names: `Space.moveFolder(_:into:)` (kept), `moveTab(_:to:atRow:)`, `moveSplit(_:to:atRow:)`, `sidebarItems(in:)`, `SidebarSection`, `TabDrop`, `TabDragPayload`, `makeTopic(fromFolder:in:)`, `folderNestsWithTopic`, `effectiveProject(ofFolder:)`, `topicProgramContext`, `TopicReadRoots.Inputs`, `TopicStrip`/`TopicPill`, `closeTabCommand`, `closeTab(_:in:confirmIfBusy:byAgent:)`, `sdkOptions`, `Topic.queued`.
  - New names avoid clashes: `ownerQueue`, not `queued`; the `sendNow {}` message, beside the existing `sendNow()` function; `FolderSection`, not a second `SidebarSection`.
- **Order.** The spike comes first. The folder tasks build on each other (2→3→4→5). Make Topic needs Task 3's moves. The memory tasks read the result file by its fixed path. The queue (10) comes before the page (11).
