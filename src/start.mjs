// Entry point for plugin installs: a plugin folder comes from git without its npm packages, and not every client
// installs them. The first start does it (about 10 seconds), from the versions locked in package-lock.json.
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), "..");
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
  try {
    if (missing().length) {
      process.stderr.write("[pob-verdict] first start: installing the npm packages\n");
      const args = ["ci", "--omit=dev", "--no-audit", "--no-fund", "--ignore-scripts"];
      const cli = path.join(path.dirname(process.execPath), "node_modules", "npm", "bin", "npm-cli.js");
      // stdout belongs to MCP: npm writes to stderr only
      const opts = { cwd: root, stdio: ["ignore", 2, 2], windowsHide: true };
      const r = fs.existsSync(cli) ? spawnSync(process.execPath, [cli, ...args], opts) : spawnSync("npm " + args.join(" "), { ...opts, shell: true });
      if (r.status !== 0) throw new Error(`The npm packages could not be installed. Run "npm install" in ${root}, then try again.`);
    }
  } finally { if (mine) try { fs.rmdirSync(lock); } catch {} }
}
await import("./server.mjs");
