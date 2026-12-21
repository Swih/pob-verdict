#!/usr/bin/env node
// MCP server (stdio) for Path of Building PoE2. Local only: it drives the player's own PoB install,
// never asks for a POESESSID cookie and never calls pathofexile.com trade or account endpoints.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import { Engine } from "./engine.mjs";
import { decodeCode, encodeCode, fetchCode, readBuildFile } from "./codes.mjs";
import { DOWNLOAD, buildsDir, candidateAt, locatePob, pobExe, setting } from "./locate.mjs";
import { updatePlayerPob } from "./pob-app.mjs";
import { parseSnapshot } from "./meta.mjs";
import { readBuild, withPobGems, groupEntries, commonAffixes, buildsPageLink } from "./group.mjs";
import { CHANNELS, compareVersions, getChannel, latest, saveSetting, savedSetting, setChannel } from "./pob-source.mjs";
import { Collector, clipboardBuild, readText as clipboardText } from "./clipboard.mjs";
import { parseListings } from "./listings.mjs";
import { exactTree } from "./tree-ilp.mjs";
import { CURRENT_LEAGUE, SITES, withTradeLinks } from "./trade.mjs";

const VERSION = "0.42.0";
const log = (m) => process.stderr.write(`[pob-mcp] ${m}\n`);
const engine = new Engine({ log });
// Loaded up front by clients (tool search keeps only names and these instructions in context): keywords first.
const INSTRUCTIONS = `Path of Exile 2 build analysis and min-maxing with Path of Building (PoB), computed by the player's own Path of Building.
Start with pob_load_build (PoB code, pobb.in link or file) or pob_new_build, then pob_summary, and read all its checks: they say what makes the numbers wrong.
- Understand the build before ranking anything: which skill kills and what sets it off, what the player presses, what each unique is for, what keeps them alive. Ask when it is not clear.
- Every number must come from these tools. Never invent or estimate one. PoE2 is not PoE1: for a rule or a constant, pob_mechanics, not memory.
- Damage depends on the enemy and the config. conditions_off in pob_summary lists the situations the build is made for that PoB leaves off: ask which ones are real, then pass the same config, enemy and objective to every call. A player who fires one shot and waits: objective DamagePerUse.
- 0 in PoB is not useless: it does not count clear, recovery on kill, leech, freezing as a defence or what a new line does. Say so, and never advise dropping what good players keep because PoB gives it nothing.
- Lead with gains that change nothing else: pob_gear_score, then pob_trade_search, which gives a link per slot whose weighted sum is the gain for this build. Copy links exactly. When the player copies the results page, pob_rank_listings clipboard=true says which one to buy.
- Gains do not add up: test the final combination in one pob_what_if scenario before quoting it. pob_explain says why.
- What the best players do: pob_meta clipboard=true gives the page to open and compares the codes the player copies.
- Never fetch the trade site or poe.ninja, never quote a price.
- Only pob_apply and pob_config set change the build: ask first. pob_undo takes a change back.
- When pob_advice or an error says the player's PoB is old or missing, tell them first and offer pob_update.`;
const server = new McpServer({ name: "pob-verdict", version: VERSION }, { instructions: INSTRUCTIONS });

const MAX_TEXT = 60_000; // keep tool results small enough for any context window
// Compact JSON (a third fewer tokens than indented). The same object goes in structuredContent, which clients
// such as Claude Code give the model as exact fields instead of the text.
// Too long: halve the longest list, then cut the longest text, until it fits; the result stays valid JSON
function fit(obj) {
  let text = JSON.stringify(obj);
  if (text.length <= MAX_TEXT || !obj || typeof obj !== "object" || Array.isArray(obj)) return text.length <= MAX_TEXT ? obj : { truncated: `Result too long (${text.length} characters).` };
  const out = structuredClone(obj);
  const cut = [];
  for (let i = 0; i < 40 && text.length > MAX_TEXT; i++) {
    let best = null;
    const walk = (o, p) => {
      for (const [k, v] of Object.entries(o)) {
        if (v && typeof v === "object") {
          const n = JSON.stringify(v).length;
          if (Array.isArray(v) && v.length > 1 && (!best || n > best.n)) best = { o, k, n, p: p + k };
          walk(v, p + k + ".");
        } else if (typeof v === "string" && v.length > 2000 && (!best || v.length > best.n)) best = { o, k, n: v.length, p: p + k, str: true };
      }
    };
    walk(out, "");
    if (!best) break;
    const v = best.o[best.k];
    if (best.str) best.o[best.k] = v.slice(0, Math.max(1000, v.length - (text.length - MAX_TEXT) - 200)) + "…";
    else best.o[best.k] = v.slice(0, Math.ceil(v.length / 2));
    if (!cut.includes(best.p)) cut.push(best.p);
    out.truncated = `Too long for one result: cut ${cut.join(", ")}. Ask for less (limit, a query or a filter).`;
    text = JSON.stringify(out);
  }
  return text.length <= MAX_TEXT ? out : { truncated: `Result too long (${text.length} characters). Ask for less (limit, a query or a filter).` };
}
function reply(obj) {
  obj = fit(obj);
  const text = JSON.stringify(obj);
  const res = { content: [{ type: "text", text }] };
  if (obj && typeof obj === "object" && !Array.isArray(obj)) res.structuredContent = obj;
  return res;
}
function fail(e) {
  return { isError: true, content: [{ type: "text", text: String(e?.message || e) }] };
}
// A long note or list of checks repeated word for word costs tokens on every call: after the first time, point back to it
const seenNotes = new Set();
const seenChecks = new Map();
function shortenNote(name, obj) {
  if (!obj || typeof obj !== "object" || Array.isArray(obj)) return obj;
  let out = obj;
  if (typeof obj.note === "string" && obj.note.length >= 400) {
    const k = name + "\n" + obj.note;
    if (seenNotes.has(k)) out = { ...out, note: `Same note as the first ${name} result of this session.` };
    else seenNotes.add(k);
  }
  if (Array.isArray(obj.checks) && obj.checks.length > 0) {
    const k = JSON.stringify(obj.checks);
    const first = seenChecks.get(k);
    // pob_summary is where checks are read: it always gives them in full
    if (first && name !== "pob_summary") out = { ...out, checks: [`Same ${obj.checks.length} checks as the earlier ${first} result of this session.`] };
    else if (!first) seenChecks.set(k, name);
  }
  return out;
}
// Sync with Path of Building: a build loaded from a file (or saved there) is read again when the player saves it in
// PoB, before the next tool call. Changes made here and not saved are never overwritten: a warning says so instead.
const sync = { file: null, mtimeMs: 0, name: null, dirty: false };
function watchFile(file, name) {
  try { sync.mtimeMs = fs.statSync(file).mtimeMs; Object.assign(sync, { file, name, dirty: false }); } catch { sync.file = null; }
}
const CHANGES = new Set(["pob_apply"]);
async function syncBefore(name) {
  if (!sync.file || name === "pob_load_build" || name === "pob_new_build" || name === "pob_status") return null;
  let st;
  try { st = fs.statSync(sync.file); } catch { return null; }
  if (st.mtimeMs === sync.mtimeMs) return null;
  const when = new Date(st.mtimeMs).toLocaleTimeString();
  if (sync.dirty) {
    sync.mtimeMs = st.mtimeMs; // warned once per save
    return { sync_warning: `${path.basename(sync.file)} was saved in Path of Building at ${when}, but this session has changes not saved there: the results below do not include PoB's version. pob_load_build saved="${sync.name}" takes PoB's version (these changes are lost; pob_undo brings them back), pob_export save_as keeps these.` };
  }
  let xml;
  try { xml = readBuildFile(sync.file); } catch { return null; } // PoB may still be writing it: try again next call
  if (!/<PathOfBuilding2\b/.test(xml)) return null;
  await engine.call("load_xml", { xml, name: sync.name });
  sync.mtimeMs = st.mtimeMs;
  return { synced: `Read ${path.basename(sync.file)} again: it was saved in Path of Building at ${when}. The results below use that version.` };
}
// A misspelled argument dropped in silence would give a confident answer to another question ("no effect"): refuse it
const strict = (shape) => z.strictObject(shape, { error: (e) => e.code === "unrecognized_keys"
  ? `unknown ${e.keys.map((k) => `'${k}'`).join(", ")}, so nothing was computed. It takes: ${Object.keys(shape).join(", ") || "nothing"}` : undefined });
const tool = (name, config, fn) => server.registerTool(name, { ...config, inputSchema: strict(config.inputSchema ?? {}) }, async (args) => {
  try {
    const note = await syncBefore(name);
    const out = await fn(args ?? {});
    if (CHANGES.has(name) || (name === "pob_config" && args?.set)) sync.dirty = true;
    // Each build in the undo history keeps the file it was synced with: pob_undo goes back to that file
    engine.tag = { ...sync };
    const plain = out && typeof out === "object" && !Array.isArray(out);
    return reply(shortenNote(name, plain ? { ...note, ...oldPobOnce(name, out), ...newerServerOnce(out), ...out } : out));
  } catch (e) { return fail(e); }
});
const RO = { readOnlyHint: true, openWorldHint: false };

const itemFields = {
  item_text: z.string().max(10_000).optional().describe("Ctrl+C text"),
  unique: z.string().max(100).optional().describe("Or a unique's name"),
  slot: z.string().optional().describe("Default: its own"),
};
const equipItem = strict(itemFields);
// A list of items; a single item is accepted too (one schema instead of two in the definitions)
const equipList = z.preprocess((v) => (v && typeof v === "object" && !Array.isArray(v) ? [v] : v), z.array(equipItem).max(20));
const gearOption = strict({ ...itemFields, label: z.string().optional() });
const configMap = z.record(z.string(), z.union([z.boolean(), z.number(), z.string()]))
  .describe("PoB config by var (pob_config), e.g. {\"enemyIsBoss\": \"Pinnacle\"}; \"default\" resets one");
// Elsewhere than pob_config set: a short pointer
const configOpt = configMap.optional().describe("As in pob_config");
const gemChange = strict({
  group: z.number().int().min(1).describe("Skill group"),
  replace: z.string().optional().describe("Gem to swap for 'with'"),
  with: z.string().optional(),
  add: z.string().optional(),
  remove: z.string().optional().describe("With add: replaced"),
  gem: z.string().optional().describe("Gem to change"),
  level: z.number().int().min(1).max(40).optional(),
  quality: z.number().int().min(0).max(30).optional(),
  enabled: z.boolean().optional().describe("With gem: that gem; alone: the group"),
  part: z.string().optional(),
  stages: z.number().int().optional(),
});
// Described in full in pob_what_if and pob_apply; elsewhere a pointer, checked the same way (definitions go with every request)
const gemsOpt = z.array(z.record(z.string(), z.unknown())).max(10).pipe(z.array(gemChange).max(10)).optional().describe("Planned gem changes, as in pob_what_if");
const switchAttributes = z.record(z.string(), z.enum(["str", "dex", "int"])).describe("Allocated attribute nodes to switch, free: {\"46554\": \"str\"}");
const enemy = z.enum(["None", "Boss", "Pinnacle", "Uber"]).optional();
const objective = z.string().optional().describe("PoB output to raise (default: DPS)");
const constraintsFull = strict({
  res_cap: z.boolean().optional(),
  chaos_cap: z.boolean().optional(),
  keep_spirit: z.boolean().optional(),
  requirements: z.boolean().optional(),
  min: z.record(z.string(), z.number()).optional().describe("PoB outputs, e.g. {\"Life\": 3000}"),
}).optional().describe("Default: elemental resistances capped, Spirit and requirements met");
const constraints = z.record(z.string(), z.unknown()).pipe(constraintsFull.unwrap()).optional().describe("As in pob_compare_gear");
const weaponSet = z.number().int().min(1).max(3).optional().describe("Weapon set for these passives");
const scenario = strict({
  label: z.string().optional(),
  allocate: z.array(z.number().int()).optional().describe("Node ids to add, with their paths (passive_points: the total cost)"),
  weapon_set: weaponSet,
  deallocate: z.array(z.number().int()).optional().describe("Node ids to remove (dependent nodes go too)"),
  switch_attributes: switchAttributes.optional(),
  equip: equipList.optional().describe("One item or several"),
  unequip: z.array(z.string()).max(20).optional().describe("Slots to empty"),
  tree_plan: z.number().int().min(1).optional().describe("plan_id from pob_optimize_tree"),
  gems: z.array(gemChange).max(10).optional(),
  config: configOpt.describe("This scenario only: its gain includes the config change"),
});

// A build given as a code, a paste link, a file or raw XML.
const buildSource = {
  saved: z.string().max(200).optional().describe("Build in PoB's Builds folder by name, or \"latest\"; reread when saved in PoB"),
  code: z.string().optional().describe("Path of Building export code"),
  url: z.string().optional().describe("https link: pobb.in, maxroll, pob.codes, poe2db, pastebin, rentry"),
  file: z.string().optional().describe("Path to a .xml build or a text file holding a code"),
  xml: z.string().optional().describe("Raw PoB XML"),
  clipboard: z.boolean().optional().describe("The code the player copied"),
};
function playerBuilds() {
  let root;
  try { root = locatePob(savedSetting("pob_folder")).root; } catch {} // no PoB installed: Documents
  return buildsDir(root);
}
// Builds saved in PoB's Builds folder (and its subfolders), most recent first
function savedBuilds() {
  const root = playerBuilds(), out = [];
  const walk = (dir, depth) => {
    let entries = [];
    try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch { return; }
    for (const e of entries) {
      const p = path.join(dir, e.name);
      if (e.isDirectory() && depth < 3) walk(p, depth + 1);
      else if (e.isFile() && /\.xml$/i.test(e.name)) {
        try { out.push({ file: p, name: path.relative(root, p).replace(/\.xml$/i, "").replace(/\\/g, "/"), mtimeMs: fs.statSync(p).mtimeMs }); } catch {}
      }
    }
  };
  walk(root, 0);
  return out.sort((x, y) => y.mtimeMs - x.mtimeMs);
}
function findSaved(name) {
  const all = savedBuilds();
  if (!all.length) throw new Error(`No saved build in ${playerBuilds()} (set POB_MCP_BUILDS_DIR if PoB saves elsewhere)`);
  if (name.toLowerCase() === "latest") return all[0];
  const n = name.toLowerCase().replace(/\\/g, "/").replace(/\.xml$/, "");
  const hit = all.find((b) => b.name.toLowerCase() === n) ?? all.find((b) => path.basename(b.name).toLowerCase() === n);
  if (hit) return hit;
  const some = all.filter((b) => b.name.toLowerCase().includes(n));
  if (some.length === 1) return some[0];
  const list = (some.length ? some : all).slice(0, 12).map((b) => b.name).join("; ");
  throw new Error(`${some.length ? "Several" : "No"} saved builds match '${name}'. ${some.length ? "Matches" : "Most recent"}: ${list}`);
}
async function sourceXml({ saved, code, url, file, xml, clipboard }) {
  const given = [saved, code, url, file, xml, clipboard].filter(Boolean).length;
  if (given !== 1) throw new Error("Give exactly one of: clipboard, saved, code, url, file, xml.");
  if (clipboard) return (await clipboardBuild()).xml;
  if (saved) file = findSaved(saved).file;
  let source = xml;
  if (code) source = decodeCode(code);
  if (url) source = decodeCode(await fetchCode(url));
  if (file) source = readBuildFile(file);
  if (!/<PathOfBuilding2\b/.test(source)) throw new Error("Not a PoE2 Path of Building build.");
  return source;
}

// Which PoB computes the numbers, in words the player can check
function pobSource(info) {
  if (info.channel === "dev") return `PoB's development version of ${info.date} (${info.commit}), kept apart from the player's PoB (${info.installed_version ?? "none installed"})`;
  if (info.channel === "release") return `a copy of PoB ${info.version}: the installed one (${info.installed_version}) needs a newer PoB Verdict`;
  return info.channel === "folder" ? "the folder set in POB_MCP_POB_DIR" : "the player's installed PoB";
}
// What the player has to hear first about their own PoB
function oldPob(info) {
  if (!info || info.channel === "folder") return null;
  if (info.installed_version === null) return `Tell the player first: no Path of Building (PoE2) is installed on this PC, so they cannot open or check a build. They download it from ${DOWNLOAD}.`;
  if (!info.newer_release) return null;
  return `Tell the player first: their Path of Building is ${info.installed_version} and ${info.newer_release} is out. Items, gems and passives added since are missing from it, and so are PoB's corrections: numbers can be off. Offer to update it for them now: once they agree, call pob_update, which opens PoB and has it update itself, with nothing to click.`;
}
// Every number depends on it: said with the first result that comes after it is known, whatever the tool
let toldOld = null;
function oldPobOnce(name, out) {
  const old = oldPob(engine.info);
  if (!old || old === toldOld) return {};
  toldOld = old;
  return out.pob_advice || name === "pob_update" ? {} : { pob_advice: old };
}
// A newer PoB Verdict, when there is one (looked up at most once an hour, never waited for long)
async function newerServer() {
  const found = await latest("server").catch(() => null);
  return found && compareVersions(found.version, VERSION) > 0 ? { pob_verdict_update: `PoB Verdict ${found.version} is out (this is ${VERSION}). Tell the player and offer to update it for them: once they agree, run in PowerShell: irm https://raw.githubusercontent.com/Swih/pob-verdict/main/install.ps1 | iex, then they open a new conversation. When you cannot run commands, they do: https://github.com/Swih/pob-verdict#update` } : {};
}
// Said once too, with the first result after it is known: no tool waits for GitHub
let serverNews = null, newsAt = 0;
function newerServerOnce(out) {
  if (Date.now() - newsAt > 3600_000) { newsAt = Date.now(); newerServer().then((n) => { if (serverNews !== "told") serverNews = n; }); }
  if (!serverNews?.pob_verdict_update) return {};
  const n = serverNews; serverNews = "told";
  return out.pob_verdict_update ? {} : n;
}
async function status() {
  const info = await engine.start();
  const st = await engine.call("status");
  return {
    server: VERSION, pob_version: info.version, ...(info.newer_release ? { pob_newest: info.newer_release } : {}), pob_source: pobSource(info), channel: getChannel(), pob_dir: info.root, layout: info.layout, engine_start_ms: info.startMs,
    headless_files: info.shim, compatibility: info.compat, ...st, ...(info.note ? { pob_note: info.note } : {}), ...(oldPob(info) ? { pob_advice: oldPob(info) } : {}), ...await newerServer(),
    ...(info.compat?.compatible === false ? { warning: info.newer_release ? "This Path of Building is too old for PoB Verdict: results may fail. Update it (pob_update)." : "This Path of Building version changed internals this server relies on: results may fail. Update pob-verdict." } : {}),
  };
}
tool("pob_status", {
  title: "Path of Building status",
  description: "Which Path of Building computes the numbers, if it is up to date, and if a build is loaded.",
  annotations: RO,
}, status);

tool("pob_update", {
  title: "Update Path of Building",
  description: "Has the player's PoB update itself (it opens PoB: ask first). Call again to follow.",
  inputSchema: {
    channel: z.enum(CHANNELS).optional().describe("dev: PoB's development data: skills and items not released yet. installed: back to the player's PoB"),
    folder: z.string().optional().describe("A portable PoB"),
  },
  annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: true },
}, async ({ channel, folder }) => {
  if (folder) {
    const dir = path.resolve(folder);
    if (!candidateAt(dir) || !pobExe(dir)) throw new Error(`No Path of Building (PoE2) in ${dir}: give the folder that holds "Path of Building-PoE2.exe".`);
    saveSetting("pob_folder", dir);
  }
  const before = getChannel();
  if (channel && channel !== before) setChannel(channel);
  let own;
  if (channel !== "dev" && !setting("POB_MCP_POB_DIR")) {
    const { root } = locatePob(savedSetting("pob_folder"));
    own = await updatePlayerPob(root, (await latest("release", { force: true })).version);
  }
  let done;
  try { done = await engine.update(); } catch (e) {
    if (channel && channel !== before) setChannel(before);
    if (!own || own.state === "up_to_date") throw e;
    return { player_pob: own, note: e.message };
  }
  const out = { ...(own ? { player_pob: own } : {}), changed: done.changed, files_downloaded: done.downloaded, ...await status() };
  if (own && own.state !== "up_to_date") delete out.pob_advice; // being done
  if (out.build_loaded) {
    const s = await engine.call("summary");
    Object.assign(out, { main_skill: s.main_skill, ...(s.unknown_gems ? { unknown_gems: s.unknown_gems } : {}), key_stats: s.key_stats });
  }
  return !own || own.state === "up_to_date" ? pobAdvice(out) : out;
});

// What the PoB in use means for this build: said with the build, since every number depends on it
function pobAdvice(out) {
  const info = engine.info, advice = [], old = oldPob(info);
  if (old) advice.push(old);
  if (out.unknown_gems && info && info.channel !== "folder") {
    const gems = out.unknown_gems.join(", ");
    if (info.channel === "dev") advice.push(`Even PoB's development version of ${info.date} has no data for: ${gems}.`);
    else if (!info.newer_release) advice.push(`PoB ${info.version} is the newest release, and PoB's team has not released ${gems} yet. Call pob_update with channel "dev" now for the numbers (the player's PoB is not touched). To see them in their own PoB sooner, the player ticks "Opt-in to weekly beta test builds" in PoB's Options: a new one comes every Tuesday.`);
  }
  if (info?.note) advice.push(info.note);
  return advice.length ? { ...out, pob_advice: advice.join(" ") } : out;
}

tool("pob_load_build", {
  title: "Load a build",
  description: "Loads a PoE2 build (clipboard, PoB code, link, file or XML) in place of the current one. Returns its summary.",
  inputSchema: { ...buildSource, name: z.string().optional().describe("Name for this build in the conversation") },
  annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: true },
}, async (a) => {
  const xml = await sourceXml(a);
  const savedFile = a.saved ? findSaved(a.saved) : null;
  const name = a.name || (savedFile ? savedFile.name : a.url ? a.url : a.file ? path.basename(a.file) : "build");
  let out;
  try { out = await engine.call("load_xml", { xml, name }); } catch (e) {
    if (/passive tree of game version/.test(e.message)) e.message += ` ${oldPob(engine.info) ?? 'pob_update channel "dev" uses PoB\'s development version.'}`;
    throw e;
  }
  out = pobAdvice(out);
  if (savedFile || a.file) watchFile(savedFile ? savedFile.file : path.resolve(a.file), savedFile ? savedFile.name : name);
  else sync.file = null;
  return savedFile || a.file ? { ...out, synced_with: `${savedFile ? savedFile.file : path.resolve(a.file)}: read again whenever it is saved in Path of Building` } : out;
});

tool("pob_new_build", {
  title: "Start a new build",
  description: "Creates an empty build with a class, optional ascendancy and level. Replaces the current build.",
  inputSchema: {
    class: z.string().describe("Witch, Sorceress, Ranger, Huntress, Warrior, Mercenary, Monk, Druid"),
    ascendancy: z.string().optional(),
    level: z.number().int().min(1).max(100).optional(),
    name: z.string().optional(),
  },
  annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
}, async (a) => { const out = await engine.call("new_build", a); sync.file = null; return out; });

tool("pob_summary", {
  title: "Build summary",
  description: "Class, level, main skill, key stats, PoB's warnings, changed config, passive points, the skills in Full DPS, the conditions left off, and what makes these numbers wrong (checks). Start here.",
  annotations: RO,
}, async () => engine.call("summary"));

tool("pob_explain", {
  title: "Why a number is what it is",
  description: "Explains one PoB output like PoB's Calcs tab: its formula and every modifier behind it with its source. For damage, also the related outputs to follow the chain (TotalDPS -> AverageHit -> Speed).",
  inputSchema: {
    stat: z.string().max(60).describe("PoB output, e.g. TotalDPS, AverageHit, Life, FireResist"),
    group: z.number().int().min(1).optional().describe("Skill group (default: the main skill)"),
    active_skill: z.number().int().min(1).optional().describe("Active skill of the group's gem, 1-based"),
    limit: z.number().int().min(1).max(100).optional().describe("Max modifiers (default 40), 'more' first"),
    enemy,
    config: configOpt,
    gems: gemsOpt,
  },
  annotations: RO,
}, async (a) => engine.call("explain", a));

tool("pob_get_skills", {
  title: "Skill groups",
  description: "The build's skill groups and gems, the main skill and which groups count in Full DPS. effective_level: a gem's level after '+N to level' modifiers.",
  annotations: RO,
}, async () => engine.call("skills"));

tool("pob_get_items", {
  title: "Equipped items",
  description: "Equipped items per slot with their text: both weapon sets, and jewels with their socket's node id and whether it is allocated.",
  annotations: RO,
}, async () => engine.call("items"));

tool("pob_search_tree", {
  title: "Search the passive tree",
  description: "Finds passive nodes by name or stat text, or lists the allocated tree (allocated_only): ids, stats and point cost, cheapest first; 'conditions': the config option a stat depends on and whether it is met.",
  inputSchema: {
    query: z.string().describe("Text in node names or stats"),
    type: z.enum(["Normal", "Notable", "Keystone", "Socket"]).optional(),
    include_allocated: z.boolean().optional(),
    allocated_only: z.boolean().optional().describe("Only allocated nodes (query \"\": the whole tree)"),
    limit: z.number().int().min(1).max(300).optional(),
  },
  annotations: RO,
}, async (a) => engine.call("search_tree", a));

tool("pob_what_if", {
  title: "Compare changes without applying them",
  description: "Computes up to 25 scenarios against the current build in PoB and returns the stats that change. A scenario combines passives, a tree plan, items, gems and config: test a full plan as one scenario.",
  inputSchema: {
    scenarios: z.array(scenario).min(1).max(25),
    full_dps: z.boolean().optional().describe("Default: if the build uses Full DPS"),
    level: z.number().int().min(1).max(100).optional().describe("Character level for all (stats, points)"),
    config: configOpt.describe("Config for the base and every scenario"),
    why: z.boolean().optional().describe("Also the modifier totals that moved (why). Slower"),
  },
  annotations: RO,
}, async (a) => engine.call("what_if", a, { timeoutMs: 120_000 }));

tool("pob_apply", {
  title: "Change the build",
  description: "Changes the loaded build: config, gems, items, passives, a new skill group, main skill, level. All or nothing. Returns what changed; pob_undo takes it back, pob_export gives the code.",
  inputSchema: {
    equip: equipList.optional().describe("One item or several"),
    allocate: z.array(z.number().int()).optional(),
    weapon_set: weaponSet,
    attribute: z.enum(["str", "dex", "int"]).optional().describe("For attribute nodes on new paths (default str)"),
    deallocate: z.array(z.number().int()).optional(),
    switch_attributes: switchAttributes.optional(),
    add_skill: z.string().optional().describe("PoB paste format, one gem per line: 'Fireball 20/0  1' (name level/quality  count)"),
    main_skill: z.number().int().min(1).optional().describe("Skill group (pob_get_skills)"),
    main_active_skill: z.number().int().min(1).optional().describe("Which active skill of the main group's gem, 1-based"),
    level: z.number().int().min(1).max(100).optional(),
    gems: z.array(gemChange).max(20).optional(),
    config: configMap.optional().describe("Config to set (pob_config vars)"),
    tree_plan: z.number().int().min(1).optional().describe("plan_id from pob_optimize_tree"),
    convert_tree: z.literal(true).optional().describe("Take an old passive tree to the game's current one"),
  },
  annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
}, async (a) => engine.call("apply", a));

tool("pob_compare_gear", {
  title: "Decide between items under constraints",
  description: "Picks the best of several items, each computed in PoB under the same config and constraints. When the raw winner breaks one, says why and which owned item fixes it.",
  inputSchema: {
    candidates: z.array(gearOption).min(1).max(12).describe("Items to choose between, usually for one slot"),
    owned: z.array(gearOption).max(12).optional().describe("Items the player has, tried in other slots to fix a broken constraint"),
    objective,
    enemy,
    config: configOpt,
    constraints: constraintsFull,
  },
  annotations: RO,
}, async (a) => engine.call("compare_gear", a, { timeoutMs: 180_000 }));

tool("pob_weapon_sets", {
  title: "Weapon set passives",
  description: "PoE2 weapon sets: passives each set uses and the free ones, the build with each set active (skill, Spirit, defences), each set's nodes' worth, and where free points are worth most.",
  inputSchema: {
    objective,
    spend: z.boolean().optional().describe("Plan the free passives (default true)"),
    enemy,
    config: configOpt,
    time_budget_s: z.number().min(5).max(120).optional(),
  },
  annotations: RO,
}, async (a) => engine.call("weapon_sets", a, { timeoutMs: 180_000 }));

tool("pob_jewel_sockets", {
  title: "Best socket for a jewel",
  description: "Computes one jewel in every jewel socket (a radius jewel depends on the nodes around it), with the points an unallocated socket costs.",
  inputSchema: {
    item_text: z.string().optional().describe("The jewel (PoB item text)"),
    socket: z.number().int().optional().describe("Or: the socket node id of an equipped jewel to move"),
    max_path: z.number().int().min(0).max(15).optional().describe("Max points to reach a socket (default 6)"),
    limit: z.number().int().min(1).max(30).optional(),
    objective,
    enemy,
    config: configOpt,
  },
  annotations: RO,
}, async (a) => engine.call("jewel_sockets", a, { timeoutMs: 180_000 }));

tool("pob_worth", {
  title: "What each piece is worth",
  description: "Takes each piece out alone (items, jewels, skill groups, supports, notables, keystones, changed config) and measures what the objective and EHP lose.",
  inputSchema: {
    objective,
    kinds: z.array(z.enum(["items", "skills", "supports", "passives", "config"])).optional().describe("Default: all"),
    limit: z.number().int().min(1).max(60).optional(),
    enemy,
    config: configOpt,
    time_budget_s: z.number().min(5).max(180).optional(),
  },
  annotations: RO,
}, async (a) => engine.call("worth", a, { timeoutMs: 240_000 }));

tool("pob_leveling", {
  title: "Leveling plan",
  description: "Order to take this build's passives in from the class start (connected, best value per point first, level of each point), ascendancy by trial, gems and uniques by level, quest rewards.",
  inputSchema: {
    objective: z.string().optional().describe("Default FullDPS or CombinedDPS, balanced with EHP"),
    balanced: z.boolean().optional().describe("Weigh EHP as much as the objective (default true)"),
    limit: z.number().int().min(10).max(200).optional(),
    enemy,
    config: configOpt,
    time_budget_s: z.number().min(10).max(170).optional(),
  },
  annotations: RO,
}, async (a) => engine.call("leveling", a, { timeoutMs: ((a.time_budget_s ?? 60) + 60) * 1000 }));

tool("pob_mechanics", {
  title: "PoE2 rules and constants",
  description: "PoE2 mechanics from PoB's game data: resistance and block caps, armour, ES recharge, crit, ailments, stun, enemy values, resistance penalty by act, quest rewards, respec gold. Quote these, not PoE1 knowledge.",
  inputSchema: {
    topic: z.enum(["defence", "offence", "ailments", "stun", "enemy", "respec", "progression"]).optional(),
    query: z.string().max(40).optional().describe("Any game constant by name, e.g. freeze, stun"),
  },
  annotations: RO,
}, async (a) => engine.call("mechanics", a));

const collector = new Collector();
// What the player does on poe.ninja, for their build: they open the page and copy codes, nothing is fetched
async function topPlayersSteps(league) {
  const s = await engine.call("summary");
  const slug = league ?? savedSetting("league");
  const className = s.ascendancy && s.ascendancy !== "None" ? s.ascendancy : s.class;
  const skill = s.main_skill?.skill;
  return {
    link: buildsPageLink({ league: slug, className, skill }), league: slug ?? null, class: className, main_skill: skill ?? null,
    player_steps: [
      slug ? "Open the link (builds of this class and main skill)." : `Open the link, pick the league, then the class ${className}${skill ? ` and the main skill ${skill}` : ""}.`,
      "Sort by DPS or by level, and open 3 or 4 characters near the top that play the same way.",
      "On each one, click the button that copies its Path of Building code.",
      "Say when it is done.",
    ],
    ...(slug ? {} : { league_note: "Ask the player their league and pass it as 'league': the link is then filtered. It is remembered." }),
  };
}
async function compareGroup(xmls, rest) {
  const rows = await engine.call("group_players", { xmls }, { timeoutMs: 180_000 });
  const read = xmls.map((x, i) => withPobGems(readBuild(x), rows[i]?.skills));
  const players = rows.map(({ skills, ...r }) => r);
  const g = groupEntries(read);
  const m = await engine.call("meta", { ...rest, entries: g.entries, node_counts: g.node_counts, skill_groups: g.skill_groups, population: g.population, classes: g.classes }, { timeoutMs: 180_000 });
  const mine = readBuild((await engine.call("export")).xml);
  const affixes = commonAffixes(mine, read);
  return { ...m, players, ...(affixes.length ? { gear_affixes_they_share: affixes } : {}),
    players_note: "players: each build with its own config, so compare their DPS with care. tree_in_common_pct: how much of the loaded build's tree they have; a low one plays another variant, not to copy. main_skill_missing: the export lost their damage skill, so their DPS is not shown; their passives, gear and levels still count. gear_affixes_they_share: affixes on at least half of their rares that this build lacks, or has much lower (yours)." };
}

tool("pob_meta", {
  title: "Compare with what the best players do",
  description: "What top players of this class and skill run that this build lacks (supports, notables, uniques, gear affixes), each gain measured in PoB, and what only this build has. Without builds: the poe.ninja link to open. Fetches nothing from it.",
  inputSchema: {
    clipboard: z.boolean().optional().describe("First call: the link, and collects the PoB codes the player copies (tell them). Next call: compares"),
    builds: z.array(z.string().max(200_000)).max(20).optional().describe("Or PoB codes or links the player gave"),
    snapshot: z.string().max(100_000).optional().describe("Or the page's statistics, copied as text"),
    league: z.string().max(60).optional().describe("Ask, never guess"),
    filters: z.string().max(120).optional().describe("Snapshot: set on the page, e.g. 'Gemling Legionnaire, Twister'"),
    population: z.number().int().min(1).optional().describe("Snapshot: characters counted, if not in it"),
    min_pct: z.number().min(0).max(100).optional().describe("Default 30"),
    measure: z.number().int().min(0).max(15).optional().describe("How many to measure (default 6, builds 12)"),
    objective,
    enemy,
    config: configOpt,
  },
  annotations: { ...RO, openWorldHint: true },
}, async (a) => {
  const { snapshot, builds, clipboard, ...rest } = a;
  if ([snapshot, builds, clipboard].filter(Boolean).length > 1) throw new Error("Give either snapshot (statistics copied from poe.ninja), builds (codes or links the player gave) or clipboard");
  if (a.league && !/\s*standard\s*/i.test(a.league)) saveSetting("league", a.league);
  if (snapshot) {
    if (!a.league) throw new Error("league is needed with a snapshot: ask the player which league the page shows");
    const snap = parseSnapshot(snapshot);
    return engine.call("meta", { ...rest, entries: snap.entries, population: a.population ?? snap.population }, { timeoutMs: 180_000 });
  }
  rest.measure ??= 12;
  if (clipboard) {
    const n = collector.found.length;
    if (n >= 2) return compareGroup(collector.take().map((b) => b.xml), rest);
    if (n === 1 && collector.active) return { codes_collected: 1, next: "One code so far: ask the player to copy 2 or 3 more, then call again with clipboard true." };
    const steps = await topPlayersSteps(a.league);
    await collector.start();
    // The player's own code may still be in the clipboard
    const own = readBuild((await engine.call("export")).xml);
    collector.found = collector.found.filter((b) => { const r = readBuild(b.xml); return !(r.level === own.level && r.nodes.join() === own.nodes.join()); });
    return { ...steps, listening: "For 15 minutes PoB Verdict keeps the Path of Building codes the player copies, and ignores any other text. Tell them.", codes_collected: collector.found.length, next: "When the player says it is done, call pob_meta clipboard=true again." };
  }
  if (!builds) return { ...await topPlayersSteps(a.league), next: "Call pob_meta clipboard=true to collect the codes as the player copies them, or pass them as builds." };
  if (builds.length < 2) throw new Error("builds needs at least 2 builds to count what they share; to compare the build with one other build, use pob_compare_builds");
  const xmls = [];
  for (const b of builds) {
    const s = b.trim();
    const xml = decodeCode(/^https?:\/\//i.test(s) ? await fetchCode(s) : s);
    if (!/<PathOfBuilding2\b/.test(xml)) throw new Error(`Not a PoE2 Path of Building build: ${s.slice(0, 60)}`);
    xmls.push(xml);
  }
  const twice = xmls.length - new Set(xmls).size;
  const out = await compareGroup(xmls, rest);
  return twice ? { duplicates: `${twice} of the ${xmls.length} builds given ${twice > 1 ? "are copies" : "is a copy"} of another: the shares count it twice`, ...out } : out;
});

tool("pob_suggest_nodes", {
  title: "Best passive points",
  description: "Ranks reachable passive nodes by gain per point for one stat, each path computed in PoB ('via': the other nodes on it).",
  inputSchema: {
    metric: z.string().optional().describe("PoB output (default CombinedDPS; FullDPS, Life, TotalEHP, Spirit…)"),
    max_cost: z.number().int().min(1).max(10).optional().describe("Max points per node (default 5)"),
    enemy,
    config: configOpt,
    gems: gemsOpt,
    notables_only: z.boolean().optional(),
    include_ascendancy: z.boolean().optional(),
    limit: z.number().int().min(1).max(30).optional(),
  },
  annotations: RO,
}, async (a) => engine.call("suggest_nodes", a, { timeoutMs: 120_000 }));


const gearGoal = {
  objective,
  enemy,
  config: configOpt,
  time_budget_s: z.number().min(1).max(110).optional(),
};

tool("pob_find_items", {
  title: "Search Path of Building's item data",
  description: "Searches PoB's item data: uniques (default) or base types, by text, slot and level. Returns mods with roll ranges.",
  inputSchema: {
    kind: z.enum(["unique", "base"]).optional(),
    query: z.string().optional().describe("Text in the name, base or mods"),
    slot: z.string().optional().describe("Only items for this slot"),
    sub_type: z.string().optional().describe("Bases only, e.g. 'Evasion/Energy Shield' (see sub_types)"),
    max_level: z.number().int().min(1).max(100).optional(),
    limit: z.number().int().min(1).max(100).optional(),
  },
  annotations: RO,
}, async (a) => engine.call("find_items", a));

tool("pob_rank_uniques", {
  title: "Best uniques for a slot",
  description: "Ranks every unique that fits a slot in place of the current item, each computed in PoB under the constraints and config of pob_compare_gear; also the stronger ones that break a constraint, and why.",
  inputSchema: {
    slot: z.string().describe("e.g. 'Body Armour', 'Amulet'"),
    any_weapon_type: z.boolean().optional().describe("Also other weapon types"),
    ...gearGoal,
    constraints,
    max_level: z.number().int().min(1).max(100).optional().describe("Default: the character's level"),
    query: z.string().optional().describe("Only uniques with this text"),
    limit: z.number().int().min(1).max(30).optional(),
  },
  annotations: RO,
}, async (a) => engine.call("rank_uniques", a, { timeoutMs: 120_000 }));

tool("pob_rank_mods", {
  title: "What each affix, anoint or rune is worth",
  description: "What to look for: ranks what each affix that can roll on the base (best tier) adds to the current item or an empty base. kind 'anoints': on the amulet; 'runes': runes and soul cores for a socket; 'notables': those a Megalomaniac or anoint can give, with a trade link.",
  inputSchema: {
    slot: z.string().optional().describe("e.g. 'Ring 1', 'Gloves' (not for notables)"),
    kind: z.enum(["affixes", "anoints", "runes", "notables"]).optional().describe("Default 'affixes'"),
    socket: z.number().int().min(1).max(6).optional().describe("For runes: which socket (default 1)"),
    base: z.string().optional().describe("Default: the slot's item base"),
    on: z.enum(["current", "empty"]).optional().describe("Default 'current' item"),
    item_level: z.number().int().min(1).max(100).optional().describe("Default: the item's (82 on an empty base)"),
    roll: z.number().min(0).max(1).optional().describe("Default 0.5"),
    show_tiers: z.boolean().optional().describe("Every tier per group (id, level, range)"),
    ehp_weight: z.number().min(0).max(5).optional().describe("Notables: what 1% EHP counts against 1% of the objective"),
    league: z.string().max(60).optional(),
    ...gearGoal,
    limit: z.number().int().min(1).max(60).optional(),
  },
  annotations: RO,
}, async (a) => {
  if (a.kind === "notables") return withLinks("rank_notables", a, { timeoutMs: 180_000 });
  if (!a.slot) throw new Error("slot is needed: 'Ring 1', 'Gloves', 'Amulet'…");
  return engine.call(a.kind === "anoints" || a.kind === "runes" ? "rank_augments" : "rank_mods", a, { timeoutMs: 120_000 });
});

tool("pob_orb_value", {
  title: "What an orb does to an item",
  description: "Every modifier an Exalted, Chaos, Regal, Augmentation or Transmutation orb can give the item, with its value in PoB, and how many of the possible results help or hurt the build. No chances (PoB does not know them) and no prices.",
  inputSchema: {
    slot: z.string(),
    orb: z.enum(["exalted", "chaos", "regal", "augment", "transmute"]),
    item: z.string().max(5000).optional().describe("Ctrl+C text; default: the slot's item"),
    only_add: z.enum(["prefix", "suffix"]).optional().describe("An omen that adds only that type"),
    only_remove: z.enum(["prefix", "suffix", "lowest"]).optional().describe("Chaos: an omen's removal rule"),
    min_mod_level: z.number().int().min(1).max(100).optional().describe("Greater/Perfect orbs: their minimum mod level"),
    item_level: z.number().int().min(1).max(100).optional(),
    roll: z.number().min(0).max(1).optional(),
    useful_pct: z.number().min(0).max(100).optional().describe("Gain that counts as useful (default 1%)"),
    constraints,
    ...gearGoal,
    limit: z.number().int().min(1).max(40).optional(),
  },
  annotations: RO,
}, async (a) => engine.call("orb_value", a, { timeoutMs: ((a.time_budget_s ?? 90) + 60) * 1000 }));

// The league the player trades in: asked once, then remembered
function tradeLeague(league) {
  if (league?.trim()) { saveSetting("trade_league", league.trim()); return { league: league.trim() }; }
  const saved = savedSetting("trade_league");
  return saved ? { league: saved } : { league: CURRENT_LEAGUE, league_note: `Links are for ${CURRENT_LEAGUE}. Ask the player which league they play in; pass it once as 'league', it is remembered.` };
}

const tradeSite = z.enum(Object.keys(SITES)).optional().describe("Remembered");
// A bridge call whose trade searches become links for that league and site
async function withLinks(method, { league, site, ...a }, opts) {
  const l = tradeLeague(league), result = await engine.call(method, a, opts);
  if (site) saveSetting("trade_site", site);
  return { ...l, ...withTradeLinks(result, l.league, site ?? savedSetting("trade_site")) };
}

tool("pob_gear_score", {
  title: "Score the equipped rares",
  description: "Rates each equipped rare: affix tiers and rolls against the best (score /100), each affix's worth to this build, the gain of a perfect copy and a trade search link for a better one. Slots ranked by that gain: the surest upgrades.",
  inputSchema: {
    slots: z.array(z.string()).max(12).optional().describe("Default: every gear slot of the main skill's weapon set"),
    league: z.string().max(60).optional().describe("Trade league, remembered"),
    ...gearGoal,
    time_budget_s: z.number().int().min(10).max(300).optional().describe("Default 90"),
  },
  annotations: RO,
}, async (a) => withLinks("gear_score", a, { timeoutMs: 330_000 }));

tool("pob_trade_search", {
  title: "Trade links weighted for this build",
  description: "Trade site link for any slot (Time-Lost jewels too) whose weighted Sum is the item's gain in % for this build, with the sum to beat, a minimum and the ideal item. No slot: all slots ranked, a link each. Offer these links whenever the player wants an upgrade.",
  inputSchema: {
    slot: z.string().optional().describe("'Ring 1', 'Weapon 1', 'Jewel', 'Jewel <node id>'…"),
    jewel: z.enum(["normal", "time_lost"]).optional(),
    radius: z.enum(["small", "medium", "large"]).optional().describe("Time-Lost; default all"),
    base: z.string().optional(),
    unique: z.string().max(60).optional().describe("Copies of this unique, weighted by its rolls"),
    league: z.string().max(60).optional().describe("As on the trade site; remembered"),
    site: tradeSite,
    min_sum: z.number().min(0).max(1000).optional(),
    require: z.array(strict({ line: z.string().max(120), min: z.number().optional() })).max(6).optional().describe("e.g. {line: 'maximum life', min: 100}"),
    ignore: z.array(z.string().min(3).max(80)).max(6).optional().describe("Lines of no use to the player, e.g. 'attack speed'"),
    keep: z.boolean().optional().describe("Require the resistances, attributes, Spirit and movement speed the current item brings (default true)"),
    ehp_weight: z.number().min(0).max(5).optional().describe("What 1% EHP counts against 1% of the objective (default 0)"),
    budget: strict({ max: z.number().positive(), currency: z.enum(["exalted", "divine", "chaos"]) }).optional(),
    in_person: z.boolean().optional().describe("Also listings without instant buyout"),
    item_level: z.number().int().min(1).max(100).optional(),
    limit: z.number().int().min(1).max(30).optional(),
    ...gearGoal,
  },
  annotations: RO,
}, async (a) => withLinks("trade_search", a, { timeoutMs: 330_000 }));

function listingFile(file) {
  const p = path.resolve(file);
  if (fs.statSync(p).size > 4_000_000) throw new Error("File too large.");
  return fs.readFileSync(p, "utf8");
}

tool("pob_rank_listings", {
  title: "Rank a copied trade page",
  description: "Which listing to buy: ranks a trade results page (or several Ctrl+C items) by what each gives this build in PoB, with the player's runes, not the seller's, and what each step up in price buys. The player copies the page (Ctrl+A, Ctrl+C), then clipboard=true: never retype it.",
  inputSchema: {
    clipboard: z.boolean().optional().describe("Read the page the player just copied"),
    file: z.string().optional().describe("Or a text file holding it"),
    text: z.string().max(400_000).optional().describe("Or the text, when short"),
    slot: z.string().optional().describe("Default: the best slot the item fits"),
    ehp_weight: z.number().min(0).max(5).optional().describe("What 1% EHP counts against 1% of the objective (default 0)"),
    constraints,
    ...gearGoal,
    limit: z.number().int().min(1).max(20).optional().describe("Default 8"),
  },
  annotations: RO,
}, async ({ clipboard, file, text, ...a }) => {
  if ([clipboard, file, text].filter(Boolean).length !== 1) throw new Error("Give exactly one of: clipboard, file, text.");
  const source = clipboard ? await clipboardText() : file ? listingFile(file) : text;
  const listings = parseListings(source).slice(0, 200);
  if (!listings.length) throw new Error(`No listing found in ${clipboard ? "the clipboard: ask the player to press Ctrl+A then Ctrl+C on the results page, then call again" : "this text: it must be a trade results page copied whole, or items copied with Ctrl+C"}.`);
  return engine.call("rank_listings", { ...a, listings }, { timeoutMs: 200_000 });
});

tool("pob_craft_item", {
  title: "Make a realistic rare item",
  description: "Makes a rare item from a base and up to 3 prefixes and 3 suffixes PoB's data allows on it (best tier at the item level). Returns item text for pob_compare_gear, pob_what_if or pob_apply.",
  inputSchema: {
    base: z.string().describe("e.g. 'Sapphire Ring' (pob_find_items kind 'base')"),
    mods: z.array(z.string()).min(1).max(6).describe("Affix ids from pob_rank_mods (any tier), or text like 'maximum Life' (best tier)"),
    item_level: z.number().int().min(1).max(100).optional().describe("Default 82"),
    roll: z.number().min(0).max(1).optional().describe("Default 0.5"),
    name: z.string().max(60).optional(),
    league: z.string().max(60).optional(),
  },
  annotations: RO,
}, async (a) => withLinks("craft_item", a));

tool("pob_optimize_tree", {
  title: "Respec the passive tree",
  description: "Respec: frees the passive points worth least for the objective and spends them (plus extra_points) where worth most, computed in PoB. Constraints hold; Life, ES and EHP do not drop by default. Returns the nodes to change and a plan_id for pob_apply.",
  inputSchema: {
    equip: equipList.optional().describe("Items to plan around (worn during the search)"),
    remove_points: z.number().int().min(0).max(40).optional().describe("Points to free and spend again"),
    extra_points: z.number().int().min(0).max(130).optional().describe("New points to spend"),
    ...gearGoal,
    constraints,
    defence_tolerance_pct: z.number().min(0).max(100).optional().describe("% Life, ES and EHP may drop (default 0)"),
    keep: z.array(z.number().int()).optional().describe("Node ids to keep"),
    allocate: z.array(z.number().int()).max(10).optional().describe("Node ids to take with their path, paid by freed points"),
    avoid: z.array(z.number().int()).optional().describe("Node ids never to take"),
    gems: gemsOpt,
    protect: z.string().optional().describe("Output kept high between equal choices (default for a defensive objective: DPS)"),
    protect_tolerance_pct: z.number().min(0).max(100).optional().describe("Max % drop of it (default: tie-break only)"),
    allow_keystone_removal: z.boolean().optional().describe("PoB often values keystones at 0"),
    include_ascendancy: z.boolean().optional(),
    attribute: z.enum(["str", "dex", "int"]).optional().describe("For attribute nodes taken (default: the one most lacking)"),
    max_distance: z.number().int().min(1).max(30).optional().describe("Search radius (default 10)"),
    method: z.enum(["greedy", "exact"]).optional().describe("exact: integer program on PoB's node values, checked in PoB; slower"),
    repair: z.boolean().optional().describe("Exact: fix broken constraints at least cost"),
    time_budget_s: z.number().min(10).max(240).optional(),
  },
  annotations: RO,
}, async (a) => {
  for (const [x, y] of [["allocate", "avoid"], ["keep", "avoid"]]) {
    const both = (a[x] ?? []).filter((id) => (a[y] ?? []).includes(id));
    if (both.length) throw new Error(`Node${both.length > 1 ? "s" : ""} ${both.join(", ")} in both ${x} and ${y}: keep one`);
  }
  // A repair with no points given would search nothing
  if (a.repair && a.remove_points == null && a.extra_points == null && !a.allocate?.length) a = { ...a, remove_points: 10 };
  if (a.method !== "exact" && !a.repair) return withSafePlan(a, await engine.call("optimize_tree", a, { timeoutMs: Math.max(120, (a.time_budget_s ?? 60) + 60) * 1000 }));
  if (a.include_ascendancy) throw new Error("method exact plans the main tree only: drop include_ascendancy, or use method greedy");
  const plan = await exactTree(engine, a, { timeoutMs: 240_000 });
  return a.repair ? plan : withSafePlan(a, plan);
});
// A plan whose gain is mostly gone once the enemy is not Shocked, Ignited… as the config says: search again without
// those states, and give the plan that pays either way next to it
async function withSafePlan({ method, ...a }, plan) {
  const off = plan.without_enemy_conditions;
  if (!(plan.gain_pct > 1) || !(off?.gain_pct < plan.gain_pct / 2)) return plan;
  const states = off.conditions.join(", ");
  const safe = await engine.call("optimize_tree", { ...a, config: { ...a.config, ...Object.fromEntries(off.conditions.map((c) => ["conditionEnemy" + c, false])) }, time_budget_s: Math.max(10, (a.time_budget_s ?? 60) / 2) }, { timeoutMs: 180_000 });
  if (!(safe.gain_pct > Math.max(0, off.gain_pct) + 0.5) || safe.no_new_violations === false) return plan;
  // What it gives under the config as it is
  const test = await engine.call("what_if", { scenarios: [{ tree_plan: safe.plan_id, equip: a.equip, gems: a.gems }], config: a.config, full_dps: plan.objective === "FullDPS" ? true : undefined }, { timeoutMs: 60_000 });
  const asIs = test.results?.[0]?.changes?.[plan.objective]?.pct;
  return {
    advice: `This plan (${plan.plan_id}) is worth ${plan.gain_pct}% only while the enemy is ${states}, and ${off.gain_pct}% otherwise. safe_plan (${safe.plan_id}) gives ${safe.gain_pct}% without that${asIs != null ? ` and ${asIs}% with it` : ""}: propose it first, unless the player is sure they keep the enemy ${states} in every fight.`,
    safe_plan: { plan_id: safe.plan_id, gain_pct_without_enemy_conditions: safe.gain_pct, gain_pct_with_this_config: asIs, net_removed: safe.net_removed, net_added: safe.net_added, remove: safe.remove, add: safe.add, changes_without_enemy_conditions: safe.changes, depends_on_config: safe.depends_on_config },
    ...plan,
  };
}

tool("pob_undo", {
  title: "Undo the last change",
  description: "Puts the build back as before the last pob_apply, pob_config set or build load (up to 30 steps). Returns its summary.",
  inputSchema: {},
  annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
}, async () => {
  const out = await engine.undo();
  // Back to the file the restored build was synced with (none for a code, a link or a new build)
  Object.assign(sync, engine.tag ?? { file: null, mtimeMs: 0, name: null, dirty: false });
  return out;
});

tool("pob_config", {
  title: "Combat configuration",
  description: "Reads or sets PoB's Configuration tab (charges, buffs, enemy…); DPS depends heavily on it. Without 'set': the options relevant to this build. With 'set': changes them and returns the stat changes (pob_what_if tests without changing).",
  inputSchema: {
    query: z.string().optional().describe("e.g. 'charge', 'shock', 'boss'"),
    changed_only: z.boolean().optional().describe("Only options changed from PoB's default, each with what it is worth"),
    include_hidden: z.boolean().optional().describe("Also options PoB hides for this build"),
    limit: z.number().int().min(1).max(200).optional(),
    set: configMap.optional().describe("Options to change"),
  },
  annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
}, async (a) => engine.call("config", a));

tool("pob_suggest_gems", {
  title: "Best support gems",
  description: "Ranks every support that fits a skill group by its gain, each computed in PoB (like PoB's 'sort by DPS'), in a new socket or in place of a support ('replace').",
  inputSchema: {
    group: z.number().int().min(1).optional().describe("Default: the main skill"),
    replace: z.string().optional().describe("Support to replace (omit: add one)"),
    exclude_lineage: z.boolean().optional().describe("Leave out lineage supports"),
    also_groups: z.array(z.number().int().min(1)).optional().describe("Groups that get the same change (twin_groups)"),
    metric: z.string().optional().describe("PoB output (default FullDPS when the group counts in it, else CombinedDPS)"),
    quality: z.number().int().min(0).max(30).optional().describe("Default 0"),
    config: configOpt,
    enemy,
    limit: z.number().int().min(1).max(30).optional(),
    time_budget_s: z.number().min(1).max(110).optional(),
  },
  annotations: RO,
}, async (a) => engine.call("suggest_gems", a, { timeoutMs: 120_000 }));

tool("pob_compare_builds", {
  title: "Compare two builds",
  description: "Compares the loaded build with another (code, link, file or XML): key stats, passives and items that differ (with their worth in the loaded build), skill groups and config. The loaded build stays loaded.",
  inputSchema: { ...buildSource, name: z.string().optional().describe("Name for the other build") },
  annotations: { readOnlyHint: true, openWorldHint: true },
}, async (a) => {
  const xml = await sourceXml(a);
  return engine.call("compare_builds", { xml, name: a.name || (a.url ? a.url : a.file ? path.basename(a.file) : "other build") }, { timeoutMs: 120_000 });
});

tool("pob_export", {
  title: "Export the build",
  description: "Returns the build as a PoB code (PoB: Import/Export > Import from code). Saves it to the PoB Builds folder only when the user asks.",
  inputSchema: {
    save_as: z.string().optional().describe("File name in the PoB Builds folder"),
    overwrite: z.boolean().optional(),
  },
  annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
}, async ({ save_as, overwrite }) => {
  const { xml } = await engine.call("export");
  const code = encodeCode(xml);
  const out = { code };
  // A build with long notes can give a code too long for one result: it goes to a file the player opens
  if (code.length > MAX_TEXT - 2000) {
    const dir = path.join(os.tmpdir(), "pob-verdict");
    fs.mkdirSync(dir, { recursive: true });
    const file = path.join(dir, `build-code-${Date.now()}.txt`);
    fs.writeFileSync(file, code, "utf8");
    delete out.code;
    Object.assign(out, { code_file: file, code_length: code.length, code_note: "The code is too long for one result: it is in code_file (open it and copy it into PoB: Import/Export > Import from code)." });
  }
  if (save_as) {
    const name = save_as.replace(/[<>:"/\\|?*\x00-\x1f]/g, "_").replace(/\.xml$/i, "").slice(0, 100);
    const dir = playerBuilds();
    if (!fs.existsSync(dir)) throw new Error(`PoB Builds folder not found: ${dir} (set POB_MCP_BUILDS_DIR)`);
    const file = path.join(dir, name + ".xml");
    if (fs.existsSync(file) && !overwrite) throw new Error(`${file} already exists; ask the user before overwriting.`);
    fs.writeFileSync(file, xml, "utf8");
    watchFile(file, name);
    out.saved_to = file;
    out.note = "Open it in Path of Building from the build list.";
  }
  if (engine.info?.channel === "dev" || engine.info?.newer_release) out.in_their_pob = oldPob(engine.info) ?? `The player's PoB ${engine.info.installed_version} does not know what PoB's development version added: there, those skills and items are missing and the numbers differ.`;
  return out;
});

server.registerPrompt("audit_build", {
  title: "Audit my build",
  description: "Step-by-step audit of the loaded build: defences, damage, quick wins.",
  argsSchema: { focus: z.string().optional().describe("What matters most to the player (bossing, mapping, budget, hardcore…)") },
}, ({ focus }) => ({
  messages: [{
    role: "user",
    content: {
      type: "text",
      text: `Audit my Path of Exile 2 build with the Path of Building tools.${focus ? ` Priority: ${focus}.` : ""}
1. pob_summary: read the main skill, the warnings and the config. Say if the DPS shown depends on optimistic config.
2. Defences first: resistances vs cap, max hits per element, EHP, spirit left. Point out the single biggest weakness.
3. Config: pob_config changed_only to see what the DPS assumes (charges, buffs, enemy state). Flag anything the player may not have in real fights.
4. Gear first (sure gains): pob_gear_score rates each rare and measures a better copy of it; then pob_rank_mods (what to look for) and pob_rank_uniques for the weakest slots.
   Damage: pob_get_skills, then pob_suggest_gems on the main skill, and pob_suggest_nodes for CombinedDPS and for Life or EnergyShield. A support PoB values little may be kept for comfort (area, speed, mechanics PoB does not count): ask before proposing to drop it.
5. Check every recommendation with pob_what_if before stating a number. Never invent numbers.
6. End with the 3 best changes ranked by impact, each with its measured gain, and ask before applying anything with pob_apply. Offer the trade links of pob_trade_search for the slots worth upgrading.`,
    },
  }],
}));

server.registerPrompt("decide_gear", {
  title: "Which item should I use?",
  description: "Pick between items you found, under your constraints (capped resistances, spirit, minimum life), against a given enemy.",
  argsSchema: {
    items: z.string().describe("The candidate items, pasted as copied in game (Ctrl+C), separated by blank lines"),
    owned: z.string().optional().describe("Items you already own that could compensate (e.g. rings), same format"),
    enemy: z.string().optional().describe("None, Boss, Pinnacle or Uber"),
  },
}, ({ items, owned, enemy }) => ({
  messages: [{
    role: "user",
    content: {
      type: "text",
      text: `Help me choose between these items for my Path of Exile 2 build, using the Path of Building tools.
Candidates:
${items}
${owned ? `\nItems I already own that could compensate:\n${owned}\n` : ""}
1. pob_summary first: check a build is loaded and read the main skill and config.
2. Call pob_compare_gear once with every candidate${owned ? " and the owned items" : ""}${enemy ? `, enemy "${enemy}"` : ""}, keeping my resistances capped.
3. Explain the verdict in plain words: which item wins on raw damage, whether it breaks a constraint and exactly which one, and what the best combination is. Quote only numbers returned by the tools.
4. Ask before applying anything. If I agree, use pob_apply with the chosen items, then pob_export with save_as so I can open the variant in Path of Building and check it myself.`,
    },
  }],
}));

// Tool definitions go with every request: drop what the SDK's JSON Schemas carry that no client needs
// (a $schema per tool, string key types, the default task support) and the bounds the server checks anyway:
// lengths, and number ranges wide enough to say nothing (a range like 0 to 1 stays, it tells what the number is)
function leanSchema(v) {
  if (Array.isArray(v)) return v.map(leanSchema);
  if (!v || typeof v !== "object") return v;
  const out = {};
  const wide = (v.type === "number" || v.type === "integer") && !(v.minimum !== undefined && v.maximum !== undefined && v.maximum - v.minimum < 10);
  for (const [k, x] of Object.entries(v)) {
    if (k === "$schema" || k === "maxLength" || k === "minLength" || ((k === "minimum" || k === "maximum") && wide)) continue;
    if (k === "propertyNames" && x?.type === "string" && Object.keys(x).length === 1) continue;
    out[k] = leanSchema(x);
  }
  return out;
}
const handlers = server.server._requestHandlers;
const listTools = handlers?.get("tools/list");
if (listTools) handlers.set("tools/list", async (req, extra) => {
  const res = await listTools(req, extra);
  return { ...res, tools: res.tools.map(({ execution, ...t }) => ({
    ...t, inputSchema: leanSchema(t.inputSchema),
    ...(execution && execution.taskSupport !== "forbidden" ? { execution } : {}),
  })) };
});

// Not at once: on Windows, Node crashes when it exits while a request is starting
const leave = () => { engine.close(); setTimeout(() => process.exit(0), 300); };
process.on("SIGINT", leave);
process.stdin.on("close", leave);
await server.connect(new StdioServerTransport());
engine.prepare();
newerServerOnce({});
log(`v${VERSION} ready on stdio`);
