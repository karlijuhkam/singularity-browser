// Background program of the topic agent. It runs on Singularity's bundled Bun, in a sandbox with
// no network, and keeps one Claude run per topic (provider-topic.ts, TopicRun) in `runs`.
//
// Runs:
// - A run starts with the first message to a topic (never at `hello`, so opening a topic costs no
//   program), resuming the topic's stored session (storage key `session:<topic id>`).
// - It stops after 600 s without activity (a message, a piece of the answer, a card) while no turn
//   is answered and no card waits. Before a 7th run starts, the least recently used idle run is
//   stopped (the app runs at most six topic programs); when all six are busy, the message is refused.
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
//   { type: "draft", text }     { type: "scroll", anchor }   (kept for the page, per topic)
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
// The state: { topicID, title, messages, status, error, draft, scroll, permissions, discovering, version,
// sdkVersion }. `title` is the topic's (topic.context, read at hello and at a strip change);
// `discovering` is true while a connector discovery uses the topic's slot. A tool line may carry
// `tabID`, the topic item it showed, started or opened (provider-topic.ts, tabNamedBy).
// `status`: "stopped" (no run; the next message starts one), "answering", "ready", or an error
// ("signedOut", "limit", "programEnded", "programsOff", "error").
//
// Cards (R-28): a connector call that isn't a read (provider-topic.ts, connectorCallNeedsCard) waits
// for the owner. Only the owning topic's page can answer, once; unanswered after 300 s it is denied;
// stopping a run (Stop, idle, making room, the app ending the program, New Chat) denies its cards.
//
// Kept: in singularity.storage `session:<id>`, `draft:<id>`, `scroll:<id>`; the visible messages in
// <data folder>/topics/<id>/conversation.json (conversation.ts, the Assistant's format and limits).
// Nothing here is secret: the claude program keeps its own sign-in.
import { singularity } from "singularity";
import { ConversationFile, FAILED_SUFFIX, markStale, type Message, type ToolLine } from "./conversation.ts";
import {
  type BrowserServer,
  claudeSDKVersion,
  cleanLine,
  type QueryFunction,
  type RunEvent,
  chosenServerNames,
  discoverConnectors,
  TopicRun,
  type TopicSpawn,
} from "./provider-topic.ts";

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
      /** R-37: where an absolute path really points, resolved by the app (symlinks followed). */
      resolvePath?(topicID: string, path: string): Promise<Answer>;
      reportConnectors(topicID: string, list: { name: string; url: string }[]): Promise<Answer>;
      onChange?(handler: (change: { topicID: string; items: unknown[] }) => void): void;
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
    return topic.status !== "answering" && topic.cards.size === 0;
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

  /** Ends a topic's run: its cards are denied, and the program is waited for before the next start. */
  function stopRun(topic: Topic): void {
    const run = runs.get(topic.id);
    if (topic.stopTimer !== null) clock.clearTimeout(topic.stopTimer);
    topic.stopTimer = null;
    if (topic.idleTimer !== null) clock.clearTimeout(topic.idleTimer);
    topic.idleTimer = null;
    if (!run) return;
    runs.delete(topic.id);
    run.end();
    const exited = run.exited;
    exiting.add(exited);
    void exited.then(() => exiting.delete(exited));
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

  /**
   * Starts the topic's run (it has none). Asks the app for the topic's context and the door first;
   * returns an error text when it can't start.
   */
  async function startRun(topic: Topic, resume: string | undefined): Promise<string | null> {
    starting.add(topic.id);
    try {
      return await startRunNow(topic, resume);
    } finally {
      starting.delete(topic.id);
    }
  }

  async function startRunNow(topic: Topic, resume: string | undefined): Promise<string | null> {
    const ready = await prepare(topic);
    if (typeof ready === "string") return ready;
    if (runs.has(topic.id)) return null; // started meanwhile
    const room = makeRoom();
    if (room !== null) return room;
    // The first run for a Space finds the account's connectors first, in this topic's program slot.
    const slug = typeof ready.context.spaceSlug === "string" ? ready.context.spaceSlug : "";
    if (slug !== "" && !discoveredSpaces.has(slug)) {
      await discover(topic, ready.context, ready.browser);
      if (runs.has(topic.id)) return null;
      const again = makeRoom();
      if (again !== null) return again;
    }
    const context = ready.context;
    // The app resolved these (R-37); paths are resolved by the app at each call too.
    const readRoots = [context.cwd, context.threadsFolder, context.configFolder].filter((r): r is string => typeof r === "string" && r.startsWith("/"));
    const resolve = async (path: string): Promise<string | null> => {
      if (!api.resolvePath) return null;
      try {
        const answer = await api.resolvePath(topic.id, path);
        return answer?.ok === true && typeof answer.path === "string" && answer.path.startsWith("/") ? answer.path : null;
      } catch {
        return null;
      }
    };
    const previousExit = Promise.all([...exiting]);
    let run: TopicRun | undefined;
    const current = () => run;
    run = new TopicRun(
      { spawn: deps.spawn, loadQuery: deps.loadQuery, log },
      {
        topicID: topic.id,
        connectors: context.connectors,
        cwd: typeof context.cwd === "string" ? context.cwd : undefined,
        browser: ready.browser,
        resume,
        askOwner: (card, signal) => askOwner(topic, current, card, signal),
        // Read when each call is judged: a discovery may finish later (discover{}).
        scope: () => ({ chosenServers: chosenServerNames(discoveredSpaces.get(slug), context.connectors), readRoots, resolve }),
      },
      (event) => {
        if (runs.get(topic.id) === run) onEvent(topic, run!, event);
      },
      previousExit,
    );
    runs.set(topic.id, run);
    return null;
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

  /** Room for one more program: the least recently used idle run is stopped, or the text of a refusal. */
  function makeRoom(): string | null {
    if (runs.size + discovering.size < MAX_RUNS) return null;
    const oldest = leastRecentlyUsedIdle();
    if (!oldest) return "Six topic agents are busy. Try again when one of them is done.";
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
        break;
      case "session":
        if (event.id !== topic.session) {
          topic.session = event.id;
          store("session:" + topic.id, event.id);
        }
        return;
      case "error": {
        const pending = topic.pending;
        // The run ended itself; take it out (its cards are denied, its program waited for).
        stopRun(topic);
        if (event.resumeFailed) {
          // The earlier conversation can't be continued: keep what the owner saw, greyed out,
          // forget the session, and send the message again in a new conversation.
          topic.messages = markStale(topic.messages);
          topic.session = undefined;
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

  /** Sends `text` in the topic's run, starting one (resuming its session) when it has none. */
  async function sendNow(topic: Topic, text: string): Promise<string | null> {
    topic.status = "answering";
    topic.error = null;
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
        return state(topic);

      case "send": {
        if (typeof message.text !== "string") return { error: "unknown request" };
        const text = message.text.trim();
        if (text === "") return { error: "There's nothing to send." };
        if (text.length > MAX_TEXT_LENGTH) return { error: "That message is too long." };
        if (topic.status === "answering") return { error: "Wait for the answer, or press Stop." };
        // A page's discover{} is using this topic's program slot (M-2).
        if (discovering.has(topic.id)) return { error: "Looking for the account's connectors; send again in a moment." };
        topic.messages.push({ role: "user", text });
        topic.conversation.update(topic.messages);
        // Saved now: a quit right after sending must not lose it (Claude's session has it).
        flush(topic);
        changed(topic);
        const refused = await sendNow(topic, text);
        if (refused !== null) return { error: refused };
        return state(topic);
      }

      case "stop": {
        const run = runs.get(topic.id);
        denyCards(topic);
        if (run && topic.status === "answering") {
          run.interrupt();
          // The turn normally ends at once; if it doesn't, the run is stopped (the session stays).
          const stopped = topic.turn;
          if (topic.stopTimer !== null) clock.clearTimeout(topic.stopTimer);
          topic.stopTimer = clock.setTimeout(() => {
            topic.stopTimer = null;
            if (topic.status !== "answering" || topic.turn !== stopped) return;
            log("no end of the answer after Stop; stopping the run");
            stopRun(topic);
            changed(topic);
            postState(topic);
          }, STOP_WAIT_MS);
        }
        changed(topic);
        return state(topic);
      }

      case "newChat":
        topic.turn += 1;
        stopRun(topic);
        topic.status = "stopped";
        topic.error = null;
        topic.messages = [];
        topic.session = undefined;
        try {
          await topic.conversation.delete();
          await storage.delete("session:" + topic.id);
        } catch (e) {
          log("New Chat couldn't remove the old conversation: " + errorText(e));
        }
        changed(topic);
        return state(topic);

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

  return { handle, runs };
}

// ---- Wiring (the real thing) ------------------------------------------------------------------

// Only in Singularity's plugin host does the API have `topic` (a test's stand-in may not).
if ((singularity as any).topic) {
  const agent = createTopicAgent({
    singularity: singularity as unknown as Dependencies["singularity"],
    spawn: singularity.spawn as unknown as TopicSpawn,
    // Loaded at the first run, so the plugin itself starts quickly.
    loadQuery: async () => (await import("@anthropic-ai/claude-agent-sdk")).query as unknown as QueryFunction,
    // HOME is the plugin's data folder.
    dataFolder: process.env.HOME ?? ".",
    sdkVersion: claudeSDKVersion,
  });
  singularity.onPageMessage(({ tabID, payload }: { tabID: string; payload: unknown }) => agent.handle(tabID, payload));
}
