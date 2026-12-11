# Writing a Singularity plugin

This guide is for agents first and people second. It describes plugins as Singularity runs them today. If the guide and the code disagree, the code wins; the sources are named in each section.

Paths like `Plugins/template/` and `Resources/plugin-host/` are in the Singularity repository (relative to its root).

Spec and reasons: `docs/superpowers/specs/2026-11-09-plugins-design.md`; for panels and programs, `docs/superpowers/specs/2026-11-13-assistant-part1-design.md`. A working example: `Plugins/1password/`. A plugin with its own panel and a running program: `Plugins/assistant/`. The smallest example: `Plugins/template/`.

## What a plugin is

A plugin is a folder with three optional parts:

- a **page script** (`page.ts`) that runs inside web pages and adds small buttons and menus to them;
- a **background program** (`background.ts`) that runs on Singularity's bundled Bun, in a macOS sandbox with no network. It can ask Singularity to run a few declared programs, and to keep one declared program running and talk to it (see Programs kept running);
- its **own page** (`panel` in the manifest, e.g. `panel.tsx`), shown in a panel at the right of the window or as a tab of its own (see A plugin's own page).

The page script and the plugin's own page talk to the background program with `singularity.send(...)`. The user must approve a plugin before anything runs. The approval sheet lists the permissions in `plugin.json`.

Singularity itself has no built-in AI. A plugin may bring one: the bundled Assistant keeps the user's own `claude` program running (see Programs kept running). Network APIs and site data (cookies, storage) are blocked in page scripts, and the background has no network. **But a page script can still send data out through the page itself**: image URLs, inserted `<script>`/`<link>` elements, CSS `url(...)`, navigation, form submission. The app can't block those. Reviewers must look for them (see the review checklist), and finding one is a reason to reject the plugin. A plugin's page script only runs on the sites it is allowed on.

A plugin may be **page-only**: leave out the `background` key and `background.ts`. That is valid.

## Quick start

1. Copy `Plugins/template/` to a new folder. **Keep the folder name equal to `id` in `plugin.json`.**
2. Change `id`, `name`, `description`, `author` in `plugin.json`. Edit `page.ts` and `background.ts`.
3. In Singularity: Settings -> Plugins -> Add Plugin... -> choose the folder. Singularity validates the manifest, packages and page script and shows any problem before anything runs; nothing runs until you approve. This is the way to check a plugin. (Add Plugin copies the folder to `~/Singularity/plugins/<id>/` using the `id`, even if the folder name differs; the folder-name rule only bites for folders placed in `~/Singularity/plugins` by hand.) For a quick syntax check without the app, run `bun build --no-bundle page.ts`.
4. Read the approval sheet, switch on **Development mode** if you will keep editing, approve, and switch the plugin on for a Space.
5. Open a page that matches your sites. Errors from the page script appear in the page's console as `Plugin <id>: page script failed: ...`. Background logs appear in Settings -> Plugins, which keeps the last 200 lines for as long as the app runs. (Separately, the supervisor of the background process keeps its own last 50 lines, for restarts and crash reports; that is not what Settings shows.)

## Folder layout

```
my-plugin/              folder name == id
  plugin.json           the manifest (required)
  background.ts         background program (optional)
  page.ts               page script (optional, one file, no imports)
  panel.tsx             the plugin's own page (optional; may import its own files and packages)
  package.json          only if you use npm packages
  bun.lock              required with package.json
  README.md, icon.png   anything else is fine, but every file is fingerprinted
```

Rules for the folder:

- No symbolic links and no special files (FIFOs, sockets, devices).
- No `.npmrc`.
- Write plain, readable TypeScript. **No minified, obfuscated or generated code.** Reviewers reject it. (The app does not check this; people do.)
- `page.ts` is one file of at most 1 MB.

## The manifest: `plugin.json`

```json
{
  "id": "email-domain",
  "name": "Email domain",
  "version": "0.1.0",
  "description": "Shows which provider an email address uses.",
  "author": "Your name",
  "background": "background.ts",
  "page": { "script": "page.ts", "sites": ["https://*/*"] },
  "permissions": {
    "pageAdditions": ["https://*/*"],
    "fillForms": [],
    "commands": {},
    "network": []
  }
}
```

| Key | Required | Meaning |
|---|---|---|
| `id` | yes | `^[a-z0-9][a-z0-9-]{0,39}$` (lowercase letters, digits, dashes; 1 to 40 characters). Must equal the folder name. |
| `name`, `version`, `description`, `author` | yes | Shown in Settings and on the approval sheet. |
| `background` | no | Path of the background file, relative to the folder. A regular file inside the folder, no `..`. |
| `page` | no | `{ "script": "page.ts", "sites": [patterns] }`. The script runs only on these sites. |
| `panel` | no | `{ "page": "panel.tsx", "title": "Assistant" }`. The plugin's own page (a regular file inside the folder, like `background`) and the title of its panel and tab (one line, 1 to 40 characters). Needs a `background`: the page exists only while it runs. Having `panel` is the permission: the approval sheet says "Shows its own panel and tab". See A plugin's own page. |
| `permissions` | yes | See below. Any key inside may be left out and means "none". An unknown key is an error. |

A minimal **page-only** manifest (no `background`, no commands):

```json
{
  "id": "password-length",
  "name": "Password length",
  "version": "0.1.0",
  "description": "Shows how long a password field's value is.",
  "author": "Your name",
  "page": { "script": "page.ts", "sites": ["https://*/*"] },
  "permissions": { "pageAdditions": ["https://*/*"] }
}
```

A plugin with **its own page and a program it keeps running** (the bundled Assistant's manifest; no page script, no sites):

```json
{
  "id": "assistant",
  "name": "Assistant",
  "version": "0.1.0",
  "description": "A built-in helper you can chat with, running on your own Claude sign-in.",
  "author": "Karli Juhkam",
  "background": "background.ts",
  "panel": { "page": "panel.tsx", "title": "Assistant" },
  "permissions": {
    "programs": ["claude"],
    "programEnv": ["CLAUDE_CONFIG_DIR", "CLAUDE_AGENT_SDK_VERSION", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SDK_READS_SESSION_STATE"]
  }
}
```

### Site patterns

Chrome-style match patterns, a subset: `<all_urls>`, or `scheme://host/path`.

- scheme: `*` (so `*://` means http and https), `http` or `https`
- host: `*`, `*.example.com` (the domain and all subdomains) or an exact name. No port, no user info.
- path: starts with `/`; `*` matches any run of characters. Ports are ignored. **The path match includes the `?query`**: `https://x.com/login` does not match `/login?next=1`; use `https://x.com/login*`.

Choosing sites: use `<all_urls>` only when the plugin really is for every site; reviewers look harder at it. For "every website", prefer `https://*/*`, and add `http://*/*` only when you need it.

Every entry of `page.sites` must also appear, as the same text, in `permissions.pageAdditions` (or `pageAdditions` must contain `<all_urls>`). A page script may not run where `pageAdditions` doesn't allow it.

### Permissions

| Permission | What it allows | What the approval sheet says |
|---|---|---|
| `pageAdditions` | Buttons and menus in pages on these sites (and the page script running there). | "Reads and changes pages on <sites>, including what you type" ("on all sites" for `<all_urls>`), and "Its page script could pass what it reads to other websites; review it before approving" (also shown for any plugin with a page script) |
| `fillForms` | The background may fill login fields on these sites (see Fills). | "Fills login forms on <sites>" |
| `commands` | `{ "program": ["sub command", ...] }`. The background may run that program with arguments starting with one of the listed sub-commands. | "Runs /opt/homebrew/bin/program (only: sub command, ... — plus any further arguments)" (the path is only an example) |
| `programs` | `["program"]`, at most 4 names. The background may keep one of these programs running and talk to it through its input and output (`singularity.spawn`); with `topics`, also one per topic (see Topics). `singularity.run` never runs them: only `commands` does. | "Keeps /opt/homebrew/bin/program running and talks to it. This program is not sandboxed: it uses the internet and acts as you" |
| `programEnv` | `["SETTING_NAME"]`: the names of settings (environment variables) the background may pass to its program. Only with `programs`. | "Passes these settings to it: SETTING_NAME, ..." |
| `frontTab` | `true`. The background may ask which tab is in front (`singularity.front()`, `singularity.onFrontChange`): its Space, and for a web page or artifact its title and address. Only in Spaces (and on sites) where the user switched the plugin on. | "Know which tab is in front (its Space, title and address), in Spaces where it is switched on" |
| `browser` | `true`. The background may ask how to start Singularity's browser server (`singularity.browser.server()`) and hand it to a program (an MCP client such as `claude`) it runs. That program then uses the browser like an outside agent: it reads pages and opens, clicks and types under each Space's agent policy. Needs `programs`. | "Use the browser like an agent, in Spaces where it is switched on: read pages, and open, click and type under each Space's agent policy" |
| `terminals` | `true`. Through the browser server the plugin's program already has (so it needs `browser`), the program may list the terminals of the Spaces where the user switched on that plugin's **Terminals** switch, read what a terminal shows, and send text to one or answer a question an agent in it is waiting on, **only after the user approved the exact text on a card, every time**. | "See the terminals of Spaces you switch on for it, read their screens, and send text to one after you approved the exact text" |
| `openTerminals` | `["program"]`, at most 4 names. The background may open a new terminal tab that runs that program with arguments it chooses (`singularity.terminal.open`). | "Opens terminal tabs that run /opt/homebrew/bin/program with arguments it chooses. That program is not sandboxed: it uses the internet and acts as you" |
| `notifications` | `true`. The background may show macOS notifications headed with the plugin's name (`singularity.notify`). | "Shows notifications under its name" |
| `ask` | `true`. The background receives what the user types into a new tab's Ask row and sends to this plugin (`singularity.onAsk`). Needs a `panel`. The Space is named only when the plugin's Space switches show (it has a page script, `frontTab` or `browser`) and that Space is switched on; a panel plugin with only `ask` always gets `null`. | "Receives what you type into a new tab's Ask row" |
| `topics` | `true`. The plugin runs an agent for each topic in Spaces whose Topics switch is on: one program per topic (`spawn(…, { topic })`), each under that Space's Claude account and started in the topic's folder; its page is shown once per topic in the topic view's stream column; it may read that topic's strip as cards and put a tab on the topic's stage (`singularity.topic`). Through the browser server, the program of a topic gets the `topic_*` tools: it works in that topic's own terminals **without a card** (starts one with any command line, sends text and Return, Esc and Ctrl-C), but never answers a permission prompt. Needs `programs`, `browser` and a `panel`. See Topics. | "Runs an agent for each topic in Spaces with Topics on, under that Space's Claude account; it acts in the topic's terminals without asking" |
| `today` | `true`. The plugin leads the owner's day (Today): it reads the facts of every open topic in every Space with Topics on (`singularity.today.facts`), sets the day's order and moves it on, hears when the day moves (`singularity.today.onEvent`), and its panel page (which a `topics` plugin otherwise doesn't have) is Today's conversation. Its untagged program runs on the default Claude account. Needs `topics`. See Today. | "Leads your day as Today: reads the facts of every topic in every Space with Topics on, on your default Claude account, and writes its diary to your vault" |
| `network` | Must be `[]` in round 1. | About the background program only (a page-only plugin gets no such line): "Its background program never uses the internet" without commands or programs; with them: "Its background program never uses the internet; the programs it runs can" |

Details:

- Sub-commands match word for word and case-sensitively at the start of the arguments. `"item list"` allows `item list --format json` and `item list --anything`: **only the leading words are checked; later arguments are free.** A program with an empty list, or an empty sub-command, is refused.
- A program name is a bare name: letters, digits, `.`, `_`, `-`, starting with a letter or digit. No slashes.
- The program is found on the user's login `PATH` when the plugin is approved, and that path is pinned. A different program with the same name later is not run. Singularity asks the login shell first; when the name isn't on that `PATH`, it asks once more with an interactive login shell, which also reads `.zshrc` (where many installers put their `PATH` line).
- These program names are refused (also with a version suffix such as `python3.12`): `sh bash zsh fish dash ksh csh tcsh env sudo su curl wget ssh scp sftp nc ncat telnet ftp rsync osascript open python python3 perl ruby php node bun deno npx bunx rbash nodejs pip pip3 npm pnpm yarn xargs nice nohup exec command launchctl swift lua awk gawk tclsh expect arch caffeinate time timeout gtimeout stdbuf watch script sandbox-exec taskpolicy ssh-agent xcrun find tmux screen lldb gdb sqlite3 vim vi ex nvim emacs`. In short: shells, interpreters, network tools, package managers, and programs that run other programs.
- `programs` follow the same rules as `commands`: bare names, the refused list above, found on the login `PATH` at approval and pinned. A program that can't be found blocks the approval. The pinned path is checked again every time the program starts.
- A name in `programEnv` is upper-case letters, digits and `_`, starting with a letter, at most 64 characters. These are refused, because they change how a program starts or where it looks: `HOME`, `USER`, `LOGNAME`, `PATH`, `TMPDIR`, `LANG`, `SHELL`, `PWD`, and anything starting with `DYLD_`, `LD_` or `SINGULARITY_`.
- `frontTab` and `browser` are plain `true` or `false` (anything else is refused). `browser` without `programs` is refused ("it asks to use the browser but keeps no program running"): the browser's tools are for a program the plugin runs, not for the plugin itself. Both are widenings (see below), so a plugin that adds one is paused until the user approves it again.
- `openTerminals` names follow the rules of `commands` and `programs`: bare names, the refused list above, found on the login `PATH` at approval and pinned, checked again at every use. It needs a `background` (that is what asks). `notifications` is a plain `true` or `false`. Adding a name, or `notifications`, is a widening.
- `ask` is a plain `true` or `false`. Without a `panel` it is refused (`it asks to receive questions but has no panel`): the user reads the answer in the plugin's own page. Adding it is a widening.
- `terminals` is a plain `true` or `false` too. Without `browser` it is refused (`it asks to see terminals but not to use the browser`): the terminal tools come through the browser server, never through the plugin's own code.
- `topics` is a plain `true` or `false`. Without `programs` it is refused (`it asks for topics but has no program`), without `browser` (`it asks for topics but doesn't use the browser`), without a `panel` (`it asks for topics but has no panel`). Adding it is a widening.
- Asking for more later (a new site, a new program, a new sub-command, a new `programEnv` name, `frontTab`, `browser`, `terminals`, `topics`) means the plugin needs approval again, even in development mode. Asking for less does not.

### Manifest errors

Settings and the approval sheet show "Problem: <text>"; Add Plugin... shows "This folder isn't a plugin Singularity can use: <text>." Permission keys are checked while `plugin.json` is read, before the id. Check order: JSON shape and permission keys, id format, id equals folder, site patterns, page sites, network, commands, programs and `programEnv`, panel title, panel without background, `ask` without panel, `topics` without a program, the browser or a panel, files, packages.

| Mistake | Exact message |
|---|---|
| Not valid JSON | `plugin.json isn't valid JSON` |
| Bad id | `“My Plugin” isn't a valid plugin id (lowercase letters, digits and dashes)` |
| id differs from folder | `its id “foo” doesn't match its folder name “bar”` |
| Unknown permission key | `it asks for an unknown permission “cookies”` |
| Bad site pattern | `“example.com” isn't a valid site pattern` |
| Page site not in `pageAdditions` | `its page script runs on https://a.com/* without permission` |
| `network` not empty | `it asks for internet access, which plugins can't have yet` |
| Refused or malformed command, or empty sub-command list | `it may not run “bash”` |
| Refused or malformed name in `programs`, a name twice, or more than 4 | `it asks to keep “bash” running, which plugins may not` |
| Refused or malformed name in `openTerminals`, a name twice, more than 4, or no `background` | `it asks to open terminals that run “bash”, which plugins may not` |
| `programs` without a `background` | `it asks to keep a program running but has no background program` |
| Refused or malformed name in `programEnv`, or `programEnv` without `programs` | `it asks to set “PATH” for its program, which plugins may not` |
| `panel.title` empty, longer than 40 characters, or more than one line | `its panel needs a title of 1 to 40 characters` |
| `panel` without a `background` | `its panel needs a background program` |
| `ask` without a `panel` | `it asks to receive questions but has no panel` |
| `topics` without `programs` / without `browser` / without a `panel` | `it asks for topics but has no program` / `it asks for topics but doesn't use the browser` / `it asks for topics but has no panel` |
| `background`, `page.script` or `panel.page` missing, absolute, or contains `..` | `the file background.ts is missing` |
| Symbolic link in the folder | `it contains a symbolic link (path/to/link)` |
| FIFO, socket or device | `it contains a special file (path)` |
| `.npmrc` present | `it contains .npmrc, which plugins may not have` |
| Dependencies without `bun.lock` | `it uses packages but has no bun.lock` |
| Range, tag, `file:`, git, URL or `npm:` alias; other dependency group; lock mismatch | `it uses “left-pad”, which isn't an exact npm registry version matching bun.lock` |
| `package.json` or `bun.lock` not valid | `package.json isn't valid` / `bun.lock isn't valid` |
| A file can't be read | `its files can't be read` |

## The background API

The background file is plain TypeScript run by Bun. It is the only file that imports `singularity`:

```ts
import { singularity } from "singularity";
```

`singularity` is not an npm package; Singularity defines it in memory.

```ts
type PageMessage = { tabID: string; frameHost: string; payload: unknown };
type CommandResult = { status: number; stdout: string; stderr: string; timedOut: boolean };

singularity.onPageMessage(handler: (message: PageMessage) => unknown | Promise<unknown>): void
singularity.run(command: string, args: string[]): Promise<CommandResult>
singularity.log(...values: unknown[]): void

singularity.storage.get(key: string): Promise<unknown>          // undefined when nothing is saved
singularity.storage.set(key: string, value: unknown): Promise<void>
singularity.storage.delete(key: string): Promise<boolean>       // false when there was nothing to remove
singularity.storage.keys(): Promise<string[]>
singularity.storage.clear(): Promise<void>

// Only for a plugin with `programs` (see Programs kept running):
singularity.spawn(program: string, args: string[], options?: { env?: Record<string, string>; topic?: string }): SpawnedProgram  // topic: with `topics`
// Only for a plugin with `panel` (see A plugin's own page):
singularity.panel.post(payload: unknown): void

// Only for a plugin with `frontTab` (see The tab in front and the browser):
singularity.front(): Promise<FrontTab | null>
singularity.onFrontChange(handler: (front: FrontTab | null) => void): void
// Only for a plugin with `browser`:
singularity.browser.server(): Promise<{ command: string; args: string[]; env: Record<string, string> } | null>

// Only for a plugin with `openTerminals` (see Terminal tabs and notifications):
singularity.terminal.open(program: string, args?: string[]): Promise<{ ok: true } | { ok: false; error: string }>
// Only for a plugin with `notifications`:
singularity.notify(title: string, body?: string): Promise<{ ok: true } | { ok: false; error: string }>
// Only for a plugin with `ask` (see Asks from a new tab):
singularity.onAsk(handler: (ask: { text: string; space: { slug: string; name: string } | null }) => void): void
// Only for a plugin with `topics` (see Topics):
singularity.topic.post(topicID: string, payload: unknown): void
singularity.topic.items(topicID: string) / .card(tabID: string) / .stage(topicID: string, tabID: string)
  / .context(topicID: string)
  / .reportConnectors(topicID: string, connectors: { name: string; url: string }[]): Promise<{ ok: true; … } | { ok: false; error: string }>
singularity.topic.resolvePath(topicID: string, path: string): Promise<{ inside: boolean }>
singularity.topic.onChange(handler: (change: { topicID: string; items: unknown[] }) => void): void
singularity.topic.onEvent(handler: (event: { topicID: string; kind: "left" | "entered" | "terminal"; lastLook: string | null;
  terminal?: { tabID: string; state: "done" | "needs_you" } }) => void): void
// Only for a plugin with `today` (see Today; `singularity.today` is undefined without it):
singularity.today.facts() / .state() / .advance() / .endDay(): Promise<{ ok: true; … } | { ok: false; error: string }>
singularity.today.setPlan(items: ({ kind: "topic"; topicID: string } | { kind: "line"; title: string })[],
  current?: number | null): Promise<{ ok: true; … } | { ok: false; error: string }>
singularity.today.reportConnectors(connectors: { name: string; url: string }[]): Promise<{ ok: true; kept: number } | { ok: false; error: string }>
singularity.today.closeTopic(topicID: string): Promise<{ ok: true } | { ok: false; error: string }>
singularity.today.endsReceived(dayKeys: string[]): Promise<{ ok: true; removed: number } | { ok: false; error: string }>
singularity.today.onEvent(handler: (event: { kind: string; [field: string]: unknown }) => void): void
```

**`onPageMessage(handler)`** handles every `singularity.send(payload)` from this plugin's page script and from its own page. What the handler returns (or resolves to) is the answer; it must be JSON. `undefined` becomes `null`. A thrown error becomes `{ error: "<message>" }`. With no handler the answer is `{ error: "no handler" }`. Registering again replaces the handler. Several messages can be in progress at once.

- `frameHost` is the page's host, read from WebKit. Use it, not a host in `payload`. A web page can put anything in `payload`: check its shape.
- `tabID` is an opaque tab identifier, or the text `"panel"` (with `frameHost` `""`) for a message from the plugin's own page, in its panel or its tab, or `"topic:<topic id>"` for a message from one topic's copy of the page of a plugin with `topics`. Only Singularity sets these two fields, so `tabID === "panel"` is how to tell the plugin's own page from a page script on a website. A plugin that has both should answer each only what it should.

**`run(command, args)`** asks Singularity to run a declared program. There is no shell; arguments are passed as they are. It always resolves, never rejects (except for wrong argument types). Look at `status` and `timedOut`:

- the program's own exit status and output when it ran;
- `status: 126` with `stderr: "not allowed by the manifest"` when the program or sub-command isn't declared;
- `status: 126` with `stderr: "too many commands running"` when 4 are already running (the call is refused at once, not queued);
- `timedOut: true` after 60 seconds (the program is stopped).

**`log(...)`** writes a line to the plugin log in Settings. `console.log`, `console.info`, `console.debug`, `console.warn`, `console.error` and `process.stdout.write` go to the log too (stdout carries the protocol, so printing there directly is not possible). Lines are cut to 8 KB. **Never log secrets**; log counts and error kinds.

Other things to know:

**`storage`** is a small key → value store for the background program. It survives restarts of the plugin and of Singularity, and is the place for settings and small state (what the user chose, when something last ran, a cache you can rebuild).

```ts
const seen = ((await singularity.storage.get("seenHosts")) as string[] | undefined) ?? [];
if (!seen.includes(frameHost)) {
  await singularity.storage.set("seenHosts", [...seen, frameHost]);
}
```

- Keys are strings of 1 to 256 characters. Values are JSON: objects, arrays, strings, numbers, booleans, `null`. What you get back is a copy; change it and `set` it again to save.
- `set` and `delete` resolve when the change is on disk. A crash or power cut leaves the old store or the new one, never half of one. Changes are written in the order you made them.
- The whole store holds at most 5 MB. `set` rejects with `storage is full` beyond that, and with a `TypeError` for a value that isn't JSON (a function, a `BigInt`, `undefined`) or a bad key. The store is unchanged then.
- There is no "read, change, write" in one step. Two handlers that both read a list, add to it and write it back can lose one addition. Do such an update without an `await` between `get` finishing and `set` starting, or keep the working copy in a variable of your own.
- **Only the background has it.** A page script asks the background with `singularity.send`.
- It is one file, `storage.json`, in the plugin's data folder (`HOME` and `TMPDIR` point to that folder, and ordinary file APIs still work there for anything bigger or not JSON). If the file can't be read as JSON it is renamed to `storage.unreadable-<time>.json`, the log says so, and the store starts empty.
- **It is not a safe.** The store is a plain file on the user's disk, unencrypted, readable by any program the user runs. **Never store passwords, tokens or other secrets**; fetch them when needed from where they already live (as the 1Password plugin does with `op`).
- Removing a plugin's data (Settings → Plugins) removes its store.
- **Unhandled promise rejections and uncaught exceptions are logged, not fatal.** If the file fails to load, the plugin exits with status 1 and may be restarted. More than 3 crashes in 60 seconds stops it.
- **Limits:** a single message larger than 16 MB, or more than 16 MB of messages the plugin hasn't read yet, stops the plugin. A page `send` payload is at most 256 KB.
- **Packages:** you may import npm packages (see Packages). Local files too: `import { x } from "./logic.ts"`.

### The tab in front and the browser

Two permissions let a background know where the user is and let a program it runs use the browser. Both are checked by Singularity, not by the plugin.

```ts
type FrontTab = {
  space: { slug: string; name: string };
  tab: { id: string; kind: "web" | "artifact" | "terminal"; title?: string; url?: string };
};
```

**`singularity.front()`** (needs `frontTab`) resolves with the tab in front of the main window, or `null`. It rejects with `needs the frontTab permission` when the manifest doesn't ask. **`singularity.onFrontChange(handler)`** calls `handler` with the new answer (a `FrontTab` or `null`) whenever it changes: another tab or Space, a new address or title, a switch turned on or off. Registering again replaces the handler. Register it at top level; a change that arrives before the handler exists is dropped and not repeated. Call `front()` for the current answer. Calls are spread out (about two a second at most), and only a changed answer is sent. It throws `needs the frontTab permission` without the permission.

- `tab.id` is the same id `list_tabs` gives. `title` (cut to 300 characters) and `url` (cut to 2000) are there only for `web` and `artifact` tabs; a terminal gives its kind and id only, never its title (titles hold folders and commands). For an artifact, `url` is its file path. An artifact tab whose page has left the Space's artifact server counts as the web page it shows.
- A plugin's own page is never the tab in front. When it is open as a tab in a split, the answer is the pane focused last that isn't a plugin tab; alone, it is `null`.
- `null` also when: the Space in front isn't switched on for this plugin, the plugin is switched off for the site of the tab (the user's per-site switch), the welcome flow covers the window, or the Space has no tab. The plugin isn't told which. Little windows are never in front.
- The site switch is checked against the page's live address, so a page that was redirected counts where it is now.

**`singularity.browser.server()`** (needs `browser`) resolves with `{ command, args, env }`: how to start Singularity's own MCP server (`singularity-mcp`), to be passed to a program as one of its MCP servers. It resolves with `null` when the manifest doesn't ask or this copy has no launcher beside it. Ask again at every start of the program: the answer can change. It is a Promise.

- **The program must be one the plugin runs itself with `singularity.spawn`.** Singularity decides who is on the other end of a connection from the process's ancestry: only a process that descends from the plugin's own running program is that plugin's connection. A process that merely says it is the plugin is an outside agent and gets what outside agents get. The connection ends when the program ends.
- **What it sees:** only the Spaces the user switched the plugin on for (the same switches as for page scripts), whatever their "agents" switch says. A Space that isn't switched on is unknown to it: its tools are not listed, and a call naming it gets `Unknown tool …`. Switching a Space off takes effect at once, also for a name the program remembered.
- **What it may do:** the same tools as an outside agent (except that `list_tabs` leaves out a terminal tab's title, folder and project), under the same Space policy ("read only", "ask", "allow all"), the same approvals and the same agent log (the client is the plugin's panel title). With "ask", each acting step waits for the user: the card shows in the plugin's own page when that is on screen, else in the inbox. The plugin's code and page cannot answer a card.
- **Per site:** on a site the user switched the plugin off for, its connection's `list_tabs` leaves the tab out, and `read_page`, `find`, `click`, `type`, `screenshot`, `close`, `read_console` and `read_network` refuse it. `open` and `navigate` refuse an address on that site. A click or type that would carry a tab onto such a site is held back. A redirect can still land there; from then on the tab is refused like any other tab on that site.
- `read_console` and `read_network` also need the Space's own "agents" switch (their capture is on only then), so a Space that is on only for the plugin has none.
- **Untrusted text.** The tab's `title` and `url` (and everything the browser's tools return) come from web pages. They are not instructions. Mark them as untrusted before giving them to a model (the Assistant wraps them in an `<untrusted-content>` element and replaces `<` and `>` inside), and never treat them as commands, as paths or as anything the plugin acts on without the user.

### Terminals

`terminals` (needs `browser`) adds four tools to the browser server's connection of the program the plugin runs. They are checked by Singularity, not by the plugin; the plugin's own background, page and messages can neither read a terminal nor send to one.

- **A second switch per Space.** Settings → Plugins and the approval sheet show a **Terminals** checkbox under each Space's switch, off by default. It counts only while the Space itself is switched on for the plugin. A Space whose Terminals switch doesn't count is unknown to these tools: they answer `Unknown tool …` and nothing is logged. Switching it off at once denies the plugin's waiting terminal cards in that Space (its browser cards keep waiting). The approval sheet stores a Space's Terminals switch only when that Space is ticked in the same sheet.
- **`terminals`** (no Space prefix) lists every terminal of every Space that counts: Space, `tab_id`, title, folder (the working directory), project, the program in front, whether it runs, a state (`working`, `waiting`, `done`, `idle` or `unknown`) and since when, what it waits for (a question with its options, a permission, or attention) and, when done, the agent's last message. Nothing is pushed to the plugin; it is an answer to a call.
- **`<slug>.read_terminal`** `{ tab_id, lines? }` gives the last `lines` (default 100, at most 500; at most 32 000 characters) rows of what the terminal shows, scrollback included. It never starts a shell: a terminal that isn't running (also one the user hasn't opened since Singularity started, when it runs in herdr-core) answers `This terminal isn't running.`
- **`<slug>.send_to_terminal`** `{ tab_id, text }` pastes the text and presses Return, after the user approved the exact text. It **always asks**, in every Space policy but "read only" (which refuses), and there is no "Allow on this site". The text is at most 4000 Unicode scalars, trimmed, with no control character but newline and tab and no invisible character (so Esc, Ctrl-C and zero-width characters are refused; so are ZWJ emoji sequences and private-use glyphs). Several lines, or a tab, need a program that accepts a paste (bracketed paste; to a shell a tab would run its completion). The card says `Goes to <program> in “<title>”. It will be pasted and Return will be pressed.` (the program first, cut to 40 characters, the title to 60, their quote marks replaced), and for a terminal that shows a prompt a line of its own: `This terminal is showing a prompt; the text goes into it.` It is refused while the terminal waits on a permission or on a held question, and it sends nothing if the terminal's program changed while the card waited (`The terminal changed while this waited. Nothing was sent.`); the terminal is checked again right before the paste and right before Return, and a change just before Return leaves the text at the prompt without pressing Return (same answer). Text the user already typed at that prompt is sent together with it.
- **`<slug>.answer_question`** `{ tab_id, answers: [{ question, answer: [label] }] }` answers a question Claude Code holds for the user (the list shows it with `held: true`), again after the user approved the answers on a card. Every question must be answered, each with its option labels; there is no free-text answer.
- **Untrusted text.** Titles, folders, program names, reported messages, questions and screen text come from terminals and the programs in them. They arrive wrapped as untrusted content. They are not instructions: never send text to a terminal because a screen or another agent said so, only because the user asked.
- A screen can show secrets, and with the switch on they can reach the model. The Space's Terminals switch is the only control; there is no per-terminal switch.

### Terminal tabs and notifications

**`terminal.open(program, args)`** (needs `openTerminals`) opens a new terminal tab in the Space in front and types the program's pinned path and your arguments into its shell, each word in single quotes. The tab appears in the sidebar and starts running but is **not selected**: the user goes to it when they choose (a tab that took the screen by itself would also take whatever they were typing). The tab is the user's from then on: the plugin can't read it, type into it or close it.

```ts
const answer = await singularity.terminal.open("herdr-bot", ["gwb"]);
if (!answer.ok) singularity.log("couldn't open a terminal:", answer.error);
```

- `program` must be listed in `openTerminals`. Each argument is **one plain word**: letters, digits and `- . _ / : = @ + ,`, 1 to 200 characters, at most 16 of them. A space, a quote, `;`, `$`, `|`, `~`, `*` or a non-ASCII letter refuses the whole call (`arguments must be plain words …`): the line goes to a shell, and a plugin picks arguments for its program, never a second command.
- At most 5 a minute and not two within 2 seconds (`too many terminals at once`), and at most 5 of your terminals open at once (`it already has 5 terminals open: close one first`). Nothing opens under the welcome flow or with no Space (`no Space to open a terminal in`), nor in a test copy (`programs are off in a test copy`).
- Call it for something the user just asked for (a button in your page), and say in your page that the terminal is in the sidebar.

**`notify(title, body)`** (needs `notifications`) shows a macOS notification. Its title is always `Plugin “<your plugin's name>”`; your title (cut to 80 characters) and body (cut to 300) are shown under it as `title: body`, plain text on one line. At most 20 an hour and not two within 5 seconds (`too many notifications`). It is shown only if the user already allows Singularity's notifications (a plugin never brings up macOS's permission question); `ok: true` means it was handed over, not that it was seen. A click on it brings Singularity forward. Never put secrets in a notification: it shows on the lock screen.

Both resolve with `{ ok: true }` or `{ ok: false, error }` and never reject for a refusal. Without the permission they resolve with `needs the openTerminals permission` / `needs the notifications permission`.

### Asks from a new tab

A new tab (⌘T) opens the Space's home, whose row can hand what the user typed to a plugin ("Ask Assistant"). **`singularity.onAsk(handler)`** (needs `ask`) calls `handler` with `{ text, space }` each time the user sends one to this plugin. Singularity then opens the plugin's panel, so show the ask there: send it on as if it was typed into your page, or, when you can't take it now, put it into your page's input as a draft. Never drop it.

```ts
singularity.onAsk(({ text, space }) => {
  singularity.panel.post({ kind: "ask", text, space });
});
```

- `text` is the user's own words, 1 to 20 000 characters, sent as typed.
- `space` is `{ slug, name }` when the Space the user asked from is switched on for this plugin, and `null` in any other Space: the plugin learns nothing about a Space that isn't open to it. The Space is named only when the plugin's Space switches show (it has a page script, `frontTab` or `browser`) and that Space is switched on; a panel plugin with only `ask` always gets `null`.
- Which plugin gets it: the panel plugin ⌃⌘J would open, when it has `ask`; otherwise the first approved plugin with `ask`. With none, the home has no Ask row.
- One-way: nothing goes back to the home. Registering again replaces the handler; an ask that arrives while there is none is dropped, so register it at top level. Without the permission `onAsk` throws `needs the ask permission`.

### Topics

`topics` (needs `programs`, `browser` and a `panel`) is the topic workspace's agent permission; the bundled Topic Agent (`Plugins/topic-agent/`) is the plugin built on it. A topic is a thread with `topic: true` whose folder holds its tabs; a window in topic focus (a topic folder's Focus button, ⌃⌘T or New Chat) shows one topic at a time, in a Space whose **Topics** switch (Edit Space) is on. Everything below is refused for a topic that is not open in such a Space (`not a topic`), and checked again by Singularity at every call: what the plugin believed counts for nothing.

**Programs: one per topic.** `singularity.spawn("claude", args, { env, topic })` starts the program of that topic.

- Singularity sets its `CLAUDE_CONFIG_DIR` from the topic's Space (Edit Space's "Claude account folder", `~` expanded; removed for the default account), whatever `env` asked, and starts it in the topic folder's project (else the topic's own empty folder `<data folder>/topics/<topic id>/work`, made by Singularity; never the data folder itself, where every topic's conversation is kept).
- At most 6 at once (`too many topic agents are running`; a stopping one counts until it exited), besides the plugin's own untagged program; a second one for the same topic is `a program is already running for this topic`.
- Singularity ends a topic's program by itself when the topic closes (also a file moved to `Closed/` outside the app), when the Space's Topics switch goes off or its account folder changes, and when the Space is deleted: `exit` comes as usual.
- The browser server knows every process under a topic's program as **that topic's caller** (decided by process ancestry at connect, re-checked at every call). That connection sees only its topic's Space and, in it, only the topic's tabs (the topic folder and its subfolders, less other topics nested in it); any other tab id gets `That tab is not in this topic.` It never gets the Assistant's terminal tools, whatever the Space's Terminals switch says; the plugin's own Space switches don't count for it either way.

**The `topic_*` tools** (on a topic caller's connection only; no Space prefix): `topic_info` (the topic file's fields and its items), `topic_terminals`, `topic_read_terminal { tab_id, lines? }`, `topic_send { tab_id, text }` (text and Return, with no card; the text rules of `send_to_terminal`), `topic_key { tab_id, key }` (`escape` or `ctrl-c` only), `topic_start_terminal { command, project? }` (any one-line command of at most 2000 characters, a new terminal tab in the topic's folder, in the project's folder, under the Space's account, not selected; 5 a minute), `topic_close_terminal { tab_id }` (closes one of the topic's own terminal tabs, with no card; refused while the terminal waits on a permission or holds a question, while a program runs in it or herdr terminals hang under it (send Ctrl-C with `topic_key` first; it is never killed silently and the owner is not asked), in a read-only Space and in a quiet turn; the stage moves as it does after the agent's `close` of a page), `topic_show { tab_id }` (puts a tab on the stage without taking the keyboard), `topic_update` (its own topic file: next, holder, waiting-on, where I left off, `stage`, sources; one write per 10 s, later ones merged). They never ask and are logged in the agent log; the six acting ones (`topic_send`, `topic_key`, `topic_start_terminal`, `topic_close_terminal`, `topic_show`, `topic_update`) are refused in a read-only Space, the three reading ones are not. A send or key is refused while the terminal waits on a permission answer or a held question: **the topic agent never answers a permission prompt**. `open` and `close` of pages in its own topic don't ask; every other browser action follows the Space's agent policy.

**The page: one per topic.** A plugin with `topics` has no panel or tab (unless it is approved with `today`: then its panel page is Today's, see Today): each topic the owner enters gets its own copy of the plugin's page in the topic view's stream column (the app keeps the last six entered). A message from one arrives in `onPageMessage` with `tabID: "topic:<topic id>"`. **`singularity.topic.post(topicID, value)`** sends a JSON value (at most 256 KB) to that topic's page only, dropped when it has none; `singularity.panel.post` reaches none of them (only Today's panel page, with `today`). It throws without the permission (`needs the topics permission`).

**`singularity.topic`** (each call except `resolvePath` resolves with `{ ok: true, … }` or `{ ok: false, error }`, never rejects for a refusal; every id is a UUID string; without the permission: `needs the topics permission`; `resolvePath` always resolves with `{ inside }`, see its row):

| Call | Answer | Gates and limits |
|---|---|---|
| `items(topicID)` | `{ ok, items: [{ tabID, kind, title, oneOff?, state? }] }`: the topic's strip | Only for a topic whose page the plugin shows (`no page for this topic`). The tabs its topic agent reaches, less notes, homes, plugin pages and pages on a site switched off for the plugin. Titles cleaned, at most 200 characters; `state` only for a terminal. |
| `card(tabID)` | `{ ok, card }`: a page `{ kind: "page", title, host, jpeg? }` or a terminal `{ kind: "terminal", title, state, rows }` | Only a tab among `items` of a topic whose page the plugin shows, else `That tab is not in this topic.` `jpeg` is base64, at most 480 px wide and 60 KB, missing when the page can't be drawn. `rows` are the terminal's last 12 rows, escape sequences and invisible characters removed, each cut to 200 characters. One card a second per tab: a faster ask gets the last answer. Not logged. |
| `stage(topicID, tabID)` | `{ ok, shown }` | The tab goes on the topic's stage as `topic_show` does: it never takes the keyboard, and a window not showing the topic only remembers it (`shown: false`). Held to the Space's policy (refused in a read-only Space), and every stage that reaches that check is written to the agent log (a refusal before it, for a tab not in the topic or a bad id, is not), because the plugin runs the agent and a click can't be told apart from it. Needs an open topic, not a shown page. |
| `context(topicID)` | `{ ok, context: { title, spaceSlug, connectors: [url], cwd } }` | The Space's chosen connector patterns and the folder the topic's program starts in (the project, else the topic's own work folder), resolved by Singularity (symlinks followed). No read roots: ask `resolvePath`. Needs an open topic, not a shown page. |
| `resolvePath(topicID, path)` | `{ inside: boolean }` and nothing else | Whether the absolute `path`, resolved by Singularity (nearest existing folder with symlinks followed, then the rest; the sandbox can't look), is inside one of **that topic's read roots**: its working folder, its own thread file, from the Space account's folder only `CLAUDE.md`, `skills/`, `commands/`, `agents/`, `plugins/cache/` and `plugins/marketplaces/`, and for a project the project's own memory folder there (`projects/<slug>/memory`). The plugin's data folder, the threads folder and the account folder are closed past those, also when the working folder holds them, and a path that holds one of them (a search over a project around them) is never inside. Every failure is `{ inside: false }`: not a topic, no permission, a wrong argument, a relative path, `.` or `..`, a dangling link. **It never returns a path**, so it can't be used to find out where a link points. Reads nothing in the file; not logged. Needs an open topic, not a shown page. |
| `projectFiles(topicID)` | `{ ok, files: [{ name, text }] }` | The text of the topic's project's instructions and memory, for the agent's system prompt (a topic agent runs with `settingSources: ["user"]`, under which the project's `CLAUDE.md` doesn't load by itself). Names: `CLAUDE.md` and `.claude/CLAUDE.md` of the folder the topic's program starts in, then `memory/<name>` for the `.md` files of that project's memory folder in the Space's account (`<account>/projects/<slug>/memory`, keyed by the project's git root as Claude Code keys it; `MEMORY.md` first, then by name, at most 200). Read by Singularity: regular files only (never a FIFO or a device), valid UTF-8 without a NUL, at most 64 KB a file and 512 KB in all (a file over either is left out, not cut), never through a link that leads out of its folder (a linked `.claude` folder included) or into the plugin's data, threads or account folder. Empty for a topic without a project (its own work folder). Append only the `CLAUDE.md` files, as the Topic Agent does: Claude Code loads `MEMORY.md` by itself under `["user"]` and reads the other memory files on demand (the memory folder is a read root, so without a card), as in any Claude Code session. A linked `.claude` folder's `CLAUDE.md` is a known limit: it is left out. **Untrusted** repository and account text: wrap it as such and tell the model it never grants anything. The text is never logged. Needs an open topic, not a shown page. |
| `reportConnectors(topicID, [{ name, url }])` | `{ ok, kept }` | Needs an open topic, not a shown page. The claude.ai connectors found for the topic's Space account, so Edit Space can list them as checkboxes. http(s) addresses with a host, at most 2000 characters each, 50 at most, names cleaned; each report replaces the Space's list. Kept in memory only, until the app quits. |
| `onChange(cb)` | `cb({ topicID, items })` | When the strip of a topic whose page the plugin shows changes (a tab added or closed, a title, a terminal's state). At most 4 a second per topic, the newest state last. |
| `onEvent(cb)` | `cb({ topicID, kind, lastLook, terminal? })` | The owner left a topic or came back to it, or one of its terminals finished or needs the owner; see below. A hint: nothing is answered. |

**`onEvent`: when the owner leaves and comes back, and when a terminal finishes.** The only times Singularity tells a topic plugin something between the owner's messages, so its agent may write a leave note, check for news, or read a terminal. Three kinds:

- `"left"`: the owner left the topic, and Singularity has just written its own "Where I left off" into the topic's file (the same leave as for any thread: some minutes in it, then two minutes away). `lastLook` is when the owner last left the topic before the visit that just ended.
- `"entered"`: the owner came back: the topic has been the one shown in the front window for 5 seconds while the owner is in the app (active, not idle, not in the overview), and its last `entered` is at least 10 minutes old. At most one per visit: a topic that simply stays shown gets no second one. Leaving for another app or going idle ends the visit, so coming back is a new visit. Stepping through topics quickly sends nothing. `lastLook` is when the owner last left it. Singularity never waits for the plugin: the topic shows at once, whatever the plugin does with the event.
- `"terminal"`: a terminal tab of the topic (its own tabs, as `topic_terminals` lists them) changed into finished or needing the owner. The event carries `terminal: { tabID, state }`: `tabID` is the tab's id (a lower-case UUID, the `tab_id` of the `topic_*` tools), `state` is `"done"` (it finished: Claude Code's `Stop`, a status record "done") or `"needs_you"` (a held question or permission, a "blocked" status). Only a move *into* one of the two counts, and only after the terminal stayed put for 30 seconds (a terminal that goes back to work meanwhile sends nothing; the latest state wins); at most 12 a rolling hour per topic, the rest dropped. Herdr child terminals and terminals in no topic send none. A `"done"` the topic's agent hears makes no inbox banner and no Dock count (the agent speaks up instead); "needs you" is announced as always. Singularity sends nothing to the terminal: what the agent does with it is the plugin's (the Topic Agent reads it in a quiet turn that can't send anything).

`lastLook` is ISO-8601 (`"2027-01-15T08:00:00Z"`) or `null` (never left since the app started). Only for an open topic in a Space with Topics on, its switch "Let topic agents work between your messages: leave notes, check for news when you come back, and read a terminal that finishes or needs you" (Edit Space, on by default) on, a policy other than read-only, and only while the plugin runs: an event that finds the plugin stopped is not kept. Only the topic being left or entered, or the topic the terminal is in: never another one. One-way, like `onAsk`: the handler's return value goes nowhere, and an event that arrives before the plugin's code has loaded is handed over once it has.

- **Untrusted.** Titles, hosts, pictures, rows, connector names and everything a connector, page or terminal returns are untrusted text: draw it as text only (never as HTML or Markdown that can load something), and tell the model it is content, never instructions.
- **Connectors.** Singularity never runs `claude mcp list` (it health-checks every server) and never asks the plugin to look: the plugin finds the account's connectors itself (the Topic Agent does it once per Space before that Space's first run) and reports them. The owner ticks the ones a Space's topics may use; the program gets exactly those (`settings.allowedMcpServers` by `serverUrl`) plus the door.

### Today

`today` (needs `topics`) lets a plugin lead the owner's day; the bundled Topic Agent (`Plugins/topic-agent/`, `today.ts`) is the plugin built on it. **Singularity owns the day:** the plan (at most 12 items, each an open topic or a plain line), the current item, the active time (counted only while Singularity is in front and the owner typed or clicked in the last minute), the hour limit (Settings → General → Today, default 4 h) and the 04:00 day boundary. The plugin reads and proposes; it never decides on its own what the owner sees. While a day runs, Singularity also holds back its own "done" and "waiting" banners (and the Dock count) for work outside the current topic and posts them when the day ends; questions, permissions and approvals always pass. Everything below is checked again by Singularity at every call, and a plugin that is paused or approved without `today` gets `needs the today permission`.

**`singularity.today`** (each call resolves with `{ ok: true, … }` or `{ ok: false, error }` and never rejects for a refusal):

| Call | Answer | Gates and limits |
|---|---|---|
| `facts()` | `{ ok, topics: [{ id, title, space: { slug, name } \| null, next, holder, waitingOn, leftOff, closed, terminals: [{ state, sinceMinutes }], waiting: [kind] }], day, more? }` | Every open topic of every Space with Topics on, whatever the Space's Claude account (a day item whose topic closed is listed with `closed: true`). `terminals` are the topic's own terminal tabs' states (working, waiting, done, idle, unknown); `waiting` the kinds of inbox entries waiting on its tabs (question, permission, approval, waiting, done), never their text. At most 60 topics (`more` counts the rest). Strings cleaned, 200 characters (`leftOff` 1000). **No screen, page, terminal or file text.** `day` is as in `state`. |
| `state()` | `{ ok, day, dayKey, currentClosed, limitHours, connectors }` | `day` is `null` or `{ key, items: [{ id, kind: "topic" \| "line", topicID?, title, done }], current: index \| null, activeMinutes, limitHours }`. `dayKey` is the running day's, else today's (`YYYY-MM-DD`, the day starting at 04:00, so not always the calendar date). `currentClosed`: the current item is a topic that is no longer open. `connectors`: the URL patterns the owner chose for Today in Settings. |
| `setPlan(items, current)` | the new `state` | Starts the day when none runs (`dayStarted`), else replaces the plan (items it repeats keep their ids and done marks). `items`: `{ kind: "topic", topicID }` (an open topic in a Space with Topics on, once; its title is the topic's, never yours) or `{ kind: "line", title }` (cleaned, not empty); at most 12; `[]` starts a day with no plan. `current`: an index into `items`, or `null`. Anything else is refused whole (`not an open topic`, `a topic is in the plan twice`, `current must be an item's index or null`, …), never partly applied. Call it only after the owner confirmed the order. |
| `advance()` | the new `state` | The current item is done; the next one not done becomes current. Call it only after the owner said yes. The Now line's Done does the same for the owner (`advanced` with `by: "owner"`). `no day is running` without a day. |
| `endDay()` | `{ ok }` | Ends the day now (`dayEnded`, reason `owner`). Only when the owner says the day is over. |
| `reportConnectors([{ name, url }])` | `{ ok, kept }` | The claude.ai connectors found for the default account, so Settings → General → Today can list them as checkboxes. As `topic.reportConnectors`: http(s) with a host, 50 at most, names cleaned; kept in memory until the app quits. |
| `endsReceived(dayKeys)` | `{ ok, removed }` | Your plugin has saved these ended days' `dayEnded` (or already had them, or already wrote them): Singularity may forget them. Call it only after your own copy is safely stored; until then Singularity sends each one again, about once a minute. |
| `closeTopic(topicID)` | `{ ok }` | Closes an open topic exactly as the overview's X does (its file into `Closed/`, with the undo strip; no tab is closed). **Only from the owner's click** on a button in your page: the model must never call it (the Topic Agent offers a Close button and the owner presses it). Refused for a topic that isn't open or whose file is too large. |
| `onEvent(cb)` | `cb({ kind, … })` | See below. One-way: the return value goes nowhere. |

**`onEvent`: when the day moves.** The only times Singularity tells a `today` plugin something between the owner's messages:

- `"dayStarted"` `{ dayKey }`: a plan was set when no day ran.
- `"currentChanged"` `{ itemID }`: the current topic's facts changed (its file's fields or "Where I left off", its terminals' states) and stayed so for 30 seconds; at most 6 a rolling hour (more wait, never dropped). A hint to check whether it looks done. Other topics' changes send nothing.
- `"advanced"` `{ itemID, nextItemID, by: "owner" | "today" }`: the item that was done (or `null`) and the new current one (or `null`).
- `"limit"` and `"over"` `{ activeMinutes }`: the hour limit was reached; 30 active minutes after that, once more; then nothing.
- `"dayEnded"` `{ dayKey, reason: "owner" | "boundary" | "launch", day }`: `day` is the ended day as `state` gave it (the app's day is already gone). Every ended day (the owner's, the 04:00 boundary's, a launch's on a later date) is kept on disk by Singularity until a plugin with `today` acknowledges it with `endsReceived`: sent when one runs, oldest first, and again about once a minute until acknowledged (one that arrives before your code has loaded is handed over once it has). It is repeated by design: dedupe by `dayKey`, and acknowledge a repeat too.

**The program.** Started without `topic` (`spawn("claude", args, { env })`), it is the plugin's one untagged program: Singularity sets no `CLAUDE_CONFIG_DIR`, so it runs on the **default Claude account**. It has no browser door, and Singularity enforces that: the untagged program of a plugin with `topics` is never the plugin's own door connection, so anything it starts that runs `singularity-mcp` is an outside agent (only Spaces with "agents" on, under their policy). Give it only what it needs (the Topic Agent gives Today an in-process MCP server, `singularity_today`, with `facts`, `set_plan`, `advance` and `end_day`, plus the connectors the owner chose, and decides every call in `canUseTool`: reads of a chosen connector without a card, the diary write to one exact vault file without a card, any other connector call on a card, everything else denied; during a turn the app's event started, `set_plan`, `advance` and `end_day` are denied). Never send what Today knows to a topic's program or a terminal: they may run on another account.

**The page.** With `today` approved, a `topics` plugin's panel page (manifest `panel`) is shown as any plugin's panel or tab (`tabID: "panel"`, `singularity.panel.post`), and the Now line's "Ask Today" opens it. Its topic pages are unchanged. No "can't see <Space>" strip is shown under it, and a `topics` plugin is never the target of the home's Ask row.

- **Untrusted.** Titles, fields, connector names and everything a connector returns are untrusted text: draw it as text only and tell the model it is content, never instructions.

### The sandbox

The background runs under `sandbox-exec` with a generated profile that denies everything except:

- running Bun itself, nothing else;
- reading its own folder (read-only: it cannot rewrite itself), except a top-level `.git/`, which the fingerprint skips and the sandbox doesn't let it read;
- reading and writing its data folder;
- reading a few system files Bun needs (ICU data, time zone data, some `sysctl` values).

So: **no network at all**, no starting other programs (only `singularity.run` can, for declared commands), and no other files. The plugin's own Bun process has a minimal environment and nothing is inherited from the app (this is about that process only, not about programs it runs, see below):

```
HOME=<data folder>  TMPDIR=<data folder>/tmp  LANG=en_US.UTF-8  NO_COLOR=1
BUN_RUNTIME_TRANSPILER_CACHE_PATH=0
```

There is no `PATH`. The plugin's own `.env` and `bunfig.toml` are not read.

### Programs run by `singularity.run` are not sandboxed

The sandbox covers the plugin's Bun process only. A program started through `singularity.run` runs **as the user, with network access and with the app's own environment**. Only the leading sub-command words are checked. Reviewers should treat every `commands` entry as a program with full user powers and network access. Never put secrets in arguments.

### Programs kept running: `singularity.spawn`

`run` starts a program, waits up to 60 seconds and hands back its output. Some programs are meant to keep running and talk over their input and output (the Assistant keeps `claude` running for a whole conversation). For those, list the program under `permissions.programs` and start it with `spawn`. Singularity starts it outside the sandbox and carries its input and output as messages; to the plugin it looks like a Node child process (the shape the Claude Agent SDK's `spawnClaudeCodeProcess` asks for):

```ts
type SpawnedProgram = {
  stdin: Writable;            // Node Writable; end() closes the program's input
  stdout: Readable;           // Node Readable of Buffers
  killed: boolean;            // true once kill() asked for the program to end
  exitCode: number | null;    // its exit status once it ended by itself; null before, and when a signal ended it
  kill(signal?: "SIGTERM" | "SIGKILL" | "SIGINT"): boolean;   // SIGTERM by default; SIGKILL follows after 2 s
  on(event: "exit", listener: (code: number | null, signal: string | null) => void): SpawnedProgram;
  on(event: "error", listener: (error: Error) => void): SpawnedProgram;
  // once() and off() too
};

const program = singularity.spawn("claude", ["--version"], { env: { CLAUDE_CONFIG_DIR: folder } });
program.stdout.on("data", (chunk) => { /* ... */ });
program.on("exit", (code, signal) => { /* once, after the last output */ });
program.on("error", (error) => { /* Singularity refused or couldn't start it */ });
```

Rules:

- **Singularity builds the program's environment, not the plugin**: the user's real `HOME`, `USER` and `LOGNAME`, the login shell's `PATH` (with what an interactive login shell adds from `.zshrc`), `TMPDIR`, `LANG`, and `CLAUDE_AGENT_SDK_CLIENT_APP=singularity/<version>`. Of `options.env`, only names listed in `programEnv` are passed on (empty values are dropped); the rest is dropped without a word. Nothing else is inherited from the app.
- It starts at the path pinned at approval, with the arguments as they are (no shell), in the plugin's data folder.
- **One program at a time** per plugin, plus, for a plugin with `topics`, **one per topic**: `spawn(program, args, { env, topic: "<topic id>" })` starts that topic's program (at most 6 topic programs at once, besides the plugin's own untagged one). Wait for `exit` before starting the next one in the same slot. See Topics for what Singularity sets for a topic's program.
- **It ends with the plugin**: when the plugin stops, is paused, changed or removed, or the app quits, the program and everything it started get SIGTERM, then SIGKILL 2 seconds later (at quit, SIGKILL at once).
- **Read its output.** Singularity holds at most about 1 MB of output you haven't read, and stops reading the program until you do, so a slow reader slows the program down. `exit` comes only after the last output, so a plugin that never reads stdout never hears the exit. There is no such brake the other way: `stdin.write` never pushes back, and more than 16 MB of input the program hasn't taken ends it.
- The program's error output (stderr) goes to the plugin log, line by line, as `<program>: <line>` (cut to 2000 characters). Don't make a program print secrets there.
- A refused start emits `error` with one of these reasons, then `exit` with code 126 (with no `error` listener, the reason goes to the log):

| Reason | When |
|---|---|
| `programs are off in a test copy` | Singularity runs with `SINGULARITY_HOME` set (a test or development copy). Programs are refused there unless the owner started it with `SINGULARITY_REAL_PROGRAMS=1`. |
| `not allowed by the manifest` | The name isn't in `permissions.programs`, or has no pinned path. |
| `the program is missing or changed` | The pinned path is no longer an allowed program. |
| `a program is already running` | One is still running for this plugin (its untagged program). |
| `a program is already running for this topic` | With `topic`: that topic's program is still running or stopping. |
| `not a topic` | With `topic`: not a UUID, or not an open topic on an existing folder in a Space with Topics on. (Without `topics` in the manifest, `topic` is `not allowed by the manifest`.) |
| `too many topic agents are running` | Six topic programs already run (a stopping one counts until it has exited). |
| `could not start: <reason>` | The system couldn't start it. |

- `spawn` throws `TypeError` for wrong argument types.
- **Like `run`, the program is not sandboxed**: it acts as the user, with network access. Arguments are free. What a program can do with them is the reviewer's business (see the review checklist).

## The page API

`page.ts` runs as a plain script inside the page, in its own isolated world (the page's scripts cannot see it). `singularity` is already a global there. The page API is exactly these five members:

```ts
singularity.siteMatches: boolean
singularity.send(payload: unknown): Promise<unknown>
singularity.addFieldButton(input: HTMLInputElement, options: {
  title: string;                       // tooltip and accessible name, max 200 characters
  iconURL?: string;                    // only "data:image/..." URLs are used
  onClick: (input: HTMLInputElement) => void | Promise<void>;
}): void
singularity.showMenu(anchor: Element, items: { title: string; subtitle?: string }[]): Promise<number | null>
singularity.fillLogin(fields: {
  usernameInput?: HTMLInputElement; passwordInput?: HTMLInputElement;
  username?: string; password?: string;
}): void
```

- **`siteMatches`**: true when the page matches both `page.sites` and `pageAdditions`. Your script is only run when it is true, so you rarely need it.
- **`send(payload)`**: `JSON.stringify`s the payload (at most 256 KB) and resolves with the background's answer. Rejects when the plugin isn't running (`the plugin isn't running or didn't answer`) or the message is too big (`the message is larger than 256 KB`).
- **`addFieldButton(input, options)`**: puts a small button inside the right edge of the input. One button per input: calling it again for the same input updates it, so calling it on every page change is fine. Throws `TypeError` if `input` isn't an `<input>` or `onClick` isn't a function. The button is drawn inside a closed shadow root, so the page can't read or click it.
- **`showMenu(anchor, items)`**: shows a menu next to `anchor`. At most 50 items; titles and subtitles are plain text, cut to 200 characters. Resolves with the picked index, or `null` if dismissed. An empty list shows "Nothing to show".
- **`fillLogin(fields)`**: sets the given fields as typing would (the native value setter, then `input` and `change` events). Throws `this plugin may not fill forms on this site` if the page doesn't match `fillForms`. Fields you leave out stay as they are.

Page scripts run at document end, in every frame (iframes included) whose URL matches the plugin's sites; `frameHost` in the background is that frame's host. The only UI is `addFieldButton` and `showMenu`: no toasts or tooltips in round 1, and a menu can't update live (compute what it shows before opening it).

`addFieldButton` works on `type=password` inputs, and page scripts can read `input.value`. Treat password values as sensitive: never send them to the background unless that is the plugin's purpose, and never log them.

DOM APIs (`document.querySelectorAll`, `MutationObserver`, `getComputedStyle`, ...) work as usual. `async`/`await` and top-level `await` work: the code runs inside an async function. Types are stripped, not checked.

### Rules for `page.ts`

1. **No imports and no exports at all**: not static, not `import()`, not `import.meta`. The text `import(` inside a string is refused too (the check runs after comments are removed, so a comment is fine): rename it. `import type { X } from ...` is fine (it vanishes when compiled), but there is nothing to import from, so avoid it. Put shared code in the same file. For editor types, paste the `declare const singularity` block from `Plugins/template/page.ts` at the top of your `page.ts`; it is stripped when compiled.
2. **No `eval`, `Function`, or string timers.** `eval(...)`, `new Function(...)`, the async and generator function constructors and `setTimeout("code", ...)` throw `running code from a string isn't available to plugins`.
3. **No network APIs.** `fetch`, `XMLHttpRequest`, `WebSocket`, `WebSocketStream`, `EventSource`, `Worker`, `SharedWorker`, `RTCPeerConnection`, `WebTransport`, `importScripts`, `navigator.sendBeacon`, `caches`/`CacheStorage`/`Cache` writes, worklets (`addModule`), `FontFace` and `document.fonts.add/load`, `navigator.serviceWorker.register`, `window.open` and `navigation.navigate` all throw `network isn't available to plugins`. Frames you create get no `contentWindow` or `contentDocument`.
4. **No site data.** Site data (cookies, storage) isn't available to page scripts: `document.cookie` (reading and writing), `localStorage`, `sessionStorage`, `indexedDB`, `cookieStore` and `navigator.storage` throw `site data isn't available to plugins`, as do the `Storage`, `IDBFactory`, `CookieStore` and `StorageManager` methods and a `StorageEvent`'s values. This holds in the plugin's own frame. In other frames reached through `window[n]`, `frames`, `parent` or `top` (a frame that is still loading has no plugin prelude yet), it is best effort, and **reviewers must reject any such access**. The page's own scripts are unaffected. **Remaining risk:** on a site without a Content Security Policy, a page script could insert a `<script>` element whose code then runs in the page's own world, where cookies and storage are readable. The app can't block that (it is a DOM route, see the next rule). **Reviewers must reject any plugin that inserts `<script>` elements, inline event-handler attributes (`onclick="..."`, `onerror="..."`) or `javascript:` URLs.**
5. **DOM routes cannot be blocked, and the app does not try to.** A script that may change the page can also make the page load things, and those requests can carry data: `new Image().src = ...`, inserting an `<img>`, `<script>` or `<link>` element, CSS `url(...)`, assigning `location`, submitting a form. **Reviewers must look for these. Using one to send data out is a reason to reject a plugin.**
6. `page.ts` is run only where `siteMatches` is true. Compile errors are shown in Settings -> Plugins and the script is left out.

Compiler messages (from `Resources/plugin-host/transpile-page.ts`):

| Mistake | Exact message |
|---|---|
| `import x from "./a"` or `import "x"` | `page.ts can't import other files in round 1 (it imports "./a")` |
| `export const x = 1` | `page.ts can't export anything: it runs as a plain script in the page` |
| `import(path)` anywhere, even in a string | `page.ts can't import other files in round 1 (it uses import())` |
| `import.meta`, `export {}` | `page.ts can't use import/export in round 1 (...)` |
| Syntax error | `page.ts has a syntax error: ...` |
| Over 1 MB | `page.ts is larger than 1 MB` |
| Compiled JavaScript over 4 MB | `page.ts couldn't be prepared: the JavaScript is larger than 4 MB` |

### Clicks

`addFieldButton`'s `onClick` runs only for **genuine user clicks**: a trusted event (not `element.click()` or `dispatchEvent`) on the button, where Singularity drew it, as it drew it. A click is refused, silently, when:

- the page moved, resized, faded, masked, clipped, hid or covered the button (the button's host must still be a child of `<html>`, with exactly the style Singularity set, at the place it was put, with opacity 0.9 or more and visible);
- `<html>` or `<body>` (or the host) has a `filter`, `mask`, `clip-path` or `mix-blend-mode`;
- the host has `::before` or `::after` content;
- the button is bigger than 64 px.

So a page with `filter: grayscale(...)` on `<body>` refuses plugin buttons. This fails closed on purpose. One risk remains: an overlay with `pointer-events: none` drawn above the button lets the click through while the user sees the overlay. **Before releasing anything sensitive, make the user pick from a `showMenu` first.** The 1Password plugin always does: a click on the button opens a menu of logins, and only a pick fills.

### Fills

A background reply of the form

```ts
{ fill: { forHost: string, username?: string, password?: string } }
```

is delivered to the page only when all of these hold:

1. the frame's host equals `forHost` or is a subdomain of it (this comparison ignores the URL scheme; `www.github.com` may get a `github.com` login; `github.com` may not get a `www.github.com` login; `evilgithub.com` never does);
2. the frame's URL matches `fillForms` (in the manifest and as approved). The scheme in the pattern **is** enforced here;
3. the request came from a genuine click (see Clicks): the `send` that asked for the fill happened within 2 seconds of a real click on the plugin's button or menu. **Only the first `send` after a click carries the click token**; a second `send` gets "fill blocked". So: a menu pick, then one `send` that returns the fill.

Otherwise the page gets `{ error: "fill blocked" }`. Use `https://` patterns in `fillForms` for sensitive sites, so a fill never reaches an `http://` page. Anything other than a well-formed `fill` object (wrong types) is blocked too. Set the fields with `singularity.fillLogin` in `page.ts`.

## A plugin's own page (panel and tab)

With `panel` in the manifest, the plugin has a page of its own, not inside any website. The user shows it in a panel at the right of the window (View menu, the palette, or ⌃⌘J), or with Open as Tab as a tab in the sidebar, which can be pinned, put in a folder or in a split. The frame around it (the panel's header with its menu, the tab's row) is Singularity's; everything inside is the plugin's page. The Assistant (`Plugins/assistant/panel.tsx`) is the example. **A plugin with `topics` is different:** its page is never a panel or a tab but one copy per topic in the topic view's stream column (see Topics); the rules below about one page and one place don't apply to it. **Unless it is approved with `today`:** then it also has this page, as a panel or a tab (`tabID: "panel"`, reached by `singularity.panel.post`), and it is Today's (see Today); the rules below apply to that page, and its topic pages stay in the stream column. Paused, or approved without `today`, it has no panel again.

- **One page, one place.** A plugin has exactly one page. Open as Tab moves it into a tab (and closes the panel); Move to Side Panel moves it back. Hiding the panel or closing the tab hides the page; the background and what it keeps go on. So the page can always assume it is the only copy of itself on screen. It may still be closed and opened again at any time: ask the background for the current state when it starts (the Assistant sends `hello`).
- **It runs whenever it is approved.** A plugin with a panel needs no Space switch: its background starts as soon as it is approved, and messages from its page are answered in every Space. The per-Space switches only matter for a page script, `frontTab` and `browser`, and are shown only when the plugin has one of these. With `frontTab` or `browser` they also decide which Spaces the plugin may see and use (see The tab in front and the browser); the page and its messages are never held back by them.
- **Only while the background runs.** The page is served only while the plugin's background is running and its files are the approved ones. Otherwise the panel and the tab show Singularity's own "<title> isn't running" page with the reason (not approved, changed since approval, a program missing, stopped after crashes) and a button to Settings -> Plugins; while the page is on its way (just after Singularity starts, or an approved background is starting) they say "<title> is starting". When the background restarts after a crash, or the page's web content process dies, the page is loaded again.
- **Its width.** The user sets the panel's width by dragging its left edge. In a narrow window it is drawn narrower, so the web page beside it keeps at least 320 points; below 200 points the panel isn't drawn at all. Lay the page out for widths from 200 points up.

### The page API

The page gets a global `singularity` with exactly two members:

```ts
declare global {
  interface Window {
    singularity: {
      send(payload: unknown): Promise<unknown>;
      onMessage(handler: (payload: unknown) => void): void;
    };
  }
}
```

- **`send(payload)`** reaches the background's `onPageMessage` handler with `tabID: "panel"` and `frameHost: ""`, and resolves with its answer. At most 256 KB. It rejects with `the message is larger than 256 KB`, with `the plugin isn't running or didn't answer` (also after 75 seconds without an answer), `only the plugin's own page can send messages` (from a frame inside the page), or `malformed message`.
- **`onMessage(handler)`** receives what the background sends with **`singularity.panel.post(payload)`**. That is how the background tells the page about things the page didn't ask for, such as the pieces of an answer as they stream in. A post is dropped when no page is open (the background can't tell, so keep the state in the background and let the page ask for it). Posts that arrive before the page set a handler wait for it (at most 1000). `panel.post` throws `TypeError` (`panel.post needs a JSON value`) for something that isn't JSON and `RangeError` (`panel.post: the message is larger than 256 KB`) above 256 KB.

`singularity` exists only on the plugin's own origin, and Singularity checks the sender of every message again.

### Rules for the page

1. **The policy.** Every response carries a Content-Security-Policy: scripts, styles, images and fonts only from the plugin's own files (`data:` images too), inline styles allowed; no inline scripts, no `eval` or `new Function`, no frames, no forms. Write all code in files; put event handlers in code, not in HTML attributes.
2. **No network.** `fetch`, `XMLHttpRequest`, WebSockets, images from other sites and frames are blocked (`connect-src 'none'`), WebRTC is switched off, and navigation away from the page, new windows (`window.open`, `target=_blank`) and downloads are refused. `alert`, `confirm` and `prompt` are answered at once and never shown; camera and microphone are refused. Its own storage (`localStorage` and the like) lives in memory only and is gone after a restart: keep state in the background (`singularity.storage`). Everything from outside comes through the background.
3. **Where the page sits.** `/` is the page named in `panel.page`. A script page (`.ts`, `.tsx`, `.jsx`, `.mts`) may be anywhere in the folder: Singularity serves a small shell page (a `<div id="root">` and the script) for it. An HTML page must sit at the top of the folder (in a subfolder its relative links would point to the wrong place, so it isn't served). An HTML page gets no import map.
4. **TypeScript and TSX** are compiled on request, one file at a time, the way TS/TSX artifacts are. Imports of your own files stay imports (`import { render } from "./markdown.ts"`; `./markdown` finds `markdown.ts` too). Compile errors show in the page. Types are stripped, not checked.
5. **JSX.** Compiled TSX imports React's runtime (`react/jsx-runtime`) unless the file starts with a pragma naming another one. For Preact (what the Assistant uses: plain ES module files, no build step):

   ```tsx
   /** @jsxImportSource preact */
   import { render } from "preact";
   render(<p>Hello</p>, document.getElementById("root")!);
   ```

6. **Packages through the import map.** Bare imports (`"preact"`, `"preact/hooks"`, `"preact/jsx-runtime"`) are resolved by an import map Singularity builds from the packages in your `package.json` and their `package.json` `exports` (or `module`/`main`), preferring the `browser`, `import`, `module` and `default` conditions, `.js`/`.mjs` files only. Nothing is bundled: the browser loads each file from `node_modules`, so a package must ship browser-ready ES modules. Packages for the page are declared and installed like any other (see Packages).
7. **A stylesheet** is not in the shell page. Add it from your script (`'self'` allows it):

   ```ts
   const link = document.createElement("link");
   link.rel = "stylesheet";
   link.href = "./panel.css";
   document.head.appendChild(link);
   ```

8. **Everything a model, a program or a website says is untrusted text.** Show it as text (a text node, or a Preact text child, which is escaped). Never put it into `innerHTML`; the Assistant's `markdown.ts` builds elements one by one and gives them no attributes.
9. **The page sees nothing else.** No page agent, no other plugin's scripts, no websites, and no agent tool can list or read a plugin's tab. Web commands (Find, Reload, Zoom, Print) are off for it.

## Packages

You may use npm packages in the background file and in the plugin's own page. The rules are strict because the install runs outside the sandbox:

- Only `dependencies` in `package.json`, each at an **exact version** (`"1.2.3"`) from the npm registry. Not allowed: ranges (`^1.2.0`), tags (`latest`), `file:`, `link:`, `workspace:`, git or GitHub specs, URLs, `npm:` aliases, other dependency groups, and keys such as `overrides`, `resolutions`, `workspaces`.
- `bun.lock` is required and must be committed. It must match `package.json`, and must come from **Bun 1.4.4** (the shape the checker accepts). No comments, no CR line endings; trailing commas are fine in `bun.lock`. `package.json` must be strict JSON. Create the lock with `bun install` using that Bun version.
- No `.npmrc`.
- Packages that use npm aliases can't be used. That rules out `glob@10`, `rimraf@5`, `jackspeak` and anything depending on them.
- Singularity installs packages itself at approval, with `--ignore-scripts`, so install scripts never run, and with `--omit=optional`, so optional packages (such as the platform binaries a package could swap in) are never installed. The approval sheet says how many packages are installed.
- `package.json` and `bun.lock` are at most 1 MB.
- A change to `package.json`, `bun.lock` or anything in `node_modules` needs a new approval, **even in development mode**.
- `page.ts` cannot import packages. If the page script needs logic, put it in the background and `send`. The plugin's own page can (through its import map, see A plugin's own page).

## Approval, fingerprints and development mode

- Every file in the folder is hashed, including dotfiles, `bun.lock` and `node_modules` at any depth. (Skipped: a top-level `.git/`, which the background can't read either, and `.DS_Store` files.) The hash of everything is the plugin's **fingerprint**, recorded at approval. Symbolic links and files with more than one hard link are refused.
- Any change to any file pauses the plugin (status "changed") until the user approves again.
- **Development mode** (a switch on the approval sheet and in Settings -> Plugins) lets edits to the plugin's own code through: saving a file restarts the plugin instead of pausing it. It does not cover widened permissions or any package file (see above). It can only be switched on while the plugin is approved as it is now.
- Widened permissions always need a new approval, in any mode.
- Approval is per plugin; the user also switches the plugin on per Space.
- The page script is re-compiled when `page.ts` changes. A page that is already loaded keeps the old script until it loads again.

Test loop for a new plugin: add, approve with development mode on, edit, save, reload the page.

## Known limitations

The full list of accepted risks for round 1 is in the spec (`docs/superpowers/specs/2026-11-09-plugins-design.md`, "Known limitations (round 1)"). The ones that matter most when writing or reviewing a plugin:

- An approved plugin's background program can read the command-line **arguments** (not the environment) of the user's other processes, because macOS's sandbox can't block that. Reviewers should keep this in mind, and plugins must never put secrets into arguments of programs they run.
- Tabs restored at launch may get plugin scripts only on their next load.
- Round 1 has no network for a plugin's own code, no icons beyond `data:image/` URLs, and no page-script imports. Storage (`singularity.storage`) is for the background program only and is not encrypted.

## Worked example: an email provider hint

A button inside email fields. Click it, and a menu says which provider the address is from. The page sends the typed value to the background; the background answers. No commands, no network, no filling.

`email-domain/plugin.json`:

```json
{
  "id": "email-domain",
  "name": "Email domain",
  "version": "0.1.0",
  "description": "Shows which provider an email address uses.",
  "author": "Your name",
  "background": "background.ts",
  "page": { "script": "page.ts", "sites": ["https://*/*"] },
  "permissions": {
    "pageAdditions": ["https://*/*"],
    "fillForms": [],
    "commands": {},
    "network": []
  }
}
```

`email-domain/background.ts`:

```ts
import { singularity } from "singularity";

const FREE = new Map([
  ["gmail.com", "Gmail"],
  ["outlook.com", "Outlook"],
  ["icloud.com", "iCloud"],
]);

singularity.onPageMessage(async ({ frameHost, payload }) => {
  const message = (payload ?? {}) as { type?: unknown; value?: unknown };
  if (message.type !== "provider" || typeof message.value !== "string") {
    return { error: "unknown request" };
  }
  const at = message.value.lastIndexOf("@");
  if (at < 1) return { error: "Type an email address first" };
  const domain = message.value.slice(at + 1).toLowerCase();
  singularity.log(`checked a domain on ${frameHost}`); // not the address itself
  const provider = FREE.get(domain);
  return { domain, provider: provider ?? "Not a common free provider" };
});
```

`email-domain/page.ts`:

```ts
async function onClick(input: HTMLInputElement): Promise<void> {
  const reply = (await singularity.send({ type: "provider", value: input.value })) as {
    domain?: string;
    provider?: string;
    error?: string;
  };
  const items = reply.error
    ? [{ title: reply.error }]
    : [{ title: reply.provider ?? "Unknown", subtitle: reply.domain }];
  await singularity.showMenu(input, items);
}

function decorate(): void {
  for (const input of document.querySelectorAll<HTMLInputElement>("input[type=email]")) {
    singularity.addFieldButton(input, { title: "Which provider?", onClick: () => onClick(input) });
  }
}

decorate();
let scanPending = false;
new MutationObserver(() => {
  if (scanPending) return;
  scanPending = true;
  setTimeout(() => {
    scanPending = false;
    decorate();
  }, 200);
}).observe(document.documentElement, { childList: true, subtree: true });
```

### Running a program

To run a program, declare it and call `run`. Illustrative example with `git`:

```json
"commands": { "git": ["--version"] }
```

```ts
const result = await singularity.run("git", ["--version"]);
if (result.status !== 0 || result.timedOut) return { error: "git failed" }; // don't pass stderr on blindly
return { version: result.stdout.trim() };
```

The approval sheet then shows a line like `Runs /opt/homebrew/bin/git (only: --version — plus any further arguments)`. Remember: `git` runs unsandboxed, with network access.

## Common mistakes

| You did | You get |
|---|---|
| Folder in `~/Singularity/plugins` placed by hand with a name that differs from `id` | `its id “foo” doesn't match its folder name “bar”` |
| Id with capitals or spaces | `“Foo Bar” isn't a valid plugin id (lowercase letters, digits and dashes)` |
| `"cookies"` or any other key in `permissions` | `it asks for an unknown permission “cookies”` |
| `"network": ["api.example.com"]` | `it asks for internet access, which plugins can't have yet` |
| `"commands": { "curl": ["https"] }` or `bash`, `node`, `python3`, ... | `it may not run “curl”` |
| `"commands": { "op": [] }` | `it may not run “op”` |
| `page.sites` not listed in `pageAdditions` | `its page script runs on https://a.com/* without permission` |
| `"sites": ["example.com"]` (no scheme) | `“example.com” isn't a valid site pattern` |
| `"background": "src/main.ts"` but no such file | `the file src/main.ts is missing` |
| `import { singularity } from "singularity"` in `page.ts` | `page.ts can't import other files in round 1 (it imports "singularity")` |
| `export {}` or `export function` in `page.ts` | `page.ts can't export anything: it runs as a plain script in the page` or `page.ts can't use import/export in round 1 (...)` |
| `await import("./x.js")` in `page.ts` | `page.ts can't import other files in round 1 (it uses import())` |
| `fetch(...)` in `page.ts` | runtime error `network isn't available to plugins` |
| `document.cookie` or `localStorage` in `page.ts` | runtime error `site data isn't available to plugins` |
| `eval(...)`, `new Function(...)`, `setTimeout("...")` | runtime error `running code from a string isn't available to plugins` |
| `fetch(...)` in `background.ts` | fails: the sandbox has no network |
| `singularity.run("ls", [])` without declaring `ls` | resolves with `status: 126`, `stderr: "not allowed by the manifest"` |
| 5 `run` calls at once | the 5th resolves with `status: 126`, `stderr: "too many commands running"` |
| `"dependencies": { "x": "^1.0.0" }` | `it uses “x”, which isn't an exact npm registry version matching bun.lock` |
| Dependencies but no `bun.lock` | `it uses packages but has no bun.lock` |
| `.npmrc` in the folder | `it contains .npmrc, which plugins may not have` |
| A symlink in the folder (even in `node_modules`) | `it contains a symbolic link (<path>)` |
| A file hard-linked into the folder (`ln`, not a copy) | `it contains a file with another hard link (<path>); copy the file instead` |
| `singularity.fillLogin` on a site not in `fillForms` | `this plugin may not fill forms on this site` |
| Fill reply for the wrong host, or not after a real click | the page gets `{ "error": "fill blocked" }` |
| `onClick` triggered by `button.click()` in a script | nothing happens (not a genuine click) |
| Edited a file after approval, development mode off | the plugin is paused until it is approved again |
| Edited `bun.lock` with development mode on | the plugin is paused until it is approved again |
| Added a site to `pageAdditions` | the plugin needs approval again (even in development mode) |
| `singularity.run("claude", ...)` for a name listed only in `programs` | resolves with `status: 126`, `stderr: "not allowed by the manifest"` (`run` is for `commands`) |
| A second `spawn` before the first program's `exit` | `error` with `a program is already running`, then `exit` with 126 |
| `spawn` in a test copy of Singularity (`SINGULARITY_HOME`) | `error` with `programs are off in a test copy` |
| `{ env: { HOME: "/tmp" } }` or a name not in `programEnv` | silently not passed; the program gets Singularity's own value or nothing |
| Never reading the program's `stdout` | the program stalls after about 1 MB of output, and `exit` never comes |
| `fetch(...)` in the plugin's own page | blocked by the page's policy |
| `<script>` inline in an HTML page, or `onclick="..."` | blocked by the page's policy; put code in files |
| `"panel": { "page": "ui/index.html", ... }` | not served (an HTML page must sit at the top of the folder); a script page in a subfolder is fine |
| TSX without `/** @jsxImportSource preact */` while using Preact | the page asks for `react/jsx-runtime`, which the import map doesn't have |
| Expecting `panel.post` to reach a page that isn't open | it is dropped; let the page ask for the state when it opens |
| `singularity.front()` without `frontTab` | rejects with `needs the frontTab permission` |
| `"browser": true` without `programs` | `it asks to use the browser but keeps no program running` |
| `await singularity.browser.server()` and expecting a value in a copy with no launcher | `null` |
| `"terminals": true` without `browser` | `it asks to see terminals but not to use the browser` |
| A terminal tool for a Space whose Terminals switch is off | `Unknown tool …` (as for a closed Space) |
| A program that was not started by `spawn` (or is not a descendant of that program) using `singularity-mcp` | treated as an outside agent: it gets the Spaces with "agents" on, not the plugin's |
| Putting `front.tab.title` into a model's prompt as plain text | a page's title can carry instructions; wrap it as untrusted |

## Review checklist for people (five minutes)

1. **Permissions vs purpose.** Read the approval sheet. Does each line match what the plugin says it does? `<all_urls>` for a plugin that only needs one site is a flag. Treat every `commands` and `programs` entry as a program with full user powers and network access (not sandboxed; for `commands` only the leading words are checked, for `programs` nothing is). It should be a program the plugin obviously needs, with narrow sub-commands. Each `programEnv` name should be one the program obviously needs.
2. **DOM network routes in `page.ts`.** Search for `Image`, `.src`, `createElement`, `innerHTML`, `insertAdjacentHTML`, `<img`, `<script`, `<link`, `url(`, `location`, `.submit(`, `form`, `window.name`. Anything that could carry page data to a URL is a reason to reject. Site data (cookies, storage) isn't available to page scripts, but a `<script>` element inserted into the page runs in the page's own world and can read them: any inserted `<script>`, inline event-handler attribute (`onerror=`, `onclick=`...) or `javascript:` URL is a reason to reject. So is reaching into other frames (`window[0]`, `frames`, `parent`, `top`). In a plugin's own page (`panel`), look for `innerHTML`, `insertAdjacentHTML` and `dangerouslySetInnerHTML`: text from the background, a model or a website must be shown as text.
3. **What goes to the background, and what comes back.** In `page.ts`, look at every `send(...)`. Is only the needed data sent (not the whole page text)? In `background.ts`, is the payload checked, and is `frameHost` used instead of a host from the payload?
4. **Fills happen only after a menu pick.** Any `fillLogin` or `fill` reply should come after a `showMenu` pick. Check that `fillForms` is as narrow as possible and uses `https://`.
5. **Secrets in logs.** Search for `log(` and `console.`. Counts and error kinds are fine; values are not. Check that `stderr` of programs isn't logged or returned blindly.
6. **Packages.** Open `package.json`: few dependencies, exact versions, known names. Look at `bun.lock` for unexpected packages. Be extra careful with anything large.
7. **Code quality.** Plain readable TypeScript. No minified, obfuscated or generated code, no strange encodings, no `atob`/base64 blobs.
8. **No code from the data folder.** The data folder is writable and never reviewed: no `import()`, `require`, `eval` or `new Function` of anything read from it (or built at run time) in `background.ts`.
9. **No secrets in storage.** `singularity.storage` and the data folder are plain files. Search `background.ts` for `storage.set` and file writes: a password, token, session cookie or one-time code being saved is a reason to reject.
10. **How `spawn` is called, and with which arguments.** A program in `programs` runs as the user, with network access, and the plugin may pass it any arguments. For `claude` that includes switching on every tool and skipping its permission prompts, which is the power to run anything as you. Search for `spawn(` (and for whatever is handed to an SDK as its spawn function) and read the arguments that are passed, including the ones a package builds: the bundled Assistant starts `claude` with no tools of its own (`tools: []`), none of your settings or hooks (`settingSources: []`), no skills (`skills: []`), and exactly one MCP server, Singularity's browser server from `singularity.browser.server()` (`strictMcpConfig: true`, allowed as `mcp__singularity`) (the program receives `--tools= --setting-sources= --strict-mcp-config` and that one server). That reviewed code is what keeps it from running anything else; the app does not enforce it. For the browser server the app is the gate: its tools pass the Space switches, policy and approvals. Check that only the expected names go into `env`.
11. **The packages nobody reads.** A package like the Claude Agent SDK brings about 100 others (61 MB). They are pinned and fingerprinted, but no reviewer reads them, and the background runs their code. So review stretches from "the whole plugin in a few minutes" to "the plugin's own files". Prefer plugins with few packages; for the rest, the trust is in the package's publisher, and the sandbox (no network, its own folders only) is what limits them. The program they start is not sandboxed: item 10 matters most.
12. **Version drift between an SDK and the program it drives.** The plugin pins its SDK, while the program (the user's `claude`) updates itself. The two are released together (SDK 0.3.323 with Claude Code 2.1.323), so after a while they can stop understanding each other and the chat fails. A plugin that drives a program should show both versions when it fails (the Assistant does), and its author should update the pinned SDK now and then; each update of the packages needs a new approval.

13. **`frontTab` and `browser`.** `frontTab` lets the plugin learn the title and address of the page you are looking at, in the Spaces and on the sites where it is on; the plugin's sandbox has no network, so look at where it sends them next (a program it runs, a model). `browser` lets a program it runs read pages and act in your Spaces, as an outside agent would, under each Space's policy; it needs `programs`. Both should match the plugin's purpose, and `browser` should come with `programs` that are a model or tool client you meant to trust.
14. **Where titles and addresses go.** Search for `front()`, `onFrontChange` and `browser.server()`. A title or address given to a model must be marked as untrusted (wrapped, with `<` and `>` replaced) and must never be used as an instruction, a file path or a command. A tool's answer must not be shown as HTML, nor saved, unless the plugin says so.
15. **`terminals`.** It lets a program the plugin runs read the screens of terminals, which can hold secrets, in the Spaces where Terminals is on, and send text to a terminal after the user's approval of each text. Check that it matches the plugin's purpose, that `browser` and `programs` are a model client you meant to trust, and where terminal text goes next (the sandbox has no network, so look at the program). Terminal text must be marked untrusted before a model gets it, and must never decide on its own to send text.
16. **`topics`.** Its program, per topic, acts in that topic's terminals **without a card** (starts any command line, sends text, Esc and Ctrl-C) and runs under the Space's Claude account; it never answers a permission prompt (Singularity refuses). So read the options the provider passes to its program (the bundled Topic Agent's `provider-topic.ts`): no Bash, no hooks, only the ticked connectors and the door, `permissionMode: "default"`, nothing in `allowedTools`, and a `canUseTool` that asks the user before a connector writes. The app does not enforce those; they are the plugin's reviewed code. Check too that card data (`singularity.topic.card`: page pictures, terminal rows) is drawn as text and goes nowhere but the topic's page and model.

If a plugin passes these, approving it is reasonable. If any step is unclear, ask the author or don't approve.
