// Singularity plugin host.
//
// Singularity starts every plugin's background program like this (inside a macOS sandbox:
// no network, no starting other programs, files only in the plugin's own folder and its data folder):
//
//     bun --config=bunfig.toml --no-env-file --no-install run host.ts <plugin folder>/<background file>
//
// (bunfig.toml is the empty one next to this file, so a plugin's own bunfig.toml and .env files are
// not used, and Bun never tries to download missing packages.)
//
// This file runs first. It gives the plugin its API, then loads the plugin's background file.
// Plugins use the API like this:
//
//     import { singularity } from "singularity";
//
//     singularity.onPageMessage(async ({ tabID, frameHost, payload }) => {
//       const result = await singularity.run("op", ["item", "list", "--format", "json"]);
//       await singularity.storage.set("lastListed", Date.now());   // kept across restarts
//       return { items: JSON.parse(result.stdout) };      // becomes the page script's answer
//     });
//
// How it talks to the app: one JSON object per line. The app writes messages to our stdin;
// we write messages to stdout. Every message has a "kind":
//
//   app -> plugin   {"kind":"pageMessage","requestID":1,"tabID":"…","frameHost":"…","payload":…}
//                   {"kind":"panelMessage","requestID":2,"payload":…}          (from the plugin's own page)
//                   {"kind":"panelMessage","requestID":2,"payload":…,"topic":"<uuid>"}  (from a topic's stream page:
//                                                                                 onPageMessage sees tabID "topic:<uuid>")
//                   {"kind":"commandResult","callID":1,"result":{"status":0,"stdout":"…","stderr":"…","timedOut":false}}
//                   {"kind":"programStarted","programID":1}
//                   {"kind":"programFailed","programID":1,"reason":"…"}
//                   {"kind":"programOutput","programID":1,"data":"<base64>"}  (at most 48 KB of bytes)
//                   {"kind":"programExit","programID":1,"status":0,"signal":null}
//                   {"kind":"reply","requestID":3,"payload":…}                   (answer to frontRequest / browserServerRequest)
//                   {"kind":"frontChanged","payload":…}                          (a FrontTab, or null)
//                   {"kind":"ask","text":"…","space":{"slug":"work","name":"Work"}}  (needs permissions.ask; space is null
//                                                                                 where the Space isn't switched on for the plugin)
//                   {"kind":"topicChanged","topic":"<uuid>","items":[…]}       (needs permissions.topics: a topic's strip changed)
//                   {"kind":"topicEvent","topic":"<uuid>","event":"left"|"entered"|"terminal","lastLook":"<ISO-8601>"|null,
//                    "terminal":"<tab id>","state":"done"|"needs_you"  (only with "terminal")}
//                                                                                (needs permissions.topics: the owner left a topic
//                                                                                 or came back to it, or a topic terminal finished
//                                                                                 or needs the owner; a hint, no reply)
//                   {"kind":"todayEvent","event":"dayStarted"|"currentChanged"|"advanced"|"limit"|"over"|"dayEnded",
//                    "payload":{…}}                                              (needs permissions.today: the owner's day moved on;
//                                                                                 a hint, no reply)
//   plugin -> app   {"kind":"reply","requestID":1,"payload":…}
//                   {"kind":"runCommand","callID":1,"command":"op","arguments":["item","list"]}
//                   {"kind":"log","level":"info","message":"…"}
//                   {"kind":"startProgram","programID":1,"program":"claude","arguments":[…],"environment":{…}}
//                   {"kind":"programInput","programID":1,"data":"<base64>"}
//                   {"kind":"closeProgramInput","programID":1}
//                   {"kind":"killProgram","programID":1,"signal":"SIGTERM"}
//                   {"kind":"programOutputRead","programID":1,"bytes":49152}
//                   {"kind":"panelPost","payload":…}
//                   {"kind":"topicPost","topic":"<uuid>","payload":…}          (needs permissions.topics)
//                   {"kind":"frontRequest","requestID":3}                        (needs permissions.frontTab)
//                   {"kind":"browserServerRequest","requestID":4}                (needs permissions.browser)
//                   {"kind":"appRequest","requestID":5,"name":"openTerminal","payload":{"program":"x","args":[]}}
//                                                                                (needs permissions.openTerminals; "notify" with
//                                                                                 {"title","body"} needs permissions.notifications;
//                                                                                 answered with a reply: {"ok":true} or {"ok":false,"error":…})
//                   {"kind":"appRequest","requestID":6,"name":"topic.items","payload":{"topicID":"<uuid>"}}
//                                                                                (needs permissions.topics; also "topic.card" {tabID},
//                                                                                 "topic.stage" {topicID, tabID}, "topic.context" {topicID},
//                                                                                 "topic.resolvePath" {topicID, path},
//                                                                                 "topic.projectFiles" {topicID},
//                                                                                 "topic.reportConnectors" {topicID, connectors}; answered
//                                                                                 {"ok":true,…} or {"ok":false,"error":…}; resolvePath's
//                                                                                 {"ok":true,"inside":bool} reaches the plugin as {inside})
//
// Limits: Singularity buffers at most 16 MB of messages that the plugin hasn't read yet. If more
// would be waiting (the plugin is stuck, or a single message is larger than 16 MB), the plugin is
// stopped. Lines the plugin writes are capped at 1 MB, log messages at 8 KB, and at most 4
// singularity.run() calls run at once (more are answered with status 126 right away).
//
// Because stdout carries these messages, console.log and friends are redirected to the plugin's
// log (see below) so a stray print can't break a message. The Swift side of this protocol is
// Sources/SingularityCore/Plugins/PluginWire.swift and PluginProcess.swift.

import { EventEmitter } from "node:events";
import { mkdir, rename } from "node:fs/promises";
import { Readable, Writable } from "node:stream";
import { pathToFileURL } from "node:url";

// ---- Writing messages -------------------------------------------------------------------------

// Keep our own reference to the real stdout writer, taken before any plugin code runs,
// so the plugin replacing process.stdout.write can't affect our messages.
const writeToStdout: (text: string) => unknown = process.stdout.write.bind(process.stdout);

function send(message: object): void {
  // JSON.stringify escapes newlines inside strings, so one message is always one line.
  writeToStdout(JSON.stringify(message) + "\n");
}

function errorMessage(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

// ---- Logging ----------------------------------------------------------------------------------

/** Turns console-style arguments into one line of text: strings as they are, other values inspected. */
function format(values: unknown[]): string {
  return values.map((v) => (typeof v === "string" ? v : Bun.inspect(v))).join(" ");
}

function log(level: string, values: unknown[]): void {
  send({ kind: "log", level, message: format(values) });
}

// Everything that would print to stdout goes to the log instead.
console.log = (...values: unknown[]) => log("info", values);
console.info = (...values: unknown[]) => log("info", values);
console.debug = (...values: unknown[]) => log("debug", values);
console.dir = (value: unknown) => log("info", [value]);
console.table = (value: unknown) => log("info", [value]);
console.warn = (...values: unknown[]) => log("warn", values);
console.error = (...values: unknown[]) => log("error", values);
// Bun-specific: console.write prints raw text to stdout.
(console as unknown as { write: (...data: unknown[]) => number }).write = (...data: unknown[]) => {
  log("info", data);
  return 0;
};
process.stdout.write = ((chunk: unknown) => {
  log("info", [typeof chunk === "string" ? chunk : new TextDecoder().decode(chunk as Uint8Array)]);
  return true;
}) as typeof process.stdout.write;

// A forgotten promise rejection or an error thrown in a timer callback is logged (with its stack)
// and the plugin keeps running.
function describeError(error: unknown): string {
  return error instanceof Error ? (error.stack ?? error.message) : Bun.inspect(error);
}
process.on("unhandledRejection", (reason: unknown) => {
  log("error", ["unhandled promise rejection: " + describeError(reason)]);
});
process.on("uncaughtException", (error: unknown) => {
  log("error", ["uncaught exception: " + describeError(error)]);
});

// ---- Storage ----------------------------------------------------------------------------------
//
// singularity.storage: a small key → value store that survives restarts of the plugin and of
// Singularity. It lives in one file, <data folder>/storage.json, the folder the plugin may write
// anyway (HOME points to it). So it gives a plugin nothing it couldn't do with file APIs; it
// spares every plugin writing the careful version of "save some JSON":
//
// - the file is read once, on first use, and kept in memory;
// - every change writes the whole store to a temporary file and renames it over the old one, so
//   a crash or power cut leaves either the old store or the new one, never half a file;
// - changes are written one after another, in the order they were made, and a call's promise
//   resolves when its change is on disk;
// - a file that can't be read as a JSON object is moved aside (storage.unreadable-<time>.json)
//   and the store starts empty, so one bad write can't lock a plugin out for good.

const STORAGE_MAX_BYTES = 5 * 1024 * 1024;
const STORAGE_MAX_KEY_LENGTH = 256;

function storageFolder(): string {
  const home = process.env.HOME;
  if (!home) throw new Error("storage isn't available: the plugin has no data folder");
  return home;
}

let storageValues: Map<string, unknown> | null = null;
let storageLoading: Promise<Map<string, unknown>> | null = null;
// The tail of the queue of writes; each write starts when the one before it has finished.
let storageWrites: Promise<void> = Promise.resolve();

function loadStorage(): Promise<Map<string, unknown>> {
  if (storageValues) return Promise.resolve(storageValues);
  storageLoading ??= (async () => {
    const path = storageFolder() + "/storage.json";
    const values = new Map<string, unknown>();
    const file = Bun.file(path);
    if (await file.exists()) {
      try {
        const parsed = JSON.parse(await file.text());
        if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) throw new Error("not an object");
        for (const [key, value] of Object.entries(parsed)) values.set(key, value);
      } catch (error) {
        const aside = storageFolder() + "/storage.unreadable-" + Date.now() + ".json";
        try { await rename(path, aside); } catch { /* the next write replaces it anyway */ }
        log("error", ["storage: storage.json couldn't be read (" + errorMessage(error) + "); it was set aside and the store starts empty"]);
      }
    }
    storageValues = values;
    return values;
  })();
  return storageLoading;
}

/** Queues writing the store as it is now; resolves when that is on disk. */
function saveStorage(values: Map<string, unknown>): Promise<void> {
  const text = JSON.stringify(Object.fromEntries(values));
  const write = storageWrites.then(async () => {
    const folder = storageFolder();
    await mkdir(folder, { recursive: true });
    const temporary = folder + "/storage.json.tmp";
    await Bun.write(temporary, text);
    await rename(temporary, folder + "/storage.json");
  });
  // A failed write must not block the ones after it.
  storageWrites = write.catch(() => {});
  return write;
}

function checkStorageKey(key: unknown): asserts key is string {
  if (typeof key !== "string" || key.length === 0 || key.length > STORAGE_MAX_KEY_LENGTH) {
    throw new TypeError("a storage key is a string of 1 to " + STORAGE_MAX_KEY_LENGTH + " characters");
  }
}

const storage = Object.freeze({
  /** The value saved under `key`, or `undefined`. A copy: changing it doesn't change the store. */
  async get(key: string): Promise<unknown> {
    checkStorageKey(key);
    const values = await loadStorage();
    return values.has(key) ? structuredClone(values.get(key)) : undefined;
  },

  /**
   * Saves a JSON value (object, array, string, number, boolean or null) under `key`, replacing
   * what was there. Resolves when it is on disk. Rejects when the value isn't JSON or the store
   * would grow beyond 5 MB; the store is then unchanged.
   */
  async set(key: string, value: unknown): Promise<void> {
    checkStorageKey(key);
    let json: string | undefined;
    try {
      json = JSON.stringify(value);
    } catch (error) {
      throw new TypeError("a storage value must be JSON: " + errorMessage(error));
    }
    if (json === undefined) throw new TypeError("a storage value must be JSON (to remove a key, use storage.delete)");
    const values = await loadStorage();
    const next = new Map(values);
    next.set(key, JSON.parse(json)); // a copy, as JSON sees it (no Dates, no undefined fields)
    if (Buffer.byteLength(JSON.stringify(Object.fromEntries(next))) > STORAGE_MAX_BYTES) {
      throw new RangeError("storage is full: a plugin's store holds at most 5 MB");
    }
    values.set(key, next.get(key));
    await saveStorage(values);
  },

  /** Removes `key`. Resolves to whether there was something to remove. */
  async delete(key: string): Promise<boolean> {
    checkStorageKey(key);
    const values = await loadStorage();
    if (!values.delete(key)) return false;
    await saveStorage(values);
    return true;
  },

  /** All keys, in the order they were first saved. */
  async keys(): Promise<string[]> {
    return [...(await loadStorage()).keys()];
  },

  /** Removes everything. */
  async clear(): Promise<void> {
    const values = await loadStorage();
    if (values.size === 0) return;
    values.clear();
    await saveStorage(values);
  },
});

// ---- Programs ---------------------------------------------------------------------------------
//
// singularity.spawn starts one program the manifest lists under permissions.programs. Singularity
// starts it, outside this sandbox, and carries its stdin and stdout as messages; to the plugin it
// looks like a Node child process (the shape the Claude Agent SDK's spawnClaudeCodeProcess asks
// for):
//
//     const program = singularity.spawn("claude", ["--print"], { env: { CLAUDE_CONFIG_DIR: dir } });
//     program.stdout.on("data", (chunk) => …);    // a Readable of Buffers
//     program.stdin.write("hello\n");              // a Writable; end() closes the program's stdin
//     program.on("exit", (code, signal) => …);    // once, after the last output
//     program.on("error", (error) => …);          // the app refused or couldn't start it
//     program.kill("SIGTERM");                    // also "SIGKILL", "SIGINT"
//
// The app builds the program's environment; of `env`, only names listed in the manifest's
// permissions.programEnv are passed on. One program runs at a time; a second spawn fails with
// "a program is already running". A refused start emits "error" with the reason, then "exit" with
// code 126.
//
// A plugin with permissions.topics may also pass { topic: "<topic id>" }: one program per topic,
// at most 6 at once ("too many topic agents are running"), besides its own untagged one. The app
// sets that program's CLAUDE_CONFIG_DIR from the topic's Space (removed for the default account)
// and starts it in the topic folder's project, whatever env asked; an id that isn't an open topic
// in a Space with Topics on is refused with "not a topic". The app may end a topic's program by
// itself (the topic closed, its Space's account or Topics switch changed): "exit" comes as usual.
//
// Such a plugin's page is not a panel or a tab: each topic the owner enters gets its own copy of
// the page in the topic view's stream column (the app keeps the last six entered). A message from
// one arrives in onPageMessage with tabID "topic:<topic id>"; singularity.topic.post(topicID, value)
// sends to that topic's page only (dropped when it has none). singularity.panel.post reaches none
// of them.
//
// The page draws cards from what singularity.topic gives (each resolves with { ok: true, … } or
// { ok: false, error }, never rejects for a refusal; every id is a UUID string):
//   items(topicID)        → { ok, items: [{ tabID, kind, title, oneOff?, state? }] }: the topic's strip,
//                           for a topic whose page the plugin shows. Notes, homes, plugin pages and pages
//                           on a site switched off for the plugin are left out.
//   card(tabID)           → { ok, card }: a page { kind: "page", title, host, jpeg? } (jpeg: base64, at
//                           most 480 px wide and 60 KB; missing when the page can't be drawn), or a terminal
//                           { kind: "terminal", title, state, rows } (its last 12 rows). Only for a tab of a
//                           topic whose page the plugin shows; one a second per tab (a faster ask gets the last).
//   stage(topicID, tabID) → { ok, shown }: the tab goes on the topic's stage, as the topic agent's
//                           topic_show does: it never takes the keyboard.
//   context(topicID)      → { ok, context: { title, spaceSlug, connectors: [url], cwd } }: the Space's
//                           connector addresses and the folder the topic's program starts in (its
//                           project, else its own empty work folder), resolved by the app.
//   resolvePath(topicID, path) → { inside }: only whether the path, resolved by the app (symlinks
//                           followed; the sandbox can't look), is inside one of that topic's read roots
//                           (its cwd, its own thread file, the account's CLAUDE.md, skills, commands,
//                           agents, plugins/cache, plugins/marketplaces; never a folder that holds the
//                           data, threads or account folder). Any failure (not a topic, a relative path, "." or "..",
//                           no permission, a wrong argument) is { inside: false }. Never a path.
//   projectFiles(topicID) → { ok, files: [{ name, text }] }: the text of the topic's project's
//                           CLAUDE.md and .claude/CLAUDE.md and of the .md files of that project's
//                           memory folder in the Space's account (names "CLAUDE.md", ".claude/CLAUDE.md",
//                           "memory/<name>", MEMORY.md first). Read by the app: regular UTF-8 files only,
//                           64 KB each, 512 KB in all, never through a link out of the folder. Empty for
//                           a topic without a project (its work folder). Untrusted repository and account
//                           text: wrap it as such before it reaches a model.
//   reportConnectors(topicID, [{ name, url }]) → { ok, kept }: the claude.ai connectors found for that
//                           Space's account (http(s) only, 50 at most), so the owner sees their names.
//   onChange(cb)          → cb({ topicID, items }) when a strip of a topic whose page the plugin shows
//                           changes (a tab added or closed, a title, a terminal's state); at most 4 a
//                           second per topic, the newest state last.
//   onEvent(cb)           → cb({ topicID, kind: "left" | "entered" | "terminal", lastLook, terminal? }): "left"
//                           when the owner left a topic (its leave note was written), "entered" when they
//                           came back to it (shown 5 s, at most once in 10 minutes), "terminal" when one of
//                           the topic's terminal tabs finished or needs the owner, with terminal:
//                           { tabID (lower-case UUID), state: "done" | "needs_you" } (only for that kind;
//                           after 30 s without another change, at most 12 an hour per topic); lastLook is
//                           when the owner last left it (ISO-8601) or null. Only for an open topic in a
//                           Space with Topics on and its "between messages" switch on, not read-only. A
//                           hint: nothing is answered.
// All of it comes from pages, terminals and the account: untrusted text, to be drawn as text only.
//
// A plugin with permissions.today (which needs topics) may also lead the owner's day with
// singularity.today (every call resolves with { ok: true, … } or { ok: false, error }; the app
// answers each with an appRequest named "today.<name>"):
//   facts()               → { ok, … }: the day's facts (the owner's open topics and threads), by the app.
//   state()               → { ok, … }: the plan, the current item and the active minutes so far.
//   setPlan(items, current) → { ok, … }: items is [{ kind: "topic", topicID } | { kind: "line", title }]
//                           (at most 12, a topic once), current the index of the one to take now, or null.
//   advance()             → { ok, … }: on to the next item. endDay() → { ok }: the day ends.
//   reportConnectors([{ name, url }]) → { ok, kept }: the connectors found for Today's account.
//   closeTopic(topicID)   → { ok }: only from the panel page's Close button (the owner's click).
//   endsReceived([dayKey]) → { ok, removed }: these ended days' dayEnded is kept by the plugin now; the
//                           app may forget them (until then it sends each again, about once a minute).
//   onEvent(cb)           → cb({ kind, … }) for "dayStarted", "currentChanged" { itemID }, "advanced"
//                           { itemID (the finished one), nextItemID, by: "owner" | "today" }, "limit"
//                           { activeMinutes }, "over" { activeMinutes } and "dayEnded" { dayKey, reason:
//                           "owner" | "boundary" | "launch", day (the ended day, as state() gave it) }; the
//                           app keeps a dayEnded until a plugin acknowledges it with endsReceived. A hint:
//                           nothing is answered.
//
// Backpressure: the app sends at most about 1 MB of output that the plugin hasn't read yet. stdout
// reports what its reader has taken (in _read), and the app reads the program further only then,
// so a slow reader slows the program down instead of filling memory. The other way round there is
// none: stdin.write never pushes back, and a writer that outruns the program hits the app's 16 MB
// cap on waiting input, after which the program is ended.

/** Most bytes of program input in one message (the app takes lines of at most 1 MB; base64 adds a third). */
const PROGRAM_INPUT_CHUNK = 512 * 1024;
/** Most bytes of JSON in one singularity.panel.post (the same limit as a page message). */
const PANEL_POST_MAX_BYTES = 256 * 1024;

type ProgramListener = (...args: any[]) => void;

/** What singularity.spawn returns. */
class SpawnedProgram {
  readonly stdin: Writable;
  readonly stdout: Readable;
  /** True once kill() has asked for the program to end. */
  killed = false;
  /** The exit status once it has exited by itself; null before, and when a signal ended it. */
  exitCode: number | null = null;

  readonly #id: number;
  readonly #events = new EventEmitter();
  #ended = false;
  #inputClosed = false;
  /** Bytes pushed into stdout, and how many of them were reported read to the app. */
  #pushed = 0;
  #reported = 0;

  constructor(id: number) {
    this.#id = id;
    const program = this;
    this.stdin = new Writable({
      write(chunk: Buffer | string, encoding: BufferEncoding, done: (error?: Error | null) => void) {
        program.#write(typeof chunk === "string" ? Buffer.from(chunk, encoding) : Buffer.from(chunk));
        done();
      },
      final(done: (error?: Error | null) => void) {
        program.#closeInput();
        done();
      },
      destroy(error: Error | null, done: (error?: Error | null) => void) {
        program.#closeInput();
        done(error);
      },
    });
    this.stdout = new Readable({
      // Called when the reader wants more: whatever left the stream's buffer since the last call
      // has been taken, so tell the app it may read that much more of the program.
      read() {
        program.#reportRead();
      },
    });
  }

  on(event: "exit" | "error", listener: ProgramListener): this {
    this.#events.on(event, listener);
    return this;
  }

  once(event: "exit" | "error", listener: ProgramListener): this {
    this.#events.once(event, listener);
    return this;
  }

  off(event: "exit" | "error", listener: ProgramListener): this {
    this.#events.off(event, listener);
    return this;
  }

  /** Asks the app to end the program ("SIGTERM", the default, "SIGKILL" or "SIGINT"; SIGKILL follows after 2 s). False once it has ended. */
  kill(signal: string = "SIGTERM"): boolean {
    if (this.#ended) return false;
    send({ kind: "killProgram", programID: this.#id, signal: String(signal) });
    this.killed = true;
    return true;
  }

  #write(bytes: Buffer): void {
    if (this.#ended || this.#inputClosed) return;
    for (let start = 0; start < bytes.length; start += PROGRAM_INPUT_CHUNK) {
      const data = bytes.subarray(start, start + PROGRAM_INPUT_CHUNK).toString("base64");
      send({ kind: "programInput", programID: this.#id, data });
    }
  }

  #closeInput(): void {
    if (this.#inputClosed) return;
    this.#inputClosed = true;
    if (!this.#ended) send({ kind: "closeProgramInput", programID: this.#id });
  }

  #reportRead(): void {
    const taken = this.#pushed - this.stdout.readableLength;
    if (taken > this.#reported && !this.#ended) {
      send({ kind: "programOutputRead", programID: this.#id, bytes: taken - this.#reported });
      this.#reported = taken;
    }
  }

  // From the app (see handleLine).

  output(base64: string): void {
    const bytes = Buffer.from(base64, "base64");
    this.#pushed += bytes.length;
    this.stdout.push(bytes);
  }

  failed(reason: string): void {
    if (this.#events.listenerCount("error") > 0) this.#events.emit("error", new Error(reason));
    else log("error", ["spawn: " + reason]);
    this.exited(126, null);
  }

  exited(status: number | null, signal: string | null): void {
    if (this.#ended) return;
    this.#ended = true;
    programs.delete(this.#id);
    this.exitCode = status;
    this.stdout.push(null);
    this.#events.emit("exit", status, signal);
  }
}

let nextProgramID = 1;
const programs = new Map<number, SpawnedProgram>();

function spawn(program: string, args: string[], options?: { env?: Record<string, string>; topic?: string }): SpawnedProgram {
  const topic = options?.topic;
  if (typeof program !== "string" || !Array.isArray(args) || !args.every((a) => typeof a === "string")
      || (topic !== undefined && typeof topic !== "string")) {
    throw new TypeError("spawn(program: string, args: string[], options?: { env?: Record<string, string>, topic?: string })");
  }
  const environment: Record<string, string> = {};
  for (const [name, value] of Object.entries(options?.env ?? {})) {
    if (typeof value === "string") environment[name] = value;
  }
  const id = nextProgramID++;
  const spawned = new SpawnedProgram(id);
  programs.set(id, spawned);
  const message: Record<string, unknown> = { kind: "startProgram", programID: id, program, arguments: args, environment };
  if (topic !== undefined) message.topic = topic;
  send(message);
  return spawned;
}

function handleProgramMessage(message: any): void {
  const program = programs.get(message.programID);
  if (!program) return;
  if (message.kind === "programOutput") program.output(message.data);
  else if (message.kind === "programFailed") program.failed(String(message.reason));
  else if (message.kind === "programExit") program.exited(message.status ?? null, message.signal ?? null);
  // "programStarted" needs nothing: the program object exists from spawn() on.
}

const panel = Object.freeze({
  /**
   * Sends a JSON value to the plugin's own page (its panel or tab), where `singularity.onMessage`
   * receives it. Dropped when the page isn't open. Throws when the value isn't JSON or is larger
   * than 256 KB.
   */
  post(payload: unknown): void {
    let json: string | undefined;
    try {
      json = JSON.stringify(payload);
    } catch (error) {
      throw new TypeError("panel.post needs a JSON value: " + errorMessage(error));
    }
    if (json === undefined) throw new TypeError("panel.post needs a JSON value");
    if (Buffer.byteLength(json) > PANEL_POST_MAX_BYTES) throw new RangeError("panel.post: the message is larger than 256 KB");
    writeToStdout('{"kind":"panelPost","payload":' + json + "}\n");
  },
});

const topic = Object.freeze({
  /**
   * Sends a JSON value to one topic's stream page (needs permissions.topics), where
   * `singularity.onMessage` receives it. Dropped when that topic has no page open. Throws when the
   * value isn't JSON or is larger than 256 KB.
   */
  post(topicID: string, payload: unknown): void {
    if (!reach.topics) throw new Error("needs the topics permission");
    if (typeof topicID !== "string") throw new TypeError("topic.post(topicID: string, payload)");
    let json: string | undefined;
    try {
      json = JSON.stringify(payload);
    } catch (error) {
      throw new TypeError("topic.post needs a JSON value: " + errorMessage(error));
    }
    if (json === undefined) throw new TypeError("topic.post needs a JSON value");
    if (Buffer.byteLength(json) > PANEL_POST_MAX_BYTES) throw new RangeError("topic.post: the message is larger than 256 KB");
    writeToStdout('{"kind":"topicPost","topic":' + JSON.stringify(topicID) + ',"payload":' + json + "}\n");
  },

  /** The topic's strip (see "The page draws cards" above). */
  items(topicID: string): Promise<any> {
    if (typeof topicID !== "string") return Promise.reject(new TypeError("topic.items(topicID: string)"));
    if (!reach.topics) return Promise.resolve({ ok: false, error: "needs the topics permission" });
    return requestAppData("topic.items", { topicID });
  },

  /** One tab's card: a page's picture, or a terminal's last rows. */
  card(tabID: string): Promise<any> {
    if (typeof tabID !== "string") return Promise.reject(new TypeError("topic.card(tabID: string)"));
    if (!reach.topics) return Promise.resolve({ ok: false, error: "needs the topics permission" });
    return requestAppData("topic.card", { tabID });
  },

  /** Puts a tab of the topic on its stage (a click on a card). */
  stage(topicID: string, tabID: string): Promise<any> {
    if (typeof topicID !== "string" || typeof tabID !== "string") {
      return Promise.reject(new TypeError("topic.stage(topicID: string, tabID: string)"));
    }
    if (!reach.topics) return Promise.resolve({ ok: false, error: "needs the topics permission" });
    return requestAppData("topic.stage", { topicID, tabID });
  },

  /** The topic's title, its Space's slug and connector addresses, and its program's folder. */
  context(topicID: string): Promise<any> {
    if (typeof topicID !== "string") return Promise.reject(new TypeError("topic.context(topicID: string)"));
    if (!reach.topics) return Promise.resolve({ ok: false, error: "needs the topics permission" });
    return requestAppData("topic.context", { topicID });
  },

  /**
   * Whether an absolute path, resolved by the app (symlinks followed), is inside one of the topic's
   * read roots: `{ inside: boolean }` and nothing else. Every failure is `{ inside: false }`.
   */
  resolvePath(topicID: string, path: string): Promise<{ inside: boolean }> {
    if (typeof topicID !== "string" || typeof path !== "string" || !reach.topics) return Promise.resolve({ inside: false });
    return requestAppData("topic.resolvePath", { topicID, path }).then(
      (a: any) => ({ inside: a?.ok === true && a.inside === true }),
      () => ({ inside: false }),
    );
  },

  /**
   * The text of the topic's project's CLAUDE.md files and of its account memory folder:
   * `{ ok, files: [{ name, text }] }` (empty for the work folder), or `{ ok: false, error }`.
   */
  projectFiles(topicID: string): Promise<any> {
    if (typeof topicID !== "string") return Promise.reject(new TypeError("topic.projectFiles(topicID: string)"));
    if (!reach.topics) return Promise.resolve({ ok: false, error: "needs the topics permission" });
    return requestAppData("topic.projectFiles", { topicID });
  },

  /** The claude.ai connectors found for the topic's Space account: `[{ name, url }]`. */
  reportConnectors(topicID: string, connectors: { name: string; url: string }[]): Promise<any> {
    if (typeof topicID !== "string" || !Array.isArray(connectors)
        || !connectors.every((c) => c && typeof c === "object" && typeof c.url === "string"
          && (c.name === undefined || typeof c.name === "string"))) {
      return Promise.reject(new TypeError("topic.reportConnectors(topicID: string, connectors: { name: string, url: string }[])"));
    }
    if (!reach.topics) return Promise.resolve({ ok: false, error: "needs the topics permission" });
    const list = connectors.map((c) => ({ name: c.name ?? "", url: c.url }));
    return requestAppData("topic.reportConnectors", { topicID, connectors: list });
  },

  /** Called with `{ topicID, items }` when the strip of a topic whose page the plugin shows changes. */
  onChange(handler: (change: { topicID: string; items: unknown[] }) => void): void {
    if (!reach.topics) throw new Error("needs the topics permission");
    if (typeof handler !== "function") throw new TypeError("topic.onChange needs a function");
    topicChangeHandler = handler;
  },

  /**
   * Called with `{ topicID, kind, lastLook }` when the owner left a topic ("left": its leave note
   * was written) or came back to it ("entered"). `lastLook` is when the owner last left it, as
   * ISO-8601, or null. One-way: a hint, nothing is sent back.
   */
  onEvent(handler: (event: TopicEvent) => void): void {
    if (!reach.topics) throw new Error("needs the topics permission");
    if (typeof handler !== "function") throw new TypeError("topic.onEvent needs a function");
    topicEventHandler = handler;
  },
});

const today = Object.freeze({
  /** The day's facts. */
  facts(): Promise<any> {
    if (!reach.today) return Promise.resolve({ ok: false, error: "needs the today permission" });
    return requestAppData("today.facts", {});
  },

  /** The plan, the current item and the active minutes. */
  state(): Promise<any> {
    if (!reach.today) return Promise.resolve({ ok: false, error: "needs the today permission" });
    return requestAppData("today.state", {});
  },

  /** Sets the day's plan: `items` are `{ kind: "topic", topicID }` or `{ kind: "line", title }`. */
  setPlan(items: unknown[], current?: number | null): Promise<any> {
    if (!Array.isArray(items)) return Promise.reject(new TypeError("today.setPlan(items: object[], current?: number | null)"));
    if (!reach.today) return Promise.resolve({ ok: false, error: "needs the today permission" });
    return requestAppData("today.setPlan", { items, current: current ?? null });
  },

  /** On to the next item. */
  advance(): Promise<any> {
    if (!reach.today) return Promise.resolve({ ok: false, error: "needs the today permission" });
    return requestAppData("today.advance", {});
  },

  /** Ends the day. */
  endDay(): Promise<any> {
    if (!reach.today) return Promise.resolve({ ok: false, error: "needs the today permission" });
    return requestAppData("today.endDay", {});
  },

  /** The connectors found for Today's account: `[{ name, url }]`. */
  reportConnectors(connectors: { name: string; url: string }[]): Promise<any> {
    if (!Array.isArray(connectors)
        || !connectors.every((c) => c && typeof c === "object" && typeof c.url === "string"
          && (c.name === undefined || typeof c.name === "string"))) {
      return Promise.reject(new TypeError("today.reportConnectors(connectors: { name: string, url: string }[])"));
    }
    if (!reach.today) return Promise.resolve({ ok: false, error: "needs the today permission" });
    return requestAppData("today.reportConnectors", { connectors: connectors.map((c) => ({ name: c.name ?? "", url: c.url })) });
  },

  /** Closes a topic: only from the panel page's Close button (the owner's click); Today's `claude` has no tool for it. */
  closeTopic(topicID: string): Promise<any> {
    if (typeof topicID !== "string") return Promise.reject(new TypeError("today.closeTopic(topicID: string)"));
    if (!reach.today) return Promise.resolve({ ok: false, error: "needs the today permission" });
    return requestAppData("today.closeTopic", { topicID });
  },

  /** These ended days' dayEnded is kept by the plugin: the app may forget them. */
  endsReceived(dayKeys: string[]): Promise<any> {
    if (!Array.isArray(dayKeys) || !dayKeys.every((k) => typeof k === "string")) {
      return Promise.reject(new TypeError("today.endsReceived(dayKeys: string[])"));
    }
    if (!reach.today) return Promise.resolve({ ok: false, error: "needs the today permission" });
    return requestAppData("today.endsReceived", { dayKeys });
  },

  /** Called with `{ kind, … }` when the owner's day moves on. One-way: a hint, nothing is sent back. */
  onEvent(handler: (event: { kind: string; [key: string]: unknown }) => void): void {
    if (!reach.today) throw new Error("needs the today permission");
    if (typeof handler !== "function") throw new TypeError("today.onEvent needs a function");
    todayEventHandler = handler;
  },
});

// ---- The `singularity` API --------------------------------------------------------------------

type PageMessage = { tabID: string; frameHost: string; payload: unknown };
type PageMessageHandler = (message: PageMessage) => unknown | Promise<unknown>;
type CommandResult = { status: number; stdout: string; stderr: string; timedOut: boolean };

let pageMessageHandler: PageMessageHandler | null = null;
let nextCallID = 1;
const pendingCommands = new Map<number, (result: CommandResult) => void>();

// ---- The tab in front and the browser server ---------------------------------------------------

/** The tab in front, as `list_tabs` describes it (see FrontTab in PluginReach.swift). */
type FrontTab = {
  space: { slug: string; name: string };
  tab: { id: string; kind: "web" | "artifact" | "terminal"; title?: string; url?: string };
};
type BrowserServer = { command: string; args: string[]; env: Record<string, string> };

// What the manifest grants, passed by the app as our third argument (a JSON object).
let reach = { frontTab: false, browser: false, openTerminals: false, notifications: false, ask: false, topics: false, today: false };
try {
  reach = { ...reach, ...JSON.parse(process.argv[3] ?? "{}") };
} catch {
  // keep both false
}

let nextAppRequestID = 1;
/** Questions the plugin asked the app (frontRequest, browserServerRequest), by request id. */
const pendingAppRequests = new Map<number, (payload: unknown) => void>();
let frontChangeHandler: ((front: FrontTab | null) => void) | null = null;

/** What the owner typed into a new tab's Ask row; `space` is null where the plugin may not know the Space. */
type Ask = { text: string; space: { slug: string; name: string } | null };
let askHandler: ((ask: Ask) => void) | null = null;
let topicChangeHandler: ((change: { topicID: string; items: unknown[] }) => void) | null = null;
/** The owner left a topic or came back to it, or a topic terminal changed (`singularity.topic.onEvent`). */
type TopicEvent = {
  topicID: string;
  kind: "left" | "entered" | "terminal";
  lastLook: string | null;
  /** Only for kind "terminal": a topic terminal that finished or needs the owner. */
  terminal?: { tabID: string; state: "done" | "needs_you" };
};
let topicEventHandler: ((event: TopicEvent) => void) | null = null;
/** Something moved in the owner's day (`singularity.today.onEvent`): `kind` plus the event's own fields. */
let todayEventHandler: ((event: { kind: string; [key: string]: unknown }) => void) | null = null;

/** Asks the app for one of the small things a permission allows; resolves with `{ ok, error? }`. */
function requestApp(name: "openTerminal" | "notify", payload: unknown): Promise<AppAnswer> {
  const requestID = nextAppRequestID++;
  return new Promise((resolve) => {
    pendingAppRequests.set(requestID, (answer) => {
      const a = (answer ?? {}) as { ok?: unknown; error?: unknown };
      resolve(a.ok === true ? { ok: true } : { ok: false, error: typeof a.error === "string" ? a.error : "refused" });
    });
    send({ kind: "appRequest", requestID, name, payload });
  });
}

type AppAnswer = { ok: true } | { ok: false; error: string };

/** Like requestApp, but the app's whole answer comes back: `{ ok: true, … }` or `{ ok: false, error }`. */
function requestAppData(name: string, payload: unknown): Promise<any> {
  const requestID = nextAppRequestID++;
  return new Promise((resolve) => {
    pendingAppRequests.set(requestID, (answer) => {
      const a = answer as any;
      if (a && typeof a === "object" && a.ok === true) resolve(a);
      else resolve({ ok: false, error: a && typeof a.error === "string" ? a.error : "refused" });
    });
    send({ kind: "appRequest", requestID, name, payload });
  });
}

const terminal = Object.freeze({
  /**
   * Opens a new terminal tab in the Space in front and types `<program> <args>` into its shell,
   * as if the user had: `await singularity.terminal.open("herdr-bot", ["gwb"])`. The program
   * must be listed under permissions.openTerminals (its path was pinned at approval). Each
   * argument is one plain word: letters, digits and - . _ / : = @ + , (no spaces, quotes or
   * shell characters). Resolves with `{ ok: true }` or `{ ok: false, error }`; never rejects for
   * a refusal. At most 5 a minute.
   */
  open(program: string, args: string[] = []): Promise<AppAnswer> {
    if (typeof program !== "string" || !Array.isArray(args) || !args.every((a) => typeof a === "string")) {
      return Promise.reject(new TypeError("terminal.open(program: string, args?: string[])"));
    }
    if (!reach.openTerminals) return Promise.resolve({ ok: false, error: "needs the openTerminals permission" });
    return requestApp("openTerminal", { program, args });
  },
});

function askApp(kind: "frontRequest" | "browserServerRequest"): Promise<unknown> {
  const requestID = nextAppRequestID++;
  return new Promise((resolve) => {
    pendingAppRequests.set(requestID, resolve);
    send({ kind, requestID });
  });
}

const browser = Object.freeze({
  /**
   * How to start Singularity's browser server for an MCP client: `{ command, args, env }`, or null
   * when this plugin has no `browser` permission or this copy has no launcher beside it.
   */
  async server(): Promise<BrowserServer | null> {
    if (!reach.browser) return null;
    return (await askApp("browserServerRequest")) as BrowserServer | null;
  },
});

const singularity = Object.freeze({
  /**
   * Handles messages from this plugin's page script. Whatever the handler returns (or resolves
   * to) is sent back as the answer; it must be JSON-serialisable. A thrown error is answered as
   * `{ error: "<message>" }`. Registering again replaces the previous handler.
   */
  onPageMessage(handler: PageMessageHandler): void {
    if (typeof handler !== "function") throw new TypeError("onPageMessage needs a function");
    pageMessageHandler = handler;
  },

  /**
   * Asks Singularity to run a program declared in plugin.json under permissions.commands,
   * e.g. run("op", ["item", "list"]). The arguments must start with one of the declared
   * sub-commands; anything else comes back with status 126 and "not allowed by the manifest".
   * There is no shell: arguments are passed to the program as they are.
   */
  run(command: string, args: string[]): Promise<CommandResult> {
    if (typeof command !== "string" || !Array.isArray(args) || !args.every((a) => typeof a === "string")) {
      return Promise.reject(new TypeError("run(command: string, args: string[])"));
    }
    const callID = nextCallID++;
    return new Promise((resolve) => {
      pendingCommands.set(callID, resolve);
      send({ kind: "runCommand", callID, command, arguments: args });
    });
  },

  /**
   * Starts a program declared in plugin.json under permissions.programs and returns it as a
   * child-process-like object (see "Programs" above). One at a time.
   */
  spawn,

  /** The plugin's own page: `singularity.panel.post(payload)` (see "Programs" above). */
  panel,

  /** A topic's stream page (needs permissions.topics): `singularity.topic.post(topicID, payload)`. */
  topic,

  /** The owner's day (needs permissions.today); undefined for a plugin without it. */
  today: reach.today ? today : undefined,

  /**
   * The tab in front of the main window (needs permissions.frontTab), or null when none may be
   * shown: no Space switched on, the site switched off, or nothing selected.
   */
  front(): Promise<FrontTab | null> {
    if (!reach.frontTab) return Promise.reject(new Error("needs the frontTab permission"));
    return askApp("frontRequest") as Promise<FrontTab | null>;
  },

  /** Called with the new front tab (or null) whenever it changes. Needs permissions.frontTab. */
  onFrontChange(handler: (front: FrontTab | null) => void): void {
    if (!reach.frontTab) throw new Error("needs the frontTab permission");
    if (typeof handler !== "function") throw new TypeError("onFrontChange needs a function");
    frontChangeHandler = handler;
  },

  /**
   * Called with what the owner typed into a new tab's Ask row and sent to this plugin (needs
   * permissions.ask): `{ text, space }`, where `space` is `{ slug, name }` in a Space switched on
   * for the plugin and null anywhere else. One-way: nothing is sent back. An ask that arrives
   * while no handler is set is dropped.
   */
  onAsk(handler: (ask: Ask) => void): void {
    if (!reach.ask) throw new Error("needs the ask permission");
    if (typeof handler !== "function") throw new TypeError("onAsk needs a function");
    askHandler = handler;
  },

  /** Singularity's browser server for an MCP client (needs permissions.browser): `browser.server()`. */
  browser,

  /** Terminal tabs (needs permissions.openTerminals): `terminal.open(program, args)`. */
  terminal,

  /**
   * Shows a macOS notification headed with this plugin's name (needs permissions.notifications):
   * `await singularity.notify("Pilot", "PLAT-9 waits for your answer")`. Text only; the title is
   * cut to 80 characters and the body to 300. Resolves with `{ ok: true }` or `{ ok: false, error }`.
   * At most 20 an hour. Whether a banner appears is the user's choice in System Settings.
   */
  notify(title: string, body = ""): Promise<AppAnswer> {
    if (typeof title !== "string" || typeof body !== "string") {
      return Promise.reject(new TypeError("notify(title: string, body?: string)"));
    }
    if (!reach.notifications) return Promise.resolve({ ok: false, error: "needs the notifications permission" });
    return requestApp("notify", { title, body });
  },

  /**
   * A small key → value store that survives restarts: `await singularity.storage.set("seen", [1, 2])`,
   * `await singularity.storage.get("seen")`. Kept in the plugin's data folder; see "Storage" above.
   */
  storage,

  /** Writes a line to the plugin's log (shown in Singularity's settings). Same as console.log. */
  log(...values: unknown[]): void {
    log("info", values);
  },
});

// Plugins import the API as a module named "singularity". Bun.plugin lets us define that module
// in memory; "object" means its exports are exactly the object we return.
Bun.plugin({
  name: "singularity",
  setup(build) {
    build.module("singularity", () => ({ exports: { singularity }, loader: "object" }));
  },
});

// ---- Loading the plugin -----------------------------------------------------------------------

const backgroundFile = process.argv[2];
// Messages wait for this, so a handler registered by the plugin's top-level code sees all of them.
// If the plugin fails to load, log why and exit with status 1 (Singularity may restart it).
const pluginLoaded: Promise<void> = import(pathToFileURL(backgroundFile).href).then(
  () => {},
  (error) => {
    log("error", ["could not load " + backgroundFile + ": " + describeError(error)]);
    process.exit(1);
  },
);

// ---- Handling messages from the app -----------------------------------------------------------

async function answerPageMessage(requestID: number, message: PageMessage): Promise<void> {
  await pluginLoaded;
  let payload: unknown;
  if (pageMessageHandler === null) {
    payload = { error: "no handler" };
  } else {
    try {
      payload = await pageMessageHandler(message);
    } catch (error) {
      payload = { error: errorMessage(error) };
    }
  }
  try {
    // `undefined` isn't JSON; answer null instead.
    send({ kind: "reply", requestID, payload: payload === undefined ? null : payload });
  } catch (error) {
    // e.g. a BigInt or a circular object in the answer
    send({ kind: "reply", requestID, payload: { error: "answer is not JSON: " + errorMessage(error) } });
  }
}

function handleLine(line: string): void {
  let message: any;
  try {
    message = JSON.parse(line);
  } catch {
    log("error", ["host: ignored a line that is not JSON"]);
    return;
  }
  if (message.kind === "pageMessage") {
    // Not awaited: several page messages can be in progress at once.
    void answerPageMessage(message.requestID, {
      tabID: message.tabID,
      frameHost: message.frameHost,
      payload: message.payload,
    });
  } else if (message.kind === "panelMessage") {
    // From the plugin's own page, or a topic's stream page: answered by the same handler, marked
    // as the panel or as "topic:<uuid>".
    const tabID = typeof message.topic === "string" ? "topic:" + message.topic : "panel";
    void answerPageMessage(message.requestID, { tabID, frameHost: "", payload: message.payload });
  } else if (message.kind === "reply") {
    const resolve = pendingAppRequests.get(message.requestID);
    pendingAppRequests.delete(message.requestID);
    resolve?.(message.payload === undefined ? null : message.payload);
  } else if (message.kind === "frontChanged") {
    // Wait for the plugin's top-level code, so a handler it registers there sees the first one.
    void pluginLoaded.then(() => {
      try {
        frontChangeHandler?.(message.payload ?? null);
      } catch (error) {
        log("error", ["onFrontChange handler threw: " + describeError(error)]);
      }
    });
  } else if (message.kind === "topicChanged") {
    // Like frontChanged: wait for the plugin's top-level code, so a handler registered there gets it.
    void pluginLoaded.then(() => {
      if (!topicChangeHandler || typeof message.topic !== "string" || !Array.isArray(message.items)) return;
      try {
        topicChangeHandler({ topicID: message.topic, items: message.items });
      } catch (error) {
        log("error", ["topic.onChange handler threw: " + describeError(error)]);
      }
    });
  } else if (message.kind === "topicEvent") {
    // Like frontChanged: wait for the plugin's top-level code, so a handler registered there gets it.
    void pluginLoaded.then(() => {
      if (!topicEventHandler || typeof message.topic !== "string") return;
      if (message.event !== "left" && message.event !== "entered" && message.event !== "terminal") return;
      const lastLook = typeof message.lastLook === "string" ? message.lastLook : null;
      const event: TopicEvent = { topicID: message.topic, kind: message.event, lastLook };
      if (message.event === "terminal") {
        // A terminal event without a tab id and a known state is dropped, silently.
        if (typeof message.terminal !== "string") return;
        if (message.state !== "done" && message.state !== "needs_you") return;
        event.terminal = { tabID: message.terminal, state: message.state };
      }
      try {
        topicEventHandler(event);
      } catch (error) {
        log("error", ["topic.onEvent handler threw: " + describeError(error)]);
      }
    });
  } else if (message.kind === "todayEvent") {
    // Like frontChanged: wait for the plugin's top-level code, so a handler registered there gets it.
    void pluginLoaded.then(() => {
      if (!todayEventHandler || typeof message.event !== "string") return;
      const extra = message.payload && typeof message.payload === "object" && !Array.isArray(message.payload) ? message.payload : {};
      try {
        todayEventHandler({ ...extra, kind: message.event });
      } catch (error) {
        log("error", ["today.onEvent handler threw: " + describeError(error)]);
      }
    });
  } else if (message.kind === "ask") {
    // Like frontChanged: wait for the plugin's top-level code, so a handler registered there gets it.
    void pluginLoaded.then(() => {
      if (!askHandler || typeof message.text !== "string") return; // no handler: dropped
      const s = message.space;
      const space =
        s && typeof s === "object" && typeof s.slug === "string" && typeof s.name === "string"
          ? { slug: s.slug, name: s.name }
          : null;
      try {
        askHandler({ text: message.text, space });
      } catch (error) {
        log("error", ["onAsk handler threw: " + describeError(error)]);
      }
    });
  } else if (message.kind === "commandResult") {
    const resolve = pendingCommands.get(message.callID);
    pendingCommands.delete(message.callID);
    resolve?.(message.result);
  } else if (typeof message.kind === "string" && message.kind.startsWith("program")) {
    // The plugin's own listeners run in here; one that throws must not stop the reading below.
    try {
      handleProgramMessage(message);
    } catch (error) {
      log("error", ["uncaught exception: " + describeError(error)]);
    }
  }
}

// Read stdin as lines until the app closes it, then exit (that is how Singularity stops a plugin).
const decoder = new TextDecoder();
let buffered = "";
for await (const chunk of Bun.stdin.stream()) {
  buffered += decoder.decode(chunk, { stream: true });
  let newline: number;
  while ((newline = buffered.indexOf("\n")) >= 0) {
    const line = buffered.slice(0, newline);
    buffered = buffered.slice(newline + 1);
    if (line.trim() !== "") handleLine(line);
  }
}
process.exit(0);
