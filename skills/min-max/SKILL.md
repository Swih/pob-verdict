---
name: min-max
description: Analyse, improve and min-max a Path of Exile 2 build with Path of Building (PoB Verdict tools). Use when the user shares a PoB code or a pobb.in link, wants to compare with top players, asks why their DPS or defences are what they are, wants upgrades (gear, uniques, affixes to look for, support gems, passive points, respec), or has to choose between items.
---

# Min-maxing a PoE2 build with PoB Verdict

The `pob_*` tools run Path of Building itself. Every number you give must come from a tool call: PoB is the reference, your memory of the game is not. When a tool cannot answer something (prices, drop rates, league mechanics PoB doesn't model), say so.

## 1. Read the build before judging it

1. `pob_load_build` (`clipboard` when the player just copied the code, else code, pobb.in link or file), then `pob_summary`. When `pob_advice` says the player's PoB is old or missing, tell them that before anything else and offer `pob_update` (it opens their PoB: wait for their yes), since new items and skills are missing from an old PoB. When it names `pob_update` with channel `dev`, call that at once. When `main_skill_missing` is true, the export lost the damage skill: ask for its name, level and supports, put it back with `pob_apply` (`add_skill`, `main_skill`), and give no DPS before that. Read the main skill, the warnings and the key stats.
2. The summary's `enemy` is what DPS is computed against (PoB's default is a level 82 pinnacle boss with 50% elemental resistances; `conditions` are the states the config puts on it), and its `config` lists what the player changed. `pob_config changed_only=true` gives the labels and what each option is worth (`worth_pct`, `ehp_worth_pct`). Its `checks` name assumptions to question first: an enemy state the main skill cannot cause, a skill that cannot be cast nonstop (`mana_sustain`). Custom modifiers are flagged with what they are worth: a buff the player lacks can be most of the DPS. Flag the others the player may not have in real fights, such as charges or buffs that are never up. `pob_what_if` and `pob_compare_gear` repeat these `checks`, and give `seconds_of_casting` per option when mana runs out. Measure each one with `pob_what_if` config. When one does not hold, pass the corrected `config` to every later call. If the build uses Full DPS, the objective is `FullDPS`; otherwise `CombinedDPS`. `full_dps_skills` shows which skills deal it, with their `group` and `active_skill`: when the main skill is a small part (a "Load" skill, an aura), explain the skill that deals the damage with `pob_explain group` and `active_skill`. Two groups with the same gems can count two parts of one skill (Projectile, Pulse). The checks also flag gems this PoB has no data for (a build from a newer version) jewels in sockets that are not allocated, and item lines PoB cannot read (no number counts them).
3. `pob_explain` on the stat that matters (`TotalDPS`, `AverageHit`, `CritChance`, `Life`, `FireResist`…). It shows PoB's own formula and every modifier with its source. For DPS, `effective_multipliers` shows the enemy side: resistance, penetration, and damage taken (shock, exposure). Use it to explain *why* before proposing *what*, and to find weak links: a low hit chance, an uncapped resistance, few "more" multipliers, penetration beyond the enemy's resistance, a crit chance too low for the crit investment. Pass it the corrected `config` (or `gems`) so its numbers match the other calls.

## 2. See what the best players do

Once the build is read, offer the comparison (do it at once when the player asks for upgrades and no goal is closer):

1. `pob_meta clipboard=true` with the player's `league` (ask for it, never guess). Give them the `link` and the steps: sort by DPS or level, open 3 or 4 characters near the top who play the same skill, click the button that copies their PoB code. Say that PoB codes copied in the next 15 minutes are collected and any other text is ignored.
2. When they say it is done, the same call compares. Never fetch poe.ninja yourself.
3. Read `players` first: another main skill or a low `tree_in_common_pct` is another variant, not a model to copy. `main_skill_missing` means the site's export lost their skill: compare their passives and gear, not their damage.
4. Report three things: what they share that pays for this build (`you_lack`, by `gain_pct` and `ehp_gain_pct`), the gear affixes they all wear (`gear_affixes_they_share`), and what only this build has (`only_you`), worth least first. Quote what PoB measures, never the share alone, and test the final pick in one `pob_what_if`.

## 3. Agree on the goal

State, or ask when it changes the answer:
- **Objective**: boss DPS (`enemy: "Pinnacle"` or `"Uber"`), mapping (`"None"`), or a defence (`TotalEHP`, `Life`, `EnergyShield`).
- **Constraints**: elemental resistances stay capped (default), Spirit stays ≥ 0 (default), minimums such as `{"Life": 4000}`. A DPS gain that uncaps a resistance is usually a loss. Say so.
- **Budget**: how many passive points can move, which slots are open to change, whether uniques are acceptable.
- **What is fixed**: a player often cannot or will not change some choices (a lineage support they cannot get, a support kept for comfort, a respec). Ask before building a plan on them.

Pass the same `objective`, `enemy`, `config` and `constraints` to every comparison, so that the numbers stay comparable.

## 4. Find candidates, cheapest lever first

Lead with the gains you are sure of. A better copy of an equipped item changes nothing else in the build: start with `pob_gear_score`. Present gem, passive and config changes as options, each with what it rests on, and not as orders.

| Lever | Tool | Notes |
|---|---|---|
| Sure gear upgrades | `pob_gear_score` | Each equipped rare: `score` /100 (every affix against the top roll of its group's best tier), what each affix is worth to the build (`worth_pct`, `ehp_worth_pct`), and the gain of a better copy of the item (`best_tiers_average_roll` is a realistic target, `perfect` the ceiling). `if_best_pct` names the affix to upgrade first. Worth 0 with `needed_for` (a requirement) or `not_measured` (leech, regeneration, mana, flasks) does not mean useless. `trade_search` is a link for the player to open (pass `league`): give it as is, never fetch it |
| Config the player really has | `pob_what_if` with `config` | Before anything else: a wrong assumption can hide every other number |
| Support gems | `pob_suggest_gems` | `current_supports` shows what each support in place is worth and its mana cost. A support with `measured_little` is often kept for what PoB does not count (area, projectile speed, seals, whirlwinds, comfort): `what_it_does` says what it is for. Never tell the player to drop one from its worth alone: ask. `best_with_useless_support_replaced` is the best pair with that socket freed. `exclude_lineage` drops lineage supports; `changes` shows side effects (an ailment lost, mana cost up). `needs` says what a support depends on (Ferocity: a Frenzy Charge): check the player has it. `twin_groups` are groups with the same gems: pass them in `also_groups` to change them together. `needs_kills` marks supports that work when enemies die (listed last against a boss), `limited_use` those that restrict when the skill can be used (Hit and Run): PoB counts them as if used nonstop; `group_full` says the gem already holds 5 supports |
| A few passive points | `pob_suggest_nodes` | Gain per point for the whole path (`via`); `target_gain` is what the named node adds by itself. Accepts `config`, and `gems` to rank under a planned gem. `include_ascendancy` ranks the ascendancy's nodes apart, with the points left |
| Respec | `pob_optimize_tree` (`remove_points`, `extra_points`; `allocate` takes nodes the player wants, such as a jewel socket, and frees what they cost). `switch_attributes` in `pob_what_if` / `pob_apply` changes an attribute node's choice for free. `method: "exact"` for a second opinion (slower): it returns the better of the exact and greedy plans, both results in `compared`, and `guarantee` (what the plan kept proves). `repair: true` when a constraint is broken now (uncapped resistance, attribute requirement, Spirit, a minimum): the cheapest plan that fixes it; what is `out_of_reach` is left to gear (`repaired: "partly"`) while the rest is fixed; `costly` sends to a gear fix instead | Defences may not drop unless `defence_tolerance_pct` allows it; a defensive objective keeps as much damage as it can (`protected`), and `protect_tolerance_pct` caps that loss. Keystones stay unless `allow_keystone_removal`. `avoid` keeps out nodes the player does not want, `gems` plans under a gem change, `equip` around an item the player will buy. Read `keystones_taken` drawbacks. `constraints_ok` is false while any constraint is broken; `no_new_violations` says the plan broke nothing new, and `stopped` why it freed or spent fewer points than asked. A plan refunds at most `remove_points` nodes. `depends_on_config` lists what the plan's value rests on: added nodes that need a config option, removed nodes that blind or shock when the config does not count it. Apply with `pob_apply tree_plan` |
| What to look for on gear | `pob_rank_mods` for a slot | Best tier of each affix, measured for this build. `replaces` and `no_free_affix` say what the craft really needs; `instead_of_weakest` is the real swap when the item is full: quote its `gain_pct`, `*_change_pct` and `changes` (resistances, mana, damage), not the row's own numbers; a line outside the base's pool still takes a slot; `show_tiers` lists every tier for trade minimums; `current_affixes.affixes` shows how the item's lines split into affixes (two affixes can share one game line). `kind: anoints` ranks amulet anoints, `kind: runes` the runes of one `socket` |
| Uniques | `pob_rank_uniques` for a slot | Also lists stronger uniques that break a constraint, and why. Weapon slots keep the current weapon type (`any_weapon_type` for all) |
| Crafting with orbs | `pob_orb_value` (`orb`, omens with `only_add` / `only_remove`) | Each outcome's chance (PoB's mod weights) and value in damage and EHP: quote `expected_gain_pct` with `chance_useful_pct` and `chance_loss_pct`, never the best outcome alone. No prices: the player weighs the cost |
| A realistic target item | `pob_craft_item`, then `pob_compare_gear` | At most 3 prefixes and 3 suffixes, real tiers, average rolls; `trade_search` is a link for a copy at least as good (pass `league`). For trade minimums, craft the lowest acceptable tier by its id (or `roll: 0`) and check the gain still holds |
| Items the player found | `pob_compare_gear` with `candidates` and `owned` | Finds which owned item fixes a broken constraint |
| What the build stands on | `pob_worth` | Each item, jewel, skill group, support, notable, keystone and changed config option taken out alone (`worth_pct`, `ehp_worth_pct`). `costs` are pieces the objective is better without; `measured_nothing` may still give what PoB does not count: ask before calling anything useless. Worths overlap and do not add up |
| Jewels | `pob_jewel_sockets` | A jewel (`item_text`, or `socket` to move one) in every socket: `allocated_sockets` cost nothing, `other_sockets` cost `points`. Radius jewels are measured with the passives in their radius (`near`) |
| Weapon set passives | `pob_weapon_sets` | Each set's stats and set-only skills, what each set passive is worth, and a plan for the free points of each set (`plan.allocate`, apply with `pob_apply allocate` and `weapon_set`). Free set points cost no normal point |
| Leveling | `pob_leveling` | The values rank passives with the final gear: give the order, not leveling damage. Mention `respec_gold` from `pob_optimize_tree` when a respec is planned |
| PoE2 rules | `pob_mechanics` (`topic`, or `query` for any constant) | Quote it for caps, ailments, stun and quest rewards instead of PoE1 memory |
| What other players use | `pob_meta`: section 2, or `builds` (codes or links the player gives), or a `snapshot` of the page's statistics with its `league` | Never fetch poe.ninja. Quote what PoB measures (`gain_pct`), never the share alone, and the `source` with its date. Read `warnings` (Standard, sample size, main skill share) |
| Another build | `pob_compare_builds` | Explains a DPS gap: stats, skills, gem levels, and what each differing notable, ascendancy node, item and the other whole tree is worth in the player's build |

## 5. Verify the combination

Gains do not add up: "increased" modifiers add to each other, "more" multipliers multiply, caps stop counting, and a support swap changes what the passives scale. Before you recommend a plan, test it as one scenario with `pob_what_if`: passives (or `tree_plan`), items, gems and config together. Quote that number, not the sum of the separate gains. A `pob_compare_gear` best fix is already one combined simulation. Add `why: true` to see which modifier totals moved (for `why_skill`, the skill dealing most of Full DPS) (25% more elemental damage, penetration 87 → 57, enemy damage taken 20 → 0): use it to explain the gain in the game's terms.

Before quoting a gain, check what it rests on:
- `conditional` nodes (crit recently, enemy ignited, on full life…) count as active only if the config says so: `conditions` names the option (or a threshold such as `enemyDistance`, 10 units = 1 metre) and `met: false` means PoB does not count that stat now. `assumed: true` means it is met only through PoB's default (2 m): ask, a ranged build rarely fights that close. Ask the player whether the condition holds in their fights. `not_in_config` conditions come from the build itself (a mark it applies, the weapon it wields). `gain_pct_without_enemy_conditions` (nodes) and `without_enemy_conditions.gain_pct` (respec) give the gain once the enemy states of the config are off: when it is much smaller than `gain_pct`, the gain rests on them. Say so, or plan under the config the player really has.
- Attribute requirements: `unmet_requirements` (what-if) and a violation on Str, Dex or Int (gear and respec tools, constraint `requirements`) mean an item or gem the character could no longer use.
- Mana: `ManaNetPerSecond` in `changes` is regeneration plus leech minus the main skill's cost per second. Below 0 the skill cannot be used nonstop: a plan that raises the cost or cuts regeneration (Mind Over Matter, for one) can do that. When the main skill is a "Load" or a buff, `pob_what_if` gives `damage_skill_mana` for the skill that deals the damage instead; To make a skill affordable, set it as the main skill (`pob_apply main_skill`, `main_active_skill`), then use `ManaNetPerSecond` as the objective of `pob_optimize_tree` or `pob_suggest_nodes`, or the metric of `pob_suggest_gems` (supports ranked by damage kept), or as `constraints.min`. `pob_explain` gives its formula. Cost stats (`ManaPerSecondCost`) are refused as objectives: the tools raise their objective.
- Distance: when the config leaves it at PoB's default, the summary check gives the damage at 4 to 10 m. Ask the player, and set `enemyDistance` before planning: accuracy and "within N m" nodes depend on it.

## 6. Report

- Start with the verdict in one or two sentences: what to do, and the measured gain (% and absolute).
- Then a short ranked table of the options: gain, cost (points, slot, gem), and the constraint each one keeps or breaks.
- For each recommendation, say why, using `pob_explain` or the `changes` the tools return (which stats move).
- Make the assumptions visible: objective, enemy, config, average rolls.
- An item text is tested exactly as written: unlike a paste in PoB, it does not take the anoint or runes of the item it replaces. `loses_passives` names what a swap loses (an amulet's "Allocates …"): add that line to the text if the player will anoint the new item. The gear tools add `mana` to an option that leaves the damage skill unable to fire nonstop. `loses_skills` names a skill the old item granted (its group loses it).
- Points the player will have at a higher level: `pob_what_if level` computes the base and every scenario at that level.
- Change the build only when the player asks: `pob_apply`, then `pob_export save_as` so they can open the variant in Path of Building. `pob_undo` takes a change back. A `pob_apply` that also changes the config reports `changes_from_config` and `changes_from_the_rest` apart.

## Pitfalls

- Uniques and crafted items use average rolls; a perfect roll is better, a bad one worse.
- `pob_optimize_tree` is a greedy search by default: a strong respec, not a proven optimum. `method: "exact"` compares it with an integer program checked in PoB. A build loaded with `saved` is read again when the player saves it in PoB: say so when `synced` or `sync_warning` appears.
- An item in a `Swap` slot only counts for skills on weapon set 2. A two-handed weapon takes the off-hand out (`removes`).
- Attribute nodes (Str/Dex/Int choice) are skipped as targets by the node suggestions.
- `pob_summary passive_points` counts every quest point as earned; `pob_what_if` sets `over_budget` when a scenario needs more points than that.
- Long searches stop at `time_budget_s` and say so: raise it when the build is large.
- PoB Verdict never queries the trade site: it says what to look for, not what it costs.
