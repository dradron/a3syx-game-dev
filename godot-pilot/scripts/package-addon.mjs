#!/usr/bin/env node
// Packages the plugin as installable zips for Godot's AssetLib "Import..." button.
//   node scripts/package-addon.mjs
//     -> build/dradron-v<version>.zip                the plugin (addons/dradron plus LICENSE),
//                                                    the same layout an Asset Library download
//                                                    has, so Godot's installer puts it straight
//                                                    into the project
//     -> build/godotpilot-to-dradron-v<version>.zip  for projects that still have GodotPilot
//                                                    (the plugin's old name): its "Install
//                                                    update..." button accepts this zip, which
//                                                    installs Dradron and moves settings and
//                                                    chats over (scripts/migration)

import fs from "node:fs";
import path from "node:path";
import zlib from "node:zlib";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const addon = path.join(root, "addons", "dradron");
const cfg = fs.readFileSync(path.join(addon, "plugin.cfg"), "utf8");
const version = (cfg.match(/version="([^"]+)"/) || [, "dev"])[1];
const outDir = path.join(root, "build");
const out = path.join(outDir, `dradron-v${version}.zip`);
const migrationOut = path.join(outDir, `godotpilot-to-dradron-v${version}.zip`);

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
const entries = walk(addon).map((f) => ({ name: `addons/dradron/${f.rel}`, data: fs.readFileSync(f.abs) }));
entries.push({ name: "addons/dradron/LICENSE", data: fs.readFileSync(path.join(root, "LICENSE")) });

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

function makeZip(files) {
  const chunks = [];
  const central = [];
  let offset = 0;
  for (const e of files) {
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
  end.writeUInt16LE(files.length, 8);
  end.writeUInt16LE(files.length, 10);
  end.writeUInt32LE(centralBuf.length, 12);
  end.writeUInt32LE(offset, 16);
  return Buffer.concat([...chunks, centralBuf, end]);
}

fs.mkdirSync(outDir, { recursive: true });
const zip = makeZip(entries);
fs.writeFileSync(out, zip);
console.log(`${out}\n${entries.length} files, ${(fs.statSync(out).size / 1024).toFixed(0)} KB`);
console.log("Install: Godot > AssetLib tab > Import... > pick this zip > Install, then enable Dradron in Project Settings > Plugins.");

// Migration package: a small installer in addons/godot_pilot with the Dradron zip inside it.
const mig = path.join(root, "scripts", "migration");
const migEntries = [
  { name: "addons/godot_pilot/plugin.cfg", data: Buffer.from(fs.readFileSync(path.join(mig, "plugin.cfg"), "utf8").replace("{VERSION}", version)) },
  { name: "addons/godot_pilot/plugin.gd", data: fs.readFileSync(path.join(mig, "plugin.gd")) },
  { name: "addons/godot_pilot/dradron.zip", data: zip },
];
fs.writeFileSync(migrationOut, makeZip(migEntries));
console.log(`${migrationOut}\nFor projects that still have GodotPilot: Settings > Updates > Install update... with this zip.`);
