// A copied trade page ranked for the build, notables, one unique's rolls, and what the summary checks first.
// Everything here is made up: no listing, no build of a player.
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";
import { decodeSearch } from "../src/trade.mjs";

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), "..");
const dir = fs.mkdtempSync(path.join(os.tmpdir(), "pob-market-"));
let client;
async function call(name, args = {}) {
  const res = await client.callTool({ name, arguments: args }, undefined, { timeout: 200_000 });
  const text = res.content?.[0]?.text ?? "";
  return res.isError ? { error: text } : JSON.parse(text);
}
const ok = async (name, args) => { const r = await call(name, args); assert.ok(!r.error, `${name}: ${r.error}`); return r; };
const rare = (base, lines, extra = []) => ["Rarity: RARE", "Test Item", base, ...extra, "Implicits: 0", ...lines].join("\n");
before(async () => {
  client = new Client({ name: "pob-market-test", version: "0" });
  await client.connect(new StdioClientTransport({ command: process.execPath, args: [path.join(root, "src", "server.mjs")], cwd: root, stderr: "ignore",
    env: { ...process.env, POB_MCP_BUILDS_DIR: dir, POB_MCP_DATA_DIR: path.join(dir, "data") } }));
});
after(async () => {
  await client?.close();
  for (let i = 0; ; i++) try { return fs.rmSync(dir, { recursive: true, force: true }); } catch (e) { if (i > 40) throw e; await new Promise((r) => setTimeout(r, 250)); }
});

const MACE = rare("Morning Star", ["90% increased Physical Damage", "Adds 10 to 20 Physical Damage"]);
const listing = (name, lines, price, more = "") => `${name}\nMorning Star\nOne Hand Mace\nQuality: +20%\nItem Level: 80\nRequires: Level 65\n${lines.join("\n")}\n${more}${price}\nAcc: Someone#1\n`;
const PAGE = "Showing 4 results\n" +
  // The best one on the site only through its rune, which its buyer does not get
  listing("Runed Star", ["300% increased Physical Damage", "Bonded: 10% increased Attack Speed", "20% increased Physical Damage"], "~b/o 1 divine") +
  listing("Good Star", ["150% increased Physical Damage", "Adds 25 to 40 Physical Damage"], "~b/o 5 divine") +
  listing("Dear Star", ["140% increased Physical Damage", "Adds 25 to 40 Physical Damage"], "~b/o 50 divine") +
  listing("Odd Star", ["150% increased Physical Damage", "Adds 30 to 50 Physical Damage", "Your Maces sing lullabies"], "~b/o 9 divine");

test("a copied page: each listing computed in PoB without the seller's runes, the build untouched", async () => {
  await ok("pob_new_build", { class: "Warrior", level: 90 });
  await ok("pob_apply", { add_skill: "Boneshatter 20/0  1", main_skill: 1, equip: [{ slot: "Weapon 1", item_text: MACE }, { slot: "Ring 1", item_text: rare("Ruby Ring", ["+150 to Strength"]) }] });
  const before = (await ok("pob_summary")).key_stats;
  const r = await ok("pob_rank_listings", { text: PAGE, slot: "Weapon 1" });
  const by = (n) => r.ranking.find((x) => x.n === n);
  assert.deepEqual(r.ranking.map((x) => x.n).slice(0, 2), [4, 2], JSON.stringify(r).slice(0, 800));
  assert.ok(!by(1) || by(1).gain_pct < 0, "the rune sold with it is not counted");
  // The same item equipped for real gives the number of the ranking
  const text = rare("Morning Star", ["150% increased Physical Damage", "Adds 25 to 40 Physical Damage"], ["Quality: 20"]);
  const real = await ok("pob_compare_gear", { candidates: [{ slot: "Weapon 1", item_text: text }] });
  assert.ok(Math.abs(real.results[0].objective_gain_pct - by(2).gain_pct) < 0.2, `${real.results[0].objective_gain_pct} / ${by(2).gain_pct}`);
  assert.ok(JSON.stringify(r.not_counted).includes("Your Maces sing lullabies"), "a line PoB cannot read is said");
  const steps = Object.values(r.price_steps).flat();
  assert.ok(!steps.some((s) => s.n === 3), "a dearer listing that gives less is no step");
  // Two that give nearly the same: the cheap one is named
  const near = await ok("pob_rank_listings", { slot: "Weapon 1", text: listing("Cheap Star", ["150% increased Physical Damage", "Adds 25 to 40 Physical Damage"], "~b/o 5 divine") + listing("Vain Star", ["151% increased Physical Damage", "Adds 25 to 40 Physical Damage"], "~b/o 50 divine") });
  assert.match(near.verdict, /n°2 Vain Star.*n°1 Cheap Star gives .* for 5 divine: nearly as much for less/);
  assert.ok(!JSON.stringify(r).includes("Someone"), "no seller in the answer");
  assert.deepEqual((await ok("pob_summary")).key_stats, before);
  assert.match((await call("pob_rank_listings", { text: "nothing here" })).error, /No listing found/);
});

test("notables one by one, and the search for a Megalomaniac that has them", async () => {
  await ok("pob_load_build", { file: path.join(root, "evals", "fixtures", "fireball-sorceress.txt") });
  const before = (await ok("pob_summary")).key_stats;
  const r = await ok("pob_rank_mods", { kind: "notables", limit: 5, league: "Test League" });
  assert.ok(r.candidates > 100 && r.results.length === 5 && r.results.every((x, i, t) => !i || x.gain_pct <= t[i - 1].gain_pct), JSON.stringify(r).slice(0, 500));
  if (r.trade_search) {
    const q = decodeSearch(r.trade_search);
    assert.equal(q.name, "Megalomaniac"); assert.equal(q.type, "Diamond");
    assert.ok(q.stats[0].filters.length > 1 && q.stats[0].filters.every((f) => /^enchant\.stat_2954116742\|\d+$/.test(f.id) && f.value.weight > 0), JSON.stringify(q.stats[0].filters[0]));
  }
  assert.deepEqual((await ok("pob_summary")).key_stats, before);
});

test("one unique: its lines that vary, weighted, in a search that names it", async () => {
  const r = await ok("pob_trade_search", { unique: "Heart of the Well", league: "Test League" });
  const q = decodeSearch(r.trade_search);
  assert.equal(q.name, "Heart of the Well"); assert.equal(q.type, "Diamond");
  assert.ok(r.lines.length > 0 && q.stats[0].filters.length === r.lines.length && q.stats[0].filters.every((f) => /^explicit\.stat_/.test(f.id)), JSON.stringify(r).slice(0, 500));
  assert.match((await call("pob_trade_search", { unique: "No Such Thing" })).error, /Unknown unique/);
});

test("the summary says first what makes the numbers wrong: no damage, Spirit overdrawn, conditions left off", async () => {
  await ok("pob_new_build", { class: "Warrior", level: 90 });
  // A mace skill with a bow in hand: PoB computes nothing
  await ok("pob_apply", { add_skill: "Boneshatter 20/0  1", main_skill: 1, equip: [{ slot: "Weapon 1", item_text: rare("Crude Bow", ["50% increased Physical Damage"]) }] });
  const zero = await ok("pob_summary");
  assert.match(zero.checks[0] + zero.checks[1] + zero.checks[2], /PoB counts 0 damage for the main skill \(Boneshatter/, zero.checks.join("\n").slice(0, 600));
  await ok("pob_apply", { equip: [{ slot: "Weapon 1", item_text: MACE }, { slot: "Ring 1", item_text: rare("Iron Ring", ["100% increased Damage while on Low Life"]) }] });
  const s = await ok("pob_summary");
  assert.ok(!s.checks.some((c) => /PoB counts 0 damage/.test(c)));
  const low = s.conditions_off?.find((c) => c.option === "conditionLowLife");
  assert.ok(low?.dps_pct > 10, JSON.stringify(s.conditions_off));
  // What it announces is what the config gives
  const w = await ok("pob_what_if", { scenarios: [{ config: { conditionLowLife: true } }] });
  const d = w.results[0].changes.CombinedDPS;
  assert.ok(Math.abs(d.pct - low.dps_pct) < 0.1, `${d.pct} / ${low.dps_pct}`);
  // A slot emptied in a scenario only
  const off = (await ok("pob_what_if", { scenarios: [{ unequip: ["Weapon 1"] }] })).results[0];
  assert.ok(off.changes.CombinedDPS.diff < 0, JSON.stringify(off).slice(0, 300));
  assert.equal((await ok("pob_summary")).key_stats.CombinedDPS, s.key_stats.CombinedDPS);
  // An affix asked in the player's words, and a skill that is no gem
  assert.match((await ok("pob_craft_item", { base: "Morning Star", mods: ["Adds Cold Damage"] })).item_text, /Adds \d+ to \d+ Cold Damage/);
  assert.match((await ok("pob_craft_item", { base: "Iron Ring", mods: ["maximum Life"] })).item_text, /\+\d+ to maximum Life/);
  const malice = await call("pob_apply", { add_skill: "Malice 10/0  1" });
  if (malice.error) assert.match(malice.error, /is no gem: an item grants it/); // PoB before 0.26 lists it among the gems
});

test("quest rewards: a build saved with them in the configuration keeps them once they are on the tree", async () => {
  await ok("pob_new_build", { class: "Warrior", level: 90 });
  const full = (await ok("pob_summary")).key_stats;
  const status = await ok("pob_status");
  const onTree = (await ok("pob_search_tree", { query: "Gembloom Skull" })).nodes?.length || (await ok("pob_search_tree", { query: "Gembloom Skull", include_allocated: true })).nodes?.length;
  if (!onTree) return assert.ok(full.Spirit >= 0, status.pob_version); // before 0.27: PoB's own configuration
  const xml = fs.readFileSync((await ok("pob_export", { save_as: "quests" })).saved ?? path.join(dir, "quests.xml"), "utf8");
  // As PoB 0.26 wrote it: no quest node on the tree, one reward unticked, a choice made
  const strip = (x) => x.replace(/ nodes="([\d,]*)"/g, (_, n) => ` nodes="${n.split(",").filter((id) => !QUEST.includes(id)).join(",")}"`);
  const QUEST = ["7753", "7855", "9654", "14354", "17386", "22820", "30762", "34570", "44745", "46213", "48343", "49123", "49308", "52660", "55625", "57906", "61559", "61963", "64768"];
  const inputs = '<Input name="questAct 1ClearfellBeira" boolean="false"/><Input name="questAct 4Halls Of The DeadNgamahu\'s Test" string="+5% to Fire Resistance"/>';
  const old = strip(xml).replace(/<Input[^>]*questRewardsOnTree[^>]*\/>/, "").replace(/(<ConfigSet [^>]*?)\/>/, `$1>${inputs}</ConfigSet>`).replace(/(<ConfigSet [^>]*[^/]>)(?!<Input name="quest)/, `$1${inputs}`);
  assert.ok(old.includes("ClearfellBeira"), xml.match(/<Config[\s\S]{0,300}/)?.[0]);
  await ok("pob_load_build", { xml: old });
  const s = await ok("pob_summary");
  assert.equal(s.key_stats.Spirit, full.Spirit); assert.equal(s.key_stats.Life, full.Life);
  assert.equal(s.key_stats.ColdResist, full.ColdResist - 10, "the unticked reward stays out");
  assert.equal(s.key_stats.FireResist, full.FireResist + 5, "the choice is made again");
  assert.ok(s.checks.some((c) => /saved before PoB 0\.27/.test(c)), s.checks.join("\n").slice(0, 500));
  assert.equal(s.passive_points.used, 0, "a quest reward costs no point");
  // Exported and read again: what was unticked stays so
  const same = await ok("pob_compare_builds", { code: (await ok("pob_export")).code, name: "same" });
  assert.equal(Object.keys(same.stats).length, 0, JSON.stringify(same.stats));
  const NONE = ["Act 1ClearfellBeira", "Act 1FreythornKing In The Mists", "Act 1Ogham ManorCandlemass", "Act 2Spires of DesharSisters of Garukhan Shrine", "Act 3Azak BogIgnagduk", "Act 3Jiquani's MachinariumBlackjaw",
    "Act 4Eye of HinekoraSilent Hall", "Interlude 2Khari CrossingMolten Shrine", "Interlude 3Kriar VillageLythara"].map((k) => `<Input name="quest${k}" boolean="false"/>`).join("");
  await ok("pob_load_build", { xml: old.replace(inputs, NONE) });
  const none = (await ok("pob_summary")).key_stats;
  assert.equal(none.Spirit, full.Spirit - 100, "a player who has none of them");
  const again = await ok("pob_compare_builds", { code: (await ok("pob_export")).code, name: "same" });
  assert.equal(Object.keys(again.stats).length, 0, JSON.stringify(again.stats));
  assert.deepEqual(again.config ?? {}, same.config ?? {});
  // They are no passive to plan with: neither suggested nor freed
  const sug = await ok("pob_suggest_nodes", { metric: "TotalEHP", limit: 30 });
  assert.ok(!sug.results.some((n) => QUEST.includes(String(n.id))), JSON.stringify(sug.results.slice(0, 3)));
});
