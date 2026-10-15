#!/usr/bin/env node
// Puts addons/godot_pilot into examples/demo_project so the demo can be opened in Godot.
//   node scripts/sync-demo.mjs          copy (default)
//   node scripts/sync-demo.mjs --link   link instead (a junction on Windows), for plugin development

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const src = path.join(root, "addons", "godot_pilot");
const dstDir = path.join(root, "examples", "demo_project", "addons");
const dst = path.join(dstDir, "godot_pilot");

fs.mkdirSync(dstDir, { recursive: true });
fs.rmSync(dst, { recursive: true, force: true });
if (process.argv.includes("--link")) {
  fs.symlinkSync(src, dst, process.platform === "win32" ? "junction" : "dir");
  console.log(`linked ${dst} -> ${src}`);
} else {
  fs.cpSync(src, dst, { recursive: true });
  console.log(`copied ${src} -> ${dst}`);
}
console.log("Open examples/demo_project/project.godot in Godot 4.3+.");
