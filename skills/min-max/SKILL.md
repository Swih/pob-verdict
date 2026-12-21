---
name: min-max
description: Analyse, improve and min-max a Path of Exile 2 build with Path of Building (PoB Verdict tools). Use when the user shares a PoB code or a pobb.in link, asks why their DPS or defences are what they are, wants upgrades (gear, uniques, trade searches, jewels, support gems, passives, respec), pastes or copies trade listings, has to choose between items, or wants to compare with top players.
---

# Min-maxing a PoE2 build with PoB Verdict

The `pob_*` tools run the player's own Path of Building. Every number you give comes from a tool call. What the tools cannot answer (prices, drop rates, a mechanic PoB does not model), you say.

No `pob_*` tools here, or only `pob_status`: do not analyse from memory. Pass on what `pob_status` says, or offer to run the repair in PowerShell, then a new conversation: `irm https://raw.githubusercontent.com/Swih/pob-verdict/main/install.ps1 | iex`

## 1. Understand the build before its numbers

1. `pob_load_build` (`clipboard` when the player just copied the code), then read all of `checks`: they are what makes the numbers wrong. Say the important ones first. An old or missing PoB (`pob_advice`) comes before everything: offer `pob_update`.
2. Put the build in words: which skill kills and what sets it off, what the player presses and in what order, what each unique is there for, and what keeps the character alive. `pob_get_skills` and `pob_get_items` have it. Not sure how it plays? Ask one question. A ranking about the wrong skill or the wrong situation is worth nothing.
3. Settle what the numbers assume. `conditions_off` lists the situations the build is made for and that the config leaves off, `enemy` and `config` what it assumes. Ask which ones hold in a real fight, then pass the same `config`, `enemy`, `objective` and `constraints` to every call.
4. `pob_explain` on the stat that matters says why it is what it is.

PoB counts 0 damage for the main skill, or the player relies on something PoB leaves out: read [references/what-pob-misses.md](references/what-pob-misses.md) before ranking anything.

## 2. Agree on the goal

- **Objective**: `FullDPS` when the build uses it, else `CombinedDPS`. A player who fires one shot and waits: `DamagePerUse`. Survival: `TotalEHP`. Bosses: `enemy` `Pinnacle` or `Uber`; maps: `None`.
- **Constraints**: resistances stay capped and Spirit stays at 0 or more by default; add minimums like `{"Life": 4000}`.
- **What is fixed**: budget, points that can move, choices the player will not change.

## 3. Find the gain, surest first

| Question | Tool |
|---|---|
| Which equipped rare to replace first? | `pob_gear_score` |
| Give me a search for a ring, a weapon, a jewel, a unique | `pob_trade_search` (no `slot`: all of them; `unique`: copies of one) |
| I copied a trade page, which one do I buy? | `pob_rank_listings` `clipboard: true` |
| This item or that one? | `pob_compare_gear` |
| What to look for on a slot, best anoint, rune or Megalomaniac? | `pob_rank_mods` (`kind`) |
| Best unique for a slot? | `pob_rank_uniques` |
| What if I craft it? | `pob_craft_item`, `pob_orb_value` |
| Supports? | `pob_suggest_gems` |
| A few points, a respec, weapon set points? | `pob_suggest_nodes`, `pob_optimize_tree`, `pob_weapon_sets` |
| What do the best players do that I don't? | `pob_meta` `clipboard: true` |
| Why does this other build hit harder? | `pob_compare_builds` |
| What is each piece worth? | `pob_worth` |

Details, by need: gear and trade in [references/gear-and-trade.md](references/gear-and-trade.md); passives, supports and mana in [references/tree-and-gems.md](references/tree-and-gems.md); top players in [references/top-players.md](references/top-players.md).

Gear gains are sure: they change nothing else. Gem, passive and config changes rest on what the player can do: give them as options, with their condition.

## 4. Check before you recommend

- Test the whole plan in one `pob_what_if` (items, nodes or `tree_plan`, gems, config) and quote that number: separate gains do not add up. `why: true` says which modifiers moved.
- Read what the gain rests on: `conditions` with `met: false`, `crit_only`, `gain_pct_without_enemy_conditions`, `unread_lines` / `not_counted`, `loses_passives`, `loses_skills`, `runes_over_limit`, `mana`.
- 0 in PoB does not mean useless. Never advise dropping a support, a notable or an item that good players keep because PoB gives it nothing: say what it is for, and ask.

## 5. Answer

Start with what to do and the measured gain, in one or two sentences. Then a short ranked list: gain, cost, what it breaks. Give the reason in the game's terms, and the assumptions (objective, enemy, config, average rolls).

- Copy links exactly as the tool gives them, one per line, each with what its Sum means. The player opens them: never fetch the trade site or poe.ninja.
- Change the build only when asked: `pob_apply`, then `pob_export save_as`. `pob_undo` takes it back.
