// MCP server wiring: turns the GodotPilot bridge tools into MCP tools.

import { Server } from "@modelcontextprotocol/sdk/server/index.js";
import { CallToolRequestSchema, ListToolsRequestSchema, type CallToolResult, type Tool } from "@modelcontextprotocol/sdk/types.js";
import { BridgeError, GodotBridge, NOT_RUNNING_MESSAGE, type BridgeTool, type ToolResult } from "./bridge.js";

export const VERSION = "0.1.0";
export const STATUS_TOOL = "godot_pilot_status";

export function createServer(bridge: GodotBridge, log: (msg: string) => void = () => {}) {
  let tools: BridgeTool[] = [];
  let toolsKey = "";

  const server = new Server(
    { name: "godot-pilot", version: VERSION },
    {
      capabilities: { tools: { listChanged: true } },
      instructions:
        "Tools that read and edit the project open in the Godot 4 editor. Inspect first (get_project_info, " +
        "get_open_scene), use get_class_docs when unsure an API exists, keep changes small, validate scripts " +
        "after writing them, and run the scene to check for errors. All edits are undoable in the editor.",
    },
  );

  async function refreshTools(): Promise<boolean> {
    const next = await bridge.listTools();
    const key = JSON.stringify(next);
    const changed = key !== toolsKey;
    tools = next;
    toolsKey = key;
    return changed;
  }

  async function notifyIfChanged() {
    try {
      if (await refreshTools()) await server.sendToolListChanged();
    } catch {
      // Not connected; the next call or background attempt retries.
    }
  }

  server.setRequestHandler(ListToolsRequestSchema, async () => {
    try {
      await refreshTools();
    } catch (e) {
      log(`list_tools: ${(e as Error).message}`);
    }
    const list: Tool[] = tools.map((t) => ({
      name: t.name,
      description: t.description,
      inputSchema: { type: "object", ...(t.input_schema as object) } as Tool["inputSchema"],
      annotations: {
        readOnlyHint: t.kind === "read",
        destructiveHint: t.kind === "write",
        idempotentHint: t.kind === "read",
        openWorldHint: false,
      },
    }));
    list.push({
      name: STATUS_TOOL,
      description:
        "Check the connection to the Godot editor and (re)load its tools. Call this if Godot tools are missing or a call failed because Godot was not running.",
      inputSchema: { type: "object", properties: {} },
      annotations: { readOnlyHint: true, openWorldHint: false },
    });
    return { tools: list };
  });

  server.setRequestHandler(CallToolRequestSchema, async (req): Promise<CallToolResult> => {
    const name = req.params.name;
    const args = (req.params.arguments ?? {}) as Record<string, unknown>;
    if (name === STATUS_TOOL) {
      try {
        const changed = await refreshTools();
        if (changed) await server.sendToolListChanged();
        return text(
          `Connected to Godot ${bridge.info.godot_version ?? ""} (project: ${bridge.info.project ?? "?"}). ` +
            `${tools.length} tools available${changed ? "; the tool list was refreshed" : ""}.`,
        );
      } catch (e) {
        return text((e as Error).message, true);
      }
    }
    let result: ToolResult;
    try {
      result = await bridge.callTool(name, args);
      if (!toolsKey) void notifyIfChanged();
    } catch (e) {
      const msg = e instanceof BridgeError ? e.message : `${NOT_RUNNING_MESSAGE} (${(e as Error).message})`;
      return text(msg, true);
    }
    return toResult(result);
  });

  return { server, refreshTools, notifyIfChanged };
}

function text(t: string, isError = false): CallToolResult {
  return { content: [{ type: "text", text: t }], isError };
}

/** Bridge result -> MCP content: the JSON result as text, plus any images. */
export function toResult(r: ToolResult): CallToolResult {
  const content: CallToolResult["content"] = [];
  if (r.ok) {
    content.push({ type: "text", text: typeof r.result === "string" ? r.result : JSON.stringify(r.result, null, 2) });
  } else {
    let msg = `Error: ${r.error || "unknown error"}`;
    if (r.result !== null && r.result !== undefined) msg += `\n${JSON.stringify(r.result, null, 2)}`;
    content.push({ type: "text", text: msg });
  }
  for (const img of r.images ?? []) {
    content.push({ type: "image", data: img.data, mimeType: img.mime_type || "image/png" });
  }
  return { content, isError: !r.ok };
}
