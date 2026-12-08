/** @jsxImportSource preact */
// The cards in a topic's stream (stream.tsx draws the rest):
// - an item card: a picture of one of the topic's pages (snapshot, title, host) or terminals (its
//   last rows in mono and a state dot), from singularity.topic.card. A click asks the background to
//   put the item on the stage (`stage{tabID}`), which the app may refuse (a read-only Space, R-26).
// - a permission card: a connector call waiting for the owner (R-28, R-29, R-33): the server, the
//   tool, the one-line summary and the whole input, with Allow once and Deny; once it ended, how.
// Everything shown comes from pages, programs, connectors or the model: untrusted text. It is only
// ever a Preact text child (escaped). The one attribute made from the data is a picture's address,
// and only as `data:image/jpeg;base64,` + a string that is base64 and nothing else (jpegSource).
import type { CardData, Item, Outcome, Permission } from "./stream-view.ts";
import { jpegSource, outcomeText, serverName, stateLabel } from "./stream-view.ts";

const KNOWN_STATES = new Set(["working", "waiting", "done", "idle"]);

/** An item's card; the whole card is the button that puts the item on the stage. */
export function ItemCard(props: { item: Item; data: CardData; onStage: (tabID: string) => void }) {
  const { item, data } = props;
  const stage = () => props.onStage(item.tabID);
  const onKeyDown = (event: KeyboardEvent) => {
    if (event.key === "Enter" || event.key === " ") {
      event.preventDefault();
      stage();
    }
  };
  const title = data.title !== "" ? data.title : item.title;
  if (data.kind === "page") {
    const picture = jpegSource(data.jpeg);
    return (
      <div class="card page" role="button" tabIndex={0} aria-label="Show on the stage" onClick={stage} onKeyDown={onKeyDown}>
        {picture !== null && <img class="card-picture" src={picture} alt="" />}
        <div class="card-text">
          <div class="card-title">{title}</div>
          <div class="card-host">{data.host}</div>
        </div>
      </div>
    );
  }
  const state = KNOWN_STATES.has(data.state) ? data.state : "unknown";
  return (
    <div class="card terminal" role="button" tabIndex={0} aria-label="Show on the stage" onClick={stage} onKeyDown={onKeyDown}>
      <div class="card-bar">
        <span class="card-title">{title}</span>
        <span class="card-state">
          <span class={"dot " + state} />
          {stateLabel(state)}
        </span>
      </div>
      {data.rows.length > 0 && <pre class="rows">{data.rows.join("\n")}</pre>}
    </div>
  );
}

/** One permission card as the page keeps it: open, or ended (and how). */
export type PermissionEntry = {
  permission: Permission;
  /** How many messages there were when it came: it is drawn after them. */
  after: number;
  outcome?: Outcome;
  /** It left the background's list without the page learning how. */
  gone?: boolean;
};

/**
 * A connector call waiting for the owner. The buttons are never default buttons and can't be
 * reached with Tab from the input (so Return or Space typed there can't press them); `answer`
 * ignores clicks for a moment after the cards changed (stream.tsx, ANSWER_LOCKOUT_MS).
 */
export function PermissionCard(props: { entry: PermissionEntry; answer: (id: string, allow: boolean) => void }) {
  const { permission, outcome, gone } = props.entry;
  const open = outcome === undefined && !gone;
  return (
    <div class={"permission" + (open ? "" : " ended")}>
      <p class="permission-head">
        <span class="permission-server">{serverName(permission.server)}</span>
        {" wants to use "}
        <span class="permission-tool">{permission.tool}</span>
      </p>
      <p class="permission-summary">{permission.summary}</p>
      <pre class="input">{permission.input}</pre>
      {open
        ? (
          <div class="permission-buttons">
            <button type="button" tabIndex={-1} onClick={() => props.answer(permission.id, true)}>Allow once</button>
            <button type="button" tabIndex={-1} onClick={() => props.answer(permission.id, false)}>Deny</button>
          </div>
        )
        : <p class={"outcome " + (outcome === "allowed" ? "allowed" : "denied")}>{outcome ? outcomeText(outcome) : "No longer waiting"}</p>}
    </div>
  );
}
