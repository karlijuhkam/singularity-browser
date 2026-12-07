/** @jsxImportSource preact */
// The topic's stream page, shown in the topic view's stream column (one copy per topic). A stub for
// now: the real page (the conversation, the cards, the permission cards, the input) is plan 2's
// Task 9. The messages it will use are listed at the top of background.ts.
import { render } from "preact";

function Stream() {
  return <p style={{ font: "13px -apple-system, sans-serif", color: "GrayText", padding: "16px" }}>The topic's stream is not built yet.</p>;
}

render(<Stream />, document.body);
