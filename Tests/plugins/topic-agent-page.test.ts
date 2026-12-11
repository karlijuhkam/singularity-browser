// Tests for the topic agent's stream page (Plugins/topic-agent/stream.tsx, cards.tsx, stream-view.ts).
// Run from the repo root: Vendor/bun/bun test Tests/plugins/topic-agent-page.test.ts
//
// The page is rendered into a fake DOM with a stand-in for Preact (topic-agent/fake-page.ts) and a
// fake `singularity` (send / onMessage) that answers like background.ts. The fake DOM throws if
// anything sets innerHTML. The real Preact in a real web view: RealTopicPageTests (Swift, opt-in).
import { afterEach, expect, test } from "bun:test";
import { FakeDocument, type FakeElement, installFakePreact, settle, textNodes } from "./topic-agent/fake-page.ts";

installFakePreact();
const doc = new FakeDocument();
(globalThis as any).document = doc;
const { start } = await import("../../Plugins/topic-agent/stream.tsx");
const view = await import("../../Plugins/topic-agent/stream-view.ts");

const T1 = "aaaaaaaa-1111-4111-8111-111111111111";
const T2 = "bbbbbbbb-2222-4222-8222-222222222222";
const T3 = "cccccccc-3333-4333-8333-333333333333";
const TOPIC = "11111111-1111-4111-8111-111111111111";
/** A real (tiny) JPEG's base64 shape: only base64 characters, a length divisible by 4. */
const JPEG = "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJ";

type Answerer = (payload: any, page: FakePage) => unknown;

/** A fake background: keeps the draft (as background.ts does in storage) and answers like it. */
class FakePage {
  readonly sent: any[] = [];
  handler: ((message: unknown) => void) | null = null;
  state: any;
  stageAnswer: unknown = { ok: true, shown: true };
  constructor(state: Record<string, unknown> = {}, readonly storage = new Map<string, string>(), readonly answer?: Answerer) {
    this.state = { topicID: TOPIC, title: "PLAT-1", messages: [], status: "stopped", error: null, draft: "", scroll: null, permissions: [], discovering: false, version: 1, sdkVersion: "0.3.323", ...state };
  }
  readonly api = {
    send: async (payload: any) => {
      this.sent.push(payload);
      const own = this.answer?.(payload, this);
      if (own !== undefined) return own;
      switch (payload.type) {
        case "hello":
          return { ...this.state, draft: this.storage.get("draft") ?? "" };
        case "draft":
          if (payload.text === "") this.storage.delete("draft");
          else this.storage.set("draft", payload.text);
          return { ok: true };
        case "stage":
          return this.stageAnswer;
        case "send":
          this.state = { ...this.state, status: "answering", version: this.state.version + 1, messages: [...this.state.messages, { role: "user", text: payload.text }] };
          return this.state;
        case "permit":
          this.state = { ...this.state, version: this.state.version + 1, permissions: this.state.permissions.filter((p: any) => p.id !== payload.id) };
          return this.state;
        default:
          return { error: "unknown request" };
      }
    },
    onMessage: (handler: (message: unknown) => void) => void (this.handler = handler),
  };
  post(message: unknown) {
    this.handler!(message);
  }
}

let root: FakeElement | null = null;

async function mount(page: FakePage): Promise<FakeElement> {
  root = doc.createElement("div");
  root.id = "root";
  doc.body.appendChild(root);
  start(root as any, page.api);
  await settle();
  return root;
}

async function unmount() {
  if (!root) return;
  const { render } = await import("preact");
  (render as any)(null, root);
  doc.body.removeChild(root);
  root = null;
}

afterEach(unmount);

const all = (selector: string) => root!.querySelectorAll(selector);
const one = (selector: string) => root!.querySelector(selector);
const text = (selector: string) => one(selector)?.textContent ?? "";

function typeInto(value: string) {
  const input = one("textarea")!;
  input.value = value;
  input.dispatch("input");
}

const pageCard = { kind: "page", title: "PR 3004", host: "bitbucket.org", jpeg: JPEG };
const terminalCard = { kind: "terminal", title: "claude · plat-451", state: "working", rows: ["✻ Drafting reply…", "  > 2 files"] };
const shownItems = [
  { tabID: T1, kind: "page", title: "PR 3004" },
  { tabID: T2, kind: "terminal", title: "claude", state: "working" },
];

test("rendersCardsForShownItems: a card where a tool line or a marked line names one of the topic's items", async () => {
  const page = new FakePage({
    messages: [
      { role: "user", text: "What's new?" },
      { role: "assistant", text: "", tools: [{ text: "topic_show", status: "done", tabID: T1 }, { text: "gwb_open", status: "done", tabID: T3 }] },
      { role: "assistant", text: `Here is the agent:\n[[tab:${T2.toUpperCase()}]]\nAnd not inline [[tab:${T1}]].\n[[tab:${T3}]]` },
    ],
  });
  await mount(page);
  expect(page.sent[0]).toEqual({ type: "hello" });
  // Nothing yet: cards only for items of the strip, once their data came.
  expect(all(".card").length).toBe(0);
  page.post({ type: "cards", items: shownItems });
  page.post({ type: "card", tabID: T1, data: pageCard });
  page.post({ type: "card", tabID: T2, data: terminalCard });
  await settle();

  const cards = all(".card");
  expect(cards.map((c) => c.className)).toEqual(["card page", "card terminal"]);
  const [shown, terminal] = cards;
  expect(shown.querySelector("img")!.src).toBe("data:image/jpeg;base64," + JPEG);
  expect(shown.querySelector(".card-title")!.textContent).toBe("PR 3004");
  expect(shown.querySelector(".card-host")!.textContent).toBe("bitbucket.org");
  expect(terminal.querySelector(".card-title")!.textContent).toBe("claude · plat-451");
  expect(terminal.querySelector("pre.rows")!.textContent).toBe("✻ Drafting reply…\n  > 2 files");
  expect(terminal.querySelector(".dot.working")).not.toBeNull();
  // The marked line became the card; the inline mention stayed text; T3 is no item: no card.
  expect(root!.textContent).toContain(`And not inline [[tab:${T1}]].`);
  expect(root!.textContent).not.toContain(`[[tab:${T2.toUpperCase()}]]`);
  expect(root!.textContent).not.toContain(`[[tab:${T3}]]`);
  // The owner's message is on the right (its own class), the agent's lines are tool lines.
  expect(text(".message.user")).toBe("What's new?");
  expect(all(".tools .tool").map((t) => t.textContent)).toEqual(["topic_show", "gwb_open"]);

  // A refreshed card replaces the old one; an item gone from the strip loses its card.
  page.post({ type: "card", tabID: T2, data: { ...terminalCard, state: "waiting", rows: ["? Allow"] } });
  page.post({ type: "cards", items: [shownItems[1]] });
  await settle();
  expect(all(".card").map((c) => c.className)).toEqual(["card terminal"]);
  expect(text(".card pre.rows")).toBe("? Allow");
  expect(one(".card .dot.waiting")).not.toBeNull();

  // A picture that isn't plain base64 is no picture.
  page.post({ type: "cards", items: shownItems });
  for (const jpeg of ["https://evil.example/x.png", JPEG + '" onerror="x', "AAA", "data:image/jpeg;base64," + JPEG]) {
    page.post({ type: "card", tabID: T1, data: { ...pageCard, jpeg } });
    await settle();
    expect(one(".card.page")).not.toBeNull();
    expect(all("img").length).toBe(0);
  }
});

test("cardClickSendsStage; a refusal shows briefly and the page keeps working", async () => {
  const page = new FakePage({ messages: [{ role: "assistant", text: "", tools: [{ text: "topic_show", status: "done", tabID: T1 }] }] });
  await mount(page);
  page.post({ type: "cards", items: shownItems });
  page.post({ type: "card", tabID: T1, data: pageCard });
  await settle();
  one(".card")!.click();
  await settle();
  expect(page.sent.filter((p) => p.type === "stage")).toEqual([{ type: "stage", tabID: T1 }]);
  expect(text(".problem")).toBe("");

  // A read-only Space refuses (R-26): said once, and the next click still asks.
  page.stageAnswer = { ok: false, error: "This Space is read-only for agents." };
  one(".card")!.click();
  await settle();
  expect(text(".problem")).toBe("Couldn't show it on the stage: This Space is read-only for agents.");
  page.stageAnswer = { ok: true, shown: true };
  one(".card")!.click();
  await settle();
  expect(page.sent.filter((p) => p.type === "stage").length).toBe(3);
  expect(text(".problem")).toBe("");
});

test("draftSurvivesReload: kept 300 ms after typing, restored at the next hello, cleared by a send", async () => {
  const storage = new Map<string, string>();
  const page = new FakePage({}, storage);
  await mount(page);
  expect(one("textarea")!.placeholder).toBe("Message PLAT-1");
  typeInto("half a");
  await settle();
  typeInto("half a thought");
  await settle();
  // Debounced: nothing yet, then one message with the last text.
  expect(page.sent.filter((p) => p.type === "draft")).toEqual([]);
  await new Promise((resolve) => setTimeout(resolve, view.DRAFT_DELAY_MS + 50));
  expect(page.sent.filter((p) => p.type === "draft")).toEqual([{ type: "draft", text: "half a thought" }]);

  // A later state (another change) doesn't overwrite what is typed.
  typeInto("half a thought, more");
  page.post({ type: "state", ...page.state, version: 5, draft: "stale" });
  await settle();
  expect(one("textarea")!.value).toBe("half a thought, more");
  await new Promise((resolve) => setTimeout(resolve, view.DRAFT_DELAY_MS + 50));

  // The page is made again (a teardown): the draft is back.
  await unmount();
  const again = new FakePage({ version: 6 }, storage);
  await mount(again);
  expect(one("textarea")!.value).toBe("half a thought, more");

  // Sent: the kept draft goes at once, also a pending one.
  typeInto("send this");
  await settle();
  const send = all("button").find((b) => b.textContent === "Send")!;
  send.click();
  await settle();
  expect(again.sent.filter((p) => p.type === "send")).toEqual([{ type: "send", text: "send this" }]);
  expect(again.sent.filter((p) => p.type === "draft").at(-1)).toEqual({ type: "draft", text: "" });
  await new Promise((resolve) => setTimeout(resolve, view.DRAFT_DELAY_MS + 50));
  expect(again.sent.filter((p) => p.type === "draft").at(-1)).toEqual({ type: "draft", text: "" });
  expect(storage.has("draft")).toBe(false);
  expect(one("textarea")!.value).toBe("");
  await unmount();
  await mount(new FakePage({}, storage));
  expect(one("textarea")!.value).toBe("");
});

test("typingDuringWaitIsKept: the input clears at send; what is typed while the reply waits stays", async () => {
  const storage = new Map<string, string>();
  let release: (reply: unknown) => void = () => {};
  const page = new FakePage({}, storage, (payload) => (payload.type === "send" ? new Promise((resolve) => (release = resolve)) : undefined));
  await mount(page);
  typeInto("first message");
  await settle();
  all("button").find((b) => b.textContent === "Send")!.click();
  await settle();
  // Cleared at once, the kept draft too.
  expect(one("textarea")!.value).toBe("");
  expect(page.sent.filter((p) => p.type === "draft")).toEqual([{ type: "draft", text: "" }]);
  // The reply waits (connector discovery); the owner goes on typing.
  typeInto("next thought");
  await new Promise((resolve) => setTimeout(resolve, view.DRAFT_DELAY_MS + 50));
  expect(storage.get("draft")).toBe("next thought");
  release({ ...page.state, status: "answering", version: 2, messages: [{ role: "user", text: "first message" }] });
  await settle();
  expect(one("textarea")!.value).toBe("next thought");
  expect(page.sent.filter((p) => p.type === "draft").at(-1)).toEqual({ type: "draft", text: "next thought" });
  expect(storage.get("draft")).toBe("next thought");

  // A refused send with nothing typed since puts the text back, kept.
  await unmount();
  const refusing = new FakePage({}, storage, (payload) => (payload.type === "send" ? { error: "Six topic agents are busy." } : undefined));
  storage.delete("draft");
  await mount(refusing);
  typeInto("try this");
  await settle();
  all("button").find((b) => b.textContent === "Send")!.click();
  await settle();
  expect(one("textarea")!.value).toBe("try this");
  expect(storage.get("draft")).toBe("try this");
  expect(text(".problem")).toBe("Six topic agents are busy.");
});

test("untrustedTextIsEscaped: titles, hosts, rows, answers and the owner's text become text nodes only", async () => {
  const hostile = '<img src=x onerror="alert(1)">';
  const page = new FakePage({
    messages: [
      { role: "user", text: "<script>alert(2)</script>" },
      { role: "assistant", text: `Look: **${hostile}**\n[[tab:${T1}]]\n[[tab:${T2}]]` },
    ],
    status: "error",
    error: hostile,
  });
  await mount(page);
  page.post({ type: "cards", items: shownItems.map((i) => ({ ...i, title: hostile })) });
  page.post({ type: "card", tabID: T1, data: { kind: "page", title: hostile, host: hostile } });
  page.post({ type: "card", tabID: T2, data: { kind: "terminal", title: hostile, state: hostile, rows: [hostile, "<b>bold</b>"] } });
  await settle();
  expect(all("img").length).toBe(0);
  expect(all("script").length).toBe(0);
  expect(all("b").length).toBe(0);
  expect(text(".card.page .card-title")).toBe(hostile);
  expect(text(".card.page .card-host")).toBe(hostile);
  expect(text(".card.terminal pre.rows")).toBe(hostile + "\n<b>bold</b>");
  // An unknown state is no class of the page's own.
  expect(one(".card.terminal .dot")!.className).toBe("dot unknown");
  expect(text(".message.user")).toBe("<script>alert(2)</script>");
  expect(text(".message.assistant strong")).toBe(hostile);
  expect(text(".notice.warn")).toContain(hostile);
  // Every piece of that text is in a text node (the fake DOM throws on innerHTML).
  expect(textNodes(root!).some((n) => n.data === hostile)).toBe(true);
  // No element got an attribute from the data.
  for (const element of root!.descendants()) {
    for (const value of element.attributes.values()) expect(value).not.toContain("onerror");
  }
});

const permission = (id: string, input: string) => ({ id, tool: "slack_send_message", server: "claude_ai_Slack", summary: '{"channel":"C1","text":"hello"}', input });

test("permissionCardShowsFullInput: server, tool, summary and the whole input, in a scrolling block", async () => {
  const long = '{\n  "channel": "C1",\n  "text": "' + "word ".repeat(3000) + '\\u{202E}"\n}';
  const page = new FakePage();
  await mount(page);
  page.post({ type: "permission", ...permission("card-1", long) });
  await settle();
  const card = one(".permission")!;
  expect(card.querySelector(".permission-server")!.textContent).toBe("Slack");
  expect(card.querySelector(".permission-tool")!.textContent).toBe("slack_send_message");
  expect(card.querySelector(".permission-summary")!.textContent).toBe('{"channel":"C1","text":"hello"}');
  expect(card.querySelector("pre.input")!.textContent).toBe(long);
  expect(card.querySelector("pre.input")!.textContent.length).toBe(long.length);
  expect(all(".permission button").map((b) => b.textContent)).toEqual(["Allow Once", "Deny"]);
  // The buttons can't be reached from the input with the keyboard, and none is a default button.
  for (const button of all(".permission button")) {
    expect(button.tabIndex).toBe(-1);
    expect(button.type).toBe("button");
  }
  // A card in the hello answer (the page opened after it was posted) shows the same way.
  await unmount();
  await mount(new FakePage({ permissions: [permission("card-2", long)] }));
  expect(text(".permission pre.input")).toBe(long);
});

test("permitSendsDecision: Allow once and Deny send permit and show the decision; ended cards say why", async () => {
  const page = new FakePage();
  await mount(page);
  page.post({ type: "permission", ...permission("card-1", "{}") });
  await settle();
  // A click right after the card came is ignored (a double click's second half).
  all(".permission button")[0].click();
  await settle();
  expect(page.sent.filter((p) => p.type === "permit")).toEqual([]);
  await new Promise((resolve) => setTimeout(resolve, view.ANSWER_LOCKOUT_MS + 50));
  all(".permission button")[0].click();
  await settle();
  expect(page.sent.filter((p) => p.type === "permit")).toEqual([{ type: "permit", id: "card-1", allow: true }]);
  expect(text(".permission .outcome")).toBe("Allowed once");
  expect(all(".permission button").length).toBe(0);

  page.state = { ...page.state, permissions: [permission("card-2", "{}")] };
  page.post({ type: "permission", ...permission("card-2", "{}") });
  await settle();
  await new Promise((resolve) => setTimeout(resolve, view.ANSWER_LOCKOUT_MS + 50));
  all(".permission button").find((b) => b.textContent === "Deny")!.click();
  await settle();
  expect(page.sent.filter((p) => p.type === "permit").at(-1)).toEqual({ type: "permit", id: "card-2", allow: false });
  expect(all(".permission .outcome").map((o) => o.textContent)).toEqual(["Allowed once", "Denied"]);

  // Cards the background ended: timed out, and stopped with the run.
  page.post({ type: "permission", ...permission("card-3", "{}") });
  page.post({ type: "permission", ...permission("card-4", "{}") });
  await settle();
  page.post({ type: "permissionEnded", id: "card-3", outcome: "timedOut" });
  page.post({ type: "permissionEnded", id: "card-4", outcome: "stopped" });
  await settle();
  expect(all(".permission .outcome").map((o) => o.textContent)).toEqual(["Allowed once", "Denied", "Denied (timed out)", "Denied (stopped)"]);
});

test("permissionInputIsTextNotHtml", async () => {
  const input = '{\n  "text": "<img src=x onerror=alert(1)> \\u{202E}evil"\n}';
  const page = new FakePage();
  await mount(page);
  page.post({ type: "permission", ...permission("card-1", input), tool: "<b>x</b>", server: "<i>y</i>", summary: "<img src=y>" });
  await settle();
  expect(all("img").length).toBe(0);
  expect(all("b").length).toBe(0);
  expect(all("i").length).toBe(0);
  expect(text(".permission pre.input")).toBe(input);
  expect(text(".permission .permission-tool")).toBe("<b>x</b>");
  expect(text(".permission .permission-server")).toBe("<i>y</i>");
  expect(text(".permission .permission-summary")).toBe("<img src=y>");
});

test("status lines: looking for connectors, working, and an error", async () => {
  const page = new FakePage({ status: "answering", discovering: true });
  await mount(page);
  expect(text(".status")).toBe("Looking for connectors…");
  page.post({ type: "state", ...page.state, version: 2, discovering: false });
  await settle();
  expect(text(".status")).toBe("Working…");
  expect(all("button").some((b) => b.textContent === "Stop")).toBe(true);
  page.post({ type: "state", ...page.state, version: 3, status: "signedOut", discovering: false });
  await settle();
  expect(text(".notice.warn")).toContain("isn't signed in");
  // The next message may still be sent (it starts the agent again).
  typeInto("again");
  await settle();
  expect(all("button").find((b) => b.textContent === "Send")!.disabled).toBe(false);
});

test("a delta adds to the answer; a missed one asks for the whole state again", async () => {
  const page = new FakePage({ status: "answering", messages: [{ role: "user", text: "hi" }] });
  await mount(page);
  page.post({ type: "delta", text: "Hello", version: 2 });
  page.post({ type: "delta", text: " **there**", version: 3 });
  await settle();
  expect(text(".message.assistant")).toBe("Hello there");
  expect(text(".message.assistant strong")).toBe("there");
  page.post({ type: "delta", text: "lost", version: 9 });
  await settle();
  expect(page.sent.filter((p) => p.type === "hello").length).toBe(2);
});

test("splitMarkers: own-line markers only, not in code", () => {
  expect(view.splitMarkers(`a\n[[tab:${T1}]]\nb`)).toEqual([{ text: "a" }, { tabID: T1 }, { text: "b" }]);
  expect(view.splitMarkers(`x [[tab:${T1}]]`)).toEqual([{ text: `x [[tab:${T1}]]` }]);
  expect(view.splitMarkers("```\n[[tab:" + T1 + "]]\n```")).toEqual([{ text: "```\n[[tab:" + T1 + "]]\n```" }]);
  expect(view.jpegSource(JPEG)).toBe("data:image/jpeg;base64," + JPEG);
  expect(view.jpegSource("A".repeat(81_004))).toBeNull();
  expect(view.jpegSource(42)).toBeNull();
});

test("focusMessagePutsKeyboardInChatBox: the app's New Chat asks the page to focus its chat box", async () => {
  const page = new FakePage();
  await mount(page);
  const input = one("textarea")!;
  // Something else had the keyboard (or nothing did): the app's message brings it to the box.
  (doc as any).activeElement = doc.body;
  page.post({ type: "focus" });
  await settle();
  expect((doc as any).activeElement).toBe(input);
  // It sends nothing to the background.
  expect(page.sent.filter((p) => p.type !== "hello" && p.type !== "draft")).toEqual([]);
});

test("newsBannerShowsAndDismisses: drawn as text, ✕ clears it, a later news replaces it", async () => {
  const hostile = '<img src=x onerror="alert(1)">';
  const page = new FakePage({ messages: [{ role: "user", text: "hi" }, { role: "assistant", text: "Hello." }] });
  await mount(page);
  expect(all(".news").length).toBe(0);

  page.post({ type: "news", text: "2 new comments on PR 3004 " + hostile, at: "2027-01-15T08:00:00Z" });
  await settle();
  expect(all(".news").length).toBe(1);
  expect(text(".news-text")).toBe("Since you last looked: 2 new comments on PR 3004 " + hostile);
  expect(all("img").length).toBe(0);
  expect(textNodes(root!).some((n) => n.data.includes(hostile))).toBe(true);
  // It is not a chat message.
  expect(all(".message").length).toBe(2);

  one("button.news-dismiss")!.click();
  await settle();
  expect(all(".news").length).toBe(0);
  // The background is told, so the line isn't shown again at the next hello.
  expect(page.sent.filter((p) => p.type === "dismissNews")).toEqual([{ type: "dismissNews" }]);

  page.post({ type: "news", text: "CI is green", at: "2027-01-15T09:00:00Z" });
  await settle();
  page.post({ type: "news", text: "PR 3004 merged", at: "2027-01-15T09:10:00Z" });
  await settle();
  expect(all(".news").length).toBe(1);
  expect(text(".news-text")).toBe("Since you last looked: PR 3004 merged");

  page.post({ type: "news", text: null });
  await settle();
  expect(all(".news").length).toBe(0);
});

// ---- Task 11: the queue, Return while it answers, Send now ----------------------------------------

/** A background that queues a `send` while answering and answers `unqueue` and `sendNow` like background.ts. */
function queueing(payload: any, page: FakePage): unknown {
  const s = page.state;
  const bump = (next: Record<string, unknown>) => (page.state = { ...s, ...next, version: s.version + 1 });
  if (payload.type === "send" && s.status === "answering") {
    return bump({ queue: [...(s.queue ?? []), { id: "q-" + ((s.queue ?? []).length + 1), text: payload.text }] });
  }
  if (payload.type === "unqueue") {
    if (!(s.queue ?? []).some((q: any) => q.id === payload.id)) return { error: "That message already went." };
    return bump({ queue: s.queue.filter((q: any) => q.id !== payload.id) });
  }
  if (payload.type === "sendNow") {
    const text = [...(s.queue ?? []).map((q: any) => q.text), payload.text.trim()].filter((t) => t !== "").join("\n\n");
    if (text === "") return { error: "There's nothing to send." };
    return bump({ queue: [], sendAfterStop: text });
  }
  return undefined;
}

const button = (label: string) => all("button").find((b) => b.textContent === label);

test("returnWhileAnsweringQueues: Return posts send and the input is empty", async () => {
  const page = new FakePage({ status: "answering", messages: [{ role: "user", text: "first" }] }, undefined, queueing);
  await mount(page);
  typeInto("and also this");
  await settle();
  const event = one("textarea")!.dispatch("keydown", { key: "Enter", shiftKey: false, isComposing: false, keyCode: 13 });
  expect(event.defaultPrevented).toBe(true);
  await settle();
  expect(page.sent.filter((p) => p.type === "send")).toEqual([{ type: "send", text: "and also this" }]);
  expect(one("textarea")!.value).toBe("");
  expect(text(".problem")).toBe("");
});

test("queuedBubblesShowDimmedWithAnX: after the messages, class queued, the label Queued, ✕ posts unqueue", async () => {
  const page = new FakePage({
    status: "answering",
    messages: [{ role: "user", text: "first" }, { role: "assistant", text: "Working on it." }],
    queue: [{ id: "q-1", text: "a" }, { id: "q-2", text: "b" }],
  }, undefined, queueing);
  await mount(page);
  const queued = all(".message.user.queued");
  expect(queued.length).toBe(2);
  expect(queued.map((q) => q.querySelector(".queued-text")!.textContent)).toEqual(["a", "b"]);
  expect(queued.map((q) => q.querySelector(".queued-label")!.textContent)).toEqual([view.QUEUED_LABEL, view.QUEUED_LABEL]);
  expect(view.QUEUED_LABEL).toBe("Queued");
  // They follow the messages.
  const messages = all(".message");
  expect(messages.slice(-2)).toEqual(queued);
  const x = queued[1].querySelector("button")!;
  expect(x.getAttribute("aria-label")).toBe("Take back");
  expect(x.textContent).toBe("✕");
  expect(x.type).toBe("button");
  x.click();
  await settle();
  expect(page.sent.filter((p) => p.type === "unqueue")).toEqual([{ type: "unqueue", id: "q-2" }]);
  expect(all(".message.queued").map((q) => q.querySelector(".queued-text")!.textContent)).toEqual(["a"]);

  // One that already went says so and the page keeps working.
  page.state = { ...page.state, queue: [] };
  all(".message.queued")[0].querySelector("button")!.click();
  await settle();
  expect(text(".problem")).toBe("That message already went.");

  // Stop keeps the queue: a stopped state with a queue still draws it.
  page.post({ type: "state", ...page.state, status: "ready", version: 20, queue: [{ id: "q-3", text: "kept" }] });
  await settle();
  expect(all(".message.queued").map((q) => q.querySelector(".queued-text")!.textContent)).toEqual(["kept"]);
});

test("sendNowSendsTheDraft: Send now posts sendNow with the draft, clears the input, and shows Sending… until it went", async () => {
  const page = new FakePage({ status: "answering", messages: [{ role: "user", text: "first" }], queue: [{ id: "q-1", text: "a" }] }, undefined, queueing);
  await mount(page);
  expect(all(".compose button").map((b) => b.textContent)).toEqual(["Stop", "Send Now"]);
  typeInto("draft");
  await settle();
  button("Send Now")!.click();
  await settle();
  expect(page.sent.filter((p) => p.type === "sendNow")).toEqual([{ type: "sendNow", text: "draft" }]);
  expect(one("textarea")!.value).toBe("");
  expect(page.sent.filter((p) => p.type === "draft").at(-1)).toEqual({ type: "draft", text: "" });
  // The queue went into it; the text waits for the turn's end as a "Sending…" bubble.
  expect(all(".message.queued").length).toBe(0);
  const sending = all(".message.user.sending");
  expect(sending.length).toBe(1);
  expect(sending[0].querySelector(".queued-text")!.textContent).toBe("a\n\ndraft");
  expect(sending[0].querySelector(".queued-label")!.textContent).toBe(view.SENDING_LABEL);
  expect(view.SENDING_LABEL).toBe("Sending…");
  expect(sending[0].querySelector("button")).toBeNull();
  // It went: an ordinary message, no Sending… bubble.
  page.post({ type: "state", ...page.state, version: 30, sendAfterStop: null, messages: [...page.state.messages, { role: "user", text: "a\n\ndraft" }] });
  await settle();
  expect(all(".message.sending").length).toBe(0);
  expect(all(".message.user").at(-1)!.textContent).toBe("a\n\ndraft");

  // A refusal puts the draft back.
  page.post({ type: "state", ...page.state, version: 31, status: "answering" });
  await settle();
  const refusing = new FakePage({ status: "answering" }, undefined, (p) => (p.type === "sendNow" ? { error: "That message is too long." } : undefined));
  await unmount();
  await mount(refusing);
  typeInto("long");
  await settle();
  button("Send Now")!.click();
  await settle();
  expect(one("textarea")!.value).toBe("long");
  expect(text(".problem")).toBe("That message is too long.");
});

test("sendNowIsDisabledWithNothingToSend: no draft and no queue", async () => {
  const page = new FakePage({ status: "answering" }, undefined, queueing);
  await mount(page);
  expect(button("Send Now")!.disabled).toBe(true);
  typeInto("   ");
  await settle();
  expect(button("Send Now")!.disabled).toBe(true);
  typeInto("x");
  await settle();
  expect(button("Send Now")!.disabled).toBe(false);
  typeInto("");
  page.post({ type: "state", ...page.state, version: 5, queue: [{ id: "q-1", text: "a" }] });
  await settle();
  expect(button("Send Now")!.disabled).toBe(false);
  button("Send Now")!.click();
  await settle();
  expect(page.sent.filter((p) => p.type === "sendNow")).toEqual([{ type: "sendNow", text: "" }]);
});

test("queuedTextIsATextNode: queued and sending text is never parsed", async () => {
  const hostile = '<img src=x onerror="alert(1)">';
  const page = new FakePage({ status: "answering", queue: [{ id: "q-1", text: hostile }], sendAfterStop: "**" + hostile + "**" });
  await mount(page);
  expect(all("img").length).toBe(0);
  expect(all("strong").length).toBe(0);
  expect(text(".message.queued .queued-text")).toBe(hostile);
  expect(text(".message.sending .queued-text")).toBe("**" + hostile + "**");
  expect(textNodes(root!).some((n) => n.data === hostile)).toBe(true);
  expect(textNodes(root!).some((n) => n.data === "**" + hostile + "**")).toBe(true);
});

test("composeButtonsByStatus, and canSend while answering", () => {
  expect(view.composeButtons("answering")).toEqual(["stop", "sendNow"]);
  for (const status of ["stopped", "ready", "signedOut", "limit", "programEnded", "programsOff", "error"] as const) {
    expect(view.composeButtons(status)).toEqual(["send"]);
  }
  expect(view.canSend("answering")).toBe(true);
  expect(view.canSend("ready")).toBe(true);
  expect(view.canSend("programsOff")).toBe(false);
});

test("a message during a quiet turn is an ordinary sent one (no queued bubble)", async () => {
  // A quiet turn isn't "answering" for the page: Send, and the reply's message is a plain bubble.
  const page = new FakePage({ status: "ready", messages: [{ role: "user", text: "hi" }, { role: "assistant", text: "Hello." }] });
  await mount(page);
  expect(all(".compose button").map((b) => b.textContent)).toEqual(["Send"]);
  typeInto("next");
  await settle();
  button("Send")!.click();
  await settle();
  expect(all(".message.queued").length).toBe(0);
  expect(all(".message.user").at(-1)!.textContent).toBe("next");
});

// ---- Today's panel page (today-view.tsx) ----
// The same page as the plugin's panel: the panel's messages go to today.ts, whose state (built here
// exactly as today.ts's state()) has a day key and no topic id, so the page draws Today.

const TOPIC_A = "dddddddd-4444-4444-8444-444444444444";
const TOPIC_B = "eeeeeeee-5555-4555-8555-555555555555";

/** A fake Today background: answers the panel's messages like today.ts's handle. */
class FakeToday {
  readonly sent: any[] = [];
  handler: ((message: unknown) => void) | null = null;
  state: any;
  closeAnswer: unknown = { ok: true };
  constructor(state: Record<string, unknown> = {}) {
    this.state = { messages: [], status: "stopped", error: null, permissions: [], queue: [], day: null, dayKey: "2026-12-11", discovering: false, offers: [], version: 1, ...state };
  }
  private next(change: Record<string, unknown>) {
    this.state = { ...this.state, ...change, version: this.state.version + 1 };
    return this.state;
  }
  readonly api = {
    send: async (payload: any) => {
      this.sent.push(payload);
      switch (payload.type) {
        case "hello":
          return this.state;
        case "send":
          return this.next({ status: "answering", messages: [...this.state.messages, { role: "user", text: payload.text }] });
        case "morning":
          return this.next({ status: "answering", messages: [{ role: "user", text: payload.mode === "walk" ? "Walk through" : "Just go" }] });
        case "permit":
          return this.next({ permissions: this.state.permissions.filter((p: any) => p.id !== payload.id) });
        case "stop":
          return this.next({ status: "ready" });
        case "newChat":
          return this.next({ messages: [], status: "stopped", offers: [] });
        case "closeTopic":
          return this.closeAnswer;
        default:
          return { error: "unknown request" };
      }
    },
    onMessage: (handler: (message: unknown) => void) => void (this.handler = handler),
  };
  post(message: unknown) {
    this.handler!(message);
  }
}

const runningDay = {
  key: "2026-12-11",
  items: [
    { id: "i1", kind: "topic", topicID: TOPIC_A, title: "PLAT-135 review", done: true },
    { id: "i2", kind: "line", title: "Hansa invoice", done: false },
    { id: "i3", kind: "line", title: "Today design", done: false },
  ],
  current: 1,
  activeMinutes: 100,
  limitHours: 4,
};

test("todayPanelRenders: the day's chat, the one-line summary, no topic page parts", async () => {
  const page = new FakeToday({
    day: runningDay,
    status: "ready",
    messages: [{ role: "user", text: "What's next?" }, { role: "assistant", text: "**Hansa invoice** next.", tools: [{ text: "Read the diary", status: "done" }] }],
  });
  await mount(page as any);
  expect(page.sent).toEqual([{ type: "hello" }]);
  expect(text(".day-summary")).toBe("2 / 3 · 1 h 40 min of 4 h");
  expect(text(".message.user")).toBe("What's next?");
  expect(text(".message.assistant strong")).toBe("Hansa invoice");
  expect(all(".tools .tool").map((t) => t.textContent)).toEqual(["Read the diary"]);
  expect(one("textarea")!.placeholder).toBe("Message Today");
  // No morning buttons once a day runs; no list of items unless Today writes one.
  expect(button("Walk through")).toBeUndefined();
  expect(all("li").map((l) => l.textContent)).toEqual(["Read the diary"]);
  // Topic page parts are not there: no Send now, no draft kept.
  expect(button("Send Now")).toBeUndefined();

  // A state post and a delta move it on; a missed delta asks for the whole state again.
  page.post({ type: "state", ...page.state, status: "answering", version: 2, day: { ...runningDay, current: 2, activeMinutes: 125 } });
  page.post({ type: "delta", text: "Done.", version: 3 });
  await settle();
  expect(text(".day-summary")).toBe("3 / 3 · 2 h 5 min of 4 h");
  expect(all(".message.assistant").at(-1)!.textContent).toBe("Done.");
  expect(text(".status")).toBe("Working…");
  expect(all(".compose button").map((b) => b.textContent)).toEqual(["Stop"]);
  page.post({ type: "delta", text: "lost", version: 9 });
  await settle();
  expect(page.sent.filter((p) => p.type === "hello").length).toBe(2);
  // Return while it answers queues: a dimmed bubble, no ✕ (Today has no take-back).
  page.state = { ...page.state, status: "answering", version: 3 };
  page.post({ type: "state", ...page.state, version: 10 });
  typeInto("and then?");
  await settle();
  expect(one("textarea")!.dispatch("keydown", { key: "Enter", shiftKey: false, isComposing: false, keyCode: 13 }).defaultPrevented).toBe(true);
  await settle();
  expect(page.sent.at(-1)).toEqual({ type: "send", text: "and then?" });
  expect(one("textarea")!.value).toBe("");
  expect(page.sent.some((p) => p.type === "draft")).toBe(false);
});

test("morningButtons: with no day and no messages, Walk through and Just go plus the input", async () => {
  const page = new FakeToday();
  await mount(page as any);
  expect(one(".day-summary")).toBeNull();
  expect(text(".morning p")).toBe(view.MORNING_QUESTION);
  const walk = button("Walk through")!;
  const go = button("Just go")!;
  expect(walk.type).toBe("button");
  expect(go.type).toBe("button");
  expect(one("textarea")).not.toBeNull();
  walk.click();
  await settle();
  expect(page.sent.at(-1)).toEqual({ type: "morning", mode: "walk" });
  // Its message is in the chat now: the buttons go.
  expect(button("Walk through")).toBeUndefined();
  expect(text(".message.user")).toBe("Walk through");

  await unmount();
  const second = new FakeToday();
  await mount(second as any);
  button("Just go")!.click();
  await settle();
  expect(second.sent.at(-1)).toEqual({ type: "morning", mode: "go" });

  // A refusal says why and keeps the buttons.
  await unmount();
  const busy = new FakeToday();
  busy.api.send = (async (payload: any) => {
    busy.sent.push(payload);
    return payload.type === "hello" ? busy.state : { error: "Today is answering; try again when it's done." };
  }) as any;
  await mount(busy as any);
  button("Walk through")!.click();
  button("Just go")!.click();
  await settle();
  expect(text(".problem")).toBe("Today is answering; try again when it's done.");
  // One press: both disabled until the next state, and the second click sent nothing.
  expect(busy.sent.filter((p) => p.type === "morning")).toEqual([{ type: "morning", mode: "walk" }]);
  expect(button("Walk through")!.disabled).toBe(true);
  expect(button("Just go")!.disabled).toBe(true);
  busy.post({ type: "state", ...busy.state, version: 2 });
  await settle();
  expect(button("Walk through")!.disabled).toBe(false);
});

test("cardsAnswerable: Today's permission cards answer with permit, after the click lock", async () => {
  const page = new FakeToday({ day: runningDay, status: "answering", messages: [{ role: "user", text: "Mail?" }] });
  await mount(page as any);
  const card = { id: "card-1", tool: "search_threads", server: "claude_ai_Gmail", summary: "Search mail", input: '{"q":"<b>Hansa</b>"}' };
  page.state = { ...page.state, permissions: [card] };
  page.post({ type: "permission", ...card });
  await settle();
  expect(text(".permission .permission-server")).toBe("Gmail");
  expect(text(".permission pre.input")).toBe('{"q":"<b>Hansa</b>"}');
  expect(all("b").length).toBe(0);
  all(".permission button")[0].click();
  await settle();
  expect(page.sent.filter((p) => p.type === "permit")).toEqual([]);
  await new Promise((resolve) => setTimeout(resolve, view.ANSWER_LOCKOUT_MS + 50));
  expect(all(".permission button").every((b) => b.tabIndex === -1)).toBe(true);
  all(".permission button").find((b) => b.textContent === "Deny")!.click();
  await settle();
  expect(page.sent.filter((p) => p.type === "permit")).toEqual([{ type: "permit", id: "card-1", allow: false }]);
  expect(text(".permission .outcome")).toBe("Denied");
  // A card listed in a hello's state (a page opened later) shows too.
  await unmount();
  const later = new FakeToday({ permissions: [{ ...card, id: "card-2" }], messages: [{ role: "user", text: "x" }] });
  await mount(later as any);
  expect(all(".permission").length).toBe(1);
});

test("closeButtonSendsCloseTopic: an offer is a plain Close button, disabled after one press", async () => {
  const page = new FakeToday({ day: runningDay, status: "ready", messages: [{ role: "user", text: "Walk through" }, { role: "assistant", text: "PLAT-135 looks done." }],
    offers: [{ topicID: TOPIC_A, title: "PLAT-135 <i>review</i>" }] });
  await mount(page as any);
  // From the state (a reloaded page keeps them), and from an offerClose post (the background lists
  // it in its later states too).
  page.post({ type: "offerClose", topicID: TOPIC_B, title: "Old idea" });
  page.state = { ...page.state, offers: [...page.state.offers, { topicID: TOPIC_B, title: "Old idea" }] };
  await settle();
  const closes = all(".offer button");
  expect(closes.map((b) => b.textContent)).toEqual(["Close", "Close"]);
  expect(all(".offer .offer-title").map((t) => t.textContent)).toEqual(["PLAT-135 <i>review</i>", "Old idea"]);
  expect(all("i").length).toBe(0);
  expect(closes.every((b) => b.type === "button" && b.tabIndex === -1)).toBe(true);
  closes[0].click();
  await settle();
  expect(page.sent.filter((p) => p.type === "closeTopic")).toEqual([{ type: "closeTopic", topicID: TOPIC_A }]);
  expect(all(".offer button")[0].disabled).toBe(true);
  // A second press sends nothing, also after a state that still lists it.
  all(".offer button")[0].click();
  page.post({ type: "state", ...page.state, version: 5 });
  await settle();
  all(".offer button")[0].click();
  await settle();
  expect(page.sent.filter((p) => p.type === "closeTopic").length).toBe(1);
  expect(all(".offer button")[0].disabled).toBe(true);
  // A refused close says why and stays pressed.
  page.closeAnswer = { ok: false, error: "That topic is already closed." };
  all(".offer button")[1].click();
  await settle();
  expect(text(".problem")).toBe("That topic is already closed.");
  expect(all(".offer button")[1].disabled).toBe(true);
  // A state without the offer (closed) takes its row away.
  page.post({ type: "state", ...page.state, version: 6, offers: [] });
  await settle();
  expect(all(".offer").length).toBe(0);
});

test("daySummary: place / count as the Now line, active time, the limit", () => {
  expect(view.daySummary(null)).toBeNull();
  expect(view.daySummary({ nonsense: true })).toBeNull();
  expect(view.daySummary(runningDay)).toBe("2 / 3 · 1 h 40 min of 4 h");
  expect(view.daySummary({ ...runningDay, current: null, activeMinutes: 5 })).toBe("3 / 3 · 0 h 5 min of 4 h");
  expect(view.daySummary({ items: [], current: null, activeMinutes: 0, limitHours: 2.5 })).toBe("0 / 0 · 0 h 0 min of 2 h 30 min");
  // The active time is spelled as the Now line spells it ("2 h 0 min"); only the limit is short.
  expect(view.daySummary({ ...runningDay, activeMinutes: 120 })).toBe("2 / 3 · 2 h 0 min of 4 h");
  expect(view.daySummary({ ...runningDay, limitHours: undefined })).toBe("2 / 3 · 1 h 40 min");
  expect(view.isTodayState(new FakeToday().state)).toBe(true);
  expect(view.isTodayState(new FakePage().state)).toBe(false);
});

test("a state pushed while the first hello waits is not overwritten by the older hello answer", async () => {
  let answerHello: (value: unknown) => void = () => {};
  const page = new FakePage({}, undefined, (payload) =>
    payload.type === "hello" ? new Promise((resolve) => (answerHello = resolve)) : undefined);
  await mount(page);
  page.post({ type: "state", ...page.state, version: 5, messages: [{ role: "user", text: "newer" }] });
  answerHello({ ...page.state, version: 1, messages: [{ role: "user", text: "older" }] });
  await settle();
  expect(text(".message.user")).toBe("newer");

  // The same for Today's page.
  await unmount();
  const today = new FakeToday();
  let answerToday: (value: unknown) => void = () => {};
  const send = today.api.send;
  today.api.send = (async (payload: any) => payload.type === "hello" ? new Promise((resolve) => (answerToday = resolve)) : send(payload)) as any;
  await mount(today as any);
  today.post({ type: "state", ...today.state, version: 5, messages: [{ role: "user", text: "newer" }] });
  answerToday({ ...today.state, version: 1 });
  await settle();
  expect(text(".message.user")).toBe("newer");
});

test("a Close offered again after a press can be pressed again", async () => {
  const page = new FakeToday({ day: runningDay, messages: [{ role: "user", text: "x" }], offers: [{ topicID: TOPIC_A, title: "A" }] });
  page.closeAnswer = { ok: false, error: "Busy." };
  await mount(page as any);
  all(".offer button")[0].click();
  await settle();
  expect(all(".offer button")[0].disabled).toBe(true);
  page.post({ type: "offerClose", topicID: TOPIC_A, title: "A" });
  await settle();
  expect(all(".offer button")[0].disabled).toBe(false);
  all(".offer button")[0].click();
  await settle();
  expect(page.sent.filter((p) => p.type === "closeTopic").length).toBe(2);
});
