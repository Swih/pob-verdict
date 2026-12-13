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
const { choosePob, compareVersions, getChannel, setChannel, copiesDir } = await import("../src/pob-source.mjs");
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

test("versions compare by number, not as text", () => {
  assert.ok(compareVersions("0.25.0", "0.9.1") > 0 && compareVersions("0.25", "0.25.0") === 0 && compareVersions("0.25.0", "0.25.1") < 0);
});

test("without any PoB and without network, the error says so", async () => {
  await assert.rejects(choosePob(), /could not download its own copy/);
});

test("the newest release is used when no PoB is installed; dev on request; a copy that fails is left aside", async () => {
  const old = copy("v0.24.0", "0.24.0", 1), rel = copy("v0.25.0", "0.25.0", 2), dev = copy("dev-0123456789", "0.25.0", 3);
  checks({ release: { version: "0.25.0", ref: "v0.25.0", at: Date.now() }, dev: { ref: "0123456789".padEnd(40, "0"), date: "2026-01-02", at: Date.now() } });
  const a = await choosePob();
  assert.equal(a.root, rel); assert.equal(a.channel, "release"); assert.equal(a.installed_version, null);
  setChannel("dev");
  assert.equal(getChannel(), "dev");
  const b = await choosePob();
  assert.equal(b.root, dev); assert.equal(b.commit, "0123456");
  const c = await choosePob({ avoid: new Set([dev]) });
  assert.equal(c.root, rel); assert.match(c.note, /does not work with this version/);
  setChannel("auto");
  assert.equal((await choosePob({ avoid: new Set([rel]) })).root, old);
  // A release not copied yet, offline: the last copy, with a note
  checks({ release: { version: "0.26.0", ref: "v0.26.0", at: Date.now() } });
  const d = await choosePob();
  assert.equal(d.root, rel); assert.match(d.note, /0\.26\.0.*offline/);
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
