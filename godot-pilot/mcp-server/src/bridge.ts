// WebSocket JSON-RPC client for the Dradron bridge running inside the Godot editor.

import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import WebSocket from "ws";

export interface BridgeTool {
  name: string;
  description: string;
  input_schema: Record<string, unknown>;
  kind: "read" | "write";
}

export interface ToolResult {
  ok: boolean;
  result: unknown;
  error: string;
  images?: { data: string; mime_type: string }[];
}

export class BridgeError extends Error {}

export const NOT_RUNNING_MESSAGE =
  "Godot is not reachable. Open your project in Godot with the Dradron plugin enabled " +
  "(Project > Project Settings > Plugins), then try again.";

/** Folder the plugin writes bridge-<port>.json into (same as Godot's OS.get_config_dir()). */
export function configDir(): string {
  if (process.platform === "win32") return process.env.APPDATA || path.join(os.homedir(), "AppData", "Roaming");
  if (process.platform === "darwin") return path.join(os.homedir(), "Library", "Application Support");
  return process.env.XDG_CONFIG_HOME || path.join(os.homedir(), ".config");
}

export interface Endpoint {
  port: number;
  token: string;
  source: string;
}

/** Port from DRADRON_PORT (default 6550); token from DRADRON_TOKEN or the discovery file.
 *  The GODOT_PILOT_* names and the godot_pilot discovery folder (the plugin's old name) still work. */
export function resolveEndpoint(env: NodeJS.ProcessEnv = process.env): Endpoint {
  const portVar = env.DRADRON_PORT || env.GODOT_PILOT_PORT;
  const port = Number(portVar || 6550);
  if (!Number.isInteger(port) || port <= 0 || port > 65535) throw new BridgeError(`Invalid DRADRON_PORT: ${portVar}`);
  if (env.DRADRON_TOKEN) return { port, token: env.DRADRON_TOKEN, source: "DRADRON_TOKEN" };
  if (env.GODOT_PILOT_TOKEN) return { port, token: env.GODOT_PILOT_TOKEN, source: "GODOT_PILOT_TOKEN" };
  const base = env.DRADRON_CONFIG_DIR || env.GODOT_PILOT_CONFIG_DIR || configDir();
  for (const folder of ["dradron", "godot_pilot"]) {
    const file = path.join(base, folder, `bridge-${port}.json`);
    try {
      const data = JSON.parse(fs.readFileSync(file, "utf8"));
      if (typeof data.token === "string" && data.token) return { port, token: data.token, source: file };
    } catch {
      // try the next folder
    }
  }
  return { port, token: "", source: "none" };
}

interface Pending {
  resolve: (v: unknown) => void;
  reject: (e: Error) => void;
  timer: NodeJS.Timeout;
}

export class GodotBridge {
  private ws: WebSocket | null = null;
  private authed = false;
  private connecting: Promise<void> | null = null;
  private nextId = 1;
  private pending = new Map<number, Pending>();
  public onDisconnect: (() => void) | null = null;
  public info: { godot_version?: string; project?: string } = {};

  constructor(
    private readonly endpointProvider: () => Endpoint = () => resolveEndpoint(),
    private readonly log: (msg: string) => void = () => {},
  ) {}

  get connected(): boolean {
    // Only an authenticated socket counts; calls sent before auth completes would be rejected.
    return this.authed && this.ws !== null && this.ws.readyState === WebSocket.OPEN;
  }

  /** Connects and authenticates if needed. Rejects with a BridgeError when Godot is not reachable. */
  async ensureConnected(timeoutMs = 3000): Promise<void> {
    if (this.connected) return;
    if (!this.connecting) {
      this.connecting = this.open(timeoutMs).finally(() => {
        this.connecting = null;
      });
    }
    return this.connecting;
  }

  private async open(timeoutMs: number): Promise<void> {
    const ep = this.endpointProvider();
    if (!ep.token) {
      throw new BridgeError(
        `${NOT_RUNNING_MESSAGE} (No bridge token found for port ${ep.port}: set DRADRON_TOKEN, ` +
          `or keep "Token file" enabled in Dradron settings.)`,
      );
    }
    const ws = new WebSocket(`ws://127.0.0.1:${ep.port}`, { handshakeTimeout: timeoutMs, maxPayload: 256 * 1024 * 1024 });
    await new Promise<void>((resolve, reject) => {
      const timer = setTimeout(() => {
        ws.terminate();
        reject(new BridgeError(NOT_RUNNING_MESSAGE));
      }, timeoutMs);
      ws.once("open", () => {
        clearTimeout(timer);
        resolve();
      });
      ws.once("error", (err) => {
        clearTimeout(timer);
        reject(new BridgeError(`${NOT_RUNNING_MESSAGE} (${(err as Error).message})`));
      });
    });
    ws.on("message", (data) => this.onMessage(data.toString()));
    ws.on("close", (code, reason) => {
      if (this.ws === ws) {
        this.ws = null;
        this.authed = false;
      }
      this.failAll(new BridgeError(`Connection to Godot closed (${code}${reason.length ? ": " + reason.toString() : ""}). ${NOT_RUNNING_MESSAGE}`));
      this.onDisconnect?.();
    });
    ws.on("error", (err) => this.log(`bridge socket error: ${err.message}`));
    this.ws = ws;
    this.authed = false;
    try {
      this.info = (await this.request("auth", { token: ep.token }, timeoutMs)) as typeof this.info;
      this.authed = true;
    } catch (e) {
      ws.close();
      this.ws = null;
      throw new BridgeError(
        `Godot rejected the bridge token (${(e as Error).message}). Copy the MCP config again from Dradron settings, ` +
          `or restart the MCP client after regenerating the token.`,
      );
    }
    this.log(`connected to Godot ${this.info.godot_version ?? "?"} (${this.info.project ?? "?"}) on port ${ep.port}`);
  }

  private onMessage(text: string): void {
    let msg: { id?: number; result?: unknown; error?: { message?: string } };
    try {
      msg = JSON.parse(text);
    } catch {
      return;
    }
    if (typeof msg.id !== "number") return;
    const p = this.pending.get(msg.id);
    if (!p) return;
    this.pending.delete(msg.id);
    clearTimeout(p.timer);
    if (msg.error) p.reject(new BridgeError(msg.error.message || "bridge error"));
    else p.resolve(msg.result);
  }

  private failAll(err: Error): void {
    for (const [id, p] of this.pending) {
      clearTimeout(p.timer);
      p.reject(err);
      this.pending.delete(id);
    }
  }

  request(method: string, params: Record<string, unknown> = {}, timeoutMs = 120000): Promise<unknown> {
    const ws = this.ws;
    if (!ws || ws.readyState !== WebSocket.OPEN) return Promise.reject(new BridgeError(NOT_RUNNING_MESSAGE));
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new BridgeError(`Godot did not answer '${method}' within ${Math.round(timeoutMs / 1000)} s.`));
      }, timeoutMs);
      this.pending.set(id, { resolve, reject, timer });
      ws.send(JSON.stringify({ jsonrpc: "2.0", id, method, params }));
    });
  }

  async listTools(): Promise<BridgeTool[]> {
    await this.ensureConnected();
    const r = (await this.request("list_tools")) as { tools: BridgeTool[] };
    return r.tools;
  }

  async callTool(name: string, args: Record<string, unknown>): Promise<ToolResult> {
    await this.ensureConnected();
    // Approval prompts in the editor can take a while, so allow up to 10 minutes.
    return (await this.request("call_tool", { name, arguments: args }, 600000)) as ToolResult;
  }

  close(): void {
    this.ws?.close();
    this.ws = null;
    this.authed = false;
  }
}
