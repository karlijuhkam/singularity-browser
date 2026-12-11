/** @jsxImportSource preact */
// Today's page: the plugin's own page (the right-hand panel, or a plugin tab), which the app shows
// only while the plugin is approved with `today`. stream.tsx draws it when the first `hello` answer
// is Today's state (today.ts; background.ts routes the panel's messages there). A topic's stream
// page is stream.tsx's App and is not changed by this.
//
// It is the day's chat: the owner's messages on the right, Today's answers (markdown.ts: DOM nodes,
// never HTML) and its tool lines, its connector cards (cards.tsx's PermissionCard, answered with
// `permit`), and Close buttons for the topics Today offered to close. With no day running and an
// empty chat it shows two buttons, Walk through and Just go (`morning{mode}`), above the input;
// after one press both are disabled until the next state comes (a refusal brings none).
// Above the input there is one line about the day: "2 / 3 · 1 h 40 min of 4 h" (stream-view.ts's
// daySummary). There is no list of the day's items unless Today writes one.
//
// The messages it sends are today.ts's: hello, send, stop, permit, morning, newChat, closeTopic. A
// send while Today answers is queued by the background (a dimmed "Queued" bubble; Today has no take
// back and no Send now), and no draft is kept.
//
// Everything in it (answers, tool lines, card fields, offered titles) is untrusted text: a Preact
// text child (escaped) or markdown.ts's DOM nodes. No button here is a default one: every button
// is type="button", and the cards' and Close buttons can't be reached with Tab from the input.
import { Fragment } from "preact";
import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks";
import { PermissionCard, type PermissionEntry } from "./cards.tsx";
import type { Message, ToolLine } from "./conversation.ts";
import { render as renderMarkdown } from "./markdown.ts";
import {
  ANSWER_LOCKOUT_MS,
  applyDelta,
  canSend,
  type CloseOffer,
  daySummary,
  firstStaleIndex,
  isOutcome,
  isTodayState,
  keyAction,
  MORNING_BUTTONS,
  MORNING_QUESTION,
  offersOf,
  type Outcome,
  type Permission,
  PROBLEM_SHOWN_MS,
  QUEUED_LABEL,
  showsMorning,
  STALE_LINE,
  TODAY_EMPTY,
  TODAY_PLACEHOLDER,
  todayNotice,
  type TodayState,
} from "./stream-view.ts";

/** The page's bridge (stream.tsx hands over the window's, or a test's fake). */
export type TodayBridge = {
  send(payload: unknown): Promise<unknown>;
  onMessage(handler: (payload: unknown) => void): void;
};

type Payload = { type: string; [field: string]: unknown };

const FAILED_WORDS = " — not done";
const NOT_ANSWERED = "Today didn't answer.";

function errorOf(value: unknown): string | null {
  const error = (value as { error?: unknown } | null)?.error;
  return typeof error === "string" ? error : null;
}

function toolText(tool: ToolLine): string {
  return tool.status === "failed" && !tool.text.endsWith(FAILED_WORDS) ? tool.text + FAILED_WORDS : tool.text;
}

/** Today's page, from the first `hello` answer (`first`). */
export function TodayView({ bridge, first }: { bridge: TodayBridge; first: TodayState }) {
  const [state, setState] = useState<TodayState>(first);
  const [permissions, setPermissions] = useState<PermissionEntry[]>([]);
  /** The Close offers: the latest state's, plus any `offerClose` post since. */
  const [offers, setOffers] = useState<CloseOffer[]>(offersOf(first.offers));
  /** Topics whose Close was pressed: not sent twice (kept across states) until Today offers it again. */
  const [pressed, setPressed] = useState<string[]>([]);
  const [draft, setDraft] = useState("");
  const [problem, setProblem] = useState<string | null>(null);
  const problemTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const lockedUntil = useRef(0);
  const resyncing = useRef(false);
  const current = useRef<TodayState>(first);
  const pressedNow = useRef(new Set<string>());
  /** A morning button was pressed: both stay disabled until the next state comes. */
  const [morningPressed, setMorningPressed] = useState(false);
  const morningNow = useRef(false);

  const lockAnswers = () => (lockedUntil.current = Date.now() + ANSWER_LOCKOUT_MS);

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

  /** What a new state brings besides itself: its cards, and its offers (they replace the page's). */
  function show(next: TodayState) {
    current.current = next;
    addPermissions(Array.isArray(next.permissions) ? next.permissions : [], next.messages.length);
    const open = new Set((next.permissions ?? []).map((p) => p.id));
    setPermissions((entries) => {
      const stale = entries.some((e) => e.outcome === undefined && !e.gone && !open.has(e.permission.id));
      return stale ? entries.map((e) => (e.outcome === undefined && !e.gone && !open.has(e.permission.id) ? { ...e, gone: true } : e)) : entries;
    });
    setOffers(offersOf(next.offers));
    morningNow.current = false;
    setMorningPressed(false);
  }

  /** Takes a state unless a newer one is shown; `whole` (a hello's) is taken whatever its version. */
  function accept(next: TodayState, whole = false) {
    if (!whole && next.version < current.current.version) return;
    setState(next);
    show(next);
  }

  async function request(payload: Payload): Promise<unknown> {
    let reply: unknown;
    try {
      reply = await bridge.send(payload);
    } catch (error) {
      reply = { error: error instanceof Error ? error.message : String(error) };
    }
    if (isTodayState(reply)) accept(reply, payload.type === "hello");
    return reply;
  }

  function say(text: string | null) {
    if (problemTimer.current !== null) clearTimeout(problemTimer.current);
    problemTimer.current = null;
    setProblem(text);
    if (text !== null) problemTimer.current = setTimeout(() => setProblem(null), PROBLEM_SHOWN_MS);
  }

  function resync() {
    if (resyncing.current) return;
    resyncing.current = true;
    void request({ type: "hello" }).finally(() => (resyncing.current = false));
  }

  useEffect(() => {
    show(first);
    bridge.onMessage((message: unknown) => {
      const m = message as Record<string, unknown> | null;
      if (m === null || typeof m !== "object") return;
      switch (m.type) {
        case "state": {
          const { type: _type, ...rest } = m;
          if (isTodayState(rest)) accept(rest);
          break;
        }
        case "delta":
          if (typeof m.text === "string" && typeof m.version === "number") {
            const next = applyDelta(current.current, { text: m.text, version: m.version });
            if (next === null) resync();
            else if (next !== current.current) {
              current.current = next;
              setState(next);
            }
          }
          break;
        case "permission": {
          const p = m as unknown as Permission;
          if (typeof p.id === "string" && typeof p.tool === "string" && typeof p.server === "string"
              && typeof p.summary === "string" && typeof p.input === "string") {
            addPermissions([{ id: p.id, tool: p.tool, server: p.server, summary: p.summary, input: p.input }], current.current.messages.length);
          }
          break;
        }
        case "permissionEnded":
          if (typeof m.id === "string" && isOutcome(m.outcome)) ended(m.id, m.outcome);
          break;
        case "offerClose": {
          const [offer] = offersOf([{ topicID: m.topicID, title: m.title }]);
          if (!offer) break;
          setOffers((now) => (now.some((o) => o.topicID === offer.topicID) ? now : [...now, offer]));
          // Offered again (a later turn): its button can be pressed once more.
          pressedNow.current.delete(offer.topicID);
          setPressed((now) => now.filter((id) => id !== offer.topicID));
          break;
        }
        case "focus":
          (document.querySelector('textarea[aria-label="Message"]') as HTMLTextAreaElement | null)?.focus();
          break;
      }
    });
  }, []);

  async function answer(id: string, allow: boolean) {
    if (Date.now() < lockedUntil.current) return;
    const entry = permissions.find((e) => e.permission.id === id);
    if (!entry || entry.outcome !== undefined || entry.gone) return;
    const reply = await request({ type: "permit", id, allow });
    if (isTodayState(reply)) ended(id, allow ? "allowed" : "denied");
    else say(errorOf(reply) ?? NOT_ANSWERED);
  }

  /** Sends the draft (queued by the background while Today answers); a refusal puts it back. */
  async function send() {
    const text = draft.trim();
    if (text === "" || !canSend(state.status)) return;
    setDraft("");
    const reply = await request({ type: "send", text });
    if (!isTodayState(reply)) {
      say(errorOf(reply) ?? NOT_ANSWERED);
      setDraft((typed) => (typed === "" ? text : typed));
      return;
    }
    say(null);
  }

  async function morning(mode: "walk" | "go") {
    if (morningNow.current) return;
    morningNow.current = true;
    setMorningPressed(true);
    const reply = await request({ type: "morning", mode });
    if (isTodayState(reply)) say(null);
    else say(errorOf(reply) ?? NOT_ANSWERED);
  }

  /** A Close button: sends `closeTopic` once; the button stays disabled whatever the answer. */
  async function close(topicID: string) {
    if (pressedNow.current.has(topicID)) return;
    pressedNow.current.add(topicID);
    setPressed((now) => [...now, topicID]);
    const reply = await request({ type: "closeTopic", topicID });
    if ((reply as { ok?: unknown } | null)?.ok === true) say(null);
    else say(errorOf(reply) ?? NOT_ANSWERED);
  }

  async function newChat() {
    const reply = await request({ type: "newChat" });
    if (isTodayState(reply)) setPermissions((entries) => entries.filter((e) => e.outcome === undefined && !e.gone));
  }

  return (
    <div class="app today">
      <Chat state={state} permissions={permissions} answer={(id, allow) => void answer(id, allow)}
        offers={offers} pressed={pressed} close={(id) => void close(id)} morning={(mode) => void morning(mode)} morningPressed={morningPressed} />
      <Footer state={state} draft={draft} edit={setDraft} send={() => void send()} problem={problem}
        stop={() => void request({ type: "stop" })} newChat={() => void newChat()} />
    </div>
  );
}

function Chat(props: {
  state: TodayState;
  permissions: PermissionEntry[];
  answer: (id: string, allow: boolean) => void;
  offers: CloseOffer[];
  pressed: string[];
  close: (topicID: string) => void;
  morning: (mode: "walk" | "go") => void;
  morningPressed: boolean;
}) {
  const { state, permissions, offers } = props;
  const messages = state.messages;
  const queue = state.queue ?? [];
  const list = useRef<HTMLElement>(null);
  const stick = useRef(true);
  useLayoutEffect(() => {
    const element = list.current;
    if (element && element.clientHeight !== 0 && stick.current) element.scrollTop = element.scrollHeight;
  }, [messages, permissions, offers, queue]);
  const onScroll = () => {
    const element = list.current;
    if (!element || element.clientHeight === 0) return;
    stick.current = element.scrollHeight - element.scrollTop - element.clientHeight < 40;
  };

  const stale = firstStaleIndex(messages);
  const cardsAfter = (n: number) =>
    permissions
      .filter((e) => (n === messages.length ? e.after >= n : e.after === n))
      .map((e) => <PermissionCard key={e.permission.id} entry={e} answer={props.answer} />);
  const morning = showsMorning(state);
  return (
    <main class="messages" ref={list} onScroll={onScroll}>
      {morning && (
        <div class="morning">
          <p>{MORNING_QUESTION}</p>
          <div class="morning-buttons">
            {MORNING_BUTTONS.map((b) => (
              <button key={b.mode} type="button" disabled={props.morningPressed || state.status === "answering"} onClick={() => props.morning(b.mode)}>{b.label}</button>
            ))}
          </div>
        </div>
      )}
      {!morning && messages.length === 0 && permissions.length === 0 && <p class="empty">{TODAY_EMPTY}</p>}
      {messages.map((message, i) => (
        <Fragment key={i}>
          {i === stale && <p class="stale-line">{STALE_LINE}</p>}
          <MessageView message={message} />
          {cardsAfter(i + 1)}
        </Fragment>
      ))}
      {cardsAfter(0).length > 0 && messages.length === 0 && cardsAfter(0)}
      {offers.map((offer) => (
        <div key={offer.topicID} class="offer">
          <span class="offer-title">{offer.title}</span>
          <button type="button" tabIndex={-1} disabled={props.pressed.includes(offer.topicID)} onClick={() => props.close(offer.topicID)}>Close</button>
        </div>
      ))}
      {queue.map((q) => (
        <div key={q.id} class="message user queued">
          <span class="queued-text">{q.text}</span>
          <span class="queued-footer"><span class="queued-label">{QUEUED_LABEL}</span></span>
        </div>
      ))}
    </main>
  );
}

function MessageView({ message }: { message: Message }) {
  const classes = "message " + message.role + (message.stale ? " stale" : "");
  if (message.role === "user") return <div class={classes}>{message.text}</div>;
  return (
    <>
      {message.text !== "" && <Answer classes={classes} text={message.text} />}
      {message.tools && message.tools.length > 0 && (
        <ul class={"tools" + (message.stale ? " stale" : "")}>
          {message.tools.map((tool, i) => <li key={i} class={"tool " + tool.status}>{toolText(tool)}</li>)}
        </ul>
      )}
    </>
  );
}

/** An answer, drawn by markdown.ts (DOM nodes only, never HTML). */
function Answer({ classes, text }: { classes: string; text: string }) {
  const box = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => {
    box.current?.replaceChildren(...renderMarkdown(text));
  }, [text]);
  return <div class={classes} ref={box} />;
}

function Footer(props: {
  state: TodayState;
  draft: string;
  edit: (text: string) => void;
  send: () => void;
  stop: () => void;
  newChat: () => void;
  problem: string | null;
}) {
  const { state, draft } = props;
  const input = useRef<HTMLTextAreaElement>(null);
  const notice = todayNotice(state);
  const summary = daySummary(state.day);

  useEffect(() => {
    const element = input.current;
    const active = document.activeElement;
    if (element && (active === null || active === document.body)) element.focus();
  }, []);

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
      {summary !== null && <p class="day-summary">{summary}</p>}
      <div class="compose">
        <textarea
          ref={input}
          rows={1}
          value={draft}
          aria-label="Message"
          placeholder={TODAY_PLACEHOLDER}
          onInput={(event) => props.edit((event.currentTarget as HTMLTextAreaElement).value)}
          onKeyDown={(event) => {
            if (keyAction(event) === "send") {
              event.preventDefault();
              props.send();
            }
          }}
        />
        {state.status === "answering"
          ? <button key="stop" type="button" onClick={props.stop}>Stop</button>
          : <button key="send" type="button" disabled={!canSend(state.status) || draft.trim() === ""} onClick={props.send}>Send</button>}
      </div>
      <div class="actions">
        <button type="button" class="plain" onClick={props.newChat}>New Chat</button>
      </div>
    </footer>
  );
}
