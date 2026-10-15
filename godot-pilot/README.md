# GodotPilot

An open-source AI assistant for the **Godot 4** editor. You can use it in two ways:

1. **Chat in the editor.** A dock where you talk to an LLM: **your Claude Pro/Max subscription** (sign in with Claude, no API key), a Claude API key, any OpenAI-compatible server, or a local Ollama model. The model reads and changes your open project through tools, and you approve each change.
2. **Control from external agents.** The same tools are exposed over the [Model Context Protocol](https://modelcontextprotocol.io), so Claude Code, Cursor, Claude Desktop and other MCP clients can drive the editor.

Every change goes through Godot's undo history, so **Ctrl+Z reverts it**.

![GodotPilot in the Godot editor](docs/screenshots/editor.png)

| Approving a change | Settings |
|---|---|
| ![Approval card](docs/screenshots/dock-approval.png) | ![Settings dialog](docs/screenshots/settings.png) |

## Contents

- [Features](#features)
- [Install](#install)
- [Choose a model provider](#choose-a-model-provider)
- [Use your Claude subscription](#use-your-claude-subscription)
- [Using the chat dock](#using-the-chat-dock)
- [Using GodotPilot from Claude Code, Cursor or Claude Desktop (MCP)](#using-godotpilot-from-claude-code-cursor-or-claude-desktop-mcp)
- [Tools](#tools)
- [Security and privacy](#security-and-privacy)
- [Demo project](#demo-project)
- [Development and tests](#development-and-tests)
- [Known limitations](#known-limitations)

## Features

- **The tools are defined once**, in GDScript. The chat agent and the MCP server both use the same registry, so they always have the same tools.
- **Scene and node editing**: create, open and save scenes; add, remove, rename, reparent and duplicate nodes; set properties (vectors, colors, enums by name, inline resources such as collision shapes); instance scenes; connect signals; select nodes.
- **Scripts**: create them from templates (top-down, platformer, 3D character) or from full source, attach them, and validate them with Godot's own compiler, which reports errors with line numbers.
- **Run and check**: run the project or the current scene, read the Output panel and the Debugger's error list, and take screenshots of the editor viewports or the running game for vision-capable models.
- **Safe by default**: you approve every write tool, or choose "Always allow this session". Paths are validated, so nothing is written outside `res://` or into `.godot/`.
- **Three providers**:
  - Anthropic: Messages API with streaming, thinking replay, tool use and images.
  - OpenAI-compatible: OpenAI, OpenRouter, LM Studio, vLLM and others.
  - Ollama: local models.
- **Chat dock**:
  - Replies stream token by token.
  - Each tool call appears as a collapsible card.
  - Context chips attach the scene tree, the selection, the open script or recent errors.
  - A **Fix errors** button.
  - Chat history is saved per project.

## Install

Requirements: **Godot 4.3 or newer** (tested on 4.3 and 4.7). The plugin is pure GDScript; there is nothing to compile.

1. Either install the zip: run `node scripts/package-addon.mjs` to build `build/godot-pilot-v<version>.zip`, then in Godot open the **AssetLib** tab, click **Import...**, pick the zip and click **Install**. Or copy `addons/godot_pilot` into your project's `addons/` folder by hand.
2. Open **Project → Project Settings → Plugins** and enable **GodotPilot**.
   Enabling it also registers a small `GodotPilotRuntime` autoload. It only answers screenshot requests while the game runs from the editor, and does nothing in exported games.
3. The **GodotPilot** dock appears in its own column on the right side of the editor.

## Choose a model provider

Click the gear button in the dock to open the settings.

| Provider | What to set |
|---|---|
| **Claude subscription** (default) | Click **Sign in with Claude**. See [below](#use-your-claude-subscription). |
| **Anthropic API key** | API key. The default model is `claude-sonnet-5-5`; the dropdown also offers `claude-opus-5-5` and `claude-haiku-5-5`. **Effort** controls how much the model thinks before answering. |
| **OpenAI-compatible** | Base URL (`https://api.openai.com/v1`, `https://openrouter.ai/api/v1`, `http://localhost:1234/v1` for LM Studio, …), an API key if the server needs one, and a model. Click **Fetch models** to list what the server offers. |
| **Ollama** | Base URL (default `http://localhost:11434`) and a model that supports tool calling. Click **Fetch models** to list the installed ones. |

API keys are stored in **Godot's editor settings for your user account**, never in the project folder, so they cannot end up in version control.

Notes on Claude:
- Current Claude models choose for themselves how much to think. GodotPilot sets the depth with *Effort* and never sends `temperature`, because these models reject it.
- On the official API, Opus 5.5 and Sonnet 5.5 requests opt into Anthropic's server-side refusal fallback. A declined request is retried on Anthropic's recommended fallback model. You can turn this off in Settings.

## Use your Claude subscription

If you have a Claude Pro or Max plan, you can use it in the dock instead of an API key:

1. Install **Claude Code**, Anthropic's official CLI, once: `npm install -g @anthropic-ai/claude-code`. The settings dialog links to the other install options.
2. Open GodotPilot settings, choose **Claude subscription**, and click **Sign in with Claude**. Your browser opens Claude's sign-in page; approve it, and the dialog shows your account and plan.
3. Pick a model (`sonnet`, `opus`, `haiku` or a full model id) and chat.

How it works: GodotPilot runs Claude Code in the background, with its own built-in tools turned off and only GodotPilot's tools connected. The connection uses the plugin's built-in MCP endpoint on `127.0.0.1`. Usage comes out of your plan, and the dock footer shows how much of your five-hour and weekly limits you've used. Tool calls still go through the dock's approvals and the editor's undo history. Stopping and continuing a chat resumes the same Claude Code session.

Signing in happens in Claude Code, Anthropic's own app. GodotPilot never handles your Claude credentials. Anthropic's terms limit subscription use to its own apps, which is why GodotPilot goes through Claude Code rather than signing you in itself. Check Anthropic's current terms if you plan to redistribute this setup.

## Using the chat dock

- Type a request and press **Enter** to send it (**Shift+Enter** inserts a new line). Click **Stop** to cancel at any point, even in the middle of a reply.
- **Tool cards** show each call's arguments, status (pending, awaiting approval, running, done, failed) and result. Click a card to expand it.
- **Approvals**: write tools wait for **Approve**, **Reject** or **Always allow this session**. To skip approvals entirely, enable *Auto-approve* in Settings.
- **Images**: press **Ctrl+V** to paste a screenshot (e.g. after Win+Shift+S), drag images from the FileSystem dock or File Explorer onto the chat, or use **+ → Attach image… / Attach editor screenshot**. Large images are scaled to 1568 px.
- **Context chips** attach the scene tree, the selected nodes, the open script or the latest errors to your next message.
- **Fix errors** collects the errors from the Output panel and the Debugger and asks the agent to fix them. The agent then validates its changes and runs the scene again.
- **History**: chats are saved under `user://godot_pilot/chats/` (in Godot's per-project user data folder, not in your project). Reopen them from the clock button.
- **Undo**: node and property changes go into the scene's undo history; file writes go into the editor's global history. Press **Ctrl+Z** to revert them.

Example requests:

> Make a 2D player with WASD movement and a camera.
>
> Why does my enemy fall through the floor? Check the collision layers.
>
> Add a pause menu with Resume and Quit buttons.

## Using GodotPilot from Claude Code, Cursor or Claude Desktop (MCP)

While the plugin is enabled, the editor offers its tools to MCP clients in two ways. Both listen on **127.0.0.1 only** and require a random token:

- **Built-in HTTP endpoint** (`http://127.0.0.1:6551/mcp`). No Node.js needed. Use this with any client that supports HTTP MCP servers, such as Claude Code.
- **WebSocket bridge** (port 6550), used through the Node MCP server in [`mcp-server/`](mcp-server/) for clients that only support stdio servers, such as Claude Desktop.

### Quickest: Claude Code over HTTP

Settings → **Copy `claude mcp add` (HTTP, no Node needed)**, then paste the command in a terminal. It looks like this:

```bash
claude mcp add --transport http godot-pilot --scope user http://127.0.0.1:6551/mcp --header "Authorization: Bearer <token from settings>"
```

### Through the Node server (stdio clients)

#### 1. Build the MCP server

```bash
cd mcp-server
npm install
npm run build        # produces mcp-server/dist/index.js
```

Node 20 or newer is required. Once the package is published, `npx -y godot-pilot-mcp` will also work. Until then, point your client at the built `dist/index.js` as shown below.

#### 2. Register it with your MCP client

The token does **not** need to go into the config. When GodotPilot starts the bridge, it writes the port and token to a file in your user config folder, outside any project:

- Windows: `%APPDATA%\godot_pilot\bridge-6550.json`
- macOS: `~/Library/Application Support/godot_pilot/bridge-6550.json`
- Linux: `~/.config/godot_pilot/bridge-6550.json`

The MCP server reads that file. If you turn the file off, pass the token yourself with `GODOT_PILOT_TOKEN`.

The settings dialog has buttons that copy a ready-made config. In the examples below, use your own path to the built server.

**Claude Code** (CLI, user-wide):

```bash
claude mcp add godot-pilot --scope user -e GODOT_PILOT_PORT=6550 -- node /path/to/godot-pilot/mcp-server/dist/index.js
```

or a project-level `.mcp.json`:

```json
{
  "mcpServers": {
    "godot-pilot": {
      "command": "node",
      "args": ["/path/to/godot-pilot/mcp-server/dist/index.js"],
      "env": { "GODOT_PILOT_PORT": "6550" }
    }
  }
}
```

**Claude Desktop**: edit `claude_desktop_config.json` (Settings → Developer → Edit Config):

```json
{
  "mcpServers": {
    "godot-pilot": {
      "command": "node",
      "args": ["C:\\path\\to\\godot-pilot\\mcp-server\\dist\\index.js"],
      "env": { "GODOT_PILOT_PORT": "6550" }
    }
  }
}
```

**Cursor**: add the same `mcpServers` entry to `.cursor/mcp.json`.

On Windows, when you use `npx` instead of `node`, wrap the command as `"command": "cmd", "args": ["/c", "npx", "-y", "godot-pilot-mcp"]`.

#### 3. Use it

Open your project in Godot with the plugin enabled, then ask your agent something like *"Make a 2D player with WASD movement and a camera in my Godot project"*.

- Calls from MCP clients run without approval by default. Enable *Approval → Ask in the dock before MCP write calls* to review them in the dock.
- The dock footer shows the bridge status (listening, or client connected), and MCP calls appear as cards labelled `MCP ·`.
- If Godot isn't running, tool calls return a clear error, and the server reconnects automatically on the next call. It also offers a `godot_pilot_status` tool that checks the connection and reloads the tool list.

| Variable | Default | Meaning |
|---|---|---|
| `GODOT_PILOT_PORT` | `6550` | Bridge port (must match the plugin's setting) |
| `GODOT_PILOT_TOKEN` | from the discovery file | Bridge token, if the discovery file is turned off |

## Tools

| Tool | Kind | Purpose |
|---|---|---|
| `get_project_info` | read | Name, Godot version, main scene, autoloads, input map, rendering method, window size |
| `list_files` | read | List `res://` files, filtered by extension or glob |
| `read_file` / `write_file` | read / write | Text files: scripts, scenes, resources, shaders, configs |
| `get_open_scene` | read | The edited scene's node tree (name, type, path, script, key non-default properties) |
| `open_scene` / `create_scene` / `save_scene` | write | `create_scene` takes a root node type |
| `add_node` | write | Parent, type, name and initial properties |
| `remove_node` / `rename_node` / `reparent_node` / `duplicate_node` | write | Keep ownership correct and undo cleanly |
| `get_node_properties` | read | Editor-visible properties with types and values (optionally only changed ones) |
| `set_node_property` | write | One or many properties; converts JSON to Vector2/3, Color, NodePath, enums and resources |
| `instance_scene` | write | Add a PackedScene as a child |
| `create_script` / `attach_script` | write | Create a GDScript from a template or from full source, then attach it |
| `connect_signal` | write | Persistent signal connection between nodes |
| `get_class_docs` | read | Properties, methods, signals and enums from `ClassDB`, so the model doesn't invent APIs (maps Godot 3 names to Godot 4) |
| `set_main_scene` | write | Set `application/run/main_scene` |
| `run_project` / `run_current_scene` / `stop_project` | write | Run, wait, then report output and errors |
| `get_output_log` | read | Output panel, Debugger errors and the game's log file |
| `validate_script` | read | Compile a GDScript and return errors with line numbers |
| `capture_viewport` | read | PNG of the 2D or 3D editor viewport, or of the running game |
| `get_selection` / `set_selection` | read / write | Nodes selected in the editor |

Each tool returns `{ "ok": bool, "result": ..., "error": "..." }`. Screenshots also carry `images`.

### Value formats for properties

| Godot type | JSON |
|---|---|
| Vector2 / Vector3 | `[x, y]`, `[x, y, z]` or `{"x": .., "y": ..}` |
| Color | `"#ff8800"`, `"#ff8800cc"`, `"red"` or `[r, g, b, a]` |
| Enum | `1` or the option name, e.g. `"Floating"` |
| Resource | `"res://path.tres"`, or an inline resource: `{"_type": "RectangleShape2D", "size": [32, 32]}` |
| Anything else | Godot literal syntax, e.g. `"Transform2D(1, 0, 0, 1, 10, 20)"` |

## Security and privacy

- **No telemetry.** GodotPilot only talks to the model provider you configure, and to MCP clients on your own machine.
- **Secrets stay out of the project.** API keys and the bridge token live in Godot's per-user editor settings. The discovery file lives in your user config folder. Chats are saved under `user://`. The test suite scans every file under `res://`, including `.godot/`, to make sure no key or token is written there.
- **The bridge is local and authenticated.** It binds `127.0.0.1` only, and a client must send the token as its first message or it is disconnected. You can regenerate the token in Settings.
- **Path checks.** Paths must start with `res://`, cannot contain `..` or escape the project, and cannot target `.godot/` or the plugin's own folder. Only text file types can be written.
- **Approvals.** Write tools ask first in the chat dock, unless you enable *Auto-approve*. MCP write calls can require approval too.

## Demo project

```bash
node scripts/sync-demo.mjs     # copies the addon into examples/demo_project (use --link while developing)
```

Then open `examples/demo_project/project.godot` in Godot 4.3+ and try the example requests above.

## Development and tests

```
addons/godot_pilot/
  plugin.gd               EditorPlugin: dock, bridge, settings, debugger plugin
  settings.gd             EditorSettings access (keys, models, bridge)
  ui/                     chat dock, message view (markdown + tool cards), settings dialog
  agent/agent_loop.gd     multi-turn tool loop: retries, cancel, truncation
  agent/claude_code_session.gd  "Claude subscription" mode: runs the user's Claude Code CLI
  agent/providers/        anthropic, openai-compatible, ollama (streaming over HTTPClient)
  agent/system_prompt.md
  tools/                  registry, executor (validation + approvals), tool groups
  bridge/bridge_server.gd WebSocket JSON-RPC server (127.0.0.1 + token)
  bridge/mcp_http_server.gd  MCP over Streamable HTTP, built in (127.0.0.1 + token)
  runtime/                in-game screenshot helper + editor debugger plugin
mcp-server/               TypeScript MCP server (stdio) <-> bridge client
tests/godot/              in-editor test suites
tests/mock-llm-server.mjs mock Anthropic / OpenAI / Ollama endpoints
scripts/                  test runner, demo sync
```

The tests run inside a real, headless Godot editor. The runner copies the Godot binary into `.godot-test-bin/` and runs it in self-contained mode, so your own editor settings are never touched.

```bash
export GODOT_BIN=/path/to/Godot_v4.x            # or pass --godot <path>

node scripts/godot-test.mjs editor_tests.gd                   # every tool, undo/redo, path checks, approvals
node scripts/godot-test.mjs --mock agent_tests.gd             # agent loop, all three providers, dock flows, Fix errors
node scripts/godot-test.mjs lifecycle_tests.gd                # enable/disable, bridge shutdown, secret scan
node scripts/godot-test.mjs claude_code_tests.gd              # real Claude Code + your signed-in plan (uses a little usage)
node scripts/godot-test.mjs --e2e mcp-server/test/e2e-godot.mjs  # real editor + MCP server + MCP client
(cd mcp-server && npm test)                                   # MCP server against a fake bridge
```

`agent_tests.gd` uses `tests/mock-llm-server.mjs`, which speaks the Anthropic, OpenAI and Ollama wire formats and rejects malformed requests, so the provider code is tested without API keys. Screenshots are regenerated with `node scripts/godot-test.mjs --windowed --mock screenshots.gd -- --shots-dir=<absolute path>/docs/screenshots`.

## Known limitations

- **Undo covers edits, not file-level scene operations.** Undo covers node edits, property changes, signal connections, script attachment, file writes and the main scene setting. Creating a scene file, opening a scene and saving are file operations and are not undone by Ctrl+Z.
- **`validate_script` reports only the first parse error per file.** It runs `godot --check-only` in a background process, which takes about a second and stops at the first error.
- **`get_output_log` reads the editor's Output and Debugger panels through the editor UI tree**, because Godot has no public API for them. It is tested on Godot 4.3 and 4.7. If a future Godot version changes those panels, it falls back to the game's log file.
- **`capture_viewport` needs a renderer.** It returns a clear error in a headless editor. Game screenshots need the `GodotPilotRuntime` autoload, which the plugin adds when you enable it.
- **Closed scenes and other projects are out of reach.** Tools work on the edited scene and the open project.
- **The MCP package is not on npm yet.** Use the local `dist/index.js` path.

## License

MIT. See [LICENSE](LICENSE).
