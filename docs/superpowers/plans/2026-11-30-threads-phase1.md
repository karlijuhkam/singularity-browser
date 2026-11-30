# Threads, phase 1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to work
> through this plan task by task; track steps with the checkbox (- [ ]) syntax.

**Goal:** threads as Markdown files in one folder, the overview above the Space rail, capture from
a global hotkey, close with one key, the stale rule, and a plain-facts "where I left off". No AI,
no plugin change, no change to the door.

**Architecture:** pure rules and file text in `SingularityCore/Threads/` (text in, text out, an
injected clock); the app's `ThreadCenter` (`state.threads`) watches the folder with the existing
`ArtifactWatcher`, does coordinated I/O and feeds the rules with facts it already has (the inbox,
`InboxCenter.board`, Spaces); SwiftUI views for the overview; one file talks to Carbon.

**Tech Stack:** Swift, SwiftUI/AppKit, Carbon `RegisterEventHotKey`, `NSFileCoordinator`, Swift
Testing. No new dependency.

**Spec:** `docs/superpowers/specs/2026-11-30-overview-threads-design.md` (approved 2026-11-30;
"Decided by the owner" answers the open questions).

## Global Constraints

- `source scripts/env.sh` before any `swift` command; the full gate is `scripts/test.sh`.
- No test touches the real threads folder, a vault or `~/Singularity`: app tests use
  `TestAppState.make(root: TestAppState.makeRoot())` and a threads folder under that root.
- No test registers a Carbon hotkey (the `HotKeyRegistrar` seam), makes a window key, starts a
  shell (`terminalHandleOverride`) or runs `claude`. A copy with `SINGULARITY_HOME` never
  registers the hotkey unless `SINGULARITY_REAL_HOTKEY=1` is set by hand.
- Every app suite is nested in `AppTests` and starts `MainRunLoopGuard` first.
- Thread files are untrusted: titles and text are drawn with `Text(verbatim:)`; nothing from a
  file is parsed as Markdown or HTML on screen.
- The app never creates a thread file except at capture, never deletes one, never renames one;
  the only moves are into and out of `Closed/` and the owner-confirmed folder move.
- Verify Carbon's `RegisterEventHotKey` / `InstallEventHandler` and `NSFileCoordinator` signatures
  in the current SDK before use (CLAUDE.md: don't rely on memory).

## Review Focus

| Edge case | Covered by |
|---|---|
| Unknown frontmatter lines (Obsidian `tags:` list) survive every patch | Task 1 `patchKeepsUnknownLinesInPlace` |
| Our key with a list value → thread read-only for the app | Task 1 `unreadableOwnKeyBlocksWrites` |
| No frontmatter, CRLF, BOM, empty file | Task 1 round-trip tests |
| Only "Where I left off" is replaced; owner's body untouched | Task 1 `replacesOnlyLeftOffSection` |
| Space/folder renamed, deleted, ambiguous name | Task 2 `ThreadPointerTests` |
| Outside edit counts as a move (mtime > moved + 60 s) | Task 3 `outsideEditCountsAsMove` |
| Stale numbers 3/5/1/2 days, snooze is not a move | Task 3 `ThreadRulesTests` |
| Duplicate `id` (a copied file) | Task 2 `duplicateIDOlderKeeps` |
| Capture with the folder missing → pending folder, moved later | Task 4, Task 7 `captureFallsBackToPending` |
| File changed between read and rename → retry, never clobber | Task 7 `writerRereadsOnRace` |
| Dwell 3 min / away 2 min / quit / idle 15 min / max 1 note per 10 min | Task 5 `LeaveRulesTests` |
| Leave note reads only the thread's own folder; no page/screen/agent text | Task 5 `factsStayInFolder`, Task 10 |
| Hotkey never registered in tests or test copies | Task 8 `HotKeyPolicyTests` |
| Overview keys never act inside a text field | Task 9 `lettersIgnoredWhileEditing` |
| Folder setting change asks once, never overwrites | Task 11 `folderMoveNeverOverwrites` |

---

### Task 1: Core — `ThreadFile` (parse and patch)

**Files:** Create `Sources/SingularityCore/Threads/ThreadFile.swift`; Test
`Tests/SingularityCoreTests/ThreadFileTests.swift`.

**Interfaces — Produces:**
- `struct ThreadFile { var fields: ThreadFields; var unreadable: Set<ThreadKey>; var title: String?; var leftOff: String?; init(text: String) }` — parses a strict frontmatter subset (`key: value`, plain or double-quoted scalars) and the body's first `# ` heading and `## Where I left off` section.
- `enum ThreadKey: String, CaseIterable` — `id, status, holder, waitingOn = "waiting-on", next, space, spaceID = "space-id", folder, folderID = "folder-id", created, moved, closed, snoozedUntil = "snoozed-until", captured` (the spec's table order).
- `struct ThreadPatch { var set: [ThreadKey: String]; var remove: Set<ThreadKey>; var leftOff: String?; var heading: String? }`
- `static func ThreadFile.apply(_ patch: ThreadPatch, to text: String) -> String?` — nil when the patch touches an unreadable key. Existing keys change in place, new keys are appended at the end of the frontmatter in `ThreadKey` order, a missing frontmatter block is created, the left-off section is replaced or inserted right after the title. Quoting rule: quote when the value starts with a YAML indicator or contains `: ` or ` #`. Line endings and a BOM are kept as found.

- [ ] Tests: `parsesOwnKeys`, `noFrontmatterIsDefaults`, `patchKeepsUnknownLinesInPlace`, `unreadableOwnKeyBlocksWrites`, `replacesOnlyLeftOffSection`, `insertsLeftOffAfterTitle`, `quotesWhenNeeded`, `keepsCRLFAndBOM`, `roundTripWithoutPatchIsIdentical`.
- [ ] Run `swift test --filter ThreadFileTests` (fails: no type). Implement. Run again (passes).
- [ ] Commit "Threads: ThreadFile parse and patch".

### Task 2: Core — `ThreadFolder`, identity, `ThreadPointer`

**Files:** Create `Threads/ThreadFolder.swift`, `Threads/ThreadPointer.swift`; Tests
`ThreadFolderTests.swift`, `ThreadPointerTests.swift`. Modify `Notes/NoteFiles.swift` only to make
`contained(_:root:)` `public` (or `package`) so containment is shared, not copied.

**Interfaces — Produces:**
- `ThreadFolder.isThreadFile(relativePath:) -> Bool` (top level or `Closed/`, `.md`, not hidden), `maxBytes = 1_048_576`, `closedFolder = "Closed"`, `file(_ relativePath: String, root: URL) -> URL?` (through `NoteFiles` containment), `captureFileName(line: String, taken: Set<String>) -> String` (first 8 words through `NoteFiles.fileName`, cut at 60, " 2", " 3"…).
- `ThreadIdentity.resolve(_ threads: [(path: String, id: UUID?, created: Date?)]) -> [String: UUID?]` — duplicate ids: the older `created` keeps it.
- `enum PointerResult { case resolved(spaceID: UUID, folderID: UUID); case spaceOnly(spaceID: UUID, folderGone: Bool); case noPlace(namedSpace: String?) }` and `ThreadPointer.resolve(fields:spaces:) -> PointerResult` (ids first, then a unique case-insensitive name).

- [ ] Tests: `onlyTopLevelAndClosed`, `hiddenAndLargeRefused`, `captureNamesAreUnique`, `duplicateIDOlderKeeps`, `idBeatsName`, `uniqueNameFallback`, `ambiguousNameIsNoPlace`, `deletedFolderFallsBackToSpace`, `deletedSpaceKeepsName`.
- [ ] Fail, implement, pass. Commit "Threads: folder rules, identity, pointers".

### Task 3: Core — `ThreadRules` (state, moved, stale, sections)

**Files:** Create `Threads/ThreadRules.swift`; Test `ThreadRulesTests.swift`.

**Interfaces — Produces:**
- `struct ThreadFacts { needsYou: [UUID: Int] /* tab → entries */; board: [UUID: TerminalBoard.Row]; }` and `ThreadRules.tabs(inFolder:of:) -> [UUID]` (uses `Space.isFolder(_:inside:)` and `Space.folderShowing`).
- `enum ThreadState { case closed, needsYou(Int), agentWorking, mine, agent(TerminalBoard.Row?), waitingOn(String?) }` and `ThreadRules.state(fields:pointer:space:facts:) -> ThreadState`.
- `ThreadRules.lastMove(fields:modified:) -> Date` (mtime counts when > `moved` + 60 s).
- `ThreadRules.quietDays` = mine 3, waitingOn 5, agent 1, captured 2; `isQuiet(…, now:) -> Bool` (open, not snoozed, not live).
- `enum OverviewSection: CaseIterable { needsYou, goneQuiet, captured, mine, withAgents, waitingOnOthers, noPlace, closed }` and `ThreadRules.sections(_ threads: [ThreadSummary], now:) -> [(OverviewSection, [ThreadSummary])]` (one section per thread, the spec's order, gone quiet capped at 5 plus a count, closed limited to 7 days); `railCount` = needs you + gone quiet.
- `ThreadRules.holderAtLeave(current:folderHasWorking:folderHasWaiting:) -> String?` (agent ↔ me, never touches `other`).

- [ ] Tests: `needsYouBeatsWorking`, `spaceWithoutFolderHasNoLiveState`, `outsideEditCountsAsMove`, `staleNumbers` (each kind at N−1 h and N d), `snoozeIsNotAMove`, `capturedMarkOnlyWhileUnsorted`, `sectionOrderAndCaps`, `holderAtLeaveNeverTouchesOther`.
- [ ] Fail, implement, pass. Commit "Threads: state, stale rule, sections".

### Task 4: Core — `CaptureRules`

**Files:** Create `Threads/CaptureRules.swift`; Test `CaptureRulesTests.swift`.

**Interfaces — Produces:** `CaptureRules.clean(_ line: String) -> String?` (newlines → spaces, `InboxText.clean` with limit 1000, trimmed, nil when empty); `CaptureRules.contents(line:place:id:now:) -> String` (frontmatter `id, status: open, holder: me`, place ids and names, `created`, `moved`, `captured`; body `# <line>`); `CaptureRules.pendingFolderName = "threads-pending"`.

- [ ] Tests: `cleansAndTrims`, `emptyIsNil`, `contentsParseBack` (through `ThreadFile`), `noPlaceWritesNoSpaceKeys`.
- [ ] Fail, implement, pass. Commit "Threads: capture rules".

### Task 5: Core — `LeaveRules` (dwell, leave, facts text)

**Files:** Create `Threads/LeaveRules.swift`; Test `LeaveRulesTests.swift`.

**Interfaces — Produces:**
- `struct LeaveMachine` with `mutating func handle(_ event: LeaveEvent, now: Date) -> [UUID]` (thread ids whose leave note is due). `LeaveEvent`: `.inThreads(Set<UUID>, goneTo: UUID?)` (where the front selection is now; the last Go target wins), `.appInactive`, `.idle`, `.quit`, `.tick`. Constants: dwell 180 s, away 120 s, idle 900 s, at most one note per thread per 600 s.
- `struct LeaveFacts { tabs: [(kind: String, title: String, host: String?, file: String?, selected: Bool)]; terminals: [(folder: String, program: String?, state: TerminalBoard.State, since: Date)]; waiting: [(kind: String, agent: String)] }` and `LeaveRules.text(_ facts: LeaveFacts, now: Date) -> String` (dated stamp line `*… · written by Singularity*`, at most 8 bullets, titles cleaned and cut at 80).

- [ ] Tests: `passingThroughWritesNothing`, `dwellThenAwayWrites`, `quickLookElsewhereIsNotALeave`, `quitLeavesAtOnce`, `idleIsALeave`, `oneNotePerTenMinutes`, `lastGoWinsWhenFoldersShared`, `textCapsAndCleans`, `noAgentTextInFacts` (the type has no field for it).
- [ ] Fail, implement, pass. Commit "Threads: leave machine and facts text".

### Task 6: Core — settings and window record

**Files:** Modify `Settings/AppSettings.swift` (`threadsFolder: String? = nil` → nil means `<root>/threads`; `captureHotKey: String? = "Control+Option+Space"`, empty string = off; decoded with `decodeIfPresent … ?? defaults`, as at :112), `Model/BrowserWindow.swift` (`showsOverview: Bool = false`: CodingKey, decode with `decodeIfPresent ?? false`, encode), `Agent/AgentKeys.swift` (`KeyChord.carbonModifiers: UInt32`, and refuse a character whose code is 0 for the hotkey), `Persistence/Paths.swift` (`threadsDefaultDirectory`, `threadsPendingDirectory`). Tests: `SettingsTests`, `BrowserWindowTests`, `KeyChordTests` additions.

- [ ] Tests: `oldSettingsGetThreadDefaults`, `hotKeyOffIsEmpty`, `windowWithoutOverviewKeyDecodes`, `carbonModifiersMatch`.
- [ ] Fail, implement, pass. Commit "Threads: settings, window record, hotkey chord".

### Task 7: App — `ThreadCenter` and `ThreadWriter`

**Files:** Create `Sources/Singularity/Threads/ThreadCenter.swift`, `ThreadWriter.swift`; Modify
`App/AppState.swift` (own `threads`, start it after spaces load, stop at quit after the leave
notes); Test `Tests/SingularityAppTests/ThreadCenterTests.swift`.

**Interfaces — Produces:**
- `@MainActor @Observable final class ThreadCenter { var threads: [ThreadSummary]; var folderMissing: URL?; func capture(line:place:) -> CaptureOutcome /* .saved(path) | .pending */; func apply(_ patch: ThreadPatch, to id: ThreadSummary.ID) async; func close(_:) async; func reopen(_:) async; func movePending() }`.
- Watches the folder with `ArtifactWatcher(root:onChange:)` (an empty change list = rescan); reads off the main actor through `NSFileCoordinator`; capture writes synchronously (temp file + rename) and falls back to `<root>/threads-pending/`.
- `ThreadWriter.write(patch:path:)`: fresh coordinated read → `ThreadFile.apply` → temp + rename, keeping mode, retry ×3 when modification date or size changed, no write when `apply` returns nil; waits while a note tab of the same file has unsaved typing (`NoteRegistry`).

- [ ] App tests (temp root, fixture files): `readsTopLevelAndClosed`, `outsideRewriteIsSeen`, `outsideRenameKeepsIdentity`, `writerRereadsOnRace`, `captureFallsBackToPending`, `pendingMovesWhenFolderReturns`, `closeMovesIntoClosedAndReopenBack`, `neverDeletes`.
- [ ] Fail, implement, pass. Commit "Threads: ThreadCenter and writer".

### Task 8: App — capture hotkey and panel

**Files:** Create `Threads/CaptureHotKey.swift` (the only file importing Carbon; a
`HotKeyRegistrar` protocol, the real one and `RecordingHotKeyRegistrar` for tests),
`Threads/CapturePanel.swift` (`NSPanel`, `.nonactivatingPanel`, SwiftUI field, place line, Tab,
Return / ⌘Return / Esc with a 10-minute draft); Core `Threads/HotKeyPolicy.swift`
(`mayRegister(environment:isBundle:) -> Bool`); Tests `HotKeyPolicyTests` (Core),
`CapturePanelTests` (app).

- [ ] Tests: `testCopyNeverRegisters`, `realHotkeySwitchAllows`, `bareBinaryNeverRegisters`; app: `returnSavesBeforeClose` (file exists when the panel's close callback runs), `placeIsFrontSpaceAndFolderWhenActive`, `tabTogglesNoPlace`, `escKeepsDraft`, `newlinesBecomeSpaces`. The panel is shown with a test flag that never makes it key.
- [ ] Fail, implement, pass. Commit "Threads: capture hotkey and panel".

### Task 9: App — the overview

**Files:** Create `Threads/OverviewView.swift` (sections, rows, detail pane, filter),
`Threads/OverviewButton.swift`; Modify `Sidebar/SpaceRail.swift` (button above
`InboxRailButton()` at :12), `App/MainView.swift` (`browser(windowWidth:)` shows `OverviewView`
in place of `ContentArea` and the tab list while the window's `showsOverview` is set; the rail
stays), `App/AppState+Windows.swift` (live `showsOverview` in `liveRecord`/`loadIntoLiveFields`),
create `App/AppState+Threads.swift` (`toggleOverview`, `goToThread`, `closeThread`, undo stack,
the in-memory last tab per thread), `App/Commands.swift` (View → Overview ⌃⌘O beside Show Inbox
:137; Thread menu; ⌃⌘⌫ Close Thread), `Palette/PaletteItem.swift` (`show-overview`,
`close-thread` commands). Test `OverviewTests.swift`.

- [ ] Tests: `buttonTogglesWindowMode`, `spaceClickLeavesOverview`, `rowsInSpecOrder`, `goSelectsFolderAndLastTab`, `goWithEmptyFolderMakesHomeThere`, `xClosesAndUndoReopens`, `nWritesNext`, `wAndMSetHolder`, `sSnoozesSevenDays`, `lettersIgnoredWhileEditing`, `inboxEntriesShowOnThreadRow`, `entriesOutsideThreadsListedWithShow`, `titlesAreVerbatim`; a render in a window that never becomes key (`SG_OVERVIEW_SNAPSHOT=<file.png>` writes a picture).
- [ ] Fail, implement, pass. Commit "Threads: the overview".

### Task 10: App — place picker, leave notes, launch rule

**Files:** Modify `App/AppState.swift` (`PaletteMode.threadPlace(threadID:)`, every exhaustive
`switch mode` in `PaletteItem.swift` :129, :138 and `CommandPaletteView.swift` :88; the picker
branches before the `selectedSpace` guard at :30 and lists Spaces with `foldersInTreeOrder`),
`AppState+Threads.swift` (feed `LeaveMachine` from `loadSelectedTab`, `activateWindow`, app
active/inactive, an idle timer and quit; build `LeaveFacts` from the thread's folder only;
write through `ThreadWriter` with `holderAtLeave`; the first-launch-of-the-day rule (no launch
since 04:00 → every window `showsOverview`), kept as a last-launch date in `state.json`).
Test `ThreadLeaveTests.swift`.

- [ ] Tests (fake clock, fake terminals): `pickerSetsIdsAndNames`, `leaveNoteAfterDwellAndAway`, `factsStayInFolder` (a tab in a sibling folder is absent), `noPageOrScreenText`, `quitWritesLeaveNotes`, `firstLaunchOfDayOpensOverview`, `secondLaunchRestores`.
- [ ] Fail, implement, pass. Commit "Threads: place picker, leave notes, launch rule".

### Task 11: App — Settings rows and the folder move

**Files:** Modify `Settings/SettingsView.swift` (`GeneralSettings` :47: a "Threads" section with
the folder, Choose…, Show in Finder; "Capture a thread" with a chord field that records, Off,
and the registration error); `AppState+Threads.swift` (`changeThreadsFolder(to:)`: when the old
folder has threads, one alert "Move N threads to <folder>?" with Move / Leave, no default button;
Move uses the writer's rules and adds " 2" on a name clash). Test `ThreadSettingsTests.swift`.

- [ ] Tests: `folderMoveAsksOnce`, `folderMoveNeverOverwrites`, `leaveKeepsOldFolderUnread`, `hotKeyChangeReregisters` (recording registrar).
- [ ] Fail, implement, pass. Commit "Threads: settings and folder move".

### Task 12: Docs and full gate

- [ ] `CLAUDE.md`: architecture tree entries (`SingularityCore/Threads/`, `Singularity/Threads/`), a "Threads and the overview" block of things to keep (the file rules, the writer, the hotkey policy, sixth known exception: the threads folder, `threads-pending/`), the test seams.
- [ ] Spec: an "As built" section (what differs, what was not tried by hand: the real hotkey from another app, iCloud placeholders, a phone edit while the app runs).
- [ ] `IDEAS.md`: update the item (phase 1 built; phases 2 and 3 waiting for their plan).
- [ ] `scripts/test.sh` passes; `APP=/private/tmp/sg-app/Singularity.app scripts/build-app.sh` builds.
- [ ] Commit "Threads phase 1: docs".