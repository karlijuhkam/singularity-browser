// What the topic's stream page shows, as plain functions (stream.tsx and cards.tsx only draw it).
// The state comes from background.ts: its `hello` answer and its `state` posts, changed in between
// by `delta`s; the strip's items and their cards come as `cards` and `card` posts, a connector
// call waiting for the owner as `permission`, and how it ended as `permissionEnded`.
import type { Message } from "./conversation.ts";

export type Status = "stopped" | "answering" | "ready" | "signedOut" | "limit" | "programEnded" | "programsOff" | "error";

/** A connector call waiting for the owner (R-28, R-29): every field is cleaned, untrusted text. */
export type Permission = { id: string; tool: string; server: string; summary: string; input: string };

export type TopicState = {
  topicID: string;
  /** The topic's title; "" before the background could read it. */
  title?: string;
  messages: Message[];
  status: Status;
  /** The program's own words for status "error". */
  error: string | null;
  /** The page's own draft for this topic, kept in the plugin's storage (`draft{text}`). */
  draft: string;
  permissions: Permission[];
  /** The owner's messages sent while the agent answers, waiting for the turn to end (Task 10). */
  queue?: { id: string; text: string }[];
  /** A Send now's text waiting for the interrupted turn to end; null (or absent) for none. */
  sendAfterStop?: string | null;
  /** A connector discovery uses the topic's slot (M-8). */
  discovering?: boolean;
  /** Counts every change; a `delta` carries the number it makes. */
  version: number;
  sdkVersion?: string;
};

/** An item of the topic's strip (singularity.topic.items). */
export type Item = { tabID: string; kind: string; title: string; state?: string; oneOff?: boolean };

/** An item's card (singularity.topic.card). */
export type CardData =
  | { kind: "page"; title: string; host: string; jpeg?: string }
  | { kind: "terminal"; title: string; state: string; rows: string[] };

/** How a permission card ended. */
export type Outcome = "allowed" | "denied" | "timedOut" | "stopped";

export const EMPTY_CHAT = "Ask about this topic. Its agent can see the topic's pages and terminals.";
export const STALE_LINE = "Earlier conversation. The agent no longer remembers it.";
export const DISCOVERING = "Looking for connectors…";
export const WORKING = "Working…";
/** The label on a queued message's bubble. */
export const QUEUED_LABEL = "Queued";
/** The label on a Send now's bubble until its text went. */
export const SENDING_LABEL = "Sending…";
/** How long the page waits after the last keystroke before the draft is kept. */
export const DRAFT_DELAY_MS = 300;
/** How long a refused card click says why. */
export const PROBLEM_SHOWN_MS = 4000;
/** A permission card's buttons ignore clicks this long after the cards change (as the inbox's do). */
export const ANSWER_LOCKOUT_MS = 500;

export function isState(value: unknown): value is TopicState {
  const v = value as Partial<TopicState> | null;
  return v !== null && typeof v === "object" && typeof v.topicID === "string" && Array.isArray(v.messages)
    && typeof v.status === "string" && typeof v.version === "number";
}

/** The input's placeholder: "Write to <title>…". */
export function placeholder(title: string | undefined): string {
  const name = (title ?? "").trim();
  return "Write to " + (name === "" ? "this topic" : name) + "…";
}

/**
 * Whether a message can be sent now: the background starts a run when there is none, and queues it
 * while the agent answers.
 */
export function canSend(status: Status): boolean {
  return status !== "programsOff";
}

/** The compose row's buttons: Stop and Send now while the agent answers, else Send. */
export function composeButtons(status: Status): ("send" | "stop" | "sendNow")[] {
  return status === "answering" ? ["stop", "sendNow"] : ["send"];
}

/** The line shown above the input for a state that isn't plain ready or stopped. */
export function statusNotice(state: TopicState): { text: string; warn: boolean } | null {
  if (state.discovering) return { text: DISCOVERING, warn: false };
  switch (state.status) {
    case "answering":
      return { text: WORKING, warn: false };
    case "signedOut":
      return { text: "Claude isn't signed in for this Space's account. Sign in with claude in a terminal, then send again.", warn: true };
    case "limit":
      return { text: "This account's Claude usage limit is reached. Try again later.", warn: true };
    case "programEnded":
      return { text: "The connection to Claude ended. Your next message starts it again.", warn: true };
    case "programsOff":
      return { text: "Programs are off in this test copy of Singularity.", warn: true };
    case "error":
      return { text: state.error || "Something went wrong. Your next message starts the agent again.", warn: true };
    default:
      return null;
  }
}

/**
 * Return sends (queues while the agent answers), Shift-Return makes a new line; while an input method composes, Return is its own
 * (as in the Assistant: WebKit reports the composing Return with keyCode 229).
 */
export function keyAction(event: { key: string; shiftKey: boolean; isComposing: boolean; keyCode?: number }): "send" | "newline" | "other" {
  if (event.key !== "Enter") return "other";
  return event.shiftKey || event.isComposing || event.keyCode === 229 ? "newline" : "send";
}

/**
 * The state with a piece of the answer added (as the Assistant's view.ts). null when a change was
 * missed: the page then asks for the whole state again.
 */
export function applyDelta(state: TopicState, delta: { text: string; version: number }): TopicState | null {
  if (delta.version <= state.version) return state;
  if (delta.version !== state.version + 1) return null;
  const messages = state.messages.slice();
  const last = messages.at(-1);
  if (last && last.role === "assistant" && !last.stale && !last.tools?.length) {
    messages[messages.length - 1] = { ...last, text: last.text + delta.text };
  } else messages.push({ role: "assistant", text: delta.text });
  return { ...state, messages, version: delta.version };
}

/** Where the "no longer remembers" line goes: before the first stale message; -1 for none. */
export function firstStaleIndex(messages: Message[]): number {
  return messages.findIndex((m) => m.stale);
}

const MARKER = /^[ \t]*\[\[tab:([0-9a-fA-F-]{36})\]\][ \t]*$/;

/**
 * An answer cut at the lines where the agent marked a topic item (`[[tab:<tab_id>]]` on a line of
 * its own, as the system prompt asks): text pieces and item ids, in order. A marker inside a code
 * block or within a line stays text.
 */
export function splitMarkers(text: string): ({ text: string } | { tabID: string })[] {
  const out: ({ text: string } | { tabID: string })[] = [];
  let lines: string[] = [];
  let fence: string | null = null;
  const flush = () => {
    if (lines.some((l) => l.trim() !== "")) out.push({ text: lines.join("\n") });
    lines = [];
  };
  for (const line of text.replace(/\r\n?/g, "\n").split("\n")) {
    const opens = /^\s{0,3}(`{3,}|~{3,})/.exec(line);
    if (fence === null && opens) fence = opens[1][0];
    else if (fence !== null && opens && opens[1][0] === fence) fence = null;
    const marker = fence === null ? MARKER.exec(line) : null;
    if (marker) {
      flush();
      out.push({ tabID: marker[1].toLowerCase() });
    } else lines.push(line);
  }
  flush();
  return out;
}

/** The largest picture `topic.card` makes is 60 000 bytes; its base64 is a third longer. */
const MAX_JPEG_BASE64 = 81_000;

/**
 * The picture's address for an `<img>`: only a `data:image/jpeg;base64,` address made from a
 * string that is base64 and nothing else, of a size `topic.card` can make. null for anything else
 * (then the card has no picture). No address from the plugin's data is ever used as it is.
 */
export function jpegSource(jpeg: unknown): string | null {
  if (typeof jpeg !== "string" || jpeg.length === 0 || jpeg.length > MAX_JPEG_BASE64 || jpeg.length % 4 !== 0) return null;
  if (!/^[A-Za-z0-9+/]+={0,2}$/.test(jpeg)) return null;
  return "data:image/jpeg;base64," + jpeg;
}

/** The card data from a `card` post, or null for anything not shaped like one. */
export function cardData(value: unknown): CardData | null {
  const v = value as Record<string, unknown> | null;
  if (v === null || typeof v !== "object") return null;
  const title = typeof v.title === "string" ? v.title : "";
  if (v.kind === "page") {
    return { kind: "page", title, host: typeof v.host === "string" ? v.host : "", ...(typeof v.jpeg === "string" ? { jpeg: v.jpeg } : {}) };
  }
  if (v.kind === "terminal") {
    const rows = Array.isArray(v.rows) ? v.rows.filter((r): r is string => typeof r === "string").slice(-12) : [];
    return { kind: "terminal", title, state: typeof v.state === "string" ? v.state : "unknown", rows };
  }
  return null;
}

/** The strip's items from a `cards` post (only entries with a string tabID). */
export function items(value: unknown): Item[] {
  if (!Array.isArray(value)) return [];
  return value
    .filter((i) => i !== null && typeof i === "object" && typeof (i as Item).tabID === "string")
    .map((i) => ({ ...(i as Item), title: typeof (i as Item).title === "string" ? (i as Item).title : "" }));
}

/** A terminal's state in words, for the dot's label. */
export function stateLabel(state: string): string {
  switch (state) {
    case "working":
      return "working";
    case "waiting":
      return "needs you";
    case "done":
      return "done";
    case "idle":
      return "idle";
    default:
      return "unknown";
  }
}

/** What a permission card says once it ended. */
export function outcomeText(outcome: Outcome): string {
  switch (outcome) {
    case "allowed":
      return "Allowed once";
    case "denied":
      return "Denied";
    case "timedOut":
      return "Denied (timed out)";
    case "stopped":
      return "Denied (stopped)";
  }
}

export function isOutcome(value: unknown): value is Outcome {
  return value === "allowed" || value === "denied" || value === "timedOut" || value === "stopped";
}

/** A server's name as the card shows it: Claude's "claude_ai_" prefix left off. */
export function serverName(server: string): string {
  return server.replace(/^claude_ai_/, "");
}
