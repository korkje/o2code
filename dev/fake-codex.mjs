#!/usr/bin/env node
// A scripted stand-in for the `codex` binary: free, offline and repeatable. T3 drives it over
// the Codex app-server protocol (JSON-RPC on stdio), so every row the app draws can be produced
// without an account. The recorded `thread/start` reply comes from T3 Code's own test fixtures (MIT).
//
// What a turn does is chosen by tags in the prompt:
//   [tools] reasoning, commands, a file edit and a to-do list    [approval] asks to run a command
//   [question] asks a question    [plan] proposes a plan    [fail] ends in an error
// dev/showcase.sh has its own prompts without tags; FAKE_SCENES names a file with the tags for each.
//   [pace=N] milliseconds a step takes
//   [long=N] streams N words (default 120)    [rate=N] words per second (default 80)
import fs from "node:fs";
import path from "node:path";
import { randomUUID } from "node:crypto";
import readline from "node:readline";

const args = process.argv.slice(2);
if (args.includes("--version")) { console.log("codex-cli 0.156.1"); process.exit(0); }
if (!args.includes("app-server")) { if (args[0] === "login") console.log("Logged in using ChatGPT"); process.exit(0); }

const recorded = JSON.parse(fs.readFileSync(new URL("./fake-codex-replies.json", import.meta.url), "utf8"));
const scenes = process.env.FAKE_SCENES ? JSON.parse(fs.readFileSync(process.env.FAKE_SCENES, "utf8")) : {};
const effort = (reasoningEffort) => ({ reasoningEffort, description: reasoningEffort });
const model = (id, displayName, isDefault) => ({
  id, model: id, displayName, description: displayName, hidden: false, isDefault, upgrade: null, upgradeInfo: null,
  availabilityNux: null, supportedReasoningEfforts: ["low", "medium", "high"].map(effort),
  defaultReasoningEffort: "medium", inputModalities: ["text", "image"], supportsPersonality: false,
  additionalSpeedTiers: [], serviceTiers: [], defaultServiceTier: null,
});

// The pictures for the README show the names of real models.
const models = process.env.FAKE_SCENES
  ? [model("gpt-6.3-astra", "GPT-6.3 Astra", true), model("gpt-6-luna", "GPT-6 Luna", false)]
  : [model("fake-large", "Fake Large", true), model("fake-small", "Fake Small", false)];

// T3 runs many threads over one process, so each keeps its own folder.
const folders = new Map();
const turns = new Map();
// The turns of each thread since this process started, oldest first, so a thread can go back.
const history = new Map();
const waiting = new Map();
let lastRequest = 0;

const write = (frame) => process.stdout.write(JSON.stringify(frame) + "\n");
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const thread = (id) => ({ ...recorded["thread/start"].thread, id, sessionId: id, cwd: folders.get(id) });

const listed = (id) => ({ id, items: [], itemsView: "summary", status: "completed", error: null, startedAt: null, completedAt: null, durationMs: null });

const PROSE = `The sync queue now keeps every edit until the server confirms it. **Nothing is lost on reload**, and edits replay in the order they were made.

## What changed

- **Queue first.** Each edit is written to disk before it is sent, in \`queue.ts\`.
- **Replay in order.** On reconnect the queue drains oldest first and stops at the first failure.
- **Conflicts.** Last write wins per note, and the server timestamp breaks ties.

\`\`\`swift
func drain() async throws {
  while let edit = queue.first {
    try await server.apply(edit)  // stops at the first failure
    queue.removeFirst()
  }
}
\`\`\`

| Check | Result |
| --- | --- |
| Unit tests | 14 passed |
| Typecheck | Clean |
| Bundle size | +1.2 kB |

1. Turn the network off and type a note.
2. Reload, then go back online.
3. The note is still there. See [the docs](https://example.com/sync).

> Edits made in two places at once still need a decision from you.

`;

async function runTurn(id, threadId, input) {
  const state = { stopped: false, waiting: null };
  const cwd = folders.get(threadId) ?? process.cwd();
  const notify = (method, params) => write({ method, params: { threadId, ...params } });
  const ask = (method, params) => new Promise((resolve) => {
    const request = lastRequest++;
    waiting.set(request, resolve);
    state.waiting = request;
    write({ method, id: request, params: { threadId, ...params } });
  });
  turns.set(id, state);
  const now = () => Math.floor(Date.now() / 1000);
  const turn = { id, items: [], itemsView: "notLoaded", status: "inProgress", error: null, startedAt: now(), completedAt: null, durationMs: null };
  const start = (item) => notify("item/started", { turnId: id, item, startedAtMs: Date.now() });
  const complete = (item) => notify("item/completed", { turnId: id, item, completedAtMs: Date.now() });
  const typed = input.map((part) => part.text ?? "").join(" ");
  const prompt = `${typed} ${Object.entries(scenes).find(([start]) => typed.startsWith(start))?.[1] ?? ""}`;
  const has = (tag) => prompt.includes(`[${tag}]`);
  const amount = (tag, fallback) => Number(prompt.match(new RegExp(`\\[${tag}=(\\d+)\\]`))?.[1] ?? fallback);
  // `[answer=visuals]` says what is in dev/fake-answers/visuals.md.
  const written = prompt.match(/\[answer=([\w-]+)\]/)?.[1];
  const answer = written && fs.readFileSync(new URL(`./fake-answers/${written}.md`, import.meta.url), "utf8");
  const pace = has("tools") ? amount("pace", 350) : 0;

  notify("turn/started", { turn });
  const said = { type: "userMessage", id: randomUUID(), clientId: null, content: input };
  start(said); complete(said);

  const say = async (text, rate, phase = "final_answer") => {
    const item = { type: "agentMessage", id: `msg_${randomUUID()}`, text: "", phase, memoryCitation: null, delivery: null, questions: null };
    start(item);
    for (const word of text.match(/\s*\S+/g) ?? []) {
      if (state.stopped) break;
      item.text += word;
      notify("item/agentMessage/delta", { turnId: id, itemId: item.id, delta: word });
      await sleep(1000 / rate);
    }
    complete(item);
  };
  const think = async (text) => {
    const item = { type: "reasoning", id: `rs_${randomUUID()}`, summary: [], content: [] };
    start(item);
    notify("item/reasoning/summaryPartAdded", { turnId: id, itemId: item.id, summaryIndex: 0 });
    notify("item/reasoning/summaryTextDelta", { turnId: id, itemId: item.id, summaryIndex: 0, delta: text });
    await sleep(pace);
    complete({ ...item, summary: [text] });
  };
  const run = async (command, output, exitCode = 0) => {
    const item = {
      type: "commandExecution", id: `exec-${randomUUID()}`, pluginId: null, scriptPath: null, command: `/bin/zsh -lc "${command}"`, cwd,
      processId: "1", source: "unifiedExecStartup", status: "inProgress", commandActions: [{ type: "unknown", command }],
      aggregatedOutput: null, exitCode: null, durationMs: null,
    };
    start(item);
    await sleep(pace * 2);
    notify("item/commandExecution/outputDelta", { turnId: id, itemId: item.id, delta: output });
    complete({ ...item, status: exitCode === 0 ? "completed" : "failed", aggregatedOutput: output, exitCode, durationMs: pace * 2 });
  };
  const plan = (statuses) => notify("turn/plan/updated", {
    turnId: id, explanation: null,
    plan: ["Find where edits are dropped", "Write edits to a queue", "Replay the queue on reconnect"].map((step, index) => ({ step, status: statuses[index] })),
  });

  if (has("tools")) {
    await think("**Tracing the lost edits**\n\nEdits live only in memory until the socket confirms them, so a reload drops them.");
    plan(["inProgress", "pending", "pending"]);
    await say("I’ll check how edits reach the server first.", 60, "commentary");
    await run("rg -n 'sendEdit' src", "src/editor.ts:42:  sendEdit(edit)\nsrc/socket.ts:18:export function sendEdit(edit) {\n");
    await run("cat src/socket.ts", "export function sendEdit(edit) {\n  socket.send(JSON.stringify(edit))\n}\n");
    plan(["completed", "inProgress", "pending"]);
    // `[file=queue.ts]` writes the code from the answer to that file instead.
    const named = prompt.match(/\[file=([\w.-]+)\]/)?.[1];
    const file = path.join(cwd, named ?? "queue.md");
    const added = named ? answer.match(/```\w+\n([^]*?)```/)[1] : `- queued edit ${new Date().toISOString()}\n`;
    const lines = added.trimEnd().split("\n");
    fs.appendFileSync(file, added);
    const edit = { type: "fileChange", id: `edit-${randomUUID()}`, changes: [{ path: file, kind: { type: "update", move_path: null }, diff: `@@ -1,0 +1,${lines.length} @@\n${lines.map((line) => `+${line}\n`).join("")}` }], status: "inProgress" };
    start(edit);
    await sleep(pace);
    complete({ ...edit, status: "completed" });
    await run("pnpm test", "\u001b[32m✓\u001b[0m queue keeps edits (4 ms)\n\u001b[31m✗\u001b[0m replay stops at a failure\n\n1 failed, 13 passed\n", 1);
    await run("pnpm test", "\u001b[32m✓\u001b[0m queue keeps edits (4 ms)\n\u001b[32m✓\u001b[0m replay stops at a failure (6 ms)\n\n14 passed\n");
    plan(["completed", "completed", "completed"]);
  }
  if (has("approval") && !state.stopped) {
    const reply = await ask("item/commandExecution/requestApproval", {
      kind: "command", turnId: id, itemId: `exec-${randomUUID()}`, startedAtMs: Date.now(), environmentId: "local", reason: "The migration changes the database.",
      command: "/bin/zsh -lc \"pnpm db:migrate\"", cwd, commandActions: [{ type: "unknown", command: "pnpm db:migrate" }],
      availableDecisions: ["accept", "acceptForSession", "decline", "cancel"],
    });
    await say(`You answered **${JSON.stringify(reply?.decision ?? reply)}**.\n\n`, 80, "commentary");
  }
  if (has("question") && !state.stopped) {
    const reply = await ask("item/tool/requestUserInput", {
      turnId: id, itemId: `call_${randomUUID()}`, isBlocking: true, autoResolutionMs: null,
      questions: [{
        id: "conflicts", header: "Conflicts", question: "Two devices edited the same note. Which edit should win?", isOther: true, isSecret: false,
        options: [{ label: "Latest edit", description: "Simple, and right most of the time." }, { label: "Keep both", description: "Makes a copy that someone has to merge." }],
      }],
    });
    await say(`You answered \`${JSON.stringify(reply?.answers ?? reply)}\`.\n\n`, 80, "commentary");
  }
  if (has("plan") && !state.stopped) {
    const text = "# Keep offline edits\n\n1. Write each edit to a queue on disk.\n2. Replay the queue when the socket reconnects.\n3. Show a badge while edits are waiting.\n";
    const item = { type: "plan", id: `${id}-plan`, text: "" };
    start(item);
    complete({ ...item, text });
  }
  if (answer) await say(answer, amount("rate", 200));
  else if (!has("fail")) {
    const words = PROSE.match(/\s*\S+/g);
    const count = amount("long", 120);
    let text = "";
    for (let index = 0; index < count; index += words.length) text += words.slice(0, count - index).join("") + "\n\n";
    await say(text, amount("rate", 80));
  }
  const status = state.stopped ? "interrupted" : has("fail") ? "failed" : "completed";
  const error = status === "failed" ? { message: "The model stopped answering. Try again in a moment.", codexErrorInfo: null, additionalDetails: null } : null;
  notify("turn/completed", { turn: { ...turn, status, error, completedAt: now() } });
  turns.delete(id);
}

const replies = {
  initialize: () => recorded.initialize,
  "account/read": () => ({ account: null, requiresOpenaiAuth: false }),
  "model/list": () => ({ data: models, nextCursor: null }),
  "skills/list": () => ({ data: [] }),
  "config/read": () => ({ config: {}, origins: {} }),
  "turn/steer": (params) => ({ turnId: params?.expectedTurnId ?? [...turns.keys()].at(-1) }),
};

readline.createInterface({ input: process.stdin }).on("line", (line) => {
  let frame;
  try { frame = JSON.parse(line); } catch { return; }
  const { id, method, params } = frame;
  if (id !== undefined && !method) { waiting.get(id)?.(frame.result ?? frame.error); waiting.delete(id); return; }
  if (id === undefined || !method) return;
  switch (method) {
    case "thread/start": case "thread/resume": case "thread/fork":
    {
      const threadId = (method === "thread/resume" && params?.threadId) || randomUUID();
      folders.set(threadId, params?.cwd ?? folders.get(threadId) ?? process.cwd());
      write({ id, result: { ...recorded["thread/start"], cwd: folders.get(threadId), thread: thread(threadId) } });
      write({ method: "thread/started", params: { thread: thread(threadId) } });
      return;
    }
    case "turn/start": {
      const turnId = randomUUID();
      history.set(params.threadId, [...(history.get(params.threadId) ?? []), turnId]);
      write({ id, result: { turn: { id: turnId, items: [], itemsView: "notLoaded", status: "inProgress", error: null, startedAt: null, completedAt: null, durationMs: null } } });
      if (params?.cwd) folders.set(params.threadId, params.cwd);
      void runTurn(turnId, params.threadId, (params?.input ?? []).map((part) => ({ ...part, text_elements: [] })));
      return;
    }
    case "thread/read": write({ id, result: { thread: thread(params.threadId) } }); return;
    case "thread/turns/list":
      write({ id, result: { data: [...(history.get(params.threadId) ?? [])].reverse().map(listed), nextCursor: null } });
      return;
    case "thread/revert": {
      const kept = history.get(params.threadId) ?? [];
      history.set(params.threadId, kept.slice(0, kept.indexOf(params.beforeTurnId)));
      write({ id, result: { thread: thread(params.threadId) } });
      return;
    }
    case "turn/interrupt": {
      const target = turns.get(params?.turnId) ?? [...turns.values()].at(-1);
      if (target) {
        target.stopped = true;
        waiting.get(target.waiting)?.({ decision: "cancel" });
        waiting.delete(target.waiting);
      }
      write({ id, result: {} });
      return;
    }
    default: write({ id, result: replies[method]?.(params) ?? {} });
  }
});
