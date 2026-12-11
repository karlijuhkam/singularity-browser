// Background program of the topic agent. It runs on Singularity's bundled Bun, in a sandbox with
// no network, and keeps one Claude run per topic (provider-topic.ts, TopicRun) in `runs`.
//
// Runs:
// - A run starts with the first message to a topic (never at `hello`, so opening a topic costs no
//   program), resuming the topic's stored session (storage key `session:<topic id>`).
// - It stops after 600 s without activity (a message, a piece of the answer, a card) while no turn
//   is answered and no card waits. Before a 7th run starts, the least recently used idle run is
//   stopped (the app runs at most six topic programs); for an owner's message a run only in a quiet
//   turn counts as idle too; when all six are busy, the message is refused.
// - The first run for a Space (by slug) since the plugin started is preceded by a connector
//   discovery (provider-topic.ts, discoverConnectors; R-32) in the same topic's program slot; its
//   list goes to singularity.topic.reportConnectors. A run never starts without the door.
// - A new run waits for the program it replaces (the same topic's, or the one stopped to make room)
//   to exit: the app counts a stopping program until then.
// - Any error ends the run; the next message starts a new one. A session that can't be continued is
//   forgotten (the messages are greyed out) and the message is sent again in a new conversation.
//
// Each topic's page sends (tabID "topic:<topic id>"; every answer is the topic's state, or { error }):
//   { type: "hello" }           the state; the strip's cards follow as posts
//   { type: "send", text }      { type: "stop" }      { type: "newChat" }
//   { type: "sendNow", text }   stops the turn being answered, then sends the queue and `text` as one message
//   { type: "unqueue", id }     takes one queued message back ({ error } when it already went)
//   { type: "draft", text }     { type: "scroll", anchor }   (kept for the page, per topic)
//   { type: "dismissNews" }     the owner's ✕ on the news line: it is forgotten (no later hello shows it)
//   { type: "stage", tabID }    puts a tab of the topic on the stage (singularity.topic.stage's answer)
//   { type: "permit", id, allow }   the owner's answer to a card (allow: true is Allow once)
//   { type: "discover" }        finds the Space account's claude.ai connectors and reports them to the
//                               app ({ ok, connectors }); refused while this topic has a run
// Posted to that topic's page (singularity.topic.post):
//   { type: "delta", text, version }   a piece of the answer
//   { type: "state", ...state }        after every other change
//   { type: "cards", items }           the topic's strip (singularity.topic.items)
//   { type: "card", tabID, data }      one item's card (singularity.topic.card)
//   { type: "permissionEnded", id, outcome }   a card ended: "allowed", "denied", "timedOut" or "stopped"
//                                      (its run stopped: Stop, idle, New Chat, the app ended it)
//   { type: "permission", id, tool, server, summary, input }   a connector call waiting for the owner:
//                                      `summary` one line of at most 300 characters, `input` the whole
//                                      input as pretty JSON (at most 20 000; a larger one is denied
//                                      without a card, R-29). Both cleaned, untrusted: draw as text.
// The state: { topicID, title, messages, status, error, draft, scroll, permissions, queue, sendAfterStop,
// discovering, version, sdkVersion }. `queue` is [{ id, text }]: the owner's messages waiting for the
// turn to end. `sendAfterStop` is a Send now's text waiting for the interrupted turn to end (it is
// not in `messages` until it goes; Stop puts it back in the queue), else null.
// `title` is the topic's (topic.context, read at hello and at a strip change);
// `discovering` is true while a connector discovery uses the topic's slot. A tool line may carry
// `tabID`, the topic item it showed, started or opened (provider-topic.ts, tabNamedBy).
// `status`: "stopped" (no run; the next message starts one), "answering", "ready", or an error
// ("signedOut", "limit", "programEnded", "programsOff", "error").
//
// Cards (R-28): a connector call that isn't a read (provider-topic.ts, connectorCallNeedsCard) waits
// for the owner. Only the owning topic's page can answer, once; unanswered after 300 s it is denied;
// stopping a run (Stop, idle, making room, the app ending the program, New Chat) denies its cards.
//
// The queue (in memory only): a `send` while a turn is answered (a card waiting included) waits in
// the queue; when the turn ends by itself the whole queue goes as one message, joined by blank lines.
// Stop keeps it and sends nothing: the next `send` or `sendNow` takes it along. New Chat and the
// run ending (idle, an error, the program ending, making room) clear it. A message during a quiet
// turn is never queued (it interrupts the quiet turn, below); nothing queued goes into a quiet turn.
//
// Kept: in singularity.storage `session:<id>`, `draft:<id>`, `scroll:<id>`; the visible messages in
// <data folder>/topics/<id>/conversation.json (conversation.ts, the Assistant's format and limits),
// with `lastLook` (when the owner last left the topic).
//
// Quiet turns (plan 3 and terminal events; the lift is for these three only, and only for the topic
// the event names): singularity.topic.onEvent({ topicID, kind, lastLook, terminal? }) sends
//   left      LEAVE_PROMPT: the agent writes its leave note with topic_update; its reply is dropped
//   entered   REFRESH_PROMPT(lastLook): read-only checks for news since the owner last looked
//   terminal  TERMINAL_PROMPT: `terminal` is { tabID (a UUID), state: "done" | "needs_you" }, a topic
//             terminal that finished or needs the owner; the agent reads it, sets next and a badge,
//             never sends. Terminal events wait in `terminalEvents` (latest state per tab, in memory)
//             while the topic is busy, and go together as one turn when it is free: after any
//             topic's quiet or owner turn ends (an idle run may make room) and when any stopped run
//             frees a slot. A terminal turn the owner interrupts, or whose run makes room for the
//             owner's, puts its events back (not one that ends with an error: its events become the
//             fixed news line "A terminal finished." / "A terminal is waiting for you."). A topic
//             without a stored session keeps none and gets that fixed line instead of a turn; New
//             Chat and a forgotten session clear them.
// A quiet turn runs in that topic's conversation only when the topic has a stored session, no turn
// is being answered, no card waits, and there is a program slot without stopping a busy run (the app
// already decided dwell, spacing, the 30 s quiet and hourly cap, the Space's switch and read-only).
// A quiet turn's prompt, text and tool lines are never put in the messages; its cards do show (a
// connector write still asks the owner). Its door tools are narrowed to the reads and topic_update
// (the run's scope carries `quiet`; provider-topic.ts, quietMayUse). Its reply goes to the page as
// the news line (entered, terminal; nothing for "-" or an empty reply) or is dropped (left):
//   { type: "news", text, at }   a line of news since the owner last looked (cleaned, untrusted); the
//                                latest is kept (storage `news:<id>`) and posted again at each hello
//   { type: "news", text: null } clears it (at a `left` event, New Chat and the page's dismissNews)
// The owner comes first: a message sent during a quiet turn shows at once, the quiet turn is
// interrupted and the message goes as soon as it ended (after 5 s without an end, the run is
// stopped and the message goes in a new one). Idle stop counts a quiet turn like any turn.
// Nothing here is secret: the claude program keeps its own sign-in.
import { singularity } from "singularity";
import { ConversationFile, FAILED_SUFFIX, LAST_LOOK, markStale, type Message, type ToolLine } from "./conversation.ts";
import {
  type BrowserServer,
  claudeSDKVersion,
  cleanLine,
  type QueryFunction,
  type RunEvent,
  chosenServerNames,
  discoverConnectors,
  LEAVE_PROMPT,
  projectPrompt,
  REFRESH_PROMPT,
  TERMINAL_PROMPT,
  sdkOptions,
  TopicRun,
  type TopicSpawn,
} from "./provider-topic.ts";
import { createToday, type TodayDependencies } from "./today.ts";

/** The largest state a page is sent; older messages are left out beyond it (a post may be 256 KB). */
const STATE_BUDGET_BYTES = 200 * 1024;
const MAX_TEXT_LENGTH = 100_000;
const MAX_ANCHOR_LENGTH = 200;
export const MAX_RUNS = 6;
export const IDLE_MS = 600_000;
export const CARD_TIMEOUT_MS = 300_000;
/** After Stop, how long the end of the turn may take before the run is stopped. */
const STOP_WAIT_MS = 5000;
const TOPIC_TAB = /^topic:([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$/i;
/** A terminal event's tab id: a tab's UUID, nothing else (it goes into TERMINAL_PROMPT as it is). */
const TAB_ID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

type TerminalState = "done" | "needs_you";

/** The news line for terminal events no turn could report (no session, or the turn ended with an error). */
export const TERMINAL_DONE_NEWS = "A terminal finished.";
export const TERMINAL_NEEDS_YOU_NEWS = "A terminal is waiting for you.";
type QuietKind = "left" | "entered" | "terminal";

export type Clock = {
  setTimeout(fn: () => void, ms: number): unknown;
  clearTimeout(handle: unknown): void;
  now(): number;
};
const realClock: Clock = {
  setTimeout: (fn, ms) => setTimeout(fn, ms),
  clearTimeout: (handle) => clearTimeout(handle as ReturnType<typeof setTimeout>),
  now: () => Date.now(),
};

type Storage = {
  get(key: string): Promise<unknown>;
  set(key: string, value: unknown): Promise<void>;
  delete(key: string): Promise<boolean>;
};
type Answer = { ok: boolean; error?: string; [key: string]: any };

type Dependencies = {
  singularity: {
    storage: Storage;
    log(...values: unknown[]): void;
    browser?: { server(): Promise<BrowserServer | null> };
    topic: {
      post(topicID: string, payload: unknown): void;
      items(topicID: string): Promise<Answer>;
      card(tabID: string): Promise<Answer>;
      stage(topicID: string, tabID: string): Promise<Answer>;
      context(topicID: string): Promise<Answer>;
      /** R-41: whether a path, resolved by the app, is inside the topic's read roots. Never a path. */
      resolvePath?(topicID: string, path: string): Promise<{ inside: boolean } | unknown>;
      /** Task 9F: the project's CLAUDE.md files and its account memory files, as untrusted text. */
      projectFiles?(topicID: string): Promise<Answer>;
      reportConnectors(topicID: string, list: { name: string; url: string }[]): Promise<Answer>;
      onChange?(handler: (change: { topicID: string; items: unknown[] }) => void): void;
      /** The owner left a topic or came back to it, or a topic terminal finished or needs the owner (a hint; nothing is answered). */
      onEvent?(handler: (event: {
        topicID: string;
        kind: "left" | "entered" | "terminal";
        lastLook: string | null;
        terminal?: { tabID: string; state: TerminalState };
      }) => void): void;
    };
  };
  spawn: TopicSpawn;
  loadQuery: () => Promise<QueryFunction>;
  /** The plugin's data folder; each topic's conversation is in topics/<id>/ under it. */
  dataFolder: string;
  sdkVersion: string;
  clock?: Clock;
  /** Tests make it shorter (the conversation file's delay, 1 s). */
  conversationDelayMs?: number;
};

type Status = "stopped" | "answering" | "ready" | "signedOut" | "limit" | "programEnded" | "programsOff" | "error";
/** How a card ended, as the page is told (`permissionEnded`). */
type Outcome = "allowed" | "denied" | "timedOut" | "stopped";
type Card = { id: string; tool: string; server: string; summary: string; input: string; settle: (allow: boolean, outcome: Outcome) => void };

/** One topic as the background knows it (made at its page's first message). */
type Topic = {
  id: string;
  /** The topic's title (topic.context), for the page's placeholder; "" until known. */
  title: string;
  conversation: ConversationFile;
  loading: Promise<void> | null;
  messages: Message[];
  session: string | undefined;
  draft: string;
  scroll: string | null;
  status: Status;
  error: string | null;
  version: number;
  lastActivity: number;
  idleTimer: unknown;
  stopTimer: unknown;
  /** Counts the turns, so a late Stop timer knows its turn is over. */
  turn: number;
  /** The text of the turn being answered (sent again if the session couldn't be continued). */
  pending: string | null;
  cards: Map<string, Card>;
  runningTools: Map<string, ToolLine>;
  /** A quiet turn (left, entered or terminal) is starting or being answered; null otherwise. */
  quiet: QuietKind | null;
  /** Its prompt went to the run (before that, its run is still starting). */
  quietSent: boolean;
  /** The owner sent while the quiet turn's run was starting: it gives way and sends nothing. */
  quietCancelled: boolean;
  /** The quiet turn's start (its run, then its prompt), for a send that must wait for it. */
  quietStart: Promise<void> | null;
  /** What the quiet turn answered so far (never shown as a message). */
  quietText: string;
  /** The owner's message interrupted it: its reply is dropped. */
  quietInterrupted: boolean;
  /** The owner's message, shown already, waiting for the interrupted quiet turn to end. */
  queued: string | null;
  quietTimer: unknown;
  /** The owner's messages sent while a turn was answered (not the quiet turn's `queued`). */
  ownerQueue: { id: string; text: string }[];
  /** Send now: the text that goes when the stopped turn ended. */
  sendAfterStop: string | null;
  /** The owner pressed Stop on this turn: its end sends nothing (the queue stays). */
  ownerStopped: boolean;
  /**
   * Terminal events waiting for a quiet turn (in memory only): the latest state per terminal tab, in
   * the order the tabs first came. Taken only when their prompt is sent (drainTerminalEvents).
   */
  terminalEvents: Map<string, TerminalState>;
  /** The events the terminal turn under way took: put back when the owner interrupts it or its run is evicted. */
  terminalTaken: Map<string, TerminalState> | null;
  /** The latest news line (kept in storage `news:<id>`), sent to a page at hello; null for none. */
  news: { text: string; at: string } | null;
};

/** The newest messages that fit in `budget` bytes of JSON (at least the last one, cut if it must be). */
export function fitMessages(messages: Message[], budget = STATE_BUDGET_BYTES): Message[] {
  const kept: Message[] = [];
  let size = 0;
  for (let i = messages.length - 1; i >= 0; i--) {
    const bytes = Buffer.byteLength(JSON.stringify(messages[i]));
    if (size + bytes > budget) {
      if (kept.length === 0) kept.push({ ...messages[i], text: messages[i].text.slice(0, Math.floor(budget / 4)) });
      break;
    }
    kept.unshift(messages[i]);
    size += bytes;
  }
  return kept;
}

const statusFor: Record<Extract<RunEvent, { type: "error" }>["kind"], Status> = {
  signedOut: "signedOut",
  limit: "limit",
  programEnded: "programEnded",
  programsOff: "programsOff",
  other: "error",
};

export function createTopicAgent(deps: Dependencies) {
  const { storage, log, topic: api } = deps.singularity;
  const clock = deps.clock ?? realClock;
  const topics = new Map<string, Topic>();
  /** The running Claude per topic id (lower-case). */
  const runs = new Map<string, TopicRun>();
  /** Programs that were stopped and may not have exited yet. */
  const exiting = new Set<Promise<void>>();
  /** Topics whose program slot a connector discovery is using. */
  const discovering = new Set<string>();
  /**
   * The claude.ai connectors found per Space (by slug) since the plugin started (R-32). Only a
   * result is kept (M-4): a Space whose discovery failed is looked at again at its next first run.
   * The chosen ones among them are the servers whose reads run without a card (R-35).
   */
  const discoveredSpaces = new Map<string, { name: string; url: string }[]>();
  /** Topics whose run is being started (between the send and the run), so discover{} waits (M-2). */
  const starting = new Set<string>();
  let nextCardID = 1;
  let nextQueueID = 1;

  const errorText = (e: unknown) => (e instanceof Error ? e.message : String(e));
  const store = (key: string, value: unknown) => {
    storage.set(key, value).catch((e: unknown) => log("storage: couldn't save " + key.split(":")[0] + ": " + errorText(e)));
  };
  const unstore = (key: string) => {
    storage.delete(key).catch((e: unknown) => log("storage: couldn't remove " + key.split(":")[0] + ": " + errorText(e)));
  };

  function topicFor(id: string): Topic {
    let topic = topics.get(id);
    if (!topic) {
      topic = {
        id,
        title: "",
        conversation: new ConversationFile(deps.dataFolder + "/topics/" + id, { delayMs: deps.conversationDelayMs }),
        loading: null,
        messages: [],
        session: undefined,
        draft: "",
        scroll: null,
        status: "stopped",
        error: null,
        version: 0,
        lastActivity: clock.now(),
        idleTimer: null,
        stopTimer: null,
        turn: 0,
        pending: null,
        cards: new Map(),
        runningTools: new Map(),
        quiet: null,
        quietSent: false,
        quietCancelled: false,
        quietStart: null,
        quietText: "",
        quietInterrupted: false,
        queued: null,
        quietTimer: null,
        ownerQueue: [],
        sendAfterStop: null,
        ownerStopped: false,
        terminalEvents: new Map(),
        terminalTaken: null,
        news: null,
      };
      topics.set(id, topic);
    }
    return topic;
  }

  /** Reads a topic's saved state once. A failed read is not kept: the next request tries again. */
  function load(topic: Topic): Promise<void> {
    if (topic.loading !== null) return topic.loading;
    const attempt = (async () => {
      topic.messages = await topic.conversation.load();
      const text = async (key: string) => {
        const value = await storage.get(key + ":" + topic.id);
        return typeof value === "string" && value !== "" ? value : undefined;
      };
      topic.session = await text("session");
      topic.draft = (await text("draft")) ?? "";
      topic.scroll = (await text("scroll")) ?? null;
      const news = (await storage.get("news:" + topic.id)) as { text?: unknown; at?: unknown } | undefined;
      topic.news = news && typeof news === "object" && typeof news.text === "string" && news.text !== "" && typeof news.at === "string" && LAST_LOOK.test(news.at)
        ? { text: cleanLine(news.text, 300), at: news.at }
        : null;
    })();
    topic.loading = attempt;
    attempt.catch(() => {
      if (topic.loading === attempt) topic.loading = null;
    });
    return attempt;
  }

  const flush = (topic: Topic) =>
    void topic.conversation.flush().catch((e: unknown) => log("couldn't save a topic's conversation: " + errorText(e)));

  function state(topic: Topic) {
    return {
      topicID: topic.id,
      title: topic.title,
      messages: fitMessages(topic.messages),
      status: topic.status,
      error: topic.error,
      draft: topic.draft,
      scroll: topic.scroll,
      permissions: [...topic.cards.values()].map(({ id, tool, server, summary, input }) => ({ id, tool, server, summary, input })),
      queue: topic.ownerQueue.map(({ id, text }) => ({ id, text })),
      /** A Send now's text waiting for the turn to end (the page's "Sending…" bubble); null for none. */
      sendAfterStop: topic.sendAfterStop,
      /** A connector discovery is using this topic's slot ("Looking for connectors…", M-8). */
      discovering: discovering.has(topic.id),
      version: topic.version,
      sdkVersion: deps.sdkVersion,
    };
  }

  function post(topic: Topic, payload: unknown): void {
    try {
      api.post(topic.id, payload);
    } catch (e) {
      log("couldn't send to a topic's page: " + errorText(e));
    }
  }

  function changed(topic: Topic): void {
    topic.version += 1;
  }

  function postState(topic: Topic): void {
    post(topic, { type: "state", ...state(topic) });
  }

  // ---- Activity and the idle timer ----

  function isIdle(topic: Topic): boolean {
    return topic.status !== "answering" && topic.cards.size === 0 && topic.quiet === null;
  }

  /** Something happened in this topic: the 600 s start again (and only run while it is idle). */
  function touch(topic: Topic): void {
    topic.lastActivity = clock.now();
    if (topic.idleTimer !== null) clock.clearTimeout(topic.idleTimer);
    topic.idleTimer = null;
    if (runs.has(topic.id) && isIdle(topic)) {
      topic.idleTimer = clock.setTimeout(() => {
        topic.idleTimer = null;
        if (runs.has(topic.id) && isIdle(topic)) {
          stopRun(topic);
          changed(topic);
          postState(topic);
        }
      }, IDLE_MS);
    }
  }

  // ---- Cards ----

  function askOwner(topic: Topic, run: () => TopicRun | undefined, card: { tool: string; server: string; summary: string; input: string }, signal: AbortSignal | undefined): Promise<boolean> {
    return new Promise((resolve) => {
      if (signal?.aborted || runs.get(topic.id) !== run()) return resolve(false);
      const id = "card-" + nextCardID++;
      let timer: unknown = null;
      const entry: Card = {
        id,
        ...card,
        settle: (allow, outcome) => {
          if (!topic.cards.has(id)) return;
          topic.cards.delete(id);
          clock.clearTimeout(timer);
          signal?.removeEventListener("abort", onAbort);
          resolve(allow);
          touch(topic);
          changed(topic);
          // The page shows how it ended (its card stays, with the decision); nothing is saved.
          post(topic, { type: "permissionEnded", id, outcome });
          postState(topic);
        },
      };
      const onAbort = () => entry.settle(false, "stopped");
      signal?.addEventListener("abort", onAbort, { once: true });
      timer = clock.setTimeout(() => entry.settle(false, "timedOut"), CARD_TIMEOUT_MS);
      topic.cards.set(id, entry);
      touch(topic);
      changed(topic);
      post(topic, { type: "permission", id, ...card });
      postState(topic);
    });
  }

  function denyCards(topic: Topic): void {
    for (const card of [...topic.cards.values()]) card.settle(false, "stopped");
  }

  // ---- Runs ----

  function settleTools(topic: Topic): void {
    if (topic.runningTools.size === 0) return;
    for (const line of topic.runningTools.values()) {
      line.text += FAILED_SUFFIX;
      line.status = "failed";
    }
    topic.runningTools.clear();
    topic.conversation.update(topic.messages);
  }

  /**
   * A Send now still waiting for the turn's end (it holds the queue and a draft) goes back in front
   * of the queue, so nothing typed is lost when it can't go: Stop, a stop that keeps the queue, a
   * start the app refused.
   */
  function requeueSendNow(topic: Topic): void {
    if (topic.sendAfterStop === null) return;
    if (topic.sendAfterStop !== "") topic.ownerQueue = [{ id: "q-" + nextQueueID++, text: topic.sendAfterStop }, ...topic.ownerQueue];
    topic.sendAfterStop = null;
  }

  /**
   * Ends a topic's run: its cards are denied, and the program is waited for before the next start.
   * The owner's queue is cleared, except with `keepQueue`: a stop the owner caused (Stop, Send now,
   * a message that interrupted a quiet turn) or one after which a message of the owner's goes again.
   */
  function stopRun(topic: Topic, keepQueue = false): void {
    const run = runs.get(topic.id);
    if (keepQueue) requeueSendNow(topic);
    if (topic.stopTimer !== null) clock.clearTimeout(topic.stopTimer);
    topic.stopTimer = null;
    if (topic.idleTimer !== null) clock.clearTimeout(topic.idleTimer);
    topic.idleTimer = null;
    if (topic.quietTimer !== null) clock.clearTimeout(topic.quietTimer);
    topic.quietTimer = null;
    topic.quiet = null;
    topic.quietSent = false;
    topic.terminalTaken = null;
    topic.queued = null;
    topic.sendAfterStop = null;
    topic.ownerStopped = false;
    if (!keepQueue) topic.ownerQueue = [];
    if (!run) return;
    runs.delete(topic.id);
    run.end();
    const exited = run.exited;
    exiting.add(exited);
    void exited.then(() => exiting.delete(exited));
    // A slot is free: terminal events waiting for one may go. Not now: the caller may still be
    // changing things (New Chat forgets the session after this, a start takes the slot at once).
    queueMicrotask(drainAllTerminalEvents);
    denyCards(topic);
    settleTools(topic);
    if (topic.status === "answering" || topic.status === "ready") topic.status = "stopped";
    topic.pending = null;
    flush(topic);
  }

  /** The least recently used run that isn't answering and has no card waiting. */
  function leastRecentlyUsedIdle(): Topic | null {
    let best: Topic | null = null;
    for (const id of runs.keys()) {
      const topic = topics.get(id);
      if (topic && isIdle(topic) && (best === null || topic.lastActivity < best.lastActivity)) best = topic;
    }
    return best;
  }

  /** The least recently used run in a quiet turn with no message of the owner's waiting on it. */
  function leastRecentlyUsedQuiet(): Topic | null {
    let best: Topic | null = null;
    for (const id of runs.keys()) {
      const topic = topics.get(id);
      if (topic && topic.quiet !== null && topic.queued === null && topic.status !== "answering"
          && (best === null || topic.lastActivity < best.lastActivity)) best = topic;
    }
    return best;
  }

  /**
   * Starts the topic's run (it has none). Asks the app for the topic's context and the door first;
   * returns an error text when it can't start.
   */
  async function startRun(topic: Topic, resume: string | undefined, forOwner = true): Promise<string | null> {
    starting.add(topic.id);
    try {
      return await startRunNow(topic, resume, forOwner);
    } finally {
      starting.delete(topic.id);
    }
  }

  async function startRunNow(topic: Topic, resume: string | undefined, forOwner: boolean): Promise<string | null> {
    const ready = await prepare(topic);
    if (typeof ready === "string") return ready;
    // Before the checks below: an await after them would reopen "started meanwhile".
    const project = await projectText(topic);
    if (runs.has(topic.id)) return null; // started meanwhile
    const room = makeRoom(forOwner);
    if (room !== null) return room;
    // The first run for a Space finds the account's connectors first, in this topic's program slot.
    const slug = typeof ready.context.spaceSlug === "string" ? ready.context.spaceSlug : "";
    if (slug !== "" && !discoveredSpaces.has(slug)) {
      await discover(topic, ready.context, ready.browser);
      if (runs.has(topic.id)) return null;
      const again = makeRoom(forOwner);
      if (again !== null) return again;
    }
    const context = ready.context;
    // Where it reads without a card is the app's to say, path by path (R-40, R-41): only a plain
    // `inside: true` passes; anything else (false, a failure, another shape) asks.
    const cwd = typeof context.cwd === "string" && context.cwd.startsWith("/") ? context.cwd : undefined;
    const inside = async (path: string): Promise<boolean> => {
      if (!api.resolvePath) return false;
      try {
        const answer = await api.resolvePath(topic.id, path);
        return answer !== null && typeof answer === "object" && (answer as { inside?: unknown }).inside === true;
      } catch {
        return false;
      }
    };
    const previousExit = Promise.all([...exiting]);
    let run: TopicRun | undefined;
    const current = () => run;
    run = new TopicRun(
      { spawn: deps.spawn, loadQuery: deps.loadQuery, log },
      {
        topicID: topic.id,
        sdkOptionsFor: () => sdkOptions({ connectors: context.connectors, cwd, browser: ready.browser, resume, projectPrompt: project }),
        resume,
        askOwner: (card, signal) => askOwner(topic, current, card, signal),
        // Read when each call is judged: a discovery may finish later (discover{}).
        // `quiet`: a leave note, a refresh or a terminal turn runs with nobody watching; its door tools are narrowed.
        scope: () => ({ chosenServers: chosenServerNames(discoveredSpaces.get(slug), context.connectors), cwd, inside, quiet: topic.quiet !== null }),
      },
      (event) => {
        if (runs.get(topic.id) === run) onEvent(topic, run!, event);
      },
      previousExit,
    );
    runs.set(topic.id, run);
    return null;
  }

  /**
   * The project's instructions for the system prompt (Task 9F): the CLAUDE.md files that
   * `singularity.topic.projectFiles` gives, through `projectPrompt`. No memory text: Claude Code
   * loads MEMORY.md by itself under ["user"] (spike Q8) and reads the other memory files on demand,
   * which the memory read root allows without a card. Any failure or odd answer is "": the run
   * starts without them.
   */
  async function projectText(topic: Topic): Promise<string> {
    if (!api.projectFiles) return "";
    try {
      const answer = await api.projectFiles(topic.id);
      if (!answer?.ok || !Array.isArray(answer.files)) return "";
      return projectPrompt(answer.files, false);
    } catch (e) {
      log("couldn't read the project's files: " + errorText(e));
      return "";
    }
  }

  /** The topic's context and the door, or the text that says why the agent can't start. */
  async function prepare(topic: Topic): Promise<{ context: Record<string, any>; browser: BrowserServer } | string> {
    let context: Answer;
    try {
      context = await api.context(topic.id);
    } catch (e) {
      return "The topic agent couldn't read this topic: " + errorText(e);
    }
    if (!context?.ok || typeof context.context !== "object" || context.context === null) {
      return "The topic agent can't work here: " + cleanLine(String(context?.error ?? "no answer"), 200) + ".";
    }
    let browser: BrowserServer | null = null;
    try {
      browser = (await deps.singularity.browser?.server()) ?? null;
    } catch (e) {
      log("couldn't get the browser's tools: " + errorText(e));
    }
    // Without the door there is no stdio server, and then the connector allow-list lets nothing through.
    if (!browser) return "The topic agent can't start: Singularity's tools for it aren't available.";
    return { context: context.context, browser };
  }

  /**
   * Room for one more program: the least recently used idle run is stopped, or the text of a refusal.
   * For the owner's message (`forOwner`), a run that is only in a quiet turn counts as idle too: the
   * owner comes first. A quiet turn never stops another one.
   */
  function makeRoom(forOwner = false): string | null {
    if (runs.size + discovering.size < MAX_RUNS) return null;
    const oldest = leastRecentlyUsedIdle() ?? (forOwner ? leastRecentlyUsedQuiet() : null);
    if (!oldest) return "Six topic agents are busy. Try again when one of them is done.";
    if (oldest.quiet === "terminal") restoreTerminalEvents(oldest);
    stopRun(oldest);
    changed(oldest);
    postState(oldest);
    return null;
  }

  /**
   * Finds the claude.ai connectors of the topic's Space account (R-32) and reports them to the app.
   * Uses the topic's program slot, so the topic must have no run. Resolves with the list, or null.
   */
  async function discover(topic: Topic, context: Record<string, any>, browser: BrowserServer): Promise<{ name: string; url: string }[] | null> {
    discovering.add(topic.id);
    changed(topic);
    postState(topic);
    try {
      // Programs just stopped (to make room, or this topic's last) must be gone first.
      await Promise.race([Promise.all([...exiting]), new Promise((resolve) => setTimeout(resolve, 5000))]);
      const { connectors: list, exited } = await discoverConnectors(
        { spawn: deps.spawn, loadQuery: deps.loadQuery, log },
        { topicID: topic.id, cwd: typeof context.cwd === "string" ? context.cwd : undefined, browser },
      );
      // A program slower to exit than the wait still holds the slot (M-3).
      exiting.add(exited);
      void exited.then(() => exiting.delete(exited));
      if (list !== null) {
        const slug = typeof context.spaceSlug === "string" ? context.spaceSlug : "";
        if (slug !== "") discoveredSpaces.set(slug, list);
        try {
          const answer = await api.reportConnectors(topic.id, list);
          if (!answer?.ok) log("the app didn't keep the reported connectors");
        } catch (e) {
          log("couldn't report the connectors: " + errorText(e));
        }
      }
      return list;
    } finally {
      discovering.delete(topic.id);
      changed(topic);
      postState(topic);
    }
  }

  function onEvent(topic: Topic, run: TopicRun, event: RunEvent): void {
    topic.lastActivity = clock.now();
    if (topic.quiet !== null && event.type !== "session") return onQuietEvent(topic, event);
    switch (event.type) {
      case "text": {
        const last = topic.messages.at(-1);
        if (last && last.role === "assistant" && !last.stale && !last.tools?.length) {
          topic.messages[topic.messages.length - 1] = { ...last, text: last.text + event.delta };
        } else topic.messages.push({ role: "assistant", text: event.delta });
        topic.conversation.update(topic.messages);
        changed(topic);
        post(topic, { type: "delta", text: event.delta, version: topic.version });
        return;
      }
      case "tool": {
        let line = topic.runningTools.get(event.id);
        if (line) {
          line.status = event.status;
          if (event.tabID !== undefined && event.status === "done") line.tabID = event.tabID;
          if (event.status !== "running") topic.runningTools.delete(event.id);
        } else {
          line = { text: event.name, status: event.status };
          if (event.tabID !== undefined && event.status === "done") line.tabID = event.tabID;
          if (event.status === "running") topic.runningTools.set(event.id, line);
          const last = topic.messages.at(-1);
          if (last && last.role === "assistant" && !last.stale) topic.messages[topic.messages.length - 1] = { ...last, tools: [...(last.tools ?? []), line] };
          else topic.messages.push({ role: "assistant", text: "", tools: [line] });
        }
        topic.conversation.update(topic.messages);
        break;
      }
      case "done":
        settleTools(topic);
        if (topic.stopTimer !== null) clock.clearTimeout(topic.stopTimer);
        topic.stopTimer = null;
        topic.pending = null;
        if (topic.status === "answering") topic.status = "ready";
        flush(topic);
        touch(topic);
        afterOwnerTurn(topic);
        // Terminal events that waited for this turn go, unless a message of the owner's just went;
        // then any topic's (a turn ended, so an idle run may make room for one).
        drainTerminalEvents(topic);
        drainAllTerminalEvents();
        break;
      case "session":
        if (event.id !== topic.session) {
          topic.session = event.id;
          store("session:" + topic.id, event.id);
        }
        return;
      case "error": {
        const pending = topic.pending;
        // The run ended itself; take it out (its cards are denied, its program waited for). The
        // queue stays only when the message goes again in a new conversation (it then follows).
        stopRun(topic, event.resumeFailed === true && pending !== null);
        if (event.resumeFailed) {
          // The earlier conversation can't be continued: keep what the owner saw, greyed out,
          // forget the session, and send the message again in a new conversation.
          topic.messages = markStale(topic.messages);
          topic.session = undefined;
          topic.terminalEvents.clear();
          unstore("session:" + topic.id);
          topic.conversation.update(topic.messages);
          flush(topic);
          if (pending !== null) {
            if (pending !== "") topic.messages.push({ role: "user", text: pending });
            void sendNow(topic, pending);
            break;
          }
          topic.status = "stopped";
          break;
        }
        topic.status = statusFor[event.kind];
        topic.error = event.kind === "other" ? cleanLine(event.message, 2000) : null;
        log("topic agent error: " + event.kind);
        break;
      }
    }
    changed(topic);
    postState(topic);
  }

  // ---- Quiet turns ----

  const isoNow = () => new Date(clock.now()).toISOString().replace(/\.\d{3}Z$/, "Z");

  /** A quiet turn's text, tools, end and errors: nothing of it goes into the messages. */
  function onQuietEvent(topic: Topic, event: RunEvent): void {
    switch (event.type) {
      case "text":
        if (topic.quietText.length < 4000) topic.quietText += event.delta;
        return;
      case "tool":
        // Only the text after the last tool call is the reply ("Let me check…" before one isn't).
        topic.quietText = "";
        return;
      case "done":
        endQuiet(topic);
        return;
      case "error": {
        const queued = topic.queued;
        // A terminal turn's events end here (not retried: a signed-out account would fail forever),
        // so they are not lost silently: a fixed news line says that something happened.
        const taken = topic.terminalTaken;
        if (taken !== null && taken.size > 0) noteTerminalsUnread(topic, [...taken.values()]);
        // The run ended itself (stopRun also ends the quiet turn). The owner asked nothing, so no
        // error is shown; a session that can't be continued shows at the owner's next message.
        // A message of the owner's waiting on it goes in a new run, and the queue after it.
        stopRun(topic, queued !== null);
        log("a quiet turn ended with an error: " + event.kind);
        if (queued !== null) void sendQueued(topic, queued);
        else {
          changed(topic);
          postState(topic);
        }
        return;
      }
    }
  }

  /** The quiet turn ended: its news line goes to the page, and a waiting message of the owner's goes. */
  function endQuiet(topic: Topic): void {
    const kind = topic.quiet;
    const text = topic.quietText;
    const interrupted = topic.quietInterrupted;
    const queued = topic.queued;
    if (topic.quietTimer !== null) clock.clearTimeout(topic.quietTimer);
    topic.quietTimer = null;
    topic.quiet = null;
    topic.quietSent = false;
    topic.quietText = "";
    topic.quietInterrupted = false;
    topic.queued = null;
    topic.terminalTaken = null;
    if ((kind === "entered" || kind === "terminal") && !interrupted) {
      const line = cleanLine(text, 300);
      if (line !== "" && line !== "-") setNews(topic, { text: line, at: isoNow() });
    }
    if (queued !== null) runs.get(topic.id)?.send(queued);
    touch(topic);
    // A turn ended: terminal events waiting (this topic's first, not while the owner's message goes;
    // then any topic's, which may take this run's slot if it is the least recently used idle one).
    drainTerminalEvents(topic);
    drainAllTerminalEvents();
  }

  /** The owner's message, already in the list, goes now (in a new run when it must). */
  async function sendQueued(topic: Topic, text: string): Promise<void> {
    const refused = await sendNow(topic, text);
    if (refused !== null) {
      topic.status = "error";
      topic.error = refused;
      changed(topic);
      postState(topic);
    }
  }

  // ---- The owner's queue and Send now ----

  /** The owner's texts as one message: the empty ones left out, the rest joined by blank lines. */
  const joinTexts = (texts: string[]) => texts.filter((text) => text !== "").join("\n\n");

  /**
   * The owner's message goes now: shown, saved, then sent (in a new run when it must). A run that
   * can't start sends nothing: the text goes back to the front of the queue, and the page is told why.
   */
  function sendOwnerText(topic: Topic, text: string): void {
    topic.messages.push({ role: "user", text });
    topic.conversation.update(topic.messages);
    flush(topic);
    changed(topic);
    void sendNow(topic, text).then((refused) => {
      if (refused === null) return;
      topic.ownerQueue = [{ id: "q-" + nextQueueID++, text }, ...topic.ownerQueue];
      topic.status = "error";
      topic.error = refused;
      changed(topic);
      postState(topic);
    });
  }

  /**
   * An owner turn ended (`done`): Send now's text goes, if there is one; else, unless Stop ended the
   * turn, the queue goes as one message. After Stop nothing goes and the queue stays.
   */
  function afterOwnerTurn(topic: Topic): void {
    const after = topic.sendAfterStop;
    const stopped = topic.ownerStopped;
    topic.sendAfterStop = null;
    topic.ownerStopped = false;
    if (after !== null) return sendOwnerText(topic, after);
    if (stopped || topic.ownerQueue.length === 0) return;
    const text = joinTexts(topic.ownerQueue.map((q) => q.text));
    topic.ownerQueue = [];
    if (text !== "") sendOwnerText(topic, text);
  }

  /**
   * Interrupts the owner turn being answered; `onNoEnd` runs when it hasn't ended `STOP_WAIT_MS`
   * later (still answering, the same turn).
   */
  function interruptOwnerTurn(topic: Topic, run: TopicRun, onNoEnd: () => void): void {
    run.interrupt();
    const stopped = topic.turn;
    if (topic.stopTimer !== null) clock.clearTimeout(topic.stopTimer);
    topic.stopTimer = clock.setTimeout(() => {
      topic.stopTimer = null;
      if (topic.status !== "answering" || topic.turn !== stopped) return;
      onNoEnd();
    }, STOP_WAIT_MS);
  }

  /** The owner sent while a quiet turn runs: it is interrupted, and the message goes when it ended. */
  function interruptQuiet(topic: Topic, text: string): void {
    topic.status = "answering";
    topic.error = null;
    topic.pending = text;
    topic.turn += 1;
    const mine = topic.turn;
    topic.queued = text;
    topic.quietInterrupted = true;
    // A terminal turn's events go again after the owner's turn.
    restoreTerminalEvents(topic);
    touch(topic);
    denyCards(topic);
    runs.get(topic.id)?.interrupt();
    if (topic.quietTimer !== null) clock.clearTimeout(topic.quietTimer);
    topic.quietTimer = clock.setTimeout(() => {
      topic.quietTimer = null;
      if (topic.turn !== mine || topic.queued === null) return;
      log("no end of a quiet turn after its interrupt; stopping the run");
      const queued = topic.queued;
      stopRun(topic, true);
      void sendQueued(topic, queued);
    }, STOP_WAIT_MS);
  }

  /**
   * Starts a quiet turn: the run (resuming the topic's session) when there is none, then the prompt.
   * `prompt` is asked for only when it is sent (a terminal turn takes its events then); null sends
   * nothing and ends the quiet turn.
   */
  function quietTurn(topic: Topic, kind: QuietKind, prompt: () => string | null): void {
    topic.quiet = kind;
    topic.terminalTaken = null;
    topic.quietSent = false;
    topic.quietCancelled = false;
    topic.quietText = "";
    topic.quietInterrupted = false;
    topic.queued = null;
    topic.turn += 1;
    const mine = topic.turn;
    touch(topic);
    const start = (async () => {
      if (!runs.has(topic.id)) {
        const refused = await startRun(topic, topic.session, false);
        if (topic.turn !== mine) {
          // New Chat came while the run was starting.
          if (topic.status !== "answering") stopRun(topic);
          return;
        }
        if (refused !== null) {
          log("a quiet turn couldn't start");
          topic.quiet = null;
          touch(topic);
          return;
        }
      }
      if (topic.quietCancelled || topic.quiet !== kind || !runs.has(topic.id)) {
        // The owner's message goes instead (it waits for this start).
        topic.quiet = null;
        touch(topic);
        return;
      }
      const text = prompt();
      if (text === null) {
        topic.quiet = null;
        touch(topic);
        return;
      }
      topic.quietSent = true;
      runs.get(topic.id)!.send(text);
    })();
    topic.quietStart = start;
    void start.finally(() => {
      if (topic.quietStart === start) topic.quietStart = null;
    });
  }

  /** Sets or clears the topic's news line: kept in storage (a page opened later gets it at hello) and posted. */
  function setNews(topic: Topic, news: { text: string; at: string } | null): void {
    topic.news = news;
    if (news === null) {
      unstore("news:" + topic.id);
      post(topic, { type: "news", text: null });
    } else {
      store("news:" + topic.id, news);
      post(topic, { type: "news", ...news });
    }
  }

  /**
   * Terminal events no turn will report: the news line says so in fixed words. "Waiting for you"
   * wins, also over a "finished" line already shown.
   */
  function noteTerminalsUnread(topic: Topic, states: TerminalState[]): void {
    const needsYou = states.includes("needs_you");
    if (!needsYou && topic.news?.text === TERMINAL_NEEDS_YOU_NEWS) return;
    setNews(topic, { text: needsYou ? TERMINAL_NEEDS_YOU_NEWS : TERMINAL_DONE_NEWS, at: isoNow() });
  }

  /**
   * The terminal turn under way won't report (the owner interrupted it, or its run makes room for
   * the owner's): the events it took wait again, in front, unless a newer state came for the tab.
   */
  function restoreTerminalEvents(topic: Topic): void {
    const taken = topic.terminalTaken;
    topic.terminalTaken = null;
    if (taken === null || topic.session === undefined) return;
    // Taken first; a tab that came again meanwhile keeps its newer state.
    const ordered = new Map<string, TerminalState>();
    for (const tabID of [...taken.keys(), ...topic.terminalEvents.keys()]) {
      if (!ordered.has(tabID)) ordered.set(tabID, topic.terminalEvents.get(tabID) ?? taken.get(tabID)!);
    }
    topic.terminalEvents = ordered;
  }

  /**
   * May a quiet turn start in this topic now? Only with a conversation to continue, nothing going on
   * (no turn, quiet turn, card, discovery or start), and a slot that stops no busy run.
   */
  function mayStartQuiet(topic: Topic): boolean {
    if (topic.session === undefined) return false;
    if (topic.status === "answering" || topic.quiet !== null || topic.cards.size > 0) return false;
    if (discovering.has(topic.id) || starting.has(topic.id)) return false;
    if (!runs.has(topic.id) && runs.size + discovering.size >= MAX_RUNS && leastRecentlyUsedIdle() === null) return false;
    return true;
  }

  /**
   * The topic's waiting terminal events go as one quiet turn (TERMINAL_PROMPT), when one may start.
   * They leave the map only as the prompt is sent, so a turn that never got to send keeps them.
   */
  function drainTerminalEvents(topic: Topic): void {
    if (topic.terminalEvents.size === 0 || !mayStartQuiet(topic)) return;
    quietTurn(topic, "terminal", () => {
      if (topic.terminalEvents.size === 0) return null;
      const events = [...topic.terminalEvents].map(([tabID, state]) => ({ tabID, state }));
      topic.terminalTaken = new Map(topic.terminalEvents);
      topic.terminalEvents = new Map();
      return TERMINAL_PROMPT(events);
    });
  }

  function drainAllTerminalEvents(): void {
    for (const topic of topics.values()) drainTerminalEvents(topic);
  }

  /**
   * The app's event: the owner left the topic or came back to it, or one of its terminals finished
   * or needs the owner (`terminal`, with `{ tabID, state }`).
   */
  async function topicEvent(event: unknown): Promise<void> {
    if (event === null || typeof event !== "object") return;
    const { topicID, kind, lastLook, terminal } = event as Record<string, unknown>;
    if (typeof topicID !== "string" || !TOPIC_TAB.test("topic:" + topicID)) return;
    if (kind !== "left" && kind !== "entered" && kind !== "terminal") return;
    let heard: { tabID: string; state: TerminalState } | null = null;
    if (kind === "terminal") {
      if (terminal === null || typeof terminal !== "object") return;
      const { tabID, state } = terminal as Record<string, unknown>;
      if (typeof tabID !== "string" || !TAB_ID.test(tabID)) return;
      if (state !== "done" && state !== "needs_you") return;
      heard = { tabID: tabID.toLowerCase(), state };
    }
    const topic = topicFor(topicID.toLowerCase());
    try {
      await load(topic);
    } catch (e) {
      log("couldn't read a topic for its event: " + errorText(e));
      return;
    }
    if (heard !== null) {
      // Kept only for a conversation to continue; then it goes now or when the topic is free.
      // Without one no turn runs, so a fixed news line keeps the done from being lost.
      if (topic.session === undefined) {
        noteTerminalsUnread(topic, [heard.state]);
        return;
      }
      topic.terminalEvents.set(heard.tabID, heard.state);
      drainTerminalEvents(topic);
      return;
    }
    // When the owner last looked: the app's, else the one kept from an earlier left.
    const look = typeof lastLook === "string" && LAST_LOOK.test(lastLook) ? lastLook : (topic.conversation.lastLook ?? null);
    if (kind === "left") {
      topic.conversation.setLastLook(isoNow(), topic.messages);
      flush(topic);
      setNews(topic, null);
    }
    if (!mayStartQuiet(topic)) return;
    const prompt = kind === "left" ? LEAVE_PROMPT : REFRESH_PROMPT(look);
    quietTurn(topic, kind, () => prompt);
  }

  /** Sends `text` in the topic's run, starting one (resuming its session) when it has none. */
  async function sendNow(topic: Topic, text: string): Promise<string | null> {
    topic.status = "answering";
    topic.error = null;
    topic.ownerStopped = false;
    topic.pending = text;
    topic.turn += 1;
    const mine = topic.turn;
    touch(topic);
    if (!runs.has(topic.id)) {
      const refused = await startRun(topic, topic.session);
      if (topic.turn !== mine) {
        // New Chat came while the run was starting: it goes again, unused.
        if (topic.status !== "answering") stopRun(topic);
        return null;
      }
      if (refused !== null) {
        topic.status = "stopped";
        topic.pending = null;
        // A Send now made while the run was starting waits in the queue, not as "Sending…".
        requeueSendNow(topic);
        // The message wasn't sent: it leaves the list again (the page keeps it as a draft).
        const last = topic.messages.at(-1);
        if (last && last.role === "user" && last.text === text) topic.messages.pop();
        topic.conversation.update(topic.messages);
        flush(topic);
        changed(topic);
        postState(topic);
        return refused;
      }
    }
    runs.get(topic.id)?.send(text);
    return null;
  }

  /** Reads the topic's title from the app (topic.context); true when it changed. */
  async function readTitle(topic: Topic): Promise<boolean> {
    try {
      const answer = await api.context(topic.id);
      const title = answer?.ok && typeof answer.context?.title === "string" ? cleanLine(answer.context.title, 200) : null;
      if (title === null || title === topic.title) return false;
      topic.title = title;
      return true;
    } catch {
      return false;
    }
  }

  // ---- The strip's cards ----

  async function sendCards(topic: Topic, items?: unknown[]): Promise<void> {
    let list = items;
    if (list === undefined) {
      try {
        const answer = await api.items(topic.id);
        if (!answer?.ok || !Array.isArray(answer.items)) return;
        list = answer.items;
      } catch (e) {
        log("couldn't read a topic's strip: " + errorText(e));
        return;
      }
    }
    post(topic, { type: "cards", items: list });
    await Promise.all(
      list.map(async (item: any) => {
        if (typeof item?.tabID !== "string") return;
        try {
          const answer = await api.card(item.tabID);
          if (answer?.ok && answer.card) post(topic, { type: "card", tabID: item.tabID, data: answer.card });
        } catch (e) {
          log("couldn't read a card: " + errorText(e));
        }
      }),
    );
  }

  // ---- The page's messages ----

  /**
   * The owner's message while no turn is answered: anything queued (kept after Stop) goes with it,
   * as one message. During a quiet turn it interrupts that turn and goes when it ended.
   */
  async function sendFresh(topic: Topic, draft: string): Promise<unknown> {
    const text = joinTexts([...topic.ownerQueue.map((q) => q.text), draft]);
    if (text.length > MAX_TEXT_LENGTH) return { error: "That message is too long." };
    const kept = topic.ownerQueue;
    topic.ownerQueue = [];
    topic.messages.push({ role: "user", text });
    topic.conversation.update(topic.messages);
    // Saved now: a quit right after sending must not lose it (Claude's session has it).
    flush(topic);
    changed(topic);
    if (topic.quiet !== null && runs.has(topic.id)) {
      // The owner comes first: the quiet turn is interrupted, then this goes.
      interruptQuiet(topic, text);
      return state(topic);
    }
    const refused = await sendNow(topic, text);
    if (refused !== null) {
      // Nothing went: the queued messages stay queued, in order (the page keeps the draft).
      topic.ownerQueue = [...kept, ...topic.ownerQueue];
      changed(topic);
      return { error: refused };
    }
    return state(topic);
  }

  async function handle(tabID: unknown, payload: unknown): Promise<unknown> {
    const match = typeof tabID === "string" ? TOPIC_TAB.exec(tabID) : null;
    if (!match || payload === null || typeof payload !== "object") return { error: "unknown request" };
    const topic = topicFor(match[1].toLowerCase());
    const message = payload as Record<string, unknown>;
    await load(topic);
    switch (message.type) {
      case "hello":
        await readTitle(topic);
        void sendCards(topic);
        // The news line a quiet turn left, also while this page didn't exist.
        if (topic.news !== null) post(topic, { type: "news", ...topic.news });
        return state(topic);

      case "send": {
        if (typeof message.text !== "string") return { error: "unknown request" };
        const text = message.text.trim();
        if (text === "") return { error: "There's nothing to send." };
        if (text.length > MAX_TEXT_LENGTH) return { error: "That message is too long." };
        // A quiet turn whose run is still starting gives way; this message then goes as usual.
        if (topic.quiet !== null && !topic.quietSent && topic.quietStart !== null) {
          topic.quietCancelled = true;
          await topic.quietStart;
        }
        if (topic.status === "answering") {
          // It waits for the turn to end (a card waiting, or a quiet turn's waiting message, too).
          if (joinTexts([...topic.ownerQueue.map((q) => q.text), text]).length > MAX_TEXT_LENGTH) {
            return { error: "The queue is full. Send it now, or wait." };
          }
          topic.ownerQueue.push({ id: "q-" + nextQueueID++, text });
          touch(topic);
          changed(topic);
          return state(topic);
        }
        // A page's discover{} is using this topic's program slot (M-2).
        if (discovering.has(topic.id)) return { error: "Looking for the account's connectors; send again in a moment." };
        return await sendFresh(topic, text);
      }

      case "sendNow": {
        if (typeof message.text !== "string") return { error: "unknown request" };
        const draft = message.text.trim();
        if (draft.length > MAX_TEXT_LENGTH) return { error: "That message is too long." };
        if (topic.quiet !== null && !topic.quietSent && topic.quietStart !== null) {
          topic.quietCancelled = true;
          await topic.quietStart;
        }
        // A Send now already waiting for the turn's end goes first, in the same message.
        const text = joinTexts([topic.sendAfterStop ?? "", ...topic.ownerQueue.map((q) => q.text), draft]);
        if (text === "") return { error: "There's nothing to send." };
        if (text.length > MAX_TEXT_LENGTH) return { error: "That message is too long." };
        if (topic.status !== "answering") {
          if (discovering.has(topic.id)) return { error: "Looking for the account's connectors; send again in a moment." };
          // A Send now left from an earlier turn goes in front of the queue, so it is sent too.
          requeueSendNow(topic);
          return await sendFresh(topic, draft);
        }
        // The owner's message waiting on an interrupted quiet turn (which ends at once, or is stopped
        // after 5 s) takes this along, as one message.
        const merged = topic.queued !== null ? topic.queued + "\n\n" + text : null;
        if (merged !== null && merged.length > MAX_TEXT_LENGTH) return { error: "That message is too long." };
        topic.ownerQueue = [];
        denyCards(topic);
        if (merged !== null) {
          const last = topic.messages.at(-1);
          if (last && last.role === "user" && last.text === topic.queued) topic.messages[topic.messages.length - 1] = { ...last, text: merged };
          topic.conversation.update(topic.messages);
          flush(topic);
          topic.queued = merged;
          topic.pending = merged;
          changed(topic);
          return state(topic);
        }
        topic.sendAfterStop = text;
        const run = runs.get(topic.id);
        if (run) {
          interruptOwnerTurn(topic, run, () => {
            log("no end of the answer after Send now; stopping the run");
            const after = topic.sendAfterStop;
            topic.sendAfterStop = null; // it goes now, not back to the queue
            stopRun(topic, true);
            if (after !== null) sendOwnerText(topic, after);
            else {
              changed(topic);
              postState(topic);
            }
          });
        }
        changed(topic);
        return state(topic);
      }

      case "unqueue": {
        if (typeof message.id !== "string") return { error: "unknown request" };
        const index = topic.ownerQueue.findIndex((q) => q.id === message.id);
        if (index < 0) return { error: "That message already went." };
        topic.ownerQueue.splice(index, 1);
        changed(topic);
        return state(topic);
      }

      case "stop": {
        const run = runs.get(topic.id);
        denyCards(topic);
        if (topic.queued !== null) {
          // The owner's message hadn't gone yet (a quiet turn was ending): it doesn't go.
          topic.queued = null;
          topic.pending = null;
          topic.status = run ? "ready" : "stopped";
          changed(topic);
          return state(topic);
        }
        if (run && topic.status === "answering") {
          // Its end sends nothing: the queue stays for the next send. A Send now still waiting goes
          // back into the queue, in front (it was the queue and a draft), so nothing typed is lost.
          topic.ownerStopped = true;
          requeueSendNow(topic);
          // The turn normally ends at once; if it doesn't, the run is stopped (the session stays,
          // and so does the queue).
          interruptOwnerTurn(topic, run, () => {
            log("no end of the answer after Stop; stopping the run");
            stopRun(topic, true);
            changed(topic);
            postState(topic);
          });
        }
        changed(topic);
        return state(topic);
      }

      case "newChat":
        topic.turn += 1;
        stopRun(topic);
        topic.ownerQueue = [];
        topic.status = "stopped";
        topic.error = null;
        topic.messages = [];
        topic.session = undefined;
        topic.terminalEvents.clear();
        setNews(topic, null);
        try {
          await topic.conversation.delete();
          await storage.delete("session:" + topic.id);
        } catch (e) {
          log("New Chat couldn't remove the old conversation: " + errorText(e));
        }
        changed(topic);
        return state(topic);

      case "dismissNews":
        // The owner's ✕ on this page's news line: forgotten, so no later hello shows it again.
        setNews(topic, null);
        return { ok: true };

      case "draft": {
        if (typeof message.text !== "string" || message.text.length > MAX_TEXT_LENGTH) return { error: "unknown request" };
        topic.draft = message.text;
        if (message.text === "") unstore("draft:" + topic.id);
        else store("draft:" + topic.id, message.text);
        return { ok: true };
      }

      case "scroll": {
        const anchor = message.anchor;
        if (anchor !== null && (typeof anchor !== "string" || anchor.length > MAX_ANCHOR_LENGTH)) return { error: "unknown request" };
        topic.scroll = anchor;
        if (anchor === null || anchor === "") unstore("scroll:" + topic.id);
        else store("scroll:" + topic.id, anchor);
        return { ok: true };
      }

      case "stage": {
        if (typeof message.tabID !== "string" || message.tabID.length > 100) return { error: "unknown request" };
        try {
          return await api.stage(topic.id, message.tabID);
        } catch (e) {
          return { ok: false, error: errorText(e) };
        }
      }

      case "discover": {
        // Edit Space asks which connectors the account has (Task 10). Uses this topic's slot.
        const busy = () => runs.has(topic.id) || discovering.has(topic.id) || starting.has(topic.id) || topic.status === "answering";
        if (busy()) return { ok: false, error: "This topic's agent is running; try again when it has stopped." };
        // Held like a start, so a send meanwhile waits for the slot (M-2).
        discovering.add(topic.id);
        let ready: Awaited<ReturnType<typeof prepare>>;
        try {
          ready = await prepare(topic);
        } finally {
          discovering.delete(topic.id);
        }
        if (typeof ready === "string") return { ok: false, error: ready };
        if (busy()) return { ok: false, error: "This topic's agent is running; try again when it has stopped." };
        const room = makeRoom();
        if (room !== null) return { ok: false, error: room };
        const list = await discover(topic, ready.context, ready.browser);
        return list === null ? { ok: false, error: "The connectors couldn't be read." } : { ok: true, connectors: list };
      }

      case "permit": {
        if (typeof message.id !== "string" || typeof message.allow !== "boolean") return { error: "unknown request" };
        const card = topic.cards.get(message.id);
        if (!card) return { error: "That card is no longer waiting." };
        card.settle(message.allow === true, message.allow === true ? "allowed" : "denied");
        return state(topic);
      }

      default:
        return { error: "unknown request" };
    }
  }

  // A strip changed: the page gets the new list and its cards.
  api.onChange?.(({ topicID, items }) => {
    if (typeof topicID !== "string" || !TOPIC_TAB.test("topic:" + topicID)) return;
    const topic = topicFor(topicID.toLowerCase());
    void sendCards(topic, Array.isArray(items) ? items : []);
    // A renamed topic: the page's placeholder follows.
    void readTitle(topic).then((renamed) => {
      if (renamed) {
        changed(topic);
        postState(topic);
      }
    });
  });

  // The owner left a topic or came back to it, or a topic terminal changed: a quiet turn, when one may run.
  api.onEvent?.((event) => void topicEvent(event));

  return { handle, runs, topicEvent };
}

// ---- Wiring (the real thing) ------------------------------------------------------------------

/**
 * Where a page's message goes: the panel's ("panel") to Today (today.ts) when the plugin has the
 * `today` permission, every other one (each topic's page) to the topic agent, as before.
 */
export function routePageMessage(
  tabID: unknown,
  payload: unknown,
  topics: { handle(tabID: unknown, payload: unknown): Promise<unknown> },
  today: { handle(payload: unknown): Promise<unknown> } | null,
): Promise<unknown> {
  return tabID === "panel" && today !== null ? today.handle(payload) : topics.handle(tabID, payload);
}

// Only in Singularity's plugin host does the API have `topic` (a test's stand-in may not).
if ((singularity as any).topic) {
  // Loaded at the first run, so the plugin itself starts quickly.
  const loadQuery = async () => (await import("@anthropic-ai/claude-agent-sdk")).query as unknown as QueryFunction;
  // HOME is the plugin's data folder.
  const dataFolder = process.env.HOME ?? ".";
  const agent = createTopicAgent({
    singularity: singularity as unknown as Dependencies["singularity"],
    spawn: singularity.spawn as unknown as TopicSpawn,
    loadQuery,
    dataFolder,
    sdkVersion: claudeSDKVersion,
  });
  // Today: only with the `today` permission (host.ts leaves `singularity.today` undefined without it).
  const today = (singularity as any).today
    ? createToday({
        singularity: singularity as unknown as TodayDependencies["singularity"],
        spawn: singularity.spawn as unknown as TopicSpawn,
        loadQuery,
        // The SDK's in-process server maker and zod, loaded with the SDK at Today's first start.
        loadKit: async () => ({
          createSdkMcpServer: (await import("@anthropic-ai/claude-agent-sdk")).createSdkMcpServer as (options: any) => unknown,
          z: await import("zod"),
        }),
        dataFolder,
      })
    : null;
  singularity.onPageMessage(({ tabID, payload }: { tabID: string; payload: unknown }) => routePageMessage(tabID, payload, agent, today));
  if (today) (singularity as any).today.onEvent((event: unknown) => void today.event(event));
}
