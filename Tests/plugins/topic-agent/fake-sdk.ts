// A fake of the Agent SDK's query() for the topic agent's tests, copied from topic-agent.test.ts
// (kept there unchanged): it starts the fake program through options.spawnClaudeCodeProcess, does the
// `initialize` exchange, answers the program's `can_use_tool` requests through options.canUseTool, and
// offers mcpServerStatus() and interrupt(). The real `claude` is never run.
import type { FakeProgram } from "../assistant/fake-claude.ts";

type Line = Record<string, any>;

/** The options each query() got. */
export const seenOptions: Record<string, any>[] = [];

/** A small fake of the SDK's query(), as fake-claude.ts's, plus can_use_tool and mcp_status. */
export function fakeQuery(params: { prompt: AsyncIterable<unknown>; options: Record<string, any> }) {
  const { prompt, options } = params;
  seenOptions.push(options);
  const abort = new AbortController();
  const args = ["--output-format", "stream-json", "--verbose", "--input-format", "stream-json"];
  if (options.resume) args.push("--resume=" + options.resume);
  if (options.permissionMode) args.push("--permission-mode=" + options.permissionMode);
  args.push("--tools=" + (options.tools ?? []).join(","));
  const program = options.spawnClaudeCodeProcess({
    command: options.pathToClaudeCodeExecutable,
    args,
    cwd: options.cwd,
    env: {
      CLAUDE_AGENT_SDK_VERSION: "0.3.323",
      CLAUDE_CODE_ENTRYPOINT: "sdk-ts",
      CLAUDE_CODE_SDK_READS_SESSION_STATE: "1",
      HOME: "/sandbox/data",
      CLAUDE_CONFIG_DIR: "/from/the/sandbox",
      ANTHROPIC_API_KEY: "not-to-be-passed",
    },
    signal: abort.signal,
  }) as FakeProgram;

  let nextID = 1;
  const pending = new Map<string, (v: any) => void>();
  const queue: Line[] = [];
  let wake: (() => void) | null = null;
  let finished = false;

  const write = (line: object) => {
    if (!program.ended) program.stdin.write(JSON.stringify(line) + "\n");
  };
  function request(body: object): Promise<any> {
    const id = String(nextID++);
    return new Promise((resolve, reject) => {
      pending.set(id, resolve);
      program.on("exit", () => reject(new Error("ended")));
      write({ type: "control_request", request_id: id, request: body });
    });
  }
  async function permission(line: Line) {
    const r = line.request;
    const answer = await options.canUseTool(r.tool_name, r.input, { signal: abort.signal, toolUseID: r.tool_use_id });
    write({ type: "control_response", response: { subtype: "success", request_id: line.request_id, response: answer } });
  }
  let buffer = "";
  program.stdout.on("data", (chunk: Buffer) => {
    buffer += chunk.toString();
    let newline: number;
    while ((newline = buffer.indexOf("\n")) >= 0) {
      const line = JSON.parse(buffer.slice(0, newline));
      buffer = buffer.slice(newline + 1);
      if (line.type === "control_response") {
        const resolve = pending.get(line.response.request_id);
        pending.delete(line.response.request_id);
        resolve?.(line.response.response);
      } else if (line.type === "control_request" && line.request?.subtype === "can_use_tool") {
        void permission(line);
      } else {
        queue.push(line);
        wake?.();
      }
    }
  });
  program.stdout.on("end", () => {
    finished = true;
    wake?.();
  });
  // The pinned SDK (0.3.323, sdk.mjs line 171: preset → `m=i.append` → `appendSystemPrompt`; line 167: the
  // initialize request carries it) sends the system prompt's `append` there, not in argv.
  const initialization = request({ subtype: "initialize", hooks: null, appendSystemPrompt: options.systemPrompt?.append });
  initialization.catch(() => {});
  void (async () => {
    try {
      await initialization;
    } catch {
      return;
    }
    for await (const message of prompt) write(message);
  })();
  async function* messages() {
    while (true) {
      if (queue.length > 0) {
        yield queue.shift()!;
        continue;
      }
      if (finished) return;
      await new Promise<void>((resolve) => (wake = resolve));
      wake = null;
    }
  }
  return Object.assign(messages(), {
    initializationResult: () => initialization,
    supportedModels: async () => (await initialization).models,
    mcpServerStatus: async () => (await request({ subtype: "mcp_status" })).mcpServers,
    interrupt: () => request({ subtype: "interrupt" }),
    setModel: () => Promise.resolve(),
    close: () => {
      abort.abort();
      program.stdin.end();
    },
  });
}

