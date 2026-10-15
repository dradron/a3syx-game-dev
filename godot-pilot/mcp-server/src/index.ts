#!/usr/bin/env node
// GodotPilot MCP server: exposes the tools of a running Godot editor (GodotPilot plugin) over
// the Model Context Protocol on stdio. Tools are not hard-coded; they are read from the plugin
// with `list_tools`, so the editor stays the single source of truth.
//
// Environment:
//   GODOT_PILOT_PORT   bridge port (default 6550)
//   GODOT_PILOT_TOKEN  bridge token (optional; otherwise read from the plugin's discovery file)

import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { GodotBridge, resolveEndpoint } from "./bridge.js";
import { VERSION, createServer } from "./server.js";

const RECONNECT_INTERVAL_MS = 4000;

const log = (msg: string) => process.stderr.write(`[godot-pilot-mcp] ${msg}
`);

async function main() {
  const ep = resolveEndpoint();
  log(`v${VERSION}; bridge port ${ep.port}; token from ${ep.source}`);
  const bridge = new GodotBridge(() => resolveEndpoint(), log);
  const { server, notifyIfChanged } = createServer(bridge, log);

  // Keep trying in the background so the tool list appears once Godot starts.
  let wasConnected = false;
  const tick = async () => {
    if (bridge.connected) return;
    try {
      await bridge.ensureConnected(1500);
      wasConnected = true;
      await notifyIfChanged();
    } catch {
      if (wasConnected) {
        wasConnected = false;
        log("lost connection to Godot; retrying in the background");
      }
    }
  };
  bridge.onDisconnect = () => log("Godot disconnected");
  const timer = setInterval(tick, RECONNECT_INTERVAL_MS);
  timer.unref();

  await server.connect(new StdioServerTransport());
  void tick();
  const shutdown = () => {
    bridge.close();
    process.exit(0);
  };
  process.stdin.on("close", shutdown);
  process.on("SIGINT", shutdown);
  process.on("SIGTERM", shutdown);
}

main().catch((e) => {
  log(`fatal: ${(e as Error).stack || e}`);
  process.exit(1);
});
