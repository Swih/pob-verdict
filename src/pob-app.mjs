// The player's own Path of Building as a program: is it open, and its update. PoB updates itself, with its own
// updater: all it needs is to be opened. "first.run" is the file PoB's installer leaves so that the first start
// fetches and applies the newest version without a click; every PoB release reads it.
// Nothing is downloaded or replaced here, and a PoB that is open is never closed: it may hold unsaved work.
import { createHash } from "node:crypto";
import { execFile, spawn } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { DOWNLOAD, dataRoot, pobExe, readVersion } from "./locate.mjs";
import { compareVersions } from "./pob-source.mjs";

const STARTED_MS = 10 * 60_000;
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
const started = new Map(); // PoB folder -> when an update was started here

// Is the PoB of this folder open? null when Windows does not say
function isOpen(root) {
  const script = "[Console]::OutputEncoding=[Text.Encoding]::UTF8; Get-Process -Name 'Path of Building*' -ErrorAction SilentlyContinue | ForEach-Object { $_.Path }; 'end'";
  return new Promise((resolve) => execFile("powershell.exe", ["-NoProfile", "-NonInteractive", "-Command", script], { windowsHide: true, timeout: 15_000 }, (e, out) => {
    if (e || !/end\s*$/.test(out)) return resolve(null);
    const dir = path.resolve(root).toLowerCase() + path.sep;
    resolve(out.split(/\r?\n/).some((p) => p.toLowerCase().startsWith(dir)));
  }));
}

// Through Explorer, as if the player had double-clicked it: it outlives this server, and a Claude or Codex app from
// the Microsoft Store does not pass on its private view of AppData, where PoB's new files would be lost
function open(exe) { spawn("explorer.exe", [exe], { detached: true, stdio: "ignore" }).on("error", () => {}).unref(); }

// False when the file cannot be written where PoB will look for it
function askUpdateAtStart(root) {
  const file = path.join(root, "first.run");
  try {
    fs.writeFileSync(file, "");
    if (fs.realpathSync.native(file).toLowerCase() === path.join(fs.realpathSync.native(root), "first.run").toLowerCase()) return true;
    fs.unlinkSync(file);
  } catch {}
  return false;
}

// Updates the PoB in this folder to the newest release, waiting a little. { state, tell_player }
export async function updatePlayerPob(root, newest, { waitMs = 40_000, isOpen: opened = isOpen, open: start = open } = {}) {
  const done = () => compareVersions(readVersion(root) ?? "0", newest) >= 0;
  const result = (state, tell_player) => ({ state, version: readVersion(root), newest, ...(tell_player ? { tell_player } : {}) });
  const click = "save the build if needed, then click \"Update Ready\" at the bottom left of Path of Building (\"Check for Update\" first when it is not there yet)";
  const until = async () => { for (const end = Date.now() + waitMs; !done() && Date.now() < end;) await wait(Math.min(1000, waitMs)); return done(); };
  if (done()) return result("up_to_date");
  let byClick = false;
  if (!(Date.now() - (started.get(root) ?? 0) < STARTED_MS)) {
    if (await opened(root) !== false) return result("open", `Path of Building is open: ${click}.`);
    const exe = pobExe(root);
    if (!exe) throw new Error(`No Path of Building program in ${root}: install it again from ${DOWNLOAD}`);
    byClick = !askUpdateAtStart(root);
    start(exe);
    if (byClick) return result("open", `Path of Building is opening and downloads its update: ${click}.`);
    started.set(root, Date.now());
  }
  if (await until()) { started.delete(root); return result("updated", "Path of Building is up to date and opens again by itself."); }
  return result("updating", "Path of Building is downloading its update. Its window can look frozen for a few minutes: leave it open, it restarts by itself. Call pob_update again in a minute to follow it.");
}

// The DLLs PoB's engine needs. Loaded from PoB's folder they would stay locked as long as the engine runs, and PoB's
// updater waits for ever on a locked file: they are loaded from a copy.
const DLLS = ["lua51", "zlib1", "z", "lua-utf8", "lzip", "msvcr100", "msvcp140", "vcruntime140", "vcruntime140_1"].map((n) => n + ".dll");
const sha1 = (b) => createHash("sha1").update(b).digest("hex");
export async function engineDlls(pob) {
  let files;
  for (let i = 0; ; i++) {
    let whole = true;
    try {
      const manifest = fs.readFileSync(path.join(pob.root, "manifest.xml"), "utf8");
      files = DLLS.filter((n) => fs.existsSync(path.join(pob.runtime, n))).map((n) => [n, fs.readFileSync(path.join(pob.runtime, n))]);
      // Not the file PoB's manifest describes: its updater is still writing
      whole = files.every(([n, b]) => { const tag = manifest.match(new RegExp(`<File\\b[^>]*\\bname="${n.replace(".", "\\.")}"[^>]*>`))?.[0]; const sum = /\bsha1="(\w+)"/.exec(tag ?? "")?.[1]; return !sum || sum === sha1(b); });
    } catch (e) { if (i >= 10) throw e; whole = false; }
    if (whole || i >= 10) break;
    await wait(500);
  }
  const dir = path.join(dataRoot(), "dlls", sha1(files.map(([n, b]) => n + sha1(b)).join()).slice(0, 16));
  if (!fs.existsSync(dir)) {
    const tmp = `${dir}.${process.pid}.part`;
    fs.mkdirSync(tmp, { recursive: true });
    for (const [n, b] of files) fs.writeFileSync(path.join(tmp, n), b);
    try { fs.renameSync(tmp, dir); } catch (e) { fs.rmSync(tmp, { recursive: true, force: true }); if (!fs.existsSync(dir)) throw e; }
  }
  return dir;
}
