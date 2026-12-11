#!/usr/bin/env node
// Canary: runs the whole test suite against the newest Path of Building (PoE2) release, or any ref, so a PoB
// update that breaks this server is caught the day it ships. Tested versions are recorded in pob-compat.json.
//   node scripts/pob-canary.mjs              newest release, skipped if already tested
//   node scripts/pob-canary.mjs --ref dev    PoB's development branch (early warning before a release)
//   node scripts/pob-canary.mjs --dir <checkout> --ref v0.24.0   reuse an existing checkout
import { execFileSync, spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), "..");
const REPO = "PathOfBuildingCommunity/PathOfBuilding-PoE2";
const compatFile = path.join(root, "pob-compat.json");
const argv = process.argv.slice(2);
const opt = (name) => { const i = argv.indexOf(name); return i >= 0 ? argv[i + 1] : undefined; };
const force = argv.includes("--force");

async function latestRelease() {
  const headers = { Accept: "application/vnd.github+json", "User-Agent": "pob-verdict-canary" };
  if (process.env.GITHUB_TOKEN) headers.Authorization = `Bearer ${process.env.GITHUB_TOKEN}`;
  const res = await fetch(`https://api.github.com/repos/${REPO}/releases/latest`, { headers });
  if (!res.ok) throw new Error(`GitHub API: HTTP ${res.status}`);
  return (await res.json()).tag_name;
}

const compat = fs.existsSync(compatFile) ? JSON.parse(fs.readFileSync(compatFile, "utf8")) : { tested: {} };
const ref = opt("--ref") || await latestRelease();
const isRelease = /^v\d/.test(ref);
if (isRelease && compat.tested[ref]?.ok && !force && !opt("--dir")) {
  console.log(`PoB ${ref} already passed on ${compat.tested[ref].date}. Nothing to do (use --force to rerun).`);
  process.exit(0);
}

let dir = opt("--dir");
if (!dir) {
  dir = path.join(root, ".canary", `PathOfBuilding-PoE2-${ref.replace(/[^\w.-]/g, "_")}`);
  if (!fs.existsSync(path.join(dir, "src", "HeadlessWrapper.lua"))) {
    fs.rmSync(dir, { recursive: true, force: true });
    console.log(`Fetching PoB ${ref} (src + runtime only)…`);
    execFileSync("git", ["clone", "--quiet", "--depth", "1", "--branch", ref, "--filter=blob:none", "--sparse", `https://github.com/${REPO}.git`, dir], { stdio: "inherit" });
    execFileSync("git", ["-C", dir, "sparse-checkout", "set", "src", "runtime"], { stdio: "inherit" });
  } else if (!isRelease) {
    // A shallow pull fails once the branch moves ("unrelated histories"): the cache takes the branch tip as it is
    execFileSync("git", ["-C", dir, "fetch", "--quiet", "--depth", "1", "origin", ref], { stdio: "inherit" });
    execFileSync("git", ["-C", dir, "reset", "--quiet", "--hard", "FETCH_HEAD"], { stdio: "inherit" });
  }
}

console.log(`Running the test suite against PoB ${ref} in ${dir}`);
const run = spawnSync(process.execPath, ["--test", "--test-concurrency=1"], {
  cwd: root, stdio: "inherit", env: { ...process.env, POB_MCP_POB_DIR: path.resolve(dir), POB_MCP_OFFLINE: "1" },
});
const ok = run.status === 0;
if (isRelease) {
  compat.tested[ref] = { ok, date: new Date().toISOString().slice(0, 10) };
  fs.writeFileSync(compatFile, JSON.stringify(compat, null, 2) + "\n");
}
console.log(ok ? `PASS: this server works with PoB ${ref}.` : `FAIL: PoB ${ref} breaks this server. See the failing tests above.`);
process.exit(ok ? 0 : 1);
