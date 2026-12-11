/** @jsxImportSource preact */
// The topic's stream page, shown in the topic view's stream column: one copy per topic (the app
// keeps the last six entered alive, so a topic entered again comes back as it was left, scrolled
// where it was; after a teardown the page opens at the newest message).
//
// It only draws. The state comes from background.ts (see the message list there); what it shows is
// decided in stream-view.ts, and the cards are cards.tsx. Kept by the page itself, outside the
// background's state (which a `hello` replaces whole): the strip's items and their card data, and
// the permission cards with how each ended. The draft goes to the background 300 ms after the last
// keystroke (`draft{text}`, kept in the plugin's storage per topic) and comes back in the first
// `hello` answer; plan 1's TopicPlace.draft is not used.
//
// While the agent answers, Return queues the message (`send`; the background keeps it in the state's
// `queue`): each queued one is a dimmed "Queued" bubble after the messages, with a ✕ that takes it
// back (`unqueue{id}`). The compose row then has Stop and Send now (`sendNow{text}`: stops the turn
// and sends the queue and the draft as one message); Send now's text is a dimmed "Sending…" bubble
// (the state's `sendAfterStop`) until it went or Stop put it back in the queue. Stop keeps the queue.
//
// The news line (`news{text, at}` from the on-entry refresh or a terminal turn; the background keeps
// the latest and posts it again at each hello) is a banner at the top of the stream: "Since you last
// looked: …", dismissed by its ✕ (`dismissNews`: the background forgets it too), replaced by the next one and cleared by
// `news{text: null}`. It is never a chat message.
//
// Everything Claude, a page, a terminal or a connector says is shown as text: answers go through
// markdown.ts (DOM nodes, never HTML), everything else is a Preact text child, which is escaped.
// The page runs under a strict policy (no network, no inline scripts, only its own files) and talks
// to the background only through window.singularity.send / onMessage.
//
// The same page is the plugin's own page (the panel, or a plugin tab: the app shows it only while
// the plugin is approved with `today`), whose messages background.ts routes to Today. The page
// can't know where it is, so `Root` sends the first `hello` and its answer decides: Today's state
// (a day key, no topic id) draws today-view.tsx, a topic's draws App, which takes that answer as
// its own first hello (no second one).
import { Fragment, render } from "preact";
import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks";
import { ItemCard, PermissionCard, type PermissionEntry } from "./cards.tsx";
import { TodayView } from "./today-view.tsx";
import type { Message, ToolLine } from "./conversation.ts";
import { render as renderMarkdown } from "./markdown.ts";
import {
  ANSWER_LOCKOUT_MS,
  applyDelta,
  canSend,
  type CardData,
  composeButtons,
  cardData,
  DRAFT_DELAY_MS,
  EMPTY_CHAT,
  firstStaleIndex,
  isOutcome,
  isState,
  isTodayState,
  type Item,
  items as itemsFrom,
  keyAction,
  type Outcome,
  type Permission,
  placeholder,
  PROBLEM_SHOWN_MS,
  QUEUED_LABEL,
  SENDING_LABEL,
  splitMarkers,
  STALE_LINE,
  statusNotice,
  type TodayState,
  type TopicState,
} from "./stream-view.ts";

/** A tool line's text; a failed one says so in words (not only by its look), once. The suffix is
 *  conversation.ts's FAILED_SUFFIX, spelled out: that module reads files and can't be loaded here. */
const FAILED_WORDS = " — not done";
function toolText(tool: ToolLine): string {
  return tool.status === "failed" && !tool.text.endsWith(FAILED_WORDS) ? tool.text + FAILED_WORDS : tool.text;
}

/** The page's bridge (window.singularity in the app; a fake in tests). */
export type Bridge = {
  send(payload: unknown): Promise<unknown>;
  onMessage(handler: (payload: unknown) => void): void;
};

declare global {
  interface Window {
    singularity: Bridge;
  }
}

/** A message to the background: its `type` and its fields (see background.ts). */
type Payload = { type: string; [field: string]: unknown };
type Request = (payload: Payload) => Promise<unknown>;

function errorOf(value: unknown): string | null {
  const error = (value as { error?: unknown } | null)?.error;
  return typeof error === "string" ? error : null;
}

/** What the cards need: the strip's items, their data, and what a click does. */
type CardsView = { items: Item[]; cards: Record<string, CardData>; stage: (tabID: string) => void };

/** The queue of a state that has none (one array, so the stream's layout effect doesn't rerun for it). */
const NO_QUEUE: { id: string; text: string }[] = [];

/** Puts the keyboard in the chat box (the one `textarea` labelled "Message"). */
function focusInput(): void {
  const input = document.querySelector('textarea[aria-label="Message"]') as HTMLTextAreaElement | null;
  input?.focus();
}

/**
 * The bridge as the views see it: `onMessage` may be set by whichever view is drawn, after the
 * first hello came back; pushes that came before wait for it (at most 1000, as the app's own queue).
 */
function relay(bridge: Bridge): Bridge {
  let handler: ((payload: unknown) => void) | null = null;
  const waiting: unknown[] = [];
  bridge.onMessage((payload) => {
    if (handler !== null) handler(payload);
    else if (waiting.length < 1000) waiting.push(payload);
  });
  return {
    send: (payload) => bridge.send(payload),
    onMessage(next) {
      handler = next;
      for (const payload of waiting.splice(0)) next(payload);
    },
  };
}

/** Sends the first hello and draws the view its answer is for: a topic's (App) or Today's. */
function Root({ bridge }: { bridge: Bridge }) {
  const [first, setFirst] = useState<{ kind: "topic"; state: TopicState } | { kind: "today"; state: TodayState } | null>(null);
  const [failed, setFailed] = useState<string | null>(null);

  async function greet() {
    setFailed(null);
    let reply: unknown;
    try {
      reply = await bridge.send({ type: "hello" });
    } catch (error) {
      reply = { error: error instanceof Error ? error.message : String(error) };
    }
    if (isState(reply)) setFirst({ kind: "topic", state: reply });
    else if (isTodayState(reply)) setFirst({ kind: "today", state: reply });
    else setFailed(errorOf(reply) ?? "The plugin didn't answer.");
  }

  useEffect(() => {
    void greet();
  }, []);

  if (first === null) {
    return (
      <div class="app">
        {failed === null
          ? <p class="notice quiet">Opening…</p>
          : (
            <div class="notice warn">
              <p>{failed}</p>
              <button type="button" onClick={() => void greet()}>Try Again</button>
            </div>
          )}
      </div>
    );
  }
  return first.kind === "today" ? <TodayView bridge={bridge} first={first.state} /> : <App bridge={bridge} first={first.state} />;
}

/** A topic's stream page; `first` is the answer to the page's first hello (sent by `Root`). */
function App({ bridge, first }: { bridge: Bridge; first: TopicState }) {
  const [state, setState] = useState<TopicState | null>(null);
  /** Why there is no state yet (the plugin didn't answer the first hello). */
  const [failed, setFailed] = useState<string | null>(null);
  const [items, setItems] = useState<Item[]>([]);
  const [cards, setCards] = useState<Record<string, CardData>>({});
  const [permissions, setPermissions] = useState<PermissionEntry[]>([]);
  const [draft, setDraft] = useState("");
  /** A short line under the stream: a refused click or request. */
  const [problem, setProblem] = useState<string | null>(null);
  /** The news line since the owner last looked (untrusted text), until dismissed or replaced. */
  const [news, setNews] = useState<string | null>(null);
  const problemTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const draftTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  /** Until when the permission cards' buttons ignore clicks (they just changed). */
  const lockedUntil = useRef(0);
  const resyncing = useRef(false);
  /** The draft is taken from the first `hello` answer only; later states carry an old one. */
  const restored = useRef(false);
  /** The newest state, for handlers made before it came. */
  const current = useRef<TopicState | null>(null);

  const lockAnswers = () => (lockedUntil.current = Date.now() + ANSWER_LOCKOUT_MS);

  /** Open cards the background lists that the page doesn't have yet (a page opened after the post). */
  function addPermissions(list: Permission[], messageCount: number) {
    setPermissions((entries) => {
      const fresh = list.filter((p) => !entries.some((e) => e.permission.id === p.id));
      if (fresh.length === 0) return entries;
      lockAnswers();
      return [...entries, ...fresh.map((permission) => ({ permission, after: messageCount }))];
    });
  }

  function ended(id: string, outcome: Outcome) {
    setPermissions((entries) => entries.map((e) => (e.permission.id === id && e.outcome === undefined ? { ...e, outcome } : e)));
    lockAnswers();
  }

  function show(next: TopicState) {
    current.current = next;
    addPermissions(next.permissions ?? [], next.messages.length);
    // An open card the background no longer lists, with no word on how it ended, can't be answered.
    const open = new Set((next.permissions ?? []).map((p) => p.id));
    setPermissions((entries) => {
      const stale = entries.some((e) => e.outcome === undefined && !e.gone && !open.has(e.permission.id));
      return stale ? entries.map((e) => (e.outcome === undefined && !e.gone && !open.has(e.permission.id) ? { ...e, gone: true } : e)) : entries;
    });
  }

  /** Takes a state unless a newer one is already shown. */
  function accept(next: TopicState) {
    setState((now) => {
      if (now !== null && next.version < now.version) return now;
      return next;
    });
    show(next);
  }

  async function request(payload: Payload): Promise<unknown> {
    let reply: unknown;
    try {
      reply = await bridge.send(payload);
    } catch (error) {
      reply = { error: error instanceof Error ? error.message : String(error) };
    }
    if (isState(reply)) {
      if (payload.type === "hello") {
        // The whole state as it is now, whatever its version (a restarted background counts from 0).
        setState(reply);
        show(reply);
      } else accept(reply);
    }
    return reply;
  }

  function say(text: string | null) {
    if (problemTimer.current !== null) clearTimeout(problemTimer.current);
    problemTimer.current = null;
    setProblem(text);
    if (text !== null) problemTimer.current = setTimeout(() => setProblem(null), PROBLEM_SHOWN_MS);
  }

  /** Takes the first hello's answer (`given`, from Root), or asks again (Try Again). */
  async function greet(given?: TopicState) {
    setFailed(null);
    let reply: unknown;
    if (given !== undefined) {
      reply = given;
      setState(given);
      show(given);
    } else reply = await request({ type: "hello" });
    if (!isState(reply)) {
      setFailed(errorOf(reply) ?? "The topic agent didn't answer.");
      return;
    }
    if (!restored.current) {
      restored.current = true;
      const kept = reply.draft;
      if (typeof kept === "string" && kept !== "") setDraft((typed) => (typed === "" ? kept : typed));
    }
  }

  function resync() {
    if (resyncing.current) return;
    resyncing.current = true;
    void request({ type: "hello" }).finally(() => (resyncing.current = false));
  }

  useEffect(() => {
    // The first hello's answer first: pushes that came while it was on its way (kept by `relay`)
    // then go through `accept`'s version check, so a newer state isn't overwritten by it.
    void greet(first);
    bridge.onMessage((message: unknown) => {
      const m = message as Record<string, unknown> | null;
      if (m === null || typeof m !== "object") return;
      switch (m.type) {
        case "state": {
          const { type: _type, ...rest } = m;
          if (isState(rest)) accept(rest);
          break;
        }
        case "delta":
          if (typeof m.text === "string" && typeof m.version === "number") {
            const delta = { text: m.text, version: m.version };
            setState((now) => {
              if (now === null) return now;
              const next = applyDelta(now, delta);
              if (next === null) queueMicrotask(resync);
              if (next !== null) current.current = next;
              return next ?? now;
            });
          }
          break;
        case "cards": {
          const list = itemsFrom(m.items);
          setItems(list);
          // Card data of items no longer in the strip goes.
          setCards((now) => Object.fromEntries(Object.entries(now).filter(([id]) => list.some((i) => i.tabID === id))));
          break;
        }
        case "card": {
          const data = cardData(m.data);
          if (typeof m.tabID === "string" && data !== null) {
            const tabID = m.tabID;
            setCards((now) => ({ ...now, [tabID]: data }));
          }
          break;
        }
        case "permission": {
          const p = m as unknown as Permission;
          if (typeof p.id === "string" && typeof p.tool === "string" && typeof p.server === "string"
              && typeof p.summary === "string" && typeof p.input === "string") {
            addPermissions([{ id: p.id, tool: p.tool, server: p.server, summary: p.summary, input: p.input }], current.current?.messages.length ?? 0);
          }
          break;
        }
        case "permissionEnded":
          if (typeof m.id === "string" && isOutcome(m.outcome)) ended(m.id, m.outcome);
          break;
        case "news":
          if (typeof m.text === "string" && m.text.trim() !== "") setNews(m.text.slice(0, 1000));
          else if (m.text === null) setNews(null);
          break;
        case "focus":
          // The app's New Chat: the keyboard goes to the chat box (the app made this page's web
          // view the window's first responder; it carries nothing else).
          focusInput();
          break;
      }
    });
  }, []);

  async function stage(tabID: string) {
    const reply = await request({ type: "stage", tabID });
    const answer = reply as { ok?: unknown } | null;
    if (answer?.ok === true) say(null);
    else say("Couldn't show it on the stage: " + (errorOf(reply) ?? "no answer") );
  }

  async function answer(id: string, allow: boolean) {
    if (Date.now() < lockedUntil.current) return;
    const entry = permissions.find((e) => e.permission.id === id);
    if (!entry || entry.outcome !== undefined || entry.gone) return;
    const reply = await request({ type: "permit", id, allow });
    if (isState(reply)) ended(id, allow ? "allowed" : "denied");
    else say(errorOf(reply) ?? "The topic agent didn't answer.");
  }

  /** Typing: the draft is kept 300 ms after the last keystroke. */
  function edit(text: string) {
    setDraft(text);
    if (draftTimer.current !== null) clearTimeout(draftTimer.current);
    draftTimer.current = setTimeout(() => {
      draftTimer.current = null;
      void request({ type: "draft", text });
    }, DRAFT_DELAY_MS);
  }

  /**
   * Sends the draft (`send`; queued by the background while the agent answers) or, with `now`, sends
   * it with the queue at once (`sendNow`, which may go with an empty draft when something is
   * queued). The input and the kept draft are cleared at once: the reply can take a while (the first
   * message for a Space waits for connector discovery), and what the owner types meanwhile is a new
   * draft, kept as usual. A refused send puts the text back if the input is still empty (the
   * background keeps nothing of it).
   */
  async function send(now = false) {
    const text = draft.trim();
    if (state === null || !canSend(state.status)) return;
    if (text === "" && !(now && (state.queue?.length ?? 0) > 0)) return;
    setDraft("");
    if (draftTimer.current !== null) clearTimeout(draftTimer.current);
    draftTimer.current = null;
    void request({ type: "draft", text: "" });
    const reply = await request({ type: now ? "sendNow" : "send", text });
    if (!isState(reply)) {
      say(errorOf(reply) ?? "The topic agent didn't answer.");
      if (text !== "") {
        setDraft((typed) => {
          if (typed !== "") return typed;
          void request({ type: "draft", text });
          return text;
        });
      }
      return;
    }
    say(null);
    // Only the sent text itself goes; anything typed since stays.
    setDraft((typed) => (typed.trim() === text ? "" : typed));
  }

  /** The ✕ on a queued bubble: takes that message back. */
  async function unqueue(id: string) {
    const reply = await request({ type: "unqueue", id });
    if (isState(reply)) say(null);
    else say(errorOf(reply) ?? "The topic agent didn't answer.");
  }

  async function newChat() {
    const reply = await request({ type: "newChat" });
    if (isState(reply)) setPermissions((entries) => entries.filter((e) => e.outcome === undefined && !e.gone));
  }

  if (state === null) {
    return (
      <div class="app">
        {failed === null
          ? <p class="notice quiet">Opening the topic…</p>
          : (
            <div class="notice warn">
              <p>{failed}</p>
              <button type="button" onClick={() => void greet()}>Try Again</button>
            </div>
          )}
      </div>
    );
  }

  const view: CardsView = { items, cards, stage: (tabID) => void stage(tabID) };
  return (
    <div class="app">
      {news !== null && <News text={news} dismiss={() => {
        setNews(null);
        // The background forgets it too, so the next page (or a restart) doesn't show it again.
        void request({ type: "dismissNews" });
      }} />}
      <Conversation messages={state.messages} view={view} permissions={permissions} answer={(id, allow) => void answer(id, allow)}
        queue={state.queue ?? NO_QUEUE} sending={state.sendAfterStop ?? null} unqueue={(id) => void unqueue(id)} />
      <Footer state={state} draft={draft} edit={edit} send={() => void send()} sendNow={() => void send(true)} problem={problem}
        stop={() => void request({ type: "stop" })} newChat={() => void newChat()} />
    </div>
  );
}

/** The news line: drawn as a text child (escaped), with a ✕ that dismisses it (here and in the background). */
function News({ text, dismiss }: { text: string; dismiss: () => void }) {
  return (
    <div class="news" role="status">
      <p class="news-text">{"Since you last looked: " + text}</p>
      <button type="button" class="plain news-dismiss" aria-label="Dismiss" onClick={dismiss}>✕</button>
    </div>
  );
}

function Conversation(props: {
  messages: Message[];
  view: CardsView;
  permissions: PermissionEntry[];
  answer: (id: string, allow: boolean) => void;
  queue: { id: string; text: string }[];
  sending: string | null;
  unqueue: (id: string) => void;
}) {
  const { messages, view, permissions, queue, sending } = props;
  const list = useRef<HTMLElement>(null);
  // Follow the answer as it grows, unless the owner scrolled up to read; where they were is kept
  // while the page lives (each topic has its own page).
  const stick = useRef(true);
  const saved = useRef(0);
  const keepPlace = () => {
    const element = list.current;
    if (!element || element.clientHeight === 0) return;
    if (stick.current) element.scrollTop = element.scrollHeight;
    else if (element.scrollTop !== saved.current) element.scrollTop = saved.current;
  };
  useLayoutEffect(keepPlace, [messages, view.cards, permissions, queue, sending]);
  // A page taken off screen and shown again (another topic, a window resized) keeps its place.
  useEffect(() => {
    if (typeof window === "undefined") return;
    window.addEventListener("resize", keepPlace);
    return () => window.removeEventListener("resize", keepPlace);
  }, []);
  const onScroll = () => {
    const element = list.current;
    if (!element || element.clientHeight === 0) return;
    stick.current = element.scrollHeight - element.scrollTop - element.clientHeight < 40;
    saved.current = element.scrollTop;
  };

  const stale = firstStaleIndex(messages);
  const cardsAfter = (n: number) =>
    permissions
      .filter((e) => (n === messages.length ? e.after >= n : e.after === n))
      .map((e) => <PermissionCard key={e.permission.id} entry={e} answer={props.answer} />);
  return (
    <main class="messages" ref={list} onScroll={onScroll}>
      {messages.length === 0 && permissions.length === 0 && <p class="empty">{EMPTY_CHAT}</p>}
      {cardsAfter(0).length > 0 && messages.length > 0 && cardsAfter(0)}
      {messages.map((message, i) => (
        <Fragment key={i}>
          {i === stale && <p class="stale-line">{STALE_LINE}</p>}
          <MessageView message={message} view={view} />
          {cardsAfter(i + 1)}
        </Fragment>
      ))}
      {messages.length === 0 && cardsAfter(0)}
      {sending !== null && sending !== "" && <Waiting key="sending" kind="sending" text={sending} />}
      {queue.map((q) => <Waiting key={q.id} kind="queued" text={q.text} takeBack={() => props.unqueue(q.id)} />)}
    </main>
  );
}

/**
 * A message of the owner's that hasn't gone yet: dimmed, the text as a text child (escaped), its
 * label, and for a queued one a ✕ that takes it back.
 */
function Waiting({ kind, text, takeBack }: { kind: "queued" | "sending"; text: string; takeBack?: () => void }) {
  return (
    <div class={"message user " + kind}>
      <span class="queued-text">{text}</span>
      <span class="queued-footer">
        <span class="queued-label">{kind === "queued" ? QUEUED_LABEL : SENDING_LABEL}</span>
        {takeBack && <button type="button" class="plain queued-take-back" aria-label="Take back" onClick={takeBack}>✕</button>}
      </span>
    </div>
  );
}

/** The card for a topic item the agent named, when it is in the strip and its data came. */
function NamedItem({ tabID, view }: { tabID: string; view: CardsView }) {
  const item = view.items.find((i) => i.tabID === tabID);
  const data = view.cards[tabID];
  if (!item || !data) return null;
  return <ItemCard item={item} data={data} onStage={view.stage} />;
}

function MessageView({ message, view }: { message: Message; view: CardsView }) {
  const classes = "message " + message.role + (message.stale ? " stale" : "");
  if (message.role === "user") return <div class={classes}>{message.text}</div>;
  const pieces = message.text === "" ? [] : splitMarkers(message.text);
  const named = [...new Set((message.tools ?? []).map((t: ToolLine) => t.tabID).filter((id): id is string => typeof id === "string"))];
  return (
    <>
      {pieces.map((piece, i) =>
        "tabID" in piece
          ? <NamedItem key={"m" + i} tabID={piece.tabID} view={view} />
          : <Answer key={"t" + i} classes={classes} text={piece.text} />)}
      {message.tools && message.tools.length > 0 && (
        <ul class={"tools" + (message.stale ? " stale" : "")}>
          {message.tools.map((tool, i) => <li key={i} class={"tool " + tool.status}>{toolText(tool)}</li>)}
        </ul>
      )}
      {named.map((tabID) => <NamedItem key={tabID} tabID={tabID} view={view} />)}
    </>
  );
}

/** An answer, drawn by markdown.ts (DOM nodes only, never HTML). Preact leaves its children alone. */
function Answer({ classes, text }: { classes: string; text: string }) {
  const box = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => {
    box.current?.replaceChildren(...renderMarkdown(text));
  }, [text]);
  return <div class={classes} ref={box} />;
}

function Footer(props: {
  state: TopicState;
  draft: string;
  edit: (text: string) => void;
  send: () => void;
  sendNow: () => void;
  stop: () => void;
  newChat: () => void;
  problem: string | null;
}) {
  const { state, draft } = props;
  const input = useRef<HTMLTextAreaElement>(null);
  const notice = statusNotice(state);
  const sendable = canSend(state.status);

  // When the page loads the input takes the focus, unless something else on the page has it.
  useEffect(() => {
    const element = input.current;
    const active = document.activeElement;
    if (element && (active === null || active === document.body)) element.focus();
  }, []);

  // Grow with the text, up to the limit in stream.css.
  useLayoutEffect(() => {
    const element = input.current;
    if (!element || !element.style) return;
    element.style.height = "auto";
    element.style.height = element.scrollHeight + "px";
  }, [draft]);

  return (
    <footer class="footer">
      {notice && (notice.warn
        ? <div class="notice warn"><p>{notice.text}</p></div>
        : <p class="status">{notice.text}</p>)}
      {props.problem && <p class="problem">{props.problem}</p>}
      <div class="compose">
        <textarea
          ref={input}
          rows={1}
          value={draft}
          aria-label="Message"
          placeholder={placeholder(state.title)}
          onInput={(event) => props.edit((event.currentTarget as HTMLTextAreaElement).value)}
          onKeyDown={(event) => {
            if (keyAction(event) === "send") {
              event.preventDefault();
              props.send();
            }
          }}
        />
        {composeButtons(state.status).map((kind) => {
          switch (kind) {
            case "stop":
              return <button key="stop" type="button" onClick={props.stop}>Stop</button>;
            case "sendNow":
              return <button key="sendNow" type="button" disabled={draft.trim() === "" && (state.queue?.length ?? 0) === 0} onClick={props.sendNow}>Send Now</button>;
            case "send":
              return <button key="send" type="button" disabled={!sendable || draft.trim() === ""} onClick={props.send}>Send</button>;
          }
        })}
      </div>
      <div class="actions">
        <button type="button" class="plain" onClick={props.newChat}>New Chat</button>
      </div>
    </footer>
  );
}

let stylesheetAdded = false;

/** Draws the page into `root`, talking to the background through `bridge`. */
export function start(root: HTMLElement, bridge: Bridge): void {
  // A script page gets a plain shell page with no stylesheet; the policy allows the plugin's own.
  if (!stylesheetAdded) {
    stylesheetAdded = true;
    const link = document.createElement("link");
    link.rel = "stylesheet";
    link.href = "./stream.css";
    document.head.appendChild(link);
  }
  render(<Root bridge={relay(bridge)} />, root);
}

// In Singularity (tests import the page and call start themselves).
if (typeof window !== "undefined" && window.singularity) start(document.getElementById("root")!, window.singularity);
