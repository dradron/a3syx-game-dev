// End-to-end acceptance test through MCP: real Godot editor (headless) + GodotPilot bridge +
// the built MCP server + the MCP SDK client. Run with:
//   node scripts/godot-test.mjs --e2e mcp-server/test/e2e-godot.mjs
//
// Scenario: "Make a 2D player with WASD movement and a camera", done with tool calls the way an
// external agent would: CharacterBody2D + CollisionShape2D + Sprite2D + Camera2D, a working
// script, saved, set as main scene and run without errors.

import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";

const here = path.dirname(fileURLToPath(import.meta.url));
const serverJs = path.join(here, "..", "dist", "index.js");
const project = process.env.GODOT_PILOT_PROJECT;

let passed = 0;
async function step(name, fn) {
  try {
    const r = await fn();
    passed++;
    console.log(`  ok   ${name}`);
    return r;
  } catch (e) {
    console.log(`  FAIL ${name}\n       ${e.message.split("\n").join("\n       ")}`);
    process.exitCode = 1;
    return undefined;
  }
}

const transport = new StdioClientTransport({ command: process.execPath, args: [serverJs], env: { ...process.env }, stderr: "inherit" });
const client = new Client({ name: "e2e", version: "1.0.0" });
await client.connect(transport);

async function call(name, args = {}) {
  const r = await client.callTool({ name, arguments: args });
  const text = r.content.find((c) => c.type === "text")?.text ?? "";
  if (r.isError) throw new Error(`${name} failed: ${text}`);
  let data = text;
  try {
    data = JSON.parse(text);
  } catch {}
  return { data, content: r.content };
}

console.log("\n=== MCP end-to-end ===");
await step("tools listed from the plugin", async () => {
  // The server may still be connecting; the status tool forces it.
  await client.callTool({ name: "godot_pilot_status", arguments: {} });
  const { tools } = await client.listTools();
  const names = tools.map((t) => t.name);
  for (const n of ["create_scene", "add_node", "create_script", "run_project", "capture_viewport"]) assert.ok(names.includes(n), `missing ${n}`);
  assert.ok(tools.length >= 28, `only ${tools.length} tools`);
});
await step("get_project_info", async () => {
  const { data } = await call("get_project_info");
  assert.equal(data.name, "GodotPilot Demo");
});
await step("create player scene", () => call("create_scene", { path: "res://e2e/player.tscn", root_type: "CharacterBody2D", root_name: "Player" }));
await step("collision shape", () => call("add_node", { type: "CollisionShape2D", properties: { shape: { _type: "RectangleShape2D", size: [28, 28] } } }));
await step("sprite", () => call("add_node", { type: "Sprite2D", properties: { texture: "res://icon.svg", scale: [0.25, 0.25] } }));
await step("camera", () => call("add_node", { type: "Camera2D", properties: { enabled: true, position_smoothing_enabled: true } }));
await step("movement script attached", async () => {
  const { data } = await call("create_script", { path: "res://e2e/player.gd", template: "topdown_2d", attach_to: "." });
  assert.equal(data.valid, true);
  assert.equal(data.attached_to, ".");
});
await step("scene tree is complete", async () => {
  const { data } = await call("get_open_scene");
  assert.equal(data.tree.type, "CharacterBody2D");
  assert.equal(data.tree.script, "res://e2e/player.gd");
  const types = data.tree.children.map((c) => c.type).sort();
  assert.deepEqual(types, ["Camera2D", "CollisionShape2D", "Sprite2D"]);
});
await step("save + main scene", async () => {
  await call("save_scene");
  await call("set_main_scene", { path: "res://e2e/player.tscn" });
  if (project) {
    const tscn = fs.readFileSync(path.join(project, "e2e", "player.tscn"), "utf8");
    assert.match(tscn, /RectangleShape2D/);
    assert.match(tscn, /player\.gd/);
  }
});
const run = await step("run_project without errors", async () => {
  const { data } = await call("run_project", { wait_seconds: 4 });
  console.log(`       running=${data.running}; errors=${JSON.stringify(data.errors)}`);
  const real = data.errors.filter((e) => !/RID|leaked|texture_2d_get|Parameter "t" is null/i.test(e));
  assert.deepEqual(real, []);
  return data;
});
if (run?.running) {
  await step("capture the running game", async () => {
    const { content } = await call("capture_viewport", { target: "game", max_size: 256 });
    const img = content.find((c) => c.type === "image");
    assert.ok(img && img.data.length > 100, "no image returned");
  });
}
await step("stop_project", () => call("stop_project"));
await step("validate a deliberately broken script", async () => {
  const { data } = await call("validate_script", { source: "extends CharacterBody2D\nfunc _physics_process(delta):\n\tvelocity = Vector2(speed, 0)\n" });
  assert.equal(data.valid, false);
  assert.equal(data.errors[0].line, 3);
});
await step("runtime errors from the game are reported", async () => {
  await call("create_scene", { path: "res://e2e_bug/bug.tscn", root_type: "Node2D" });
  const src = "extends Node2D\n\nvar target: Node = null\n\n\nfunc _ready() -> void:\n\ttarget.queue_free()\n";
  await call("create_script", { path: "res://e2e_bug/bug.gd", content: src, attach_to: "." });
  await call("save_scene");
  const { data } = await call("run_current_scene", { wait_seconds: 3 });
  console.log(`       errors=${JSON.stringify(data.errors).slice(0, 300)}`);
  assert.ok(data.errors.some((e) => /null instance|queue_free/.test(e)), "the null-instance error was not reported");
  const log = await call("get_output_log", { errors_only: true });
  const all = [...log.data.debugger_errors, ...(log.data.output_errors || [])];
  assert.ok(all.some((e) => /queue_free|null instance/.test(e)), "get_output_log does not show the error");
  await call("stop_project");
});
await step("bad call returns a clear error", async () => {
  const r = await client.callTool({ name: "add_node", arguments: { type: "KinematicBody2D" } });
  assert.equal(r.isError, true);
  assert.match(r.content[0].text, /not a Node class/);
});

await client.close();
console.log(`=== ${passed} steps passed${process.exitCode ? ", some failed" : ""} ===`);
