// Mock LLM server for Dradron's agent tests. Speaks three wire formats:
//   POST /v1/messages          Anthropic Messages API (SSE)
//   POST /v1/chat/completions  OpenAI-compatible (SSE)
//   POST /api/chat             Ollama (NDJSON)
//   GET  /v1/models, /api/tags model lists
//
// Each conversation is scripted from the user's first message:
//   "make a sprite"  -> turn 1: tool call add_node(Sprite2D "MockSprite"); turn 2: final text
//   "slow"           -> streams text slowly (for cancel tests)
//   "rate limit"     -> first request answers 429 with retry-after: 1, then a normal reply
//   "usage limit"    -> first request answers 429 resetting in 2 minutes (a long limit), then a normal reply
//   "screenshot"     -> tool call capture_viewport; checks the image is sent back correctly
// The server validates every request body and answers HTTP 400 with the reason if the
// client sent something malformed, so protocol mistakes fail the Godot test.

import http from "node:http";

const SIGNATURE = "sig-mock-123";

export function startMockServer(port = 0) {
  const state = { rateLimited: new Set(), usageLimited: new Set(), requests: [] };
  const server = http.createServer((req, res) => {
    let body = "";
    req.on("data", (c) => (body += c));
    req.on("end", () => handle(req, res, body, state).catch((e) => fail(res, 500, String(e))));
  });
  return new Promise((resolve) => {
    server.listen(port, "127.0.0.1", () => resolve({ server, port: server.address().port, state }));
  });
}

function fail(res, status, message) {
  if (!res.headersSent) res.writeHead(status, { "content-type": "application/json" });
  res.end(JSON.stringify({ error: { type: "invalid_request_error", message } }));
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function handle(req, res, raw, state) {
  if (req.method === "GET") {
    if (req.url.startsWith("/v1/models")) return json(res, { data: [{ id: "mock-model-a" }, { id: "mock-model-b" }] });
    if (req.url.startsWith("/api/tags")) return json(res, { models: [{ name: "mock-llama:7b" }] });
    return fail(res, 404, "not found");
  }
  let body;
  try {
    body = JSON.parse(raw);
  } catch {
    return fail(res, 400, "body is not JSON");
  }
  state.requests.push({ url: req.url, headers: req.headers, body });
  if (req.url === "/v1/messages") return anthropic(req, res, body, state);
  if (req.url.endsWith("/chat/completions")) return openai(req, res, body, state);
  if (req.url === "/api/chat") return ollama(req, res, body, state);
  return fail(res, 404, "unknown route " + req.url);
}

function json(res, obj) {
  res.writeHead(200, { "content-type": "application/json" });
  res.end(JSON.stringify(obj));
}

// ------------------------------------------------------------------ scripting

/** Normalised view of a conversation: first user text, number of tool rounds, last tool result. */
function scriptFor(firstText, toolRounds) {
  const t = firstText.toLowerCase();
  if (t.includes("slow")) return { kind: "slow" };
  if (t.includes("screenshot")) return toolRounds === 0 ? { kind: "tool", name: "capture_viewport", input: { target: "2d", max_size: 64 } } : { kind: "text", text: "I looked at the screenshot." };
  if (t.includes("make a sprite") || t.includes("rate limit")) {
    if (toolRounds === 0) return { kind: "tool", name: "add_node", input: { type: "Sprite2D", name: "MockSprite", properties: { position: [10, 20] } } };
    return { kind: "text", text: "Done: I added **MockSprite** to the scene.\n\n- Sprite2D at (10, 20)" };
  }
  if (t.includes("2d player") && t.includes("wasd")) {
    const steps = [
      { kind: "tool", say: "I'll start by checking the project setup.", name: "get_project_info", input: {} },
      { kind: "tool", say: "Creating the player scene with a CharacterBody2D root.", name: "create_scene", input: { path: "res://player/player.tscn", root_type: "CharacterBody2D", root_name: "Player" } },
      { kind: "tool", say: "Adding a collision shape.", name: "add_node", input: { type: "CollisionShape2D", properties: { shape: { _type: "RectangleShape2D", size: [28, 28] } } } },
      { kind: "tool", say: "Adding a placeholder sprite.", name: "add_node", input: { type: "Sprite2D", properties: { texture: "res://icon.svg", scale: [0.25, 0.25] } } },
      { kind: "tool", say: "Adding a camera that follows the player.", name: "add_node", input: { type: "Camera2D", properties: { enabled: true, position_smoothing_enabled: true } } },
      { kind: "tool", say: "Now the WASD movement script.", name: "create_script", input: { path: "res://player/player.gd", template: "topdown_2d", attach_to: "." } },
      { kind: "tool", say: "Saving the scene.", name: "save_scene", input: {} },
      { kind: "tool", say: "Running it to check for errors.", name: "run_current_scene", input: { wait_seconds: 2 } },
      { kind: "tool", say: "It runs cleanly; stopping the game.", name: "stop_project", input: {} },
    ];
    return steps[toolRounds] ?? {
      kind: "text",
      text: "Your player is ready:\n\n- **res://player/player.tscn**: `CharacterBody2D` with a `CollisionShape2D` (28×28), a `Sprite2D` and a `Camera2D` with smoothing\n- **res://player/player.gd**: WASD / arrow-key movement with acceleration and friction\n- The scene ran without errors.\n\nTweak `speed` in the Inspector to change how fast the player moves.",
    };
  }
  if (t.includes("clean up unused files")) {
    const steps = [
      { kind: "tool", say: "The project has a lot of files, so I'll go through it one folder at a time.", name: "list_files", input: { dir: "res://", recursive: false } },
      ...["res://", "res://addons", "res://player", "res://fixme", "res://tests"].map((d) => ({ kind: "tool", say: "", name: "list_files", input: { dir: d } })),
      { kind: "tool", say: "", name: "read_file", input: { path: "res://project.godot" } },
      { kind: "tool", say: "", name: "list_files", input: { extensions: ["png"] } },
    ];
    return steps[toolRounds] ?? { kind: "text", text: "I checked every folder. Nothing looks unused, so I didn't delete anything." };
  }
  if (t.includes("fix these errors") && t.includes("bug.gd")) {
    const p = "res://fixme/bug.gd";
    const fixed = "extends Node2D\n\nvar target: Node = null\n\n\nfunc _ready() -> void:\n\tif target != null:\n\t\ttarget.queue_free()\n";
    const steps = [
      { kind: "tool", name: "read_file", input: { path: p } },
      { kind: "tool", name: "write_file", input: { path: p, content: fixed } },
      { kind: "tool", name: "validate_script", input: { path: p } },
      { kind: "tool", name: "run_current_scene", input: { wait_seconds: 2 } },
      { kind: "tool", name: "stop_project", input: {} },
    ];
    return steps[toolRounds] ?? { kind: "text", text: "Fixed the null access in bug.gd and re-ran the scene without errors." };
  }
  if (t.includes("broken args")) {
    if (toolRounds === 0) return { kind: "broken_tool" };
    return { kind: "text", text: "The tool input was invalid." };
  }
  return { kind: "text", text: "Hello from the mock." };
}

// ------------------------------------------------------------------ Anthropic

async function anthropic(req, res, body, state) {
  const err = validateAnthropic(req, body);
  if (err) return fail(res, 400, err);
  const firstUser = body.messages[0].content.filter((b) => b.type === "text").map((b) => b.text).join(" ");
  if (firstUser.toLowerCase().includes("usage limit") && !state.usageLimited.has("anthropic")) {
    state.usageLimited.add("anthropic");
    res.writeHead(429, { "content-type": "application/json", "retry-after": "120" });
    return res.end(JSON.stringify({ type: "error", error: { type: "rate_limit_error", message: "usage limit reached" } }));
  }
  if (firstUser.toLowerCase().includes("rate limit") && !state.rateLimited.has("anthropic")) {
    state.rateLimited.add("anthropic");
    res.writeHead(429, { "content-type": "application/json", "retry-after": "1" });
    return res.end(JSON.stringify({ type: "error", error: { type: "rate_limit_error", message: "slow down" } }));
  }
  const rounds = body.messages.filter((m) => m.role === "user" && m.content.some((b) => b.type === "tool_result")).length;
  let step = scriptFor(firstUser, rounds);
  // Images in the user turn must be proper base64 image blocks.
  const imgs = body.messages[0].content.filter((b) => b.type === "image");
  for (const im of imgs) {
    if (im.source?.type !== "base64" || !["image/png", "image/jpeg", "image/webp", "image/gif"].includes(im.source.media_type) || !(im.source.data?.length > 20)) return fail(res, 400, "bad image block");
  }
  if (firstUser.toLowerCase().includes("image check")) step = { kind: "text", text: `I received ${imgs.length} image(s).` };
  res.writeHead(200, { "content-type": "text/event-stream" });
  const send = (event, data) => res.write(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`);
  send("message_start", { type: "message_start", message: { id: "msg_mock", model: body.model, content: [], usage: { input_tokens: 10, output_tokens: 0 } } });
  send("ping", { type: "ping" });
  // A thinking block with an empty body and a signature, as current models stream by default.
  send("content_block_start", { type: "content_block_start", index: 0, content_block: { type: "thinking", thinking: "" } });
  send("content_block_delta", { type: "content_block_delta", index: 0, delta: { type: "signature_delta", signature: SIGNATURE } });
  send("content_block_stop", { type: "content_block_stop", index: 0 });
  let stop = "end_turn";
  if (step.kind === "slow") {
    send("content_block_start", { type: "content_block_start", index: 1, content_block: { type: "text", text: "" } });
    for (let i = 0; i < 40 && !res.destroyed; i++) {
      send("content_block_delta", { type: "content_block_delta", index: 1, delta: { type: "text_delta", text: `chunk${i} ` } });
      await sleep(150);
    }
    send("content_block_stop", { type: "content_block_stop", index: 1 });
  } else if (step.kind === "tool" || step.kind === "broken_tool") {
    let ti = 1;
    if (step.say !== "") {
      send("content_block_start", { type: "content_block_start", index: 1, content_block: { type: "text", text: "" } });
      // Multi-byte characters split across deltas exercise the UTF-8 line buffer.
      const pieces = step.say ? step.say.match(/.{1,8}/gs) : ["Let me ", "add that — ", "ok ✓"];
      for (const piece of pieces) send("content_block_delta", { type: "content_block_delta", index: 1, delta: { type: "text_delta", text: piece } });
      send("content_block_stop", { type: "content_block_stop", index: 1 });
      ti = 2;
    }
    const id = "toolu_mock_" + rounds;
    send("content_block_start", { type: "content_block_start", index: ti, content_block: { type: "tool_use", id, name: step.name || "add_node", input: {} } });
    const js = step.kind === "broken_tool" ? '{"type": "Sprite2D", "na' : JSON.stringify(step.input);
    for (let i = 0; i < js.length; i += 7) send("content_block_delta", { type: "content_block_delta", index: ti, delta: { type: "input_json_delta", partial_json: js.slice(i, i + 7) } });
    send("content_block_stop", { type: "content_block_stop", index: ti });
    stop = "tool_use";
  } else {
    send("content_block_start", { type: "content_block_start", index: 1, content_block: { type: "text", text: "" } });
    for (const w of step.text.match(/.{1,9}/gs)) send("content_block_delta", { type: "content_block_delta", index: 1, delta: { type: "text_delta", text: w } });
    send("content_block_stop", { type: "content_block_stop", index: 1 });
  }
  send("message_delta", { type: "message_delta", delta: { stop_reason: stop }, usage: { output_tokens: 42 } });
  send("message_stop", { type: "message_stop" });
  res.end();
}

function validateAnthropic(req, body) {
  if (req.headers["x-api-key"] !== "test-key") return "missing or wrong x-api-key";
  if (req.headers["anthropic-version"] !== "2023-06-01") return "missing anthropic-version header";
  if ("temperature" in body || "top_p" in body) return "sampling parameters are not accepted by this model";
  if ("thinking" in body) return "thinking should be omitted (adaptive by default)";
  if (!body.stream) return "expected stream: true";
  if (typeof body.max_tokens !== "number") return "max_tokens missing";
  if (typeof body.system !== "string" || body.system.length < 50) return "system prompt missing";
  if (!Array.isArray(body.tools) || !body.tools.every((t) => t.name && t.input_schema && t.input_schema.type === "object")) return "bad tools";
  const msgs = body.messages;
  if (!Array.isArray(msgs) || msgs.length === 0 || msgs[0].role !== "user") return "messages must start with a user turn";
  for (let i = 0; i < msgs.length; i++) {
    const m = msgs[i];
    if (i > 0 && msgs[i - 1].role === m.role) return `consecutive ${m.role} messages at ${i}`;
    if (!Array.isArray(m.content) || m.content.length === 0) return `empty content at ${i}`;
    for (const b of m.content) {
      if (b.type === "text" && !b.text) return `empty text block at ${i}`;
      if (Object.keys(b).some((k) => k.startsWith("_"))) return `local-only key leaked in message ${i}`;
    }
    if (m.role === "assistant") {
      const th = m.content.find((b) => b.type === "thinking");
      const uses = m.content.filter((b) => b.type === "tool_use");
      // Turns that used tools must replay their thinking block unchanged and first.
      if (uses.length && (!th || th.signature !== SIGNATURE)) return `thinking block not replayed unchanged in message ${i}`;
      if (th && m.content[0].type !== "thinking") return "thinking block must stay first";
      if (uses.length) {
        const next = msgs[i + 1];
        if (!next) return "tool_use without a following user turn";
        const results = next.content.filter((b) => b.type === "tool_result");
        for (const u of uses) if (!results.some((r) => r.tool_use_id === u.id)) return `no tool_result for ${u.id}`;
        if (next.content[0].type !== "tool_result") return "tool_result blocks must come first in the user turn";
        for (const r of results) {
          if (!Array.isArray(r.content) || r.content[0].type !== "text") return "tool_result content must be blocks";
          for (const c of r.content) if (c.type === "image" && (c.source?.type !== "base64" || !c.source.data)) return "bad image block in tool_result";
        }
      }
    }
  }
  return null;
}

// ------------------------------------------------------------------ OpenAI

async function openai(req, res, body) {
  if (req.headers.authorization !== "Bearer test-key") return fail(res, 401, "bad auth");
  const msgs = body.messages;
  if (msgs[0].role !== "system") return fail(res, 400, "first message must be system");
  if (!Array.isArray(body.tools) || body.tools[0].type !== "function") return fail(res, 400, "bad tools");
  for (let i = 0; i < msgs.length; i++) {
    const m = msgs[i];
    if (m.role === "assistant" && m.tool_calls) {
      for (let j = 0; j < m.tool_calls.length; j++) {
        const t = msgs[i + 1 + j];
        if (!t || t.role !== "tool" || t.tool_call_id !== m.tool_calls[j].id) return fail(res, 400, "tool messages must follow tool_calls in order");
        try { JSON.parse(m.tool_calls[j].function.arguments); } catch { return fail(res, 400, "arguments must be a JSON string"); }
      }
    }
  }
  const firstUser = msgs.find((m) => m.role === "user");
  const text = typeof firstUser.content === "string" ? firstUser.content : firstUser.content.map((p) => p.text || "").join(" ");
  const rounds = msgs.filter((m) => m.role === "tool").length;
  const step = scriptFor(text, rounds);
  res.writeHead(200, { "content-type": "text/event-stream" });
  const send = (obj) => res.write(`data: ${JSON.stringify(obj)}\n\n`);
  const chunk = (delta, finish = null) => send({ id: "c1", object: "chat.completion.chunk", choices: [{ index: 0, delta, finish_reason: finish }] });
  chunk({ role: "assistant", content: "" });
  if (step.kind === "tool") {
    const args = JSON.stringify(step.input);
    chunk({ tool_calls: [{ index: 0, id: "call_mock_" + rounds, type: "function", function: { name: step.name, arguments: "" } }] });
    for (let i = 0; i < args.length; i += 5) chunk({ tool_calls: [{ index: 0, function: { arguments: args.slice(i, i + 5) } }] });
    chunk({}, "tool_calls");
  } else {
    for (const w of (step.text || "ok").match(/.{1,6}/gs)) chunk({ content: w });
    chunk({}, "stop");
  }
  res.write("data: [DONE]\n\n");
  res.end();
}

// ------------------------------------------------------------------ Ollama

async function ollama(req, res, body) {
  const msgs = body.messages;
  if (msgs[0].role !== "system") return fail(res, 400, "first message must be system");
  if (!body.tools?.length) return fail(res, 400, "tools missing");
  const firstUser = msgs.find((m) => m.role === "user");
  const rounds = msgs.filter((m) => m.role === "tool").length;
  for (const m of msgs) if (m.role === "assistant" && m.tool_calls) for (const c of m.tool_calls) if (typeof c.function.arguments !== "object") return fail(res, 400, "ollama arguments must be an object");
  const step = scriptFor(firstUser.content, rounds);
  res.writeHead(200, { "content-type": "application/x-ndjson" });
  const line = (obj) => res.write(JSON.stringify(obj) + "\n");
  if (step.kind === "tool") {
    line({ model: body.model, message: { role: "assistant", content: "", tool_calls: [{ function: { name: step.name, arguments: step.input } }] }, done: false });
  } else {
    for (const w of (step.text || "ok").match(/.{1,6}/gs)) line({ model: body.model, message: { role: "assistant", content: w }, done: false });
  }
  line({ model: body.model, message: { role: "assistant", content: "" }, done: true, done_reason: "stop" });
  res.end();
}

if (import.meta.url === `file://${process.argv[1].replace(/\\/g, "/")}` || process.argv[1]?.endsWith("mock-llm-server.mjs")) {
  const { port } = await startMockServer(Number(process.env.PORT || 0));
  console.log(`mock LLM server on http://127.0.0.1:${port}`);
}
