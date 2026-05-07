#!/usr/bin/env node
// Usage: upload-marketing.mjs <slot> <file> [--version <ver>]
//
// Uploads a marketing screenshot to fl-file via @ali/toolbox.
// Writes dist/marketing/upload-result.json with { [slot]: { url, sha256, ... } }.
// Idempotent: if upload-result.json already has the same sha256 for the slot, skips upload.

import { readFileSync, writeFileSync, existsSync, statSync, mkdirSync } from "node:fs";
import { resolve, basename } from "node:path";
import { execSync } from "node:child_process";
import { createHash } from "node:crypto";

const SLOTS = new Set(["hero", "atlas", "context", "quota", "remote"]);

const args = process.argv.slice(2);
const slot = args.shift();
const file = args.shift();
if (!slot || !file) {
  console.error("usage: upload-marketing.mjs <slot> <file> [--version <ver>]");
  process.exit(1);
}
if (!SLOTS.has(slot)) {
  console.error(`invalid slot: ${slot}. Must be one of ${[...SLOTS].join(", ")}`);
  process.exit(1);
}
let version = null;
const vIdx = args.indexOf("--version");
if (vIdx >= 0) version = args[vIdx + 1];

const repoRoot = execSync("git rev-parse --show-toplevel").toString().trim();
process.chdir(repoRoot);

if (!existsSync(file)) {
  console.error(`[upload-marketing] ${file} missing`);
  process.exit(1);
}

const buf = readFileSync(file);
const sha256 = createHash("sha256").update(buf).digest("hex");
const shortSha = sha256.slice(0, 12);

let width, height;
try {
  // image-size 2.x uses named export `imageSize`, not default. Check at install time.
  const mod = await import(resolve("scripts/release/node_modules/image-size/dist/index.js"));
  const sizeOf = mod.imageSize ?? mod.default;
  if (sizeOf) {
    const dim = sizeOf(buf);
    width = dim.width; height = dim.height;
  }
} catch (e) {
  console.warn("[upload-marketing] image-size unavailable, dimensions omitted");
}

const credsPath = ".release/credentials.json";
if (!existsSync(credsPath)) {
  console.error(`[upload-marketing] ${credsPath} missing`);
  process.exit(1);
}
const creds = JSON.parse(readFileSync(credsPath, "utf8"));

const Toolbox = (await import(resolve("scripts/release/node_modules/@ali/toolbox/lib/index.js"))).default;
const client = new Toolbox(creds.toolbox);

const remotePath = `marketing/${slot}/${shortSha}.png`;
const resultDir = "dist/marketing";
const resultPath = resolve(resultDir, "upload-result.json");
mkdirSync(resultDir, { recursive: true });
let results = existsSync(resultPath) ? JSON.parse(readFileSync(resultPath, "utf8")) : {};

if (results[slot]?.sha256 === sha256) {
  console.log(`[upload-marketing] ${slot} unchanged (sha256 match), skipping upload`);
} else {
  console.log(`[upload-marketing] uploading ${slot} (${(statSync(file).size/1e6).toFixed(2)} MB) → ${remotePath}`);
  const r = await client.file.upload(remotePath, buf, { keepPath: true, forceCover: false });
  const url = typeof r === "string" ? r : r?.url;
  if (!url) throw new Error(`upload returned unexpected: ${JSON.stringify(r)}`);
  results[slot] = {
    slot, file: basename(file), remotePath, url, sha256, size: buf.length, width, height,
    versionAtCapture: version, uploadedAt: new Date().toISOString()
  };
}

writeFileSync(resultPath + ".tmp", JSON.stringify(results, null, 2));
execSync(`mv "${resultPath}.tmp" "${resultPath}"`);
console.log(`[upload-marketing] wrote ${resultPath} for slot=${slot}`);
console.log(`[upload-marketing] url: ${results[slot].url}`);
