// Chooses which Path of Building (PoE2) to run: the one installed on the player's PC. Two cases use a copy of PoB
// instead, taken as it is from PoB's public GitHub repository, every file checked against the hash git gives for it:
// - on request (channel "dev"), PoB's development version, where a new patch's skills and items appear days before
//   PoB releases them. It is left as soon as the player's PoB updates.
// - when a PoB release came out that this version of PoB Verdict cannot drive, the last release it was tested with.
// The player's install is never modified here (pob-app.mjs has PoB update itself).
import { createHash } from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { candidateAt, dataRoot, enabled, locatePob, readVersion, setting } from "./locate.mjs";

const REPO = "PathOfBuildingCommunity/PathOfBuilding-PoE2";
const API = `https://api.github.com/repos/${REPO}`;
const RAW = `https://raw.githubusercontent.com/${REPO}`;
const SELF = "https://raw.githubusercontent.com/Swih/pob-verdict/main/package.json";
export const CHANNELS = ["installed", "dev"];
export const LAST_TESTED = "0.26.0"; // the newest PoB release this version of PoB Verdict was tested with
const OLDEST_TESTED = "0.23.1"; // an installed PoB older than this one that does not start is too old; a newer one has another problem
const CHECK_EVERY_MS = 6 * 3600_000;
const KEEP_UNUSED_MS = 7 * 86400_000;
const PARALLEL = 24;
// What the engine loads. Images, fonts and PoB's export scripts are left out.
const WANTED = /^(src\/(?!Export\/).+\.lua|runtime\/lua\/.+\.lua|runtime\/(lua51|zlib1|z|lua-utf8|lzip|msvcr100|msvcp140|vcruntime140|vcruntime140_1)\.dll|manifest\.xml|LICENSE\.md)$/;

const readJson = (file, fallback) => { try { return JSON.parse(fs.readFileSync(file, "utf8")); } catch { return fallback; } };
function writeJson(file, value) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const tmp = `${file}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(value, null, 1));
  fs.renameSync(tmp, file);
}
const settingsFile = () => path.join(dataRoot(), "settings.json");
const checksFile = () => path.join(dataRoot(), "pob-checks.json");
export const copiesDir = () => path.join(dataRoot(), "pob");

export function getChannel() {
  const c = readJson(settingsFile(), {}).channel ?? setting("POB_MCP_CHANNEL");
  return CHANNELS.includes(c) ? c : "installed";
}
export const savedSetting = (name) => readJson(settingsFile(), {})[name];
export function saveSetting(name, value) { writeJson(settingsFile(), { ...readJson(settingsFile(), {}), [name]: value }); }
export function setChannel(channel) { writeJson(settingsFile(), { ...readJson(settingsFile(), {}), channel, dev_from: undefined }); }

export function compareVersions(a, b) {
  // PoB's weekly beta is "0.25.0-9a094f808"
  const x = String(a).split(".").map((n) => parseInt(n, 10)), y = String(b).split(".").map((n) => parseInt(n, 10));
  for (let i = 0; i < Math.max(x.length, y.length); i++) if ((x[i] || 0) !== (y[i] || 0)) return (x[i] || 0) - (y[i] || 0);
  return 0;
}
const blobSha = (buf) => createHash("sha1").update(`blob ${buf.length}\0`).update(buf).digest("hex");

async function get(url, { json, timeout = 30_000 } = {}) {
  for (let attempt = 0; ; attempt++) {
    try {
      const res = await fetch(url, { headers: { "User-Agent": "pob-verdict", ...(json ? { Accept: "application/vnd.github+json" } : {}) }, signal: AbortSignal.timeout(timeout) });
      if (!res.ok) throw Object.assign(new Error(`${new URL(url).hostname}: HTTP ${res.status}`), { status: res.status });
      return json ? await res.json() : Buffer.from(await res.arrayBuffer());
    } catch (e) {
      // A missing file or a refused request will not change by asking again
      if (attempt >= 3 || (e.status && e.status < 500 && e.status !== 429)) throw e;
      await new Promise((r) => setTimeout(r, 500 * 3 ** attempt));
    }
  }
}

// The newest release (from the manifest PoB's own updater reads) or the tip of dev, looked up at most every 6 hours.
// "server" is PoB Verdict itself.
export async function latest(kind, { force = false } = {}) {
  const known = readJson(checksFile(), {})[kind];
  if (known && !force && Date.now() - known.at < CHECK_EVERY_MS) return known;
  if (enabled("POB_MCP_OFFLINE")) return known ?? null;
  let found;
  try {
    if (kind === "release") {
      const xml = (await get(`${RAW}/master/manifest.xml`, { timeout: 8_000 })).toString("utf8");
      const version = /<Version[^>]*\bnumber="(\d+(?:\.\d+)+)"/.exec(xml)?.[1];
      if (!version) throw new Error("no version in PoB's manifest");
      found = { version, ref: `v${version}` };
    } else if (kind === "server") {
      const { version } = JSON.parse((await get(SELF, { timeout: 8_000 })).toString("utf8"));
      if (!/^\d+(\.\d+)+$/.test(version ?? "")) throw new Error("no version");
      found = { version };
    } else {
      const b = await get(`${API}/branches/dev`, { json: true, timeout: 8_000 });
      if (!/^[0-9a-f]{40}$/.test(b.commit?.sha ?? "")) throw new Error("no commit for PoB's dev branch");
      found = { ref: b.commit.sha, date: String(b.commit.commit?.committer?.date ?? "").slice(0, 10) };
    }
  } catch (e) {
    if (force) throw new Error(`Could not check PoB's newest ${kind === "dev" ? "development version" : "release"}: ${e.message}`);
    return known ?? null;
  }
  found.at = Date.now();
  writeJson(checksFile(), { ...readJson(checksFile(), {}), [kind]: found });
  return found;
}

const copyPath = (kind, ref) => path.join(copiesDir(), kind === "dev" ? `dev-${ref.slice(0, 10)}` : ref);
function openCopy(kind, ref) {
  const pob = candidateAt(copyPath(kind, ref));
  const info = pob && readJson(path.join(pob.root, "copy.json"), null);
  if (!info) return null;
  try { fs.utimesSync(path.join(pob.root, "copy.json"), new Date(), new Date()); } catch {}
  return { ...pob, layout: "copy", channel: kind, commit: kind === "dev" ? ref.slice(0, 7) : undefined, date: info.date };
}
// The copy of this kind made last, for when GitHub cannot be reached
function newestCopy(kind, avoid = new Set()) {
  let names = [];
  try { names = fs.readdirSync(copiesDir()).filter((n) => (kind === "dev" ? /^dev-[0-9a-f]+$/ : /^v\d[\d.]*$/).test(n)); } catch {}
  const all = names.map((n) => readJson(path.join(copiesDir(), n, "copy.json"), null)).filter((c) => c && !avoid.has(copyPath(kind, c.ref))).sort((a, b) => b.made - a.made);
  return all.length ? openCopy(kind, all[0].ref) : null;
}

// Files already on this PC by git hash: earlier copies (hashes recorded), then the install (hashed when its turn comes)
function localFiles(installed) {
  const known = new Map();
  let names = [];
  try { names = fs.readdirSync(copiesDir()); } catch {}
  for (const n of names) {
    const info = readJson(path.join(copiesDir(), n, "copy.json"), null);
    for (const [p, sha] of Object.entries(info?.files ?? {})) known.set(sha, path.join(copiesDir(), n, p));
  }
  return (file, sha) => {
    const tries = [known.get(sha)];
    if (installed) tries.push(installed.layout === "checkout" ? path.join(installed.root, file) : path.join(installed.root, file.replace(/^(src|runtime)\//, "")));
    for (const t of tries) {
      if (!t) continue;
      try {
        const buf = fs.readFileSync(t);
        if (blobSha(buf) === sha) return buf;
        // PoB's updater may have written Windows line ends
        const lf = file.endsWith(".dll") ? null : Buffer.from(buf.toString("latin1").replace(/\r\n/g, "\n"), "latin1");
        if (lf && blobSha(lf) === sha) return lf;
      } catch {}
    }
    return null;
  };
}

// One download at a time on this PC: several conversations can start at once, each with its own server
async function withLock(dir, fn, ready) {
  const lock = dir + ".lock";
  fs.mkdirSync(path.dirname(dir), { recursive: true });
  for (;;) {
    try { fs.mkdirSync(lock); break; } catch (e) {
      if (e.code !== "EEXIST") throw e;
      let age = 0;
      try { age = Date.now() - fs.statSync(lock).mtimeMs; } catch { continue; }
      if (age > 60_000) { try { fs.rmdirSync(lock); } catch {} continue; } // its owner touches it while it works
      await new Promise((r) => setTimeout(r, 500));
      const done = ready();
      if (done) return done;
    }
  }
  const beat = setInterval(() => { try { fs.utimesSync(lock, new Date(), new Date()); } catch {} }, 10_000);
  try { return ready() ?? await fn(); } finally { clearInterval(beat); try { fs.rmdirSync(lock); } catch {} }
}

// Makes the copy of a release tag or a dev commit, complete or not at all
export async function ensureCopy(kind, { ref, date }, { installed = null, log = () => {} } = {}) {
  const dir = copyPath(kind, ref);
  const ready = () => openCopy(kind, ref);
  return ready() ?? withLock(dir, async () => {
    const t0 = Date.now();
    const tree = await get(`${API}/git/trees/${ref}?recursive=1`, { json: true });
    if (tree.truncated) throw new Error("GitHub cut PoB's file list short");
    const files = tree.tree.filter((f) => f.type === "blob" && WANTED.test(f.path) && !f.path.split("/").includes(".."));
    if (!files.some((f) => f.path === "src/HeadlessWrapper.lua") || !files.some((f) => f.path === "runtime/lua51.dll")) throw new Error("PoB's repository no longer has the files the engine needs");
    const local = localFiles(installed);
    const tmp = `${dir}.${process.pid}.part`;
    fs.rmSync(tmp, { recursive: true, force: true });
    let downloaded = 0;
    const todo = files.slice();
    try {
      const done = await Promise.allSettled(Array.from({ length: PARALLEL }, async () => {
        for (let f; (f = todo.pop());) try {
          let buf = local(f.path, f.sha);
          if (!buf) {
            buf = await get(`${RAW}/${ref}/${f.path.split("/").map(encodeURIComponent).join("/")}`);
            if (blobSha(buf) !== f.sha) throw new Error(`${f.path}: the download does not match its hash`);
            downloaded++;
          }
          const to = path.join(tmp, f.path);
          fs.mkdirSync(path.dirname(to), { recursive: true });
          fs.writeFileSync(to, buf);
        } catch (e) { todo.length = 0; throw e; } // the others stop after their current file
      }));
      const failed = done.find((r) => r.status === "rejected");
      if (failed) throw failed.reason;
      fs.writeFileSync(path.join(tmp, "copy.json"), JSON.stringify({ kind, ref, date, made: Date.now(), files: Object.fromEntries(files.map((f) => [f.path, f.sha])) }));
      fs.renameSync(tmp, dir);
    } catch (e) {
      fs.rmSync(tmp, { recursive: true, force: true });
      throw e;
    }
    log(`PoB ${kind === "dev" ? "dev " + ref.slice(0, 7) : ref}: ${files.length} files, ${downloaded} downloaded, in ${Date.now() - t0} ms`);
    dropOldCopies(dir);
    return { ...openCopy(kind, ref), downloaded };
  }, ready);
}

// Copies no server used for a week. One in use cannot be renamed on Windows (its DLL is loaded): it stays whole.
function dropOldCopies(current) {
  let names = [];
  try { names = fs.readdirSync(copiesDir()); } catch {}
  for (const n of names) {
    const dir = path.join(copiesDir(), n);
    if (dir === current || !/^(dev-[0-9a-f]+|v\d[\d.]*)$/.test(n)) continue;
    try {
      if (Date.now() - fs.statSync(path.join(dir, "copy.json")).mtimeMs < KEEP_UNUSED_MS) continue;
      fs.renameSync(dir, dir + ".old");
      fs.rmSync(dir + ".old", { recursive: true, force: true });
    } catch {}
  }
}

// What names a PoB that did not work: an install is tried again once it has updated
export const pobKey = (pob) => pob.layout === "installed" ? `${pob.root}@${pob.version}` : pob.root;

// The copy of this kind and version, made if need be
async function copyOf(kind, found, { installed, avoid, log }) {
  if (avoid.has(copyPath(kind, found.ref))) throw new Error("it does not work with this version of PoB Verdict");
  const have = openCopy(kind, found.ref);
  if (have) return have;
  if (enabled("POB_MCP_OFFLINE")) throw new Error("offline mode");
  return ensureCopy(kind, found, { installed, log });
}

// The PoB to run now. avoid: what the engine could not run (pobKey)
export async function choosePob({ force = false, log = () => {}, avoid = new Set(), channel = getChannel() } = {}) {
  if (setting("POB_MCP_POB_DIR")) return { ...locatePob(), channel: "folder" };
  let installed = null, missing;
  try { installed = { ...locatePob(savedSetting("pob_folder")), channel: "installed" }; } catch (e) { missing = e; }
  const release = await latest("release").catch(() => null);
  if (installed) {
    installed.installed_version = installed.version;
    if (release && compareVersions(installed.version ?? "0", release.version) < 0) installed.newer_release = release.version;
  }
  const withInstall = (pob) => ({ ...pob, installed_version: installed?.version ?? null, newer_release: installed?.newer_release });
  const works = installed && !avoid.has(pobKey(installed));

  if (channel === "dev") {
    const from = savedSetting("dev_from");
    if (installed && from !== undefined && from !== installed.version) {
      log(`The installed PoB went from ${from ?? "none"} to ${installed.version}: PoB Verdict uses it again`);
      setChannel("installed");
    } else {
      if (from === undefined) saveSetting("dev_from", installed?.version ?? null);
      const newest = await latest("dev", { force });
      let problem = "GitHub could not be reached";
      if (newest) try { return withInstall(await copyOf("dev", newest, { installed, avoid, log })); } catch (e) {
        if (force && !avoid.size) throw new Error(`Could not get PoB's development version: ${e.message}`);
        problem = e.message;
      }
      const other = newestCopy("dev", avoid) ?? (works ? installed : null);
      if (other) return { ...withInstall(other), note: `PoB's newest development version is not used: ${problem}.` };
    }
  }

  if (!installed) throw missing;
  if (works) return installed;
  if (installed.newer_release && compareVersions(installed.version ?? "0", OLDEST_TESTED) < 0) throw new Error(`The installed Path of Building ${installed.version} is too old for PoB Verdict (PoB ${installed.newer_release} is out). Tell the player, and once they agree call pob_update: it has PoB update itself.`);
  return withInstall(await copyOf("release", { ref: `v${LAST_TESTED}`, version: LAST_TESTED }, { installed, avoid, log }));
}
