// End-to-end: spawns the real server over stdio with the official MCP client and drives the player's PoB.
// Needs Path of Building (PoE2) installed (or POB_MCP_POB_DIR). Extra real builds: POB_MCP_TEST_CODES="a.txt;b.txt".
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import zlib from "node:zlib";
import { fileURLToPath } from "node:url";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";
import { decodeSearch } from "../src/trade.mjs";
// ManaNetPerSecond in "changes" is derived (regeneration + leech - cost per second) from unrounded values: equal within rounding
const stat = (ks, k, v) => { if (k !== "ManaNetPerSecond") return ks[k]; const d = (ks.ManaRegenRecovery ?? 0) + (ks.ManaLeechGainRate ?? 0) - (ks.ManaPerSecondCost ?? 0); return Math.abs(d - v) <= 0.02 ? v : d; };

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), "..");
let client;

async function call(name, args = {}, server = client) {
  const res = await server.callTool({ name, arguments: args });
  const text = res.content?.[0]?.text ?? "";
  if (res.isError) return { error: text };
  const parsed = JSON.parse(text);
  if (res.structuredContent) assert.deepEqual(res.structuredContent, parsed, `${name}: structuredContent differs from the text`);
  return parsed;
}

const buildsDir = fs.mkdtempSync(path.join(os.tmpdir(), "pob-mcp-builds-"));
process.env.POB_MCP_BUILDS_DIR = buildsDir; // never write into the player's real PoB folder during tests
process.env.POB_MCP_DATA_DIR = path.join(buildsDir, "data"); // nor into PoB Verdict's own settings

async function startServer(env = {}) {
  const c = new Client({ name: "pob-mcp-test", version: "0" });
  await c.connect(new StdioClientTransport({
    command: process.execPath, args: [path.join(root, "src", "server.mjs")], cwd: root, stderr: "ignore", env: { ...process.env, ...env },
  }));
  return c;
}
before(async () => { client = await startServer(); });
after(async () => {
  await client?.close();
  // The engine's DLLs stay locked until its process has ended
  for (let i = 0; ; i++) try { return fs.rmSync(buildsDir, { recursive: true, force: true }); } catch (e) { if (i > 40) throw e; await new Promise((r) => setTimeout(r, 250)); }
});

test("lists the curated tools and the audit prompt", async () => {
  const { tools } = await client.listTools();
  const names = tools.map((t) => t.name).sort();
  assert.deepEqual(names, ["pob_apply", "pob_compare_builds", "pob_compare_gear", "pob_config", "pob_craft_item", "pob_explain", "pob_export", "pob_find_items",
    "pob_gear_score", "pob_get_items", "pob_get_skills", "pob_jewel_sockets", "pob_leveling", "pob_load_build", "pob_mechanics", "pob_meta", "pob_new_build", "pob_optimize_tree", "pob_orb_value", "pob_rank_listings", "pob_rank_mods", "pob_rank_uniques", "pob_search_tree", "pob_status",
    "pob_suggest_gems", "pob_suggest_nodes", "pob_summary", "pob_trade_search", "pob_undo", "pob_update", "pob_weapon_sets", "pob_what_if", "pob_worth"]);
  assert.match(client.getInstructions() ?? "", /^Path of Exile 2 build analysis/);
  assert.ok(tools.every((t) => t.annotations && typeof t.annotations.readOnlyHint === "boolean" && t.title), "every tool has a title and annotations");
  // Definitions go with every request: keep them lean (1,400 characters of them are the additionalProperties: false that stop a misspelled argument)
  const defs = JSON.stringify(tools);
  assert.ok(!defs.includes("9007199254740991") && !defs.includes("$schema"), "no SDK filler in the tool definitions");
  assert.ok(defs.length < 37_000, `tool definitions grew to ${defs.length} characters`);
  const { prompts } = await client.listPrompts();
  assert.deepEqual(prompts.map((p) => p.name).sort(), ["audit_build", "decide_gear"]);
});

test("status finds PoB and starts the engine", async () => {
  const s = await call("pob_status");
  assert.ok(!s.error, s.error);
  assert.match(String(s.pob_version), /^\d+\.\d+/);
  assert.ok(s.tree_version);
  assert.equal(s.compatibility.compatible, true, `missing: ${s.compatibility.missing}`);
  if (s.layout === "installed") assert.match(s.headless_files.source, /^(cache|downloaded)$/, `headless files must match the installed PoB version: ${JSON.stringify(s.headless_files)}`);
});

test("summary without a build gives a clear error", async () => {
  const s = await call("pob_summary");
  assert.match(s.error, /No build loaded/);
});

let code;
test("new build, apply changes, what-if, suggestions, export/import roundtrip", async () => {
  const nb = await call("pob_new_build", { class: "Sorceress", level: 90, name: "test" });
  assert.equal(nb.class, "Sorceress");
  assert.ok(nb.key_stats.Life > 1000);
  // Level 90 with no gear: every elemental resistance is under its cap, and the summary says so
  const sum0 = await call("pob_summary");
  assert.ok(sum0.checks?.some((c) => /under their cap: fire/.test(c)));
  // Evade chance depends on the enemy's accuracy: the enemy info gives it
  assert.ok(sum0.enemy?.accuracy > 0, JSON.stringify(sum0.enemy));

  const ap = await call("pob_apply", {
    add_skill: "Fireball 20/0  1", main_skill: 1,
    equip: { item_text: "Rarity: RARE\nTest Wand\nWithered Wand\n80% increased Spell Damage" },
  });
  assert.ok(!ap.error, ap.error);
  assert.ok(ap.changes.CombinedDPS.after > ap.changes.CombinedDPS.before);
  assert.equal(ap.main_skill.skill, "Fireball");
  // Undo: the build before the change, then the change back by applying it again
  const undone = await call("pob_undo");
  assert.equal(undone.undone, "apply");
  assert.deepEqual(undone.summary.key_stats, sum0.key_stats, "undo restores the build as it was before pob_apply");
  const again = await call("pob_apply", {
    add_skill: "Fireball 20/0  1", main_skill: 1,
    equip: { item_text: "Rarity: RARE\nTest Wand\nWithered Wand\n80% increased Spell Damage" },
  });
  assert.deepEqual(again.key_stats, ap.key_stats);

  const robe = "Rarity: RARE\nTest Robe\nRevered Vestments\n+120 to maximum Life\n+40% to Fire Resistance";
  const wi = await call("pob_what_if", { scenarios: [{ label: "robe", equip: { item_text: robe } }, { label: "bad", allocate: [999999] }] });
  assert.ok(wi.results[0].changes.Life.diff >= 120, "flat +120 life, scaled by the build's % increased life");
  assert.ok(wi.results[0].changes.FireResist.diff === 40);
  assert.match(wi.results[1].error, /Unknown passive node/);
  // 'why' names the modifier totals behind the change
  const why = await call("pob_what_if", { why: true, scenarios: [{ label: "robe", equip: { item_text: robe } }] });
  assert.ok(why.results[0].why.some((w) => w.stat === "FireResist" && w.type === "BASE" && w.after - w.before === 40), JSON.stringify(why.results[0].why));
  assert.ok(!why.results[0].why.some((w) => w.stat.includes(":")), "PoB's Condition:/Multiplier: plumbing stays out of 'why'");
  assert.equal(wi.results[0].changes.FireResist.pct, undefined, "a resistance moves in points, not in % of itself");
  const lvl = await call("pob_what_if", { why: true, scenarios: [{ label: "levels", equip: { item_text: "Rarity: RARE\nLevel Wand\nWithered Wand\n80% increased Spell Damage\n+2 to Level of all Spell Skills" } }] });
  assert.ok(lvl.results[0].why.some((w) => w.type === "LEVEL" && w.stat.startsWith("Fireball") && w.after - w.before === 2), JSON.stringify(lvl.results[0].why));
  // A conditional node names the config option behind its condition
  const crit = await call("pob_search_tree", { query: "haven't dealt a critical hit recently", limit: 5 });
  assert.ok(crit.nodes.some((n) => n.conditions?.some((c) => c.option === "conditionCritRecently" && c.needs === false)), JSON.stringify(crit.nodes).slice(0, 600));
  // PoB's default enemy is a pinnacle boss, which counts as rare or unique even with that option unticked
  const rare = await call("pob_search_tree", { query: "against rare or unique", limit: 3 });
  assert.ok(rare.nodes.some((n) => n.conditions?.some((c) => c.option === "conditionEnemyRareOrUnique" && c.met === true)), JSON.stringify(rare.nodes).slice(0, 600));
  // Distance conditions met only by PoB's default (2 m) are marked as an assumption
  const near = await call("pob_search_tree", { query: "within 2m", limit: 3 });
  assert.ok(near.nodes.some((n) => n.conditions?.some((c) => c.option === "enemyDistance" && c.assumed === true && c.needs_at_most === 20)), JSON.stringify(near.nodes).slice(0, 600));
  const pts = (await call("pob_summary")).passive_points;
  assert.ok(pts && pts.used === 0 && pts.available > 80 && pts.ascendancy_available === 8, JSON.stringify(pts));
  const unchanged = await call("pob_summary");
  assert.equal(unchanged.key_stats.Life, nb.key_stats.Life, "what-if must not change the build");
  assert.equal(unchanged.enemy.type, "Pinnacle", "the summary shows the enemy PoB computes against, even at its default");
  // An enemy state the skill cannot cause is flagged, and node gains are shown without it
  await call("pob_config", { set: { conditionEnemyShocked: true } });
  const shocked = await call("pob_summary");
  assert.deepEqual(shocked.enemy.conditions, ["Shocked"]);
  assert.ok(shocked.checks?.some((c) => /Shocked.*0% chance to shock/.test(c)), JSON.stringify(shocked.checks));
  const sugS = await call("pob_suggest_nodes", { metric: "CombinedDPS", max_cost: 3, limit: 2 });
  assert.ok(sugS.results.every((r) => typeof r.gain_without_enemy_conditions === "number"), JSON.stringify(sugS.results));
  await call("pob_config", { set: { conditionEnemyShocked: false } });

  // A what-if config applies to its base too; a scenario that moves nothing says so
  const wc = await call("pob_what_if", { config: { enemyIsBoss: "None" }, scenarios: [{ label: "nothing", config: { enemyIsBoss: "None" } }] });
  assert.notEqual(wc.base.CombinedDPS, unchanged.key_stats.CombinedDPS, "base computed against a normal enemy");
  assert.equal(wc.enemy.type, "None");
  assert.equal(wc.results[0].no_effect, true);

  const sug = await call("pob_suggest_nodes", { metric: "CombinedDPS", max_cost: 4, limit: 3 });
  assert.ok(sug.results.length > 0 && sug.results[0].gain > 0);
  for (const r of sug.results) if (r.path_ids.length > 1) assert.ok(typeof r.target_gain === "number", JSON.stringify(r));
  const sugN = await call("pob_suggest_nodes", { metric: "CombinedDPS", max_cost: 4, limit: 3, enemy: "None" });
  assert.equal(sugN.base, wc.base.CombinedDPS, "suggest_nodes ranks under its own config");
  const gems = await call("pob_suggest_gems", { limit: 2 });
  assert.ok(Array.isArray(gems.current_supports), JSON.stringify(gems).slice(0, 300));
  const gemsMaps = await call("pob_suggest_gems", { limit: 1, enemy: "None" });
  assert.ok(gemsMaps.enemy?.type === "None" && gemsMaps.enemy.resist.fire === 0, JSON.stringify(gemsMaps.enemy));
  // add_skill refuses a gem PoB does not know (a typo) and never adds an empty group
  const groups0 = (await call("pob_get_skills")).groups.length;
  assert.match((await call("pob_apply", { add_skill: "Made Up Support 1/0  1" })).error ?? "", /Unrecognised gem name/);
  assert.match((await call("pob_apply", { add_skill: "Fireball 40/0  1" })).error ?? "", /up to level 20/);
  assert.equal((await call("pob_get_skills")).groups.length, groups0);
  // A gem of a newer game version, in a loaded build, is listed and flagged: PoB counts nothing from it
  const kept = await call("pob_export", { save_as: "unknown-gem-test" });
  const withNew = fs.readFileSync(kept.saved_to, "utf8").replace(/(<Skill\b[^>]*>)/, `$1<Gem nameSpec="Made Up Support" level="1" quality="0" enabled="true" count="1"/>`);
  await call("pob_load_build", { xml: withNew, name: "unknown gem" });
  assert.ok((await call("pob_summary")).checks?.some((c) => /no data for these gems.*Made Up Support/.test(c)));
  assert.ok((await call("pob_get_skills")).groups[0].gems.some((g) => g.unknown));
  fs.rmSync(kept.saved_to, { force: true });

  const found = await call("pob_search_tree", { query: "spell damage", limit: 2 });
  const id = found.nodes[0].id;
  const ap2 = await call("pob_apply", { allocate: [id] });
  assert.ok(ap2.done.some((d) => d.includes(String(id))));

  const ex = await call("pob_export", { save_as: "test variant" });
  code = ex.code;
  assert.ok(fs.readFileSync(ex.saved_to, "utf8").includes("<PathOfBuilding2"));
  assert.match((await call("pob_export", { save_as: "test variant" })).error, /already exists/);
  assert.ok(code.length > 500);

  const before = await call("pob_summary");
  const re = await call("pob_load_build", { code, name: "roundtrip" });
  assert.deepEqual(re.key_stats, before.key_stats, "roundtrip must keep every key stat");
});

test("compare_gear: raw DPS winner breaks a resist cap, an owned ring fixes it, numbers match a real equip", async () => {
  await call("pob_new_build", { class: "Sorceress", level: 90, name: "gear decision" });
  const setup = await call("pob_apply", {
    add_skill: "Fireball 20/0  1", main_skill: 1,
    equip: [
      { item_text: "Rarity: RARE\nCap Robe\nRevered Vestments\n+150% to all Elemental Resistances" },
      { item_text: "Rarity: RARE\nOld Wand\nWithered Wand\n20% increased Spell Damage" },
    ],
  });
  assert.ok(!setup.error, setup.error);
  const capped = await call("pob_summary");
  for (const r of ["FireResist", "ColdResist", "LightningResist"]) assert.equal(capped.key_stats[r], 75, `${r} must start capped`);

  const res = await call("pob_compare_gear", {
    candidates: [
      { label: "Wand A", item_text: "Rarity: RARE\nWand A\nWithered Wand\n60% increased Spell Damage" },
      { label: "Wand B", item_text: "Rarity: RARE\nWand B\nWithered Wand\n120% increased Spell Damage\n-40% to Cold Resistance" },
    ],
    owned: [{ label: "Cold ring", item_text: "Rarity: RARE\nCold Ring\nSapphire Ring\n+45% to Cold Resistance", slot: "Ring 1" }],
  });
  assert.ok(!res.error, res.error);
  const [a, b] = res.results;
  assert.ok(b.objective_value > a.objective_value, "B has more raw DPS");
  assert.equal(a.ok, true);
  assert.equal(b.ok, false);
  assert.equal(b.violations[0].stat, "ColdResist");
  assert.equal(b.best_fix.with, "Cold ring");
  assert.equal(b.best_fix.ok, true);
  assert.match(res.verdict, /Highest raw .*Wand B.*breaks your constraints.*Cold.*Best option .*Wand A.*Best overall: Wand B together with Cold ring/s);

  const unchanged = await call("pob_summary");
  assert.deepEqual(unchanged.key_stats, capped.key_stats, "compare_gear must not change the build");

  const ap = await call("pob_apply", { equip: [
    { item_text: "Rarity: RARE\nWand B\nWithered Wand\n120% increased Spell Damage\n-40% to Cold Resistance" },
    { item_text: "Rarity: RARE\nCold Ring\nSapphire Ring\n+45% to Cold Resistance", slot: "Ring 1" },
  ] });
  assert.equal(ap.key_stats[res.objective], b.best_fix.objective_value, "compare_gear must predict exactly what equipping gives");
  assert.equal(ap.key_stats.ColdResist, 75);

  // An owned ring given without a slot is tried in both ring slots: Ring 1 holds the life the player needs
  const ring1 = await call("pob_apply", { equip: [
    { item_text: "Rarity: RARE\nOld Wand\nWithered Wand\n20% increased Spell Damage" },
    { item_text: "Rarity: RARE\nBig Ring\nRuby Ring\n+300 to maximum Life", slot: "Ring 1" },
  ] });
  const two = await call("pob_compare_gear", {
    candidates: [{ label: "Wand B", item_text: "Rarity: RARE\nWand B\nWithered Wand\n120% increased Spell Damage\n-40% to Cold Resistance" }],
    owned: [{ label: "Cold ring", item_text: "Rarity: RARE\nCold Ring\nSapphire Ring\n+45% to Cold Resistance" }],
    constraints: { min: { Life: ring1.key_stats.Life } },
  });
  assert.equal(two.results[0].best_fix?.with_slot, "Ring 2", JSON.stringify(two.results[0]));
  assert.match(two.verdict, /together with Cold ring in Ring 2/);
});

test("config, gems and build comparison: predictions match real changes, failures leave the build intact", async () => {
  await call("pob_new_build", { class: "Sorceress", level: 90, name: "lot1" });
  await call("pob_apply", { add_skill: "Fireball 20/0  1", main_skill: 1, equip: [
    { item_text: "Rarity: RARE\nCap Robe\nRevered Vestments\n+150% to all Elemental Resistances" },
    { item_text: "Rarity: RARE\nOld Wand\nWithered Wand\n20% increased Spell Damage" },
  ] });
  const start = await call("pob_summary");

  // Config: discover, try without applying, refuse bad values
  const shock = await call("pob_config", { query: "shocked" });
  const opt = shock.options.find((o) => o.var === "conditionEnemyShocked");
  assert.ok(opt && opt.value === false && opt.is_default, JSON.stringify(shock));
  const all = await call("pob_config", { limit: 200 });
  const hidden = await call("pob_config", { include_hidden: true, limit: 1 });
  assert.ok(all.total_matches > 20 && hidden.total_matches > all.total_matches, "hidden options are skipped by default");
  assert.match((await call("pob_config", { set: { notAnOption: true } })).error, /Unknown config option/);
  assert.match((await call("pob_config", { set: { enemyIsBoss: "Dragon" } })).error, /must be one of/);
  await call("pob_config", { set: { customMods: "# a comment\n50% more Damage" } });
  const custom = (await call("pob_summary")).checks ?? [];
  assert.ok(custom.some((c) => /custom modifiers.*50% more Damage.*Without them CombinedDPS/.test(c) && !c.includes("a comment")), JSON.stringify(custom));
  await call("pob_config", { set: { customMods: "default" } });
  assert.deepEqual((await call("pob_summary")).key_stats, start.key_stats);
  const wiCfg = await call("pob_what_if", { scenarios: [{ label: "shocked", config: { conditionEnemyShocked: true } }] });
  assert.ok(wiCfg.results[0].changes.CombinedDPS.diff > 0, JSON.stringify(wiCfg));

  // Gems: rank supports, predict, apply, and check the prediction is exact
  const sg = await call("pob_suggest_gems", { group: 1, limit: 3 });
  assert.ok(!sg.error, sg.error);
  assert.ok(sg.candidates > 20 && sg.results[0].gain > 0, JSON.stringify(sg).slice(0, 500));
  const best = sg.results[0].name;
  const wiGem = await call("pob_what_if", { scenarios: [
    { label: "gem", gems: [{ group: 1, add: best }] },
    { label: "bad", gems: [{ group: 1, add: "Support That Does Not Exist" }] },
  ] });
  assert.match(wiGem.results[1].error, /Unrecognised gem name/);
  assert.deepEqual((await call("pob_summary")).key_stats, start.key_stats, "what-if with gems and config must not change the build");
  assert.deepEqual((await call("pob_get_skills")).groups[0].gems.map((g) => g.name), ["Fireball"]);

  const failed = await call("pob_apply", { level: 50, gems: [{ group: 1, add: best }, { group: 1, add: "Nope Support" }] });
  assert.match(failed.error, /Unrecognised gem name/);
  const after = await call("pob_summary");
  assert.equal(after.level, 90, "a failed apply must leave the build as it was");
  assert.deepEqual(after.key_stats, start.key_stats);

  const ap = await call("pob_apply", { gems: [{ group: 1, add: best }] });
  assert.equal(ap.key_stats.CombinedDPS, wiGem.results[0].changes.CombinedDPS.after, "gem what-if must predict exactly what applying gives");
  const rep = await call("pob_suggest_gems", { group: 1, replace: best, limit: 2 });
  assert.ok(!rep.error && rep.mode.startsWith("replace"), JSON.stringify(rep).slice(0, 300));

  // A support worth nothing for DPS: suggest_gems tries the best pair with its socket freed, exactly as a what-if gives it
  await call("pob_apply", { gems: [{ group: 1, add: "Magnified Area I" }] });
  const sg2 = await call("pob_suggest_gems", { group: 1, limit: 4 });
  const pair = sg2.best_with_useless_support_replaced;
  assert.ok(pair && pair.replace === "Magnified Area I" && pair.gain_pct > sg2.results[0].gain_pct, JSON.stringify(sg2).slice(0, 600));
  const wiPair = await call("pob_what_if", { scenarios: [{ label: "pair", gems: [{ group: 1, add: pair.add }, { group: 1, replace: pair.replace, with: pair.with }] }] });
  assert.equal(wiPair.results[0].changes.CombinedDPS.after, pair.value, JSON.stringify(wiPair.results[0]));
  // explain takes the same gems and config as a what-if, without changing the build
  const exGem = await call("pob_explain", { stat: "CombinedDPS", limit: 1, gems: [{ group: 1, add: pair.add }, { group: 1, replace: pair.replace, with: pair.with }] });
  assert.equal(exGem.value, pair.value);
  const exCfg = await call("pob_explain", { stat: "CombinedDPS", limit: 1, config: { conditionEnemyShocked: true } });
  assert.ok(exCfg.value > ap.key_stats.CombinedDPS && exCfg.config.conditionEnemyShocked === true, JSON.stringify(exCfg).slice(0, 300));
  // remove + add in one change is the same swap as replace + with; two different changes in one entry are refused
  const swaps = await call("pob_what_if", { scenarios: [
    { label: "remove+add", gems: [{ group: 1, remove: "Magnified Area I", add: "Fire Penetration II" }] },
    { label: "replace", gems: [{ group: 1, replace: "Magnified Area I", with: "Fire Penetration II" }] },
    { label: "two", gems: [{ group: 1, replace: "Magnified Area I", with: "Fire Penetration II", add: "Fork" }] },
  ] });
  assert.ok(!swaps.results[0].error, swaps.results[0].error);
  assert.deepEqual(swaps.results[0].changes, swaps.results[1].changes);
  assert.match(swaps.results[2].error ?? "", /does one thing/);
  await call("pob_apply", { gems: [{ group: 1, remove: "Magnified Area I" }] });
  assert.deepEqual((await call("pob_summary")).key_stats, ap.key_stats, "suggest_gems and explain leave the build as it was");

  const set = await call("pob_config", { set: { conditionEnemyShocked: true } });
  assert.ok(set.changes.CombinedDPS.diff > 0);
  const worth = await call("pob_config", { changed_only: true });
  const shockRow = worth.options.find((r) => r.var === "conditionEnemyShocked");
  const c = set.changes.CombinedDPS;
  assert.ok(Math.abs(shockRow.worth_pct - c.diff / c.after * 100) < 0.15, `the shock option is worth what setting it gave: ${JSON.stringify(shockRow)}`);
  assert.equal(worth.objective, "CombinedDPS");
  assert.deepEqual((await call("pob_summary")).key_stats.CombinedDPS, c.after, "measuring config worth leaves the build as it was");
  const variant = (await call("pob_export")).code;

  // Back to the start, then compare with the saved variant
  await call("pob_apply", { gems: [{ group: 1, remove: best }], config: { conditionEnemyShocked: "default" } });
  assert.deepEqual((await call("pob_summary")).key_stats, start.key_stats, "removing the gem and resetting config gives the start back");
  const cmp = await call("pob_compare_builds", { code: variant, name: "variant" });
  assert.ok(!cmp.error, cmp.error);
  assert.ok(cmp.stats.CombinedDPS.other > cmp.stats.CombinedDPS.current);
  assert.deepEqual(cmp.skill_groups.only_in_other, [`Fireball + ${best}`]);
  assert.equal(cmp.config.conditionEnemyShocked.other, true);
  assert.equal(cmp.items.length, 0);
  assert.equal(cmp.passives.other_tree_worth_pct, 0, "same tree: worth nothing");
  const kept = await call("pob_summary");
  assert.equal(kept.name, "lot1");
  assert.deepEqual(kept.key_stats, start.key_stats, "compare_builds keeps the current build loaded");
});

test("item data: uniques and affixes ranked for the build, crafted items, predictions match real equips", async () => {
  await call("pob_new_build", { class: "Sorceress", level: 90, name: "lot2" });
  await call("pob_apply", { add_skill: "Fireball 20/0  1", main_skill: 1, equip: [
    { item_text: "Rarity: RARE\nCap Robe\nRevered Vestments\n+150% to all Elemental Resistances" },
    // An affix that rolls on wands in every PoB version: 1.0 replaced "increased Spell Damage" by "more Spell Damage"
    { item_text: "Rarity: RARE\nOld Wand\nWithered Wand\n10% increased Cast Speed" },
  ] });
  const start = await call("pob_summary");

  const uniques = await call("pob_find_items", { slot: "Weapon 1", limit: 5 });
  assert.ok(uniques.total_matches > 10 && uniques.items[0].mods.length > 0, JSON.stringify(uniques).slice(0, 300));
  const bases = await call("pob_find_items", { kind: "base", query: "sapphire ring" });
  assert.ok(bases.items.some((b) => b.name === "Sapphire Ring"));
  // One kind of base, highest level first
  const es = await call("pob_find_items", { kind: "base", slot: "Body Armour", sub_type: "Energy Shield", limit: 5 });
  assert.ok(es.items.length === 5 && es.items.every((b) => b.sub_type === "Energy Shield") && es.sub_types?.["Energy Shield"] === es.total_matches, JSON.stringify(es).slice(0, 300));
  assert.ok(es.items[0].level_requirement >= es.items[4].level_requirement);

  const ru = await call("pob_rank_uniques", { slot: "Weapon 1", limit: 3 });
  assert.ok(!ru.error, ru.error);
  assert.ok(ru.candidates >= 3 && ru.evaluated === ru.candidates, JSON.stringify(ru).slice(0, 300));
  const top = ru.best_that_keep_constraints[0];
  assert.ok(top.objective_value > ru.base_value);
  assert.match(ru.verdict, new RegExp(`Best unique that keeps your constraints: ${top.name.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}`));
  assert.deepEqual((await call("pob_summary")).key_stats, start.key_stats, "rank_uniques must not change the build");
  // A wand build gets wands; any_weapon_type ranks the other weapons too
  assert.match(ru.note, /Only Wands are ranked/);
  const ruAny = await call("pob_rank_uniques", { slot: "Weapon 1", limit: 1, any_weapon_type: true, time_budget_s: 30 });
  assert.ok(ruAny.candidates > ru.candidates, `${ruAny.candidates} vs ${ru.candidates}`);

  const rm = await call("pob_rank_mods", { slot: "Weapon 1", limit: 4 });
  assert.ok(!rm.error, rm.error);
  assert.ok(rm.mod_groups > 5 && rm.results[0].gain > 0, JSON.stringify(rm).slice(0, 300));
  assert.match(rm.tested_on, /current item: Old Wand/);
  const gsw = await call("pob_gear_score", { slots: ["Weapon 1"], league: "Some League" });
  assert.ok(!gsw.error && gsw.results[0]?.slot === "Weapon 1" && gsw.results[0].affixes.length > 0 && gsw.results[0].perfect.objective_gain_pct > 0, JSON.stringify(gsw).slice(0, 400));
  // A trade search link for a better copy: the same base, the cast speed affix weighted by its worth per point
  assert.ok(gsw.results[0].trade_search.startsWith("https://www.pathofexile.com/trade2/search/poe2/Some%20League/"), gsw.results[0].trade_search);
  const q = decodeSearch(gsw.results[0].trade_search);
  assert.equal(q.type, undefined, "the site finds nothing when a search names a base");
  assert.equal(q.filters.type_filters.filters.category.option, "weapon.wand");
  const wg = q.stats.find((g) => g.type === "weight");
  assert.ok(wg.filters.length > 0 && wg.filters.every((f) => /^(explicit\.stat_\d+|pseudo\.pseudo_\w+)$/.test(f.id) && f.value.weight > 0) && wg.value.min > 0, JSON.stringify(q));
  // The wand's own cast speed mod is replaced by a better tier, not stacked with it
  const rmAll = await call("pob_rank_mods", { slot: "Weapon 1", limit: 60 });
  const sd = rmAll.results.find((r) => /increased Cast Speed$/.test(r.text));
  assert.equal(sd?.replaces, "10% increased Cast Speed", JSON.stringify(sd));
  assert.equal(rmAll.current_affixes.suffixes, 1);

  const ids = rm.results.slice(0, 2).map((r) => r.id);
  const crafted = await call("pob_craft_item", { base: "Withered Wand", mods: ids, roll: 1, name: "Ideal Wand" });
  assert.ok(!crafted.error, crafted.error);
  assert.equal(crafted.prefixes.length + crafted.suffixes.length, 2);
  assert.match((await call("pob_craft_item", { base: "Not A Base", mods: ["life"] })).error, /Unknown base type/);
  assert.match((await call("pob_craft_item", { base: "Withered Wand", mods: [ids[0], ids[0]] })).error, /same group/);
  assert.match((await call("pob_craft_item", { base: "Withered Wand", mods: ["to Strength and Dexterity and teleport"] })).error, /No affix matching/);
  // Any tier by its id: a lower one gives the minimum of a trade search
  const topId = ids.find((id) => /[2-9]$/.test(id));
  const lowId = topId.replace(/\d+$/, "1");
  const low = await call("pob_craft_item", { base: "Withered Wand", mods: [lowId] });
  assert.ok(!low.error, low.error);
  assert.equal([...low.prefixes, ...low.suffixes][0].id, lowId);
  assert.ok([...low.prefixes, ...low.suffixes][0].tier_level < [...crafted.prefixes, ...crafted.suffixes].find((m) => m.id === topId).tier_level, JSON.stringify([low, crafted]));

  const cg = await call("pob_compare_gear", { candidates: [
    { label: "crafted", item_text: crafted.item_text },
    { label: "unique", unique: top.name, slot: "Weapon 1" },
  ] });
  assert.ok(!cg.error, cg.error);
  assert.equal(cg.results[1].objective_value, top.objective_value, "the same unique gives the same number in both tools");
  assert.ok(cg.results[0].objective_value > ru.base_value);
  const ap = await call("pob_apply", { equip: { unique: top.name, slot: "Weapon 1" } });
  assert.equal(ap.key_stats[ru.objective], top.objective_value, "rank_uniques must predict exactly what equipping gives");
  assert.match((await call("pob_apply", { equip: { unique: "No Such Unique" } })).error, /Unknown unique/);
  // Every tier of a mod group, for trade minimums; a hybrid found by its two parts
  const tiered = await call("pob_rank_mods", { slot: "Weapon 1", limit: 1, show_tiers: true });
  assert.ok(tiered.results[0].all_tiers?.length >= 1 && tiered.results[0].all_tiers[0].tier_level === tiered.results[0].tier_level, JSON.stringify(tiered.results[0]).slice(0, 400));
  const hybrid = await call("pob_craft_item", { base: "Sleek Jacket", mods: ["Evasion Rating / maximum Energy Shield"] });
  assert.ok(!hybrid.error && /Evasion Rating \/ .*maximum Energy Shield/.test(hybrid.prefixes[0].text), hybrid.error || JSON.stringify(hybrid.prefixes));
  // A ring with 3 prefixes: a prefix ranked for it says what it gives in place of the weakest one
  const ring = await call("pob_craft_item", { base: "Iron Ring", mods: ["to maximum Life", "to maximum Mana", "to Accuracy Rating"] });
  assert.ok(!ring.error && ring.prefixes.length === 3, ring.error || JSON.stringify(ring.prefixes));
  // Its trade link: the same base, each affix at least this roll (life as a total)
  const rq = decodeSearch(ring.trade_search);
  assert.ok(ring.trade_search.startsWith("https://www.pathofexile.com/trade2/search/poe2/Some%20League/"), "the league given once is remembered");
  assert.equal(rq.type, undefined);
  assert.equal(rq.filters.type_filters.filters.category.option, "accessory.ring");
  // The other site on request, remembered by every tool that gives links
  const ts2 = await call("pob_trade_search", { slot: "Weapon 1", site: "pathofexile2.com" });
  assert.ok(ts2.result?.trade_search?.startsWith("https://pathofexile2.com/trade/search/poe2/Some%20League/"), ts2.error ?? ts2.result?.trade_search);
  assert.ok((await call("pob_craft_item", { base: "Iron Ring", mods: ["to maximum Life"] })).trade_search.startsWith("https://pathofexile2.com/"));
  await call("pob_trade_search", { slot: "Weapon 1", site: "pathofexile.com" });
  const life = Number(ring.item_text.match(/\+(\d+) to maximum Life/)[1]);
  assert.ok(rq.stats[0].filters.some((f) => f.id === "pseudo.pseudo_total_life" && f.value.min === life), JSON.stringify(rq.stats));
  assert.equal(rq.stats[0].filters.filter((f) => !f.id.startsWith("implicit.")).length, 3);
  assert.ok(!(await call("pob_apply", { equip: { item_text: ring.item_text, slot: "Ring 1" } })).error);
  const rr = await call("pob_rank_mods", { slot: "Ring 1", objective: "Life", limit: 40 });
  const full = rr.results.filter((r) => r.no_free_affix);
  assert.ok(full.length > 0 && full.every((r) => r.type === "Prefix" && r.instead_of_weakest), JSON.stringify(full).slice(0, 400));
  assert.ok(!/maximum Life/.test(full[0].instead_of_weakest.drops), "the Life prefix is not the weakest for a Life objective");
  // The game shows one line per stat: 94% Energy Shield here is a pure prefix plus the hybrid that gives the Stun Threshold.
  // The boots are full (3 prefixes, 3 suffixes, 20% rarity being an older tier), and dropping the hybrid keeps the pure part.
  const boots = "Rarity: RARE\nOld Boots\nLuxurious Slippers\nItem Level: 81\n30% increased Movement Speed\n94% increased Energy Shield\n20% increased Rarity of Items found\n+29 to Intelligence\n+38% to Cold Resistance\n+8 to Stun Threshold";
  assert.ok(!(await call("pob_apply", { equip: { item_text: boots, slot: "Boots" } })).error);
  const keep = (await call("pob_summary")).key_stats;
  const rb = await call("pob_rank_mods", { slot: "Boots", objective: "EnergyShield", limit: 40 });
  assert.equal(rb.current_affixes.prefixes, 3, JSON.stringify(rb.current_affixes));
  assert.equal(rb.current_affixes.suffixes, 3, JSON.stringify(rb.current_affixes));
  assert.ok(!rb.current_affixes.unrecognised && rb.current_affixes.affixes.filter((x) => /shared line/.test(x)).length === 2, JSON.stringify(rb.current_affixes));
  for (const r of rb.results.filter((x) => x.instead_of_weakest)) assert.ok(!/Movement Speed/.test(r.instead_of_weakest.drops), `movement speed dropped for ${r.id}`);
  // Replacing the pure Energy Shield tier keeps the hybrid's share: the gain of the best pure tier is small, not a loss
  const pure = rb.results.find((x) => /^LocalIncreasedEnergyShieldPercent/.test(x.id));
  assert.ok(pure && /increased Energy Shield/.test(pure.replaces) && pure.gain >= 0, JSON.stringify(pure));
  assert.deepEqual((await call("pob_summary")).key_stats, keep, "rank_mods changed the build");
});

test("passive respec and two-handed weapons: plans match real changes, the build stays intact", async () => {
  await call("pob_new_build", { class: "Sorceress", level: 90, name: "lot3" });
  await call("pob_apply", { add_skill: "Fireball 20/0  1", main_skill: 1, equip: [
    { item_text: "Rarity: RARE\nOld Wand\nWithered Wand\n20% increased Spell Damage" },
    { item_text: "Rarity: RARE\nBig Focus\nTwig Focus\n+200 to maximum Energy Shield", slot: "Weapon 2" },
  ] });
  const start = await call("pob_summary");

  // A two-handed weapon takes the focus off: the simulation must say so, like a real equip
  const staff = (await call("pob_find_items", { kind: "base", query: "quarterstaff", limit: 1 })).items[0].name;
  const st = `Rarity: RARE\nTest Staff\n${staff}\n50% increased Spell Damage`;
  const cg = await call("pob_compare_gear", { candidates: [{ label: "staff", item_text: st }], constraints: { res_cap: false } });
  assert.equal(cg.results[0].changes.EnergyShield?.after, 0, JSON.stringify(cg.results[0].changes));
  const wiStaff = await call("pob_what_if", { scenarios: [{ label: "staff", equip: { item_text: st } }] });
  assert.equal(wiStaff.results[0].changes.EnergyShield?.after, 0, "a one-item what-if also takes the focus off");

  // A what-if with several items equipped at once predicts exactly what equipping them gives
  const ring = "Rarity: RARE\nRes Ring\nSapphire Ring\n+30% to Cold Resistance\n+40 to maximum Life";
  const combo = await call("pob_what_if", { scenarios: [{ label: "staff+ring", equip: [{ item_text: st }, { item_text: ring, slot: "Ring 1" }] }] });
  assert.ok(!combo.results[0].error, combo.results[0].error);
  assert.deepEqual((await call("pob_summary")).key_stats, start.key_stats);
  const realCombo = await call("pob_apply", { equip: [{ item_text: st }, { item_text: ring, slot: "Ring 1" }] });
  for (const [k, ch] of Object.entries(combo.results[0].changes)) if (typeof ch.after === "number" && k in realCombo.key_stats) assert.equal(realCombo.key_stats[k], ch.after, k);
  await call("pob_new_build", { class: "Sorceress", level: 90, name: "lot3b" });
  await call("pob_apply", { add_skill: "Fireball 20/0  1", main_skill: 1, equip: [
    { item_text: "Rarity: RARE\nOld Wand\nWithered Wand\n20% increased Spell Damage" },
    { item_text: "Rarity: RARE\nBig Focus\nTwig Focus\n+200 to maximum Energy Shield", slot: "Weapon 2" },
  ] });

  // Spend new points, then respec: predictions equal the applied tree, nothing changes before apply
  const ex = await call("pob_optimize_tree", { extra_points: 6 });
  assert.ok(!ex.error, ex.error);
  assert.ok(ex.points_spent === 6 && ex.gain > 0 && ex.add.length === 6, JSON.stringify(ex).slice(0, 400));
  assert.deepEqual((await call("pob_summary")).key_stats, start.key_stats);
  // The plan replays exactly in a what-if, alone or chained through its own nodes, and with a gem on top
  const wp = await call("pob_what_if", { scenarios: [
    { label: "plan", tree_plan: ex.plan_id },
    { label: "same nodes", allocate: ex.add.map((n) => n.id) },
    { label: "plan + gem", tree_plan: ex.plan_id, gems: [{ group: 1, add: "Fire Penetration II" }] },
  ] });
  assert.equal(wp.results[0].changes[ex.objective].after, ex.after);
  assert.equal(wp.results[0].passive_points, 6);
  assert.equal(wp.results[1].passive_points, 6, "allocating the plan's nodes in a list costs the same points");
  assert.ok(wp.results[2].changes[ex.objective].after > ex.after);
  const ap = await call("pob_apply", { tree_plan: ex.plan_id });
  assert.equal(ap.key_stats[ex.objective], ex.after);
  // Asked to free more points than the tree can give: the plan says why it stopped
  const many = await call("pob_optimize_tree", { remove_points: 40 });
  assert.ok(!many.error && many.stopped?.some((r) => /^Freed \d+ of 40 points/.test(r)), JSON.stringify(many).slice(0, 400));
  // A respec planned around an item counts the item from the start, and leaves the build as it was
  const eq = await call("pob_optimize_tree", { extra_points: 2, objective: "Life", equip: { item_text: "Rarity: RARE\nLife Ring\nIron Ring\n+80 to maximum Life", slot: "Ring 1" } });
  assert.ok(!eq.error && eq.equipped?.length === 1 && eq.before > ap.key_stats.Life, JSON.stringify(eq).slice(0, 400));
  assert.equal((await call("pob_summary")).key_stats.Life, ap.key_stats.Life);
  for (const [k, c] of Object.entries(wp.results[0].changes)) assert.equal(c.after, stat(ap.key_stats, k, c.after), `what-if of the plan and apply differ on ${k}`);
  assert.match((await call("pob_apply", { tree_plan: ex.plan_id })).error, /tree changed/);
  const rs = await call("pob_optimize_tree", { remove_points: 3, extra_points: 2 });
  assert.ok(!rs.error && rs.after >= rs.before, JSON.stringify(rs).slice(0, 400));
  // Switching an allocated attribute node costs no point: the what-if matches the real change, and the build stays intact
  const nearAttr = (await call("pob_search_tree", { query: "", limit: 300 })).nodes.find((n) => n.attribute_choice && n.path_cost === 1);
  assert.ok(nearAttr, "an attribute node is next to the tree");
  const lifeAttr = (await call("pob_summary")).key_stats.Life;
  assert.ok(!(await call("pob_apply", { allocate: [nearAttr.id], attribute: "str" })).error);
  const attrNode = (await call("pob_search_tree", { query: "", allocated_only: true, limit: 300 })).nodes.find((n) => n.id === nearAttr.id);
  {
    const to = /Intelligence/.test(attrNode.name) ? "dex" : "int";
    const before = (await call("pob_summary")).key_stats;
    const sw = await call("pob_what_if", { scenarios: [{ label: "switch", switch_attributes: { [attrNode.id]: to } }] });
    assert.ok(!sw.results[0].error && sw.results[0].nodes_added?.some((x) => /^switched /.test(x)), JSON.stringify(sw.results[0]).slice(0, 300));
    assert.deepEqual((await call("pob_summary")).key_stats, before, "what_if switch_attributes changed the build");
    const swa = await call("pob_apply", { switch_attributes: { [attrNode.id]: to } });
    assert.ok(!swa.error && swa.done.some((x) => /^switched /.test(x)), JSON.stringify(swa).slice(0, 300));
    for (const [k, c] of Object.entries(sw.results[0].changes || {})) assert.equal(c.after, stat(swa.key_stats, k, c.after), `switch what-if and apply differ on ${k}`);
    await call("pob_apply", { switch_attributes: { [attrNode.id]: /Intelligence/.test(attrNode.name) ? "int" : /Dexterity/.test(attrNode.name) ? "dex" : "str" } });
    assert.deepEqual((await call("pob_summary")).key_stats, before, "switching back restores the build");
    await call("pob_apply", { deallocate: [nearAttr.id] });
    assert.equal((await call("pob_summary")).key_stats.Life, lifeAttr);
  }
  assert.match((await call("pob_what_if", { scenarios: [{ switch_attributes: { "1": "str" } }] })).results[0].error ?? "", /Unknown node|not an attribute/);
  // A node the player wants is taken with its path, and the same number of points is freed elsewhere
  const sugL = (await call("pob_suggest_nodes", { max_cost: 4, limit: 10 })).results;
  const want = sugL.find((r) => r.path_ids.length >= 2) || sugL[0];
  const lifeBefore = (await call("pob_summary")).key_stats.Life;
  const fa = await call("pob_optimize_tree", { allocate: [want.id], time_budget_s: 30 });
  assert.ok(!fa.error && fa.allocated?.includes(want.name) && fa.allocate_cost === want.path_ids.length, JSON.stringify(fa).slice(0, 400));
  assert.ok(fa.add.some((n) => n.id === want.id) && (fa.points_freed === fa.allocate_cost || fa.over_budget > 0), JSON.stringify(fa).slice(0, 400));
  assert.equal((await call("pob_summary")).key_stats.Life, lifeBefore, "optimize_tree allocate changed the build");
  // A defensive respec reports the damage it protects, and never takes an avoided node
  const def = await call("pob_optimize_tree", { remove_points: 3, objective: "EnergyShield" });
  assert.ok(!def.error && def.protected?.stat === "CombinedDPS" && def.after >= def.before, JSON.stringify(def).slice(0, 400));
  // Uncapped resistances were broken before the plan: reported as such, not as the plan's fault
  assert.ok(!def.constraints_ok && def.no_new_violations && def.violations?.length && def.violations.every((v) => v.already), JSON.stringify(def.violations));
  // A list of nodes applied gives exactly what the same list gives in a what-if (same order, same paths)
  const ex2 = await call("pob_optimize_tree", { extra_points: 4 });
  const list = ex2.add.map((n) => n.id).reverse();
  const wl = await call("pob_what_if", { scenarios: [{ label: "list", allocate: list }] });
  const al = await call("pob_apply", { allocate: list });
  assert.ok(!al.error, al.error);
  for (const [k, c] of Object.entries(wl.results[0].changes)) assert.equal(stat(al.key_stats, k, c.after), c.after, `apply and what-if of a node list differ on ${k}`);
  assert.equal(al.done.filter((d) => d.startsWith("allocated")).length, wl.results[0].passive_points, JSON.stringify(al.done));
  // Keystones stay allocated unless the search is allowed to remove them
  const ks = (await call("pob_search_tree", { query: "Eldritch Battery", limit: 1 })).nodes[0] ?? (await call("pob_search_tree", { query: "Mind Over Matter", limit: 1 })).nodes[0];
  if (ks?.type === "Keystone") {
    const withKs = await call("pob_apply", { allocate: [ks.id] });
    assert.ok(!withKs.error, withKs.error);
    const keep = await call("pob_optimize_tree", { remove_points: 8, extra_points: 0, objective: "CombinedDPS" });
    assert.ok(!keep.error && !keep.remove.some((n) => n.type === "Keystone") && !keep.keystones_removed, JSON.stringify(keep.remove));
  }
  // More points than the character has: the what-if says so
  await call("pob_apply", { level: 1 });
  const pp = (await call("pob_summary")).passive_points;
  const far = (await call("pob_search_tree", { query: "", limit: 300 })).nodes.find((n) => n.path_cost > Math.max(0, pp.unspent));
  assert.ok(far, JSON.stringify(pp));
  const ob = await call("pob_what_if", { scenarios: [{ label: "over", allocate: [far.id] }] });
  assert.match(ob.results[0].over_budget ?? "", /passive points used, \d+ available at level 1/, JSON.stringify(ob.results[0]));
  // The what-if names every node it takes: the target and its path
  assert.ok(ob.results[0].nodes_added?.includes(far.name) && ob.results[0].nodes_added.length === far.path_cost, JSON.stringify(ob.results[0]));
  await call("pob_apply", { level: 90 });
  // An item the character lacks the Strength for: the what-if says so, and gear tools treat it as a broken constraint
  const maul = { item_text: "Rarity: NORMAL\nAnvil Maul", slot: "Weapon 1" };
  const heavy = await call("pob_what_if", { scenarios: [{ label: "maul", equip: maul }] });
  assert.match(heavy.results[0].unmet_requirements?.[0] ?? "", /^Strength \d+ is under the \d+ an item or gem needs/, JSON.stringify(heavy.results[0]).slice(0, 300));
  const heavyGear = await call("pob_compare_gear", { candidates: [{ label: "maul", ...maul }] });
  assert.ok(heavyGear.results[0].violations?.some((v) => v.stat === "Str"), JSON.stringify(heavyGear.results[0]).slice(0, 300));
  // Typed rune lines count like the runes PoB writes
  const jacket = "Rarity: RARE\nRune Jacket\nSleek Jacket\n+50 to maximum Life";
  const runes = await call("pob_what_if", { scenarios: [
    { label: "plain", equip: { item_text: jacket } },
    { label: "runes", equip: { item_text: jacket.replace("Sleek Jacket\n", "Sleek Jacket\nSockets: S S\nRune: Iron Rune\nRune: Iron Rune\n") } },
  ] });
  const es = (r) => (r.changes.EnergyShield?.after ?? 0) + (r.changes.Evasion?.after ?? 0);
  assert.ok(es(runes.results[1]) > es(runes.results[0]), JSON.stringify(runes.results));
  if (def.add.length) {
    const avoided = await call("pob_optimize_tree", { remove_points: 3, objective: "EnergyShield", avoid: def.add.map((n) => n.id) });
    assert.ok(!avoided.add.some((n) => def.add.some((d) => d.id === n.id)), JSON.stringify(avoided.add));
  }
  assert.match((await call("pob_optimize_tree", {})).error, /remove_points/);
  // A minimum on a name PoB does not output would hold for any plan
  assert.match((await call("pob_optimize_tree", { remove_points: 2, constraints: { min: { Lif: 1 } } })).error ?? "", /not a PoB output/);
  // At a level the player will reach: more points available, the build's own level unchanged
  const lv = (await call("pob_summary")).level;
  const wlv = await call("pob_what_if", { level: Math.min(100, lv + 2), scenarios: [{ label: "none" }] });
  assert.ok(!wlv.error && wlv.level === Math.min(100, lv + 2) && (await call("pob_summary")).level === lv, wlv.error);
  // A cost is better lower: the tools raise their objective, so they refuse it
  assert.match((await call("pob_suggest_nodes", { metric: "ManaPerSecondCost" })).error ?? "", /better lower/);

  // Explanations come from PoB's Calcs tab, for the main skill, enemy side included
  const dps = await call("pob_explain", { stat: "TotalDPS" });
  assert.ok(!dps.error && dps.formula.length >= 2 && dps.related_outputs.AverageHit > 0, JSON.stringify(dps).slice(0, 400));
  assert.ok(dps.effective_multipliers?.[0]?.type === "Fire" && dps.enemy?.type, JSON.stringify(dps.effective_multipliers));
  assert.equal(dps.value, (await call("pob_summary")).key_stats.TotalDPS);
  // "more" multipliers come first, so a limit never cuts them
  const order = { MORE: 1, INC: 2, BASE: 3 };
  const ranks = dps.modifiers.map((m) => order[m.type] ?? 9);
  assert.deepEqual(ranks, [...ranks].sort((x, y) => x - y), JSON.stringify(dps.modifiers.map((m) => m.type)));
  const life = await call("pob_explain", { stat: "Life" });
  assert.ok(life.modifiers.some((m) => m.type === "BASE" && m.value > 0), JSON.stringify(life).slice(0, 400));
  assert.match((await call("pob_explain", { stat: "Lif" })).error, /Close names: .*Life/);
  assert.match((await call("pob_explain", { stat: "TotalDPS", active_skill: 2 })).error, /has 1 active skill/);
  // A modifier name is explained too, a stat PoB shows under another name points to it, and EHP shows its two halves
  const dmg = await call("pob_explain", { stat: "Damage" });
  assert.ok(dmg.kind === "modifier" && dmg.modifiers.some((m) => /^Old Wand/.test(m.from) && m.value === 20), JSON.stringify(dmg).slice(0, 400));
  assert.ok((await call("pob_explain", { stat: "ManaRegen" })).see_also?.includes("ManaRegenRecovery"));
  const ehp = await call("pob_explain", { stat: "TotalEHP" });
  assert.ok(ehp.steps?.TotalNumberOfHits && ehp.related_outputs.totalEnemyDamageIn > 0, JSON.stringify(ehp).slice(0, 400));
});

test("more skill groups than skill slots: the summary says so, and a group can be turned off in a what-if", async () => {
  await call("pob_new_build", { class: "Sorceress", level: 90, name: "slots" });
  await call("pob_apply", { add_skill: "Fireball 20/0  1", main_skill: 1 });
  const spells = ["Frostbolt", "Spark", "Flame Wall", "Ice Nova", "Arc", "Firestorm", "Lightning Warp", "Frost Wall", "Snap"];
  for (const name of spells) await call("pob_apply", { add_skill: `${name} 20/0  1` });
  const sum = await call("pob_summary");
  const slots = sum.checks.find((c) => /skill slots/.test(c));
  assert.ok(slots && /^PoB counts 10 skill groups/.test(slots) && /1 Fireball/.test(slots), slots ?? JSON.stringify(sum.checks).slice(0, 400));
  const wi = await call("pob_what_if", { scenarios: [{ label: "off", gems: [{ group: 2, enabled: false }] }, { label: "main", gems: [{ group: 1, enabled: false }] }] });
  assert.ok(!wi.results[0].error, wi.results[0].error);
  assert.match(wi.results[1].error ?? "", /main skill/);
  // A forced enemy state hides what a group turned off was doing
  const forced = await call("pob_what_if", { config: { conditionEnemyShocked: true }, scenarios: [{ gems: [{ group: 3, enabled: false }] }] });
  assert.match((forced.results[0].forced_by_config ?? []).join(" "), /Group 3 can make the enemy Shocked/, JSON.stringify(forced.results[0]).slice(0, 300));
  // Against a boss, supports that need enemies to die come after the others
  const sg = await call("pob_suggest_gems", { group: 1, limit: 30 });
  assert.ok(!sg.error, sg.error);
  const firstKill = sg.results.findIndex((r) => r.needs_kills);
  if (firstKill >= 0) {
    assert.ok(sg.results.slice(firstKill).every((r) => r.needs_kills), sg.results.map((r) => r.name).join(", "));
    assert.match(sg.kills_note ?? "", /listed last/);
  }
  assert.deepEqual((await call("pob_summary")).key_stats, sum.key_stats, "group toggles changed the build");
  const sk = await call("pob_get_skills");
  const groups = Array.isArray(sk) ? sk : sk.groups;
  assert.equal(groups[1].enabled, true, "group 2 is enabled again");
  // Critical hits that ignore a resistance: explain says the formula shown is the non-critical one
  const eq = await call("pob_apply", { equip: { unique: "Choir of the Storm" } });
  assert.ok(!eq.error, eq.error);
  const ex = await call("pob_explain", { stat: "AverageHit", group: 3 });
  const lt = (ex.effective_multipliers || []).find((e) => e.type === "Lightning");
  assert.match(lt?.crits ?? "", /Critical hits ignore/, JSON.stringify(ex.effective_multipliers ?? ex.error).slice(0, 400));
});

test("anoints and runes are ranked on the equipped item; the best anoint matches a real equip", async () => {
  await call("pob_new_build", { class: "Sorceress", level: 90, name: "augments" });
  const amulet = "Rarity: RARE\nTest Amulet\nGold Amulet\n+30 to maximum Life";
  await call("pob_apply", { add_skill: "Fireball 20/0  1", main_skill: 1, equip: { slot: "Amulet", item_text: amulet } });
  await call("pob_apply", { equip: { item_text: "Rarity: RARE\nSocket Robe\nRevered Vestments\nSockets: S S\n+20 to maximum Life" } });
  const before = (await call("pob_summary")).key_stats;
  const an = await call("pob_rank_mods", { slot: "Amulet", kind: "anoints", objective: "CombinedDPS", limit: 3 });
  // Some tree versions have no anoint data yet (PoB's own Anoint list is empty): the tool says so
  if (!/lists no anointable notables/.test(an.error ?? "")) {
    const best = an.best_that_keep_constraints?.[0];
    assert.ok(!an.error && an.evaluated > 100 && best?.objective_gain_pct > 0, JSON.stringify(an).slice(0, 400));
    const wi = await call("pob_what_if", { scenarios: [{ equip: { slot: "Amulet", item_text: amulet.replace("Gold Amulet", `Gold Amulet\nAllocates ${best.name}`) } }] });
    assert.ok(Math.abs(wi.results[0].changes.CombinedDPS.after - best.objective_value) < 0.05, `anoint ranking predicts a real equip: ${JSON.stringify(wi.results[0].changes.CombinedDPS)} vs ${best.objective_value}`);
  }
  const ru = await call("pob_rank_mods", { slot: "Body Armour", kind: "runes", objective: "Life", limit: 3 });
  assert.ok(!ru.error && ru.sockets === 2 && ru.candidates > 0, JSON.stringify(ru).slice(0, 400));
  assert.match(ru.best_that_keep_constraints[0].effect, /maximum Life/i, JSON.stringify(ru.best_that_keep_constraints[0]));
  assert.ok(ru.best_that_keep_constraints[0].objective_gain_pct > 0);
  assert.match((await call("pob_rank_mods", { slot: "Body Armour", kind: "runes", socket: 3 })).error ?? "", /2 rune sockets/);
  assert.match((await call("pob_rank_mods", { slot: "Body Armour", kind: "anoints" })).error ?? "", /cannot be anointed/);
  assert.deepEqual((await call("pob_summary")).key_stats, before, "ranking anoints and runes leaves the build as it was");
  // A soul core "Limited to: 1": two worn are flagged, and one worn is not ranked for the other socket
  if (await pobSince(24)) {
    const core = "Atziri's Soul Core of Vitality";
    const robe = (n) => `Rarity: RARE\nSocket Robe\nRevered Vestments\nSockets: S S\n${`Rune: ${core}\n`.repeat(n)}+20 to maximum Life`;
    const two = await call("pob_what_if", { scenarios: [{ equip: { item_text: robe(2) } }] });
    assert.deepEqual(two.results[0].runes_over_limit, [`${core}: 2 worn, limited to 1`], JSON.stringify(two.results?.[0] ?? two).slice(0, 300));
    await call("pob_apply", { equip: { item_text: robe(1) } });
    const ru2 = await call("pob_rank_mods", { slot: "Body Armour", kind: "runes", socket: 2, objective: "Life", limit: 40 });
    assert.ok(ru2.not_ranked_limit_reached?.some((x) => x.startsWith(core)), JSON.stringify(ru2).slice(0, 300));
    assert.ok(![...ru2.best_that_keep_constraints, ...ru2.stronger_but_break_constraints].some((r) => r.name === core));
  }
});

test("weapon set passives: counted as PoB does, each set computed, the plan for free points matches a real allocation", async () => {
  await call("pob_load_build", { file: path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), name: "weapon sets" });
  const used0 = (await call("pob_summary")).passive_points.used;
  const ap = await call("pob_apply", { allocate: [22873], weapon_set: 1 });
  assert.ok(ap.done.some((d) => /Elemental Penetration \(22873\).*weapon set 1/.test(d)), JSON.stringify(ap.done));
  const sum = await call("pob_summary");
  assert.equal(sum.passive_points.used, used0 + 2, "one point pays for a node on each set: 2 nodes on set 1 cost 2 points");
  assert.ok(sum.checks.some((c) => /Weapon set 2 has 2 free passives/.test(c)), JSON.stringify(sum.checks).slice(0, 800));
  const ws = await call("pob_weapon_sets", { time_budget_s: 40 });
  const [s1, s2] = ws.sets;
  assert.deepEqual([s1.passives_used, s1.free_passives, s2.passives_used, s2.free_passives], [2, 0, 0, 2], JSON.stringify(ws).slice(0, 600));
  assert.ok(s1.nodes.find((n) => n.id === 7777).worth_pct > 0, "Breaking Point is worth something on set 1");
  assert.ok(s1.stats.CombinedDPS > s2.stats.CombinedDPS, "set 1 has the weapon and the set 1 nodes");
  assert.ok(s2.plan && s2.plan.gain_pct > 0 && s2.plan.allocate.length > 0, JSON.stringify(s2).slice(0, 600));
  assert.deepEqual((await call("pob_summary")).key_stats, sum.key_stats, "the audit leaves the build as it was");
  // The plan, allocated for real on set 2, gives what it said (with set 2 active)
  await call("pob_apply", { allocate: s2.plan.allocate, weapon_set: 2 });
  const ws2 = await call("pob_weapon_sets", { spend: false });
  assert.deepEqual([ws2.sets[1].passives_used, ws2.sets[1].free_passives], [s2.plan.nodes.reduce((t, n) => t + n.cost, 0), 0]);
  assert.ok(Math.abs(ws2.sets[1].stats.CombinedDPS - s2.plan.changes.CombinedDPS.after) < 0.05, `${ws2.sets[1].stats.CombinedDPS} vs ${s2.plan.changes.CombinedDPS.after}`);
  assert.equal((await call("pob_summary")).passive_points.used, used0 + 2, "set 2 nodes up to set 1's count cost no point");
  assert.match((await call("pob_apply", { allocate: [15969], weapon_set: 3 })).error ?? "", /weapon_set|less than or equal/);
});

test("a passive that carries weapon set nodes takes them with it, and a respec counts them", async () => {
  await call("pob_load_build", { file: path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), name: "carried" });
  // 26739 holds Breaking Point (7777) and Elemental Penetration (22873): PoB drops them with it but does not list them
  await call("pob_apply", { allocate: [22873], weapon_set: 1 });
  for (const n of [1, 2, 4]) {
    const plan = await call("pob_optimize_tree", { remove_points: n, time_budget_s: 20 });
    assert.ok(!plan.error && (plan.remove ?? []).length <= n, `remove_points ${n} refunds ${JSON.stringify(plan.error ?? plan.remove?.map((x) => x.id))}`);
  }
  const what = (await call("pob_what_if", { scenarios: [{ deallocate: [26739] }] })).results[0].changes.CombinedDPS;
  const real = await call("pob_apply", { deallocate: [26739] });
  assert.ok(real.done.some((d) => /7777/.test(d)) && real.done.some((d) => /22873/.test(d)), JSON.stringify(real.done));
  assert.ok(Math.abs(what.after - real.changes.CombinedDPS.after) < 0.05, `${what.after} predicted, ${real.changes.CombinedDPS.after} in PoB`);
});

test("a radius jewel is computed in every socket; rows match a real equip, moving an equipped one too", async () => {
  await call("pob_load_build", { file: path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), name: "jewels" });
  const jewel = "Rarity: MAGIC\nBlasting Time-Lost Sapphire\nTime-Lost Sapphire\nRadius: Medium\nSmall Passive Skills in Radius also grant 2% increased Spell Damage\nNotable Passive Skills in Radius also grant 3% increased Area of Effect";
  const before = (await call("pob_summary")).key_stats;
  const js = await call("pob_jewel_sockets", { item_text: jewel, objective: "CombinedDPS" });
  assert.equal(js.radius, "Medium");
  const best = js.allocated_sockets[0];
  assert.ok(best && best.objective_gain_pct > 0 && best.allocated_in_radius > 0, JSON.stringify(js).slice(0, 600));
  assert.ok((js.other_sockets ?? []).every((r) => r.points > 0 && !r.allocated));
  // Same number as a real equip (PoB's radius cache must not drop a node on the first calc)
  const wi = await call("pob_what_if", { scenarios: [{ equip: { slot: `Jewel ${best.socket}`, item_text: jewel } }] });
  assert.equal(wi.results[0].changes.CombinedDPS.pct, best.objective_gain_pct);
  assert.deepEqual((await call("pob_summary")).key_stats, before, "ranking sockets leaves the build as it was");
  await call("pob_apply", { equip: { slot: `Jewel ${best.socket}`, item_text: jewel } });
  const mv = await call("pob_jewel_sockets", { socket: best.socket, objective: "CombinedDPS" });
  const cur = mv.allocated_sockets.find((r) => r.current);
  assert.ok(cur && cur.socket === best.socket && cur.objective_gain_pct === 0, JSON.stringify(mv.allocated_sockets).slice(0, 400));
  assert.match((await call("pob_jewel_sockets", { item_text: "Rarity: RARE\nTest Ring\nRuby Ring\n+30 to maximum Life" })).error ?? "", /not a jewel/);
  await call("pob_undo");
});

// "Magnitude of Damaging Ailments you inflict with Critical Hits": what each tool says it is worth, at the build's own critical
// hit chance (about 10%) and when every hit is critical
const CRIT_AILMENT = "20% increased Magnitude of Damaging Ailments you inflict with Critical Hits";
async function critAilmentWorth(server) {
  const ask = (name, args) => call(name, args, server);
  await ask("pob_load_build", { file: path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), name: "critical ailments" });
  const before = (await ask("pob_summary")).key_stats;
  const jewel = (line, base = "Sapphire") => `Rarity: RARE\nTest Jewel\n${base}\nItem Level: 82\nImplicits: 0\n${line}`;
  const line = jewel(CRIT_AILMENT), anyHit = jewel(CRIT_AILMENT.replace(" with Critical Hits", ""));
  const timeLost = jewel(`Radius: Large\nNotable Passive Skills in Radius also grant ${CRIT_AILMENT.replace("20%", "10%")}`, "Time-Lost Sapphire");
  const equip = (item_text) => ({ equip: { slot: "Jewel 7960", item_text } });
  const at = {};
  for (const [name, customMods] of [["low", ""], ["high", "Your Hits are always Critical Hits"]]) {
    const config = { customMods };
    const wi = await ask("pob_what_if", { config, scenarios: [equip(line), equip(anyHit), equip(timeLost)] });
    assert.ok(!wi.error, wi.error);
    const cg = await ask("pob_compare_gear", { config, candidates: [line, anyHit, timeLost].map((item_text) => ({ item_text, slot: "Jewel 7960" })), objective: "IgniteDPS" });
    assert.ok(!cg.error, cg.error);
    const rm = await ask("pob_rank_mods", { config, slot: "Jewel 7960", base: "Sapphire", objective: "IgniteDPS", limit: 40 });
    at[name] = { crit: wi.base.CritChance, wi, cg, rm, affix: rm.results.find((x) => x.id === "JewelCriticalAilmentEffect") };
  }
  const sn = await ask("pob_suggest_nodes", { metric: "IgniteDPS", max_cost: 5, limit: 30 });
  const craft = await ask("pob_craft_item", { base: "Sapphire", mods: ["JewelCriticalAilmentEffect"] });
  assert.deepEqual((await ask("pob_summary")).key_stats, before, "measuring the line leaves the build as it was");
  // On the build: what the jewel is worth, and what the summary says about it
  await ask("pob_apply", equip(line));
  const worth = await ask("pob_worth", { objective: "IgniteDPS", limit: 40 });
  const score = await ask("pob_gear_score", { slots: ["Jewel 7960"], objective: "IgniteDPS" });
  const { checks } = await ask("pob_summary");
  await ask("pob_undo");
  const node = sn.results.find((x) => x.id === 5284 || x.id === 57178);
  assert.ok(at.low.affix && at.high.affix && node && !worth.error && !score.error, JSON.stringify({ worth: worth.error, score: score.error, node }));
  return { ...at, node, craft, worth, score, checks, jewelWorth: worth.worth_most.find((x) => x.where === "Jewel 7960"), affixWorth: score.results[0].affixes[0],
    warnings: [at.low.wi, at.low.cg, at.low.rm, sn, craft, worth, score].map((r) => r.crit_only_warning) };
}
const ignite = (r, real) => (real ? r.crit_only.changes : r.changes).IgniteDPS.pct;
// Right: the line is worth less than the same one without its condition, by the part critical hits make
const pobCountsItRight = (r) => ignite(r.low.wi.results[0]) < 0.9 * ignite(r.low.wi.results[1]);
let critReal;

test("ailment lines 'with Critical Hits' are counted for critical hits only, and the answer says so", async () => {
  const r = critReal = await critAilmentWorth();
  const { low, high } = r;
  assert.ok(low.crit > 5 && low.crit < 20 && high.crit === 100, `${low.crit} / ${high.crit}`);
  // Every hit is critical: the line is worth as much as the one without the condition, and there is nothing to say
  for (const x of [high.wi, high.cg, high.rm]) assert.equal(x.crit_only_warning, undefined);
  assert.ok(!JSON.stringify([high.wi, high.cg, high.rm]).includes("crit_only"));
  assert.equal(ignite(high.wi.results[0]), ignite(high.wi.results[1]));
  assert.equal(high.cg.results.length, 3);
  if (pobCountsItRight(r)) return assert.deepEqual(r.warnings.filter(Boolean), [], "PoB counts the line right: no warning left");
  // 10% critical hit chance: every tool warns, with that chance (the passives' path adds some) and the part critical hits make
  for (const w of r.warnings) assert.match(w ?? "", /has a [\d.]+% critical hit chance and critical hits make about \d+% of its Ignite damage/);
  assert.ok(low.wi.crit_only_warning.includes(`has a ${low.crit}% critical hit chance`), low.wi.crit_only_warning);
  const [own, any, lost] = low.wi.results;
  const part = own.crit_only.ailment_damage_from_crits_pct.Ignite / 100;
  assert.ok(part > low.crit / 100 && part < 0.5, `part ${part}`);
  assert.equal(any.crit_only, undefined, "a line without the condition is PoB's number");
  // 'changes' stays what PoB shows; crit_only has the real gain
  assert.ok(Math.abs(ignite(own, true) - ignite(own) * part) < 0.1, `${ignite(own, true)} / ${ignite(own)} x ${part}`);
  assert.ok(lost.crit_only.changes.IgniteDPS.pct < ignite(lost) * 0.5, "the Time-Lost version too");
  // Rankings follow the real gain and keep PoB's next to it
  const gain = (i) => low.cg.results.find((x) => x.changes.IgniteDPS.pct === ignite(low.wi.results[i], i !== 1));
  assert.ok(gain(0) && gain(1) && gain(2), JSON.stringify(low.cg.results.map((x) => [x.objective_gain_pct, x.crit_only])));
  assert.equal(gain(0).crit_only.pob_gain_pct, ignite(own));
  assert.ok(low.affix.gain_pct < low.affix.crit_only.pob_gain_pct * 0.5 && low.affix.crit_only.crit_chance === low.crit);
  const sorted = low.rm.results.map((x) => x.gain_pct);
  assert.deepEqual(sorted, [...sorted].sort((a, b) => b - a));
  assert.ok(r.node.crit_only.pob_gain_pct > r.node.gain_pct);
  for (const x of [r.jewelWorth, r.affixWorth]) assert.ok(x.worth_pct > 0 && x.worth_pct < x.crit_only.pob_worth_pct * 0.5, JSON.stringify(x));
  assert.ok(r.checks.some((c) => /ailment lines 'with Critical Hits'.*shows too much: IgniteDPS/.test(c)), JSON.stringify(r.checks));
});

test("the warning on critical ailment lines goes away with a PoB that counts them right", async (t) => {
  const s = await call("pob_status");
  if (!critReal || pobCountsItRight(critReal)) return t.skip("the PoB under test counts them right already");
  // The same PoB with its calculation repaired: the crit condition applies to the critical hits' part of the ailment
  const dir = path.join(buildsDir, "pob-repaired");
  fs.cpSync(s.pob_dir, dir, { recursive: true, filter: (f) => fs.statSync(f).isDirectory() ? !/[\\/](\.git|Update|Assets|Export|spec|tests|docs)$/.test(f) : /\.(lua|dll)$|manifest\.xml$/.test(f) });
  const file = [path.join(dir, "src"), dir].map((d) => path.join(d, "Modules", "CalcOffence.lua")).find((f) => fs.existsSync(f));
  const lua = fs.readFileSync(file, "utf8"), sum = 'globalOutput[ailment .. "MagnitudeEffect"] = calcLib.mod(skillModList, dotCfg, "AilmentMagnitude")';
  if (lua.split(sum).length !== 2) return t.skip("PoB's calculation is written another way");
  fs.writeFileSync(file, lua.replace(sum, () => `local hitCfg = setmetatable({ skillCond = setmetatable({ CriticalStrike = false }, { __index = dotCfg.skillCond }) }, { __index = dotCfg })
			globalOutput[ailment .. "MagnitudeEffect"] = calcLib.mod(skillModList, hitCfg, "AilmentMagnitude")
			local critScale = calcLib.mod(skillModList, dotCfg, "AilmentMagnitude") / globalOutput[ailment .. "MagnitudeEffect"]
			critMin, critMax, critAvg = critMin * critScale, critMax * critScale, critAvg * critScale`));
  const server = await startServer({ POB_MCP_POB_DIR: dir });
  try {
    const r = await critAilmentWorth(server);
    assert.ok(pobCountsItRight(r), "the repair works");
    assert.deepEqual(r.warnings.filter(Boolean), []);
    assert.ok(!JSON.stringify(r).includes("crit_only") && !r.checks.some((c) => /with Critical Hits/.test(c)), "nothing about it is left in the answers");
    // And the gains this server works out from PoB's numbers are those of the repaired PoB
    const near = (a, b, what) => assert.ok(Math.abs(a - b) <= 0.02 + 0.005 * Math.abs(b), `${what}: ${a} here, ${b} in the repaired PoB`);
    for (const i of [0, 2]) near(ignite(critReal.low.wi.results[i], true), ignite(r.low.wi.results[i]), `what_if ${i}`);
    near(critReal.low.affix.gain_pct, r.low.affix.gain_pct, "rank_mods");
    near(critReal.node.gain_pct, r.node.gain_pct, "suggest_nodes");
    assert.deepEqual(r.high.rm.results.map((x) => [x.id, x.gain_pct]), critReal.high.rm.results.map((x) => [x.id, x.gain_pct]));
  } finally { await server.close(); }
});

test("worth: each piece taken out alone, numbers match a real removal, the build stays intact", async () => {
  await call("pob_load_build", { file: path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), name: "worth" });
  const before = (await call("pob_summary")).key_stats;
  const w = await call("pob_worth", { objective: "CombinedDPS", limit: 40 });
  assert.ok(w.evaluated > 10 && w.worth_most.length > 0, JSON.stringify(w).slice(0, 600));
  assert.ok(w.worth_most.every((r, i, t) => i === 0 || t[i - 1].worth_pct >= r.worth_pct), "sorted by worth");
  // A notable's worth is what removing it costs (it has no dependents, or they are counted apart)
  const node = w.worth_most.find((r) => r.kind === "passive" && /^node \d+$/.test(r.where));
  if (node) {
    const id = Number(node.where.slice(5));
    const wi = await call("pob_what_if", { scenarios: [{ deallocate: [id] }] });
    const ch = wi.results[0].changes?.CombinedDPS;
    if (wi.results[0].passive_points === undefined) assert.ok(ch && Math.abs(-ch.pct - node.worth_pct) < 0.05, `${JSON.stringify(ch)} vs ${node.worth_pct}`);
  }
  // A support's worth is what the group loses without it (pob_suggest_gems measures supports in place the same way)
  const sg = await call("pob_suggest_gems", { metric: "CombinedDPS", limit: 1 });
  assert.ok(sg.current_supports.length > 0);
  for (const c of sg.current_supports) {
    const row = [...w.worth_most, ...(w.costs ?? [])].find((r) => r.kind === "support" && r.name === c.name);
    if (row) assert.ok(Math.abs(row.worth_pct - c.worth_pct) < 0.05, `${c.name}: ${row.worth_pct} vs ${c.worth_pct}`);
    else assert.ok(c.worth_pct === 0 && (w.measured_nothing ?? []).some((l) => l.startsWith(`support: ${c.name} (`)) || (w.defence ?? []).some((r) => r.name === c.name), `${c.name} missing`);
  }
  assert.deepEqual((await call("pob_summary")).key_stats, before, "measuring every piece leaves the build as it was");
});

test("meta: a pasted snapshot is matched to PoB's data and the build; what it lacks is measured like a real change", async () => {
  await call("pob_load_build", { file: path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), name: "meta" });
  const before = (await call("pob_summary")).key_stats;
  // Invented numbers in the page's layout (names on one line or with the percentage on the next)
  const snapshot = "1 234 characters\nItems\nRare Helmet\n81%\nLavianga's Spirits 52%\nAll skills\nMagnified Area II 64%\nFire Penetration I 40%\nPassives\nMind Over Matter\n35%\nWeapon configuration\nStaff 40%\nNot A Real Thing 33%";
  const m = await call("pob_meta", { snapshot, league: "Standard", objective: "CombinedDPS" });
  assert.match(m.source, /poe\.ninja, Standard, copied by the player \(1234 characters\)/);
  const row = (n) => [...m.you_lack, ...m.you_have, ...(m.other ?? [])].find((r) => r.name === n);
  assert.equal(row("Fire Penetration I").kind, "support");
  assert.ok(m.you_have.some((r) => r.name === "Fire Penetration I"), "the build has Fire Penetration I");
  const sup = m.you_lack.find((r) => r.name === "Magnified Area II");
  assert.ok(sup && typeof sup.gain_pct === "number", JSON.stringify(m.you_lack).slice(0, 600));
  const wi = await call("pob_what_if", { scenarios: [{ gems: [{ group: 1, add: "Magnified Area II" }] }] });
  assert.equal(wi.results[0].changes?.CombinedDPS?.pct ?? 0, sup.gain_pct, "a support measured as if added to the main skill");
  const uni = m.you_lack.find((r) => r.name === "Lavianga's Spirits");
  assert.ok(uni && uni.slot && typeof uni.gain_pct === "number");
  const mom = m.you_lack.find((r) => r.name === "Mind Over Matter");
  assert.ok(mom && mom.kind === "keystone" && mom.points > 0);
  assert.equal(row("Staff").kind, "weapon");
  assert.ok(row("Rare Helmet").kind === "rarity");
  assert.ok((m.unknown ?? []).length === 0 || !m.unknown.includes("Staff"));
  assert.deepEqual((await call("pob_summary")).key_stats, before, "the comparison leaves the build as it was");
  assert.match((await call("pob_meta", { snapshot: "nothing useful here", league: "Standard" })).error ?? "", /No 'name {2}percentage' pairs/);
});

test("sync: a build saved in PoB is read again before the next call, never over changes made here", async () => {
  await call("pob_load_build", { file: path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), name: "sync" });
  const saved = await call("pob_export", { save_as: "sync-test" });
  const loaded = await call("pob_load_build", { saved: "sync-test" });
  assert.match(loaded.synced_with ?? "", /sync-test\.xml/);
  const level0 = (await call("pob_summary")).level;
  // The player changes the level in PoB and saves
  const saveInPob = (level, bumpS) => {
    const xml = fs.readFileSync(saved.saved_to, "utf8").replace(/(<Build\b[^>]*\blevel=")\d+"/, `$1${level}"`);
    fs.writeFileSync(saved.saved_to, xml);
    const t = new Date(Date.now() + bumpS * 1000);
    fs.utimesSync(saved.saved_to, t, t);
  };
  saveInPob(level0 - 10, 10);
  const s1 = await call("pob_summary");
  assert.match(s1.synced ?? "", /saved in Path of Building/);
  assert.equal(s1.level, level0 - 10);
  assert.equal((await call("pob_summary")).synced, undefined, "read once per save");
  // A change made here is not overwritten by the next save in PoB
  await call("pob_apply", { level: level0 - 5 });
  saveInPob(level0 - 20, 20);
  const s2 = await call("pob_summary");
  assert.match(s2.sync_warning ?? "", /changes not saved there/);
  assert.equal(s2.level, level0 - 5);
  assert.equal((await call("pob_load_build", { saved: "latest" })).level ?? (await call("pob_summary")).level, level0 - 20);
  assert.match((await call("pob_load_build", { saved: "no such build" })).error ?? "", /No saved builds match .*sync-test/);
});

test("a refused change leaves the build and the undo history as they were", async () => {
  await call("pob_load_build", { file: path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), name: "keep" });
  await call("pob_apply", { level: 77 });
  // The same build: PoB writes its XML in its own order, so compare what it computes, not the code's bytes
  const state = async () => { const s = await call("pob_summary"); return JSON.stringify([s.name, s.class, s.ascendancy, s.level, s.key_stats]); };
  const was = await state();
  assert.match((await call("pob_new_build", { class: "Nope", level: 1 })).error ?? "", /Unknown class/);
  assert.equal(await state(), was);
  assert.match((await call("pob_new_build", { class: "Sorceress", ascendancy: "Nope" })).error ?? "", /Unknown ascendancy/);
  assert.equal(await state(), was);
  assert.match((await call("pob_config", { set: { noSuchOption: true } })).error ?? "", /noSuchOption/);
  assert.equal(await state(), was);
  assert.equal((await call("pob_undo")).undone, "apply", "the undo history did not move");
  assert.notEqual((await call("pob_summary")).level, 77);
});

test("undo goes back to the file the earlier build was synced with", async () => {
  await call("pob_load_build", { file: path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), name: "files" });
  const a = (await call("pob_export", { save_as: "undo-a" })).saved_to;
  const b = (await call("pob_export", { save_as: "undo-b" })).saved_to;
  const saveInPob = (file, level, bumpS) => {
    fs.writeFileSync(file, fs.readFileSync(file, "utf8").replace(/(<Build\b[^>]*\blevel=")\d+"/, `$1${level}"`));
    const t = new Date(Date.now() + bumpS * 1000);
    fs.utimesSync(file, t, t);
  };
  saveInPob(a, 60, 1); saveInPob(b, 50, 1);
  await call("pob_load_build", { saved: "undo-a" });
  await call("pob_load_build", { saved: "undo-b" });
  const back = await call("pob_undo");
  assert.equal(back.summary.level, 60);
  saveInPob(a, 61, 10);
  const s1 = await call("pob_summary");
  assert.match(s1.synced ?? "", /undo-a\.xml/, JSON.stringify(s1).slice(0, 300));
  assert.equal(s1.level, 61);
  saveInPob(b, 51, 20);
  const s2 = await call("pob_summary");
  assert.equal(s2.synced, undefined);
  assert.equal(s2.sync_warning, undefined);
  assert.equal(s2.level, 61);
});

test("a build too long for one result: the export code goes to a file, the result stays valid", async () => {
  await call("pob_load_build", { file: path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), name: "notes" });
  const file = (await call("pob_export", { save_as: "notes-test" })).saved_to;
  let words = "", seed = 7;
  while (words.length < 120_000) { seed = (seed * 48271) % 2147483647; words += String.fromCharCode(97 + (seed % 26)) + (seed % 7 === 0 ? " " : ""); }
  let xml = fs.readFileSync(file, "utf8");
  xml = /<Notes>[\s\S]*?<\/Notes>|<Notes\/>/.test(xml) ? xml.replace(/<Notes>[\s\S]*?<\/Notes>|<Notes\/>/, `<Notes>${words}</Notes>`) : xml.replace("</PathOfBuilding2>", `<Notes>${words}</Notes></PathOfBuilding2>`);
  await call("pob_load_build", { xml, name: "long notes" });
  const ex = await call("pob_export");
  assert.ok(!ex.error && ex.code === undefined && ex.code_length > 58_000, JSON.stringify(ex).slice(0, 300));
  assert.equal(fs.readFileSync(ex.code_file, "utf8").length, ex.code_length);
  fs.rmSync(ex.code_file, { force: true });
  await call("pob_undo");
});

test("exact respec: HiGHS on PoB's node values, checked in PoB, never worse than greedy, plan applies as computed", async () => {
  await call("pob_load_build", { file: path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), name: "exact" });
  const before = (await call("pob_summary")).key_stats;
  const r = await call("pob_optimize_tree", { extra_points: 4, method: "exact", objective: "CombinedDPS" });
  assert.equal(r.method, "exact", JSON.stringify(r).slice(0, 400));
  assert.ok(r.after >= r.compared.greedy_after - 1e-6, `${r.after} < greedy ${r.compared.greedy_after}`);
  assert.ok(r.compared.exact_rounds >= 1 && r.compared.model.nodes > 0);
  assert.ok(r.compared.solver_rounds?.length >= 1 && /^(Solver|From the greedy|The solver found)/.test(r.guarantee ?? ""), r.guarantee);
  assert.ok(r.add.length > 0 && r.add.length <= 4 && r.no_new_violations);
  assert.deepEqual((await call("pob_summary")).key_stats, before, "the search leaves the build as it was");
  const wi = await call("pob_what_if", { scenarios: [{ tree_plan: r.plan_id }] });
  assert.ok(Math.abs((wi.results[0].changes?.CombinedDPS?.after ?? 0) - r.after) < 0.5, JSON.stringify(wi.results[0].changes?.CombinedDPS));
  assert.match((await call("pob_optimize_tree", { extra_points: 2, method: "exact", include_ascendancy: true })).error ?? "", /main tree only/);
});

test("repair: a minimum missed at the start is met by the plan, checked in PoB", async () => {
  await call("pob_load_build", { file: path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), name: "repair" });
  const before = (await call("pob_summary")).key_stats;
  const target = Math.round(before.Life) + 40;
  // PoB 0.27 has no quest reward on this old tree: its resistances are given back, so that Life alone is missing
  const r = await call("pob_optimize_tree", { remove_points: 6, repair: true, config: { customMods: "+10% to all Elemental Resistances" }, constraints: { min: { Life: target } }, time_budget_s: 60 });
  assert.deepEqual(r.repair.broken_at_start.map((b) => b.stat), ["Life"], JSON.stringify(r.repair));
  assert.equal(r.repair.repaired, true, JSON.stringify(r.compared));
  assert.equal(r.constraints_ok, true);
  assert.ok(r.changes.Life.after >= target, JSON.stringify(r.changes.Life));
  assert.ok(r.remove.length <= 6);
  assert.deepEqual((await call("pob_summary")).key_stats, before, "planning leaves the build as it was");
});

test("orb value: each possible result measured, no chance invented, the build untouched", async () => {
  await call("pob_load_build", { file: path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), name: "orbs" });
  const before = (await call("pob_summary")).key_stats;
  const ring = "Rarity: RARE\nTest Loop\nIron Ring\nItem Level: 80\n+60 to maximum Life\n+30% to Fire Resistance";
  const ex = await call("pob_orb_value", { slot: "Ring 1", orb: "exalted", item: ring, limit: 40 });
  assert.ok(ex.results_computed > 5 && !ex.unmeasured_results, JSON.stringify(ex).slice(0, 300));
  // PoB only says what can roll (weight 1 or 0): results are counted, and nothing reads like a chance
  assert.ok(ex.results.possible >= ex.best_outcomes.reduce((t, o) => t + o.tiers, 0) && ex.best_outcomes.length > 10, JSON.stringify(ex.results));
  assert.ok(ex.results.useful > 0 && ex.results.useful < ex.results.possible && ex.results.losing === 0, JSON.stringify(ex.results));
  assert.doesNotMatch(JSON.stringify(ex), /chance_|expected_/);
  assert.ok(ex.best_outcomes.every((o, i, l) => i === 0 || o.best_tier_gain_pct <= l[i - 1].best_tier_gain_pct + 1e-9));
  assert.ok(ex.best_outcomes.every((o) => !/maximum Life|Fire Resistance/.test(o.mod) || o.type), "a group already on the item does not roll again");
  const ch = await call("pob_orb_value", { slot: "Ring 1", orb: "chaos", item: ring });
  assert.equal(ch.removals.length, 2);
  assert.equal(ch.removals.reduce((t, r) => t + r.results, 0), ch.results.possible);
  assert.ok(ch.results.losing > 0, "a Chaos Orb can make the item worse");
  assert.ok(ch.removals.some((r) => r.removal_alone_ehp_pct < 0), "losing the life affix costs EHP");
  assert.match((await call("pob_orb_value", { slot: "Ring 1", orb: "transmute", item: ring })).error ?? "", /needs a normal item/);
  // A line outside the base's pool (a newer or desecrated affix) still takes a slot: 5 known + 1 such line is full
  const full = "Rarity: RARE\nFull Loop\nIron Ring\nItem Level: 80\n+60 to maximum Life\n+50 to maximum Mana\n+30% to Fire Resistance\n+30% to Cold Resistance\n+30% to Lightning Resistance\n+7% to Made Up Resistance";
  assert.match((await call("pob_orb_value", { slot: "Ring 1", orb: "exalted", item: full })).error ?? "", /no free prefix or suffix \(counting 1 line/);
  const chFull = await call("pob_orb_value", { slot: "Ring 1", orb: "chaos", item: full });
  assert.equal(chFull.removals?.length, 6, JSON.stringify(chFull).slice(0, 300));
  // "Ring" is Ring 1; a node both kept and avoided is refused
  assert.ok(!(await call("pob_rank_mods", { slot: "Ring", limit: 1 })).error);
  assert.match((await call("pob_optimize_tree", { extra_points: 2, allocate: [1], avoid: [1] })).error ?? "", /both allocate and avoid/);
  assert.deepEqual((await call("pob_summary")).key_stats, before);
});

test("meta on a group of builds: counted across the builds given, the build itself has everything", async () => {
  const code = fs.readFileSync(path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), "utf8").trim();
  await call("pob_load_build", { code, name: "group" });
  const r = await call("pob_meta", { builds: [code, code], measure: 0 });
  assert.match(r.source, /2 builds the player gave/);
  assert.equal(r.you_lack.length, 0, JSON.stringify(r.you_lack).slice(0, 300));
  assert.ok(r.you_have.length > 3 && r.you_have.every((x) => x.pct === 100));
  assert.ok(r.you_have.some((x) => x.kind === "support") && r.you_have.some((x) => x.section === "main_skills"));
  assert.ok(r.you_have.filter((x) => x.kind === "support" && x.section === "main_skill_supports").length > 0, "supports are read on the main skill itself");
  assert.equal(r.only_you, undefined);
  assert.equal(r.gear_affixes_they_share, undefined, "its own affixes are not reported as missing");
  const ks = (await call("pob_summary")).key_stats;
  assert.equal(r.players.length, 2);
  assert.ok(r.players.every((p) => p.tree_in_common_pct === 100 && p.ehp === ks.TotalEHP && (p.dps === ks.CombinedDPS || p.dps === ks.FullDPS)), JSON.stringify(r.players));
  assert.match((await call("pob_meta", { builds: [code, code], snapshot: "x 50%" })).error ?? "", /either snapshot/);
  assert.match((await call("pob_meta", { snapshot: "Fireball 50%" })).error ?? "", /league is needed/);
});

test("meta on a group: what only this build has is measured like its removal, and the build stays as it was", async () => {
  const code = fs.readFileSync(path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), "utf8").trim();
  await call("pob_load_build", { code, name: "only-me" });
  const before = (await call("pob_summary")).key_stats;
  // The others: the same build without its first notable and first support
  const notable = (await call("pob_worth", { kinds: ["passives"] })).worth_most.find((x) => x.kind === "passive" && /^node \d+$/.test(x.where ?? ""));
  const node = Number(notable?.where.slice(5));
  const sup = (await call("pob_suggest_gems", { limit: 1 })).current_supports[0].name;
  assert.ok(node && sup);
  await call("pob_apply", { deallocate: [node], gems: [{ group: (await call("pob_summary")).main_skill.index, remove: sup }] });
  const other = (await call("pob_export")).code;
  await call("pob_load_build", { code, name: "only-me" });
  const r = await call("pob_meta", { builds: [other, other, other], measure: 2, objective: "CombinedDPS" });
  const mine = (kind, name) => r.only_you?.find((x) => x.kind === kind && x.name === name);
  assert.ok(mine("notable", notable.name), JSON.stringify(r.only_you));
  const s = mine("support", sup);
  const w = (await call("pob_what_if", { scenarios: [{ gems: [{ group: (await call("pob_summary")).main_skill.index, remove: sup }] }] })).results[0].changes?.CombinedDPS?.pct ?? 0;
  assert.ok(s && Math.abs(s.worth_pct + w) < 0.05, `${s?.worth_pct} vs ${w}`);
  assert.ok(r.players.every((p) => p.tree_in_common_pct < 100));
  assert.deepEqual((await call("pob_summary")).key_stats, before);
});

test("meta without builds: a poe.ninja link to open for this class and skill, the league remembered", async () => {
  await call("pob_load_build", { file: path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), name: "link" });
  const s = await call("pob_summary");
  const none = await call("pob_meta");
  assert.equal(none.link, "https://poe.ninja/poe2/builds");
  assert.match(none.league_note, /league/);
  const r = await call("pob_meta", { league: "Some League" });
  const u = new URL(r.link);
  assert.equal(u.pathname, "/poe2/builds/someleague");
  assert.equal(u.searchParams.get("skills"), s.main_skill.skill);
  assert.equal(u.searchParams.get("class"), s.ascendancy && s.ascendancy !== "None" ? s.ascendancy : s.class);
  assert.equal((await call("pob_meta")).link, r.link, "the league is remembered");
});

test("a build that lost its attack, or with a tree this PoB does not know, says so", async () => {
  const code = fs.readFileSync(path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), "utf8").trim();
  const xml = zlib.inflateSync(Buffer.from(code.replace(/-/g, "+").replace(/_/g, "/"), "base64")).toString("utf8");
  assert.ok(!(await call("pob_load_build", { xml })).main_skill_missing);
  const noSkill = xml.replace(/<Skills\b[\s\S]*<\/Skills>/, '<Skills activeSkillSet="1"><SkillSet id="1"><Skill enabled="true" mainActiveSkill="1" label=""><Gem enabled="true" nameSpec="War Banner" skillId="WarBannerReservationPlayer" level="10" quality="0"/></Skill></SkillSet></Skills>').replace(/level="\d+"/, 'level="80"');
  const r = await call("pob_load_build", { xml: noSkill });
  assert.equal(r.main_skill_missing, true, JSON.stringify(r).slice(0, 300));
  assert.ok(r.checks.some((c) => /No skill of this build attacks/.test(c)));
  const future = await call("pob_load_build", { xml: xml.replace(/treeVersion="\w+"/g, 'treeVersion="9_9"') });
  assert.match(future.error ?? "", /passive tree of game version 9\.9.*pob_update/s);
  // With no data for a gem, the fix is named
  const unknown = await call("pob_load_build", { xml: xml.replace(/nameSpec="Fireball"/g, 'nameSpec="Skill Of Tomorrow"').replace(/(nameSpec="Skill Of Tomorrow"[^>]*)skillId="[^"]*"/g, '$1skillId="SkillOfTomorrow"').replace(/(<Gem\b)([^>]*nameSpec="Skill Of Tomorrow")/g, (m, a, b) => a + b.replace(/skillId="[^"]*"/, 'skillId="SkillOfTomorrow"').replace(/gemId="[^"]*"/, 'gemId="Metadata/Items/Gems/SkillOfTomorrow"')) });
  assert.deepEqual(unknown.unknown_gems?.filter((n) => n === "Skill Of Tomorrow").length > 0, true, JSON.stringify(unknown).slice(0, 400));
});

test("mechanics come from PoB's game data, not from memory", async () => {
  const m = await call("pob_mechanics", { topic: "defence" });
  assert.ok(m.facts.length > 5 && m.facts.every((f) => f.topic === "defence" && typeof f.value === "number"));
  assert.ok(m.facts.some((f) => /maximum elemental resistance/.test(f.fact) && f.value === 75));
  const all = await call("pob_mechanics", {});
  assert.ok(all.quest_rewards.length > 5 && all.resistance_penalty.length > 2);
  // Quests as the player reads them in game: part of the campaign, area, quest or boss; a query finds them by reward
  const ws = await call("pob_mechanics", { query: "weapon set" });
  // Since PoB 0.27 the rewards come from the tree, which gives no list of the quests' passive points
  assert.ok(ws.facts.some((f) => /Passive points from quests/.test(f.fact) && f.value === 24), JSON.stringify(ws).slice(0, 400));
  if (ws.quest_rewards) {
    assert.ok(ws.quest_rewards.length >= 4 && ws.quest_rewards.every((l) => /Weapon Set Passive Skill Points/.test(l)), JSON.stringify(ws).slice(0, 400));
    assert.ok(ws.quest_rewards.some((l) => /^Act 1, Hunting Grounds(, Crowbell)? /.test(l)), ws.quest_rewards.join("\n"));
  }
  assert.ok(all.quest_rewards.some((l) => /^Act 1, Freythorn.*\+30 to Spirit/.test(l)), all.quest_rewards.join("\n"));
  assert.ok(all.quest_rewards.filter((l) => /Wolvenhold|Kingsmarch/.test(l)).every((l) => /^(Interlude|Epilog)/.test(l)), "interludes keep their own name, not PoB's Act 5");
  // A 0.5 table (interludes) beside a 1.x tree is announced as outdated
  if (all.quest_rewards.some((l) => /^Interlude/.test(l)) && /^[1-9]/.test((await call("pob_status")).tree_version ?? "")) assert.match(ws.quest_rewards_outdated ?? "", /Acts 5 and 6/);
  // A query keeps only what names it
  const fr = await call("pob_mechanics", { query: "freeze" });
  assert.ok(fr.constants.length > 0 && fr.constants.every((c) => /freeze/i.test(c.name)));
  assert.ok(!fr.quest_rewards && (fr.facts ?? []).every((f) => /freez/i.test(f.topic + f.fact + f.source)), JSON.stringify(fr).slice(0, 300));
  assert.match((await call("pob_mechanics", { query: "zzzz" })).no_match ?? "", /Topics:/);
});

test("leveling plan: every step stays connected and the build comes back intact", async () => {
  await call("pob_load_build", { file: path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), name: "leveling" });
  const before = (await call("pob_summary")).key_stats;
  const l = await call("pob_leveling", { limit: 200 });
  assert.ok(l.passives.length > 5, JSON.stringify(l).slice(0, 400));
  assert.ok(l.passives.every((s, i, t) => s.take.length > 0 && (i === 0 || s.points > t[i - 1].points && s.level >= t[i - 1].level)));
  const tree = (await call("pob_search_tree", { allocated: true, limit: 300 }));
  const allocated = tree.nodes ?? tree.results ?? [];
  if (allocated.length) assert.ok(l.passives.at(-1).points >= allocated.filter((n) => !n.ascendancy).length - 30);
  // The full tree, all passives taken: the last step reaches the final build
  assert.ok(Math.abs(l.passives.at(-1).CombinedDPS_pct_of_final - 100) < 0.5, String(l.passives.at(-1).CombinedDPS_pct_of_final));
  assert.ok(l.gems.length > 0 && l.quest_rewards.length > 0);
  assert.deepEqual((await call("pob_summary")).key_stats, before, "planning leaves the build as it was");
});

test("charms: an equipped charm PoB does not count is named", async () => {
  await call("pob_new_build", { class: "Sorceress", level: 60, name: "charms" });
  await call("pob_apply", { equip: [{ slot: "Belt", item_text: "Rarity: RARE\nTest Belt\nHeavy Belt\nImplicits: 2\n25% increased Stun Threshold\nHas 2 Charm Slots" }, { slot: "Charm 1", item_text: "Rarity: NORMAL\nThawing Charm" }] });
  const sum = await call("pob_summary");
  assert.ok(sum.checks.some((c) => /Not switched on in PoB, so not counted: Charm 1: Thawing Charm/.test(c)), JSON.stringify(sum.checks).slice(0, 600));
  await call("pob_undo"); await call("pob_undo");
});

test("item lines PoB cannot read are reported", async () => {
  await call("pob_new_build", { class: "Sorceress", level: 90, name: "unread" });
  await call("pob_apply", { equip: { slot: "Ring 1", item_text: "Rarity: RARE\nOdd Ring\nRuby Ring\n+30 to maximum Life\nYour Fireballs sing lullabies" } });
  const sum = await call("pob_summary");
  const c = sum.checks.find((x) => /PoB cannot read 1 item line/.test(x));
  assert.ok(c && /Ring 1: 'Your Fireballs sing lullabies'/.test(c), JSON.stringify(sum.checks).slice(0, 600));
  const items = await call("pob_get_items");
  assert.deepEqual(items.items.find((i) => i.slot === "Ring 1").unsupported_lines, ["Your Fireballs sing lullabies"]);
  // Undo goes back through the equip, then to the build loaded before this one
  assert.equal((await call("pob_undo")).undone, "apply");
  const back = await call("pob_undo");
  assert.equal(back.undone, "new_build");
  assert.notEqual(back.summary.name, "unread", "undoing new_build brings the previous build back");
});

test("a comparison says which item lines PoB cannot read", async () => {
  const odd = "Rarity: RARE\nOdd Ring\nRuby Ring\n+30 to maximum Life\nYour Fireballs explode twice", plain = "Rarity: RARE\nPlain Ring\nRuby Ring\n+30 to maximum Life";
  const c = await call("pob_compare_gear", { candidates: [{ label: "odd", item_text: odd }, { label: "plain", item_text: plain }] });
  assert.match(c.verdict, /Not a full verdict for odd: PoB cannot read 'Your Fireballs explode twice'/);
  assert.deepEqual(c.results.map((r) => r.lines_not_counted), [["Your Fireballs explode twice"], undefined]);
  const w = await call("pob_what_if", { scenarios: [{ equip: { item_text: odd, slot: "Ring 1" } }] });
  assert.match(w.unread_lines.lines[0], /Odd Ring.*'Your Fireballs explode twice'/);
  assert.equal((await call("pob_what_if", { scenarios: [{ equip: { item_text: plain, slot: "Ring 1" } }] })).unread_lines, undefined, "the next call starts clean");
});

test("an argument that does not exist is refused, not dropped", async () => {
  assert.match((await call("pob_what_if", { scenarios: [{ gear: { item_text: "x" } }] })).error, /unknown 'gear', so nothing was computed\. It takes: label, .*equip/);
  assert.match((await call("pob_what_if", { scenarios: [{ equip: { text: "x" } }] })).error, /unknown 'text'/);
  assert.match((await call("pob_compare_gear", { candidates: [{ unique: "Dream Fragments" }], enemi: "Boss" })).error, /unknown 'enemi'/);
  assert.match((await call("pob_summary", { full: true })).error, /unknown 'full'/);
});

// The suite also runs on older PoB releases: what they lack is skipped there, never on a recent one
const pobSince = async (minor) => {
  const [a, b] = (await call("pob_status")).pob_version.split(".").map(Number);
  return Number.isNaN(a + b) || a > 0 || b >= minor; // the dev branch can have no number
};

test("a build on an older passive tree: said first, and in a tree plan", async (t) => {
  if (!await pobSince(25)) return t.skip("this PoB has no tree newer than the build's");
  await call("pob_load_build", { file: path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), name: "old tree" });
  const s = await call("pob_summary");
  assert.match(s.checks[0], /passive tree of game version 0\.5; the game is on \d+\.\d+.*Convert to/);
  assert.match((await call("pob_suggest_nodes", { limit: 1 })).old_tree, /game version 0\.5/);
  await call("pob_new_build", { class: "Sorceress", level: 90 });
  assert.ok(!(await call("pob_summary")).checks?.some((c) => /passive tree of game version/.test(c)), "a new build is on the newest tree");
  await call("pob_undo");
});

test("a skill PoB shows as an average hit counts per second: cast speed and ignite are worth something", async () => {
  await call("pob_load_build", { file: path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), name: "average" });
  const fire = (await call("pob_summary")).key_stats;
  const ap = await call("pob_apply", { gems: [{ group: 1, add: "Flameblast", remove: "Fireball" }] });
  assert.ok(!ap.error, ap.error);
  const s = await call("pob_summary"), k = s.key_stats;
  assert.equal(s.main_skill.skill, "Flameblast");
  // Before PoB 0.26 Flameblast has a cooldown of 10 s, longer than its channel: one release per cooldown
  const recharges = k.Speed < 0.2, per = k.TotalDPS / (k.AverageHit * k.Speed);
  assert.ok(recharges ? Math.abs(per - 1) < 0.01 : per < 0.5, `one hit per release, not per cast of the channel: ${k.TotalDPS} per second, ${k.AverageHit} x ${k.Speed}`);
  assert.ok(Math.abs(k.CombinedDPS - k.AverageHit) > 1, "CombinedDPS is not one average hit");
  assert.ok(k.CombinedDPS >= k.TotalDPS && k.CombinedDPS !== fire.CombinedDPS);
  const ex = await call("pob_explain", { stat: "CombinedDPS" });
  assert.ok(ex.formula.length > 0, JSON.stringify(ex).slice(0, 400));
  // At 10 stages: at 1, the game's minimum channel time (0.49 s) hides the cast speed
  const gems = [{ group: 1, gem: "Flameblast", stages: 10 }];
  const w = await call("pob_what_if", { scenarios: [{ gems }, { gems, config: { customMods: "25% increased Cast Speed" } }] });
  const [slow, fast] = w.results.map((r) => r.changes.CombinedDPS.after);
  assert.ok(recharges ? fast >= slow : fast > slow * 1.05, `${slow} without, ${fast} with 25% increased Cast Speed`);
});

test("stages and parts of a skill: shown, measured, applied, and back with undo", async () => {
  // Flameblast from the test before
  const s = await call("pob_summary"), m = s.main_skill;
  assert.ok(m.stages === 1 && m.max_stages > 1, JSON.stringify(m));
  assert.ok(s.checks.some((c) => /Flameblast.*stage/.test(c)), JSON.stringify(s.checks).slice(0, 800));
  const full = { gems: [{ group: 1, gem: "Flameblast", stages: m.max_stages }] };
  const what = (await call("pob_what_if", { scenarios: [full] })).results[0].changes.CombinedDPS;
  assert.ok(what.pct > 10);
  assert.deepEqual((await call("pob_summary")).key_stats, s.key_stats, "the what-if leaves the stages as they were");
  const real = await call("pob_apply", full);
  assert.ok(Math.abs(real.changes.CombinedDPS.after - what.after) < 0.05, `${what.after} predicted, ${real.changes.CombinedDPS.after} in PoB`);
  const gem = (await call("pob_get_skills")).groups[0].gems.find((g) => g.name === "Flameblast");
  assert.deepEqual([gem.stages, gem.max_stages], [m.max_stages, m.max_stages]);
  await call("pob_undo");
  assert.deepEqual((await call("pob_summary")).key_stats, s.key_stats);
  await call("pob_undo"); // back to Fireball
  const ball = (await call("pob_summary")).main_skill;
  assert.ok(ball.parts.length > 1 && ball.parts.includes(ball.part), JSON.stringify(ball));
  const bad = await call("pob_what_if", { scenarios: [{ gems: [{ group: 1, gem: "Fireball", part: "Nope" }] }] });
  assert.match(JSON.stringify(bad), /no part 'Nope'.*Its parts/);
  const other = ball.parts.find((p) => p !== ball.part);
  await call("pob_apply", { gems: [{ group: 1, gem: "Fireball", part: other }] });
  assert.equal((await call("pob_summary")).main_skill.part, other);
  await call("pob_undo");
});

test("a support that lowers the damage is named, not called 'measured little'", async () => {
  const r = await call("pob_suggest_gems", { group: 1, limit: 1 });
  const low = r.current_supports.filter((g) => g.lowers_metric);
  assert.ok(low.every((g) => g.worth_pct < 0 && !g.measured_little));
  assert.ok(r.current_supports.every((g) => g.lowers_metric || !(g.worth_pct <= -1)), JSON.stringify(r.current_supports).slice(0, 800));
  if (await pobSince(26)) assert.ok(low.length > 0, "Fire Penetration lowers this Fireball since PoB 0.26");
});

test("an old passive tree is converted in one call: what is lost is said, and undo brings it back", async (t) => {
  if (!await pobSince(25)) return t.skip("this PoB has no tree newer than the build's");
  await call("pob_load_build", { file: path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), name: "convert" });
  const s = await call("pob_summary");
  const r = await call("pob_apply", { convert_tree: true }), conv = r.tree_conversion;
  assert.ok(conv, JSON.stringify(r).slice(0, 400));
  assert.equal(conv.kept + conv.lost_small + conv.lost_notables.length, s.passive_points.used, "every passive is kept or listed as lost");
  const c = await call("pob_summary");
  assert.ok(!c.checks.some((x) => /passive tree of game version/.test(x)), c.checks[0]);
  assert.equal(c.passive_points.unspent, conv.points_to_spend);
  assert.match((await call("pob_apply", { convert_tree: true })).error, /already/);
  await call("pob_undo");
  const back = await call("pob_summary");
  assert.deepEqual([back.key_stats, back.passive_points], [s.key_stats, s.passive_points]);
});

test("loading a build: its saved numbers are compared, and the worn items PoB drops are named", async () => {
  const code = fs.readFileSync(path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), "utf8").trim();
  const xml = zlib.inflateSync(Buffer.from(code.replace(/-/g, "+").replace(/_/g, "/"), "base64")).toString("utf8");
  const first = await call("pob_load_build", { xml });
  const at = (life) => xml.replace(/<PlayerStat stat="[^"]*"[^>]*\/>/g, "").replace(/(<Build\b[^>]*>)/, `$1<PlayerStat stat="Life" value="${life}"/>`);
  assert.match((await call("pob_load_build", { xml: at(first.key_stats.Life) })).saved_numbers ?? "", /Life/);
  const older = await call("pob_load_build", { xml: at(5000) });
  assert.ok(older.checks.some((c) => /Life 5000, now \d+ \(-\d+%\)/.test(c)), JSON.stringify(older.checks).slice(0, 600));
  const lost = await call("pob_load_build", { xml: xml.replace("Twig Circlet", "Expert Wicker Tiara") });
  assert.match(lost.checks[0], /PoB dropped worn items.*Helmet: Hate Crown, Expert Wicker Tiara/);
  assert.ok(!first.checks.some((c) => /dropped worn items/.test(c)));
});

test("custom modifiers PoB cannot read are said", async () => {
  const w = await call("pob_what_if", { scenarios: [{ config: { customMods: "20% increased Cast Speed\nYour Fireballs sing lullabies" } }] });
  assert.deepEqual(w.unread_lines.lines, ["customMods: 'Your Fireballs sing lullabies'"]);
});

test("three weapon sets (Master at Arms): each one computed, with its free passives", async (t) => {
  const b = await call("pob_new_build", { class: "Duelist", ascendancy: "Master at Arms", level: 90 });
  const node = b.error ? null : (await call("pob_search_tree", { query: "Gain an additional Weapon Set" })).nodes?.[0];
  if (!node) return t.skip("this PoB has no third weapon set");
  await call("pob_apply", { allocate: [node.id] });
  const sword = (n, inc) => `Rarity: RARE\nTest ${n}\nShortsword\nImplicits: 0\n${inc}% increased Physical Damage`;
  const eq = await call("pob_apply", { equip: [["Weapon 1", 50], ["Weapon 1 Swap", 100], ["Weapon 1 Set 3", 170]].map(([slot, inc]) => ({ slot, item_text: sword(inc, inc) })) });
  if (/slot/i.test(eq.error ?? "")) return t.skip("this PoB has no third weapon set");
  const { sets } = await call("pob_weapon_sets", { spend: false });
  assert.equal(sets.length, 3);
  assert.ok(sets[0].stats.CombinedDPS < sets[1].stats.CombinedDPS && sets[1].stats.CombinedDPS < sets[2].stats.CombinedDPS, "each set uses its own weapon");
  const near = (await call("pob_search_tree", { query: "Attack Damage" })).nodes.filter((n) => n.path_cost <= 3)[0];
  const ap = await call("pob_apply", { allocate: [near.id], weapon_set: 3 });
  assert.ok(ap.done.some((d) => /weapon set 3/.test(d)), JSON.stringify(ap.done ?? ap.error));
  const ws = await call("pob_weapon_sets", { spend: false });
  assert.deepEqual(ws.sets.map((s) => s.passives_used), [0, 0, near.path_cost]);
  assert.deepEqual(ws.sets.map((s) => s.free_passives), [near.path_cost, near.path_cost, 0], "the sets with fewer passives have the difference for free");
});

test("a build saved on its second weapon set is read on that set", async () => {
  const code = fs.readFileSync(path.join(root, "evals", "fixtures", "fireball-sorceress.txt"), "utf8").trim();
  const xml = zlib.inflateSync(Buffer.from(code.replace(/-/g, "+").replace(/_/g, "/"), "base64")).toString("utf8");
  await call("pob_load_build", { xml });
  assert.equal((await call("pob_weapon_sets", { spend: false })).active_set, 1);
  const on2 = xml.replace(/<(Items|ItemSet)\b([^>]*)>/g, (m, tag, rest) => `<${tag}${rest.replace(/\s(useSecondWeaponSet|weaponSet)="[^"]*"/g, "")} useSecondWeaponSet="true" weaponSet="2">`);
  await call("pob_load_build", { xml: on2 });
  const ws = await call("pob_weapon_sets", { spend: false });
  assert.equal(ws.active_set, 2);
  assert.ok(ws.sets[0].stats.CombinedDPS > ws.sets[1].stats.CombinedDPS, "the wand is on set 1");
});

test("a tree plan that only pays while the enemy is Shocked comes with one that pays anyway", async () => {
  // The fixture's config says Shocked; nothing in the build shocks
  const r = await call("pob_optimize_tree", { extra_points: 5 });
  assert.ok(r.without_enemy_conditions.gain_pct < r.gain_pct / 2, JSON.stringify(r.without_enemy_conditions));
  assert.match(r.advice, /only while the enemy is Shocked/);
  assert.ok(r.safe_plan.gain_pct_without_enemy_conditions > r.without_enemy_conditions.gain_pct + 0.5);
  // Both figures are PoB's, for the plan as it can be applied
  const w = await call("pob_what_if", { scenarios: [{ tree_plan: r.safe_plan.plan_id }], config: { conditionEnemyShocked: false } });
  assert.ok(Math.abs(w.results[0].changes.CombinedDPS.pct - r.safe_plan.gain_pct_without_enemy_conditions) < 0.02, JSON.stringify(w.results[0].changes.CombinedDPS));
  const sure = await call("pob_optimize_tree", { extra_points: 5, config: { conditionEnemyShocked: false } });
  assert.ok(sure.safe_plan === undefined && sure.advice === undefined);
});

test("bad inputs are refused cleanly", async () => {
  assert.match((await call("pob_load_build", { code: "not a code!!" })).error, /does not look like/);
  assert.match((await call("pob_load_build", { url: "https://example.com/x" })).error, /Supported links/);
  assert.match((await call("pob_load_build", {})).error, /exactly one/);
  assert.match((await call("pob_apply", { equip: { item_text: "garbage" } })).error, /could not parse/);
});

test("real builds from POB_MCP_TEST_CODES load and compute", { skip: !process.env.POB_MCP_TEST_CODES }, async () => {
  for (const f of process.env.POB_MCP_TEST_CODES.split(";")) {
    const s = await call("pob_load_build", { file: f });
    assert.ok(!s.error, `${f}: ${s.error}`);
    assert.ok(s.key_stats.Life > 0 && s.sidebar.length > 10, f);
    const sk = await call("pob_get_skills");
    assert.ok(sk.groups.length > 0);
    const it = await call("pob_get_items");
    assert.ok(it.items.length > 0);
    for (const j of it.items.filter((i) => /^Jewel/.test(i.slot))) assert.ok(j.socket_id > 0 && typeof j.active === "boolean", JSON.stringify(j).slice(0, 200));
    // Defences show each item's own value, base included
    for (const stat of ["Evasion", "Armour", "EnergyShield"]) {
      const ex = await call("pob_explain", { stat, limit: 1 });
      if ((ex.value ?? 0) > 0) assert.ok(ex.tables?.some((t) => /^By source/.test(t.label) && t.rows.length > 0), `${f}: ${stat} has no per-item table`);
    }
    const ehpGems = await call("pob_suggest_gems", { metric: "TotalEHP", limit: 3, time_budget_s: 20 });
    assert.ok(ehpGems.error || ehpGems.results.every((r) => r.gain > 0) && (ehpGems.results.length > 0 || ehpGems.verdict), JSON.stringify(ehpGems).slice(0, 300));
    const sug = await call("pob_suggest_nodes", { metric: "Life", max_cost: 3, limit: 3, include_ascendancy: true });
    assert.ok(!sug.error, sug.error);
    assert.ok(Array.isArray(sug.ascendancy?.results) && sug.results.every((r) => !r.ascendancy), `${f}: ascendancy nodes are ranked apart`);
    // The skill that deals the damage can be explained, attacks included
    for (const fs of (s.full_dps_skills || []).slice(0, 2)) {
      if (!fs.group) continue;
      const ex = await call("pob_explain", { stat: "AverageDamage", group: fs.group, active_skill: fs.active_skill, limit: 3 });
      assert.ok(!ex.error && ex.value > 0, `${f}: explain ${fs.label}: ${ex.error}`);
    }
    // An item text is exactly what it says: an amulet without the anoint loses the anointed passive
    const am = it.items.find((i) => i.slot === "Amulet" && /\{enchant\}Allocates /.test(i.text));
    if (am) {
      const bare = am.text.split("\n").filter((l) => !/^\{enchant\}Allocates /.test(l)).join("\n");
      const wa = await call("pob_what_if", { scenarios: [{ label: "bare", equip: { item_text: bare, slot: "Amulet" } }, { label: "same", equip: { item_text: am.text, slot: "Amulet" } }] });
      assert.ok(wa.results[0].loses_passives?.length === 1 && !wa.results[1].loses_passives && wa.results[1].no_effect, `${f}: ${JSON.stringify(wa.results).slice(0, 400)}`);
      // A skill the amulet grants goes with it
      if (/Grants Skill:/.test(am.text)) {
        const ju = await call("pob_what_if", { scenarios: [{ label: "plain", equip: { item_text: "Rarity: RARE\nPlain\nJade Amulet", slot: "Amulet" } }] });
        assert.ok(ju.results[0].loses_skills?.length >= 1, `${f}: ${JSON.stringify(ju.results[0]).slice(0, 300)}`);
      }
    }
    // Gear score: every rare scored, the ideal copy never worse than the item, and the build unchanged
    const beforeGs = (await call("pob_summary")).key_stats;
    const gs = await call("pob_gear_score");
    assert.ok(!gs.error && gs.results.length > 0 && /Biggest sure gain/.test(gs.verdict), `${f}: ${JSON.stringify(gs).slice(0, 400)}`);
    for (const r of gs.results) {
      assert.ok(r.score >= 0 && r.score <= 100 && r.affixes.length > 0, `${f}: ${r.slot} ${r.score}`);
      assert.ok((r.perfect.objective_gain_pct ?? 0) >= -0.5 && (r.best_tiers_average_roll.objective_gain_pct ?? 0) <= (r.perfect.objective_gain_pct ?? 0) + 0.5, `${f}: ${r.slot} ${JSON.stringify(r.perfect)}`);
      for (const x of r.affixes) assert.ok(/^T\d+ of \d+$|no longer rolls/.test(x.tier) && x.roll_pct >= 0 && x.roll_pct <= 100, `${f}: ${r.slot} ${JSON.stringify(x)}`);
    }
    assert.deepEqual((await call("pob_summary")).key_stats, beforeGs);
    // A minimum the items to equip break is named as such by optimize_tree
    const manaRing = it.items.find((i) => /^Ring/.test(i.slot) && /to maximum Mana/.test(i.text));
    if (manaRing) {
      const mana = (await call("pob_summary")).key_stats.Mana;
      const ot = await call("pob_optimize_tree", { extra_points: 1, time_budget_s: 10, equip: { item_text: "Rarity: RARE\nPlain\nRuby Ring", slot: manaRing.slot }, constraints: { res_cap: false, min: { Mana: Math.floor(mana - 1) } } });
      assert.ok(!ot.error && /the equip breaks it/.test(JSON.stringify(ot.unmet_minimums)), `${f}: ${JSON.stringify(ot).slice(0, 400)}`);
    }
    // Re-wearing an equipped item must give exactly the base value (no stale cache), Full DPS included
    const worn = it.items.find((i) => /^Ring/.test(i.slot)) || it.items[0];
    const cg = await call("pob_compare_gear", { candidates: [{ label: "same", item_text: worn.text, slot: worn.slot }], constraints: { res_cap: false } });
    assert.ok(!cg.error, cg.error);
    assert.equal(cg.results[0].objective_value, cg.base_value, `${f}: ${cg.objective} drifted when re-equipping ${worn.slot}`);
    const sg = await call("pob_suggest_gems", { limit: 3, time_budget_s: 20 });
    assert.ok(!sg.error || /not the main skill/.test(sg.error), `${f}: ${sg.error}`);
    const cfgBefore = (await call("pob_summary")).key_stats;
    const cfg = await call("pob_config", { changed_only: true, limit: 200 });
    assert.ok(!cfg.error, cfg.error);
    assert.ok(cfg.options.every((r) => r.no_effect || typeof r.worth_pct === "number" || r.var === "customMods"), `${f}: every changed option is measured`);
    assert.deepEqual((await call("pob_summary")).key_stats, cfgBefore, `${f}: measuring config worth changed the build`);
    const ru = await call("pob_rank_uniques", { slot: worn.slot, limit: 3, time_budget_s: 20 });
    assert.ok(!ru.error && ru.evaluated > 0, `${f}: ${ru.error}`);
    const rm = await call("pob_rank_mods", { slot: worn.slot, limit: 3, time_budget_s: 20 });
    assert.ok(!rm.error && rm.evaluated > 0, `${f}: ${rm.error}`);
    const self = await call("pob_compare_builds", { code: (await call("pob_export")).code, name: "same" });
    assert.ok(!self.error, self.error);
    assert.equal(Object.keys(self.stats).length, 0, `${f}: a build compared with itself must show no stat difference: ${JSON.stringify(self.stats)}`);
    assert.equal(self.passives.only_in_other.notables_and_keystones.length + self.passives.only_in_other.other_nodes, 0);
    assert.ok(!self.skill_groups.gem_levels && !self.skill_groups.same_skill_other_gems, `${f}: ${JSON.stringify(self.skill_groups)}`);
    const sm = await call("pob_summary");
    const before = sm.key_stats;
    // A "Load" main skill: what_if gives the mana of the skill that deals the damage
    // Attacks: PoB's chance to hit by distance, for the skill that deals most of the damage
    const top = sm.full_dps_skills?.[0];
    if (top?.group && sm.checks?.some((c) => /m away/.test(c))) {
      const hc = await call("pob_explain", { stat: "HitChance", group: top.group, active_skill: top.active_skill });
      assert.ok(hc.formula?.some((l) => /\dm: /.test(l)), `${f}: ${JSON.stringify(hc).slice(0, 300)}`);
    }
    if (top?.group) {
      // A cost multiplier names the supports behind it
      const mc = await call("pob_explain", { stat: "ManaCost", group: top.group, active_skill: top.active_skill });
      if (mc.formula?.some((l) => /cost multiplier/.test(l) && !/x 1\.0000/.test(l))) assert.ok(mc.cost_multiplier_sources?.length > 0, `${f}: ${JSON.stringify(mc).slice(0, 300)}`);
    }
    if (sm.mana_sustain) {
      assert.ok(sm.mana_sustain.skill, `${f}: ${JSON.stringify(sm.mana_sustain)}`);
      const ex = await call("pob_explain", { stat: "ManaNetPerSecond" });
      assert.ok(typeof ex.value === "number" && ex.formula?.length >= 3, `${f}: ${JSON.stringify(ex).slice(0, 300)}`);
    }
    if (sm.checks?.some((c) => /small part of Full DPS/.test(c)) && sm.mana_sustain) {
      const wm = await call("pob_what_if", { scenarios: [{ label: "same" }] });
      assert.ok(wm.results[0].damage_skill_mana?.skill, `${f}: ${JSON.stringify(wm.results[0]).slice(0, 300)}`);
      // Mana as an objective: refused on a "Load" main skill, ranked by damage kept once the damage skill is the main one
      assert.match((await call("pob_suggest_gems", { group: top.group, metric: "ManaNetPerSecond" })).error ?? "", /small part of Full DPS/);
      const ap = await call("pob_apply", { main_skill: top.group, main_active_skill: top.active_skill });
      assert.ok(!ap.error && !(ap.changes?.AverageHit?.after === 0), `${f}: ${JSON.stringify(ap.changes?.AverageHit)}`);
      const mg = await call("pob_suggest_gems", { group: top.group, metric: "ManaNetPerSecond", limit: 5 });
      assert.ok(!mg.error && mg.mana_note && mg.results.every((r) => r.gain > 0 && r.gain_pct === undefined), `${f}: ${mg.error || JSON.stringify(mg.results).slice(0, 300)}`);
      for (let i = 1; i < mg.results.length; i++) assert.ok((mg.results[i - 1].damage_change_pct ?? 0) >= (mg.results[i].damage_change_pct ?? 0) - 0.01 || mg.results[i - 1].needs_kills !== mg.results[i].needs_kills);
      await call("pob_load_build", { file: f });
    }
    const ot = await call("pob_optimize_tree", { remove_points: 2, time_budget_s: 40 });
    assert.ok(!ot.error && ot.after >= ot.before && ot.no_new_violations, `${f}: ${ot.error || JSON.stringify(ot).slice(0, 300)}`);
    assert.deepEqual((await call("pob_summary")).key_stats, before, `${f}: optimize_tree changed the build`);
    // The plan as stored (polish swaps included) gives exactly the number the search reported
    const big = await call("pob_optimize_tree", { remove_points: 6, time_budget_s: 40 });
    // Polish swaps stay within the points the player asked to change
    if (!big.error) assert.ok((big.remove || []).length <= 6, `${f}: remove_points 6 refunds ${(big.remove || []).length} nodes`);
    if (!big.error && big.net_added > 0) {
      const wpb = await call("pob_what_if", { full_dps: big.objective === "FullDPS", scenarios: [{ tree_plan: big.plan_id }] });
      const c = wpb.results[0].changes?.[big.objective];
      assert.ok(c && Math.abs(c.after - big.after) <= 1e-6 * Math.max(1, Math.abs(big.after)), `${f}: plan ${big.after} vs what-if ${JSON.stringify(c)}`);
    }
    const sum = await call("pob_summary");
    if (cg.objective === "FullDPS") assert.ok(Math.abs(cg.base_value - sum.key_stats.FullDPS) / sum.key_stats.FullDPS < 0.001, `${f}: FullDPS ${cg.base_value} vs sidebar ${sum.key_stats.FullDPS}`);
  }
});

test("an old PoB or PoB Verdict: the player is told with the first result, whatever the tool, and again with each build", async (t) => {
  const dir = path.join(buildsDir, "old-pob");
  fs.mkdirSync(dir, { recursive: true });
  const at = Date.now();
  fs.writeFileSync(path.join(dir, "pob-checks.json"), JSON.stringify({ release: { version: "99.0.0", ref: "v99.0.0", at }, server: { version: "98.0.0", at } }));
  const c = await startServer({ POB_MCP_DATA_DIR: dir, POB_MCP_POB_DIR: "" }); // the PoB installed on this PC
  try {
    const first = await call("pob_new_build", { class: "Ranger" }, c);
    if (/is not installed on this PC/.test(first.error ?? "")) return t.skip("no Path of Building installed");
    assert.match(first.pob_advice, /^Tell the player first: .* 99\.0\.0 is out.*Offer to update it for them now/);
    assert.match(first.pob_verdict_update, /^PoB Verdict 98\.0\.0 is out.*offer to update it for them.*install\.ps1 \| iex/);
    const second = await call("pob_summary", {}, c);
    assert.equal(second.pob_advice, undefined); assert.equal(second.pob_verdict_update, undefined);
    const file = path.join(root, "evals", "fixtures", "fireball-sorceress.txt");
    assert.match((await call("pob_load_build", { file }, c)).pob_advice, /99\.0\.0 is out/);
  } finally { await c.close(); }
});
