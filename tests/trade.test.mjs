// Weighted trade searches: the link is decoded here (nothing contacts the trade site) and its sum checked against PoB.
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";
import { CURRENT_LEAGUE, decodeSearch, encodeSearch, tradeLink, withTradeLinks } from "../src/trade.mjs";

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), "..");
const dir = fs.mkdtempSync(path.join(os.tmpdir(), "pob-trade-"));
let client, siteIds;
async function call(name, args = {}) {
  const res = await client.callTool({ name, arguments: args }, undefined, { timeout: 200_000 });
  const text = res.content?.[0]?.text ?? "";
  return res.isError ? { error: text } : JSON.parse(text);
}
async function load() {
  const loaded = await call("pob_load_build", { code: fs.readFileSync(path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), "utf8").trim() });
  assert.ok(!loaded.error, loaded.error);
}
async function apply(change) { const r = await call("pob_apply", change); assert.ok(!r.error, r.error); }
const rare = (base, lines, implicits = []) => ["Rarity: RARE", "Test Item", base, `Implicits: ${implicits.length}`, ...implicits, ...lines].join("\n");
before(async () => {
  client = new Client({ name: "pob-trade-test", version: "0" });
  await client.connect(new StdioClientTransport({ command: process.execPath, args: [path.join(root, "src", "server.mjs")], cwd: root, stderr: "ignore",
    env: { ...process.env, POB_MCP_BUILDS_DIR: dir, POB_MCP_DATA_DIR: path.join(dir, "data") } }));
  await load();
  const s = await call("pob_status");
  const list = ["Data/TradeSiteStats.lua", "src/Data/TradeSiteStats.lua"].map((f) => path.join(s.pob_dir, f)).find((f) => fs.existsSync(f));
  siteIds = list && new Set([...fs.readFileSync(list, "utf8").matchAll(/\["id"\] = "([^"]+)"/g)].map((m) => m[1]));
});
after(async () => {
  await client?.close();
  for (let i = 0; ; i++) try { return fs.rmSync(dir, { recursive: true, force: true }); } catch (e) { if (i > 40) throw e; await new Promise((r) => setTimeout(r, 250)); }
});

// What every link must be: the new trade site, a query it accepts, under its complexity limit
function check(link, league = CURRENT_LEAGUE) {
  assert.ok(link.startsWith(`https://www.pathofexile.com/trade2/search/poe2/${encodeURIComponent(league)}/H4sIAAAAAAAAC`), link);
  const q = decodeSearch(link);
  assert.ok(["securable", "available"].includes(q.status.option));
  const [weight, and] = q.stats;
  assert.equal(weight.type, "weight");
  assert.ok(weight.value.min > 0 && weight.filters.length > 0);
  assert.ok(weight.filters.every((f) => f.value.weight > 0));
  assert.equal(new Set(weight.filters.map((f) => f.id)).size, weight.filters.length, "a stat is weighted once");
  const filters = [...weight.filters, ...(and?.filters ?? [])];
  if (siteIds) for (const f of filters) assert.ok(siteIds.has(f.id), `the trade site does not know ${f.id}`);
  const props = Object.values(q.filters).reduce((n, g) => n + Object.keys(g.filters).length, 0);
  assert.ok(54 + 4 * filters.length + (and ? 4 : 0) + 3 * props <= 200, "the site refuses a query above 200 points");
  return q;
}

test("a search link is the search itself", () => {
  const q = { status: { option: "securable" }, stats: [{ type: "weight", value: { min: 6 }, filters: [{ id: "explicit.stat_1", value: { weight: 0.5 } }] }] };
  assert.deepEqual(decodeSearch(tradeLink(q, "A League")), q);
  assert.equal(encodeSearch(q), encodeSearch(q));
  assert.deepEqual(withTradeLinks({ a: [{ trade_search: q, n: 1 }], trade_search: null }, "A League"), { a: [{ trade_search: tradeLink(q, "A League"), n: 1 }], trade_search: null });
});

test("the sum of a ring is its gain in PoB, and the build is left as it was", async () => {
  const before = (await call("pob_summary")).key_stats;
  const r = await call("pob_trade_search", { slot: "Ring 1", league: "Test League" });
  assert.ok(!r.error, r.error);
  assert.equal(r.league, "Test League");
  const { result } = r;
  const q = check(result.trade_search, "Test League");
  assert.equal(q.filters.type_filters.filters.category.option, "accessory.ring");
  assert.equal(q.stats[0].value.min, result.min_sum);
  assert.ok(result.min_sum > result.sum_to_beat && result.min_sum <= result.perfect_sum);
  assert.ok(result.best_sum_by_affix_count.every((v, i, a) => i === 0 || v >= a[i - 1]), "more affixes never lower the best sum");
  assert.ok(result.check.largest_gap <= Math.max(1, result.perfect_sum * 0.1), `the sum is ${result.check.largest_gap} points off PoB`);
  // An item a player would find: its sum, read as the site does, against pob_compare_gear
  const weights = Object.fromEntries(q.stats[0].filters.map((f) => [f.id, f.value.weight]));
  const spell = result.lines.find((l) => /increased Spell Damage$/.test(l.line)), cast = result.lines.find((l) => /increased Cast Speed$/.test(l.line));
  assert.ok(spell && cast && Object.values(weights).includes(spell.weight));
  const item = (lines) => `Item Class: Rings\nRarity: Rare\nTest Loop\nSapphire Ring\n--------\nItem Level: 82\n--------\n+25% to Cold Resistance (implicit)\n--------\n${lines.join("\n")}`;
  const g = await call("pob_compare_gear", { candidates: [{ slot: "Ring 1", item_text: item(["+10 to maximum Mana"]), label: "plain" }, { slot: "Ring 1", item_text: item(["+10 to maximum Mana", "30% increased Spell Damage", "20% increased Cast Speed"]), label: "found" }], constraints: { res_cap: false, requirements: false } });
  assert.ok(!g.error, g.error);
  const gain = (label) => [...(g.ranking ?? []), ...(g.results ?? []), ...(g.options ?? [])].find((x) => JSON.stringify(x).includes(label))?.objective_gain_pct;
  const sum = 30 * spell.weight + 20 * cast.weight, real = gain("found") - gain("plain");
  assert.ok(Math.abs(sum - real) < 2, `sum ${sum}, PoB ${real}`);
  assert.deepEqual((await call("pob_summary")).key_stats, before);
});

test("the league is asked once, then remembered", async () => {
  const r = await call("pob_trade_search", { slot: "Gloves" });
  assert.equal(r.league, "Test League");
  assert.equal(r.league_note, undefined);
});

test("what the build needs, and what the player asks, is in the link", async () => {
  const r = await call("pob_trade_search", { slot: "Boots", objective: "TotalEHP", require: [{ line: "movement speed", min: 30 }, { line: "maximum life", min: 80 }], budget: { max: 2, currency: "divine" }, in_person: true, min_sum: 12 });
  assert.ok(!r.error, r.error);
  const q = check(r.result.trade_search, "Test League");
  assert.equal(q.status.option, "available");
  assert.equal(q.stats[0].value.min, 12);
  const need = Object.fromEntries(q.stats[1].filters.map((f) => [f.id, f.value?.min]));
  assert.equal(need["pseudo.pseudo_increased_movement_speed"], 30);
  assert.equal(need["pseudo.pseudo_total_life"], 80);
  assert.ok(need["pseudo.pseudo_total_fire_resistance"] > 0, "the fire resistance the boots bring is kept");
  assert.deepEqual(q.filters.trade_filters.filters.price, { max: 2, option: "divine" });
  const free = await call("pob_trade_search", { slot: "Boots", objective: "TotalEHP", keep: false });
  assert.equal(check(free.result.trade_search, "Test League").stats.length, 1);
  assert.match((await call("pob_trade_search", { slot: "Boots", require: [{ line: "nonsense line" }] })).error, /nonsense line/);
  assert.match((await call("pob_trade_search", { slot: "Life Flask" })).error ?? "", /slot|search/i);
});

test("Time-Lost jewels: one search per radius", async () => {
  const r = await call("pob_trade_search", { slot: "Jewel", jewel: "time_lost" });
  assert.ok(!r.error, r.error);
  const all = [r.result, ...r.other_radius];
  assert.deepEqual(all.map((x) => x.radius).sort(), ["Large", "Medium", "Small"]);
  assert.ok(all.every((x) => x.perfect_sum <= r.result.perfect_sum));
  for (const x of all) {
    const q = check(x.trade_search, "Test League");
    const upgrade = q.stats[1]?.filters.find((f) => f.id.startsWith("explicit.stat_3891355829|"))?.id.split("|")[1];
    assert.equal(upgrade, { Small: undefined, Medium: "1", Large: "2" }[x.radius]);
  }
  // No rare Diamond exists: Ruby, Emerald and Sapphire are measured apart (their affixes differ), one link covers them
  for (const objective of [undefined, "TotalEHP"]) {
    const j = await call("pob_trade_search", { slot: "Jewel", objective });
    assert.ok(!j.error, j.error);
    assert.deepEqual(j.result.by_base.map((x) => x.base).sort(), ["Emerald", "Ruby", "Sapphire"]);
    assert.equal(j.result.base, j.result.by_base[0].base);
    const ideal = j.result.ideal_item.map((x) => x.affix).join(" | ");
    assert.ok(!(/maximum Energy Shield/.test(ideal) && /Evasion Rating/.test(ideal)), `no jewel has both: ${ideal}`);
    assert.equal(check(j.result.trade_search, "Test League").filters.type_filters.filters.category.option, "jewel");
  }
  const unique = await call("pob_rank_uniques", { slot: "Jewel", limit: 2, time_budget_s: 30 });
  assert.ok(!unique.error, unique.error);
  assert.match(JSON.stringify(unique), /Jewel \d+/);
});

test("without a slot: every slot ranked, a link for each", async () => {
  const r = await call("pob_trade_search", {});
  assert.ok(!r.error, r.error);
  const slots = r.results.map((x) => x.slot);
  for (const s of ["Weapon 1", "Weapon 2", "Amulet", "Ring 1", "Ring 2"]) assert.ok(slots.includes(s), `${s} is missing`);
  assert.ok(slots.some((s) => s.startsWith("Jewel ")));
  assert.ok(r.results.every((x, i, a) => i === 0 || (x.typical_gain_pct ?? 0) <= (a[i - 1].typical_gain_pct ?? 0)));
  // "A good rare" has common tiers: less than the best tiers give, and the link asks for no more than its sum
  for (const x of r.results) if (x.trade_search) assert.ok(x.typical_gain_pct < x.perfect_gain_pct && x.min_sum < x.perfect_sum * 0.9, JSON.stringify(x));
  const wand = r.results.find((x) => x.slot === "Weapon 1");
  assert.ok(wand.typical_gain_pct < wand.perfect_gain_pct * 0.7, "four lucky affixes are not a good rare");
  for (const x of [...r.results, ...(r.defence_results ?? [])]) if (x.trade_search) check(x.trade_search, "Test League"); else assert.ok(x.verdict);
  assert.ok(r.defence_results.some((x) => x.slot === "Body Armour"));
});

test("a wand: the lines other wands can have, and the sum of the item to beat", async () => {
  // The fixture's Withered Wand cannot roll fire spell lines, the link finds every wand
  const r = await call("pob_trade_search", { slot: "Weapon 1" });
  assert.equal(check(r.result.trade_search, "Test League").filters.type_filters.filters.category.option, "weapon.wand");
  const level = r.result.lines.find((l) => /Level of all Fire Spell Skills/.test(l.line));
  assert.ok(level, "the fire spell levels are missing");
  // A wand with three of the lines found, at their lowest roll (the lines themselves change from one patch to the next)
  const others = r.result.lines.filter((l) => l !== level && /^\(\d+-\d+\)%/.test(l.line)).slice(0, 2);
  const low = (l) => l.line.replace(/\((\d+)-\d+\)/g, "$1").replace(/^\+\d+/, "+2");
  await apply({ equip: [{ slot: "Weapon 1", item_text: rare("Attuned Wand", [level, ...others].map(low)) }] });
  const own = await call("pob_trade_search", { slot: "Weapon 1" });
  const sum = [level, ...others].reduce((n, l) => n + Number(low(l).match(/\d+/)[0]) * own.result.lines.find((x) => x.line === l.line).weight, 0);
  assert.ok(Math.abs(sum - own.result.sum_to_beat) < own.result.perfect_sum * 0.1, `the wand itself sums to ${sum}, the sum to beat is ${own.result.sum_to_beat}`);
  await load();
});

test("a line the player has no use for counts nowhere", async () => {
  await apply({ equip: [{ slot: "Ring 1", item_text: rare("Sapphire Ring", ["20% increased Cast Speed", "30% increased Spell Damage"]) }] });
  const all = (await call("pob_trade_search", { slot: "Ring 1" })).result;
  const some = (await call("pob_trade_search", { slot: "Ring 1", ignore: ["cast speed"] })).result;
  check(some.trade_search, "Test League");
  assert.ok(all.lines.some((l) => /Cast Speed/.test(l.line)) && !some.lines.some((l) => /Cast Speed/.test(l.line)));
  assert.ok(some.sum_to_beat < all.sum_to_beat - 5, "nor on the current item");
  assert.ok(some.ignored.length > 0);
  await load();
});

test("a corruption stays on the old item, a low level gets what it can wear", async () => {
  const amulet = (implicits) => apply({ equip: [{ slot: "Amulet", item_text: rare("Gold Amulet", ["25% increased Cast Speed"], implicits) }] });
  await amulet([]);
  const plain = (await call("pob_trade_search", { slot: "Amulet" })).result.sum_to_beat;
  await amulet(["{enchant}+1 to Level of all Skills"]);
  assert.ok((await call("pob_trade_search", { slot: "Amulet" })).result.sum_to_beat > plain + 3);
  await load();
  const high = (await call("pob_trade_search", { slot: "Weapon 1" })).result;
  await apply({ level: 28 });
  const low = (await call("pob_trade_search", { slot: "Weapon 1" })).result;
  assert.equal(check(low.trade_search, "Test League").filters.req_filters.filters.lvl.max, 28);
  assert.ok(low.perfect_gain_pct < high.perfect_gain_pct / 2, "affixes of a higher level are not for this character");
  await load();
});

test("what is asked for: Time-Lost without a slot, sockets, impossible lines, a base", async () => {
  assert.ok((await call("pob_trade_search", { jewel: "time_lost" })).other_radius.length === 2);
  assert.equal((await call("pob_trade_search", { radius: "small" })).result.radius, "Small");
  const ruby = (await call("pob_trade_search", { slot: "Jewel", base: "Time-Lost Ruby", radius: "large" })).result;
  assert.equal(ruby.base, "Time-Lost Ruby");
  assert.equal(check(ruby.trade_search, "Test League").type, undefined, "the site finds nothing when a search names a base");
  // A base given for its implicit is asked by it
  const sapphire = (await call("pob_trade_search", { slot: "Ring 1", base: "Sapphire Ring" })).result;
  assert.ok(check(sapphire.trade_search, "Test League").stats[1].filters.some((f) => /^implicit\.stat_\d+$/.test(f.id) && !f.value), sapphire.trade_search);
  assert.ok(sapphire.must_have.includes("Implicit of Sapphire Ring"));
  const free = (await call("pob_jewel_sockets", {})).sockets?.find((x) => x.allocated === false);
  if (free) assert.match((await call("pob_trade_search", { slot: `Jewel ${free.node_id ?? free.id}` })).error, /not allocated/);
  assert.match((await call("pob_trade_search", { slot: "Ring", require: [{ line: "movement speed", min: 10 }] })).error, /cannot roll/);
  const kept = async (require) => decodeSearch((await call("pob_trade_search", { slot: "Ring 1", require })).result.trade_search).stats[1].filters.find((f) => f.id === "pseudo.pseudo_total_lightning_resistance").value.min;
  assert.equal(await kept([{ line: "lightning resistance", min: 1 }]), await kept());
  const armour = decodeSearch((await call("pob_trade_search", { slot: "Body Armour", objective: "TotalEHP" })).result.trade_search);
  assert.ok(armour.filters.equipment_filters.filters.es.min > 0, "the defences of the base are asked for, the sum does not see them");
});

test("weapons that hit: the category in one link, the other bases as sum offsets, per use; set 2; a buckler is not a shield", async () => {
  assert.ok(!(await call("pob_new_build", { class: "Warrior", level: 90 })).error);
  const mace = rare("Morning Star", ["90% increased Physical Damage", "Adds 10 to 20 Physical Damage"]);
  await apply({ add_skill: "Boneshatter 20/0  1", main_skill: 1, equip: [{ slot: "Weapon 1", item_text: mace }, { slot: "Weapon 2", item_text: mace }, { slot: "Ring 1", item_text: rare("Ruby Ring", ["+150 to Strength"]) }] });
  const { result } = await call("pob_trade_search", { slot: "Weapon 1", limit: 30 });
  const q = check(result.trade_search, "Test League");
  assert.equal(q.type, undefined, "the site finds nothing when a search names a base");
  // An essence line: PoB gives it no spawn weight, listings have it
  assert.ok(result.lines.some((l) => /Level of all Attack Skills/.test(l.line)), JSON.stringify(result.lines.map((l) => l.line)));
  assert.equal(q.filters.type_filters.filters.category.option, "weapon.onemace");
  assert.ok(!/^Rune/.test(result.base) && result.other_bases.length > 0 && result.other_bases.every((b) => typeof b.base === "string" && typeof b.add_to_sum === "number"), JSON.stringify(result.other_bases));
  assert.ok(result.lines.some((l) => /increased Physical Damage$/.test(l.line)), "physical lines count on a physical weapon");
  // The Strength ring cannot be matched by one ring: the link asks for what exists
  const ring = await call("pob_trade_search", { slot: "Ring 1" });
  const str = ring.result.trade_search && decodeSearch(ring.result.trade_search).stats[1]?.filters.find((f) => f.id.endsWith("strength"));
  if (str) assert.ok(str.value.min < 60, `${str.value.min} strength does not exist on a ring`);
  // Damage of one use: attack speed is worth nothing in it; an attack's average hit is an objective too
  const per = (await call("pob_trade_search", { slot: "Weapon 1", objective: "DamagePerUse" })).result;
  assert.ok(per && !per.lines.some((l) => /Attack Speed/.test(l.line) && l.gain_at_top_roll_pct > 0.5), JSON.stringify(per?.lines ?? per).slice(0, 400));
  const avg = await call("pob_compare_gear", { objective: "AverageHit", candidates: [{ slot: "Weapon 1", item_text: rare("Morning Star", ["170% increased Physical Damage", "Adds 30 to 50 Physical Damage"]) }] });
  assert.ok(!avg.error && avg.results[0].objective_gain_pct > 0, avg.error ?? JSON.stringify(avg.results?.[0]).slice(0, 300));
  // A weapon of set 2, whose skill is on set 1: searched with the main skill moved there, the build left as it was
  await apply({ equip: [{ slot: "Weapon 1 Swap", item_text: mace }] });
  const kept2 = (await call("pob_summary")).key_stats;
  const swap = await call("pob_trade_search", { slot: "Weapon 1 Swap" });
  assert.ok(!swap.error && swap.result.slot === "Weapon 1 Swap" && /moved to set 2/.test(swap.weapon_set_note), swap.error ?? JSON.stringify(swap).slice(0, 400));
  assert.ok(swap.result.lines.some((l) => /increased Physical Damage$/.test(l.line)));
  assert.deepEqual((await call("pob_summary")).key_stats, kept2, "the main skill is back on its set");

  assert.ok(!(await call("pob_new_build", { class: "Huntress", level: 90 })).error);
  await apply({ add_skill: "Lightning Spear 20/0  1", main_skill: 1, equip: [{ slot: "Weapon 1", item_text: rare("Hardwood Spear", ["90% increased Physical Damage"]) }, { slot: "Weapon 2", item_text: rare("Ornate Buckler", ["+60 to maximum Life"]) }, { slot: "Ring 1", item_text: rare("Ruby Ring", ["+150 to Dexterity"]) }] });
  const buckler = (await call("pob_trade_search", { slot: "Weapon 2", objective: "TotalEHP" })).result;
  assert.equal(check(buckler.trade_search, "Test League").filters.type_filters.filters.category.option, "armour.buckler");
  const spear = (await call("pob_trade_search", { slot: "Weapon 1", objective: "TotalEHP" })).result;
  assert.ok(!(spear.must_have ?? []).some((x) => /strength/.test(x)), "the base used for the test is not a need of the build");
});
