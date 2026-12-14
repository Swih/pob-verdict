// The Node.js the engine's process runs on. Usually the one running this server; but an app can run the server inside
// itself (Claude Desktop does: process.execPath is then the app), and PoB's DLLs are x64. Then: our own copy of
// Node.js (launch.ps1), or one on PATH that fits, or that copy downloaded now.
import { execFile } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const run = (file, args, timeout) => new Promise((resolve) => {
  execFile(file, args, { timeout, windowsHide: true }, (e, out) => resolve(e ? null : String(out).trim()));
});
export const fits = (v) => { const [major, arch] = String(v ?? "").split(" "); return Number(major) >= 20 && arch === "x64"; };
export const home = () => process.env.POB_VERDICT_HOME || path.join(os.homedir(), ".pob-verdict");

export async function engineNode({ log = () => {}, embedded = !!process.versions.electron, arch = process.arch } = {}) {
  if (process.platform !== "win32" || (!embedded && arch === "x64")) return process.execPath;
  const own = path.join(home(), "node", "node.exe");
  if (fs.existsSync(own)) return own;
  for (const dir of (process.env.PATH ?? process.env.Path ?? "").split(";").filter((d) => path.isAbsolute(d))) {
    const exe = path.join(dir, "node.exe");
    if (fs.existsSync(exe) && fits(await run(exe, ["-p", "process.versions.node.split('.')[0] + ' ' + process.arch"], 10_000))) return exe;
  }
  log("No Node.js for the engine on this PC: getting it from nodejs.org");
  const script = path.join(path.dirname(fileURLToPath(import.meta.url)), "launch.ps1");
  await run(path.join(process.env.SystemRoot || "C:\\Windows", "System32", "WindowsPowerShell", "v1.0", "powershell.exe"), ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script, "-GetNode"], 300_000);
  if (fs.existsSync(own)) return own;
  let reason;
  try { reason = fs.readFileSync(path.join(home(), "problem.txt"), "utf8"); } catch {}
  throw new Error(reason ?? "PoB Verdict could not get the Node.js it needs. Tell the player to install it from https://nodejs.org (the LTS button, then Next until the end) and to restart this app.");
}
