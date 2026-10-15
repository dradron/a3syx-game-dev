#!/usr/bin/env node
// Packages the plugin as an installable zip for Godot's AssetLib "Import..." button.
//   node scripts/package-addon.mjs        -> build/godot-pilot-v<version>.zip
// The zip contains only addons/godot_pilot (plus LICENSE inside it), the same layout an
// Asset Library download has, so Godot's installer puts it straight into the project.

import fs from "node:fs";
import path from "node:path";
import zlib from "node:zlib";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const addon = path.join(root, "addons", "godot_pilot");
const cfg = fs.readFileSync(path.join(addon, "plugin.cfg"), "utf8");
const version = (cfg.match(/version="([^"]+)"/) || [, "dev"])[1];
const outDir = path.join(root, "build");
const out = path.join(outDir, `godot-pilot-v${version}.zip`);

// Collect files: everything in the addon folder except editor/OS junk.
const SKIP = /(^|\/)(\.DS_Store|Thumbs\.db|\.godot)(\/|$)|\.uid$|\.import$|\.tmp$/;
function walk(dir, rel = "") {
  const files = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name))) {
    const r = rel ? `${rel}/${entry.name}` : entry.name;
    if (SKIP.test(r)) continue;
    if (entry.isDirectory()) files.push(...walk(path.join(dir, entry.name), r));
    else files.push({ abs: path.join(dir, entry.name), rel: r });
  }
  return files;
}
const entries = walk(addon).map((f) => ({ name: `addons/godot_pilot/${f.rel}`, data: fs.readFileSync(f.abs) }));
entries.push({ name: "addons/godot_pilot/LICENSE", data: fs.readFileSync(path.join(root, "LICENSE")) });

// Minimal zip writer (deflate, no external dependencies).
const CRC_TABLE = new Uint32Array(256).map((_, n) => {
  let c = n;
  for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
  return c >>> 0;
});
const crc32 = (buf) => {
  let c = 0xffffffff;
  for (const b of buf) c = CRC_TABLE[(c ^ b) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
};
const now = new Date();
const dosTime = (now.getHours() << 11) | (now.getMinutes() << 5) | Math.floor(now.getSeconds() / 2);
const dosDate = ((now.getFullYear() - 1980) << 9) | ((now.getMonth() + 1) << 5) | now.getDate();

const chunks = [];
const central = [];
let offset = 0;
for (const e of entries) {
  const name = Buffer.from(e.name, "utf8");
  const deflated = zlib.deflateRawSync(e.data, { level: 9 });
  const useDeflate = deflated.length < e.data.length;
  const body = useDeflate ? deflated : e.data;
  const crc = crc32(e.data);
  const local = Buffer.alloc(30);
  local.writeUInt32LE(0x04034b50, 0);
  local.writeUInt16LE(20, 4);
  local.writeUInt16LE(0x0800, 6); // UTF-8 names
  local.writeUInt16LE(useDeflate ? 8 : 0, 8);
  local.writeUInt16LE(dosTime, 10);
  local.writeUInt16LE(dosDate, 12);
  local.writeUInt32LE(crc, 14);
  local.writeUInt32LE(body.length, 18);
  local.writeUInt32LE(e.data.length, 22);
  local.writeUInt16LE(name.length, 26);
  chunks.push(local, name, body);
  const cen = Buffer.alloc(46);
  cen.writeUInt32LE(0x02014b50, 0);
  cen.writeUInt16LE(20, 4);
  cen.writeUInt16LE(20, 6);
  cen.writeUInt16LE(0x0800, 8);
  cen.writeUInt16LE(useDeflate ? 8 : 0, 10);
  cen.writeUInt16LE(dosTime, 12);
  cen.writeUInt16LE(dosDate, 14);
  cen.writeUInt32LE(crc, 16);
  cen.writeUInt32LE(body.length, 20);
  cen.writeUInt32LE(e.data.length, 24);
  cen.writeUInt16LE(name.length, 28);
  cen.writeUInt32LE(offset, 42);
  central.push(cen, name);
  offset += local.length + name.length + body.length;
}
const centralBuf = Buffer.concat(central);
const end = Buffer.alloc(22);
end.writeUInt32LE(0x06054b50, 0);
end.writeUInt16LE(entries.length, 8);
end.writeUInt16LE(entries.length, 10);
end.writeUInt32LE(centralBuf.length, 12);
end.writeUInt32LE(offset, 16);

fs.mkdirSync(outDir, { recursive: true });
fs.writeFileSync(out, Buffer.concat([...chunks, centralBuf, end]));
console.log(`${out}\n${entries.length} files, ${(fs.statSync(out).size / 1024).toFixed(0)} KB`);
console.log("Install: Godot > AssetLib tab > Import... > pick this zip > Install, then enable GodotPilot in Project Settings > Plugins.");
