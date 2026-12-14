// Which PoB is run, the codes read from the clipboard, and what a group of builds shares. No PoB and no network needed.
import { test, after } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const data = fs.mkdtempSync(path.join(os.tmpdir(), "pob-verdict-data-"));
const keep = { ...process.env };
for (const k of ["POB_MCP_POB_DIR", "POB_MCP_CHANNEL"]) delete process.env[k];
process.env.POB_MCP_DATA_DIR = path.join(data, "own");
process.env.POB_MCP_OFFLINE = "1";
process.env.APPDATA = path.join(data, "roaming"); // no PoB installed, until a test adds one
process.env.LOCALAPPDATA = path.join(data, "local");
const { choosePob, compareVersions, getChannel, setChannel, copiesDir, pobKey, LAST_TESTED } = await import("../src/pob-source.mjs");
const { windows } = await import("../src/locate.mjs");
const { updatePlayerPob, engineDlls } = await import("../src/pob-app.mjs");
const { Engine } = await import("../src/engine.mjs");
windows.pobFolder = () => null; // not the PoB of the PC that runs the tests
const { Collector, buildIn } = await import("../src/clipboard.mjs");
const { buildsPageLink, commonAffixes, readBuild } = await import("../src/group.mjs");
const { encodeCode } = await import("../src/codes.mjs");
after(() => { Object.assign(process.env, keep); fs.rmSync(data, { recursive: true, force: true }); });

const write = (file, text) => { fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, text); };
const manifest = (v) => `<PoBVersion><Version number="${v}"/></PoBVersion>`;
function copy(name, version, made) {
  const dir = path.join(copiesDir(), name);
  for (const f of ["src/HeadlessWrapper.lua", "src/Launch.lua", "runtime/lua51.dll"]) write(path.join(dir, f), "");
  write(path.join(dir, "manifest.xml"), manifest(version));
  const dev = name.startsWith("dev-");
  write(path.join(dir, "copy.json"), JSON.stringify({ kind: dev ? "dev" : "release", ref: dev ? name.slice(4).padEnd(40, "0") : name, date: "2026-01-02", made, files: {} }));
  return dir;
}
const checks = (o) => write(path.join(process.env.POB_MCP_DATA_DIR, "pob-checks.json"), JSON.stringify(o));

const PLAYERS = path.join(process.env.APPDATA, "Path of Building Community (PoE2)");
function install(version, dir = PLAYERS) {
  for (const f of ["Launch.lua", "lua51.dll", "Path of Building-PoE2.exe"]) write(path.join(dir, f), f);
  write(path.join(dir, "manifest.xml"), manifest(version));
  return dir;
}
const newest = (release, at = Date.now()) => checks({ release: { version: release, ref: "v" + release, at }, dev: { ref: "0123456789".padEnd(40, "0"), date: "2026-01-02", at } });

test("versions compare by number, not as text; a weekly beta counts as its release", () => {
  assert.ok(compareVersions("0.25.0", "0.9.1") > 0 && compareVersions("0.25", "0.25.0") === 0 && compareVersions("0.25.0", "0.25.1") < 0);
  assert.ok(compareVersions("0.25.1-9a094f808", "0.25.0") > 0 && compareVersions("0.25.0-9a094f808", "0.25.0") === 0);
});

test("without a PoB, the player is told to download it, even when a copy is there", async () => {
  copy("v" + LAST_TESTED, LAST_TESTED, 1);
  await assert.rejects(choosePob(), /not installed on this PC.*Tell the player first: download .*github\.com\/PathOfBuildingCommunity\/PathOfBuilding-PoE2\/releases/s);
});

test("the installed PoB is the one that runs, and an old one is named as such", async () => {
  install(LAST_TESTED); newest(LAST_TESTED);
  const a = await choosePob();
  assert.equal(a.root, PLAYERS); assert.equal(a.channel, "installed"); assert.equal(a.newer_release, undefined);
  install("0.19.0");
  const b = await choosePob();
  assert.equal(b.root, PLAYERS); assert.equal(b.newer_release, LAST_TESTED);
  // Too old to run: the player updates it, no copy takes its place
  await assert.rejects(choosePob({ avoid: new Set([pobKey(b)]) }), /too old for PoB Verdict.*pob_update/s);
  // Updated: tried again
  install(LAST_TESTED);
  assert.equal((await choosePob({ avoid: new Set([pobKey(b)]) })).root, PLAYERS);
});

test("a release this PoB Verdict cannot run: the last one it was tested with", async () => {
  install("9.0.0"); newest("9.0.0");
  const a = await choosePob();
  assert.equal(a.root, PLAYERS);
  const b = await choosePob({ avoid: new Set([pobKey(a)]) });
  assert.equal(b.channel, "release"); assert.equal(b.version, LAST_TESTED); assert.equal(b.installed_version, "9.0.0");
});

test("the version the net falls back to was tested", () => {
  const { tested } = JSON.parse(fs.readFileSync(new URL("../pob-compat.json", import.meta.url), "utf8"));
  assert.equal(tested["v" + LAST_TESTED]?.ok, true);
});

test("development version on request, left when the player's PoB updates", async () => {
  install("0.25.0"); newest("0.25.0");
  const dev = copy("dev-0123456789", "0.25.0", 3);
  setChannel("dev");
  const a = await choosePob();
  assert.equal(a.root, dev); assert.equal(a.commit, "0123456"); assert.equal(a.installed_version, "0.25.0");
  const b = await choosePob({ avoid: new Set([dev]) });
  assert.equal(b.root, PLAYERS); assert.match(b.note, /does not work with this version/);
  install("0.25.0-9a094f808"); // PoB's weekly beta
  const c = await choosePob();
  assert.equal(c.root, PLAYERS); assert.equal(getChannel(), "installed");
});

test("the player's PoB updates itself: opened with first.run, never closed, never touched when open", async () => {
  const dir = install("0.19.0"), flag = path.join(dir, "first.run");
  let opened = null;
  const open = (exe) => { opened = exe; };
  // Open already: the player clicks
  const a = await updatePlayerPob(dir, "0.25.0", { isOpen: async () => true, open, waitMs: 0 });
  assert.equal(a.state, "open"); assert.match(a.tell_player, /save the build.*Update Ready/); assert.equal(opened, null); assert.ok(!fs.existsSync(flag));
  // Windows does not say: the same
  assert.equal((await updatePlayerPob(dir, "0.25.0", { isOpen: async () => null, open, waitMs: 0 })).state, "open");
  const b = await updatePlayerPob(dir, "0.25.0", { isOpen: async () => false, open, waitMs: 0 });
  assert.equal(b.state, "updating"); assert.equal(opened, path.join(dir, "Path of Building-PoE2.exe")); assert.ok(fs.existsSync(flag));
  // Followed, not opened twice
  opened = null;
  assert.equal((await updatePlayerPob(dir, "0.25.0", { isOpen: async () => true, open, waitMs: 0 })).state, "updating");
  assert.equal(opened, null);
  fs.rmSync(flag); install("0.25.0");
  assert.equal((await updatePlayerPob(dir, "0.25.0", { open, waitMs: 0 })).state, "up_to_date");
});

test("a release that comes out during a conversation is noticed, without a restart", async () => {
  install("0.25.0"); newest("0.25.0");
  const e = new Engine(), info = await choosePob();
  Object.assign(e, { info, diskVersion: info.version, ready: Promise.resolve(info), lastNewerCheck: 0 });
  const child = e.child = { kill() {}, send: ({ id }) => { const p = e.pending.get(id); clearTimeout(p.timer); e.pending.delete(id); p.resolve({ ok: true, result: {} }); } };
  assert.equal(info.newer_release, undefined);
  newest("0.26.0");
  await e.call("summary");
  for (let i = 0; i < 50 && !info.newer_release; i++) await new Promise((r) => setTimeout(r, 20));
  assert.equal(info.newer_release, "0.26.0"); assert.equal(e.child, child); assert.equal(e.nextPob, undefined);
});

test("the engine's DLLs are loaded from a copy, so that PoB's updater can replace them", async () => {
  const dir = install("0.25.0");
  const dlls = await engineDlls({ root: dir, runtime: dir });
  assert.ok(!dlls.startsWith(dir)); assert.equal(fs.readFileSync(path.join(dlls, "lua51.dll"), "utf8"), "lua51.dll");
  fs.writeFileSync(path.join(dir, "lua51.dll"), "newer");
  assert.notEqual(await engineDlls({ root: dir, runtime: dir }), dlls);
});

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), "..");
const code = fs.readFileSync(path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), "utf8").trim();

test("the clipboard collector keeps PoE2 builds only, once each", async () => {
  assert.equal(buildIn("my password is hunter2"), null);
  assert.equal(buildIn("A".repeat(5000)), null);
  const other = encodeCode(buildIn(code).xml.replace(/level="\d+"/, 'level="3"'));
  let seq = 1, text = "something private";
  const c = new Collector(async () => text, async () => seq);
  await c.start();
  assert.equal(c.found.length, 0); assert.ok(c.active);
  const copied = async (t) => { text = t; seq++; await c.look(); };
  await copied(code); await copied("a chat message"); await copied(code + "\r\n"); await copied(other);
  assert.equal(c.found.length, 2);
  assert.equal(c.take().length, 2);
  assert.ok(!c.active && c.found.length === 0);
});

test("the statistics link is for this class and skill", () => {
  assert.equal(buildsPageLink({}), "https://poe.ninja/poe2/builds");
  assert.equal(buildsPageLink({ league: "Conquerors of Wraeclast", className: "Infiltrator", skill: "Gas Arrow" }),
    "https://poe.ninja/poe2/builds/conquerorsofwraeclast?class=Infiltrator&skills=Gas+Arrow");
});

test("affixes most of the group wears and this build lacks", () => {
  const b = (line) => readBuild(`<PathOfBuilding2><Build level="90"/><Items activeItemSet="1"><Item id="1">
Rarity: RARE
Some Ring
Iron Ring
Implicits: 0
${line}
</Item><ItemSet id="1"><Slot itemId="1" name="Ring 2"/></ItemSet></Items></PathOfBuilding2>`);
  const rows = commonAffixes(b("+20 to maximum Life"), [b("{crafted}+100 to maximum Life"), b("+90 to maximum Life"), b("+30% to Cold Resistance")]);
  assert.deepEqual(rows, [{ slot: "Ring", affix: "+# to maximum Life", builds: 2, their_values: [100, 90], yours: 20 }]);
  assert.equal(commonAffixes(b("+85 to maximum Life"), [b("+100 to maximum Life"), b("+90 to maximum Life")]).length, 0);
});
