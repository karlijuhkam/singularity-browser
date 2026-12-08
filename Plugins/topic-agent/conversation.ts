// A topic's own copy of the conversation the owner sees, so it is still there after a restart.
// Copied from the Assistant's conversation.ts; the only change is that the folder is a parameter
// (one per topic: <data folder>/topics/<topic id>/) and the tool lines' suffix lives here. (What
// Claude itself remembers is the program's own session file, in the Space account's config folder;
// the plugin only keeps that session's id, in storage as session:<topic id>.)
//
// One file, <topic folder>/conversation.json:  { "version": 1, "messages": [ { role, text, stale?, tools? } ] }
// `tools` are the lines shown for the tools that message used, { text, status, tabID? }, in order.
// They are built from the tool's name only (provider-topic.ts, toolLine); of what a tool answered
// only the id of the topic item it showed, started or opened is kept (tabNamedBy), for its card.
// - written whole to a temporary file that is then renamed over the old one, so a crash leaves
//   the old copy or the new one, never half a file;
// - while an answer streams, at most once a second; at the end of an answer at once (`flush`);
// - only the last 400 messages are kept;
// - a file that can't be read counts as an empty conversation (and is replaced by the next write).
import { mkdir, readFile, rename, rm, writeFile } from "node:fs/promises";

/** Added to a tool line whose call never ended well. */
export const FAILED_SUFFIX = " — not done";

/** `tabID`: the topic item the tool showed, started or opened (a lower-case UUID), for the stream's card. */
export type ToolLine = { text: string; status: string; tabID?: string };

const TAB_ID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
export type Message = { role: "user" | "assistant"; text: string; stale?: boolean; tools?: ToolLine[] };

export const MAX_MESSAGES = 400;

/** The newest MAX_MESSAGES messages. */
export function capMessages(messages: Message[]): Message[] {
  return messages.length > MAX_MESSAGES ? messages.slice(messages.length - MAX_MESSAGES) : messages;
}

/** Every message marked as one Claude no longer remembers. */
export function markStale(messages: Message[]): Message[] {
  return messages.map((message) => ({ ...message, stale: true }));
}

function isMessage(value: unknown): value is Message {
  if (value === null || typeof value !== "object") return false;
  const m = value as Record<string, unknown>;
  return (m.role === "user" || m.role === "assistant") && typeof m.text === "string"
    && (m.stale === undefined || typeof m.stale === "boolean");
}

/** The tool lines in a saved message; one still "running" can't be (the program is gone): not done. */
function parseTools(value: unknown): ToolLine[] {
  if (!Array.isArray(value)) return [];
  const lines: ToolLine[] = [];
  for (const item of value) {
    const line = item as Partial<ToolLine> | null;
    if (line === null || typeof line !== "object" || typeof line.text !== "string" || typeof line.status !== "string") continue;
    if (line.status === "running") lines.push({ text: line.text + FAILED_SUFFIX, status: "failed" });
    else if (typeof line.tabID === "string" && TAB_ID.test(line.tabID)) lines.push({ text: line.text, status: line.status, tabID: line.tabID });
    else lines.push({ text: line.text, status: line.status });
  }
  return lines;
}

/** The messages in a conversation.json's text; [] for anything that isn't one. */
export function parseConversation(text: string): Message[] {
  let parsed: unknown;
  try {
    parsed = JSON.parse(text);
  } catch {
    return [];
  }
  const messages = (parsed as { messages?: unknown } | null)?.messages;
  if (!Array.isArray(messages)) return [];
  return capMessages(
    messages.filter(isMessage).map((m) => {
      const out: Message = { role: m.role, text: m.text };
      if (m.stale) out.stale = true;
      const tools = parseTools((m as { tools?: unknown }).tools);
      if (tools.length > 0) out.tools = tools;
      return out;
    }),
  );
}

export class ConversationFile {
  readonly #path: string;
  readonly #folder: string;
  readonly #delayMs: number;
  #pending: Message[] | null = null;
  #timer: ReturnType<typeof setTimeout> | null = null;
  /** Writes and deletes happen one after another, in order. */
  #queue: Promise<void> = Promise.resolve();

  /** `folder`: the topic's folder, <data folder>/topics/<topic id> (made at the first write). */
  constructor(folder: string, options: { delayMs?: number } = {}) {
    this.#folder = folder;
    this.#path = folder + "/conversation.json";
    this.#delayMs = options.delayMs ?? 1000;
  }

  async load(): Promise<Message[]> {
    await this.#queue;
    try {
      return parseConversation(await readFile(this.#path, "utf8"));
    } catch {
      return [];
    }
  }

  /** Saves `messages` soon: at most once per second, the latest version wins. */
  update(messages: Message[]): void {
    this.#pending = capMessages(messages).map((m) => ({ ...m }));
    if (this.#timer === null) {
      this.#timer = setTimeout(() => {
        this.#timer = null;
        // A failed write is tried again with the next change; there is nobody to tell here.
        this.#writePending().catch(() => {});
      }, this.#delayMs);
    }
  }

  /** Writes what `update` is holding now. */
  async flush(): Promise<void> {
    if (this.#timer !== null) {
      clearTimeout(this.#timer);
      this.#timer = null;
    }
    await this.#writePending();
  }

  /** Removes the file (New Chat), and forgets a write that hasn't happened yet. */
  async delete(): Promise<void> {
    if (this.#timer !== null) {
      clearTimeout(this.#timer);
      this.#timer = null;
    }
    this.#pending = null;
    await this.#enqueue(() => rm(this.#path, { force: true }));
  }

  #writePending(): Promise<void> {
    const messages = this.#pending;
    this.#pending = null;
    if (messages === null) return this.#queue;
    const text = JSON.stringify({ version: 1, messages });
    return this.#enqueue(async () => {
      await mkdir(this.#folder, { recursive: true });
      const temporary = this.#path + ".tmp";
      await writeFile(temporary, text);
      await rename(temporary, this.#path);
    });
  }

  #enqueue(work: () => Promise<unknown>): Promise<void> {
    const next = this.#queue.then(work).then(() => {});
    // A failed write must not block the ones after it; the caller still sees the failure.
    this.#queue = next.catch(() => {});
    return next;
  }
}
