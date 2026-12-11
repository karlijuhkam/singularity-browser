// Today's conversation, in the topic agent's background (spec 2026-12-11-today-design.md). One chat
// per day, shown in the plugin's panel page (tabID "panel"; background.ts routes it here), run by
// the same TopicRun as a topic's, with Today's options and decisions (provider-today.ts), untagged
// (the app gives the program no CLAUDE_CONFIG_DIR: the personal account).
//
// Kept: the session per day in storage `today-session:<day key>`; the visible messages in
// <data folder>/today/<day key>.json (conversation.ts). The day key is today.state's: when it
// changes (04:00) the next request ends the run (once idle) and shows that day's conversation.
// Also in storage: `today-pending-ends` (the ended days whose diary end isn't written yet, oldest
// first: { dayKey, reason, day, attempts, at, nextTry? }), `today-ended` (the last 10 day keys whose
// end was written: a second dayEnded for one does nothing), `today-spoke:limit` / `today-spoke:over`
// (the day key the notice was given for: once per day each).
// The app keeps every dayEnded in its today-ended.json until the plugin acknowledges it: once a
// received end is saved in `today-pending-ends` (or was already there, or already written), the
// plugin calls `singularity.today.endsReceived([dayKey])`; until then the app sends it again.
// A pending end is written only when, in its own quiet turn, a diary write for exactly that day's
// file was allowed by the diary rule and its tool result came back without an error. Any other end
// of that turn (it ended without such a write, with an error) is a failed attempt: tried again no
// sooner than 30 minutes later (`nextTry`, kept), at most 3 attempts; an entry older than 7 days is
// dropped (both logged as counts). An interrupted turn (the owner's message, New Chat) waits again
// without counting, unless its write already went through. Its key may be written without a card
// (the diary rule's day keys are the running day's and every pending end's).
//
// The panel sends (every answer is the state, or { error }; closeTopic answers the app's { ok, … }):
//   hello · send {text} · stop · permit {id, allow} · morning {mode: "walk" | "go"} · newChat
//   discover (the personal account's connectors, reported to the app; refused while Today runs)
//   closeTopic {topicID} (→ singularity.today.closeTopic; only a topic Today offered)
// Posted to it (singularity.panel.post): { type: "delta", text, version } (a piece of the answer),
// { type: "state", ...state } after other changes, { type: "permission", id, tool, server, summary,
// input } / { type: "permissionEnded", id, outcome } (cards, as a topic's), and
// { type: "offerClose", topicID, title } (a Close button under Today's message; the title is the
// app's, from facts). The state: { messages, status, error, permissions, queue, day, dayKey,
// discovering, version }.
//
// Close offers: the walk-through prompt tells Today to end its message with a line
// `[[close <topic id>]]` per topic the owner wants closed. The marker is never shown or saved; an id
// that isn't an open topic in facts is dropped. Today closes nothing: the owner presses the button.
//
// The rules are the topic agent's (background.ts), not shared code: the owner's queue (a send while
// a turn is answered waits and goes as one message when it ends; Stop keeps it; New Chat and the run
// ending clear it), cards (300 s, denied when the run stops), the 600 s idle stop, and quiet turns.
// Quiet turns come from the app's events (singularity.today.onEvent → `event`): currentChanged
// ("looks done?"), limit / over (once per day each), dayEnded (the diary's end, in the current run:
// the ended day is in the prompt), advanced by the owner (the news since, then the next item). A
// quiet turn runs only when no turn is answered, no card waits and no start is under way; events
// wait (the latest per kind) until then. Its prompt and tool lines are never shown; its reply (not
// "-") is Today's message in the chat. The owner comes first: a message during a quiet turn
// interrupts it and goes when it ended (after 5 s the run is stopped and it goes in a new one); an
// interrupted limit, over or dayEnded turn waits again. A quiet turn that ends with an error is
// dropped (logged), except a dayEnded (diary end) turn: its pending end stays (above). During a
// quiet turn Today's acting tools (set_plan, advance, end_day) are denied (provider-today.ts): it
// may read facts and write the diary, never change the day. Logs carry kinds and counts, never
// Today's text or facts.
import { ConversationFile, FAILED_SUFFIX, markStale, type Message, type ToolLine } from "./conversation.ts";
import { chosenServerNames, cleanLine, discoverConnectors, type QueryFunction, type RunEvent, TopicRun, type TopicSpawn } from "./provider-topic.ts";
import { serverName } from "./provider-topic.ts";
import {
  ADVANCED_PROMPT, CURRENT_PROMPT, DAY_ENDED_PROMPT, diaryWriteAllowed, LIMIT_PROMPT, makeTodayServer, MORNING_PROMPT, OVER_PROMPT,
  secondBrainServer, TODAY_SERVER, todayDecision, todayOptions,
} from "./provider-today.ts";
export { ADVANCED_PROMPT, CURRENT_PROMPT, DAY_ENDED_PROMPT, LIMIT_PROMPT, MORNING_PROMPT, OVER_PROMPT };

const DAY_KEY = /^\d{4}-\d{2}-\d{2}$/;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MARKER = /[ \t]*\[\[close ([0-9a-fA-F-]{36})\]\][ \t]*\r?\n?/g;
const MAX_TEXT_LENGTH = 100_000;
const STATE_BUDGET_BYTES = 200 * 1024;
export const TODAY_IDLE_MS = 600_000;
const CARD_TIMEOUT_MS = 300_000;
const STOP_WAIT_MS = 5000;

const MORNING_LABEL = { walk: "Walk through", go: "Just go" } as const;

type Clock = { setTimeout(fn: () => void, ms: number): unknown; clearTimeout(handle: unknown): void; now(): number };
const realClock: Clock = {
  setTimeout: (fn, ms) => setTimeout(fn, ms),
  clearTimeout: (handle) => clearTimeout(handle as ReturnType<typeof setTimeout>),
  now: () => Date.now(),
};
type Answer = { ok?: boolean; error?: string; [key: string]: any };

export type TodayDependencies = {
  singularity: {
    storage: { get(key: string): Promise<unknown>; set(key: string, value: unknown): Promise<void>; delete(key: string): Promise<boolean> };
    log(...values: unknown[]): void;
    panel: { post(payload: unknown): void };
    today: {
      facts(): Promise<Answer>;
      state(): Promise<Answer>;
      setPlan(items: unknown[], current?: number | null): Promise<unknown>;
      advance(): Promise<unknown>;
      endDay(): Promise<unknown>;
      reportConnectors(list: { name: string; url: string }[]): Promise<Answer>;
      closeTopic(topicID: string): Promise<Answer>;
      /** The app may forget these ended days: their dayEnded is kept here (or already written). */
      endsReceived(dayKeys: string[]): Promise<Answer>;
    };
  };
  spawn: TopicSpawn;
  loadQuery: () => Promise<QueryFunction>;
  /** The SDK's createSdkMcpServer and zod, loaded at the first start (as `query`). */
  loadKit: () => Promise<{ createSdkMcpServer: (options: any) => unknown; z: unknown }>;
  dataFolder: string;
  clock?: Clock;
  conversationDelayMs?: number;
  /** How long a failed diary end waits before its next attempt (default 30 minutes). */
  endRetryMs?: number;
};

type Status = "stopped" | "answering" | "ready" | "signedOut" | "limit" | "programEnded" | "programsOff" | "error";
type Outcome = "allowed" | "denied" | "timedOut" | "stopped";
type Card = { id: string; tool: string; server: string; summary: string; input: string; settle: (allow: boolean, outcome: Outcome) => void };
/**
 * An app event waiting for (or running as) a quiet turn. `once`: limit, over, dayEnded (waits again
 * when interrupted). `endKey`: a dayEnded's day key (one per day, kind "dayEnded:<key>"). `fresh`:
 * already run again in a new session after a resume failed.
 */
type Quiet = { kind: string; prompt: string; once: boolean; endKey?: string; fresh?: boolean };
type PendingEnd = { dayKey: string; reason: string; day: unknown; attempts: number; at: number; nextTry?: number };
const END_ATTEMPTS = 3;
const END_MAX_AGE_MS = 7 * 24 * 3600 * 1000;
export const END_RETRY_MS = 30 * 60 * 1000;

const statusFor: Record<Extract<RunEvent, { type: "error" }>["kind"], Status> = {
  signedOut: "signedOut", limit: "limit", programEnded: "programEnded", programsOff: "programsOff", other: "error",
};

/** The text with complete close markers taken out and an unfinished one at the end held back. */
function shown(raw: string, final: boolean): string {
  let text = raw.replace(MARKER, "");
  const open = text.lastIndexOf("[[");
  if (!final && open >= 0 && text.indexOf("]]", open) < 0) text = text.slice(0, open);
  return final ? text.trimEnd() : text;
}

export function createToday(deps: TodayDependencies) {
  const { storage, log, panel, today: api } = deps.singularity;
  const clock = deps.clock ?? realClock;
  const endRetryMs = deps.endRetryMs ?? END_RETRY_MS;
  const errorText = (e: unknown) => (e instanceof Error ? e.message : String(e));
  const store = (key: string, value: unknown) => void storage.set(key, value).catch(() => log("storage: couldn't save " + key.split(":")[0]));

  let dayKey: string | null = null;
  let day: unknown = null;
  let connectors: unknown = [];
  let conversation: ConversationFile | null = null;
  let messages: Message[] = [];
  let session: string | undefined;
  let pendingEnds: PendingEnd[] = [];
  let written: string[] = [];
  let endsRead = false;
  let status: Status = "stopped";
  let error: string | null = null;
  let version = 0;
  let run: TopicRun | undefined;
  let exiting: Promise<void> = Promise.resolve();
  let starting = false;
  let discovering = false;
  let discovered: { name: string; url: string }[] | undefined;
  const cards = new Map<string, Card>();
  const runningTools = new Map<string, ToolLine>();
  let queue: { id: string; text: string }[] = [];
  let ownerStopped = false;
  let pending: string | null = null;
  let turn = 0;
  let raw = "";
  let postedLength = 0;
  let turnRaw = "";
  let quiet: Quiet | null = null;
  let quietSent = false;
  let quietCancelled = false;
  let quietStart: Promise<void> | null = null;
  let quietText = "";
  /** The tool calls of the running quiet turn that are a diary write of its own ended day, allowed by the diary rule. */
  const quietDiaryCalls = new Set<string>();
  /** One of those came back without an error: the day's end is written. */
  let quietDiaryDone = false;
  /** A failed diary end waiting for its next try (`nextTry`), by day key. */
  const endTimers = new Map<string, unknown>();
  let queued: string | null = null;
  const waiting: Quiet[] = [];
  const offered = new Map<string, string>();
  let idleTimer: unknown = null;
  let stopTimer: unknown = null;
  let quietTimer: unknown = null;
  let nextID = 1;
  let refreshing: Promise<void> = Promise.resolve();

  // ---- The page ----

  function fit(list: Message[]): Message[] {
    const kept: Message[] = [];
    let size = 0;
    for (let i = list.length - 1; i >= 0; i--) {
      const bytes = Buffer.byteLength(JSON.stringify(list[i]));
      if (size + bytes > STATE_BUDGET_BYTES) break;
      kept.unshift(list[i]);
      size += bytes;
    }
    return kept;
  }

  function state() {
    return {
      messages: fit(messages),
      status,
      error,
      permissions: [...cards.values()].map(({ id, tool, server, summary, input }) => ({ id, tool, server, summary, input })),
      queue: queue.map(({ id, text }) => ({ id, text })),
      day,
      dayKey,
      discovering,
      /** Close buttons Today offered (a reloaded page keeps them): the facts' titles. */
      offers: [...offered].map(([topicID, title]) => ({ topicID, title })),
      version,
    };
  }

  function post(payload: unknown): void {
    try {
      panel.post(payload);
    } catch (e) {
      log("couldn't send to Today's page: " + errorText(e));
    }
  }
  const postState = () => {
    version += 1;
    post({ type: "state", ...state() });
  };
  const save = () => {
    conversation?.update(messages);
    void conversation?.flush().catch(() => log("couldn't save Today's conversation"));
  };

  // ---- The day ----

  /** Reads today.state: the day, the chosen connectors, and the key (a new key switches the conversation once idle). */
  function refresh(): Promise<void> {
    const next = refreshing.then(async () => {
      if (!endsRead) await readEnds();
      let answer: Answer;
      try {
        answer = await api.state();
      } catch (e) {
        log("couldn't read Today's state: " + errorText(e));
        return;
      }
      if (!answer?.ok || typeof answer.dayKey !== "string" || !DAY_KEY.test(answer.dayKey)) return;
      day = answer.day ?? null;
      connectors = Array.isArray(answer.connectors) ? answer.connectors : [];
      if (answer.dayKey === dayKey || (dayKey !== null && !isIdle())) return;
      stopRun();
      dayKey = answer.dayKey;
      conversation = new ConversationFile(deps.dataFolder + "/today", { delayMs: deps.conversationDelayMs, fileName: dayKey + ".json" });
      messages = await conversation.load();
      const stored = await storage.get("today-session:" + dayKey);
      session = typeof stored === "string" && stored !== "" ? stored : undefined;
      queue = [];
      offered.clear();
      status = "stopped";
      error = null;
    });
    refreshing = next.catch(() => {});
    return next;
  }

  // ---- Activity, cards, stopping ----

  const isIdle = () => status !== "answering" && cards.size === 0 && quiet === null;

  function touch(): void {
    if (idleTimer !== null) clock.clearTimeout(idleTimer);
    idleTimer = null;
    if (run && isIdle()) {
      idleTimer = clock.setTimeout(() => {
        idleTimer = null;
        if (run && isIdle()) {
          stopRun();
          postState();
        }
      }, TODAY_IDLE_MS);
    }
  }

  function askOwner(mine: () => TopicRun | undefined, card: Omit<Card, "id" | "settle">, signal: AbortSignal | undefined): Promise<boolean> {
    return new Promise((resolve) => {
      if (signal?.aborted || run !== mine()) return resolve(false);
      const id = "card-" + nextID++;
      let timer: unknown = null;
      const entry: Card = {
        id,
        ...card,
        settle: (allow, outcome) => {
          if (!cards.has(id)) return;
          cards.delete(id);
          clock.clearTimeout(timer);
          signal?.removeEventListener("abort", onAbort);
          resolve(allow);
          touch();
          post({ type: "permissionEnded", id, outcome });
          postState();
          drain();
        },
      };
      const onAbort = () => entry.settle(false, "stopped");
      signal?.addEventListener("abort", onAbort, { once: true });
      timer = clock.setTimeout(() => entry.settle(false, "timedOut"), CARD_TIMEOUT_MS);
      cards.set(id, entry);
      touch();
      post({ type: "permission", id, ...card });
      postState();
    });
  }

  const denyCards = () => {
    for (const card of [...cards.values()]) card.settle(false, "stopped");
  };

  function settleTools(): void {
    for (const line of runningTools.values()) {
      line.text += FAILED_SUFFIX;
      line.status = "failed";
    }
    runningTools.clear();
  }

  /** Ends the run (its cards denied, its program waited for before the next start). The queue goes unless `keepQueue`. */
  function stopRun(keepQueue = false): void {
    for (const timer of [stopTimer, idleTimer, quietTimer]) if (timer !== null) clock.clearTimeout(timer);
    stopTimer = idleTimer = quietTimer = null;
    quiet = null;
    quietSent = false;
    queued = null;
    ownerStopped = false;
    if (!keepQueue) queue = [];
    if (!run) return;
    const ending = run;
    run = undefined;
    ending.end();
    exiting = ending.exited;
    denyCards();
    settleTools();
    if (status === "answering" || status === "ready") status = "stopped";
    pending = null;
    save();
  }

  // ---- Runs ----

  const kit = async () => {
    const loaded = await deps.loadKit();
    return makeTodayServer(loaded, loaded.z, deps.singularity);
  };
  const waitExit = () => Promise.race([exiting, new Promise((resolve) => setTimeout(resolve, 5000))]);

  /** Finds the personal account's claude.ai connectors and reports them to the app; the list, or null. */
  async function discover(): Promise<{ name: string; url: string }[] | null> {
    discovering = true;
    postState();
    try {
      await waitExit();
      const server = await kit();
      let { connectors: list, exited } = await discoverConnectors({ spawn: deps.spawn, loadQuery: deps.loadQuery, log }, { mcpServers: { [TODAY_SERVER]: server } });
      exiting = exited;
      if (list === null) return null;
      // A connector that would share Today's own server name is never Today's.
      const kept = list.filter((c) => serverName(c.name) !== TODAY_SERVER);
      if (kept.length < list.length) log("ignored " + (list.length - kept.length) + " connector named like Today's own server");
      list = kept;
      discovered = list;
      try {
        const answer = await api.reportConnectors(list);
        if (!answer?.ok) log("the app didn't keep Today's connectors");
      } catch (e) {
        log("couldn't report Today's connectors: " + errorText(e));
      }
      return list;
    } catch (e) {
      log("Today's connector discovery failed: " + errorText(e));
      return null;
    } finally {
      discovering = false;
      postState();
    }
  }

  /** Starts Today's run (it has none), after the first discovery of the plugin's life; an error text when it can't. */
  async function startRun(): Promise<string | null> {
    starting = true;
    try {
      if (discovered === undefined) await discover();
      if (run) return null;
      let server: unknown;
      try {
        server = await kit();
      } catch (e) {
        return "Today couldn't load: " + errorText(e);
      }
      if (run) return null;
      const resume = session;
      let current: TopicRun | undefined;
      current = new TopicRun(
        { spawn: deps.spawn, loadQuery: deps.loadQuery, log },
        {
          sdkOptionsFor: () => todayOptions({ connectors, resume, todayServer: server }),
          resume,
          askOwner: (card, signal) => askOwner(() => current, card, signal),
          // Read at each call: the ended day's key may be set after the run started, and a quiet
          // turn may start in a run the owner began.
          decide: async (tool, input, toolUseID) => {
            const brain = secondBrainServer(discovered);
            const running = quiet;
            const verdict = await todayDecision(tool, input, {
              chosenServers: chosenServerNames(discovered, connectors),
              dayKeys: new Set([dayKey, ...pendingEnds.map((p) => p.dayKey)].filter((k): k is string => k !== null)),
              secondBrainServer: brain,
              quiet: running !== null,
            });
            // A dayEnded turn's own diary write: its end counts as written once this call's result is back without an error.
            if (verdict === "allow" && running !== null && running === quiet && running.endKey !== undefined && toolUseID !== undefined
                && diaryWriteAllowed(tool, input, new Set([running.endKey]), brain)) quietDiaryCalls.add(toolUseID);
            return verdict;
          },
        },
        (event) => {
          if (run === current) onRunEvent(event);
        },
        exiting,
      );
      run = current;
      return null;
    } finally {
      starting = false;
    }
  }

  function onRunEvent(event: RunEvent): void {
    if (event.type === "session") {
      if (event.id !== session && dayKey !== null) {
        session = event.id;
        store("today-session:" + dayKey, event.id);
      }
      return;
    }
    if (quiet !== null) return onQuietEvent(event);
    switch (event.type) {
      case "text": {
        raw += event.delta;
        turnRaw += event.delta;
        const visible = shown(raw, false);
        const last = messages.at(-1);
        if (last && last.role === "assistant" && !last.stale && !last.tools?.length && postedLength > 0) messages[messages.length - 1] = { ...last, text: visible };
        else if (visible !== "") messages.push({ role: "assistant", text: visible });
        if (visible.length > postedLength) {
          version += 1;
          post({ type: "delta", text: visible.slice(postedLength), version });
          postedLength = visible.length;
        }
        conversation?.update(messages);
        return;
      }
      case "tool": {
        let line = runningTools.get(event.id);
        if (line) {
          line.status = event.status;
          if (event.status !== "running") runningTools.delete(event.id);
        } else {
          line = { text: event.name, status: event.status };
          if (event.status === "running") runningTools.set(event.id, line);
          const last = messages.at(-1);
          if (last && last.role === "assistant" && !last.stale) messages[messages.length - 1] = { ...last, tools: [...(last.tools ?? []), line] };
          else messages.push({ role: "assistant", text: "", tools: [line] });
        }
        raw = "";
        postedLength = 0;
        conversation?.update(messages);
        break;
      }
      case "done": {
        settleTools();
        const last = messages.at(-1);
        if (last && last.role === "assistant" && raw !== "") messages[messages.length - 1] = { ...last, text: shown(raw, true) };
        void offerCloses(turnRaw);
        raw = turnRaw = "";
        postedLength = 0;
        if (stopTimer !== null) clock.clearTimeout(stopTimer);
        stopTimer = null;
        pending = null;
        if (status === "answering") status = "ready";
        save();
        touch();
        const stopped = ownerStopped;
        ownerStopped = false;
        if (!stopped && queue.length > 0) {
          const text = queue.map((q) => q.text).join("\n\n");
          queue = [];
          postState();
          void ownerTurn(text, text);
          return;
        }
        postState();
        drain();
        return;
      }
      case "error": {
        const again = pending;
        stopRun(event.resumeFailed === true && again !== null);
        if (event.resumeFailed) {
          // The day's earlier conversation can't be continued: keep it greyed out and start anew.
          messages = markStale(messages);
          session = undefined;
          if (dayKey !== null) void storage.delete("today-session:" + dayKey).catch(() => {});
          save();
          if (again !== null) {
            void send(again);
            break;
          }
          status = "stopped";
          break;
        }
        status = statusFor[event.kind];
        error = event.kind === "other" ? cleanLine(event.message, 2000) : null;
        log("Today error: " + event.kind);
        break;
      }
    }
    postState();
  }

  /** The topics a turn's close markers named that are open in facts: each becomes an offerClose post. */
  async function offerCloses(text: string): Promise<void> {
    const ids = [...new Set([...text.matchAll(MARKER)].map((m) => m[1].toLowerCase()))].filter((id) => UUID.test(id));
    if (ids.length === 0) return;
    let facts: Answer;
    try {
      facts = await api.facts();
    } catch {
      return;
    }
    const topics: any[] = Array.isArray(facts?.topics) ? facts.topics : [];
    for (const id of ids) {
      const topic = topics.find((t) => typeof t?.id === "string" && t.id.toLowerCase() === id && t.closed !== true);
      if (!topic || typeof topic.title !== "string") continue;
      const title = cleanLine(topic.title, 200);
      offered.set(id, title);
      post({ type: "offerClose", topicID: id, title });
    }
  }

  // ---- The owner's turns ----

  /** Sends `text` in the run, starting one (resuming the day's session) when there is none. */
  async function send(text: string): Promise<string | null> {
    status = "answering";
    error = null;
    ownerStopped = false;
    pending = text;
    turn += 1;
    const mine = turn;
    touch();
    if (!run) {
      const refused = await startRun();
      if (turn !== mine) return null;
      if (refused !== null) {
        status = "stopped";
        pending = null;
        return refused;
      }
    }
    run?.send(text);
    return null;
  }

  /** The owner's message (`shownText` in the chat, `text` to Claude) goes now; during a quiet turn it interrupts it. */
  async function ownerTurn(shownText: string, text: string): Promise<unknown> {
    messages.push({ role: "user", text: shownText });
    save();
    if (quiet !== null && run) {
      interruptQuiet(text);
      postState();
      return state();
    }
    const refused = await send(text);
    if (refused !== null) {
      const last = messages.at(-1);
      if (last && last.role === "user" && last.text === shownText) messages.pop();
      save();
      error = refused;
      status = "error";
      postState();
      return { error: refused };
    }
    postState();
    return state();
  }

  // ---- Quiet turns ----

  function onQuietEvent(event: RunEvent): void {
    switch (event.type) {
      case "text":
        if (quietText.length < 4000) quietText += event.delta;
        return;
      case "tool":
        quietText = "";
        if (event.status === "done" && quietDiaryCalls.has(event.id)) quietDiaryDone = true;
        return;
      case "done":
        return endQuiet();
      case "error": {
        const waitingText = queued;
        const failed = quiet;
        const wrote = failed?.endKey !== undefined && quietDiaryDone;
        stopRun(waitingText !== null);
        log("a Today quiet turn ended with an error: " + event.kind);
        if (wrote) settleDiaryEnd(failed, true);
        if (waitingText === null) {
          if (failed && event.resumeFailed && !failed.fresh && !wrote) {
            // The day's session can't be continued: forget it and run the turn once in a new one.
            session = undefined;
            if (dayKey !== null) void storage.delete("today-session:" + dayKey).catch(() => {});
            wait({ ...failed, fresh: true }, true);
            postState();
            return drain();
          }
          status = statusFor[event.kind];
          error = event.kind === "other" ? cleanLine(event.message, 2000) : null;
          if (failed?.endKey !== undefined && !wrote) endFailed(failed);
          return postState();
        }
        void send(waitingText).then((refused) => {
          if (refused !== null) {
            status = "error";
            error = refused;
          }
          postState();
        });
        return;
      }
    }
  }

  function endQuiet(): void {
    const text = shown(quietText, true).trim();
    const owner = queued;
    // A diary end is written only if its write went through; else, ended by itself, a failed
    // attempt (an interrupted one waits again).
    settleDiaryEnd(quiet, owner !== null);
    if (quietTimer !== null) clock.clearTimeout(quietTimer);
    quietTimer = null;
    quiet = null;
    quietSent = false;
    quietText = "";
    queued = null;
    // An interrupted turn's reply is dropped (the owner's message is waiting on it).
    if (owner === null && text !== "" && text !== "-") {
      messages.push({ role: "assistant", text: text.slice(0, 4000) });
      save();
    }
    if (owner !== null) run?.send(owner);
    touch();
    postState();
    drain();
  }

  /** The owner sent while a quiet turn runs: interrupted, and the message goes when it ended. */
  function interruptQuiet(text: string): void {
    status = "answering";
    error = null;
    pending = text;
    turn += 1;
    const mine = turn;
    queued = text;
    if (quiet?.once) wait(quiet, true);
    touch();
    denyCards();
    run?.interrupt();
    if (quietTimer !== null) clock.clearTimeout(quietTimer);
    quietTimer = clock.setTimeout(() => {
      quietTimer = null;
      if (turn !== mine || queued === null) return;
      log("no end of a Today quiet turn after its interrupt; stopping the run");
      if (quiet?.endKey !== undefined && quietDiaryDone) settleDiaryEnd(quiet, true);
      const owner = queued;
      stopRun(true);
      void send(owner);
    }, STOP_WAIT_MS);
  }

  // ---- Pending diary ends ----

  const saveEnds = () => {
    store("today-pending-ends", pendingEnds);
    store("today-ended", written);
  };
  /** Saves the pending ends and waits for it; false when storage failed. */
  async function savePendingNow(): Promise<boolean> {
    try {
      await storage.set("today-pending-ends", pendingEnds);
      return true;
    } catch {
      log("storage: couldn't save today-pending-ends");
      return false;
    }
  }
  /** Tells the app it may forget these ended days. */
  const acknowledge = (keys: string[]) => {
    void api.endsReceived(keys).then(
      (answer) => { if (!answer?.ok) log("the app didn't take Today's acknowledgement"); },
      () => log("couldn't acknowledge Today's ended days"),
    );
  };
  const endEvent = (end: PendingEnd): Quiet => ({
    kind: "dayEnded:" + end.dayKey, prompt: DAY_ENDED_PROMPT(end.dayKey, end.reason, end.day), once: true, endKey: end.dayKey,
  });

  /** The pending ends and the written keys, once; each pending end waits for its quiet turn again. */
  async function readEnds(): Promise<void> {
    const [list, done] = await Promise.all([storage.get("today-pending-ends"), storage.get("today-ended")]);
    endsRead = true;
    written = (Array.isArray(done) ? done : typeof done === "string" ? [done] : []).filter((k): k is string => typeof k === "string" && DAY_KEY.test(k)).slice(-10);
    const all = (Array.isArray(list) ? list : []).filter((e: any): e is PendingEnd =>
      e !== null && typeof e === "object" && typeof e.dayKey === "string" && DAY_KEY.test(e.dayKey)
      && typeof e.attempts === "number" && typeof e.at === "number" && typeof e.reason === "string")
      .map((e) => (typeof e.nextTry === "number" && Number.isFinite(e.nextTry) ? e : { ...e, nextTry: undefined }));
    pendingEnds = all.filter((e) => clock.now() - e.at < END_MAX_AGE_MS);
    if (pendingEnds.length < all.length) {
      log("dropped " + (all.length - pendingEnds.length) + " diary ends older than 7 days");
      saveEnds();
    }
    for (const end of pendingEnds) schedule(end);
  }

  /** A pending end waits for its quiet turn now, or from its `nextTry` (a timer) when that is later. */
  function schedule(end: PendingEnd): void {
    const old = endTimers.get(end.dayKey);
    if (old !== undefined) clock.clearTimeout(old);
    endTimers.delete(end.dayKey);
    const delay = (end.nextTry ?? 0) - clock.now();
    if (delay <= 0) return wait(endEvent(end));
    endTimers.set(end.dayKey, clock.setTimeout(() => {
      endTimers.delete(end.dayKey);
      if (!pendingEnds.includes(end)) return;
      wait(endEvent(end));
      postState();
      drain();
    }, delay));
  }

  const unwait = (kind: string) => {
    const index = waiting.findIndex((w) => w.kind === kind);
    if (index >= 0) waiting.splice(index, 1);
  };

  function endWritten(key: string): void {
    pendingEnds = pendingEnds.filter((e) => e.dayKey !== key);
    written = [...written.filter((k) => k !== key), key].slice(-10);
    const timer = endTimers.get(key);
    if (timer !== undefined) clock.clearTimeout(timer);
    endTimers.delete(key);
    unwait("dayEnded:" + key);
    saveEnds();
  }

  /** A diary end's attempt failed: it waits at least `endRetryMs` for the next, at most END_ATTEMPTS in all. */
  function endFailed(failed: Quiet): void {
    const end = pendingEnds.find((e) => e.dayKey === failed.endKey);
    if (!end) return;
    end.attempts += 1;
    unwait(failed.kind);
    if (end.attempts >= END_ATTEMPTS) {
      pendingEnds = pendingEnds.filter((e) => e !== end);
      log("dropped 1 diary end after " + END_ATTEMPTS + " failed attempts");
    } else {
      end.nextTry = clock.now() + endRetryMs;
      log("a diary end wasn't written (attempt " + end.attempts + "); trying again later");
      schedule(end);
    }
    saveEnds();
  }

  /**
   * The quiet turn `q` ended (`interrupted`: by the owner, New Chat or a stop) or failed: if it is a
   * diary end whose own write went through, the end is written (and a copy waiting again goes);
   * else, not interrupted, a failed attempt. Clears the turn's diary bookkeeping.
   */
  function settleDiaryEnd(q: Quiet | null, interrupted: boolean): void {
    const done = quietDiaryDone;
    quietDiaryCalls.clear();
    quietDiaryDone = false;
    if (q?.endKey === undefined) return;
    if (done) endWritten(q.endKey);
    else if (!interrupted) endFailed(q);
  }

  /** An event waits for a quiet turn: the latest per kind (`again`: an interrupted one, in front, unless a newer came). */
  function wait(event: Quiet, again = false): void {
    const index = waiting.findIndex((w) => w.kind === event.kind);
    if (again) {
      if (index < 0) waiting.unshift(event);
      return;
    }
    if (index >= 0) waiting.splice(index, 1);
    waiting.push(event);
  }

  /** The next waiting event goes as a quiet turn, when one may start. */
  function drain(): void {
    if (waiting.length === 0 || !isIdle() || starting || discovering || dayKey === null) return;
    const event = waiting.shift()!;
    quiet = event;
    quietDiaryCalls.clear();
    quietDiaryDone = false;
    quietSent = false;
    quietCancelled = false;
    quietText = "";
    queued = null;
    turn += 1;
    const mine = turn;
    touch();
    const start = (async () => {
      if (!run) {
        const refused = await startRun();
        if (turn !== mine) return;
        if (refused !== null) {
          log("a Today quiet turn couldn't start");
          if (event.once) wait(event, true);
          quiet = null;
          return touch();
        }
      }
      if (quietCancelled || quiet !== event || !run) {
        // The owner's message goes instead; this one waits for its end.
        wait(event, true);
        if (quiet === event) quiet = null;
        return touch();
      }
      quietSent = true;
      run.send(event.prompt);
    })();
    quietStart = start;
    void start.finally(() => {
      if (quietStart === start) quietStart = null;
    });
  }

  /** The app's events (singularity.today.onEvent). */
  async function event(input: unknown): Promise<void> {
    if (input === null || typeof input !== "object") return;
    const e = input as Record<string, unknown>;
    await refresh();
    const minutes = typeof e.activeMinutes === "number" && Number.isFinite(e.activeMinutes) ? Math.max(0, Math.floor(e.activeMinutes)) : 0;
    switch (e.kind) {
      case "currentChanged":
        wait({ kind: "current", prompt: CURRENT_PROMPT, once: false });
        break;
      case "advanced":
        if (e.by === "owner") wait({ kind: "advanced", prompt: ADVANCED_PROMPT, once: false });
        break;
      case "limit":
      case "over": {
        const key = "today-spoke:" + e.kind;
        if (dayKey === null || (await storage.get(key)) === dayKey) return;
        store(key, dayKey);
        wait({ kind: e.kind, prompt: e.kind === "limit" ? LIMIT_PROMPT(minutes) : OVER_PROMPT(minutes), once: true });
        break;
      }
      case "dayEnded": {
        const key = e.dayKey;
        if (typeof key !== "string" || !DAY_KEY.test(key)) break;
        // Already kept or written (the app sends it again until acknowledged): only the acknowledgement.
        if (written.includes(key)) {
          acknowledge([key]);
          break;
        }
        if (pendingEnds.some((p) => p.dayKey === key)) {
          // Kept in memory, but the save may have failed: acknowledged only once it is on disk.
          if (await savePendingNow()) acknowledge([key]);
          break;
        }
        const end: PendingEnd = { dayKey: key, reason: typeof e.reason === "string" ? cleanLine(e.reason, 20) : "", day: e.day ?? null, attempts: 0, at: clock.now() };
        // Kept before its turn: a quit before it runs doesn't lose it. Oldest day first.
        pendingEnds = [...pendingEnds, end].sort((a, b) => a.dayKey.localeCompare(b.dayKey));
        wait(endEvent(end));
        // Acknowledged only once saved: until then the app keeps it and sends it again.
        if (await savePendingNow()) acknowledge([key]);
        break;
      }
    }
    postState();
    drain();
  }

  // ---- The panel's messages ----

  async function handle(payload: unknown): Promise<unknown> {
    if (payload === null || typeof payload !== "object") return { error: "unknown request" };
    const message = payload as Record<string, unknown>;
    await refresh();
    if (dayKey === null) return { error: "Today isn't available." };
    switch (message.type) {
      case "hello":
        // Pending diary ends read at a restart go now, if Today is free.
        drain();
        return state();

      case "send":
      case "morning": {
        let shownText: string;
        let text: string;
        if (message.type === "send") {
          if (typeof message.text !== "string") return { error: "unknown request" };
          shownText = text = message.text.trim();
          if (text === "") return { error: "There's nothing to send." };
        } else {
          if (message.mode !== "walk" && message.mode !== "go") return { error: "unknown request" };
          shownText = MORNING_LABEL[message.mode];
          text = MORNING_PROMPT(message.mode, dayKey);
        }
        if (text.length > MAX_TEXT_LENGTH) return { error: "That message is too long." };
        // A quiet turn whose run is still starting gives way.
        if (quiet !== null && !quietSent && quietStart !== null) {
          quietCancelled = true;
          await quietStart;
        }
        if (status === "answering") {
          if (message.type === "morning") return { error: "Today is answering; try again when it's done." };
          if ([...queue.map((q) => q.text), text].join("\n\n").length > MAX_TEXT_LENGTH) return { error: "The queue is full; wait for the answer." };
          queue.push({ id: "q-" + nextID++, text });
          touch();
          postState();
          return state();
        }
        if (discovering || starting) return { error: "Today is starting; send again in a moment." };
        if (message.type === "send" && queue.length > 0) {
          // Kept after Stop: it goes with this message.
          shownText = text = [...queue.map((q) => q.text), text].join("\n\n");
          queue = [];
        }
        return await ownerTurn(shownText, text);
      }

      case "stop": {
        denyCards();
        if (queued !== null) {
          queued = null;
          pending = null;
          status = run ? "ready" : "stopped";
          postState();
          return state();
        }
        if (run && status === "answering") {
          ownerStopped = true;
          run.interrupt();
          const stopped = turn;
          if (stopTimer !== null) clock.clearTimeout(stopTimer);
          stopTimer = clock.setTimeout(() => {
            stopTimer = null;
            if (status !== "answering" || turn !== stopped) return;
            log("no end of Today's answer after Stop; stopping the run");
            stopRun(true);
            postState();
          }, STOP_WAIT_MS);
        }
        postState();
        return state();
      }

      case "permit": {
        if (typeof message.id !== "string" || typeof message.allow !== "boolean") return { error: "unknown request" };
        const card = cards.get(message.id);
        if (!card) return { error: "That card is no longer waiting." };
        card.settle(message.allow, message.allow ? "allowed" : "denied");
        return state();
      }

      case "newChat": {
        // A diary end under way waits again (or is written, if its write went through).
        const was = quiet;
        const wrote = was?.endKey !== undefined && quietDiaryDone;
        turn += 1;
        stopRun();
        if (wrote) settleDiaryEnd(was, true);
        else {
          quietDiaryCalls.clear();
          if (was?.endKey !== undefined && pendingEnds.some((p) => p.dayKey === was.endKey) && !endTimers.has(was.endKey)) wait(was, true);
        }
        status = "stopped";
        error = null;
        messages = [];
        session = undefined;
        offered.clear();
        try {
          await conversation?.delete();
          await storage.delete("today-session:" + dayKey);
        } catch (e) {
          log("New Chat couldn't remove Today's old conversation: " + errorText(e));
        }
        postState();
        drain();
        return state();
      }

      case "discover": {
        if (run || starting || discovering || status === "answering") return { ok: false, error: "Today is running; try again when it has stopped." };
        const list = await discover();
        return list === null ? { ok: false, error: "The connectors couldn't be read." } : { ok: true, connectors: list };
      }

      case "closeTopic": {
        const id = typeof message.topicID === "string" ? message.topicID.toLowerCase() : "";
        if (!UUID.test(id)) return { error: "unknown request" };
        if (!offered.has(id)) return { ok: false, error: "That topic wasn't offered for closing." };
        try {
          const answer = await api.closeTopic(id);
          if (answer?.ok) offered.delete(id);
          return answer;
        } catch (e) {
          return { ok: false, error: errorText(e) };
        }
      }

      default:
        return { error: "unknown request" };
    }
  }

  return { handle, event, get running() { return run !== undefined; } };
}
