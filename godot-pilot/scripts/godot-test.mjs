#!/usr/bin/env node
// Runs Dradron inside a real (headless) Godot editor.
//
//   node scripts/godot-test.mjs [--godot <path>] [--keep] [--no-import] [--mock] [--windowed]
//                              [--e2e driver.mjs] [test.gd ...] [-- extra user args]
//
// 1. Copies the Godot binary into .godot-test-bin/ with a `._sc_` marker so the editor runs in
//    self-contained mode and never touches your real editor settings.
// 2. Builds a throwaway project: examples/demo_project + addons/dradron + tests/godot.
// 3. Imports it and fails if any script reports a parse/compile error.
// 4. Runs each given test script inside the editor (via the plugin's --dradron-test hook).
//
// The Godot binary comes from --godot, $GODOT_BIN, or `godot` on PATH.

import { spawnSync, spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const args = process.argv.slice(2);
let godot = process.env.GODOT_BIN || "godot";
let keep = false;
let doImport = true;
let useMock = false;
let windowed = false;
// Windowed runs (screenshots) use a normal-sized window; the plugin's test hook then parks it
// almost entirely past the screen corner, where it keeps drawing (a minimized window does not).
const WINDOWED_ARGS = ["--windowed", "--resolution", "1600x900"];
const e2eScripts = [];
const tests = [];
const extra = [];
for (let i = 0; i < args.length; i++) {
  if (args[i] === "--godot") godot = args[++i];
  else if (args[i] === "--keep") keep = true;
  else if (args[i] === "--no-import") doImport = false;
  else if (args[i] === "--mock") useMock = true;
  else if (args[i] === "--windowed") windowed = true;
  else if (args[i] === "--e2e") e2eScripts.push(args[++i]);
  else if (args[i] === "--") extra.push(...args.splice(i + 1));
  else tests.push(args[i]);
}

function selfContainedGodot(src) {
  if (!fs.existsSync(src)) return src; // assume it is on PATH
  const dir = path.join(root, ".godot-test-bin");
  fs.mkdirSync(dir, { recursive: true });
  const dst = path.join(dir, path.basename(src));
  const stale = !fs.existsSync(dst) || fs.statSync(dst).size !== fs.statSync(src).size;
  if (stale) fs.copyFileSync(src, dst);
  fs.writeFileSync(path.join(dir, "._sc_"), "");
  // Fresh editor settings for every run so tests cannot influence each other.
  fs.rmSync(path.join(dir, "editor_data"), { recursive: true, force: true });
  return dst;
}

const exe = selfContainedGodot(godot);
const project = fs.mkdtempSync(path.join(os.tmpdir(), "dradron-test-"));
fs.cpSync(path.join(root, "examples", "demo_project"), project, { recursive: true });
fs.rmSync(path.join(project, "addons"), { recursive: true, force: true });
fs.rmSync(path.join(project, ".godot"), { recursive: true, force: true });
fs.cpSync(path.join(root, "addons", "dradron"), path.join(project, "addons", "dradron"), { recursive: true });
if (fs.existsSync(path.join(root, "tests", "godot"))) {
  fs.cpSync(path.join(root, "tests", "godot"), path.join(project, "tests"), { recursive: true });
}
console.log(`project: ${project}\ngodot:   ${exe}`);

const ERROR_RE = /SCRIPT ERROR|Parse Error|Failed to load script|Compile Error|Cannot instantiate/;

function run(cliArgs, timeoutMs) {
  return new Promise((resolve) => {
    const child = spawn(exe, cliArgs, { cwd: project });
    let out = "";
    const onData = (d) => {
      const s = d.toString();
      out += s;
      process.stdout.write(s);
    };
    child.stdout.on("data", onData);
    child.stderr.on("data", onData);
    const timer = setTimeout(() => {
      out += "\n[godot-test] TIMEOUT\n";
      child.kill();
    }, timeoutMs);
    child.on("close", (code) => {
      clearTimeout(timer);
      resolve({ code, out });
    });
  });
}

let failed = false;
if (doImport) {
  console.log("\n== import");
  const r = await run(["--headless", "--editor", "--import", "--path", project], 240000);
  if (ERROR_RE.test(r.out)) {
    console.error("\n[godot-test] import reported script errors");
    failed = true;
  } else if (r.code !== 0) {
    console.error(`\n[godot-test] import failed (exit ${r.code})`);
    failed = true;
  }
}

let mock = null;
if (useMock) {
  const { startMockServer } = await import(new URL("../tests/mock-llm-server.mjs", import.meta.url));
  mock = await startMockServer();
  extra.push(`--mock-port=${mock.port}`);
  console.log(`mock LLM server on port ${mock.port}`);
}

for (const t of tests) {
  console.log(`\n== ${t}`);
  const res = t.startsWith("res://") ? t : `res://tests/${path.basename(t)}`;
  const r = await run([...(windowed ? WINDOWED_ARGS : ["--headless"]), "--editor", "--path", project, "--", `--dradron-test=${res}`, ...extra], 300000);
  // A runtime error inside a test coroutine aborts that test function silently; treat it as a failure.
  const testCrash = /SCRIPT ERROR[^\n]*\n\s*at: [^\n]*res:\/\/tests\//.test(r.out);
  if (testCrash) console.log("[godot-test] a test function crashed (see SCRIPT ERROR above)");
  const passed = r.code === 0 && !testCrash && !/\[godot-test\] TIMEOUT/.test(r.out);
  console.log(`[godot-test] ${t}: ${passed ? "PASS" : `FAIL (exit ${r.code})`}`);
  if (!passed) failed = true;
}

// End-to-end: start the editor as a bridge host, then run a Node script against it.
for (const script of e2eScripts) {
  console.log(`\n== e2e ${script}`);
  const port = 20000 + Math.floor(Math.random() * 20000);
  const token = Math.random().toString(36).slice(2) + Math.random().toString(36).slice(2);
  const child = spawn(exe, ["--headless", "--editor", "--path", project, "--", "--dradron-test=res://tests/bridge_host.gd", `--bridge-port=${port}`, `--bridge-token=${token}`], { cwd: project });
  let log = "";
  const ready = new Promise((resolve) => {
    const onData = (d) => {
      log += d.toString();
      if (process.env.E2E_VERBOSE) process.stdout.write(d);
      if (log.includes("DRADRON_BRIDGE_READY")) resolve(true);
    };
    child.stdout.on("data", onData);
    child.stderr.on("data", onData);
    child.on("close", () => resolve(false));
    setTimeout(() => resolve(false), 180000);
  });
  if (!(await ready)) {
    console.error("[godot-test] editor did not start the bridge\n" + log);
    failed = true;
    child.kill();
    continue;
  }
  // Async spawn so Godot's output pipe keeps draining while the script runs.
  const r = await new Promise((resolve) => {
    const driver = spawn(process.execPath, [path.resolve(script)], {
      stdio: "inherit",
      env: { ...process.env, DRADRON_PORT: String(port), DRADRON_TOKEN: token, DRADRON_PROJECT: project },
    });
    const timer = setTimeout(() => driver.kill(), 600000);
    driver.on("close", (status) => {
      clearTimeout(timer);
      resolve({ status });
    });
  });
  child.kill();
  await new Promise((res) => child.once("close", res));
  const errors = log.split("\n").filter((l) => ERROR_RE.test(l));
  if (errors.length) console.log("[godot-test] editor log errors during e2e:\n" + errors.join("\n"));
  console.log(`[godot-test] e2e ${script}: ${r.status === 0 ? "PASS" : `FAIL (exit ${r.status})`}`);
  if (r.status !== 0) failed = true;
}

if (mock) mock.server.close();
if (!keep) {
  try {
    fs.rmSync(project, { recursive: true, force: true, maxRetries: 10, retryDelay: 300 });
  } catch (e) {
    console.log(`[godot-test] could not remove ${project}: ${e.code}`);
  }
}
else console.log(`kept ${project}`);
process.exit(failed ? 1 : 0);
