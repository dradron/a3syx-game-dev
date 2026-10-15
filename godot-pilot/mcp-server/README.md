# godot-pilot-mcp

An MCP server (stdio) that exposes the tools of a running Godot 4 editor with the **GodotPilot** plugin to MCP clients such as Claude Code, Cursor and Claude Desktop.

It doesn't define any tools of its own. On startup it connects to the plugin's bridge (a WebSocket on `127.0.0.1`), calls `list_tools`, and registers whatever the plugin reports. Calls are forwarded as-is, and screenshots come back as MCP image content.

```bash
npm install
npm run build
node dist/index.js        # normally started by your MCP client, not by hand
```

| Variable | Default | Meaning |
|---|---|---|
| `GODOT_PILOT_PORT` | `6550` | Bridge port (must match the plugin's setting) |
| `GODOT_PILOT_TOKEN` | read from `<config dir>/godot_pilot/bridge-<port>.json` | Bridge token |

If Godot isn't running, tool calls return *"Godot is not reachable. Open your project in Godot with the GodotPilot plugin enabled…"* and the server reconnects on the next call. It also retries in the background and sends `tools/list_changed` once the editor's tools become available. The extra `godot_pilot_status` tool checks the connection on demand.

See the [main README](../README.md#using-godotpilot-from-claude-code-cursor-or-claude-desktop-mcp) for client configuration examples.

Tests: `npm test` runs the server against a fake bridge using the official MCP client. `node ../scripts/godot-test.mjs --e2e test/e2e-godot.mjs` runs it against a real headless Godot editor.
