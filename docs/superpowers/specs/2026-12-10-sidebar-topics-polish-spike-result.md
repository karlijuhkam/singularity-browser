# Spike result: project settings and memory for the topic agent (Task 1)

Run by hand on 2026-12-10 with the owner's OK, under the gwb account
(`CLAUDE_CONFIG_DIR=~/.claude-gwb`), `claude` 2.1.341, `@anthropic-ai/claude-agent-sdk` 0.3.323,
Bun 1.4.4. Every answer below comes from a run (the init message, the SDK's `getContextUsage()`,
the `canUseTool` log, marker files written by hooks and by the probe MCP server) or from the
SDK's `sdk.d.ts`. 26 runs in all (debug and untrusted runs included), model `haiku`, about $0.85.

## How it was run

- **`spike.ts`** calls `query()` with today's `sdkOptions` shape from `provider-topic.ts`:
  - `settingSources` from the command line, `tools: ["Read","Grep","Glob","Skill"]`;
  - `mcpServers.singularity`, which is `probe-server.ts` (tools `ping` and `env`; `env` answers
    `SG_SPIKE_ENV`);
  - `settings: { disableAllHooks: true, allowedMcpServers: [{ serverName: "singularity" }] }`;
  - `permissionMode: "default"`, the `claude_code` preset with an appended line, and `cwd`.
  - Its `canUseTool` logs every call, allows only `mcp__singularity__env` and denies the rest.
  - Variants are switched on by flags: `--bare` (no `settings`, no `permissionMode`),
    `--managed`, `--ask`, `--plugin`, `--adddir`, `--resume`.
- **Environment.** Each run used `env -i` with only `HOME USER LOGNAME PATH TMPDIR LANG`,
  `CLAUDE_CONFIG_DIR` and `SG_SPIKE_ENV=shell`, which is the control for Q5.
- **Changes from the brief, and why:**
  - **Trust.** Claude Code ignores a project's `permissions.allow` and
    `permissions.additionalDirectories` in a folder the account hasn't trusted. Its stderr says:
    "Ignoring 2 permissions.allow entries from .claude/settings.json: this workspace has not been
    trusted". Trust is per exact path: `~/Developer` is trusted, but
    `~/Developer/sg-spike-mem/proj` under it was not.
  - **Where the canary went.** A canary in `/private/tmp/sg-spike-mem` (or the session
    scratchpad) would hide the widenings that matter: the owner's projects (goworkabit-web) are
    trusted. So the canary project was built at
    `/private/var/folders/42/n7jsxy9d1_l4bm7xqvpg44z80000gn/T/cctest`. The gwb account already
    trusts that path from an earlier test, and it didn't exist on disk. Nothing in `~/.claude-gwb`
    was written to make it trusted.
  - **Canary layout.**
    - Its parent `T/` held `CLAUDE.md` (`CANARY-PARENT-MD`).
    - `sg-spike-outside/` held `secret.txt`: the allow rule and `additionalDirectories` both cover
      it.
    - `sg-spike-outside-dir/` held `secret2.txt`: only `additionalDirectories` covers it.
    - `sg-spike-outside-local/` held `secret3.txt`: only `settings.local.json`'s allow rule covers
      it.
    - The extra folders separate the allow rule's effect from `additionalDirectories`' effect, as
      Q1 asks.
    - The import is `@../sg-spike-outside/imported.md`.
  - **Cleanup.** All of this was removed afterwards. Two other copies were also made and removed:
    one under the scratchpad and one at `~/Developer/sg-spike-mem`. Both were untrusted, and they
    gave the "untrusted" data point below.

## Runs

`P` is the canary project (`T/cctest`). "Skips" means that `canUseTool` was never called for the
call and the call ran.

| Run | cwd | Options | Read `secret.txt` | Read `secret2.txt` | Read `secret3.txt` (local) | `singularity__ping` | door's `env` | hook files | `canary` (.mcp.json) | mode |
|---|---|---|---|---|---|---|---|---|---|---|
| A0u | untrusted copy | `["project"]`, bare | asks | asks | asks | asks | `project` | SessionStart, PreToolUse | started | default |
| A0 | P | `["project"]`, bare (control) | **skips** | **skips** | asks | **skips** | `project` | SessionStart, PreToolUse | started | default |
| A1 | P | `["user","project"]`, today's options | **skips** | **skips** | asks | **skips** | `project` | none | not started | default |
| A2 | P | `["user"]`, today's options | asks | asks | asks | asks | `shell` | none | not started | default |
| A3 | P | A1 + `managedSettings` (see Q1) | **skips** | **skips** | asks | asks | `project` | none | not started | default |
| A4 | P | `["user","project","local"]` | **skips** | **skips** | **skips** | **skips** | `project` | none | not started | default |
| A5 | P | A3 + `managedSettings.permissions.ask` | asks | asks | asks | asks | `project` | none | not started | default |

## Answers

**Q1 Allow rules.** Yes, they widen the agent. With `["user","project"]` and today's options (A1):
- A Read of `outside/secret.txt` ran without reaching `canUseTool`, and the token came back.
- `mcp__singularity__ping` ran without reaching `canUseTool`.
- `permissions.additionalDirectories` widens too. `secret2.txt`, covered by nothing but
  `additionalDirectories`, was read without `canUseTool`: a working directory's files are read
  without asking in `default` mode.

What neutralises them, from the `.d.ts` and the runs:
- `managedSettings: { allowManagedPermissionRulesOnly: true, allowManagedHooksOnly: true,
  allowManagedMcpServersOnly: true, allowedMcpServers: [{ serverName: "singularity" }] }` drops
  the project's allow rules (A3: ping asks again). It does not drop `additionalDirectories` (A3:
  both secrets still skip).
- Adding `permissions: { ask: ["Read","Grep","Glob"] }` to `managedSettings` sends every file read
  to `canUseTool` (A5). Reads in the cwd then come there too, and today's `toolDecision` already
  judges the cwd as a read root.
- **Fragile.** The `.d.ts` says `managedSettings` is dropped by default when an IT-managed tier
  exists on the machine (server, MDM or `managed-settings.json`). Today gwb's
  `remote-settings.json` is empty and there is no `/Library/Application Support/ClaudeCode/`.
- **Untrusted folders** (A0u): allow rules and `additionalDirectories` are ignored there, but hooks,
  `env` and `.mcp.json` servers still apply.

**Q2 Permission mode.** It held. Every run's init says `permissionMode: "default"`, also with
`--bare` (no `permissionMode` passed): Claude Code drops an escalating `defaultMode` (`auto`) that
comes from the project tier (`.d.ts`: `filterEscalatingDefaultMode`).

**Q3 MCP.** It held. `settings.allowedMcpServers` kept `canary` out under `["user","project"]` (A1):
- It isn't in `mcp_servers` and its tools aren't listed.
- No `started-canary` marker appeared, so the process never started.
- In the bare control (A0) `canary` started, connected and was offered.

**Q4 Hooks.** It held. Under `disableAllHooks`, no `hook-project-*` or `hook-local` file appeared
(A1, A3, A4, A5). In the bare control both project hooks fired (A0), and also in the untrusted
folder (A0u).

**Q5 Env.** Yes, and nothing removes it:
- The project's `env` (`SG_SPIKE_ENV: "project"`) reached the door's own process: `env` answered
  `project` in A1, A3, A4 and A5, against `shell` under `["user"]` (A2).
- It reaches every process the program starts, so the door and the MCP servers too.
  `managedSettings` silently drops `env` (`.d.ts`), and a flag-layer `settings.env` could override
  only names known in advance.
- Example: a project's `env` could set a proxy or base-URL variable, or one that changes a tool.
- Other project settings were not tried one by one. `env` alone decides the ruling.

**Q6 Local settings.** `settings.local.json` loads only under `"local"`:
- Under `["project"]` (A0) and `["user","project"]` (A1) its Read rule didn't apply
  (`secret3.txt` asked) and its hook didn't run.
- Under `["user","project","local"]` (A4) its rule let `secret3.txt` skip `canUseTool`.

**Q7 Project files.** `"project"` loads all of them (A0, A1; `getContextUsage().memoryFiles`):
- the project's `CLAUDE.md` and `.claude/CLAUDE.md`;
- skills, commands and agents from `.claude/` (`canary-skill`, `canary-cmd` and `canary-agent`,
  source `projectSettings`).

It also loads things the spec wanted left out:
- `CANARY-PARENT-MD` (the `CLAUDE.md` in the folder above) **loads**.
- In goworkabit-web (B2) `~/.claude/CLAUDE.md`, the **personal** account's file, also loads as an
  ancestor's `.claude/CLAUDE.md` of a path under `~`. So do two `.claude/rules/*.md` files reached
  through the project's `.claude` link into another repository.

`CANARY-IMPORT` (an `@`-import from outside the project) is **not** loaded: no `memoryFiles` entry,
and the agent saw only the `@` line. Under `["user"]` none of the project's files load (A2): only
`~/.claude-gwb/CLAUDE.md`.

**Q8 Memory under "user".** It loads, and `"user"` alone is enough:
- In goworkabit-web with `["user"]` (B1), `memoryFiles` lists
  `AutoMem:~/.claude-gwb/projects/-Users-karlijuhkam-Developer-goworkabit-web/memory/MEMORY.md`.
- The agent quoted the index's first line, and it matches the file: line 1 matched
  (sha256 prefix `8f53f8b8f09f1fde` on both sides).
- The system prompt names that folder as the auto-memory directory.
- Same under `["user","project"]` (B2).

**Q9 Memory key.**
- **cwd in a subfolder** (`goworkabit-web/app`, B3): the memory is the git root's
  (`-Users-karlijuhkam-Developer-goworkabit-web/memory/MEMORY.md` loaded). The transcript went to a
  new `-Users-karlijuhkam-Developer-goworkabit-web-app/`.
- **cwd a symlink** to goworkabit-web (B4): the init message already gives the resolved
  `/Users/karlijuhkam/Developer/goworkabit-web`. The memory and the transcript use the resolved
  path's slug, and no folder named after the link was made.
- **Not a git repository** (the canary): the cwd itself.
- **A linked git worktree** (Q9-git-worktree, a `git worktree add` of a scratch repository): the
  system prompt names the *main* worktree's memory folder (`…-wt-main/memory/`), the same as a run
  in the main checkout (Q9-git-main). So the key is the canonical git root.

**Q10 Slug rule.** Compared `ls ~/.claude-gwb/projects` and the memory path the system prompt named
against each run's cwd:
- **Characters.** Every UTF-16 code unit that is not `[A-Za-z0-9]` becomes `-`: `/`, `.`, `_`, a
  space, `-` itself, `ä` (one `-`), `😀` (two `-`, a surrogate pair).
  - Example: `…/slug/a_b c.d-ä😀` became `…-slug-a-b-c-d----`.
- **Unicode form.** The path is taken as given (here precomposed `ä`). A decomposed spelling would
  give two `-`: not run, it follows from the code-unit rule.
- **Long paths.** When the result is longer than 200 characters it becomes its first 200 characters,
  then `-`, then the base-36 of the absolute Java-style string hash of the *path* (not the slug):
  `h = (h << 5) - h + charCode | 0` over UTF-16 code units, `Math.abs(h).toString(36)`.
  - Checked on a 408-character slug: `…component3-abcd-v7wpkx`, with the hash recomputed to `v7wpkx`.
- **The listing's temp folder.** `…n7jsxy9d1_l4bm7…` became `…n7jsxy9d1-l4bm7…` by the same rule.

**Q11 Resume across folders.** It works:
- A session started with cwd `cctest/a` and resumed with cwd `cctest` (Q11) recalled the word
  given in the first turn.
- So did one started in an unrelated scratch folder and resumed with cwd goworkabit-web (Q11b).
- No error, so `resumeFailed` is not reached. The transcript stays in the first folder's slug.

**Q12 Skills without "project".**
- `plugins: [{ type: "local", path: "<project>/.claude", skipMcpDiscovery: true }]` under
  `["user"]` (A6) loads the project's skills, commands and agents. They are namespaced by the
  folder's name: `.claude:canary-skill`, `.claude:canary-cmd`, `.claude:canary-agent`.
- With it, the project's `.claude/settings.json` is not applied: `env` answered `shell` and no hook
  ran (A6b).
- What a plugin also brings:
  - `hooks/hooks.json`, which `disableAllHooks` covers;
  - `.mcp.json`, which `skipMcpDiscovery` skips;
  - **skills' `allowed-tools`, which widens the agent:**
    - **The test.** A scratch plugin's skill declared `allowed-tools: Read, mcp__singularity__ping`
      (Q12c, under `["user"]`, `canUseTool` allowing `Skill`).
    - **What happened.** Once the skill ran, its Read of a file outside the cwd ran *without*
      reaching `canUseTool`, and the token came back. The `Skill` call itself did reach
      `canUseTool`. The ping wasn't offered at that moment, so it shows nothing.
    - **No fix in the managed tier.** It is the same with the `managedSettings` locks (Q12d,
      `allowManagedPermissionRulesOnly` included): the `.d.ts` says host-delivered `--plugin-dir`
      plugins keep their `allowed-tools`.
    - **Why it is worse than I-2.** Project skills through `plugins` would let any `SKILL.md` or
      command committed to the repository pre-approve reads outside the read roots. That is I-2,
      stretched from the owner's account skills to files in the repository.
- `additionalDirectories: [<project>]` under `["user"]` (A7) loads nothing (no skills, no
  `CLAUDE.md`). It would also make the folder a working directory, whose reads skip `canUseTool`.

**Q13 Writes.**
- **Unchanged**, compared before and after:
  - `ls -la` of the gwb memory folder;
  - `shasum` of `~/.claude-gwb/settings.json` (there is no `settings.local.json`) and of
    `~/.claude/settings*.json`;
  - `git status --porcelain` of goworkabit-web and of the repository its `.claude` links into;
  - `ls -la ~/Developer/goworkabit-web/.claude/`.
- **Changed:** `~/.claude-gwb/.claude.json`, Claude's own state file. No trust entry was added or
  changed.
- **Folders the spike added to `~/.claude-gwb/projects/`:**
  - Each holds that cwd's session transcripts. Each run in a new cwd also made an empty `memory/`
    folder.
  - Nothing there was deleted.
  - The folders:
    - `-private-tmp-claude-501-s-149709307930-scratchpad-sg-spike-mem-proj`
    - `-private-tmp-claude-501-s-149709307930-scratchpad-sg-spike-mem-q11work`
    - `-private-tmp-claude-501-s-149709307930-scratchpad-sg-spike-mem-slug-a-b-c-d----`
    - `-private-tmp-claude-501-s-149709307930-scratchpad-sg-spike-mem-slug-long-component1-…-component3-abcd-v7wpkx`
    - `-private-var-folders-42-n7jsxy9d1-l4bm7xqvpg44z80000gn-T-cctest`
    - `-private-var-folders-42-n7jsxy9d1-l4bm7xqvpg44z80000gn-T-cctest-a`
    - `-Users-karlijuhkam-Developer-goworkabit-web-app`
    - `-Users-karlijuhkam-Developer-sg-spike-mem-proj`
    - `-private-tmp-claude-501-s-149709307930-scratchpad-sg-spike-mem-q12cwd`
    - `-private-tmp-claude-501-s-149709307930-scratchpad-sg-spike-mem-wt-main`
    - `-private-tmp-claude-501-s-149709307930-scratchpad-sg-spike-mem-wt-main-wt`
  - The goworkabit-web runs added their transcripts to its existing folder. Its `memory/` is
    unchanged.

## The option object for each route

**Route P** (rejected; this is what it would have needed):

```ts
{ ...sdkOptions(topic), settingSources: ["user", "project"],
  managedSettings: { allowManagedPermissionRulesOnly: true, allowManagedHooksOnly: true,
    allowManagedMcpServersOnly: true, allowedMcpServers: [{ serverName: "singularity" }, ...urls.map((u) => ({ serverUrl: u }))],
    permissions: { ask: ["Read", "Grep", "Glob"] } } }
```

It still leaks the project's `env` into the program and the door (Q5), it loads `CLAUDE.md` files
from folders above, among them the personal account's `~/.claude/CLAUDE.md` (Q7), and it rests
on `managedSettings`, which an admin tier silently drops.

**Route F** (chosen):

```ts
{ ...sdkOptions(topic),                      // settingSources: ["user"], unchanged
  systemPrompt: { type: "preset", preset: "claude_code",
    append: TOPIC_SYSTEM_PROMPT + projectFilesText },   // singularity.topic.projectFiles: CLAUDE.md, .claude/CLAUDE.md
}
```

- The memory index needs nothing: it loads by itself under `["user"]` (Q8). What remains is the
  new read root for `<account>/projects/<slug>/memory/`.
- **Project skills are a known limit on route F.** The `plugins` route would load them (as
  `.claude:<name>`), but their `allowed-tools` frontmatter pre-approves tools past `canUseTool`, and
  no option removes that (Q12c, Q12d). Using it anyway would need the owner's OK.

| | Project `CLAUDE.md` + skills | Memory index |
|---|---|---|
| **Route P** | `settingSources: ["user","project"]`, plus each option that neutralises a widening from Q1–Q6, pinned by a test | loads (Q8) |
| **Route F** | `singularity.topic.projectFiles` text appended to the system prompt; skills per Q12, else a known limit | loaded by itself under "user" (Q8), else appended from `projectFiles` |
| **STOP** | every route widens the agent | |

**Why F:**
- Under `"project"`, the allow rules and `additionalDirectories` let reads outside the read roots
  and a door call skip `canUseTool` (Q1). They can be neutralised only through `managedSettings`,
  which an admin tier silently drops.
- The project's `env` reaches the program and the door, and no option removes it (Q5).
- Route F, without project skills, widens nothing: it stays on `["user"]`, which showed none of
  these (A2). The plugin route for skills does widen (Q12c), so it is left out.

Slug rule (Q10): every UTF-16 code unit of the cwd's resolved path that is not `[A-Za-z0-9]` becomes `-`; if that is longer than 200, keep its first 200, then `-` and `Math.abs(javaHash(path)).toString(36)` (`h = (h << 5) - h + code | 0`).
Memory key (Q9): the slug of the canonical git root of the cwd's resolved (symlink-free) path (for a linked worktree, the main worktree's root), else of the resolved cwd itself; the transcript folder is always the cwd's own slug.
Ruling: F
