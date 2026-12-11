// Tests for Today's provider (Plugins/topic-agent/provider-today.ts) and the run it shares with the
// topic agent (provider-topic.ts, TopicRun). Run from the repo root:
//   Vendor/bun/bun test Tests/plugins/topic-agent-today.test.ts
// The real `claude` is never run: the SDK's query() is a small fake that starts the "program"
// through the options' spawnClaudeCodeProcess and asks canUseTool, as the real SDK would.
import { expect, test } from "bun:test";
import { existsSync } from "node:fs";
import { join } from "node:path";
import {
  TODAY_SYSTEM_PROMPT,
  TODAY_TOOL_NAMES,
  diaryWriteAllowed,
  secondBrainServer,
  todayDecision,
  todayOptions,
  todayTools,
  makeTodayServer,
} from "../../Plugins/topic-agent/provider-today.ts";
import { TopicRun, mcpParts, type QueryFunction, type SpawnedProgram } from "../../Plugins/topic-agent/provider-topic.ts";

/** A stand-in for zod where the plugin's packages aren't installed: every call and member is itself. */
const fakeZ: any = new Proxy(function () {}, { get: () => fakeZ, apply: () => fakeZ });
const PACKAGES = join(import.meta.dir, "../../Plugins/topic-agent/node_modules");

const SB = "claude_ai_Second_Brain";
const DAY = "2026-12-11";
const VAULT = "karlijuhkam/karli-personal";
const write = "mcp__" + SB + "__write_note";
const append = "mcp__" + SB + "__append_note";
const edit = "mcp__" + SB + "__edit_note";

function scope(extra: Partial<{ chosenServers: Set<string>; dayKeys: Set<string>; secondBrainServer: string | null }> = {}) {
  return { chosenServers: new Set<string>([SB]), dayKeys: new Set([DAY]), secondBrainServer: SB, ...extra };
}

// ---- diaryRule --------------------------------------------------------------------------------------

test("diaryRule: today's file in the personal vault is written without a card", async () => {
  const keys = new Set([DAY]);
  expect(diaryWriteAllowed(write, { vault: VAULT, path: "paevik/" + DAY + ".md", content: "# x" }, keys, SB)).toBe(true);
  expect(diaryWriteAllowed(append, { vault: VAULT, path: "paevik/" + DAY + ".md", text: "- y", message: "m" }, keys, SB)).toBe(true);
  expect(diaryWriteAllowed(edit, { vault: VAULT, path: "paevik/" + DAY + ".md", content: "# x", sha: "abc" }, keys, SB)).toBe(true);
  expect(await todayDecision(append, { vault: VAULT, path: "paevik/" + DAY + ".md", text: "- y" }, scope())).toBe("allow");
});

test("diaryRule: both day keys in the set pass (an ended day's file in a dayEnded turn)", async () => {
  const keys = new Set([DAY, "2026-12-10"]);
  for (const key of keys) {
    expect(diaryWriteAllowed(write, { vault: VAULT, path: "paevik/" + key + ".md", content: "x" }, keys, SB)).toBe(true);
    expect(await todayDecision(write, { vault: VAULT, path: "paevik/" + key + ".md", content: "x" }, scope({ dayKeys: keys }))).toBe("allow");
  }
});

test("diaryRule: anything else is a card, never a silent write", async () => {
  const cases: [string, Record<string, unknown>][] = [
    [write, { vault: VAULT, path: "paevik/2026-12-12.md", content: "x" }], // a key not in the set
    [write, { vault: "karlijuhkam/created-at", path: "paevik/" + DAY + ".md", content: "x" }], // the other vault
    [write, { vault: VAULT, path: "paevik/../x.md", content: "x" }],
    [write, { vault: VAULT, path: "paevik/" + DAY + ".md.bak", content: "x" }],
    [write, { vault: VAULT, path: "Paevik/" + DAY + ".md", content: "x" }],
    [write, { vault: VAULT, path: "/paevik/" + DAY + ".md", content: "x" }],
    [write, { vault: VAULT + " ", path: "paevik/" + DAY + ".md", content: "x" }],
    [write, { vault: VAULT, path: "paevik/" + DAY + ".md", content: "x", branch: "other" }], // a key the tool doesn't have
    [append, { vault: VAULT, path: "paevik/" + DAY + ".md", content: "x" }], // append's text is `text`
    ["mcp__" + SB + "__write_notes", { vault: VAULT, path: "paevik/" + DAY + ".md", content: "x" }],
    ["mcp__claude_ai_Other__write_note", { vault: VAULT, path: "paevik/" + DAY + ".md", content: "x" }], // another server
  ];
  for (const [tool, input] of cases) {
    expect(diaryWriteAllowed(tool, input, new Set([DAY]), SB)).toBe(false);
    expect(await todayDecision(tool, input, scope())).toBe("card");
  }
  // No Second Brain found: even today's file asks.
  const today = { vault: VAULT, path: "paevik/" + DAY + ".md", content: "x" };
  expect(diaryWriteAllowed(write, today, new Set([DAY]), null)).toBe(false);
  expect(await todayDecision(write, today, scope({ secondBrainServer: null }))).toBe("card");
  // A malformed day key in the set lets nothing through.
  expect(diaryWriteAllowed(write, { vault: VAULT, path: "paevik/../x.md", content: "x" }, new Set(["../x"]), SB)).toBe(false);
});

test("diaryRule: read_note follows the chosen-server rule, not the diary rule", async () => {
  const read = "mcp__" + SB + "__read_note";
  const input = { vault: VAULT, path: "paevik/" + DAY + ".md" };
  expect(diaryWriteAllowed(read, input, new Set([DAY]), SB)).toBe(false);
  expect(await todayDecision(read, input, scope({ chosenServers: new Set() }))).toBe("card");
  expect(await todayDecision(read, input, scope({ chosenServers: new Set([SB]) }))).toBe("allow");
  // A write to a chosen server still asks.
  expect(await todayDecision("mcp__claude_ai_Slack__slack_send_message", {}, scope({ chosenServers: new Set(["claude_ai_Slack"]) }))).toBe("card");
  expect(await todayDecision("mcp__claude_ai_Slack__slack_read_channel", {}, scope({ chosenServers: new Set(["claude_ai_Slack"]) }))).toBe("allow");
});

test("secondBrainServer: the reported connector named Second Brain, else null", () => {
  expect(secondBrainServer([{ name: "claude.ai Slack", url: "https://a" }, { name: "claude.ai Second Brain", url: "https://b" }])).toBe(SB);
  expect(secondBrainServer([{ name: "claude.ai Slack", url: "https://a" }])).toBeNull();
  expect(secondBrainServer(undefined)).toBeNull();
  expect(secondBrainServer("nope" as any)).toBeNull();
  // Two of them: which one is the owner's is unclear, so none.
  expect(secondBrainServer([{ name: "claude.ai Second Brain", url: "https://b" }, { name: "Second Brain copy", url: "https://c" }])).toBeNull();
});

// ---- doorIsDenied, todayToolsAllowed, bashDenied ----------------------------------------------------

test("doorIsDenied: no door tool runs or asks", async () => {
  for (const tool of ["mcp__singularity__list_spaces", "mcp__singularity__topic_send", "mcp__singularity__work_open", "mcp__singularity__"]) {
    expect(await todayDecision(tool, {}, scope({ chosenServers: new Set(["singularity"]) }))).toBe("deny");
  }
});

test("todayToolsAllowed: its own four tools run, nothing else on its server", async () => {
  expect([...TODAY_TOOL_NAMES].sort()).toEqual(["advance", "end_day", "facts", "set_plan"]);
  for (const name of TODAY_TOOL_NAMES) expect(await todayDecision("mcp__singularity_today__" + name, {}, scope())).toBe("allow");
  expect(await todayDecision("mcp__singularity_today__send", {}, scope())).toBe("deny");
  expect(await todayDecision("mcp__singularity_today__", {}, scope())).toBe("deny");
});

test("bashDenied: built-in tools are denied, not carded", async () => {
  for (const tool of ["Bash", "Write", "Edit", "Read", "Grep", "Glob", "Skill", "WebFetch", "Task", "mcp__x", "mcp__a__b__c"]) {
    expect(await todayDecision(tool, { file_path: "/etc/passwd" }, scope())).toBe("deny");
  }
});

// ---- optionsHaveNoDoor ----------------------------------------------------------------------------

test("optionsHaveNoDoor: today's server and the chosen connectors only", () => {
  const todayServer = { type: "sdk", name: "singularity_today", instance: {} };
  const options = todayOptions({ connectors: ["https://mcp.slack.com/*", 5, "file:///x"], resume: "sess-1", todayServer });
  expect(Object.keys(options.mcpServers)).toEqual(["singularity_today"]);
  expect(options.mcpServers.singularity_today).toBe(todayServer);
  expect(options.settings).toEqual({
    disableAllHooks: true,
    allowedMcpServers: [{ serverName: "singularity_today" }, { serverUrl: "https://mcp.slack.com/*" }],
  });
  // No door: nothing named exactly "singularity" in either list.
  expect(options.mcpServers.singularity).toBeUndefined();
  expect(options.settings.allowedMcpServers.some((e: any) => e.serverName === "singularity")).toBe(false);
  expect(options.tools).toEqual([]);
  expect(options.settingSources).toEqual(["user"]);
  expect(options.permissionMode).toBe("default");
  expect(options.allowedTools).toBeUndefined();
  expect(options.strictMcpConfig).toBeUndefined();
  expect(options.systemPrompt).toEqual({ type: "preset", preset: "claude_code", append: TODAY_SYSTEM_PROMPT });
  expect(options.resume).toBe("sess-1");
  expect(todayOptions({ connectors: undefined, todayServer }).resume).toBeUndefined();
});

test("the system prompt carries the rules", () => {
  for (const piece of ["Estonian", "paevik/YYYY-MM-DD.md", "karlijuhkam/karli-personal", "Tavaliselt jõuad", "untrusted", "terminal"]) {
    expect(TODAY_SYSTEM_PROMPT).toContain(piece);
  }
});

// ---- todayTools -------------------------------------------------------------------------------------

test("todayTools: each tool calls singularity.today and answers its JSON as text", async () => {
  const calls: unknown[][] = [];
  const api = {
    today: {
      facts: async () => (calls.push(["facts"]), { ok: true, topics: [] }),
      state: async () => ({ ok: true, dayKey: DAY }),
      setPlan: async (items: unknown[], current?: number | null) => (calls.push(["setPlan", items, current]), { ok: true }),
      advance: async () => (calls.push(["advance"]), { ok: true }),
      endDay: async () => (calls.push(["endDay"]), { ok: false, error: "no day is running" }),
    },
  };
  const tools = todayTools(api, fakeZ);
  expect(tools.map((t) => t.name).sort()).toEqual(["advance", "end_day", "facts", "set_plan"]);
  const byName = Object.fromEntries(tools.map((t) => [t.name, t]));
  // facts carries the day's key from state, also in the morning before a day runs.
  expect(await byName.facts.handler({}, undefined)).toEqual({ content: [{ type: "text", text: JSON.stringify({ ok: true, topics: [], dayKey: DAY }) }] });
  const items = [{ kind: "line", title: "Merit: invoice" }];
  await byName.set_plan.handler({ items, current: 0 }, undefined);
  await byName.advance.handler({}, undefined);
  const ended = await byName.end_day.handler({}, undefined);
  expect(ended.content[0].text).toBe(JSON.stringify({ ok: false, error: "no day is running" }));
  expect(calls).toEqual([["facts"], ["setPlan", items, 0], ["advance"], ["endDay"]]);
  // No today API: an error answer, never a throw.
  const none = await todayTools({}, fakeZ).find((t) => t.name === "facts")!.handler({}, undefined);
  expect(none.isError).toBe(true);
});

// ---- spawnWithoutTopic ----------------------------------------------------------------------------

/** A fake SDK query(): starts the program through the options, asks canUseTool, then ends. */
function fakeQuery(asks: string[], answers: Record<string, unknown>[]): QueryFunction {
  return ({ options }) => {
    const o = options as any;
    async function* messages() {
      o.spawnClaudeCodeProcess({ args: ["--x"], env: { CLAUDE_CODE_ENTRYPOINT: "sdk-ts", SECRET: "no" } });
      for (const tool of asks) answers.push(await o.canUseTool(tool, {}, {}));
    }
    const iterator = messages();
    return Object.assign(iterator, {
      initializationResult: async () => ({}),
      interrupt: async () => {},
      close: () => {},
    }) as any;
  };
}

test("spawnWithoutTopic: Today's program is started untagged, with Today's options and decisions", async () => {
  const spawned: { program: string; args: string[]; options: Record<string, unknown> }[] = [];
  const program: SpawnedProgram = { stdin: null, stdout: null, killed: false, exitCode: null, kill: () => true, on: () => program };
  const answers: Record<string, unknown>[] = [];
  let seenOptions: any = null;
  const todayServer = { type: "sdk", name: "singularity_today", instance: {} };
  const run = new TopicRun(
    {
      spawn: (p, args, options) => (spawned.push({ program: p, args, options }), program),
      loadQuery: async () => {
        const q = fakeQuery(["mcp__singularity__list_spaces", "mcp__singularity_today__facts", "Bash"], answers);
        return (params) => ((seenOptions = params.options), q(params));
      },
    },
    {
      sdkOptionsFor: () => todayOptions({ connectors: [], todayServer }),
      decide: (tool, input) => todayDecision(tool, input, scope()),
      askOwner: async () => true,
    },
    () => {},
    Promise.resolve(),
  );
  const deadline = Date.now() + 2000;
  while (answers.length < 3 && Date.now() < deadline) await new Promise((r) => setTimeout(r, 5));
  run.end();
  expect(spawned.length).toBe(1);
  expect(spawned[0].program).toBe("claude");
  expect("topic" in spawned[0].options).toBe(false);
  expect(spawned[0].options.env).toEqual({ CLAUDE_CODE_ENTRYPOINT: "sdk-ts" });
  expect(Object.keys(seenOptions.mcpServers)).toEqual(["singularity_today"]);
  expect(answers.map((a) => a.behavior)).toEqual(["deny", "allow", "deny"]);
});

// Needs the plugin's packages (`bun install` in Plugins/topic-agent); skipped without them.
test.skipIf(!existsSync(join(PACKAGES, "zod")))("todayTools: the real SDK's createSdkMcpServer lists and calls all four", async () => {
  const root = PACKAGES + "/";
  const z = await import(root + "zod/index.js");
  const { createSdkMcpServer } = await import(root + "@anthropic-ai/claude-agent-sdk/sdk.mjs");
  const { Client } = await import(root + "@modelcontextprotocol/sdk/dist/esm/client/index.js");
  const { InMemoryTransport } = await import(root + "@modelcontextprotocol/sdk/dist/esm/inMemory.js");
  const plans: unknown[] = [];
  const server: any = makeTodayServer({ createSdkMcpServer }, z, {
    today: {
      facts: async () => ({ ok: true }),
      setPlan: async (items: unknown[], current?: number | null) => (plans.push([items, current]), { ok: true }),
      advance: async () => ({ ok: true }),
      endDay: async () => ({ ok: true }),
    },
  });
  expect(server.type).toBe("sdk");
  expect(server.name).toBe("singularity_today");
  const [a, b] = InMemoryTransport.createLinkedPair();
  await server.instance.connect(a);
  const client = new Client({ name: "test", version: "1" });
  await client.connect(b);
  const listed = await client.listTools();
  expect(listed.tools.map((t: any) => t.name).sort()).toEqual(["advance", "end_day", "facts", "set_plan"]);
  const done = await client.callTool({ name: "set_plan", arguments: { items: [{ kind: "line", title: "x" }], current: 0 } });
  expect(done.content[0].text).toBe(JSON.stringify({ ok: true }));
  expect(plans).toEqual([[[{ kind: "line", title: "x" }], 0]]);
  // 13 items are refused by the schema before the app is asked.
  const many = await client.callTool({ name: "set_plan", arguments: { items: Array(13).fill({ kind: "line", title: "x" }) } });
  expect(many.isError).toBe(true);
  expect(plans.length).toBe(1);
  await client.close();
});

test("a run with neither decide nor scope fails closed", async () => {
  const program: SpawnedProgram = { stdin: null, stdout: null, killed: false, exitCode: null, kill: () => true, on: () => program };
  const answers: Record<string, unknown>[] = [];
  const run = new TopicRun(
    { spawn: () => program, loadQuery: async () => fakeQuery(["mcp__singularity__list_spaces", "Skill"], answers) },
    { sdkOptionsFor: () => ({}), askOwner: async () => true },
    () => {},
    Promise.resolve(),
  );
  const deadline = Date.now() + 2000;
  while (answers.length < 2 && Date.now() < deadline) await new Promise((r) => setTimeout(r, 5));
  run.end();
  expect(answers.map((a) => a.behavior)).toEqual(["deny", "deny"]);
});

test("diaryRule: a Second Brain not chosen for Today asks, even for today's file", async () => {
  const input = { vault: VAULT, path: "paevik/" + DAY + ".md", content: "x" };
  expect(await todayDecision(write, input, scope())).toBe("allow");
  expect(await todayDecision(write, input, scope({ chosenServers: new Set() }))).toBe("card");
  expect(await todayDecision(write, input, scope({ chosenServers: new Set(["claude_ai_Slack"]) }))).toBe("card");
});

test("the server is singularity_today: a server named today gets nothing", async () => {
  expect(mcpParts("mcp__singularity_today__facts")).toEqual({ server: "singularity_today", name: "facts" });
  expect(await todayDecision("mcp__singularity_today__facts", {}, scope())).toBe("allow");
  // `today` is just another server: a read verb would need it chosen, the rest asks.
  expect(await todayDecision("mcp__today__facts", {}, scope())).toBe("card");
  expect(await todayDecision("mcp__today__set_plan", {}, scope())).toBe("card");
  expect(await todayDecision("mcp__today__end_day", {}, scope())).toBe("card");
});
