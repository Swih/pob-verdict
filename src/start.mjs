// Entry point for plugin installs, run by launch.cmd. A plugin folder taken from git comes without its npm packages,
// and not every client installs them: the first start does it (about 10 seconds), from the versions locked in
// package-lock.json. Exit codes for launch.cmd: 79, this Node.js cannot run us; 78, the reason is in problem.txt.
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), "..");
// PoB's engine is x64: so must Node.js be
if (Number(process.versions.node.split(".")[0]) < 20 || process.arch !== "x64") {
  process.stderr.write(`[pob-verdict] Node.js ${process.versions.node} (${process.arch}) is too old or not x64: version 20 or later is needed\n`);
  process.exit(79);
}
function giveUp(reason) {
  process.stderr.write(`[pob-verdict] ${reason}\n`);
  const home = process.env.POB_VERDICT_HOME || path.join(os.homedir(), ".pob-verdict");
  try { fs.mkdirSync(home, { recursive: true }); fs.writeFileSync(path.join(home, "problem.txt"), reason); } catch {}
  process.exit(78);
}
const wanted = Object.keys(JSON.parse(fs.readFileSync(path.join(root, "package.json"), "utf8")).dependencies);
const missing = () => wanted.filter((d) => !fs.existsSync(path.join(root, "node_modules", d, "package.json")) && !fs.existsSync(path.join(root, "..", d, "package.json")) && !fs.existsSync(path.join(root, "..", "..", d, "package.json")));

if (missing().length) {
  const lock = path.join(root, ".install.lock");
  // Two conversations can start at once: the second waits for the first
  let mine = false;
  for (let i = 0; !mine && i < 240; i++) {
    try { fs.mkdirSync(lock); mine = true; } catch (e) {
      if (e.code !== "EEXIST") throw e;
      if (!missing().length) break;
      try { if (Date.now() - fs.statSync(lock).mtimeMs > 180_000) fs.rmdirSync(lock); } catch {}
      await new Promise((r) => setTimeout(r, 500));
    }
  }
  let failed = false;
  try {
    if (missing().length) {
      process.stderr.write("[pob-verdict] first start: installing the npm packages\n");
      const args = ["ci", "--omit=dev", "--no-audit", "--no-fund", "--ignore-scripts"];
      const cli = path.join(path.dirname(process.execPath), "node_modules", "npm", "bin", "npm-cli.js");
      // stdout belongs to MCP: npm writes to stderr only
      const opts = { cwd: root, stdio: ["ignore", 2, 2], windowsHide: true };
      const r = fs.existsSync(cli) ? spawnSync(process.execPath, [cli, ...args], opts) : spawnSync("npm " + args.join(" "), { ...opts, shell: true });
      failed = r.status !== 0 || missing().length > 0;
    }
  } finally { if (mine) try { fs.rmdirSync(lock); } catch {} }
  if (failed) giveUp(`PoB Verdict could not download the packages it needs (npm). What to do: 1. Check the internet connection, then open a new conversation. 2. If it fails again, run the installer, which brings them along: https://github.com/Swih/pob-verdict#install`);
}
try { await import("./server.mjs"); } catch (e) { giveUp(`PoB Verdict could not start: ${String(e?.message ?? e).split("\n")[0]}. What to do: run the installer again, it repairs the install: https://github.com/Swih/pob-verdict#install`); }
