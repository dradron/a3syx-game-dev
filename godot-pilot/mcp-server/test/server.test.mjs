// Tests the MCP server against a fake GodotPilot bridge, using the real MCP SDK client over stdio.
//   npm test

import { test } from "node:test";
import assert from "node:assert/strict";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { WebSocketServer } from "ws";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";
import { ToolListChangedNotificationSchema } from "@modelcontextprotocol/sdk/types.js";

const serverJs = path.join(path.dirname(fileURLToPath(import.meta.url)), "..", "dist", "index.js");
const TOKEN = "secret-token";

const TOOLS = [
  { name: "get_open_scene", kind: "read", description: "Scene tree", input_schema: { type: "object", properties: { max_depth: { type: "integer" } } } },
  { name: "add_node", kind: "write", description: "Add a node", input_schema: { type: "object", properties: { type: { type: "string" } }, required: ["type"] } },
  { name: "capture_viewport", kind: "read", description: "Screenshot", input_schema: { type: "object", properties: {} } },
];

/** Minimal stand-in for the plugin's bridge_server.gd. */
function fakeBridge(port = 0) {
  const calls = [];
  const wss = new WebSocketServer({ host: "127.0.0.1", port });
  wss.on("connection", (ws) => {
    let authed = false;
    ws.on("message", (raw) => {
      const msg = JSON.parse(raw.toString());
      const reply = (result) => ws.send(JSON.stringify({ jsonrpc: "2.0", id: msg.id, result }));
      if (!authed) {
        if (msg.method === "auth" && msg.params?.token === TOKEN) {
          authed = true;
          return reply({ ok: true, godot_version: "4.7.2-test", project: "Fake" });
        }
        ws.send(JSON.stringify({ jsonrpc: "2.0", id: msg.id, error: { code: -32001, message: "Unauthorized" } }));
        return ws.close(4001, "unauthorized");
      }
      if (msg.method === "list_tools") return reply({ tools: TOOLS });
      if (msg.method === "call_tool") {
        calls.push(msg.params);
        const { name, arguments: args } = msg.params;
        if (name === "add_node") return reply({ ok: true, result: { path: args.type }, error: "" });
        if (name === "capture_viewport") return reply({ ok: true, result: { width: 1, height: 1 }, error: "", images: [{ data: "iVBORw0KGgo=", mime_type: "image/png" }] });
        return reply({ ok: false, result: null, error: `Unknown tool '${name}'.` });
      }
    });
  });
  return new Promise((resolve) => wss.on("listening", () => resolve({ wss, port: wss.address().port, calls })));
}

async function connectClient(env) {
  const transport = new StdioClientTransport({
    command: process.execPath,
    args: [serverJs],
    env: { ...process.env, GODOT_PILOT_CONFIG_DIR: path.join(process.cwd(), "no-such-dir"), ...env },
    stderr: "pipe",
  });
  const client = new Client({ name: "test", version: "1.0.0" });
  await client.connect(transport);
  return client;
}

async function freePort() {
  const { wss, port } = await fakeBridge();
  await new Promise((r) => wss.close(r));
  return port;
}

test("lists the plugin's tools and forwards calls", async () => {
  const bridge = await fakeBridge();
  const client = await connectClient({ GODOT_PILOT_PORT: String(bridge.port), GODOT_PILOT_TOKEN: TOKEN });
  try {
    const { tools } = await client.listTools();
    const names = tools.map((t) => t.name);
    assert.deepEqual(names, ["get_open_scene", "add_node", "capture_viewport", "godot_pilot_status"]);
    const add = tools.find((t) => t.name === "add_node");
    assert.deepEqual(add.inputSchema.required, ["type"]);
    assert.equal(add.annotations.readOnlyHint, false);
    assert.equal(tools[0].annotations.readOnlyHint, true);

    const r = await client.callTool({ name: "add_node", arguments: { type: "Sprite2D" } });
    assert.equal(r.isError, false);
    assert.deepEqual(JSON.parse(r.content[0].text), { path: "Sprite2D" });
    assert.deepEqual(bridge.calls[0], { name: "add_node", arguments: { type: "Sprite2D" } });

    const img = await client.callTool({ name: "capture_viewport", arguments: {} });
    assert.equal(img.content[1].type, "image");
    assert.equal(img.content[1].mimeType, "image/png");
    assert.equal(img.content[1].data, "iVBORw0KGgo=");

    const bad = await client.callTool({ name: "nope", arguments: {} });
    assert.equal(bad.isError, true);
    assert.match(bad.content[0].text, /Unknown tool/);

    const status = await client.callTool({ name: "godot_pilot_status", arguments: {} });
    assert.match(status.content[0].text, /Connected to Godot 4\.7\.2-test/);
  } finally {
    await client.close();
    bridge.wss.close();
  }
});

test("clear error when Godot is not running, then recovers when it starts", async () => {
  const port = await freePort();
  const client = await connectClient({ GODOT_PILOT_PORT: String(port), GODOT_PILOT_TOKEN: TOKEN });
  let listChanged = false;
  client.setNotificationHandler(ToolListChangedNotificationSchema, () => {
    listChanged = true;
  });
  try {
    const { tools } = await client.listTools();
    assert.deepEqual(tools.map((t) => t.name), ["godot_pilot_status"]);
    const r = await client.callTool({ name: "add_node", arguments: { type: "Node2D" } });
    assert.equal(r.isError, true);
    assert.match(r.content[0].text, /Open your project in Godot with the GodotPilot plugin enabled/);

    // Godot starts: the next call reconnects without restarting the MCP server.
    const bridge = await fakeBridge(port);
    const ok = await client.callTool({ name: "add_node", arguments: { type: "Node2D" } });
    assert.equal(ok.isError, false);
    for (let i = 0; i < 50 && !listChanged; i++) await new Promise((r) => setTimeout(r, 100));
    assert.ok(listChanged, "tools/list_changed was sent once tools became available");
    const after = await client.listTools();
    assert.equal(after.tools.length, 4);

    // Godot quits: calls fail clearly again.
    for (const ws of bridge.wss.clients) ws.terminate();
    await new Promise((r) => bridge.wss.close(r));
    const gone = await client.callTool({ name: "add_node", arguments: { type: "Node2D" } });
    assert.equal(gone.isError, true);
    assert.match(gone.content[0].text, /Godot/);
  } finally {
    await client.close();
  }
});

test("wrong token is reported", async () => {
  const bridge = await fakeBridge();
  const client = await connectClient({ GODOT_PILOT_PORT: String(bridge.port), GODOT_PILOT_TOKEN: "wrong" });
  try {
    const r = await client.callTool({ name: "add_node", arguments: { type: "Node2D" } });
    assert.equal(r.isError, true);
    assert.match(r.content[0].text, /rejected the bridge token/);
  } finally {
    await client.close();
    bridge.wss.close();
  }
});

test("reads the token from the plugin's discovery file", async () => {
  const fs = await import("node:fs");
  const os = await import("node:os");
  const bridge = await fakeBridge();
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "gp-cfg-"));
  fs.mkdirSync(path.join(dir, "godot_pilot"));
  fs.writeFileSync(path.join(dir, "godot_pilot", `bridge-${bridge.port}.json`), JSON.stringify({ port: bridge.port, token: TOKEN }));
  const client = await connectClient({ GODOT_PILOT_PORT: String(bridge.port), GODOT_PILOT_TOKEN: "", GODOT_PILOT_CONFIG_DIR: dir });
  try {
    const r = await client.callTool({ name: "add_node", arguments: { type: "Node3D" } });
    assert.equal(r.isError, false, r.content[0].text);
  } finally {
    await client.close();
    bridge.wss.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
