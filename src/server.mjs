#!/usr/bin/env node
// MCP server (stdio) for Path of Building PoE2. Local only: it drives the player's own PoB install,
// never asks for a POESESSID cookie and never calls pathofexile.com trade or account endpoints.
import fs from "node:fs";
import path from "node:path";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import { Engine } from "./engine.mjs";
import { decodeCode, encodeCode, fetchCode, readBuildFile } from "./codes.mjs";
import { buildsDir } from "./locate.mjs";

const VERSION = "0.28.0";
const log = (m) => process.stderr.write(`[pob-mcp] ${m}\n`);
const engine = new Engine({ log });
// Loaded up front by clients (tool search keeps only names and these instructions in context): keywords first.
const INSTRUCTIONS = `Path of Exile 2 build analysis and min-maxing with Path of Building (PoB), computed by the player's own PoB install.
Start with pob_load_build (PoB code, pobb.in link or file) or pob_new_build, then pob_summary.
- Every number must come from these tools; PoB is the reference. Never invent or estimate a number.
- DPS depends on the enemy and the config: pob_summary shows both (enemy type and resistances, options the player changed). Compare options under the same objective, enemy and config.
- pob_explain shows PoB's own formula and the modifiers behind any stat, with their source: use it to explain before recommending.
- Comparison and search tools never change the build. Only pob_apply and pob_config set do; ask the player first.
- Lead with gains you are sure of: pob_gear_score rates each equipped rare and measures a better copy of it, which changes nothing else in the build. Gem, passive and config changes depend on what the player can change: present them as options with their condition.
- Gains do not add up: test the final combination in one pob_what_if scenario before quoting it.
- No prices and no trade requests: say what to look for, not what it costs.`;
const server = new McpServer({ name: "pob-verdict", version: VERSION }, { instructions: INSTRUCTIONS });

const MAX_TEXT = 60_000; // keep tool results small enough for any context window
// Compact JSON (a third fewer tokens than indented). The same object goes in structuredContent, which clients
// such as Claude Code give the model as exact fields instead of the text.
function reply(obj) {
  const text = JSON.stringify(obj);
  if (text.length > MAX_TEXT) return { content: [{ type: "text", text: text.slice(0, MAX_TEXT) + "\n…(truncated)" }] };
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
const tool = (name, config, fn) => server.registerTool(name, config, async (args) => {
  try { return reply(shortenNote(name, await fn(args ?? {}))); } catch (e) { return fail(e); }
});
const RO = { readOnlyHint: true, openWorldHint: false };

const equipItem = z.object({
  item_text: z.string().max(10_000).optional().describe("Item as copied in game with Ctrl+C, or PoB item text"),
  unique: z.string().max(100).optional().describe("Or a unique item by name, from PoB's list (average rolls)"),
  slot: z.string().optional().describe("Slot name, e.g. 'Weapon 1', 'Body Armour', 'Ring 2'. Default: the item's natural slot"),
});
const gearOption = equipItem.extend({ label: z.string().optional().describe("Short name, e.g. 'axe from the stash'") });
const configMap = z.record(z.string(), z.union([z.boolean(), z.number(), z.string()]))
  .describe("PoB config options by var name (find them with pob_config), e.g. {\"usePowerCharges\": true, \"enemyIsBoss\": \"Pinnacle\", \"conditionEnemyShocked\": true}. The value \"default\" resets an option.");
const gemChange = z.object({
  group: z.number().int().min(1).describe("Skill group index from pob_get_skills"),
  replace: z.string().optional().describe("Gem to swap out (use with 'with')"),
  with: z.string().optional().describe("Gem to put in its place"),
  add: z.string().optional().describe("Gem to add to the group"),
  remove: z.string().optional().describe("Gem to remove from the group (with 'add': swap it in place)"),
  gem: z.string().optional().describe("Gem to modify in place (level, quality, enabled)"),
  level: z.number().int().min(1).max(40).optional(),
  quality: z.number().int().min(0).max(30).optional(),
  enabled: z.boolean().optional().describe("With 'gem': that gem on or off. Alone: the whole group (not the main skill's)"),
}).describe("One gem change: {group, replace, with} | {group, add} | {group, remove} | {group, gem, level?, quality?, enabled?} | {group, enabled}");
const switchAttributes = z.record(z.string(), z.enum(["str", "dex", "int"])).describe("Allocated attribute nodes to switch, {\"46554\": \"str\"}: free, no point spent (e.g. raise the lowest attribute for Jack of all Trades, or meet a requirement)");
const scenario = z.object({
  label: z.string().optional().describe("Short name shown in the result"),
  allocate: z.array(z.number().int()).optional().describe("Passive node ids to add (paths are added too, nearest node first, so a path can go through another listed node); the result's passive_points is the total cost"),
  deallocate: z.array(z.number().int()).optional().describe("Allocated node ids to remove (nodes that depend on them go too)"),
  switch_attributes: switchAttributes.optional(),
  equip: z.union([equipItem, z.array(equipItem).max(10)]).optional().describe("One item, or several (e.g. a two-handed weapon and the ring that keeps resistances capped)"),
  tree_plan: z.number().int().min(1).optional().describe("plan_id from pob_optimize_tree: this exact passive tree (combine it with gems or items)"),
  gems: z.array(gemChange).max(10).optional().describe("Gem changes for this scenario"),
  config: configMap.optional().describe("Config changes for this scenario only: 'before' keeps the build's config, so the gain mixes the config change with the scenario's other changes. To compare plans under another config, use the top-level config instead"),
});

// A build given as a code, a paste link, a file or raw XML.
const buildSource = {
  code: z.string().optional().describe("Path of Building export code"),
  url: z.string().optional().describe("https link to pobb.in, pastebin.com or rentry.co"),
  file: z.string().optional().describe("Path to a .xml build or a text file holding a code"),
  xml: z.string().optional().describe("Raw PoB XML"),
};
async function sourceXml({ code, url, file, xml }) {
  const given = [code, url, file, xml].filter(Boolean).length;
  if (given !== 1) throw new Error("Give exactly one of: code, url, file, xml.");
  let source = xml;
  if (code) source = decodeCode(code);
  if (url) source = decodeCode(await fetchCode(url));
  if (file) source = readBuildFile(file);
  if (!/<PathOfBuilding2\b/.test(source)) throw new Error("Not a PoE2 Path of Building build.");
  return source;
}

tool("pob_status", {
  title: "Path of Building status",
  description: "Shows which Path of Building install is used, its version, and whether a build is loaded. Starts the engine if needed (a few seconds).",
  annotations: RO,
}, async () => {
  const info = await engine.start();
  const st = await engine.call("status");
  return {
    server: VERSION, pob_version: info.version, pob_dir: info.root, layout: info.layout, engine_start_ms: info.startMs,
    headless_files: info.shim, compatibility: info.compat, ...st,
    ...(info.compat?.compatible === false ? { warning: "This Path of Building version changed internals this server relies on: results may fail. Update pob-verdict." } : {}),
  };
});

tool("pob_load_build", {
  title: "Load a build",
  description: "Loads a PoE2 build into Path of Building from a PoB code, a pobb.in / pastebin / rentry link, a local .xml or code file, or raw XML. Returns the build summary. Replaces the current build.",
  inputSchema: { ...buildSource, name: z.string().optional().describe("Name for this build in the conversation") },
  annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: true },
}, async (a) => {
  const xml = await sourceXml(a);
  return engine.call("load_xml", { xml, name: a.name || (a.url ? a.url : a.file ? path.basename(a.file) : "build") });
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
}, async (a) => engine.call("new_build", a));

tool("pob_summary", {
  title: "Build summary",
  description: "Class, level, main skill, key stats (DPS, life, ES, EHP, max hits, resistances…), PoB's own sidebar lines and warnings, active config, passive points used and available, the skills Full DPS adds up, and the assumptions to question (checks). Start here before giving advice.",
  annotations: RO,
}, async () => engine.call("summary"));

tool("pob_explain", {
  title: "Why a number is what it is",
  description: "Explains one PoB output the way PoB's Calcs tab does: the formula (e.g. average hit x cast rate, base x increased x more), and every modifier behind it with its source (passive node, item and slot, gem, config, quest). For hit damage and DPS it also lists the skill's damage, crit and speed modifiers and the related outputs, so you can follow the chain (TotalDPS -> AverageHit -> LightningHitAverage -> Speed). Use it to understand a build before changing it, and to explain a gain or a loss. Pass enemy, config or gems to explain under a corrected config or with a candidate gem, without changing the build. Read-only.",
  inputSchema: {
    stat: z.string().max(60).describe("PoB output name from pob_summary key_stats or related_outputs: TotalDPS, AverageHit, Speed, CritChance, CritMultiplier, LightningHitAverage, Life, EnergyShield, FireResist, Armour, Evasion…"),
    group: z.number().int().min(1).optional().describe("Skill group index from pob_get_skills (default: the main skill)"),
    active_skill: z.number().int().min(1).optional().describe("Which active skill of the group, when its gem grants several (pob_get_skills active_skills, 1-based; default: the group's main one)"),
    limit: z.number().int().min(1).max(100).optional().describe("Max modifiers listed (default 40): 'more' multipliers first, then increased, then flat, largest first in each"),
    enemy: z.enum(["None", "Boss", "Pinnacle", "Uber"]).optional().describe("Enemy for this explanation only (default: the build's config)"),
    config: z.record(z.string(), z.union([z.boolean(), z.number(), z.string()])).optional().describe("Config options for this explanation only, as in pob_what_if (e.g. {\"conditionEnemyShocked\": false})"),
    gems: z.array(gemChange).max(10).optional().describe("Gem changes for this explanation only, as in pob_what_if: explain a candidate support without applying it"),
  },
  annotations: RO,
}, async (a) => engine.call("explain", a));

tool("pob_get_skills", {
  title: "Skill groups",
  description: "Lists the build's skill groups with gems, which one is the main skill, and which count toward Full DPS. effective_level is a gem's level after '+N to level' modifiers (from items, for example), when it differs. Use an index with pob_apply main_skill to change the main skill.",
  annotations: RO,
}, async () => engine.call("skills"));

tool("pob_get_items", {
  title: "Equipped items",
  description: "Lists equipped items per slot with their full text: both weapon sets, and jewels with their socket's node id and whether it is allocated.",
  annotations: RO,
}, async () => engine.call("items"));

tool("pob_search_tree", {
  title: "Search the passive tree",
  description: "Finds passive nodes by name or stat text (e.g. 'life', 'critical', 'Raw Power'), or lists the allocated tree (allocated_only). Returns ids, stats and the point cost to reach unallocated nodes, cheapest first. 'conditional' marks stats that depend on a config condition; 'conditions' names the option, whether it must be on or off, and whether the config meets it now.",
  inputSchema: {
    query: z.string().describe("Case-insensitive text matched against node names and stat lines"),
    type: z.enum(["Normal", "Notable", "Keystone", "Socket"]).optional(),
    include_allocated: z.boolean().optional(),
    allocated_only: z.boolean().optional().describe("Only the allocated nodes (with query \"\" this lists the whole current tree)"),
    limit: z.number().int().min(1).max(300).optional(),
  },
  annotations: RO,
}, async (a) => engine.call("search_tree", a));

tool("pob_what_if", {
  title: "Compare changes without applying them",
  description: "Evaluates up to 25 scenarios against the current build with PoB's calculator and returns only the stats that change. A scenario can combine passives to add or remove, a respec plan, items to equip, gem changes and config changes: test a full plan as one scenario. Nothing is modified. Use this to compare options before pob_apply.",
  inputSchema: {
    scenarios: z.array(scenario).min(1).max(25),
    full_dps: z.boolean().optional().describe("Compute Full DPS (all skills). Default: on when the build uses Full DPS"),
    level: z.number().int().min(1).max(100).optional().describe("Compute the base and every scenario at this character level (stats and passive point budget): for points the player will have"),
    config: configMap.optional().describe("Config used for the base and every scenario (e.g. compare everything against a Pinnacle boss)"),
    why: z.boolean().optional().describe("Also list, per scenario, the modifier totals that moved (e.g. FirePenetration BASE 87 -> 117, enemy FireResist): why the stats changed. Slower"),
  },
  annotations: RO,
}, async (a) => engine.call("what_if", a, { timeoutMs: 120_000 }));

tool("pob_apply", {
  title: "Change the build",
  description: "Applies changes to the loaded build: config, gem changes, equip items, allocate or remove passives, add a skill group, set the main skill or the level. If anything fails, the build is left as it was. Returns what changed. Use pob_export to get the new code.",
  inputSchema: {
    equip: z.union([equipItem, z.array(equipItem).max(10)]).optional().describe("One item or a list (e.g. a weapon and the ring that keeps resistances capped)"),
    allocate: z.array(z.number().int()).optional(),
    attribute: z.enum(["str", "dex", "int"]).optional().describe("Choice for attribute nodes allocated on the way (default str)"),
    deallocate: z.array(z.number().int()).optional(),
    switch_attributes: switchAttributes.optional(),
    add_skill: z.string().optional().describe("Skill group in PoB paste format, e.g. 'Fireball 20/0  1' (one gem per line: Name level/quality  count)"),
    main_skill: z.number().int().min(1).optional().describe("Index from pob_get_skills"),
    main_active_skill: z.number().int().min(1).optional().describe("When the main group's gem grants several skills (pob_get_skills active_skills), which one is the main skill (1-based)"),
    level: z.number().int().min(1).max(100).optional(),
    gems: z.array(gemChange).max(20).optional(),
    config: configMap.optional(),
    tree_plan: z.number().int().min(1).optional().describe("plan_id from pob_optimize_tree: applies that exact passive tree"),
  },
  annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false },
}, async (a) => engine.call("apply", a));

tool("pob_compare_gear", {
  title: "Decide between items under constraints",
  description: "Answers questions like 'which of these 3 weapons is best against a boss while keeping my resistances capped, and if the best one breaks a cap, can a ring I own fix it?'. Every option is computed by Path of Building under the same combat config. Returns a verdict, why the raw winner may lose, and the best fix from the owned items. Nothing is changed.",
  inputSchema: {
    candidates: z.array(gearOption).min(1).max(12).describe("The items to choose between (usually for the same slot)"),
    owned: z.array(gearOption).max(12).optional().describe("Items the player already has, tried in other slots to fix a broken constraint"),
    objective: z.string().optional().describe("PoB output to maximise: FullDPS (default when the build has it), CombinedDPS, TotalEHP, Life…"),
    enemy: z.enum(["None", "Boss", "Pinnacle", "Uber"]).optional().describe("Evaluate every option against this enemy (PoB's 'Is the enemy a Boss?'); default: the build's own config"),
    config: configMap.optional().describe("Other config used for every option (charges, buffs, enemy state)"),
    constraints: z.object({
      res_cap: z.boolean().optional().describe("Fire/Cold/Lightning must stay at their cap (default true)"),
      chaos_cap: z.boolean().optional(),
      keep_spirit: z.boolean().optional().describe("Unreserved Spirit must stay >= 0 (default true)"),
      requirements: z.boolean().optional().describe("Strength, Dexterity and Intelligence must stay at the requirements of the items and gems (default true)"),
      min: z.record(z.string(), z.number()).optional().describe("Minimums on PoB outputs, e.g. {\"Life\": 3000, \"TotalEHP\": 20000}"),
    }).optional(),
  },
  annotations: RO,
}, async (a) => engine.call("compare_gear", a, { timeoutMs: 180_000 }));

tool("pob_suggest_nodes", {
  title: "Best passive points",
  description: "Ranks reachable passive nodes by gain per point for one stat, by actually computing each path in PoB. The gain covers the whole path ('via' lists the other nodes on it). Read-only.",
  inputSchema: {
    metric: z.string().optional().describe("PoB output name: CombinedDPS (default), FullDPS, Life, EnergyShield, TotalEHP, Mana, Spirit, Armour, Evasion…"),
    max_cost: z.number().int().min(1).max(10).optional().describe("Max points to reach a node (default 5)"),
    enemy: z.enum(["None", "Boss", "Pinnacle", "Uber"]).optional().describe("Rank against this enemy; default: the build's own config"),
    config: configMap.optional().describe("Config used for the ranking, e.g. {\"conditionEnemyShocked\": false}"),
    gems: z.array(gemChange).max(10).optional().describe("Gem changes to rank under, e.g. the support the player plans to add"),
    notables_only: z.boolean().optional(),
    include_ascendancy: z.boolean().optional(),
    limit: z.number().int().min(1).max(30).optional(),
  },
  annotations: RO,
}, async (a) => engine.call("suggest_nodes", a, { timeoutMs: 120_000 }));


const gearGoal = {
  objective: z.string().optional().describe("PoB output to maximise: FullDPS (default when the build has it), CombinedDPS, TotalEHP, Life, EnergyShield…"),
  enemy: z.enum(["None", "Boss", "Pinnacle", "Uber"]).optional().describe("Evaluate against this enemy (its resistances, and the damage it deals, which EHP and max hit use); default: the build's own config"),
  config: configMap.optional().describe("Other config used for every option"),
  time_budget_s: z.number().min(1).max(110).optional(),
};

tool("pob_find_items", {
  title: "Search Path of Building's item data",
  description: "Searches PoB's own item data: unique items (default) or base types. Filter by text (name or any mod line), by slot (only items that fit it) and by level requirement. Returns mods with their roll ranges.",
  inputSchema: {
    kind: z.enum(["unique", "base"]).optional(),
    query: z.string().optional().describe("Case-insensitive text in the name, base or mods, e.g. 'Atziri', 'critical', 'energy shield'"),
    slot: z.string().optional().describe("Only items that fit this slot, e.g. 'Weapon 1', 'Body Armour', 'Ring 1'"),
    sub_type: z.string().optional().describe("Base types only: one kind, e.g. 'Evasion/Energy Shield' (the result's sub_types lists them)"),
    max_level: z.number().int().min(1).max(100).optional(),
    limit: z.number().int().min(1).max(100).optional(),
  },
  annotations: RO,
}, async (a) => engine.call("find_items", a));

tool("pob_rank_uniques", {
  title: "Best uniques for a slot",
  description: "Tries every unique item that fits a slot in place of the current one and ranks them for this build, under the same constraints as pob_compare_gear (resistance caps, spirit, minimums) and the same enemy/config. Also lists stronger uniques that break a constraint, and why. Each one is computed in PoB. Nothing is changed.",
  inputSchema: {
    slot: z.string().describe("Slot to fill, e.g. 'Body Armour', 'Weapon 1', 'Ring 2', 'Amulet'"),
    any_weapon_type: z.boolean().optional().describe("Weapon slots: also rank other weapon types than the current one (the skills may not work with them)"),
    ...gearGoal,
    constraints: z.object({
      res_cap: z.boolean().optional().describe("Fire/Cold/Lightning must stay at their cap (default true)"),
      chaos_cap: z.boolean().optional(),
      keep_spirit: z.boolean().optional().describe("Unreserved Spirit must stay >= 0 (default true)"),
      requirements: z.boolean().optional().describe("Strength, Dexterity and Intelligence must stay at the requirements of the items and gems (default true)"),
      min: z.record(z.string(), z.number()).optional().describe("Minimums on PoB outputs, e.g. {\"Life\": 3000}"),
    }).optional(),
    max_level: z.number().int().min(1).max(100).optional().describe("Highest level requirement (default: the character's level)"),
    query: z.string().optional().describe("Only uniques whose name or mods contain this text"),
    limit: z.number().int().min(1).max(30).optional(),
  },
  annotations: RO,
}, async (a) => engine.call("rank_uniques", a, { timeoutMs: 120_000 }));

tool("pob_rank_mods", {
  title: "What each affix is worth",
  description: "For a slot, takes every prefix and suffix that can roll on the base (best tier at the item level), adds each one on its own to the current item (or to an empty base) and ranks them by measured gain for this build. Answers 'what should I look for on my next ring?'. Nothing is changed.",
  inputSchema: {
    slot: z.string().describe("Slot, e.g. 'Ring 1', 'Gloves', 'Weapon 1'"),
    base: z.string().optional().describe("Base type (default: the base of the item in that slot)"),
    on: z.enum(["current", "empty"]).optional().describe("'current' (default): add each affix to the current item; 'empty': to an empty base"),
    item_level: z.number().int().min(1).max(100).optional().describe("Default: the current item's level (82 on an empty base)"),
    roll: z.number().min(0).max(1).optional().describe("Roll within the tier: 0 lowest, 0.5 average (default), 1 highest"),
    show_tiers: z.boolean().optional().describe("List every tier of each mod group shown (id, item level, range): for trade minimums"),
    ...gearGoal,
    limit: z.number().int().min(1).max(60).optional(),
  },
  annotations: RO,
}, async (a) => engine.call("rank_mods", a, { timeoutMs: 120_000 }));

tool("pob_gear_score", {
  title: "Score the equipped rares",
  description: "Rates each equipped rare: every affix's tier and roll against the best tier of its group (score /100: six best-tier affixes at top roll), what each affix is worth to this build, and the gain if the same item had every affix perfect. Slots ranked by that gain: the surest upgrades to look for, since nothing else in the build changes. Nothing is changed.",
  inputSchema: {
    slots: z.array(z.string()).max(12).optional().describe("Slots to score (default: every gear slot of the weapon set the main skill uses)"),
    ...gearGoal,
    time_budget_s: z.number().int().min(10).max(300).optional().describe("Default 90"),
  },
  annotations: RO,
}, async (a) => engine.call("gear_score", a, { timeoutMs: 330_000 }));

tool("pob_craft_item", {
  title: "Make a realistic rare item",
  description: "Builds a rare item from a base type and up to 3 prefixes and 3 suffixes that PoB's data says can roll on it (best tier at the item level, one per mod group). Returns item text to test with pob_compare_gear, pob_what_if or pob_apply, e.g. to see what an ideal upgrade would give.",
  inputSchema: {
    base: z.string().describe("Base type, e.g. 'Sapphire Ring' (search with pob_find_items kind 'base')"),
    mods: z.array(z.string()).min(1).max(6).describe("Affix ids from pob_rank_mods (any tier of PoB's data, e.g. a lower one for a trade minimum), or text like 'to maximum Life', 'Cold Resistance' (best tier)"),
    item_level: z.number().int().min(1).max(100).optional().describe("Default 82"),
    roll: z.number().min(0).max(1).optional().describe("0 lowest, 0.5 average (default), 1 highest"),
    name: z.string().max(60).optional(),
  },
  annotations: RO,
}, async (a) => engine.call("craft_item", a));

tool("pob_optimize_tree", {
  title: "Respec the passive tree",
  description: "Frees the passive points that are worth least for the objective and spends them (plus any extra_points) where they are worth most, one step at a time on the real tree, every step computed in PoB. Constraints hold at each step, and by default Life, Energy Shield and EHP may not drop. Returns the net nodes to remove and to add, the stat changes and a plan_id; nothing is changed until pob_apply tree_plan=plan_id. Greedy search: a strong respec, not a proven optimum.",
  inputSchema: {
    equip: z.union([equipItem, z.array(equipItem).max(10)]).optional().describe("Items to plan the respec around (equipped during the search; every number includes them)"),
    remove_points: z.number().int().min(0).max(40).optional().describe("Points to free and spend again (respec size)"),
    extra_points: z.number().int().min(0).max(40).optional().describe("New points to spend, e.g. after levelling"),
    ...gearGoal,
    constraints: z.object({
      res_cap: z.boolean().optional().describe("Fire/Cold/Lightning must stay at their cap (default true)"),
      chaos_cap: z.boolean().optional(),
      keep_spirit: z.boolean().optional().describe("Unreserved Spirit must stay >= 0 (default true)"),
      requirements: z.boolean().optional().describe("Strength, Dexterity and Intelligence must stay at the requirements of the items and gems (default true)"),
      min: z.record(z.string(), z.number()).optional().describe("Minimums on PoB outputs, e.g. {\"Life\": 3000}"),
    }).optional(),
    defence_tolerance_pct: z.number().min(0).max(100).optional().describe("How much Life, Energy Shield and EHP may drop, in % (default 0; 100 = ignore defences)"),
    keep: z.array(z.number().int()).optional().describe("Node ids that must stay allocated"),
    allocate: z.array(z.number().int()).max(10).optional().describe("Node ids to take first with their path (a jewel socket, a notable the player wants), then kept. Unless remove_points is given, as many points are freed as they cost, so the plan fits the tree's points"),
    avoid: z.array(z.number().int()).optional().describe("Node ids never to take (e.g. a keystone the player does not want)"),
    gems: z.array(gemChange).max(10).optional().describe("Gem changes to plan under, e.g. the support the player plans to add"),
    protect: z.string().optional().describe("PoB output to keep as high as possible between equal choices (default with a defensive objective: FullDPS if the build uses it, else CombinedDPS)"),
    protect_tolerance_pct: z.number().min(0).max(100).optional().describe("Never let the protected stat drop by more than this % (default: no floor, it only breaks ties)"),
    allow_keystone_removal: z.boolean().optional().describe("Let the search remove allocated keystones (default false: PoB often gives them no value, yet they define the build)"),
    include_ascendancy: z.boolean().optional().describe("Also respec ascendancy points (default false)"),
    attribute: z.enum(["str", "dex", "int"]).optional().describe("Choice for attribute nodes on new paths (default: the build's current choice)"),
  },
  annotations: RO,
}, async (a) => engine.call("optimize_tree", a, { timeoutMs: 120_000 }));

tool("pob_config", {
  title: "Combat configuration",
  description: "Reads or changes Path of Building's Configuration tab: charges, buffs, enemy type and state (shocked, cursed…), on full life, etc. DPS depends heavily on it. Without 'set', lists options (only those relevant to this build, unless include_hidden) with their current value. With 'set', changes them and returns the stat changes. To test config without changing the build, use pob_what_if config.",
  inputSchema: {
    query: z.string().optional().describe("Filter by option name or label, e.g. 'charge', 'shock', 'boss', 'flask'"),
    changed_only: z.boolean().optional().describe("Only options that differ from PoB's default"),
    include_hidden: z.boolean().optional().describe("Also list options PoB hides for this build"),
    limit: z.number().int().min(1).max(200).optional(),
    set: configMap.optional().describe("Options to change"),
  },
  annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
}, async (a) => engine.call("config", a));

tool("pob_suggest_gems", {
  title: "Best support gems",
  description: "Ranks every support gem that can support a skill group by its measured gain, computed in PoB one by one (like PoB's 'sort by DPS' gem list). Either in a new socket (default) or in place of an existing support ('replace'). Read-only.",
  inputSchema: {
    group: z.number().int().min(1).optional().describe("Skill group index from pob_get_skills (default: the main skill)"),
    replace: z.string().optional().describe("Name of a support in the group to replace; omit to test adding one"),
    exclude_lineage: z.boolean().optional().describe("Leave out lineage supports (rare, unique-like gems)"),
    also_groups: z.array(z.number().int().min(1)).optional().describe("Other groups that get the same change (twin_groups: groups with the same gems, e.g. two parts of one skill)"),
    metric: z.string().optional().describe("PoB output to maximise: FullDPS (default when the group counts in Full DPS), CombinedDPS, TotalDot, AverageHit…"),
    quality: z.number().int().min(0).max(30).optional().describe("Quality for the tested gems (default 0)"),
    config: configMap.optional().describe("Config used for the ranking (e.g. a Pinnacle boss)"),
    enemy: z.enum(["None", "Boss", "Pinnacle", "Uber"]).optional().describe("Rank against this enemy (None: map monsters); default: the build's own config"),
    limit: z.number().int().min(1).max(30).optional(),
    time_budget_s: z.number().min(1).max(110).optional(),
  },
  annotations: RO,
}, async (a) => engine.call("suggest_gems", a, { timeoutMs: 120_000 }));

tool("pob_compare_builds", {
  title: "Compare two builds",
  description: "Compares the loaded build with another one (a code, link, file or XML): key stats including Full DPS, passives only in one of them (what each notable and the other whole tree is worth in the loaded build), items that differ per slot (lines, the other item's text and what it is worth in the loaded build), skill groups and gem levels, and config differences. The loaded build stays loaded. To compare two outside builds, load the first with pob_load_build.",
  inputSchema: { ...buildSource, name: z.string().optional().describe("Name for the other build") },
  annotations: { readOnlyHint: true, openWorldHint: true },
}, async (a) => {
  const xml = await sourceXml(a);
  return engine.call("compare_builds", { xml, name: a.name || (a.url ? a.url : a.file ? path.basename(a.file) : "other build") }, { timeoutMs: 120_000 });
});

tool("pob_export", {
  title: "Export the build",
  description: "Returns the current build as a Path of Building code (paste it in PoB: Import/Export > Import from code). Optionally saves it to the player's PoB Builds folder when the user asks for it.",
  inputSchema: {
    save_as: z.string().optional().describe("File name to save in the PoB Builds folder (only when the user asked to save)"),
    overwrite: z.boolean().optional(),
  },
  annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false },
}, async ({ save_as, overwrite }) => {
  const { xml } = await engine.call("export");
  const out = { code: encodeCode(xml) };
  if (save_as) {
    const name = save_as.replace(/[<>:"/\\|?*\x00-\x1f]/g, "_").replace(/\.xml$/i, "").slice(0, 100);
    const dir = buildsDir();
    if (!fs.existsSync(dir)) throw new Error(`PoB Builds folder not found: ${dir} (set POB_MCP_BUILDS_DIR)`);
    const file = path.join(dir, name + ".xml");
    if (fs.existsSync(file) && !overwrite) throw new Error(`${file} already exists; ask the user before overwriting.`);
    fs.writeFileSync(file, xml, "utf8");
    out.saved_to = file;
    out.note = "Open it in Path of Building from the build list.";
  }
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
6. End with the 3 best changes ranked by impact, each with its measured gain, and ask before applying anything with pob_apply.`,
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

process.on("SIGINT", () => { engine.close(); process.exit(0); });
process.stdin.on("close", () => { engine.close(); process.exit(0); });
await server.connect(new StdioServerTransport());
log(`v${VERSION} ready on stdio`);
