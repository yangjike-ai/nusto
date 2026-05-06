#!/usr/bin/env node
// Usage: upload.mjs <version> [--with-dmg]
//
// Uploads dist/release/<v>/Nusto-<v>-<ts>.{zip,dmg} to fl-file via @ali/toolbox.
// Writes dist/release/<v>/upload-result.json with returned URLs + sha256.
// Idempotent: if upload-result.json already has a URL for an artifact, that
// artifact is skipped.

import { readFileSync, writeFileSync, existsSync, statSync, readdirSync } from "node:fs";
import { resolve, basename, join } from "node:path";
import { execSync } from "node:child_process";

const args = process.argv.slice(2);
const version = args.shift();
if (!version) {
  console.error("usage: upload.mjs <version> [--with-dmg]");
  process.exit(1);
}
const withDmg = args.includes("--with-dmg");

const repoRoot = execSync("git rev-parse --show-toplevel").toString().trim();
process.chdir(repoRoot);

const dir = `dist/release/${version}`;
if (!existsSync(dir)) {
  console.error(`[upload] ${dir} missing — run package.sh first`);
  process.exit(1);
}

// Read credentials
const credsPath = ".release/credentials.json";
if (!existsSync(credsPath)) {
  console.error(`[upload] ${credsPath} missing`);
  process.exit(1);
}
const creds = JSON.parse(readFileSync(credsPath, "utf8"));

// Locate artifacts
const findOne = (suffix) => {
  const matches = readdirSync(dir).filter(
    (n) => n.startsWith(`Nusto-${version}-`) && n.endsWith(suffix) && !n.includes("notarize")
  );
  if (matches.length === 0) return null;
  if (matches.length > 1) {
    throw new Error(`multiple ${suffix} files found in ${dir}: ${matches.join(", ")}`);
  }
  return matches[0];
};

const zipName = findOne(".zip");
if (!zipName) {
  console.error(`[upload] no Nusto-${version}-*.zip found in ${dir} — run package.sh`);
  process.exit(1);
}
const dmgName = withDmg ? findOne(".dmg") : null;
if (withDmg && !dmgName) {
  console.error(`[upload] --with-dmg but no Nusto-${version}-*.dmg in ${dir}`);
  process.exit(1);
}

// Read sha256.txt
const shaFile = join(dir, "sha256.txt");
if (!existsSync(shaFile)) {
  console.error(`[upload] ${shaFile} missing`);
  process.exit(1);
}
const shaMap = {};
for (const line of readFileSync(shaFile, "utf8").split(/\n/)) {
  const m = line.match(/^([0-9a-f]{64})\s+(.+)$/);
  if (m) shaMap[m[2]] = m[1];
}

// Load existing upload-result.json if any
const resultPath = join(dir, "upload-result.json");
let result = existsSync(resultPath)
  ? JSON.parse(readFileSync(resultPath, "utf8"))
  : { version, uploadedAt: null, zip: null, dmg: null };

// Lazy-load toolbox
const Toolbox = (await import(resolve("scripts/release/node_modules/@ali/toolbox/lib/index.js"))).default;
const client = new Toolbox(creds.toolbox);

async function uploadOne(localName, key /* "zip" | "dmg" */) {
  if (result[key] && result[key].url) {
    console.log(`[upload] ${key} already uploaded, skipping (${result[key].url})`);
    return;
  }
  const localPath = join(dir, localName);
  const remotePath = `releases/macos/${localName}`;
  console.log(`[upload] uploading ${localName} (${(statSync(localPath).size / 1e6).toFixed(1)} MB) → fl-file://${remotePath}`);
  const buf = readFileSync(localPath);
  const r = await client.file.upload(remotePath, buf, { keepPath: true, forceCover: false });
  const url = typeof r === "string" ? r : r?.url;
  if (!url || typeof url !== "string") {
    throw new Error(`upload returned unexpected shape: ${JSON.stringify(r)}`);
  }
  result[key] = {
    filename: localName,
    remotePath,
    url,
    sha256: shaMap[localName],
    size: statSync(localPath).size
  };
  console.log(`[upload]   url: ${url}`);
}

try {
  await uploadOne(zipName, "zip");
  if (withDmg && dmgName) await uploadOne(dmgName, "dmg");
} catch (e) {
  console.error("[upload] failed:", e.message || e);
  process.exit(1);
}

result.uploadedAt = new Date().toISOString();
const tmp = `${resultPath}.tmp`;
writeFileSync(tmp, JSON.stringify(result, null, 2));
execSync(`mv "${tmp}" "${resultPath}"`);
console.log(`[upload] wrote ${resultPath}`);
